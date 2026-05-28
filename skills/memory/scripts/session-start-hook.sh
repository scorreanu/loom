#!/usr/bin/env bash
# SessionStart hook: ensure the global memory tier exists.
# Idempotent. Silent. Always exits 0.

set -u

GLOBAL_DIR="$HOME/.claude/memory"
INDEX_FILE="$GLOBAL_DIR/MEMORY.md"

mkdir -p "$GLOBAL_DIR" 2>/dev/null || true

if [ ! -e "$INDEX_FILE" ]; then
  cat > "$INDEX_FILE" <<'EOF'
<!--
Global memory index. Cross-project facts live here.
One line per memory: `- [Title](file.md) — one-line hook`.
Keep under ~200 lines so it stays in the loaded context.

Routing rules (when to put a memory here vs. in a project's memory):
  ~/.claude/skills/memory/routes.md
-->
EOF
fi

exit 0
