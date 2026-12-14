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
  description = "Optional GCP Folder ID where the CI service account is granted project/infra creator roles."
  type        = string
  default     = null
}

variable "billing_account" {
  description = "Optional GCP Billing Account ID where the CI service account is granted roles/billing.user."
  type        = string
  default     = null
}

provider "google" {
  project = var.seed_project_id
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
}

# -----------------------------------------------------------------------------
# Workload Identity Federation (WIF) for Keyless CI/CD State Access
# -----------------------------------------------------------------------------
resource "google_service_account" "tf_ci" {
  account_id   = "terraform-ci-runner"
  display_name = "Terraform CI/CD Runner (WIF)"
}

resource "google_iam_workload_identity_pool" "github" {
  workload_identity_pool_id = "github-actions-pool"
  display_name              = "GitHub Actions Pool"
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

# Optional: Grant CI/CD Service Account project & infra permissions on the target folder + billing account
resource "google_folder_iam_member" "ci_project_creator" {
  count  = var.folder_id != null ? 1 : 0
  folder = "folders/${var.folder_id}"
  role   = "roles/resourcemanager.projectCreator"
  member = "serviceAccount:${google_service_account.tf_ci.email}"
}

resource "google_folder_iam_member" "ci_folder_owner" {
  count  = var.folder_id != null ? 1 : 0
  folder = "folders/${var.folder_id}"
  role   = "roles/owner"
  member = "serviceAccount:${google_service_account.tf_ci.email}"
}

resource "google_billing_account_iam_member" "ci_billing_user" {
  count              = var.billing_account != null ? 1 : 0
  billing_account_id = var.billing_account
  role               = "roles/billing.user"
  member             = "serviceAccount:${google_service_account.tf_ci.email}"
}
