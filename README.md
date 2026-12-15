# Multi-Project GCP End-to-End HTTPS Architecture (Terraform Only)

### Requested Architecture Diagram
This is the architecture diagram requested for the assignment. Everything below implements it with HTTPS all the way through, from the external user to the app.

![Requested architecture: external user, Cloud Armor and external HTTPS load balancer in Project A, Private Service Connect, then internal HTTPS load balancer, GKE, NGINX Ingress and the Flask app in Project B](docs/images/requested-architecture.png)

This repository implements a **100% Terraform-managed**, multi-project GCP architecture with HTTPS and backend certificate verification on each network hop. The current implementation routes to producers by hostname. This README also documents a proposed alternative that uses one shared hostname (for example, `api.example.com`) and routes by URL path.

### Current topology (implemented): one hostname per producer
```text
External User
   │ HTTPS (b.example.com)
   ▼
[Project A | VPC A]
  Cloud Armor WAF ──► Global External HTTPS Load Balancer
                            │ HTTPS over PSC (consumer NEG)
                            ▼
[Project B | VPC B]
  PSC Service Attachment ──► Regional Internal HTTPS Load Balancer
                                   │ HTTPS (GKE standalone zonal NEG)
                                   ▼
                             Private GKE Cluster
                                   │ HTTPS
                                   ▼
                             NGINX Ingress Controller
                                   │ HTTPS (port 8443)
                                   ▼
                             Flask + Gunicorn App Pod
```

Future producers use their own hostnames in this current topology (for example, Project C could use `c.example.com`).

### Proposed alternative (not implemented): one shared hostname, routes by path
```text
https://api.example.com/api/b/... ──┐
                                     ├──► [Project A: Cloud Armor + Global HTTPS LB]
https://api.example.com/api/c/... ──┘      URL map: host + path
                                             /api/b/* │ /api/c/*
                                            ┌─────────┴─────────┐
                                            ▼                   ▼
                                         PSC NEG B           PSC NEG C
                                            ▼                   ▼
                                [Project B: PSC SA]  [Project C: PSC SA]
                                  → Internal LB       → Internal LB
                                  → GKE/NGINX         → GKE/NGINX
```

Project C is illustrative of a future producer; the current repository contains the Project B deployment. The proposed shared-host/path-based URL-map changes are documented below and are not yet implemented in `modules/edge-ingress`.

---

## 1. End-to-End HTTPS: Hop-by-Hop Breakdown

| Hop | From → To | Mechanism |
|---|---|---|
| **1** | External User → External LB | `google_compute_target_https_proxy` with a certificate for the configured frontend hostname (currently `b.example.com`; `api.example.com` in the proposed alternative), protected by Cloud Armor |
| **2** | External LB → PSC → Internal LB | External `google_compute_backend_service` sets `protocol = "HTTPS"` and verifies the producer ILB certificate with SNI, SAN, and a global Certificate Manager trust config whose anchor is Project B's internal demo CA |
| **3** | Internal LB → GKE NGINX Ingress | Regional `google_compute_region_backend_service` (`INTERNAL_MANAGED`) sets `protocol = "HTTPS"` and verifies the NGINX certificate with SNI, SAN, and a **regional** Certificate Manager trust config and backend authentication config (regional internal load balancers require regional resources) anchored on the internal demo CA |
| **4** | NGINX Ingress → Flask Pod | `kubernetes_ingress_v1` sets `backend-protocol: "HTTPS"` and enables `proxy-ssl-verify`; NGINX verifies the Flask certificate before forwarding to Gunicorn on port `8443` |

In the current implementation, the hostname distinguishes producers. In the proposed alternative, all producers share `api.example.com` and the edge URL map selects a producer using the path prefix.

### SNI, SAN, and CA Validation Order
Certificate verification is more than matching a hostname. Each backend TLS client performs these checks in order:

```text
1. SNI says which hostname the client expects.
2. The server presents its leaf certificate.
3. SAN verifies that the certificate contains that expected hostname.
4. The CA trust check verifies that a trusted CA signed the certificate chain.
5. The client also checks validity dates and other TLS certificate constraints.

SNI: expected hostname
  │
  ▼
Leaf certificate:
  SAN: expected hostname
  Issuer: trusted internal CA
  │
  ├── SAN check: does the certificate cover the expected hostname?
  └── CA check: does the chain terminate at a trusted CA?
```

The **SNI** value identifies the requested hostname, while the **SAN** proves that the presented certificate is valid for that hostname. The **CA** proves that a trusted authority signed the certificate; it does not select or prove the hostname by itself.

- **Hop 2:** Project A sends `b.example.com` as SNI, checks the Project B ILB certificate's SAN, and validates its chain against the internal CA public certificate received from Project B's remote state.
- **Hop 3:** Project B's internal load balancer sends `b.example.com` as SNI, checks the NGINX certificate's SAN, and validates its chain against the internal CA configured in Project B.
- **Hop 4:** NGINX sends `flask-https-app.app-https.svc.cluster.local` as SNI, checks the Flask certificate's SAN, and validates its chain against `ca.crt` in the ingress Secret.

### Certificates: Who Serves What

There are **four TLS connections** and **five certificates**: four leaf certificates that servers present, plus one internal CA certificate that is never presented and is only used to verify the internal leaves.

| Hop | TLS client (verifies) | TLS server (presents) | Certificate presented | Name checked | Verified against |
|---|---|---|---|---|---|
| **1** | External user (browser / `curl`) | Global external HTTPS LB (Project A) | `tls_self_signed_cert.edge` (self-signed) | `b.example.com` | Nothing trusts it, so clients warn (`curl -k` for testing) |
| **2** | Global external HTTPS LB (Project A) | Regional internal HTTPS LB (Project B), reached over PSC | `tls_locally_signed_cert.ilb` | SNI/SAN `b.example.com` | Internal CA, via Project A's global trust config + backend authentication config |
| **3** | Regional internal HTTPS LB (Project B) | NGINX Ingress controller | `tls_locally_signed_cert.ingress` (Secret `flask-https-app-ingress-tls`) | SNI/SAN `b.example.com` | Internal CA, via Project B's **regional** trust config + backend authentication config |
| **4** | NGINX Ingress controller | Flask / Gunicorn pod (port `8443`) | `tls_locally_signed_cert.app` (Secret `flask-https-app-tls`) | `flask-https-app.app-https.svc.cluster.local` | Internal CA (`ca.crt` in the ingress Secret, `proxy-ssl-verify on`) |

**Where each certificate is created and who knows the CA:**
- **Frontend certificate:** created in Project A (`modules/edge-ingress`), self-signed because the demo has no real domain. With a real domain, replace it with a Google-managed certificate.
- **Internal CA and the three internal leaves:** created in Project B (`modules/producer-platform`). The CA **private key** is stored in Project B's `infra/` Terraform state. Anyone who can read that state can issue certificates that every internal TLS verifier trusts, so this is a demo-only PKI design. For production, manage the CA with a dedicated PKI system such as Certificate Authority Service or cert-manager, protect its private key with IAM/KMS, and keep it out of ordinary Terraform state.
- **Project A's configuration** uses only the CA's **public certificate** from Project B's remote state (`tls_ca_certificate`) as its trust anchor; no Project A resource holds a private key of Project B. This is a configuration boundary, not an access boundary: `terraform_remote_state` downloads Project B's whole state file, so whoever runs Project A's stack can read everything in it, including the CA and leaf private keys. In this repository one CI identity runs every stack, so the two are the same. To make it a real boundary, publish the CA certificate somewhere Project A can read on its own (for example a Secret Manager secret or a GCS object) and remove Project A's read access to Project B's state.
- **The `k8s/` stack** reads the NGINX and Flask certificates and the CA certificate from Project B's `infra/` state and stores them as Kubernetes Secrets.
- **Health checks** (Google probers → NGINX on `443`) use HTTPS but do not verify certificates; Google health checks don't support backend certificate verification.

### Packet Journey: External User to Flask Pod
There are **four separate TLS connections**. Each load balancer or proxy terminates its incoming TLS connection and originates a new TLS connection to the next hop. PSC transports the second connection; PSC itself does not terminate TLS. Both load balancers enforce TLS 1.2 or newer with a `MODERN` SSL policy, and each backend connection verifies the next hop's certificate identity.

