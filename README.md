# KubeAlert

Infrastructure-as-Code (IaC) and CI/CD repository for deploying KubeAlert on OVHcloud Managed Kubernetes using Terragrunt, Terraform, Cloudflare, Traefik, OAuth2 Proxy, and GitHub Actions.

## Application Overview

The Python 3.12 application in [`app/`](app/) connects to the in-cluster Kubernetes Watch API to detect pod and container failures (`CrashLoopBackOff`, `OOMKilled`, `ImagePullBackOff`, etc.) and sends deduplicated email alerts over SMTP with optional container log excerpts. It serves a web dashboard, JSON API, and health endpoints (`/`, `/api`, `/healthz`, `/ready`) on port `8080`, and forwards alert events over TCP to an in-cluster `rsyslog` service.

## Architecture

### Infrastructure & Request Flow

```mermaid
flowchart LR
    User["User / Browser"] -->|"HTTPS"| CF["Cloudflare DNS & Proxy"]
    CF -->|"HTTPS / HTTP"| LB["OVHcloud OpenStack LB (PROXY protocol v2)"]
    LB --> Traefik["Traefik Ingress Controller"]

    subgraph OVH["OVHcloud Managed Kubernetes (d2-4)"]
        Traefik -->|"ForwardAuth middleware"| OAuth["OAuth2 Proxy (GitHub OAuth)"]
        OAuth -.->|"OAuth verification"| GitHub["GitHub OAuth"]
        Traefik -->|"Authorized traffic (80 -> 8080)"| App["KubeAlert Pod (UID 10001)"]
        App -->|"Watch API / Pod Logs (Read-Only RBAC)"| KubeAPI["Kubernetes API"]
        App -->|"Syslog TCP/514"| Rsyslog["Rsyslog Pod"]
        Rsyslog --> PVC["PVC (5Gi, ReadWriteOnce)"]
    end

    App -->|"SMTP (STARTTLS/SSL)"| SMTP["External SMTP Server"]
```

### IaC Stack & Layer Breakdown

Infrastructure is managed with **Terragrunt** (`v1.1.0` in CI) and **Terraform / OpenTofu** (`>= 1.5.0`, `hashicorp/kubernetes >= 2.20.0`).

#### Remote State & Shared Configuration

- [`infrastructure/live/root.hcl`](infrastructure/live/root.hcl): Configures an S3-compatible remote backend on OVHcloud Object Storage (`bucket = "krywlo-tfstate"`, `region = "waw"`, `use_path_style = true`, with AWS credential/region/account validation skipped) and generates `backend.tf` per layer. Each live layer stores isolated state at `k8s-kubealert/<layer>/terraform.tfstate`.
- [`infrastructure/live/deployment.hcl`](infrastructure/live/deployment.hcl): Centralizes shared `locals` loaded by all live stacks via `read_terragrunt_config`: `node_pool_flavor = "d2-4"`, `deploy_traefik = true`, `namespace = "kubealert"`, DNS domain/zone names, `app_image_tag`, SMTP/alerting parameters, and OAuth2 credentials.

#### Live Terragrunt Layers (`infrastructure/live/`)

Terragrunt executes the four stacks in dependency order via `terragrunt run --all`:

| Layer | Path | Module Source | Dependencies | Responsibility |
| :--- | :--- | :--- | :--- | :--- |
| **cluster** | `infrastructure/live/cluster` | `krycha1248/terraform-modules//k8s-cluster` | None | Provisions the OVHcloud Managed Kubernetes cluster with a `d2-4` node pool. Exports cluster API host, TLS credentials, `network_cidr`, and raw `kubernetes_config`. |
| **bootstrap** | `infrastructure/live/bootstrap` | `krycha1248/terraform-modules//k8s-bootstrap` | `cluster` | Deploys Traefik (`deploy_traefik = true`), annotates the OpenStack LoadBalancer with `loadbalancer.openstack.org/proxy-protocol: v2`, and restricts trusted PROXY protocol sources to `network_cidr`. Exports `ingress_lb_ip`. |
| **cloudflare** | `infrastructure/live/cloudflare` | `krycha1248/terraform-modules//cloudflare-domain` | `bootstrap` | Creates the DNS record for `domain_name` in Cloudflare zone `zone_name` pointing to `ingress_lb_ip` with Cloudflare proxying enabled (`proxy = true`, `www_subdomain_enabled = false`). |
| **app** | `infrastructure/live/app` | Local `../../modules//app` | `cluster`, `bootstrap` | Deploys KubeAlert, RBAC, Traefik Ingress, OAuth2 Proxy, and Rsyslog into namespace `kubealert`. Includes a Terragrunt `exclude` block that skips `plan` when `kubernetes_host` resolves to the mock value (`https://127.0.0.1:6443`) so cold-start plans succeed before the cluster exists. |

