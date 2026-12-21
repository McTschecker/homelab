#!/usr/bin/env bash
# import-from-nextcloud.sh – Erstimport von Dokumenten aus Nextcloud in Paperless.
#
#   1. rclone copy (NICHT move) aus dem Nextcloud-Quellordner nach /srv/paperless/staging
#   2. batchweise von staging nach consume verschieben; der nächste Batch startet erst,
#      wenn Paperless den vorherigen verarbeitet hat. So läuft die eine Disk nicht voll.
#
# Die Originale in Nextcloud bleiben unangetastet.
#
# Aufruf (lange Laufzeit, daher als eigene Unit starten):
#   sudo systemd-run --unit=paperless-import /usr/local/sbin/import-from-nextcloud.sh
#   journalctl -fu paperless-import
#
# Optionen:
#   --batch-size N     Dateien pro Batch (Standard: IMPORT_BATCH_SIZE bzw. 100)
#   --skip-download    keinen Download, nur staging -> consume abarbeiten
#   --force-download   erneut herunterladen, obwohl der Download schon abgeschlossen war
#   --dry-run          nur anzeigen, was heruntergeladen würde
set -euo pipefail

# shellcheck source=roles/base/files/common.sh
. /usr/local/lib/homelab/common.sh

usage() {
  sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'
}

pi_require_root
pi_load_env paperless.env
pi_load_env import.env

batch_size=${IMPORT_BATCH_SIZE:-100}
skip_download=false
force_download=false
dry_run=false

while (( $# > 0 )); do
  case $1 in
    --batch-size) batch_size=${2:?--batch-size braucht eine Zahl}; shift 2 ;;
    --skip-download) skip_download=true; shift ;;
    --force-download) force_download=true; shift ;;
    --dry-run) dry_run=true; shift ;;
    -h | --help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
  esac
done

[[ $batch_size =~ ^[1-9][0-9]*$ ]] || pi_die "Ungültige Batch-Größe: $batch_size"
[[ -n ${IMPORT_SOURCE_DIR:-} ]] || pi_die "IMPORT_SOURCE_DIR ist leer (paperless_import_source_dir)"

pi_lock import 0

staging="$PAPERLESS_DATA_ROOT/staging"
consume="$PAPERLESS_DATA_ROOT/consume"
state_dir=/var/lib/paperless-import
download_marker="$state_dir/download.done"
moved_log="$state_dir/moved.log"
mkdir -p "$state_dir"

source_path="${IMPORT_REMOTE}:${IMPORT_SOURCE_DIR}"
# Filter statt --include/--exclude: rclone verarbeitet --filter in fester Reihenfolge
# (erste Regel gewinnt). Office-Lockdateien (~$...) werden zuerst ausgeschlossen.
filters=(
  --ignore-case
  --filter "- ${IMPORT_EXCLUDE}"
  --filter "+ ${IMPORT_INCLUDE}"
  --filter "- *"
)
min_free=$(( IMPORT_MIN_FREE_GB * 1024 * 1024 * 1024 ))
stall_seconds=$(( IMPORT_STALL_MINUTES * 60 ))

count_files() {
  find "$1" -type f ! -name '.*' -printf '.' | wc -c
}

free_bytes() {
  df --output=avail -B1 "$1" | tail -n1 | tr -d ' '
}

human() {
  numfmt --to=iec --suffix=B "$1"
}

# Legt fehlende Verzeichnisse mit Besitzer paperless an (Paperless muss darin löschen dürfen).
ensure_dir() {
  local dir=$1
  [[ -d $dir ]] && return 0
  ensure_dir "$(dirname "$dir")"
  install -d -o "$PAPERLESS_UID" -g "$PAPERLESS_GID" -m 0750 "$dir"
}

