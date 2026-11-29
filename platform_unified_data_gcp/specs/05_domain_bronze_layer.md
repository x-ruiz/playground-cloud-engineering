# Spec 05: Domain Manifest, Env Promotion & Bronze Storage Layer

| Field | Value |
| :--- | :--- |
| **Status** | `Implemented` |
| **Owner** | Xavier Ruiz |
| **Component** | `platform_unified_data_gcp/infra/stacks/domains` · `platform_unified_data_gcp/infra/envs/<env>/{platform, domains}` · `.github/workflows/udp-{gcp,domains}-*.yml` |
| **Stack** | OpenTofu `>= 1.12.2` · Terragrunt `>= 0.72` · `google ~> 8.10` · CFF `v60.0.0` · JSON Schema Draft 2020-12 · GitHub Actions |
| **Archetype / Tier** | Infrastructure-as-Code & GitOps · Mini-Spec (`6 REQs`, `9 TCs`) |
| **Depends On** | [Spec 01](./01_platform_module_setup.md), [Spec 02](./02_github_actions_cicd.md), [Spec 03](./03_data_lakehouse_architecture.md), [Spec 04](./04_lakehouse_platform_extension.md) |
| **Related** | `sdk_lakehouse/specs/05_iceberg_gcp_biglake_plugin.md` (`gcp_biglake` SPI) |

---

## 1. Overview & Design

### TL;DR
This Mini-Spec delivers the per-domain half of Spec 03's Stage 1 with environment-scoped domain onboarding and Spec 02-parity CI/CD. It defines the cloud-agnostic **`domain.yaml` manifest schema** (`infra/stacks/domains/domain.schema.json`), reorganizes `infra/envs/<env>/` into sibling **`platform/`** and **`domains/`** Terragrunt units sharing `infra/envs/root.hcl`, and places manifests per environment under `infra/envs/<env>/domains/<domain>/domain.yaml` (starting empty in all envs, with fixtures in unit tests only) promoted strictly **`dev` → `uat` → `prod`** via PRs. Unit-scoped CI plans and applies `domains` using the same WIF flow as `platform` without cross-unit bleed, and a dedicated `.github/workflows/udp-domains-promote.yml` cuts and promotes `udp-domains-vX.Y.Z` stack tags.

### Architecture

