output "ingress_namespace" {
  description = "Namespace where the Flask HTTPS app and Ingress are deployed."
  value       = module.k8s_workload.ingress_namespace
}

output "ingress_host" {
  description = "Configured Ingress host."
  value       = module.k8s_workload.ingress_host
}
