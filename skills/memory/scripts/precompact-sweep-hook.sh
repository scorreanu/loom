#!/usr/bin/env bash
# PreCompact memory-sweep hook
#
# Spawns a headless Claude subagent to extract memory-worthy signals from the
# parent session's transcript before context is compacted. Returns immediately
# (exit 0) so compaction proceeds with no added latency; the subagent runs in
# the background against a snapshot of the transcript.
#
# Configured in ~/.claude/settings.json under hooks.PreCompact.
# Sweep prompt lives next to this file as precompact-sweep-prompt.md.
# Activity is logged to ~/.claude/memory/.precompact-sweep.log.

set -u

LOG="$HOME/.claude/memory/.precompact-sweep.log"
PROMPT_FILE="$HOME/.claude/skills/memory/scripts/precompact-sweep-prompt.md"
MODEL="claude-haiku-4-5-20251001"

mkdir -p "$(dirname "$LOG")" 2>/dev/null || true
log() { printf '[%s] %s\n' "$(date -u +%FT%TZ)" "$*" >> "$LOG" 2>/dev/null || true; }

PAYLOAD="$(cat || true)"

# Extract fields from the hook JSON payload. The "trigger" field name is not
# documented for PreCompact at the time of writing; fall back to "source" and
# accept missing values silently.
FIELDS="$(printf '%s' "$PAYLOAD" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    parts = [
        d.get("transcript_path", ""),
        d.get("cwd", ""),
        d.get("session_id", ""),
        d.get("trigger", d.get("source", "")),
    ]
    print("\t".join(parts))
except Exception:
    print("\t\t\t")
' 2>/dev/null || printf '\t\t\t')"

IFS=$'\t' read -r TRANSCRIPT_PATH ORIGINAL_CWD SESSION_ID TRIGGER <<<"$FIELDS"

if [ -z "${TRANSCRIPT_PATH:-}" ] || [ ! -f "$TRANSCRIPT_PATH" ]; then
  log "skip: no usable transcript_path (session=${SESSION_ID:-?})"
  exit 0
fi

if [ ! -f "$PROMPT_FILE" ]; then
  log "skip: prompt file missing at $PROMPT_FILE"
  exit 0
fi

if ! command -v claude >/dev/null 2>&1; then
  log "skip: claude CLI not on PATH"
  exit 0
fi

# Snapshot the transcript so the subagent reads a stable view. The parent
# session will keep appending events (including the compaction summary) to
# the original file; the subagent must not see those as if they were original
# user signal.
SNAPSHOT="$(mktemp -t precompact-sweep.XXXXXX 2>/dev/null)" || {
  log "skip: mktemp failed"
  exit 0
}
mv "$SNAPSHOT" "$SNAPSHOT.jsonl" 2>/dev/null && SNAPSHOT="$SNAPSHOT.jsonl"
cp "$TRANSCRIPT_PATH" "$SNAPSHOT" 2>/dev/null || {
  rm -f "$SNAPSHOT"
  log "skip: failed to snapshot transcript"
  exit 0
}

log "spawn: session=${SESSION_ID:-?} trigger=${TRIGGER:-?} cwd=${ORIGINAL_CWD:-?} snapshot=$SNAPSHOT"

# Build the prompt: template + runtime context, fed to claude via stdin to
# avoid argv length / quoting issues.
{
  cat "$PROMPT_FILE"
  printf 'TRANSCRIPT_SNAPSHOT: %s\n' "$SNAPSHOT"
  printf 'ORIGINAL_CWD: %s\n'       "${ORIGINAL_CWD:-}"
  printf 'SESSION_ID: %s\n'         "${SESSION_ID:-}"
  printf 'TRIGGER: %s\n'            "${TRIGGER:-unknown}"
} > "$SNAPSHOT.prompt"

# Spawn the headless subagent in the background. Set cwd to the parent's so
# that any project-level CLAUDE.md is loaded (the routing rules depend on it).
(
  cd "${ORIGINAL_CWD:-$HOME}" 2>/dev/null || cd "$HOME"

  OUTPUT="$(claude -p "$(cat "$SNAPSHOT.prompt")" \
              --model "$MODEL" \
              --permission-mode acceptEdits \
              2>&1)" \
    && log "done (session=${SESSION_ID:-?}): ${OUTPUT//$'\n'/ | }" \
    || log "fail (session=${SESSION_ID:-?}): ${OUTPUT//$'\n'/ | }"

  rm -f "$SNAPSHOT" "$SNAPSHOT.prompt"
) >/dev/null 2>&1 < /dev/null &
disown 2>/dev/null || true

exit 0
