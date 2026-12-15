module "producer_platform" {
  source = "../../../modules/producer-platform"

  project_id      = var.project_id
  create_project  = var.create_project
  billing_account = var.billing_account
  org_id          = var.org_id
  folder_id       = var.folder_id
  project_name    = "project-b"
  region          = var.region

  allowed_consumers = {
    (var.consumer_project_a_id) = 10
  }

  gke_neg_ids             = var.gke_neg_ids
  outbound_psc_targets    = var.outbound_psc_targets
  enable_private_endpoint = var.enable_private_endpoint
  authorized_networks     = var.authorized_networks
  ilb_tls_common_name     = var.ingress_host
  project_deletion_policy = var.project_deletion_policy
  gke_deletion_protection = var.gke_deletion_protection
}
