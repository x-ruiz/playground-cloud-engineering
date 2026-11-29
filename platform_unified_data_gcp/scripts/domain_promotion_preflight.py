#!/usr/bin/env python3
"""Shared domain.yaml promotion preflight (Spec 06 REQ-04).

  domain_promotion_preflight.py check <project_dir> --domain <d> --to uat|prod
  domain_promotion_preflight.py gate  <project_dir>   < changed paths (one per line)

check  Is <domain> ready to be created or synced from its source env into <to>?
       Used by udp-domain-manifest-promote.yml and the promote-domain skill.
gate   For every added/changed infra/envs/{uat,prod}/domains/<d>/domain.yaml in a PR,
       enforce the same rules. Used by udp-gcp-pr-check.yml. Deleted files and other
       paths are ignored. Paths may be repo-relative (prefixed with <project_dir>/)
       or project-relative.

Prints one BLOCKER:/WARN: line per finding (Spec 06 §4.5).
Exit codes: 0 pass (warnings allowed) · 1 any blocker · 2 usage error.
Stdlib only.
"""

from __future__ import annotations

import argparse
import pathlib
import re
import sys

PREVIOUS_ENV = {"uat": "dev", "prod": "uat"}
DEFAULT_RETENTION = {"dev": 30, "uat": 90, "prod": 365}
# (unit, release.yaml key); both trains are released by udp-promote.yml with unit=<unit>.
RELEASES = (
    ("platform", "platform_version"),
    ("domains", "domains_version"),
)
PLACEHOLDER_OWNER_RE = re.compile(r"(@example\.(com|org|net)$|^(tbd|todo|changeme)@)", re.IGNORECASE)
TARGET_PATH_RE = re.compile(r"infra/envs/(uat|prod)/domains/([^/]+)/domain\.yaml")


def top_level_scalar(text: str, key: str) -> str | None:
    match = re.search(rf'^{key}\s*:\s*"?([^"#\n]*?)"?\s*(?:#.*)?$', text, re.MULTILINE)
    return match.group(1).strip() if match else None


def pinned_retention(text: str) -> int | None:
    match = re.search(r"^storage\s*:\s*\n(?:[ \t]+.*\n)*?[ \t]+raw_retention_days\s*:\s*(\d+)", text, re.MULTILINE)
    return int(match.group(1)) if match else None


def manifest(envs: pathlib.Path, env: str, domain: str) -> pathlib.Path:
    return envs / env / "domains" / domain / "domain.yaml"


def evaluate(envs: pathlib.Path, domain: str, target_env: str, mode: str) -> tuple[list[str], list[str]]:
    """Apply the Spec 06 §4.5 rules for one (domain, target env)."""
    source_env = PREVIOUS_ENV[target_env]
    source = manifest(envs, source_env, domain)
    target = manifest(envs, target_env, domain)
    blockers: list[str] = []
    warnings: list[str] = []

    if not source.is_file():
        blockers.append(f"{domain} is not in {source_env} ({source} missing); promote it to {source_env} first.")
    elif target.is_file():
        identical = source.read_bytes() == target.read_bytes()
        if mode == "check" and identical:
            blockers.append(f"{domain} in {target_env} is already identical to {source_env}: nothing to promote.")
        if mode == "gate" and not identical:
            blockers.append(
                f"{target} differs from {source}. Edit the {source_env} manifest and re-promote "
                f"(udp-domain-manifest-promote.yml) instead of editing {target_env} directly."
            )

    for unit, key in RELEASES:
        release = envs / target_env / unit / "release.yaml"
        pin = top_level_scalar(release.read_text(encoding="utf-8"), key) if release.is_file() else None
        if pin in (None, "", "unreleased"):
            step = "dev-to-uat" if target_env == "uat" else "uat-to-prod"
            blockers.append(
                f"{target_env}/{unit}/release.yaml is {pin or 'missing'!r}: run udp-promote.yml "
                f"(unit={unit}, promotion={step}), merge its release.yaml PR, and let the apply finish."
            )

    if source.is_file():
        text = source.read_text(encoding="utf-8")
        owner = top_level_scalar(text, "owner_group") or ""
        if PLACEHOLDER_OWNER_RE.search(owner):
            warnings.append(
                f"owner_group is a placeholder ({owner}); it is copied unchanged into {target_env}. "
                f"Update it in every env that has {domain} once the real owner is known."
            )
        if pinned_retention(text) is None and DEFAULT_RETENTION[source_env] != DEFAULT_RETENTION[target_env]:
            warnings.append(
                f"raw/quarantine retention for {domain} is {DEFAULT_RETENTION[source_env]}d in {source_env} "
                f"but {DEFAULT_RETENTION[target_env]}d in {target_env} (env default; the manifest doesn't pin it)."
            )
    return blockers, warnings


def report(blockers: list[str], warnings: list[str]) -> int:
    for line in blockers:
        print(f"BLOCKER: {line}")
    for line in warnings:
        print(f"WARN: {line}")
    return 1 if blockers else 0


def run_check(project_dir: pathlib.Path, domain: str, target_env: str) -> int:
    envs = project_dir / "infra" / "envs"
    blockers, warnings = evaluate(envs, domain, target_env, "check")
    code = report(blockers, warnings)
    source_env = PREVIOUS_ENV[target_env]
    if code:
        print(f"Not ready to promote {domain} to {target_env}.")
    else:
        action = "sync" if manifest(envs, target_env, domain).is_file() else "create"
        print(f"Ready to {action} {domain}: {source_env} -> {target_env}.")
    return code


def run_gate(project_dir: pathlib.Path, paths: list[str]) -> int:
    envs = project_dir / "infra" / "envs"
    prefix = "" if str(project_dir) in ("", ".") else str(project_dir).rstrip("/") + "/"
    targets: list[tuple[str, str]] = []
    for raw in paths:
        path = raw.strip()
        if prefix and path.startswith(prefix):
            path = path[len(prefix):]
        match = TARGET_PATH_RE.fullmatch(path)
        if not match:
            continue
        env, domain = match.groups()
        # Deleted manifests (removal/demotion) are out of scope for this gate.
        if (env, domain) not in targets and manifest(envs, env, domain).is_file():
            targets.append((env, domain))

    if not targets:
        print("No added or changed uat/prod domain manifests; promotion gate passes.")
        return 0

    code = 0
    for env, domain in targets:
        print(f"== {env}/{domain}")
        blockers, warnings = evaluate(envs, domain, env, "gate")
        code |= report(blockers, warnings)
    print("Promotion gate FAILED." if code else f"Promotion gate passed for {len(targets)} manifest(s).")
    return code


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="mode", required=True)
    check = sub.add_parser("check", help="Readiness of one domain for create/sync into the next env.")
    check.add_argument("project_dir")
    check.add_argument("--domain", required=True)
    check.add_argument("--to", required=True, choices=sorted(PREVIOUS_ENV))
    gate = sub.add_parser("gate", help="Validate changed uat/prod manifests (paths on stdin).")
    gate.add_argument("project_dir")
    try:
        args = parser.parse_args(argv)
    except SystemExit as exc:
        return 2 if exc.code else 0

    project_dir = pathlib.Path(args.project_dir)
    if not (project_dir / "infra" / "envs").is_dir():
        print(f"ERROR: {project_dir}/infra/envs not found; pass the platform_unified_data_gcp directory.", file=sys.stderr)
        return 2
    if args.mode == "check":
        return run_check(project_dir, args.domain, args.to)
    return run_gate(project_dir, sys.stdin.read().splitlines())


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
