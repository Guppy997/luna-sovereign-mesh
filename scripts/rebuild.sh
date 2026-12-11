#!/usr/bin/env bash
# rebuild.sh – baut einen frisch geflashten Pi vom Laptop aus neu auf
# (docs/v2-plan.md, W5; ADR 0003). Vorher: SSD mit scripts/make-cloud-init.sh
# geflasht, Pi gestartet.
#
#   scripts/rebuild.sh <ip-oder-name>            Schlüssel übertragen, Bootstrap starten, Ausgabe zeigen
#   scripts/rebuild.sh <ip-oder-name> --restore  danach auch die Daten vom Stick zurückspielen
#   scripts/rebuild.sh <ip-oder-name> --follow   nur wieder an einen laufenden Bootstrap anhängen
#
# Testmaschine (VM-Test, docs/vm-test.md), alles optional:
#   BRANCH=v2                         Klon und Argo CD folgen diesem Branch statt main
#   TEST_LAN=192.168.64.0/24          Netz der VM statt des Heimnetzes (UFW lässt SSH daraus zu)
#   TEST_BACKUP_ROOT=/var/tmp/backup  Backup-Ordner auf der VM statt des USB-Sticks
# Ist eines gesetzt, schreibt das Skript /etc/luna/site.local.env auf die Maschine
# (config/site.env liest sie). Ohne alle drei wird die Datei entfernt.
# Mit TEST_LAN oder TEST_BACKUP_ROOT meldet sich die Maschine flüchtig im Tailnet an.
# BRANCH allein ist auch für den echten Pi gedacht, solange v2 nicht in main ist.
#
# Nur selbst im eigenen Terminal ausführen, nie durch den KI-Assistenten: Hier wird
# der Pi-Schlüssel entschlüsselt.
#
# Ablauf:
#   1. Eine SSH-Verbindung als root (YubiKey berühren). Alle weiteren Befehle nutzen
#      sie mit; ihr Socket liegt in einem eigenen temporären Ordner und wird beim
#      Beenden geschlossen, auch nach Strg-C. Kein anderer Prozess kann ihn danach nutzen.
#   2. Warten, bis cloud-init fertig ist (sonst hält dessen apt-Lauf den dpkg-Lock).
#   3. Pi-Schlüssel mit dem YubiKey entschlüsseln (berühren, bei YubiKey 1 auch PIN),
#      gegen keys/recipients/pi.txt prüfen und direkt über SSH nach
#      /root/.config/sops/age/keys.txt schreiben. Er liegt nie als Datei auf dem Laptop.
#      Liegt er dort schon, entfällt der Schritt.
#   4. Repo als aaron nach /home/aaron/luna-sovereign-mesh klonen (anonym, öffentlich).
#   5. host/scripts/rebuild-run.sh als eigenen Dienst starten (systemd-run, Unit
#      luna-bootstrap) und die Ausgabe live zeigen: bootstrap.sh, warten bis alle
#      Argo-Apps grün sind, Push-Nachricht per ntfy; mit --restore danach restore.sh
#      latest und eine zweite Nachricht. Reißt die Verbindung ab, läuft alles weiter;
#      mit --follow hängt man sich wieder an.
#
# --restore nur auf einem frischen Pi: Das Restore löscht die Datenbanken und spielt
# den Stand der letzten Nacht ein. Ohne --restore ist ein zweiter Aufruf auf einem
# laufenden Pi harmlos (der Bootstrap ist idempotent).
set -euo pipefail

REPO=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)
REPO_URL=https://github.com/Guppy997/luna-sovereign-mesh.git
BRANCH=${BRANCH:-main}
UNIT=luna-bootstrap

die()  { printf '\033[31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }
log()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
ok()   { printf '    ok: %s\n' "$*"; }

[ $# -ge 1 ] || die "Aufruf: $0 <ip-oder-name> [--restore|--follow]"
TARGET=$1
FOLLOW=0
RUN_ARGS=()
case "${2:-}" in
  "") ;;
  --follow) FOLLOW=1 ;;
  --restore) RUN_ARGS=(--restore) ;;
  *) die "Unbekannte Option: $2 (erlaubt: --restore oder --follow)" ;;
