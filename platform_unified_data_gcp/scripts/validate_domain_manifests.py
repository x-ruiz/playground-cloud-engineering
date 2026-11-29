#!/usr/bin/env python3
"""Validate per-environment domain.yaml manifests (Spec 05 REQ-01, TC-003).

Checks:
  1. Directory-to-domain parity: infra/envs/<env>/domains/<dir>/domain.yaml must declare domain == <dir>.
  2. Strict promotion progression: prod ⊆ uat ⊆ dev.
  3. JSON Schema Draft 2020-12 compliance via check-jsonschema (unless --skip-jsonschema is set).

Uses Python stdlib only so it runs cleanly in minimal environments without extra pip deps.
"""

from __future__ import annotations

import argparse
import pathlib
import re
import shutil
import subprocess
import sys

ENVS = ("dev", "uat", "prod")
DOMAIN_LINE_RE = re.compile(r'^\s*domain\s*:\s*"?([^"#\s]+)"?\s*(?:#.*)?$')


def parse_domain_field(manifest: pathlib.Path) -> str | None:
    """Extract the top-level scalar `domain` value from a YAML manifest."""
    for line in manifest.read_text(encoding="utf-8").splitlines():
        if line and not line[0].isspace():
            match = DOMAIN_LINE_RE.match(line)
            if match:
                return match.group(1)
    return None


def resolve_schema_cmd() -> list[str]:
    if shutil.which("check-jsonschema"):
        return ["check-jsonschema"]
    if shutil.which("uvx"):
        return ["uvx", "check-jsonschema"]
    return []


def discover_env_manifests(envs_dir: pathlib.Path) -> dict[str, dict[str, pathlib.Path]]:
    discovered: dict[str, dict[str, pathlib.Path]] = {env: {} for env in ENVS}
    for env in ENVS:
        domains_dir = envs_dir / env / "domains"
        if not domains_dir.is_dir():
            continue
        for manifest in sorted(domains_dir.glob("*/domain.yaml")):
            if manifest.is_file():
                discovered[env][manifest.parent.name] = manifest
    return discovered


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="Validate per-env domain.yaml manifests & progression.")
    parser.add_argument("project_dir", help="Path to platform_unified_data_gcp (or '.' when graduated).")
    parser.add_argument(
        "--schema",
        help="Override path to domain.schema.json (default: <project_dir>/infra/stacks/domains/domain.schema.json).",
    )
    parser.add_argument(
        "--skip-jsonschema",
        action="store_true",
        help="Run directory parity and progression checks only (skip external check-jsonschema invocation).",
    )
    args = parser.parse_args(argv)

    project_dir = pathlib.Path(args.project_dir)
    envs_dir = project_dir / "infra" / "envs"
    schema_path = pathlib.Path(args.schema) if args.schema else project_dir / "infra" / "stacks" / "domains" / "domain.schema.json"

    if not schema_path.is_file():
        print(f"ERROR: schema file not found: {schema_path}", file=sys.stderr)
        return 1

    discovered = discover_env_manifests(envs_dir)
    errors: list[str] = []
    all_manifests: list[pathlib.Path] = []

    for env in ENVS:
        for dir_name, manifest in discovered[env].items():
            all_manifests.append(manifest)
            declared = parse_domain_field(manifest)
            if declared != dir_name:
                errors.append(
                    f"{manifest}: directory-to-domain parity mismatch "
                    f"(directory='{dir_name}', declared domain='{declared}')."
                )

    dev_set = set(discovered["dev"].keys())
    uat_set = set(discovered["uat"].keys())
    prod_set = set(discovered["prod"].keys())

    missing_in_dev = sorted(uat_set - dev_set)
    if missing_in_dev:
        errors.append(
            f"Promotion progression violation (uat must be subset of dev): "
            f"domains in uat missing from dev: {', '.join(missing_in_dev)}."
        )

    missing_in_uat = sorted(prod_set - uat_set)
    if missing_in_uat:
        errors.append(
            f"Promotion progression violation (prod must be subset of uat): "
            f"domains in prod missing from uat: {', '.join(missing_in_uat)}."
        )

    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1

    if all_manifests and not args.skip_jsonschema:
        cmd = resolve_schema_cmd()
        if not cmd:
            print("ERROR: neither check-jsonschema nor uvx found in PATH.", file=sys.stderr)
            return 1
        result = subprocess.run(
            [*cmd, "--schemafile", str(schema_path), *(str(m) for m in all_manifests)],
            check=False,
        )
        if result.returncode != 0:
            return result.returncode

    print(
        f"Verified domain manifests: dev={len(dev_set)}, uat={len(uat_set)}, prod={len(prod_set)} "
        f"(progression prod <= uat <= dev OK)."
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
