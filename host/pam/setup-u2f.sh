#!/bin/bash
# sudo nur mit einem YubiKey, der im Pi steckt; Anmeldung an der Konsole mit
# Passwort und YubiKey. Aus der Ferne geht sudo damit nicht mehr: FIDO2 wird
# über SSH nicht weitergereicht, und niemand kann den Stick im Pi berühren.
# root bleibt per SSH mit den YubiKey-Schlüsseln erreichbar (host/ssh/), das ist
# auch der Weg zurück, falls hier etwas schiefgeht.
#
# Als root ausführen (bootstrap.sh ruft es als letzten Schritt auf). Ändert
# nichts, solange keys/pam/u2f_keys fehlt: ohne registrierte Schlüssel würde
# sonst niemand mehr sudo können.
set -euo pipefail

REPO=$(cd "$(dirname "$(readlink -f "$0")")/../.." && pwd)
KEYS="$REPO/keys/pam/u2f_keys"
AUTHFILE=/etc/security/u2f_keys
OPERATOR=aaron
# Fester Name statt Rechnername: die Registrierung gilt so auch nach einem
# Neuaufbau und in der Test-VM.
U2F="pam_u2f.so authfile=$AUTHFILE origin=pam://luna appid=pam://luna cue"

[ "$(id -u)" -eq 0 ] || { echo "Bitte als root ausführen" >&2; exit 1; }

if ! grep -q "^$OPERATOR:" "$KEYS" 2>/dev/null; then
  echo "keys/pam/u2f_keys fehlt oder enthält $OPERATOR nicht: sudo bleibt unverändert" >&2
  exit 0
fi

DEBIAN_FRONTEND=noninteractive apt-get install -y -qq libpam-u2f >/dev/null
install -o root -g root -m 0644 "$KEYS" "$AUTHFILE"

# sudo (und sudo -i bei sudo-rs): YubiKey statt Passwort
for f in /etc/pam.d/sudo /etc/pam.d/sudo-i; do
  [ -f "$f" ] || continue
  grep -q pam_u2f "$f" && continue
  grep -q '^@include common-auth' "$f" || { echo "$f: '@include common-auth' nicht gefunden" >&2; exit 1; }
  sed -i "s|^@include common-auth|auth required $U2F|" "$f"
done

# Konsole: Passwort (common-auth) und danach der YubiKey
if ! grep -q pam_u2f /etc/pam.d/login; then
  sed -i "/^@include common-auth/a auth required $U2F" /etc/pam.d/login
fi

# sudo ohne Passwort entfernen: von cloud-init, aus v1 und claude-sudo
rm -f /etc/sudoers.d/90-cloud-init-users /etc/sudoers.d/aaron-nopasswd /etc/sudoers.d/zz-claude-temp
usermod -aG sudo "$OPERATOR"
visudo -cq
# Nur aktive Zeilen: Kommentare (auch die README in sudoers.d) erwähnen NOPASSWD
# womöglich, ohne etwas zu erlauben. "#include" enthält kein NOPASSWD.
nopasswd='^[^#]*NOPASSWD'
if grep -rqsE "$nopasswd" /etc/sudoers /etc/sudoers.d; then
  echo "Achtung: noch ein NOPASSWD-Eintrag vorhanden:" >&2
  grep -rsE "$nopasswd" /etc/sudoers /etc/sudoers.d >&2
  exit 1
fi

for f in /etc/pam.d/sudo /etc/pam.d/sudo-i /etc/pam.d/login; do
  [ -f "$f" ] || continue
  grep -q pam_u2f "$f" || { echo "$f: pam_u2f fehlt" >&2; exit 1; }
done
echo "sudo nur mit YubiKey im Pi, Konsole mit Passwort und YubiKey, kein NOPASSWD"
