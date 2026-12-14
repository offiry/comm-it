variable "region" {
  description = "GCP region."
  type        = string
  default     = "us-central1"
}

variable "state_bucket" {
  description = "GCS bucket storing Terraform remote state for workload-project-b/infra."
  type        = string
}

variable "ingress_host" {
  description = "Hostname for Project B's Flask HTTPS app."
  type        = string
  default     = "b.example.com"
}
