# Nucleus Brain

> Autonomous AI enterprise platform. Point it at your project, get a 7-department AI workforce.

Nucleus deploys an **AI CEO** (called Nucleus) that orchestrates 7 pillar agents -- Engineering, Product, Data, Revenue, Customer Success, Operations, and People -- to scale your company from 1-3 humans to enterprise-level output.

You stay above the AI. You approve or reject decisions. Over time, the system learns your judgment and becomes more autonomous.

## Quick Start

```bash
# Install (one command)
curl -sSL https://nucleusbrain.com/setup.sh | bash

# Wire your project
cd ~/Code/my-app
nucleus init --api http://localhost:8100

# Start the AI CEO
claude --agent nucleus
```

The installer asks 3 questions (name, API key, optional integrations) and starts. Nucleus itself handles the real onboarding in conversation.

## What's in This Repo

This is the **open-source setup toolkit**. It contains everything needed to deploy and connect Nucleus:

```
setup/
  setup.sh              One-line installer (curl target)
  setup-wizard.py       Minimal setup (3 questions: name, API key, integrations)
  docker-compose.yml    Infrastructure definition (k3s + bootstrap)
  nucleus               CLI tool (start, stop, status, init, update)
  nucleus-init.sh       Project bootstrapper (single-repo + org-mode)
  agents/               AI agent definitions (8 pillar agents)
    nucleus.md           AI CEO orchestrator
    engineering.md       Code, CI/CD, deploys
    product.md           Roadmap, specs, prioritization
    data.md              Analytics, ML, pipelines
    revenue.md           Sales, pricing, market intel
    customer-success.md  Onboarding, support, retention
    operations.md        Finance, compliance, security
    people.md            Team, hiring, agent evaluation
  .env.example          Environment variable template
  docs/                 Documentation
  VERSION               Current version
```

The orchestrator engine, brain, dashboard, and knowledge graph are **proprietary Docker images** pulled automatically during setup. You never build them -- they're pre-built and versioned.

## Prerequisites

