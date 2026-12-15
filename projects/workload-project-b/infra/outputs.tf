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

output "gke_endpoint" {
  description = "GKE control plane endpoint for the k8s/ stack."
  value       = module.producer_platform.gke_endpoint
}

output "gke_ca_certificate" {
  description = "Base64-encoded GKE CA certificate for the k8s/ stack."
  value       = module.producer_platform.gke_ca_certificate
  sensitive   = true
}

output "tls_ca_certificate" {
  description = "Internal demo CA certificate, read by edge-project-a (backend trust anchor) and k8s/ (NGINX proxy-ssl-verify)."
  value       = module.producer_platform.tls_ca_certificate
  sensitive   = true
}

output "ilb_tls_common_name" {
  description = "SNI/SAN name of the producer internal load balancer certificate, read by edge-project-a."
  value       = module.producer_platform.ilb_tls_common_name
}

output "ingress_tls_certificate" {
  description = "NGINX Ingress leaf certificate, read by k8s/."
  value       = module.producer_platform.ingress_tls_certificate
  sensitive   = true
}

output "ingress_tls_private_key" {
  description = "NGINX Ingress private key, read by k8s/."
  value       = module.producer_platform.ingress_tls_private_key
  sensitive   = true
}

output "app_tls_certificate" {
  description = "Flask application leaf certificate, read by k8s/."
  value       = module.producer_platform.app_tls_certificate
  sensitive   = true
}

output "app_tls_private_key" {
  description = "Flask application private key, read by k8s/."
  value       = module.producer_platform.app_tls_private_key
  sensitive   = true
}

output "app_service_dns_name" {
  description = "Flask Service DNS name on the Flask certificate, read by k8s/ so the names cannot drift apart."
  value       = module.producer_platform.app_service_dns_name
}
