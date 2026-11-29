---
name: promote-domain
description: Promote an onboarded data domain's `domain.yaml` in platform_unified_data_gcp from dev → uat or uat → prod by dispatching the `udp-domain-manifest-promote.yml` workflow (Spec 06), after a preflight that the target env can deploy it. Also syncs later manifest edits into uat/prod. Use when the user says "promote <domain>", "move <domain> to uat/prod", "release <domain> to prod", "sync <domain> to uat", or asks what's needed to get a domain into uat or prod. For creating a new domain, use the `onboard-domain` skill instead.
---

# Promote a domain

Promotion runs **in CI**, not locally. `udp-domain-manifest-promote.yml` (Spec 06) copies the source env's manifest byte-for-byte into the next env (`dev → uat`, `uat → prod`) and opens or updates one PR per `(domain, env)` on branch `promote/domain-<domain>-<env>`. It creates the target when absent and syncs it when it differs. The `udp-gcp-pr-check.yml` gate rejects any uat/prod manifest that differs from its source env, so **never edit or copy manifests locally**. This skill only checks, explains, dispatches and verifies.

All paths are relative to the repo root.

## 1. Preflight

```bash
python3 platform_unified_data_gcp/scripts/domain_promotion_preflight.py check platform_unified_data_gcp --domain <domain> --to <uat|prod>
```

Run it on up-to-date `main` (`git fetch` first; the workflow checks `main`). It exits `0` with `Ready to create|sync …`, `1` with `BLOCKER:` lines, or `2` on usage errors. Show the user every line, then:

| Blocker | What to do |
|---|---|
| Not in the source env | Promote in order (dev → uat → prod). New domains start with `onboard-domain`. |
| Already identical: nothing to promote | Stop. To change a uat/prod manifest, edit the **dev** manifest via PR first, then promote again. |
| `<target>/platform/release.yaml` or `<target>/domains/release.yaml` is `"unreleased"` | The target env isn't deployed (the `domains` unit reads `platform` outputs), so **both** must be released. Offer to dispatch `udp-promote.yml` with `unit=platform`, then with `unit=domains` (`promotion=dev-to-uat` or `uat-to-prod`, `bump=minor`): `gh workflow run udp-promote.yml --ref main -f unit=<platform|domains> -f promotion=<…> -f bump=minor`. Do this only after the user confirms: each opens a `release.yaml` PR they must review, merge and see applied. Rerun the preflight afterwards. |

`WARN:` lines never block. Explain them: a placeholder `owner_group` (e.g. `tbd@example.com`) is copied unchanged and should be fixed in every env once the real owner is known. An unpinned retention picks up the target env default (uat 90d, prod 365d).

## 2. Dispatch (after the user confirms)

```bash
gh-bot claude workflow run udp-domain-manifest-promote.yml --ref main -f domain=<domain> -f promotion=<dev-to-uat|uat-to-prod>
```

Dispatching needs the `Actions: write` App permission. If `gh-bot` is refused, don't fall back silently (`github-bot-identity` rule 4). Ask whether to dispatch once as the user with plain `gh workflow run …`, or to grant the bot `Actions: write` first. Then find the run (`gh run list --workflow udp-domain-manifest-promote.yml --limit 1`) and wait for it in the background (`gh run watch <id> --exit-status`). If it fails, show the failed step's log; the preflight step prints the same `BLOCKER:` lines as above.

## 3. Verify

1. Get the PR: `gh pr list --head promote/domain-<domain>-<env> --state open`. It should change exactly one file.
2. Without the CI GitHub App (`UDP_GCP_CI_APP_ID` variable unset), PR checks don't start on their own. Tell the user, and offer to close and reopen the PR (as the bot) to trigger them.
3. When `udp-gcp-pr-check.yml` finishes, confirm that the **Domain manifest promotion gate** passed and that the `<env>/domains` plan only adds `udp-<env>-<domain with _ → ->-<suffix>` plus two bucket IAM members on a create (a sync should show only in-place changes). Report any other resource changes before the user merges.
4. Follow the `spec-driven-implementation` review-watch flow (`gh event listen`, notify). Never merge it yourself. After merge, confirm the `Apply <env>/domains` job in `udp-gcp-apply.yml` succeeded.

## Rollback

Revert the promotion PR. The apply then plans the bucket's deletion, which fails while the bucket holds objects (`force_destroy = false`). Tell the user this is deliberate protection for Bronze data. Removing a domain is a manual PR and isn't covered by this skill (Spec 06 Non-Goal).
