terraform {
  required_version = ">= 1.6.0"

  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 6.0"
    }
  }
}

variable "seed_project_id" {
  description = "GCP Project ID hosting the central Terraform state bucket and WIF pool."
  type        = string
}

variable "state_bucket_name" {
  description = "Globally unique GCS bucket name for Terraform state."
  type        = string
}

variable "github_repository" {
  description = "GitHub repository in 'owner/repo' format allowed to write Terraform state via WIF."
  type        = string
}

variable "allowed_branch_ref" {
  description = "Git ref allowed to assume the Terraform CI/CD service account (protected branch)."
  type        = string
  default     = "refs/heads/main"
}

variable "folder_id" {
  description = "Optional GCP Folder ID where the CI service account is granted deployment project/infra roles."
  type        = string
  default     = null
}

variable "org_id" {
  description = "Optional GCP Organization ID (used when creating projects directly under the Org without a folder_id)."
  type        = string
  default     = null
}

variable "billing_account" {
  description = "Optional GCP Billing Account ID where the CI service account is granted roles/billing.user."
  type        = string
  default     = null
}

variable "enable_project_creation" {
  description = "Grant projectCreator so Terraform can create projects. The creator receives project-owner access."
  type        = bool
  default     = true
}

variable "enable_project_iam_admin" {
  description = "Grant projectIamAdmin for Terraform-managed project IAM bindings. This role can grant additional roles."
  type        = bool
  default     = false
}

provider "google" {
  project = var.seed_project_id
}

# -----------------------------------------------------------------------------
# Seed project APIs
# -----------------------------------------------------------------------------
# Some of these are on by default in a new project, others are not, so all are
# declared explicitly. Bootstrap needs IAM and Storage; the CI service account
# lives here, so its calls (token exchange, project
# creation, billing link, enabling APIs in Projects A/B) are also checked
# against the APIs enabled in this project.
resource "google_project_service" "seed" {
  for_each = toset([
    "cloudbilling.googleapis.com",
    "cloudresourcemanager.googleapis.com",
    "iam.googleapis.com",
    "iamcredentials.googleapis.com",
    "serviceusage.googleapis.com",
    "storage.googleapis.com",
    "sts.googleapis.com",
  ])
  project            = var.seed_project_id
  service            = each.value
  disable_on_destroy = false
}

# -----------------------------------------------------------------------------
# Hardened GCS Terraform State Bucket
# -----------------------------------------------------------------------------
resource "google_storage_bucket" "tf_state" {
  name                        = var.state_bucket_name
  location                    = "US"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"

  versioning {
    enabled = true
  }

  soft_delete_policy {
    retention_duration_seconds = 604800 # 7 days
  }

  lifecycle {
    prevent_destroy = true
  }

  depends_on = [google_project_service.seed]
}

# -----------------------------------------------------------------------------
# Workload Identity Federation (WIF) for Keyless CI/CD State Access
# -----------------------------------------------------------------------------
resource "google_service_account" "tf_ci" {
  account_id   = "terraform-ci-runner"
  display_name = "Terraform CI/CD Runner (WIF)"

  depends_on = [google_project_service.seed]
}

resource "google_iam_workload_identity_pool" "github" {
  workload_identity_pool_id = "github-actions-pool"
  display_name              = "GitHub Actions Pool"

  depends_on = [google_project_service.seed]
}

resource "google_iam_workload_identity_pool_provider" "github" {
  workload_identity_pool_id          = google_iam_workload_identity_pool.github.workload_identity_pool_id
  workload_identity_pool_provider_id = "github-oidc"
  display_name                       = "GitHub OIDC"

  oidc {
    issuer_uri = "https://token.actions.githubusercontent.com"
  }

  attribute_mapping = {
    "google.subject"       = "assertion.sub"
    "attribute.repository" = "assertion.repository"
    "attribute.ref"        = "assertion.ref"
  }

  # Restrict OIDC tokens strictly to this repository AND protected branch
  attribute_condition = "assertion.repository == '${var.github_repository}' && assertion.ref == '${var.allowed_branch_ref}'"
}

resource "google_service_account_iam_member" "wif_bind" {
  service_account_id = google_service_account.tf_ci.name
  role               = "roles/iam.workloadIdentityUser"
  member             = "principalSet://iam.googleapis.com/${google_iam_workload_identity_pool.github.name}/attribute.repository/${var.github_repository}"
}

# Only the CI/CD Service Account can read/write/lock state (state may contain sensitive values)
resource "google_storage_bucket_iam_member" "ci_state_admin" {
  bucket = google_storage_bucket.tf_state.name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${google_service_account.tf_ci.email}"
}

# Optional deployment IAM roles for the CI/CD Service Account (broad, not least-privilege)
locals {
  ci_infra_roles = toset([
    "roles/serviceusage.serviceUsageAdmin",
    "roles/compute.networkAdmin",
    "roles/compute.securityAdmin",
    "roles/compute.loadBalancerAdmin",
    "roles/container.admin",
    "roles/iam.serviceAccountAdmin",
    "roles/iam.serviceAccountUser",
  ])
}

resource "google_folder_iam_member" "ci_project_creator" {
  count  = var.enable_project_creation && var.folder_id != null ? 1 : 0
  folder = "folders/${var.folder_id}"
  role   = "roles/resourcemanager.projectCreator"
  member = "serviceAccount:${google_service_account.tf_ci.email}"
}

resource "google_folder_iam_member" "ci_project_iam_admin" {
  count  = var.enable_project_iam_admin && var.folder_id != null ? 1 : 0
  folder = "folders/${var.folder_id}"
  role   = "roles/resourcemanager.projectIamAdmin"
  member = "serviceAccount:${google_service_account.tf_ci.email}"
}

resource "google_folder_iam_member" "ci_folder_roles" {
  for_each = var.folder_id != null ? local.ci_infra_roles : toset([])
  folder   = "folders/${var.folder_id}"
  role     = each.value
  member   = "serviceAccount:${google_service_account.tf_ci.email}"
}

resource "google_organization_iam_member" "ci_org_project_creator" {
  count  = var.enable_project_creation && var.org_id != null && var.folder_id == null ? 1 : 0
  org_id = var.org_id
  role   = "roles/resourcemanager.projectCreator"
  member = "serviceAccount:${google_service_account.tf_ci.email}"
}

resource "google_organization_iam_member" "ci_org_project_iam_admin" {
  count  = var.enable_project_iam_admin && var.org_id != null && var.folder_id == null ? 1 : 0
  org_id = var.org_id
  role   = "roles/resourcemanager.projectIamAdmin"
  member = "serviceAccount:${google_service_account.tf_ci.email}"
}

resource "google_billing_account_iam_member" "ci_billing_user" {
  count              = var.billing_account != null ? 1 : 0
  billing_account_id = var.billing_account
  role               = "roles/billing.user"
  member             = "serviceAccount:${google_service_account.tf_ci.email}"
}
