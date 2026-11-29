# Spec 02: GitHub Actions GitOps CI/CD & Tag-Based Promotion

| Field | Value |
| :--- | :--- |
| **Status** | `Approved` |
| **Owner** | Xavier Ruiz |
| **Component** | `.github/workflows/udp-gcp-{pr-check,apply,promote}.yml` |
| **Stack** | GitHub Actions · GCP WIF · OpenTofu · Terragrunt · TFLint · Trivy |
| **Archetype / Tier** | CI/CD & Trunk-Based GitOps Promotion · Full Spec (`9 REQs`, `8 TCs`) |
| **Depends On** | [`x-ruiz/platform_gcp_org_bootstrap`](https://github.com/x-ruiz/platform_gcp_org_bootstrap), [Spec 01](./01_platform_module_setup.md) |

---

## 1. Overview & Design

### TL;DR
Pointing `dev`, `uat`, and `prod` at the same mutable relative path couples every environment to `main` HEAD, risking untested platform bleed during routine config edits. This spec establishes **Trunk-Based GitOps with Immutable Release Tags** across three path-scoped workflows (`udp-pr-check.yml`, `udp-apply.yml`, `udp-promote-stack.yml`): `dev` tracks `main` HEAD while `uat` and `prod` pin immutable `udp-gcp-vX.Y.Z` tags promoted via 1-line PRs with keyless GCP Workload Identity Federation (WIF).

### Architecture

```mermaid
%%{init: {"theme": "base", "themeCSS": "svg { background-color: #09090B !important; border-radius: 8px; }", "themeVariables": {"darkMode": true, "background": "#09090B", "mainBkg": "#18181B", "textColor": "#F4F4F5", "primaryColor": "#18181B", "primaryTextColor": "#F4F4F5", "primaryBorderColor": "#7C3AED", "lineColor": "#A855F7", "secondaryColor": "#16141F", "tertiaryColor": "#0F0F14", "edgeLabelBackground": "#18181B", "clusterBkg": "#0F0F14", "clusterBorder": "#52525B", "titleColor": "#D8B4FE", "fontFamily": "Inter, ui-sans-serif, system-ui, -apple-system, sans-serif", "fontSize": "13px"}, "flowchart": {"curve": "basis", "nodeSpacing": 42, "rankSpacing": 56, "padding": 14}}}%%
flowchart LR
    subgraph Routing["1. Single Trunk (main) & Path Routing"]
        Diff(["PR or Push to main"])
        Detect["detect-changes\nMaps diff -> affected envs\nSkips unreleased uat/prod"]
        Promo["udp-promote-stack.yml · unit=platform\nCuts udp-gcp-vX.Y.Z tag\nOpens 1-line release.yaml PR"]
    end

    subgraph PR["2. udp-pr-check.yml (sa-tofu-plan · Read-Only WIF)"]
        Static{"static-checks\nfmt · validate · tflint\ntrivy · schemas · unit tests"}
        Plan["Dynamic Matrix Plan\nAffected Envs Only · -lock=false\nUpserts Per-Env PR Comment"]
    end

    subgraph CD["3. udp-apply.yml (sa-tofu-apply · main-Only WIF)"]
        ApplyDev[("apply-dev\nTracks main HEAD\nGCS .tflock")]
        ApplyUat[("apply-uat\nPinned release.yaml tag\nGCS .tflock")]
        ApplyProd[("apply-prod\nParity tag from uat\nGCS .tflock")]
    end

    Diff ==>|"changed files"| Detect
    Promo -.->|"1-line Promotion PR"| Diff
    Detect ==>|"PR gate"| Static
    Static ==>|"passed"| Plan
    Detect ==>|"push main: dev"| ApplyDev
    Detect ==>|"push main: uat"| ApplyUat
    Detect ==>|"push main: prod"| ApplyProd

    classDef core fill:#2E1065,stroke:#A855F7,stroke-width:2px,color:#F5F3FF
    classDef service fill:#18181B,stroke:#7C3AED,stroke-width:1.5px,color:#F4F4F5
    classDef store fill:#09090B,stroke:#C084FC,stroke-width:1.5px,color:#EDE9FE
    classDef external fill:#27272A,stroke:#71717A,stroke-width:1.5px,color:#E4E4E7
    classDef guard fill:#3B0764,stroke:#E879F9,stroke-width:2px,stroke-dasharray:5 3,color:#FAF5FF

    class Detect core
    class Plan,Promo service
    class ApplyDev,ApplyUat,ApplyProd store
    class Diff external
    class Static guard

    style Routing fill:#16141F,stroke:#6D28D9,stroke-width:1.25px,stroke-dasharray:4 3,color:#C4B5FD
    style PR fill:#0F0F14,stroke:#52525B,stroke-width:1.5px,color:#D8B4FE
    style CD fill:#0F0F14,stroke:#52525B,stroke-width:1.5px,color:#D8B4FE
```

### Key Design Decisions
- **Single trunk over environment branches:** Keeps `main` as the sole trunk with `sa-tofu-apply` locked server-side to `refs/heads/main`, avoiding hotfix divergence and monorepo cross-project bleed.
- **Immutable annotated release tags:** Pinning `uat`/`prod` to `udp-gcp-vX.Y.Z` tags guarantees every promotion deploys the exact tested platform HCL and `module-versions.yaml` snapshot.
- **Promotion PRs as the approval gate:** 1-line PRs against `infra/envs/<env>/platform/release.yaml` provide an auditable plan + changelog review gate natively on GitHub Free private repos.
- **Keyless OIDC authentication:** Zero static GCP credentials exist in GitHub Secrets; all GCP access uses short-lived OIDC WIF tokens (`id-token: write`).

### Done Looks Like
- Feature PRs touching `infra/stacks/platform/**` plan and deploy **`dev` only**, leaving `uat` and `prod` unaffected until promoted.
- Promoting `dev -> uat` cuts an immutable `udp-gcp-vX.Y.Z` tag and opens a 1-line PR targeting **`uat` only**; promoting `uat -> prod` reuses that exact tag for **`prod` only**.
- Acceptance cases `TC-001` through `TC-008` pass with zero static GCP credentials.

---

## 2. Scope

### In Scope
- Implement `.github/workflows/udp-pr-check.yml`: path-scoped change detection, fail-fast offline quality/security/unit-test gates, and read-only WIF dynamic-matrix PR plans with scoped PR comments.
- Implement `.github/workflows/udp-apply.yml`: path-scoped change detection and independent, serialized `main`-only WIF apply jobs (`apply-dev`, `apply-uat`, `apply-prod`) with full GCS state locking.
- Implement `.github/workflows/udp-promote-stack.yml` (one workflow for both stack release trains via a `unit` input; `platform` here, `domains` per Spec 05): `dev-to-uat` tag cutting and `uat-to-prod` tag-parity promotion via 1-line Promotion PRs carrying release metadata, changelog, and platform diff summary.

### Out of Scope (Non-Goals)
- **Long-lived environment branches (`uat`, `prod`):** Rejected to prevent merge drift and monorepo cross-project bleed.
- **Duplicated `.tf` files across environments:** Preserves DRY Terragrunt wrappers from Spec 01.
- **Scheduled drift-detection cron & FinOps/Infracost PR comments:** Deferred to future specs.
- **Self-hosted runners, Atlantis, or HCP Terraform:** Uses GitHub-hosted `ubuntu-latest` runners with GCP WIF only.

---

## 3. Functional Requirements

Exact workflow triggers, permissions, routing paths, and repository variables live once in **Section 4**.

### Triggers, Tooling & Change Detection

| ID | What | Why | How |
| :--- | :--- | :--- | :--- |
| `REQ-01` | Path-scoped triggers & least privilege | Prevents cross-project monorepo triggers and limits token scope | Workflows declare root `permissions: {}` with minimal per-job scopes (§4.2) and trigger strictly on `platform_unified_data_gcp/**` and `.github/workflows/udp-*.yml` |
| `REQ-02` | Pinned CI tools & private tag fetch | Guarantees reproducible runs without breaking anonymous public module clones | Pin OpenTofu, Terragrunt, TFLint, and Trivy versions; scope Git HTTPS auth strictly to the platform repository so upstream public modules clone anonymously |
| `REQ-03` | Deterministic change detection | Isolates plan and apply blast radius strictly to affected environments | Map diff paths to target environments (§4.3), skipping `uat`/`prod` whenever their `release.yaml` is `"unreleased"` |

### PR Validation, Planning & Main-Branch Apply

| ID | What | Why | How |
| :--- | :--- | :--- | :--- |
| `REQ-04` | Fail-fast static & security gate | Catches formatting, schema, security, and layout defects before touching GCP | Run all formatting, layout, manifest-schema, render/validate, lint, Trivy (`HIGH,CRITICAL`), and mocked unit tests before GCP auth |
| `REQ-05` | Read-only scoped PR plan | Shows per-env impact without granting state write access on PRs | Dynamic matrix over affected released envs via WIF `sa-tofu-plan` (`-lock=false`, Day-0 ephemeral state fallback), upserting one dedicated PR comment per env |
| `REQ-06` | Serialized `main`-only apply | Guarantees locked, single-trunk deployments strictly for affected environments | On `push` to `main` or manual `target_env` dispatch, authenticate via `sa-tofu-apply` (`refs/heads/main`), serialize per-env concurrency (`cancel-in-progress: false`), and apply in `dev` → `uat` → `prod` order on shared `root.hcl` edits |

### Tag Promotion, Portability & Hygiene

| ID | What | Why | How |
| :--- | :--- | :--- | :--- |
| `REQ-07` | Immutable tag promotion | Delivers auditable `dev -> uat -> prod` promotion with exact code-and-plan visibility | `udp-promote-stack.yml` `workflow_dispatch` on `main` only, `unit=platform`: `dev-to-uat` cuts/reuses `udp-gcp-vX.Y.Z` (starting at `v0.1.0`) into `promote/uat-<tag>`; `uat-to-prod` copies exact `uat` tag into `promote/prod-<tag>`; PR body includes release metadata, commit changelog, and platform diff summary; uses the optional org CI GitHub App token (`UDP_GCP_CI_APP_ID` + `UDP_GCP_CI_APP_PRIVATE_KEY`) so Promotion PRs trigger `pr-check` |
| `REQ-08` | Standalone graduation portability | Allows extracting the platform from the monorepo with minimal workflow edits | Parameterize `PROJECT_DIR` and `UDP_GCP_PLATFORM_REPO` across workflow paths and tagged module URLs |
| `REQ-09` | Conventional Commit hygiene | Keeps auto-generated Promotion PR changelogs clean and auditable | Follow Conventional Commit prefixes (`feat`, `fix`, `update`, `docs`, `chore`, `refactor`) across commits and Promotion PRs |

---

## 4. Contract & Blueprint

### 4.1 Workflow Inventory, Dispatch Inputs & Concurrency

| Workflow | Triggers & Inputs | Auth Principal | Concurrency & Scope |
| :--- | :--- | :--- | :--- |
| `udp-pr-check.yml` | `pull_request` (scoped paths), optional `workflow_dispatch` | `sa-tofu-plan` (WIF) | Dynamic matrix of affected released envs (`fail-fast: false`), `-lock=false` |
| `udp-apply.yml` | `push` (`main`, scoped paths); `workflow_dispatch` (`target_env`: `dev`/`uat`/`prod`) | `sa-tofu-apply` (WIF, `main`-only) | Affected released envs only; per-env `udp-gcp-<env>-apply` (`cancel-in-progress: false`) |
| `udp-promote-stack.yml` | `workflow_dispatch` (`main` only; `unit`: `platform`/`domains`; `promotion`: `dev-to-uat`/`uat-to-prod`; `bump`: `patch`/`minor`/`major`) | Optional CI GitHub App token, else `GITHUB_TOKEN` (zero GCP access) | `udp-promote-stack-<unit>` (`cancel-in-progress: false`; one queue per release train); cuts tag & opens 1-line Promotion PR |

### 4.2 Least-Privilege Job Permissions (Root `permissions: {}`)

| Workflow | Job | Granted Scopes |
| :--- | :--- | :--- |
| `udp-pr-check.yml` | `detect-changes` · `static-checks` | `contents: read` |
| `udp-pr-check.yml` | `plan` | `contents: read`, `id-token: write`, `pull-requests: write` |
| `udp-apply.yml` | `detect-changes` | `contents: read` |
| `udp-apply.yml` | `apply-{dev,uat,prod}` | `contents: read`, `id-token: write` |
| `udp-promote-stack.yml` | `promote` | `contents: write`, `pull-requests: write` |

*(Both CI service accounts rely on folder-level `serviceusage.services.use` from Org bootstrap so the default `user_project_override = true` provider bills workload API quota to each env project, while the seed-billed `google.project_factory` alias handles project lifecycle, API enablement, and billing budgets without requiring `cloudresourcemanager` on env projects.)*

### 4.3 Change-Detection Routing Matrix

| Changed Path Pattern | Target Envs | Behavior |
| :--- | :--- | :--- |
| `infra/stacks/platform/**` (incl. `module-versions.yaml`) | `dev` | `uat`/`prod` pin immutable tags; zero blast radius outside `dev` |
| `infra/envs/dev/platform/**` | `dev` (`platform`) | Dev-only platform wrapper or input edits |
| `infra/envs/uat/platform/**` (incl. `uat/platform/release.yaml`) | `uat` (`platform`, if released) | UAT promotion PR or UAT-only platform config edit |
| `infra/envs/prod/platform/**` (incl. `prod/platform/release.yaml`) | `prod` (`platform`, if released) | Prod promotion PR, rollback PR, or Prod-only platform config edit |
| `infra/envs/root.hcl` | `dev` + released `uat`/`prod` | Shared root changes apply in `dev` → `uat` → `prod` order (`platform` before `domains`) |
| `udp-{pr-check,apply}.yml` | `dev` | Exercises CI/CD changes safely against `dev` only |
| `scripts/**`, `specs/**`, `README.md`, `udp-promote-stack.yml` | *none* | Static checks run on PR; zero GCP plans or applies |

*(See [Spec 05](./05_domain_bronze_layer.md) §4.2 for the sibling `domains` unit routing (`infra/stacks/domains/**`, `infra/envs/<env>/domains/**`) and the same `udp-promote-stack.yml` with `unit=domains`.)*

### 4.4 Consumed Repository Variables & Optional Secrets

| Name | Kind / Required | Workflows | Purpose |
| :--- | :--- | :--- | :--- |
| `UDP_GCP_WIF_PROVIDER` · `UDP_GCP_PLAN_SA` · `UDP_GCP_APPLY_SA` | Org-synced vars (Required) | `pr-check`, `apply` | Keyless GCP WIF auth principals |
| `UDP_GCP_STATE_BUCKET` · `UDP_GCP_STATE_KMS_KEY_ID` | Org-synced vars (Required) | `pr-check`, `apply` | KMS-encrypted GCS remote state |
| `UDP_GCP_PLATFORM_FOLDER_ID` · `UDP_GCP_BILLING_ACCOUNT_ID` | Org-synced vars (Required) | `pr-check`, `apply` | Target GCP Folder & Billing Account |
| `UDP_GCP_BUDGET_ALERT_EMAIL` · `UDP_GCP_DEV_PROJECT_ID` | Repo vars (Required) | `pr-check`, `apply` | Alert recipient & `dev` project prefix |
| `UDP_GCP_UAT_PROJECT_ID` · `UDP_GCP_PROD_PROJECT_ID` | Repo vars (Optional) | `pr-check`, `apply` | `uat`/`prod` project prefixes (`udp-uat`/`udp-prod` defaults) |
| `UDP_GCP_CI_APP_ID` · `UDP_GCP_CI_APP_PRIVATE_KEY` | Org-synced var + secret (Optional) | `promote` | Org CI GitHub App (bootstrap Spec 01 `REQ-08`); short-lived token lets Promotion PRs trigger `pr-check` |

---

## 5. Invariants & Failure Modes

### Key Invariants
- **Strict blast-radius isolation:** Merging `infra/stacks/platform/**` changes never plans or mutates `uat`/`prod` until an explicit Promotion PR updates `release.yaml`.
- **Immutable artifact parity (`uat -> prod`):** `uat-to-prod` never cuts a new tag; it promotes only the exact tag verified in `uat/platform/release.yaml`.
- **Server-side single-trunk security:** `sa-tofu-apply` stays bound strictly to `refs/heads/main` in GCP WIF, and `udp-promote-stack.yml` holds zero GCP permissions.
- **True read-only PR plans & instant rollback:** PR plans never write remote state; reverting a `prod` Promotion PR reverts 1 line in `prod/platform/release.yaml` to restore the prior tag in `prod` only.
- **Always-releasable `main`:** New capabilities ship behind opt-in boolean flags (default `false`) and expand-and-contract mutations so `main` stays safely promotable.

### Failure Modes

| Condition | Expected Behavior | Guarantee |
| :--- | :--- | :--- |
| `promote` triggered off `main`, or `uat-to-prod` while `uat` is `"unreleased"` / equal to `prod` | Fails closed; zero tag or PR created | Enforces `main` → `dev` → `uat` → `prod` order |
| `dev-to-uat` with zero `infra/stacks/platform/**` changes since latest tag | Reuses existing tag (fails if `uat` already pins it) | Prevents empty or duplicate tags |
| CI GitHub App not configured | Opens PR via `GITHUB_TOKEN` with explicit manual-trigger note (requires the repo setting allowing Actions to create PRs) | Transparent handling of GitHub's anti-recursion rule |
| `uat`/`prod` edited while `release.yaml` is `"unreleased"`, or pinned tag missing from Git | Unreleased skips plan cleanly; missing tag fails PR plan before merge | Zero broken tags reach `main` |
| Non-`main` PR attempts `sa-tofu-apply`, or CI SA lacks `serviceusage.services.use` | GCP rejects with `403 PERMISSION_DENIED` / `403 USER_PROJECT_DENIED` | Server-side IAM boundary enforced |
| Two rapid merges target the same env | Second apply queues (`cancel-in-progress: false`) + GCS `.tflock` | Prevents concurrent state corruption |

---

## 6. Acceptance & Verification (`TC-*`)

| Case | Scenario | Pass Condition |
| :--- | :--- | :--- |
| `TC-001` (`REQ-01`, `REQ-04`, `REQ-08`) | PR static, schema & release-pin gate | PR touching `platform_unified_data_gcp/**` passes formatting, layout invariants, manifest schemas, `terragrunt render`, `validate`, `tflint`, `trivy`, change-detection unit tests, and mocked IaC tests. |
| `TC-002` (`REQ-03`, `REQ-05`) | Feature PR scoped to `dev` only | PR editing `infra/stacks/platform/**` routes to `["dev"]` and plans/comments **only `dev`**, leaving `uat` and `prod` untouched. |
| `TC-003` (`REQ-03`, `REQ-06`) | Main merge deploys `dev` only | Merging an `infra/stacks/platform/**` PR runs `apply-dev` only under `sa-tofu-apply`; `apply-uat` and `apply-prod` skip. |
| `TC-004` (`REQ-07`, `REQ-09`) | Promote `dev -> uat` | Running `udp-promote-stack.yml` (`unit=platform`, `dev-to-uat`, `minor` on `main`) cuts `udp-gcp-v0.1.0` and opens a Promotion PR updating `uat/platform/release.yaml` with metadata, changelog, and platform diff summary. |
| `TC-005` (`REQ-02`, `REQ-05`, `REQ-06`) | UAT Promotion PR plans & deploys `uat` only | Opening `promote/uat-udp-gcp-v0.1.0` fetches the private tag and plans/comments **only `uat`**; merging runs `apply-uat` only. |
| `TC-006` (`REQ-06`, `REQ-07`) | Promote `uat -> prod` parity | Running `uat-to-prod` reuses `udp-gcp-v0.1.0` from `uat/platform/release.yaml` (no new tag), opens a `prod/platform/release.yaml` PR, plans **only `prod`**, and runs `apply-prod` only on merge. |
| `TC-007` (`REQ-03`, `REQ-05`, `REQ-06`) | Independent `prod` config edit | PR editing `infra/envs/prod/platform/terragrunt.hcl` while untagged commits exist in `infra/stacks/platform/` plans and applies **only `prod`** against its pinned tag with zero untested code bleed. |
| `TC-008` (`REQ-01`, `REQ-06`, `REQ-07`) | Negative guards (branch, unreleased & WIF) | Triggering `promote` off `main` or `uat-to-prod` while `uat` is `"unreleased"` fails closed with zero tag/PR; PR impersonation of `sa-tofu-apply` fails with GCP `403 PERMISSION_DENIED`. |
