#!/usr/bin/env bash
# deploy-sessions.sh — Batch-launch parallel Claude Code engineering sessions
#
# Each session gets its own git worktree + tmux pane, runs with
# --dangerously-skip-permissions, and auto-claims its bead + locks dirs.
#
# Usage:
#   ./scripts/deploy-sessions.sh <bead-id> [<bead-id>...]   # launch specific beads
#   ./scripts/deploy-sessions.sh --top N                      # launch top N ready beads
#   ./scripts/deploy-sessions.sh --top 4 --agent engineering  # filter by pillar agent
#   ./scripts/deploy-sessions.sh --dry-run <bead-id>...       # preview without launching
#
# Options:
#   --top N          Pick top N ready beads by priority (default: pick from args)
#   --agent NAME     Claude agent to use (default: engineering)
#   --model MODEL    Model override (default: claude-opus-4-6)
#   --effort LEVEL   Effort level (default: high)
#   --max-turns N    Max turns per session (default: 200)
#   --budget USD     Max cost per session (default: 5.0)
#   --session NAME   tmux session name (default: eng)
#   --dry-run        Show what would launch without doing it
#   --no-lock        Skip directory locking (trust worktree isolation)
#
# Each session runs in a tmux pane inside the given session name.
# Monitor: tmux attach -t eng

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

# Defaults
AGENT="engineering"
MODEL="claude-opus-4-6"
EFFORT="high"
MAX_TURNS=200
MAX_BUDGET="5.0"
TMUX_SESSION="eng"
DRY_RUN=false
NO_LOCK=false
TOP_N=0
BEAD_IDS=()

# Parse args
while [[ $# -gt 0 ]]; do
    case "$1" in
        --top)       TOP_N="$2"; shift 2 ;;
        --agent)     AGENT="$2"; shift 2 ;;
        --model)     MODEL="$2"; shift 2 ;;
        --effort)    EFFORT="$2"; shift 2 ;;
        --max-turns) MAX_TURNS="$2"; shift 2 ;;
        --budget)    MAX_BUDGET="$2"; shift 2 ;;
        --session)   TMUX_SESSION="$2"; shift 2 ;;
        --dry-run)   DRY_RUN=true; shift ;;
        --no-lock)   NO_LOCK=true; shift ;;
        eai-*)       BEAD_IDS+=("$1"); shift ;;
        *)           echo "Unknown arg: $1" >&2; exit 1 ;;
    esac
done

# Colors
R="\033[0m"; B="\033[1m"; G="\033[32m"; Y="\033[33m"; C="\033[36m"; RD="\033[31m"

# --- Resolve bead list ---
if [[ ${#BEAD_IDS[@]} -eq 0 && "$TOP_N" -eq 0 ]]; then
    echo -e "${RD}Error: provide bead IDs or --top N${R}" >&2
    echo "Usage: deploy-sessions.sh [--top N] [bead-id...]" >&2
    exit 1
fi

if [[ "$TOP_N" -gt 0 ]]; then
    echo -e "${C}Fetching top ${TOP_N} ready beads...${R}"
    mapfile -t READY_RAW < <(cd "$REPO_DIR" && bd ready 2>/dev/null | grep -oP 'eai-[a-z0-9.]+' | head -n "$TOP_N")
    if [[ ${#READY_RAW[@]} -eq 0 ]]; then
        echo -e "${Y}No ready beads found.${R}"
        exit 0
    fi
    BEAD_IDS=("${READY_RAW[@]}")
fi

echo -e "${B}Deploying ${#BEAD_IDS[@]} engineering sessions${R}"
echo ""

# --- Gather bead metadata + detect scope conflicts ---
declare -A BEAD_TITLES
declare -A BEAD_DIRS
CONFLICT=false

for bid in "${BEAD_IDS[@]}"; do
    info=$(cd "$REPO_DIR" && bd show "$bid" 2>/dev/null || echo "")
    title=$(echo "$info" | head -5 | grep -iP '(title|TITLE|^[A-Z])' | head -1 | sed 's/.*: //' || echo "$bid")
    [ -z "$title" ] && title="$bid"
    BEAD_TITLES[$bid]="$title"

    # Infer likely directories from bead description/title
    desc=$(echo "$info" | tr '\n' ' ')
    dirs=""
    # Match src/ paths mentioned in description
    for match in $(echo "$desc" | grep -oP 'src/[a-z_/]+' | sort -u); do
        dirs="${dirs}${match} "
    done
    # Match scripts/ paths
    for match in $(echo "$desc" | grep -oP 'scripts/[a-z_.-]+' | sort -u); do
        dirs="${dirs}${match} "
    done
    # Fallback: infer from pillar
    if [ -z "$dirs" ]; then
        pillar=$(cd "$REPO_DIR" && python3 scripts/infer_parent.py "$title" 2>/dev/null | grep -oP 'pillar=\K\w+' || echo "engineering")
        case "$pillar" in
            engineering)       dirs="src/enterprise_ai/orchestrator" ;;
            data)              dirs="src/enterprise_ai/brain" ;;
            product)           dirs="src/enterprise_ai/dashboard" ;;
            revenue)           dirs="src/enterprise_ai/distribution" ;;
            customer_success)  dirs="src/enterprise_ai/cs" ;;
            operations)        dirs="src/enterprise_ai/ops" ;;
            people)            dirs="src/enterprise_ai/people" ;;
            *)                 dirs="src/enterprise_ai" ;;
        esac
    fi
    BEAD_DIRS[$bid]="$dirs"
