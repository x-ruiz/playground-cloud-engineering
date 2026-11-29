#!/usr/bin/env bash
set -euo pipefail

# Deterministic unit-scoped change detection for udp-pr-check.yml and udp-apply.yml
# (Spec 02 REQ-03 & Spec 05 REQ-03 §4.2).
#
# Reads repository-relative changed file paths (one per line) on stdin and prints affected
# released (env, unit) pairs as a compact JSON array ordered dev -> uat -> prod, with
# platform before domains inside each env:
#   e.g. [{"env":"dev","unit":"platform"},{"env":"dev","unit":"domains"}]
#
# Routing (paths relative to <project_dir>):
#   infra/stacks/platform/**     -> (dev, platform)
#   infra/envs/dev/platform/**   -> (dev, platform)
#   infra/envs/uat/platform/**   -> (uat, platform)  (if uat/platform/release.yaml != "unreleased")
#   infra/envs/prod/platform/**  -> (prod, platform) (if prod/platform/release.yaml != "unreleased")
#   infra/stacks/domains/**      -> (dev, domains)
#   infra/envs/dev/domains/**    -> (dev, domains)
#   infra/envs/uat/domains/**    -> (uat, domains)   (if uat/domains/release.yaml != "unreleased")
#   infra/envs/prod/domains/**   -> (prod, domains)  (if prod/domains/release.yaml != "unreleased")
#   infra/envs/root.hcl          -> all released (env, unit) pairs (platform before domains)
#   .github/workflows/udp-{pr-check,apply}.yml -> (dev, platform) & (dev, domains)
#   anything else                -> [] (static checks only)
#
# Usage:
#   git diff --name-only A B | detect_affected_envs.sh [--all] <project_dir>
#     --all   ignore stdin and select dev + every released (env, unit) pair
#
# Fails closed (exit 1) if any release.yaml is missing or holds a malformed version pin.

usage() {
  echo "Usage: detect_affected_envs.sh [--all] <project_dir>" >&2
  exit 2
}

select_all=false
if [[ "${1:-}" == "--all" ]]; then
  select_all=true
  shift
fi
[[ $# -eq 1 ]] || usage

project_dir="${1%/}"
if [[ "$project_dir" == "." || -z "$project_dir" ]]; then
  prefix=""
else
  prefix="${project_dir}/"
fi
envs_dir="${project_dir}/infra/envs"

read_release() {
  local env="$1" unit="$2" key="$3" tag_prefix="$4"
  local file="${envs_dir}/${env}/${unit}/release.yaml" version
  if [[ ! -f "$file" ]]; then
    echo "ERROR: ${file} not found." >&2
    exit 1
  fi
  version="$(sed -nE "s/^${key}:[[:space:]]*\"?([^\"#[:space:]]*)\"?.*$/\1/p" "$file" | head -n 1)"
  if [[ ! "$version" =~ ^(unreleased|${tag_prefix}[0-9]+\.[0-9]+\.[0-9]+)$ ]]; then
    echo "ERROR: ${file} ${key} '${version}' must be \"unreleased\" or \"${tag_prefix}X.Y.Z\"." >&2
    exit 1
  fi
  printf '%s' "$version"
}

uat_platform_ver="$(read_release uat platform platform_version udp-gcp-v)" || exit 1
prod_platform_ver="$(read_release prod platform platform_version udp-gcp-v)" || exit 1
uat_domains_ver="$(read_release uat domains domains_version udp-domains-v)" || exit 1
prod_domains_ver="$(read_release prod domains domains_version udp-domains-v)" || exit 1

uat_platform_released=false; [[ "$uat_platform_ver" != "unreleased" ]] && uat_platform_released=true
prod_platform_released=false; [[ "$prod_platform_ver" != "unreleased" ]] && prod_platform_released=true
uat_domains_released=false; [[ "$uat_domains_ver" != "unreleased" ]] && uat_domains_released=true
prod_domains_released=false; [[ "$prod_domains_ver" != "unreleased" ]] && prod_domains_released=true

hit_dev_platform=false
hit_dev_domains=false
hit_uat_platform=false
hit_uat_domains=false
hit_prod_platform=false
hit_prod_domains=false

if [[ "$select_all" == true ]]; then
  hit_dev_platform=true
  hit_dev_domains=true
  hit_uat_platform=true
  hit_uat_domains=true
  hit_prod_platform=true
  hit_prod_domains=true
else
  while IFS= read -r path || [[ -n "$path" ]]; do
    [[ -z "$path" ]] && continue
    case "$path" in
      "${prefix}infra/stacks/platform/"*) hit_dev_platform=true ;;
      "${prefix}infra/envs/dev/platform/"*) hit_dev_platform=true ;;
      "${prefix}infra/envs/uat/platform/"*) hit_uat_platform=true ;;
      "${prefix}infra/envs/prod/platform/"*) hit_prod_platform=true ;;
      "${prefix}infra/stacks/domains/"*)  hit_dev_domains=true ;;
      "${prefix}infra/envs/dev/domains/"*)  hit_dev_domains=true ;;
      "${prefix}infra/envs/uat/domains/"*)  hit_uat_domains=true ;;
      "${prefix}infra/envs/prod/domains/"*) hit_prod_domains=true ;;
      "${prefix}infra/envs/root.hcl")
        hit_dev_platform=true
        hit_dev_domains=true
        hit_uat_platform=true
        hit_uat_domains=true
        hit_prod_platform=true
        hit_prod_domains=true
        ;;
      .github/workflows/udp-pr-check.yml|.github/workflows/udp-apply.yml)
        hit_dev_platform=true
        hit_dev_domains=true
        ;;
    esac
  done
fi

entries=()
add_target() {
  local env="$1" unit="$2" hit="$3" released="$4" promote_wf="$5"
  [[ "$hit" == true ]] || return 0
  if [[ "$released" == true ]]; then
    entries+=("{\"env\":\"${env}\",\"unit\":\"${unit}\"}")
  else
    echo "NOTE: skipping ${env}/${unit}: ${envs_dir}/${env}/${unit}/release.yaml is \"unreleased\" (promote with ${promote_wf} first)." >&2
  fi
}

add_target dev  platform "$hit_dev_platform"  true                     ""
add_target dev  domains  "$hit_dev_domains"   true                     ""
add_target uat  platform "$hit_uat_platform"  "$uat_platform_released" "udp-promote-stack.yml (unit=platform)"
add_target uat  domains  "$hit_uat_domains"   "$uat_domains_released"  "udp-promote-stack.yml (unit=domains)"
add_target prod platform "$hit_prod_platform" "$prod_platform_released" "udp-promote-stack.yml (unit=platform)"
add_target prod domains  "$hit_prod_domains"  "$prod_domains_released"  "udp-promote-stack.yml (unit=domains)"

json="["
sep=""
for item in ${entries[@]+"${entries[@]}"}; do
  json+="${sep}${item}"
  sep=","
done
json+="]"
printf '%s\n' "$json"
