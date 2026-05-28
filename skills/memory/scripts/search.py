#!/usr/bin/env python3
"""FTS5 search over both memory tiers. Returns JSON to stdout.

Default scope excludes the fleeting tier — fleeting notes are pre-curation
capture from PreCompact sweeps and would pollute everyday searches. Pass
--include-fleeting to widen, or --only-fleeting to inspect what is pending
refinement.
"""
from __future__ import annotations

import argparse
import json
import os
import sqlite3
import subprocess
import sys
from pathlib import Path

HOME = Path.home()
GLOBAL_DIR = HOME / ".claude" / "memory"
PROJECTS_DIR = HOME / ".claude" / "projects"
INDEX_PATH = GLOBAL_DIR / ".index.db"
SCRIPTS_DIR = HOME / ".claude" / "skills" / "memory" / "scripts"


def latest_md_mtime() -> float:
    """Latest mtime across both tiers (permanent + fleeting in each)."""
    latest = 0.0
    for base in (GLOBAL_DIR, PROJECTS_DIR):
        if not base.is_dir():
            continue
        for p in base.rglob("*.md"):
            if p.name == "MEMORY.md":
                continue
            try:
                latest = max(latest, p.stat().st_mtime)
            except OSError:
                continue
    return latest


def ensure_fresh_index() -> None:
    if not INDEX_PATH.exists():
        subprocess.run([sys.executable, str(SCRIPTS_DIR / "reindex.py")], check=True)
        return
    if latest_md_mtime() > INDEX_PATH.stat().st_mtime:
        subprocess.run([sys.executable, str(SCRIPTS_DIR / "reindex.py")], check=True)


def fts5_escape(token: str) -> str:
    return '"' + token.replace('"', '""') + '"'


def build_match(query: str) -> str:
    # Per FTS5: wrap each whitespace-separated token in quotes to treat as a phrase
    # and avoid syntax errors on punctuation. Multiple tokens become implicit AND.
    tokens = [t for t in query.split() if t]
    if not tokens:
        return ""
    return " ".join(fts5_escape(t) for t in tokens)


def run_search(
    query: str,
    scope: str,
    mem_type: str | None,
    epic: str | None,
    limit: int,
    tier_filter: str,
) -> list[dict]:
    match = build_match(query)
    if not match:
        return []
    sql = (
        "SELECT name, scope, tier, type, description, path, epic, bm25(memories) AS score "
        "FROM memories WHERE memories MATCH ?"
    )
    params: list = [match]
    if scope != "all":
        sql += " AND scope = ?"
        params.append(scope)
    if mem_type:
        sql += " AND type = ?"
        params.append(mem_type)
    if epic:
        sql += " AND epic = ?"
        params.append(epic)
    if tier_filter == "permanent":
        sql += " AND tier = 'permanent'"
    elif tier_filter == "fleeting":
        sql += " AND tier = 'fleeting'"
    # tier_filter == "all" adds no constraint
    sql += " ORDER BY score LIMIT ?"
    params.append(limit)
    conn = sqlite3.connect(INDEX_PATH)
    try:
        rows = conn.execute(sql, params).fetchall()
    finally:
        conn.close()
    return [
        {
            "name": r[0],
            "scope": r[1],
            "tier": r[2],
            "type": r[3],
            "description": r[4],
            "path": r[5],
            "epic": r[6] or None,
            "score": r[7],
        }
        for r in rows
    ]


def main() -> int:
    ap = argparse.ArgumentParser(description="Search local memory.")
    ap.add_argument("query", help="Search terms (FTS5; multiple terms = implicit AND)")
    ap.add_argument("--type", dest="mem_type", choices=["user", "feedback", "project", "reference"])
    ap.add_argument("--scope", default="all", choices=["all", "global", "project"])
    ap.add_argument("--epic")
    ap.add_argument("--limit", type=int, default=10)
    tier_group = ap.add_mutually_exclusive_group()
    tier_group.add_argument(
        "--include-fleeting",
        action="store_true",
        help="Include fleeting notes alongside permanent ones (default: permanent only)",
    )
    tier_group.add_argument(
        "--only-fleeting",
        action="store_true",
        help="Search only the fleeting tier (useful before running memctl refine)",
    )
    args = ap.parse_args()
    if args.only_fleeting:
        tier_filter = "fleeting"
    elif args.include_fleeting:
        tier_filter = "all"
    else:
        tier_filter = "permanent"
    ensure_fresh_index()
    hits = run_search(args.query, args.scope, args.mem_type, args.epic, args.limit, tier_filter)
    print(json.dumps(hits, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
