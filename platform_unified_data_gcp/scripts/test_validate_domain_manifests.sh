#!/usr/bin/env bash
set -euo pipefail

# Offline unit tests for domain.schema.json & scripts/validate_domain_manifests.py (Spec 05 TC-003).
# Verifies valid/invalid schema fixtures, prod <= uat <= dev progression, directory parity,
# and zero seed (test fixture) domains under live infra/envs/.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
VALIDATOR="${SCRIPT_DIR}/validate_domain_manifests.py"
SCHEMA="${PROJECT_DIR}/infra/stacks/domains/domain.schema.json"
FIXTURES="${PROJECT_DIR}/infra/stacks/domains/tests/fixtures"

if command -v check-jsonschema >/dev/null 2>&1; then
  SCHEMA_CMD=(check-jsonschema)
elif command -v uvx >/dev/null 2>&1; then
  SCHEMA_CMD=(uvx check-jsonschema)
else
  echo "ERROR: neither check-jsonschema nor uvx found in PATH." >&2
  exit 1
fi

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

failures=0

pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1" >&2; failures=$((failures + 1)); }

# 1. Valid fixtures must pass check-jsonschema
for f in "${FIXTURES}"/valid/*/domain.yaml; do
  if "${SCHEMA_CMD[@]}" --schemafile "$SCHEMA" "$f" >/dev/null 2>&1; then
    pass "valid fixture passes schema: $(basename "$(dirname "$f")")/domain.yaml"
  else
    fail "valid fixture rejected by schema: $f"
  fi
done

# 2. Invalid fixtures must fail check-jsonschema
for f in "${FIXTURES}"/invalid/*.yaml; do
  if "${SCHEMA_CMD[@]}" --schemafile "$SCHEMA" "$f" >/dev/null 2>&1; then
    fail "invalid fixture unexpectedly passed schema: $(basename "$f")"
  else
    pass "invalid fixture rejected by schema: $(basename "$f")"
  fi
done

# 3. Synthetic progression & parity tests
reset_tree() {
  rm -rf "${TMP_ROOT}/proj"
  mkdir -p "${TMP_ROOT}/proj/infra/envs/dev/domains" \
           "${TMP_ROOT}/proj/infra/envs/uat/domains" \
           "${TMP_ROOT}/proj/infra/envs/prod/domains"
}

copy_fixture() {
  local env="$1" dir="$2" src="$3"
  mkdir -p "${TMP_ROOT}/proj/infra/envs/${env}/domains/${dir}"
  cp "$src" "${TMP_ROOT}/proj/infra/envs/${env}/domains/${dir}/domain.yaml"
}

run_expect_pass() {
  local name="$1"
  if python3 "$VALIDATOR" --schema "$SCHEMA" "${TMP_ROOT}/proj" >/dev/null 2>&1; then
    pass "$name"
  else
    fail "$name (expected exit 0)"
  fi
}

run_expect_fail() {
  local name="$1"
  if python3 "$VALIDATOR" --schema "$SCHEMA" "${TMP_ROOT}/proj" >/dev/null 2>&1; then
    fail "$name (expected non-zero exit)"
  else
    pass "$name"
  fi
}

# Empty envs pass cleanly
reset_tree
run_expect_pass "empty dev/uat/prod passes cleanly"

# dev only passes
reset_tree
copy_fixture dev football "${FIXTURES}/valid/football/domain.yaml"
run_expect_pass "dev-only domain passes progression"

# dev + uat passes
copy_fixture uat football "${FIXTURES}/valid/football/domain.yaml"
run_expect_pass "dev + uat domain passes progression"

# dev + uat + prod passes
copy_fixture prod football "${FIXTURES}/valid/football/domain.yaml"
run_expect_pass "dev + uat + prod domain passes progression"

# uat without dev fails
reset_tree
copy_fixture uat football "${FIXTURES}/valid/football/domain.yaml"
run_expect_fail "uat without dev rejected (progression)"

# prod without uat fails
reset_tree
copy_fixture dev football "${FIXTURES}/valid/football/domain.yaml"
copy_fixture prod football "${FIXTURES}/valid/football/domain.yaml"
run_expect_fail "prod without uat rejected (progression)"

# directory != domain fails
reset_tree
copy_fixture dev wrong_dir "${FIXTURES}/valid/football/domain.yaml"
run_expect_fail "directory != domain rejected (parity)"

# invalid schema inside live env fails
reset_tree
copy_fixture dev football "${FIXTURES}/invalid/unknown_cloud_key.yaml"
run_expect_fail "unknown cloud key in live env rejected"

# 4. Live repo check: zero seed manifests in infra/envs/ (Spec 05 TC-003)
if python3 "$VALIDATOR" "$PROJECT_DIR" >/dev/null 2>&1; then
  pass "live repo passes validate_domain_manifests.py"
else
  fail "live repo failed validate_domain_manifests.py"
fi

# A "seed" manifest is a test fixture domain placed in a live env. Real onboarded domains are allowed.
# Prints "<env>/<domain>" for every seed found under <root>/infra/envs.
find_seeds() {
  local root="$1" fixture name env
  for fixture in "${FIXTURES}"/valid/*/; do
    name="$(basename "$fixture")"
    for env in dev uat prod; do
      if [[ -e "${root}/infra/envs/${env}/domains/${name}/domain.yaml" ]]; then
        echo "${env}/${name}"
      fi
    done
  done
}

live_seeds="$(find_seeds "$PROJECT_DIR")"
if [[ -z "$live_seeds" ]]; then
  pass "zero seed (fixture) manifests in infra/envs/ (TC-003)"
else
  fail "fixture domains found in live infra/envs/ (TC-003): $(echo "$live_seeds" | tr '\n' ' ')"
fi

seed_root="${TMP_ROOT}/seedcheck"
mkdir -p "${seed_root}/infra/envs/uat/domains/football" "${seed_root}/infra/envs/dev/domains/real_domain"
cp "${FIXTURES}/valid/football/domain.yaml" "${seed_root}/infra/envs/uat/domains/football/"
touch "${seed_root}/infra/envs/dev/domains/real_domain/domain.yaml"
if [[ "$(find_seeds "$seed_root")" == "uat/football" ]]; then
  pass "seed detection flags fixture domains and ignores real onboarded domains"
else
  fail "seed detection regression: got '$(find_seeds "$seed_root")', want 'uat/football'"
fi

if [[ $failures -gt 0 ]]; then
  echo "${failures} domain manifest validation test(s) failed." >&2
  exit 1
fi
echo "All domain manifest validation tests passed."
