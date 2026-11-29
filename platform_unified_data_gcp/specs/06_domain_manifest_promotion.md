# Spec 06: Domain Manifest Promotion Workflow & PR Gate

| Field | Value |
| :--- | :--- |
| **Status** | `Draft (Pending Approval)` |
| **Owner** | Xavier Ruiz |
| **Component** | `.github/workflows/udp-domain-manifest-promote.yml` · `.github/workflows/udp-gcp-pr-check.yml` · `platform_unified_data_gcp/scripts/` · `.claude/skills/promote-domain/` |
| **Stack** | GitHub Actions · Python 3 stdlib · Claude Code skill |
| **Archetype / Tier** | Infrastructure-as-Code & GitOps · Mini-Spec (`6 REQs`, `9 TCs`) |
| **Depends On** | [Spec 02](./02_github_actions_cicd.md), [Spec 03](./03_data_lakehouse_architecture.md), [Spec 05](./05_domain_bronze_layer.md) |

---

## 1. Overview & Design

### TL;DR
Spec 05 promotes `domain.yaml` manifests `dev → uat → prod` through hand-made PRs. Nothing stops a hand-edited uat/prod manifest from drifting away from its source env, and nothing stops a manifest landing in an env whose stacks are still `"unreleased"`, where it silently does nothing. This Mini-Spec adds a dispatch-only workflow that promotes **one domain per run** as a byte-identical copy in a PR, plus a PR-check gate that enforces the same rules on **every** PR, however it was made. The `promote-domain` skill becomes a thin front end that dispatches the workflow.

### Architecture

```mermaid
%%{init: {"theme": "base", "themeCSS": "svg { background-color: #09090B !important; border-radius: 8px; }", "themeVariables": {"darkMode": true, "background": "#09090B", "mainBkg": "#18181B", "textColor": "#F4F4F5", "primaryColor": "#18181B", "primaryTextColor": "#F4F4F5", "primaryBorderColor": "#7C3AED", "lineColor": "#A855F7", "secondaryColor": "#16141F", "tertiaryColor": "#0F0F14", "edgeLabelBackground": "#18181B", "clusterBkg": "#0F0F14", "clusterBorder": "#52525B", "titleColor": "#D8B4FE", "fontFamily": "Inter, ui-sans-serif, system-ui, -apple-system, sans-serif", "fontSize": "13px"}, "flowchart": {"curve": "basis", "nodeSpacing": 42, "rankSpacing": 56, "padding": 14}}}%%
flowchart LR
    Skill(["promote-domain skill\nor Actions UI"]) ==>|"dispatch: domain + promotion"| Wf["udp-domain-manifest-promote.yml\nmain only · zero GCP permissions"]
    Pre{"Shared preflight\nscripts/ · blockers & warnings"}
    Wf -.->|"check"| Pre
    Wf ==>|"byte-identical copy"| PR["Promotion PR\npromote/domain-<domain>-<env>"]
    PR ==>|"pull_request"| Gate["udp-gcp-pr-check.yml\nmanifest gate + <env>/domains plan"]
    Gate -.->|"gate"| Pre
    Gate ==>|"merge"| Apply[("udp-gcp-apply.yml\n<env>/domains unit")]

    classDef core fill:#2E1065,stroke:#A855F7,stroke-width:2px,color:#F5F3FF
    classDef service fill:#18181B,stroke:#7C3AED,stroke-width:1.5px,color:#F4F4F5
    classDef store fill:#09090B,stroke:#C084FC,stroke-width:1.5px,color:#EDE9FE
    classDef external fill:#27272A,stroke:#71717A,stroke-width:1.5px,color:#E4E4E7
    classDef guard fill:#3B0764,stroke:#E879F9,stroke-width:2px,stroke-dasharray:5 3,color:#FAF5FF
    class Wf core
    class PR,Gate service
    class Apply store
    class Skill external
    class Pre guard
```

### Key Design Decisions
- **Separate from stack-tag promotion:** Tags promote stack *code* for all domains at once, while manifests promote one domain's *config*, so each gets its own workflow and review granularity.
- **One preflight, two callers:** The dispatch workflow and the PR gate run the same script, so a hand-made PR can't skip any rule the workflow enforces.
- **Downstream envs are never edited directly:** Every uat/prod manifest change must equal its source env's copy, so edits always flow `dev → uat → prod`.
- **Fail closed, never release:** The workflow never cuts stack tags; an `"unreleased"` target stack stops it with the release workflow to run. Placeholder owners only warn, so domains can move before ownership is settled.

