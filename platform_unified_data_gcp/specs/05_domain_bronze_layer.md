# Spec 05: Domain Manifest & Bronze Storage Layer

| Field | Value |
| :--- | :--- |
| **Status** | `Draft (Pending Approval)` |
| **Owner** | Xavier Ruiz |
| **Component** | `platform_unified_data_gcp/lakehouse/{schemas, domains}` · `platform_unified_data_gcp/infra/domains/{stack, envs}` |
| **Stack** | OpenTofu `>= 1.12.2` · Terragrunt `>= 0.72` · `google ~> 8.10` · CFF `v60.0.0` · JSON Schema Draft 2020-12 |
| **Archetype / Tier** | Infrastructure-as-Code & GitOps · Mini-Spec (`6 REQs`, `8 TCs`) |
| **Depends On** | [Spec 01](./01_platform_module_setup.md), [Spec 03](./03_data_lakehouse_architecture.md), [Spec 04](./04_lakehouse_platform_extension.md) |
| **Related** | `sdk_lakehouse/specs/05_iceberg_gcp_biglake_plugin.md` (`gcp_biglake` SPI) |

---

## 1. Overview & Design

### TL;DR
This Mini-Spec delivers the per-domain half of Spec 03's Stage 1. It defines the cloud-agnostic **`domain.yaml` manifest contract** (validated by JSON Schema and OpenTofu, seeded with `football`) and creates the `infra/domains` stack from Spec 01 §4.3. That stack reads `lakehouse/domains/*/domain.yaml` and provisions **one hardened GCS bucket per domain** with `raw/`, `quarantine/`, and `iceberg/` prefixes, granting the Spec 04 catalog and connection service accounts bucket-level access with zero project-level resources and zero idle compute.

### Architecture

```mermaid
%%{init: {"theme": "base", "themeCSS": "svg { background-color: #09090B !important; border-radius: 8px; }", "themeVariables": {"darkMode": true, "background": "#09090B", "mainBkg": "#18181B", "textColor": "#F4F4F5", "primaryColor": "#18181B", "primaryTextColor": "#F4F4F5", "primaryBorderColor": "#7C3AED", "lineColor": "#A855F7", "secondaryColor": "#16141F", "tertiaryColor": "#0F0F14", "edgeLabelBackground": "#18181B", "clusterBkg": "#0F0F14", "clusterBorder": "#52525B", "titleColor": "#D8B4FE", "fontFamily": "Inter, ui-sans-serif, system-ui, -apple-system, sans-serif", "fontSize": "13px"}, "flowchart": {"curve": "basis", "nodeSpacing": 42, "rankSpacing": 56, "padding": 14}}}%%
flowchart TB
    Manifests["lakehouse/domains/*/domain.yaml\nJSON Schema v1 · Cloud-Agnostic\nSeed: football"]
    Platform(["Spec 04 platform outputs\nproject_id · catalog SA · connection SA"])

    subgraph DomainsStack["infra/domains · Per-Domain Only"]
        TG["envs/root.hcl\nLoads manifests -> var.domains\nKMS state · udp-domains-v*"]
        DomBuckets[("Domain Buckets · 1 per domain.yaml\nudp-<env>-<slug>-<suffix>\nraw/ · quarantine/ · iceberg/")]
    end

    SDK(["Stage 2: sdk-lakehouse\nbronze.<domain> -> <slug>/iceberg/"])

    Manifests -->|"manifest discovery"| TG
    Platform -->|"Terragrunt dependency"| TG
    TG ==>|"provisions per domain"| DomBuckets
    Platform -.->|"objectUser · objectViewer"| DomBuckets
    SDK ==>|"namespace location"| DomBuckets

    classDef service fill:#18181B,stroke:#7C3AED,stroke-width:1.5px,color:#F4F4F5
    classDef store fill:#09090B,stroke:#C084FC,stroke-width:1.5px,color:#EDE9FE
    classDef external fill:#27272A,stroke:#71717A,stroke-width:1.5px,color:#E4E4E7

    class TG service
    class DomBuckets store
    class Manifests,Platform,SDK external

    style DomainsStack fill:#16141F,stroke:#6D28D9,stroke-width:1.25px,stroke-dasharray:4 3,color:#C4B5FD
```

