#!/usr/bin/env bash
# Wochenbericht per ntfy, sonntags 18:00: alles rund um Updates in einer
# Nachricht. Den Zustand des Clusters meldet schon der tägliche Health-Digest
# (07:00, clusters/dev/apps/automation), hier steht nur, was dort fehlt:
#   - offene PRs der öffentlichen eigenen Repos (auch Dependabot bei
#     Wedding-Kids-PWA) und Majors, die im Dependency Dashboard auf ein Häkchen
#     warten. Anonym über die Such-API: keine GitHub-Zugangsdaten auf dem Pi,
#     private Repos sieht der Bericht deshalb nicht (Renovate meldet sich dort
#     als GitHub-App selbst)
#   - ob repo-sync den Klon nachgezogen oder übersprungen hat
#   - ausstehender Neustart, apt-Updates (Renovate läuft als GitHub-App, seine
#     PRs stehen oben bei den offenen PRs)
#   - Backup, Platte, RAM, Ablauf des Tailscale-Keys, externer Wächter
#
#   --print  nur ausgeben, nicht senden
set -uo pipefail

# shellcheck source=../../config/site.env
. "$(dirname "$(readlink -f "$0")")/../../config/site.env"
USERS=""; for o in $GITHUB_OWNERS; do USERS+=" user:$o"; done
PRINT=0
[ "${1:-}" = "--print" ] && PRINT=1

todo=()   # braucht Aaron
info=()   # nur zur Kenntnis
now=$(date +%s)

# ── GitHub ───────────────────────────────────────────────────────────────────
# Ohne Token: 10 Suchanfragen pro Minute, hier sind es zwei pro Woche
gh_search() {  # $1=Suchanfrage → JSON-Liste der Treffer
  curl -sfG --max-time 20 -H 'Accept: application/vnd.github+json' \
    --data-urlencode "q=$1$USERS" --data-urlencode per_page=100 \
    https://api.github.com/search/issues | jq -e '.items'
}

