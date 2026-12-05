#!/usr/bin/env bash
# make-cloud-init.sh – erzeugt die cloud-init-Datei (user-data) für den ersten
# Start eines frisch geflashten Pi (docs/v2-plan.md, W5; ADR 0003).
#
#   scripts/make-cloud-init.sh > user-data              Hostname aus config/site.env
#   scripts/make-cloud-init.sh luna-test > user-data    anderer Hostname, z. B. für den VM-Test
#
# Die Datei kommt nach dem Flashen auf die Boot-Partition (system-boot/user-data)
# und ersetzt die dort mitgelieferte. Sie wird nicht eingecheckt: Schlüssel und
# SSH-Härtung kommen bei jedem Aufruf frisch aus dem Repo, nichts liegt doppelt.
#
# Der erste Start richtet nur SSH ein und wartet dann auf den Befehl vom Laptop:
#   - root und das Konto des Betreibers nehmen nur die YubiKey-Schlüssel aus keys/ssh/
#   - host/ssh/10-hardening.conf gilt ab dem ersten Start
#   - kein Standardbenutzer "ubuntu", kein Passwort-Login, das Betreiberkonto hat
#     kein Passwort (das Konsolen-Passwort setzt der Betreiber später selbst)
#   - Sicherheitsupdates einmal beim ersten Start
# Enthält nur öffentliche Schlüssel und keine Geheimnisse.
set -euo pipefail

REPO=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)
# shellcheck source-path=SCRIPTDIR source=../config/site.env
. "$REPO/config/site.env"

OPERATOR=aaron   # die Host-Skripte setzen /home/aaron voraus (Backup-Cronjob u. a.)
HOSTNAME_NEW=${1:-$SITE_HOSTNAME}
KEYS=("$REPO"/keys/ssh/*.pub)
HARDENING="$REPO/host/ssh/10-hardening.conf"

die() { printf 'FEHLER: %s\n' "$*" >&2; exit 1; }

[[ "$HOSTNAME_NEW" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] \
  || die "ungültiger Hostname: $HOSTNAME_NEW (nur a-z, 0-9 und -)"
[ -e "${KEYS[0]}" ] || die "keine Schlüssel unter keys/ssh/"
[ -f "$HARDENING" ] || die "$HARDENING fehlt"
for k in "${KEYS[@]}"; do
  # sshd nimmt ohnehin nur sk-ssh-ed25519 an (10-hardening.conf); ein anderer
  # Schlüssel wäre ein Fehler im Repo und würde beim Anmelden nur scheitern
  [[ "$(cut -d' ' -f1 "$k")" == sk-ssh-ed25519@openssh.com ]] \
    || die "$k ist kein sk-ssh-ed25519-Schlüssel"
  [ "$(grep -c . "$k")" -eq 1 ] || die "$k muss genau eine Zeile enthalten"
done

indent() { sed "s/^/$1/"; }   # $1=Einrückung; Datei auf stdin
commit=$(git -C "$REPO" rev-parse --short HEAD 2>/dev/null || echo unbekannt)

cat <<EOF
#cloud-config
# Erzeugt von scripts/make-cloud-init.sh (Commit $commit). Nicht von Hand ändern,
# sondern neu erzeugen.

hostname: $HOSTNAME_NEW
preserve_hostname: false
timezone: Europe/Berlin

# Ohne disable_root: false schreibt cloud-init vor jeden root-Schlüssel einen
# Befehl, der die Anmeldung sofort wieder beendet.
disable_root: false
ssh_pwauth: false
ssh_deletekeys: true

# Nur dieses Konto; ohne "default" gibt es keinen Benutzer "ubuntu".
users:
  - name: $OPERATOR
    shell: /bin/bash
    groups: [sudo]
    lock_passwd: true
    ssh_authorized_keys:
EOF
for k in "${KEYS[@]}"; do printf '      - %s\n' "$(cat "$k")"; done

cat <<EOF

write_files:
  - path: /root/.ssh/authorized_keys
    owner: root:root
    permissions: '0600'
    content: |
EOF
cat "${KEYS[@]}" | indent '      '
cat <<EOF
  - path: /etc/ssh/sshd_config.d/10-hardening.conf
    owner: root:root
    permissions: '0644'
    content: |
EOF
indent '      ' < "$HARDENING"
cat <<'EOF'

# /root/.ssh legt write_files mit 0755 an; sshd akzeptiert das, enger ist sauberer
runcmd:
  - [chmod, '0700', /root/.ssh]

package_update: true
package_upgrade: true

final_message: "cloud-init fertig nach $UPTIME s. Wartet auf den Neuaufbau vom Laptop (docs/disaster-recovery.md)."
EOF
