#!/usr/bin/env bash
# bootstrap.sh – bringt einen frisch installierten Pi auf den Stand dieses Repos.
#
#   ./bootstrap.sh            Host und Cluster
#   ./bootstrap.sh host       nur Host (Pakete, Dienste, Configs, Host-Apps)
#   ./bootstrap.sh cluster    nur Cluster (Secrets, Argo CD, Applications)
#
# Idempotent: Jeder Schritt prüft erst, ob er schon erledigt ist; ein zweiter Lauf
# ändert nichts mehr. Voraussetzungen und Gesamtablauf: docs/disaster-recovery.md.
# Danach die Daten mit ./restore.sh latest zurückspielen.
#
# Gibt nie Secret-Werte aus. Secrets laufen nur von `sops -d` direkt in kubectl oder
# in Dateien mit Modus 0600; die kubara-Ausgabe wird gefiltert, weil kubara das
# Argo-CD-Passwort im Klartext druckt.
#
# Läuft als root (ab v2 kann aaron kein sudo mehr aus der Ferne, docs/v2-plan.md W3/W5).
# Der Klon gehört trotzdem aaron und liegt unter /home/aaron/luna-sovereign-mesh:
# repo-sync, Wochenbericht und Lebenszeichen laufen als aaron aus diesem Klon.
# Zugang zum Cluster und den Pi-Schlüssel hat nur root.
#
# Keine GitHub-Zugangsdaten auf dem Pi: das Repo ist öffentlich, der Klon,
# repo-sync und Argo CD lesen es anonym (docs/v2-plan.md, W7).
set -Eeuo pipefail

REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
HOST="$REPO/host"
SECRETS="$REPO/clusters/dev/secrets"
# shellcheck source-path=SCRIPTDIR source=config/site.env
. "$REPO/config/site.env"   # ARGO_REVISION und die Test-Overrides (docs/vm-test.md)
OPERATOR=aaron
OPERATOR_HOME=/home/$OPERATOR
# Feste Pfade statt $HOME: unter systemd-run (scripts/rebuild.sh) ist $HOME nicht sicher gesetzt
AGE_KEY=/root/.config/sops/age/keys.txt
export SOPS_AGE_KEY_FILE="$AGE_KEY"
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml

# Versionen fest gepinnt; Renovate schlägt neue Releases als PR vor (renovate.json, custom.regex)
K3S_VERSION="v1.37.2+k3s1"
# Zwei Prüfsummen für k3s: das Installationsskript aus dem Git-Tag und das Programm aus dem Release
K3S_INSTALL_SHA256="ed01f89fd977bf20ac1516bbebf8370bf3ddbaa55dac8aba610956a4c78cc00b"
K3S_SHA256="a779ccf1e5e2e33a62f5a29c2f1c0bbf99431e100579d4c10f0aa0742a6aa84b"
# Pi-hole: nur das Installationsskript ist fest. Es lädt Pi-hole selbst, die Weboberfläche und FTL
# jeweils in der neuesten Version nach (siehe docs/v2-plan.md, "Limits that stay").
PIHOLE_VERSION="v6.6"
PIHOLE_INSTALL_SHA256="4627fc5209064039a3b2ee615119db93b2c9ca8f9d69dea7967b7fdf67df71c8"
# Tailscale nicht gepinnt: aktuelle stable-Version, danach Auto-Update (setup_tailscale)
SOPS_VERSION="v3.13.3"
SOPS_SHA256="53b0abacd38ef1b12a66d6c100956691b9cefce018d91f81e73ddf7438b94d77"
# age aus den Releases statt apt: Ubuntu liefert eine alte Version ohne Post-Quantum-Schlüssel (age-keygen -pq ab 1.3)
AGE_VERSION="v1.3.1"
AGE_SHA256="c6878a324421b69e3e20b00ba17c04bc5c6dab0030cfe55bf8f68fa8d9e9093a"
YQ_VERSION="v4.54.1"
YQ_SHA256="189088da0c6429ec5178dfaab1a114805f6cab0b61b165ab236efedf1d57a71b"
KUBARA_VERSION="0.9.0"
KUBARA_SHA256="2516d53e83bde92cea09c836a85b423fa0982dfc14224dd46a4ede49849b7253"
# kubara ruft helm auf (helm repo add, helm upgrade). Helm 3: dazu passt kubara 0.9; Helm 4 erst mit dem kubara-Update
HELM_VERSION="v3.22.1"
HELM_SHA256="4c29e286b279d170fa048ddfc3e4e83dcd069ca9c52102766ba672d7149e694d"
BESZEL_VERSION="0.21.0"
BESZEL_SHA256="82804205a370a790679e836c3c3d658bc804205517e1c3f676dba9fad064ade5"
# Jede *_SHA256 gehört zur arm64-Datei ihrer Version. Bei einem Versionswechsel die Prüfsumme mitändern
# (GitHub zeigt sie auf der Release-Seite je Datei an). Ohne passende Prüfsumme bricht der Download ab.

