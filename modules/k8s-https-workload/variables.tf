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

variable "ingress_tls_certificate" {
  description = "PEM certificate NGINX Ingress presents to the internal load balancer."
  type        = string
  sensitive   = true
}

variable "ingress_tls_private_key" {
  description = "PEM private key for the NGINX Ingress certificate."
  type        = string
  sensitive   = true
}

variable "app_tls_certificate" {
  description = "PEM certificate the Flask application presents to NGINX Ingress."
  type        = string
  sensitive   = true
}

variable "app_tls_private_key" {
  description = "PEM private key for the Flask application certificate."
  type        = string
  sensitive   = true
}

variable "tls_ca_certificate" {
  description = "PEM certificate of the internal CA; NGINX uses it to verify the Flask certificate."
  type        = string
  sensitive   = true
}
