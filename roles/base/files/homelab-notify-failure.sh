#!/usr/bin/env bash
# homelab-notify-failure – wird von homelab-notify-failure@.service (OnFailure=)
# aufgerufen und meldet eine fehlgeschlagene systemd-Unit inkl. der letzten Logzeilen.
# Aufruf: homelab-notify-failure <unit>
set -euo pipefail

unit=${1:?Aufruf: homelab-notify-failure <unit>}

logs=$(journalctl --unit "$unit" --lines 15 --no-pager --output cat 2>/dev/null || true)

/usr/local/bin/homelab-notify \
  "❌ $unit fehlgeschlagen ($(hostname))" \
  "${logs:-keine Logs verfügbar}
Details: journalctl -u $unit"