### Done Looks Like
- Dispatching the workflow from `main` opens or updates exactly one PR per `(domain, target env)`, and that PR's `<env>/domains` plan adds only that domain's resources.
- `TC-001`–`TC-009` pass, including the preflight's offline tests in `udp-gcp-pr-check.yml`.

---

## 2. Scope

### In Scope
- A `workflow_dispatch` workflow that creates or syncs one domain's manifest in the next env via PR.
- A stdlib preflight script under `scripts/` with dispatch and PR-gate modes, plus offline tests run in CI.
- A manifest gate step in `udp-gcp-pr-check.yml` that runs on every PR.
- Reworking the `promote-domain` skill to run the preflight and dispatch the workflow instead of copying files.

### Out of Scope (Non-Goals)
- **Removing or demoting domains:** Stays a manual PR; Spec 05's progression check (`prod ⊆ uat ⊆ dev`) still applies.
- **Cutting or promoting stack tags:** Remains `udp-gcp-promote.yml` / `udp-domains-promote.yml` (Specs 02, 05).
- **`CODEOWNERS` and `silver_`/`gold_` datasets:** Moved to Mini-Spec `07` (Spec 03 roadmap).
- **Multi-domain batches and auto-merge:** One domain per run; a human always merges.

---

## 3. Functional Requirements

### Promotion Workflow

| ID | What | Why | How |
| :--- | :--- | :--- | :--- |
| `REQ-01` | Dispatch-only, one-domain promotion | Auditable, reviewable promotion anyone can run without local tooling | `workflow_dispatch` from `main` only with the §4.1 inputs and §4.2 permissions |
| `REQ-02` | Create-or-sync semantics | New domains and later edits use one path, so envs never drift | Copy the source env manifest over the target when absent or different (§4.4); identical fails closed |
| `REQ-03` | One idempotent PR per `(domain, env)` | Re-dispatching never spawns duplicate PRs | Deterministic branch, create-or-update PR with preflight report and diff (§4.3) |

### Shared Preflight & PR Gate

| ID | What | Why | How |
| :--- | :--- | :--- | :--- |
| `REQ-04` | Single shared preflight | One rule set for workflow, CI, and skill | Stdlib script with `check` and `gate` modes (§4.4) applying the §4.5 rules |
| `REQ-05` | Manifest gate on every PR | Hand-made PRs can't bypass parity or release rules | `udp-gcp-pr-check.yml` runs `gate` on changed uat/prod manifests; blockers fail the job, warnings go to the job summary |

### Tooling

| ID | What | Why | How |
| :--- | :--- | :--- | :--- |
| `REQ-06` | Skill as thin dispatcher | Keeps judgment (explaining warnings, ordering releases) in the skill and mechanics in CI | `promote-domain` runs `check`, explains output, offers stack releases with confirmation, dispatches `REQ-01`, verifies plan and apply; it makes no local manifest copies |

---

## 4. Contract & Blueprint

### 4.1 Dispatch Inputs (`udp-domain-manifest-promote.yml`)

| Input | Type | Default | Constraint |
| :--- | :--- | :--- | :--- |
| `domain` | `string` | — | Spec 05 §4.1 `domain` pattern; must exist in the source env |
| `promotion` | `choice` | `dev-to-uat` | `dev-to-uat` or `uat-to-prod` |

### 4.2 Permissions & Concurrency

| Setting | Value | Purpose |
| :--- | :--- | :--- |
| Root `permissions` | `{}` | Least privilege (Spec 02 §4.2) |
| Job permissions | `contents: write`, `pull-requests: write` | Push branch, open/update PR; **no** `id-token`, so no GCP access |
| Token | Optional `UDP_GCP_PROMOTE_TOKEN`, else `GITHUB_TOKEN` | Same anti-recursion behavior as Spec 02 promotion PRs |
| Concurrency group | Per `(domain, promotion)`, no cancel | Serializes repeat dispatches for one target |

### 4.3 Promotion PR Contract

| Element | Value |
| :--- | :--- |
| Branch | `promote/domain-<domain>-<target_env>` (force-updated on re-dispatch) |
| Title | `feat(udp-gcp): promote <domain> domain to <target_env>` |
| Changed files | Exactly one: `infra/envs/<target_env>/domains/<domain>/domain.yaml` |
| Body | Source/target env, create vs. sync, manifest diff, target `platform`/`domains` release pins, full preflight output |

