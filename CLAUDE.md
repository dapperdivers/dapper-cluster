# Dapper Cluster - Home Operations Repository

## Overview

This is a GitOps-managed Kubernetes home cluster running on Talos Linux with Flux CD for automated deployments. The infrastructure follows Infrastructure as Code (IaC) principles with comprehensive monitoring, automation, and self-healing capabilities.

## Git Workflow (Concurrent Claude Sessions)

Multiple Claude Code sessions often run against this repo at once. To avoid branch collisions:

- **The main checkout (`~/projects/dapper-cluster`) stays on `main` and clean.** Never switch branches, commit, or rebase there — a PreToolUse hook blocks `git checkout`/`git switch` in the main checkout.
- **Do all work in a git worktree.** Inside the repo, plain `claude` launches with `--worktree` automatically (mise PATH wrapper in `.claude/bin/`). If a session finds itself in the main checkout, it should move to a worktree with the EnterWorktree tool before editing.
- **Branch from `origin/main`** (fetch first), never from whatever local HEAD happens to be.
- **Ship changes as PRs.** Flux reconciles from GitHub, never from the local checkout, so nothing ever needs to land in the main working copy.

## Repository Structure

### Core Directories

- **`kubernetes/`** - Main Kubernetes manifests and configurations
- **`docs/`** - Documentation built with mdBook
- **`scripts/`** - Utility scripts for cluster operations

### Kubernetes Applications Structure (`kubernetes/apps/`)

- **`actions-runner-system/`** - GitHub Actions self-hosted runners
- **`agent-sandbox-system/`** - agent-sandbox controller (sandboxed agent pods)
- **`archestra/`** - Archestra pilot (LLM and MCP gateway in front of llama.cpp and some MCP servers)
- **`ai/`** - AI/ML workloads (llama.cpp model server, OpenClaw, Speaches, voice ingest)
- **`cert-manager/`** - TLS certificate management
- **`database/`** - Database services (CloudNative-PG, Dragonfly Redis, EMQX, NATS)
- **`default/`** - Default namespace applications
- **`external-secrets/`** - External secrets management
- **`flux-system/`** - Flux CD GitOps operator
- **`home-automation/`** - Home automation stack (ESPHome, Home Assistant, Node-RED, Zigbee2MQTT)
- **`mcp/`** - MCP tool servers that agents call (weather, deals, CVE, web fetch, Miniflux; see `mcp/README.md`)
- **`kube-system/`** - Core Kubernetes system components
- **`kyverno/`** - Policy engine for Kubernetes
- **`media/`** - Media server stack (Plex, \*arr apps, Overseerr, etc.)
- **`network/`** - Networking components (Envoy Gateway, DNS, SMTP relay)
- **`observability/`** - Monitoring stack (Prometheus, Grafana, VictoriaLogs, vmalert, Gatus)
- **`rook-ceph/`** - Rook-Ceph storage cluster (ceph-rbd RWO, cephfs RWX)
- **`roundtable/`** - Round Table operator, knights, chains and triggers
- **`security/`** - Security applications (Authentik, Vaultwarden)
- **`selfhosted/`** - Self-hosted applications (Actual, Atuin, Paperless-NGX, etc.)
- **`storage/`** - Storage support services (VolSync, snapshot-controller, Minio, Garage)
- **`system-upgrade/`** - Automated system upgrades

## Key Patterns

### Common Components Pattern

**IMPORTANT**: All namespace-level kustomizations should inherit common components by including:

```yaml
components:
  - ../../flux/components/common
```

The common components at `/kubernetes/flux/components/common/` provide:

- Namespace creation
- Shared repository definitions (app-template, etc.)
- SOPS secret management configuration
- Centralized cluster configuration via substitutions

### Adding a New Application

1. Create namespace directory under `/kubernetes/apps/<namespace>/`
2. Create namespace `kustomization.yaml` with:
   ```yaml
   apiVersion: kustomize.config.k8s.io/v1beta1
   kind: Kustomization
   namespace: <namespace>
   components:
     - ../../flux/components/common # Always include this!
   resources:
     - ./<app-name>/ks.yaml
   ```
3. Add `ks.yaml` defining the Flux Kustomization
4. Create `app/` subdirectory with:
   - `helmrelease.yaml` for Helm chart deployment
   - `kustomization.yaml` listing all resources
   - Any additional resources (secrets, configmaps, etc.)

## Standard File and Folder Naming Conventions

### Application Directory Structure

Each application follows this structure (counts are the number of files of that name under `kubernetes/`):

