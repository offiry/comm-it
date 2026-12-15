variable "project_id" {
  description = "GCP Project ID for this producer workload (e.g. Project B)."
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
  description = "Enable required GCP APIs (Compute, GKE, IAM, Certificate Manager, Network Security) as code."
  type        = bool
  default     = true
}

variable "project_name" {
  description = "Short logical name for resource naming (e.g. 'project-b')."
  type        = string
}

variable "region" {
  description = "GCP region for VPC, GKE, ILB, and PSC Service Attachment."
  type        = string
  default     = "us-central1"
}

variable "vpc_name" {
  description = "Name of the producer VPC."
  type        = string
  default     = "vpc-b-producer"
}

variable "gke_subnet_cidr" {
  description = "Primary CIDR for GKE nodes."
  type        = string
  default     = "10.20.0.0/20"
}

variable "pods_cidr" {
  description = "Secondary CIDR for GKE pods."
  type        = string
  default     = "10.24.0.0/14"
}

variable "services_cidr" {
  description = "Secondary CIDR for GKE services."
  type        = string
  default     = "10.28.0.0/20"
}

variable "proxy_only_subnet_cidr" {
  description = "CIDR for REGIONAL_MANAGED_PROXY subnet (required by Internal HTTPS LB)."
  type        = string
  default     = "10.20.16.0/24"
}

variable "psc_nat_subnet_cidr" {
  description = "CIDR for PRIVATE_SERVICE_CONNECT NAT subnet (required by PSC Service Attachment)."
  type        = string
  default     = "10.20.17.0/24"
}

variable "master_ipv4_cidr_block" {
  description = "CIDR for the private GKE control plane."
  type        = string
  default     = "172.16.0.0/28"
}

variable "enable_private_endpoint" {
  description = "Secure default (true): GKE control plane has no public IP (requires VPN/private runner). Set false with authorized_networks for public-IP admin access."
  type        = bool
  default     = true
}

variable "gke_deletion_protection" {
  description = "Block terraform destroy of the GKE cluster. Set false for disposable demo environments (it must be applied as false before destroying)."
  type        = bool
  default     = true
}

variable "authorized_networks" {
  description = "CIDR blocks allowed to reach the GKE control plane. Empty by default (deny public); supply your admin/CI CIDRs."
  type = list(object({
    cidr_block   = string
    display_name = string
  }))
  default = []
}

variable "allowed_consumers" {
  description = "Map of consumer project IDs/numbers to PSC connection limits."
  type        = map(number)
}

variable "gke_neg_ids" {
  description = "List of GKE standalone NEG self-links backing the Internal HTTPS LB."
  type        = list(string)
  default     = []
}

variable "outbound_psc_targets" {
  description = "Optional map of target producer Service Attachment URIs for producer-to-producer (mutual PSC) calls."
  type        = map(string)
  default     = {}
}

variable "ilb_tls_common_name" {
  description = "Common Name (CN) for the Internal HTTPS Load Balancer certificate."
  type        = string
  default     = "internal.example.com"
}

variable "app_service_dns_name" {
  description = "In-cluster DNS name of the Flask Service (<service>.<namespace>.svc.cluster.local). Used as the Flask certificate's name and verified by NGINX."
  type        = string
  default     = "flask-https-app.app-https.svc.cluster.local"
}
