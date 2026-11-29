# Spec 03: GCP Data Lakehouse Reference Architecture

| Field | Value |
| :--- | :--- |
| **Status** | `Approved` |
| **Owner** | Xavier Ruiz |
| **Component** | Lakehouse data architecture (stack placement and repo layout: [Spec 01](./01_platform_module_setup.md)) |
| **Stack** | OpenTofu · BigLake Iceberg REST Catalog · `sdk-lakehouse` · BigQuery · Cloud Run · Pub/Sub |
| **Archetype / Tier** | Data Pipeline + IaC & GitOps · Architecture Parent Spec (`12 REQs`, `13 TCs`; Mini-Specs `04`–`12`) |
| **Depends On** | [`x-ruiz/platform_gcp_org_bootstrap`](https://github.com/x-ruiz/platform_gcp_org_bootstrap), [Spec 01](./01_platform_module_setup.md), [Spec 02](./02_github_actions_cicd.md) |
| **Related** | `playground-data-engineering/maven_projects/sdk_lakehouse/specs/05_iceberg_gcp_biglake_plugin.md` (`gcp_biglake` SPI) |

---

## 1. Overview & Design

### TL;DR
Org bootstrap and Specs 01–02 deliver per-environment GCP projects, networking, budgets, and GitOps promotion, but no data layer. This architecture spec defines a **Data Mesh on a view-first ELT lakehouse**: each business-function domain owns one dedicated GCS bucket (`raw/`, `quarantine/`, `iceberg/`) and publishes curated `gold_<domain>` products, while a 3-stage self-serve platform (OpenTofu → `sdk-lakehouse` BigLake REST DDL → BigQuery Silver/Gold views) enforces global CI policies and keeps idle compute at `$0/mo`.

### Architecture

```mermaid
%%{init: {"theme": "base", "themeCSS": "svg { background-color: #09090B !important; border-radius: 8px; }", "themeVariables": {"darkMode": true, "background": "#09090B", "mainBkg": "#18181B", "textColor": "#F4F4F5", "primaryColor": "#18181B", "primaryTextColor": "#F4F4F5", "primaryBorderColor": "#7C3AED", "lineColor": "#A855F7", "secondaryColor": "#16141F", "tertiaryColor": "#0F0F14", "edgeLabelBackground": "#18181B", "clusterBkg": "#0F0F14", "clusterBorder": "#52525B", "titleColor": "#D8B4FE", "fontFamily": "Inter, ui-sans-serif, system-ui, -apple-system, sans-serif", "fontSize": "13px"}, "flowchart": {"curve": "basis", "nodeSpacing": 42, "rankSpacing": 56, "padding": 14}}}%%
flowchart LR
    subgraph Gov["Federated Governance & 3-Stage Platform"]
        POL{"PR CI Policy Gates\nNaming · Schema Compat\nLayer Isolation · CODEOWNERS"}
        PLAT["Stage 1 · OpenTofu (Catalog · Buckets · IAM)\nStage 2 · sdk-lakehouse (Bronze REST DDL)\nStage 3 · Spec 11 (Silver / Gold Views)"]
    end

    subgraph Ingest["Domain Ingestion"]
        CRJ["Cloud Run Job (Batch Default)\nsa-ingest-<domain> · $0 Idle"]
        PS(["Pub/Sub + DLQ\nOpt-In enable_streaming"])
    end

    subgraph DomainBucket["Domain Bucket: udp-<env>-<domain>-<suffix>"]
        RAW[("raw/ & quarantine/\nImmutable Replay · Prefix Expiry")]
        BRZ[("iceberg/ · bronze.<domain>.<entity>\nBigLake Iceberg REST Catalog")]
    end

    subgraph Serve["View-First BigQuery Serving"]
        SIL["silver_<domain>.<entity>\nDomain-Internal Dedup View"]
        CUR["gold_<domain>.<kind>__<entity>__*\nPublished Data Product\nCross-Domain & Analyst Interface"]
    end

    CRJ <-->|"write / replay"| RAW
    CRJ ==>|"append + metadata"| BRZ
    PS -.->|"opt-in stream"| BRZ
    BRZ ==>|"pruned read"| SIL
    SIL ==>|"domain-internal"| CUR
    PLAT -.->|"provisions"| DomainBucket
    POL -.->|"gates PRs"| Serve

    classDef core fill:#2E1065,stroke:#A855F7,stroke-width:2px,color:#F5F3FF
    classDef service fill:#18181B,stroke:#7C3AED,stroke-width:1.5px,color:#F4F4F5
    classDef store fill:#09090B,stroke:#C084FC,stroke-width:1.5px,color:#EDE9FE
    classDef async fill:#1E1B2E,stroke:#6B7280,stroke-width:1.25px,stroke-dasharray:4 3,color:#D4D4D8
    classDef guard fill:#3B0764,stroke:#E879F9,stroke-width:2px,stroke-dasharray:5 3,color:#FAF5FF

    class CUR,PLAT core
    class CRJ,SIL service
    class RAW,BRZ store
    class PS async
    class POL guard

    style Gov fill:#0F0F14,stroke:#52525B,stroke-width:1.5px,color:#D8B4FE
    style Ingest fill:#16141F,stroke:#6D28D9,stroke-width:1.25px,stroke-dasharray:4 3,color:#C4B5FD
    style DomainBucket fill:#0F0F14,stroke:#52525B,stroke-width:1.5px,color:#D8B4FE
    style Serve fill:#16141F,stroke:#6D28D9,stroke-width:1.25px,stroke-dasharray:4 3,color:#C4B5FD
```

### Key Design Decisions (Architecture Decision Register)

| ID | Decision | Rationale & Scope | Verify In |
| :--- | :--- | :--- | :--- |
| `ADR-01` | Data Mesh by business domain: 1 dedicated GCS bucket per domain (`raw/`, `quarantine/`, `iceberg/`) + strictly project-level IAM | Clean domain isolation and billing attribution without org/folder IAM sprawl or a shared landing bucket | `05`, `06`, `07` |
| `ADR-02` | View-first Silver & Gold in BigQuery on Day 1; `REQ-09` materialization escape hatch | `$0` idle compute and fast iteration; multi-engine physical Iceberg Silver/Gold deferred | `11` |
| `ADR-03` | 3-stage pipeline: OpenTofu (catalog/infra) → `sdk-lakehouse` (BigLake REST DDL) → View deploy (Mini-Spec `11`) | Zero circular dependency; `sdk-lakehouse` never owns catalog lifecycle; logical catalog `bronze` stays env-agnostic | `04`, `08`, `11` |
| `ADR-04` | Open BigLake Iceberg REST Catalog (`CATALOG_TYPE_BIGLAKE`, multi-bucket, vended credentials) for Bronze; opt-in `enable_streaming` | Keeps Bronze portable to future clouds (e.g., AWS) by swapping only IaC + `sdk-lakehouse` SPI config | `04`, `08`, `10` |
| `ADR-05` | Defer raw passthrough (`raw__`) views from gold | Protects analyst isolation until column-level PII policy tags exist | Future |
| `ADR-06` | Spike required before build: BigQuery authorized views over BigLake REST, namespace-scoped catalog IAM, and streaming writer delivery | Validates current GCP BigLake and Pub/Sub feature parity | `07`, `08`, `10` |

### Done Looks Like
- Onboarding a new domain requires only adding `infra/envs/dev/domains/<domain>/domain.yaml` (promoted `dev` → `uat` → `prod`) + a `CODEOWNERS` entry with zero domain-written HCL.
- With `enable_streaming = false`, zero always-on compute runs and environments stay within Spec 01 budgets.
- Reference domain (`football`) flows end-to-end across all 3 stages in `dev`, and `TC-001`–`TC-013` pass across Mini-Specs `04`–`12`.

---

## 2. Scope

### In Scope
- Define the Data Mesh operating model (domain ownership, gold-as-data-product, self-serve platform, federated CI governance).
- Lock the 3-stage deployment boundary: Stage 1 (OpenTofu foundations) → Stage 2 (`sdk-lakehouse` Bronze REST DDL) → Stage 3 (Silver/Gold views).
- Standardize multi-bucket BigLake Iceberg REST Bronze with 1 dedicated bucket per domain (`raw/`, `quarantine/`, `iceberg/`), batch default, and opt-in streaming.
- Define cross-cutting contracts for Bronze metadata, naming/lineage, project-level IAM, CI policy gates, runtime DQ/alerting, selective materialization, and the Mini-Spec `04`–`12` roadmap.

### Out of Scope (Non-Goals)
- **Org- or folder-level IAM changes:** All lakehouse principals and bindings live strictly at the environment GCP project level.
- **Separate shared landing bucket:** Raw and quarantined payloads reside under `raw/` and `quarantine/` inside each domain's own bucket.
- **Catalog lifecycle in `sdk-lakehouse`:** SDK manages namespaces and tables only—never creates or deletes catalogs.
- **Raw passthrough (`raw__`) views, physical multi-engine Silver/Gold, Spark/Dataflow/Composer, per-domain GCP projects, CMEK, VPC-SC, Dataplex UI, policy tags/PII masking, GDPR/CCPA purge workflows, and `gold_shared` marts:** Deferred to future specs.

---

## 3. Functional Requirements

Exact storage patterns, metadata schemas, naming rules, IAM scopes, and CI gates live once in **Section 4**.

### Domain Onboarding & Bronze Ingestion

| ID | What | Why | How |
| :--- | :--- | :--- | :--- |
| `REQ-01` | Self-serve domain onboarding | Lets domains onboard with zero domain-written HCL | Declare `infra/envs/<env>/domains/<domain>/domain.yaml` (starting in `dev`, promoted `dev` → `uat` → `prod`) + `CODEOWNERS`; Stage 1 provisions bucket, `silver_`/`gold_` datasets, ingest SA, and owner IAM |
| `REQ-02` | Immutable per-domain `raw/` prefix | Guarantees deterministic replay without a shared landing bucket | Batch writes immutable raw payloads under `<domain-bucket>/raw/<source>/ingest_date=YYYY-MM-DD/<run_id>/` within `raw_retention_days` |
| `REQ-03` | Multi-bucket BigLake Iceberg REST Bronze | Preserves open Iceberg portability while isolating domain storage | Stage 1 provisions `bronze` catalog + domain buckets + BQ connection; Stage 2 (`sdk-lakehouse`) manages `bronze.<domain>` namespaces/tables under `iceberg/`; `enable_streaming` opts into Pub/Sub + DLQ |
| `REQ-04` | Ingestion hygiene & quarantine | Prevents silent data loss and keeps ingestion business-logic-free | Enforce §4.2 metadata columns on Bronze rows; route malformed records to `<domain-bucket>/quarantine/...` or Pub/Sub DLQ |

### View-First Serving, 3-Stage Deployment & Performance

| ID | What | Why | How |
| :--- | :--- | :--- | :--- |
| `REQ-05` | Domain-internal Silver views | Standardizes typing and deduplication at `$0` idle compute | One `silver_<domain>.<entity>` BQ view per Bronze entity deduplicating on `_event_key` (latest `_ingested_at`), unreadable outside domain |
| `REQ-06` | Gold views as published products | Enforces domain sovereignty and authorized cross-domain contracts | `gold_<domain>` reads only own Silver or other domains' `gold_*` views (never Bronze directly or external Silver) |
| `REQ-07` | 3-stage definitions as code | Eliminates drift and circular dependencies | Table/view definitions live under `domains/<domain>/` (env manifests under `infra/envs/<env>/domains/<domain>/`), reviewed via `CODEOWNERS`, deployed strictly Stage 1 → 2 → 3; manual DDL forbidden in `uat`/`prod` |
| `REQ-08` | Pruning-friendly Bronze layout | Keeps view-first BigQuery scans fast and cheap | Bronze Iceberg metadata declares partitioning (default `day(_ingested_at)`) and sort order on `_event_key` |
| `REQ-09` | Selective materialization escape hatch | Controls scan cost/latency on hot views without breaking consumers | Hot views registered in `domains/materializations.yaml` materialize incrementally into BQ-managed Iceberg tables preserving names and labels |

### Access Control, Observability & Federated Governance

| ID | What | Why | How |
| :--- | :--- | :--- | :--- |
| `REQ-10` | Project-level least-privilege IAM | Enforces domain isolation without org/folder IAM sprawl | All §4.4 principals scope strictly inside each env project: ingest writes own domain only, CI runs DDL without catalog create/delete, analysts read `gold_*` only |
| `REQ-11` | Iceberg maintenance, DQ & alerting | Protects table health and routes failures to domain owners | Scheduled compaction/snapshot expiry (`>= 72h` orphan retention) + runtime DQ (freshness, Silver uniqueness, non-null keys) and ingest/DLQ alerts routed with `domain` label |
| `REQ-12` | Federated computational governance | Blocks policy violations automatically on every PR before merge | Automated CI checks enforce §4.5 naming/label limits, `domain.yaml` + `CODEOWNERS`, Bronze compat, layer isolation, and BQ dry-run source parity |

---

## 4. Contract & Blueprint

### 4.1 Storage, Catalog & Dataset Inventory (Per Env Project, Same Region)

| Layer | Resource Pattern | Stage 1 (OpenTofu) | Contents Managed By |
| :--- | :--- | :--- | :--- |
| Bronze Catalog Root | Root bucket (`udp-<env>-bronze-catalog-<suffix>`, empty) + BigLake REST catalog `bronze` + BQ connection | Shared platform resources (`infra/stacks/platform`) | Platform (immutable `default_location` & vended credentials) |
| Domain Storage | 1 GCS bucket per domain (`udp-<env>-<domain>-<suffix>`) with `raw/`, `quarantine/`, `iceberg/` | Per-domain from `domain.yaml` (`infra/stacks/domains`) | `sa-ingest-<domain>` (`raw/`, `quarantine/`) & Stage 2 `sdk-lakehouse` (`iceberg/`) |
| Silver / Gold | BigQuery datasets `silver_<domain>` & `gold_<domain>` | Per-domain from `domain.yaml` | Stage 3 view deployer (Mini-Spec `11`) |

**Storage controls:** UBLA, PAP enforced, versioning, 7-day soft delete, and Spec 01 labels + `layer`/`domain` on all buckets; prefix lifecycle (`Nearline@30d` if retention `> 30d`, expiry at `raw_retention_days`) applies strictly to `raw/` and `quarantine/`—never `iceberg/`.

### 4.2 Bronze Row Contract (Mandatory Metadata Columns)

| Column | Type | Rule |
| :--- | :--- | :--- |
| `_ingested_at` | `timestamp` (UTC) | Set by writer at commit; default partition source (`day(_ingested_at)`) |
| `_source` | `string` | `<domain>.<source>` identifying upstream feed |
| `_batch_id` | `string` | Cloud Run execution ID or Pub/Sub message ID |
| `_source_uri` | `string` (nullable) | Raw GCS URI under `<domain-bucket>/raw/...` (batch replay lineage) |
| `_event_key` | `string` | Declared business key for Silver deduplication & sort order |

### 4.3 Naming & Lineage Convention (`snake_case`; `__` token separator)

| Object | Pattern | Example |
| :--- | :--- | :--- |
| Domain GCS bucket | `udp-<env>-<domain>-<suffix>` | `udp-dev-football-a1b2` |
| Bronze Iceberg table | `bronze.<domain>.<entity>` | `bronze.football.matches` |
| Silver view (1:1 per entity) | `silver_<domain>.<entity>` | `silver_football.matches` |
| Curated Gold view | `gold_<domain>.<kind>__<entity>__<qualifier>` (`dim`/`fct`/`agg`/`rpt`) | `gold_football.agg__matches__team_season_standings` |

Every Silver/Gold view requires a YAML sidecar (`description`, `grain`, `owner`, `sources`) and deploys `domain`, `layer`, `view_kind`, and collision-free `src_<source_domain>__<entity> = "true"` labels within BigQuery limits (`<= 64` labels, `<= 63`-char keys).

### 4.4 Project-Level IAM & Security Principal Matrix

| Principal | Project-Level Scope | Access |
| :--- | :--- | :--- |
| `sa-ingest-<domain>` | Own domain bucket (`raw/`, `quarantine/`) & `bronze.<domain>` tables | Write raw/quarantine; append Bronze rows; no DDL |
| Streaming writer SA (opt-in) | `bronze` streaming tables | Append table data only |
| `sa-lakehouse-ddl` (WIF `main`) | `bronze` namespaces/tables; `silver_*` & `gold_*` views | Namespace/table/view DDL; **no** catalog create/delete |
| BigLake catalog SA / BQ connection SA | Domain buckets | `storage.objectUser` (vended creds) / `storage.objectViewer` (read-only) |
| `<domain>-data-owners` group | Own domain bucket, Bronze, Silver, Gold | Read; PR approval via `CODEOWNERS` |
| `analysts` group / other domains | `gold_*` datasets only | Read curated data products only |

### 4.5 Federated Governance CI Policy Gates (`REQ-12`)

| Policy Gate | Scope | Reject Condition |
| :--- | :--- | :--- |
| Naming & BQ label limits | All domains & views | Violates §4.3 grammar, `> 64` labels, or `> 63`-char keys |
| Ownership registration | `infra/envs/<env>/domains/<domain>/` & `domains/<domain>/` | Missing `domain.yaml`, `prod ⊆ uat ⊆ dev` violation, or missing `CODEOWNERS` entry |
| Bronze schema & compat | `table.yaml` / `table.proto` | Missing §4.2 metadata columns or unapproved breaking change |
| Layer & domain isolation | Silver & Gold SQL | Gold reads Bronze directly, or cross-domain read of Silver/Bronze |
| Lineage parity | View sidecars vs BQ dry-run | Declared `sources` differ from BigQuery dry-run tables |

### 4.6 Mini-Spec Roadmap

| Spec | Title | Delivers |
| :--- | :--- | :--- |
| `04` | Lakehouse platform extension | Lakehouse APIs, catalog root bucket, BigLake REST catalog (`bronze`), BQ connection |
| `05` | Domain manifest, env promotion & Bronze storage | Cloud-agnostic `domain.yaml` schema, sibling `infra/envs/<env>/{platform,domains}/` units, unit-scoped CI & `udp-promote-stack.yml` (`unit=domains`), per-domain buckets & bucket IAM |
| `06` | [Domain manifest promotion workflow & PR gate](./06_domain_manifest_promotion.md) | Dispatch-only `domain.yaml` promotion (`dev → uat → prod`), shared preflight, PR-check parity & release gate |
| `07` | Project-level Lakehouse IAM & domain datasets | §4.4 project-level principals, domain isolation, authorized-view wiring, `CODEOWNERS` check, `silver_`/`gold_` BQ datasets |
| `08` | Bronze DDL (`sdk-lakehouse`) | Stage 2 CI applying `table.yaml`/`table.proto` via BigLake REST + compat check |
| `09` | Batch ingestion framework | Cloud Run job contract, `raw/` + `quarantine/` layout, Cloud Scheduler triggers |
| `10` | Streaming ingestion (opt-in) | Pub/Sub schemas, DLQ, Iceberg streaming delivery (`enable_streaming`) |
| `11` | Silver/Gold view deploy & governance | Stage 3 view deployer, `REQ-12` CI gates, `REQ-09` materialization register |
| `12` | Maintenance, DQ & alerting | Scheduled compaction/expiry (`>= 72h` orphan retention), runtime DQ, domain alerts |

---

## 5. Invariants & Failure Modes

### Key Invariants
- **Domain sovereignty:** Each domain owns one bucket, Bronze namespace, and Silver/Gold datasets; `gold_<domain>` is its sole external interface.
- **Zero idle compute by default:** With `enable_streaming = false`, no always-on compute exists.
- **Strict layering & 3-stage order:** Curated Gold never reads Bronze directly; CI always runs Stage 1 → Stage 2 → Stage 3.
- **Replayable, prefix-safe & env-agnostic:** `raw/` stays immutable within retention; GCS expiry never touches `iceberg/`; domain definitions never hardcode project IDs, bucket names, or env names.

### Failure Modes

| Condition | Expected Behavior | Guarantee |
| :--- | :--- | :--- |
| Domain lacks `domain.yaml` or `CODEOWNERS`, or view breaks isolation/naming/parity | CI rejects PR (`REQ-12`) | Zero partial infra or invalid views reach GCP |
| Unapproved breaking Bronze schema change | Stage 2 CI check fails on PR | Downstream Silver/Gold views protected |
| Malformed batch record or streaming message | Routes to `<domain-bucket>/quarantine/` or DLQ; valid rows commit; `domain`-labeled alert fires | Zero silent drops; healthy rows unaffected |
| Duplicate or late events arrive | Bronze appends all; Silver view returns latest per `_event_key` | Replayable history + clean Silver |
| View exceeds scan-cost/latency threshold | Materialized via `materializations.yaml` (`REQ-09`) | Same object name/labels; zero consumer breakage |
| Manual DDL in `uat`/`prod` | Detected as drift on next CI run and reverted | Git remains single source of truth |

---

## 6. Acceptance & Verification (`TC-*`)

| Case | Scenario | Pass Condition |
| :--- | :--- | :--- |
| `TC-001` (`REQ-01`) | Zero-HCL domain onboarding (`05`, `07`) | Adding `finance/domain.yaml` + `CODEOWNERS` provisions bucket, `silver_finance`, `gold_finance`, `sa-ingest-finance`, and project-level owner IAM. |
| `TC-002` (`REQ-03`) | Stage 1 foundation apply (`04`, `05`) | Creates catalog root bucket, per-domain buckets (prefix lifecycle, UBLA/PAP/labels), BQ connection, and BigLake `bronze` catalog before Stage 2. |
| `TC-003` (`REQ-03`) | Zero always-on compute default (`04`, `05`, `10`) | With `enable_streaming = false`, zero always-on compute or Pub/Sub resources exist. |
| `TC-004` (`REQ-10`) | Project-level least-privilege IAM (`07`) | `sa-ingest-football` writes only its own domain (denied `finance` & DDL); `sa-lakehouse-ddl` cannot create/delete catalogs; zero folder/org IAM. |
| `TC-005` (`REQ-05`, `REQ-06`, `REQ-10`) | Domain & analyst read isolation (`07`, `11`) | `analysts` and `finance-data-owners` read `gold_*` while direct queries to `silver_football` and `bronze.football` are denied. |
| `TC-006` (`REQ-03`, `REQ-07`, `REQ-08`, `REQ-12`) | Stage 2 `sdk-lakehouse` Bronze DDL (`08`) | Merging `football` table defs creates `bronze.football` at `<football-bucket>/iceberg/`; re-run is a no-op; breaking column drop fails CI. |
| `TC-007` (`REQ-02`, `REQ-04`) | Batch ingestion & metadata hygiene (`09`) | Lands raw payload under `<football-bucket>/raw/...` and writes Bronze rows carrying all §4.2 metadata columns. |
| `TC-008` (`REQ-04`, `REQ-11`) | Batch quarantine & alerting (`09`, `12`) | Bad record routes to `quarantine/`, valid rows commit to Bronze, and a `domain`-labeled alert fires. |
| `TC-009` (`REQ-03`, `REQ-04`) | Opt-in streaming & DLQ (`10`) | With `enable_streaming = true`, valid events land in Bronze Iceberg and invalid events route to DLQ. |
| `TC-010` (`REQ-05`) | Silver deduplication (`11`) | Duplicate `_event_key` retains both rows in Bronze while `silver_football.matches` returns latest `_ingested_at`. |
| `TC-011` (`REQ-06`, `REQ-12`) | Federated governance view gate (`11`) | PR violating isolation, naming, or `sources` parity fails CI; compliant cross-domain `gold_football` view deploys with lineage labels. |
| `TC-012` (`REQ-07`, `REQ-12`) | Collision-free lineage (`11`) | Querying `INFORMATION_SCHEMA.TABLE_OPTIONS` for `src_football__matches` returns all dependent views across domains without label collisions. |
| `TC-013` (`REQ-11`) | Maintenance, DQ & alerting (`12`) | Compaction/expiry honors `>= 72h` orphan retention; ingest failure, DLQ backlog, or Silver uniqueness violation fires a `domain`-labeled alert. |
