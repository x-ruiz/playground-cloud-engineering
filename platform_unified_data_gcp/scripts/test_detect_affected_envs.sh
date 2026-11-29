#!/usr/bin/env bash
set -euo pipefail

# Offline unit tests for scripts/detect_affected_envs.sh (Spec 02 REQ-03 & Spec 05 REQ-03).
# Builds throwaway project trees in a temp dir; zero network, Git, or GCP calls.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DETECT="${SCRIPT_DIR}/detect_affected_envs.sh"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

PD="platform_unified_data_gcp"
failures=0

setup_tree() {
  local uat_plat="$1" prod_plat="$2" uat_dom="$3" prod_dom="$4"
  rm -rf "${TMP_ROOT:?}/${PD}"
  mkdir -p "${TMP_ROOT}/${PD}/infra/envs/uat/platform" \
           "${TMP_ROOT}/${PD}/infra/envs/prod/platform" \
           "${TMP_ROOT}/${PD}/infra/envs/uat/domains" \
           "${TMP_ROOT}/${PD}/infra/envs/prod/domains"
  printf '# Managed by promote\nplatform_version: "%s"\n' "$uat_plat"  > "${TMP_ROOT}/${PD}/infra/envs/uat/platform/release.yaml"
  printf '# Managed by promote\nplatform_version: "%s"\n' "$prod_plat" > "${TMP_ROOT}/${PD}/infra/envs/prod/platform/release.yaml"
  printf '# Managed by promote\ndomains_version: "%s"\n'  "$uat_dom"   > "${TMP_ROOT}/${PD}/infra/envs/uat/domains/release.yaml"
  printf '# Managed by promote\ndomains_version: "%s"\n'  "$prod_dom"  > "${TMP_ROOT}/${PD}/infra/envs/prod/domains/release.yaml"
}

expect() {
  local name="$1" expected="$2" input="$3"
  shift 3
  local actual
  actual="$(cd "$TMP_ROOT" && printf '%b' "$input" | bash "$DETECT" "$@" "$PD" 2>/dev/null)"
  if [[ "$actual" == "$expected" ]]; then
    echo "PASS: ${name}"
  else
    echo "FAIL: ${name} (expected ${expected}, got ${actual})" >&2
    failures=$((failures + 1))
  fi
}

expect_failure() {
  local name="$1"
  if (cd "$TMP_ROOT" && printf '' | bash "$DETECT" "$PD" >/dev/null 2>&1); then
    echo "FAIL: ${name} (expected non-zero exit)" >&2
    failures=$((failures + 1))
  else
    echo "PASS: ${name}"
  fi
}

# --- Day 0: all uat & prod units unreleased ---
setup_tree "unreleased" "unreleased" "unreleased" "unreleased"
expect "platform change -> dev/platform only" '[{"env":"dev","unit":"platform"}]' "${PD}/infra/stacks/platform/main.tf\n"
expect "platform module-versions -> dev/platform only" '[{"env":"dev","unit":"platform"}]' "${PD}/infra/stacks/platform/module-versions.yaml\n"
expect "domains stack change -> dev/domains only" '[{"env":"dev","unit":"domains"}]' "${PD}/infra/stacks/domains/main.tf\n"
expect "dev domain.yaml onboard -> dev/domains only (never platform)" '[{"env":"dev","unit":"domains"}]' "${PD}/infra/envs/dev/domains/football/domain.yaml\n"
expect "root.hcl on day 0 -> dev/platform then dev/domains" '[{"env":"dev","unit":"platform"},{"env":"dev","unit":"domains"}]' "${PD}/infra/envs/root.hcl\n"
expect "unreleased uat/platform edit -> skipped" '[]' "${PD}/infra/envs/uat/platform/terragrunt.hcl\n"
expect "unreleased uat/domains edit -> skipped" '[]' "${PD}/infra/envs/uat/domains/football/domain.yaml\n"
expect "scripts/specs/docs only -> none" '[]' "${PD}/scripts/detect_affected_envs.sh\n${PD}/specs/05_domain_bronze_layer.md\n${PD}/README.md\n"
expect "apply workflow change -> dev/platform + dev/domains" '[{"env":"dev","unit":"platform"},{"env":"dev","unit":"domains"}]' ".github/workflows/udp-gcp-apply.yml\n"
expect "pr-check workflow change -> dev/platform + dev/domains" '[{"env":"dev","unit":"platform"},{"env":"dev","unit":"domains"}]' ".github/workflows/udp-gcp-pr-check.yml\n"
expect "stack promote workflow change -> none" '[]' ".github/workflows/udp-promote.yml\n"
expect "manifest promote workflow change -> none" '[]' ".github/workflows/udp-domain-manifest-promote.yml\n"
expect "unrelated repo path -> none" '[]' "other_project/main.tf\n"
expect "--all on day 0 -> dev/platform + dev/domains" '[{"env":"dev","unit":"platform"},{"env":"dev","unit":"domains"}]' "" --all

