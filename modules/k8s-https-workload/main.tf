resource "kubernetes_namespace" "this" {
  metadata {
    name = var.namespace
  }
}

# -----------------------------------------------------------------------------
# NGINX Ingress Controller (Helm) with GKE Standalone NEG on Port 443
# -----------------------------------------------------------------------------
resource "helm_release" "ingress_nginx" {
  name             = "ingress-nginx"
  repository       = "https://kubernetes.github.io/ingress-nginx"
  chart            = "ingress-nginx"
  version          = var.ingress_nginx_chart_version
  namespace        = "ingress-nginx"
  create_namespace = true

  values = [
    yamlencode({
      controller = {
        service = {
          type = "ClusterIP"
          annotations = {
            # Annotation values must be strings: GKE expects this one as JSON text
            "cloud.google.com/neg" = jsonencode({
              exposed_ports = {
                "443" = {}
              }
            })
          }
        }
      }
    })
  ]
}

# -----------------------------------------------------------------------------
# TLS Certificates (End-to-End HTTPS inside GKE: Ingress + Flask App)
# -----------------------------------------------------------------------------
# Served by NGINX Ingress to the internal load balancer (hop 3). ca.crt is the
# internal CA that NGINX uses to verify Flask (hop 4) via proxy-ssl-secret.
resource "kubernetes_secret" "ingress_tls" {
  metadata {
    name      = "${var.app_name}-ingress-tls"
    namespace = kubernetes_namespace.this.metadata[0].name
  }

  type = "kubernetes.io/tls"

  data = {
    "tls.crt" = var.ingress_tls_certificate
    "tls.key" = var.ingress_tls_private_key
    "ca.crt"  = var.tls_ca_certificate
  }
}

# Served by Flask/Gunicorn to NGINX Ingress (hop 4)
resource "kubernetes_secret" "app_tls" {
  metadata {
    name      = "${var.app_name}-tls"
    namespace = kubernetes_namespace.this.metadata[0].name
  }

  type = "kubernetes.io/tls"

  data = {
    "tls.crt" = var.app_tls_certificate
    "tls.key" = var.app_tls_private_key
  }
}

# -----------------------------------------------------------------------------
# Flask HTTPS Application (Port 8443 over TLS)
# -----------------------------------------------------------------------------
resource "kubernetes_config_map" "flask_code" {
  metadata {
    name      = "${var.app_name}-code"
    namespace = kubernetes_namespace.this.metadata[0].name
  }

  data = {
    "app.py" = <<-EOT
      from flask import Flask, jsonify, request

      app = Flask(__name__)

      @app.route("/healthz")
      def healthz():
          return jsonify({"status": "ok", "tls": request.is_secure}), 200

      @app.route("/")
      def index():
          return jsonify({
              "message": "Hello from Flask over end-to-end HTTPS!",
              "scheme": request.scheme,
              "is_secure": request.is_secure,
              "host": request.host
          }), 200
    EOT
  }
}

resource "kubernetes_deployment" "flask_app" {
  metadata {
    name      = var.app_name
    namespace = kubernetes_namespace.this.metadata[0].name
    labels = {
      app = var.app_name
    }
  }

  spec {
    replicas = 2

    selector {
      match_labels = {
        app = var.app_name
      }
    }

    template {
      metadata {
        labels = {
          app = var.app_name
        }
      }

      spec {
        container {
          name    = "flask"
          image   = "python:3.12-slim"
          command = ["/bin/sh", "-c"]
          args = [
            "pip install --no-cache-dir flask==3.1.0 gunicorn==23.0.0 && gunicorn --bind 0.0.0.0:8443 --certfile=/certs/tls.crt --keyfile=/certs/tls.key app:app"
          ]
          working_dir = "/app"

          port {
            container_port = 8443
          }

          readiness_probe {
            http_get {
              path   = "/healthz"
              port   = 8443
              scheme = "HTTPS"
            }
            initial_delay_seconds = 15
            period_seconds        = 10
          }

          liveness_probe {
            http_get {
              path   = "/healthz"
              port   = 8443
              scheme = "HTTPS"
            }
            initial_delay_seconds = 25
            period_seconds        = 15
          }

          volume_mount {
            name       = "app-code"
            mount_path = "/app"
            read_only  = true
          }

          volume_mount {
            name       = "tls-certs"
            mount_path = "/certs"
            read_only  = true
          }
        }

        volume {
          name = "app-code"
          config_map {
            name = kubernetes_config_map.flask_code.metadata[0].name
          }
        }

        volume {
          name = "tls-certs"
          secret {
            secret_name = kubernetes_secret.app_tls.metadata[0].name
          }
        }
      }
    }
  }
}

resource "kubernetes_service" "flask_app" {
  metadata {
    name      = var.app_name
    namespace = kubernetes_namespace.this.metadata[0].name
  }

  spec {
    selector = {
      app = var.app_name
    }

    port {
      name        = "https"
      port        = 443
      target_port = 8443
    }

    type = "ClusterIP"
  }
}

# -----------------------------------------------------------------------------
# NGINX Ingress Resource (Re-encrypts over HTTPS to Flask Pod)
# -----------------------------------------------------------------------------
resource "kubernetes_ingress_v1" "flask_app" {
  depends_on = [helm_release.ingress_nginx]

  metadata {
    name      = var.app_name
    namespace = kubernetes_namespace.this.metadata[0].name
    annotations = {
      # Enforces HTTPS between NGINX Ingress and the Flask backend pod
      "nginx.ingress.kubernetes.io/backend-protocol"       = "HTTPS"
      "nginx.ingress.kubernetes.io/ssl-redirect"           = "true"
      "nginx.ingress.kubernetes.io/proxy-ssl-name"         = "${kubernetes_service.flask_app.metadata[0].name}.${kubernetes_namespace.this.metadata[0].name}.svc.cluster.local"
      "nginx.ingress.kubernetes.io/proxy-ssl-server-name"  = "on"
      "nginx.ingress.kubernetes.io/proxy-ssl-secret"       = "${kubernetes_namespace.this.metadata[0].name}/${kubernetes_secret.ingress_tls.metadata[0].name}"
      "nginx.ingress.kubernetes.io/proxy-ssl-protocols"    = "TLSv1.2 TLSv1.3"
      "nginx.ingress.kubernetes.io/proxy-ssl-verify"       = "on"
      "nginx.ingress.kubernetes.io/proxy-ssl-verify-depth" = "1"
    }
  }

  spec {
    ingress_class_name = "nginx"

    tls {
      hosts       = [var.ingress_host]
      secret_name = kubernetes_secret.ingress_tls.metadata[0].name
    }

    rule {
      host = var.ingress_host

      http {
        path {
          path      = "/"
          path_type = "Prefix"

          backend {
            service {
              name = kubernetes_service.flask_app.metadata[0].name
              port {
                number = 443
              }
            }
          }
        }
      }
    }
  }
}
