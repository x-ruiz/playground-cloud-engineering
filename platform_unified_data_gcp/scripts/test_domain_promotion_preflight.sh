#!/usr/bin/env bash
# Offline tests for scripts/domain_promotion_preflight.py (Spec 06 TC-008).
# Covers every §4.5 rule in both `check` and `gate` modes against throwaway env trees.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PREFLIGHT="${SCRIPT_DIR}/domain_promotion_preflight.py"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

pass=0
fail=0
# run <name> <want_exit> <want_regex|-> <stdin|-> <args...>
run() {
  local name="$1" want="$2" pattern="$3" input="$4"
  shift 4
  local out got=0
  if [[ "${input}" == "-" ]]; then
    out="$(python3 "${PREFLIGHT}" "$@" </dev/null 2>&1)" || got=$?
  else
    out="$(printf '%b' "${input}" | python3 "${PREFLIGHT}" "$@" 2>&1)" || got=$?
  fi
  if [[ "${got}" != "${want}" ]] || { [[ "${pattern}" != "-" ]] && ! grep -qE -- "${pattern}" <<<"${out}"; }; then
    fail=$((fail + 1))
    echo "FAIL: ${name} (exit ${got}, want ${want}; regex /${pattern}/)"
    sed 's/^/    /' <<<"${out}"
  else
    pass=$((pass + 1))
    echo "PASS: ${name}"
  fi
}

# project <dir> <uat_platform> <uat_domains> <prod_platform> <prod_domains>
project() {
  mkdir -p "$1/infra/envs"/{dev,uat,prod}/{platform,domains}
  printf 'platform_version: "%s"\n' "$2" >"$1/infra/envs/uat/platform/release.yaml"
  printf 'domains_version: "%s"\n' "$3" >"$1/infra/envs/uat/domains/release.yaml"
  printf 'platform_version: "%s"\n' "$4" >"$1/infra/envs/prod/platform/release.yaml"
  printf 'domains_version: "%s"\n' "$5" >"$1/infra/envs/prod/domains/release.yaml"
}
# put <project> <env> <domain> <owner> [retention]
put() {
  mkdir -p "$1/infra/envs/$2/domains/$3"
  {
    echo "schema_version: 1"
    echo "domain: $3"
    echo 'business_function: "Analytics"'
    echo "owner_group: $4"
    echo 'description: "Datasets used for testing"'
    if [[ -n "${5:-}" ]]; then printf 'storage:\n  raw_retention_days: %s\n' "$5"; fi
  } >"$1/infra/envs/$2/domains/$3/domain.yaml"
}
U=infra/envs/uat/domains
P=infra/envs/prod/domains

# ---- check mode -------------------------------------------------------------
R="${WORK}/released"
project "$R" udp-gcp-v0.1.0 udp-domains-v0.1.0 udp-gcp-v0.1.0 udp-domains-v0.1.0
put "$R" dev markets owners@corp.io 45
run "check: create when absent" 0 "Ready to create markets: dev -> uat" - check "$R" --domain markets --to uat
run "check: source missing blocks" 1 "BLOCKER: markets is not in uat" - check "$R" --domain markets --to prod
mkdir -p "$R/$U/markets" && cp "$R/infra/envs/dev/domains/markets/domain.yaml" "$R/$U/markets/"
run "check: identical blocks (nothing to promote)" 1 "already identical to dev: nothing to promote" - check "$R" --domain markets --to uat
put "$R" dev markets owners@corp.io 60
run "check: sync when target differs" 0 "Ready to sync markets: dev -> uat" - check "$R" --domain markets --to uat
run "check: pinned retention gives no retention warning" 0 "^Ready" - check "$R" --domain markets --to uat
if python3 "$PREFLIGHT" check "$R" --domain markets --to uat | grep -q "retention"; then
  fail=$((fail + 1)); echo "FAIL: check: pinned retention must not warn"
else
  pass=$((pass + 1)); echo "PASS: check: pinned retention must not warn"
