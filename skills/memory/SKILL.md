---
name: memory
description: Search, read, and traverse local agent memory across two tiers — global (~/.claude/memory) and per-project (~/.claude/projects/<cwd>/memory) — each split into a permanent layer (curated, indexed in MEMORY.md) and a fleeting layer (pre-curation captures from PreCompact sweeps). Use when the user references prior work, when context from past sessions might be relevant, when about to write a new memory and unsure which tier it belongs in, when starting a task where a stored debugging recipe / project handoff / preference would shortcut work, or when the session-start nudge says fleeting notes are pending refinement. Triggers on "what do you remember", "recall", "search my notes", "find that memory about", "have we done this before", "refine fleeting", and on any task where prior project context would help.
---

# memory skill

Two-tier local memory for Claude, each tier split into two layers (Zettelkasten-style):

- **permanent** — curated, indexed in `MEMORY.md`, returned by default `memctl search`.
- **fleeting** — liberal pre-curation captures from PreCompact sweeps. Not indexed in `MEMORY.md`. Excluded from search by default. Triaged into permanent (or discarded) by `memctl refine`.

Source of truth is plain markdown files; a SQLite FTS5 index sits next to them for fast search. Both tiers' `MEMORY.md` indexes are auto-loaded at session start — this skill is for **just-in-time retrieval of full bodies** when an index hit looks relevant, and for **triaging the fleeting backlog** into permanent memory.

## When to use this skill

- The current task touches a service / codebase / topic you suspect has prior context.
- A user message references something from a previous session ("the thing we figured out about X").
- You are about to write a new memory and want to decide *global vs project*.
- Linking a new memory to existing ones via `[[wikilinks]]` — find the canonical name first.
- The SessionStart nudge reports a backlog of unrefined fleeting notes — run `memctl refine` at the next natural pause.

## Layout

```
~/.claude/memory/                                  global tier
  MEMORY.md                                        global permanent index (auto-loaded)
  *.md                                             global permanent memories
  fleeting/                                        global fleeting layer (NOT indexed)
    *.md
  .index.db                                        derived FTS5 (do not edit)

~/.claude/projects/<encoded-cwd>/memory/           per-project tier
  MEMORY.md                                        project permanent index (auto-loaded)
  *.md                                             project permanent memories
  fleeting/                                        project fleeting layer (NOT indexed)
    *.md
```

Both tiers use identical frontmatter and body conventions. See `~/.claude/skills/memory/routes.md` for which tier a new memory belongs in. The fleeting layer follows the same routing — only the file lives in `fleeting/` until it is refined.

## Interface — `memctl`

All operations go through one entry point:

```
~/.claude/skills/memory/scripts/memctl <subcommand> [args]
```

| Subcommand                                                                          | What it does                                                                                |
|--------------------------------------------------------------------------------------|---------------------------------------------------------------------------------------------|
| `search "<query>" [--type T] [--scope global\|project\|all] [--epic K] [--limit N] [--include-fleeting \| --only-fleeting]` | FTS5 over name + description + body. Returns JSON: name, scope, tier, type, description, path, score, epic. Default `--scope all`, `--limit 10`. **Defaults to permanent-only**; pass `--include-fleeting` to widen, or `--only-fleeting` to inspect the backlog. |
| `read <name>`                                                                       | Resolves a memory by `name` slug across both tiers and both layers, prints frontmatter + body to stdout. |
| `links <name>`                                                                      | Outbound + inbound `[[wikilinks]]` for a memory (2 hops). JSON adjacency.                   |
| `list-fleeting [--tier all\|global\|project]`                                        | Table of all fleeting notes pending refinement, with scope + path. Use to preview the backlog. |
| `refine [--dry-run] [--tier all\|global\|project] [--limit N]`                       | Spawn a headless Haiku subagent to triage fleeting notes into PROMOTE / MERGE / DISCARD / DEFER actions. `--dry-run` plans without writing. |
| `route "<description>"`                                                             | Reads `routes.md`, prints suggested tier + brief reasoning. Use before writing a new memory if the tier isn't obvious. |
| `reindex`                                                                           | Rebuild `.index.db` from scratch (both layers). Idempotent. Run if search results look stale. |

`search` and `links` auto-rebuild the index if any `.md` file in either layer is newer than `.index.db`, so you usually don't need `reindex`.

## Recipes

