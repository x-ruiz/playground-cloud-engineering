#!/usr/bin/env python3
"""Preflight checks before promoting a domain manifest (Spec 05, dev -> uat -> prod).

  promote_preflight.py <project_dir> --domain <domain> --to uat|prod

Exit codes:
  0  ready to promote (warnings may still be printed)
  1  blocked: fix every BLOCKER line first
  2  usage error

Checks:
  BLOCKER  domain missing from the source env, or already in the target env
  BLOCKER  target env platform/release.yaml or domains/release.yaml is "unreleased"
           (the env project or domains stack isn't deployed, so the manifest would do nothing)
  WARN     owner_group is a placeholder (example.com / tbd); allowed, but it is copied unchanged
  WARN     raw retention changes because the manifest doesn't pin it (env default differs)

Stdlib only; reads manifests line by line like scripts/validate_domain_manifests.py.
"""

from __future__ import annotations

import argparse
import pathlib
import re
import sys

PREVIOUS_ENV = {"uat": "dev", "prod": "uat"}
DEFAULT_RETENTION = {"dev": 30, "uat": 90, "prod": 365}
PLACEHOLDER_OWNER_RE = re.compile(r"(@example\.(com|org|net)$|^tbd@|^todo@|^changeme@)", re.IGNORECASE)


def top_level_scalar(text: str, key: str) -> str | None:
    match = re.search(rf'^{key}\s*:\s*"?([^"#\n]*?)"?\s*(?:#.*)?$', text, re.MULTILINE)
    return match.group(1).strip() if match else None


def pinned_retention(text: str) -> int | None:
    match = re.search(r"^storage\s*:\s*\n(?:\s+.*\n)*?\s+raw_retention_days\s*:\s*(\d+)", text, re.MULTILINE)
    return int(match.group(1)) if match else None


def release_pin(path: pathlib.Path, key: str) -> str | None:
    if not path.is_file():
        return None
    return top_level_scalar(path.read_text(encoding="utf-8"), key)


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("project_dir", help="Path to platform_unified_data_gcp.")
    parser.add_argument("--domain", required=True)
    parser.add_argument("--to", required=True, choices=sorted(PREVIOUS_ENV))
    args = parser.parse_args(argv)

    envs = pathlib.Path(args.project_dir) / "infra" / "envs"
    if not envs.is_dir():
        print(f"ERROR: {envs} not found; pass the platform_unified_data_gcp directory.", file=sys.stderr)
        return 2

    source_env, target_env = PREVIOUS_ENV[args.to], args.to
    source = envs / source_env / "domains" / args.domain / "domain.yaml"
    target = envs / target_env / "domains" / args.domain / "domain.yaml"
    blockers: list[str] = []
    warnings: list[str] = []

    if not source.is_file():
        blockers.append(f"{args.domain} is not in {source_env} ({source} missing). Promote it to {source_env} first.")
    if target.exists():
        blockers.append(f"{args.domain} is already in {target_env} ({target}).")

    if source.is_file():
        text = source.read_text(encoding="utf-8")
        owner = top_level_scalar(text, "owner_group") or ""
        if PLACEHOLDER_OWNER_RE.search(owner):
            warnings.append(
                f"owner_group is a placeholder ({owner}); it is copied unchanged into {target_env}. "
                f"Update it in every env that has the domain once the real owner is known."
            )
        pinned = pinned_retention(text)
        if pinned is None and DEFAULT_RETENTION[source_env] != DEFAULT_RETENTION[target_env]:
            warnings.append(
                f"raw/quarantine retention goes from {DEFAULT_RETENTION[source_env]}d ({source_env} default) "
                f"to {DEFAULT_RETENTION[target_env]}d ({target_env} default), because the manifest doesn't pin it."
            )
        elif pinned is not None:
            warnings.append(f"retention is pinned to {pinned}d, so {target_env} also gets {pinned}d instead of its {DEFAULT_RETENTION[target_env]}d default.")

    for unit, key, workflow in (
        ("platform", "platform_version", "udp-gcp-promote.yml"),
        ("domains", "domains_version", "udp-domains-promote.yml"),
    ):
        pin = release_pin(envs / target_env / unit / "release.yaml", key)
        if pin in (None, "", "unreleased"):
            step = "dev-to-uat" if target_env == "uat" else "uat-to-prod"
            blockers.append(
                f"{target_env}/{unit}/release.yaml is {pin or 'missing'!r}: run {workflow} "
                f"(promotion={step}), then merge its release.yaml PR and let the apply finish."
            )

    for line in blockers:
        print(f"BLOCKER: {line}")
    for line in warnings:
        print(f"WARN: {line}")
    if blockers:
        print(f"Not ready to promote {args.domain} to {target_env}.")
        return 1
    print(f"Ready to promote {args.domain}: {source_env} -> {target_env}.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
