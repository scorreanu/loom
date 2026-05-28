## Memory tiers

Local agent memory lives in two tiers:

- **Global** — `~/.claude/memory/` — loaded into every session regardless of cwd. Cross-project facts about the user, durable preferences, broadly-applicable external system pointers.
- **Project** — `~/.claude/projects/<encoded-cwd>/memory/` — loaded only when cwd matches. Repo-specific facts, debug recipes, project state.

Both tiers use identical markdown + frontmatter conventions. Both `MEMORY.md` indexes auto-load at session start.

For just-in-time retrieval of memory bodies (vs. always-loaded indexes), use the `memory` skill: `~/.claude/skills/memory/scripts/memctl search "<query>"`. The skill also exposes `read`, `links`, `route`, and `reindex` subcommands.

Routing — when writing a new memory, the tier depends on its content:
- `user` type → always **global**.
- `feedback` type → **global** if about the user / workflow / agent itself; **project** if about a codebase or service.
- `project` type → always **project**.
- `reference` type → **global** if the external system is cross-cutting; **project** if specific to one repo / dataset / dashboard.

When ambiguous, prefer **project** (promoting a memory later is easier than demoting it). The `memctl route "<one-line summary>"` helper applies these rules and prints a recommendation.

Full routing table: `~/.claude/skills/memory/routes.md`.

**Subagents**: do **not** auto-load memory files. Pass condensed memory snippets directly in the subagent prompt. If a subagent must search, treat `memctl` as read-only — never have a subagent write memory files.

## Multi-agent workflow

For non-trivial implementation tasks, run the pipeline at `~/.claude/skills/agent-workflow/SKILL.md`:

  **architect → devils-advocate** (cap 3 rounds) **→ implementer** (in worktree) **→ reviewer** (cap 2 passes)

The four agents live in `~/.claude/agents/` (`architect.md`, `devils-advocate.md`, `implementer.md`, `reviewer.md`). The lead orchestrates the pipeline directly via the `Agent` tool — no slash command needed.

Use it when **any** of:
- The change touches ≥ 3 files.
- The task requires an architectural choice (pattern, datastore, service boundary).
- The change crosses service boundaries.
- The user asks for "the full workflow" / "do this carefully" / names an agent.
- The change touches load-bearing invariants (transaction functions, scorer registries, auth, payments).

Skip the pipeline for typos, single-line fixes, README tweaks, and pure research.

**Memory handoff**: pass the *names* of memory hits you've already found into the spawned agent's prompt (not full bodies). Each agent calls `memctl search` itself for anything else it needs.

**Loop termination**: after 3 architect↔DA rounds without convergence, or 2 implementer passes that still fail review, call `AskUserQuestion` rather than silently picking a side.
