terraform {
  required_version = ">= 1.6.0"

  backend "gcs" {
    # Replace with your bootstrapped GCS state bucket
    bucket = "CHANGE_ME_TF_STATE_BUCKET"
    prefix = "projects/workload-project-b/infra"
  }
}
