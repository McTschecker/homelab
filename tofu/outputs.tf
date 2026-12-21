output "vm_ips" {
  description = "LAN-IPv4 je VM (für die DHCP-Reservierung im Router)"
  value       = local.vm_ips
}
