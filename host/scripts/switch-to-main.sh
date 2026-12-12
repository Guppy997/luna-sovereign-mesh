#!/usr/bin/env bash
# Stellt den Pi nach dem Release von v2 auf main um (docs/v2-plan.md, 6.3). Auf dem
# Pi als root, nachdem v2 in main gemergt ist:
#
#   /home/aaron/luna-sovereign-mesh/host/scripts/switch-to-main.sh --check   nur prüfen
#   /home/aaron/luna-sovereign-mesh/host/scripts/switch-to-main.sh
#
# Bis zum Release folgt Argo CD dem Branch v2: /etc/luna/site.local.env setzt
# ARGO_REVISION=v2 (von scripts/rebuild.sh geschrieben), die ApplicationSets und die
# eigenen Apps zeigen auf v2, und der Klon steht auf v2, den repo-sync auslässt.
#
#   1. prüfen, dass main alles enthält, was auf dem Pi läuft, und origin/v2 ganz
#   2. /etc/luna/site.local.env entfernen, wenn dort nur ARGO_REVISION steht
#      (eine Testmaschine wird nie umgestellt)
#   3. den Klon auf main stellen
#   4. die OIDC-Secrets für Argo CD und Grafana aus SOPS einspielen
#   5. argo-upgrade.sh: kubara rendert Argo CD neu, mit dem Login über Pocket ID und
#      den ApplicationSets auf main (fragt vorher nach)
#   6. die eigenen Apps aus clusters/dev/apps.enabled neu einspielen (wie bootstrap.sh,
#      nicht jede Datei: monitoring-alerts bleibt aus); ihre Dateien zeigen auf main
#   7. warten, bis alles Synced/Healthy ist, und prüfen, dass nichts mehr auf v2 steht
#
# Jeder Schritt lässt sich wiederholen: Bricht etwas ab, das Skript noch einmal starten.
# --check ändert nichts (nur git fetch) und meldet alle Hindernisse auf einmal.
# Gibt keine Secret-Werte aus: sops schreibt direkt in kubectl.
set -Eeuo pipefail

REPO=$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../.." && pwd)
OPERATOR=aaron
LOCAL_ENV=/etc/luna/site.local.env
APPS_FILE="$REPO/clusters/dev/apps.enabled"
OIDC_SECRETS=(external-secrets-argocd-oidc.yaml external-secrets-grafana-oidc.yaml)
REPO_URL=https://github.com/Guppy997/luna-sovereign-mesh.git
export SOPS_AGE_KEY_FILE=/root/.config/sops/age/keys.txt
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
CHECK=0
PROBLEMS=0

log()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
ok()   { printf '    ok: %s\n' "$*"; }
warn() { printf '    \033[33mHINWEIS:\033[0m %s\n' "$*"; }
die()  { printf '\033[31mFEHLER:\033[0m %s\n' "$*" >&2; exit 1; }
trap 'die "Abbruch in Zeile $LINENO (exit $?)"' ERR
# Im --check sammeln statt abbrechen, damit alle Hindernisse auf einmal zu sehen sind
fail() {
  if [ "$CHECK" = 1 ]; then printf '    \033[31mHINDERNIS:\033[0m %s\n' "$*"; PROBLEMS=1; else die "$*"; fi
}
# Der Klon gehört aaron; git läuft deshalb als aaron (wie in argo-upgrade.sh)
git_op() { runuser -u "$OPERATOR" -- git -C "$REPO" "$@"; }

# none | branch (nur ARGO_REVISION) | test (weitere Einträge: Testmaschine)
local_env_state() {
  [ -e "$LOCAL_ENV" ] || { echo none; return; }
  local lines
  lines=$(grep -vE '^[[:space:]]*(#|$)' "$LOCAL_ENV" || true)
  if [ -n "$(grep -vE '^ARGO_REVISION=[A-Za-z0-9._/-]+$' <<<"$lines" || true)" ]; then
    echo test
  else
    echo branch
  fi
}

