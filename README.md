# Loom

Persistent memory and a structured multi-agent workflow for [Claude Code](https://docs.claude.com/en/docs/claude-code).

Loom weaves two things into your Claude Code setup:

- **Memory** — a two-tier markdown memory system (`global` + `project`), each tier split Zettelkasten-style into a **permanent** layer (curated, indexed in `MEMORY.md`) and a **fleeting** layer (liberal pre-curation captures from PreCompact sweeps, triaged later by `memctl refine`). Survives across sessions, with an FTS5-indexed search CLI (`memctl`), auto-indexing hooks, and a PreCompact sweep that retrospectively extracts memory-worthy signals before context gets compacted.
- **Agent workflow** — a four-stage pipeline for non-trivial implementation tasks: **architect → devils-advocate → implementer → reviewer**. Each stage runs as a dedicated subagent with its own focus, escalation rules, and loop caps.

The two systems are independent but composable: the agents consult memory before deciding, and the memory hooks capture signal from agent sessions just like any other.

---

## Install

```bash
git clone https://github.com/<you>/loom.git ~/dev/loom
cd ~/dev/loom
./install.sh
```

The installer:

1. Symlinks `skills/memory` and `skills/agent-workflow` into `~/.claude/skills/`.
2. Symlinks the four agents into `~/.claude/agents/`.
3. Idempotently patches `~/.claude/settings.json` to register three hooks (`SessionStart`, `PostToolUse Write|Edit`, `PreCompact`). The original `settings.json` is backed up to `settings.json.loom-backup-<timestamp>`.
4. Appends a Loom block to `~/.claude/CLAUDE.md` (wrapped in `<!-- loom:start -->` / `<!-- loom:end -->` markers) so the in-conversation model knows when to invoke the skills and agents.

Flags:

| Flag | Effect |
|---|---|
| `--copy` | Copy files instead of symlinking (use if you don't want the repo to be load-bearing) |
| `--no-claude-md` | Skip the `CLAUDE.md` append |
| `--dry-run` | Print what would change, do nothing |
| `--uninstall` | Remove links, revert hook entries, strip the `CLAUDE.md` block |

Re-running `install.sh` is safe — links pointing at this repo are kept, hook entries already present are not duplicated, and the `CLAUDE.md` block is detected by its markers.

After install, open Claude Code and run `/hooks` once (or restart) so the settings watcher picks up the new hook entries.

### Requirements

- `bash` (≥ 4)
- `python3` (≥ 3.9, for memctl scripts)
- `jq` (for settings patching)
- The `claude` CLI on `PATH` (for the PreCompact sweep — without it, the sweep skips silently and logs why)

---

## What gets installed

```
~/.claude/
├── skills/
│   ├── memory/              → loom/skills/memory/
│   └── agent-workflow/      → loom/skills/agent-workflow/
├── agents/
│   ├── architect.md         → loom/agents/architect.md
│   ├── devils-advocate.md   → loom/agents/devils-advocate.md
│   ├── implementer.md       → loom/agents/implementer.md
│   └── reviewer.md          → loom/agents/reviewer.md
├── CLAUDE.md                (+ Loom block appended, fenced by markers)
└── settings.json            (+ three hook entries)
```

Three hooks are registered:

| Event | Matcher | Script | Purpose |
|---|---|---|---|
| `SessionStart` | — | `session-start-hook.sh` | Ensure the global memory dir exists, seed `MEMORY.md` if missing, nudge the model to run `memctl refine` when the fleeting backlog crosses a threshold |
| `PostToolUse` | `Write\|Edit` | `post-write-hook.sh` | Reindex the FTS5 store whenever a `*/memory/*.md` file is written |
| `PreCompact` | — | `precompact-sweep-hook.sh` | Spawn a headless Haiku subagent against a snapshot of the transcript to extract memory-worthy moments before context is compacted |

---

## How memory works

### Two tiers, two layers each

Loom organises memory Zettelkasten-style: every tier has a **permanent** layer (curated, indexed, returned by default search) and a **fleeting** layer (liberal capture, not indexed, triaged later).

- **Global** (`~/.claude/memory/`) — facts about you, the user. Loaded into every session. Examples: your role, preferences, cross-cutting external system pointers ("bugs are tracked in Linear project FOO").
- **Project** (`~/.claude/projects/<encoded-cwd>/memory/`) — facts about *this* codebase, this repo, this dataset. Loaded only when cwd matches. Examples: ongoing initiative goals, debug recipes, who's working on what.

Inside each tier:

- **Permanent layer** lives at the tier root. Indexed in `MEMORY.md` (auto-loaded at session start). Returned by `memctl search` by default.
- **Fleeting layer** lives in a `fleeting/` subdirectory. Not indexed in `MEMORY.md`. Excluded from `memctl search` by default. Written by the PreCompact sweep when in-conversation judgment might have missed a memory-worthy moment. Triaged into permanent (or discarded) by `memctl refine`.

Both tiers use the same file format:

```markdown
---
name: feedback-prefer-terse-summaries
description: User wants terse responses, no trailing recap of what just happened
metadata:
  type: feedback
---

When wrapping up a turn, do not summarize what was done — the diff and tool calls already show it.

**Why:** stated explicitly after I gave a multi-paragraph recap of an obvious change.

**How to apply:** end-of-turn ≤ 2 sentences, "what changed + what's next" only.
```

`MEMORY.md` in each tier is a one-line index that is auto-loaded into every session. Memory *bodies* are not — they're retrieved on-demand via the `memory` skill.

### The four types

| Type | What it captures | Lives where |
|---|---|---|
| `user` | Role, preferences, expertise | Global |
| `feedback` | Corrections + non-obvious confirmations, with `**Why:**` and `**How to apply:**` | Global if about you/workflow; project if about a codebase |
| `project` | Non-obvious who/what/why/when about ongoing work | Project |
| `reference` | External system pointers (Linear projects, Grafana dashboards, Slack channels) | Global if cross-cutting; project if repo-specific |

Routing rules in full: `skills/memory/routes.md`.

### memctl

The `memctl` CLI is the single entrypoint for memory operations:

```bash
~/.claude/skills/memory/scripts/memctl search "siriguejo timeout"
~/.claude/skills/memory/scripts/memctl search "auth middleware" --only-fleeting
~/.claude/skills/memory/scripts/memctl read feedback-prefer-terse-summaries
~/.claude/skills/memory/scripts/memctl links besec-8718-revert-lesson
~/.claude/skills/memory/scripts/memctl route "user prefers terse summaries"
~/.claude/skills/memory/scripts/memctl list-fleeting
~/.claude/skills/memory/scripts/memctl refine --dry-run
~/.claude/skills/memory/scripts/memctl refine
~/.claude/skills/memory/scripts/memctl reindex
```

Search hits FTS5 across both tiers (permanent layer only, by default; pass `--include-fleeting` or `--only-fleeting` to widen). `route` applies the routing rules and prints a recommended tier. `list-fleeting` shows what's pending refinement; `refine` spawns a Haiku subagent to triage it.

### The PreCompact sweep (fleeting capture)

When your context is about to be compacted (auto or `/compact`), a headless Claude subagent runs in the background against a snapshot of the transcript. It re-reads the last N turns with fresh eyes, applies a liberal memory-worthiness filter, and writes any survivors into the **fleeting layer** of the appropriate tier — closing the gap where in-conversation judgment missed something.

Fleeting notes are not indexed in `MEMORY.md` and are excluded from `memctl search` by default, so they do not pollute everyday recall. They are normal markdown files with frontmatter, and live in `~/.claude/memory/fleeting/` (global) or `~/.claude/projects/<encoded-cwd>/memory/fleeting/` (project).

Activity is logged to `~/.claude/memory/.precompact-sweep.log`. The hook returns immediately (exit 0) so compaction is not delayed.

### Refinement (`memctl refine`)

Fleeting notes are pre-curation by design — they exist to be triaged. `memctl refine` spawns a headless Haiku subagent that reads every pending fleeting note, groups them by topic, and picks one of:

- **PROMOTE** — write a structured permanent memory in the same tier, add a `MEMORY.md` entry, delete the fleeting source(s).
- **MERGE** — fold the fleeting content into an existing permanent memory, delete the fleeting source(s).
- **DISCARD** — delete a noisy / duplicate / already-known fleeting note.
- **DEFER** — leave the note in place for a later pass.

`--dry-run` plans the actions in `plan` permission mode without writing. Tune the model with `MEMCTL_REFINE_MODEL` (default `claude-haiku-4-5-20251001`).

The `SessionStart` hook counts pending fleeting notes across both tiers and emits a non-blocking nudge into the model's context when the count meets / exceeds `MEMORY_REFINE_NUDGE_THRESHOLD` (default `10`), so refinement does not silently fall off the radar.

---

## How the agent workflow works

For non-trivial implementation tasks, the lead orchestrates a four-stage pipeline:

```
architect ⇄ devils-advocate  (≤ 3 rounds)
             ↓
          implementer  (in an isolated git worktree)
             ↓
          reviewer  (≤ 2 passes)
```

Each stage has its own agent definition in `agents/`:

- **architect** — designs the solution against the codebase's existing patterns. Reads `CLAUDE.md`, searches memory, returns a concrete design with file paths and trade-offs.
- **devils-advocate** — adversarial reviewer of the design. Hunts for hidden coupling, unhandled edges, and prior incidents the design might re-enable. Returns either approval or a list of blocking concerns.
- **implementer** — applies the approved design in a git worktree. Never edits the lead's working copy directly.
- **reviewer** — runs tests and lints, verifies against project rules. Signs off only when everything is green.

**When to use it** — when *any* of:

- The change touches ≥ 3 files.
- It requires an architectural choice (pattern, datastore, service boundary).
- It crosses service boundaries.
- The user asks for "the full workflow" or names an agent.
- It touches load-bearing invariants (auth, payments, transaction functions, scorer registries).

Skip for typos, single-line fixes, README tweaks, and pure research.

**Loop caps** — after 3 architect↔DA rounds without convergence, or 2 implementer passes that still fail review, the lead calls `AskUserQuestion` rather than silently picking a side.

Full playbook: `skills/agent-workflow/SKILL.md`.

---

## Uninstall

```bash
./install.sh --uninstall
```

Removes the symlinks (if they point at this repo), reverts the three hook entries, and strips the Loom block from `CLAUDE.md`. Your `settings.json` is backed up first.

If `install.sh --copy` was used, files were copied rather than linked, so uninstall is best-effort — copies are skipped with a note rather than removed.

---

## License

MIT.
