# Unified Data Platform — GCP Foundation (`platform_unified_data_gcp`)

OpenTofu + Terragrunt GCP foundation and GitOps platform governed by lifecycle-scoped specs *(Org bootstrap graduated to [x-ruiz/platform_gcp_org_bootstrap](https://github.com/x-ruiz/platform_gcp_org_bootstrap))*:
- [Spec 01: Platform Module Setup & Ownership Model](./specs/01_platform_module_setup.md)
- [Spec 02: GitHub Actions GitOps CI/CD & Tag-Based Environment Promotion](./specs/02_github_actions_cicd.md)
- [Spec 03: GCP Data Lakehouse Reference Architecture](./specs/03_data_lakehouse_architecture.md)
- [Spec 04: Lakehouse Platform Extension (APIs, BigLake Catalog & BigQuery Connection)](./specs/04_lakehouse_platform_extension.md)
- [Spec 05: Domain Manifest, Env Promotion & Bronze Storage Layer](./specs/05_domain_bronze_layer.md)

## Architecture Overview

- **IaC Engine:** OpenTofu (`>= 1.12.2`, `hashicorp/google ~> 8.10`, `hashicorp/google-beta ~> 8.10`, `hashicorp/random ~> 3.6`) + **Terragrunt** (`TG_TF_PATH=tofu`) with unified sibling units under `infra/envs/<env>/{platform, domains}/` sharing `infra/envs/root.hcl`.
- **Two Isolated Stacks, Zero Local Module Duplication:**
  - `infra/stacks/platform/` (state `envs/<env>`, tag `udp-gcp-vX.Y.Z`): project, VPC, firewalls, opt-in NAT, budget, lakehouse APIs, catalog root bucket, BigLake Iceberg REST catalog `bronze`, and regional BigQuery Cloud Resource connection (`GoogleCloudPlatform/cloud-foundation-fabric` `v60.0.0`, `terraform-google-modules/terraform-google-project-factory` `v18.4.0`).
  - `infra/stacks/domains/` (state `envs/<env>/domains`, tag `udp-domains-vX.Y.Z`): cloud-agnostic `domain.schema.json` (Draft 2020-12) and per-domain hardened Bronze GCS buckets (`raw/`, `quarantine/`, `iceberg/` prefix lifecycle rules and Spec 04 BigLake/BQ Connection SA bucket IAM) driven by per-env `infra/envs/<env>/domains/<domain>/domain.yaml` manifests promoted strictly `dev` → `uat` → `prod` (`prod ⊆ uat ⊆ dev`).
- **Org & Folder Foundation (Graduated):** One-time Org bootstrap (Platform Folder, Seed Project, Cloud KMS-encrypted GCS state bucket, keyless GitHub Actions WIF, and Org/Folder policies) graduated into its own standalone repository: **[x-ruiz/platform_gcp_org_bootstrap](https://github.com/x-ruiz/platform_gcp_org_bootstrap)**.
- **Unit-Scoped Keyless GitOps (GitHub Actions + WIF):**
  - `sa-tofu-plan`: Read-only on Folder/Projects/GCS/KMS; runs `terragrunt plan -lock=false` on PRs for **only the `(env, unit)` pairs affected by the diff** (`platform` diffs never trigger `domains`, and `domains` diffs never trigger `platform`).
  - `sa-tofu-apply`: Restricted server-side via WIF attribute condition to `refs/heads/main`; on merge applies **only the affected `(env, unit)` pair(s)** with `platform`-before-`domains` ordering.
- **Dual Promotion Trains:**
  - **Platform stack:** `udp-gcp-promote.yml` cuts/promotes `udp-gcp-vX.Y.Z` tags into `infra/envs/{uat,prod}/platform/release.yaml`.
  - **Domains stack:** `udp-domains-promote.yml` cuts/promotes `udp-domains-vX.Y.Z` tags into `infra/envs/{uat,prod}/domains/release.yaml`.
  - **Domain manifests:** Onboarded in `infra/envs/dev/domains/<domain>/domain.yaml` and promoted manually via PRs (`dev` → `uat` → `prod`), guarded in CI by `domain.schema.json` and `scripts/validate_domain_manifests.py`. Create and promote manifests with the repo's Claude Code skills (`onboard-domain`, `promote-domain`; see [Claude Code Skills](#claude-code-skills)) instead of writing YAML by hand.
- **DRY Terragrunt Root (`infra/envs/root.hcl`):**
  - Generates `backend.tf` (`envs/<env>` for `platform`, `envs/<env>/domains` for `domains`), `encryption.tf` (Cloud KMS), and `provider.tf` (env-billed `google`/`google-beta` with `user_project_override = true`, plus seed-billed `google.project_factory` for `platform` only) with zero `.tf` files inside `infra/envs/`.

## Local Prerequisites

```bash
brew install opentofu terragrunt trivy terraform-linters/tap/tflint uv
# Plus gcloud CLI and gh CLI for one-time bootstrap:
gcloud auth login && gcloud auth application-default login
gh auth login
```

## Quality & Offline Verification

All static checks, schema/progression checks, security scans, and mocked unit tests run locally with zero GCP credentials or cost:

```bash
# Formatting (OpenTofu + Terragrunt)
tofu fmt -check -recursive platform_unified_data_gcp/infra
terragrunt hcl fmt --check --working-dir platform_unified_data_gcp/infra/envs

# Domain manifest JSON Schema & progression (prod <= uat <= dev)
python3 platform_unified_data_gcp/scripts/validate_domain_manifests.py platform_unified_data_gcp
./platform_unified_data_gcp/scripts/test_validate_domain_manifests.sh

# Validate Platform & Domains (OpenTofu) and Envs (Terragrunt offline)
tofu -chdir="platform_unified_data_gcp/infra/stacks/platform" init -backend=false
tofu -chdir="platform_unified_data_gcp/infra/stacks/platform" validate
tofu -chdir="platform_unified_data_gcp/infra/stacks/domains" init -backend=false
tofu -chdir="platform_unified_data_gcp/infra/stacks/domains" validate
UDP_GCP_OFFLINE_TEST=true terragrunt validate --non-interactive --working-dir platform_unified_data_gcp/infra/envs/dev/platform
UDP_GCP_OFFLINE_TEST=true terragrunt validate --non-interactive --working-dir platform_unified_data_gcp/infra/envs/dev/domains

# TFLint (Google ruleset)
(cd platform_unified_data_gcp && tflint --init --config="$(pwd)/.tflint.hcl" && tflint --recursive --config="$(pwd)/.tflint.hcl" --chdir=infra)

# Trivy IaC security scan (excluding downloaded .terraform / .terragrunt-cache vendor dirs)
trivy config --severity HIGH,CRITICAL --exit-code 1 --skip-dirs '**/.terraform' --skip-dirs '**/.terragrunt-cache' platform_unified_data_gcp/infra

# Mocked unit tests (change detection, Platform & Domains direct + via Terragrunt)
./platform_unified_data_gcp/scripts/test_detect_affected_envs.sh
tofu -chdir="platform_unified_data_gcp/infra/stacks/platform" test -verbose
tofu -chdir="platform_unified_data_gcp/infra/stacks/domains" test -verbose
UDP_GCP_OFFLINE_TEST=true terragrunt test --non-interactive --working-dir platform_unified_data_gcp/infra/envs/dev/platform -verbose
UDP_GCP_OFFLINE_TEST=true terragrunt test --non-interactive --working-dir platform_unified_data_gcp/infra/envs/dev/domains -verbose
```

## Updating Upstream Module Versions (DRY — Zero Sync Scripts)

Edit the pinned semantic release tag once in [`infra/stacks/platform/module-versions.yaml`](./infra/stacks/platform/module-versions.yaml) or [`infra/stacks/domains/module-versions.yaml`](./infra/stacks/domains/module-versions.yaml). Each stack reads its manifest natively via `yamldecode(file("${path.module}/module-versions.yaml"))` into early-evaluated `locals` (OpenTofu 1.8+ Early Evaluation) so upstream bumps roll out to `dev` only and freeze atomically inside the next `udp-gcp-vX.Y.Z` or `udp-domains-vX.Y.Z` tag.

## Environment Promotion (`dev` → `uat` → `prod`)

| Change | PR Check plans | Merge applies |
| :--- | :--- | :--- |
| `infra/stacks/platform/**`, `infra/envs/dev/platform/**` | `(dev, platform)` | `dev/platform` |
| `infra/envs/{uat,prod}/platform/**` (incl. `release.yaml`) | `(<env>, platform)` (if released) | `<env>/platform` |
| `infra/stacks/domains/**`, `infra/envs/dev/domains/**` (incl. `domain.yaml`) | `(dev, domains)` | `dev/domains` |
| `infra/envs/{uat,prod}/domains/**` (incl. `domain.yaml`, `release.yaml`) | `(<env>, domains)` (if released) | `<env>/domains` |
| `infra/envs/root.hcl` | Released `platform` then `domains` | `dev` → `uat` → `prod` (`platform` before `domains`) |
| `scripts/**`, `specs/**`, docs, `udp-{gcp,domains}-promote.yml` | none (static checks only) | none |

1. **Develop:** merge feature PRs to `main`; they plan and deploy only the affected `dev` unit (`dev/platform` or `dev/domains`).
2. **Promote stack code (`dev` → `uat` → `prod`):** run **Actions → UDP GCP — Promote Platform Release** (`udp-gcp-vX.Y.Z`) or **UDP Domains — Promote Domains Stack Release** (`udp-domains-vX.Y.Z`) with `promotion=dev-to-uat` (cuts/reuses a tag and opens a 1-line `release.yaml` PR) and then `promotion=uat-to-prod` (reuses the exact `uat` tag).
3. **Onboard & promote domains:** add `infra/envs/dev/domains/<domain>/domain.yaml` via PR (applies `dev/domains` only), then promote via PR to `infra/envs/uat/domains/<domain>/domain.yaml` and `infra/envs/prod/domains/<domain>/domain.yaml` (`prod ⊆ uat ⊆ dev`). A target env deploys the manifest only once **both** its `platform` and `domains` `release.yaml` pin a tag. The `onboard-domain` and `promote-domain` skills automate these PRs.
4. **Rollback:** revert the Promotion PR; the 1-line `release.yaml` revert plans and applies the previous tag for that unit only.

> **Promotion PR checks:** PRs opened with the default `GITHUB_TOKEN` do not trigger `udp-gcp-pr-check.yml` (GitHub anti-recursion rule). Add an optional `UDP_GCP_PROMOTE_TOKEN` repository secret (fine-grained PAT, `contents: write` + `pull-requests: write` on this repo) so Promotion PRs are planned automatically; otherwise close & reopen the PR.
>
> **Local `uat`/`prod` runs:** Terragrunt fetches `${*_git_source}?ref=<tag>` over HTTPS from this private repository—run `gh auth setup-git` once, or export `UDP_GCP_PLATFORM_REPO` with an SSH URL (e.g. `git@github.com:<owner>/<repo>.git`). While `release.yaml` is `"unreleased"`, `uat`/`prod` units cannot be planned (CI skips them).

## Claude Code Skills

Repo-local [Claude Code](https://claude.com/claude-code) skills live in [`.claude/skills/`](../.claude/skills/) at the repository root. Claude loads them automatically when a request matches, or you can run one as `/<skill-name>`. Each skill wraps a stdlib-only script that also works without Claude.

| Skill | Use it to | Script (run directly if you prefer) | Tests |
| :--- | :--- | :--- | :--- |
| [`onboard-domain`](../.claude/skills/onboard-domain/SKILL.md) | Create `infra/envs/dev/domains/<domain>/domain.yaml` from a short prompt and open the onboarding PR | `scaffold_domain.py <project_dir> onboard --domain … --business-function … --owner-group … --description … [--cost-center …] [--raw-retention-days N] [--enable-streaming]`. Field rules are read from `domain.schema.json`, and it refuses to overwrite. | `test_scaffold_domain.sh` |
| [`promote-domain`](../.claude/skills/promote-domain/SKILL.md) | Promote a domain `dev → uat` or `uat → prod` and open the promotion PR | `promote_preflight.py <project_dir> --domain … --to uat\|prod` blocks on a missing or duplicate manifest or an unreleased target `platform`/`domains` stack, and warns about a placeholder `owner_group` or retention changes. Then `scaffold_domain.py <project_dir> promote --domain … --to …` makes a byte-identical copy. | `test_promote_preflight.sh` |

```bash
# Run all skill tests from the repository root
.claude/skills/onboard-domain/scripts/test_scaffold_domain.sh
.claude/skills/promote-domain/scripts/test_promote_preflight.sh
```

## One-Time Org Bootstrap & GitHub Actions Variables

One-time GCP Organization bootstrap (Platform Folder, Seed Project, GCS remote state, Cloud KMS encryption key, keyless WIF, and Org/Folder policies) now lives in **[x-ruiz/platform_gcp_org_bootstrap](https://github.com/x-ruiz/platform_gcp_org_bootstrap)**.

The 7 org-owned GitHub Actions repository variables below are provisioned declaratively by `platform_gcp_org_bootstrap` for the `unified-data-platform` folder, while the 2 platform/environment-owned variables (`UDP_GCP_DEV_PROJECT_ID`, `UDP_GCP_BUDGET_ALERT_EMAIL`) belong to this repository:

| Variable | Owner | Source |
| :--- | :--- | :--- |
| `UDP_GCP_WIF_PROVIDER` | Org Bootstrap | `platform_gcp_org_bootstrap` (`wif_provider_name`) |
| `UDP_GCP_PLAN_SA` | Org Bootstrap | `platform_gcp_org_bootstrap` (`folder_ci_identities["unified-data-platform"].plan_service_account_email`) |
| `UDP_GCP_APPLY_SA` | Org Bootstrap | `platform_gcp_org_bootstrap` (`folder_ci_identities["unified-data-platform"].apply_service_account_email`) |
| `UDP_GCP_STATE_BUCKET` | Org Bootstrap | `platform_gcp_org_bootstrap` (`state_bucket_name`) |
| `UDP_GCP_STATE_KMS_KEY_ID` | Org Bootstrap | `platform_gcp_org_bootstrap` (`kms_key_id`) |
| `UDP_GCP_PLATFORM_FOLDER_ID` | Org Bootstrap | `platform_gcp_org_bootstrap` (`folder_ids["unified-data-platform"]`) |
| `UDP_GCP_BILLING_ACCOUNT_ID` | Org Bootstrap | `platform_gcp_org_bootstrap` (`billing_account_id`) |
| `UDP_GCP_DEV_PROJECT_ID` | Platform Repo | Globally unique `dev` project ID prefix (e.g., `udp-dev-<suffix>`) |
| `UDP_GCP_BUDGET_ALERT_EMAIL` | Platform Repo | Email address for environment billing budget alerts |

## Graduating to a Standalone Repository

`platform_unified_data_gcp/` has zero relative imports outside its directory. To promote it to its own repository:

1. Extract the subtree into a new repository:
   ```bash
   git subtree split --prefix=platform_unified_data_gcp -b graduate-udp-gcp
   ```
2. Copy `.github/workflows/udp-gcp-*.yml` and `.github/workflows/udp-domains-*.yml` into the new repository's `.github/workflows/` and set `PROJECT_DIR: "."` (and update path filters to `infra/**`). `UDP_GCP_PLATFORM_REPO` is derived from `github.repository` in CI, and `root.hcl` derives both `infra/stacks/platform` and `infra/stacks/domains` subpaths from the Git root, so tagged sources follow automatically. Push existing `udp-gcp-v*` and `udp-domains-v*` tags to the new repository so `release.yaml` pins keep resolving. Also copy `.claude/skills/{onboard,promote}-domain/` into the new repository's `.claude/skills/` and replace the `platform_unified_data_gcp` project-dir argument in their `SKILL.md` commands with `.`. The scripts take the project dir as an argument, so they need no code changes.
3. Update `folders["unified-data-platform"].ci.github_repository` in [`platform_gcp_org_bootstrap`](https://github.com/x-ruiz/platform_gcp_org_bootstrap) and apply to re-bind WIF and sync the 7 org-owned GitHub Actions variables to the new repository.

## Changelog

| Date | Change | Scope / Details |
| :--- | :--- | :--- |
| `2026-11-28` | **`promote-domain` Claude Code skill & skills docs** | Added `.claude/skills/promote-domain/`, which promotes a domain `dev → uat → prod` through a stdlib `promote_preflight.py`. It blocks on a missing or duplicate manifest or an unreleased target `platform`/`domains` stack (the `domains` unit needs `platform` outputs), and warns about a placeholder `owner_group` or retention changes. The copy reuses `onboard-domain`'s `scaffold_domain.py promote`, and 10 regression tests are included. Added a [Claude Code Skills](#claude-code-skills) section and pointed `onboard-domain` to the new skill for promotion. |
| `2026-11-28` | **First domain onboarded (`financial_market_data`) & TC-003 seed check fix** | Onboarded `financial_market_data` in `dev` (streaming flag on, placeholder owner `tbd@example.com`). Fixed `test_validate_domain_manifests.sh`: before, it required **zero** live manifests, which blocked every real onboarding. It now flags only *seed* manifests, meaning test fixture domains (`football`, `player_ops`) placed in a live env, as Spec 05 TC-003 intends, and has a regression check. |
| `2026-11-28` | **Root stacks grouped under `infra/stacks/`** | Moved `infra/platform/` → `infra/stacks/platform/` and `infra/domains/` → `infra/stacks/domains/` (lockfiles included). Repointed the `dev` Terragrunt sources, the `root.hcl` tagged Git subpaths, change-detection routing, the CI/apply/promote workflows, the domain manifest validator and the `onboard-domain` skill. Updated the layout and routing in Specs 01–05; `infra/modules/` stays forbidden (Spec 01 TC-002). No state key or resource changes; no stack tags existed yet, so no release references the old paths. |
| `2026-11-28` | **`onboard-domain` Claude Code skill** | Added `.claude/skills/onboard-domain/`: a schema-driven, stdlib-only `scaffold_domain.py` that generates `infra/envs/dev/domains/<domain>/domain.yaml` from prompts (field rules read from `domain.schema.json`; refuses overwrites), plus `promote` for byte-identical `dev` → `uat` → `prod` copies that can't skip an env. Includes regression tests in `test_scaffold_domain.sh`. No Spec 05 contract change. |
| `2026-11-28` | **Domain manifest schema, sibling env units, Bronze storage stack & CI/CD parity** | Completed Spec 05 by adding `infra/domains/` (`domain.schema.json`, CFF `//modules/gcs` per-domain buckets with prefix lifecycle rules & Spec 04 SA bucket IAM, `{}` unpromoted support, multi-platform lockfile, mocked tests), restructuring `infra/envs/<env>/` into sibling `platform/` (preserving `envs/<env>` state) and `domains/` (`envs/<env>/domains` state) units, adding `prod ⊆ uat ⊆ dev` manifest validation, unit-scoped `udp-gcp-{pr-check,apply}.yml` routing, and `.github/workflows/udp-domains-promote.yml` (`udp-domains-vX.Y.Z`). |
| `2026-11-28` | **BigLake Bronze catalog, BigQuery connection & Spec 04 outputs** | Completed Spec 04 by adding `google_biglake_iceberg_catalog.bronze` (`CATALOG_TYPE_BIGLAKE`, vended credentials, `PREVENT`), regional `google_bigquery_connection.bronze`, validated `catalog_name`/`catalog_deletion_policy` inputs, all 8 §4.4 outputs, and offline mocked tests (TC-004–TC-006); marked Spec 04 `Implemented` and clarified `bigquery_connection_id` format. |
| `2026-11-28` | **Split provider quota model & additive `extra_platform_apis` input** | Added a seed-billed `google.project_factory` provider alias (`user_project_override = false`) for `module.project`, `google_project_service.platform_apis`, and `module.budget` while keeping env-billed `user_project_override = true` for workload resources (Spec 01 §4.6, Spec 02 §4.2), added validated `extra_platform_apis` for per-env API additions, enforced split-provider checks in CI `terragrunt render`, and passed `GITHUB_TOKEN` to CI `tflint --init`. |
