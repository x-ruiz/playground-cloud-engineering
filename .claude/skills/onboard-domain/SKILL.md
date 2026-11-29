---
name: onboard-domain
description: Onboard a new data domain to platform_unified_data_gcp by generating its `domain.yaml` manifest (Spec 05) instead of hand-writing YAML, or promote an existing domain manifest dev → uat → prod. Use when the user says "onboard a domain", "add a domain", "new domain.yaml", "create a bronze bucket for <domain>", or "promote <domain> to uat/prod".
---

# Onboard a domain

Creates `platform_unified_data_gcp/infra/envs/dev/domains/<domain>/domain.yaml`. When it merges, the `dev/domains` Terragrunt unit provisions a hardened Bronze bucket `udp-dev-<slug>-<suffix>`, with `raw/`, `quarantine/` and `iceberg/` prefixes. The contract is in `platform_unified_data_gcp/specs/05_domain_bronze_layer.md` §4.1 and the schema in `platform_unified_data_gcp/infra/stacks/domains/domain.schema.json`. Never write the YAML by hand: always go through `scripts/scaffold_domain.py`, which checks every value against that schema.

All paths below are relative to the repo root. `PROJECT=platform_unified_data_gcp`.

## 1. Gather the fields

| Field | Required | Rule | Default if omitted |
|---|---|---|---|
| `domain` | yes | snake_case, `^[a-z][a-z0-9_]{1,30}[a-z0-9]$` (3–32 chars) | — |
| `business_function` | yes | 3–120 chars | — |
| `owner_group` | yes | group email | — |
| `description` | yes | 10–500 chars, what datasets the domain holds | — |
| `cost_center` | no | lowercase label, `^[a-z][a-z0-9-]{1,61}[a-z0-9]$` | stack default `engineering-playground` |
| `raw_retention_days` | no | 7–3650; applies to `raw/` + `quarantine/` only | env default (dev 30, uat 90, prod 365) |
| `enable_streaming` | no | boolean, consumed by Mini-Spec 10 | `false` |

- Pull whatever you can from the user's request. If you can infer a field, propose a value rather than leaving it blank. For example, derive `domain` from the name they gave ("Player Ops" → `player_ops`) and draft `description` and `business_function` from their wording.
- Ask **once**, in a single message, for any required field you can't infer (usually `owner_group`), and show your proposed values so they can confirm or correct them together. Don't ask about optional fields unless the user brings up retention, billing or streaming. Leave them out so the env defaults apply.
- Check that the domain doesn't already exist: `ls $PROJECT/infra/envs/dev/domains/`.

## 2. Generate the manifest

```bash
python3 .claude/skills/onboard-domain/scripts/scaffold_domain.py platform_unified_data_gcp onboard \
  --domain <domain> \
  --business-function "<text>" \
  --owner-group <email> \
  --description "<text>" \
  [--cost-center <label>] [--raw-retention-days <n>] [--enable-streaming]
```

The script refuses to overwrite and exits non-zero with one `ERROR:` line per bad field. Fix the value with the user and rerun. To preview without writing, put `--dry-run` before the subcommand: `scaffold_domain.py platform_unified_data_gcp --dry-run onboard ...`.

When changing the script itself, run `.claude/skills/onboard-domain/scripts/test_scaffold_domain.sh`.

## 3. Validate

```bash
python3 platform_unified_data_gcp/scripts/validate_domain_manifests.py platform_unified_data_gcp
```

This runs the same gate as CI: directory-to-`domain` parity, `prod ⊆ uat ⊆ dev`, and JSON Schema via `check-jsonschema` or `uvx`. If neither is installed, rerun with `--skip-jsonschema` and tell the user that CI will do the schema check. Show the user the generated file.

## 4. Ship it

Onboarding only takes effect through a PR. `udp-gcp-pr-check.yml` plans `(dev, domains)` and `udp-gcp-apply.yml` applies on merge. Ask the user before doing any of this:

1. Branch from up-to-date `main`: `feat/udp-gcp-onboard-<domain>`.
2. Commit only the new manifest: `feat(udp-gcp): onboard <domain> domain in dev`.
3. Push and open the PR against `main`. If the `github-bot-identity` skill is available, use it so the PR comes from the bot. In the PR body, list the manifest values and the expected bucket name `udp-dev-<domain with _ → ->-<project suffix>`.
4. After CI posts the `dev/domains` plan, confirm it creates exactly one bucket, plus its IAM bindings, and changes nothing else.

## Promoting an existing domain (dev → uat → prod)

Promotion copies the manifest unchanged into the next env. The script refuses to skip an env or overwrite a file:

```bash
python3 .claude/skills/onboard-domain/scripts/scaffold_domain.py platform_unified_data_gcp promote --domain <domain> --to uat   # or --to prod
```

Then run step 3. Ship it the same way on a `promote/domain-<domain>-<env>` branch with commit `feat(udp-gcp): promote <domain> domain to <env>`. The domain is only deployed in uat or prod if that env's `domains/release.yaml` pins a `udp-domains-vX.Y.Z` tag. If it says `"unreleased"`, tell the user they need to run `udp-domains-promote.yml` first.
