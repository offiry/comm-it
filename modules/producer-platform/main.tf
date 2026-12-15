terraform {
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 7.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }
}

# -----------------------------------------------------------------------------
# Optional GCP Project Creation & API Enablement
# -----------------------------------------------------------------------------
resource "google_project" "this" {
  count               = var.create_project ? 1 : 0
  name                = var.project_id
  project_id          = var.project_id
  billing_account     = var.billing_account
  org_id              = var.org_id
  folder_id           = var.folder_id
  auto_create_network = false
  # No destroy protection in modules: dev/staging/prod are protected by the
  # CI/CD layer (GitHub Actions environments, required reviewers for prod).
  deletion_policy = "DELETE"
}

locals {
  project_id = var.create_project ? google_project.this[0].project_id : var.project_id
}

resource "google_project_service" "apis" {
  for_each = var.enable_apis ? toset([
    "certificatemanager.googleapis.com",
    "compute.googleapis.com",
    "container.googleapis.com",
    "iam.googleapis.com",
    "networksecurity.googleapis.com",
  ]) : toset([])
  project            = local.project_id
  service            = each.value
  disable_on_destroy = false
}

# -----------------------------------------------------------------------------
# VPC B & Subnets (GKE, Proxy-Only for ILB, PSC NAT for Service Attachment)
# -----------------------------------------------------------------------------
resource "google_compute_network" "vpc" {
  project                 = local.project_id
  name                    = var.vpc_name
  auto_create_subnetworks = false

  depends_on = [google_project_service.apis]
}

resource "google_compute_subnetwork" "gke" {
  project                  = local.project_id
  name                     = "${var.vpc_name}-gke"
  ip_cidr_range            = var.gke_subnet_cidr
  region                   = var.region
  network                  = google_compute_network.vpc.id
  private_ip_google_access = true

  secondary_ip_range {
    range_name    = "gke-pods"
    ip_cidr_range = var.pods_cidr
  }

  secondary_ip_range {
    range_name    = "gke-services"
    ip_cidr_range = var.services_cidr
  }
}

# Required by Regional Internal Application Load Balancer (INTERNAL_MANAGED)
resource "google_compute_subnetwork" "proxy_only" {
  project       = local.project_id
  name          = "${var.vpc_name}-proxy-only"
  ip_cidr_range = var.proxy_only_subnet_cidr
  region        = var.region
  network       = google_compute_network.vpc.id
  purpose       = "REGIONAL_MANAGED_PROXY"
  role          = "ACTIVE"
}

# Required by Private Service Connect Service Attachment for source NAT
resource "google_compute_subnetwork" "psc_nat" {
  project       = local.project_id
  name          = "${var.vpc_name}-psc-nat"
  ip_cidr_range = var.psc_nat_subnet_cidr
  region        = var.region
  network       = google_compute_network.vpc.id
  purpose       = "PRIVATE_SERVICE_CONNECT"
}

# Cloud Router + NAT so private GKE nodes can pull images without public IPs
resource "google_compute_router" "nat_router" {
  project = local.project_id
  name    = "${var.vpc_name}-router"
  region  = var.region
  network = google_compute_network.vpc.id
}

resource "google_compute_router_nat" "nat" {
  project                            = local.project_id
  name                               = "${var.vpc_name}-nat"
  router                             = google_compute_router.nat_router.name
  region                             = var.region
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "ALL_SUBNETWORKS_ALL_IP_RANGES"
}

# Allow GCP health checks & ILB Envoy proxies to reach GKE pods on HTTPS (443/8443)
resource "google_compute_firewall" "allow_ilb_and_hc" {
  project = local.project_id
  name    = "${var.vpc_name}-allow-ilb-https"
  network = google_compute_network.vpc.id

  allow {
    protocol = "tcp"
    ports    = ["443", "8443"]
  }

  source_ranges = [
    var.proxy_only_subnet_cidr,
    "35.191.0.0/16",
    "130.211.0.0/22",
  ]
  target_tags = ["gke-private-node"]
}