```mermaid
%%{init: {"theme": "base", "themeCSS": "svg { background-color: #09090B !important; border-radius: 8px; }", "themeVariables": {"darkMode": true, "background": "#09090B", "mainBkg": "#18181B", "textColor": "#F4F4F5", "primaryColor": "#18181B", "primaryTextColor": "#F4F4F5", "primaryBorderColor": "#7C3AED", "lineColor": "#A855F7", "secondaryColor": "#16141F", "tertiaryColor": "#0F0F14", "edgeLabelBackground": "#18181B", "clusterBkg": "#0F0F14", "clusterBorder": "#52525B", "titleColor": "#D8B4FE", "fontFamily": "Inter, ui-sans-serif, system-ui, -apple-system, sans-serif", "fontSize": "13px"}, "flowchart": {"curve": "basis", "nodeSpacing": 42, "rankSpacing": 56, "padding": 14}}}%%
flowchart TB
    subgraph Promo["1. Per-Env Domain Manifest Promotion (prod ⊆ uat ⊆ dev)"]
        Schema{"infra/stacks/domains/domain.schema.json\nDraft 2020-12 · Cloud-Agnostic\nadditionalProperties: false"}
        DevMan["infra/envs/dev/domains/*/domain.yaml\nOnboard first via PR\nStarts empty · fixtures in tests/"]
        UatMan["infra/envs/uat/domains/*/domain.yaml\nPromoted manually via PR from dev"]
        ProdMan["infra/envs/prod/domains/*/domain.yaml\nPromoted manually via PR from uat"]
        DevMan ==>|"Promote PR"| UatMan
        UatMan ==>|"Promote PR"| ProdMan
        Schema -.->|"validates"| DevMan
        Schema -.->|"validates"| UatMan
        Schema -.->|"validates"| ProdMan
    end

    subgraph Envs["2. Unified infra/envs/<env>/ Units & Spec 02-Parity CI/CD"]
        CIRouter{"Unit-Scoped CI · pr-check & apply\nPlatform diffs -> platform only\nDomain diffs -> domains only"}
        DomPromo["udp-domains-promote.yml\nCuts udp-domains-vX.Y.Z tag\n1-line domains/release.yaml PR"]
        PlatUnit["<env>/platform/terragrunt.hcl\nState: envs/<env> · udp-gcp-v*\nOutputs: project · catalog & conn SAs"]
        DomUnit["<env>/domains/terragrunt.hcl\nState: envs/<env>/domains · udp-domains-v*\nReads local */domain.yaml -> var.domains"]
    end

    subgraph Storage["3. infra/stacks/domains/ Stack (Per-Domain Only)"]
        DomBuckets[("Domain Buckets · 1 per env manifest\nudp-<env>-<slug>-<suffix>\nraw/ · quarantine/ · iceberg/")]
    end

    SDK(["Stage 2: sdk-lakehouse\nbronze.<domain> -> <slug>/iceberg/"])

    DevMan -->|"dev manifests"| DomUnit
    UatMan -->|"uat manifests"| DomUnit
    ProdMan -->|"prod manifests"| DomUnit
    DomPromo -.->|"1-line release.yaml PR"| CIRouter
    CIRouter -.->|"sa-tofu-plan / apply"| PlatUnit
    CIRouter -.->|"sa-tofu-plan / apply"| DomUnit
    PlatUnit -.->|"Terragrunt dependency"| DomUnit
    DomUnit ==>|"provisions + bucket IAM"| DomBuckets
    SDK ==>|"namespace location"| DomBuckets

    classDef core fill:#2E1065,stroke:#A855F7,stroke-width:2px,color:#F5F3FF
    classDef service fill:#18181B,stroke:#7C3AED,stroke-width:1.5px,color:#F4F4F5
    classDef store fill:#09090B,stroke:#C084FC,stroke-width:1.5px,color:#EDE9FE
    classDef external fill:#27272A,stroke:#71717A,stroke-width:1.5px,color:#E4E4E7
    classDef guard fill:#3B0764,stroke:#E879F9,stroke-width:2px,stroke-dasharray:5 3,color:#FAF5FF

    class DevMan,DomUnit core
    class UatMan,ProdMan,DomPromo service
    class DomBuckets store
    class PlatUnit,SDK external
    class Schema,CIRouter guard

    style Promo fill:#0F0F14,stroke:#52525B,stroke-width:1.5px,color:#D8B4FE
    style Envs fill:#16141F,stroke:#6D28D9,stroke-width:1.25px,stroke-dasharray:4 3,color:#C4B5FD
    style Storage fill:#0F0F14,stroke:#52525B,stroke-width:1.5px,color:#D8B4FE
```

### Key Design Decisions
- **Per-env manifests with strict promotion (`dev` → `uat` → `prod`):** Onboarding a new domain creates `infra/envs/dev/domains/<domain>/domain.yaml` affecting `dev` only. Promoting a domain copies its manifest into `uat` and then `prod` via PR (`prod ⊆ uat ⊆ dev`), keeping new domains isolated to `dev` until explicitly promoted.
- **No seed manifest in live deployment paths:** All three env directories (`infra/envs/{dev,uat,prod}/domains/`) start with zero deployed manifests (`domains = {}`) so deploying Spec 05 provisions zero domain buckets until a real domain is onboarded; sample manifests (e.g., `football`) live exclusively under `infra/stacks/domains/tests/fixtures/`.
- **Sibling Terragrunt units under unified `infra/envs/<env>/`:** Separating `<env>/platform/` (state `envs/<env>`, zero migration for live `dev`) and `<env>/domains/` (state `envs/<env>/domains`) under one shared `infra/envs/root.hcl` isolates blast radius while unit-scoped CI plans and applies only the changed `(env, unit)` pair.
- **Full CI/CD & TF tag promotion parity with `platform`:** `udp-gcp-pr-check.yml` and `udp-gcp-apply.yml` deploy `domains` with the exact same WIF read-only plan / serialized `main`-only apply mechanics as `platform`, and a dedicated `udp-domains-promote.yml` cuts/promotes `udp-domains-vX.Y.Z` stack tags via 1-line `release.yaml` PRs (while `domain.yaml` manifest promotion remains manual PRs).
- **Schema co-located with stack & prefix-scoped lifecycle:** `infra/stacks/domains/domain.schema.json` keeps the schema self-contained inside the domains stack with zero cloud-specific keys; expiry applies strictly to `raw/` and `quarantine/` (never `iceberg/`), and Nearline@30d is omitted whenever effective retention is `<= 30` days.

