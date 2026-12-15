output "psc_service_attachment" {
  description = "Self-link URI of the PSC Service Attachment for consumer projects (e.g. Project A)."
  value       = google_compute_service_attachment.this.id
}

output "ilb_ip_address" {
  description = "Internal IP address of the Regional Internal HTTPS Load Balancer."
  value       = google_compute_forwarding_rule.ilb.ip_address
}

output "gke_cluster_name" {
  description = "Name of the Private GKE cluster."
  value       = google_container_cluster.primary.name
}

output "gke_endpoint" {
  description = "GKE control plane endpoint."
  value       = google_container_cluster.primary.endpoint
}

output "gke_ca_certificate" {
  description = "Base64-encoded GKE cluster CA certificate."
  value       = google_container_cluster.primary.master_auth[0].cluster_ca_certificate
  sensitive   = true
}

output "gke_zone_or_region" {
  description = "Location of the GKE cluster."
  value       = google_container_cluster.primary.location
}

output "tls_ca_certificate" {
  description = "PEM certificate of the internal demo CA that signs the ILB and application certificates (trust anchor for backend TLS verification)."
  value       = tls_self_signed_cert.ca.cert_pem
  sensitive   = true
}

output "ilb_tls_common_name" {
  description = "DNS name used by the producer internal HTTPS load balancer certificate."
  value       = var.ilb_tls_common_name
}

output "app_tls_certificate" {
  description = "PEM leaf certificate presented by NGINX Ingress and the Flask application (signed by the internal demo CA)."
  value       = tls_locally_signed_cert.app.cert_pem
  sensitive   = true
}

output "app_tls_private_key" {
  description = "PEM private key for the application certificate."
  value       = tls_private_key.app.private_key_pem
  sensitive   = true
}
