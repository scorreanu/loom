#!/usr/bin/env bash
# install.sh — wire Loom into ~/.claude/
#
# Loom is two skills (memory, agent-workflow), four agents, and three hooks.
# This installer links them into the user's Claude Code configuration,
# idempotently patches ~/.claude/settings.json, and (optionally) appends a
# CLAUDE.md snippet so the in-conversation model knows when to invoke them.
#
# Usage:
#   ./install.sh                  link skills+agents, patch settings, append CLAUDE.md
#   ./install.sh --copy           copy instead of symlinking
#   ./install.sh --no-claude-md   skip CLAUDE.md append
#   ./install.sh --dry-run        print what would happen, change nothing
#   ./install.sh --uninstall      remove links, revert settings, strip CLAUDE.md block
#   ./install.sh --help           show this message
#
# Re-running is safe: existing links pointing at this repo are kept, hook
# entries already present are not duplicated, and the CLAUDE.md block is
# matched by its <!-- loom:start --> / <!-- loom:end --> markers.

set -euo pipefail

LOOM_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CLAUDE_DIR="$HOME/.claude"
SETTINGS="$CLAUDE_DIR/settings.json"
CLAUDE_MD="$CLAUDE_DIR/CLAUDE.md"
SNIPPET="$LOOM_DIR/claude-md-snippet.md"

MODE="link"          # link | copy
APPEND_CLAUDE_MD=1
DRY_RUN=0
UNINSTALL=0

# ----- arg parsing -----
while [ $# -gt 0 ]; do
  case "$1" in
    --copy)         MODE="copy" ;;
    --no-claude-md) APPEND_CLAUDE_MD=0 ;;
    --dry-run)      DRY_RUN=1 ;;
    --uninstall)    UNINSTALL=1 ;;
    --help|-h)      sed -n '2,18p' "$0"; exit 0 ;;
    *) echo "unknown flag: $1" >&2; exit 2 ;;
  esac
  shift
done

# ----- output helpers -----
c_green='\033[0;32m'; c_yellow='\033[0;33m'; c_red='\033[0;31m'; c_dim='\033[0;90m'; c_off='\033[0m'
say()  { printf "${c_dim}%s${c_off}\n" "$*"; }
ok()   { printf "${c_green}✓${c_off} %s\n" "$*"; }
warn() { printf "${c_yellow}!${c_off} %s\n" "$*"; }
err()  { printf "${c_red}✗${c_off} %s\n" "$*" >&2; }
run()  { if [ "$DRY_RUN" = 1 ]; then printf "${c_dim}would: %s${c_off}\n" "$*"; else eval "$@"; fi }

# ----- preflight -----
for cmd in jq python3; do
  command -v "$cmd" >/dev/null 2>&1 || { err "$cmd not on PATH — install it and rerun"; exit 1; }
done

if [ ! -d "$CLAUDE_DIR" ]; then
  err "$CLAUDE_DIR does not exist — is Claude Code installed?"
  exit 1
fi

# ----- link/copy/remove helpers -----
# place: install one file or directory at a target path
#   place <source> <target>
place() {
  local src="$1" tgt="$2"
  if [ -L "$tgt" ]; then
    local current; current="$(readlink "$tgt")"
    if [ "$current" = "$src" ]; then
      ok "$tgt → already linked"
      return
    fi
    warn "$tgt exists as a symlink to $current"
    read -r -p "    replace? [y/N] " ans
    [[ "$ans" =~ ^[Yy]$ ]] || { warn "skipped $tgt"; return; }
    run "rm '$tgt'"
  elif [ -e "$tgt" ]; then
    warn "$tgt exists (not a symlink)"
    read -r -p "    move to ${tgt}.pre-loom and continue? [y/N] " ans
    [[ "$ans" =~ ^[Yy]$ ]] || { warn "skipped $tgt"; return; }
    run "mv '$tgt' '${tgt}.pre-loom'"
  fi
  case "$MODE" in
    link) run "ln -s '$src' '$tgt'" ;;
    copy) run "cp -R '$src' '$tgt'" ;;
  esac
  ok "$tgt"
}