### Done Looks Like
- `check-jsonschema` validates every `infra/envs/*/domains/*/domain.yaml` and unit-test fixture (`infra/stacks/domains/tests/fixtures/`) against `infra/stacks/domains/domain.schema.json`, and the progression check verifies `prod ⊆ uat ⊆ dev`.
- Unit-scoped CI (`detect_affected_envs.sh`, `udp-gcp-pr-check.yml`, `udp-gcp-apply.yml`) deploys `platform` and `domains` independently with zero cross-unit bleed while preserving live `envs/<env>` platform state, and `udp-domains-promote.yml` promotes `udp-domains-vX.Y.Z` tags `dev-to-uat` and `uat-to-prod`.
- `tofu fmt -check`, `terragrunt hcl fmt --check`, `terragrunt render`, `tofu validate`, `tflint`, `trivy config` (`HIGH,CRITICAL`), and offline mocked `tofu test` all exit `0`, verifying `TC-001`–`TC-009`.

---

## 2. Scope

### In Scope
- The `domain.yaml` v1 JSON Schema (`infra/stacks/domains/domain.schema.json`), unit-test fixture manifests (`infra/stacks/domains/tests/fixtures/` — **no seed manifest in `infra/envs/dev/domains/`**), and a static `dev` → `uat` → `prod` progression validator (`prod ⊆ uat ⊆ dev`).
- Unified `infra/envs/<env>/{platform, domains}/` Terragrunt wrappers sharing `infra/envs/root.hcl` (zero `.tf` files in `infra/envs/`, preserved `envs/<env>` state prefix for `platform`, isolated `envs/<env>/domains` state prefix for `domains`).
- Unit-scoped CI/CD parity (`scripts/detect_affected_envs.sh`, `.github/workflows/udp-gcp-pr-check.yml`, `.github/workflows/udp-gcp-apply.yml`, `.github/workflows/udp-gcp-promote.yml`) deploying `domains` in the same WIF plan/apply flow as `platform` with strict unit isolation, plus a dedicated **domains TF tag promotion workflow** (`.github/workflows/udp-domains-promote.yml`) cutting and promoting `udp-domains-vX.Y.Z` tags.
- Pure `infra/stacks/domains/` OpenTofu module (`module-versions.yaml`, multi-platform lockfile `darwin_arm64` + `linux_amd64`, offline mocked tests) provisioning one hardened GCS bucket per env manifest (cleanly handling empty `{}` across `dev`/`uat`/`prod` before any domain is onboarded) with prefix lifecycle rules and Spec 04 SA bucket IAM.

### Out of Scope (Non-Goals)
- **Project-level or shared resources:** APIs, project IAM, catalog, and connection belong strictly to `infra/stacks/platform` (Spec 01 §4.1, Spec 04).
- **Shared landing bucket:** Raw and quarantined payloads live inside each domain's own bucket.
- **Seed domain in `dev` deployment path:** No live `domain.yaml` is committed under `infra/envs/dev/domains/` by this spec (fixtures live strictly in unit tests).
- **`domain.yaml` manifest promotion automation, `CODEOWNERS` enforcement, Silver/Gold datasets, domain principals, Bronze DDL, and Pub/Sub streaming resources:** Owned by Mini-Specs `06`–`10` (this spec validates and outputs `enable_streaming`, enforces `prod ⊆ uat ⊆ dev` on PRs, and automates **TF tag** promotion via `udp-domains-promote.yml`; automating `domain.yaml` file promotion is owned by [Mini-Spec `06`](./06_domain_manifest_promotion.md)).