download() {
  rclone listremotes | grep -qx "${IMPORT_REMOTE}:" \
    || pi_die "rclone-Remote ${IMPORT_REMOTE} fehlt – paperless_import_nextcloud_user/-app_password setzen und Playbook ausführen"

  pi_log "Ermittle Umfang von $source_path ..."
  local size_json count bytes avail
  size_json=$(rclone size --json "${filters[@]}" "$source_path")
  count=$(jq -r '.count' <<<"$size_json")
  bytes=$(jq -r '.bytes' <<<"$size_json")
  avail=$(free_bytes "$staging")
  pi_log "$count Datei(en), $(human "$bytes"); frei: $(human "$avail")"

  if (( bytes + min_free > avail )); then
    pi_die "Zu wenig Platz für den Download ($(human "$bytes") + $(human "$min_free") Reserve)"
  fi
  if (( 2 * bytes + min_free > avail )); then
    pi_log "WARNUNG: Paperless legt zusätzlich Archiv-PDFs an (bis ca. doppelte Größe). Der Platz könnte knapp werden."
  fi

  local -a extra=()
  $dry_run && extra+=(--dry-run)
  rclone copy "${filters[@]}" "${extra[@]}" \
    --stats 1m --stats-one-line --stats-log-level NOTICE \
    "$source_path" "$staging"

  if ! $dry_run; then
    chown -R "$PAPERLESS_UID:$PAPERLESS_GID" "$staging"
    date -Is > "$download_marker"
    pi_log "Download abgeschlossen."
  fi
}

# Wartet, bis Paperless die Dateien in consume verarbeitet hat. Dateien, die dort
# trotz Wartezeit liegen bleiben (z.B. Duplikate oder Fehler), werden gemeldet und
# künftig ignoriert ($stuck).
stuck=0
wait_for_consumer() {
  local n last=-1 since=$SECONDS
  while :; do
    n=$(count_files "$consume")
    (( n <= stuck )) && return 0
    if (( n != last )); then
      last=$n
      since=$SECONDS
      pi_log "consume: $n Datei(en) in Verarbeitung ..."
    elif (( SECONDS - since >= stall_seconds )); then
      pi_log "WARNUNG: seit ${IMPORT_STALL_MINUTES} min kein Fortschritt, $n Datei(en) bleiben in consume liegen (Duplikate/Fehler? Paperless-Protokolle prüfen)."
      stuck=$n
      return 0
    fi
    sleep 30
  done
}

batch_moved=0
move_batch() {
  local -a batch
  local f rel dest
  mapfile -d '' -t batch < <(find "$staging" -type f ! -name '.*' -print0 | sort -z | head -z -n "$batch_size")
  batch_moved=0
  for f in "${batch[@]}"; do
    rel=${f#"$staging"/}
    dest="$consume/$rel"
    ensure_dir "$(dirname "$dest")"
    if [[ -e $dest ]]; then
      dest="${dest%.*}_$(date +%s%N).${dest##*.}"
    fi
    mv -- "$f" "$dest"
    printf '%s\t%s\n' "$(date -Is)" "$rel" >> "$moved_log"
    batch_moved=$(( batch_moved + 1 ))
  done
}

# --- Download ----------------------------------------------------------------
if $skip_download; then
  pi_log "Download übersprungen (--skip-download)."
elif [[ -f $download_marker ]] && ! $force_download; then
  pi_log "Download bereits abgeschlossen ($(cat "$download_marker")), überspringe. Erneut laden: --force-download"
else
  download
fi

if $dry_run; then
  pi_log "Dry-Run: es werden keine Dateien verschoben."
  exit 0
fi

# --- Batches -----------------------------------------------------------------
stuck=$(count_files "$consume")
total=$(count_files "$staging")
pi_log "Starte Import: $total Datei(en) in staging, Batch-Größe $batch_size."

while (( $(count_files "$staging") > 0 )); do
  wait_for_consumer
  avail=$(free_bytes "$consume")
  if (( avail < min_free )); then
    pi_die "Nur noch $(human "$avail") frei – Import pausiert. Platz schaffen und mit --skip-download fortsetzen."
  fi
  move_batch
  pi_log "Batch mit $batch_moved Datei(en) nach consume verschoben, verbleibend: $(count_files "$staging") / $total"
done

wait_for_consumer
find "$staging" -mindepth 1 -type d -empty -delete
pi_log "Import abgeschlossen. Verschobene Dateien: $moved_log"
if (( stuck > 0 )); then
  pi_log "Hinweis: $stuck Datei(en) liegen noch in $consume (nicht verarbeitet)."
fi