# Revisionen aller Quellen, die auf dieses Repo zeigen: "Name Revision" je Zeile
revisions() {  # $1 = applicationsets | applications
  # Only .spec: .status keeps the sources of earlier syncs (history), which still name v2 after the switch.
  kubectl -n argocd get "$1" -o json | jq -r --arg url "$REPO_URL" '.items[]
    | .metadata.name as $n
    | [.spec | .. | objects | select(.repoURL? == $url) | (.targetRevision // .revision // "HEAD")]
    | unique[] | "\($n) \(.)"'
}

check_merged() {
  log "Ist v2 in main?"
  git_op fetch -q origin
  local head
  head=$(git_op rev-parse --short HEAD)
  if git_op merge-base --is-ancestor HEAD origin/main; then
    ok "main enthält den Stand des Klons ($head)"
  else
    fail "main enthält den Stand des Klons ($head) noch nicht: erst v2 in main mergen (docs/v2-plan.md, 6.3)"
  fi
  if git_op rev-parse -q --verify origin/v2 >/dev/null; then
    if git_op merge-base --is-ancestor origin/v2 origin/main; then
      ok "origin/v2 ist ganz in main"
    else
      fail "origin/v2 hat Commits, die nicht in main sind"
    fi
  fi
}

remove_local_env() {
  log "Branch-Einstellung $LOCAL_ENV"
  case $(local_env_state) in
    none)
      ok "nicht vorhanden: Argo CD folgt laut config/site.env main" ;;
    test)
      fail "$LOCAL_ENV enthält mehr als ARGO_REVISION: eine Testmaschine (docs/vm-test.md), nicht umstellen" ;;
    branch)
      if [ "$CHECK" = 1 ]; then
        ok "würde entfernt ($(grep -E '^ARGO_REVISION=' "$LOCAL_ENV"))"
      else
        rm -f "$LOCAL_ENV"
        ok "entfernt: Argo CD folgt laut config/site.env main"
      fi ;;
  esac
}

clone_to_main() {
  log "Klon auf main"
  local branch
  branch=$(git_op rev-parse --abbrev-ref HEAD)
  [ -z "$(git_op status --porcelain --untracked-files=no)" ] || fail "uncommittete Änderungen im Klon"
  if [ "$CHECK" = 1 ]; then
    ok "steht auf $branch, würde auf main wechseln"
    return 0
  fi
  if [ "$branch" != main ]; then
    if git_op rev-parse -q --verify refs/heads/main >/dev/null; then
      git_op checkout -q main
    else
      git_op checkout -q -b main --track origin/main
    fi
  fi
  git_op merge -q --ff-only origin/main
  ok "$(git_op log -1 --format='%h %s')"
}

apply_oidc_secrets() {
  log "OIDC-Secrets aus SOPS (Argo CD, Grafana)"
  local f before after _
  for f in "${OIDC_SECRETS[@]}"; do
    [ -f "$REPO/clusters/dev/secrets/$f" ] || { fail "$f fehlt"; continue; }
    if [ "$CHECK" = 1 ]; then ok "würde eingespielt: $f"; continue; fi
    sops -d "$REPO/clusters/dev/secrets/$f" | kubectl apply -f - | sed 's/^/    /'
  done
  [ "$CHECK" = 1 ] && return 0
  # Sonst holt External Secrets den Wert erst beim nächsten Abgleich (refreshInterval 5m)
  before=$(kubectl -n argocd get externalsecret argocd-oidc-es -o jsonpath='{.status.refreshTime}' 2>/dev/null || true)
  kubectl -n argocd annotate externalsecret argocd-oidc-es force-sync="$(date +%s)" --overwrite >/dev/null
  for _ in $(seq 1 12); do
    sleep 5
    after=$(kubectl -n argocd get externalsecret argocd-oidc-es -o jsonpath='{.status.refreshTime}' 2>/dev/null || true)
    [ "$after" != "$before" ] && break
  done
  if [ "$after" != "$before" ]; then
    ok "Secret argocd-oidc neu abgeglichen"
  else
    warn "argocd-oidc-es noch nicht neu abgeglichen; spätestens in 5 min (kubectl -n argocd describe externalsecret argocd-oidc-es)"
  fi
}

