#!/usr/bin/env bash
# paperless-backup-check.sh – wöchentliche Integritätsprüfung des restic-Repos.
# Liest zusätzlich einen zufälligen Teil der Daten (Standard 5 %) tatsächlich zurück.
set -euo pipefail

# shellcheck source=roles/base/files/common.sh
. /usr/local/lib/homelab/common.sh

pi_require_root
pi_load_env backup.env
pi_lock backup

pi_log "restic check --read-data-subset=$BACKUP_CHECK_SUBSET"
restic check --read-data-subset="$BACKUP_CHECK_SUBSET"
pi_log "Repository in Ordnung."
