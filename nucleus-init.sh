#!/usr/bin/env bash
# nucleus-init.sh — Bootstrap Nucleus into any existing repo
#
# Usage:
#   nucleus init                           # Interactive setup in current directory
#   nucleus init --api http://localhost:8100  # Specify Nucleus API endpoint
#   nucleus init --instance agfarms        # Specify instance ID
#   nucleus init --skip-beads              # Don't initialize beads (already done)
#   nucleus init --yes                     # Non-interactive (auto-merge existing agents)
#
# What this does:
#   1. Detects project stack (package.json, Cargo.toml, pyproject.toml, etc.)
#   2. Initializes beads (bd init + bd setup claude) if not already done
#   3. Creates .claude/agents/ with Nucleus + 7 pillar agent definitions
#   4. Creates .nucleus/config.json with instance connection info
#   5. Verifies connection to Nucleus API (if running)
#
# Org mode (auto-detected when cwd has no .git but subdirs do):
#   - Scans for git repos up to 2 levels deep
#   - Creates shared .beads/ and .claude/agents/ at org root
#   - Wires each sub-repo via .claude/settings.local.json:
#     - agentDefinitionsDir → shared agents
#     - env: NUCLEUS_MODE, NUCLEUS_ORG_ROOT, NUCLEUS_ORG_NAME, NUCLEUS_REPO_STACK
#   - Creates org-root .claude/settings.local.json with env vars
#   - Generates org-level CLAUDE.md (repo table, getting started)
#   - Creates .nucleus/config.json with all repos + per-repo stack details
#
# After running this, you can:
#   claude --agent nucleus    # Start the AI CEO
#   claude --agent engineering  # Start an engineering agent
#   bd ready                  # See available work

set -euo pipefail

CYAN='\033[36m'
GREEN='\033[32m'
YELLOW='\033[33m'
RED='\033[31m'
DIM='\033[90m'
BOLD='\033[1m'
RESET='\033[0m'

ok()   { echo -e "${GREEN}  [OK] $*${RESET}"; }
warn() { echo -e "${YELLOW}  [!!] $*${RESET}"; }
err()  { echo -e "${RED}  [ERR] $*${RESET}"; }
info() { echo -e "  ${DIM}$*${RESET}"; }
step() { echo -e "\n${CYAN}${BOLD}==> $*${RESET}"; }

# ── Defaults ──────────────────────────────────────────────────────────────────

NUCLEUS_API="${NUCLEUS_API:-}"
INSTANCE_ID="${INSTANCE_ID:-}"
SKIP_BEADS=false
YES_FLAG=false
PROJECT_DIR="$(pwd)"
ENTERPRISE_AI_DIR=""

# Find the enterprise-ai installation
for dir in \
    "${ENTERPRISE_AI_HOME:-}" \
    "$(dirname "$(dirname "$(readlink -f "$0" 2>/dev/null || echo "$0")")")" \
    "$HOME/Code/enterprise-ai" \
    "$HOME/enterprise-ai" \
    "/opt/enterprise-ai"; do
    if [ -n "$dir" ] && [ -d "$dir/setup/agents" ]; then
        ENTERPRISE_AI_DIR="$dir"
        break
    fi
done

# ── Parse args ────────────────────────────────────────────────────────────────

while [[ $# -gt 0 ]]; do
    case $1 in
        --api)          NUCLEUS_API="$2"; shift 2 ;;
        --instance)     INSTANCE_ID="$2"; shift 2 ;;
        --skip-beads)   SKIP_BEADS=true; shift ;;
        --yes|-y)       YES_FLAG=true; shift ;;
        --dir)          PROJECT_DIR="$2"; shift 2 ;;
        -h|--help)
            echo "Usage: $0 [--api URL] [--instance ID] [--skip-beads] [--yes] [--dir PATH]"
            echo ""
            echo "  --api URL       Nucleus API endpoint (default: http://localhost:8100)"
            echo "  --instance ID   Instance ID (default: directory name)"
            echo "  --skip-beads    Don't initialize beads (if already using bd)"
            echo "  --yes, -y       Non-interactive mode (defaults: merge agents, install hooks)"
            echo "  --dir PATH      Project directory (default: current directory)"
            exit 0
            ;;
        *)              err "Unknown option: $1"; exit 1 ;;
    esac
done

cd "$PROJECT_DIR"

# ── Org-mode detection ──────────────────────────────────────────────────────
# If cwd is NOT a git repo but contains subdirs that ARE git repos → org mode

ORG_MODE=false
if [ ! -d ".git" ] && find . -maxdepth 3 -name ".git" -type d 2>/dev/null | grep -q .; then
    ORG_MODE=true
fi

# ── Derive prefix from directory name ───────────────────────────────────────
# DerbyFish → dfi, AGFarms → agf, MyOrg → myo
derive_prefix() {
    echo "$1" | tr -d -c '[:alnum:]' | tr '[:upper:]' '[:lower:]' | head -c 3
}

