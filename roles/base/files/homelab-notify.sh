#!/usr/bin/env bash
# homelab-notify – sendet eine Benachrichtigung an den Home-Assistant-Webhook.
# Aufruf: homelab-notify <titel> <nachricht>
# Payload (JSON): {"title": ..., "message": ..., "host": ...}
set -euo pipefail

# shellcheck source=roles/base/files/common.sh
. /usr/local/lib/homelab/common.sh

title=${1:?Aufruf: homelab-notify <titel> <nachricht>}
message=${2:?Aufruf: homelab-notify <titel> <nachricht>}

pi_load_env notify.env
[[ -n ${NOTIFY_WEBHOOK_URL:-} ]] || pi_die "NOTIFY_WEBHOOK_URL ist nicht gesetzt"

payload=$(jq -cn \
  --arg title "$title" \
  --arg message "$message" \
  --arg host "$(hostname)" \
  '{title: $title, message: $message, host: $host}')

# Die Webhook-URL ist ein Secret: per curl-Config statt als Argument übergeben,
# damit sie nicht in der Prozessliste auftaucht.
curl --fail --silent --show-error \
  --max-time 20 --retry 3 --retry-delay 10 \
  --header 'Content-Type: application/json' \
  --data "$payload" \
  --config <(printf 'url = "%s"\n' "$NOTIFY_WEBHOOK_URL") \
  --output /dev/null

logger -t homelab-notify -- "$title: $message"
