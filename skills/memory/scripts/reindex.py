#!/usr/bin/env python3
"""Rebuild the FTS5 index at ~/.claude/memory/.index.db from both memory tiers.

Source of truth: the .md files. This index is fully derivable; deleting
.index.db and re-running this script reconstructs it.
"""
from __future__ import annotations

import json
import os
import re
import sqlite3
import sys
from pathlib import Path

HOME = Path.home()
GLOBAL_DIR = HOME / ".claude" / "memory"
PROJECTS_DIR = HOME / ".claude" / "projects"
INDEX_PATH = GLOBAL_DIR / ".index.db"

FRONTMATTER_RE = re.compile(r"^---\s*\n(.*?)\n---\s*\n?(.*)$", re.DOTALL)
WIKILINK_RE = re.compile(r"\[\[([^\]\|]+?)(?:\|[^\]]+)?\]\]")


def parse_frontmatter(text: str) -> tuple[dict, str]:
    """Tiny YAML-ish frontmatter parser. Avoids the PyYAML dependency.

    Handles only what our memory files use: top-level scalar key: value,
    plus a single nested `metadata:` block with scalar key: value lines.
    """
    m = FRONTMATTER_RE.match(text)
    if not m:
        return {}, text
    raw, body = m.group(1), m.group(2)
    meta: dict = {}
    nested_key: str | None = None
    nested: dict = {}
    for line in raw.splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if line.startswith(" ") or line.startswith("\t"):
            if nested_key is None:
                continue
            k, _, v = line.strip().partition(":")
            nested[k.strip()] = strip_quotes(v.strip())
        else:
            if ":" not in line:
                continue
            k, _, v = line.partition(":")
            k, v = k.strip(), v.strip()
            if not v:
                nested_key = k
                nested = {}
                meta[k] = nested
            else:
                meta[k] = strip_quotes(v)
                nested_key = None
    return meta, body


def strip_quotes(v: str) -> str:
    if len(v) >= 2 and v[0] == v[-1] and v[0] in ('"', "'"):
        return v[1:-1]
    return v


def extract_links(body: str) -> list[str]:
    return sorted({m.strip() for m in WIKILINK_RE.findall(body)})


def infer_scope(path: Path) -> str:
    return "global" if path.parent == GLOBAL_DIR else "project"


def infer_project_path(path: Path) -> str:
    if path.parent == GLOBAL_DIR:
        return ""
    # ~/.claude/projects/<encoded-cwd>/memory/<file>.md
    return path.parent.parent.name


def memory_files() -> list[Path]:
    files: list[Path] = []
    if GLOBAL_DIR.is_dir():
        files.extend(p for p in GLOBAL_DIR.glob("*.md") if p.name != "MEMORY.md")
    if PROJECTS_DIR.is_dir():
        for project in PROJECTS_DIR.iterdir():
            mem_dir = project / "memory"
            if mem_dir.is_dir():
                files.extend(p for p in mem_dir.glob("*.md") if p.name != "MEMORY.md")
    return files


def build_index() -> dict:
    GLOBAL_DIR.mkdir(parents=True, exist_ok=True)
    if INDEX_PATH.exists():
        INDEX_PATH.unlink()
    conn = sqlite3.connect(INDEX_PATH)
    conn.execute(
        """
        CREATE VIRTUAL TABLE memories USING fts5(
          name UNINDEXED,
          scope UNINDEXED,
          project_path UNINDEXED,
          type UNINDEXED,
          description,
          body,
          links UNINDEXED,
          epic UNINDEXED,
          path UNINDEXED,
          mtime UNINDEXED,
          tokenize='porter unicode61'
        )
        """
    )
    counts = {"global": 0, "project": 0, "errors": 0}
    for path in memory_files():
        try:
            text = path.read_text(encoding="utf-8")
        except OSError as e:
            print(f"warn: skip {path}: {e}", file=sys.stderr)
            counts["errors"] += 1
            continue
        meta, body = parse_frontmatter(text)
        metadata = meta.get("metadata") if isinstance(meta.get("metadata"), dict) else {}
        scope = (metadata.get("scope") if isinstance(metadata, dict) else None) or infer_scope(path)
        mem_type = (metadata.get("type") if isinstance(metadata, dict) else None) or ""
        epic = (metadata.get("epic") if isinstance(metadata, dict) else None) or ""
        name = meta.get("name") or path.stem
        description = meta.get("description") or ""
        links = extract_links(body)
        conn.execute(
            "INSERT INTO memories (name, scope, project_path, type, description, body, links, epic, path, mtime) "
            "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            (
                name,
                scope,
                infer_project_path(path),
                mem_type,
                description,
                body,
                json.dumps(links),
                epic,
                str(path),
                f"{path.stat().st_mtime:.0f}",
            ),
        )
        counts[scope] = counts.get(scope, 0) + 1
    conn.commit()
    conn.close()
    return counts


def main() -> int:
    counts = build_index()
    print(json.dumps({"indexed": counts, "index_path": str(INDEX_PATH)}))
    return 0


if __name__ == "__main__":
    sys.exit(main())