| Step | Connection and TLS | Address behavior |
|---|---|---|
| **1** | User → global external HTTPS LB (**TLS 1**) | The user connects to Project A's global IP on port `443`. The frontend certificate is presented and Cloud Armor evaluates the HTTP request after frontend TLS termination. Cloud Armor sees the client source IP; the load balancer also carries client information in forwarded headers such as `X-Forwarded-For`. |
| **2** | External LB → PSC NEG → producer ILB (**TLS 2**) | The external LB opens a new HTTPS backend connection through the consumer PSC NEG. The PSC NEG endpoint has an address allocated from Project A's subnet, `10.10.0.0/24` (for example, `10.10.0.x`). This is the consumer endpoint address, **not the original user's source IP**. PSC carries the connection to Project B's service attachment and internal-LB frontend. |
| **3** | PSC service attachment → internal-LB proxy → GKE NGINX NEG (**TLS 3**) | The service attachment's PSC NAT subnet (`10.20.17.0/24`) provides source NAT for incoming consumer traffic; the producer-side connection is seen with a PSC NAT source address. The regional internal HTTPS LB then terminates that TLS connection and its Envoy proxy originates a separate HTTPS backend connection from the proxy-only subnet (`10.20.16.0/24`) to an NGINX ingress endpoint on port `443`. That proxy-only address is the source of a new proxied connection, not another translation of the user's TCP connection. The endpoint is a GKE Pod IP in the configured pod range (`10.24.0.0/14`). |
| **4** | NGINX Ingress → Flask Pod (`:8443`, **TLS 4**) | NGINX terminates the incoming TLS connection and, because the Ingress sets `backend-protocol = "HTTPS"`, creates a new HTTPS connection to a Flask backend endpoint on port `8443`. The NGINX and Flask Pod IPs are allocated from the GKE pod range. |

**Important address distinction:** `10.10.0.x → 10.20.17.x → 10.20.16.x → 10.24.x.x` is a useful way to remember which network ranges participate, but it is **not one packet's source IP being NATed through every range**. `10.10.0.x` is the PSC consumer endpoint address; PSC applies source NAT on the producer side; then the internal LB proxy creates a new backend connection sourced from `10.20.16.x`. The end-user IP is not preserved as the L3 source all the way to Flask.

> **Why two special subnets in VPC B?**
> 1. `REGIONAL_MANAGED_PROXY` (`proxy_only_subnet`): Required by GCP's Regional Internal Application Load Balancer (`INTERNAL_MANAGED`) to host its Envoy proxies.
> 2. `PRIVATE_SERVICE_CONNECT` (`psc_nat_subnet`): Required by `google_compute_service_attachment` to perform source NAT for incoming consumer traffic.

### Why Both Sides Have a PSC Resource in Terraform (One Diagram Box = Two Halves)
Although the diagram shows a single **Private Service Connect** box between Project A and Project B, in GCP/Terraform that single connection consists of **two paired halves**:
1. **Producer half (Project B):** `google_compute_service_attachment` (`modules/producer-platform/main.tf`) publishes VPC B's Internal HTTPS Load Balancer.
2. **Consumer half (Project A):** `google_compute_region_network_endpoint_group` with `network_endpoint_type = "PRIVATE_SERVICE_CONNECT"` (`modules/edge-ingress/main.tf`) connects Project A's External HTTPS Load Balancer to Project B's Service Attachment URI.
*(The optional `outbound_psc_targets` block in `modules/producer-platform/main.tf` defaults to `{}` and creates nothing unless Mutual PSC between workload projects is enabled.)*

### Why Project A Creates a NEG in Terraform, While Project B (and Future Producers) Do Not
- **Project A (`PRIVATE_SERVICE_CONNECT` NEG — Terraform-managed):** Project A has no GKE cluster. Terraform directly creates `google_compute_region_network_endpoint_group.psc_neg` in `modules/edge-ingress/main.tf` because it points to a static **PSC Service Attachment URI** in a producer project.
- **Project B+ (`GCE_VM_IP_PORT` Standalone NEG — GKE-managed):** Producer projects **do not** create a NEG resource in Terraform. Instead, `modules/k8s-https-workload/main.tf` sets the `cloud.google.com/neg: '{"exposed_ports": {"443": {}}}'` annotation on the `ingress-nginx` Service. **GKE's NEG controller** automatically creates the zonal NEG(s) and continuously syncs ephemeral NGINX Pod IPs as pods scale or restart — something Terraform should never manage manually. The resulting NEG self-link(s) are then passed via `var.gke_neg_ids` to attach to the Internal HTTPS LB.

### How VPC B Allows Project A to Call It (3 Layers of Permission)
VPC B allows Project A to call it through **3 layers of explicit permission** in `modules/producer-platform/main.tf`:

1. **PSC Service Attachment Whitelist (`consumer_accept_lists`):**
   - `connection_preference = "ACCEPT_MANUAL"` denies all consumers by default.
   - `dynamic "consumer_accept_lists"` explicitly whitelists **Project A's Project ID** (passed via `allowed_consumers` in `projects/workload-project-b/infra/main.tf`) with a `connection_limit`.
   - If Project A is not in that list, GCP blocks the PSC NEG from connecting.
2. **PSC Source NAT (`psc_nat_subnet`: `10.20.17.0/24`):**
   - Once Project A is whitelisted, GCP tunnels Project A's traffic into VPC B and translates (source-NATs) it to an IP from `psc_nat_subnet` (`10.20.17.0/24`), delivering it to VPC B's Internal HTTPS Load Balancer (`google_compute_forwarding_rule.ilb`).
3. **VPC B Firewall Rule (`allow_ilb_and_hc`):**
   - `google_compute_firewall.allow_ilb_and_hc` allows TCP `443` / `8443` to GKE nodes (`target_tags = ["gke-private-node"]`) from:
     - `var.proxy_only_subnet_cidr` (`10.20.16.0/24`) — the Internal HTTPS LB's Envoy proxies
     - `35.191.0.0/16` and `130.211.0.0/22` — GCP health-check probes

> **Separate rule for the GKE control plane (`allow_master_webhook`):** on a private cluster the control plane can only reach nodes on `443` and `10250` by default. `google_compute_firewall.allow_master_webhook` also allows TCP `8443` from `master_ipv4_cidr_block` (`172.16.0.0/28`), because the API server calls the ingress-nginx admission webhook on that port for every Ingress. Without it, the `k8s/` apply times out while creating the Ingress.

> **Key detail:** VPC B's firewall **never** needs to allow Project A's IP range (`10.10.0.0/24`), because GKE pods only ever see traffic coming from VPC B's own Internal LB Envoy proxies (`10.20.16.x`).

### Edge Security: Cloud Armor WAF & Optional IP Allowlisting (Zscaler / VPN)
Unlike a L3/L4 VPC firewall (which only checks IPs and ports), **Cloud Armor** is a **Layer 7 Web Application Firewall (WAF)** attached to Project A's External HTTPS Load Balancer (`modules/edge-ingress/main.tf`). It inspects decrypted HTTP/HTTPS requests and drops malicious traffic at the edge before it ever crosses PSC into Project B:
- **Priority `900` (Unknown Hostnames):** `deny(404)` for any request whose `Host` header is not one of the `psc_backends` hostnames. Without it, the URL map would forward unknown hostnames to `default_backend_key` (Project B). Turn it off with `block_unknown_hosts = false` in `projects/edge-project-a`. Cloud Armor rejects an expression part longer than 1,024 characters, so `plan` fails with a clear message if the host list grows past that (roughly 30 hostnames).
- **Priority `1000` & `1001` (OWASP WAF Rules):** Preconfigured rules blocking **SQL Injection (`sqli-v33-stable`)** and **Cross-Site Scripting (`xss-v33-stable`)** attacks (`403`).
- **Priority `2147483646` (Optional IP Allowlist):** Allows `var.allowed_source_ip_ranges` (configured in `projects/edge-project-a/variables.tf`). By default this is `["*"]` (public internet access after WAF inspection, matching the external user in the diagram). To restrict access exclusively to corporate VPN / Zscaler egress IPs, override `allowed_source_ip_ranges = ["<CIDR>"]`. Cloud Armor accepts at most 10 ranges per rule, so the module splits a longer list into several allow rules of 10 (priorities `2147483646`, `2147483645`, and so on); the variable accepts up to 100 ranges.
- **Priority `2147483647` (Default Deny):** `deny(403)` for any source IP not matched by `allowed_source_ip_ranges`.

### GKE Node Security: Dedicated Service Account
GKE nodes are Compute Engine VMs that need a GCP Service Account to push logs/metrics to Cloud Logging & Monitoring, pull container images, and register with the control plane.
- **Why not the default Compute Engine SA?** If `service_account` is omitted, GKE attaches the default Compute Engine Service Account, which carries `roles/editor` (near-admin access across the entire project). Any compromised pod querying the node metadata server could inherit those permissions.
- **What we do instead (`modules/producer-platform/main.tf`):** Create a dedicated `google_service_account.gke_nodes` and grant `roles/container.defaultNodeServiceAccount`. This reduces the risk of using the default Editor service account, but it is not a claim of zero-trust or a fully least-privilege deployment.

---

## 2. Folder Structure & Why It Is Divided This Way

