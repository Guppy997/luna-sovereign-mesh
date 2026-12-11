#!/usr/bin/env bash
# rebuild-run.sh – der Teil des Neuaufbaus, der auf dem Pi läuft (docs/v2-plan.md, W5).
# scripts/rebuild.sh startet es als Dienst luna-bootstrap, nicht von Hand aufrufen:
#
#   rebuild-run.sh              bootstrap.sh, warten bis alle Argo-Apps grün sind, ntfy
#   rebuild-run.sh --restore    danach auch restore.sh latest, zweite Nachricht
#
# Exit-Code: 0 nur, wenn bootstrap.sh durchlief, alle Argo-Apps grün sind und (mit
# --restore) das Restore vollständig war.
#
# Nebenher misst der Dienst luna-measure den Knoten (rollout-measure.sh, ADR 0005);
# die Auswertung steht am Ende in der Ausgabe und in der ntfy-Nachricht.
#
# Das Restore läuft nur mit --restore: Es löscht die Datenbanken und spielt den
# Stand der letzten Nacht ein. Auf einem laufenden Pi wären die Daten seitdem weg.
set -uo pipefail

REPO=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../.." && pwd)
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
# shellcheck source-path=SCRIPTDIR source=../../config/site.env
. "$REPO/config/site.env"
WAIT_APPS_MIN=${REBUILD_WAIT_MIN:-20}   # Minuten, bis alle Argo-Apps grün sein sollen

RESTORE=0
case "${1:-}" in
  "") ;;
  --restore) RESTORE=1 ;;
  *) echo "Unbekannte Option: $1 (erlaubt: --restore)" >&2; exit 2 ;;
esac

log() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }

# ntfy läuft im Cluster; es kann gerade erst starten, deshalb mehrere Versuche.
# Scheitert es ganz, steht die Nachricht wenigstens im Journal.
notify() {  # $1=Titel $2=Tags $3=Priorität $4=Text [$5=Versuche, Standard 6]
  local i
  for ((i = 1; i <= ${5:-6}; i++)); do
    printf '%b' "$4" | curl -sf --max-time 15 \
      -H "Title: $1" -H "Tags: $2" -H "Priority: $3" \
      --data-binary @- "$NTFY_URL" >/dev/null && { echo "    ntfy: $1"; return 0; }
    [ "$i" -lt "${5:-6}" ] && sleep 20
  done
  printf '    ntfy nicht erreichbar. Nachricht: %s\n%b\n' "$1" "$4"
}

