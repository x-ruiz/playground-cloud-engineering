#!/usr/bin/env bash
# Regression tests for scaffold_domain.py against a throwaway copy of platform_unified_data_gcp.
# Usage: .claude/skills/onboard-domain/scripts/test_scaffold_domain.sh [path/to/platform_unified_data_gcp]
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../../../.." && pwd)"
PROJECT_DIR="${1:-${REPO_ROOT}/platform_unified_data_gcp}"
SCAFFOLD="${SCRIPT_DIR}/scaffold_domain.py"

WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
mkdir -p "${WORK}/p/infra/envs"/{dev,uat,prod}/domains "${WORK}/p/infra/stacks/domains"
cp "${PROJECT_DIR}/infra/stacks/domains/domain.schema.json" "${WORK}/p/infra/stacks/domains/"
P="${WORK}/p"

pass=0
fail=0
expect() { # expect <0|1> <name> <cmd...>
  local want="$1" name="$2"
  shift 2
  local got=0
  "$@" >/dev/null 2>&1 || got=1
  if [[ "${got}" == "${want}" ]]; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: ${name}"; fi
}

onboard() { python3 "${SCAFFOLD}" "${P}" onboard "$@"; }
promote() { python3 "${SCAFFOLD}" "${P}" promote "$@"; }
REQ=(--business-function "Sports analytics" --owner-group owners@example.com --description "Matches and player statistics")

expect 1 "rejects bad domain name" onboard --domain Bad-Name "${REQ[@]}"
expect 1 "rejects bad owner_group" onboard --domain football --business-function "Sports" --owner-group nope --description "Matches and stats"
expect 1 "rejects short description" onboard --domain football --business-function "Sports" --owner-group a@b.co --description short
expect 1 "rejects retention < 7" onboard --domain football "${REQ[@]}" --raw-retention-days 3
expect 1 "rejects bad cost_center" onboard --domain football "${REQ[@]}" --cost-center Bad_Label
expect 0 "dry-run succeeds" python3 "${SCAFFOLD}" "${P}" --dry-run onboard --domain football "${REQ[@]}"
expect 0 "dry-run writes nothing" test ! -e "${P}/infra/envs/dev/domains/football"
expect 0 "onboards valid domain" onboard --domain football "${REQ[@]}" --cost-center sports-science --raw-retention-days 90 --enable-streaming
expect 0 "manifest has domain" grep -qx "domain: football" "${P}/infra/envs/dev/domains/football/domain.yaml"
expect 0 "manifest has retention" grep -qx "  raw_retention_days: 90" "${P}/infra/envs/dev/domains/football/domain.yaml"
expect 1 "refuses overwrite" onboard --domain football "${REQ[@]}"
expect 0 "minimal manifest omits optional blocks" onboard --domain player_ops "${REQ[@]}"
expect 1 "minimal manifest has no storage block" grep -q "storage:" "${P}/infra/envs/dev/domains/player_ops/domain.yaml"
expect 1 "refuses dev -> prod skip" promote --domain football --to prod
expect 0 "promotes dev -> uat" promote --domain football --to uat
expect 0 "uat copy is byte-identical" cmp "${P}/infra/envs/dev/domains/football/domain.yaml" "${P}/infra/envs/uat/domains/football/domain.yaml"
expect 1 "refuses duplicate promotion" promote --domain football --to uat
expect 0 "promotes uat -> prod" promote --domain football --to prod
expect 0 "progression validator passes" python3 "${PROJECT_DIR}/scripts/validate_domain_manifests.py" "${P}" --skip-jsonschema

echo "scaffold_domain tests: ${pass} passed, ${fail} failed"
[[ "${fail}" -eq 0 ]]
