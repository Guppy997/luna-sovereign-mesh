#!/usr/bin/env bash
# Zieht den Klon von luna-sovereign-mesh auf dem Pi jede Nacht auf origin/main
# nach. Die Host-Skripte und systemd-Units laufen direkt aus diesem Klon; ohne
# Abgleich liefen nach einem Merge weiter die alten Fassungen. Früher Teil von
# pi-autodeploy, das mit Docker weggefallen ist (ADR 0004): die Apps selbst
# rollt Argo CD aus.
#
# Nur Fast-Forward und nur, wenn der Klon sauber auf main steht: lokale Arbeit
# wird nie überschrieben. Das Repo ist öffentlich, es braucht keine Zugangsdaten.
# Die Zeile "SYNC alt → neu" liest weekly-report.sh aus dem Journal.
#
#   host/scripts/repo-sync.sh [--dry-run]
set -uo pipefail

MESH_DIR=$(cd "$(dirname "$(readlink -f "$0")")/../.." && pwd)
# shellcheck source-path=SCRIPTDIR source=../../config/site.env
. "$MESH_DIR/config/site.env"
DRY_RUN=0
[ "${1:-}" = --dry-run ] && DRY_RUN=1

notify() {  # $1=Titel $2=Text
  [ "$DRY_RUN" = 1 ] && { echo "ntfy: $1 | $2"; return 0; }
  printf '%b' "$2" | curl -sf --max-time 15 -H "Title: $1" -H "Tags: warning" \
    --data-binary @- "$NTFY_URL" >/dev/null || true
}

git_m() { git -C "$MESH_DIR" "$@"; }

branch=$(git_m rev-parse --abbrev-ref HEAD)
if [ "$branch" != main ]; then
  echo "SKIP: Branch $branch statt main"
  notify "Repo-Sync übersprungen" "Der Klon auf dem Pi steht auf $branch statt main."
  exit 0
fi
if [ -n "$(git_m status --porcelain --untracked-files=no)" ]; then
  echo "SKIP: uncommittete Änderungen"
  notify "Repo-Sync übersprungen" "Im Klon auf dem Pi gibt es uncommittete Änderungen:\n$(git_m status --short --untracked-files=no | head -5)"
  exit 0
fi
if ! git_m -c credential.helper= fetch -q origin main; then
  echo "SKIP: git fetch fehlgeschlagen"
  notify "Repo-Sync fehlgeschlagen" "git fetch von GitHub hat nicht geklappt."
  exit 1
fi

old=$(git_m rev-parse HEAD)
new=$(git_m rev-parse origin/main)
[ "$old" = "$new" ] && { echo "aktuell (${old:0:7})"; exit 0; }
if ! git_m merge-base --is-ancestor "$old" "$new"; then
  echo "SKIP: lokale Commits, die nicht auf GitHub sind"
  notify "Repo-Sync übersprungen" "Der Klon auf dem Pi hat Commits, die nicht auf GitHub sind. Erst pushen."
  exit 0
fi
if [ "$DRY_RUN" = 1 ]; then
  echo "würde: ${old:0:7} → ${new:0:7}"
else
  git_m merge -q --ff-only "$new"
  echo "SYNC ${old:0:7} → ${new:0:7}"
fi