# Setzt $bad (Argo-Apps, die nicht Synced/Healthy sind, je Zeile "name: sync/health";
# leer = alle grün) und $total. Antwortet der API-Server nicht, bleibt $total beim
# letzten bekannten Wert: Sonst hieße es bei einem überlasteten Knoten "13 von 0".
NO_API="Argo CD nicht erreichbar"
total=0
check_apps() {
  local json
  if ! json=$(kubectl -n argocd get applications.argoproj.io -o json 2>/dev/null); then
    bad=$NO_API
    return
  fi
  total=$(jq '.items | length' <<<"$json")
  bad=$(jq -r '.items[] | select(.status.sync.status != "Synced" or .status.health.status != "Healthy")
               | "\(.metadata.name | sub("^luna-sovereign-mesh-"; "")): \(.status.sync.status)/\(.status.health.status)"' <<<"$json")
  [ "$total" -gt 0 ] || bad="keine Argo-Apps gefunden"
}

start=$(date +%s)
minutes() { echo $(( ($(date +%s) - start) / 60 )); }

# ── Messung starten ──────────────────────────────────────────────────────────
# Eigener Dienst, damit sie weiterläuft, wenn dieses Skript endet oder abbricht.
# Scheitert der Start, läuft der Neuaufbau trotzdem.
MEASURE="$REPO/host/scripts/rollout-measure.sh"
systemctl stop luna-measure >/dev/null 2>&1
systemctl reset-failed luna-measure >/dev/null 2>&1
systemd-run --quiet --collect --unit=luna-measure \
    --description="Luna: Messung beim Ausrollen" "$MEASURE" run \
  || echo "    Messung nicht gestartet (luna-measure)"

measure_report() {  # gibt die Auswertung aus, setzt $verdict für die ntfy-Nachricht
  local out
  log "Messung (rollout-measure.sh report)"
  if out=$("$MEASURE" report 2>&1); then verdict='\nMessung: bestanden'; else verdict='\nMessung: NICHT bestanden (rollout-measure.sh report)'; fi
  printf '%s\n' "$out"
}

# ── Bootstrap ────────────────────────────────────────────────────────────────
if ! "$REPO/bootstrap.sh"; then
  # ntfy läuft dann womöglich noch gar nicht; der Laptop zeigt den Fehler ohnehin
  notify "Neuaufbau fehlgeschlagen" "x" "high" \
    "bootstrap.sh ist nach $(minutes) min abgebrochen.\nAusgabe: journalctl -u luna-bootstrap, neu starten: scripts/rebuild.sh <pi>" 1
  measure_report
  exit 1
fi

# ── Warten, bis alles grün ist ───────────────────────────────────────────────
log "Warten, bis alle Argo-Apps Synced/Healthy sind (max. $WAIT_APPS_MIN min)"
deadline=$(( $(date +%s) + WAIT_APPS_MIN * 60 ))
last=0
while :; do
  check_apps
  [ -z "$bad" ] && break
  [ "$(date +%s)" -ge "$deadline" ] && break
  if [ $(( $(date +%s) - last )) -ge 120 ]; then
    printf '    noch nicht grün: %s\n' "$(echo "$bad" | cut -d: -f1 | paste -sd, - | sed 's/,/, /g')"
    last=$(date +%s)
  fi
  sleep 20
done
measure_report
# Nachrichtentext mit \n; notify() gibt ihn mit printf %b aus
if [ "$RESTORE" = 1 ]; then
  next='\nJetzt läuft das Restore; Apps, die nicht bereit werden, überspringt es.'
else
  next='\nDaten zurückspielen: restore.sh latest (docs/disaster-recovery.md)'
fi
# Exit-Code 1, wenn nicht alles grün ist: scripts/rebuild.sh meldet dann
# "mit Fehler beendet" statt "Neuaufbau fertig". Die Messung ändert ihn nicht.
apps_rc=0
if [ -z "$bad" ]; then
  echo "    alle $total grün"
  notify "Neuaufbau: alles läuft" "white_check_mark" "default" \
    "Nach $(minutes) min sind alle $total Argo-Apps grün.$verdict$next"
else
  apps_rc=1
  if [ "$bad" = "$NO_API" ] || [ "$total" -eq 0 ]; then
    title="Neuaufbau: $bad"
  else
    title="Neuaufbau: $(echo "$bad" | wc -l | tr -d ' ') von $total Apps nicht grün"
  fi
  printf '    nach %s min noch nicht grün:\n%s\n' "$WAIT_APPS_MIN" "$bad"
  notify "$title" "warning" "high" \
    "Nach $(minutes) min noch offen:\n$bad$verdict$next"
fi

[ "$RESTORE" = 1 ] || exit "$apps_rc"

# ── Restore ──────────────────────────────────────────────────────────────────
log "Restore (latest)"
out=$(mktemp)
"$REPO/restore.sh" latest 2>&1 | tee "$out"
rc=${PIPESTATUS[0]}
skipped=$(sed -E 's/\x1b\[[0-9;]*m//g' "$out" | sed -n 's/^==> Fertig, aber nicht zurückgespielt: //p')
backup=$(sed -E 's/\x1b\[[0-9;]*m//g' "$out" | sed -n 's/^==> Backup //p' | head -1)
rm -f "$out"
if [ "$rc" -eq 0 ]; then
  notify "Restore fertig" "white_check_mark" "default" \
    "Backup ${backup:-?} ist zurückgespielt, nach insgesamt $(minutes) min.\nVaultwarden: überall neu anmelden (alte Sitzungen sind beendet)."
else
  notify "Restore unvollständig" "warning" "high" \
    "Backup ${backup:-?}. Nicht zurückgespielt: ${skipped:-unbekannt (Abbruch)}\nAusgabe: journalctl -u luna-bootstrap\nWiederholen als root: restore.sh latest ${skipped}"
fi
[ "$rc" -ne 0 ] || rc=$apps_rc
exit "$rc"