#### Local Terraform Modules (`infrastructure/modules/`)

- **[`infrastructure/modules/app`](infrastructure/modules/app/)**:
  - **Namespace & RBAC**: Creates namespace `kubealert`, `ServiceAccount` (`kubealert-sa`), a read-only `ClusterRole` (`get`/`list`/`watch` on `pods`, `services`, `namespaces`, `nodes`, `events`; `get` on `pods/log` and API discovery paths `/version*`, `/api*`, `/apis*`), and `ClusterRoleBinding`.
  - **Workload & Service**: Deploys `kubealert` (`replicas = 1`, container port `8080`, image `ghcr.io/krycha1248/kubealert:<tag>`), `ClusterIP` Service (`80 -> 8080`), HTTP liveness (`/healthz`) and readiness (`/ready`) probes, and resource requests/limits (`50m`/`64Mi` requests, `200m`/`128Mi` limits).
  - **Ingress & OAuth2 Proxy**: Instantiates `krycha1248/terraform-modules//oauth-proxy` (`provider_type = "github"`, `create_traefik_middleware = true`, `ingress_enabled = true`) and attaches its ForwardAuth middleware annotation (`traefik.ingress.kubernetes.io/router.middlewares`) to the KubeAlert Ingress (`web,websecure`).
  - **Rsyslog Integration**: Instantiates `../rsyslog` (`kubealert-rsyslog`) and injects `RSYSLOG_HOST` (`<service>.<namespace>.svc.cluster.local`), `RSYSLOG_PORT` (`514`), and `RSYSLOG_PROTOCOL=tcp` into the KubeAlert container.
- **[`infrastructure/modules/rsyslog`](infrastructure/modules/rsyslog/)**:
  - Renders `rsyslog.conf` into a `ConfigMap` enabling `imudp` and `imtcp` on port `514`, writing files to `/var/log/rsyslog/%HOSTNAME%/%PROGRAMNAME%.log`, and mirroring logs to stdout via `omstdout`.
  - Attaches a SHA-256 `checksum/config` pod template annotation so ConfigMap changes trigger a deployment rollout.
  - Provisions a `ReadWriteOnce` `PersistentVolumeClaim` (`5Gi` default, pod `fs_group = 2000`) and uses the `Recreate` deployment strategy when persistence is enabled (`RollingUpdate` otherwise).
  - Deploys `rsyslog/rsyslog:latest` (`replicas = 1`, requests `50m`/`64Mi`, limits `200m`/`256Mi`) with TCP socket liveness/readiness probes and a `ClusterIP` Service on TCP/UDP port `514`.

## Security

- **Edge & Network**: Public traffic enters through Cloudflare (`proxy = true`), masking the OVHcloud LoadBalancer IP. The OpenStack LoadBalancer preserves client IP metadata using `PROXY protocol v2`, trusted only from the cluster's `network_cidr`.
- **Authentication**: Access to KubeAlert is gated at the Traefik Ingress layer by `oauth2-proxy` configured with GitHub OAuth (`provider_type = "github"`) via Traefik ForwardAuth middleware. Access is restricted to an explicit allowlist of GitHub usernames (`oauth_github_users`).
- **Least-Privilege RBAC & Container Hardening**: KubeAlert runs with a dedicated `ServiceAccount` bound to a read-only `ClusterRole` (no write verbs, no access to `secrets`). The container runs as non-root (`run_as_non_root = true`, UID/GID `10001`), sets `allow_privilege_escalation = false`, and drops all Linux capabilities (`capabilities.drop = ["ALL"]`).
- **CI/CD Supply Chain & Secret Handling**: Third-party GitHub Actions are pinned to immutable commit SHAs. Infrastructure workflows parse `KEY=VALUE` pairs from a single `ENV_SECRETS` repository secret, mask each value with `::add-mask::`, and export them to `$GITHUB_ENV` using randomized heredoc delimiters.

