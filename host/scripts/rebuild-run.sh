#!/usr/bin/env bash
# rebuild-run.sh – der Teil des Neuaufbaus, der auf dem Pi läuft (docs/v2-plan.md, W5).
# scripts/rebuild.sh startet es als Dienst luna-bootstrap, nicht von Hand aufrufen:
#
#   rebuild-run.sh              bootstrap.sh, warten bis alle Argo-Apps grün sind, ntfy
#   rebuild-run.sh --restore    danach auch restore.sh latest, zweite Nachricht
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

# Argo-Apps, die nicht Synced/Healthy sind, je Zeile "name: sync/health"
apps_not_green() {
  kubectl -n argocd get applications.argoproj.io -o json 2>/dev/null \
    | jq -r '.items[] | select(.status.sync.status != "Synced" or .status.health.status != "Healthy")
             | "\(.metadata.name | sub("^luna-sovereign-mesh-"; "")): \(.status.sync.status)/\(.status.health.status)"' \
    || echo "Argo CD nicht erreichbar"
}

start=$(date +%s)
minutes() { echo $(( ($(date +%s) - start) / 60 )); }

# ── Bootstrap ────────────────────────────────────────────────────────────────
if ! "$REPO/bootstrap.sh"; then
  # ntfy läuft dann womöglich noch gar nicht; der Laptop zeigt den Fehler ohnehin
  notify "Neuaufbau fehlgeschlagen" "x" "high" \
    "bootstrap.sh ist nach $(minutes) min abgebrochen.\nAusgabe: journalctl -u luna-bootstrap, neu starten: scripts/rebuild.sh <pi>" 1
  exit 1
fi

# ── Warten, bis alles grün ist ───────────────────────────────────────────────
log "Warten, bis alle Argo-Apps Synced/Healthy sind (max. $WAIT_APPS_MIN min)"
deadline=$(( $(date +%s) + WAIT_APPS_MIN * 60 ))
last=0
while :; do
  bad=$(apps_not_green)
  [ -z "$bad" ] && break
  [ "$(date +%s)" -ge "$deadline" ] && break
  if [ $(( $(date +%s) - last )) -ge 120 ]; then
    printf '    noch nicht grün: %s\n' "$(echo "$bad" | cut -d: -f1 | paste -sd, - | sed 's/,/, /g')"
    last=$(date +%s)
  fi
  sleep 20
done
total=$(kubectl -n argocd get applications.argoproj.io --no-headers 2>/dev/null | wc -l | tr -d ' ')
# Nachrichtentext mit \n; notify() gibt ihn mit printf %b aus
if [ "$RESTORE" = 1 ]; then
  next='\nJetzt läuft das Restore; Apps, die nicht bereit werden, überspringt es.'
else
  next='\nDaten zurückspielen: restore.sh latest (docs/disaster-recovery.md)'
fi
if [ -z "$bad" ]; then
  echo "    alle $total grün"
  notify "Neuaufbau: alles läuft" "white_check_mark" "default" \
    "Nach $(minutes) min sind alle $total Argo-Apps grün.$next"
else
  n=$(echo "$bad" | wc -l | tr -d ' ')
  printf '    nach %s min noch nicht grün:\n%s\n' "$WAIT_APPS_MIN" "$bad"
  notify "Neuaufbau: $n von $total Apps nicht grün" "warning" "high" \
    "Nach $(minutes) min noch offen:\n$bad$next"
fi

[ "$RESTORE" = 1 ] || exit 0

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
exit "$rc"
