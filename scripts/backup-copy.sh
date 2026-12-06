#!/usr/bin/env bash
# backup-copy.sh – zweite Kopie der Backups auf eine Platte am Laptop
# (docs/disaster-recovery.md, "Second copy"; docs/v2-plan.md, W7).
#
#   scripts/backup-copy.sh <pi> <volume>
#   scripts/backup-copy.sh RaspberryPi /Volumes/LUNA-BACKUP
#
# Holt den neuesten Backup-Ordner vom Stick des Pi, prüft ihn gegen seine
# SHA256SUMS und legt ihn unter <volume>/luna-backup/<datum> ab. Auf der Platte
# bleiben die letzten 8 Stände und je der neueste der letzten 12 Monate.
# Danach eine Markierung auf dem Pi, damit der Wochenbericht erinnert, wenn die
# letzte Kopie älter als 14 Tage ist.
#
# Läuft als aaron (eine Berührung von YubiKey 2), nicht als root: der Stick ist für
# alle lesbar, und alles darauf ist mit age verschlüsselt. Die Kopie braucht
# deshalb auch keinen Schlüssel.
set -euo pipefail

KEEP_LAST=8      # neueste Stände
KEEP_MONTHS=12   # je Monat der neueste, so viele Monate zurück
REMOTE_ROOT=/mnt/backup
MARKER='.config/pi-maintenance/backup-copy'   # relativ zu aarons Home auf dem Pi

log()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
ok()   { printf '    %s\n' "$*"; }
die()  { printf '\033[31mFehler:\033[0m %s\n' "$*" >&2; exit 1; }

[ $# -eq 2 ] || { sed -n '5,7p' "$0" | sed 's/^# *//' >&2; exit 2; }
PI=$1
VOL=${2%/}
DEST="$VOL/luna-backup"

# ── Platte prüfen ────────────────────────────────────────────────────────────
[ -d "$VOL" ] || die "$VOL gibt es nicht (Platte angesteckt?)"
case "$VOL" in /Volumes/?*) ;; *) die "$VOL ist keine angesteckte Platte (erwartet: /Volumes/<name>)" ;; esac
fs=$(diskutil info "$VOL" 2>/dev/null | sed -n 's/^ *File System Personality: *//p')
case "$fs" in
  ExFAT|APFS*|"Mac OS Extended"*) ok "Platte $VOL ($fs)" ;;
  *FAT32*|MS-DOS*) die "$VOL ist $fs: FAT32 nimmt keine Dateien über 4 GB. Als exFAT formatieren." ;;
  *) die "Dateisystem von $VOL unbekannt (${fs:-keins}). exFAT oder APFS erwartet." ;;
esac
mkdir -p "$DEST"

# ── Eine SSH-Verbindung für alles ────────────────────────────────────────────
CTL=$(mktemp -d)
SOCK="$CTL/s"
PARTIAL=
cleanup() {
  [ -n "$PARTIAL" ] && rm -rf "$PARTIAL"
  ssh -S "$SOCK" -O exit "aaron@$PI" >/dev/null 2>&1 || true
  rm -rf "$CTL"
}
trap cleanup EXIT
trap 'exit 130' INT TERM
on_pi() { ssh -S "$SOCK" "aaron@$PI" "$@"; }

log "SSH als aaron zu $PI (YubiKey berühren)"
ssh -fN -o ControlMaster=yes -o ControlPath="$SOCK" -o ServerAliveInterval=30 "aaron@$PI" \
  || die "Keine Verbindung zu aaron@$PI"
ok "verbunden"

# ── Neuesten Stand holen ─────────────────────────────────────────────────────
latest=$(on_pi "ls -1 $REMOTE_ROOT" | grep -E '^20[0-9]{2}-[0-9]{2}-[0-9]{2}$' | sort | tail -1 || true)
[ -n "$latest" ] || die "Kein Backup unter $REMOTE_ROOT auf $PI (Stick gemountet?)"

if [ -d "$DEST/$latest" ]; then
  log "Stand $latest ist schon auf der Platte"
else
  log "Stand $latest kopieren"
  PARTIAL="$DEST/.$latest.partial"
  rm -rf "$PARTIAL"
  mkdir -p "$PARTIAL"
  on_pi "tar -C $REMOTE_ROOT/$latest -cf - ." | tar -x -C "$PARTIAL" -f -
  ok "$(du -sh "$PARTIAL" | cut -f1) übertragen"

  # Prüfen. Ohne nächtliche SHA256SUMS (Stände vor W7) rechnet der Pi sie jetzt:
  # das prüft dann nur die Übertragung, nicht den Stick seit der Nacht.
  if [ ! -f "$PARTIAL/SHA256SUMS" ]; then
    ok "keine SHA256SUMS aus der Nacht (älterer Stand), Pi rechnet sie jetzt"
    on_pi "cd $REMOTE_ROOT/$latest && sha256sum -- *.age" > "$PARTIAL/SHA256SUMS"
  fi
  (cd "$PARTIAL" && shasum -a 256 -c --quiet SHA256SUMS) \
    || die "Prüfsummen stimmen nicht: Kopie verworfen. Stick am Pi prüfen."
  n=$(wc -l < "$PARTIAL/SHA256SUMS" | tr -d ' ')
  have=$(find "$PARTIAL" -maxdepth 1 -name '*.age' | wc -l | tr -d ' ')
  [ "$n" = "$have" ] || die "SHA256SUMS nennt $n Dateien, angekommen sind $have: Kopie verworfen"
  mv "$PARTIAL" "$DEST/$latest"
  PARTIAL=
  ok "$n Dateien geprüft, abgelegt unter $DEST/$latest"
fi

# ── Aufräumen auf der Platte ─────────────────────────────────────────────────
# Behalten: die KEEP_LAST neuesten und je Monat der neueste der letzten KEEP_MONTHS
# Monate. Alles andere geht, nie aber der gerade kopierte Stand.
log "Aufbewahrung: $KEEP_LAST Stände, $KEEP_MONTHS Monate"
all=$(find "$DEST" -mindepth 1 -maxdepth 1 -type d -name '20*' -exec basename {} \; \
  | grep -E '^20[0-9]{2}-[0-9]{2}-[0-9]{2}$' | sort)
keep=$( { printf '%s\n' "$all" | tail -n "$KEEP_LAST"
          printf '%s\n' "$all" | awk '{m=substr($0,1,7); last[m]=$0} END {for (m in last) print last[m]}' \
            | sort | tail -n "$KEEP_MONTHS"
          echo "$latest"; } | sort -u)
removed=0
for d in $all; do
  if ! grep -qx "$d" <<<"$keep"; then
    rm -rf "${DEST:?}/$d"
    removed=$((removed + 1))
  fi
done
ok "$(printf '%s\n' "$keep" | grep -c .) Stände auf der Platte, $removed entfernt"

# ── Markierung für den Wochenbericht ─────────────────────────────────────────
on_pi "mkdir -p \"\$(dirname ~/$MARKER)\" && printf '%s %s\n' $(date +%Y-%m-%d) $latest > ~/$MARKER"
ok "Wochenbericht weiß Bescheid (Kopie vom $(date +%Y-%m-%d), Stand $latest)"

free=$(df -h "$VOL" | awk 'NR==2{print $4}')
log "Fertig. Frei auf der Platte: $free. Platte auswerfen und weglegen."
