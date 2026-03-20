#!/usr/bin/env bash
# nucleus-init.sh — Bootstrap Nucleus into any existing repo
#
# Usage:
#   nucleus init                           # Interactive setup in current directory
#   nucleus init --api http://localhost:8100  # Specify Nucleus API endpoint
#   nucleus init --instance mycompany      # Specify instance ID
#   nucleus init --skip-beads              # Don't initialize beads (already done)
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
#   - Wires each sub-repo to shared agents via settings.local.json
#   - Creates .nucleus/config.json listing all repos + detected stacks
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
PROJECT_DIR="$(pwd)"

# Find the setup repo (where agent templates live)
SETUP_DIR=""
SCRIPT_REAL="$(readlink -f "$0" 2>/dev/null || echo "$0")"
SCRIPT_DIR="$(dirname "$SCRIPT_REAL")"

# Check if agents/ exists relative to this script
if [ -d "$SCRIPT_DIR/agents" ]; then
    SETUP_DIR="$SCRIPT_DIR"
elif [ -n "${NUCLEUS_HOME:-}" ] && [ -d "$NUCLEUS_HOME/agents" ]; then
    SETUP_DIR="$NUCLEUS_HOME"
elif [ -d "$HOME/nucleus/agents" ]; then
    SETUP_DIR="$HOME/nucleus"
fi

# ── Parse args ────────────────────────────────────────────────────────────────

while [[ $# -gt 0 ]]; do
    case $1 in
        --api)          NUCLEUS_API="$2"; shift 2 ;;
        --instance)     INSTANCE_ID="$2"; shift 2 ;;
        --skip-beads)   SKIP_BEADS=true; shift ;;
        --dir)          PROJECT_DIR="$2"; shift 2 ;;
        -h|--help)
            echo "Usage: $0 [--api URL] [--instance ID] [--skip-beads] [--dir PATH]"
            echo ""
            echo "  --api URL       Nucleus API endpoint (default: http://localhost:8100)"
            echo "  --instance ID   Instance ID (default: directory name)"
            echo "  --skip-beads    Don't initialize beads (if already using bd)"
            echo "  --dir PATH      Project directory (default: current directory)"
            exit 0
            ;;
        *)              err "Unknown option: $1"; exit 1 ;;
    esac
done

cd "$PROJECT_DIR"

# ── Org-mode detection ──────────────────────────────────────────────────────
# If cwd is NOT a git repo but contains subdirs that ARE git repos -> org mode

ORG_MODE=false
if [ ! -d ".git" ] && find . -maxdepth 2 -name ".git" -type d 2>/dev/null | grep -q .; then
    ORG_MODE=true
fi

# ── Derive prefix from directory name ───────────────────────────────────────
derive_prefix() {
    echo "$1" | tr -d -c '[:alnum:]' | tr '[:upper:]' '[:lower:]' | head -c 3
}

# ── Stack detection for a single directory ──────────────────────────────────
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

    echo "${_stack}|${_pkg}|${_test}|${_lint}|${_build}|${_files}"
}