# --- Independent release gating: uat/platform released, uat/domains unreleased ---
setup_tree "udp-gcp-v0.1.0" "unreleased" "unreleased" "unreleased"
expect "uat/platform promotion -> uat/platform only" '[{"env":"uat","unit":"platform"}]' "${PD}/infra/envs/uat/platform/release.yaml\n"
expect "uat/domains still unreleased -> skipped" '[]' "${PD}/infra/envs/uat/domains/football/domain.yaml\n"
expect "root.hcl -> dev/{platform,domains} + uat/platform" '[{"env":"dev","unit":"platform"},{"env":"dev","unit":"domains"},{"env":"uat","unit":"platform"}]' "${PD}/infra/envs/root.hcl\n"

# --- All units released ---
setup_tree "udp-gcp-v0.2.0" "udp-gcp-v0.1.0" "udp-domains-v0.2.0" "udp-domains-v0.1.0"
expect "uat/domains manifest promotion -> uat/domains only" '[{"env":"uat","unit":"domains"}]' "${PD}/infra/envs/uat/domains/football/domain.yaml\n"
expect "prod/domains release bump -> prod/domains only" '[{"env":"prod","unit":"domains"}]' "${PD}/infra/envs/prod/domains/release.yaml\n"
expect "prod/platform config edit -> prod/platform only (TC-007)" '[{"env":"prod","unit":"platform"}]' "${PD}/infra/envs/prod/platform/terragrunt.hcl\n"
expect "mixed prod/domains + dev/platform -> ordered dev/platform, prod/domains" '[{"env":"dev","unit":"platform"},{"env":"prod","unit":"domains"}]' "${PD}/infra/envs/prod/domains/football/domain.yaml\n${PD}/infra/stacks/platform/main.tf\n"
expect "root.hcl -> all 6 ordered platform-before-domains per env" '[{"env":"dev","unit":"platform"},{"env":"dev","unit":"domains"},{"env":"uat","unit":"platform"},{"env":"uat","unit":"domains"},{"env":"prod","unit":"platform"},{"env":"prod","unit":"domains"}]' "${PD}/infra/envs/root.hcl\n"
expect "--all -> all 6 units ordered" '[{"env":"dev","unit":"platform"},{"env":"dev","unit":"domains"},{"env":"uat","unit":"platform"},{"env":"uat","unit":"domains"},{"env":"prod","unit":"platform"},{"env":"prod","unit":"domains"}]' "" --all

# --- graduation layout (PROJECT_DIR=".") ---
mkdir -p "${TMP_ROOT}/grad/infra/envs/uat/platform" \
         "${TMP_ROOT}/grad/infra/envs/prod/platform" \
         "${TMP_ROOT}/grad/infra/envs/uat/domains" \
         "${TMP_ROOT}/grad/infra/envs/prod/domains"
printf 'platform_version: "udp-gcp-v1.0.0"\n'     > "${TMP_ROOT}/grad/infra/envs/uat/platform/release.yaml"
printf 'platform_version: "unreleased"\n'         > "${TMP_ROOT}/grad/infra/envs/prod/platform/release.yaml"
printf 'domains_version: "udp-domains-v1.0.0"\n'  > "${TMP_ROOT}/grad/infra/envs/uat/domains/release.yaml"
printf 'domains_version: "unreleased"\n'          > "${TMP_ROOT}/grad/infra/envs/prod/domains/release.yaml"
actual="$(cd "${TMP_ROOT}/grad" && printf 'infra/envs/uat/domains/football/domain.yaml\ninfra/stacks/platform/main.tf\n' | bash "$DETECT" . 2>/dev/null)"
if [[ "$actual" == '[{"env":"dev","unit":"platform"},{"env":"uat","unit":"domains"}]' ]]; then
  echo "PASS: graduated layout (PROJECT_DIR=.)"
else
  echo "FAIL: graduated layout (got ${actual})" >&2
  failures=$((failures + 1))
fi

# --- fail-closed schema guards ---
setup_tree "main" "unreleased" "unreleased" "unreleased"
expect_failure "floating ref in platform release.yaml fails closed"
setup_tree "unreleased" "unreleased" "main" "unreleased"
expect_failure "floating ref in domains release.yaml fails closed"
setup_tree "unreleased" "unreleased" "udp-gcp-v0.1.0" "unreleased"
expect_failure "wrong tag prefix in domains release.yaml fails closed"
setup_tree "unreleased" "unreleased" "unreleased" "unreleased"
rm "${TMP_ROOT}/${PD}/infra/envs/prod/domains/release.yaml"
expect_failure "missing domains release.yaml fails closed"

if [[ $failures -gt 0 ]]; then
  echo "${failures} detect_affected_envs test(s) failed." >&2
  exit 1
fi
echo "All detect_affected_envs tests passed."
