# Spec 04: Lakehouse Platform Extension (APIs, BigLake Catalog & BigQuery Connection)

| Field | Value |
| :--- | :--- |
| **Status** | `Implemented` |
| **Owner** | Xavier Ruiz |
| **Component** | `platform_unified_data_gcp/infra/stacks/platform` (extension) |
| **Stack** | OpenTofu `>= 1.12.2` · `google ~> 8.10` · CFF `v60.0.0` |
| **Archetype / Tier** | Infrastructure-as-Code & GitOps · Mini-Spec (`4 REQs`, `6 TCs`) |
| **Depends On** | [Spec 01](./01_platform_module_setup.md), [Spec 03](./03_data_lakehouse_architecture.md) |
| **Required By** | [Spec 05](./05_domain_bronze_layer.md) (domain Bronze layer) |
| **Related** | `sdk_lakehouse/specs/05_iceberg_gcp_biglake_plugin.md` (`gcp_biglake` SPI) |

---

## 1. Overview & Design

### TL;DR
Spec 03's Stage 1 needs shared lakehouse foundations before any domain can store Bronze data. Following the Spec 01 ownership model, this Mini-Spec adds them to `infra/stacks/platform`: the four lakehouse APIs, an empty platform-owned catalog root GCS bucket serving only as the catalog's required `default_location`, a multi-bucket BigLake Iceberg REST catalog (`bronze`, `CATALOG_TYPE_BIGLAKE`), and a regional BigQuery Cloud Resource connection—exposing catalog URIs and both Google-managed service accounts as outputs for Spec 05 at `$0/mo` idle cost.

### Architecture

```mermaid
%%{init: {"theme": "base", "themeCSS": "svg { background-color: #09090B !important; border-radius: 8px; }", "themeVariables": {"darkMode": true, "background": "#09090B", "mainBkg": "#18181B", "textColor": "#F4F4F5", "primaryColor": "#18181B", "primaryTextColor": "#F4F4F5", "primaryBorderColor": "#7C3AED", "lineColor": "#A855F7", "secondaryColor": "#16141F", "tertiaryColor": "#0F0F14", "edgeLabelBackground": "#18181B", "clusterBkg": "#0F0F14", "clusterBorder": "#52525B", "titleColor": "#D8B4FE", "fontFamily": "Inter, ui-sans-serif, system-ui, -apple-system, sans-serif", "fontSize": "13px"}, "flowchart": {"curve": "basis", "nodeSpacing": 42, "rankSpacing": 56, "padding": 14}}}%%
flowchart TB
    subgraph Platform["infra/stacks/platform · Lakehouse Extension"]
        APIs["Project APIs\nstorage · biglake\nbigquery · bigqueryconnection"]
        CatRoot[("Catalog Root Bucket\nudp-<env>-bronze-catalog-<suffix>\ndefault_location only · empty · no IAM")]
        Catalog["BigLake Iceberg REST Catalog\nbronze · CATALOG_TYPE_BIGLAKE\nVended Creds · PREVENT"]
        BQConn["BigQuery Cloud Connection\nudp-<env>-bronze-conn"]
    end

    Domains(["Spec 05: Domain Buckets\nread SA outputs"])
    SDK(["sdk-lakehouse\nwarehouse bl:// URI"])

    APIs ==>|"enabled first"| CatRoot
    APIs ==>|"enabled first"| Catalog
    APIs ==>|"enabled first"| BQConn
    Catalog ==>|"default_location"| CatRoot
    Platform -.->|"outputs: SAs · URIs"| Domains
    SDK ==>|"REST API"| Catalog

    classDef core fill:#2E1065,stroke:#A855F7,stroke-width:2px,color:#F5F3FF
    classDef service fill:#18181B,stroke:#7C3AED,stroke-width:1.5px,color:#F4F4F5
    classDef store fill:#09090B,stroke:#C084FC,stroke-width:1.5px,color:#EDE9FE
    classDef external fill:#27272A,stroke:#71717A,stroke-width:1.5px,color:#E4E4E7
    classDef guard fill:#3B0764,stroke:#E879F9,stroke-width:2px,stroke-dasharray:5 3,color:#FAF5FF

    class Catalog core
    class BQConn service
    class CatRoot store
    class Domains,SDK external
    class APIs guard

    style Platform fill:#0F0F14,stroke:#52525B,stroke-width:1.5px,color:#D8B4FE
```

