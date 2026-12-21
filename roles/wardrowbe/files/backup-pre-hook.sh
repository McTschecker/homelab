#!/usr/bin/env bash
# Pre-Backup-Hook (Rolle wardrowbe): pg_dump nach <compose_dir>/backup/db-dump.sql.
# Fehler brechen das Backup ab (homelab-backup.sh). Läuft als root.
set -euo pipefail

# shellcheck source=roles/base/files/common.sh
. /usr/local/lib/homelab/common.sh

pi_require_root
pi_load_env wardrowbe.env

dump_dir="$WARDROWBE_COMPOSE_DIR/backup"
dump="$dump_dir/db-dump.sql"
tmp_dump="$dump.tmp"
trap 'rm -f "$tmp_dump"' EXIT

cd "$WARDROWBE_COMPOSE_DIR"

if ! docker compose ps --status running --services | grep -qx postgres; then
  pi_die "postgres-Container läuft nicht – kein konsistenter Dump möglich"
fi

pi_log "pg_dump nach $dump"
install -d -m 0700 "$dump_dir"
umask 077
# --clean --if-exists: der Dump lässt sich auch über eine bestehende DB einspielen.
docker compose exec -T postgres \
  pg_dump --username="$WARDROWBE_DB_USER" --dbname="$WARDROWBE_DB_NAME" --clean --if-exists \
  > "$tmp_dump"
[[ -s $tmp_dump ]] || pi_die "pg_dump hat eine leere Datei erzeugt"
mv -f "$tmp_dump" "$dump"