---

## 3. Functional Requirements

Exact parameter names, defaults, and constraints live once in **Section 4**.

### Domain Manifest, Promotion & CI/CD Parity

| ID | What | Why | How |
| :--- | :--- | :--- | :--- |
| `REQ-01` | Cloud-agnostic `domain.yaml`, dual validation & progression | Enables zero-HCL domain onboarding portable across clouds with safe env promotion | Draft 2020-12 schema at `infra/stacks/domains/domain.schema.json` (`additionalProperties: false`, §4.1), unit-test fixtures under `infra/stacks/domains/tests/fixtures/` (zero seed manifests in `infra/envs/`), OpenTofu validations enforcing directory-to-`domain` parity, and static `prod ⊆ uat ⊆ dev` progression check |
| `REQ-02` | Unified `infra/envs/<env>/{platform, domains}/` layout | Co-locates env config under `infra/envs/<env>/` while preserving isolated states and zero live `dev` migration | Shared `infra/envs/root.hcl` emits KMS-encrypted state at `envs/<env>` for `platform` and `envs/<env>/domains` for `domains`; each `<env>/domains/terragrunt.hcl` reads only its own `*/domain.yaml` manifests into `var.domains` |
| `REQ-03` | Unit-scoped CI/CD parity & domains TF tag promotion | Deploys `domains` identically to `platform` without cross-unit blast radius and promotes immutable `udp-domains-vX.Y.Z` stack tags | `dev` tracks local `../../../{platform,domains}//.`; `uat`/`prod` pin `release.yaml` (`udp-gcp-v*` / `udp-domains-v*`); unit-scoped `pr-check`/`apply` route platform diffs to `platform` only and domain diffs to `domains` only (§4.2); `.github/workflows/udp-domains-promote.yml` cuts/promotes `udp-domains-vX.Y.Z` tags (`dev-to-uat`, `uat-to-prod`) |
| `REQ-04` | Platform dependency & pinned modules | Consumes Spec 04 outputs without duplication and prevents upstream drift | `<env>/domains/terragrunt.hcl` declares `dependency "platform"` (`config_path = "../platform"`, with offline mocks) for `project_id`, `biglake_service_account`, and `bigquery_connection_sa`; pin CFF in `infra/stacks/domains/module-versions.yaml` |

### Bronze Storage

| ID | What | Why | How |
| :--- | :--- | :--- | :--- |
| `REQ-05` | Per-domain hardened buckets | Isolates replay, quarantine, and Bronze data per domain without `dev` early-deletion fees | Provision one hardened CFF `//modules/gcs` bucket per manifest (`for_each = var.domains`, cleanly supporting `{}` in empty/unpromoted envs) with §4.3 derivation and prefix lifecycle rules |
| `REQ-06` | Bucket IAM, outputs & tests | Unblocks `sdk-lakehouse` and Mini-Specs `06`–`10` with offline verification | Grant Spec 04 SA bucket IAM (§4.6), emit `domain_buckets` output (§4.5), commit multi-platform lockfile, and ship mocked tests |

---

## 4. Contract & Blueprint

### 4.1 Repository Layout, Manifest Contract (`domain.yaml` v1) & Promotion Flow

