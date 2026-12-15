locals {
  # <service>.<namespace>.svc.cluster.local, the name on the Flask certificate.
  # Deriving the Service name and namespace from it keeps NGINX's
  # proxy-ssl-name equal to the certificate's name.
  app_dns_parts = split(".", data.terraform_remote_state.infra.outputs.app_service_dns_name)
}

module "k8s_workload" {
  source = "../../../modules/k8s-https-workload"

  app_name                = local.app_dns_parts[0]
  namespace               = local.app_dns_parts[1]
  ingress_host            = data.terraform_remote_state.infra.outputs.ilb_tls_common_name
  ingress_tls_certificate = data.terraform_remote_state.infra.outputs.ingress_tls_certificate
  ingress_tls_private_key = data.terraform_remote_state.infra.outputs.ingress_tls_private_key
  app_tls_certificate     = data.terraform_remote_state.infra.outputs.app_tls_certificate
  app_tls_private_key     = data.terraform_remote_state.infra.outputs.app_tls_private_key
  tls_ca_certificate      = data.terraform_remote_state.infra.outputs.tls_ca_certificate
}
