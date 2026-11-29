# Playground: Cloud Engineering

Incubator monorepo for prototyping cloud infrastructure-as-code, GitOps patterns, and platform foundations before graduating mature projects into their own standalone repositories.

## Repository Layout

```text
playground-cloud-engineering/
├── .gitignore    # Shared IaC/Terragrunt ignore rules for incubated projects
└── README.md
```

New projects start as self-contained top-level directories (with their own `README.md`, `specs/`, and path-scoped `.github/workflows/`).

## Projects

No projects are currently incubating. Both graduated projects are listed below.

## Graduated Projects

| Project | Standalone Repository | Graduated | Notes |
| :--- | :--- | :--- | :--- |
| `platform_unified_data_gcp/infra/bootstrap` | [x-ruiz/platform-gcp-org-bootstrap](https://github.com/x-ruiz/platform-gcp-org-bootstrap) | 2026-11-25 | Generalized GCP Org bootstrap: Seed project, Cloud KMS-encrypted state, multi-folder & Org Policies, and per-folder keyless GitHub Actions WIF. |
| `platform_unified_data_gcp` | [x-ruiz/platform-unified-data](https://github.com/x-ruiz/platform-unified-data) | 2026-11-29 | GCP unified data platform: platform + domains stacks, tag-promoted `dev` → `uat` → `prod` GitOps, per-domain Bronze lakehouse storage, Specs 01–06, and the `onboard-domain` / `promote-domain` Claude Code skills. Graduated with full history; release tags `udp-gcp-v0.1.0` / `udp-domains-v0.1.0` were remapped in the new repo. |

## Graduation Convention

Each project directory is strictly self-contained (zero cross-project relative imports) so it can be extracted into a dedicated repository via `git subtree split` alongside its path-scoped workflows in `.github/workflows/`.