## CI/CD & Versioning

```mermaid
flowchart TD
    PR["Pull Request to master"] --> PRBuild["app-pr.yaml: Docker Buildx dry-run"]
    PR --> PRPlan["k8s-deploy.yaml: Verify GHCR image + make plan"]

    Push["Push to master (app/**, .releaserc*)"] --> Verify["app-build-push.yaml: Verify Docker build"]
    Verify --> SemRel["semantic-release (Conventional Commits)"]
    SemRel -->|"New version"| PushGHCR["Build & push ghcr.io/krycha1248/kubealert:vX.Y.Z"]
    PushGHCR --> Deploy["k8s-deploy.yaml (workflow_call): make apply"]

    ManualDestroy["workflow_dispatch (confirmation == DESTROY)"] --> Destroy["k8s-destroy.yaml: make init + make destroy"]
```

### Workflows (`.github/workflows/`)

- **[`app-pr.yaml`](.github/workflows/app-pr.yaml)**: Triggered on PRs to `main`/`master`. Runs a non-push Docker Buildx build of `app/Dockerfile` with GitHub Actions layer caching (`type=gha`).
- **[`app-build-push.yaml`](.github/workflows/app-build-push.yaml)**: Triggered on pushes to `master` touching `app/**`, `.github/workflows/app-*`, or `.releaserc*` (or via `workflow_dispatch`).
  1. Verifies the Docker image builds cleanly (dry-run).
  2. Runs `semantic-release` configured in [`.releaserc.json`](.releaserc.json) (`@semantic-release/commit-analyzer`, `@semantic-release/release-notes-generator`, `@semantic-release/github`) on `master`.
  3. When a new release is cut, builds and pushes `ghcr.io/krycha1248/kubealert:v<version>` to GHCR and invokes `k8s-deploy.yaml` via `workflow_call` with `action: apply` and the new tag.
- **[`k8s-deploy.yaml`](.github/workflows/k8s-deploy.yaml)**: Triggered on PRs to `master` (runs `make plan`), via `workflow_call` from `app-build-push.yaml` (runs `make apply`), or manually via `workflow_dispatch` (`plan`, `apply`, or `init`, with an optional `image_tag`).
  - Resolves `image_tag` from workflow input or falls back to the latest Git tag (`git tag -l --sort=-v:refname | head -n 1`).
  - Verifies the target image exists in GHCR via `docker manifest inspect` before running Terragrunt.
  - Serializes state operations using concurrency group `terraform-state-lock` (`cancel-in-progress: false`).
- **[`k8s-destroy.yaml`](.github/workflows/k8s-destroy.yaml)**: Manual `workflow_dispatch` workflow requiring exact input `confirmation = DESTROY` before running `make init` and `make destroy` under the `terraform-state-lock` concurrency group.

## Environment Lifecycle (Apply / Destroy)

### Prerequisites

- `terragrunt` (`1.1.0`), `terraform` (`1.17.2`) or `tofu` (`>= 1.5.0`), `kubectl`, `make`
- OVHcloud Public Cloud project with API credentials and an S3 Object Storage bucket (`krywlo-tfstate` in `waw`)
- Cloudflare API token with DNS edit permissions and a managed zone
- GitHub OAuth App credentials and SMTP credentials

### Required Environment Variables

For local runs, define these as `export KEY=VALUE` statements in a gitignored `variables.sh` file in the repository root. For GitHub Actions, store them as `KEY=VALUE` lines in the `ENV_SECRETS` repository secret.

