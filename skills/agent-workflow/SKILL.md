---
name: agent-workflow
description: Multi-agent pipeline (architect → devils-advocate → implementer → reviewer) for non-trivial implementation tasks. Use when the user describes a feature, refactor, or bug fix that involves more than a one-line change or that crosses architectural boundaries. Skip for typos, single-line fixes, and pure research.
---

# Agent Workflow

This skill documents the four-agent pipeline the lead orchestrator runs for non-trivial implementation tasks. It is **not user-invoked** — the lead agent decides when to use it based on the task shape.

The four agents (`architect`, `devils-advocate`, `implementer`, `reviewer`) live in `~/.claude/agents/`. This skill is the playbook that wires them together.

## When to use

Run the full pipeline when the task meets **any** of:

- The change touches **3 or more files**.
- The task involves an **architectural choice** (which pattern, which datastore, which service boundary).
- The change crosses **service boundaries** (one repo's change requires another repo's coordination).
- The user explicitly asks for **"the full workflow"**, **"do this carefully"**, or names one of the agents.
- The change touches **load-bearing invariants** (Datomic transaction functions, scorer registries, auth middleware, payment flows).

**Skip the pipeline** for:

- Typos, comment edits, README tweaks.
- Single-line bug fixes whose root cause is obvious and isolated.
- Pure research / "how does X work?" / "find me Y" questions.
- Tasks the user has already designed in their message and just wants typed up.

If you're unsure: run the pipeline. The cost of a 4-step run is small; the cost of skipping the architect when you needed one is a re-do.

## Task tracking

The lead is the project manager. Subagents are stateless across invocations — they don't know if you're on round 1 or round 3, and they can't see each other's outputs. **You** carry the full pipeline state and make it visible to the user via `TaskCreate` / `TaskUpdate`.

Subagents do **not** call `TaskCreate` or `TaskUpdate` themselves. They report their phase output as markdown; you translate that into task updates.

### When to start the task list

Before spawning the architect for the first time, create one task per pipeline phase:

```
TaskCreate(subject="Design solution",       description="...", activeForm="Designing")
TaskCreate(subject="Stress-test design",    description="...", activeForm="Reviewing design")
TaskCreate(subject="Implement design",      description="...", activeForm="Implementing")
TaskCreate(subject="Verify implementation", description="...", activeForm="Reviewing implementation")
```

Optionally chain them with `addBlockedBy` so the UI shows which task is gated on which. Mark the current phase `in_progress` when you spawn its agent and `completed` when its output is accepted.

### When the architect lists discrete design items

After the architect's first design lands, scan the `## Proposed design` and `## Test plan` sections. If the design has **3 or more discrete enumerable items** (add helper X, modify function Y, write integration test Z), create a `TaskCreate` per item, blocked on the "Implement design" task. The implementer reports back in `## Files changed` — you tick the matching tasks `completed`.

If the design has fewer than 3 items, skip the per-item tasks. The four pipeline tasks are enough.

### Revision rounds

When the architect ↔ DA loop runs more than once:
- Do **not** create new pipeline tasks per round.
- Update the existing "Design solution" task's `description` with `(round N — addressing: <DA concern>)`.
- Same for implementer re-runs: update "Implement design" rather than creating a new task.

This keeps the task list scannable — round counts are inline, not duplicated.

### What the user sees

The task list is rendered in real time in Claude Code. The user can:
- Watch progress without asking.
- Interject ("skip the integration tests" → you `TaskUpdate(status="deleted")` the relevant tasks).
- Re-assign or claim ownership if they want to take over a phase manually.

### Cross-session epic state

Tasks are session-local — when this Claude session ends, the task list is gone. For multi-session work (epics, multi-week migrations), **capture state in memory** instead.

At the end of the pipeline (or whenever you hit a meaningful pause), consider writing a project-tier handoff memory:

```
~/.claude/projects/<encoded-cwd>/memory/project_<epic-name>_handoff.md
```

Following the `blissey` pattern (`project_besec_8718_handoff.md` is a working example): describe what's done, what's blocked, what's next, and any context the next session's lead will need. Then update the project's `MEMORY.md` index with a one-line hook.

The next session's lead does `memctl search "<epic-name> handoff"` and resumes from there.

## Sequence

### Step 0 — Seed the task list

Before spawning anything, run the four `TaskCreate` calls listed in **Task tracking** above so the user can watch progress. Mark "Design solution" as `in_progress` immediately.

### Step 1 — Architect

```
Agent(
  subagent_type = "architect",
  prompt = "<task description>
            <relevant memory hits as name + description only, if you have any>"
)
```

The architect returns a design. Read it. If it has ≥ 3 discrete design items, `TaskCreate` one per item now (blocked on "Implement design").

### Step 2 — Devil's Advocate

```
Agent(
  subagent_type = "devils-advocate",
  prompt = "<task description>
            <architect's design verbatim>"
)
```

The Devil's Advocate returns `approve` or `block`. On `approve`, mark "Design solution" `completed` and "Stress-test design" `completed`; move to Step 4. On `block`, keep both in `in_progress` and continue to Step 3.

### Step 3 — Loop (cap = 3 rounds)

If DA returns `block`, send the design back to the architect with the DA's concerns:

```
Agent(
  subagent_type = "architect",
  prompt = "<task description>
            <prior design>
            <DA's blocking concerns>"
)
```

Then re-run the DA. Repeat **at most 3 architect → DA exchanges total**.

After round 3, if DA still blocks:

