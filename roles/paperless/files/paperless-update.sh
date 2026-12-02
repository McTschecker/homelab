#!/usr/bin/env bash
# paperless-update.sh – aktualisiert die Paperless-Container.
#
# Paperless migriert die Datenbank beim Start automatisch. Deshalb läuft ZUERST
# ein vollständiges Backup; schlägt es fehl, wird das Update abgebrochen.
# Fehler werden über OnFailure= (homelab-notify-failure@) gemeldet.
set -euo pipefail

# shellcheck source=roles/base/files/common.sh
. /usr/local/lib/homelab/common.sh

pi_require_root
pi_load_env paperless.env
pi_lock update

pi_log "Schritt 1/3: Backup vor dem Update"
if ! /usr/local/sbin/paperless-backup.sh; then
  pi_die "Backup fehlgeschlagen – Update abgebrochen, Container unverändert"
fi

cd "$PAPERLESS_COMPOSE_DIR"

images_before=$(docker compose images --quiet | sort)

pi_log "Schritt 2/3: Images ziehen und Container neu erstellen"
docker compose pull --quiet
# --wait wartet, bis alle Dienste laufen bzw. ihr Healthcheck grün ist
# (inkl. der automatischen DB-Migration im Webserver).
docker compose up --detach --remove-orphans --wait --wait-timeout 900

pi_log "Schritt 3/3: Alte Images aufräumen"
docker image prune --force

images_after=$(docker compose images --quiet | sort)
if [[ $images_before == "$images_after" ]]; then
  pi_log "Keine neuen Images."
else
  pi_log "Update abgeschlossen, neue Images aktiv:"
  docker compose images
fi
