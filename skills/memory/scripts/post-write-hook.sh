#!/usr/bin/env bash
# PostToolUse hook: reindex the memory FTS5 store after a Write/Edit
# touches a file under any */memory/*.md path.
#
# Reads the Claude Code hook JSON from stdin, extracts tool_input.file_path,
# and silently reindexes in the background if the path is a memory file.
# Always exits 0 so the user's other PostToolUse hooks are unaffected.

set -u

PAYLOAD="$(cat || true)"

# Extract file_path from the hook JSON. Use python over jq to avoid the dep.
FILE_PATH="$(printf '%s' "$PAYLOAD" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    print(d.get("tool_input", {}).get("file_path", ""))
except Exception:
    print("")
' 2>/dev/null || true)"

case "$FILE_PATH" in
  */memory/*.md)
    # Background reindex; detach completely.
    nohup python3 "$HOME/.claude/skills/memory/scripts/reindex.py" >/dev/null 2>&1 &
    disown 2>/dev/null || true
    ;;
esac

exit 0
