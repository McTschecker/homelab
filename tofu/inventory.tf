locals {
  # Erste IPv4 je VM, die nicht Loopback ist (ipv4_addresses: eine Liste pro Interface)
  vm_ips = {
    for name, vm in proxmox_virtual_environment_vm.vm :
    name => try([for ip in flatten(vm.ipv4_addresses) : ip if !startswith(ip, "127.")][0], null)
  }

  # Erste Nicht-Loopback-IPv4 je Container (ipv4: Map Interface => Adresse)
  ct_ips = {
    for name, ct in proxmox_virtual_environment_container.ct :
    name => try([for ip in values(ct.ipv4) : ip if !startswith(ip, "127.")][0], null)
  }
}

# Zweite Ansible-Inventory-Quelle (ansible.cfg: inventory = hosts.yml,hosts.tofu.yml).
# Gruppen tofu_vms (unter vms) und tofu_cts (unter cts) liegen unter linux => playbooks/base.yml
# erfasst sie automatisch. Container verbinden sich anfangs als root (homelab_bootstrap_user).
resource "local_file" "ansible_inventory" {
  filename             = "${path.root}/../hosts.tofu.yml"
  file_permission      = "0644"
  directory_permission = "0755"
  content = join("", [
    "# GENERIERT von OpenTofu (tofu/inventory.tf). Nicht von Hand bearbeiten.\n",
    yamlencode({
      all = {
        children = {
          linux = {
            children = {
              vms = {
                children = {
                  tofu_vms = {
                    hosts = {
                      for name, ip in local.vm_ips : name => { homelab_lan_ip = ip }
                    }
                  }
                }
              }
              cts = {
                children = {
                  tofu_cts = {
                    hosts = {
                      for name, ip in local.ct_ips : name => {
                        homelab_lan_ip         = ip
                        homelab_bootstrap_user = "root"
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }),
  ])
}
