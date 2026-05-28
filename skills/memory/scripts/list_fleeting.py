#!/usr/bin/env python3
"""List fleeting memory notes across both tiers.

Default output is a human-readable table; --paths-only emits just paths,
one per line, for piping into `memctl refine`.
"""
from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

HOME = Path.home()
GLOBAL_DIR = HOME / ".claude" / "memory"
PROJECTS_DIR = HOME / ".claude" / "projects"


def collect(tier: str) -> list[tuple[str, Path]]:
    out: list[tuple[str, Path]] = []
    if tier in ("all", "global"):
        gf = GLOBAL_DIR / "fleeting"
        if gf.is_dir():
            for p in sorted(gf.glob("*.md")):
                if p.name == "MEMORY.md":
                    continue
                out.append(("global", p))
    if tier in ("all", "project"):
        if PROJECTS_DIR.is_dir():
            for project in sorted(PROJECTS_DIR.iterdir()):
                pf = project / "memory" / "fleeting"
                if pf.is_dir():
                    for p in sorted(pf.glob("*.md")):
                        if p.name == "MEMORY.md":
                            continue
                        out.append(("project", p))
    return out


def main() -> int:
    ap = argparse.ArgumentParser(description="List fleeting memory notes.")
    ap.add_argument("--tier", default="all", choices=["all", "global", "project"])
    ap.add_argument("--limit", type=int, default=0, help="Cap output to N notes (0 = all)")
    ap.add_argument(
        "--paths-only",
        action="store_true",
        help="Emit just absolute paths, one per line (for piping into memctl refine)",
    )
    ap.add_argument("--json", action="store_true", help="Emit JSON instead of a table")
    args = ap.parse_args()

    rows = collect(args.tier)
    if args.limit > 0:
        rows = rows[: args.limit]

    if args.paths_only:
        for _, p in rows:
            print(p)
        return 0

    if args.json:
        print(json.dumps([{"scope": s, "path": str(p)} for s, p in rows], indent=2))
        return 0

    if not rows:
        print("(no fleeting notes)")
        return 0

    # Human-readable table
    global_count = sum(1 for s, _ in rows if s == "global")
    project_count = sum(1 for s, _ in rows if s == "project")
    for scope, path in rows:
        print(f"{scope:7}  {path}")
    print()
    print(f"total: {len(rows)} (global: {global_count}, project: {project_count})")
    return 0


if __name__ == "__main__":
    sys.exit(main())
