output "vm_ips" {
  description = "LAN-IPv4 je VM (für die DHCP-Reservierung im Router)"
  value       = local.vm_ips
}

output "ct_ips" {
  description = "LAN-IPv4 je Container (für die DHCP-Reservierung im Router)"
  value       = local.ct_ips
}