### 4.4 Preflight CLI (`scripts/domain_promotion_preflight.py`)

| Mode | Arguments | Exit Codes |
| :--- | :--- | :--- |
| `check` | `<project_dir> --domain <d> --to uat\|prod` | `0` ready (sync or create) · `1` blocked · `2` usage |
| `gate` | `<project_dir>` + changed paths on stdin | `0` pass · `1` any blocker · `2` usage |

Both modes print one `BLOCKER:` or `WARN:` line per finding; `gate` ignores paths outside `infra/envs/{uat,prod}/domains/*/domain.yaml` and deleted files.

### 4.5 Promotion Rules

| Rule | Severity | Modes |
| :--- | :--- | :--- |
| Source env manifest exists | Blocker | `check`, `gate` |
| Target already byte-identical to source | Blocker ("nothing to promote") | `check` |
| Target differs from source | Blocker | `gate` |
| Target `platform/release.yaml` is `"unreleased"` | Blocker | `check`, `gate` |
| Target `domains/release.yaml` is `"unreleased"` | Blocker | `check`, `gate` |
| `owner_group` is a placeholder (`@example.*`, `tbd@`, …) | Warning | `check`, `gate` |
| Effective raw retention differs from source env | Warning | `check`, `gate` |

---

## 5. Invariants & Failure Modes

### Key Invariants
- **Downstream parity:** Any uat/prod manifest added or changed on `main` is byte-identical to its source env's copy in the same commit.
- **Zero cloud access:** The promotion workflow holds no GCP credentials; the PR's plan and a human merge are the approval gate.
- **No silent manifests:** A uat/prod manifest can't merge unless both of that env's stacks pin a release tag.

### Failure Modes

| Condition | Expected Behavior | Guarantee |
| :--- | :--- | :--- |
| Dispatched from a non-`main` ref | Job fails before checkout of any branch | Zero branch, zero PR |
| Domain missing from source env | `check` blocker; job fails | Zero branch, zero PR |
| Target already identical | `check` blocker ("nothing to promote") | No empty PR |
| Target `platform` or `domains` unreleased | Blocker naming the release workflow to run | Zero branch, zero PR; gate rejects hand-made PRs too |
| Hand-edited uat/prod manifest in a PR | `gate` blocker; PR check fails | Drift never reaches `main` |
| Open PR already exists for the target | Branch force-updated, PR body refreshed | Exactly one PR per `(domain, env)` |
| No `UDP_GCP_PROMOTE_TOKEN` | PR body tells the reviewer to close/reopen to trigger checks | Gate still runs before merge |

---

## 6. Acceptance & Verification (`TC-*`)

| Case | Scenario | Pass Condition |
| :--- | :--- | :--- |
| `TC-001` (`REQ-01`) | Dispatch guards | Off-`main` dispatch fails with zero branch/PR; workflow declares no `id-token` permission. |
| `TC-002` (`REQ-02`, `REQ-03`) | Create in uat | Domain absent in uat (both stacks released) → one PR changing exactly the uat manifest, byte-identical to dev. |
| `TC-003` (`REQ-02`) | Sync an edit | Dev manifest edited after promotion → re-dispatch updates the uat copy; identical re-dispatch fails with "nothing to promote". |
| `TC-004` (`REQ-03`) | Idempotent PR | Second dispatch while the PR is open updates the same branch and PR; no duplicate PR. |
| `TC-005` (`REQ-04`, `REQ-05`) | Unreleased target | Dispatch exits `1` with zero branch/PR, and a hand-made PR adding a uat manifest fails the gate. |
| `TC-006` (`REQ-05`) | Parity gate | PR editing only a uat manifest fails; PR editing dev and uat identically passes. |
| `TC-007` (`REQ-04`) | Warnings never block | Placeholder `owner_group` and retention change produce `WARN:` lines in the PR body/job summary with exit `0`. |
| `TC-008` (`REQ-04`) | Offline preflight tests | Preflight test suite covers every §4.5 rule in both modes and runs in `udp-gcp-pr-check.yml` static checks. |
| `TC-009` (`REQ-06`) | Skill dispatches | `promote-domain` runs `check`, dispatches the workflow only after user confirmation, and writes no manifest files locally. |
