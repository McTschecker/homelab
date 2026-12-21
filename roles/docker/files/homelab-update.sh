#!/usr/bin/env bash
# homelab-update.sh – aktualisiert einen Docker-Compose-Stack.
#
# Viele Dienste migrieren ihre Datenbank beim Start automatisch. Deshalb läuft ZUERST
# ein vollständiges Backup (homelab-backup.sh); schlägt es fehl, wird das Update
# abgebrochen. Danach: pull -> up -d -> optionaler Hook -> Image-Prune.
# Optionaler Hook: /usr/local/lib/homelab/update-hooks/post-up (Fehler = Update fehlgeschlagen).
# Fehler werden über OnFailure= (homelab-notify-failure@) gemeldet.
set -euo pipefail

# shellcheck source=roles/base/files/common.sh
. /usr/local/lib/homelab/common.sh

pi_require_root
pi_load_env update.env
pi_lock update

: "${UPDATE_COMPOSE_DIR:?UPDATE_COMPOSE_DIR fehlt in update.env}"
hook=/usr/local/lib/homelab/update-hooks/post-up

pi_log "Schritt 1/4: Backup vor dem Update"
if ! /usr/local/sbin/homelab-backup.sh; then
  pi_die "Backup fehlgeschlagen – Update abgebrochen, Container unverändert"
fi

cd "$UPDATE_COMPOSE_DIR"

images_before=$(docker compose images --quiet | sort)

pi_log "Schritt 2/4: Images ziehen und Container neu erstellen"
docker compose pull --quiet
# --wait wartet, bis alle Dienste laufen bzw. ihr Healthcheck grün ist.
docker compose up --detach --remove-orphans --wait --wait-timeout 900

if [[ -x $hook ]]; then
  pi_log "Schritt 3/4: Post-up-Hook"
  "$hook" || pi_die "Post-up-Hook ist fehlgeschlagen"
fi

pi_log "Schritt 4/4: Alte Images aufräumen"
docker image prune --force

images_after=$(docker compose images --quiet | sort)
if [[ $images_before == "$images_after" ]]; then
  pi_log "Keine neuen Images."
else
  pi_log "Update abgeschlossen, neue Images aktiv:"
  docker compose images
fi