### Key Design Decisions
- **Cloud-agnostic manifest, dual-validated:** `domain.yaml` contains zero cloud-specific keys so future platforms (e.g., AWS) reuse it verbatim; JSON Schema catches errors fast in CI/IDEs while OpenTofu guards every plan.
- **Terragrunt parses manifests; stack stays pure:** `infra/domains/envs/root.hcl` discovers manifests from the repository and passes a typed `domains` map so `uat`/`prod` pull the stack by immutable tag and `tofu test` runs self-contained.
- **DNS/S3-safe bucket slugs:** Bucket names convert underscores to hyphens for DNS/S3 compatibility while BigQuery datasets and Iceberg namespaces keep `snake_case`.
- **Prefix-scoped lifecycle without `dev` Nearline penalties:** Expiry applies strictly to `raw/` and `quarantine/` (never `iceberg/`), and Nearline@30d is omitted whenever effective retention is `<= 30` days.

### Done Looks Like
- `check-jsonschema` validates `lakehouse/domains/football/domain.yaml` against `lakehouse/schemas/domain.schema.json`.
- `tofu fmt -check`, `terragrunt hcl fmt --check`, `terragrunt render`, `tofu validate`, `tflint`, `trivy config` (`HIGH,CRITICAL`), and offline mocked `tofu test` all exit `0`, verifying `TC-001`–`TC-008`.

---

## 2. Scope

### In Scope
- The `domain.yaml` v1 JSON Schema (`lakehouse/schemas/domain.schema.json`) and the `football` seed manifest.
- The `infra/domains` stack (`stack/` + `envs/` wrappers for `dev`/`uat`/`prod`, zero `.tf` files in `envs/`, pinned `module-versions.yaml`).
- One hardened GCS bucket per manifest with prefix lifecycle rules and bucket-level IAM for the Spec 04 catalog and connection SAs.
- Multi-platform lockfile (`darwin_arm64` + `linux_amd64`) and offline mocked tests.

### Out of Scope (Non-Goals)
- **Project-level or shared resources:** APIs, project IAM, catalog, and connection belong strictly to `infra/platform` (Spec 01 §4.1, Spec 04).
- **Shared landing bucket:** Raw and quarantined payloads live inside each domain's own bucket.
- **CI/CD workflows, Silver/Gold datasets, domain principals, Bronze DDL, and Pub/Sub streaming resources:** Owned by Mini-Specs `06`–`10` (this spec only validates and outputs `enable_streaming`).

---

## 3. Functional Requirements

Exact parameter names, defaults, and constraints live once in **Section 4**.

### Domain Manifest & Stack Wiring

| ID | What | Why | How |
| :--- | :--- | :--- | :--- |
| `REQ-01` | Cloud-agnostic `domain.yaml` & dual validation | Enables zero-HCL domain onboarding portable across clouds | Draft 2020-12 schema (`additionalProperties: false`, §4.1), `football` seed, and matching OpenTofu validations enforcing directory-to-`domain` parity |
| `REQ-02` | Domains Terragrunt root | Isolates domain state and blast radius from `infra/platform` | `infra/domains/envs/root.hcl` generates KMS-encrypted state under `envs/<env>/domains`, mirrors Spec 01 offline/ephemeral flags, and injects parsed manifests as `domains` |
| `REQ-03` | Immutable env promotion | Lets `dev` iterate while `uat`/`prod` deploy audited tags | `dev` tracks local stack; `uat`/`prod` pin `domains_version` from `release.yaml` (`udp-domains-vX.Y.Z`) |
| `REQ-04` | Platform dependency & pinned modules | Consumes Spec 04 outputs without duplication and prevents upstream drift | Read `project_id`, `biglake_service_account`, and `bigquery_connection_sa` via Terragrunt `dependency` (with offline mocks); pin CFF in `stack/module-versions.yaml` |

### Bronze Storage

