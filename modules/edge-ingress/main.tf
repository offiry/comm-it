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
    "networksecurity.googleapis.com",
  ]) : toset([])
  project            = local.project_id
  service            = each.value
  disable_on_destroy = false
}

# -----------------------------------------------------------------------------
# VPC A (Edge / Consumer Network)
# -----------------------------------------------------------------------------
resource "google_compute_network" "vpc_a" {
  project                 = local.project_id
  name                    = var.vpc_name
  auto_create_subnetworks = false

  depends_on = [google_project_service.apis]
}

resource "google_compute_subnetwork" "edge_subnet" {
  project       = local.project_id
  name          = "${var.vpc_name}-subnet"
  ip_cidr_range = var.subnet_cidr
  region        = var.region
  network       = google_compute_network.vpc_a.id
}

resource "google_compute_ssl_policy" "edge" {
  project         = local.project_id
  name            = "edge-https-tls-policy"
  profile         = "MODERN"
  min_tls_version = "TLS_1_2"

  depends_on = [google_project_service.apis]
}

resource "google_certificate_manager_trust_config" "psc" {
  for_each = var.psc_backends

  project     = local.project_id
  name        = "psc-trust-${each.key}"
  location    = "global"
  description = "Trust anchor for the producer ILB certificate"

  trust_stores {
    trust_anchors {
      pem_certificate = each.value.backend_trust_anchor
    }
  }

  depends_on = [google_project_service.apis]
}

resource "google_network_security_backend_authentication_config" "psc" {
  for_each = var.psc_backends

  project          = local.project_id
  name             = "psc-auth-${each.key}"
  location         = "global"
  description      = "Backend TLS verification for the producer ILB"
  well_known_roots = "NONE"
  trust_config     = google_certificate_manager_trust_config.psc[each.key].id

  depends_on = [google_project_service.apis]
}

# -----------------------------------------------------------------------------
# Cloud Armor WAF Policy
# -----------------------------------------------------------------------------
locals {
  # Every hostname served by a producer. "." is written as "[.]" so the regex
  # needs no backslash escaping inside the Cloud Armor expression string.
  known_hosts       = distinct([for h in flatten([for b in values(var.psc_backends) : b.hosts]) : lower(h)])
  known_hosts_regex = "^(${join("|", [for h in local.known_hosts : replace(h, ".", "[.]")])})(:443)?$"
  unknown_host_expr = "!request.headers['host'].lower().matches('${local.known_hosts_regex}')"
}

resource "google_compute_security_policy" "cloud_armor" {
  project     = local.project_id
  name        = "edge-cloud-armor-policy"
  description = "WAF policy protecting the Global External HTTPS Load Balancer"

  depends_on = [google_project_service.apis]

  lifecycle {
    # Cloud Armor rejects a sub-expression longer than 1,024 characters, which
    # a long psc_backends host list can reach. Fail at plan time instead.
    precondition {
      condition     = !var.block_unknown_hosts || length(local.unknown_host_expr) <= 1024
      error_message = "The unknown-host rule expression is longer than Cloud Armor's 1,024-character limit. Use fewer hostnames or set block_unknown_hosts = false."
    }
  }

  dynamic "rule" {
    for_each = var.cloud_armor_rules
    content {
      action      = rule.value.action
      priority    = rule.value.priority
      description = rule.value.description

      match {
        expr {
          expression = rule.value.expression
        }
      }
    }
  }

  # The URL map sends any unmatched hostname to default_backend_key. This rule
  # answers 404 for hostnames no producer serves instead of forwarding them.
  dynamic "rule" {
    for_each = var.block_unknown_hosts ? [1] : []
    content {
      action      = "deny(404)"
      priority    = var.unknown_host_rule_priority
      description = "Return 404 for hostnames not configured in psc_backends"

      match {
        expr {
          expression = local.unknown_host_expr
        }
      }
    }
  }

  # Cloud Armor accepts at most 10 IP ranges per rule, so longer allowlists
  # (e.g. Zscaler egress ranges) are split into several allow rules.
  dynamic "rule" {
    for_each = chunklist(var.allowed_source_ip_ranges, 10)
    content {
      action      = "allow"
      priority    = 2147483646 - rule.key
      description = "Allow configured source IP ranges, part ${rule.key + 1} (defaults to * for public WAF)"

      match {
        versioned_expr = "SRC_IPS_V1"
        config {
          src_ip_ranges = rule.value
        }
      }
    }
  }

  rule {
    action      = "deny(403)"
    priority    = 2147483647
    description = "Default deny rule when allowed_source_ip_ranges is restricted"

    match {
      versioned_expr = "SRC_IPS_V1"
      config {
        src_ip_ranges = ["*"]
      }
    }
  }
}