upgrade_argocd() {
  log "Argo CD neu ausrollen (argo-upgrade.sh)"
  if [ "$CHECK" = 1 ]; then
    ok "würde FORCE=1 host/scripts/argo-upgrade.sh aufrufen (fragt dort vor kubara nach)"
    return 0
  fi
  FORCE=1 bash "$REPO/host/scripts/argo-upgrade.sh"
}

apply_apps() {
  log "Eigene Apps aus clusters/dev/apps.enabled"
  [ -f "$APPS_FILE" ] || { fail "$APPS_FILE fehlt"; return 0; }
  local apps=() a f
  while read -r a; do
    if [ -n "$a" ]; then apps+=("$a"); fi
  done < <(sed -e 's/#.*//' "$APPS_FILE" | tr -s ' \t' '\n')
  for a in "${apps[@]}"; do
    f="$REPO/clusters/dev/apps/$a-application.yaml"
    [ -f "$f" ] || { fail "$a: $f fehlt"; continue; }
    [ "$CHECK" = 1 ] || kubectl apply -f "$f" >/dev/null
  done
  if [ "$CHECK" = 1 ]; then ok "würde ${#apps[@]} Apps einspielen: ${apps[*]}"; else ok "${#apps[@]} Apps eingespielt"; fi
}

verify() {
  log "Warten, bis alle Apps Synced/Healthy sind (max. 10 min)"
  local deadline bad left
  deadline=$(( $(date +%s) + 600 ))
  while :; do
    bad=$(kubectl -n argocd get applications.argoproj.io -o json | jq -r '.items[]
      | select(.status.sync.status != "Synced" or .status.health.status != "Healthy")
      | "\(.metadata.name): \(.status.sync.status)/\(.status.health.status)"')
    [ -z "$bad" ] && { ok "alle grün"; break; }
    if [ "$(date +%s)" -ge "$deadline" ]; then
      printf '    noch nicht grün:\n%s\n' "$bad" | sed '2,$s/^/      /'
      die "nach 10 min nicht alles grün (das Skript lässt sich wiederholen)"
    fi
    sleep 15
  done

  log "Steht noch etwas auf einem anderen Branch als main?"
  left=$( { revisions applicationsets; revisions applications; } | awk '$2 != "main"')
  if [ -n "$left" ]; then
    printf '%s\n' "$left" | sed 's/^/      /'
    die "nicht alles auf main (argo-upgrade.sh abgebrochen? Dann das Skript noch einmal starten)"
  fi
  ok "ApplicationSets und Apps folgen main"
}

main() {
  case "${1:-}" in
    --check) CHECK=1 ;;
    "") ;;
    *) die "Unbekannte Option: $1 (nur --check)" ;;
  esac
  [ "$(id -u)" -eq 0 ] || die "Bitte als root ausführen (ssh root@<pi>, YubiKey berühren)"
  cd "$REPO"

  check_merged
  remove_local_env
  clone_to_main
  apply_oidc_secrets
  upgrade_argocd
  apply_apps

  if [ "$CHECK" = 1 ]; then
    [ "$PROBLEMS" = 0 ] || die "--check: Hindernisse siehe oben"
    log "--check: bereit für die Umstellung"
    return 0
  fi
  verify
  log "Fertig"
  cat <<'EOF'
    Argo CD folgt main. repo-sync zieht den Klon ab heute Nacht (04:15) wieder nach.
    Jetzt bei Argo CD mit "Pocket ID" anmelden (docs/security.md, Pocket ID, Schritt 7).
EOF
}

# Alles steht in Funktionen: bash liest das Skript ganz, bevor git den Klon (und damit
# diese Datei) auf main umstellt.
main "$@"