```text
├── bootstrap/                      # Hardened GCS state bucket + Workload Identity Federation (WIF)
├── modules/                        # Reusable, DRY infrastructure blueprints
│   ├── edge-ingress/               # Project A: VPC A, Cloud Armor, PSC NEGs, External HTTPS LB
│   ├── producer-platform/          # Project B+: VPC, Subnets, GKE, ILB HTTPS, PSC Attachment, Mutual PSC
│   └── k8s-https-workload/         # Terraform-only K8s: Helm NGINX Ingress, TLS Secrets, Flask HTTPS app
└── projects/                       # Live project deployments (isolated state per stack)
    ├── workload-project-b/
    │   ├── infra/                  # Producer B GCP infra: Project, VPC, GKE, ILB HTTPS, PSC Attachment
    │   └── k8s/                    # Producer B K8s workloads (reads infra/ remote state)
    └── edge-project-a/             # Consumer / Edge (reads producer infra/ outputs via remote state)
```

### Why `modules/` + `projects/` instead of numbered folders (`01-`, `02-`, `03-`)?
This repository was designed from day one with **future projects (C, D, E...)** in mind — both for **scaling** and **fault tolerance**:
- **Fault Tolerance & Blast Radius Isolation:** If a misconfiguration, bad GKE upgrade, or quota exhaustion happens in Project B, it cannot take down Project C or the Edge perimeter in Project A. Each project has its own VPC, IAM boundary, and GCS Terraform state file.
- **Independent Scaling & Regional Expansion:** New workload projects can be spun up in different regions (or as active-active regional replicas for failover) and plugged into Project A's Global External HTTPS Load Balancer without touching existing workloads.
- **By role, not by number:** Numbered folders (`01-`, `02-`, `03-`) break down as soon as you scale beyond two projects because multi-project infrastructure is a **Producer–Consumer (Hub-and-Spoke) graph**, not a linear pipeline.
- **Dependency direction:** Even though traffic flows `A → B`, **Terraform dependency flows `B → A`**, because Project A's PSC NEG requires Project B's `service_attachment` URI.
- **DRY at scale:** Adding Project C or D only requires a thin wrapper in `projects/workload-project-c/` calling `modules/producer-platform`, with zero duplicated LB or VPC code.

---

## 3. State Separation & Protection (GCS + WIF)

### State Separation per Project
Each stack under `projects/` has its own `backend.tf` pointing to a central GCS bucket with a unique `prefix`:
- `projects/workload-project-b/infra`
- `projects/workload-project-b/k8s`
- `projects/edge-project-a`

### Why Split Producer Projects into `infra/` and `k8s/`?
1. **Fixes the Terraform Provider Chicken-and-Egg Error:** Terraform configures `provider "kubernetes"` and `provider "helm"` *before* creating any resources. If `infra` and `k8s` share one state, `providers.tf` tries to read `gke_endpoint` and `gke_ca_certificate` from a GKE cluster that does not exist yet. Splitting them lets `infra/` create GKE first so `k8s/` reads **already-known** values from `terraform_remote_state` at plan time.
2. **Different Change Cadence & Blast Radius:** `infra/` (VPC, GKE, Load Balancers, PSC) changes rarely and is high-risk, while `k8s/` (Flask app, Ingress, TLS secrets) changes often. Separate states mean an app deploy can never accidentally touch VPCs or PSC.
3. **Cleaner RBAC / Team Ownership:** Platform teams can own `infra/` (GCP IAM) while app teams deploy to `k8s/` (Kubernetes RBAC) without needing GCP Project/VPC permissions.