### Key Design Decisions
- **Platform-owned because shared:** The catalog, connection, and APIs would exist with zero domains, so Spec 01 §4.1 places them in `infra/stacks/platform` on the `udp-gcp-vX.Y.Z` release train.
- **Open BigLake Iceberg REST catalog:** `CATALOG_TYPE_BIGLAKE` keeps Bronze on open Iceberg REST, supports multiple domain buckets under one logical `bronze` catalog, and mints downscoped GCS tokens via vended credentials.
- **Catalog root is an anchor, not storage:** A dedicated empty bucket satisfies BigLake's required `default_location` without coupling the catalog to any domain; it carries zero IAM bindings so Bronze data can land only in domain buckets (Spec 05).
- **Reuse the project suffix:** Reuses the platform project's random `-xxxx` suffix rather than introducing another random identifier.

### Done Looks Like
- Every Spec 01 gate (`fmt`, `validate`, `tflint`, `trivy`, mocked `tofu test`) passes for `infra/stacks/platform` with the extension in place.
- Spec 05 and `sdk-lakehouse` consume the new outputs with zero manual glue, and `TC-001`–`TC-006` pass.

---

## 2. Scope

### In Scope
- Enable the four lakehouse APIs on every environment project via `infra/stacks/platform`.
- Provision the empty catalog root bucket, the `bronze` BigLake Iceberg REST catalog, and the regional BigQuery Cloud Resource connection.
- Add 3 validated platform inputs, 8 platform outputs, and offline mocked tests.

### Out of Scope (Non-Goals)
- **Domain buckets and their IAM:** Owned by [Spec 05](./05_domain_bronze_layer.md), including catalog/connection SA bucket bindings.
- **Data or IAM on the catalog root bucket:** Stays empty with zero IAM bindings.
- **Iceberg namespaces & tables:** Owned by Stage 2 (`sdk-lakehouse`, Mini-Spec `08`).
- **Domain principals, CMEK, and VPC-SC:** Deferred to Mini-Spec `07` and future security specs.

---

## 3. Functional Requirements

Exact parameter names, defaults, and constraints live once in **Section 4**.

| ID | What | Why | How |
| :--- | :--- | :--- | :--- |
| `REQ-01` | Lakehouse project APIs | Keeps every project API in the owning stack, enabled before dependent resources | Enable the 4 APIs (§4.1) on each env project with `disable_on_destroy = false` before creating lakehouse resources |
| `REQ-02` | Catalog root bucket | Satisfies BigLake's required `default_location` without coupling to any domain | Hardened GCS bucket via CFF `//modules/gcs` (§4.2) with zero IAM bindings |
| `REQ-03` | BigLake catalog & BigQuery connection | Provides one open multi-bucket Iceberg REST catalog queryable from BigQuery | Provision `CATALOG_TYPE_BIGLAKE` catalog (`CREDENTIAL_MODE_VENDED_CREDENTIALS`) and regional BigQuery Cloud Resource connection (§4.2) |
| `REQ-04` | Inputs, outputs & mocked tests | Gives Spec 05 and `sdk-lakehouse` a stable, verified interface | Expose §4.3 inputs, §4.4 outputs (including both Google-managed SAs), and offline mocked assertions |

---

## 4. Contract & Blueprint

### 4.1 Enabled Project APIs (`disable_on_destroy = false`)

| Service API | Purpose |
| :--- | :--- |
| `storage.googleapis.com` | Catalog root and domain buckets |
| `biglake.googleapis.com` | BigLake Iceberg REST catalog |
| `bigquery.googleapis.com` | BigQuery external Iceberg queries |
| `bigqueryconnection.googleapis.com` | Cloud Resource connection |

### 4.2 Provisioned Resources

| Resource | Contract & Guardrails |
| :--- | :--- |
| **Catalog Root Bucket** (CFF `//modules/gcs`) | Name `udp-<env>-bronze-catalog-<suffix>`, `var.region`, `STANDARD`, UBLA, PAP `enforced`, versioning, 7-day soft delete (`var.soft_delete_retention_seconds`), `force_destroy = false`, Spec 01 labels + `layer = "bronze"`, `domain = "platform"`, **no IAM bindings**, no lifecycle rules |
| **BigLake Iceberg REST Catalog** | Name `var.catalog_name`, `CATALOG_TYPE_BIGLAKE`, `default_location = gs://<catalog_root_bucket_name>`, `CREDENTIAL_MODE_VENDED_CREDENTIALS`, `deletion_policy = var.catalog_deletion_policy` |
| **BigQuery Connection** | Connection ID `udp-<env>-bronze-conn`, regional (`var.region`), Cloud Resource connection type |

### 4.3 New Platform Inputs

