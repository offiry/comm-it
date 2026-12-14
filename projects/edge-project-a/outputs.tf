output "external_lb_ip" {
  description = "Public IP address of Project A's Global External HTTPS Load Balancer."
  value       = module.edge_ingress.external_lb_ip
}

output "psc_neg_ids" {
  description = "PSC NEG IDs connected to producer projects."
  value       = module.edge_ingress.psc_neg_ids
}
