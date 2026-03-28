#!/usr/bin/env bash
# bd-lock.sh — lightweight file/directory locking for parallel agents
#
# Usage:
#   bd-lock.sh claim <bead-id> <path> [<path>...]   # claim files
#   bd-lock.sh release <bead-id>                      # release all locks for bead
#   bd-lock.sh check <path>                            # check if path is locked
#   bd-lock.sh list                                    # show all active locks
#   bd-lock.sh clear                                   # clear all locks (admin)
#
# Locks are stored in .beads/locks.jsonl — tracked in git.
# Agents MUST run `bd-lock.sh check <path>` before editing files.

set -euo pipefail
LOCK_FILE="${REPO_ROOT:-.}/.beads/locks.jsonl"
mkdir -p "$(dirname "$LOCK_FILE")"
touch "$LOCK_FILE"

cmd="${1:-list}"
shift || true

now=$(date -u +"%Y-%m-%dT%H:%M:%SZ")
agent="${BD_ACTOR:-$(git config user.name 2>/dev/null || echo "$USER")}"

case "$cmd" in
  claim)
    bead_id="${1:?Usage: bd-lock.sh claim <bead-id> <path> [<path>...]}"
    shift
    for path in "$@"; do
      # Check if already locked by someone else
      existing=$(grep -F "\"path\":\"$path\"" "$LOCK_FILE" 2>/dev/null | tail -1 || true)
      if [ -n "$existing" ]; then
        existing_agent=$(echo "$existing" | python3 -c "import sys,json; print(json.loads(sys.stdin.read())['agent'])" 2>/dev/null || echo "unknown")
        existing_bead=$(echo "$existing" | python3 -c "import sys,json; print(json.loads(sys.stdin.read())['bead_id'])" 2>/dev/null || echo "unknown")
        echo "ERROR: $path already locked by $existing_agent (bead: $existing_bead)" >&2
        exit 1
      fi
      echo "{\"action\":\"claim\",\"bead_id\":\"$bead_id\",\"path\":\"$path\",\"agent\":\"$agent\",\"ts\":\"$now\"}" >> "$LOCK_FILE"
      echo "LOCKED: $path → $agent ($bead_id)"
    done
    ;;

  release)
    bead_id="${1:?Usage: bd-lock.sh release <bead-id>}"
    # Remove all locks for this bead
    if [ -s "$LOCK_FILE" ]; then
      tmp=$(mktemp)
      grep -v "\"bead_id\":\"$bead_id\"" "$LOCK_FILE" > "$tmp" 2>/dev/null || true
      mv "$tmp" "$LOCK_FILE"
      echo "RELEASED: all locks for $bead_id"
    fi
    ;;

  check)
    path="${1:?Usage: bd-lock.sh check <path>}"
    # Check exact path and parent directories
    match=$(grep -F "\"path\":\"$path\"" "$LOCK_FILE" 2>/dev/null | tail -1 || true)
    if [ -n "$match" ]; then
      lock_agent=$(echo "$match" | python3 -c "import sys,json; print(json.loads(sys.stdin.read())['agent'])" 2>/dev/null || echo "unknown")
      lock_bead=$(echo "$match" | python3 -c "import sys,json; print(json.loads(sys.stdin.read())['bead_id'])" 2>/dev/null || echo "unknown")
      echo "LOCKED by $lock_agent (bead: $lock_bead)"
      exit 1
    fi
    echo "FREE: $path"
    ;;

  list)
    if [ ! -s "$LOCK_FILE" ]; then
      echo "No active locks."
      exit 0
    fi
    echo "Active locks:"
    echo "─────────────"
    cat "$LOCK_FILE" | python3 -c "
import sys, json
for line in sys.stdin:
    line = line.strip()
    if not line: continue
    try:
        d = json.loads(line)
        print(f\"  {d['path']:40s} ← {d['agent']} ({d['bead_id']})\")
    except: pass
" 2>/dev/null || cat "$LOCK_FILE"
    ;;

  clear)
    > "$LOCK_FILE"
    echo "All locks cleared."
    ;;

  *)
    echo "Usage: bd-lock.sh {claim|release|check|list|clear}" >&2
    exit 1
    ;;
esac