| Input | Type | Default | Constraint |
| :--- | :--- | :--- | :--- |
| `catalog_name` | `string` | `"bronze"` | `^[a-z][a-z0-9_-]{1,61}[a-z0-9]$`; env-agnostic (Spec 03 `ADR-03`) |
| `catalog_deletion_policy` | `string` | `"PREVENT"` | `PREVENT`, `DELETE`, or `ABANDON` |
| `soft_delete_retention_seconds` | `number` | `604800` | Integer `604800..7776000` (7–90 days) |

### 4.4 New Platform Outputs

| Output | Value | Consumer |
| :--- | :--- | :--- |
| `catalog_root_bucket_name` | `udp-<env>-bronze-catalog-<suffix>` | Audit |
| `catalog_root_bucket_uri` | `gs://udp-<env>-bronze-catalog-<suffix>` | Catalog `default_location` |
| `biglake_catalog_name` | `bronze` | `sdk-lakehouse` & CI |
| `biglake_warehouse_uri` | `bl://projects/<project_id>/catalogs/<catalog>` | `sdk-lakehouse` `warehouse` |
| `biglake_rest_uri` | `https://biglake.googleapis.com/iceberg/v1/restcatalog` | Iceberg REST clients |
| `biglake_service_account` | Google-managed BigLake SA email | Spec 05 bucket IAM (`storage.objectUser`) |
| `bigquery_connection_id` | `projects/<project_id>/locations/<region>/connections/udp-<env>-bronze-conn` | Stage 3 views |
| `bigquery_connection_sa` | Google-managed connection SA email | Spec 05 bucket IAM (`storage.objectViewer`) |

### 4.5 Consumer Payload (`sdk-lakehouse`)

```properties
# CATALOG_BACKEND=gcp_biglake
warehouse=bl://projects/udp-dev-xxxx/catalogs/bronze
gcp.project=udp-dev-xxxx
```

---

## 5. Invariants & Failure Modes

### Key Invariants
- **Platform-only:** Every resource in this spec lives in `infra/stacks/platform`; none is per-domain.
- **Stable catalog:** Adding or removing domains never changes the catalog or its root bucket.
- **Zero idle compute & empty anchor:** Adds zero compute; catalog root holds no data and has zero IAM bindings.
- **Fail-closed:** Root bucket is private (`PAP` enforced, `UBLA`) and catalog defaults to `PREVENT`.

### Failure Modes

| Condition | Expected Behavior | Guarantee |
| :--- | :--- | :--- |
| Catalog or connection created before APIs or root bucket | Ordered after API enablement and root bucket creation | Deterministic first apply |
| Invalid `catalog_name`, deletion policy, or soft-delete window | OpenTofu validation error | Fails fast before any GCP call |
| Accidental destroy | Catalog blocked by `PREVENT`; non-empty root bucket blocked by `force_destroy = false` | Overrides remain deliberate |
| Namespace/table created without a domain bucket location | Write to catalog root bucket denied (zero IAM) | Bronze data lands only in domain buckets |
| Spec 05 applied before a `udp-gcp` release with this spec | Terragrunt `dependency` fails on missing outputs | Spec 01 release ordering enforced |

---

## 6. Acceptance & Verification (`TC-*`)

| Case | Scenario | Pass Condition |
| :--- | :--- | :--- |
| `TC-001` (`REQ-01`–`04`) | Spec 01 gates | `tofu fmt`, `tofu validate`, `tflint`, `trivy config` (`HIGH,CRITICAL`), and `tofu test` exit `0` for `infra/stacks/platform`. |
| `TC-002` (`REQ-01`) | APIs enabled | Mocked test confirms all 4 §4.1 APIs are enabled on the env project with `disable_on_destroy = false`. |
| `TC-003` (`REQ-02`) | Catalog root hardening | Mocked test confirms name pattern, UBLA, PAP, versioning, 7-day soft delete, `force_destroy = false`, and `layer`/`domain` labels. |
| `TC-004` (`REQ-02`, `REQ-03`) | Catalog, connection & empty anchor | Mocked test confirms §4.2 catalog/connection settings and zero IAM resources targeting the catalog root bucket. |
| `TC-005` (`REQ-04`) | Negative validation | `expect_failures` triggers for invalid `catalog_name`, `catalog_deletion_policy = "KEEP"`, and soft delete `< 604800`. |
| `TC-006` (`REQ-04`) | Outputs & lockfile | All 8 §4.4 outputs exist with documented formats, and lockfile covers `darwin_arm64` and `linux_amd64`. |