if prs=$(gh_search "is:pr is:open archived:false" 2>/dev/null); then
  # PRs, die älter als 3 Tage sind: Renovate-Automerge hätte sie sonst längst erledigt
  stale=$(jq -r --argjson now "$now" '.[]
    | select(($now - (.created_at | fromdateiso8601)) > 3*86400)
    | "\(.repository_url | split("/") | last)#\(.number) \(.title[0:70])"' <<<"$prs")
  total=$(jq length <<<"$prs")
  [ -n "$stale" ] && todo+=("PRs, die seit über 3 Tagen offen sind:\n$(sed 's/^/• /' <<<"$stale")")
  [ "$total" -gt 0 ] && [ -z "$stale" ] && info+=("$total offene PRs, alle jünger als 3 Tage")
else
  todo+=("GitHub nicht erreichbar (Such-API)")
fi

if dash=$(gh_search 'is:issue is:open archived:false in:title "Dependency Dashboard"' 2>/dev/null); then
  majors=$(jq -r '.[] | ((.body // "") | [scan("- \\[ \\] <!-- approve-branch=")] | length) as $n
                  | select($n > 0) | "\(.repository_url | split("/") | last): \($n)"' <<<"$dash")
  [ -n "$majors" ] && info+=("Majors warten auf ein Häkchen im Dependency Dashboard:\n$(sed 's/^/• /' <<<"$majors")")
fi

# ── Pi: Repo-Abgleich, Pakete ────────────────────────────────────────────────
syncs=$(journalctl -u repo-sync --since "-7 days" -o cat --no-pager 2>/dev/null \
  | grep -E '^(SYNC|SKIP)' | sort | uniq -c | sed -E 's/^ *1 //; s/^ *([0-9]+) (.*)/\2 (\1×)/')
if grep -qE '^SKIP' <<<"$syncs"; then
  todo+=("repo-sync:\n$(sed 's/^/• /' <<<"$syncs")")
elif [ -n "$syncs" ]; then
  info+=("Repo nachgezogen:\n$(sed 's/^/• /' <<<"$syncs")")
fi

[ -f /var/run/reboot-required ] && info+=("Neustart steht an (So 04:30 automatisch): $(sort -u /var/run/reboot-required.pkgs 2>/dev/null | tr '\n' ' ')")
upgradable=$(apt list --upgradable 2>/dev/null | tail -n +2 | cut -d/ -f1 | tr '\n' ' ')
[ -n "$upgradable" ] && info+=("apt-Updates ausstehend: $upgradable")

# ── Backup, Ressourcen, Tailscale ────────────────────────────────────────────
newest=$(ls -1d /mnt/backup/20*/ 2>/dev/null | tail -1)
if [ -z "$newest" ]; then
  todo+=("Kein Backup unter /mnt/backup (Stick gemountet?)")
else
  age=$(( (now - $(date -d "$(basename "$newest")" +%s)) / 86400 ))
  [ "$age" -gt 1 ] && todo+=("Letztes Backup ist $age Tage alt ($(basename "$newest"))")
fi

# Zweite Kopie auf der Platte am Laptop (scripts/backup-copy.sh schreibt die Markierung)
copy="$HOME/.config/pi-maintenance/backup-copy"
if [ ! -s "$copy" ]; then
  todo+=("Noch keine zweite Kopie der Backups: Platte am Laptop anstecken, scripts/backup-copy.sh <pi> /Volumes/<platte>")
else
  copied=$(cut -d' ' -f1 "$copy")
  cage=$(( (now - $(date -d "$copied" +%s)) / 86400 ))
  [ "$cage" -gt 14 ] && todo+=("Letzte zweite Kopie der Backups ist $cage Tage alt ($copied): scripts/backup-copy.sh <pi> /Volumes/<platte>")
fi

disk=$(df --output=pcent / | tail -1 | tr -dc '0-9')
[ "$disk" -ge 85 ] && todo+=("Platte zu ${disk}% voll")
mem=$(free -m | awk '/^Mem:/ {print $7}')
info+=("Platte ${disk}% belegt, ${mem} MB RAM frei")

expiry=$(tailscale status --json 2>/dev/null | jq -r '.Self.KeyExpiry // empty')
if [ -n "$expiry" ]; then
  days=$(( ($(date -d "$expiry" +%s) - now) / 86400 ))
  [ "$days" -lt 30 ] && todo+=("Tailscale-Key des Pi läuft in $days Tagen ab: Admin-Console → Machines → Disable key expiry")
fi

if [ ! -s "$HOME/.config/pi-maintenance/heartbeat-url" ]; then
  todo+=("Externer Wächter hat keine Ping-URL: ohne ihn fällt ein Ausfall des Pi niemandem auf (docs/operations.md, External watchdog)")
elif systemctl -q is-failed pi-heartbeat.service; then
  todo+=("Lebenszeichen an den externen Wächter schlägt fehl: journalctl -u pi-heartbeat")
fi

# ── Senden ───────────────────────────────────────────────────────────────────
if [ ${#todo[@]} -eq 0 ]; then
  title="Wochenbericht: nichts zu tun"; tags="white_check_mark"; prio="low"
else
  title="Wochenbericht: ${#todo[@]} Punkt(e) für dich"; tags="clipboard"; prio="default"
fi
body=""
for t in "${todo[@]}"; do body+="$t\n\n"; done
[ ${#info[@]} -gt 0 ] && body+="Zur Info:\n"
for i in "${info[@]}"; do body+="$i\n"; done

if [ "$PRINT" = 1 ]; then
  printf '%s\n\n%b' "$title" "$body"
  exit 0
fi
printf '%b' "$body" | curl -sf --max-time 15 \
  -H "Title: $title" -H "Tags: $tags" -H "Priority: $prio" \
  --data-binary @- "$NTFY_URL" >/dev/null
