module "producer_platform" {
  source = "../../modules/producer-platform"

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

  gke_neg_ids          = var.gke_neg_ids
  outbound_psc_targets = var.outbound_psc_targets
  ilb_tls_common_name  = var.ingress_host
}

module "k8s_workload" {
  source = "../../modules/k8s-https-workload"

  ingress_host = var.ingress_host
}
