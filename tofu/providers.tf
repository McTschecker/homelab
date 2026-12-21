# Nur API-Token, kein ssh-Block: Klonen braucht keinen SSH-Zugriff auf den Host.
provider "proxmox" {
  endpoint  = var.proxmox_endpoint
  api_token = var.proxmox_api_token
  insecure  = var.proxmox_insecure
}
