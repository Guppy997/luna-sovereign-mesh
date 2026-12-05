#!/usr/bin/env bash
# updates.sh – richtet die Update-Automatik des Hosts ein (docs/operations.md,
# "Updates run on their own"). Idempotent. bootstrap.sh ruft es aus
# configure_host auf; nach Änderungen an Units oder Timern reicht:
#
#   ~/luna-sovereign-mesh/host/updates.sh
#
# Als root ausführen. Die Units selbst laufen zum Teil als aaron (User= in der Unit).
set -euo pipefail

HOST=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")" && pwd)
OPERATOR=aaron
[ "$(id -u)" -eq 0 ] || { echo "Bitte als root ausführen" >&2; exit 1; }

# Renovate läuft als GitHub-App, nicht mehr auf dem Pi (ADR 0004).

# unattended-upgrades nachts 02:15 statt morgens
install -D -m 0644 "$HOST/systemd/apt-daily-upgrade.timer.d/10-nachts.conf" \
  /etc/systemd/system/apt-daily-upgrade.timer.d/10-nachts.conf

# Repo-Abgleich 04:15, Neustart So 04:30 nur bei Bedarf, Boot- und Wochenbericht,
# Lebenszeichen stündlich. Die Units starten die Skripte direkt aus dem Klon,
# repo-sync zieht ihn jede Nacht nach. Die Apps rollt Argo CD aus.
for unit in repo-sync.service repo-sync.timer reboot-if-required.service \
            reboot-if-required.timer boot-report.service weekly-report.service \
            weekly-report.timer pi-heartbeat.service pi-heartbeat.timer; do
  install -m 0644 "$HOST/systemd/$unit" "/etc/systemd/system/$unit"
done
systemctl daemon-reload
# Neustart, damit der laufende Timer das neue OnCalendar sicher übernimmt
systemctl restart apt-daily-upgrade.timer
systemctl enable --now repo-sync.timer reboot-if-required.timer \
  weekly-report.timer pi-heartbeat.timer >/dev/null 2>&1
systemctl enable boot-report.service >/dev/null 2>&1   # läuft ab dem nächsten Boot
echo "ok: Updates nachts, Repo-Abgleich, Sonntags-Neustart, Berichte, Lebenszeichen"

# Die Ping-URL liest heartbeat.sh als aaron
cfg=/home/$OPERATOR/.config
install -d -o "$OPERATOR" -g "$OPERATOR" -m 0700 "$cfg" "$cfg/pi-maintenance"
[ -s "$cfg/pi-maintenance/heartbeat-url" ] \
  || echo "Hinweis: Der externe Wächter hat noch keine Ping-URL (docs/operations.md, \"External watchdog\")"

systemctl list-timers --no-pager apt-daily-upgrade.timer repo-sync.timer \
  reboot-if-required.timer weekly-report.timer pi-heartbeat.timer