fi
put "$R" dev unpinned owners@corp.io
run "check: unpinned retention warns" 0 "WARN: raw/quarantine retention for unpinned is 30d in dev but 90d in uat" - check "$R" --domain unpinned --to uat
put "$R" dev tbdowner tbd@example.com 30
run "check: placeholder owner only warns" 0 "WARN: owner_group is a placeholder \(tbd@example.com\)" - check "$R" --domain tbdowner --to uat

N="${WORK}/unreleased"
project "$N" unreleased udp-domains-v0.1.0 unreleased unreleased
put "$N" dev markets owners@corp.io 30
run "check: unreleased platform blocks" 1 "BLOCKER: uat/platform/release.yaml is 'unreleased': run udp-promote-stack.yml \(unit=platform, promotion=dev-to-uat\)" - check "$N" --domain markets --to uat
project "$N" udp-gcp-v0.1.0 unreleased unreleased unreleased
run "check: unreleased domains blocks" 1 "BLOCKER: uat/domains/release.yaml is 'unreleased': run udp-promote-stack.yml \(unit=domains, promotion=dev-to-uat\)" - check "$N" --domain markets --to uat
run "check: missing project dir is a usage error" 2 "not found" - check "${WORK}/nope" --domain markets --to uat
run "check: bad --to is a usage error" 2 - - check "$R" --domain markets --to dev

# ---- gate mode --------------------------------------------------------------
G="${WORK}/gate"
project "$G" udp-gcp-v0.1.0 udp-domains-v0.1.0 udp-gcp-v0.1.0 udp-domains-v0.1.0
put "$G" dev markets owners@corp.io 30
put "$G" uat markets owners@corp.io 30
run "gate: identical uat copy passes" 0 "Promotion gate passed for 1" "${U}/markets/domain.yaml\n" gate "$G"
put "$G" uat markets owners@corp.io 99
run "gate: hand-edited uat copy blocks" 1 "BLOCKER: .*uat/domains/markets/domain.yaml differs from" "${U}/markets/domain.yaml\n" gate "$G"
put "$G" uat orphan owners@corp.io 30
run "gate: uat manifest without dev source blocks" 1 "BLOCKER: orphan is not in dev" "${U}/orphan/domain.yaml\n" gate "$G"
rm -r "$G/$U/orphan"
run "gate: deleted manifest ignored" 0 "No added or changed" "${U}/orphan/domain.yaml\n" gate "$G"
run "gate: non-target paths ignored" 0 "No added or changed" "infra/envs/dev/domains/markets/domain.yaml\nREADME.md\n${U}/release.yaml\n" gate "$G"
put "$G" uat markets owners@corp.io 30
run "gate: repo-relative prefixed path handled" 0 "passed for 1" "$G/${U}/markets/domain.yaml\n" gate "$G"
put "$G" dev tbdowner tbd@example.com 30
put "$G" uat tbdowner tbd@example.com 30
run "gate: placeholder owner only warns" 0 "WARN: owner_group is a placeholder" "${U}/tbdowner/domain.yaml\n" gate "$G"
mkdir -p "$G/$P/markets" && cp "$G/$U/markets/domain.yaml" "$G/$P/markets/"
run "gate: prod copy compared against uat" 0 "passed for 1" "${P}/markets/domain.yaml\n" gate "$G"
project "$G" udp-gcp-v0.1.0 udp-domains-v0.1.0 udp-gcp-v0.1.0 unreleased
run "gate: unreleased prod domains blocks" 1 "BLOCKER: prod/domains/release.yaml is 'unreleased'" "${P}/markets/domain.yaml\n" gate "$G"
run "gate: one blocked manifest fails the whole gate" 1 "Promotion gate FAILED" "${U}/markets/domain.yaml\n${P}/markets/domain.yaml\n" gate "$G"

echo "domain_promotion_preflight tests: ${pass} passed, ${fail} failed"
[[ "${fail}" -eq 0 ]]
