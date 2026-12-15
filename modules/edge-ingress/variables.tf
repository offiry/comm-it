variable "project_id" {
  description = "GCP Project ID for Project A (Edge / Consumer)."
  type        = string
}

variable "create_project" {
  description = "Set true to create the GCP project in Terraform; false to use an existing project_id."
  type        = bool
  default     = true
}

variable "billing_account" {
  description = "Billing account ID (required when create_project = true)."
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

variable "project_deletion_policy" {
  description = "deletion_policy of the created project: PREVENT (terraform destroy fails), ABANDON (removed from state only) or DELETE (project is deleted). Use DELETE for disposable demo environments."
  type        = string
  default     = "PREVENT"

  validation {
    condition     = contains(["PREVENT", "ABANDON", "DELETE"], var.project_deletion_policy)
    error_message = "project_deletion_policy must be PREVENT, ABANDON or DELETE."
  }
}

variable "enable_apis" {
  description = "Enable required GCP APIs (Compute, Certificate Manager, Network Security) as code."
  type        = bool
  default     = true
}

variable "region" {
  description = "GCP region for VPC A and regional PSC NEGs."
  type        = string
  default     = "us-central1"
}

variable "vpc_name" {
  description = "Name of VPC A."
  type        = string
  default     = "vpc-a-edge"
}

variable "subnet_cidr" {
  description = "CIDR range for VPC A subnet."
  type        = string
  default     = "10.10.0.0/24"
}

variable "psc_backends" {
  description = "Map of producer backends exposed via Private Service Connect. Key is a stable logical name (e.g. 'project-b')."
  type = map(object({
    service_attachment   = string
    hosts                = list(string)
    backend_sni          = string
    backend_trust_anchor = string
  }))
}

variable "default_backend_key" {
  description = "Key in var.psc_backends to use as the URL map default_service."
  type        = string
}

variable "cloud_armor_rules" {
  description = "Additional Cloud Armor WAF rules applied before the default allow rule."
  type = list(object({
    priority    = number
    action      = string
    description = string
    expression  = string
  }))
  default = [
    {
      priority    = 1000
      action      = "deny(403)"
      description = "Block common SQLi attacks (OWASP CRS)"
      expression  = "evaluatePreconfiguredWaf('sqli-v33-stable')"
    },
    {
      priority    = 1001
      action      = "deny(403)"
      description = "Block common XSS attacks (OWASP CRS)"
      expression  = "evaluatePreconfiguredWaf('xss-v33-stable')"
    }
  ]
}

variable "tls_common_name" {
  description = "Common Name (CN) for the self-signed External LB TLS certificate (SANs are populated from psc_backends hosts)."
  type        = string
  default     = "b.example.com"
}

variable "allowed_source_ip_ranges" {
  description = "Source IP CIDRs allowed by Cloud Armor (defaults to ['*'] for public WAF; set to corporate/Zscaler CIDRs to restrict)."
  type        = list(string)
  default     = ["*"]
}

variable "block_unknown_hosts" {
  description = "Return 404 at Cloud Armor for requests whose Host header is not in any psc_backends hosts (otherwise the URL map sends them to default_backend_key)."
  type        = bool
  default     = true
}

variable "unknown_host_rule_priority" {
  description = "Cloud Armor priority of the unknown-host rule. Must not collide with cloud_armor_rules priorities."
  type        = number
  default     = 900
}