done

# Check for directory overlaps between beads
for i in "${!BEAD_IDS[@]}"; do
    for j in "${!BEAD_IDS[@]}"; do
        [[ "$i" -ge "$j" ]] && continue
        bid_a="${BEAD_IDS[$i]}"
        bid_b="${BEAD_IDS[$j]}"
        for dir_a in ${BEAD_DIRS[$bid_a]}; do
            for dir_b in ${BEAD_DIRS[$bid_b]}; do
                # Check if one is a prefix of the other
                if [[ "$dir_a" == "$dir_b"* || "$dir_b" == "$dir_a"* ]]; then
                    echo -e "${Y}⚠ Scope overlap: ${bid_a} (${dir_a}) ↔ ${bid_b} (${dir_b})${R}"
                    echo -e "  ${bid_a}: ${BEAD_TITLES[$bid_a]}"
                    echo -e "  ${bid_b}: ${BEAD_TITLES[$bid_b]}"
                    echo -e "  Worktrees isolate files, but merges may conflict."
                    CONFLICT=true
                fi
            done
        done
    done
done

# Print launch plan
echo -e "${B}Launch plan:${R}"
for bid in "${BEAD_IDS[@]}"; do
    echo -e "  ${C}${bid}${R} — ${BEAD_TITLES[$bid]}"
    echo -e "    ${G}scope:${R} ${BEAD_DIRS[$bid]}"
done
echo ""

if $CONFLICT; then
    echo -e "${Y}Scope overlaps detected — sessions will still work (separate worktrees)${R}"
    echo -e "${Y}but merging back to main may require conflict resolution.${R}"
    echo ""
fi

if $DRY_RUN; then
    echo -e "${Y}--dry-run: stopping here${R}"
    exit 0
fi

# --- Claim beads + lock dirs ---
echo -e "${C}Claiming beads...${R}"
cd "$REPO_DIR"
for bid in "${BEAD_IDS[@]}"; do
    bd update "$bid" --status=in_progress 2>/dev/null && \
        echo -e "  ${G}✓${R} ${bid} → in_progress" || \
        echo -e "  ${Y}⚠${R} ${bid} — already claimed or not found"

    if ! $NO_LOCK && [ -n "${BEAD_DIRS[$bid]}" ]; then
        "$SCRIPT_DIR/bd-lock.sh" claim "$bid" ${BEAD_DIRS[$bid]} 2>/dev/null && \
            echo -e "  ${G}✓${R} locked: ${BEAD_DIRS[$bid]}" || \
            echo -e "  ${Y}⚠${R} lock failed (may already be locked)"
    fi
done
echo ""

# --- Create worktrees + build prompts ---
declare -A WT_PATHS

