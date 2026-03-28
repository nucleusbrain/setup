#!/usr/bin/env bash
# cleanup-sessions.sh — Merge completed worktrees back to main and clean up
#
# Usage:
#   ./scripts/cleanup-sessions.sh [tmux-session]    # default: eng
#   ./scripts/cleanup-sessions.sh --all              # clean all enterprise-ai worktrees
#
# For each worktree:
#   1. Check if branch has commits ahead of main
#   2. Merge into main (or flag conflicts)
#   3. Release bd-locks
#   4. Remove worktree + delete branch

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
TMUX_SESSION="${1:-eng}"

R="\033[0m"; B="\033[1m"; G="\033[32m"; Y="\033[33m"; C="\033[36m"; RD="\033[31m"

cd "$REPO_DIR"
git checkout main 2>/dev/null
git pull origin main 2>/dev/null || true

# Kill tmux session if still running
if [ "$TMUX_SESSION" != "--all" ]; then
    tmux kill-session -t "$TMUX_SESSION" 2>/dev/null && \
        echo -e "${Y}Killed tmux session '${TMUX_SESSION}'${R}" || true
fi

echo -e "${B}Cleaning up worktrees...${R}"
echo ""

# Find all enterprise-ai worktrees
MERGED=0
FAILED=0
CLEANED=0

for wt_dir in "$REPO_DIR"/../enterprise-ai-wt-*/; do
    [ -d "$wt_dir" ] || continue
    wt_dir=$(cd "$wt_dir" && pwd)
    wt_name=$(basename "$wt_dir")
    short="${wt_name#enterprise-ai-wt-}"
    branch="feature/${short}"

    echo -e "${C}${wt_name}${R} (${branch})"

    # Check for uncommitted changes
    if [ -n "$(git -C "$wt_dir" status --porcelain 2>/dev/null)" ]; then
        echo -e "  ${RD}✘ Has uncommitted changes — skipping${R}"
        echo -e "    cd ${wt_dir} && git status"
        FAILED=$((FAILED + 1))
        continue
    fi

    # Check if branch has commits ahead of main
    ahead=$(git log --oneline "main..${branch}" 2>/dev/null | wc -l)
    if [ "$ahead" -eq 0 ]; then
        echo -e "  ${Y}No commits ahead of main — removing empty worktree${R}"
    else
        echo -e "  ${G}${ahead} commits to merge${R}"
        # Try merge
        if git merge "$branch" --no-edit 2>&1; then
            echo -e "  ${G}✓ Merged into main${R}"
            MERGED=$((MERGED + 1))
        else
            echo -e "  ${RD}✘ Merge conflict — resolve manually:${R}"
            echo -e "    git merge --abort  # then manually merge"
            git merge --abort 2>/dev/null || true
            FAILED=$((FAILED + 1))
            continue
        fi
    fi

    # Release locks for any bead ID matching the short name
    bead_id=$(echo "$short" | tr '-' '.')
    "$SCRIPT_DIR/bd-lock.sh" release "$bead_id" 2>/dev/null || true

    # Remove worktree + branch
    git worktree remove "$wt_dir" --force 2>/dev/null && \
        echo -e "  ${G}✓ Worktree removed${R}" || \
        echo -e "  ${Y}⚠ Worktree removal failed (may need manual cleanup)${R}"

    git branch -d "$branch" 2>/dev/null && \
        echo -e "  ${G}✓ Branch deleted${R}" || \
        git branch -D "$branch" 2>/dev/null || true

    CLEANED=$((CLEANED + 1))
    echo ""
done

# Push if we merged anything
if [ "$MERGED" -gt 0 ]; then
    echo -e "${C}Pushing main...${R}"
    git push origin main && echo -e "${G}✓ Pushed${R}" || echo -e "${RD}Push failed${R}"
fi

echo ""
echo -e "${B}Summary: ${G}${MERGED} merged${R}, ${CLEANED} cleaned, ${RD}${FAILED} need attention${R}"