| Requirement | Minimum | Check | Install |
|---|---|---|---|
| Docker | 20.10+ | `docker --version` | [docs.docker.com](https://docs.docker.com/get-docker/) |
| Docker Compose | v2+ | `docker compose version` | Included with Docker Desktop |
| Python | 3.10+ | `python3 --version` | [python.org](https://python.org) |
| Git | 2.30+ | `git --version` | [git-scm.com](https://git-scm.com) |
| Claude Code | Latest | `claude --version` | `npm install -g @anthropic-ai/claude-code` |
| Anthropic API Key | -- | -- | [console.anthropic.com](https://console.anthropic.com/settings/keys) |

Optional but recommended: `bd` (beads CLI) for task tracking -- `npm install -g beads`

## Architecture

```
YOUR MACHINE
  Docker Compose
    k3s container (lightweight Kubernetes)
      inst-<your-id> namespace
        nucleus-0 StatefulSet
          dolt         (bead database)
          orchestrator (API + dashboard + bot)
          neo4j        (knowledge graph)
        CronJobs (intake, forage, health, proposals...)
        Agent Jobs (spawned on demand)

  Your Project Repo (~/Code/my-app/)
    .claude/agents/      (AI agent definitions -- from this repo)
    .nucleus/config.json (connection config)
    .beads/              (local task tracking)
    CLAUDE.md            (project instructions)
```

**Layer 1** (infrastructure) runs inside Docker. You pull pre-built images.
**Layer 2** (agent files) lives in your project repo. Plain text files that Claude Code reads.

They connect over HTTP at `localhost:8100`.

## The `nucleus` CLI

After installation, the `nucleus` command is available:

```bash
nucleus help        # All commands
nucleus status      # Check if Nucleus is running
nucleus start       # Start infrastructure
nucleus stop        # Stop infrastructure (data preserved)
nucleus restart     # Restart infrastructure
nucleus logs -f     # Follow container logs
nucleus init        # Bootstrap Nucleus into current project
nucleus update      # Pull latest updates
nucleus version     # Show installed version
nucleus wizard      # Re-run the setup wizard
```

## Connecting Your Project

### Single Repo

```bash
cd ~/Code/my-app
nucleus init --api http://localhost:8100
```

This auto-detects your stack (Node/Python/Rust/Go/Ruby), creates agent definitions, initializes task tracking, and verifies the API connection.

### Multiple Repos (Org Mode)

```bash
cd ~/Code/myorg     # contains frontend/, backend/, mobile/
nucleus init --api http://localhost:8100
```

Auto-detected when the current directory isn't a git repo but contains subdirectories that are. Creates shared agents at the org root and wires each sub-repo to them.

### Brownfield (Existing Database)

Set `DATABASE_URL` in `.env.nucleus` before starting:

```
DATABASE_URL=postgresql://user:pass@host.docker.internal:5432/mydb
```

The bootstrap automatically introspects your schema and imports the data model into the brain.

## Multiple Instances

Each Nucleus instance lives in its own directory. The wizard auto-detects the next free port:

```bash
# Instance 1 (port 8100)
NUCLEUS_DIR=~/nucleus-projectA curl -sSL https://nucleusbrain.com/setup.sh | bash

# Instance 2 (port 8200)
NUCLEUS_DIR=~/nucleus-projectB curl -sSL https://nucleusbrain.com/setup.sh | bash
```

Each instance gets:
- Its own directory, `.env.nucleus`, and `data/mission.json`
- Its own Docker volumes (namespaced by directory)
- Its own port (8100, 8200, 8300...)
- Complete isolation -- instances don't share state

## Configuration

Three files control Nucleus:

### `.env.nucleus` -- Infrastructure Config

Created by the wizard. Key variables:

| Variable | Required | Default | What It Does |
|---|---|---|---|
| `INSTANCE_ID` | Yes | `nucleus` | Names your instance |
| `PLAN` | Yes | `pro` | Resource tier (free/pro/enterprise) |
| `ORCHESTRATOR_PORT` | No | `8100` | Port on your machine |
| `ANTHROPIC_API_KEY` | Yes | -- | Powers all AI operations |
| `TELEGRAM_BOT_TOKEN` | No | -- | Enables Telegram bot |
| `DATABASE_URL` | No | -- | Brownfield database import |
| `GH_TOKEN` | No | -- | GitHub PR creation |

See `.env.example` for the full list.

### `data/mission.json` -- Instance Identity

Your company's mission, values, priorities, and operating style. The brain reads this to understand what matters. Created by the wizard.

### `.nucleus/config.json` -- Project Connection

Lives in your project repo (not the Nucleus directory). Created by `nucleus init`. Maps your project's stack, commands, and API endpoint.

## Using the AI Agents

```bash
claude --agent nucleus        # AI CEO -- orchestrates across all pillars
claude --agent engineering    # Writes code, manages CI/CD
claude --agent product        # Specs, roadmap, prioritization
claude --agent data           # Analytics, ML, pipelines
claude --agent revenue        # Pricing, sales strategy
claude --agent customer-success  # Onboarding, support
claude --agent operations     # Finance, compliance, security
claude --agent people         # Team structure, agent evaluation
```

## Dashboard

Access at `http://localhost:8100/admin` -- brain visualization, bead chains, cluster state, recommendations, and more.

## API

Full Swagger docs at `http://localhost:8100/docs`. Key endpoints:

```bash
curl localhost:8100/health              # System health
curl localhost:8100/api/version         # Version info
curl localhost:8100/api/next            # AI recommendation
curl -X POST localhost:8100/api/brain/query -d '{"query":"..."}'  # Brain search
```

## Versioning

Two things version independently:

| Layer | What | Updated By | Changes |
|-------|------|-----------|---------|
| **Toolkit** | Agents, CLI, wizard, compose | `nucleus update` (git pull) | Fast, lightweight |
| **Platform** | Docker images (orchestrator, brain, dashboard) | `nucleus upgrade` (docker pull) | Slower, heavier |

The toolkit declares which platform versions it's compatible with. Check with `nucleus doctor`.

```bash
# See both versions
nucleus version
#   Toolkit:   v1.0.0  (agents + CLI + wizard)
#   Platform:  v0.5.15 (configured in .env.nucleus)
#   Running:   v0.5.15 (from /api/version)
#   Compatible: toolkit <-> platform OK

# Update toolkit (new agents, CLI fixes, wizard improvements)
nucleus update
nucleus sync          # push new agents to connected projects

# Upgrade platform (new orchestrator, brain, dashboard features)
nucleus upgrade              # latest
nucleus upgrade 0.6.0        # specific version

# Full compatibility check
nucleus doctor
```

### Why separate?

Agent prompts change 10x more often than Docker images. You shouldn't need to pull 500MB of Docker images to get a prompt improvement. Conversely, a new platform feature shouldn't require re-running init in every project.

### How agents stay in sync

When you run `nucleus init`, it does two things:
1. **Reference**: Creates `.claude/settings.local.json` pointing to `~/nucleus/agents/`
2. **Fallback copy**: Also copies agents to `.claude/agents/` in case the toolkit moves

With the reference model, `nucleus update` automatically gives all projects new agents. If the reference path breaks, Claude Code falls back to the copied agents.

To force-sync copies: `nucleus sync`

## Stopping and Removing

```bash
nucleus stop                    # Stop (data preserved)
nucleus start                   # Start again later

# Remove everything (IRREVERSIBLE):
cd ~/nucleus
docker compose down -v          # Deletes all data volumes
```

## Troubleshooting

| Problem | Solution |
|---|---|
| Port 8100 in use | Change `ORCHESTRATOR_PORT` in `.env.nucleus`, then `nucleus restart` |
| API not responding | First boot takes ~90 seconds. Run `nucleus status` to check |
| Can't connect to DB | Use `host.docker.internal` instead of `localhost` in `DATABASE_URL` |
| Agent can't find API | Run `nucleus init --api http://localhost:8100` in your project |
| Container won't start | `nucleus logs` to see what happened |

## License

MIT -- see [LICENSE](LICENSE).

## Links

- Website: [nucleusbrain.com](https://nucleusbrain.com)
- Dashboard: `http://localhost:8100/admin` (after install)
- API docs: `http://localhost:8100/docs` (after install)
