variable "project_id" {
  description = "GCP Project ID for Project A (Edge / Consumer)."
  type        = string
}

variable "create_project" {
  description = "Create Project A from scratch via google_project."
  type        = bool
  default     = true
}

variable "billing_account" {
  description = "GCP Billing Account ID (required when create_project = true)."
  type        = string
  default     = null
}

variable "org_id" {
  description = "GCP Organization ID (optional, used when create_project = true and folder_id is unset)."
  type        = string
  default     = null
}

variable "folder_id" {
  description = "GCP Folder ID (optional, used when create_project = true)."
  type        = string
  default     = null
}

variable "region" {
  description = "GCP region."
  type        = string
  default     = "us-central1"
}

variable "state_bucket" {
  description = "GCS bucket storing Terraform remote state for producer projects."
  type        = string
}

variable "allowed_source_ip_ranges" {
  description = "Source IP CIDRs allowed by Cloud Armor (defaults to ['*'] for public WAF; pass Zscaler/corporate CIDRs to restrict)."
  type        = list(string)
  default     = ["*"]
}

variable "block_unknown_hosts" {
  description = "Return 404 at Cloud Armor for hostnames no producer serves (otherwise they reach the default backend, Project B)."
  type        = bool
  default     = true
}
