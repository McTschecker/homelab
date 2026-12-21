# Nicht geheime Einstellungen (committet). Secrets: secrets.auto.tfvars.

proxmox_endpoint = "https://proxmox.tail807f9c.ts.net:8006/"
proxmox_node     = "proxmox"

# Muss zu base_admin_user in group_vars/all.yml passen
admin_user = "lisa"
admin_ssh_keys = [
  "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIB865P/IEW2+SD6jwhkSdqyH5RMpJ4UDR/1AmMCn9xhW fabian-mbp",
]

# Neue VM: Eintrag hinzufügen, dann `tofu apply`. Ablauf siehe README.
vms = {
  # beispiel = {
  #   vmid    = 110
  #   cores   = 2
  #   memory  = 2048 # MiB
  #   disk_gb = 16
  #   tags    = ["dns"]
  # }
}
