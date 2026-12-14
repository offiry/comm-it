output "psc_service_attachment" {
  description = "PSC Service Attachment URI consumed by Project A."
  value       = module.producer_platform.psc_service_attachment
}

output "ilb_ip_address" {
  description = "Internal HTTPS LB IP in VPC B."
  value       = module.producer_platform.ilb_ip_address
}

output "gke_cluster_name" {
  description = "GKE cluster name in Project B."
  value       = module.producer_platform.gke_cluster_name
}
