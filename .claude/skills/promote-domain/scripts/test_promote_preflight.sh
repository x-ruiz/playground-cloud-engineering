#!/usr/bin/env bash
# Regression tests for promote_preflight.py against throwaway env trees.
# Usage: .claude/skills/promote-domain/scripts/test_promote_preflight.sh
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PREFLIGHT="${SCRIPT_DIR}/promote_preflight.py"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

pass=0
fail=0
check() { # check <name> <want_exit> <want_grep|-> <project> <args...>
  local name="$1" want="$2" pattern="$3" project="$4"
  shift 4
  local out got=0
  out="$(python3 "${PREFLIGHT}" "${project}" "$@" 2>&1)" || got=$?
  if [[ "${got}" != "${want}" ]]; then
    fail=$((fail + 1)); echo "FAIL: ${name} (exit ${got}, want ${want})"; echo "${out}" | sed 's/^/    /'; return
  fi
  if [[ "${pattern}" != "-" ]] && ! grep -qE "${pattern}" <<<"${out}"; then
    fail=$((fail + 1)); echo "FAIL: ${name} (output missing /${pattern}/)"; echo "${out}" | sed 's/^/    /'; return
  fi
  pass=$((pass + 1))
}

# make_project <dir> <uat_platform_pin> <uat_domains_pin> <prod_platform_pin> <prod_domains_pin>
make_project() {
  local p="$1"
  mkdir -p "${p}/infra/envs"/{dev,uat,prod}/{platform,domains}
  printf 'platform_version: "%s"\n' "$2" >"${p}/infra/envs/uat/platform/release.yaml"
  printf 'domains_version: "%s"\n' "$3" >"${p}/infra/envs/uat/domains/release.yaml"
  printf 'platform_version: "%s"\n' "$4" >"${p}/infra/envs/prod/platform/release.yaml"
  printf 'domains_version: "%s"\n' "$5" >"${p}/infra/envs/prod/domains/release.yaml"
}
# add_domain <project> <env> <domain> <owner> [retention]
add_domain() {
  local d="$1/infra/envs/$2/domains/$3"
  mkdir -p "${d}"
  {
    echo "schema_version: 1"
    echo "domain: $3"
    echo 'business_function: "Analytics"'
    echo "owner_group: $4"
    echo 'description: "Some datasets for testing"'
    if [[ -n "${5:-}" ]]; then printf 'storage:\n  raw_retention_days: %s\n' "$5"; fi
  } >"${d}/domain.yaml"
}

R="${WORK}/released"
make_project "${R}" udp-gcp-v0.1.0 udp-domains-v0.1.0 udp-gcp-v0.1.0 udp-domains-v0.1.0
add_domain "${R}" dev markets owners@corp.io
check "ready dev->uat with retention warning" 0 "WARN: raw/quarantine retention goes from 30d .* to 90d" "${R}" --domain markets --to uat
check "missing in uat blocks prod" 1 "BLOCKER: markets is not in uat" "${R}" --domain markets --to prod
add_domain "${R}" uat markets owners@corp.io
check "already in uat blocks" 1 "BLOCKER: markets is already in uat" "${R}" --domain markets --to uat
check "ready uat->prod" 0 "Ready to promote markets: uat -> prod" "${R}" --domain markets --to prod
add_domain "${R}" dev pinned owners@corp.io 45
check "pinned retention warns about carry-over" 0 "retention is pinned to 45d, so uat also gets 45d" "${R}" --domain pinned --to uat
add_domain "${R}" dev placeholder tbd@example.com
check "placeholder owner only warns" 0 "WARN: owner_group is a placeholder \(tbd@example.com\); it is copied unchanged into uat" "${R}" --domain placeholder --to uat

U="${WORK}/unreleased"
make_project "${U}" unreleased unreleased unreleased unreleased
add_domain "${U}" dev markets owners@corp.io
check "unreleased uat platform blocks" 1 "BLOCKER: uat/platform/release.yaml is 'unreleased': run udp-gcp-promote.yml \(promotion=dev-to-uat\)" "${U}" --domain markets --to uat
check "unreleased uat domains blocks" 1 "BLOCKER: uat/domains/release.yaml is 'unreleased': run udp-domains-promote.yml" "${U}" --domain markets --to uat

P="${WORK}/partial"
make_project "${P}" udp-gcp-v0.1.0 unreleased unreleased unreleased
add_domain "${P}" dev markets owners@corp.io
check "only domains stack unreleased" 1 "uat/domains/release.yaml is 'unreleased'" "${P}" --domain markets --to uat
check "bad project dir is a usage error" 2 "not found" "${WORK}/nope" --domain markets --to uat

echo "promote_preflight tests: ${pass} passed, ${fail} failed"
[[ "${fail}" -eq 0 ]]