# Private GKE: the control plane can only reach nodes on 443 and 10250 by
# default. The ingress-nginx admission webhook listens on pod port 8443 and the
# API server calls it for every Ingress (failurePolicy = Fail), so without this
# rule creating the Ingress times out.
resource "google_compute_firewall" "allow_master_webhook" {
  project = local.project_id
  name    = "${var.vpc_name}-allow-master-webhook"
  network = google_compute_network.vpc.id

  allow {
    protocol = "tcp"
    ports    = ["8443"]
  }

  source_ranges = [var.master_ipv4_cidr_block]
  target_tags   = ["gke-private-node"]
}

# -----------------------------------------------------------------------------
# Private GKE Cluster
# -----------------------------------------------------------------------------
resource "google_container_cluster" "primary" {
  project  = local.project_id
  name     = "gke-${var.project_name}"
  location = var.region

  network    = google_compute_network.vpc.id
  subnetwork = google_compute_subnetwork.gke.id

  remove_default_node_pool = true
  initial_node_count       = 1
  # Provider default is true; disabled here for the same reason as the project
  # deletion_policy: destroy is gated by the CI/CD pipeline, not the module.
  deletion_protection = false

  ip_allocation_policy {
    cluster_secondary_range_name  = "gke-pods"
    services_secondary_range_name = "gke-services"
  }

  private_cluster_config {
    enable_private_nodes    = true
    enable_private_endpoint = var.enable_private_endpoint
    master_ipv4_cidr_block  = var.master_ipv4_cidr_block
  }

  master_authorized_networks_config {
    dynamic "cidr_blocks" {
      for_each = var.authorized_networks
      content {
        cidr_block   = cidr_blocks.value.cidr_block
        display_name = cidr_blocks.value.display_name
      }
    }
  }

  lifecycle {
    ignore_changes = [node_pool, initial_node_count]
  }
}

# Dedicated minimally privileged Service Account for GKE nodes
resource "google_service_account" "gke_nodes" {
  project      = local.project_id
  account_id   = "gke-nodes-${var.project_name}"
  display_name = "GKE Nodes Service Account (${var.project_name})"

  depends_on = [google_project_service.apis]
}

resource "google_project_iam_member" "gke_nodes_min" {
  project = local.project_id
  role    = "roles/container.defaultNodeServiceAccount"
  member  = "serviceAccount:${google_service_account.gke_nodes.email}"
}

resource "google_container_node_pool" "primary_nodes" {
  project    = local.project_id
  name       = "primary-pool"
  location   = var.region
  cluster    = google_container_cluster.primary.name
  node_count = 1

  node_config {
    machine_type    = "e2-medium"
    service_account = google_service_account.gke_nodes.email
    tags            = ["gke-private-node"]
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]
  }

  depends_on = [google_project_iam_member.gke_nodes_min]
}

# -----------------------------------------------------------------------------
# Regional Internal HTTPS Load Balancer (INTERNAL_MANAGED)
# -----------------------------------------------------------------------------
# -----------------------------------------------------------------------------
# Private demo CA: signs the ILB, NGINX and Flask certificates so each backend
# hop can verify the next one. GCP backend authenticated TLS requires the trust
# anchor to be a CA certificate and the served certificate to be a non-CA leaf.
# -----------------------------------------------------------------------------
resource "tls_private_key" "ca" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "ca" {
  private_key_pem = tls_private_key.ca.private_key_pem

  subject {
    common_name  = "${var.project_name} internal demo CA"
    organization = "Producer Internal CA"
  }

  is_ca_certificate     = true
  validity_period_hours = 8760

  allowed_uses = [
    "cert_signing",
    "crl_signing",
    "digital_signature",
    "server_auth",
  ]
}

