module "k8s_workload" {
  source = "../../../modules/k8s-https-workload"

  ingress_host        = var.ingress_host
  app_tls_certificate = data.terraform_remote_state.infra.outputs.app_tls_certificate
  app_tls_private_key = data.terraform_remote_state.infra.outputs.app_tls_private_key
  app_tls_ca          = data.terraform_remote_state.infra.outputs.tls_ca_certificate
}