esac
[ $# -le 2 ] || die "Nur eine Option: --restore oder --follow"
[[ "$BRANCH" =~ ^[A-Za-z0-9._/-]+$ ]] || die "ungültiger Branch: $BRANCH"
TEST_LAN=${TEST_LAN:-}
TEST_BACKUP_ROOT=${TEST_BACKUP_ROOT:-}
[ -z "$TEST_LAN" ] || [[ "$TEST_LAN" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}/[0-9]{1,2}$ ]] \
  || die "TEST_LAN ist kein Netz wie 192.168.64.0/24: $TEST_LAN"
[ -z "$TEST_BACKUP_ROOT" ] || [[ "$TEST_BACKUP_ROOT" =~ ^/[A-Za-z0-9._/-]+$ ]] \
  || die "TEST_BACKUP_ROOT muss ein absoluter Pfad sein: $TEST_BACKUP_ROOT"

for c in ssh age age-keygen age-plugin-fido2-hmac; do
  command -v "$c" >/dev/null || die "$c fehlt auf dem Laptop"
done
[ -s "$REPO/keys/pi-identity.yubikeys.age" ] || die "keys/pi-identity.yubikeys.age fehlt"
[ -s "$REPO/keys/recipients/pi.txt" ] || die "keys/recipients/pi.txt fehlt"

# ── Eine SSH-Verbindung für alles ────────────────────────────────────────────
CTL=$(mktemp -d)
SOCK="$CTL/s"
cleanup() {
  ssh -S "$SOCK" -O exit "root@$TARGET" >/dev/null 2>&1 || true
  rm -rf "$CTL"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

on_pi() { ssh -S "$SOCK" "root@$TARGET" "$@"; }

log "SSH als root zu $TARGET (YubiKey berühren)"
ssh -fN -o ControlMaster=yes -o ControlPath="$SOCK" -o ServerAliveInterval=30 "root@$TARGET" \
  || die "Keine Verbindung. Beim ersten Mal den Host-Schlüssel mit dem Bildschirm des Pi vergleichen.
       Hatte die Adresse früher einen anderen Rechner: ssh-keygen -R $TARGET"
ok "verbunden"

# Bootstrap-Ausgabe zeigen, bis er fertig ist; Exit-Code 0 nur bei Erfolg.
# Die Verbindung darf abreißen: der Dienst läuft auf dem Pi weiter.
follow() {
  on_pi bash -s -- "$UNIT" <<'EOF'
set -u
unit=$1
id=$(systemctl show -p InvocationID --value "$unit")
[ -n "$id" ] || { echo "Kein Bootstrap gelaufen ($unit)"; exit 1; }
journalctl -o cat -f -n all "_SYSTEMD_INVOCATION_ID=$id" & j=$!
while [ "$(systemctl show -p SubState --value "$unit")" = running ]; do sleep 5; done
sleep 2
kill "$j" 2>/dev/null
result=$(systemctl show -p Result --value "$unit")
if [ "$result" = success ]; then
  printf '\n==> Neuaufbau fertig\n'
else
  printf '\n==> Neuaufbau mit Fehler beendet (%s). Ausgabe oben; neu starten: scripts/rebuild.sh <pi>\n' "$result"
  exit 1
fi
EOF
}

if [ "$FOLLOW" = 1 ]; then
  follow
  exit
fi

# ── cloud-init ───────────────────────────────────────────────────────────────
log "Warten auf cloud-init"
rc=0
on_pi 'cloud-init status --wait >/dev/null' || rc=$?
case "$rc" in
  0) ok "cloud-init fertig" ;;
  2) ok "cloud-init fertig, mit Warnungen (cloud-init status --long zeigt sie)" ;;
  *) die "cloud-init meldet einen Fehler (auf dem Pi: cloud-init status --long)" ;;
esac

if [ "$(on_pi systemctl show -p SubState --value "$UNIT")" = running ]; then
  log "Bootstrap läuft schon, zeige die Ausgabe"
  follow
  exit
fi

# ── Pi-Schlüssel ─────────────────────────────────────────────────────────────
log "Pi-Schlüssel"
if on_pi 'test -s /root/.config/sops/age/keys.txt'; then
  ok "liegt schon auf dem Pi"
