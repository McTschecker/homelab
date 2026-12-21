#!/usr/bin/env bash
# Backup-Pre-Hook: konsistenter Export von Pocket ID (Datenbank, Einstellungen, Uploads)
# als ZIP nach /srv/pocket-id/backup. Ein Kopieren der laufenden SQLite-Dateien wäre
# nicht konsistent (WAL), der Export liest einen Snapshot und ist im Betrieb sicher.
set -euo pipefail
# shellcheck source=/dev/null
. /usr/local/lib/homelab/common.sh

pi_require_root

compose_dir=/srv/pocket-id
backup_dir="$compose_dir/backup"
target="$backup_dir/pocket-id-export.zip"
tmp="$target.tmp"

install -d -m 0700 "$backup_dir"
trap 'rm -f "$tmp"' EXIT

pi_log "Pocket-ID-Export nach $target"
cd "$compose_dir"
docker compose run --rm -T pocket-id /app/pocket-id export --path - >"$tmp"

[[ -s "$tmp" ]] || pi_die "Pocket-ID-Export ist leer"
unzip -tqq "$tmp" >/dev/null || pi_die "Pocket-ID-Export ist kein gültiges ZIP"
chmod 0600 "$tmp"
mv -f "$tmp" "$target"
pi_log "Pocket-ID-Export fertig"
