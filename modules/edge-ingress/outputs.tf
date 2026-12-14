output "external_lb_ip" {
  description = "Public IP address of the Global External HTTPS Load Balancer."
  value       = google_compute_global_address.lb_ip.address
}

output "cloud_armor_policy_id" {
  description = "ID of the Cloud Armor security policy."
  value       = google_compute_security_policy.cloud_armor.id
}

output "psc_neg_ids" {
  description = "Map of PSC NEG IDs created for each producer backend."
  value       = { for k, v in google_compute_region_network_endpoint_group.psc_neg : k => v.id }
}
