#!/usr/bin/env bash
# Lokales Lesekonto. Das Kennwort gehört nur dem API-Container, nicht dem Agenten.
set -euo pipefail
umask 077
# shellcheck source=/dev/null
. /etc/homelab/wardrowbe.env
cd "$WARDROWBE_COMPOSE_DIR"
if [[ ${1:-} == prepare ]]; then
  if [[ ! -s hermes-db.env ]]; then
    password=$(openssl rand -hex 32)
    printf 'DATABASE_URL=postgresql+asyncpg://wardrowbe_hermes:%s@postgres:5432/%s\n' \
      "$password" "$WARDROWBE_DB_NAME" >hermes-db.env.tmp
    mv -f hermes-db.env.tmp hermes-db.env
  fi
  exit 0
fi

url=$(<hermes-db.env)
password=${url#*wardrowbe_hermes:}
password=${password%%@*}
[[ $password =~ ^[0-9a-f]{64}$ ]] || exit 1
{
  printf '\\set reader_password %s\n' "$password"
  cat <<'SQL'
BEGIN;
SELECT 'CREATE ROLE wardrowbe_hermes LOGIN'
WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'wardrowbe_hermes') \gexec
ALTER ROLE wardrowbe_hermes SET default_transaction_read_only = on;
ALTER ROLE wardrowbe_hermes PASSWORD :'reader_password';
GRANT USAGE ON SCHEMA public TO wardrowbe_hermes;
GRANT SELECT (id, is_active) ON users TO wardrowbe_hermes;
GRANT SELECT (user_id, provider) ON user_identities TO wardrowbe_hermes;
-- Wardrowbe Analytics lädt vollständige ClothingItem-Objekte.
GRANT SELECT ON clothing_items TO wardrowbe_hermes;
GRANT SELECT (id, user_id, name, occasion, scheduled_for, seasons, formality,
              status, source, created_at) ON outfits TO wardrowbe_hermes;
GRANT SELECT (outfit_id, item_id, position) ON outfit_items TO wardrowbe_hermes;
GRANT SELECT (outfit_id, rating, comfort_rating, style_rating, actually_worn, worn_at)
    ON user_feedback TO wardrowbe_hermes;
COMMIT;
SQL
} | docker compose exec -T postgres psql -Xq -v ON_ERROR_STOP=1 \
  -U "$WARDROWBE_DB_USER" -d "$WARDROWBE_DB_NAME"