| Category | Variable | Required | Description / Default |
| :--- | :--- | :--- | :--- |
| **Remote State (OVH S3)** | `AWS_ACCESS_KEY_ID` | Yes | OVH Object Storage S3 access key |
| | `AWS_SECRET_ACCESS_KEY` | Yes | OVH Object Storage S3 secret key |
| | `AWS_ENDPOINT_URL_S3` | Yes | OVH S3 endpoint (e.g. `https://s3.waw.io.cloud.ovh.net`) |
| **OVHcloud** | `TF_VAR_service_name` | Yes | OVHcloud Public Cloud project ID |
| | `OVH_APPLICATION_KEY` | Yes | OVH API application key |
| | `OVH_APPLICATION_SECRET` | Yes | OVH API application secret |
| | `OVH_CONSUMER_KEY` | Yes | OVH API consumer key |
| | `OVH_ENDPOINT` | Yes | OVH API region endpoint (e.g. `ovh-eu`) |
| **Cloudflare** | `CLOUDFLARE_API_TOKEN` | Yes | Cloudflare API token with DNS edit permissions |
| | `CLOUDFLARE_ACCOUNT_ID` | Yes | Cloudflare account ID |
| | `TF_VAR_zone_name` | No | DNS zone name (default: `wlodek.net`) |
| | `TF_VAR_domain_name` | No | Application FQDN (default: `kubealert.wlodek.net`) |
| **SMTP & Alerting** | `TF_VAR_smtp_host` | Yes | SMTP server hostname |
| | `TF_VAR_smtp_user` | Yes | SMTP username (also used as `alert_from_email`) |
| | `TF_VAR_smtp_password` | Yes | SMTP password or app token |
| | `TF_VAR_smtp_port` | No | SMTP port (default: `587`) |
| | `TF_VAR_smtp_use_tls` | No | Enable STARTTLS (default: `true`) |
| | `TF_VAR_smtp_use_ssl` | No | Enable direct SSL (default: `false`) |
| | `TF_VAR_alert_to_email` | No | Alert recipient email |
| | `TF_VAR_monitored_namespaces` | No | Comma-separated namespaces to watch (default: `""` = all) |
| | `TF_VAR_ignored_namespaces` | No | Ignored namespaces (default: `kube-system,local-path-storage`) |
| | `TF_VAR_alert_cooldown_seconds` | No | Duplicate alert suppression window in seconds (default: `900`) |
| | `TF_VAR_include_logs` | No | Attach recent container logs to email alerts (default: `true`) |
| **OAuth2 Proxy** | `TF_VAR_oauth_client_id` | Yes | GitHub OAuth App client ID |
| | `TF_VAR_oauth_client_secret` | Yes | GitHub OAuth App client secret |
| **Application** | `TF_VAR_app_image_tag` | No | Image tag to deploy (default: `latest`; resolved to latest Git tag in CI) |

### Makefile Commands

The [`Makefile`](Makefile) wraps `terragrunt run --all` against `infrastructure/live`.

**Local execution** (sources `./variables.sh` automatically, interactive Terragrunt):

```bash
# Full stack: init -> apply -> write kubeconfig to ~/.kube/config
make local

# Individual lifecycle stages
make init-instance-local
make plan-instance-local
make apply-instance-local
make config-instance-local
make destroy-instance-local
```

**CI / pre-exported environment** (runs `terragrunt --non-interactive` with variables already in the shell):

```bash
make init
make plan
make apply
make config
make destroy

# Equivalent to init + apply + config
make all
```

Extra arguments can be forwarded to `plan` via `TF_ARGS`:

```bash
make plan-instance-local TF_ARGS="-out=tfplan"
```

## Known Limitations / Future Improvements

- **Single-replica workloads (no HA/HPA)**: Both `kubealert` and `rsyslog` run with `replicas = 1`, without `HorizontalPodAutoscaler` or `PodDisruptionBudget`.
- **Rsyslog persistence & unpinned image**: Rsyslog uses a `ReadWriteOnce` PVC with a `Recreate` rollout strategy (causing brief log ingestion gaps during pod restarts) and defaults to `rsyslog/rsyslog:latest`.
- **Secrets injected as plain env vars**: `SMTP_PASSWORD` is passed directly in the Deployment container `env` block instead of using Kubernetes `Secret` objects or an external secret manager.
- **Unpinned external Terraform modules**: Remote modules from `krycha1248/terraform-modules` are referenced without `?ref=<tag>` version pins.
- **No automated application tests**: PR CI checks Docker image builds and `terragrunt plan`, but there are no unit or integration tests for the Python watcher.
- **Planned — Ephemeral Preview Environments**: PR-scoped ephemeral environments (isolated namespaces and preview subdomains provisioned on PR open and torn down on PR close).
