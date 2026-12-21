#!/usr/bin/env bash
# Holt ein Proxmox-Ticket für root@pam (inkl. TOTP-Zweitfaktor) und schreibt es nach
# tofu/root-ticket.auto.tfvars (gitignored, 0600). Das Ticket gilt 2 Stunden; so lange
# laufen `tofu plan/apply` für die LXC-Container ohne erneute TOTP-Abfrage.
# Hintergrund: Container-Optionen wie /dev/net/tun und keyctl darf nur root@pam setzen
# (kein API-Token), und für root@pam ist 2FA aktiv. Siehe tofu/providers.tf.
#
#   scripts/proxmox-root-ticket.sh      # danach: cd tofu && tofu plan / tofu apply
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
tofu_dir=$repo/tofu
out=$tofu_dir/root-ticket.auto.tfvars

die() { echo "proxmox-root-ticket.sh: $*" >&2; exit 1; }
command -v jq >/dev/null || die "jq fehlt (brew install jq)"
{ exec 3<>/dev/tty; } 2>/dev/null || die "kein Terminal für die TOTP-Abfrage"

# Endpoint und Passwort aus der Tofu-Konfiguration (secrets.auto.tfvars) lesen.
# Ein altes Ticket darf dabei nicht stören: es wird erst am Ende ersetzt.
tf_value() {
  (cd "$tofu_dir" && echo "jsonencode($1)" | tofu console 2>/dev/null | tail -n1) | jq -r 'fromjson'
}
endpoint=$(tf_value 'var.proxmox_endpoint')
password=$(tf_value 'nonsensitive(var.proxmox_root_password)')
[[ -n $endpoint && -n $password ]] || die "proxmox_endpoint/proxmox_root_password nicht lesbar (tofu init gelaufen?)"
api=${endpoint%/}/api2/json/access/ticket

curl_args=(--silent --show-error --fail-with-body)
[[ $(tf_value 'var.proxmox_insecure') == true ]] && curl_args+=(--insecure)

# Schritt 1: Passwort -> vorläufiges Ticket (bei 2FA mit NeedTFA=1)
step1=$(curl "${curl_args[@]}" --data-urlencode "username=root@pam" --data-urlencode "password=$password" "$api") \
  || die "Anmeldung abgelehnt (Passwort falsch?)"
unset password
ticket=$(jq -r '.data.ticket // empty' <<<"$step1")
csrf=$(jq -r '.data.CSRFPreventionToken // empty' <<<"$step1")
[[ -n $ticket ]] || die "Kein Ticket erhalten"

# Schritt 2: TOTP-Code einlösen
if [[ $(jq -r '.data.NeedTFA // 0' <<<"$step1") == 1 ]]; then
  printf 'TOTP-Code für root@pam: ' >&3
  IFS= read -r otp <&3
  [[ $otp =~ ^[0-9]{6,8}$ ]] || die "TOTP-Code muss aus 6-8 Ziffern bestehen"
  step2=$(curl "${curl_args[@]}" --data-urlencode "username=root@pam" \
    --data-urlencode "tfa-challenge=$ticket" --data-urlencode "password=totp:$otp" "$api") \
    || die "TOTP-Code abgelehnt"
  ticket=$(jq -r '.data.ticket // empty' <<<"$step2")
  csrf=$(jq -r '.data.CSRFPreventionToken // empty' <<<"$step2")
  [[ -n $ticket && -n $csrf ]] || die "Kein vollständiges Ticket erhalten"
fi
exec 3>&-

umask 077
{
  echo "# GENERIERT von scripts/proxmox-root-ticket.sh am $(date '+%F %T'), gültig ca. 2 Stunden."
  echo "# Nicht committen (gitignored). Abgelaufen -> Skript erneut ausführen."
  printf 'proxmox_root_auth_ticket = %s\n' "$(jq -Rn --arg v "$ticket" '$v')"
  printf 'proxmox_root_csrf_token  = %s\n' "$(jq -Rn --arg v "$csrf" '$v')"
} >"$out.tmp"
mv -f "$out.tmp" "$out"
echo "Ticket geschrieben: $out (gültig ca. 2 Stunden)"
