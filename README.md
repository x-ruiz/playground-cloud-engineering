# Playground: Cloud Engineering

Incubator monorepo for prototyping cloud infrastructure-as-code, GitOps patterns, and platform foundations before graduating mature projects into their own standalone repositories.

## Repository Layout

```text
playground-cloud-engineering/
├── .claude/
│   └── skills/                        # Repo-local Claude Code skills (see "Claude Code Skills" below)
│       ├── onboard-domain/            # Generate a dev domain.yaml + onboarding PR (no hand-written YAML)
│       └── promote-domain/            # Preflight + dispatch domain manifest promotion (dev -> uat -> prod)
├── .github/
│   └── workflows/
│       ├── udp-gcp-pr-check.yml       # PR static checks, mocked tests, and read-only unit-scoped plans
│       ├── udp-gcp-apply.yml          # Serialized main-branch apply (dev auto; uat/prod from tagged releases)
│       ├── udp-gcp-promote.yml        # Platform stack tag promotion (udp-gcp-vX.Y.Z)
│       ├── udp-domains-promote.yml    # Domains stack tag promotion (udp-domains-vX.Y.Z)
│       └── udp-domain-manifest-promote.yml # One domain's domain.yaml promotion PR (Spec 06)
├── platform_unified_data_gcp/         # OpenTofu + Terragrunt + GCP Unified Data Platform foundation
│   ├── README.md
│   ├── specs/                         # Specs 01-06 (platform, CI/CD, lakehouse, lakehouse platform, domain Bronze, manifest promotion)
│   ├── scripts/                       # CI change detection, domain manifest validation & offline tests
│   └── infra/
│       ├── stacks/                    # Independently released OpenTofu root stacks
│       │   ├── platform/              # Project-level & shared resources (tag-pinned public modules)
│       │   └── domains/               # Per-domain Bronze buckets + domain.schema.json
│       └── envs/                      # Thin DRY Terragrunt wrappers (root.hcl + dev / uat / prod x platform / domains)
└── README.md
```

## Projects

| Project | Cloud | IaC Stack | Docs | Description |
| :--- | :--- | :--- | :--- | :--- |
| [platform_unified_data_gcp](./platform_unified_data_gcp/README.md) | GCP | OpenTofu + Terragrunt + GitHub Actions (WIF) | [Spec 01](./platform_unified_data_gcp/specs/01_platform_module_setup.md) · [Spec 02](./platform_unified_data_gcp/specs/02_github_actions_cicd.md) · [Spec 03](./platform_unified_data_gcp/specs/03_data_lakehouse_architecture.md) | Tag-pinned Cloud Foundation Fabric platform composition and DRY Terragrunt `dev`/`uat`/`prod` wrappers (consumes Org/Folder foundation from [`platform_gcp_org_bootstrap`](https://github.com/x-ruiz/platform_gcp_org_bootstrap)). |

## Claude Code Skills

Repo-local skills in [`.claude/skills/`](./.claude/skills/) are picked up automatically by [Claude Code](https://claude.com/claude-code) in this repository (or run them as `/<skill-name>`):

| Skill | Project | What it does |
| :--- | :--- | :--- |
| [`onboard-domain`](./.claude/skills/onboard-domain/SKILL.md) | `platform_unified_data_gcp` | Turns a short description of a new data domain into a schema-validated `infra/envs/dev/domains/<domain>/domain.yaml` and opens the onboarding PR. |
| [`promote-domain`](./.claude/skills/promote-domain/SKILL.md) | `platform_unified_data_gcp` | Runs the shared preflight (target `platform` + `domains` stacks released, manifest not already in sync), then dispatches `udp-domain-manifest-promote.yml` to open the `dev → uat → prod` promotion PR and verifies its plan and apply. |

Details and the underlying scripts: [platform_unified_data_gcp README → Claude Code Skills](./platform_unified_data_gcp/README.md#claude-code-skills).

## Graduated Projects

| Project | Standalone Repository | Graduated | Notes |
| :--- | :--- | :--- | :--- |
| `platform_unified_data_gcp/infra/bootstrap` | [x-ruiz/platform_gcp_org_bootstrap](https://github.com/x-ruiz/platform_gcp_org_bootstrap) | 2026-11-25 | Generalized GCP Org bootstrap: Seed project, Cloud KMS-encrypted state, multi-folder & Org Policies, and per-folder keyless GitHub Actions WIF. |

## Graduation Convention

Each project directory is strictly self-contained (zero cross-project relative imports) so it can be extracted into a dedicated repository via `git subtree split` alongside its path-scoped workflows in `.github/workflows/`.