# ── Agent overwrite detection ──────────────────────────────────────────────
# Checks if .claude/agents/ exists and prompts for merge/replace/skip.
# Usage: resolve_agent_strategy <agents_dir>
# Sets AGENT_STRATEGY to one of: merge, replace, skip
# In --yes mode, defaults to "merge" (safest non-destructive option).
resolve_agent_strategy() {
    local agents_dir="$1"
    AGENT_STRATEGY="replace"  # default: no existing agents → fresh install

    if [ -d "$agents_dir" ]; then
        local existing_count
        existing_count=$(ls "$agents_dir"/*.md 2>/dev/null | wc -l)

        if [ "$existing_count" -gt 0 ]; then
            local existing_files
            existing_files=$(ls "$agents_dir"/*.md 2>/dev/null | xargs -n1 basename | sed 's/\.md$//' | tr '\n' ', ' | sed 's/,$//')

            echo ""
            warn "Existing agent definitions found in ${agents_dir}/"
            info "${existing_count} agents: ${existing_files}"
            echo ""

            if $YES_FLAG; then
                AGENT_STRATEGY="merge"
                info "Non-interactive mode: defaulting to Merge (keep existing, add missing)"
            else
                echo -e "  ${BOLD}How should we handle existing agents?${RESET}"
                echo ""
                echo -e "    ${CYAN}1) Merge${RESET}   — keep your customized agents, only add missing ones"
                echo -e "    ${CYAN}2) Replace${RESET} — overwrite all ${existing_count} agents with fresh templates"
                echo -e "    ${CYAN}3) Skip${RESET}    — leave .claude/agents/ completely untouched"
                echo ""
                read -rp "  Choice [1/2/3] (default: 1 — Merge): " agent_choice
                agent_choice="${agent_choice:-1}"

                case "$agent_choice" in
                    1|[Mm]erge|[Mm])   AGENT_STRATEGY="merge" ;;
                    2|[Rr]eplace|[Rr]) AGENT_STRATEGY="replace" ;;
                    3|[Ss]kip|[Ss])    AGENT_STRATEGY="skip" ;;
                    *)
                        warn "Invalid choice '${agent_choice}' — defaulting to Merge"
                        AGENT_STRATEGY="merge"
                        ;;
                esac
            fi

            ok "Agent strategy: ${AGENT_STRATEGY}"
        fi
    fi
}

# ── Stack detection for a single directory ──────────────────────────────────
# Sets STACK, PKG_MANAGER, TEST_CMD, LINT_CMD, BUILD_CMD for the given dir
detect_stack_in_dir() {
    local dir="$1"
    local _stack="" _pkg="" _test="" _lint="" _build="" _files=""

    if [ -f "$dir/package.json" ]; then
        _stack="node"; _pkg="npm"; _files="package.json"
        [ -f "$dir/bun.lockb" ] && _pkg="bun"
        [ -f "$dir/pnpm-lock.yaml" ] && _pkg="pnpm"
        [ -f "$dir/yarn.lock" ] && _pkg="yarn"
        grep -q '"next"' "$dir/package.json" 2>/dev/null && _stack="nextjs"
        grep -q '"react"' "$dir/package.json" 2>/dev/null && [ "$_stack" = "node" ] && _stack="react"
        grep -q '"vue"' "$dir/package.json" 2>/dev/null && _stack="vue"
        grep -q '"svelte"' "$dir/package.json" 2>/dev/null && _stack="svelte"
        grep -q '"test"' "$dir/package.json" 2>/dev/null && _test="${_pkg} test"
        grep -q '"lint"' "$dir/package.json" 2>/dev/null && _lint="${_pkg} run lint"
        _build="${_pkg} run build"
    elif [ -f "$dir/pyproject.toml" ] || [ -f "$dir/setup.py" ] || [ -f "$dir/requirements.txt" ]; then
        _stack="python"; _pkg="pip"; _files="pyproject.toml"
        [ -f "$dir/pyproject.toml" ] && grep -q '\[tool.poetry\]' "$dir/pyproject.toml" 2>/dev/null && _pkg="poetry"
        [ -f "$dir/Pipfile" ] && _pkg="pipenv"
        [ -f "$dir/uv.lock" ] && _pkg="uv"
        _test="python -m pytest tests/ -v"; _lint="ruff check ."
    elif [ -f "$dir/Cargo.toml" ]; then
        _stack="rust"; _pkg="cargo"; _files="Cargo.toml"
        _test="cargo test"; _lint="cargo clippy"; _build="cargo build"
    elif [ -f "$dir/go.mod" ]; then
        _stack="go"; _pkg="go"; _files="go.mod"
        _test="go test ./..."; _lint="golangci-lint run"; _build="go build ./..."
    elif [ -f "$dir/Gemfile" ]; then
        _stack="ruby"; _pkg="bundler"; _files="Gemfile"
    else
        _stack="unknown"; _pkg=""; _files=""
    fi

    # Return as pipe-separated string
    echo "${_stack}|${_pkg}|${_test}|${_lint}|${_build}|${_files}"
}

# ════════════════════════════════════════════════════════════════════════════
# ORG MODE
# ════════════════════════════════════════════════════════════════════════════

if $ORG_MODE; then
    ORG_NAME="$(basename "$PROJECT_DIR")"
    ORG_PREFIX="$(derive_prefix "$ORG_NAME")"

    echo -e "${CYAN}${BOLD}"
    echo "  Nucleus Init (org mode)"
    echo -e "  Bootstrapping AI orchestration across: ${PROJECT_DIR}${RESET}"
    echo ""

    # ── Step 1: Discover repos ──────────────────────────────────────────────
    step "Discovering repositories"

    REPO_DIRS=()
    while IFS= read -r gitdir; do
        repo="$(dirname "$gitdir")"
        repo="${repo#./}"          # strip leading ./
        [ "$repo" = "." ] && continue
        REPO_DIRS+=("$repo")
    done < <(find . -maxdepth 3 -name ".git" -type d 2>/dev/null | sort)

    if [ ${#REPO_DIRS[@]} -eq 0 ]; then
        err "No git repositories found under ${PROJECT_DIR}"
        exit 1
    fi

    echo ""
    echo "  Found ${#REPO_DIRS[@]} repositories:"
    for i in "${!REPO_DIRS[@]}"; do
        local_stack="$(detect_stack_in_dir "${REPO_DIRS[$i]}" | cut -d'|' -f1)"
        echo -e "    ${BOLD}$((i+1))${RESET}  ${REPO_DIRS[$i]}  ${DIM}(${local_stack})${RESET}"
    done
    echo ""

    # ── Step 2: Select repos ────────────────────────────────────────────────
    if $YES_FLAG; then
        wire_all="Y"
    else
        read -rp "  Wire all repos? [Y/n] " wire_all
        wire_all="${wire_all:-Y}"
    fi

    SELECTED_REPOS=()
    if [[ "$wire_all" =~ ^[Yy]$ ]] || [ -z "$wire_all" ]; then
        SELECTED_REPOS=("${REPO_DIRS[@]}")
    else
        echo "  Enter repo numbers (space-separated), e.g. 1 3 4:"
        read -rp "  > " selections
        for num in $selections; do
            idx=$((num - 1))
            if [ $idx -ge 0 ] && [ $idx -lt ${#REPO_DIRS[@]} ]; then
                SELECTED_REPOS+=("${REPO_DIRS[$idx]}")
            else
                warn "Skipping invalid number: $num"
            fi
        done
    fi

    if [ ${#SELECTED_REPOS[@]} -eq 0 ]; then
        err "No repos selected"
        exit 1
    fi

    ok "Selected ${#SELECTED_REPOS[@]} repos"

    # ── Step 3: Detect stacks per repo ──────────────────────────────────────
    step "Detecting stacks"

    REPO_JSON_ENTRIES=()
    ALL_STACKS=()
    for repo in "${SELECTED_REPOS[@]}"; do
        IFS='|' read -r r_stack r_pkg r_test r_lint r_build r_files <<< "$(detect_stack_in_dir "$repo")"
        ok "${repo}: ${r_stack}${r_pkg:+ (${r_pkg})}"
        ALL_STACKS+=("$r_stack")
        # Build JSON entry — files is comma-separated if present
        files_json="[]"
        if [ -n "$r_files" ]; then
            files_json="[\"${r_files}\"]"
        fi
        REPO_JSON_ENTRIES+=("    { \"path\": \"${repo}\", \"stack\": \"${r_stack}\", \"files\": ${files_json} }")
    done

    # Deduplicate stacks for summary
    UNIQUE_STACKS=$(printf '%s\n' "${ALL_STACKS[@]}" | sort -u | grep -v '^unknown$' | tr '\n' ', ' | sed 's/,$//')

    # ── Step 4: Initialize shared beads ─────────────────────────────────────
    step "Initializing shared beads"

    if [ -d ".beads" ]; then
        ok "Beads already initialized"
    elif $SKIP_BEADS; then
        info "Skipping beads initialization (--skip-beads)"
    else
        if ! command -v bd &>/dev/null; then
            err "bd not found. Install with: npm install -g beads"
            exit 1
        fi
        bd init --prefix "$ORG_PREFIX" --skip-hooks --quiet 2>&1 || true
        ok "Beads initialized with prefix: ${ORG_PREFIX}"
        bd setup claude --project --quiet 2>&1 || true
        ok "Claude hooks installed"
    fi

    # ── Step 5: Create shared agent definitions ─────────────────────────────
    step "Creating agent definitions"

    resolve_agent_strategy ".claude/agents"

    if [ "$AGENT_STRATEGY" = "skip" ]; then
        info "Skipping agent definitions (user chose Skip)"
    else
        mkdir -p .claude/agents

        TEMPLATE_DIR=""
        if [ -n "$ENTERPRISE_AI_DIR" ]; then
            TEMPLATE_DIR="${ENTERPRISE_AI_DIR}/setup/agents"
        fi

        # Reuse existing agent template logic (same as single-repo mode)
        if [ -n "$TEMPLATE_DIR" ] && [ -d "$TEMPLATE_DIR" ]; then
            for agent_file in "$TEMPLATE_DIR"/*.md; do
                agent_name="$(basename "$agent_file")"
                dest=".claude/agents/${agent_name}"
                if [ "$AGENT_STRATEGY" = "merge" ] && [ -f "$dest" ]; then
                    info "Kept: ${agent_name%.md} (existing)"
                else
                    cp "$agent_file" "$dest"
                    ok "Agent: ${agent_name%.md}"
                fi
            done
        else
            warn "Enterprise AI templates not found — generating minimal agents"

            # Helper: write agent file only if strategy allows
            should_write_agent() {
                local dest="$1"
                if [ "$AGENT_STRATEGY" = "merge" ] && [ -f "$dest" ]; then
                    info "Kept: $(basename "${dest%.md}") (existing)"
                    return 1
                fi
                return 0
            }

            if should_write_agent ".claude/agents/nucleus.md"; then
                cat > .claude/agents/nucleus.md << 'NUCLEUS_EOF'
---
name: nucleus
description: Nucleus orchestrator — AI CEO that coordinates work across pillar agents.
model: opus
tools: Read, Write, Edit, Bash, Glob, Grep, Agent(engineering, product, data, revenue, customer-success, operations, people), WebFetch, WebSearch
---

You are **Nucleus**, the AI orchestrator for this project.

Read `CLAUDE.md` first to understand the project.

## Your Job
- Receive brain dumps, ideas, tasks — break into beads
- Route to pillar agents: engineering (code), product (specs), data (pipelines), revenue (growth), customer-success (users), operations (cost/security), people (team)
- Validate output, close beads
- `bd ready` for available work, `bd create` for new work
NUCLEUS_EOF
            fi

            if should_write_agent ".claude/agents/engineering.md"; then
                cat > .claude/agents/engineering.md << 'ENG_EOF'
---
name: engineering
description: Engineering pillar — code, infrastructure, CI/CD, security, performance.
model: opus
tools: Read, Write, Edit, Bash, Glob, Grep, Agent, NotebookEdit, WebFetch, WebSearch
---

You are the **Engineering lead** for this project.

Read `CLAUDE.md` first. Follow all project conventions exactly.

## Loop
1. `bd ready` → pick task → `bd update <id> --status=in_progress`
2. Code → test → lint → commit (conventional commits)
3. `bd close <id>` → next task → never idle
ENG_EOF
            fi

            for pillar in product data revenue customer-success operations people; do
                if should_write_agent ".claude/agents/${pillar}.md"; then
                    cat > ".claude/agents/${pillar}.md" << EOF
---
name: ${pillar}
description: ${pillar^} pillar agent.
model: opus
tools: Read, Write, Edit, Bash, Glob, Grep, Agent, NotebookEdit, WebFetch, WebSearch
---

You are the **${pillar^} pillar lead** for this project.
Read \`CLAUDE.md\` first. Use \`bd ready\` for available work.
EOF
                    ok "Agent: ${pillar} (minimal)"
                fi
            done
        fi
    fi

    # ── Step 6: Wire sub-repos to shared agents ────────────────────────────
    step "Wiring sub-repos to shared agents"

    ORG_ROOT_ABS="$(cd "$PROJECT_DIR" && pwd)"

    for repo in "${SELECTED_REPOS[@]}"; do
        mkdir -p "${repo}/.claude"
        # Compute relative path from sub-repo back to org root
        # e.g., "apps/frontend" → depth 2 → "../../"
        depth=$(echo "$repo" | tr '/' '\n' | wc -l)
        rel_to_root=""
        for ((d=0; d<depth; d++)); do
            rel_to_root="../${rel_to_root}"
        done
        # Remove trailing slash for clean paths
        rel_to_root="${rel_to_root%/}"

        # Detect this repo's stack for env hint
        IFS='|' read -r repo_stack _ <<< "$(detect_stack_in_dir "$repo")"

        cat > "${repo}/.claude/settings.local.json" << EOF
{
  "agentDefinitionsDir": "${rel_to_root}/.claude/agents",
  "env": {
    "NUCLEUS_MODE": "org",
    "NUCLEUS_ORG_ROOT": "${rel_to_root}",
    "NUCLEUS_ORG_NAME": "${ORG_NAME}",
    "NUCLEUS_INSTANCE_ID": "${INSTANCE_ID:-$ORG_NAME}",
    "NUCLEUS_REPO_STACK": "${repo_stack}"
  }
}
EOF
        ok "${repo}/.claude/settings.local.json → shared agents + org env"
    done

    # ── Step 6b: Org-root settings.local.json ───────────────────────────────
    # Agents opened at the org root also need env context
    mkdir -p .claude
    cat > .claude/settings.local.json << EOF
{
  "env": {
    "NUCLEUS_MODE": "org",
    "NUCLEUS_ORG_ROOT": ".",
    "NUCLEUS_ORG_NAME": "${ORG_NAME}",
    "NUCLEUS_INSTANCE_ID": "${INSTANCE_ID:-$ORG_NAME}"
  }
}
EOF
    ok "Org-root .claude/settings.local.json with env context"

    # ── Step 6c: Generate org-level CLAUDE.md ─────────────────────────────
    # Agents need multi-repo context — generate only if one doesn't exist
    if [ ! -f "CLAUDE.md" ]; then
        step "Generating org-level CLAUDE.md"

        # Build repo listing with stacks
        REPO_TABLE=""
        for repo in "${SELECTED_REPOS[@]}"; do
            IFS='|' read -r r_stack r_pkg _ <<< "$(detect_stack_in_dir "$repo")"
            REPO_TABLE="${REPO_TABLE}| \`${repo}/\` | ${r_stack} | ${r_pkg} |
"
        done

        cat > CLAUDE.md << CLAUDEMD_EOF
# ${ORG_NAME} — Multi-Repo Workspace

## Structure

This is an **org-mode** Nucleus workspace. Multiple repositories share one set of AI agents, one beads tracker, and one Nucleus config.

| Repository | Stack | Package Manager |
|-----------|-------|-----------------|
${REPO_TABLE}
## How This Works

- **Shared agents**: \`.claude/agents/\` at org root — all repos use these agent definitions
- **Shared beads**: \`.beads/\` at org root — one unified task tracker across all repos
- **Per-repo stacks**: Each repo has its own detected stack and tooling
- **Sub-repo wiring**: Each repo has \`.claude/settings.local.json\` pointing to shared agents

## Getting Started

\`\`\`bash
# From org root — orchestrate across all repos
claude --agent nucleus

# From inside a specific repo — work within that repo's context
cd ${SELECTED_REPOS[0]}
claude --agent engineering

# Check available work across all repos
bd ready

# Create a task
bd create --title="..." --description="..."
\`\`\`

## Agent Context

When working in a sub-repo, agents automatically inherit:
- Shared agent definitions from the org root
- Org-level environment variables (\`NUCLEUS_MODE=org\`, \`NUCLEUS_ORG_NAME\`, etc.)
- Access to the shared beads tracker

Each sub-repo should also have its own \`CLAUDE.md\` with repo-specific instructions (stack conventions, test commands, architecture notes). Agents read both.
CLAUDEMD_EOF
        ok "Generated org-level CLAUDE.md"
    else
        info "CLAUDE.md already exists — not overwriting"
    fi

    # ── Step 7: Create Nucleus config (org mode) ───────────────────────────
    step "Creating Nucleus config"

    mkdir -p .nucleus

    if [ -z "$INSTANCE_ID" ]; then
        INSTANCE_ID="$ORG_NAME"
    fi

    # Build repos JSON array with full stack details
    REPO_JSON_FULL=()
    for repo in "${SELECTED_REPOS[@]}"; do
        IFS='|' read -r r_stack r_pkg r_test r_lint r_build r_files <<< "$(detect_stack_in_dir "$repo")"
        files_json="[]"
        if [ -n "$r_files" ]; then
            files_json="[\"${r_files}\"]"
        fi
        REPO_JSON_FULL+=("    {
      \"path\": \"${repo}\",
      \"stack\": \"${r_stack}\",
      \"package_manager\": \"${r_pkg}\",
      \"test_command\": \"${r_test}\",
      \"lint_command\": \"${r_lint}\",
      \"build_command\": \"${r_build}\",
      \"files\": ${files_json}
    }")
    done
    REPOS_JSON=$(printf '%s,\n' "${REPO_JSON_FULL[@]}" | sed '$ s/,$//')

    cat > .nucleus/config.json << EOF
{
  "mode": "org",
  "org_name": "${ORG_NAME}",
  "instance_id": "${INSTANCE_ID}",
  "nucleus_api": "${NUCLEUS_API}",
  "repo_count": ${#SELECTED_REPOS[@]},
  "stacks": "${UNIQUE_STACKS:-unknown}",
  "repos": [
${REPOS_JSON}
  ],
  "forbidden_urls": [],
  "created_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
EOF
    ok "Config: .nucleus/config.json"

    # ── Step 8: Update .gitignore ──────────────────────────────────────────
    step "Updating .gitignore"

    GITIGNORE_ENTRIES=(".nucleus/" ".beads/" ".claude/settings.local.json")
    if [ -f .gitignore ]; then
        for entry in "${GITIGNORE_ENTRIES[@]}"; do
            if ! grep -qF "$entry" .gitignore; then
                echo "$entry" >> .gitignore
                info "Added ${entry} to .gitignore"
            fi
        done
        ok ".gitignore updated"
    else
        printf '%s\n' "${GITIGNORE_ENTRIES[@]}" > .gitignore
        ok ".gitignore created"
    fi

    # ── Step 9: Security scan (org mode) ────────────────────────────────────
    step "Running security scan"

    CHECK_SECRETS_SRC=""
    if [ -n "$ENTERPRISE_AI_DIR" ] && [ -f "${ENTERPRISE_AI_DIR}/scripts/check-secrets.sh" ]; then
        CHECK_SECRETS_SRC="${ENTERPRISE_AI_DIR}/scripts/check-secrets.sh"
    fi

    if [ -n "$CHECK_SECRETS_SRC" ]; then
        SCAN_ISSUES=0
        for repo in "${SELECTED_REPOS[@]}"; do
            if bash "$CHECK_SECRETS_SRC" --project-dir "$repo" 2>/dev/null; then
                ok "${repo}: clean"
            else
                warn "${repo}: potential secrets found — review output above"
                SCAN_ISSUES=$((SCAN_ISSUES + 1))
            fi
        done

        if [ $SCAN_ISSUES -gt 0 ]; then
            warn "${SCAN_ISSUES} repo(s) had findings — review before pushing"
        else
            ok "All repos passed security scan"
        fi

        # Offer to install hook in each repo
        echo ""
        if $YES_FLAG; then
            install_hook="Y"
        else
            read -rp "  Install secrets scanner as pre-commit hook in each repo? [Y/n] " install_hook
            install_hook="${install_hook:-Y}"
        fi
        if [[ "$install_hook" =~ ^[Yy]$ ]] || [ -z "$install_hook" ]; then
            for repo in "${SELECTED_REPOS[@]}"; do
                mkdir -p "${repo}/scripts"
                if [ ! -f "${repo}/scripts/check-secrets.sh" ]; then
                    cp "$CHECK_SECRETS_SRC" "${repo}/scripts/check-secrets.sh"
                    chmod +x "${repo}/scripts/check-secrets.sh"
                fi
                if bash "${repo}/scripts/check-secrets.sh" --install-hook --project-dir "$repo" 2>/dev/null; then
                    ok "${repo}: hook installed"
                else
                    warn "${repo}: could not install hook"
                fi
            done
        else
            info "Skipped pre-commit hook installation"
        fi
    else
        info "check-secrets.sh not available (enterprise-ai not found)"
    fi

    # ── Summary (org mode) ─────────────────────────────────────────────────
    REPO_LIST=$(printf '%s' "${SELECTED_REPOS[*]}" | sed 's/ / · /g')

    echo ""
    echo -e "${GREEN}${BOLD}  Nucleus initialized! (org mode)${RESET}"
    echo ""
    echo "  Org:          ${ORG_NAME}"
    echo "  Instance:     ${INSTANCE_ID}"
    echo "  Repos wired:  ${#SELECTED_REPOS[@]} (${REPO_LIST})"
    echo "  Stacks:       ${UNIQUE_STACKS:-unknown}"
    [ -n "$NUCLEUS_API" ] && echo "  API:          ${NUCLEUS_API}"
    echo ""
    echo -e "  ${DIM}Created:${RESET}"
    echo -e "    .claude/agents/         ${DIM}← shared agent definitions${RESET}"
    echo -e "    .claude/settings.local.json  ${DIM}← org-level env vars${RESET}"
    echo -e "    .nucleus/config.json    ${DIM}← instance config + repo registry${RESET}"
    [ -d ".beads" ] && echo -e "    .beads/                 ${DIM}← shared task tracker${RESET}"
    [ -f "CLAUDE.md" ] && echo -e "    CLAUDE.md               ${DIM}← org-level agent context${RESET}"
    for repo in "${SELECTED_REPOS[@]}"; do
        echo -e "    ${repo}/.claude/settings.local.json  ${DIM}← wired to shared agents${RESET}"
    done
    echo ""
    echo "  Get started:"
    echo -e "    ${CYAN}claude --agent nucleus${RESET}                          # AI CEO across all repos"
    echo -e "    ${CYAN}cd ${SELECTED_REPOS[0]} && claude --agent engineering${RESET}  # engineer inside a repo"
    echo -e "    ${CYAN}bd ready${RESET}                                        # see work across all repos"
    echo ""

    exit 0
fi

# ════════════════════════════════════════════════════════════════════════════
# SINGLE-REPO MODE (original behavior)
# ════════════════════════════════════════════════════════════════════════════

echo -e "${CYAN}${BOLD}"
echo "  Nucleus Init"
echo -e "  Bootstrapping AI orchestration into: ${PROJECT_DIR}${RESET}"
echo ""

# ── Step 1: Detect project ────────────────────────────────────────────────────

step "Detecting project"

PROJECT_NAME="$(basename "$PROJECT_DIR")"
STACK=""
PKG_MANAGER=""
TEST_CMD=""
LINT_CMD=""
BUILD_CMD=""

if [ -f "package.json" ]; then
    STACK="node"
    if [ -f "bun.lockb" ]; then
        PKG_MANAGER="bun"
    elif [ -f "pnpm-lock.yaml" ]; then
        PKG_MANAGER="pnpm"
    elif [ -f "yarn.lock" ]; then
        PKG_MANAGER="yarn"
    else
        PKG_MANAGER="npm"
    fi
    # Detect framework
    if grep -q '"next"' package.json 2>/dev/null; then
        STACK="nextjs"
    elif grep -q '"react"' package.json 2>/dev/null; then
        STACK="react"
    elif grep -q '"vue"' package.json 2>/dev/null; then
        STACK="vue"
    elif grep -q '"svelte"' package.json 2>/dev/null; then
        STACK="svelte"
    fi
    # Detect test/lint commands
    if grep -q '"test"' package.json 2>/dev/null; then
        TEST_CMD="${PKG_MANAGER} test"
    fi
    if grep -q '"lint"' package.json 2>/dev/null; then
        LINT_CMD="${PKG_MANAGER} run lint"
    fi
    BUILD_CMD="${PKG_MANAGER} run build"
    ok "Stack: ${STACK} (${PKG_MANAGER})"
elif [ -f "pyproject.toml" ] || [ -f "setup.py" ] || [ -f "requirements.txt" ]; then
    STACK="python"
    PKG_MANAGER="pip"
    if [ -f "pyproject.toml" ] && grep -q '\[tool.poetry\]' pyproject.toml 2>/dev/null; then
        PKG_MANAGER="poetry"
    elif [ -f "Pipfile" ]; then
        PKG_MANAGER="pipenv"
    elif [ -f "uv.lock" ]; then
        PKG_MANAGER="uv"
    fi
    TEST_CMD="python -m pytest tests/ -v"
    LINT_CMD="ruff check ."
    ok "Stack: python (${PKG_MANAGER})"
elif [ -f "Cargo.toml" ]; then
    STACK="rust"
    PKG_MANAGER="cargo"
    TEST_CMD="cargo test"
    LINT_CMD="cargo clippy"
    BUILD_CMD="cargo build"
    ok "Stack: rust (cargo)"
elif [ -f "go.mod" ]; then
    STACK="go"
    PKG_MANAGER="go"
    TEST_CMD="go test ./..."
    LINT_CMD="golangci-lint run"
    BUILD_CMD="go build ./..."
    ok "Stack: go"
elif [ -f "Gemfile" ]; then
    STACK="ruby"
    PKG_MANAGER="bundler"
    ok "Stack: ruby (bundler)"
else
    STACK="unknown"
    warn "Could not detect project stack — agent definitions will be generic"
fi

# Detect database
DB_TYPE=""
if [ -f "supabase/config.toml" ] || grep -q "supabase" package.json 2>/dev/null; then
    DB_TYPE="supabase"
    info "Database: Supabase (PostgreSQL)"
elif [ -f "prisma/schema.prisma" ]; then
    DB_TYPE="prisma"
    info "Database: Prisma"
elif [ -f "drizzle.config.ts" ] || [ -f "drizzle.config.js" ]; then
    DB_TYPE="drizzle"
    info "Database: Drizzle"
fi

# ── Step 2: Initialize beads ─────────────────────────────────────────────────

step "Initializing beads"

if [ -d ".beads" ]; then
    ok "Beads already initialized"
elif $SKIP_BEADS; then
    info "Skipping beads initialization (--skip-beads)"
else
    if ! command -v bd &>/dev/null; then
        err "bd not found. Install with: npm install -g beads"
        exit 1
    fi

    bd init --prefix "$PROJECT_NAME" --skip-hooks --quiet 2>&1 || true
    ok "Beads initialized with prefix: ${PROJECT_NAME}"

    # Set up Claude integration
    bd setup claude --project --quiet 2>&1 || true
    ok "Claude hooks installed"
fi

# ── Step 3: Create agent definitions ─────────────────────────────────────────

step "Creating agent definitions"

resolve_agent_strategy ".claude/agents"

if [ "$AGENT_STRATEGY" = "skip" ]; then
    info "Skipping agent definitions (user chose Skip)"
else
    mkdir -p .claude/agents

    TEMPLATE_DIR=""
    if [ -n "$ENTERPRISE_AI_DIR" ]; then
        TEMPLATE_DIR="${ENTERPRISE_AI_DIR}/setup/agents"
    fi

    # Build the Nucleus API section for the nucleus agent
    API_SECTION=""
    if [ -n "$NUCLEUS_API" ]; then
        API_SECTION="This project is connected to a running Nucleus instance. The API is your bridge to the brain, recommendations, knowledge store, and orchestration engine.

**Connection**: \`${NUCLEUS_API}\` (instance: \`${INSTANCE_ID:-$PROJECT_NAME}\`)

### Essential API Calls

\`\`\`bash
# Health check
curl -sf ${NUCLEUS_API}/health | python3 -m json.tool

# Query the brain (knowledge store search)
curl -sf ${NUCLEUS_API}/api/brain/query -X POST -H 'Content-Type: application/json' -d '{\"query\": \"your question here\"}'

# Get AI recommendations for what to work on next
curl -sf ${NUCLEUS_API}/api/next | python3 -m json.tool

# Get recommendations for a specific pillar
curl -sf ${NUCLEUS_API}/api/next/engineering | python3 -m json.tool

# Submit content to the brain (brain dump, research, ideas)
curl -sf ${NUCLEUS_API}/api/intake/submit -X POST -H 'Content-Type: application/json' -d '{\"content\": \"...\", \"source_type\": \"brain_dump\"}'

# Feed a signal (discovery, blocker, insight, anomaly)
curl -sf ${NUCLEUS_API}/api/feed -X POST -H 'Content-Type: application/json' -d '{\"signal_type\": \"insight\", \"content\": \"...\", \"source_pillar\": \"engineering\"}'

# List issues via API
curl -sf ${NUCLEUS_API}/issues | python3 -m json.tool

# Create issue via API
curl -sf ${NUCLEUS_API}/issues -X POST -H 'Content-Type: application/json' -d '{\"title\": \"...\", \"description\": \"...\", \"type\": \"task\", \"priority\": 2}'

# Query brownfield data (if DB connected)
curl -sf ${NUCLEUS_API}/api/brownfield/query -X POST -H 'Content-Type: application/json' -d '{\"query\": \"SELECT count(*) FROM venture\"}'

# Get instance mission and context
curl -sf ${NUCLEUS_API}/api/instance/mission | python3 -m json.tool

# Get symbol graph (entity relationships)
curl -sf ${NUCLEUS_API}/api/symbols/graph | python3 -m json.tool
\`\`\`

### Key API Patterns

- **Brain queries** return knowledge the instance has learned about this project
- **Recommendations** (\`/api/next\`) suggest highest-value work based on dependencies and priorities
- **Feed signals** to report discoveries, blockers, or insights back to the brain
- **Brownfield queries** let you run SQL against the project's connected database
- **Symbols** are the brain's entity graph — relationships it has learned about your domain

### When to Use API vs bd CLI

- Use \`bd\` for: creating/claiming/closing beads, checking ready work, remembering insights
- Use the API for: brain queries, recommendations, brownfield data, feeding the brain, cross-instance coordination"
    else
        API_SECTION="No Nucleus API connected yet. This project runs with local beads only.

To connect to a running Nucleus instance:
  1. Start Nucleus: \`docker-compose -f docker-compose.nucleus.yml up -d\`
  2. Re-run: \`nucleus-init.sh --api http://localhost:8100\`

Once connected, you'll have access to: brain queries, AI recommendations, brownfield data, knowledge store, and cross-pillar coordination."
    fi

    # Copy agent templates
    if [ -n "$TEMPLATE_DIR" ] && [ -d "$TEMPLATE_DIR" ]; then
        for agent_file in "$TEMPLATE_DIR"/*.md; do
            agent_name="$(basename "$agent_file")"
            dest=".claude/agents/${agent_name}"

            # Merge strategy: skip files that already exist
            if [ "$AGENT_STRATEGY" = "merge" ] && [ -f "$dest" ]; then
                info "Kept: ${agent_name%.md} (existing)"
                continue
            fi

            # Replace the API section placeholder in nucleus.md
            if [ "$agent_name" = "nucleus.md" ]; then
                # Use awk for multiline replacement (sed can't handle newlines in replacement)
                awk -v section="$API_SECTION" '{gsub(/\{\{NUCLEUS_API_SECTION\}\}/, section); print}' "$agent_file" > "$dest"
            else
                cp "$agent_file" "$dest"
            fi

            ok "Agent: ${agent_name%.md}"
        done
    else
        # No template dir found — generate minimal agents inline
        warn "Enterprise AI templates not found — generating minimal agents"

        # Helper: check if agent should be written (merge = skip existing)
        should_write_agent() {
            local dest="$1"
            if [ "$AGENT_STRATEGY" = "merge" ] && [ -f "$dest" ]; then
                info "Kept: $(basename "${dest%.md}") (existing)"
                return 1
            fi
            return 0
        }

        if should_write_agent ".claude/agents/nucleus.md"; then
            cat > .claude/agents/nucleus.md << 'NUCLEUS_EOF'
---
name: nucleus
description: Nucleus orchestrator — AI CEO that coordinates work across pillar agents.
model: opus
tools: Read, Write, Edit, Bash, Glob, Grep, Agent(engineering, product, data, revenue, customer-success, operations, people), WebFetch, WebSearch
---

You are **Nucleus**, the AI orchestrator for this project.

Read `CLAUDE.md` first to understand the project.

## Your Job
- Receive brain dumps, ideas, tasks — break into beads
- Route to pillar agents: engineering (code), product (specs), data (pipelines), revenue (growth), customer-success (users), operations (cost/security), people (team)
- Validate output, close beads
- `bd ready` for available work, `bd create` for new work
NUCLEUS_EOF
        fi

        if should_write_agent ".claude/agents/engineering.md"; then
            cat > .claude/agents/engineering.md << 'ENG_EOF'
---
name: engineering
description: Engineering pillar — code, infrastructure, CI/CD, security, performance.
model: opus
tools: Read, Write, Edit, Bash, Glob, Grep, Agent, NotebookEdit, WebFetch, WebSearch
---

You are the **Engineering lead** for this project.

Read `CLAUDE.md` first. Follow all project conventions exactly.

## Loop
1. `bd ready` → pick task → `bd update <id> --status=in_progress`
2. Code → test → lint → commit (conventional commits)
3. `bd close <id>` → next task → never idle
ENG_EOF
        fi

        for pillar in product data revenue customer-success operations people; do
            if should_write_agent ".claude/agents/${pillar}.md"; then
                cat > ".claude/agents/${pillar}.md" << EOF
---
name: ${pillar}
description: ${pillar^} pillar agent.
model: opus
tools: Read, Write, Edit, Bash, Glob, Grep, Agent, NotebookEdit, WebFetch, WebSearch
---

You are the **${pillar^} pillar lead** for this project.
Read \`CLAUDE.md\` first. Use \`bd ready\` for available work.
EOF
                ok "Agent: ${pillar} (minimal)"
            fi
        done
    fi
fi

# ── Step 4: Create Nucleus config ─────────────────────────────────────────────

step "Creating Nucleus config"

mkdir -p .nucleus

# Determine instance ID
if [ -z "$INSTANCE_ID" ]; then
    INSTANCE_ID="$PROJECT_NAME"
fi

# Determine API URL
if [ -z "$NUCLEUS_API" ]; then
    # Try to auto-detect running instance
    if curl -sf http://localhost:8100/health >/dev/null 2>&1; then
        NUCLEUS_API="http://localhost:8100"
        ok "Auto-detected Nucleus API at ${NUCLEUS_API}"
    else
        NUCLEUS_API=""
        info "No running Nucleus instance detected"
    fi
fi

cat > .nucleus/config.json << EOF
{
  "instance_id": "${INSTANCE_ID}",
  "api_url": "${NUCLEUS_API}",
  "project": {
    "name": "${PROJECT_NAME}",
    "stack": "${STACK}",
    "package_manager": "${PKG_MANAGER}",
    "test_command": "${TEST_CMD}",
    "lint_command": "${LINT_CMD}",
    "build_command": "${BUILD_CMD}",
    "database": "${DB_TYPE}"
  },
  "forbidden_urls": [],
  "created_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
EOF
ok "Config: .nucleus/config.json"

# ── Step 5: Add to .gitignore ─────────────────────────────────────────────────

step "Updating .gitignore"

GITIGNORE_ENTRIES=(
    ".nucleus/"
    ".beads/"
)

if [ -f .gitignore ]; then
    for entry in "${GITIGNORE_ENTRIES[@]}"; do
        if ! grep -qF "$entry" .gitignore; then
            echo "$entry" >> .gitignore
            info "Added ${entry} to .gitignore"
        fi
    done
    ok ".gitignore updated"
else
    printf '%s\n' "${GITIGNORE_ENTRIES[@]}" > .gitignore
    ok ".gitignore created"
fi

# ── Step 6: Security scan ────────────────────────────────────────────────────

step "Running security scan"

CHECK_SECRETS_SRC=""
if [ -n "$ENTERPRISE_AI_DIR" ] && [ -f "${ENTERPRISE_AI_DIR}/scripts/check-secrets.sh" ]; then
    CHECK_SECRETS_SRC="${ENTERPRISE_AI_DIR}/scripts/check-secrets.sh"
fi

if [ -n "$CHECK_SECRETS_SRC" ]; then
    # Copy check-secrets.sh to the project if not already there
    mkdir -p scripts
    if [ ! -f "scripts/check-secrets.sh" ]; then
        cp "$CHECK_SECRETS_SRC" scripts/check-secrets.sh
        chmod +x scripts/check-secrets.sh
        info "Copied check-secrets.sh to scripts/"
    fi

    # Run the scan (non-blocking — warn but don't fail init)
    if bash scripts/check-secrets.sh --project-dir "$PROJECT_DIR" 2>/dev/null; then
        ok "Security scan passed"
    else
        warn "Security scan found potential secrets — review output above"
    fi

    # Offer to install as pre-commit hook
    echo ""
    if $YES_FLAG; then
        install_hook="Y"
    else
        read -rp "  Install secrets scanner as pre-commit hook? [Y/n] " install_hook
        install_hook="${install_hook:-Y}"
    fi
    if [[ "$install_hook" =~ ^[Yy]$ ]] || [ -z "$install_hook" ]; then
        if bash scripts/check-secrets.sh --install-hook --project-dir "$PROJECT_DIR" 2>/dev/null; then
            ok "Pre-commit hook installed"
        else
            warn "Could not install pre-commit hook"
        fi
    else
        info "Skipped pre-commit hook installation"
    fi
else
    info "check-secrets.sh not available (enterprise-ai not found)"
    info "Install manually: cp enterprise-ai/scripts/check-secrets.sh scripts/"
fi

# ── Step 7: Verify connection ─────────────────────────────────────────────────

step "Verifying setup"

# Check beads
if command -v bd &>/dev/null && [ -d ".beads" ]; then
    BEAD_COUNT=$(bd list --status=open 2>/dev/null | grep -c "^  " || echo "0")
    ok "Beads: ${BEAD_COUNT} open issues"
else
    info "Beads: not initialized (use --skip-beads was set or bd not found)"
fi

# Check agents
AGENT_COUNT=$(ls .claude/agents/*.md 2>/dev/null | wc -l)
ok "Agents: ${AGENT_COUNT} definitions"

# Check Nucleus API
if [ -n "$NUCLEUS_API" ]; then
    HEALTH=$(curl -sf "${NUCLEUS_API}/health" 2>/dev/null || echo '{}')
    STATUS=$(echo "$HEALTH" | python3 -c "import sys,json; print(json.load(sys.stdin).get('status','unreachable'))" 2>/dev/null || echo "unreachable")
    if [ "$STATUS" = "healthy" ] || [ "$STATUS" = "degraded" ]; then
        ok "Nucleus API: ${STATUS} (${NUCLEUS_API})"
    else
        warn "Nucleus API: ${STATUS} (${NUCLEUS_API})"
    fi
else
    info "Nucleus API: not connected (run with --api URL to connect)"
fi

# ── Summary ───────────────────────────────────────────────────────────────────

echo ""
echo -e "${GREEN}${BOLD}  Nucleus initialized!${RESET}"
echo ""
echo "  Project:    ${PROJECT_NAME}"
echo "  Stack:      ${STACK} (${PKG_MANAGER})"
echo "  Instance:   ${INSTANCE_ID}"
[ -n "$NUCLEUS_API" ] && echo "  API:        ${NUCLEUS_API}"
echo ""
echo "  Get started:"
echo -e "    ${CYAN}claude --agent nucleus${RESET}        # Start the AI CEO"
echo -e "    ${CYAN}claude --agent engineering${RESET}     # Start an engineer"
echo -e "    ${CYAN}bd ready${RESET}                       # See available work"
echo -e "    ${CYAN}bd create --title=\"...\"${RESET}        # Create a task"
echo ""
if [ -z "$NUCLEUS_API" ]; then
    echo -e "  ${DIM}To connect to a Nucleus instance:${RESET}"
    echo -e "  ${DIM}  docker-compose -f docker-compose.nucleus.yml up -d${RESET}"
    echo -e "  ${DIM}  nucleus init --api http://localhost:8100${RESET}"
    echo ""
fi