# -----------------------------------------------------------------------------
# Private Service Connect (PSC) NEGs & HTTPS Backend Services (for_each)
# -----------------------------------------------------------------------------
resource "google_compute_region_network_endpoint_group" "psc_neg" {
  for_each = var.psc_backends

  project = local.project_id
  # The suffix is a hash of every argument whose change replaces this NEG
  # (target service attachment, region, network, subnetwork), so
  # create_before_destroy can create the new NEG next to the old one instead
  # of failing on a duplicate name.
  name = "psc-neg-${each.key}-${substr(sha1(jsonencode([
    each.value.service_attachment,
    var.region,
    google_compute_network.vpc_a.id,
    google_compute_subnetwork.edge_subnet.id,
  ])), 0, 8)}"
  region                = var.region
  network_endpoint_type = "PRIVATE_SERVICE_CONNECT"
  psc_target_service    = each.value.service_attachment
  network               = google_compute_network.vpc_a.id
  subnetwork            = google_compute_subnetwork.edge_subnet.id

  lifecycle {
    create_before_destroy = true
  }
}

resource "google_compute_backend_service" "psc" {
  for_each = var.psc_backends

  project               = local.project_id
  name                  = "bs-psc-${each.key}"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  # End-to-end HTTPS: External LB re-encrypts traffic over TLS to the PSC target
  protocol        = "HTTPS"
  security_policy = google_compute_security_policy.cloud_armor.id

  tls_settings {
    sni = var.psc_backends[each.key].backend_sni
    subject_alt_names {
      dns_name = var.psc_backends[each.key].backend_sni
    }
    # Remove this line if PSC NEG backend authentication is rejected:
    authentication_config = "//networksecurity.googleapis.com/${google_network_security_backend_authentication_config.psc[each.key].id}"
  }

  backend {
    group = google_compute_region_network_endpoint_group.psc_neg[each.key].id
  }

  lifecycle {
    create_before_destroy = true
  }
}

# -----------------------------------------------------------------------------
# External HTTPS Load Balancer (Global Application LB)
# -----------------------------------------------------------------------------
resource "tls_private_key" "edge" {
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "tls_self_signed_cert" "edge" {
  private_key_pem = tls_private_key.edge.private_key_pem

  subject {
    common_name  = var.tls_common_name
    organization = "Edge Ingress Demo"
  }

  dns_names = distinct(concat(
    [var.tls_common_name],
    flatten([for b in values(var.psc_backends) : b.hosts])
  ))

  validity_period_hours = 8760

  allowed_uses = [
    "key_encipherment",
    "digital_signature",
    "server_auth",
  ]
}

resource "google_compute_ssl_certificate" "edge" {
  project     = local.project_id
  name_prefix = "edge-https-cert-"
  private_key = tls_private_key.edge.private_key_pem
  certificate = tls_self_signed_cert.edge.cert_pem

  depends_on = [google_project_service.apis]

  lifecycle {
    create_before_destroy = true
  }
}

resource "google_compute_url_map" "https_lb" {
  project         = local.project_id
  name            = "edge-https-url-map"
  default_service = google_compute_backend_service.psc[var.default_backend_key].id

  dynamic "host_rule" {
    for_each = var.psc_backends
    content {
      hosts        = host_rule.value.hosts
      path_matcher = host_rule.key
    }
  }

  dynamic "path_matcher" {
    for_each = var.psc_backends
    content {
      name            = path_matcher.key
      default_service = google_compute_backend_service.psc[path_matcher.key].id
    }
  }
}

resource "google_compute_target_https_proxy" "https_lb" {
  project          = local.project_id
  name             = "edge-target-https-proxy"
  url_map          = google_compute_url_map.https_lb.id
  ssl_certificates = [google_compute_ssl_certificate.edge.id]
  ssl_policy       = google_compute_ssl_policy.edge.id
}

resource "google_compute_global_address" "lb_ip" {
  project = local.project_id
  name    = "edge-https-lb-ip"

  depends_on = [google_project_service.apis]
}

resource "google_compute_global_forwarding_rule" "https_lb" {
  project               = local.project_id
  name                  = "edge-https-forwarding-rule"
  ip_protocol           = "TCP"
  load_balancing_scheme = "EXTERNAL_MANAGED"
  port_range            = "443"
  target                = google_compute_target_https_proxy.https_lb.id
  ip_address            = google_compute_global_address.lb_ip.id
}