log()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
ok()   { printf '    ok: %s\n' "$*"; }
warn() { printf '    \033[33mHINWEIS:\033[0m %s\n' "$*"; }
die()  { printf '\033[31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }
trap 'die "Abbruch in Zeile $LINENO (exit $?)"' ERR

# shellcheck source=/dev/null
codename() { (. /etc/os-release && echo "$VERSION_CODENAME"); }

# Lädt $1 nach $2 und bricht ab, wenn die SHA-256 nicht $3 ist. Nichts wird vor der Prüfung ausgeführt oder entpackt.
# Direkter Vergleich statt sha256sum -c: manche Varianten werten eine falsch geformte Prüfsumme
# (Tippfehler, falsche Länge) nur als Warnung und melden trotzdem Erfolg.
fetch_verified() {  # $1=url $2=datei $3=sha256
  local actual
  curl -fsSL -o "$2" "$1"
  actual=$(sha256sum "$2" | cut -d' ' -f1)
  if ! [[ "$3" =~ ^[0-9a-f]{64}$ && "$actual" == "$3" ]]; then
    rm -f "$2"
    die "Prüfsumme falsch: $1 (erwartet $3, bekommen $actual)"
  fi
}

install_bin() {  # $1=ziel $2=url $3=sha256
  local tmp
  tmp=$(mktemp)
  fetch_verified "$2" "$tmp" "$3"
  install -m 0755 "$tmp" "$1"
  rm -f "$tmp"
}

# ── Vorprüfung ───────────────────────────────────────────────────────────────
preflight() {
  log "Vorprüfung"
  [ "$(id -u)" -eq 0 ] || die "Bitte als root ausführen (ssh root@<pi>, YubiKey berühren)"
  [ "$(uname -m)" = aarch64 ] || die "Gedacht für den Raspberry Pi 5 (arm64), gefunden: $(uname -m)"
  id "$OPERATOR" >/dev/null 2>&1 || die "Konto $OPERATOR fehlt (legt cloud-init an, scripts/make-cloud-init.sh)"
  # Units, Cron und Symlinks erwarten den Klon genau hier, und er muss aaron gehören,
  # sonst kann repo-sync ihn nicht nachziehen
  [ "$REPO" = "$OPERATOR_HOME/luna-sovereign-mesh" ] \
    || die "Klon liegt unter $REPO, erwartet: $OPERATOR_HOME/luna-sovereign-mesh"
  [ "$(stat -c %U "$REPO/.git")" = "$OPERATOR" ] || die "Klon gehört nicht $OPERATOR (repo-sync läuft als $OPERATOR)"
  [ -r "$AGE_KEY" ] || die "Age-Key fehlt: $AGE_KEY (docs/disaster-recovery.md, Schritt 3)"
  chown root:root "$AGE_KEY"
  chmod 600 "$AGE_KEY"
  chmod 700 /root/.config/sops/age
  ok "Age-Key vorhanden (nur root)"
}

# ── Pakete und Werkzeuge ─────────────────────────────────────────────────────
# Läuft apt-daily oder unattended-upgrades? Beide Units sind oneshot: solange sie
# laufen, heißen sie "activating", und systemctl is-active --quiet meldet dann Fehler.
apt_busy() {
  local states
  states=$(systemctl is-active apt-daily.service apt-daily-upgrade.service 2>/dev/null || true)
  grep -qxE 'active|activating|deactivating|reloading' <<<"$states"
}

# Nach dem ersten Start holt apt-daily-upgrade.timer (Persistent=true) den verpassten
# Lauf nach: unattended-upgrades hält dann minutenlang die dpkg-Sperre, und apt-get
# bräche sofort ab (Neuaufbau am 8.12.2026, exit 100). Danach wartet apt selbst
# (host/apt/90-dpkg-lock-timeout.conf), falls ein Timer mitten im Lauf startet.
wait_for_apt() {
  apt_busy || return 0
  warn "unattended-upgrades oder apt-daily läuft noch, warte darauf (höchstens 30 min)"
  local _
  for _ in $(seq 1 180); do
    sleep 10
    apt_busy || { ok "apt ist frei"; return 0; }
  done
  die "apt ist nach 30 min noch belegt: systemctl status apt-daily-upgrade.service apt-daily.service"
}

install_packages() {
  log "Pakete"
  install -m 0644 "$HOST/apt/90-dpkg-lock-timeout.conf" /etc/apt/apt.conf.d/90-dpkg-lock-timeout.conf
  wait_for_apt
  # Vor dem Paket: systemd-zram-generator startet zram beim Installieren sofort mit
  # seinen Standardwerten (lzo-rle); ein späteres start ändert daran nichts mehr.
  install -m 0644 "$HOST/zram/zram-generator.conf" /etc/systemd/zram-generator.conf
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
    curl ca-certificates gnupg git jq dnsutils sqlite3 rsync unbound ufw sysstat python3-yaml \
    systemd-zram-generator >/dev/null
  ok "apt-Pakete"

  if ! command -v tailscale >/dev/null 2>&1; then
    curl -fsSL "https://pkgs.tailscale.com/stable/ubuntu/$(codename).noarmor.gpg" \
      | tee /usr/share/keyrings/tailscale-archive-keyring.gpg >/dev/null
    curl -fsSL "https://pkgs.tailscale.com/stable/ubuntu/$(codename).tailscale-keyring.list" \
      | tee /etc/apt/sources.list.d/tailscale.list >/dev/null
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq tailscale >/dev/null
  fi
  # Ein alter Hold aus der Zeit des 1.102-Pins würde das Auto-Update blockieren
  apt-mark unhold tailscale >/dev/null 2>&1 || true
  ok "Tailscale $(tailscale version | head -1)"

  [ "$(sops --version 2>/dev/null | awk 'NR==1{print $2}')" = "${SOPS_VERSION#v}" ] \
    || install_bin /usr/local/bin/sops "https://github.com/getsops/sops/releases/download/$SOPS_VERSION/sops-$SOPS_VERSION.linux.arm64" "$SOPS_SHA256"
  ok "sops $SOPS_VERSION"

  if [ "$(age --version 2>/dev/null)" != "$AGE_VERSION" ]; then
    local agetmp
    agetmp=$(mktemp -d)
    fetch_verified "https://github.com/FiloSottile/age/releases/download/$AGE_VERSION/age-$AGE_VERSION-linux-arm64.tar.gz" \
      "$agetmp/age.tar.gz" "$AGE_SHA256"
    tar -xzf "$agetmp/age.tar.gz" -C "$agetmp"
    install -m 0755 "$agetmp/age/age" "$agetmp/age/age-keygen" /usr/local/bin/
    rm -rf "$agetmp"
  fi
  ok "age $AGE_VERSION"

  [ "$(yq --version 2>/dev/null | awk '{print $NF}')" = "$YQ_VERSION" ] \
    || install_bin /usr/local/bin/yq "https://github.com/mikefarah/yq/releases/download/$YQ_VERSION/yq_linux_arm64" "$YQ_SHA256"
  ok "yq $YQ_VERSION"

  if [ "$(dpkg-query -W -f='${Version}' kubara 2>/dev/null)" != "$KUBARA_VERSION" ]; then
    local deb
    deb=$(mktemp --suffix=.deb)
    fetch_verified "https://github.com/kubara-io/kubara/releases/download/v$KUBARA_VERSION/kubara_${KUBARA_VERSION}_linux_arm64.deb" \
      "$deb" "$KUBARA_SHA256"
    apt-get install -y -qq "$deb" >/dev/null
    rm -f "$deb"
  fi
  ok "kubara $KUBARA_VERSION"

  if [ "$(helm version --template '{{.Version}}' 2>/dev/null)" != "$HELM_VERSION" ]; then
    local helmtmp
    helmtmp=$(mktemp -d)
    fetch_verified "https://get.helm.sh/helm-$HELM_VERSION-linux-arm64.tar.gz" "$helmtmp/helm.tar.gz" "$HELM_SHA256"
    tar -xzf "$helmtmp/helm.tar.gz" -C "$helmtmp" linux-arm64/helm
    install -m 0755 "$helmtmp/linux-arm64/helm" /usr/local/bin/helm
    rm -rf "$helmtmp"
  fi
  ok "helm $HELM_VERSION"

  if [ "$(/usr/local/bin/beszel-agent -v 2>/dev/null | awk '{print $NF}')" != "$BESZEL_VERSION" ]; then
    local tmp
    tmp=$(mktemp -d)
    fetch_verified "https://github.com/henrygd/beszel/releases/download/v$BESZEL_VERSION/beszel-agent_linux_arm64.tar.gz" \
      "$tmp/beszel-agent.tar.gz" "$BESZEL_SHA256"
    tar -xzf "$tmp/beszel-agent.tar.gz" -C "$tmp"
    install -m 0755 "$tmp/beszel-agent" /usr/local/bin/beszel-agent
    rm -rf "$tmp"
  fi
  ok "beszel-agent $BESZEL_VERSION"

  # AppArmor-Profil für die Container, bevor k3s startet: containerd lädt sein eigenes
  # nur, wenn unter dem Namen noch keines geladen ist. Seines verbietet auf Ubuntu 26.04
  # Signale zwischen den Prozessen eines Containers (host/apparmor/, ADR 0005). Beim
  # Booten lädt apparmor.service die Datei, vor k3s. Laufende Container übernehmen
  # ein ersetztes Profil sofort.
  local aa=cri-containerd.apparmor.d
  install -D -m 0644 "$HOST/apparmor/$aa" "/etc/apparmor.d/$aa"
  apparmor_parser -r "/etc/apparmor.d/$aa" || die "AppArmor-Profil $aa lässt sich nicht laden"
  grep -q "^$aa " /sys/kernel/security/apparmor/profiles || die "AppArmor-Profil $aa ist nicht geladen"
  ok "AppArmor: Container dürfen sich Signale schicken ($aa)"

  # Konfiguration und Drop-in liegen vor der Installation da, k3s startet gleich damit.
  # Auf einem laufenden Knoten greift eine Änderung erst nach einem Neustart von k3s
  # (unten); die Pods laufen dabei weiter.
  local k3s_changed=0 src dst
  for src in k3s/config.yaml systemd/k3s.service.d/10-no-swap.conf; do
    case "$src" in
      k3s/*) dst=/etc/rancher/k3s/config.yaml ;;
      *)     dst=/etc/systemd/system/k3s.service.d/10-no-swap.conf ;;
    esac
    cmp -s "$HOST/$src" "$dst" || k3s_changed=1
    install -D -m 0644 "$HOST/$src" "$dst"
  done
  if [ "$(k3s --version 2>/dev/null | awk 'NR==1{print $3}')" != "$K3S_VERSION" ]; then
    # Skript und Programm geprüft laden; das Skript lädt dann selbst nichts mehr nach.
    local k3s_tmp k3s_tag
    k3s_tmp=$(mktemp -d)
    k3s_tag=${K3S_VERSION//+/%2B}
    fetch_verified "https://raw.githubusercontent.com/k3s-io/k3s/$k3s_tag/install.sh" \
      "$k3s_tmp/install.sh" "$K3S_INSTALL_SHA256"
    fetch_verified "https://github.com/k3s-io/k3s/releases/download/$k3s_tag/k3s-arm64" \
      "$k3s_tmp/k3s" "$K3S_SHA256"
    install -m 0755 "$k3s_tmp/k3s" /usr/local/bin/k3s
    INSTALL_K3S_SKIP_DOWNLOAD=true INSTALL_K3S_VERSION="$K3S_VERSION" sh "$k3s_tmp/install.sh" server
    rm -rf "$k3s_tmp"
  elif [ "$k3s_changed" = 1 ]; then
    systemctl daemon-reload
    systemctl restart k3s
    local i
    for ((i = 0; i < 60; i++)); do
      kubectl get --raw /readyz --request-timeout=5s >/dev/null 2>&1 && break
      sleep 5
    done
    [ "$i" -lt 60 ] || die "k3s antwortet nach der neuen Konfiguration nicht (journalctl -u k3s)"
    ok "k3s mit neuer Konfiguration neu gestartet"
  fi
  # Cluster-Admin nur als root (KUBECONFIG oben, k3s legt die Datei mit 0600 an).
  # aaron bekommt keinen Zugang; eine Kopie aus v1 wird entfernt.
  rm -f "$OPERATOR_HOME/.kube/config"
  ok "k3s $K3S_VERSION (Cluster-Admin nur root)"

  sops -d "$SECRETS/kubara-env-secret.yaml" >/dev/null \
    || die "Secrets lassen sich mit $AGE_KEY nicht entschlüsseln (falscher Key?)"
  ok "SOPS-Secrets entschlüsselbar"
}

# ── Host-Konfiguration ───────────────────────────────────────────────────────
configure_host() {
  log "Host-Konfiguration"
  install -m 0644 "$HOST"/sysctl/*.conf /etc/sysctl.d/
  sysctl --system >/dev/null
  install -D -m 0644 "$HOST/journald/00-size-limit.conf" /etc/systemd/journald.conf.d/00-size-limit.conf
  systemctl restart systemd-journald
  ok "sysctl, journald"

  # zram-Swap: 4 GB komprimiert im RAM (host/zram/zram-generator.conf, liegt seit
  # install_packages schon in /etc)
  install -m 0644 "$HOST/zram/zram-generator.conf" /etc/systemd/zram-generator.conf
  systemctl daemon-reload
  systemctl start systemd-zram-setup@zram0.service
  # Läuft zram mit anderem Algorithmus (Paket war schon da), nur neu starten, wenn kaum
  # etwas im Swap liegt: Ein Neustart nimmt den Swap erst weg und braucht so viel freien
  # RAM, wie dort liegt (docs/incidents/2026-10-26-…). Sonst gilt die Konfiguration ab dem Reboot.
  local want have used
  want=$(sed -n 's/^compression-algorithm *= *//p' "$HOST/zram/zram-generator.conf")
  have=$(zramctl --noheadings --output ALGORITHM /dev/zram0 2>/dev/null | xargs)
  if [ -n "$have" ] && [ "$have" != "$want" ]; then
    used=$(swapon --show=NAME,USED --bytes --noheadings | awk '$1=="/dev/zram0"{print $2}')
    if [ "${used:-0}" -lt $((256 * 1024 * 1024)) ]; then
      systemctl restart systemd-zram-setup@zram0.service
    else
      warn "zram läuft mit $have statt $want; gilt ab dem nächsten Reboot"
    fi
  fi
  if swapon --show=NAME --noheadings | grep -q zram0; then
    ok "zram-Swap $(zramctl --noheadings --output DISKSIZE,ALGORITHM /dev/zram0 | xargs)"
  else
    warn "zram-Swap nicht aktiv: systemctl status systemd-zram-setup@zram0"
  fi

  ln -sfn "$HOST/scripts/apt-upgrade-notify.sh" "$OPERATOR_HOME/apt-upgrade-notify.sh"
  install -D -m 0644 "$HOST/systemd/apt-daily-upgrade.service.d/10-ntfy.conf" \
    /etc/systemd/system/apt-daily-upgrade.service.d/10-ntfy.conf
  install -m 0644 "$HOST/systemd/beszel-agent.service" /etc/systemd/system/beszel-agent.service
  systemctl daemon-reload
  systemctl enable --now beszel-agent >/dev/null 2>&1
  ok "Unattended-Upgrades → ntfy, Beszel-Agent"

  ln -sfn "$HOST/backup.sh" "$OPERATOR_HOME/backup.sh"
  install -m 0644 "$HOST/pi-backup.cron" /etc/cron.d/pi-backup
  install -m 0755 "$HOST/scripts/dns-watchdog.sh" /usr/local/bin/dns-watchdog.sh
  install -m 0644 "$HOST/cron/dns-watchdog" /etc/cron.d/dns-watchdog
  ok "Backup, DNS-Watchdog"

  # root nimmt nur die YubiKey-Schlüssel aus keys/ssh/ an (öffentliche Teile).
  # Über eine reguläre Datei, nicht /dev/stdin: install mit einer Pipe ist je
  # nach coreutils-Variante unzuverlässig (Ubuntu 26.04 nutzt die Rust-uutils).
  local keys_tmp
  keys_tmp=$(mktemp)
  cat "$REPO"/keys/ssh/*.pub > "$keys_tmp"
  install -d -o root -g root -m 0700 /root/.ssh
  install -o root -g root -m 0600 "$keys_tmp" /root/.ssh/authorized_keys
  rm -f "$keys_tmp"

  # SSH nur mit YubiKey-Schlüsseln und post-quantum Schlüsselaustausch.
  # Erst prüfen, dann neu laden, sonst sperrt ein Fehler aus.
  install -o root -g root -m 0644 "$HOST/ssh/10-hardening.conf" /etc/ssh/sshd_config.d/10-hardening.conf
  if sshd -t; then
    systemctl reload ssh
    ok "SSH: nur YubiKey-Schlüssel, Schlüsselaustausch post-quantum, root nur mit YubiKey"
  else
    rm -f /etc/ssh/sshd_config.d/10-hardening.conf
    warn "sshd-Konfiguration ungültig, 10-hardening.conf wieder entfernt"
  fi

  # Updates ohne Handarbeit: unattended-upgrades nachts, Repo-Abgleich,
  # Sonntags-Neustart, Boot- und Wochenbericht, Lebenszeichen
  bash "$HOST/updates.sh" | sed 's/^/    /'

  mkdir -p /mnt/backup
  grep -q '[[:space:]]/mnt/backup[[:space:]]' /etc/fstab || tee -a /etc/fstab < "$HOST/fstab.backup" >/dev/null
  if mountpoint -q /mnt/backup || mount /mnt/backup 2>/dev/null; then
    ok "Backup-Stick unter /mnt/backup"
  else
    warn "Backup-Stick nicht gemountet. Eingesteckt? Für restore.sh wird er gebraucht."
  fi

  # ufw prüft bei jedem Aufruf mit einer Testkette, was iptables kann. Schreibt k3s
  # (kube-proxy) im selben Moment seine Regeln, scheitert die Prüfung mit
  # "ERROR: initcaps". Das Skript ist idempotent, also einfach noch einmal.
  local ufw_try=1
  until bash "$HOST/ufw.sh" >/dev/null 2>&1; do
    [ "$ufw_try" -lt 5 ] || die "UFW ließ sich in 5 Versuchen nicht einrichten. Fehler ansehen: bash $HOST/ufw.sh"
    ufw_try=$((ufw_try + 1))
    sleep 3
  done
  ok "UFW aktiv (LAN nur SSH/DNS, sonst nur Tailnet)$([ "$ufw_try" -gt 1 ] && echo ", im $ufw_try. Versuch")"
}

# ── DNS: Unbound + Pi-hole ───────────────────────────────────────────────────
setup_dns() {
  log "DNS: Unbound und Pi-hole"
  install -m 0644 "$HOST/unbound/pi-hole.conf" /etc/unbound/unbound.conf.d/pi-hole.conf
  [ -s /var/lib/unbound/root.hints ] \
    || curl -fsSL -o /var/lib/unbound/root.hints https://www.internic.net/domain/named.root
  systemctl enable unbound >/dev/null 2>&1
  systemctl restart unbound
  ok "Unbound auf 127.0.0.1:5335"

  if ! command -v pihole >/dev/null; then
    # Der unbeaufsichtigte Installer übernimmt eine vorhandene pihole.toml und
    # schaltet den Stub-Listener von systemd-resolved selbst ab.
    install -D -m 0644 "$HOST/pihole/pihole.base.toml" /etc/pihole/pihole.toml
    local pihole_tmp
    pihole_tmp=$(mktemp)
    fetch_verified "https://raw.githubusercontent.com/pi-hole/pi-hole/$PIHOLE_VERSION/automated%20install/basic-install.sh" \
      "$pihole_tmp" "$PIHOLE_INSTALL_SHA256"
    PIHOLE_SKIP_OS_CHECK=true bash "$pihole_tmp" --unattended
    rm -f "$pihole_tmp"
  fi
  ok "Pi-hole $(pihole version 2>/dev/null | grep -oE 'FTL version is v[0-9.]+' | awk '{print $NF}') (Listen, Hosts, Passwort kommen per restore.sh)"
}

# ── Tailscale ────────────────────────────────────────────────────────────────
# Anmeldung ohne Browser: mit dem OAuth-Client aus host/secrets/tailscale-oauth.yaml
# (Scope auth_keys, Tag tag:pi). Der Pi wird damit ein Gerät mit Tag: sein Schlüssel
# läuft nicht ab, Exit-Node gibt autoApprovers frei (docs/disaster-recovery.md).
# Das Secret geht über eine Datei nur für root an tailscale ("file:"), nie als
# Argument, sonst stünde es kurz in der Prozessliste. Fehlt die Datei: Link wie bisher.
TS_OAUTH="$REPO/host/secrets/tailscale-oauth.yaml"
tailscale_login() {
  local flags=(--advertise-exit-node --accept-dns=true)
  if [ ! -f "$TS_OAUTH" ]; then
    warn "Kein OAuth-Client ($TS_OAUTH). Den angezeigten Link im Browser öffnen:"
    tailscale up "${flags[@]}"
    return
  fi
  local dir secret
  dir=$(mktemp -d)   # 0700, nur root
  secret=$(sops -d --extract '["client_secret"]' "$TS_OAUTH") \
    || die "$TS_OAUTH lässt sich nicht entschlüsseln"
  [[ "$secret" == tskey-client-* ]] || { rm -rf "$dir"; die "client_secret in $TS_OAUTH ist kein OAuth-Client-Secret (tskey-client-…)"; }
  # Testmaschinen melden sich flüchtig an (TAILSCALE_EPHEMERAL, docs/vm-test.md): Der Knoten verschwindet nach dem Abschalten
  printf '%s?ephemeral=%s&preauthorized=true' "$secret" "${TAILSCALE_EPHEMERAL:-false}" > "$dir/key"
  unset secret
  local rc=0
  tailscale up "${flags[@]}" --advertise-tags=tag:pi --auth-key="file:$dir/key" || rc=$?
  rm -rf "$dir"
  [ "$rc" -eq 0 ] || die "tailscale up mit dem OAuth-Client fehlgeschlagen (tag:pi in tagOwners? Client widerrufen?)"
  ok "angemeldet mit dem OAuth-Client (tag:pi)"
}

setup_tailscale() {
  log "Tailscale"
  # UDP 41642 statt 41641: Auf 41641 kommt keine Direktverbindung zu open-claw
  # zustande, alles läuft dann übers DERP-Relay (siehe host/README.md).
  if ! grep -qx 'PORT="41642"' /etc/default/tailscaled; then
    sed -i 's/^PORT=.*/PORT="41642"/' /etc/default/tailscaled
    grep -qx 'PORT="41642"' /etc/default/tailscaled \
      || echo 'PORT="41642"' | tee -a /etc/default/tailscaled >/dev/null
    systemctl restart tailscaled
  fi
  if ! tailscale status >/dev/null 2>&1; then
    tailscale_login
  fi
  # Auto-Update an. Seit 1.104 nimmt tailscale serve nur noch Verbindungen über
  # tailscale0 an; Host und Cluster sprechen deshalb interne Adressen an, nicht
  # die serve-URLs (docs/operations.md).
  tailscale set --auto-update=true >/dev/null 2>&1 || true
  wait_for_tailnet_name
  ok "Tailscale: $(tailnet_name)"
}

tailnet_name() {
  local json
  json=$(tailscale status --json 2>/dev/null || true)   # || true innen, sonst meldet der ERR-Trap in der Subshell
  jq -r '.Self.DNSName // ""' <<<"$json" 2>/dev/null | sed 's/\.$//' || true
}

# Ist der Name im Tailnet schon vergeben, hängt Tailscale ein Suffix an (raspberrypi-1-1),
# auch wenn die alte Maschine kurz vorher entfernt wurde (Neuaufbau am 8.12.2026).
# Manifeste, Pi-hole und die Serve-Zertifikate brauchen aber SITE_FQDN. Umbenennen geht
# nur in der Admin-Konsole; bootstrap wartet darauf, damit Serve (setup_cluster) gleich
# unter dem richtigen Namen eingerichtet wird. Eine Testmaschine heißt anders
# (luna-test aus make-cloud-init.sh, docs/vm-test.md) und wird nicht geprüft.
wait_for_tailnet_name() {
  local name
  [ "${TAILSCALE_EPHEMERAL:-false}" = true ] && { ok "Testmaschine: Tailnet-Name nicht geprüft"; return 0; }
  name=$(tailnet_name)
  [ "$name" = "$SITE_FQDN" ] && return 0
  warn "Der Pi heißt im Tailnet ${name:-(unbekannt)}, erwartet: $SITE_FQDN"
  warn "Tailscale-Admin-Konsole → Machines → ${name%%.*} → Edit machine name: $SITE_HOSTNAME,"
  warn "\"Auto-generate from OS hostname\" aus. Steht dort noch eine alte $SITE_HOSTNAME, sie vorher entfernen."
  warn "bootstrap wartet darauf (höchstens 30 min)"
  local _
  for _ in $(seq 1 180); do
    sleep 10
    name=$(tailnet_name)
    [ "$name" = "$SITE_FQDN" ] && { ok "Tailnet-Name stimmt jetzt"; return 0; }
  done
  die "Der Pi heißt nach 30 min noch ${name:-(unbekannt)}, erwartet $SITE_FQDN (docs/disaster-recovery.md, Schritt 2)"
}

# ── Cluster ──────────────────────────────────────────────────────────────────
# kubara liest .env (godotenv, KEY=value ohne Anführungszeichen). Die Secret-Werte
# kommen aus der SOPS-Datei, der Rest aus host/kubara.env. ARGOCD_GIT_PAT_OR_PASSWORD
# steht dort nur als Platzhalter, weil kubara das Feld verlangt; ein Git-Token aus
# der SOPS-Datei wird nicht weitergereicht. anonymous_repo_access() entfernt die
# Zugangsdaten danach aus Argo CD.
write_kubara_env() {
  local env="$REPO/.env"
  if [ -s "$env" ]; then
    # Der Klon gehört aaron; .env (mit Secrets) darf nur root lesen
    chown root:root "$env"
    chmod 600 "$env"
    ok ".env für kubara vorhanden (nur root)"
    return
  fi
  (
    umask 077
    { sops -d "$SECRETS/kubara-env-secret.yaml" \
        | yq -r '.stringData | to_entries | .[] | select(.key != "ARGOCD_GIT_PAT_OR_PASSWORD") | .key + "=" + .value'
      cat "$HOST/kubara.env"
    } > "$env"
  )
  ok ".env für kubara erzeugt (nur root, in .gitignore)"
}

# Auf einem frischen Cluster fehlen die CRDs, die das Argo-CD-Chart schon braucht:
# ClusterExternalSecret/ClusterSecretStore (image-pull-secret) und ServiceMonitor
# (Metriken des Controllers, Traefik und weitere Charts). kubara installiert sie nur
# auf Wunsch; danach verwaltet Argo CD external-secrets und kube-prometheus-stack
# selbst. Gibt die nötigen kubara-Flags aus, eins pro Zeile, leer = alles da.
kubara_crd_flags() {
  kubectl get crd clusterexternalsecrets.external-secrets.io >/dev/null 2>&1 || echo --with-es-crds
  kubectl get crd servicemonitors.monitoring.coreos.com >/dev/null 2>&1 || echo --with-prometheus-crds
}

run_kubara() {
  local out rc=0 crds=()
  mapfile -t crds < <(kubara_crd_flags)
  if [ ${#crds[@]} -gt 0 ]; then ok "frischer Cluster: kubara ${crds[*]}"; fi
  out=$(mktemp)   # 0600; enthält kurz die kubara-Ausgabe mit Passwort
  # kubara liest KUBECONFIG nicht, nur ~/.kube/config oder --kubeconfig. root hat
  # keine ~/.kube/config (Cluster-Admin liegt nur unter /etc/rancher/k3s/).
  (cd "$REPO" && kubara --kubeconfig "$KUBECONFIG" bootstrap luna-sovereign-mesh ${crds[@]+"${crds[@]}"}) >"$out" 2>&1 || rc=$?
  sed -E 's/\x1b\[[0-9;]*m//g' "$out" | grep -viE 'passw' | grep -E ' (INF|WRN|ERR|FTL) ' | sed 's/^/    /' || true
  rm -f "$out"
  [ "$rc" -eq 0 ] || die "kubara bootstrap fehlgeschlagen (exit $rc)"
}

# Argo CD folgt main. Auf einer Testmaschine (ARGO_REVISION aus /etc/luna/site.local.env,
# docs/vm-test.md) stattdessen einem anderen Branch: Jede Quelle, die auf dieses Repo
# zeigt, bekommt dann diese Revision. Fremde Quellen (Helm-Charts) bleiben, wie sie sind.
REPO_URL=https://github.com/Guppy997/luna-sovereign-mesh.git
on_revision() {  # Manifest auf stdin → stdout
  if [ "$ARGO_REVISION" = main ]; then cat; return; fi
  REV="$ARGO_REVISION" URL="$REPO_URL" \
    yq '(.. | select(type == "!!map" and .repoURL == strenv(URL)) | .targetRevision) = strenv(REV)'
}
# Die ApplicationSets legt kubara aus customer-service-catalog/.../argo-cd/values.yaml an
# (mit main). Argo CD verwaltet sich nicht selbst, ein Patch bleibt bis zum nächsten kubara.
appsets_on_revision() {
  [ "$ARGO_REVISION" = main ] && return 0
  local a
  for a in $(kubectl -n argocd get applicationsets -o name); do
    kubectl -n argocd get "$a" -o yaml | on_revision | kubectl replace -f - >/dev/null
  done
  warn "Argo CD folgt dem Branch $ARGO_REVISION statt main (Testmaschine oder vor dem Release)"
}

# kubara v0.9 legt das Repo-Secret immer mit Benutzer, Passwort und
# forceHttpBasicAuth an; mit dem Platzhalter-Passwort würde GitHub ablehnen.
# Ohne die drei Felder liest Argo CD das öffentliche Repo anonym. Merge-Patch mit
# null: entfernt die Felder und schlägt nicht fehl, wenn sie schon weg sind.
anonymous_repo_access() {
  kubectl -n argocd get secret https-init-repo-access >/dev/null 2>&1 \
    || die "Argo-CD-Repo-Secret https-init-repo-access fehlt (kubara bootstrap gelaufen?)"
  kubectl -n argocd patch secret https-init-repo-access --type=merge \
    -p '{"data":{"username":null,"password":null,"forceHttpBasicAuth":null}}' >/dev/null
  ok "Argo CD liest das Repo ohne Zugangsdaten"
}

# Argo CDs Redis braucht das Secret argocd-redis (Schlüssel auth). Im Chart legt es der
# Job redis-secret-init an, ein Helm-Hook (pre-install); kubara wendet das gerenderte
# Chart an statt helm install und lässt Hooks aus, also fehlt es auf einem frischen
# Cluster und kein Argo-CD-Pod startet. Zufallswert auf dem Pi, wie der Job ihn macht;
# er verlässt den Cluster nicht. Steht er schon, bleibt er.
argocd_redis_secret() {
  if kubectl -n argocd get secret argocd-redis >/dev/null 2>&1; then
    ok "argocd-redis vorhanden"
    return
  fi
  kubectl -n argocd create secret generic argocd-redis \
    --from-file=auth=<(openssl rand -hex 32 | tr -d '\n') >/dev/null
  ok "argocd-redis angelegt (Zufallswert, nur im Cluster)"
}

# Rollout in Stufen: Alles auf einmal (Images, Datenbanken, Speicher) bringt einen
# Pi mit 8 GB an die Grenze. Erst die Plattform aus kubaras ApplicationSet, dann die
# eigenen Apps Zeile für Zeile aus clusters/dev/apps.enabled (ADR 0005: Kern zuerst).
# Kyverno gehört zur Plattform: Seine Regeln prüfen Pods nur beim Anlegen.
APPS_FILE="$REPO/clusters/dev/apps.enabled"

# Plattform-Dienste mit dem Status $1 (enabled|disabled) aus kubaras config.yaml
platform_services() {
  yq -r ".clusters[0].services | to_entries[] | select(.value.status == \"$1\") | .key" "$REPO/config.yaml"
}

# Die Schalter aus config.yaml als Label ans Cluster-Secret: Danach richtet sich das
# ApplicationSet. kubara setzt die Labels nur beim ersten Lauf, und homer-dashboard
# in v0.9 unabhängig von config.yaml (docs/operations.md).
sync_platform_labels() {
  local s labels=()
  for s in $(platform_services enabled); do labels+=("$s=enabled"); done
  for s in $(platform_services disabled); do labels+=("$s=disabled"); done
  kubectl -n argocd label secret cluster-kubernetes.default.svc "${labels[@]}" --overwrite >/dev/null
  ok "Plattform-Dienste nach config.yaml: $(platform_services enabled | grep -vx argocd | xargs)"
}

# Eine Stufe wartet, solange ihre Apps noch grün werden. Ändert sich STAGE_STALL_MIN
# Minuten lang nichts (z. B. eine App mit Platzhalter-Secrets), gilt sie als stehen geblieben;
# STAGE_MAX_MIN ist die Notbremse. Vor jeder neuen Stufe wartet CALM_MAX_MIN Minuten
# auf einen ruhigen Knoten, damit die nächste Stufe nicht in eine Überlast startet.
STAGE_STALL_MIN=${STAGE_STALL_MIN:-5}
STAGE_MAX_MIN=${STAGE_MAX_MIN:-30}
CALM_MAX_MIN=${CALM_MAX_MIN:-15}

# Wartet, bis die genannten Argo-Apps Healthy sind (siehe oben). Bleibt eine hängen,
# geht es trotzdem weiter: rebuild-run.sh meldet am Ende, was nicht grün ist.
# OutOfSync zählt hier nicht, es geht nur um die Last.
wait_healthy() {  # $@=App-Namen ohne Präfix
  local start now changed missing prev=""
  start=$(date +%s); changed=$start
  while :; do
    if missing=$(kubectl -n argocd get applications.argoproj.io -o json 2>/dev/null | jq -er '
        [.items[] | select(.status.health.status == "Healthy")
         | .metadata.name | sub("^luna-sovereign-mesh-"; "")] as $ok
        | $ARGS.positional - $ok | join(", ")' --args "$@"); then
      if [ -z "$missing" ]; then ok "bereit: $*"; return 0; fi
    else
      missing="Argo CD nicht erreichbar"
    fi
    now=$(date +%s)
    # Fortschritt: Die Liste der fehlenden Apps hat sich geändert. Ein kurz nicht
    # erreichbares Argo CD zählt nicht als Fortschritt.
    if [ "$missing" != "Argo CD nicht erreichbar" ] && [ "$missing" != "$prev" ]; then
      prev=$missing; changed=$now
    fi
    if [ $((now - changed)) -ge $((STAGE_STALL_MIN * 60)) ]; then
      warn "seit $STAGE_STALL_MIN min kein Fortschritt, nicht bereit: $missing (weiter)"
      return 0
    fi
    if [ $((now - start)) -ge $((STAGE_MAX_MIN * 60)) ]; then
      warn "nach $STAGE_MAX_MIN min nicht bereit: $missing (weiter)"
      return 0
    fi
    sleep 15
  done
}

# Wartet, bis der Knoten Luft hat: Last (1 min) unter 2 × Kerne und Speicherdruck
# (PSI "full", avg60) unter 5 %. Ohne PSI im Kernel zählt nur die Last.
wait_calm() {
  local deadline cores load psi
  cores=$(nproc)
  deadline=$(( $(date +%s) + CALM_MAX_MIN * 60 ))
  while :; do
    load=$(cut -d' ' -f1 /proc/loadavg)
    psi=$(awk '/^full/ { sub("avg60=", "", $3); print $3 }' /proc/pressure/memory 2>/dev/null) || true
    psi=${psi:-0}
    if awk -v l="$load" -v p="$psi" -v c="$cores" 'BEGIN { exit !(l < 2 * c && p < 5) }'; then
      ok "Knoten ruhig (Last $load, Speicherdruck $psi %)"
      return 0
    fi
    if [ "$(date +%s)" -ge "$deadline" ]; then
      warn "nach $CALM_MAX_MIN min nicht ruhig (Last $load, Speicherdruck $psi %), weiter"
      return 0
    fi
    sleep 15
  done
}

apply_app() {  # $1=Name ohne Präfix
  on_revision < "$REPO/clusters/dev/apps/$1-application.yaml" | kubectl apply -f - >/dev/null
}

rollout_apps() {
  local f a i n line off=() listed=" "
  local stages=()
  [ -f "$APPS_FILE" ] || die "$APPS_FILE fehlt"
  mapfile -t stages < <(sed -e 's/#.*//' -e 's/[[:space:]]*$//' "$APPS_FILE" | grep -v '^[[:space:]]*$')
  log "Plattform (kubara)"
  appsets_on_revision
  # shellcheck disable=SC2046  # Liste wird gewollt in Wörter zerlegt
  wait_healthy $(platform_services enabled | grep -vx argocd)
  n=${#stages[@]}
  for i in "${!stages[@]}"; do
    line=${stages[$i]}
    listed+="$line "
    log "Applications, Stufe $((i + 1)) von $n"
    wait_calm
    local applied=()
    for a in $line; do
      if [ -f "$REPO/clusters/dev/apps/$a-application.yaml" ]; then apply_app "$a"; ok "$a"; applied+=("$a")
      else warn "$a: keine Application in clusters/dev/apps"; fi
    done
    [ ${#applied[@]} -eq 0 ] || wait_healthy "${applied[@]}"
  done
  for f in "$REPO"/clusters/dev/apps/*-application.yaml; do
    a=$(basename "$f" -application.yaml)
    [[ $listed == *" $a "* ]] || off+=("$a")
  done
  [ ${#off[@]} -eq 0 ] || ok "nicht aktiv (clusters/dev/apps.enabled): ${off[*]}"
}

setup_cluster() {
  log "Cluster: Secrets aus SOPS"
  kubectl wait --for=condition=Ready node --all --timeout=300s >/dev/null
  # Greifen die Reserven aus host/k3s/config.yaml, ist weniger verteilbar als vorhanden
  local cap alloc
  cap=$(kubectl get node -o jsonpath='{.items[0].status.capacity.memory}')
  alloc=$(kubectl get node -o jsonpath='{.items[0].status.allocatable.memory}')
  if [ "$cap" = "$alloc" ]; then
    warn "Knoten ohne Reserven: der ganze RAM ($cap) gilt als verteilbar (host/k3s/config.yaml)"
  else
    ok "Knoten: $(( ${alloc%Ki} / 1024 )) von $(( ${cap%Ki} / 1024 )) MiB für Pods verteilbar"
  fi
  local f ns
  for f in "$SECRETS"/*.yaml; do
    [ "$(basename "$f")" = kubara-env-secret.yaml ] && continue   # nur Quelle für .env
    ns=$(yq -r '.metadata.namespace' "$f")
    kubectl create namespace "$ns" --dry-run=client -o yaml | kubectl apply -f - >/dev/null
    sops -d "$f" | kubectl apply -f - >/dev/null
    ok "$(basename "$f" .yaml)"
  done

  log "Argo CD (kubara)"
  write_kubara_env
  # Ein abgebrochener Lauf hinterlässt argocd-server ohne die CRDs; dann läuft kubara
  # noch einmal, sonst finden Traefik & Co. ihre ServiceMonitor-CRD nie
  if kubectl -n argocd get deploy argocd-server >/dev/null 2>&1 && [ -z "$(kubara_crd_flags)" ] \
     && [ "${FORCE_KUBARA:-0}" != 1 ]; then
    ok "Argo CD läuft schon (neu ausrollen: FORCE_KUBARA=1 ./bootstrap.sh cluster)"
  else
    run_kubara
  fi
  argocd_redis_secret
  anonymous_repo_access
  sync_platform_labels

  rollout_apps

  log "Tailscale Serve"
  bash "$REPO/scripts/apply-tailscale-serve.sh" >/dev/null
  ok "Ports aus scripts/apply-tailscale-serve.sh"

  log "Konto für den KI-Assistenten"
  bash "$HOST/claude-account.sh" | sed 's/^/    /'
}

next_steps() {
  log "Fertig. Nächste Schritte"
  cat <<'EOF'
    Als root auf dem Pi:
    1. Warten, bis Argo CD alles synchronisiert hat:
         kubectl -n argocd get applications
    2. Daten zurückspielen (erst prüfen, dann echt):
         cd /home/aaron/luna-sovereign-mesh
         ./restore.sh latest --dry-run
         ./restore.sh latest
    Details: docs/disaster-recovery.md
EOF
}

# ── sudo nur mit YubiKey im Pi ───────────────────────────────────────────────
# Als letzter Schritt: danach geht sudo nur noch mit einem YubiKey im Pi.
lock_sudo() {
  log "sudo mit YubiKey (pam_u2f)"
  if [ -f "$REPO/keys/pam/u2f_keys" ]; then
    bash "$HOST/pam/setup-u2f.sh" | sed 's/^/    /'
  else
    warn "keys/pam/u2f_keys fehlt: YubiKeys erst registrieren (keys/README.md), sudo bleibt wie es ist"
  fi
}

main() {
  local what=${1:-all}
  preflight
  case "$what" in
    all)     install_packages; configure_host; setup_dns; setup_tailscale; setup_cluster; lock_sudo ;;
    host)    install_packages; configure_host; setup_dns; setup_tailscale; lock_sudo ;;
    cluster) setup_cluster ;;
    *)       die "Unbekannter Teil: $what (all|host|cluster)" ;;
  esac
  next_steps
}

main "$@"
