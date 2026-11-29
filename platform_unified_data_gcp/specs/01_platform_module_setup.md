# Spec 01: Platform Module Setup & Ownership Model

| Field | Value |
| :--- | :--- |
| **Status** | `Approved` |
| **Owner** | Xavier Ruiz |
| **Component** | `platform_unified_data_gcp/infra/{stacks/platform, envs}` · repository layout for `infra/stacks/domains` and `domains/` |
| **Stack** | OpenTofu `>= 1.12.2` · Terragrunt `>= 0.72` · `google ~> 8.10` · CFF `v60.0.0` · Project Factory `v18.4.0` |
| **Archetype / Tier** | Infrastructure-as-Code & GitOps · Full Spec (`7 REQs`, `7 TCs`) |
| **Depends On** | External Org bootstrap [`x-ruiz/platform_gcp_org_bootstrap`](https://github.com/x-ruiz/platform_gcp_org_bootstrap) |
| **Companion Spec** | [Spec 02](./02_github_actions_cicd.md) (Trunk-Based GitOps CI/CD & Tag Promotion) |

---

## 1. Overview & Design

### TL;DR
Each environment (`dev`, `uat`, `prod`) gets one GCP project built by a single OpenTofu module, `infra/stacks/platform/`, composing tag-pinned public Google Cloud modules declared in an atomic `module-versions.yaml`. Thin Terragrunt wrappers in `infra/envs/` deploy it: `dev` tracks `main` HEAD while `uat` and `prod` pin immutable `udp-gcp-vX.Y.Z` tags. A strict **ownership model** governs placement: anything project-level or shared across domains belongs to `infra/stacks/platform`, and domain stacks hold only per-domain resources.

### Architecture

```mermaid
%%{init: {"theme": "base", "themeCSS": "svg { background-color: #09090B !important; border-radius: 8px; }", "themeVariables": {"darkMode": true, "background": "#09090B", "mainBkg": "#18181B", "textColor": "#F4F4F5", "primaryColor": "#18181B", "primaryTextColor": "#F4F4F5", "primaryBorderColor": "#7C3AED", "lineColor": "#A855F7", "secondaryColor": "#16141F", "tertiaryColor": "#0F0F14", "edgeLabelBackground": "#18181B", "clusterBkg": "#0F0F14", "clusterBorder": "#52525B", "titleColor": "#D8B4FE", "fontFamily": "Inter, ui-sans-serif, system-ui, -apple-system, sans-serif", "fontSize": "13px"}, "flowchart": {"curve": "basis", "nodeSpacing": 42, "rankSpacing": 56, "padding": 14}}}%%
flowchart TB
    Org(["Org Bootstrap\nfolder · billing · KMS state bucket"])
    Versions["infra/stacks/platform/module-versions.yaml\nCFF v60.0.0 · Project Factory v18.4.0"]

    subgraph Envs["1. infra/envs (Terragrunt · zero .tf files)"]
        Root["root.hcl\nbackend · encryption · provider"]
        Dev["dev\ntracks main HEAD"]
        Pinned["uat · prod\nrelease.yaml → udp-gcp-vX.Y.Z"]
    end

    subgraph Platform["2. infra/stacks/platform (project-level & shared)"]
        Project["Project + APIs\nlabels · PREVENT · no default VPC"]
        Net["VPC · PGA subnet · firewalls\nopt-in NAT & flow logs"]
        Budget["Budget + email channel\n50% / 80% / 100%"]
        Shared["Shared cross-domain resources\nadded by later specs"]
    end

    Domains(["3. Domain stacks\nper-domain resources only\nread platform outputs"])

    Org -->|"folder & billing IDs"| Root
    Root --> Dev
    Root --> Pinned
    Versions ==>|"pinned upstream tags"| Platform
    Dev ==>|"deploys"| Platform
    Pinned ==>|"deploys tag"| Platform
    Project ==> Net
    Project ==> Budget
    Project ==> Shared
    Platform -.->|"Terragrunt dependency outputs"| Domains

    classDef core fill:#2E1065,stroke:#A855F7,stroke-width:2px,color:#F5F3FF
    classDef service fill:#18181B,stroke:#7C3AED,stroke-width:1.5px,color:#F4F4F5
    classDef external fill:#27272A,stroke:#71717A,stroke-width:1.5px,color:#E4E4E7

    class Project core
    class Net,Budget,Shared,Root,Dev,Pinned service
    class Org,Versions,Domains external

    style Envs fill:#16141F,stroke:#6D28D9,stroke-width:1.25px,stroke-dasharray:4 3,color:#C4B5FD
    style Platform fill:#0F0F14,stroke:#52525B,stroke-width:1.5px,color:#D8B4FE
```

### Key Design Decisions
- **Upstream modules, not local copies:** `infra/stacks/platform/` sources Google's public modules by immutable semver tag, eliminating the maintenance drift of hand-rolled `infra/modules/`.
- **Root stacks grouped under `infra/stacks/`:** `platform` and `domains` are independently stated, locked and tagged root stacks, not reusable child modules. They live together under `infra/stacks/`, and `infra/modules/` stays forbidden so the name can never be mistaken for hand-rolled modules.
- **Atomic release unit:** Storing `module-versions.yaml` inside `infra/stacks/platform/` ensures every `udp-gcp-vX.Y.Z` tag freezes platform config and upstream module versions together.
- **Single-owner resource model:** Project-level and cross-domain resources live only in `infra/stacks/platform`, preventing domain stacks from racing on API enablement or mutating project-wide IAM.
- **`$0/mo` idle baseline:** Cloud NAT and flow logs are opt-in (`false` default), and destructive teardown is blocked by `deletion_policy = "PREVENT"`.

### Done Looks Like
- `tofu fmt -check -recursive`, `terragrunt hcl fmt --check`, `terragrunt render --json`, `tofu validate`, `tflint --recursive`, `trivy config` (`HIGH,CRITICAL`), and offline mocked `tofu test` all exit `0`.
- Acceptance cases `TC-001` through `TC-007` are verified.

---

## 2. Scope

### In Scope
- One `infra/stacks/platform/` module composing 5 tag-pinned upstream modules with committed multi-platform lockfile (`darwin_arm64` + `linux_amd64`) and offline mocked tests.
- `infra/stacks/platform/module-versions.yaml` as the single source of upstream repository URLs and `vX.Y.Z` tags.
- `infra/envs/root.hcl` plus thin `dev`/`uat`/`prod` Terragrunt wrappers with `release.yaml` pins for `uat` and `prod`.
- The resource ownership model (§4.1) and repository stack map (§4.3) governing all downstream stacks.

### Out of Scope (Non-Goals)
- **CI/CD workflow YAML:** PR checks, path-scoped plans/applies, and tag promotion live in [Spec 02](./02_github_actions_cicd.md).
- **Local or vendored modules:** No `infra/modules/`, vendored clones, or version-sync scripts.
- **Floating Git refs:** Never `?ref=main`, `?ref=master`, or unpinned module URLs.
- **Lakehouse resources:** Shared lakehouse platform resources live in [Spec 04](./04_lakehouse_platform_extension.md), and per-domain resources start in [Spec 05](./05_domain_bronze_layer.md).

---

## 3. Functional Requirements

Exact parameter names, defaults, and constraints live once in **Section 4**.

### Platform Composition

| ID | What | Why | How |
| :--- | :--- | :--- | :--- |
| `REQ-01` | Atomic version manifest | Freezes platform config and upstream tags together in every `udp-gcp-vX.Y.Z` release | Upstream module URLs and `vX.Y.Z` tags are read strictly from `infra/stacks/platform/module-versions.yaml` with zero hardcoded `?ref=` literals |
| `REQ-02` | 5-module platform composition | Standardizes a hardened project, network, and budget per environment | Compose the 5 upstream modules in §4.2 with a random `-xxxx` project suffix, mandatory labels, and `PREVENT` deletion |
| `REQ-03` | Resource ownership model | Keeps project-wide settings in one stack and minimizes domain blast radius | Enforce §4.1 rules; `infra/stacks/platform` exposes every output consumed by downstream domain stacks |

### Environments & Verification

| ID | What | Why | How |
| :--- | :--- | :--- | :--- |
| `REQ-04` | DRY Terragrunt root | Eliminates duplicated backend, encryption, and provider boilerplate | `infra/envs/root.hcl` generates KMS-encrypted GCS backend and split region-bound providers: env-billed default (`user_project_override = true`) for workload resources and seed-billed `google.project_factory` (`user_project_override = false`) for project lifecycle & budgets (§4.6) |
| `REQ-05` | Thin env wrappers & release pins | Isolates `uat`/`prod` from `main` HEAD while `dev` iterates freely | Zero `.tf` files under `infra/envs/`; `dev` tracks the local module; `uat`/`prod` deploy only immutable `release.yaml` tags |
| `REQ-06` | Input validation & multi-platform lock | Fails fast on invalid config and keeps CI/local runs reproducible | Enforce §4.4 validation constraints and commit lockfile for macOS ARM and Linux AMD64 |
| `REQ-07` | Offline composition tests | Verifies module wiring and cost/security invariants without GCP credentials | Mocked OpenTofu test suite covering happy-path composition and negative validation cases |

---

## 4. Contract & Blueprint

### 4.1 Resource Ownership Model

**Decision test:** if a resource would still exist with zero domains, or affects the whole project, it belongs in `infra/stacks/platform`.

| Resource Kind | Owner | Rule / Example |
| :--- | :--- | :--- |
| Project, billing link, labels, all project APIs | `infra/stacks/platform` | Enabled on each env project only (never seed); domain stacks never declare `google_project_service` |
| Project-level IAM, network, firewalls, NAT, budget | `infra/stacks/platform` | Domain stacks never declare `google_project_iam_*` or network/budget resources |
| Shared cross-domain resources | `infra/stacks/platform` | Shared catalogs or connections used by all domains; exposed via platform outputs |
| Per-domain resources | Domain stack | Domain buckets & bucket IAM; read platform outputs via Terragrunt `dependency`; platform release ships first |

### 4.2 Upstream Modules (`infra/stacks/platform/`)

| Concern | Upstream Module | Tag | Behavioral Contract |
| :--- | :--- | :--- | :--- |
| **Project & APIs** | CFF `//modules/project` + `google_project_service` | `v60.0.0` | Under `platform_folder_id`, random `-xxxx`, no default VPC, mandatory labels, `PREVENT`; baseline + `extra_platform_apis` enabled via `google_project_service` (`disable_on_destroy = false`) under `google.project_factory` so CFF never bills workload service-agent lookups to seed |
| **VPC & Subnet** | CFF `//modules/net-vpc` | `v60.0.0` | Custom mode, regional subnet with Private Google Access, opt-in flow logs |
| **Firewalls** | CFF `//modules/net-vpc-firewall` | `v60.0.0` | Allow IAP SSH (`35.235.240.0/20`, TCP `22`) to `iap_ssh_target_tags`, intra-subnet allow, low-priority deny-all-ingress fallback |
| **Cloud NAT** | CFF `//modules/net-cloudnat` | `v60.0.0` | Provisioned only when `enable_cloud_nat = true` |
| **Budget** | Project Factory `//modules/budget` + Monitoring email channel | `v18.4.0` | Monthly USD budget with `[0.5, 0.8, 1.0]` thresholds alerting `budget_alert_email` |

### 4.3 Repository Layout & Stack Map

```text
platform_unified_data_gcp/
├── infra/
│   ├── stacks/         # Independently released root stacks (not local modules; see §1)
│   │   ├── platform/   # Project-level & shared stack (module-versions.yaml, lockfile, mocked tests)
│   │   └── domains/    # Per-domain stack (domain.schema.json, module-versions.yaml, lockfile, tests)
│   └── envs/           # Unified Terragrunt wrappers (root.hcl, <env>/{platform, domains}/, zero .tf files)
└── domains/            # Stage 2/3 per-domain table & view definitions (domains/<domain>/, added by later specs)
```

| Stack | Holds | State Prefix | Release Tag | `release.yaml` Key |
| :--- | :--- | :--- | :--- | :--- |
| `infra/stacks/platform` | Project-level & shared resources (§4.1) | `envs/<env>` | `udp-gcp-vX.Y.Z` | `platform_version` |
| `infra/stacks/domains` | Per-domain resources from `infra/envs/<env>/domains/*/domain.yaml` | `envs/<env>/domains` | `udp-domains-vX.Y.Z` | `domains_version` |

### 4.4 Platform Inputs & Mandatory Labels

| Input | Type | Default | Constraint |
| :--- | :--- | :--- | :--- |
| `environment` | `string` | *required* | `dev`, `uat`, or `prod` |
| `platform_folder_id` | `string` | *required* | `^(folders/)?[0-9]+$` |
| `billing_account_id` | `string` | *required* | `^[A-Z0-9]{6}-[A-Z0-9]{6}-[A-Z0-9]{6}$` |
| `project_id` | `string` | *required* | Base prefix `^[a-z][a-z0-9-]{2,23}[a-z0-9]$`; `-xxxx` appended |
| `project_name` | `string` | *required* | Display name, 4–30 chars |
| `region` | `string` | `"us-central1"` | Valid GCP region |
| `subnet_cidr` | `string` | *required* | Valid IPv4 CIDR, non-overlapping per env |
| `enable_cloud_nat` | `bool` | `false` | Opt-in (`$0/mo` default) |
| `enable_flow_logs` | `bool` | `false` | Opt-in |
| `monthly_budget_usd` | `number` | `50` | `> 0` |
| `budget_alert_email` | `string` | *required* | Valid email address |
| `deletion_policy` | `string` | `"PREVENT"` | `PREVENT`, `DELETE`, or `ABANDON` |
| `platform_name` | `string` | `"unified-data-platform"` | Lowercase label value |
| `cost_center` | `string` | `"engineering-playground"` | Lowercase label value |
| `iap_ssh_target_tags` | `list(string)` | `["allow-iap-ssh"]` | Non-empty |
| `extra_platform_apis` | `list(string)` | `[]` | Valid `*.googleapis.com` service names merged additively with the platform baseline |

**Mandatory labels** on every label-supporting resource: `managed_by = "opentofu"`, `platform`, `environment`, `cost_center` (downstream stacks may add labels, never drop these).

### 4.5 Platform Outputs

| Output | Value | Consumer |
| :--- | :--- | :--- |
| `project_id` | Env project ID with `-xxxx` | Domain stacks & CI |
| `project_number` | Numeric project number | IAM & budget audits |
| `vpc_id` | Custom VPC ID | Compute & data stacks |
| `subnet_id` | Primary subnet ID | Workloads |
| `nat_enabled` | Whether Cloud NAT exists | Cost audits |
| `budget_id` | Billing budget ID | Cost governance |
| `notification_channel_id` | Email channel ID | Alerting |

### 4.6 Terragrunt Root & External Payloads

| Env Var / Setting | Contract |
| :--- | :--- |
| Remote state & encryption | `backend "gcs"` on `UDP_GCP_STATE_BUCKET` (`envs/<env>`) with enforced `gcp_kms` + `aes_gcm` (`UDP_GCP_STATE_KMS_KEY_ID`) |
| Provider quota billing | Default `google` & `google-beta` set `user_project_override = true` so workload APIs bill quota to the target env project; aliased `google.project_factory` sets `user_project_override = false` for `module.project`, `google_project_service.platform_apis`, and `module.budget` so project lifecycle, Service Usage, and billing-account calls use seed project bootstrap APIs |
| `UDP_GCP_PLATFORM_REPO` | Single source of tagged module Git URL for standalone graduation portability |
| `UDP_GCP_OFFLINE_TEST` / `UDP_GCP_EPHEMERAL_PLAN_STATE` | Disables remote state for offline tests or Day-0 pre-first-apply PR plans |
| Env source routing | `dev` tracks local `../../../stacks/platform//.`; `uat` & `prod` resolve tagged Git refs from `<env>/platform/release.yaml` |

```yaml
# infra/stacks/platform/module-versions.yaml (versions must match ^v[0-9]+\.[0-9]+\.[0-9]+$)
modules:
  cloud-foundation-fabric:
    repository: "https://github.com/GoogleCloudPlatform/cloud-foundation-fabric.git"
    version: "v60.0.0"
  terraform-google-project-factory:
    repository: "https://github.com/terraform-google-modules/terraform-google-project-factory.git"
    version: "v18.4.0"
```

```yaml
# infra/envs/{uat,prod}/platform/release.yaml (must match ^(unreleased|udp-gcp-v[0-9]+\.[0-9]+\.[0-9]+)$)
platform_version: "unreleased"
```

---

## 5. Invariants & Failure Modes

### Key Invariants
- **Single owner per resource:** Project-level and shared resources exist only in `infra/stacks/platform` (§4.1).
- **Immutable pinning:** Upstream tags and `platform_version` match strict semver regexes; floating branches are forbidden.
- **Environment isolation on one trunk:** `infra/stacks/platform/**` edits affect `dev` only until a tag is promoted to `uat`/`prod`.
- **No local modules or wrapper HCL:** Neither `infra/modules/` nor any `.tf` file under `infra/envs/` exists.
- **Quota isolation & fail-closed encryption:** Workload API calls bill the env project while project-factory & billing-budget calls use the seed-billed `google.project_factory` alias (preventing Day-0 / `cloudresourcemanager` chicken-and-egg failures); remote state requires KMS encryption, and default inputs incur `$0/mo` idle network cost.

### Failure Modes

| Condition | Expected Behavior | Guarantee |
| :--- | :--- | :--- |
| Floating or malformed tag in `module-versions.yaml` / `release.yaml` | CI schema gate fails before GCP auth | Only immutable tags deploy |
| `uat`/`prod` targeted while `release.yaml` is `"unreleased"` | CI skips env; local run fails on invalid ref | Zero accidental provisioning |
| Missing state bucket or KMS key env var | Terragrunt fails closed before state init | Never falls back to plaintext/local state |
| Workload API quota billed to seed project, or project-factory call hits Day-0 `403 SERVICE_DISABLED` | Default provider bills workloads to env (`user_project_override = true`); `google.project_factory` bills project/API lifecycle & budgets to seed (`user_project_override = false`) | Workload APIs stay off seed project with zero Day-0 bootstrap deadlock |
| Domain stack declares project API/IAM | Review & `TC-007` fail | Ownership model holds |
| Accidental project destroy | `deletion_policy = "PREVENT"` error | Requires explicit override |

---

## 6. Acceptance & Verification (`TC-*`)

| Case | Scenario | Pass Condition |
| :--- | :--- | :--- |
| `TC-001` (`REQ-04`, `REQ-06`) | Format, validate, lint & scan | `tofu fmt`, `terragrunt hcl fmt`, `tofu validate`, offline `terragrunt validate`, `tflint`, and `trivy config` exit `0`. |
| `TC-002` (`REQ-01`, `REQ-05`) | Wrapper & module hygiene | `infra/modules/` absent, zero `.tf` files in `infra/envs/`, and zero hardcoded `?ref=v...` literals in `infra/stacks/platform/`. |
| `TC-003` (`REQ-01`, `REQ-05`) | Version & release manifest audit | `module-versions.yaml` and both `release.yaml` files match their §4.6 semver/pin regexes. |
| `TC-004` (`REQ-04`, `REQ-05`) | Source, KMS & provider resolution | `terragrunt render --json` resolves local source for `dev`, tagged sources for `uat`/`prod`, KMS encryption, default providers with `user_project_override = true`, and `google.project_factory` with `user_project_override = false`. |
| `TC-005` (`REQ-02`, `REQ-06`, `REQ-07`) | Mocked composition & negative tests | `tofu test` wires all 5 upstream modules, creates zero NAT/flow-logs by default, and rejects invalid `environment`, CIDR, and non-positive budget. |
| `TC-006` (`REQ-06`) | Lockfile & portability | Lockfile covers `darwin_arm64` and `linux_amd64`; `UDP_GCP_PLATFORM_REPO` parameterizes tagged source in one place. |
| `TC-007` (`REQ-03`) | Ownership boundary | Zero `google_project`, `google_project_service`, or `google_project_iam_*` resources exist in any stack outside `infra/stacks/platform`. |
