# Nur API-Token, kein ssh-Block: Klonen braucht keinen SSH-Zugriff auf den Host.
provider "proxmox" {
  endpoint  = var.proxmox_endpoint
  api_token = var.proxmox_api_token
  insecure  = var.proxmox_insecure
}

# Nur für LXC-Container: Gerätedurchreichung (dev0), keyctl und Nicht-Volume-Optionen
# erlaubt Proxmox ausschließlich dem Benutzer root@pam; ein API-Token (auch von root@pam,
# Benutzername dann root@pam!tokenid) reicht nicht. Quelle: pve-container, src/PVE/LXC.pm,
# check_ct_modify_config_perm ("configuring device passthrough is only allowed for root@pam").
#
# root@pam hat 2FA (TOTP): Anmeldung per Ticket aus scripts/proxmox-root-ticket.sh
# (tofu/root-ticket.auto.tfvars, 2 Stunden gültig). Ohne Ticket: Passwort (nur ohne 2FA).
provider "proxmox" {
  alias                 = "root"
  endpoint              = var.proxmox_endpoint
  auth_ticket           = var.proxmox_root_auth_ticket
  csrf_prevention_token = var.proxmox_root_csrf_token
  username              = var.proxmox_root_auth_ticket == null ? "root@pam" : null
  password              = var.proxmox_root_auth_ticket == null ? var.proxmox_root_password : null
  insecure              = var.proxmox_insecure
}