# ── Install agent definitions ─────────────────────────────────────────────────
# Strategy: If the setup repo is local, point .claude/settings.local.json at it
# (reference model -- agents auto-update when you run `nucleus update`).
# Also copy agents as fallback so the project works even if the setup repo moves.
install_agents() {
    local dest_dir="$1"
    mkdir -p "$dest_dir"

    if [ -n "$SETUP_DIR" ] && [ -d "$SETUP_DIR/agents" ]; then
        # Copy agents (fallback)
        for agent_file in "$SETUP_DIR/agents"/*.md; do
            [ -f "$agent_file" ] || continue
            agent_name="$(basename "$agent_file")"
            cp "$agent_file" "${dest_dir}/${agent_name}"
            ok "Agent: ${agent_name%.md}"
        done

        # Also create settings.local.json pointing to toolkit agents (reference model)
        # When this exists, Claude Code uses toolkit agents directly.
        # When it doesn't (e.g., setup repo moved), the copied agents work as fallback.
        local project_claude_dir
        project_claude_dir="$(dirname "$dest_dir")"
        cat > "${project_claude_dir}/settings.local.json" << EOF
{
  "agentDefinitionsDir": "${SETUP_DIR}/agents"
}
EOF
        ok "Reference: .claude/settings.local.json -> ${SETUP_DIR}/agents/"
        info "Agents auto-update when you run 'nucleus update'"
        info "Copied agents in .claude/agents/ serve as fallback"
    else
        warn "Agent templates not found -- generating minimal agents"
        cat > "$dest_dir/nucleus.md" << 'NUCLEUS_EOF'
---
name: nucleus
description: Nucleus orchestrator -- AI CEO that coordinates work across pillar agents.
model: opus
tools: Read, Write, Edit, Bash, Glob, Grep, Agent(engineering, product, data, revenue, customer-success, operations, people), WebFetch, WebSearch
---

You are **Nucleus**, the AI orchestrator for this project.

Read `CLAUDE.md` first to understand the project.

## Your Job
- Receive brain dumps, ideas, tasks -- break into beads
- Route to pillar agents: engineering (code), product (specs), data (pipelines), revenue (growth), customer-success (users), operations (cost/security), people (team)
- Validate output, close beads
- `bd ready` for available work, `bd create` for new work
NUCLEUS_EOF

        cat > "$dest_dir/engineering.md" << 'ENG_EOF'
---
name: engineering
description: Engineering pillar -- code, infrastructure, CI/CD, security, performance.
model: opus
tools: Read, Write, Edit, Bash, Glob, Grep, Agent, NotebookEdit, WebFetch, WebSearch
---

You are the **Engineering lead** for this project.

Read `CLAUDE.md` first. Follow all project conventions exactly.

## Loop
1. `bd ready` -> pick task -> `bd update <id> --status=in_progress`
2. Code -> test -> lint -> commit (conventional commits)
3. `bd close <id>` -> next task -> never idle
ENG_EOF

        for pillar in product data revenue customer-success operations people; do
            cat > "${dest_dir}/${pillar}.md" << EOF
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
        done
    fi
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
        repo="${repo#./}"
        [ "$repo" = "." ] && continue
        REPO_DIRS+=("$repo")
    done < <(find . -maxdepth 2 -name ".git" -type d 2>/dev/null | sort)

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
    read -rp "  Wire all repos? [Y/n] " wire_all
    wire_all="${wire_all:-Y}"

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

    # ── Step 3: Detect stacks ──────────────────────────────────────────────
    step "Detecting stacks"

    REPO_JSON_ENTRIES=()
    ALL_STACKS=()
    for repo in "${SELECTED_REPOS[@]}"; do
        IFS='|' read -r r_stack r_pkg r_test r_lint r_build r_files <<< "$(detect_stack_in_dir "$repo")"
        ok "${repo}: ${r_stack}${r_pkg:+ (${r_pkg})}"
        ALL_STACKS+=("$r_stack")
        files_json="[]"
        if [ -n "$r_files" ]; then
            files_json="[\"${r_files}\"]"
        fi
        REPO_JSON_ENTRIES+=("    { \"path\": \"${repo}\", \"stack\": \"${r_stack}\", \"files\": ${files_json} }")
    done

    UNIQUE_STACKS=$(printf '%s\n' "${ALL_STACKS[@]}" | sort -u | grep -v '^unknown$' | tr '\n' ', ' | sed 's/,$//')

    # ── Step 4: Initialize shared beads ─────────────────────────────────────
    step "Initializing shared beads"

    if [ -d ".beads" ]; then
        ok "Beads already initialized"
    elif $SKIP_BEADS; then
        info "Skipping beads initialization (--skip-beads)"
    else
        if ! command -v bd &>/dev/null; then
            warn "bd not found. Install with: npm install -g beads"
            info "Skipping beads initialization"
        else
            bd init --prefix "$ORG_PREFIX" --skip-hooks --quiet 2>&1 || true
            ok "Beads initialized with prefix: ${ORG_PREFIX}"
            bd setup claude --project --quiet 2>&1 || true
            ok "Claude hooks installed"
        fi
    fi

    # ── Step 5: Create shared agent definitions ─────────────────────────────
    step "Creating agent definitions"
    install_agents ".claude/agents"

    # ── Step 6: Wire sub-repos to shared agents ────────────────────────────
    step "Wiring sub-repos to shared agents"

    for repo in "${SELECTED_REPOS[@]}"; do
        mkdir -p "${repo}/.claude"
        depth=$(echo "$repo" | tr '/' '\n' | wc -l)
        rel_prefix=""
        for ((d=0; d<depth; d++)); do
            rel_prefix="../${rel_prefix}"
        done
        cat > "${repo}/.claude/settings.local.json" << EOF
{
  "agentDefinitionsDir": "${rel_prefix}.claude/agents"
}
EOF
        ok "${repo}/.claude/settings.local.json -> shared agents"
    done

    # ── Step 7: Create Nucleus config ────────────────────────────────────
    step "Creating Nucleus config"

    mkdir -p .nucleus

    if [ -z "$INSTANCE_ID" ]; then
        INSTANCE_ID="$ORG_NAME"
    fi

    REPOS_JSON=$(printf '%s,\n' "${REPO_JSON_ENTRIES[@]}" | sed '$ s/,$//')

    cat > .nucleus/config.json << EOF
{
  "mode": "org",
  "org_name": "${ORG_NAME}",
  "instance_id": "${INSTANCE_ID}",
  "nucleus_api": "${NUCLEUS_API}",
  "repos": [
${REPOS_JSON}
  ],
  "created_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
EOF
    ok "Config: .nucleus/config.json"

    # ── Step 8: Update .gitignore ──────────────────────────────────────────
    step "Updating .gitignore"
    GITIGNORE_ENTRIES=(".nucleus/" ".beads/")
    if [ -f .gitignore ]; then
        for entry in "${GITIGNORE_ENTRIES[@]}"; do
            if ! grep -qF "$entry" .gitignore; then
                echo "$entry" >> .gitignore
            fi
        done
        ok ".gitignore updated"
    else
        printf '%s\n' "${GITIGNORE_ENTRIES[@]}" > .gitignore
        ok ".gitignore created"
    fi

    # ── Summary ────────────────────────────────────────────────────────────
    REPO_LIST=$(printf '%s' "${SELECTED_REPOS[*]}" | sed 's/ / . /g')

    echo ""
    echo -e "${GREEN}${BOLD}  Nucleus initialized! (org mode)${RESET}"
    echo ""
    echo "  Org:          ${ORG_NAME}"
    echo "  Repos wired:  ${#SELECTED_REPOS[@]} (${REPO_LIST})"
    echo "  Stacks:       ${UNIQUE_STACKS:-unknown}"
    [ -n "$NUCLEUS_API" ] && echo "  API:          ${NUCLEUS_API}"
    echo ""
    echo "  Get started:"
    echo -e "    ${CYAN}cd ${ORG_NAME} && claude --agent nucleus${RESET}       # AI CEO across all repos"
    echo -e "    ${CYAN}cd ${SELECTED_REPOS[0]} && claude --agent engineering${RESET}  # engineer inside a repo"
    echo -e "    ${CYAN}bd ready${RESET}                                        # see work across all repos"
    echo ""

    exit 0
fi

# ════════════════════════════════════════════════════════════════════════════
# SINGLE-REPO MODE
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
    if [ -f "bun.lockb" ]; then PKG_MANAGER="bun"
    elif [ -f "pnpm-lock.yaml" ]; then PKG_MANAGER="pnpm"
    elif [ -f "yarn.lock" ]; then PKG_MANAGER="yarn"
    else PKG_MANAGER="npm"
    fi
    grep -q '"next"' package.json 2>/dev/null && STACK="nextjs"
    grep -q '"react"' package.json 2>/dev/null && [ "$STACK" = "node" ] && STACK="react"
    grep -q '"vue"' package.json 2>/dev/null && STACK="vue"
    grep -q '"svelte"' package.json 2>/dev/null && STACK="svelte"
    grep -q '"test"' package.json 2>/dev/null && TEST_CMD="${PKG_MANAGER} test"
    grep -q '"lint"' package.json 2>/dev/null && LINT_CMD="${PKG_MANAGER} run lint"
    BUILD_CMD="${PKG_MANAGER} run build"
    ok "Stack: ${STACK} (${PKG_MANAGER})"
elif [ -f "pyproject.toml" ] || [ -f "setup.py" ] || [ -f "requirements.txt" ]; then
    STACK="python"
    PKG_MANAGER="pip"
    [ -f "pyproject.toml" ] && grep -q '\[tool.poetry\]' pyproject.toml 2>/dev/null && PKG_MANAGER="poetry"
    [ -f "Pipfile" ] && PKG_MANAGER="pipenv"
    [ -f "uv.lock" ] && PKG_MANAGER="uv"
    TEST_CMD="python -m pytest tests/ -v"
    LINT_CMD="ruff check ."
    ok "Stack: python (${PKG_MANAGER})"
elif [ -f "Cargo.toml" ]; then
    STACK="rust"; PKG_MANAGER="cargo"
    TEST_CMD="cargo test"; LINT_CMD="cargo clippy"; BUILD_CMD="cargo build"
    ok "Stack: rust (cargo)"
elif [ -f "go.mod" ]; then
    STACK="go"; PKG_MANAGER="go"
    TEST_CMD="go test ./..."; LINT_CMD="golangci-lint run"; BUILD_CMD="go build ./..."
    ok "Stack: go"
elif [ -f "Gemfile" ]; then
    STACK="ruby"; PKG_MANAGER="bundler"
    ok "Stack: ruby (bundler)"
else
    STACK="unknown"
    warn "Could not detect project stack -- agent definitions will be generic"
fi

# Detect database
DB_TYPE=""
if [ -f "supabase/config.toml" ] || grep -q "supabase" package.json 2>/dev/null; then
    DB_TYPE="supabase"; info "Database: Supabase (PostgreSQL)"
elif [ -f "prisma/schema.prisma" ]; then
    DB_TYPE="prisma"; info "Database: Prisma"
elif [ -f "drizzle.config.ts" ] || [ -f "drizzle.config.js" ]; then
    DB_TYPE="drizzle"; info "Database: Drizzle"
fi

# ── Step 2: Initialize beads ─────────────────────────────────────────────────

step "Initializing beads"

if [ -d ".beads" ]; then
    ok "Beads already initialized"
elif $SKIP_BEADS; then
    info "Skipping beads initialization (--skip-beads)"
else
    if ! command -v bd &>/dev/null; then
        warn "bd not found. Install with: npm install -g beads"
        info "Skipping beads initialization -- you can run 'bd init' later"
    else
        bd init --prefix "$PROJECT_NAME" --skip-hooks --quiet 2>&1 || true
        ok "Beads initialized with prefix: ${PROJECT_NAME}"
        bd setup claude --project --quiet 2>&1 || true
        ok "Claude hooks installed"
    fi
fi

# ── Step 3: Create agent definitions ─────────────────────────────────────────

step "Creating agent definitions"
install_agents ".claude/agents"

# ── Step 4: Create Nucleus config ─────────────────────────────────────────────

step "Creating Nucleus config"

mkdir -p .nucleus

if [ -z "$INSTANCE_ID" ]; then
    INSTANCE_ID="$PROJECT_NAME"
fi

if [ -z "$NUCLEUS_API" ]; then
    # Try to auto-detect running instance
    for port in 8100 8200 8300 8400 8500 8600 8700 8800; do
        if curl -sf "http://localhost:${port}/health" >/dev/null 2>&1; then
            NUCLEUS_API="http://localhost:${port}"
            ok "Auto-detected Nucleus API at ${NUCLEUS_API}"
            break
        fi
    done
    [ -z "$NUCLEUS_API" ] && info "No running Nucleus instance detected"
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
  "created_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
EOF
ok "Config: .nucleus/config.json"

# ── Step 5: Add to .gitignore ─────────────────────────────────────────────────

step "Updating .gitignore"

GITIGNORE_ENTRIES=(".nucleus/" ".beads/")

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

# ── Step 6: Verify connection ─────────────────────────────────────────────────

step "Verifying setup"

# Check beads
if command -v bd &>/dev/null && [ -d ".beads" ]; then
    BEAD_COUNT=$(bd list --status=open 2>/dev/null | grep -c "^  " || echo "0")
    ok "Beads: ${BEAD_COUNT} open issues"
else
    info "Beads: not initialized"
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
    echo -e "  ${DIM}  nucleus start                      # Start infrastructure${RESET}"
    echo -e "  ${DIM}  nucleus init --api http://localhost:8100${RESET}"
    echo ""
fi