for bid in "${BEAD_IDS[@]}"; do
    short=$(echo "$bid" | tr '.' '-')
    wt_path="${REPO_DIR}/../enterprise-ai-wt-${short}"
    branch="feature/${short}"

    if [ -d "$wt_path" ]; then
        echo -e "${Y}Worktree already exists: ${wt_path} — reusing${R}"
    else
        git -C "$REPO_DIR" worktree add "$wt_path" -b "$branch" origin/main 2>/dev/null || \
        git -C "$REPO_DIR" worktree add "$wt_path" "$branch" 2>/dev/null || {
            echo -e "${RD}Failed to create worktree for ${bid}${R}" >&2
            continue
        }
        echo -e "  ${G}✓${R} worktree: ${wt_path} (${branch})"
    fi
    WT_PATHS[$bid]="$wt_path"
done
echo ""

# --- Build tmux windows: one new window per bead ---
# Create session if it doesn't exist, otherwise add windows to it
if ! tmux has-session -t "$TMUX_SESSION" 2>/dev/null; then
    tmux new-session -d -s "$TMUX_SESSION" -n "_lobby"
    sleep 0.3
    echo -e "${B}Created tmux session '${TMUX_SESSION}'${R}"
else
    echo -e "${B}Adding to existing tmux session '${TMUX_SESSION}'${R}"
fi

echo -e "${B}Launching ${#BEAD_IDS[@]} new windows...${R}"

WIN_IDX=0
for bid in "${BEAD_IDS[@]}"; do
    wt="${WT_PATHS[$bid]:-}"
    [ -z "$wt" ] && continue

    title="${BEAD_TITLES[$bid]}"
    dirs="${BEAD_DIRS[$bid]}"
    branch="feature/$(echo "$bid" | tr '.' '-')"

    # Write prompt to a temp file to avoid shell escaping hell
    PROMPT_FILE="/tmp/claude-prompt-${bid}.txt"
    cat > "$PROMPT_FILE" <<PROMPT
You are working on bead ${bid}: ${title}.
Your worktree is at ${wt} on branch ${branch}.
Focus ONLY on directories: ${dirs}.

Run bd show ${bid} first to get full details.
Commit early and often with conventional commits.
When done: push your branch with git push -u origin ${branch}, then run bd close ${bid}.
Do NOT touch files outside your scope.
PROMPT

    # Build the claude command — read prompt from file
    CLAUDE_CMD="cd '${wt}' && claude --dangerously-skip-permissions --model ${MODEL} --agent ${AGENT} --max-turns ${MAX_TURNS} --effort ${EFFORT} -p \"\$(cat ${PROMPT_FILE})\""

    # tmux treats dots as pane separators, so use dashes in window names
    win_name=$(echo "$bid" | tr '.' '-')

    # Always create a new window (appends to session)
    tmux new-window -t "$TMUX_SESSION" -n "$win_name"
    sleep 0.3
    tmux send-keys -t "${TMUX_SESSION}:${win_name}" "$CLAUDE_CMD" C-m

    WIN_IDX=$((WIN_IDX + 1))
    echo -e "  ${G}▶${R} ${bid} — window ${win_name}"
done

echo ""
echo -e "${B}${G}All ${#BEAD_IDS[@]} sessions launched.${R}"
echo ""
echo -e "  ${C}tmux attach -t ${TMUX_SESSION}${R}     — view all sessions"
echo -e "  ${C}tmux select-window -t ${TMUX_SESSION}:0${R} — jump to first window"
echo -e "  ${C}Ctrl-b n / Ctrl-b p${R}        — next/prev window"
echo -e "  ${C}Ctrl-b o${R}                    — cycle panes"
echo ""
echo -e "${Y}When sessions complete, merge back:${R}"
echo -e "  cd ${REPO_DIR}"
for bid in "${BEAD_IDS[@]}"; do
    short=$(echo "$bid" | tr '.' '-')
    echo -e "  git merge feature/${short}"
done
echo -e "  git push origin main"
echo ""
echo -e "${Y}Cleanup worktrees:${R}"
echo -e "  ${SCRIPT_DIR}/cleanup-sessions.sh ${TMUX_SESSION}"