| ID | What | Why | How |
| :--- | :--- | :--- | :--- |
| `REQ-05` | Per-domain hardened buckets | Isolates replay, quarantine, and Bronze data per domain without `dev` early-deletion fees | Provision one hardened CFF `//modules/gcs` bucket per manifest with §4.2 derivation and prefix lifecycle rules |
| `REQ-06` | Bucket IAM, outputs & tests | Unblocks `sdk-lakehouse` and Mini-Specs `06`–`10` with offline verification | Grant Spec 04 SA bucket IAM (§4.5), emit `domain_buckets` output (§4.4), commit multi-platform lockfile, and ship mocked tests |

---

## 4. Contract & Blueprint

### 4.1 Domain Manifest Contract (`domain.yaml` v1)

Every `lakehouse/domains/<domain>/domain.yaml` enforces `additionalProperties: false` at all levels with zero cloud-specific keys:

| Field | Type | Required / Default | Constraint |
| :--- | :--- | :--- | :--- |
| `schema_version` | `integer` | *required* | Must equal `1` |
| `domain` | `string` | *required* | `^[a-z][a-z0-9_]{1,30}[a-z0-9]$`; matches parent directory name |
| `business_function` | `string` | *required* | 3–120 chars |
| `owner_group` | `string` | *required* | Valid group email address |
| `description` | `string` | *required* | 10–500 chars |
| `cost_center` | `string` | optional · stack default | Lowercase label value (`^[a-z][a-z0-9-]{1,61}[a-z0-9]$`) |
| `storage.raw_retention_days` | `integer` | optional · stack default | `7..3650`; applies strictly to `raw/` and `quarantine/` |
| `ingestion.enable_streaming` | `boolean` | optional · `false` | Consumed by Mini-Spec `10` |

```yaml
# lakehouse/domains/football/domain.yaml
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

### 4.2 Domain Bucket Blueprint & Derivation Rules (CFF `//modules/gcs`)

- **Naming & Derivation:** Bucket slug converts underscores in `domain` to hyphens (`udp-<env>-<slug>-<suffix>`); optional manifest `cost_center` and `raw_retention_days` override stack defaults when set, and omitted `enable_streaming` defaults to `false`.
- **Hardening & Labels:** `var.region`, `STANDARD`, UBLA, PAP `enforced`, versioning, 7-day soft delete, `force_destroy = false`, and Spec 01 mandatory labels (using effective `cost_center`) plus `layer = "bronze"` and `domain = <domain>`.

| Prefix | Contents | Lifecycle Rule |
| :--- | :--- | :--- |
| `raw/<source>/ingest_date=YYYY-MM-DD/<run_id>/` | Immutable raw payloads for replay | Nearline@30d only when effective retention `> 30`; delete at effective retention |
| `quarantine/<source>/ingest_date=YYYY-MM-DD/<run_id>/` | Rejected batch records | Same as `raw/` |
| `iceberg/` | Bronze Iceberg metadata & Parquet for `bronze.<domain>` | Never expired by GCS lifecycle |

### 4.3 Stack Inputs

| Input | Type | Default | Constraint |
| :--- | :--- | :--- | :--- |
| `environment` | `string` | *required* | `dev`, `uat`, or `prod` |
| `project_id` | `string` | *required* | Valid GCP project ID (Spec 04 output) |
| `region` | `string` | `"us-central1"` | Valid GCP region (`UDP_GCP_REGION`) |
| `domains` | `map(object)` | *required* | Non-empty; map key equals `domain`; satisfies §4.1 |
| `biglake_service_account` | `string` | *required* | Valid GCP service account email (Spec 04 output) |
| `bigquery_connection_sa` | `string` | *required* | Valid GCP service account email (Spec 04 output) |
| `default_raw_retention_days` | `number` | `30` | Integer `7..3650` (`dev` 30, `uat` 90, `prod` 365) |
| `soft_delete_retention_seconds` | `number` | `604800` | Integer `604800..7776000` |
| `platform_name` | `string` | `"unified-data-platform"` | Lowercase label value |
| `cost_center` | `string` | `"engineering-playground"` | Lowercase label value |

```yaml
# infra/domains/envs/{uat,prod}/release.yaml (must match ^(unreleased|udp-domains-v[0-9]+\.[0-9]+\.[0-9]+)$)
domains_version: "unreleased"
```

### 4.4 Stack Outputs