```
AskUserQuestion(
  question = "The architect and Devil's Advocate disagree after 3 rounds. <summarize the residual disagreement>. How should I proceed?",
  options = [
    "Go with architect's design (override DA)",
    "Go with DA's preferred approach (have architect rewrite)",
    "Drop this task / I'll think about it",
    "Other"
  ]
)
```

Do not silently pick one side. Surface the disagreement.

### Step 4 — Implementer (in a worktree)

```
Agent(
  subagent_type = "implementer",
  prompt = "<approved design verbatim>",
  isolation = "worktree"
)
```

The `isolation = "worktree"` parameter tells the harness to give the implementer its own git worktree. The implementer's own first action is also to `EnterWorktree` defensively — both belt and suspenders.

The implementer returns the worktree path, branch, files changed, and any deviations. Mark "Implement design" `in_progress` when you spawn it, then `completed` when its output is accepted. For each design-item task (if you created them in Step 1), mark the matching ones `completed` based on the implementer's `## Files changed`.

If the implementer reports deviations flagged as "send back to architect", **stop and re-architect** — do not proceed to the reviewer with a deviated implementation. Reopen "Design solution" (`TaskUpdate(status="in_progress")`) and loop back to Step 1.

### Step 5 — Reviewer

```
Agent(
  subagent_type = "reviewer",
  prompt = "<approved design verbatim>
            <implementer's full report>
            <worktree path>"
)
```

The reviewer returns `pass` or `fail`. On `pass`, mark "Verify implementation" `completed` and move to Step 7. On `fail`, keep it `in_progress`, reopen "Implement design", and continue to Step 6.

### Step 6 — Implementer re-run (cap = 2 implementer passes)

If reviewer returns `fail`, send the findings back to the implementer:

```
Agent(
  subagent_type = "implementer",
  prompt = "<approved design verbatim>
            <reviewer's findings>
            <worktree path — same as before>"
)
```

Then re-run the reviewer. Repeat **at most 2 implementer passes total** (i.e. the original + 1 re-run).

After the 2nd implementer pass, if reviewer still fails:

```
AskUserQuestion(
  question = "The reviewer still flags <issues> after 2 implementer passes. How should I proceed?",
  options = [
    "Accept the worktree as-is (I'll fix the remaining issues myself)",
    "Loop one more time with my hint: <ask user for clarification>",
    "Discard the worktree and re-architect",
    "Other"
  ]
)
```

### Step 7 — Report to user

When the reviewer passes:

```
result: <one-line summary of what was built>

Worktree: <path>
Branch: <name>
<paste implementer's "Files changed" section + reviewer's verdict>

To review: cd <path> && git diff
To merge: <git command suitable for the user's workflow>
```

The user decides whether to merge, push, open a PR, etc. **You do not push or merge automatically.**

### Step 8 — Capture handoff (only if the work spans sessions)

If the pipeline run is one milestone in a longer epic (multi-week migration, multi-PR feature), write a project-tier handoff memory capturing what's done, what's blocked, what's next. See the **Cross-session epic state** subsection above. Skip this step for self-contained tasks that finish in one session.

## Memory handoff

Each agent calls `memctl search` itself — they don't need you to pre-fetch.

But: if **you** (the lead) have already searched memory while parsing the user's task, **paste the top hits' names + descriptions** into the spawned agent's prompt under a heading like:

```
## Memory hits I already found
- <name> — <description>
- <name> — <description>
```

This avoids the agent re-running the same search. **Do not paste full memory bodies** — the agent will `memctl read <name>` itself if it wants the body. Full bodies inflate the prompt unnecessarily.

## What lives where

| Concern                        | Lead | architect | devils-advocate | implementer | reviewer |
|--------------------------------|:----:|:---------:|:---------------:|:-----------:|:--------:|
| Read user's task               |  ✅  |           |                 |             |          |
| Search memory                  |  ✅  |    ✅     |       ✅        |     ✅      |    ✅    |
| **Write memory**               |  ✅  |           |                 |             |          |
| Design the solution            |      |    ✅     |                 |             |          |
| Challenge the design           |      |           |       ✅        |             |          |
| Decide loop termination        |  ✅  |           |                 |             |          |
| Enter worktree                 |      |           |                 |     ✅      |          |
| Edit files                     |      |           |                 |     ✅      |          |
| Run tests / linter             |      |           |                 |             |    ✅    |
| Talk to user                   |  ✅  |           |                 |             |          |
| Push / merge / open PR         | user |           |                 |             |          |

The lead owns user-facing communication and memory writes. Subagents own their phase only.

## Failure modes to watch for

- **Architect designs from imagination** — if the design references a function that doesn't exist, the implementer will catch it and report. Send back to the architect.
- **DA rubber-stamps** — if the DA returns `approve` with empty checklist rows, it didn't actually check. Re-spawn it with the explicit instruction to fill every row.
- **Implementer scope creep** — if the implementer's "Files changed" list is much bigger than the design named, the reviewer should catch it. If you see it, send back to the implementer with a scope-narrowing prompt.
- **Reviewer didn't run tests** — if the `## Test results` section is empty, the reviewer failed. Re-spawn with explicit instruction to run the commands.

## Cost awareness

A full pipeline run can spend 4–10 agent invocations (architect once or twice, DA once or twice, implementer once or twice, reviewer once or twice). For a 1-file fix, this is overkill. The "when to use" rules above exist to keep cost proportional.

If you find yourself running the pipeline for a task and the architect's first design is trivial, that's a signal you should have skipped the pipeline. Note it, finish the run, and recalibrate for the next task.
