# Spec 05: Domain Manifest, Env Promotion & Bronze Storage Layer

| Field | Value |
| :--- | :--- |
| **Status** | `Approved` |
| **Owner** | Xavier Ruiz |
| **Component** | `platform_unified_data_gcp/lakehouse/schemas` · `platform_unified_data_gcp/infra/domains` · `platform_unified_data_gcp/infra/envs/<env>/{platform, domains}` |
| **Stack** | OpenTofu `>= 1.12.2` · Terragrunt `>= 0.72` · `google ~> 8.10` · CFF `v60.0.0` · JSON Schema Draft 2020-12 |
| **Archetype / Tier** | Infrastructure-as-Code & GitOps · Mini-Spec (`6 REQs`, `8 TCs`) |
| **Depends On** | [Spec 01](./01_platform_module_setup.md), [Spec 02](./02_github_actions_cicd.md), [Spec 03](./03_data_lakehouse_architecture.md), [Spec 04](./04_lakehouse_platform_extension.md) |
| **Related** | `sdk_lakehouse/specs/05_iceberg_gcp_biglake_plugin.md` (`gcp_biglake` SPI) |

---

## 1. Overview & Design

### TL;DR
This Mini-Spec delivers the per-domain half of Spec 03's Stage 1 with environment-scoped domain onboarding and promotion. It defines the cloud-agnostic **`domain.yaml` manifest contract** (validated by JSON Schema and OpenTofu), reorganizes `infra/envs/<env>/` into sibling **`platform/`** and **`domains/`** Terragrunt units sharing `infra/envs/root.hcl` with unit-scoped CI routing, and locates manifests per environment under `infra/envs/<env>/domains/<domain>/domain.yaml`—seeded in `dev` (`football`) and promoted strictly **`dev` → `uat` → `prod`** via PRs. The `infra/domains` stack provisions **one hardened GCS bucket per promoted manifest** (`raw/`, `quarantine/`, `iceberg/`) with bucket-level IAM for the Spec 04 service accounts at `$0/mo` idle cost.

### Architecture

```mermaid
%%{init: {"theme": "base", "themeCSS": "svg { background-color: #09090B !important; border-radius: 8px; }", "themeVariables": {"darkMode": true, "background": "#09090B", "mainBkg": "#18181B", "textColor": "#F4F4F5", "primaryColor": "#18181B", "primaryTextColor": "#F4F4F5", "primaryBorderColor": "#7C3AED", "lineColor": "#A855F7", "secondaryColor": "#16141F", "tertiaryColor": "#0F0F14", "edgeLabelBackground": "#18181B", "clusterBkg": "#0F0F14", "clusterBorder": "#52525B", "titleColor": "#D8B4FE", "fontFamily": "Inter, ui-sans-serif, system-ui, -apple-system, sans-serif", "fontSize": "13px"}, "flowchart": {"curve": "basis", "nodeSpacing": 42, "rankSpacing": 56, "padding": 14}}}%%
flowchart TB
    subgraph Promo["1. Per-Env Domain Manifest Promotion (prod ⊆ uat ⊆ dev)"]
        Schema{"lakehouse/schemas/domain.schema.json\nDraft 2020-12 · Cloud-Agnostic\nadditionalProperties: false"}
        DevMan["infra/envs/dev/domains/\n<domain>/domain.yaml\nOnboard first · Seed: football"]
        UatMan["infra/envs/uat/domains/\n<domain>/domain.yaml\nPromoted via PR from dev"]
        ProdMan["infra/envs/prod/domains/\n<domain>/domain.yaml\nPromoted via PR from uat"]
        DevMan ==>|"Promote PR"| UatMan
        UatMan ==>|"Promote PR"| ProdMan
        Schema -.->|"validates"| DevMan
        Schema -.->|"validates"| UatMan
        Schema -.->|"validates"| ProdMan
    end

    subgraph Envs["2. Unified infra/envs/<env>/ Sibling Units (Shared root.hcl)"]
        CIRouter{"Unit-Scoped CI Routing\nPlatform diffs -> platform only\nDomain diffs -> domains only"}
        PlatUnit["<env>/platform/terragrunt.hcl\nState: envs/<env> · udp-gcp-v*\nOutputs: project · catalog & conn SAs"]
        DomUnit["<env>/domains/terragrunt.hcl\nState: envs/<env>/domains · udp-domains-v*\nReads local */domain.yaml -> var.domains"]
    end

    subgraph Storage["3. infra/domains/ Stack (Per-Domain Only)"]
        DomBuckets[("Domain Buckets · 1 per env manifest\nudp-<env>-<slug>-<suffix>\nraw/ · quarantine/ · iceberg/")]
    end

    SDK(["Stage 2: sdk-lakehouse\nbronze.<domain> -> <slug>/iceberg/"])

    DevMan -->|"dev manifests"| DomUnit
    UatMan -->|"uat manifests"| DomUnit
    ProdMan -->|"prod manifests"| DomUnit
    CIRouter -.->|"platform unit"| PlatUnit
    CIRouter -.->|"domains unit"| DomUnit
    PlatUnit -.->|"Terragrunt dependency"| DomUnit
    DomUnit ==>|"provisions + bucket IAM"| DomBuckets
    SDK ==>|"namespace location"| DomBuckets

    classDef core fill:#2E1065,stroke:#A855F7,stroke-width:2px,color:#F5F3FF
    classDef service fill:#18181B,stroke:#7C3AED,stroke-width:1.5px,color:#F4F4F5
    classDef store fill:#09090B,stroke:#C084FC,stroke-width:1.5px,color:#EDE9FE
    classDef external fill:#27272A,stroke:#71717A,stroke-width:1.5px,color:#E4E4E7
    classDef guard fill:#3B0764,stroke:#E879F9,stroke-width:2px,stroke-dasharray:5 3,color:#FAF5FF

    class DevMan,DomUnit core
    class UatMan,ProdMan service
    class DomBuckets store
    class PlatUnit,SDK external
    class Schema,CIRouter guard

    style Promo fill:#0F0F14,stroke:#52525B,stroke-width:1.5px,color:#D8B4FE
    style Envs fill:#16141F,stroke:#6D28D9,stroke-width:1.25px,stroke-dasharray:4 3,color:#C4B5FD
    style Storage fill:#0F0F14,stroke:#52525B,stroke-width:1.5px,color:#D8B4FE
```

