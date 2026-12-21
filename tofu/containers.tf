# Unprivilegierte LXC-Container aus dem offiziellen Proxmox-Debian-13-Template.
# Alles hier läuft über den Provider-Alias "root" (root@pam, Passwort): Geräte-Passthrough
# und keyctl dürfen nur root@pam setzen, ein API-Token reicht nicht (siehe providers.tf).

# Aktuelles Standard-Template: http://download.proxmox.com/images/system/ (debian-13-standard_13.6-1_amd64.aplinfo)
resource "proxmox_download_file" "debian_13_lxc" {
  provider = proxmox.root

  node_name           = var.proxmox_node
  datastore_id        = var.template_datastore
  content_type        = "vztmpl"
  url                 = "http://download.proxmox.com/images/system/debian-13-standard_13.6-1_amd64.tar.zst"
  checksum_algorithm  = "sha512"
  checksum            = "4c0c27ca6ceab5ef0b84db57825a00f26157ef1854bafe97297813e1cbe8ecb8cc9c453cab6b3b0efe1ba193a50c47ece1e41d950e411b8730b835b71e9e754b"
  overwrite_unmanaged = true # bereits vorhandenes, gleichnamiges Template übernehmen
}

resource "proxmox_virtual_environment_container" "ct" {
  provider = proxmox.root
  for_each = var.containers

  node_name     = var.proxmox_node
  vm_id         = each.value.vmid
  description   = "Verwaltet von OpenTofu (homelab/tofu), Debian 13 LXC (unprivilegiert)."
  tags          = sort(distinct(concat(["tofu"], each.value.tags)))
  unprivileged  = true
  start_on_boot = true
  started       = each.value.started

  features {
    nesting = true
    keyctl  = true
  }

  # TUN-Device für Tailscale im Container
  device_passthrough {
    path = "/dev/net/tun"
  }

  operating_system {
    template_file_id = proxmox_download_file.debian_13_lxc.id
    type             = "debian"
  }

  cpu {
    cores = each.value.cores
  }

  memory {
    dedicated = each.value.memory
    swap      = 512
  }

  disk {
    datastore_id = var.datastore_disk
    size         = each.value.disk_gb
  }

  network_interface {
    name    = "eth0"
    bridge  = var.network_bridge
    vlan_id = var.network_vlan
  }

  # Die DHCP-Adresse landet über ct.ipv4 in hosts.tofu.yml.
  wait_for_ip {
    ipv4 = true
  }

  initialization {
    hostname = each.key

    ip_config {
      ipv4 {
        address = "dhcp"
      }
    }

    user_account {
      keys = var.admin_ssh_keys
    }
  }

  lifecycle {
    # Ein neueres Template (neue Dateiversion in der URL) soll bestehende Container
    # nicht ersetzen; das Template gilt nur für die Neuanlage.
    # user_account wird laut Provider-Doku nur bei der Erstellung angewendet.
    ignore_changes = [operating_system[0].template_file_id, initialization[0].user_account]
  }
}
