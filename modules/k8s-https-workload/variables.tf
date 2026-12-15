variable "namespace" {
  description = "Kubernetes namespace for the HTTPS workload."
  type        = string
  default     = "app-https"
}

variable "app_name" {
  description = "Name of the Flask HTTPS application."
  type        = string
  default     = "flask-https-app"
}

variable "ingress_host" {
  description = "Hostname matched by the NGINX Ingress."
  type        = string
  default     = "b.example.com"
}

variable "ingress_nginx_chart_version" {
  description = "Helm chart version for ingress-nginx."
  type        = string
  default     = "4.11.5"
}

variable "app_tls_certificate" {
  description = "PEM certificate used by the Flask application and trusted by NGINX."
  type        = string
  sensitive   = true
}

variable "app_tls_private_key" {
  description = "PEM private key for the Flask application certificate."
  type        = string
  sensitive   = true
}

variable "app_tls_ca" {
  description = "PEM certificate of the CA that signed app_tls_certificate; NGINX uses it to verify the Flask certificate."
  type        = string
  sensitive   = true
}
