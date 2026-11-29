#!/usr/bin/env python3
"""Scaffold or promote a UDP GCP domain manifest (Spec 05 §4.1).

Onboard (always dev):
  scaffold_domain.py <project_dir> onboard --domain football \
      --business-function "Sports performance analytics" \
      --owner-group football-data-owners@example.com \
      --description "Premier League matches, teams, and player statistics" \
      [--cost-center sports-science] [--raw-retention-days 90] [--enable-streaming]

Promote (dev -> uat, uat -> prod; byte-for-byte copy):
  scaffold_domain.py <project_dir> promote --domain football --to uat

Field rules are read from infra/stacks/domains/domain.schema.json so this never drifts
from the schema. Stdlib only. Use --dry-run to print without writing.
"""

from __future__ import annotations

import argparse
import json
import pathlib
import re
import sys

ENVS = ("dev", "uat", "prod")
PREVIOUS_ENV = {"uat": "dev", "prod": "uat"}


def check_string(name: str, value: str, rules: dict) -> list[str]:
    errors = []
    if "minLength" in rules and len(value) < rules["minLength"]:
        errors.append(f"{name}: must be at least {rules['minLength']} characters (got {len(value)}).")
    if "maxLength" in rules and len(value) > rules["maxLength"]:
        errors.append(f"{name}: must be at most {rules['maxLength']} characters (got {len(value)}).")
    if "pattern" in rules and not re.search(rules["pattern"], value):
        errors.append(f"{name}: '{value}' does not match {rules['pattern']}.")
    return errors


def check_integer(name: str, value: int, rules: dict) -> list[str]:
    errors = []
    if "minimum" in rules and value < rules["minimum"]:
        errors.append(f"{name}: must be >= {rules['minimum']} (got {value}).")
    if "maximum" in rules and value > rules["maximum"]:
        errors.append(f"{name}: must be <= {rules['maximum']} (got {value}).")
    return errors


def q(value: str) -> str:
    """Double-quoted YAML scalar (JSON string syntax is valid YAML)."""
    return json.dumps(value, ensure_ascii=False)


def render_manifest(args: argparse.Namespace) -> str:
    lines = [
        "# Onboarded via the onboard-domain skill. Promote dev -> uat -> prod by PR (Spec 05).",
        "schema_version: 1",
        f"domain: {args.domain}",
        f"business_function: {q(args.business_function)}",
        f"owner_group: {args.owner_group}",
        f"description: {q(args.description)}",
    ]
    if args.cost_center:
        lines.append(f"cost_center: {q(args.cost_center)}")
    if args.raw_retention_days is not None:
        lines += ["storage:", f"  raw_retention_days: {args.raw_retention_days}"]
    if args.enable_streaming:
        lines += ["ingestion:", "  enable_streaming: true"]
    return "\n".join(lines) + "\n"


def onboard(project_dir: pathlib.Path, args: argparse.Namespace) -> int:
    schema = json.loads((project_dir / "infra/stacks/domains/domain.schema.json").read_text(encoding="utf-8"))
    props = schema["properties"]

    errors: list[str] = []
    errors += check_string("domain", args.domain, props["domain"])
    errors += check_string("business_function", args.business_function, props["business_function"])
    errors += check_string("owner_group", args.owner_group, props["owner_group"])
    errors += check_string("description", args.description, props["description"])
    if args.cost_center:
        errors += check_string("cost_center", args.cost_center, props["cost_center"])
    if args.raw_retention_days is not None:
        errors += check_integer(
            "storage.raw_retention_days",
            args.raw_retention_days,
            props["storage"]["properties"]["raw_retention_days"],
        )

    target = project_dir / "infra/envs/dev/domains" / args.domain / "domain.yaml"
    if target.exists():
        errors.append(f"{target} already exists; edit it directly instead of re-onboarding.")

    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1

    content = render_manifest(args)
    if args.dry_run:
        print(f"# --dry-run: would write {target}\n{content}", end="")
        return 0

    target.parent.mkdir(parents=True, exist_ok=False)
    target.write_text(content, encoding="utf-8")
    print(f"Wrote {target}")
    return 0


def promote(project_dir: pathlib.Path, args: argparse.Namespace) -> int:
    source_env = PREVIOUS_ENV[args.to]
    source = project_dir / "infra/envs" / source_env / "domains" / args.domain / "domain.yaml"
    target = project_dir / "infra/envs" / args.to / "domains" / args.domain / "domain.yaml"

    if not source.is_file():
        print(f"ERROR: {args.domain} is not in {source_env} ({source} missing); promote {source_env} first.", file=sys.stderr)
        return 1
    if target.exists():
        print(f"ERROR: {target} already exists.", file=sys.stderr)
        return 1

    if args.dry_run:
        print(f"# --dry-run: would copy {source} -> {target}")
        return 0

    target.parent.mkdir(parents=True, exist_ok=False)
    target.write_bytes(source.read_bytes())
    print(f"Promoted {source} -> {target}")
    return 0


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("project_dir", help="Path to platform_unified_data_gcp.")
    parser.add_argument("--dry-run", action="store_true")
    sub = parser.add_subparsers(dest="command", required=True)

    on = sub.add_parser("onboard", help="Create infra/envs/dev/domains/<domain>/domain.yaml.")
    on.add_argument("--domain", required=True)
    on.add_argument("--business-function", required=True)
    on.add_argument("--owner-group", required=True)
    on.add_argument("--description", required=True)
    on.add_argument("--cost-center")
    on.add_argument("--raw-retention-days", type=int)
    on.add_argument("--enable-streaming", action="store_true")

    pr = sub.add_parser("promote", help="Copy a manifest to the next env (dev->uat, uat->prod).")
    pr.add_argument("--domain", required=True)
    pr.add_argument("--to", required=True, choices=sorted(PREVIOUS_ENV))

    args = parser.parse_args(argv)
    project_dir = pathlib.Path(args.project_dir)
    if not (project_dir / "infra/stacks/domains/domain.schema.json").is_file():
        print(f"ERROR: {project_dir} is not platform_unified_data_gcp (schema not found).", file=sys.stderr)
        return 1
    return onboard(project_dir, args) if args.command == "onboard" else promote(project_dir, args)


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