# Leaf certificate served by NGINX Ingress to the internal load balancer (hop 3)
resource "tls_private_key" "ingress" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_cert_request" "ingress" {
  private_key_pem = tls_private_key.ingress.private_key_pem

  subject {
    common_name  = var.ilb_tls_common_name
    organization = "GKE NGINX Ingress"
  }

  dns_names = [var.ilb_tls_common_name]
}

resource "tls_locally_signed_cert" "ingress" {
  cert_request_pem   = tls_cert_request.ingress.cert_request_pem
  ca_private_key_pem = tls_private_key.ca.private_key_pem
  ca_cert_pem        = tls_self_signed_cert.ca.cert_pem

  validity_period_hours = 8760

  allowed_uses = [
    "key_encipherment",
    "digital_signature",
    "server_auth",
  ]
}

# Leaf certificate served by Flask/Gunicorn to NGINX Ingress (hop 4).
# Its name is the Flask Service's in-cluster DNS name, which NGINX checks.
resource "tls_private_key" "app" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_cert_request" "app" {
  private_key_pem = tls_private_key.app.private_key_pem

  subject {
    common_name  = var.app_service_dns_name
    organization = "GKE Flask HTTPS Workload"
  }

  dns_names = [var.app_service_dns_name]
}

resource "tls_locally_signed_cert" "app" {
  cert_request_pem   = tls_cert_request.app.cert_request_pem
  ca_private_key_pem = tls_private_key.ca.private_key_pem
  ca_cert_pem        = tls_self_signed_cert.ca.cert_pem

  validity_period_hours = 8760

  allowed_uses = [
    "key_encipherment",
    "digital_signature",
    "server_auth",
  ]
}

# Regional internal Application Load Balancers need a regional trust config
# and backend authentication config (not global).
resource "google_certificate_manager_trust_config" "ilb" {
  project     = local.project_id
  name        = "ilb-backend-trust"
  location    = var.region
  description = "Trust anchor (internal demo CA) for the NGINX Ingress certificate"

  trust_stores {
    trust_anchors {
      pem_certificate = tls_self_signed_cert.ca.cert_pem
    }
  }

  depends_on = [google_project_service.apis]
}

resource "google_network_security_backend_authentication_config" "ilb" {
  project          = local.project_id
  name             = "ilb-backend-auth"
  location         = var.region
  description      = "Backend TLS verification for NGINX Ingress"
  well_known_roots = "NONE"
  trust_config     = google_certificate_manager_trust_config.ilb.id

  depends_on = [google_project_service.apis]
}

resource "google_compute_region_health_check" "ilb_https" {
  project = local.project_id
  name    = "hc-ilb-https-${var.project_name}"
  region  = var.region

  https_health_check {
    port         = 443
    host         = var.ilb_tls_common_name
    request_path = "/healthz"
  }

  depends_on = [google_project_service.apis]
}

