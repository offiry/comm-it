output "ingress_namespace" {
  description = "Namespace where the Flask HTTPS app and Ingress are deployed."
  value       = kubernetes_namespace.this.metadata[0].name
}

output "ingress_host" {
  description = "Configured Ingress host."
  value       = var.ingress_host
}
