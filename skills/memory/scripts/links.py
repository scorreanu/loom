#!/usr/bin/env python3
"""Render the local wikilink graph for a memory (outbound + inbound, 2 hops)."""
from __future__ import annotations

import argparse
import json
import sqlite3
import subprocess
import sys
from pathlib import Path

HOME = Path.home()
INDEX_PATH = HOME / ".claude" / "memory" / ".index.db"
SCRIPTS_DIR = HOME / ".claude" / "skills" / "memory" / "scripts"


def ensure_index() -> None:
    if not INDEX_PATH.exists():
        subprocess.run([sys.executable, str(SCRIPTS_DIR / "reindex.py")], check=True)


def outbound(conn: sqlite3.Connection, name: str) -> list[str]:
    row = conn.execute("SELECT links FROM memories WHERE name = ?", (name,)).fetchone()
    if not row:
        return []
    try:
        return json.loads(row[0]) or []
    except json.JSONDecodeError:
        return []


def inbound(conn: sqlite3.Connection, name: str) -> list[str]:
    # links column stores a JSON array — substring match on the quoted name is safe enough
    needle = f'"{name}"'
    rows = conn.execute(
        "SELECT name FROM memories WHERE links LIKE ? AND name != ?",
        (f"%{needle}%", name),
    ).fetchall()
    return [r[0] for r in rows]


def hop(conn: sqlite3.Connection, names: list[str]) -> list[str]:
    out: set[str] = set()
    for n in names:
        out.update(outbound(conn, n))
        out.update(inbound(conn, n))
    return sorted(out)


def main() -> int:
    ap = argparse.ArgumentParser(description="Show wikilink adjacency for a memory.")
    ap.add_argument("name", help="Memory name (slug)")
    ap.add_argument("--hops", type=int, default=2, choices=[1, 2])
    args = ap.parse_args()
    ensure_index()
    conn = sqlite3.connect(INDEX_PATH)
    try:
        graph: dict = {"name": args.name, "outbound": outbound(conn, args.name), "inbound": inbound(conn, args.name)}
        if args.hops == 2:
            first_ring = sorted(set(graph["outbound"]) | set(graph["inbound"]))
            second = sorted(set(hop(conn, first_ring)) - {args.name} - set(first_ring))
            graph["two_hop"] = second
    finally:
        conn.close()
    print(json.dumps(graph, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
