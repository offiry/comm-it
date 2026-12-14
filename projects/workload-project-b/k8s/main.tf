module "k8s_workload" {
  source = "../../../modules/k8s-https-workload"

  ingress_host = var.ingress_host
}