# unplace: remove a target if it's our link, or our copy (best-effort)
unplace() {
  local src="$1" tgt="$2"
  if [ -L "$tgt" ] && [ "$(readlink "$tgt")" = "$src" ]; then
    run "rm '$tgt'"
    ok "removed link $tgt"
    if [ -e "${tgt}.pre-loom" ]; then
      run "mv '${tgt}.pre-loom' '$tgt'"
      ok "restored ${tgt}.pre-loom → $tgt"
    fi
  else
    say "skip $tgt (not a Loom link)"
  fi
}

# ----- settings.json patching -----
#
# add_hook <event> <matcher-or-empty> <command>
#   Idempotently insert a hook entry. Detects "already configured" by checking
#   whether the command string appears anywhere under .hooks[<event>][*].hooks[*].command.
add_hook() {
  local event="$1" matcher="${2:-}" cmd="$3"
  local present
  present=$(jq -r --arg e "$event" --arg c "$cmd" '
    [(.hooks[$e] // [])[].hooks[]?.command] | index($c) // "null"
  ' "$SETTINGS")
  if [ "$present" != "null" ]; then
    ok "hook $event → $cmd already configured"
    return
  fi
  local tmp; tmp="$(mktemp)"
  jq --arg e "$event" --arg m "$matcher" --arg c "$cmd" '
    .hooks //= {} |
    .hooks[$e] //= [] |
    .hooks[$e] += [
      (if $m == "" then {hooks: [{type:"command", command:$c}]}
       else            {matcher:$m, hooks: [{type:"command", command:$c}]}
       end)
    ]
  ' "$SETTINGS" > "$tmp"
  if [ "$DRY_RUN" = 1 ]; then
    say "would patch settings: + $event${matcher:+ ($matcher)} $cmd"
    rm -f "$tmp"
  else
    mv "$tmp" "$SETTINGS"
    ok "patched settings: + $event${matcher:+ ($matcher)} $cmd"
  fi
}

# remove_hook <event> <command>
remove_hook() {
  local event="$1" cmd="$2"
  local present
  present=$(jq -r --arg e "$event" --arg c "$cmd" '
    [(.hooks[$e] // [])[].hooks[]?.command] | index($c) // "null"
  ' "$SETTINGS")
  if [ "$present" = "null" ]; then
    say "hook $event → $cmd not present"
    return
  fi
  local tmp; tmp="$(mktemp)"
  jq --arg e "$event" --arg c "$cmd" '
    .hooks[$e] |= ([.[] | (.hooks |= map(select(.command != $c))) | select(.hooks | length > 0)])
    | if (.hooks[$e] | length) == 0 then del(.hooks[$e]) else . end
  ' "$SETTINGS" > "$tmp"
  if [ "$DRY_RUN" = 1 ]; then
    say "would remove hook: $event $cmd"
    rm -f "$tmp"
  else
    mv "$tmp" "$SETTINGS"
    ok "removed hook: $event $cmd"
  fi
}

backup_settings() {
  if [ -f "$SETTINGS" ] && [ "$DRY_RUN" = 0 ]; then
    local stamp; stamp="$(date +%Y%m%d-%H%M%S)"
    cp "$SETTINGS" "$SETTINGS.loom-backup-$stamp"
    say "backed up settings → $SETTINGS.loom-backup-$stamp"
  fi
  if [ ! -f "$SETTINGS" ]; then
    [ "$DRY_RUN" = 0 ] && printf '{}\n' > "$SETTINGS"
  fi
}

# ----- CLAUDE.md snippet -----
LOOM_START="<!-- loom:start -->"
LOOM_END="<!-- loom:end -->"

append_claude_md() {
  [ -f "$SNIPPET" ] || { warn "snippet missing at $SNIPPET — skipping CLAUDE.md"; return; }
  if [ -f "$CLAUDE_MD" ] && grep -qF "$LOOM_START" "$CLAUDE_MD"; then
    ok "CLAUDE.md already contains Loom block"
    return
  fi
  if [ "$DRY_RUN" = 1 ]; then
    say "would append Loom block to $CLAUDE_MD"
    return
  fi
  [ -f "$CLAUDE_MD" ] || touch "$CLAUDE_MD"
  {
    printf '\n%s\n' "$LOOM_START"
    cat "$SNIPPET"
    printf '%s\n' "$LOOM_END"
  } >> "$CLAUDE_MD"
  ok "appended Loom block to $CLAUDE_MD"
}

strip_claude_md() {
  [ -f "$CLAUDE_MD" ] || { say "no CLAUDE.md to strip"; return; }
  if ! grep -qF "$LOOM_START" "$CLAUDE_MD"; then
    say "CLAUDE.md has no Loom block"
    return
  fi
  if [ "$DRY_RUN" = 1 ]; then
    say "would strip Loom block from $CLAUDE_MD"
    return
  fi
  python3 - "$CLAUDE_MD" "$LOOM_START" "$LOOM_END" <<'PY'
import sys, re, pathlib
p, start, end = pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3]
text = p.read_text()
pattern = re.compile(re.escape(start) + r".*?" + re.escape(end) + r"\n?", re.DOTALL)
new = pattern.sub("", text)
# Collapse 3+ blank lines into 2
new = re.sub(r"\n{3,}", "\n\n", new)
p.write_text(new)
PY
  ok "stripped Loom block from $CLAUDE_MD"
}

# ============================================================================
# main
# ============================================================================

if [ "$UNINSTALL" = 1 ]; then
  echo "Uninstalling Loom from $CLAUDE_DIR"
  unplace "$LOOM_DIR/skills/memory"         "$CLAUDE_DIR/skills/memory"
  unplace "$LOOM_DIR/skills/agent-workflow" "$CLAUDE_DIR/skills/agent-workflow"
  for a in architect devils-advocate implementer reviewer; do
    unplace "$LOOM_DIR/agents/$a.md" "$CLAUDE_DIR/agents/$a.md"
  done

  if [ -f "$SETTINGS" ]; then
    backup_settings
    remove_hook SessionStart "$CLAUDE_DIR/skills/memory/scripts/session-start-hook.sh"
    remove_hook PostToolUse  "$CLAUDE_DIR/skills/memory/scripts/post-write-hook.sh"
    remove_hook PreCompact   "$CLAUDE_DIR/skills/memory/scripts/precompact-sweep-hook.sh"
  fi
  strip_claude_md
  ok "uninstall complete"
  exit 0
fi

echo "Installing Loom from $LOOM_DIR → $CLAUDE_DIR"
[ "$MODE" = "link" ] && say "mode: symlink (changes in $LOOM_DIR are picked up live)"
[ "$MODE" = "copy" ] && say "mode: copy"
[ "$DRY_RUN" = 1 ] && warn "DRY RUN — no changes will be made"

run "mkdir -p '$CLAUDE_DIR/skills' '$CLAUDE_DIR/agents'"

# 1. skills
place "$LOOM_DIR/skills/memory"         "$CLAUDE_DIR/skills/memory"
place "$LOOM_DIR/skills/agent-workflow" "$CLAUDE_DIR/skills/agent-workflow"

# 2. agents
for a in architect devils-advocate implementer reviewer; do
  place "$LOOM_DIR/agents/$a.md" "$CLAUDE_DIR/agents/$a.md"
done

# 3. settings.json hooks
backup_settings
add_hook SessionStart ""           "$CLAUDE_DIR/skills/memory/scripts/session-start-hook.sh"
add_hook PostToolUse  "Write|Edit" "$CLAUDE_DIR/skills/memory/scripts/post-write-hook.sh"
add_hook PreCompact   ""           "$CLAUDE_DIR/skills/memory/scripts/precompact-sweep-hook.sh"

# 4. CLAUDE.md snippet
if [ "$APPEND_CLAUDE_MD" = 1 ]; then
  append_claude_md
else
  say "skipped CLAUDE.md (--no-claude-md)"
fi

echo
ok "Loom installed."
say "Open Claude Code, run /hooks once to load the new settings (or restart)."
say "Logs: $CLAUDE_DIR/memory/.precompact-sweep.log"
say "Uninstall: $LOOM_DIR/install.sh --uninstall"
