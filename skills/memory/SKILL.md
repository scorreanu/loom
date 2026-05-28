---
name: memory
description: Search, read, and traverse local agent memory across two tiers — global (~/.claude/memory) and per-project (~/.claude/projects/<cwd>/memory). Use when the user references prior work, when context from past sessions might be relevant, when about to write a new memory and unsure which tier it belongs in, or when starting a task where a stored debugging recipe / project handoff / preference would shortcut work. Triggers on "what do you remember", "recall", "search my notes", "find that memory about", "have we done this before", and on any task where prior project context would help.
---

# memory skill

Two-tier local memory for Claude. Source of truth is plain markdown files; a SQLite FTS5 index sits next to them for fast search. Both tiers' `MEMORY.md` indexes are auto-loaded at session start — this skill is for **just-in-time retrieval of full bodies** when an index hit looks relevant.

## When to use this skill

- The current task touches a service / codebase / topic you suspect has prior context.
- A user message references something from a previous session ("the thing we figured out about X").
- You are about to write a new memory and want to decide *global vs project*.
- Linking a new memory to existing ones via `[[wikilinks]]` — find the canonical name first.

## Layout

```
~/.claude/memory/                                  global tier
  MEMORY.md                                        global index (auto-loaded)
  *.md                                             one memory per file
  .index.db                                        derived FTS5 (do not edit)

~/.claude/projects/<encoded-cwd>/memory/           per-project tier
  MEMORY.md                                        project index (auto-loaded)
  *.md                                             one memory per file
```

Both tiers use identical frontmatter and body conventions. See `~/.claude/skills/memory/routes.md` for which tier a new memory belongs in.

## Interface — `memctl`

All operations go through one entry point:

```
~/.claude/skills/memory/scripts/memctl <subcommand> [args]
```

| Subcommand                                                         | What it does                                                                                |
|---------------------------------------------------------------------|---------------------------------------------------------------------------------------------|
| `search "<query>" [--type T] [--scope global\|project\|all] [--epic K] [--limit N]` | FTS5 over name + description + body. Returns JSON: name, scope, type, description, path, score, epic. Default `--scope all`, `--limit 10`. |
| `read <name>`                                                       | Resolves a memory by `name` slug across both tiers, prints frontmatter + body to stdout.    |
| `links <name>`                                                      | Outbound + inbound `[[wikilinks]]` for a memory (2 hops). JSON adjacency.                   |
| `route "<description>"`                                             | Reads `routes.md`, prints suggested tier + brief reasoning. Use before writing a new memory if the tier isn't obvious. |
| `reindex`                                                           | Rebuild `.index.db` from scratch. Idempotent. Run if search results look stale.             |

`search` and `links` auto-rebuild the index if any `.md` file is newer than `.index.db`, so you usually don't need `reindex`.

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

## Writing new memories

This skill **searches and reads** — writing follows the existing harness auto-memory rules. The only addition is the tier decision:

1. Use `memctl route "<one-line-summary>"` if unsure.
2. Write the `.md` file with `Write` to the right directory:
   - Global: `~/.claude/memory/<slug>.md`
   - Project: `~/.claude/projects/<encoded-cwd>/memory/<slug>.md` (the harness already populates this directory)
3. Add a one-line entry to the corresponding `MEMORY.md` index.
4. The `PostToolUse` hook reindexes automatically. No manual `reindex` needed.

### Frontmatter (both tiers)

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

Body structure:
- **user** → short narrative.
- **feedback** / **project** → lead with the rule/fact, then `**Why:**` and `**How to apply:**` lines.
- **reference** → structured by what to find where.
- Use `[[other-memory-name]]` to link related memories.

## Subagent behavior

Subagents called via the Agent tool **MUST NOT** auto-load memory files or call `memctl` unless the parent prompt explicitly invites them to. The lead agent should pass condensed memory snippets directly into the subagent's prompt. If a subagent does need to search, it gets read-only access — never have a subagent write memory files (the multi-agent paper's "game of telephone" problem).
