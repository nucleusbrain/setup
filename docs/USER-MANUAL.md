# Nucleus Brain — User Manual

> **Version**: 0.5.15 | **Last updated**: 2026-03-20
>
> This is the definitive guide for deploying and operating Nucleus Brain on your local machine. Whether you're starting fresh (greenfield) or connecting an existing project (brownfield), this manual covers everything from first install to daily operations.

---

## Table of Contents

- [Quick Start (5 minutes)](#quick-start-5-minutes)
- [What Is Nucleus?](#what-is-nucleus)
- [Architecture Overview](#architecture-overview)
- [Installation](#installation)
  - [Prerequisites](#prerequisites)
  - [Option A: One-Line Installer (Recommended)](#option-a-one-line-installer-recommended)
  - [Option B: Manual Setup](#option-b-manual-setup)
- [Connecting Your Project](#connecting-your-project)
  - [Greenfield: Starting Fresh](#greenfield-starting-fresh)
  - [Brownfield: Existing Project](#brownfield-existing-project)
  - [Org Mode: Multiple Repos](#org-mode-multiple-repos)
- [Configuration Reference](#configuration-reference)
  - [Environment Variables (.env.nucleus)](#environment-variables-envnucleus)
  - [Mission File (data/mission.json)](#mission-file-datamissionjson)
  - [Instance Config (.nucleus/config.json)](#instance-config-nucleusconfigjson)
  - [Plan-Based Resource Limits](#plan-based-resource-limits)
- [Using Nucleus](#using-nucleus)
  - [The nucleus CLI](#the-nucleus-cli)
  - [The bd CLI (Beads)](#the-bd-cli-beads)
  - [The Dashboard](#the-dashboard)
  - [The API](#the-api)
  - [AI Agents (Claude Code)](#ai-agents-claude-code)
  - [Telegram Bot](#telegram-bot)
- [How the System Works](#how-the-system-works)
  - [The Two-Layer Model](#the-two-layer-model)
  - [What Runs Inside k3s](#what-runs-inside-k3s)
  - [The Bead Lifecycle](#the-bead-lifecycle)
  - [The Brain (Knowledge Store)](#the-brain-knowledge-store)
  - [CronJobs and Background Processes](#cronjobs-and-background-processes)
- [Upgrading](#upgrading)
- [Stopping and Removing](#stopping-and-removing)
- [Troubleshooting](#troubleshooting)
- [Glossary](#glossary)

---

## Quick Start (5 minutes)

For the impatient. This gets Nucleus running on your machine:

```bash
# 1. Install Nucleus infrastructure
curl -sSL https://nucleusbrain.com/setup.sh | bash

# 2. Wire your project
cd ~/Code/my-app
nucleus init --api http://localhost:8100

# 3. Start the AI CEO
claude --agent nucleus
```

That's it. The wizard handles everything. Read on for details.

---

## What Is Nucleus?

Nucleus is an **autonomous AI enterprise platform**. You point it at your project, and it operates an AI workforce across 7 departments (called **pillars**):

| Pillar | What It Does |
|--------|-------------|
| **Engineering** | Writes code, manages CI/CD, deploys, fixes bugs |
| **Product** | Creates roadmaps, writes specs, prioritizes features |
| **Data** | Builds pipelines, manages the knowledge graph, runs analytics |
| **Revenue** | Handles pricing, sales strategy, market intelligence |
| **Customer Success** | Manages onboarding, documentation, support, retention |
| **Operations** | Controls finances, compliance, cost optimization, security |
| **People** | Evaluates AI agents, designs org structure, manages safety |

A human (you) sits above the AI CEO (**Nucleus**) and approves/rejects decisions. Over time, the system learns your judgment and becomes more autonomous.

Every action taken by any agent is recorded as a **bead** — a hash-linked, immutable audit entry. Beads form **chains**, chains form **blocks**, and blocks go to you for approval. This is how you maintain control.

---

## Architecture Overview

Nucleus runs as two completely separate layers that communicate over HTTP:

```
YOUR MACHINE
├── Docker Compose
│   └── k3s container (lightweight Kubernetes)
│       └── inst-<your-id> namespace
│           ├── nucleus-0 StatefulSet
│           │   ├── dolt (bead database, port 3307)
│           │   ├── orchestrator (API + dashboard + Telegram bot, port 8100)
│           │   └── neo4j (knowledge graph, port 7687)
│           ├── CronJobs (intake, forage, health, proposals...)
│           └── Agent Jobs (spawned on demand)
│
└── Your Project Repo (~/Code/my-app/)
    ├── .claude/agents/    (8 AI agent definitions)
    ├── .nucleus/config.json  (connection config)
    ├── .beads/            (local task tracking)
    └── CLAUDE.md          (project instructions)
```

**Layer 1 (infrastructure)** is a Docker image you pull. You never build it. It runs your brain, API, dashboard, bead store, and knowledge graph.

**Layer 2 (agent files)** lives in your project repo. These are plain text files that Claude Code reads to understand how to act as different AI roles.

They connect via HTTP: agents call `http://localhost:8100/api/*`.

---

## Installation

### Prerequisites

| Requirement | Minimum Version | Check | Install |
|------------|----------------|-------|---------|
| **Docker** | 20.10+ | `docker --version` | [docs.docker.com/get-docker](https://docs.docker.com/get-docker/) |
| **Docker Compose** | v2+ | `docker compose version` | Included with Docker Desktop |
| **Python** | 3.10+ | `python3 --version` | [python.org](https://python.org) |
| **Git** | 2.30+ | `git --version` | [git-scm.com](https://git-scm.com) |
| **Claude Code** | Latest | `claude --version` | `npm install -g @anthropic-ai/claude-code` |
| **Beads CLI** | Latest | `bd --version` | `npm install -g beads` |
| **Anthropic API Key** | — | — | [console.anthropic.com/settings/keys](https://console.anthropic.com/settings/keys) |

> **Note**: Docker must be **running**, not just installed. Verify with `docker info`.

### Option A: One-Line Installer (Recommended)

```bash
curl -sSL https://nucleusbrain.com/setup.sh | bash
```

This launches an interactive 8-step wizard:

| Step | What It Asks | Why |
|------|-------------|-----|
| 1/8 | Company name, industry | Names your instance, tailors pillar behavior |
| 2/8 | Stage (idea → scaling), team size | Adjusts default resource allocation and autonomy |
| 3/8 | Operating style (3 sliders) | Risk tolerance, planning horizon, AI autonomy |
| 4/8 | Greenfield vs. brownfield + database URL | Determines whether to run schema import |
| 5/8 | Mission statement, values | Seeds the brain with your company identity |
| 6/8 | Top priorities | Creates initial beads (work items) |
| 7/8 | Which pillars to activate | Controls which AI departments start working |
| 8/8 | API keys, Telegram bot, plan | Credentials and billing tier |

**What happens behind the scenes:**
1. Clones the platform repo into `~/nucleus` (or `$NUCLEUS_DIR`)
2. Creates a Python venv with wizard dependencies
3. Runs the TUI wizard (`scripts/setup-wizard.py`)
4. Generates `.env.nucleus` (environment config) and `data/mission.json` (identity)
5. Starts `docker compose up -d`
6. Bootstrap container renders K8s templates + applies them to k3s
7. Waits for orchestrator health check
8. Registers Telegram webhook (if bot token provided)

**Custom install directory:**
```bash
NUCLEUS_DIR=~/my-custom-path curl -sSL https://nucleusbrain.com/setup.sh | bash
```

### Option B: Manual Setup

For full control over every setting:

```bash
# 1. Clone the platform repo
git clone --depth 1 https://github.com/nucleusbrain/setup.git ~/nucleus
cd ~/nucleus

# 2. Create your environment file (see Configuration Reference for all variables)
cat > .env.nucleus << 'EOF'
INSTANCE_ID=mycompany
PLAN=pro
ORCHESTRATOR_PORT=8100
ANTHROPIC_API_KEY=sk-ant-api03-your-key-here
SINGLE_INSTANCE=true
DOLT_HOST=dolt
DOLT_PORT=3306
DOLT_USER=root
DOLT_DB=enterprise_ai
EOF

# 3. Create your mission file
mkdir -p data
cat > data/mission.json << 'EOF'
{
  "instance_id": "mycompany",
  "mission": {
    "statement": "Build the best widget platform",
    "values": ["quality", "speed"]
  },
  "context": {
    "company_name": "My Company",
    "industry": "SaaS / Software",
    "stage": "early",
    "team_size": 2
  },
  "objectives": [
    {"id": "obj-1", "title": "Ship MVP", "priority": 1, "status": "active"}
  ]
}
EOF

# 4. Start Nucleus
docker compose --env-file .env.nucleus up -d
```

Wait ~90 seconds for k3s to boot and the bootstrap to finish:

```bash
# Verify health
curl -s http://localhost:8100/health | python3 -m json.tool

# Verify version
curl -s http://localhost:8100/api/version | python3 -m json.tool

# Open dashboard
open http://localhost:8100/admin
```

---

## Connecting Your Project

After the infrastructure is running, you wire your project repo to it.

### Greenfield: Starting Fresh

You have a new project with no existing tools:

```bash
cd ~/Code/my-new-app
git init   # if not already a git repo

# Wire it to Nucleus
nucleus init --api http://localhost:8100
```

**What `nucleus-init.sh` does:**

| Step | Action | Result |
|------|--------|--------|
| 1 | Detects your stack | Reads `package.json`, `pyproject.toml`, `Cargo.toml`, etc. |
| 2 | Initializes beads | Creates `.beads/` directory with Dolt-backed task tracking |
| 3 | Creates agent definitions | Adds `.claude/agents/` with 8 agent `.md` files |
| 4 | Creates instance config | Writes `.nucleus/config.json` with connection info |
| 5 | Verifies connection | Pings `http://localhost:8100/health` |

**Supported stacks** (auto-detected):

| Stack | Detected Via | Package Manager |
|-------|-------------|-----------------|
| Next.js | `"next"` in package.json | npm/yarn/pnpm/bun |
| React | `"react"` in package.json | npm/yarn/pnpm/bun |
| Vue | `"vue"` in package.json | npm/yarn/pnpm/bun |
| Svelte | `"svelte"` in package.json | npm/yarn/pnpm/bun |
| Node.js | package.json (generic) | npm/yarn/pnpm/bun |
| Python | pyproject.toml / setup.py / requirements.txt | pip/poetry/pipenv/uv |
| Rust | Cargo.toml | cargo |
| Go | go.mod | go |
| Ruby | Gemfile | bundler |

**Databases** (also auto-detected): Supabase, Prisma, Drizzle.

After init, your project directory looks like:

```
my-new-app/
├── .claude/agents/
│   ├── nucleus.md          # AI CEO orchestrator
│   ├── engineering.md      # Code, CI/CD, deploys
│   ├── product.md          # Roadmap, specs
│   ├── data.md             # Analytics, ML
│   ├── revenue.md          # Sales, pricing
│   ├── customer-success.md # Support, retention
│   ├── operations.md       # Finance, compliance
│   └── people.md           # Team, hiring
├── .nucleus/
│   └── config.json         # Connection to running Nucleus
├── .beads/                 # Task tracking (Dolt-backed)
└── (your project files)
```

### Brownfield: Existing Project

You have an existing codebase and optionally a database:

```bash
cd ~/Code/my-existing-app

# Option 1: Just wire agents (no database import)
nucleus init --api http://localhost:8100

# Option 2: With database connection (set in .env.nucleus BEFORE starting)
# Edit ~/nucleus/.env.nucleus and add:
#   DATABASE_URL=postgresql://user:pass@host:5432/dbname
# Then restart:
docker compose -f ~/nucleus/docker-compose.nucleus.yml --env-file ~/nucleus/.env.nucleus up -d
```

**What the brownfield import does:**

When `DATABASE_URL` is set, the bootstrap container automatically:

1. **Connects** to your database (PostgreSQL or SQLite)
2. **Introspects** the schema — tables, columns, foreign keys, constraints, row counts
3. **Maps** tables to entity types, foreign keys to relationships
4. **Imports** the structure into the brain (knowledge graph)
5. **Generates** semantic questions about ambiguous columns

Your database becomes part of the brain. Agents can query it via `curl http://localhost:8100/api/brownfield/query`.

**Database URL formats:**

| Database | Format | Example |
|----------|--------|---------|
| PostgreSQL | `postgresql://user:pass@host:port/dbname` | `postgresql://postgres:secret@localhost:5432/myapp` |
| PostgreSQL (SSL) | Add `?sslmode=require` | `postgresql://postgres:secret@db.example.com:5432/myapp?sslmode=require` |
| SQLite | File path or URI | `sqlite:///path/to/db.sqlite` or just `data.db` |

> **Note**: If your database is on `localhost` from Docker's perspective, use `host.docker.internal` instead of `localhost` in the connection string.

### Org Mode: Multiple Repos

If your project spans multiple repositories (e.g., frontend + backend + mobile):

```bash
cd ~/Code/myorg        # parent directory containing: frontend/, backend/, mobile/

nucleus init --api http://localhost:8100
```

Org mode is **auto-detected** when:
- The current directory is **not** a git repo
- But it **contains** subdirectories that **are** git repos

**What org mode does differently:**

| Feature | Single-Repo Mode | Org Mode |
|---------|-----------------|----------|
| Agent definitions | `.claude/agents/` in repo | `.claude/agents/` at org root (shared) |
| Beads tracking | `.beads/` in repo | `.beads/` at org root (shared) |
| Sub-repo wiring | — | Each repo gets `.claude/settings.local.json` pointing to shared agents |
| Config | `.nucleus/config.json` with 1 project | `.nucleus/config.json` with `repos[]` array |

After org init:
```bash
claude --agent nucleus                    # AI CEO across all repos
cd frontend && claude --agent engineering  # Engineer inside a specific repo
bd ready                                  # Work across all repos
```

---

## Configuration Reference

Nucleus is configured through three files. This section is the complete reference for every variable and what it controls.

### Environment Variables (.env.nucleus)

This file lives at the root of the Nucleus platform directory (`~/nucleus/.env.nucleus`). It controls the Docker Compose deployment.

#### Core Settings

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `INSTANCE_ID` | Yes | `nucleus` | Unique identifier for your instance. Used for K8s namespace (`inst-<id>`), bead prefixes, and API scoping. Slug-format: lowercase, hyphens, max 40 chars. |
| `PLAN` | Yes | `pro` | Resource tier. Determines CPU/memory limits, storage sizes, and feature gates. Values: `free`, `pro`, `team`, `enterprise`, `enterprise_plus`. See [Plan-Based Resource Limits](#plan-based-resource-limits). |
| `ORCHESTRATOR_PORT` | No | `8100` | The port exposed on your machine. Maps to port 80 inside k3s. Change if 8100 is occupied. |
| `NUCLEUS_VERSION` | No | `latest` | Docker image tag to use. The wizard pins this to the current release (e.g., `v0.5.15`). Set explicitly to pin a version or upgrade. |
| `SINGLE_INSTANCE` | No | `true` | When `true`, the control plane is mounted directly into the orchestrator (no external control plane needed). Set to `false` for multi-tenant managed hosting. |

#### LLM Credentials

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `ANTHROPIC_API_KEY` | **Yes** | — | Your Anthropic API key. Starts with `sk-ant-`. Used by all AI agent operations, brain analysis, and recommendations. Get one at [console.anthropic.com](https://console.anthropic.com/settings/keys). |

#### Database (Dolt — Bead Store)

These configure the internal Dolt database that stores beads, chains, and blocks. Defaults work for the Docker Compose setup — you generally don't need to change these.

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `DOLT_HOST` | No | `dolt` | Hostname of the Dolt server. `dolt` resolves to the Dolt sidecar container inside k3s. |
| `DOLT_PORT` | No | `3306` | MySQL-compatible port for Dolt. Internal to k3s — not exposed to your machine by default. |
| `DOLT_USER` | No | `root` | Dolt database user. |
| `DOLT_PASSWORD` | No | (empty) | Dolt database password. Empty by default (no auth inside k3s). |
| `DOLT_DB` | No | `enterprise_ai` | Database name. Changed only in multi-tenant scenarios. |
| `DOLT_SSL` | No | `false` | Enable SSL for Dolt connections. Values: `true`, `1`, `yes`. |

#### Knowledge Graph (Neo4j)

Neo4j powers the brain's knowledge graph — entity relationships, spreading activation, and semantic search.

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `NEO4J_PASSWORD` | Recommended | Auto-generated | Password for the Neo4j instance. The bootstrap auto-generates one if not provided. **Save this** — you need it to connect to the graph directly. |
| `NEO4J_URI` | No | `bolt://localhost:7687` | Connection URI. Set by the bootstrap. If unset in the orchestrator, graph features are gracefully disabled. |
| `NEO4J_USER` | No | `neo4j` | Neo4j username. |

#### Brownfield Database Import

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `DATABASE_URL` | No | (empty) | Connection string for your existing database. When set, the bootstrap runs schema introspection and imports your data model into the brain. Supports PostgreSQL and SQLite. |

#### Telegram Integration

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `TELEGRAM_BOT_TOKEN` | No | (empty) | Token from [@BotFather](https://t.me/BotFather). Enables the Telegram bot for notifications, approvals, and content intake. |
| `TG_GROUP_ID` | No | (empty) | Chat ID of your Telegram group (starts with `-100`). Enable "Topics" in the group for organized channels. |
| `TELEGRAM_WEBHOOK_SECRET` | No | (empty) | Shared secret for verifying Telegram webhook callbacks. Auto-generated if not set. |

#### GitHub Integration

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `GH_TOKEN` | No | (empty) | GitHub personal access token. Used by coding agents to create PRs, and by the GitHub notifier CronJob. |

#### X/Twitter Foraging

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `X_API_BEARER_TOKEN` | No | (empty) | X API v2 bearer token. Enables brain-driven content foraging from X. Used by the forage CronJob. |

#### Analytics (PostHog)

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `POSTHOG_API_KEY` | No | (empty) | PostHog project API key. Enables product analytics on the dashboard. |
| `POSTHOG_HOST` | No | `https://us.i.posthog.com` | PostHog instance URL. |

#### Payments

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `PAYMENT_ENABLED` | No | `false` | Enable x402 micropayment gates on API endpoints. When `false` (default for self-hosted), all endpoints are free. |

#### Supabase Connector

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `SUPABASE_URL` | No | (empty) | Your Supabase project URL. Enables the Supabase connector for user management and data sync. |
| `SUPABASE_KEY` | No | (empty) | Supabase anon/service role key. |

#### Advanced / Internal

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `ENVIRONMENT` | No | (empty) | Set to `dev`, `development`, or `local` to enable CORS from any origin (development mode). |
| `MOUNT_CONTROL_PLANE` | No | (empty) | Explicitly mount the control plane API routes. Normally auto-enabled when `SINGLE_INSTANCE=true`. |
| `AUTO_REGISTER_INSTANCE` | No | (empty) | Auto-register this instance with the platform control plane on startup. |
| `MISSION_BOOTSTRAP_JSON` | No | (empty) | Inline JSON for mission bootstrap (alternative to `data/mission.json` file). |
| `BEADS_SYNC_INTERVAL` | No | `60` | Seconds between background bead sync operations. |
| `LEASE_REAPER_INTERVAL` | No | `60` | Seconds between lease reaper cycles (cleans up stale agent leases). |
| `SNAPSHOT_INTERVAL` | No | `3600` | Seconds between system state snapshots. |
| `ALERT_INTERVAL` | No | `900` | Seconds between alert evaluation cycles. |
| `CONFIG_WATCH_INTERVAL` | No | `5` | Seconds between config file change polls. |
| `BEAD_CLAIM_MODE` | No | `warn` | How to handle bead claim conflicts. `warn` = log, `strict` = reject, `off` = ignore. |
| `BEAD_API_URL` | No | `http://127.0.0.1:8100` | API URL used by the claim client. |
| `API_BASE_URL` | No | `http://localhost:8100` | Base URL for pillar awareness API calls. |
| `TRUST_AUTO_APPROVE` | No | `1` | Enable trust-based auto-approval. `1` = enabled, `0` = all blocks require manual approval. |
| `REPO_ROOT` | No | (empty) | Override path to the repository root. Used inside Docker containers. |
| `INSTANCE_SYNC_DISABLED` | No | (empty) | Set to `1`/`true`/`yes` to disable background instance syncing. |
| `NUCLEUS_NOTIFICATIONS_ENABLED` | No | `1` | Master switch for Telegram notifications. `0` disables all outgoing messages. |
| `CONTROL_PLANE_URL` | No | (empty) | URL of the external control plane (multi-tenant mode only). |

---

### Mission File (data/mission.json)

This file defines your instance's identity. It's created by the setup wizard or manually. The brain reads it to understand **who you are** and **what matters**.

```json
{
  "instance_id": "mycompany",
  "mission": {
    "statement": "Build the best widget platform",
    "vision": "A world where every widget is smart",
    "values": ["quality", "speed", "transparency"]
  },
  "context": {
    "company_name": "My Company",
    "tagline": "Smart widgets for everyone",
    "industry": "SaaS / Software",
    "stage": "early",
    "team_size": 2,
    "geography": "Global",
    "tech_stack": ["nextjs", "supabase"],
    "project_type": "greenfield",
    "brownfield": {
      "has_database": false,
      "database_type": ""
    }
  },
  "objectives": [
    {
      "id": "obj-1",
      "title": "Ship MVP by end of month",
      "pillar": "",
      "priority": 1,
      "status": "active"
    },
    {
      "id": "obj-2",
      "title": "Get 10 beta users",
      "pillar": "revenue",
      "priority": 2,
      "status": "active"
    }
  ],
  "operating_style": {
    "risk_tolerance": 0.25,
    "time_horizon": 0.25,
    "autonomy": 0.25
  },
  "governance": {
    "initial_trust": "hitl"
  },
  "pillar_customizations": {
    "engineering": { "pillar": "engineering", "enabled": true },
    "product": { "pillar": "product", "enabled": true },
    "data": { "pillar": "data", "enabled": false },
    "revenue": { "pillar": "revenue", "enabled": false },
    "customer_success": { "pillar": "customer_success", "enabled": false },
    "operations": { "pillar": "operations", "enabled": true },
    "people": { "pillar": "people", "enabled": false }
  }
}
```

**Field reference:**

| Field | Type | Description |
|-------|------|-------------|
| `instance_id` | string | Must match `INSTANCE_ID` in `.env.nucleus` |
| `mission.statement` | string | Your company's reason for existing — the north star |
| `mission.vision` | string | Long-term aspiration (optional) |
| `mission.values` | string[] | Core values that guide AI decision-making |
| `context.stage` | enum | `idea`, `early`, `growing`, `established`, `scaling` |
| `context.team_size` | number | Number of humans on the team |
| `context.tech_stack` | string[] | Technologies used (auto-detected by `nucleus-init.sh`) |
| `context.project_type` | enum | `greenfield` or `brownfield` |
| `objectives[].priority` | number | 1 = highest priority |
| `objectives[].pillar` | string | Lock objective to a pillar, or `""` for any |
| `operating_style.risk_tolerance` | float | 0.0 (move fast) to 1.0 (careful) |
| `operating_style.time_horizon` | float | 0.0 (this quarter) to 1.0 (5-year plan) |
| `operating_style.autonomy` | float | 0.0 (ask me everything) to 1.0 (just do it) |
| `governance.initial_trust` | enum | `hitl` (human-in-the-loop), `hotl` (human-on-the-loop), `autonomous` |
| `pillar_customizations.*.enabled` | bool | Whether the pillar is active |

---

### Instance Config (.nucleus/config.json)

This file lives in **your project repo** (not the Nucleus platform directory). Created by `nucleus-init.sh`.

**Single-repo mode:**
```json
{
  "instance_id": "my-app",
  "api_url": "http://localhost:8100",
  "project": {
    "name": "my-app",
    "stack": "nextjs",
    "package_manager": "npm",
    "test_command": "npm test",
    "lint_command": "npm run lint",
    "build_command": "npm run build",
    "database": "supabase"
  },
  "created_at": "2026-03-20T12:00:00Z"
}
```

**Org mode:**
```json
{
  "mode": "org",
  "org_name": "myorg",
  "instance_id": "myorg",
  "nucleus_api": "http://localhost:8100",
  "repos": [
    { "path": "frontend", "stack": "nextjs", "files": ["package.json"] },
    { "path": "backend", "stack": "python", "files": ["pyproject.toml"] },
    { "path": "mobile", "stack": "react", "files": ["package.json"] }
  ],
  "created_at": "2026-03-20T12:00:00Z"
}
```

---

### Plan-Based Resource Limits

Your `PLAN` determines K8s resource quotas and storage. These are enforced at the namespace level.

| Resource | Free | Pro (default) | Enterprise |
|----------|------|---------------|------------|
| **Namespace CPU request** | 1 core | 2 cores | 8 cores |
| **Namespace CPU limit** | 2 cores | 4 cores | 16 cores |
| **Namespace memory request** | 2 Gi | 4 Gi | 16 Gi |
| **Namespace memory limit** | 4 Gi | 8 Gi | 32 Gi |
| **Max pods** | 10 | 15 | 50 |
| **Max PVCs** | 5 | 5 | 20 |
| **Dolt storage** | 2 Gi | 5 Gi | 20 Gi |
| **Brain storage** | 2 Gi | 5 Gi | 20 Gi |
| **Intake storage** | 1 Gi | 2 Gi | 10 Gi |
| **Archive storage** | 5 Gi | 10 Gi | 50 Gi |
| **Orchestrator CPU limit** | 250m | 500m | 2 cores |
| **Orchestrator memory limit** | 256 Mi | 512 Mi | 2 Gi |

---

## Using Nucleus

### The nucleus CLI

The `nucleus` command is the primary user-facing tool. It's installed by the setup script (symlinked to `/usr/local/bin/nucleus` or `~/.local/bin/nucleus`).

```bash
nucleus help                # Show all commands
nucleus init                # Bootstrap Nucleus into current project
nucleus init --api URL      # With explicit API endpoint
nucleus status              # Show orchestrator health
nucleus version             # Show installed version
nucleus update              # Pull latest enterprise-ai updates
nucleus submit "Fix auth"   # Submit a task to the orchestrator
nucleus run                 # Run one task directly
nucleus run --issue eai-xxx # Run a specific bead
nucleus loop                # Continuous execution loop
nucleus autopilot           # Full autonomous mode (all pillars)
nucleus pending             # Show blocks awaiting approval
nucleus approve <block_id>  # Approve a block
nucleus reject <block_id>   # Reject a block
nucleus metrics             # Show usage metrics
```

**Key commands in depth:**

| Command | What It Does | When to Use |
|---------|-------------|-------------|
| `nucleus init` | Detects your stack, creates agents + beads + config | Once per project |
| `nucleus status` | Queries `/health` — shows WebSocket clients, pending approvals | Anytime you want a quick check |
| `nucleus run` | Claims a bead, executes it via Claude, handles approval | Test single-task execution |
| `nucleus loop` | Runs `nucleus run` repeatedly with a polling interval | Leave it running as a worker |
| `nucleus autopilot` | Runs all pillar agents concurrently | Fully autonomous mode |

**Environment variables for the CLI:**

| Variable | Default | Description |
|----------|---------|-------------|
| `ENTERPRISE_AI_HOME` | Auto-detected | Path to the enterprise-ai repo. Set explicitly if auto-detection fails. |

---

### The bd CLI (Beads)

Beads is the task tracking system. Every piece of work is a **bead** — think GitHub Issues but with dependency graphs, hash-linked audit trails, and AI-driven prioritization.

```bash
# Finding work
bd ready                    # Tasks available to work on (no blockers)
bd list --status=open       # All open tasks
bd list --status=in_progress # Tasks being worked on
bd show eai-xxx             # Full details on a specific bead
bd search "auth"            # Search by keyword

# Creating work
bd create --title="Build login page" \
  --description="Add email/password login with Supabase Auth" \
  --type=feature \
  --priority=2

# Working on tasks
bd update eai-xxx --status=in_progress  # Claim it (MANDATORY before coding)
# ... do the work ...
bd close eai-xxx                        # Mark complete

# Dependencies
bd dep add eai-yyy eai-xxx  # eai-yyy depends on eai-xxx
bd blocked                  # Show all blocked tasks

# Memory
bd remember "Always use edge functions for auth"  # Persist knowledge
bd memories auth            # Search remembered insights

# Health
bd stats                    # Project statistics
bd doctor                   # Check for sync issues
```

**Priority scale:**

| Priority | Label | Meaning |
|----------|-------|---------|
| 0 (P0) | Critical | Drop everything, fix now |
| 1 (P1) | High | Next up, ship this week |
| 2 (P2) | Medium | Default priority |
| 3 (P3) | Low | Do when time allows |
| 4 (P4) | Backlog | Someday/maybe |

**Types:** `task`, `feature`, `bug`, `epic`, `chore`

---

### The Dashboard

Access at `http://localhost:8100/admin` after starting Nucleus.

| Tab | What You See |
|-----|-------------|
| **Mission** | Instance identity, objectives, operating style, pillar health gauges |
| **Brain** | 3D force-directed knowledge graph — drag, zoom, inspect nodes and relationships |
| **Chains** | Bead-chain audit trail — every agent action, hashed and linked |
| **Recommendations** | AI-generated work suggestions based on dependencies and priorities |
| **Pillars** | Status of each AI department: active/idle, beads claimed, activity log |
| **Knowledge** | Everything the brain has ingested: sources, analysis results, quality scores |
| **Cluster** | K8s infrastructure state: pods, services, CronJobs, resource usage |
| **Connectors** | Integration status: Telegram, GitHub, PostHog |
| **Usage** | Token consumption, cost tracking per pillar |
| **Onboarding** | Setup progress and next steps |

**Architecture note:** The dashboard is built with Web Components — zero framework, zero build step, zero bundler. It works offline because all assets are vendored locally (no CDN dependencies).

---

### The API

Full Swagger documentation is available at `http://localhost:8100/docs`.

**Key endpoints:**

| Method | Path | Description |
|--------|------|-------------|
| `GET` | `/health` | System health (status, WebSocket clients, pending approvals) |
| `GET` | `/api/version` | Version info (version, git SHA, build time) |
| `POST` | `/tasks` | Submit a task to a pillar agent |
| `GET` | `/blocks/pending` | Blocks waiting for your approval |
| `POST` | `/blocks/{id}/approve` | Approve or reject a block |
| `GET` | `/issues` | List all beads |
| `GET` | `/issues/{id}` | Get a single bead with linked chains |
| `POST` | `/run` | Execute a bead through the full runner pipeline |
| `GET` | `/api/next` | Get AI-powered recommendation for what to work on |
| `GET` | `/api/next/{pillar}` | Get recommendation for a specific pillar |
| `POST` | `/api/brain/query` | Search the knowledge store |
| `POST` | `/api/intake/submit` | Feed content to the brain |
| `POST` | `/api/feed` | Send a signal (insight, blocker, discovery) |
| `POST` | `/api/brownfield/query` | Run SQL against your connected database |
| `GET` | `/api/instance/mission` | Get instance identity and objectives |
| `GET` | `/api/symbols/graph` | Entity relationship graph |
| `GET` | `/api/cluster` | K8s cluster state |
| `GET` | `/chains` | Recent chains |
| `GET` | `/chains/{id}/beads` | All beads in a chain |
| `GET` | `/dag` | Full DAG for chain visualization |
| `WS` | `/ws` | WebSocket for real-time bead events |

**Example API calls:**

```bash
# Health check
curl -s http://localhost:8100/health | python3 -m json.tool

# Get recommendation
curl -s http://localhost:8100/api/next | python3 -m json.tool

# Query the brain
curl -s http://localhost:8100/api/brain/query \
  -X POST -H 'Content-Type: application/json' \
  -d '{"query": "what is our tech stack?"}'

# Submit a task
curl -s http://localhost:8100/tasks \
  -X POST -H 'Content-Type: application/json' \
  -d '{"prompt": "Fix the login bug", "pillar": "engineering"}'

# Feed content to the brain
curl -s http://localhost:8100/api/intake/submit \
  -X POST -H 'Content-Type: application/json' \
  -d '{"content": "We decided to use Supabase for auth", "source_type": "brain_dump"}'
```

**Every API response** includes an `X-Nucleus-Version` header with the running version.

**Authentication modes:**

| Mode | How | When |
|------|-----|------|
| Self-hosted (`SINGLE_INSTANCE=true`) | No auth needed | Default for localhost |
| API Key | `X-API-Key: eai_*` header | Internal team members |
| Bearer Token | `Authorization: Bearer nb_*` header | External customers |
| x402 Micropayment | `X-Payment: <proof>` header | Pay-per-request (when `PAYMENT_ENABLED=true`) |

---

### AI Agents (Claude Code)

Agents are started via Claude Code with the `--agent` flag:

```bash
claude --agent nucleus        # AI CEO — orchestrates across all pillars
claude --agent engineering    # Engineering lead — writes code
claude --agent product        # Product lead — specs and roadmap
claude --agent data           # Data lead — analytics and pipelines
claude --agent revenue        # Revenue lead — pricing and sales
claude --agent customer-success  # CS lead — onboarding and support
claude --agent operations     # Ops lead — finance and compliance
claude --agent people         # People lead — team and safety
```

**What agents know:**
- They read your `CLAUDE.md` for project context
- They use `bd ready` to find work
- They query the API for recommendations and brain knowledge
- They follow bead workflow: claim → work → close
- They use conventional commits for all code changes

**Nucleus (the CEO) is special:**
- It receives brain dumps, ideas, and research
- It breaks work into beads and assigns to pillar agents
- It spawns pillar agents via `Agent(engineering)`, etc.
- It validates output before closing beads
- It never writes code itself — only orchestrates

---

### Telegram Bot

If you provided a bot token during setup, the bot is active in your Telegram group.

| Command | What It Does |
|---------|-------------|
| `/intake <url>` | Feed a URL to the brain for ingestion |
| `/beads` | Create, update, or close beads from chat |
| `/work [pillar] [N]` | Run N iterations of autonomous work |
| `/execute <bead-id>` | Approve a bead for K8s execution |
| `/skip <bead-id>` | Defer a proposed bead (re-proposed after 12h) |
| `/approve` / `/reject` | Approve/reject blocks via inline keyboard |
| `/brain <query>` | Search the knowledge store |
| `/status` | System health overview |
| `/help` | List available commands |

**Channel topics** (when Topics are enabled in your group):

| Topic | Purpose |
|-------|---------|
| General | General discussion |
| Alerts | System alerts and anomalies |
| Approvals | Bead proposals requiring your approval |
| Daily Digest | Daily summary of what shipped |
| Brain | Knowledge store updates |
| Intake | New content being ingested |
| Decisions | Architectural and strategic decisions |

---

## How the System Works

### The Two-Layer Model

```
┌─────────────────────────────────────────────────────┐
│ YOUR PROJECT REPO (Layer 2 — agent files)           │
│                                                     │
│ .claude/agents/*.md   ← Agent identity & behavior   │
│ .nucleus/config.json  ← Connection to Nucleus       │
│ .beads/              ← Local task tracking           │
│ CLAUDE.md            ← Project instructions          │
│                                                     │
│ claude --agent engineering  ← Claude Code reads      │
│ these files and connects to Layer 1 via HTTP         │
└────────────────────┬────────────────────────────────┘
                     │ HTTP (localhost:8100)
┌────────────────────▼────────────────────────────────┐
│ NUCLEUS INFRASTRUCTURE (Layer 1 — Docker)           │
│                                                     │
│ docker-compose.nucleus.yml                          │
│ └── k3s container (lightweight Kubernetes)          │
│     └── inst-<id> namespace                         │
│         ├── nucleus-0 StatefulSet                   │
│         │   ├── dolt       (bead SQL database)      │
│         │   ├── orchestrator (FastAPI API + dash)   │
│         │   └── neo4j      (knowledge graph)        │
│         ├── CronJobs (9 background tasks)           │
│         └── Agent Jobs (spawned on demand)           │
│                                                     │
│ Persistent volumes:                                 │
│   dolt-data, brain-data, intake-data, k3s-data      │
└─────────────────────────────────────────────────────┘
```

**Why k3s inside Docker?** Kubernetes gives Nucleus resource isolation, scheduling, persistent volumes, CronJobs, and rolling updates — all the things needed to run an AI workforce. k3s is a lightweight Kubernetes distribution that runs inside a single Docker container.

### What Runs Inside k3s

| Component | Kind | What It Does |
|-----------|------|-------------|
| `nucleus-0` | StatefulSet | Main pod with 3 containers (dolt, orchestrator, neo4j) |
| `orchestrator` | Container | FastAPI server: API, dashboard, Telegram bot, WebSocket, runner |
| `dolt` | Container | Bead database (MySQL-compatible with git-like versioning) |
| `neo4j` | Container | Knowledge graph (entity relationships, semantic search) |
| `intake-processor` | CronJob (15min) | Process the intake queue (URLs, text, files → brain) |
| `health-sweep` | CronJob (5min) | Check pod health, detect anomalies |
| `checkpoint-monitor` | CronJob (5min) | Detect gate completions, stale work, unblocked items |
| `forage-cycle` | CronJob (6h) | X/Twitter content foraging (if X API token set) |
| `brain-ingest` | CronJob (6h) | Ingest queued content into knowledge store |
| `brain-experiment` | CronJob (4h) | Run experimental brain queries |
| `propose-pod` | CronJob (3h) | Find ready beads, propose to Telegram for approval |
| `pod-executor` | CronJob (10min) | Launch K8s Jobs for approved beads |
| `github-notifier` | CronJob (10min) | Poll GitHub for new events, notify Telegram |
| `learning-loop-*` | CronJob (daily/weekly/monthly) | Learning cadence cycles |

### The Bead Lifecycle

Every piece of work follows this flow:

```
1. CREATE      bd create --title="..." --type=task
   │
   ▼
2. CLAIM       bd update eai-xxx --status=in_progress
   │           (mandatory — enforced by the system)
   │
   ▼
3. EXECUTE     Agent writes code, creates bead-chain
   │           Every tool use = a bead (hash-linked)
   │
   ▼
4. APPROVE     Beads → Chain → Block → Human approval
   │           (or auto-approve if trust score is high enough)
   │
   ▼
5. CLOSE       bd close eai-xxx
               Chain committed, results pushed
```

**Why is "claim" mandatory?** The system tracks transition timestamps (`open → in_progress → closed`). This data trains the RL system to predict task duration, detect stalls, and improve prioritization. Skipping `in_progress` breaks the learning loop.

### The Brain (Knowledge Store)

The brain is everything Nucleus has learned. Content arrives through multiple channels:

```
Telegram /intake   ──┐
X/Twitter foraging ──┤
Manual import      ──┤──→ intake-queue.jsonl ──→ process_intake.py
API /intake/submit ──┤         │
Brain dumps        ──┘         ▼
                         knowledge.db (SQLite)
                               │
                    ┌──────────┴──────────┐
                    ▼                     ▼
             Analysis Engine       Knowledge Graph
          (Anthropic API /        (Neo4j — entities,
           keyword fallback)       relationships)
                    │
                    ▼
          High-value results
          (keep/wire, relevance >= 0.7)
                    │
                    ▼
          Auto-create follow-up beads
```

**Brain CLI** (use anytime during a session):

```bash
./scripts/brain.sh context --short  # What the brain knows
./scripts/brain.sh gaps             # Topic coverage gaps
./scripts/brain.sh search "auth"    # Search all ingested content
./scripts/brain.sh authors          # Reliable sources ranked by quality
./scripts/brain.sh recent           # Latest ingestions
```

### CronJobs and Background Processes

These run automatically inside k3s:

| Job | Schedule | What It Does |
|-----|----------|-------------|
| `intake-processor` | Every 15 min | Processes `intake-queue.jsonl` → analyze → store in brain |
| `health-sweep` | Every 5 min | Checks pod health, disk, memory, alerts on anomalies |
| `checkpoint-monitor` | Every 5 min | Detects gate completions, stale work, newly unblocked items |
| `propose-pod` | Every 3 hours | Finds ready beads, sends proposals to Telegram Approvals topic |
| `pod-executor` | Every 10 min | Detects in_progress beads, launches K8s coding agent Jobs |
| `github-notifier` | Every 10 min | Polls GitHub for commits, PRs, CI status → notifies Telegram |
| `forage-cycle` | Every 6 hours | X/Twitter foraging with adaptive brain-driven queries |
| `brain-ingest` | Every 6 hours | Bulk brain ingestion cycle |
| `brain-experiment` | Every 4 hours | Experimental brain queries and analysis |
| `learning-loop-daily` | 6:00 AM | Daily learning digest — what shipped, what broke |
| `learning-loop-weekly` | Sunday 8:00 AM | Weekly strategic review |
| `learning-loop-monthly` | 1st of month 10:00 AM | Monthly architecture evaluation |

---

## Running Multiple Instances

Each Nucleus instance lives in its own directory. This gives complete isolation -- separate Docker Compose projects, separate volumes, separate ports.

### Setup

```bash
# Instance 1 — your main product (port auto-detected: 8100)
NUCLEUS_DIR=~/nucleus-product curl -sSL https://nucleusbrain.com/setup.sh | bash

# Instance 2 — a side project (port auto-detected: 8200)
NUCLEUS_DIR=~/nucleus-sideproject curl -sSL https://nucleusbrain.com/setup.sh | bash

# Instance 3 — a client project (port auto-detected: 8300)
NUCLEUS_DIR=~/nucleus-client curl -sSL https://nucleusbrain.com/setup.sh | bash
```

The wizard automatically scans ports 8100-8800 and picks the next free one. You can also set `ORCHESTRATOR_PORT` manually in `.env.nucleus`.

### What Each Instance Gets

| Resource | Isolation |
|----------|-----------|
| **Directory** | `~/nucleus-<name>/` -- completely separate |
| **Docker volumes** | Namespaced by directory (no collisions) |
| **Port** | 8100, 8200, 8300... (auto-detected or manual) |
| **Mission** | Its own `data/mission.json` |
| **Brain** | Its own knowledge store and graph |
| **Beads** | Its own bead database |

### Managing Multiple Instances

```bash
# Start/stop specific instances
cd ~/nucleus-product && nucleus start
cd ~/nucleus-sideproject && nucleus stop

# Check all running instances
docker ps --filter "ancestor=rancher/k3s:v1.31.6-k3s1" --format "table {{.Names}}\t{{.Ports}}\t{{.Status}}"

# Wire a project to a specific instance
cd ~/Code/my-app
nucleus init --api http://localhost:8100    # connects to instance on port 8100

cd ~/Code/side-project
nucleus init --api http://localhost:8200    # connects to instance on port 8200
```

### Resource Considerations

Each instance runs a k3s container with its own Kubernetes cluster. On a typical dev machine:

| Instances | RAM (idle) | RAM (active) | CPU (idle) |
|-----------|-----------|-------------|-----------|
| 1 | ~1.5 GB | ~3 GB | Minimal |
| 2 | ~3 GB | ~5 GB | Low |
| 3+ | ~4.5 GB+ | ~7 GB+ | Moderate |

If you're running 3+ instances, consider the `free` plan for less-active instances to reduce resource limits.

---

## Upgrading

When a new Nucleus version is released:

```bash
cd ~/nucleus

# Option 1: Specific version
# Edit .env.nucleus: change NUCLEUS_VERSION=v0.5.15 to v0.6.0
docker compose --env-file .env.nucleus pull
docker compose --env-file .env.nucleus up -d

# Option 2: Latest
docker compose --env-file .env.nucleus pull
docker compose --env-file .env.nucleus up -d
```

**What happens during upgrade:**
1. New images are pulled
2. k3s container restarts
3. Bootstrap container detects the version change (`old_version → new_version`)
4. Migration runner executes schema changes and CronJob updates
5. Orchestrator pod restarts with new code
6. Data persists in Docker volumes — nothing is lost

**Verify the upgrade:**
```bash
curl -s http://localhost:8100/api/version | python3 -m json.tool
# Look for the new version number
```

**Also update the CLI:**
```bash
nucleus update   # Pulls latest enterprise-ai repo
```

---

## Stopping and Removing

```bash
cd ~/nucleus

# Stop (preserves all data)
docker compose --env-file .env.nucleus down

# Restart later
docker compose --env-file .env.nucleus up -d

# Stop AND delete all data (IRREVERSIBLE)
docker compose --env-file .env.nucleus down -v
```

**Persistent data volumes:**

| Volume | Contains | Survives `down` | Survives `down -v` |
|--------|----------|:---:|:---:|
| `k3s-data` | Kubernetes state | Yes | **No** |
| `kubeconfig` | K8s auth config | Yes | **No** |
| `nucleus-data` | Beads, brain, intake, everything | Yes | **No** |

---

## Troubleshooting

### Container won't start

```bash
# Check container logs
docker compose --env-file .env.nucleus logs

# Check bootstrap specifically
docker compose --env-file .env.nucleus logs bootstrap

# Check k3s health (exec into the running container)
docker exec $(docker ps -q -f name=k3s) kubectl get pods -A

# Check orchestrator logs
docker exec $(docker ps -q -f name=k3s) kubectl logs -n inst-<your-id> nucleus-0 -c orchestrator --tail=50
```

### API returns 502 or connection refused

The orchestrator pod may still be starting. k3s needs ~90 seconds on first boot.

```bash
# Wait, then check
sleep 90
curl -s http://localhost:8100/health

# If still failing, check pod status
docker exec $(docker ps -q -f name=k3s) kubectl get pods -n inst-<your-id>
```

### Port 8100 already in use

Change `ORCHESTRATOR_PORT` in `.env.nucleus`:

```
ORCHESTRATOR_PORT=8200
```

Then restart:
```bash
docker compose --env-file .env.nucleus up -d
```

### Dashboard shows empty Brain tab

Hard refresh (`Ctrl+Shift+R`). The dashboard uses vendored assets (no CDN) so it works offline. If nodes still don't render, check the browser console for JavaScript errors.

### Brownfield import failed

```bash
# Check bootstrap logs
docker compose --env-file .env.nucleus logs bootstrap | grep -i brown

# Common causes:
# 1. Special characters in DATABASE_URL need URL-encoding
# 2. Database on localhost → use host.docker.internal instead
# 3. SSL required but sslmode not set → add ?sslmode=require
# 4. Firewall blocking Docker's network
```

### Telegram bot not responding

```bash
# Verify webhook is registered
curl -s "https://api.telegram.org/bot<YOUR_TOKEN>/getWebhookInfo" | python3 -m json.tool

# Re-register webhook manually
curl -s -X POST "https://api.telegram.org/bot<YOUR_TOKEN>/setWebhook" \
  -d "url=https://your-domain.com/webhook/telegram"
```

For localhost-only setups, the Telegram bot uses **polling** mode (no webhook needed). Ensure `TELEGRAM_BOT_TOKEN` and `TG_GROUP_ID` are set in `.env.nucleus`.

### bd (beads) CLI errors

```bash
# Circuit breaker tripped (common after rapid commands)
pkill -9 -f "dolt sql-server"
sleep 5
bd stats  # auto-restarts dolt

# Journal corruption
cd .beads/dolt/enterprise_ai
dolt fsck --revive-journal-with-data-loss
dolt gc
cd -
bd stats

# Schema drift (missing columns)
./scripts/dolt-migrate.sh
```

### Agent can't connect to API

```bash
# Verify API is running
curl -s http://localhost:8100/health

# Check .nucleus/config.json has the right URL
cat .nucleus/config.json

# Re-wire the project
nucleus init --api http://localhost:8100
```

### How to see what's happening

```bash
# Live container logs
docker compose --env-file .env.nucleus logs -f

# Orchestrator specifically
docker exec $(docker ps -q -f name=k3s) kubectl logs -f -n inst-<id> nucleus-0 -c orchestrator

# CronJob runs
docker exec $(docker ps -q -f name=k3s) kubectl get jobs -n inst-<id> --sort-by=.metadata.creationTimestamp

# Resource usage
docker exec $(docker ps -q -f name=k3s) kubectl top pods -n inst-<id>
```

---

## Glossary

| Term | Definition |
|------|-----------|
| **Bead** | A single unit of work — like a GitHub Issue with hash-linked audit trail and dependency tracking. |
| **Chain** | An ordered sequence of beads created during one agent session. Every tool use = one bead added to the chain. |
| **Block** | A group of chains that goes to a human for approval. Think: a pull request for AI work. |
| **Pillar** | One of 7 AI departments (Engineering, Product, Data, Revenue, CS, Operations, People). |
| **Nucleus** | The AI CEO — orchestrates work across pillars but never executes tasks directly. |
| **Brain** | The knowledge store — everything the system has learned (SQLite + Neo4j). |
| **Dolt** | Git-for-data SQL database that stores beads. Like MySQL but with branches, diffs, and merge. |
| **k3s** | Lightweight Kubernetes distribution. Runs inside Docker to give Nucleus scheduling, CronJobs, and resource isolation. |
| **Trust Score** | A multi-dimensional measure of how much autonomy an agent has earned. Builds slowly, erodes fast. |
| **HITL** | Human-In-The-Loop — AI proposes, you approve everything. |
| **HOTL** | Human-On-The-Loop — AI handles routine work, asks for big decisions. |
| **Brownfield** | Connecting Nucleus to an existing project with existing code/database. |
| **Greenfield** | Starting a new project from scratch with Nucleus. |
| **Intake** | The process of feeding content (URLs, text, files) into the brain. |
| **Forage** | Automated content discovery from X/Twitter and web sources. |
| **Operating Style** | Three sliders (risk, horizon, autonomy) that control how aggressively the AI operates. |
| **Mission** | Your company's identity — statement, values, objectives. The brain's north star. |
| **Instance** | One deployment of Nucleus. Identified by `INSTANCE_ID`. |

---

## Quick Reference Card

```
INSTALL      curl -sSL https://nucleusbrain.com/setup.sh | bash
WIRE REPO    nucleus init --api http://localhost:8100
START AI     claude --agent nucleus
FIND WORK    bd ready
CREATE TASK  bd create --title="..." --type=task --priority=2
CLAIM TASK   bd update eai-xxx --status=in_progress
CLOSE TASK   bd close eai-xxx
HEALTH       curl -s http://localhost:8100/health
VERSION      curl -s http://localhost:8100/api/version
DASHBOARD    http://localhost:8100/admin
API DOCS     http://localhost:8100/docs
LOGS         docker compose logs -f
STOP         docker compose down
UPGRADE      docker compose pull && up -d
```

---

*This manual is maintained alongside the Nucleus codebase. For the latest version, see `docs/USER-MANUAL.md` in the repository.*