else
  echo "    YubiKey berühren (YubiKey 1: erst die PIN)"
  # Nur im Speicher dieses Skripts, nie in einer Datei
  key=$(age -d -j fido2-hmac "$REPO/keys/pi-identity.yubikeys.age") || die "Entschlüsseln fehlgeschlagen"
  printf '%s\n' "$key" | age-keygen -y | cmp -s - "$REPO/keys/recipients/pi.txt" \
    || { unset key; die "Entschlüsselter Schlüssel passt nicht zu keys/recipients/pi.txt"; }
  printf '%s\n' "$key" | on_pi 'set -e; umask 077
    install -d -m 0700 /root/.config /root/.config/sops /root/.config/sops/age
    cat > /root/.config/sops/age/keys.txt.neu
    mv -f /root/.config/sops/age/keys.txt.neu /root/.config/sops/age/keys.txt'
  unset key
  ok "übertragen, nur für root lesbar"
fi

# ── Klon ─────────────────────────────────────────────────────────────────────
log "Repo klonen ($BRANCH)"
on_pi bash -s -- "$REPO_URL" "$BRANCH" <<'EOF'
set -euo pipefail
url=$1 branch=$2 clone=/home/aaron/luna-sovereign-mesh
command -v git >/dev/null || { apt-get update -qq && apt-get install -y -qq git >/dev/null; }
as_aaron() { runuser -u aaron -- "$@"; }
if [ -d "$clone/.git" ]; then
  as_aaron git -C "$clone" fetch -q origin "$branch"
  as_aaron git -C "$clone" checkout -q "$branch"
  as_aaron git -C "$clone" merge -q --ff-only "origin/$branch"
else
  as_aaron git clone -q --branch "$branch" "$url" "$clone"
fi
echo "    ok: $(as_aaron git -C "$clone" log -1 --format='%h %s')"
EOF

# ── Testmaschine ─────────────────────────────────────────────────────────────
# Flüchtig im Tailnet (der Knoten verschwindet, wenn die Maschine aus ist) nur echte
# Testmaschinen, erkennbar an TEST_LAN oder TEST_BACKUP_ROOT. Der Pi selbst läuft vor
# dem Release auch auf einem Branch (BRANCH=v2) und muss im Tailnet bleiben.
if [ "$BRANCH" != main ] || [ -n "$TEST_LAN" ] || [ -n "$TEST_BACKUP_ROOT" ]; then
  if [ -n "$TEST_LAN$TEST_BACKUP_ROOT" ]; then
    log "Testmaschine: /etc/luna/site.local.env"
  else
    log "Branch $BRANCH statt main: /etc/luna/site.local.env"
  fi
  {
    echo "# Von scripts/rebuild.sh geschrieben: Testmaschine (docs/vm-test.md) oder Branch vor dem Release"
    echo "ARGO_REVISION=$BRANCH"
    [ -z "$TEST_LAN$TEST_BACKUP_ROOT" ] || echo "TAILSCALE_EPHEMERAL=true"
    [ -z "$TEST_LAN" ] || echo "SITE_LAN=$TEST_LAN"
    [ -z "$TEST_BACKUP_ROOT" ] || echo "BACKUP_ROOT=$TEST_BACKUP_ROOT"
  } | on_pi 'install -d -m 0755 /etc/luna && cat > /etc/luna/site.local.env && chmod 0644 /etc/luna/site.local.env && sed "s/^/    /" /etc/luna/site.local.env'
else
  on_pi 'rm -f /etc/luna/site.local.env'
fi

# ── Bootstrap ────────────────────────────────────────────────────────────────
log "Bootstrap starten (Dienst $UNIT)$([ ${#RUN_ARGS[@]} -gt 0 ] && echo ', danach Restore')"
on_pi bash -s -- "$UNIT" ${RUN_ARGS[@]+"${RUN_ARGS[@]}"} <<'EOF'
set -euo pipefail
unit=$1
shift
# Ein früherer Lauf bleibt als "exited" oder "failed" stehen (RemainAfterExit)
systemctl stop "$unit" >/dev/null 2>&1 || true
systemctl reset-failed "$unit" >/dev/null 2>&1 || true
systemd-run --quiet --unit="$unit" --description="Luna: Neuaufbau (rebuild-run.sh)" \
  -p Type=exec -p RemainAfterExit=yes --setenv=HOME=/root \
  /home/aaron/luna-sovereign-mesh/host/scripts/rebuild-run.sh "$@"
EOF
echo "    Bricht die Verbindung ab, läuft er weiter. Wieder anhängen: scripts/rebuild.sh $TARGET --follow"
echo "    Hält er beim Tailscale-Login an: den angezeigten Link im Browser öffnen."
echo "    Hält er beim Tailnet-Namen an: den Pi in der Admin-Konsole umbenennen, wie angezeigt."
follow