resource "google_compute_region_backend_service" "ilb" {
  project               = local.project_id
  name                  = "bs-ilb-https-${var.project_name}"
  region                = var.region
  load_balancing_scheme = "INTERNAL_MANAGED"
  # End-to-end HTTPS: ILB re-encrypts traffic to GKE NGINX Ingress
  protocol      = "HTTPS"
  health_checks = [google_compute_region_health_check.ilb_https.id]

  tls_settings {
    sni = var.ilb_tls_common_name
    subject_alt_names {
      dns_name = var.ilb_tls_common_name
    }
    authentication_config = "//networksecurity.googleapis.com/${google_network_security_backend_authentication_config.ilb.id}"
  }

  dynamic "backend" {
    for_each = var.gke_neg_ids
    content {
      group                 = backend.value
      balancing_mode        = "RATE"
      max_rate_per_endpoint = 100
    }
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "google_compute_region_url_map" "ilb" {
  project         = local.project_id
  name            = "urlmap-ilb-${var.project_name}"
  region          = var.region
  default_service = google_compute_region_backend_service.ilb.id
}

resource "tls_private_key" "ilb" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

# Leaf certificate served by the internal load balancer (hop 2), signed by the demo CA
resource "tls_cert_request" "ilb" {
  private_key_pem = tls_private_key.ilb.private_key_pem

  subject {
    common_name  = var.ilb_tls_common_name
    organization = "Producer ILB"
  }

  dns_names = [var.ilb_tls_common_name]
}

resource "tls_locally_signed_cert" "ilb" {
  cert_request_pem   = tls_cert_request.ilb.cert_request_pem
  ca_private_key_pem = tls_private_key.ca.private_key_pem
  ca_cert_pem        = tls_self_signed_cert.ca.cert_pem

  validity_period_hours = 8760

  allowed_uses = [
    "key_encipherment",
    "digital_signature",
    "server_auth",
  ]
}

resource "google_compute_region_ssl_certificate" "ilb" {
  project     = local.project_id
  region      = var.region
  name_prefix = "ilb-https-cert-"
  private_key = tls_private_key.ilb.private_key_pem
  certificate = tls_locally_signed_cert.ilb.cert_pem

  depends_on = [google_project_service.apis]

  lifecycle {
    create_before_destroy = true
  }
}

resource "google_compute_region_ssl_policy" "ilb" {
  project         = local.project_id
  name            = "ilb-https-tls-policy"
  region          = var.region
  profile         = "MODERN"
  min_tls_version = "TLS_1_2"

  depends_on = [google_project_service.apis]
}

resource "google_compute_region_target_https_proxy" "ilb" {
  project          = local.project_id
  name             = "proxy-ilb-https-${var.project_name}"
  region           = var.region
  url_map          = google_compute_region_url_map.ilb.id
  ssl_certificates = [google_compute_region_ssl_certificate.ilb.id]
  ssl_policy       = google_compute_region_ssl_policy.ilb.id
}

resource "google_compute_forwarding_rule" "ilb" {
  project               = local.project_id
  name                  = "fr-ilb-https-${var.project_name}"
  region                = var.region
  ip_protocol           = "TCP"
  load_balancing_scheme = "INTERNAL_MANAGED"
  # Required when a Global External LB connects to a Regional Internal LB over PSC
  allow_global_access = true
  port_range          = "443"
  target              = google_compute_region_target_https_proxy.ilb.id
  network             = google_compute_network.vpc.id
  subnetwork          = google_compute_subnetwork.gke.id

  depends_on = [google_compute_subnetwork.proxy_only]
}

# -----------------------------------------------------------------------------
# Private Service Connect (PSC) Service Attachment (Producer)
# -----------------------------------------------------------------------------
resource "google_compute_service_attachment" "this" {
  project               = local.project_id
  name                  = "psc-sa-${var.project_name}"
  region                = var.region
  enable_proxy_protocol = false
  connection_preference = "ACCEPT_MANUAL"
  nat_subnets           = [google_compute_subnetwork.psc_nat.id]
  target_service        = google_compute_forwarding_rule.ilb.id

  dynamic "consumer_accept_lists" {
    for_each = var.allowed_consumers
    content {
      project_id_or_num = consumer_accept_lists.key
      connection_limit  = consumer_accept_lists.value
    }
  }
}

# -----------------------------------------------------------------------------
# Optional: Outbound PSC Endpoints (Mutual PSC for Producer <-> Producer)
# -----------------------------------------------------------------------------
resource "google_compute_address" "outbound_psc_ip" {
  for_each     = var.outbound_psc_targets
  project      = local.project_id
  name         = "psc-ep-ip-${each.key}"
  region       = var.region
  subnetwork   = google_compute_subnetwork.gke.id
  address_type = "INTERNAL"
}

resource "google_compute_forwarding_rule" "outbound_psc" {
  for_each              = var.outbound_psc_targets
  project               = local.project_id
  name                  = "psc-ep-${each.key}"
  region                = var.region
  network               = google_compute_network.vpc.id
  ip_address            = google_compute_address.outbound_psc_ip[each.key].id
  target                = each.value
  load_balancing_scheme = ""
}