**Find prior work on a topic, then read the most relevant memory:**

```bash
~/.claude/skills/memory/scripts/memctl search "siriguejo timeouts" --limit 3
# pick the top hit's `name`, then:
~/.claude/skills/memory/scripts/memctl read feedback_siriguejo_timeouts
```

**Decide where a new memory goes:**

```bash
~/.claude/skills/memory/scripts/memctl route "Sergio prefers terse responses with no trailing summary"
# → global  (cross-project preference)

~/.claude/skills/memory/scripts/memctl route "siriguejo's DDB GSI is the latency bottleneck"
# → project (codebase-specific fact)
```

**Find every memory linking to / from another:**

```bash
~/.claude/skills/memory/scripts/memctl links besec-8718-revert-lesson
```

**Triage the fleeting backlog:**

```bash
# See what's pending
~/.claude/skills/memory/scripts/memctl list-fleeting

# Dry-run the refinement to see what would happen
~/.claude/skills/memory/scripts/memctl refine --dry-run

# Apply
~/.claude/skills/memory/scripts/memctl refine
```

**Search the backlog without polluting normal results:**

```bash
~/.claude/skills/memory/scripts/memctl search "auth middleware" --only-fleeting
```

## Writing new memories

This skill **searches, reads, and refines** — direct writing to the permanent layer follows the existing harness auto-memory rules. The fleeting layer is normally populated by the PreCompact sweep, not by hand.

For permanent writes, the only addition is the tier decision:

1. Use `memctl route "<one-line-summary>"` if unsure.
2. Write the `.md` file with `Write` to the right directory:
   - Global permanent: `~/.claude/memory/<slug>.md`
   - Project permanent: `~/.claude/projects/<encoded-cwd>/memory/<slug>.md` (the harness already populates this directory)
3. Add a one-line entry to the corresponding `MEMORY.md` index.
4. The `PostToolUse` hook reindexes automatically. No manual `reindex` needed.

### Frontmatter (permanent layer)

```yaml
---
name: kebab-or-snake-case-slug
description: one-line hook (used by FTS and shown in the index)
metadata:
  node_type: memory
  type: user | feedback | project | reference
  scope: global | project
  epic: BESEC-1234        # optional, for epic-scoped memories
---
```

### Frontmatter (fleeting layer, written by the PreCompact sweep)

```yaml
---
name: <slug>
description: one-line hook
metadata:
  node_type: memory
  type: user | feedback | project | reference
  scope: global | project
  source: precompact-sweep
  captured: <ISO-8601 UTC>
  session_id: <id>
  trigger: <auto | manual>
---
```

Body structure (both layers):
- **user** → short narrative.
- **feedback** / **project** → lead with the rule/fact, then `**Why:**` and `**How to apply:**` lines.
- **reference** → structured by what to find where.
- Use `[[other-memory-name]]` to link related memories.

## How fleeting becomes permanent

`memctl refine` runs a headless Haiku subagent against the list of fleeting paths. For each note (grouped by topic), it picks one of:

- **PROMOTE** — write a structured permanent memory in the same tier, add a `MEMORY.md` entry, delete the fleeting source(s).
- **MERGE** — fold the fleeting content into an existing permanent memory via `Edit`, delete the fleeting source(s).
- **DISCARD** — delete the fleeting source. Used for noise, duplicates, or already-known facts.
- **DEFER** — leave the fleeting note in place for a future refinement pass.

`--dry-run` runs the subagent in `plan` permission mode so it prints the decisions without modifying files. Use it to preview before applying.

### When to run `refine`

- At a natural break in the work, especially when the SessionStart nudge fires (≥ `MEMORY_REFINE_NUDGE_THRESHOLD` fleeting notes — default 10).
- Before starting a new epic or topic, so prior signal gets curated first.
- When `memctl list-fleeting` shows a backlog that's getting noisy.

## Subagent behavior

Subagents called via the Agent tool **MUST NOT** auto-load memory files or call `memctl` unless the parent prompt explicitly invites them to. The lead agent should pass condensed memory snippets directly into the subagent's prompt. If a subagent does need to search, it gets read-only access — never have a subagent write memory files (the multi-agent paper's "game of telephone" problem). The `memctl refine` subagent is the one sanctioned exception: it is spawned by the user (via `memctl`), not by an in-conversation lead, and it operates only on the fleeting layer.
