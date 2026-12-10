#!/usr/bin/env bash
# Startet den Pi sonntags neu, wenn ein Update das verlangt (Kernel, libc …).
#
# unattended-upgrades installiert Kernel-Updates, wirksam werden sie aber erst
# nach einem Neustart. Dessen eigenes Automatic-Reboot würde an jedem Tag neu
# starten; hier passiert es nur über den Timer So 04:30 und erst, wenn
# repo-sync und apt fertig sind. Nach dem Boot meldet boot-report.sh, ob
# alles wieder läuft. Alles ist dabei 3–5 min weg, auch der Exit-Node.
#
#   --dry-run  nur prüfen und anzeigen
set -euo pipefail

# shellcheck source=../../config/site.env
. "$(dirname "$(readlink -f "$0")")/../../config/site.env"
MARKER=/var/lib/pi-maintenance/reboot-planned
DRY_RUN=0
[ "${1:-}" = "--dry-run" ] && DRY_RUN=1

notify() {  # $1=title $2=tags $3=priority $4=body
  [ "$DRY_RUN" = 1 ] && { echo "ntfy: $1 | $4"; return 0; }
  printf '%b' "$4" | curl -sf --max-time 15 \
    -H "Title: $1" -H "Tags: $2" -H "Priority: $3" \
    --data-binary @- "$NTFY_URL" >/dev/null || true
}

if [ ! -f /var/run/reboot-required ]; then
  echo "Kein Neustart nötig"
  exit 0
fi
pkgs=$(sort -u /var/run/reboot-required.pkgs 2>/dev/null | tr '\n' ' ')

# Nicht mitten in einen Deploy oder ein Paket-Update hinein neu starten.
# Beide Units sind oneshot: solange sie laufen, heißen sie "activating", und
# systemctl is-active --quiet meldet dann Fehler (wie apt_busy in bootstrap.sh).
busy() {
  local states
  states=$(systemctl is-active repo-sync.service apt-daily-upgrade.service 2>/dev/null || true)
  grep -qxE 'active|activating|deactivating|reloading' <<<"$states"
}
for _ in $(seq 1 60); do
  busy || break
  sleep 30
done
if busy; then
  notify "Neustart verschoben" "warning" "default" "repo-sync oder apt läuft seit 30 min. Nächster Versuch nächsten Sonntag, oder von Hand: sudo reboot"
  exit 0
fi

notify "Pi startet neu" "arrows_counterclockwise" "low" "Für: ${pkgs:-unbekannt}\nIn ein paar Minuten kommt der Bericht nach dem Boot."
if [ "$DRY_RUN" = 1 ]; then
  echo "würde neu starten (für: ${pkgs:-unbekannt})"
  exit 0
fi
mkdir -p "$(dirname "$MARKER")"
date -Iseconds >"$MARKER"
sleep 5   # ntfy-Meldung rausgehen lassen
systemctl reboot