| Output | Value | Consumer |
| :--- | :--- | :--- |
| `domain_buckets` | Map `<domain>` → `{ name, uri, raw_uri, quarantine_uri, iceberg_uri, raw_retention_days, enable_streaming }` | Ingest jobs, Mini-Specs `06`–`10`, and `sdk-lakehouse` |

### 4.5 Domain Bucket IAM

| Principal | Role on Every Domain Bucket | Purpose |
| :--- | :--- | :--- |
| BigLake catalog SA (`biglake_service_account`) | `roles/storage.objectUser` | Vended credentials for Iceberg clients |
| BigQuery connection SA (`bigquery_connection_sa`) | `roles/storage.objectViewer` | Read-only Bronze access for BigQuery |

---

## 5. Invariants & Failure Modes

### Key Invariants
- **Per-domain only:** `infra/domains` declares only domain buckets and their bucket-level IAM (Spec 01 §4.1).
- **Manifest parity & neutrality:** Every manifest matches its directory name, passes JSON Schema, and has zero cloud-specific keys.
- **Prefix lifecycle isolation:** Expiry rules touch only `raw/` and `quarantine/` (never `iceberg/`), and Nearline@30d is omitted when effective retention `<= 30` days.
- **Isolated & co-located:** State lives under `envs/<env>/domains`, buckets match the platform region, and adding/removing a manifest never touches `infra/platform`.

### Failure Modes

| Condition | Expected Behavior | Guarantee |
| :--- | :--- | :--- |
| Unknown/cloud-specific field, wrong `schema_version`, or directory != `domain` | Schema check and OpenTofu validation fail | Malformed manifests never reach plan |
| Zero manifests discovered or invalid stack input / SA email | OpenTofu validation error | Prevents empty applies and fails fast before GCP calls |
| Malformed `release.yaml`, floating ref, or missing Spec 04 outputs | Terragrunt fails before init/plan | Release pinning and ordering hold |
| Accidental destroy of non-empty domain bucket | Blocked by `force_destroy = false`; 7-day soft delete recovers objects | Teardown requires deliberate override |

---

## 6. Acceptance & Verification (`TC-*`)

| Case | Scenario | Pass Condition |
| :--- | :--- | :--- |
| `TC-001` (`REQ-02`–`06`) | Static & security gates | `tofu fmt`, `terragrunt hcl fmt`, `tofu validate`, `tflint`, and `trivy config` (`HIGH,CRITICAL`) exit `0` for `infra/domains`. |
| `TC-002` (`REQ-02`–`04`) | Root, discovery & state isolation | `terragrunt render --json` shows `envs/<env>/domains` KMS state, manifests wired into `domains`, platform `mock_outputs`, local source in `dev`, and tagged refs in `uat`/`prod`. |
| `TC-003` (`REQ-01`) | JSON Schema validation | `check-jsonschema` passes `football` and rejects fixtures with unknown/cloud keys, `schema_version: 2`, bad `domain`, or missing required fields. |
| `TC-004` (`REQ-05`) | Lifecycle & overrides | Mocked test confirms rules target only `raw/` and `quarantine/`, 30d omits Nearline, 90d/365d and per-domain retention/cost-center overrides apply. |
| `TC-005` (`REQ-05`) | Hardening & slug | Mocked test confirms UBLA, PAP, versioning, 7-day soft delete, `force_destroy = false`, labels, and underscore-to-hyphen slug (`player_ops` → `udp-<env>-player-ops-<suffix>`). |
| `TC-006` (`REQ-06`) | Bucket IAM & ownership boundary | Mocked test confirms `objectUser` (BigLake SA) and `objectViewer` (connection SA) on every bucket, and zero `google_project_service` or project IAM resources in `infra/domains`. |
| `TC-007` (`REQ-01`, `REQ-04`, `REQ-05`) | Negative validation | `expect_failures` triggers for empty `domains`, key != `domain`, bad `owner_group`, `schema_version != 1`, bad `environment`, retention `< 7`, soft delete `< 604800`, and malformed SA email. |
| `TC-008` (`REQ-06`) | Outputs & lockfile | `domain_buckets` exposes every §4.4 field, and lockfile covers `darwin_arm64` and `linux_amd64`. |
