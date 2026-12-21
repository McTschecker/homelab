# --- Secrets (tofu/secrets.auto.tfvars, gitignored) ---------------------------

variable "proxmox_api_token" {
  description = "Proxmox-API-Token im Format user@realm!tokenid=uuid"
  type        = string
  sensitive   = true

  validation {
    condition     = can(regex("^[^@!=]+@[^@!=]+![^@!=]+=.+$", var.proxmox_api_token))
    error_message = "proxmox_api_token muss das Format user@realm!tokenid=uuid haben."
  }
}

variable "state_passphrase" {
  description = "Passphrase für die State-Verschlüsselung (zusätzlich im Passwortmanager!)"
  type        = string
  sensitive   = true

  validation {
    condition     = length(var.state_passphrase) >= 16
    error_message = "state_passphrase muss mindestens 16 Zeichen lang sein."
  }
}

# --- Proxmox ------------------------------------------------------------------

variable "proxmox_endpoint" {
  description = "Proxmox-API-URL, z.B. https://proxmox.tail1234.ts.net:8006/"
  type        = string
}

variable "proxmox_insecure" {
  description = "TLS-Zertifikat nicht prüfen (nur bei selbstsigniertem Zertifikat)"
  type        = bool
  default     = false
}

variable "proxmox_node" {
  description = "Name des Proxmox-Nodes"
  type        = string
  default     = "proxmox"
}

variable "template_vmid" {
  description = "VMID des cloud-init-Templates, das geklont wird"
  type        = number
  default     = 8000
}

variable "datastore_disk" {
  description = "Storage für VM-Disk, EFI-Disk und cloud-init-Drive"
  type        = string
  default     = "local-lvm"
}

variable "vendor_data_file_id" {
  description = "cloud-init-Vendor-Snippet des Templates (installiert u.a. den qemu-guest-agent)"
  type        = string
  default     = "local:snippets/debian-13.yaml"
}

variable "network_bridge" {
  description = "Netzwerk-Bridge auf dem Host"
  type        = string
  default     = "vmbr0"
}

variable "network_vlan" {
  description = "VLAN-Tag der VMs"
  type        = number
  default     = 5
}

# --- Zugang (muss zu group_vars/all.yml passen) -------------------------------

variable "admin_user" {
  description = "cloud-init-User, identisch mit base_admin_user in group_vars/all.yml"
  type        = string
}

variable "admin_ssh_keys" {
  description = "SSH-Public-Keys für admin_user"
  type        = list(string)

  validation {
    condition     = length(var.admin_ssh_keys) > 0
    error_message = "Mindestens ein SSH-Key ist nötig, sonst ist die VM nicht erreichbar."
  }
}

# --- VMs ----------------------------------------------------------------------

variable "vms" {
  description = "VMs; Schlüssel = Hostname = Ansible-Inventory-Name = Tailscale-Name"
  type = map(object({
    vmid    = number
    cores   = optional(number, 1)
    memory  = optional(number, 1024) # MiB, ohne Ballooning (wie Template)
    disk_gb = optional(number, 8)    # >= 8 (Template-Größe), Disks werden nur vergrößert
    tags    = optional(list(string), [])
    started = optional(bool, true)
  }))
  default = {}

  validation {
    condition     = alltrue([for name in keys(var.vms) : can(regex("^[a-z0-9]([a-z0-9-]*[a-z0-9])?$", name))])
    error_message = "VM-Namen: nur a-z, 0-9 und '-' (nicht am Anfang/Ende)."
  }

  validation {
    condition     = alltrue([for vm in values(var.vms) : vm.disk_gb >= 8])
    error_message = "disk_gb muss mindestens 8 sein (Größe der Template-Disk)."
  }

  validation {
    condition     = length(distinct([for vm in values(var.vms) : vm.vmid])) == length(var.vms)
    error_message = "Jede VM braucht eine eigene vmid."
  }

  validation {
    condition     = alltrue([for vm in values(var.vms) : vm.vmid != var.template_vmid])
    error_message = "vmid darf nicht die des Templates sein."
  }
}
