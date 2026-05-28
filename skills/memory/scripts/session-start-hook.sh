#!/usr/bin/env bash
# SessionStart hook:
#   1. Ensure the global memory tier exists and seed MEMORY.md if missing.
#   2. Count fleeting notes across both tiers; if the total exceeds the
#      threshold, emit a SessionStart hookSpecificOutput JSON object whose
#      additionalContext nudges the model to run `memctl refine`.
# Idempotent. Silent on the happy path (no fleeting backlog). Always exits 0.

set -u

GLOBAL_DIR="$HOME/.claude/memory"
INDEX_FILE="$GLOBAL_DIR/MEMORY.md"
PROJECTS_DIR="$HOME/.claude/projects"
THRESHOLD="${MEMORY_REFINE_NUDGE_THRESHOLD:-10}"

mkdir -p "$GLOBAL_DIR" 2>/dev/null || true

if [ ! -e "$INDEX_FILE" ]; then
  cat > "$INDEX_FILE" <<'EOF'
<!--
Global memory index. Cross-project facts live here.
One line per memory: `- [Title](file.md) — one-line hook`.
Keep under ~200 lines so it stays in the loaded context.

Routing rules (when to put a memory here vs. in a project's memory):
  ~/.claude/skills/memory/routes.md

Fleeting notes (pre-curation captures from PreCompact sweeps) live in
`fleeting/` subdirectories and are NOT listed here. Run
`~/.claude/skills/memory/scripts/memctl refine` to triage them.
-->
EOF
fi

# Count fleeting notes (excluding any stray MEMORY.md). Failures count as zero.
count_fleeting() {
  local n=0
  local f
  if [ -d "$GLOBAL_DIR/fleeting" ]; then
    for f in "$GLOBAL_DIR"/fleeting/*.md; do
      [ -e "$f" ] || continue
      [ "$(basename "$f")" = "MEMORY.md" ] && continue
      n=$((n + 1))
    done
  fi
  if [ -d "$PROJECTS_DIR" ]; then
    for d in "$PROJECTS_DIR"/*/memory/fleeting; do
      [ -d "$d" ] || continue
      for f in "$d"/*.md; do
        [ -e "$f" ] || continue
        [ "$(basename "$f")" = "MEMORY.md" ] && continue
        n=$((n + 1))
      done
    done
  fi
  printf '%s\n' "$n"
}

FLEETING_TOTAL="$(count_fleeting)"

if [ "${FLEETING_TOTAL:-0}" -ge "${THRESHOLD:-10}" ]; then
  # Emit a SessionStart hookSpecificOutput with additionalContext so the
  # model sees the nudge without it appearing as a user turn.
  python3 - "$FLEETING_TOTAL" <<'PY' 2>/dev/null || true
import json, sys
total = sys.argv[1]
msg = (
    f"Memory note: {total} unrefined fleeting memories are pending across the "
    "global and per-project tiers. They were captured by the PreCompact sweep "
    "but have not been triaged. When you have a natural pause, run "
    "`~/.claude/skills/memory/scripts/memctl refine --dry-run` to preview the "
    "decisions, then `memctl refine` to apply them. Fleeting notes do not "
    "appear in MEMORY.md and are excluded from `memctl search` by default."
)
print(json.dumps({
    "hookSpecificOutput": {
        "hookEventName": "SessionStart",
        "additionalContext": msg,
    }
}))
PY
fi

exit 0
