#!/usr/bin/env bash
# homelab-backup.sh – tägliches Backup eines Dienstes nach Nextcloud (restic über rclone).
#
#   1. optionaler Pre-Hook  /usr/local/lib/homelab/backup-hooks/pre  (z.B. DB-Dump);
#      ein Fehler bricht das Backup ab
#   2. restic backup der Pfade aus backup.env (BACKUP_PATHS, BACKUP_EXCLUDES)
#   3. optionaler Post-Hook /usr/local/lib/homelab/backup-hooks/post (läuft IMMER, auch
#      nach Fehlern, z.B. um angehaltene Container wieder zu starten)
#   4. restic forget --prune nach Aufbewahrungsregeln
#
# BACKUP_PATHS und BACKUP_EXCLUDES sind in backup.env zeilenweise kodiert (ein Eintrag pro Zeile).
# Fehler beenden das Skript (set -e); die Meldung erfolgt über OnFailure= der Unit.
set -euo pipefail

# shellcheck source=roles/base/files/common.sh
. /usr/local/lib/homelab/common.sh

pi_require_root
pi_load_env backup.env
pi_lock backup

: "${BACKUP_SERVICE:?BACKUP_SERVICE fehlt in backup.env}"

hook_dir=/usr/local/lib/homelab/backup-hooks

paths=()
while IFS= read -r line; do
  [[ -n $line ]] && paths+=("$line")
done <<<"${BACKUP_PATHS:-}"
(( ${#paths[@]} > 0 )) || pi_die "BACKUP_PATHS ist leer"

excludes=()
while IFS= read -r line; do
  [[ -n $line ]] && excludes+=(--exclude "$line")
done <<<"${BACKUP_EXCLUDES:-}"

run_post_hook() {
  if [[ -x $hook_dir/post ]]; then
    pi_log "Post-Hook ausführen"
    "$hook_dir/post" || pi_log "WARNUNG: Post-Hook ist fehlgeschlagen"
  fi
}
trap run_post_hook EXIT

if [[ -x $hook_dir/pre ]]; then
  pi_log "Schritt 1/3: Pre-Hook ausführen"
  "$hook_dir/pre" || pi_die "Pre-Hook ist fehlgeschlagen – Backup abgebrochen"
fi

pi_log "Schritt 2/3: restic backup ($BACKUP_SERVICE)"
restic unlock  # entfernt nur veraltete Locks abgebrochener Läufe
restic backup \
  --host "$BACKUP_HOST" \
  --tag "$BACKUP_SERVICE" \
  --one-file-system \
  "${excludes[@]}" \
  "${paths[@]}"
# Post-Hook sofort (nicht erst nach dem langsamen prune), z.B. Container wieder starten.
trap - EXIT
run_post_hook

pi_log "Schritt 3/3: restic forget --prune"
restic forget \
  --host "$BACKUP_HOST" \
  --tag "$BACKUP_SERVICE" \
  --keep-daily "$BACKUP_KEEP_DAILY" \
  --keep-weekly "$BACKUP_KEEP_WEEKLY" \
  --keep-monthly "$BACKUP_KEEP_MONTHLY" \
  --prune

pi_log "Backup erfolgreich."
