# shellcheck shell=bash
# Gemeinsame Hilfsfunktionen der Homelab-Skripte (wird per `source` geladen).
# Installiert nach /usr/local/lib/homelab/common.sh

PI_CONFIG_DIR=/etc/homelab

pi_log() {
  printf '%s [%s] %s\n' "$(date '+%F %T')" "${0##*/}" "$*"
}

pi_die() {
  pi_log "FEHLER: $*" >&2
  exit 1
}

# Lädt eine Konfigurationsdatei aus /etc/homelab und exportiert alle Variablen.
pi_load_env() {
  local file="$PI_CONFIG_DIR/$1"
  [[ -r $file ]] || pi_die "Konfiguration $file fehlt oder ist nicht lesbar"
  set -a
  # shellcheck source=/dev/null
  . "$file"
  set +a
}

# Exklusives Lock, damit z.B. Backup und Check nicht parallel laufen.
# Aufruf: pi_lock <name> [timeout-sekunden]
pi_lock() {
  local name=$1 timeout=${2:-3600}
  exec {PI_LOCK_FD}>"/run/lock/homelab-$name.lock"
  flock -w "$timeout" "$PI_LOCK_FD" || pi_die "Lock '$name' nicht innerhalb von ${timeout}s erhalten"
}

pi_require_root() {
  [[ $EUID -eq 0 ]] || pi_die "Muss als root laufen (sudo)"
}
