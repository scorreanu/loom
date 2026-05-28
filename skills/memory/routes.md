# Memory routing rules — global vs project

Two tiers exist:

- **global** — `~/.claude/memory/` — loaded into every session, regardless of cwd. Cross-project, cross-repo, cross-time facts.
- **project** — `~/.claude/projects/<encoded-cwd>/memory/` — loaded only in sessions whose cwd matches. Repo-specific facts.

Each tier has two layers — **permanent** (the tier root, indexed in `MEMORY.md`) and **fleeting** (the `fleeting/` subdir, written by the PreCompact sweep, triaged by `memctl refine`). The routing rules below apply to both layers: a fleeting note belongs in the same tier where its eventual permanent form would live. Only the directory differs.

When writing a new memory, choose the tier from the table below. When the call is ambiguous, prefer **project** — promoting later is cheap; demoting a global memory after it's been relied on across sessions is harder.

## Decision table

| Memory content                                                                          | Tier    | Type              |
|-----------------------------------------------------------------------------------------|---------|-------------------|
| Who the user is — name, role, team, location, languages                                 | global  | user              |
| Durable user preferences — communication style, format choices, terseness              | global  | feedback          |
| How the user wants to work in general — "always do X before Y"                          | global  | feedback          |
| External system pointer that applies broadly — Linear workspace, top-level Slack room  | global  | reference         |
| Lesson learned about *how to work* with the agent / tooling itself                     | global  | feedback          |
| Architecture / quick-ref for one service or repo                                        | project | project           |
| Debug recipe or playbook for one service                                                | project | reference         |
| Current state of an epic / blocker / handoff                                            | project | project           |
| External system pointer specific to one project's data (a Grafana board, a JQL query)  | project | reference         |
| Lesson learned that's specific to one codebase or one stack of services                 | project | feedback          |
| Convention or coding style for one repo                                                 | project | feedback          |

## Heuristics for the gray zone

- Would this memory still be useful if the user switched jobs / repos? → **global**
- Does the memory mention specific service names, file paths, or repo names as load-bearing nouns? → **project**
- Is the memory about *the user* (their habits, preferences, identity)? → **global**
- Is the memory about *a thing the user works on* (a service, a feature, an epic)? → **project**
- Epic-scoped memory that may span multiple repos? → **project** in the primary repo's tier, with `epic: <KEY>` in frontmatter so FTS finds it later from any cwd.

## When in doubt

Run:

```bash
~/.claude/skills/memory/scripts/memctl route "<one-line summary of the memory>"
```

The script prints the recommendation plus the rule that triggered it.