```
/kubernetes/apps/<namespace>/<app-name>/
├── ks.yaml                        # Flux Kustomization (sync definition)
├── app/                           # Main application resources
│   ├── kustomization.yaml         # Lists all app resources
│   ├── helmrelease.yaml           # HelmRelease (chartRef → OCIRepository)
│   ├── ocirepository.yaml         # Chart source (vendor charts; app-template comes from common)
│   ├── helm-values.yaml           # Helm values, only for the few apps that load values from a file
│   ├── kustomizeconfig.yaml       # Kustomize config for that values file (same apps)
│   ├── externalsecret.yaml        # ExternalSecret (optional, the usual way to get secrets)
│   ├── secret.sops.yaml           # SOPS-encrypted secret (optional, rare)
│   ├── configmap.yaml             # ConfigMaps (optional)
│   ├── httproute.yaml             # HTTPRoute (optional; or a `route:` block in the HelmRelease)
│   └── <custom-resources>.yaml    # Additional K8s resources, named by kind
└── <component>/                   # Additional components (optional)
    ├── kustomization.yaml
    └── <resources>.yaml
```

Apps are exposed through the shared Envoy Gateway, either with a `route:` block in the HelmRelease values (most apps) or with an `httproute.yaml` in `app/`. There is no per-app `gateway/` directory; the only gateway directory is `network/envoy-gateway/gateway`.

### File Naming Standards

#### Core Infrastructure Files

- **`ks.yaml`**: Flux Kustomization (always at app root level)
- **`kustomization.yaml`**: Kustomize resource lists (in each directory)
- **`helmrelease.yaml`**: HelmRelease using `chartRef` to an OCIRepository
- **`ocirepository.yaml`**: OCI chart source for vendor charts (upstream OCI, else `ghcr.io/home-operations/charts-mirror`); classic HelmRepositories are legacy-only
- **`helm-values.yaml`**: Helm chart values loaded from a file (in `app/`, six apps)
- **`kustomizeconfig.yaml`**: Kustomize configuration for that values file (in `app/`, with `helm-values.yaml`)

#### Security and Configuration

- **`externalsecret.yaml`**: ExternalSecret definitions (the most common secret form)
- **`secret.sops.yaml`**: SOPS-encrypted secret (rare; never edit by hand without the key)
- **`configmap.yaml`**: Application configuration
- **`namespace.yaml`**: Namespace definitions (when not using common components)
- **`rbac.yaml`**: Roles and bindings

#### Network and Gateway Resources

- **`httproute.yaml`**: HTTP routing definitions
- **`dnsendpoint.yaml`**: External DNS endpoint configurations
- **`gatewayclass.yaml`**: Gateway class definitions (`network/envoy-gateway/gateway`)
- **`envoyproxy.yaml`**: Envoy proxy configurations (`network/envoy-gateway/gateway`)

#### Storage and Backup

- **`pvc.yaml`**: PersistentVolumeClaim definitions
- **Backups** are VolSync, added to an app through the components in `kubernetes/flux/components/volsync/` (`repository` and `operations`) from its `ks.yaml`. There are no per-app backup schedule files.

#### Cluster Management

- **`receiver.yaml`**: Flux webhook receivers
- **`prometheusrule.yaml`**: Alerting and recording rules

### Resource Type Placement

#### By Directory Structure

- **Flux Resources**: `ks.yaml` files at app/component root
- **Helm Charts**: `helmrelease.yaml` in `app/` directory
- **Helm Values**: inline in `helmrelease.yaml`; `helm-values.yaml` with `kustomizeconfig.yaml` in `app/` for the few apps that use a values file
- **Secrets**: `externalsecret.yaml` (preferred) or `secret.sops.yaml` (always encrypted with SOPS)
- **Ingress**: a `route:` block in the HelmRelease or `httproute.yaml` in `app/`
- **Custom Resources**: Named by resource type (e.g., `rbac.yaml`, `prometheusrule.yaml`)

#### By Resource Category

- **Storage Resources**: `pvc.yaml` in the app's `app/`; the storage services live in `storage/` (VolSync, snapshot-controller, Minio, Garage)
- **DNS/Networking**: `dnsendpoint.yaml`, `httproute.yaml` for external connectivity
- **Backup Resources**: the VolSync components in `kubernetes/flux/components/volsync/`
- **Monitoring/Observability**: `prometheusrule.yaml`, `podmonitor.yaml`, `servicemonitor.yaml`

### Multi-Component Applications

For applications with several components (for example Envoy Gateway with `app/` and `gateway/`):

```
<app-name>/
├── ks.yaml                    # Primary component Kustomization
├── app/                       # Main application
│   └── ...
├── <component>/               # Additional component (e.g., gateway)
│   ├── kustomization.yaml
│   └── ...
└── <component>/               # Another component
    ├── kustomization.yaml
    └── ...
```

### Bootstrap & Configuration (`kubernetes/bootstrap/`)

- **`talos/`** - Talos Linux cluster configuration
  - `nodes/<role>/<hostname>.yaml` - Per-node patches (the directory is the role)
  - `patches/{controller,global}/` - Role-wide and cluster-wide patches
  - `versions.yaml` - Talos/Kubernetes versions; `render.sh` builds a node's config with plain `talosctl` (no talhelper, see its README)
- **`apps/`** - Helmfile for initial application deployment

### Flux Configuration (`kubernetes/flux/`)

