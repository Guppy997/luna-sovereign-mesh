#!/bin/bash
# Konto für den KI-Assistenten (docs/v2-plan.md, W3). Als root ausführen,
# bootstrap.sh ruft es nach dem Cluster-Aufbau auf. Wiederholbar.
#
#   - Linux-Benutzer "claude": kein Passwort, kein sudo, nicht in docker,
#     keine System-Logs
#   - SSH nur mit den YubiKey-Schlüsseln aus keys/ssh/, also mit Berührung am
#     Laptop; "restrict": keine Weiterleitungen, kein Terminal, nur Befehle
#   - kubectl nur lesend, ohne Logs und Secrets (ClusterRole claude-readonly,
#     clusters/dev/apps/ai-access/)
#
# Für Logs und alles mit root meldet sich der Assistent als root an: nur mit
# Berührung am YubiKey, sichtbar als root@ in der Meldung.
set -euo pipefail

REPO=$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)
NAME=claude
HOME_DIR=/home/$NAME
MANIFESTS="$REPO/clusters/dev/apps/ai-access/manifests"
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml

[ "$(id -u)" -eq 0 ] || { echo "Bitte als root ausführen" >&2; exit 1; }

# Benutzer ohne Passwort und ohne Zusatzgruppen. "*" statt "passwd -l" ("!"):
# beides verhindert jede Anmeldung mit Passwort, aber mit "!" lehnt sshd bei
# UsePAM no auch Schlüssel ab ("account is locked"). "*" hängt davon nicht ab.
id "$NAME" >/dev/null 2>&1 || useradd --create-home --shell /bin/bash "$NAME"
usermod -p '*' "$NAME"
usermod -G "" "$NAME"

# SSH: dieselben YubiKey-Schlüssel wie für root, aber eingeschränkt
install -d -o "$NAME" -g "$NAME" -m 0700 "$HOME_DIR/.ssh"
keys_tmp=$(mktemp)
sed 's/^/restrict /' "$REPO"/keys/ssh/*.pub > "$keys_tmp"
install -o "$NAME" -g "$NAME" -m 0600 "$keys_tmp" "$HOME_DIR/.ssh/authorized_keys"
rm -f "$keys_tmp"

# kubectl über k3s liest sonst /etc/rancher/k3s/k3s.yaml. Vor dem Abbruch für
# nicht-interaktive Shells in .bashrc, damit es auch bei "ssh claude@pi kubectl …" gilt.
if ! grep -q '^export KUBECONFIG=' "$HOME_DIR/.bashrc"; then
  # shellcheck disable=SC2016  # $HOME soll erst in claudes Shell aufgelöst werden
  sed -i '1i export KUBECONFIG=$HOME/.kube/config' "$HOME_DIR/.bashrc"
fi

# ServiceAccount, Rolle und Token. Argo CD verwaltet dieselben Manifeste
# (ai-access-application.yaml); hier direkt, damit der Neuaufbau nicht auf
# den ersten Sync warten muss.
kubectl apply -f "$MANIFESTS" >/dev/null
token=""
for _ in $(seq 1 30); do
  token=$(kubectl -n ai-access get secret claude-token -o jsonpath='{.data.token}' 2>/dev/null | base64 -d || true)
  [ -n "$token" ] && break
  sleep 2
done
[ -n "$token" ] || { echo "Token für claude nicht erzeugt" >&2; exit 1; }
ca=$(kubectl -n ai-access get secret claude-token -o jsonpath='{.data.ca\.crt}')

install -d -o "$NAME" -g "$NAME" -m 0700 "$HOME_DIR/.kube"
cfg_tmp=$(mktemp)
cat > "$cfg_tmp" <<EOF
apiVersion: v1
kind: Config
clusters:
  - name: luna
    cluster:
      server: https://127.0.0.1:6443
      certificate-authority-data: $ca
users:
  - name: claude
    user:
      token: $token
contexts:
  - name: claude@luna
    context:
      cluster: luna
      user: claude
current-context: claude@luna
EOF
install -o "$NAME" -g "$NAME" -m 0600 "$cfg_tmp" "$HOME_DIR/.kube/config"
rm -f "$cfg_tmp"
unset token

# Gegenprobe: lesen ja, Logs, Secrets, exec und Ändern nein
as_claude() { kubectl --kubeconfig "$HOME_DIR/.kube/config" auth can-i "$@" 2>/dev/null || true; }
fail=0
[ "$(as_claude list pods -A)" = yes ] || { echo "claude kann keine Pods lesen" >&2; fail=1; }
for check in "get pods --subresource=log -A" "get secrets -A" "create pods --subresource=exec -A" "delete pods -A" "create deployments -A"; do
  # shellcheck disable=SC2086
  if [ "$(as_claude $check)" = yes ]; then echo "claude darf zu viel: $check" >&2; fail=1; fi
done
[ "$fail" -eq 0 ] || exit 1
echo "Konto claude: SSH nur mit YubiKey (restrict), Cluster nur lesend ohne Logs und Secrets"
