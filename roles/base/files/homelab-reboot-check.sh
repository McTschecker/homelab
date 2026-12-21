#!/usr/bin/env bash
# homelab-reboot-check.sh – meldet, wenn nach Updates ein Neustart nötig ist.
# Der Neustart selbst erfolgt manuell (VM: ggf. LUKS-Entsperrung über die Proxmox-Konsole;
# Container: `pct reboot <vmid>` oder `reboot` im Container).
set -euo pipefail

# shellcheck source=roles/base/files/common.sh
. /usr/local/lib/homelab/common.sh

reasons=()

if [[ -f /var/run/reboot-required ]]; then
  pkgs=""
  if [[ -f /var/run/reboot-required.pkgs ]]; then
    pkgs=$(sort -u /var/run/reboot-required.pkgs | paste -sd ' ')
  fi
  reasons+=("/var/run/reboot-required ist gesetzt${pkgs:+ (Pakete: $pkgs)}")
fi

# needrestart erkennt zusätzlich einen neueren installierten Kernel
# (KSTA: 1 = aktuell, 2 = ABI-kompatibles Upgrade, 3 = Versions-Upgrade).
# In Containern läuft der Host-Kernel: Kernel-Vergleich ist dort sinnlos.
if command -v needrestart >/dev/null 2>&1 && ! systemd-detect-virt --container --quiet; then
  ksta=$(needrestart -b -k 2>/dev/null | awk -F': ' '/^NEEDRESTART-KSTA/ {print $2}' || true)
  if [[ ${ksta:-0} =~ ^[0-9]+$ ]] && (( ksta > 1 )); then
    reasons+=("Neuerer Kernel installiert (läuft: $(uname -r))")
  fi
fi

if (( ${#reasons[@]} == 0 )); then
  pi_log "Kein Neustart nötig."
  exit 0
fi

pi_log "Neustart nötig: ${reasons[*]}"
/usr/local/bin/homelab-notify \
  "🔄 Neustart nötig ($(hostname))" \
  "$(printf '%s\n' "${reasons[@]}")
Neustart manuell durchführen (VM mit LUKS: danach Passphrase über die Proxmox-Konsole eingeben)."