**Benefits:** Smaller blast radius, independent state locking (Project C's `apply` never blocks Project B), and faster `terraform plan`.

### State Bucket Hardening & Workload Identity Federation (WIF)
In `bootstrap/main.tf`, the GCS state bucket gets **no grants beyond the CI/CD service account**, so the workflow on the protected branch is the only identity Terraform adds for reading or changing state. This does not remove access that comes from elsewhere: Owners and Editors of the seed project (including whoever ran bootstrap) can still read and write the bucket through their project roles. For real isolation, keep the bucket in a dedicated seed project with no human Owners or Editors, or add an IAM deny policy for human principals:
- **Keyless CI/CD via WIF:** A `google_iam_workload_identity_pool` + OIDC provider for GitHub Actions restricts `attribute_condition` to both `var.github_repository` **and** `var.allowed_branch_ref` (default `refs/heads/main`). No long-lived JSON service account keys exist.
- **Privileged CI IAM (Why No Broad Human State Reader Group):**
  - `roles/storage.objectAdmin` on the state bucket is granted **only** to the CI/CD Service Account (`tf_ci`), along with the deployment roles (`serviceUsageAdmin`, `compute.*`, `container.admin`, `iam.serviceAccountAdmin`, `iam.serviceAccountUser`) on the folder when `folder_id` is set, and `billing.user` when `billing_account` is set. With only `org_id` set, `tf_ci` gets `projectCreator` (and optionally `projectIamAdmin`) at the organization; it still owns the projects it creates, which covers the deployment.
  - `roles/resourcemanager.projectCreator` is granted by default (on the folder, or on the organization when only `org_id` is set) because this repository creates Project A and Project B with Terraform. The project creator receives project-owner access. `roles/resourcemanager.projectIamAdmin` remains opt-in because it can grant additional roles; enable it only when Terraform must manage project IAM policy.
  - Broad human `storage.objectViewer` access is intentionally **not** granted, because Terraform state stores `tls_private_key` values in plaintext (`sensitive = true` hides CLI output, not state). In production, replace `tls_private_key` with Google-managed SSL certificates / `cert-manager` / Secret Manager.
- **Bucket Safeguards:**
  - `uniform_bucket_level_access = true` & `public_access_prevention = "enforced"`
  - `versioning { enabled = true }` (recovers previous `.tfstate` revisions)
  - `soft_delete_policy` (7-day recovery window)
  - `lifecycle { prevent_destroy = true }`

---

## 4. Terraform Design Choices: `for_each`, `dynamic`, `count`, & `lifecycle`

### Why `for_each` Instead of `count`
In `modules/edge-ingress`, PSC NEGs and Backend Services use `for_each = var.psc_backends` (keyed by project name like `"project-b"`, `"project-c"`).

**What goes wrong with `count`?**
`count` tracks resources by **numeric index** (`[0]`, `[1]`, `[2]`). Suppose you have `["project-b", "project-c", "project-d"]` and you remove `"project-c"`:
- Before: `[0] = project-b`, `[1] = project-c`, `[2] = project-d` (the live `project-d` in GCP).
- After removing `"project-c"`: `[0] = project-b`, `[1] = project-d`, and `[2]` no longer exists.
- Terraform sees `[1]` changed from `project-c` to `project-d` (immutable `name` → **destroy & recreate**) and `[2]` is gone (**destroy live `project-d`**).
- Result: **Removing `project-c` causes an outage on `project-d`.**

With **`for_each`**, resources are keyed by stable strings (`["project-b"]`, `["project-d"]`), so removing `"project-c"` **only destroys `["project-c"]`**. (`count` should only be used for simple boolean on/off toggles.)

### Where `dynamic` Blocks Are Used (and Why)
`dynamic` is used **only for repeatable nested blocks inside a single resource** (never for top-level resources, which use `for_each`):
1. `google_compute_url_map` (`modules/edge-ingress`): the current `dynamic "host_rule"` and `dynamic "path_matcher"` blocks implement host-based routing. The shared-host topology below requires adding path rules to a single host matcher; that change is not yet implemented in the module.
2. `google_compute_security_policy` (`modules/edge-ingress`): `dynamic "rule"` injects Cloud Armor WAF rules (SQLi, XSS, etc.) from a list variable.
3. `google_compute_service_attachment` (`modules/producer-platform`): `dynamic "consumer_accept_lists"` whitelists multiple consumer project IDs + connection limits.
4. `google_container_cluster` (`modules/producer-platform`): `dynamic "cidr_blocks"` inside `master_authorized_networks_config`.
5. `google_compute_region_backend_service` (`modules/producer-platform`): `dynamic "backend"` attaches GKE standalone NEGs.

### Where `lifecycle` Blocks Are Used
- **`create_before_destroy = true`** on `google_compute_backend_service`, `google_compute_region_network_endpoint_group`, `google_compute_ssl_certificate`, and `google_compute_region_ssl_certificate`: GCP rejects deleting a backend service, NEG, or SSL cert while a URL Map or HTTPS Proxy still references it. `create_before_destroy` creates the replacement, swaps the reference, and then deletes the old resource. This only works when the replacement can exist next to the old resource, which means it needs a different name:
  - **SSL certificates** use `name_prefix`, so every replacement gets a new name automatically.
  - **The PSC NEG** is named `psc-neg-<key>-<hash>`, where the hash covers every argument whose change replaces it (target service attachment, region, network and subnetwork). Changing any of them also changes the name, so the new NEG is created next to the old one. The `psc_backends` keys are checked at plan time (lowercase letters, digits and hyphens, at most 46 characters) so the name stays within GCP's 63-character limit.
    - **Upgrading an existing deployment:** environments created before the hash suffix was added have NEGs named `psc-neg-<key>`, so the next `apply` replaces every PSC NEG. Terraform creates the new NEG, moves the backend service to it, then deletes the old one, but the new PSC connection may need a moment before it carries traffic, so expect a short burst of `5xx` errors. Apply it in a maintenance window on a live environment.
  - **Backend services** (`bs-psc-<key>`, `bs-ilb-https-<project>`) keep fixed names. Changing their backends, TLS settings or Cloud Armor policy is an in-place update and needs no replacement; only changing the name forces one (plus `load_balancing_scheme` on the regional backend service), and that would fail with "already exists". Change the name in the same commit if you ever need to replace one.
- **`prevent_destroy = true`** on `google_storage_bucket.tf_state` in `bootstrap/main.tf` (the central state bucket is never ephemeral).
  - **Why `prevent_destroy` is intentionally NOT inside `modules/`:** In Terraform HCL, `prevent_destroy` **must be a literal `true` or `false`** — it cannot accept a variable (`prevent_destroy = var.is_prod` is invalid). If `prevent_destroy = true` were hardcoded inside a shared module like `modules/producer-platform`, then **no one could run `terraform destroy`** in ephemeral `dev`, `staging`, or reviewer test sandboxes without editing the shared module code first.
  - **How `dev`, `staging`, and `prod` are protected instead:**
    - **All environments (`dev`, `staging`, `prod`)** are protected by the **CI/CD & IAM layer** (keyless WIF, PR reviews, and no manual `terraform apply` from human laptops).
    - **`dev` / `staging` / sandboxes:** Call the shared `modules/` without `prevent_destroy` and allow automated `apply`/`destroy` in CI so ephemeral environments can be torn down cleanly to save cost.
    - **`prod`:** Adds **stricter CI/CD gates** (branch protection on `main`, required manual approval before `apply`, and `destroy` blocked/gated in the pipeline), while `prevent_destroy = true` is reserved for non-ephemeral singletons like `bootstrap/main.tf`.
  - **Same rule for GCP-side delete protection:** the modules are ephemeral building blocks, so they also turn off the provider's own delete guards: `google_project` uses `deletion_policy = "DELETE"` (the provider default is `PREVENT`) and `google_container_cluster` uses `deletion_protection = false` (the provider default is `true`). Whether an environment may be destroyed is decided by the pipeline (see [Running via GitHub Actions](#running-via-github-actions-cicd)), not by the module.
  - **Why `disable_on_destroy = false` on `google_project_service`:** in Google provider 6.x (used by `bootstrap/` and `edge-project-a/`) the default is `true`, which turns the API off when Terraform destroys the `google_project_service` resource; provider 7.0 changed the default to `false` (used by `workload-project-b/infra`). Setting it explicitly gives the same behavior in every stack, whichever provider version it uses. Turning off Compute or GKE while other resources in the project still depend on it can make `destroy` fail or hang, and in a shared or pre-existing project it would cut off services Terraform doesn't own. With `false`, Terraform stops managing the API but leaves it enabled. When the module created the project (`create_project = true`), deleting the project removes its APIs anyway, so this setting matters mainly with `create_project = false`.
- **`ignore_changes = [node_pool, initial_node_count]`** on `google_container_cluster`:
  - **Why `node_pool`:** `node_pool` is a built-in attribute of `google_container_cluster` in the GCP provider schema, which we intentionally omit from the cluster block because `google_container_node_pool.primary_nodes` manages the real node pool separately:
    - **1st `apply`:** `google_container_cluster.primary` finishes with `node_pool = []` (after `remove_default_node_pool = true`), and then `google_container_node_pool.primary_nodes` creates `primary-pool`.
    - **2nd `plan` / `apply`:** Terraform refreshes `google_container_cluster.primary` from GCP and sees `node_pool = [primary-pool]`. Because `ignore_changes` includes `node_pool`, Terraform ignores that difference and leaves the cluster untouched.
  - **Why `initial_node_count`:** `initial_node_count` is `ForceNew` in GCP. Two things can trigger a mismatch if it is not ignored:
    1. **GKE itself (via `remove_default_node_pool = true`):** Because `default-pool` was deleted right after creation, a state refresh or import can see `initial_node_count` as `0` / `null` while your `.tf` still says `1`.
    2. **A future config edit:** If another engineer later edits `initial_node_count = 1 → 3` thinking that's how you scale the cluster (instead of editing `google_container_node_pool.primary_nodes`), Terraform would otherwise **destroy and recreate the entire GKE cluster**.

---

## 5. Scaling & Extended Topologies (Beyond the Diagram)

### Current topology: one hostname per producer (implemented)
Project A currently uses a separate host rule for each producer. Project B is configured with `b.example.com`; a future Project C could use `c.example.com`. The edge URL map sends each hostname to its matching PSC backend. This is the behavior implemented by the current `psc_backends` input and URL-map resources.

### Proposed alternative: one shared hostname, routing by path
The target public API uses one DNS name, such as `api.example.com`, for all producer projects:

```text
https://api.example.com/api/b/... ──► Project A URL map ──► PSC NEG B ──► Project B
https://api.example.com/api/c/... ──► Project A URL map ──► PSC NEG C ──► Project C

Inside Project B, NGINX can route further:
  /api/b/orders/* ──► orders-svc
  /api/b/users/*  ──► users-svc
```

#### Required edge-module change
The current `modules/edge-ingress` input and URL map are host-per-backend: each `psc_backends` entry has its own `hosts`, and the module creates one host rule and matcher per backend. Do **not** set `hosts = ["api.example.com"]` on every backend; that would create duplicate host rules rather than path routing.

Refactor the URL-map inputs so PSC backends remain keyed by producer, while host routing is defined separately. The intended shape is:

```hcl
psc_backends = {
  project-b = {
    service_attachment = data.terraform_remote_state.project_b.outputs.psc_service_attachment
  }
  project-c = {
    service_attachment = data.terraform_remote_state.project_c.outputs.psc_service_attachment
  }
}

host_routes = {
  api = {
    hosts               = ["api.example.com"]
    default_backend_key = "project-b"
    path_rules = [
      { paths = ["/api/b", "/api/b/*"], backend_key = "project-b" },
      { paths = ["/api/c", "/api/c/*"], backend_key = "project-c" }
    ]
  }
}
```

Implement this as one `host_rule` for `api.example.com` and one `path_matcher` containing `path_rule` blocks. Each path rule's `service` references the corresponding `google_compute_backend_service.psc[key]`. Keep a deliberate default backend for unmatched paths, or route them to a dedicated not-found backend. The module must also derive the frontend certificate hostname from the host routes (or a dedicated hostname input), rather than relying on a separate hostname per backend.

#### Producer and application changes
- Set each producer's `ingress_host` to `api.example.com`. The incoming `Host` header is preserved through the load balancers, so the GKE Ingress rule and TLS certificate in **every producer** must accept that shared host. Project B's current example is `b.example.com`; update it for this topology.
- The URL map selects a backend but does **not** remove `/api/b` or `/api/c` from the request path. Configure the producer's NGINX Ingress and application to accept the prefix, or deliberately add a URL rewrite and make the app serve the rewritten path.
- The current Flask example only handles `/` and `/healthz`. It needs routes for the chosen API prefix, or a rewrite to `/`. Preserve a working health-check route: Project B's internal load-balancer health check currently requests `/healthz` using the configured ingress host.
- Create one DNS record for `api.example.com` pointing to Project A's global load-balancer IP. This repository currently outputs the IP but does not create that DNS record. Use a publicly trusted certificate for a real public endpoint; a matching SAN on the current self-signed certificate does not make it trusted by clients.

#### How to Add Project C, D, E...
Repeat these steps for each new producer:

1. **Create its project stack** (for example, `projects/workload-project-c/`) using `modules/producer-platform` and `modules/k8s-https-workload`. Give it its own Terraform state, region/network settings, and workload configuration.
2. **Allow Project A to consume it.** Include Project A's project ID in the new producer's `allowed_consumers`, so its PSC service attachment permits the consumer.
3. **Apply the producer first.** Apply its `infra/` stack to create the service attachment, then its `k8s/` stack. Discover the GKE-created NEG self-links and pass them to the producer infra input before re-applying infra. Remote state exposes outputs but does not orchestrate these applies.
4. **Add a remote-state data source** in `projects/edge-project-a/main.tf` for the producer's `infra` state:
   ```hcl
   data "terraform_remote_state" "project_c" {
     backend = "gcs"
     config = {
       bucket = var.state_bucket
       prefix = "projects/workload-project-c/infra"
     }
   }
   ```
5. **Add a keyed backend** to Project A's `psc_backends`, referencing that state output:
   ```hcl
   project-c = {
     service_attachment   = data.terraform_remote_state.project_c.outputs.psc_service_attachment
     hosts                = [data.terraform_remote_state.project_c.outputs.ilb_tls_common_name] # e.g. c.example.com
     backend_sni          = data.terraform_remote_state.project_c.outputs.ilb_tls_common_name
     backend_trust_anchor = data.terraform_remote_state.project_c.outputs.tls_ca_certificate
   }
   ```
   All four fields are required: `backend_sni` and `backend_trust_anchor` let Project A verify Project C's internal load balancer certificate (hop 2). Project C's `infra/` root must expose the same outputs as Project B's (`ilb_tls_common_name`, `tls_ca_certificate`). The hostname is set once, as Project C's `ingress_host` (for example `c.example.com`), and Project A reads it from state, so the edge host rule, the frontend certificate SAN, the backend SNI and the producer certificates cannot drift apart.

Then choose one of the two routing models:

- **Current, implemented host-based routing:** Give each producer a distinct hostname (`c.example.com`, `d.example.com`, etc.). Point each DNS name to Project A's global load-balancer IP. The current module creates a host rule and PSC NEG/backend service for each backend; its frontend certificate SANs are generated from the configured backend hosts.
- **Proposed shared-host routing:** Keep the producer backend entry, but add a path rule to the shared `api.example.com` host matcher, such as `/api/c` and `/api/c/*` → `project-c`. This requires the URL-map refactor described above; do not add `api.example.com` as a separate host rule for every backend.

In both models, the PSC NEG, HTTPS backend service, and Cloud Armor attachment are per producer backend. Only the URL-map and hostname/DNS configuration differ.

### Connecting Two Consumers / Workloads to Each Other (Mutual PSC)
PSC is **unidirectional** (Consumer → Producer). Two pure consumers cannot initiate traffic to each other directly over PSC. To let **Project B** and **Project C** communicate privately over PSC:
- **Both projects act as both Producer and Consumer (Mutual PSC):**
  - Each exposes a `google_compute_service_attachment` and whitelists the other project in `allowed_consumers` (`dynamic "consumer_accept_lists"`).
  - Each creates an outbound **PSC Endpoint** (`google_compute_address` + `google_compute_forwarding_rule` with `load_balancing_scheme = ""`) via `var.outbound_psc_targets` (`for_each`) in `modules/producer-platform`.

```text
[Project B | VPC B]                              [Project C | VPC C]
  GKE Pod ──► PSC Endpoint (outbound) ───────────► PSC Service Attachment ──► ILB ──► GKE
  GKE ◄── ILB ◄── PSC Service Attachment ◄──────── PSC Endpoint (outbound) ◄── GKE Pod
```

- *(Alternative: **VPC Peering** or **Network Connectivity Center** if full L3 pod/VM IP routing is needed instead of specific HTTPS services — though Mutual PSC is preferred for private service isolation and supports overlapping VPC CIDRs.)*

### Multiple GKE Clusters Under the Same VPC (NEGs + Internal HTTPS LB)
Because a GCP VPC is global and supports multiple secondary IP ranges, a single producer VPC (e.g., VPC B) can host **2 or more GKE clusters** (for workload/compliance isolation, blue/green GKE upgrades, or multi-region clusters).

```text
PSC Service Attachment ──► Internal HTTPS LB (VPC B)
                              ├── /orders/* ──► NEG (Cluster 1 NGINX Ingress) ──► Orders Pod (HTTPS)
                              └── /users/*  ──► NEG (Cluster 2 NGINX Ingress) ──► Users Pod  (HTTPS)
```

- **How routing works:** Each GKE cluster's `ingress-nginx` Service exposes its own **Standalone Zonal NEG(s)** via the `cloud.google.com/neg` annotation (pointing directly to Pod IPs on port `443`, bypassing `kube-proxy`).
- **Attaching NEGs to the Internal HTTPS LB:**
  - **Different apps per cluster:** Create one `google_compute_region_backend_service` per cluster (`for_each`), attach each cluster's NEG(s), and add `path_rule` / `host_rule` entries in `google_compute_region_url_map` (e.g., `/orders/*` → Cluster 1 NEG, `/users/*` → Cluster 2 NEG).
  - **Blue/green upgrades or active-active:** Attach both clusters' NEGs to the same Backend Service (or use `weighted_backend_services` in `google_compute_region_url_map` for gradual traffic shifting).
- **Zero impact on Project A:** The ILB Forwarding Rule and PSC Service Attachment stay unchanged — Project A does not need to know how many GKE clusters sit behind VPC B's Internal HTTPS LB.

---

## 6. Architecture Trade-offs (Pros & Cons)

### Pros
- **Zero-Trust / Private Backends:** GKE nodes have no public IPs; no VPC peering is required; overlapping IP ranges between projects are supported by PSC.
- **Blast Radius Isolation:** Separate GCP projects, VPCs, and Terraform state files isolate security boundaries and deployment failures.
- **Edge Security:** Centralized Cloud Armor WAF filtering before traffic ever crosses into workload VPCs.

### Cons / Downsides
- **Higher Cost:** You pay for a Global External ALB, Regional Internal ALB, PSC data processing/endpoints, Cloud NAT, and GKE control plane per producer project.
- **Added Latency:** Every request traverses multiple L7 proxy hops (`GFE → PSC → Internal Envoy ILB → NGINX Ingress → Gunicorn/Flask`).
- **Operational Complexity:** Every producer VPC requires 2 dedicated special-purpose subnets (`REGIONAL_MANAGED_PROXY` and `PRIVATE_SERVICE_CONNECT`), and TLS certificates must be managed/rotated at every hop.

### Demo-Oriented Choices vs. Real `dev`/`staging`/`prod`
- **Trusted certificate verification (future production update):** the current demo uses a self-signed frontend certificate and an internal demo CA. The verification sequence remains the same with publicly trusted certificates; only the trust source changes:

  | Hop | TLS client | Server certificate | SNI / SAN check | CA trust source |
  |---|---|---|---|---|
  | **1** | Browser / user | Project A public frontend certificate | SNI and SAN must match `b.example.com` | Browser or OS public root store |
  | **2** | Project A external LB | Project B internal LB certificate | SNI and SAN must match `b.example.com` | Public roots for a public certificate, or the private PKI trust config for an internal certificate |
  | **3** | Project B internal LB | NGINX Ingress certificate | SNI and SAN must match `b.example.com` | Public roots or the private PKI trust config |
  | **4** | NGINX Ingress | Flask certificate | SNI and SAN must match `flask-https-app.app-https.svc.cluster.local` | Public roots or the private PKI trust config |

  A publicly trusted certificate does not make SNI or SAN validation redundant. The client still verifies that the requested hostname matches the certificate's SAN and that the certificate chain terminates at a trusted CA. The difference is that a public certificate uses the client's built-in public root store, while the internal hops may use an explicitly configured private trust anchor. For production, use a Google-managed or other publicly trusted certificate for the frontend and a managed private PKI for internal certificates; do not store the CA private key in Terraform state.
- **Ingress NGINX and Gateway API (current plus future migration):** The current implementation deliberately keeps ingress-nginx for compatibility and pins chart `4.11.5`, which contains the CVE-2025-1974 fixes. Ingress NGINX was retired in March 2026 and no longer receives fixes, so this is not a long-term production controller. A future migration should replace it with GKE Gateway API and a maintained Gateway controller, move the standalone NEG/route integration to the Gateway implementation, and retain the existing internal load-balancer/backend certificate verification. The repository documents the target migration but does not yet implement it.
- **Artifact Registry for app images and Helm charts (proposed; not implemented):** The current `modules/k8s-https-workload/main.tf` runs `python:3.12-slim`, installs Flask/Gunicorn when the Pod starts, and downloads `ingress-nginx` from its upstream Helm repository. A production design should build and publish immutable artifacts in CI, then deploy them from Artifact Registry:

  ```text
  CI build identity ──push──► Artifact Registry
                               ├── app-images/       Flask container image
                               └── helm-charts/      versioned OCI Helm charts

  Terraform runner ──pull chart──► Helm provider installs the chart in GKE
  GKE node service account ──pull image──► Artifact Registry app image
  ```

  **Keep the two pull paths distinct:**
  - **Helm charts are fetched by the Terraform runner**, because the Helm provider downloads and installs the chart during `terraform apply`. GKE does not pull Helm charts. Mirror/package the `ingress-nginx` chart and package the Flask workload as OCI charts in Artifact Registry. Artifact Registry stores OCI Helm charts in Docker-format repositories.
  - **Container images are fetched by GKE nodes** when Kubernetes schedules or restarts Pods. The node service account needs `roles/artifactregistry.reader` on the image repository. The existing `roles/container.defaultNodeServiceAccount` grant is for GKE node operation; add the Artifact Registry reader grant explicitly and scope it to the repository where possible.
  - **CI publishing permissions are separate:** grant the build identity `roles/artifactregistry.writer` on the repositories it publishes to. Grant the Terraform runner `roles/artifactregistry.reader` on the chart repository and configure its Helm OCI authentication using the short-lived credentials from WIF. Do not put registry passwords or long-lived service-account keys in Terraform state.

  **Which identity is the Terraform runner?** `bootstrap/main.tf` creates `google_service_account.tf_ci` and binds GitHub's OIDC identity to it through Workload Identity Federation. A GitHub Actions job should authenticate as that service account (not as the GKE node service account). For example:

  **One-time bootstrap comes first:** `tf_ci` and its WIF provider do not exist yet, so GitHub Actions cannot authenticate to create them. An administrator must first authenticate locally to the seed project and run `terraform apply` in `bootstrap/`, with permissions to create the state bucket, service account, WIF pool/provider, and required IAM bindings. This is normally done once per seed-project/CI setup, not once per workload project. After bootstrap succeeds, retrieve the identifiers below and add them to GitHub; subsequent Terraform deployments, including new producer projects, can then run through WIF. The `bootstrap/` root currently has no remote backend configured, so its own state is local and should be protected and backed up.

  ```yaml
  - uses: google-github-actions/auth@v2
    with:
      workload_identity_provider: ${{ vars.GCP_WIF_PROVIDER }}
      service_account: ${{ vars.TF_CI_SERVICE_ACCOUNT }}
  - uses: google-github-actions/setup-gcloud@v2
  ```

  To get `TF_CI_SERVICE_ACCOUNT`, read `seed_project_id` from the bootstrap configuration. `bootstrap/main.tf` creates the account with the fixed ID `terraform-ci-runner` in that project, so its email is:

  ```text
  terraform-ci-runner@SEED_PROJECT_ID.iam.gserviceaccount.com
  ```

  For example, if `seed_project_id = "my-bootstrap-project"`, set the value to `terraform-ci-runner@my-bootstrap-project.iam.gserviceaccount.com`. You can verify it after applying bootstrap:

  ```sh
  gcloud iam service-accounts describe terraform-ci-runner@SEED_PROJECT_ID.iam.gserviceaccount.com \
    --project=SEED_PROJECT_ID \
    --format="value(email)"
  ```

  To get `GCP_WIF_PROVIDER`, describe the provider created by `bootstrap/`:

  ```sh
  gcloud iam workload-identity-pools providers describe github-oidc \
    --workload-identity-pool=github-actions-pool \
    --location=global \
    --project=SEED_PROJECT_ID \
    --format="value(name)"
  ```

  Replace `SEED_PROJECT_ID` with the bootstrap `seed_project_id`. Copy the **entire output** into the GitHub Actions repository variable `GCP_WIF_PROVIDER`. It will look like `projects/123456789012/locations/global/workloadIdentityPools/github-actions-pool/providers/github-oidc`; the project number in this returned resource name is expected. The bootstrap currently has no outputs for these values. After authentication, the runner also needs to log in to the Artifact Registry OCI endpoint before Terraform's Helm provider fetches a chart:

  ```sh
  gcloud auth print-access-token |
    helm registry login -u oauth2accesstoken --password-stdin https://us-central1-docker.pkg.dev
  ```

  The WIF setup authenticates the runner; it does **not** automatically grant Artifact Registry access. The current `ci_infra_roles` in `bootstrap/main.tf` does not include Artifact Registry permissions. Add a repository-scoped `roles/artifactregistry.reader` binding for `tf_ci` on the Helm chart repository. If `tf_ci` also creates repositories, grant the required repository-management permission at the narrowest suitable scope. The repository currently has only a static `terraform-checks.yml` workflow; a deploy workflow with WIF and Artifact Registry access is still required.

  Terraform can create separate image and chart repositories in each producer project:

  ```hcl
  resource "google_artifact_registry_repository" "app_images" {
    location      = var.region
    repository_id = "app-images"
    format        = "DOCKER"
  }

  resource "google_artifact_registry_repository" "helm_charts" {
    location      = var.region
    repository_id = "helm-charts"
    format        = "DOCKER"
  }
  ```

  A Helm release can then use an OCI chart from the chart repository (the runner must already be authenticated):

  ```hcl
  resource "helm_release" "flask_app" {
    name       = "flask-app"
    repository = "oci://${var.region}-docker.pkg.dev/${var.project_id}/helm-charts"
    chart      = "flask-app"
    version    = var.app_chart_version
  }
  ```

  The chart's values should reference an immutable image, preferably by digest, for example:

  ```text
  us-central1-docker.pkg.dev/PROJECT_ID/app-images/flask-app@sha256:IMAGE_DIGEST
  ```

  The CI pipeline builds/pushes the image and packages/pushes the chart; Terraform deploys a pinned chart version. When converting the current Terraform-managed Kubernetes resources to a Helm application chart, remove the corresponding direct `kubernetes_*` resources so Terraform and Helm do not both manage the same objects.
- **Internal certificates (demo CA):** `modules/producer-platform` creates a small private CA with the `tls` provider and signs three leaf certificates with it: one for the internal load balancer (hop 2), one for NGINX Ingress (hop 3) and one for Flask (hop 4). See [Certificates: Who Serves What](#certificates-who-serves-what). Google Cloud backend authenticated TLS requires the trust anchor to be a CA certificate and the certificate a backend presents to be a non-CA leaf, so self-signed leaf certificates cannot be used as trust anchors. The CA private key lives in Project B's Terraform state; in production, use Certificate Authority Service or cert-manager instead.
- **Backend verification through PSC (verify on first deploy):** Google's documentation does not state explicitly whether backend authenticated TLS is supported when the backend is a Private Service Connect NEG. If `terraform apply` in `projects/edge-project-a` rejects `tls_settings.authentication_config` on `bs-psc-*`, make the fallback permanent in this exact order:
  1. In [modules/edge-ingress/main.tf](</C:/GitHub Projects/comm-it/modules/edge-ingress/main.tf>), remove the `authentication_config` line from the `tls_settings` block for `google_compute_backend_service.psc`. Keep `sni` and `subject_alt_names`, so hop 2 remains encrypted and still sends/checks the expected hostname.
  2. In the same file, remove the complete `google_certificate_manager_trust_config "psc"` resource block and the complete `google_network_security_backend_authentication_config "psc"` resource block. These resources are no longer referenced once `authentication_config` is removed.
  3. In [modules/edge-ingress/variables.tf](</C:/GitHub Projects/comm-it/modules/edge-ingress/variables.tf>), remove `backend_trust_anchor = string` from the `psc_backends` object type.
  4. In [projects/edge-project-a/main.tf](</C:/GitHub Projects/comm-it/projects/edge-project-a/main.tf>), remove `backend_trust_anchor = data.terraform_remote_state.project_b.outputs.tls_ca_certificate` from the `project-b` entry.
  5. Keep `backend_sni` and the Project B `ilb_tls_common_name` output. They are still used for SNI and SAN configuration.

  After this fallback, hop 2 remains encrypted with TLS 1.2+ and still performs SNI/SAN hostname checks, but it no longer verifies the Project B ILB certificate chain against the internal CA. Hops 3 and 4 continue to perform full certificate-chain verification.
- **Frontend TLS Certificate:** The frontend certificate (`google_compute_ssl_certificate.edge`) is self-signed. Its SANs match the configured hostname(s), but browsers still won't trust its issuer. For a real public service, use a publicly trusted or **Google-managed certificate** (`google_compute_managed_ssl_certificate`) with DNS configured. The current approach is demo-oriented so the stack works out of the box without owning a domain.

### Why Private Service Connect (PSC) Instead of VPC Peering?
**VPC Peering** connects two VPCs directly at Layer 3 (IP-level), whereas **PSC** exposes only a single Load Balancer/Service privately across projects:

| Feature | VPC Peering | Private Service Connect (PSC) |
|---|---|---|
| **Overlapping IPs** | **Not allowed** — every VPC (`A, B, C, D...`) must use unique CIDRs | **Allowed** — PSC performs Source NAT at the boundary |
| **Access Scope** | **Full network-level** routing (relies on firewall rules to restrict) | **Service-level (Zero Trust)** — exposes *only* the Internal LB |
| **Direction** | Bidirectional L3 routing | Unidirectional (Consumer → Producer) |
| **Scale & Transitivity** | Non-transitive (`A↔B` + `B↔C` ≠ `A↔C`); hits VPC peering limits | Scales cleanly to many producers/consumers |

---

## 7. IP Addressing, CIDR Sizing & Static IPs

### Inventory of IPs & CIDRs Created
| Component | Resource / Variable | CIDR / Type | Purpose |
|---|---|---|---|
| **External LB IP (Project A)** | `google_compute_global_address.lb_ip` | Static Global Public IP | Stable public IP for DNS `A` records |
| **VPC A Subnet** | `subnet_cidr` | `10.10.0.0/24` | Edge subnet hosting PSC NEGs |
| **VPC B GKE Nodes** | `gke_subnet_cidr` | `10.20.0.0/20` | Primary subnet for private GKE nodes & ILB |
| **VPC B GKE Pods** | `pods_cidr` | `10.24.0.0/14` | Secondary range for GKE Pod IPs |
| **VPC B GKE Services** | `services_cidr` | `10.28.0.0/20` | Secondary range for Kubernetes `ClusterIP` services |
| **VPC B Proxy-Only** | `proxy_only_subnet_cidr` | `10.20.16.0/24` | `REGIONAL_MANAGED_PROXY` Envoy proxies for ILB |
| **VPC B PSC NAT** | `psc_nat_subnet_cidr` | `10.20.17.0/24` | `PRIVATE_SERVICE_CONNECT` source NAT for PSC |
| **GKE Control Plane** | `master_ipv4_cidr_block` | `172.16.0.0/28` | Private GKE API server peering range |
| **Mutual PSC IP (Optional)** | `google_compute_address.outbound_psc_ip` | Static Internal IP | Deterministic IP for outbound PSC endpoints |
| **Health Checks Firewall** | `allow_ilb_and_hc` | `35.191.0.0/16`, `130.211.0.0/22` | Google Cloud's fixed LB health-check probe ranges |
| **Control Plane Webhook Firewall** | `allow_master_webhook` | `172.16.0.0/28` → TCP `8443` | Lets the private GKE API server reach the ingress-nginx admission webhook |

### Why These Specific Ranges & Static IPs Were Chosen
- **Clean RFC 1918 Separation (`10.10.x` vs `10.20.x` vs `172.16.x`):** Using distinct blocks makes packet captures, firewall rules, and logs immediately readable (`10.10.*` = Edge A, `10.20.*` = Producer B). Even though PSC performs NAT and allows overlapping CIDRs across projects, keeping defaults non-overlapping avoids confusion if VPC Peering or NCC is ever added later.
- **Right-Sized GKE CIDRs:**
  - `10.24.0.0/14` (262,144 IPs) for **Pods** because VPC-native GKE reserves a `/24` (or `/25`) per node; a large block prevents Pod IP exhaustion when autoscaling.
  - `10.20.0.0/20` (4,096 IPs) for **Nodes** and `10.28.0.0/20` for **Services** give plenty of room without wasting `10.0.0.0/8`.
  - `172.16.0.0/28` is the exact `/28` size required by GKE for `master_ipv4_cidr_block`.
- **Proxy-Only & PSC NAT Subnets (`/24`):** GCP requires dedicated subnets for `REGIONAL_MANAGED_PROXY` and `PRIVATE_SERVICE_CONNECT`; `/24` (256 IPs) provides headroom for Envoy proxy scaling and concurrent PSC consumer connections.
- **Why Static IP on External LB, but Ephemeral on Internal LB:**
  - The **External LB** uses a static `google_compute_global_address` so external DNS records never break if the forwarding rule is replaced.
  - The **Internal LB** does not need a static IP reservation because Project A connects to it by **PSC Service Attachment URI**, not by raw IP.
  - Optional **Mutual PSC endpoints** (`outbound_psc_ip`) reserve a static internal IP so consumer pods/internal DNS have a predictable destination IP.

### How Cross-VPC Packet Source IPs Work (PSC Source NAT)
Project A does not "impersonate" VPC B's IP range on its own — **GCP's Private Service Connect performs Source NAT (SNAT)** at the boundary into VPC B:
1. **In VPC A:** The External LB / PSC NEG sends traffic from `10.10.0.x`.
2. **At Project B's PSC Service Attachment:** GCP rewrites the packet's source IP to an IP from **VPC B's `psc_nat_subnet` (`10.20.17.0/24`)**.
3. **Inside VPC B:** To the Internal HTTPS LB, the request appears to originate from `10.20.17.x` (a local IP inside VPC B).
4. **To GKE Pods:** The Internal HTTPS LB's Envoy proxy (`10.20.16.x` in `proxy_only_subnet`) forwards the request to the GKE NGINX Ingress pod (`10.24.x.x`).

Because of this NAT boundary, VPC B never needs to route `10.10.0.0/24`, and overlapping VPC CIDRs between projects cannot collide. **This also means future projects (C, D, E...) can reuse the exact same default IP CIDRs (`10.20.0.0/20`, `10.24.0.0/14`, etc.) with zero impact** — even in Mutual PSC (`B ↔ C`), because Project A and peer consumers connect via Service Attachment URIs / local PSC Endpoint IPs rather than raw producer CIDRs. *(Overlapping CIDRs would only become an issue if you replaced PSC with VPC Peering or NCC.)*

---

## 8. Deployment Order

### Prerequisites & Assumptions
By default (`create_project = true`, `enable_apis = true`), Terraform creates **Project A** and **Project B** and enables the required Compute, GKE, IAM, Certificate Manager, and Network Security APIs. The organization/folder administrator must grant `projectCreator` and accept that the project creator receives project-owner access.

**Assumptions:**
- **Billing Account (`billing_account`) already exists:** A GCP Billing Account cannot be created by Terraform (it requires payment/invoice setup in the GCP Console) and is required to enable APIs and provision GKE/Load Balancers.
- **Organization ID (`org_id`) & Folder ID (`folder_id`) are optional:** An `org_id` (if used) exists beforehand via Google Workspace / Cloud Identity; a `folder_id` can either be pre-existing or created via `google_folder` if an `org_id` is present. Leaving both `null` works only when a **person** runs Terraform locally from a standalone account with a valid `billing_account`. The CI path needs `folder_id` or `org_id`: GCP does not let a service account create a project without a parent folder or organization, and `bootstrap/` grants `projectCreator` to `tf_ci` only on one of them.
- **Permissions:** The identity running Terraform has `roles/resourcemanager.projectCreator` and `roles/billing.user`. Set `create_project = false` only when deploying into pre-existing projects and grant the equivalent project-level permissions separately.

1. **Bootstrap State & WIF** (one-time, in your seed/admin project):
   ```bash
   cd bootstrap
   terraform init && terraform apply
   ```
   Bootstrap enables the APIs it needs in the seed project first (Cloud Billing, Cloud Resource Manager, IAM, IAM Credentials, Service Usage, Cloud Storage and STS), so a brand-new seed project works on the first apply. They are declared with `disable_on_destroy = false`, so removing them from bootstrap never turns them off for other tools in the seed project. (Bootstrap itself is not meant to be destroyed: `prevent_destroy` on the state bucket makes `terraform destroy` stop at plan time.)
2. **Deploy Producer Infra (Project B — `infra/`):** Update `backend.tf` with your state bucket name, then create `terraform.tfvars` from the example (filling in `project_id`, `billing_account`, `folder_id`/`org_id`, and `consumer_project_a_id`):
   ```bash
   cd projects/workload-project-b/infra
   cp terraform.tfvars.example terraform.tfvars
   terraform init && terraform apply
   ```
3. **Deploy Producer K8s Workloads (Project B — `k8s/`):** Reads the GKE endpoint/CA from `infra/` remote state and deploys `ingress-nginx` + the Flask HTTPS app:
   ```bash
   cd ../k8s
   cp terraform.tfvars.example terraform.tfvars
   terraform init && terraform apply
   ```
   A **self-link** is Google Cloud's full resource URL for a NEG (it identifies the NEG itself — not the individual pod IPs inside it). Because `modules/k8s-https-workload/main.tf` annotates `ingress-nginx` with `cloud.google.com/neg`, GKE creates the NEG(s) automatically (usually one per zone).

   After `k8s/` finishes applying, list the GKE-created NEGs:
   ```bash
   gcloud compute network-endpoint-groups list \
     --project=<PROJECT_B_ID> \
     --format="table(name,zone,selfLink)"
   ```
   Copy every `selfLink` value GKE created for the ingress into `projects/workload-project-b/infra/terraform.tfvars`:
   ```hcl
   gke_neg_ids = [
     "https://www.googleapis.com/compute/v1/projects/<PROJECT_B_ID>/zones/us-central1-a/networkEndpointGroups/k8s1-...",
     "https://www.googleapis.com/compute/v1/projects/<PROJECT_B_ID>/zones/us-central1-b/networkEndpointGroups/k8s1-...",
   ]
   ```
   Then re-run `terraform apply` from `projects/workload-project-b/infra` to attach the NEG(s) to the Internal HTTPS Load Balancer:
   ```bash
   cd ../infra
   terraform apply
   ```
4. **Deploy Edge (Project A)** — update `backend.tf` with your state bucket name, then create `terraform.tfvars` from the example:
   ```bash
   cd projects/edge-project-a
   cp terraform.tfvars.example terraform.tfvars
   terraform init && terraform apply
   ```
   *(Note on `ACCEPT_MANUAL`: Because Project A's ID is already included in Project B's `consumer_accept_lists`, GCP accepts Project A's PSC connection automatically. You can verify the connection status is `ACCEPTED` with `gcloud compute service-attachments describe psc-sa-project-b --region=<REGION> --project=<PROJECT_B_ID>`.)*

### Hostname: Set Once in Project B
The public hostname is set once, as `ingress_host` in `projects/workload-project-b/infra` (default `b.example.com`). Project B uses it for the internal load balancer and NGINX certificates, and Project A reads it from Project B's state (`ilb_tls_common_name`) for its host rule, frontend certificate and backend SNI. The `k8s/` stack reads it from the same output for the Ingress rule.

**The Flask Service name is set once too:** `app_service_dns_name` in `modules/producer-platform` (default `flask-https-app.app-https.svc.cluster.local`) is the name on the Flask certificate. `infra/` outputs it, and `k8s/` splits it into the Service name and namespace it creates, so NGINX's `proxy-ssl-name` always matches the certificate. To change it, set it on the `producer_platform` module call in `infra/main.tf`, never in `k8s/`; the variable rejects anything that isn't `<service>.<namespace>.svc.cluster.local`.

### Teardown (`terraform destroy`)
The modules do not block `terraform destroy` (the projects use `deletion_policy = "DELETE"` and the GKE cluster `deletion_protection = false`); protection comes from the CI/CD pipeline, where `destroy` runs as a gated job and needs reviewer approval in `prod`. Destroy in reverse order:
1. `projects/edge-project-a`: `terraform destroy`.
2. `projects/workload-project-b/infra`: set `gke_neg_ids = []` and `terraform apply`, so the internal load balancer stops using the GKE NEGs.
3. `projects/workload-project-b/k8s`: `terraform destroy`. GKE then deletes the NEGs it created, because nothing uses them any more.
4. `projects/workload-project-b/infra`: `terraform destroy`.

Skipping step 2 can leave GKE-created NEGs behind, which then block deleting VPC B when the project itself is not deleted. This order has not been run against a live deployment.

### Troubleshooting Helpers
These read-only `gcloud` commands help inspect the edge-to-producer path. Replace `PROJECT_A`, `PROJECT_B`, and `REGION` with the actual project IDs and the region used by both the PSC NEG and service attachment.

```bash
# Check host/path routing and the URL map's default backend (global resource).
gcloud compute url-maps describe edge-https-url-map --global --project=PROJECT_A

# Check Cloud Armor rules and priorities when requests receive 403 responses.
gcloud compute security-policies describe edge-cloud-armor-policy --project=PROJECT_A

# Inspect the consumer-side PSC NEG and its connection status.
# The NEG name ends with a hash of the service attachment (psc-neg-project-b-<hash>), so list it first.
gcloud compute network-endpoint-groups list --filter="name~^psc-neg-project-b-" --project=PROJECT_A
gcloud compute network-endpoint-groups describe psc-neg-project-b-HASH --region=REGION --project=PROJECT_A

# Inspect the producer service attachment, accepted consumers, and PSC connection status.
gcloud compute service-attachments describe psc-sa-project-b --region=REGION --project=PROJECT_B

# Check whether the producer's internal load balancer considers its GKE NEG backends healthy.
gcloud compute backend-services get-health bs-ilb-https-project-b --region=REGION --project=PROJECT_B
```

Use them in that order to narrow down failures: URL-map/Cloud Armor problems are on the edge; a PSC NEG or service-attachment connection problem is between projects; unhealthy backends point to Project B's internal load balancer, GKE NEG endpoints, health check, or firewall configuration.

### Running Locally from Your PC (If You Have Privileges)
If you have the required GCP permissions on your personal/admin account and want to run everything directly from your machine:
1. **Install tools:** `terraform` (`>= 1.6.0`) and the Google Cloud CLI (`gcloud`).
2. **Authenticate Terraform to GCP** using Application Default Credentials (ADC):
   ```bash
   gcloud auth login
   gcloud auth application-default login
   ```
3. **State bucket:** Either run `bootstrap/` first and set the bucket name in each `backend.tf` (making sure your user has `roles/storage.objectAdmin` on that bucket), or temporarily comment out `backend "gcs"` in `backend.tf` to use local state for a quick test. *(Note: if using local state, update `data "terraform_remote_state" "project_b"` in `projects/edge-project-a/main.tf` to `backend = "local"` with `path = "../workload-project-b/infra/terraform.tfstate"`.)*
4. **Run Steps 1–4 above** (`terraform init && terraform apply`) using your filled-in `terraform.tfvars` files.

### Running via GitHub Actions (CI/CD)
Because `*.tfvars` is gitignored, a GitHub Actions workflow does not commit `terraform.tfvars`. Instead:
1. Authenticate to GCP without JSON keys using `google-github-actions/auth` + the **WIF** pool/provider created in `bootstrap/main.tf`.
2. Pass project IDs and environment values via **GitHub Actions Secrets/Variables** mapped to `TF_VAR_*` environment variables (e.g., `TF_VAR_project_id`, `TF_VAR_consumer_project_a_id`, `TF_VAR_state_bucket`).
3. Because `bootstrap/main.tf` restricts the `tf_ci` WIF identity to `refs/heads/main`, `tf_ci` runs `terraform plan` / `apply` on protected `main` merges. *(If you want `terraform plan` on pull requests as well, add a second read-only WIF Service Account + provider condition for `pull_request` events.)*

#### How Manual Approval Works in One Pipeline (GitHub Environments)
```text
[Job 1: terraform-plan] ──► (Pauses at GitHub Environment: "production") ──► [Job 2: terraform-apply]
   Runs automatically          Reviewer inspects plan output & clicks           Runs only after
   and prints the diff         "Approve and deploy" (or "Reject")               approval is clicked
```

- **In your GitHub Actions workflow YAML:**
  - **Job 1 (`plan`):** Runs `terraform plan` and prints what will be created, changed, or destroyed.
  - **Job 2 (`apply`):** Sets `needs: plan` and `environment: production`.
- **In GitHub Repo Settings → Environments → `production`:**
  - Enable **Required Reviewers** (e.g., Platform Lead / Senior SRE). This is a **deployment gate** during the live pipeline run (separate from the PR code review).
  - When the pipeline reaches Job 2, GitHub automatically pauses the run and shows a **"Review deployments"** button. A reviewer checks the `plan` output from Job 1 and clicks **Approve and deploy** — only then does `terraform apply` run.
- **For `dev` / `staging`:**
  - They can use the exact same pipeline, just targeting `environment: dev` (which has **no** Required Reviewers, so `apply` runs immediately without pausing).

#### How `terraform destroy` Is Protected
The modules contain no destroy protection (see [Where `lifecycle` Blocks Are Used](#where-lifecycle-blocks-are-used)), so the pipeline is the guard for `dev`, `staging` and `prod`:
- **Only the pipeline can destroy:** bootstrap grants human accounts no access to the state bucket and no deployment roles, so a normal developer cannot run `destroy` from a laptop. Seed project Owners/Editors and folder or organization admins still can, so keep those roles to a few people (see [State Bucket Hardening](#state-bucket-hardening--workload-identity-federation-wif)). It runs as a separate, manually started job (`workflow_dispatch`) in the same workflow, with the target environment as an input.
- **The destroy job uses the same GitHub Environment** as `apply` (`dev`, `staging` or `production`). In `production`, Required Reviewers must approve the run before the job starts, exactly as for `apply`; `dev` and `staging` run without a pause.
- **Branch protection** on the deployment branch limits who can change the workflow itself, so the gate cannot be removed in the same change that uses it.

---

## 9. Known Limitations (Fine for a Demo, Worth Knowing)

These are deliberate simplifications or open items. None blocks the demo, but each would need attention before real use:

- **Manual NEG wiring:** after the `k8s/` apply, the GKE-created NEG self-links must be copied into `gke_neg_ids` and `infra/` applied again (Deployment Order, step 3).
- **CI cannot authenticate yet:** the WIF provider in `bootstrap/` only trusts `refs/heads/main`, while the repository works on `develop`, and the repository has no deploy workflow. The only workflow, `.github/workflows/terraform-checks.yml`, runs `terraform fmt -check` and `terraform validate` on every push without GCP credentials. Set `allowed_branch_ref` to the branch you deploy from and add a deploy workflow before relying on CI for `plan`/`apply`.
- **Mixed Google provider versions:** `projects/workload-project-b/infra` and `modules/producer-platform` use `hashicorp/google ~> 7.0`, while `bootstrap/`, `projects/edge-project-a` and `projects/workload-project-b/k8s` use `~> 6.0`. Remote state works across them, but one major version everywhere is simpler to maintain.
- **CA private key in Terraform state:** the demo CA private key is stored in Project B's `infra/` state. Anyone with state-read access can issue certificates trusted by the internal load balancers and NGINX. Production should use Certificate Authority Service or cert-manager, with the CA private key protected by IAM/KMS and excluded from ordinary Terraform state.
- **Flask pod hardening:** the container runs as root, has no CPU/memory requests or limits, uses the mutable `python:3.12-slim` tag, and installs Flask and Gunicorn with `pip` at every start. A real deployment should build an image in CI and pin it by digest (see Artifact Registry above).
- **Availability and cluster hardening:** ingress-nginx runs one replica with no PodDisruptionBudget; GKE has no Workload Identity, Shielded/Secure Boot node settings or network policy configured.
- **No HTTP to HTTPS redirect:** the external load balancer listens only on `443`; plain `http://` requests get no response rather than a redirect.
- **Not yet tested end to end:** whether backend certificate verification through a PSC NEG (hop 2) is accepted only shows on the first `terraform apply` of `projects/edge-project-a` (see the note above).
