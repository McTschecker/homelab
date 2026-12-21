#!/usr/bin/env bash
# Post-up-Hook des Auto-Updates (Rolle wardrowbe): Datenbankmigrationen nach neuem Image.
# Das Backend führt Alembic nicht selbst beim Start aus. Fehler = Update gilt als fehlgeschlagen.
set -euo pipefail

# shellcheck source=roles/base/files/common.sh
. /usr/local/lib/homelab/common.sh

pi_require_root
pi_load_env wardrowbe.env

cd "$WARDROWBE_COMPOSE_DIR"
pi_log "alembic upgrade head"
docker compose exec -T backend alembic upgrade head
pi_log "Leserechte für Hermes prüfen"
/usr/local/sbin/wardrowbe-hermes-db
