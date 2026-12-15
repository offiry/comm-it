# Read Producer Project B's PSC Service Attachment from its isolated state
data "terraform_remote_state" "project_b" {
  backend = "gcs"
  config = {
    bucket = var.state_bucket
    prefix = "projects/workload-project-b/infra"
  }
}

# To add Project C, D, E..., add a terraform_remote_state block above and
# add one entry to psc_backends below.
module "edge_ingress" {
  source = "../../modules/edge-ingress"

  project_id               = var.project_id
  create_project           = var.create_project
  billing_account          = var.billing_account
  org_id                   = var.org_id
  folder_id                = var.folder_id
  region                   = var.region
  allowed_source_ip_ranges = var.allowed_source_ip_ranges
  project_deletion_policy  = var.project_deletion_policy
  default_backend_key      = "project-b"
  # Frontend certificate CN; read from Project B so both sides use one hostname
  tls_common_name = data.terraform_remote_state.project_b.outputs.ilb_tls_common_name

  psc_backends = {
    project-b = {
      service_attachment   = data.terraform_remote_state.project_b.outputs.psc_service_attachment
      hosts                = [data.terraform_remote_state.project_b.outputs.ilb_tls_common_name]
      backend_sni          = data.terraform_remote_state.project_b.outputs.ilb_tls_common_name
      backend_trust_anchor = data.terraform_remote_state.project_b.outputs.tls_ca_certificate
    }
  }
}
