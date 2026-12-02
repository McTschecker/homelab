#!/usr/bin/env bash
# Vault-Password-Client: fragt das Homelab-Vault-Passwort interaktiv ab (ohne Echo).
# Eingebunden über ansible.cfg (vault_identity_list = homelab@scripts/vault-pass.sh), entschlüsselt secrets.yml.
# Ohne Terminal (z.B. ansible-lint/Syntax-Check) wird ein Platzhalter ausgegeben: Der
# Syntax-Check entschlüsselt nichts; ein echter Lauf scheitert dann mit "Decryption failed".
set -euo pipefail

if ! { exec 3<>/dev/tty; } 2>/dev/null; then
  echo "vault-pass.sh: kein Terminal – Vaults können nicht entschlüsselt werden" >&2
  printf '%s\n' "no-tty-placeholder"
  exit 0
fi

printf 'Vault-Passwort (homelab): ' >&3
IFS= read -rs password <&3
printf '\n' >&3
exec 3>&-

[[ -n $password ]] || { echo "vault-pass.sh: leeres Passwort" >&2; exit 1; }
printf '%s\n' "$password"