- **`cluster/`** - Cluster-wide Flux resources
- **`components/`** - Reusable components and templates
- **`meta/`** - Helm repositories and metadata

## Key Technologies

- **OS**: Talos Linux (immutable Kubernetes-focused OS)
- **GitOps**: Flux CD v2
- **Networking**: Cilium CNI with L2 announcements; Envoy Gateway (Gateway API) for HTTP routing
- **Storage**: Rook-Ceph (ceph-rbd for RWO, cephfs for RWX); VolSync (restic) for backups
- **Monitoring**: Prometheus (kube-prometheus-stack), Grafana (grafana-operator), VictoriaLogs + fluent-bit, vmalert, Gatus
- **Security**: Authentik (SSO), Vaultwarden, cert-manager
- **Secrets**: External Secrets Operator with Infisical backend (SOPS/age for cluster-level secrets)
- **Automation**: Renovate for dependency updates

## Common Tasks

Run `task` (or `task default`) with no arguments to list every available task.

### Cluster Operations

```bash
# Force Flux to reconcile from Git
task reconcile

# Decode a Secret to plaintext [NS=default] [SECRET=required] [KEY=optional]
task kubernetes:view-secret SECRET=<name>

# Force-reconcile every resource of a kind [RESOURCE=hr|ks|gitrepo|ocirepo|es]
task kubernetes:sync RESOURCE=hr

# Sync all ExternalSecrets
task kubernetes:sync RESOURCE=es

# Diff / apply a local (unmerged) Flux Kustomization with live substitutions
task kubernetes:diff-ks NS=<ns> KS=<name>
task kubernetes:apply-ks NS=<ns> KS=<name>

# Reinstall a HelmRelease [NS=default] [HR=required]
task kubernetes:restart-helmrelease HR=<name>
```

### Talos Operations

```bash
# Dry run: what applying the rendered config would change (run before any apply)
task talos:diff-node IP=<ip>
task talos:diff-cluster

# Apply config to a single node / all nodes [IP=required]
task talos:apply-node IP=<ip>
task talos:apply-cluster

# Bootstrap the cluster (then the apps)
task bootstrap:talos
task bootstrap:apps
```

### Volume Management

```bash
# List all VolSync backups and their last sync time
task volsync:list

# Unlock a single / every VolSync Restic repo
task volsync:unlock NS=<ns> REPO=<name>
task volsync:unlock-all

# Snapshot or restore an app [NS=default] [APP=required]
task volsync:snapshot APP=<name>
task volsync:restore APP=<name> PREVIOUS=<n>
```

### Before you push

Run `task validate` (add `-- --all` to build every kustomization). It renders each kustomization directory your branch touches on the branch and on the merge base with `origin/main`, runs `kubeconform -strict -ignore-missing-schemas` and `shellcheck -S warning`, and prints the rendered diff. It needs no cluster access. Paste its rendered difference into the pull request body.

## Application Categories

### Media Stack

Complete media automation with Plex, Sonarr, Radarr, Prowlarr, Overseerr, and related tools for both standard and UHD content.

### Home Automation

Comprehensive home automation using Home Assistant, ESPHome, Node-RED, and Zigbee2MQTT for device management.

### AI/ML Services

Local AI inference with upstream llama.cpp's server across both Tesla P100s (tensor split; `ai/llama-cpp`, models as GGUF files on the `llm-models` volume), speech services (Speaches), and the OpenClaw assistant (molt).

### Observability

Full-stack monitoring with Prometheus metrics, Grafana dashboards (grafana-operator CRs), VictoriaLogs log aggregation with vmalert log-based alerting, and Gatus uptime monitoring (auto-discovered from HTTPRoutes).

### Self-hosted Applications

Various productivity and utility applications including Paperless-NGX, Actual budget, Atuin shell history, and more.

## External Integrations

- **DNS**: External DNS with Cloudflare
- **Routing**: Envoy Gateway internal/external Gateways (Gateway API HTTPRoutes); external traffic arrives via Cloudflare tunnel
- **Certificates**: Let's Encrypt via cert-manager
- **Monitoring**: Kromgo for external status reporting
- **Secrets**: Infisical for secret management

## Security Features

- Age-encrypted secrets with SOPS
- Authentik SSO for application access
- Network policies via Cilium
- Pod security standards enforcement
- Regular automated security updates

## Backup Strategy

- VolSync for application data replication
- PostgreSQL automated backups via CloudNative-PG
- Configuration stored in Git for disaster recovery

This cluster represents a production-ready home lab environment with enterprise-grade tooling and practices scaled for personal use.

## Important Notes

- Never commit unencrypted secrets
- Always test Talos config changes on a single node first
- Use `task reconcile` to force immediate Git sync
- Check `flux get all -A` before assuming changes aren't applied
- The cluster uses GitHub webhook for instant updates (configured separately)
- **API Gateway**: Envoy Gateway is configured for microservices with OIDC authentication
- **Gateway Routes**: Use HTTPRoute resources to expose services through the API gateway
