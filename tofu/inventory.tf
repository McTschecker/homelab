locals {
  # Erste IPv4 je VM, die nicht Loopback ist (ipv4_addresses: eine Liste pro Interface)
  vm_ips = {
    for name, vm in proxmox_virtual_environment_vm.vm :
    name => try([for ip in flatten(vm.ipv4_addresses) : ip if !startswith(ip, "127.")][0], null)
  }
}

# Zweite Ansible-Inventory-Quelle (ansible.cfg: inventory = hosts.yml,hosts.tofu.yml).
# Gruppe tofu_vms liegt unter vms => playbooks/base.yml erfasst die VMs automatisch.
resource "local_file" "ansible_inventory" {
  filename             = "${path.root}/../hosts.tofu.yml"
  file_permission      = "0644"
  directory_permission = "0755"
  content = join("", [
    "# GENERIERT von OpenTofu (tofu/inventory.tf). Nicht von Hand bearbeiten.\n",
    yamlencode({
      all = {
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
        }
      }
    }),
  ])
}
