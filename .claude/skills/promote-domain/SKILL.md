---
name: promote-domain
description: Promote an onboarded data domain's `domain.yaml` in platform_unified_data_gcp from dev → uat or uat → prod (Spec 05), with preflight checks that the target env can actually deploy it. Use when the user says "promote <domain>", "move <domain> to uat/prod", "release <domain> to prod", or asks what's needed to get a domain into uat or prod. For creating a new domain, use the `onboard-domain` skill instead.
---

# Promote a domain

Copies `infra/envs/<source>/domains/<domain>/domain.yaml` **byte-for-byte** into the next env (`dev → uat`, `uat → prod`). When the PR merges, `udp-gcp-apply.yml` applies `(<target>, domains)` from the domains stack tag pinned in that env's `release.yaml` and creates `udp-<target>-<slug>-<suffix>`. Promotion order is `prod ⊆ uat ⊆ dev`: envs can't be skipped. Never edit or hand-copy the manifest; always use the scripts below.

All paths are relative to the repo root. `PROJECT=platform_unified_data_gcp`.

## 1. Preflight

```bash
python3 .claude/skills/promote-domain/scripts/promote_preflight.py platform_unified_data_gcp --domain <domain> --to <uat|prod>
```

It exits `1` with a `BLOCKER:` line for each problem, `0` when ready, and may also print `WARN:` lines. Show the user every line, then deal with the blockers:

| Blocker | What to do |
|---|---|
| Not in the source env / already in the target | Promote in order (dev → uat → prod), or stop: it's already there. |
| `owner_group` is a placeholder (e.g. `tbd@example.com`) | Ask the user for the real owner email. Update the **source** env manifest's `owner_group` in a separate change first, because promotion copies it unchanged. That's a small edit to an existing manifest, not a re-onboard. Mention that the repo is public. |
| `<target>/platform/release.yaml` or `<target>/domains/release.yaml` is `"unreleased"` | The target env's project or domains stack isn't deployed, so the manifest would sit unused (CI skips unreleased units). The `domains` unit reads `platform` outputs, so **both** must be released. Offer to dispatch the release workflows, but only after the user confirms (each opens a `release.yaml` PR they must review and merge): `gh workflow run udp-gcp-promote.yml --ref main -f promotion=<dev-to-uat\|uat-to-prod> -f bump=minor`, then the same with `udp-domains-promote.yml`. Release platform before domains. If the repo has no `UDP_GCP_PROMOTE_TOKEN` secret, those PRs won't trigger CI until they're closed and reopened. Rerun the preflight after both are merged and applied. |

Explain the `WARN:` lines rather than acting on them. Usually that's retention: an unpinned manifest picks up the target env default (uat 90d, prod 365d), and a pinned one carries its value into every env. If the user wants a different value, change it in the source env first, like the owner.

## 2. Copy the manifest

```bash
python3 .claude/skills/onboard-domain/scripts/scaffold_domain.py platform_unified_data_gcp promote --domain <domain> --to <uat|prod>
python3 platform_unified_data_gcp/scripts/validate_domain_manifests.py platform_unified_data_gcp
```

The first command refuses to skip an env or overwrite a file. The second is CI's gate: parity, progression and JSON Schema. If neither `check-jsonschema` nor `uvx` is installed, add `--skip-jsonschema` and tell the user CI will run the schema check.

## 3. Ship it

Ask before creating the branch, committing or opening the PR. In this repo, follow the `spec-driven-implementation` workflow (PR, watch, notify) and the `github-bot-identity` skill for GitHub writes.

1. Branch from up-to-date `main`: `promote/domain-<domain>-<target>`.
2. Commit only the new manifest: `feat(udp-gcp): promote <domain> domain to <target>`.
3. PR against `main`. In the body, give the source and target envs, the release tags pinned in `<target>/{platform,domains}/release.yaml`, the expected bucket `udp-<target>-<domain with _ → ->-<target project suffix>`, the effective retention, and the preflight output.
4. When CI posts the `<target>/domains` plan, confirm it adds exactly one bucket and two bucket IAM members, and changes nothing else. After merge, confirm the apply job for `<target>/domains` succeeded.

## Rollback

Revert the promotion PR. The apply then plans the bucket's deletion, which fails if the bucket holds objects (`force_destroy = false`). Tell the user that's deliberate protection for Bronze data and that the bucket must be emptied first.