### Key Design Decisions
- **Per-env manifests with strict promotion (`dev` → `uat` → `prod`):** Onboarding a new domain creates `infra/envs/dev/domains/<domain>/domain.yaml` affecting `dev` only. Promoting a domain copies its manifest into `uat` and then `prod` via PR (`prod ⊆ uat ⊆ dev`), decoupling domain rollouts from stack releases.
- **Sibling Terragrunt units under unified `infra/envs/<env>/`:** Separating `<env>/platform/` (state `envs/<env>`, zero migration for live `dev`) and `<env>/domains/` (state `envs/<env>/domains`) under one shared `infra/envs/root.hcl` isolates blast radius while allowing unit-scoped CI to plan and apply only the changed `(env, unit)` pair.
- **Two independent promotion axes:** `infra/envs/{uat,prod}/domains/release.yaml` (`udp-domains-vX.Y.Z`) pins module HCL independently from `infra/envs/{uat,prod}/platform/release.yaml` (`udp-gcp-vX.Y.Z`), while `domain.yaml` files promote individual domains up environments verbatim (falling back to each env's `default_raw_retention_days` when omitted).
- **Cloud-agnostic manifest, dual-validated:** `domain.yaml` contains zero cloud-specific keys so future platforms (e.g., AWS) reuse it verbatim; JSON Schema + progression checks catch errors fast in CI while OpenTofu guards every plan.
- **Prefix-scoped lifecycle without `dev` Nearline penalties:** Expiry applies strictly to `raw/` and `quarantine/` (never `iceberg/`), and Nearline@30d is omitted whenever effective retention is `<= 30` days.

### Done Looks Like
- `check-jsonschema` validates every `infra/envs/*/domains/*/domain.yaml` (starting with `dev/domains/football/domain.yaml`) against `lakehouse/schemas/domain.schema.json`, and the progression check verifies `prod ⊆ uat ⊆ dev`.
- Unit-scoped change detection routes platform edits exclusively to `platform` and domain edits exclusively to `domains`, preserving existing `envs/<env>` state for `platform`.
- `tofu fmt -check`, `terragrunt hcl fmt --check`, `terragrunt render`, `tofu validate`, `tflint`, `trivy config` (`HIGH,CRITICAL`), and offline mocked `tofu test` all exit `0`, verifying `TC-001`–`TC-008`.

---

## 2. Scope

### In Scope
- The `domain.yaml` v1 JSON Schema (`lakehouse/schemas/domain.schema.json`), the `dev` seed manifest (`infra/envs/dev/domains/football/domain.yaml`), and a static `dev` → `uat` → `prod` progression validator (`prod ⊆ uat ⊆ dev`).
- Unified `infra/envs/<env>/{platform, domains}/` Terragrunt wrappers sharing `infra/envs/root.hcl` (zero `.tf` files in `infra/envs/`, preserved `envs/<env>` state prefix for `platform`, isolated `envs/<env>/domains` state prefix for `domains`).
- Unit-scoped CI change detection and workflow path alignment (`scripts/detect_affected_envs.sh` and `.github/workflows/udp-gcp-{pr-check,apply,promote}.yml`) so platform changes run only `platform` and domain changes run only `domains`.
- Pure `infra/domains/` OpenTofu module (`module-versions.yaml`, multi-platform lockfile `darwin_arm64` + `linux_amd64`, offline mocked tests) provisioning one hardened GCS bucket per env manifest (cleanly handling empty `{}` before domains are promoted to `uat`/`prod`) with prefix lifecycle rules and Spec 04 SA bucket IAM.

### Out of Scope (Non-Goals)
- **Project-level or shared resources:** APIs, project IAM, catalog, and connection belong strictly to `infra/platform` (Spec 01 §4.1, Spec 04).
- **Shared landing bucket:** Raw and quarantined payloads live inside each domain's own bucket.
- **Automated domain promotion workflow, `CODEOWNERS` enforcement, Silver/Gold datasets, domain principals, Bronze DDL, and Pub/Sub streaming resources:** Owned by Mini-Specs `06`–`10` (this spec validates and outputs `enable_streaming` and establishes manual PR promotion of `domain.yaml` manifests; Spec 06 automates `udp-domains-promote.yml`).

---

## 3. Functional Requirements

Exact parameter names, defaults, and constraints live once in **Section 4**.

### Domain Manifest, Promotion & Stack Wiring

| ID | What | Why | How |
| :--- | :--- | :--- | :--- |
| `REQ-01` | Cloud-agnostic `domain.yaml`, dual validation & progression | Enables zero-HCL domain onboarding portable across clouds with safe env promotion | Draft 2020-12 schema (`additionalProperties: false`, §4.1), `dev` `football` seed, OpenTofu validations enforcing directory-to-`domain` parity, and static `prod ⊆ uat ⊆ dev` progression check |
| `REQ-02` | Unified `infra/envs/<env>/{platform, domains}/` layout | Co-locates env config under `infra/envs/<env>/` while preserving isolated states and zero live `dev` migration | Shared `infra/envs/root.hcl` emits KMS-encrypted state at `envs/<env>` for `platform` and `envs/<env>/domains` for `domains`; each `<env>/domains/terragrunt.hcl` reads only its own `*/domain.yaml` manifests into `var.domains` |
| `REQ-03` | Dual promotion & unit-scoped CI routing | Lets `dev` iterate and domains promote `dev` → `uat` → `prod` without triggering unrelated platform plans/applies | `dev` tracks local `../../../{platform,domains}//.`; `uat`/`prod` pin `release.yaml` (`udp-gcp-v*` / `udp-domains-v*`); CI routes platform diffs to `platform` only and domain diffs to `domains` only (§4.2) |
| `REQ-04` | Platform dependency & pinned modules | Consumes Spec 04 outputs without duplication and prevents upstream drift | `<env>/domains/terragrunt.hcl` declares `dependency "platform"` (`config_path = "../platform"`, with offline mocks) for `project_id`, `biglake_service_account`, and `bigquery_connection_sa`; pin CFF in `infra/domains/module-versions.yaml` |

### Bronze Storage

| ID | What | Why | How |
| :--- | :--- | :--- | :--- |
| `REQ-05` | Per-domain hardened buckets | Isolates replay, quarantine, and Bronze data per domain without `dev` early-deletion fees | Provision one hardened CFF `//modules/gcs` bucket per manifest (`for_each = var.domains`, cleanly supporting `{}` in unpromoted envs) with §4.3 derivation and prefix lifecycle rules |
| `REQ-06` | Bucket IAM, outputs & tests | Unblocks `sdk-lakehouse` and Mini-Specs `06`–`10` with offline verification | Grant Spec 04 SA bucket IAM (§4.6), emit `domain_buckets` output (§4.5), commit multi-platform lockfile, and ship mocked tests |

---

## 4. Contract & Blueprint

### 4.1 Repository Layout, Manifest Contract (`domain.yaml` v1) & Promotion Flow

```text
platform_unified_data_gcp/
├── infra/
│   ├── platform/                          # Shared platform OpenTofu stack (Spec 01 + Spec 04)
│   ├── domains/                           # Per-domain OpenTofu stack (module-versions.yaml, lockfile, tests)
│   └── envs/                              # Unified Terragrunt wrappers (zero .tf files)
│       ├── root.hcl                       # Shared KMS state, providers, common inputs
│       ├── dev/
│       │   ├── platform/terragrunt.hcl    # State: envs/dev · local ../../../platform//.
│       │   └── domains/
│       │       ├── terragrunt.hcl         # State: envs/dev/domains · local ../../../domains//.
│       │       └── football/domain.yaml   # Onboarded in dev first (seed)
│       ├── uat/
│       │   ├── platform/{terragrunt.hcl, release.yaml}   # udp-gcp-vX.Y.Z
│       │   └── domains/{terragrunt.hcl, release.yaml}    # udp-domains-vX.Y.Z + promoted <domain>/domain.yaml
│       └── prod/
│           ├── platform/{terragrunt.hcl, release.yaml}   # udp-gcp-vX.Y.Z
│           └── domains/{terragrunt.hcl, release.yaml}    # udp-domains-vX.Y.Z + promoted <domain>/domain.yaml
└── lakehouse/
    └── schemas/domain.schema.json         # Draft 2020-12 JSON Schema
```

Every `infra/envs/<env>/domains/<domain>/domain.yaml` enforces `additionalProperties: false` at all levels with zero cloud-specific keys:

| Field | Type | Required / Default | Constraint |
| :--- | :--- | :--- | :--- |
| `schema_version` | `integer` | *required* | Must equal `1` |
| `domain` | `string` | *required* | `^[a-z][a-z0-9_]{1,30}[a-z0-9]$`; matches parent directory name |
| `business_function` | `string` | *required* | 3–120 chars |
| `owner_group` | `string` | *required* | Valid group email address |
| `description` | `string` | *required* | 10–500 chars |
| `cost_center` | `string` | optional · stack default | Lowercase label value (`^[a-z][a-z0-9-]{1,61}[a-z0-9]$`) |
| `storage.raw_retention_days` | `integer` | optional · env default | `7..3650`; applies strictly to `raw/` and `quarantine/` |
| `ingestion.enable_streaming` | `boolean` | optional · `false` | Consumed by Mini-Spec `10` |

```yaml
# infra/envs/dev/domains/football/domain.yaml
schema_version: 1
domain: football
business_function: "Sports performance analytics"
owner_group: football-data-owners@example.com
description: "Premier League matches, teams, and player statistics"
storage:
  raw_retention_days: 30
ingestion:
  enable_streaming: false
```

**Domain Promotion Contract (`dev` → `uat` → `prod`):**
1. **Onboard in `dev`:** Add `infra/envs/dev/domains/<domain>/domain.yaml` via PR; merges plan and apply **`(dev, domains)` only**.
2. **Promote `dev` → `uat`:** Open a PR copying `<domain>/domain.yaml` into `infra/envs/uat/domains/<domain>/domain.yaml` (requires `uat/domains/release.yaml` to pin a `udp-domains-vX.Y.Z` tag before apply); plans and applies **`(uat, domains)` only**.
3. **Promote `uat` → `prod`:** Open a PR copying `<domain>/domain.yaml` into `infra/envs/prod/domains/<domain>/domain.yaml` (requires matching `prod/domains/release.yaml` tag); plans and applies **`(prod, domains)` only**.
4. **Progression invariant:** Every domain present in `prod` must exist in `uat`, and every domain present in `uat` must exist in `dev` (`prod ⊆ uat ⊆ dev`).

### 4.2 Unit-Scoped CI Change-Detection Routing

| Changed Path Pattern | Target `(env, unit)` Pairs | Behavior |
| :--- | :--- | :--- |
| `infra/platform/**` or `infra/envs/dev/platform/**` | `(dev, platform)` | Platform changes never trigger `domains` |
| `infra/envs/{uat,prod}/platform/**` | `(<env>, platform)` if released | Platform promotion/config only |
| `infra/domains/**` or `infra/envs/dev/domains/**` | `(dev, domains)` | Domain stack or `dev` manifest changes never trigger `platform` |
| `infra/envs/{uat,prod}/domains/**` | `(<env>, domains)` if released | Domain promotion (`domain.yaml` or `release.yaml`) only |
| `infra/envs/root.hcl` | Released `platform` then `domains` (`dev` → `uat` → `prod`) | Shared root updates apply in dependency order |

### 4.3 Domain Bucket Blueprint & Derivation Rules (CFF `//modules/gcs`)

- **Naming & Derivation:** Bucket slug converts underscores in `domain` to hyphens (`udp-<env>-<slug>-<suffix>`); optional manifest `cost_center` and `raw_retention_days` override stack defaults when set, and omitted `enable_streaming` defaults to `false`. When `var.domains` is `{}` (unpromoted env), zero buckets are provisioned.
- **Hardening & Labels:** `var.region`, `STANDARD`, UBLA, PAP `enforced`, versioning, 7-day soft delete, `force_destroy = false`, and Spec 01 mandatory labels (using effective `cost_center`) plus `layer = "bronze"` and `domain = <domain>`.

| Prefix | Contents | Lifecycle Rule |
| :--- | :--- | :--- |
| `raw/<source>/ingest_date=YYYY-MM-DD/<run_id>/` | Immutable raw payloads for replay | Nearline@30d only when effective retention `> 30`; delete at effective retention |
| `quarantine/<source>/ingest_date=YYYY-MM-DD/<run_id>/` | Rejected batch records | Same as `raw/` |
| `iceberg/` | Bronze Iceberg metadata & Parquet for `bronze.<domain>` | Never expired by GCS lifecycle |

### 4.4 Stack Inputs (`infra/domains/`)

| Input | Type | Default | Constraint |
| :--- | :--- | :--- | :--- |
| `environment` | `string` | *required* | `dev`, `uat`, or `prod` |
| `project_id` | `string` | *required* | Valid GCP project ID (Spec 04 output) |
| `region` | `string` | `"us-central1"` | Valid GCP region (`UDP_GCP_REGION`) |
| `domains` | `map(object)` | `{}` | Map key equals `domain`; every entry satisfies §4.1 (`{}` allowed before promotion) |
| `biglake_service_account` | `string` | *required* | Valid GCP service account email (Spec 04 output) |
| `bigquery_connection_sa` | `string` | *required* | Valid GCP service account email (Spec 04 output) |
| `default_raw_retention_days` | `number` | `30` | Integer `7..3650` (`dev` 30, `uat` 90, `prod` 365) |
| `soft_delete_retention_seconds` | `number` | `604800` | Integer `604800..7776000` |
| `platform_name` | `string` | `"unified-data-platform"` | Lowercase label value |
| `cost_center` | `string` | `"engineering-playground"` | Lowercase label value |

```yaml
# infra/envs/{uat,prod}/domains/release.yaml (must match ^(unreleased|udp-domains-v[0-9]+\.[0-9]+\.[0-9]+)$)
domains_version: "unreleased"
```

### 4.5 Stack Outputs (`infra/domains/`)

| Output | Value | Consumer |
| :--- | :--- | :--- |
| `domain_buckets` | Map `<domain>` → `{ name, uri, raw_uri, quarantine_uri, iceberg_uri, raw_retention_days, enable_streaming }` (`{}` when empty) | Ingest jobs, Mini-Specs `06`–`10`, and `sdk-lakehouse` |

### 4.6 Domain Bucket IAM

| Principal | Role on Every Domain Bucket | Purpose |
| :--- | :--- | :--- |
| BigLake catalog SA (`biglake_service_account`) | `roles/storage.objectUser` | Vended credentials for Iceberg clients |
| BigQuery connection SA (`bigquery_connection_sa`) | `roles/storage.objectViewer` | Read-only Bronze access for BigQuery |

---

## 5. Invariants & Failure Modes

### Key Invariants
- **Per-domain only:** `infra/domains` declares only domain buckets and their bucket-level IAM (Spec 01 §4.1).
- **Strict promotion progression (`prod ⊆ uat ⊆ dev`):** A domain cannot exist in `prod` without existing in `uat`, nor in `uat` without existing in `dev`; onboarding in `dev` never touches `uat` or `prod`.
- **Unit isolation & zero state migration:** `platform` retains GCS state prefix `envs/<env>` and `domains` uses `envs/<env>/domains`; platform diffs never trigger `domains` CI and domain diffs never trigger `platform` CI.
- **Manifest parity & neutrality:** Every manifest matches its directory name, passes JSON Schema, and has zero cloud-specific keys.
- **Prefix lifecycle isolation:** Expiry rules touch only `raw/` and `quarantine/` (never `iceberg/`), and Nearline@30d is omitted when effective retention `<= 30` days.

### Failure Modes

| Condition | Expected Behavior | Guarantee |
| :--- | :--- | :--- |
| Domain added to `uat` without `dev`, or `prod` without `uat` | Static progression check fails PR before plan | Enforces `dev` → `uat` → `prod` rollout order |
| Unknown/cloud-specific field, wrong `schema_version`, or directory != `domain` | Schema check and OpenTofu validation fail | Malformed manifests never reach plan |
| Unpromoted `uat`/`prod` env has zero `domain.yaml` files | Renders and validates cleanly with `domains = {}` (`domain_buckets = {}`) | No false validation failure before first domain promotion |
| Malformed `release.yaml`, floating ref, or missing Spec 04 outputs | Static gate or Terragrunt `dependency` fails before plan | Release pinning and platform-first ordering hold |
| Platform change vs. domain change in a PR | Unit-scoped change detection routes strictly to affected `(env, unit)` | Zero cross-unit blast radius |
| Accidental destroy of non-empty domain bucket | Blocked by `force_destroy = false`; 7-day soft delete recovers objects | Teardown requires deliberate override |

---

## 6. Acceptance & Verification (`TC-*`)

| Case | Scenario | Pass Condition |
| :--- | :--- | :--- |
| `TC-001` (`REQ-02`–`06`) | Static & security gates | `tofu fmt`, `terragrunt hcl fmt`, `tofu validate`, `tflint`, and `trivy config` (`HIGH,CRITICAL`) exit `0` for `infra/platform`, `infra/domains`, and `infra/envs`. |
| `TC-002` (`REQ-02`–`04`) | Unified layout, state & CI routing | `terragrunt render --json` preserves `envs/<env>` for `platform`, sets `envs/<env>/domains` for `domains`, wires local `*/domain.yaml`, local source in `dev`, tagged refs in `uat`/`prod`; change-detection tests prove platform diffs select only `platform` and domain diffs select only `domains`. |
| `TC-003` (`REQ-01`) | Schema & progression gates | `check-jsonschema` passes `dev/domains/football/domain.yaml` and rejects unknown/cloud keys, `schema_version: 2`, bad `domain`, or missing fields; progression check passes `prod ⊆ uat ⊆ dev` and rejects out-of-order promotion. |
| `TC-004` (`REQ-05`) | Lifecycle & overrides | Mocked test confirms rules target only `raw/` and `quarantine/`, 30d omits Nearline, 90d/365d and per-domain retention/cost-center overrides apply. |
| `TC-005` (`REQ-05`) | Hardening, slug & empty map | Mocked test confirms UBLA, PAP, versioning, 7-day soft delete, `force_destroy = false`, labels, underscore-to-hyphen slug (`player_ops` → `udp-<env>-player-ops-<suffix>`), and `domains = {}` produces zero buckets cleanly. |
| `TC-006` (`REQ-06`) | Bucket IAM & ownership boundary | Mocked test confirms `objectUser` (BigLake SA) and `objectViewer` (connection SA) on every bucket, and zero `google_project_service` or project IAM resources in `infra/domains`. |
| `TC-007` (`REQ-01`, `REQ-04`, `REQ-05`) | Negative validation | `expect_failures` triggers for key != `domain`, bad `owner_group`, `schema_version != 1`, bad `environment`, retention `< 7`, soft delete `< 604800`, and malformed SA email. |
| `TC-008` (`REQ-06`) | Outputs & lockfile | `domain_buckets` exposes every §4.5 field (and `{}` when empty), and lockfile covers `darwin_arm64` and `linux_amd64`. |
