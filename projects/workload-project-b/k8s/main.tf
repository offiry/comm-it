module "k8s_workload" {
  source = "../../../modules/k8s-https-workload"

  ingress_host            = data.terraform_remote_state.infra.outputs.ilb_tls_common_name
  ingress_tls_certificate = data.terraform_remote_state.infra.outputs.ingress_tls_certificate
  ingress_tls_private_key = data.terraform_remote_state.infra.outputs.ingress_tls_private_key
  app_tls_certificate     = data.terraform_remote_state.infra.outputs.app_tls_certificate
  app_tls_private_key     = data.terraform_remote_state.infra.outputs.app_tls_private_key
  tls_ca_certificate      = data.terraform_remote_state.infra.outputs.tls_ca_certificate
}
