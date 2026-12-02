#!/usr/bin/env bash
# paperless-backup.sh – tägliches Backup von Paperless nach Nextcloud (restic über rclone).
#
#   1. pg_dump aus dem db-Container nach /srv/paperless/db-dump.sql
#   2. restic backup von media, data, dem Dump und ggf. Paperless-AI (ohne Modelle)
#   3. restic forget --prune nach Aufbewahrungsregeln
#
# Bewusst kein document_exporter: nur eine Disk, der Export würde den Platz verdoppeln.
# Fehler beenden das Skript (set -e); die Meldung erfolgt über OnFailure= der Unit.
set -euo pipefail

# shellcheck source=roles/base/files/common.sh
. /usr/local/lib/homelab/common.sh

pi_require_root
pi_load_env paperless.env
pi_load_env backup.env
pi_lock backup

dump="$PAPERLESS_DATA_ROOT/db-dump.sql"
tmp_dump="$dump.tmp"
trap 'rm -f "$tmp_dump"' EXIT

cd "$PAPERLESS_COMPOSE_DIR"

if ! docker compose ps --status running --services | grep -qx db; then
  pi_die "db-Container läuft nicht – kein konsistenter Dump möglich"
fi

pi_log "Schritt 1/3: pg_dump nach $dump"
umask 077
# --clean --if-exists: der Dump lässt sich auch über eine bestehende DB einspielen.
docker compose exec -T db \
  pg_dump --username="$PAPERLESS_DB_USER" --dbname="$PAPERLESS_DB_NAME" --clean --if-exists \
  > "$tmp_dump"
[[ -s $tmp_dump ]] || pi_die "pg_dump hat eine leere Datei erzeugt"
mv -f "$tmp_dump" "$dump"

paths=("$PAPERLESS_DATA_ROOT/media" "$PAPERLESS_DATA_ROOT/data" "$dump")
excludes=()
ai_stopped=false
if [[ ${PAPERLESS_AI_ENABLED:-false} == true && -d $PAPERLESS_DATA_ROOT/ai ]]; then
  # Paperless-AI hält Konten, Einstellungen und den Suchindex in eigenen Dateien.
  # Für einen konsistenten Stand kurz anhalten; die Modelle lädt es selbst neu.
  paths+=("$PAPERLESS_DATA_ROOT/ai")
  excludes+=(--exclude "$PAPERLESS_DATA_ROOT/ai/models")
  if docker compose ps --status running --services | grep -qx paperless-ai; then
    pi_log "Paperless-AI für das Backup anhalten"
    docker compose stop paperless-ai
    ai_stopped=true
  fi
fi
restart_ai() {
  if $ai_stopped; then
    pi_log "Paperless-AI wieder starten"
    docker compose start paperless-ai || pi_log "WARNUNG: Paperless-AI konnte nicht gestartet werden"
    ai_stopped=false
  fi
}
trap 'restart_ai; rm -f "$tmp_dump"' EXIT

pi_log "Schritt 2/3: restic backup"
restic unlock  # entfernt nur veraltete Locks abgebrochener Läufe
restic backup \
  --host "$BACKUP_HOST" \
  --tag paperless \
  --one-file-system \
  "${excludes[@]}" \
  "${paths[@]}"
restart_ai

pi_log "Schritt 3/3: restic forget --prune"
restic forget \
  --host "$BACKUP_HOST" \
  --tag paperless \
  --keep-daily "$BACKUP_KEEP_DAILY" \
  --keep-weekly "$BACKUP_KEEP_WEEKLY" \
  --keep-monthly "$BACKUP_KEEP_MONTHLY" \
  --prune

pi_log "Backup erfolgreich."