```text
platform_unified_data_gcp/
└── infra/
    ├── stacks/
    │   ├── platform/                      # Shared platform OpenTofu stack (Spec 01 + Spec 04)
    │   └── domains/                       # Per-domain OpenTofu stack (module-versions.yaml, lockfile)
    │       ├── domain.schema.json         # Draft 2020-12 JSON Schema
    │       └── tests/                     # Mocked unit tests + fixtures/ (e.g., football/domain.yaml)
    └── envs/                              # Unified Terragrunt wrappers (zero .tf files)
        ├── root.hcl                       # Shared KMS state, providers, common inputs
        ├── dev/
        │   ├── platform/terragrunt.hcl    # State: envs/dev · local ../../../stacks/platform//.
        │   └── domains/terragrunt.hcl     # State: envs/dev/domains · local ../../../stacks/domains//. (empty until onboarded)
        ├── uat/
        │   ├── platform/{terragrunt.hcl, release.yaml}   # udp-gcp-vX.Y.Z
        │   └── domains/{terragrunt.hcl, release.yaml}    # udp-domains-vX.Y.Z (+ promoted <domain>/domain.yaml)
        └── prod/
            ├── platform/{terragrunt.hcl, release.yaml}   # udp-gcp-vX.Y.Z
            └── domains/{terragrunt.hcl, release.yaml}    # udp-domains-vX.Y.Z (+ promoted <domain>/domain.yaml)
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
# Example fixture: infra/stacks/domains/tests/fixtures/football/domain.yaml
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

**Domain Manifest Promotion Contract (`dev` → `uat` → `prod`, manual PRs):**
1. **Onboard in `dev`:** Add `infra/envs/dev/domains/<domain>/domain.yaml` via PR; merges plan and apply **`(dev, domains)` only**.
2. **Promote `dev` → `uat`:** Open a PR copying `<domain>/domain.yaml` into `infra/envs/uat/domains/<domain>/domain.yaml` (requires `uat/domains/release.yaml` to pin a `udp-domains-vX.Y.Z` tag before apply); plans and applies **`(uat, domains)` only**.
3. **Promote `uat` → `prod`:** Open a PR copying `<domain>/domain.yaml` into `infra/envs/prod/domains/<domain>/domain.yaml` (requires matching `prod/domains/release.yaml` tag); plans and applies **`(prod, domains)` only**.
4. **Progression invariant:** Every domain present in `prod` must exist in `uat`, and every domain present in `uat` must exist in `dev` (`prod ⊆ uat ⊆ dev`).

### 4.2 Unit-Scoped CI Routing & Domains Tag Promotion Workflow

| Changed Path Pattern | Target `(env, unit)` Pairs | Behavior |
| :--- | :--- | :--- |
| `infra/stacks/platform/**` or `infra/envs/dev/platform/**` | `(dev, platform)` | Platform changes never trigger `domains` |
| `infra/envs/{uat,prod}/platform/**` | `(<env>, platform)` if released | Platform promotion/config only |
| `infra/stacks/domains/**` or `infra/envs/dev/domains/**` | `(dev, domains)` | Domain stack or `dev` manifest changes never trigger `platform` |
| `infra/envs/{uat,prod}/domains/**` | `(<env>, domains)` if released | Domain promotion (`domain.yaml` or `release.yaml`) only |
| `infra/envs/root.hcl` | Released `platform` then `domains` (`dev` → `uat` → `prod`) | Shared root updates apply in dependency order |
| `.github/workflows/udp-gcp-{pr-check,apply}.yml` | `(dev, platform)`, `(dev, domains)` | Exercises CI/CD changes safely against `dev` only |
| `scripts/**`, `specs/**`, `README.md`, `udp-{gcp,domains}-promote.yml`, `udp-domain-manifest-promote.yml` ([Spec 06](./06_domain_manifest_promotion.md)) | *none* | Static checks run on PR; zero GCP plans or applies |

| Workflow | Contract (Spec 02 Parity) |
| :--- | :--- |
| `udp-gcp-pr-check.yml` | Runs static gates (format, DRY layout, schema, `prod ⊆ uat ⊆ dev` progression, release pins, render/validate, `tflint`, `trivy`, mocked tests for both `platform` and `domains`), then plans only affected released `(env, unit)` pairs via WIF `sa-tofu-plan` (`-lock=false`, Day-0 ephemeral fallback) with one upserted PR comment per `(env, unit)`. |
| `udp-gcp-apply.yml` | On `push` to `main` (or manual `target_env` + `target_unit` dispatch), applies affected released `(env, unit)` pairs via `main`-only WIF `sa-tofu-apply` with per-`(env, unit)` concurrency (`cancel-in-progress: false`), GCS `.tflock`, and `platform`-before-`domains` ordering when both change in an env. |
| `udp-gcp-promote.yml` | Updated to target `infra/envs/{uat,prod}/platform/release.yaml` (`udp-gcp-vX.Y.Z`). |
| `udp-domains-promote.yml` | Mirrors `udp-gcp-promote.yml` (`workflow_dispatch` on `main` only; `promotion`: `dev-to-uat` / `uat-to-prod`; `bump`: `patch` / `minor` / `major`; zero GCP permissions; `contents: write`, `pull-requests: write`; optional CI GitHub App token, Spec 02 §4.4): cuts/reuses `udp-domains-vX.Y.Z` (starting at `v0.1.0`) for `infra/stacks/domains/**` into `promote/domains-uat-<tag>` (`infra/envs/uat/domains/release.yaml`) and copies exact `uat` tag into `promote/domains-prod-<tag>` (`infra/envs/prod/domains/release.yaml`). |

### 4.3 Domain Bucket Blueprint & Derivation Rules (CFF `//modules/gcs`)

- **Naming & Derivation:** Bucket slug converts underscores in `domain` to hyphens (`udp-<env>-<slug>-<suffix>`); optional manifest `cost_center` and `raw_retention_days` override stack defaults when set, and omitted `enable_streaming` defaults to `false`. When `var.domains` is `{}` (no domains onboarded/promoted in that env), zero buckets are provisioned.
- **Hardening & Labels:** `var.region`, `STANDARD`, UBLA, PAP `enforced`, versioning, 7-day soft delete, `force_destroy = false`, and Spec 01 mandatory labels (using effective `cost_center`) plus `layer = "bronze"` and `domain = <domain>`.

| Prefix | Contents | Lifecycle Rule |
| :--- | :--- | :--- |
| `raw/<source>/ingest_date=YYYY-MM-DD/<run_id>/` | Immutable raw payloads for replay | Nearline@30d only when effective retention `> 30`; delete at effective retention |
| `quarantine/<source>/ingest_date=YYYY-MM-DD/<run_id>/` | Rejected batch records | Same as `raw/` |
| `iceberg/` | Bronze Iceberg metadata & Parquet for `bronze.<domain>` | Never expired by GCS lifecycle |

### 4.4 Stack Inputs (`infra/stacks/domains/`)

| Input | Type | Default | Constraint |
| :--- | :--- | :--- | :--- |
| `environment` | `string` | *required* | `dev`, `uat`, or `prod` |
| `project_id` | `string` | *required* | Valid GCP project ID (Spec 04 output) |
| `region` | `string` | `"us-central1"` | Valid GCP region (`UDP_GCP_REGION`) |
| `domains` | `map(object)` | `{}` | Map key equals `domain`; every entry satisfies §4.1 (`{}` allowed when empty/unpromoted) |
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

### 4.5 Stack Outputs (`infra/stacks/domains/`)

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
- **Per-domain only:** `infra/stacks/domains` declares only domain buckets and their bucket-level IAM (Spec 01 §4.1).
- **Strict promotion progression (`prod ⊆ uat ⊆ dev`):** A domain cannot exist in `prod` without existing in `uat`, nor in `uat` without existing in `dev`; onboarding in `dev` never touches `uat` or `prod`.
- **Unit isolation & zero state migration:** `platform` retains GCS state prefix `envs/<env>` and `domains` uses `envs/<env>/domains`; platform diffs never trigger `domains` CI and domain diffs never trigger `platform` CI.
- **Immutable domains tag parity (`uat -> prod`):** `udp-domains-promote.yml` never cuts a new tag on `uat-to-prod`; it promotes only the exact `udp-domains-vX.Y.Z` tag verified in `uat/domains/release.yaml`, holding zero GCP permissions.
- **Manifest parity & neutrality:** Every manifest matches its directory name, passes JSON Schema, and has zero cloud-specific keys; live env directories start empty with zero seed domains.
- **Prefix lifecycle isolation:** Expiry rules touch only `raw/` and `quarantine/` (never `iceberg/`), and Nearline@30d is omitted when effective retention `<= 30` days.

### Failure Modes

| Condition | Expected Behavior | Guarantee |
| :--- | :--- | :--- |
| Domain added to `uat` without `dev`, or `prod` without `uat` | Static progression check fails PR before plan | Enforces `dev` → `uat` → `prod` rollout order |
| Unknown/cloud-specific field, wrong `schema_version`, or directory != `domain` | Schema check and OpenTofu validation fail | Malformed manifests never reach plan |
| Empty `dev`/`uat`/`prod` env has zero `domain.yaml` files | Renders and validates cleanly with `domains = {}` (`domain_buckets = {}`) | Zero buckets provisioned until a domain is explicitly onboarded |
| `udp-domains-promote.yml` triggered off `main`, or `uat-to-prod` while `uat` is `"unreleased"` / equal to `prod` | Fails closed with zero tag or PR created | Mirrors Spec 02 promotion safety |
| Malformed `release.yaml`, floating ref, or missing Spec 04 outputs | Static gate or Terragrunt `dependency` fails before plan | Release pinning and platform-first ordering hold |
| Platform change vs. domain change in a PR | Unit-scoped change detection routes strictly to affected `(env, unit)` | Zero cross-unit blast radius |
| Accidental destroy of non-empty domain bucket | Blocked by `force_destroy = false`; 7-day soft delete recovers objects | Teardown requires deliberate override |

---

## 6. Acceptance & Verification (`TC-*`)

| Case | Scenario | Pass Condition |
| :--- | :--- | :--- |
| `TC-001` (`REQ-02`–`06`) | Static & security gates | `tofu fmt`, `terragrunt hcl fmt`, `tofu validate`, `tflint`, and `trivy config` (`HIGH,CRITICAL`) exit `0` for `infra/stacks/platform`, `infra/stacks/domains`, and `infra/envs`. |
| `TC-002` (`REQ-02`–`04`) | Unified layout, state & CI routing | `terragrunt render --json` preserves `envs/<env>` for `platform`, sets `envs/<env>/domains` for `domains`, wires local `*/domain.yaml`, local source in `dev`, tagged refs in `uat`/`prod`; change-detection unit tests prove platform diffs select only `platform` and domain diffs select only `domains`. |
| `TC-003` (`REQ-01`) | Schema, fixtures & progression gates | `check-jsonschema` passes test fixtures (`infra/stacks/domains/tests/fixtures/`) and rejects unknown/cloud keys, `schema_version: 2`, bad `domain`, or missing fields; progression check passes `prod ⊆ uat ⊆ dev` and rejects out-of-order promotion; zero seed manifests exist under `infra/envs/`. |
| `TC-004` (`REQ-05`) | Lifecycle & overrides | Mocked test confirms rules target only `raw/` and `quarantine/`, 30d omits Nearline, 90d/365d and per-domain retention/cost-center overrides apply. |
| `TC-005` (`REQ-05`) | Hardening, slug & empty map | Mocked test confirms UBLA, PAP, versioning, 7-day soft delete, `force_destroy = false`, labels, underscore-to-hyphen slug (`player_ops` → `udp-<env>-player-ops-<suffix>`), and `domains = {}` produces zero buckets cleanly. |
| `TC-006` (`REQ-06`) | Bucket IAM & ownership boundary | Mocked test confirms `objectUser` (BigLake SA) and `objectViewer` (connection SA) on every bucket, and zero `google_project_service` or project IAM resources in `infra/stacks/domains`. |
| `TC-007` (`REQ-01`, `REQ-04`, `REQ-05`) | Negative validation | `expect_failures` triggers for key != `domain`, bad `owner_group`, `schema_version != 1`, bad `environment`, retention `< 7`, soft delete `< 604800`, and malformed SA email. |
| `TC-008` (`REQ-06`) | Outputs & lockfile | `domain_buckets` exposes every §4.5 field (and `{}` when empty), and lockfile covers `darwin_arm64` and `linux_amd64`. |
| `TC-009` (`REQ-03`) | Domains CI deploy & TF tag promotion | `udp-gcp-pr-check.yml` and `udp-gcp-apply.yml` plan/apply `(dev, domains)` independently via WIF; `udp-domains-promote.yml` cuts `udp-domains-v0.1.0` into `uat/domains/release.yaml` (`dev-to-uat`), promotes parity tag into `prod/domains/release.yaml` (`uat-to-prod`), and fails closed off `main` or when `uat` is `"unreleased"`. |
