# VMs als Full Clone von Template 8000 (debian-13-template).
#
# Wichtig: Beim Klonen gelten für nicht gesetzte Attribute die Provider-Defaults
# (seabios, pc, qemu64, 512 MB, vga std, ...) und überschreiben das Template.
# Deshalb sind hier alle Hardware-Werte des Templates ausdrücklich gesetzt.
resource "proxmox_virtual_environment_vm" "vm" {
  for_each = var.vms

  node_name   = var.proxmox_node
  vm_id       = each.value.vmid
  name        = each.key
  description = "Verwaltet von OpenTofu (homelab/tofu), Klon von Template ${var.template_vmid}."
  tags        = sort(distinct(concat(["tofu"], each.value.tags)))
  started     = each.value.started
  on_boot     = true

  clone {
    vm_id = var.template_vmid
    full  = true
  }

  bios          = "ovmf"
  machine       = "q35"
  scsi_hardware = "virtio-scsi-pci"

  operating_system {
    type = "l26"
  }

  cpu {
    cores = each.value.cores
    type  = "host"
    numa  = true
  }

  memory {
    dedicated = each.value.memory
    floating  = 0 # kein Ballooning (Template: balloon: 0)
  }

  # Template: efidisk0 ohne efitype => 2m (die 4M kommen von der LVM-Extent-Größe)
  efi_disk {
    datastore_id      = var.datastore_disk
    type              = "2m"
    pre_enrolled_keys = false
  }

  disk {
    interface    = "virtio0"
    datastore_id = var.datastore_disk
    file_format  = "raw"
    size         = each.value.disk_gb
    discard      = "on"
  }

  network_device {
    bridge  = var.network_bridge
    vlan_id = var.network_vlan
    model   = "virtio"
    mtu     = 1 # MTU der Bridge übernehmen
  }

  serial_device {
    device = "socket"
  }

  vga {
    type = "serial0"
  }

  # Der Agent (aus dem Vendor-Snippet) meldet die DHCP-Adresse für hosts.tofu.yml.
  agent {
    enabled = true
    timeout = "15m"
    trim    = true

    wait_for_ip {
      ipv4 = true
    }
  }

  initialization {
    datastore_id        = var.datastore_disk
    interface           = "scsi1"
    vendor_data_file_id = var.vendor_data_file_id

    ip_config {
      ipv4 {
        address = "dhcp"
      }
    }

    user_account {
      username = var.admin_user
      keys     = var.admin_ssh_keys
    }
  }
}
