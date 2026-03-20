#!/usr/bin/env python3
"""Nucleus Setup Wizard — Interactive TUI onboarding.

Usage:
    curl -sSL https://nucleusbrain.com/setup.sh | bash

Proper TUI with arrow-key menus, cursor movement, masked passwords.
"""

from __future__ import annotations

import atexit
import json
import os
import re
import secrets as _secrets
import shutil
import socket
import subprocess
import sys
import time
from pathlib import Path

# Reopen stdin from /dev/tty if piped (curl|bash)
if not sys.stdin.isatty():
    sys.stdin = open("/dev/tty", "r")

import questionary
from questionary import Style

# ---------------------------------------------------------------------------
# Paths — this file lives at the repo root (not scripts/)
# ---------------------------------------------------------------------------

REPO_ROOT = Path(__file__).resolve().parent
ENV_FILE = REPO_ROOT / ".env.nucleus"
COMPOSE_FILE = REPO_ROOT / "docker-compose.yml"
MISSION_FILE = REPO_ROOT / "data" / "mission.json"
ANALYTICS_FILE = REPO_ROOT / "data" / "wizard-analytics.jsonl"

# ---------------------------------------------------------------------------
# CS Instrumentation — track step timings and wizard completion
# ---------------------------------------------------------------------------

_wizard_start: float = 0.0
_step_timings: list[dict] = []
_wizard_instance_id: str = "unknown"
_wizard_completed: bool = False


def _track_step(step_name: str, step_num: int, duration: float, selection: str = ""):
    """Record timing for a single wizard step."""
    _step_timings.append(
        {
            "step_name": step_name,
            "step_number": step_num,
            "duration_seconds": round(duration, 2),
            "selection": selection[:100],
            "timestamp": time.time(),
        }
    )


def _emit_wizard_analytics(instance_id: str, completed: bool):
    """Write wizard analytics to JSONL."""
    total_duration = time.time() - _wizard_start if _wizard_start > 0 else 0
    payload = {
        "event": "wizard_completed" if completed else "wizard_abandoned",
        "instance_id": instance_id,
        "total_duration_seconds": round(total_duration, 2),
        "steps_completed": len(_step_timings),
        "steps": _step_timings,
        "completed": completed,
        "timestamp": time.time(),
    }
    try:
        ANALYTICS_FILE.parent.mkdir(exist_ok=True)
        with open(ANALYTICS_FILE, "a") as f:
            f.write(json.dumps(payload) + "\n")
    except Exception:
        pass


def _on_exit():
    """Emit analytics on wizard exit (handles Ctrl-C / early abandonment)."""
    global _wizard_completed
    if not _wizard_completed and _wizard_start > 0:
        _emit_wizard_analytics(_wizard_instance_id, completed=False)


atexit.register(_on_exit)

# ---------------------------------------------------------------------------
# Theme
# ---------------------------------------------------------------------------

style = Style(
    [
        ("qmark", "fg:cyan bold"),
        ("question", "bold"),
        ("answer", "fg:cyan bold"),
        ("pointer", "fg:cyan bold"),
        ("highlighted", "fg:cyan bold"),
        ("selected", "fg:green"),
        ("separator", "fg:#808080"),
        ("instruction", "fg:#808080"),
        ("text", ""),
    ]
)

# ---------------------------------------------------------------------------
# Display helpers
# ---------------------------------------------------------------------------

CYAN = "\033[36m"
GREEN = "\033[32m"
YELLOW = "\033[33m"
RED = "\033[31m"
DIM = "\033[90m"
BOLD = "\033[1m"
RESET = "\033[0m"

BANNER = f"""{CYAN}
    +------------------------------------------+
    |                                          |
    |   NUCLEUS                                |
    |   AI Enterprise Brain                    |
    |                                          |
    |   nucleusbrain.com                       |
    +------------------------------------------+
{RESET}"""


def ok(msg: str):
    print(f"  {GREEN}+{RESET} {msg}")


def warn(msg: str):
    print(f"  {YELLOW}!{RESET} {msg}")


def err(msg: str):
    print(f"  {RED}x{RESET} {msg}")


def dim(msg: str):
    print(f"  {DIM}{msg}{RESET}")


def heading(msg: str):
    print(f"\n  {BOLD}{msg}{RESET}\n")


def _ask_slider(
    message: str,
    left_label: str,
    right_label: str,
    tooltip: str,
    position_labels: list[str],
    default_idx: int,
) -> float:
    """Present a slider-style selection with 5 positions. Returns 0.0 to 1.0."""
    dim(tooltip)
    print(f"  {DIM}< {left_label}  ---  {right_label} >{RESET}")
    print()
    values = [0.0, 0.25, 0.5, 0.75, 1.0]
    choices = []
    for i, label in enumerate(position_labels):
        parts = []
        for j in range(5):
            parts.append("*" if j == i else "o")
        bar = "--".join(parts)
        choices.append(questionary.Choice(f"{bar}  {label}", value=values[i]))
    return ask(
        questionary.select,
        message=message,
        choices=choices,
        default=values[default_idx],
    )


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------


def slugify(text: str) -> str:
    text = text.lower().strip()
    text = re.sub(r"[^\w\s-]", "", text)
    text = re.sub(r"[\s_]+", "-", text)
    return re.sub(r"-+", "-", text).strip("-")[:40]


def find_free_port() -> int:
    for port in [8100, 8200, 8300, 8400, 8500, 8600, 8700, 8800]:
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
            if s.connect_ex(("127.0.0.1", port)) != 0:
                return port
    return 8100


def ask(fn, **kwargs):
    """Wrapper that exits cleanly on Ctrl-C."""
    result = fn(**kwargs, style=style).ask()
    if result is None:
        print(f"\n  {DIM}Setup cancelled.{RESET}\n")
        sys.exit(0)
    return result


# ---------------------------------------------------------------------------
# The wizard
# ---------------------------------------------------------------------------


def run():
    global _wizard_start, _wizard_instance_id, _wizard_completed
    _wizard_start = time.time()

    os.system("clear" if os.name != "nt" else "cls")
    print(BANNER)

    # --- Prerequisites ---
    docker_ok = shutil.which("docker") is not None
    if docker_ok:
        try:
            docker_ok = (
                subprocess.run(["docker", "info"], capture_output=True, timeout=10).returncode == 0
            )
        except Exception:
            docker_ok = False
    if docker_ok:
        ok("Docker is running")
    else:
        warn("Docker not running — configure now, launch later")

    # ------------------------------------------------------------------
    # Step 1: Identity
    # ------------------------------------------------------------------
    heading("1/8  Your business")
    _step_start = time.time()

    company = ask(
        questionary.text,
        message="Company name:",
        validate=lambda t: len(t.strip()) > 0 or "Required",
    )
    _wizard_instance_id = slugify(company)
    tagline = ask(questionary.text, message="One-line description:", default="")

    industry = ask(
        questionary.select,
        message="Industry:",
        choices=[
            "SaaS / Software",
            "E-commerce",
            "Agency / Consulting",
            "Restaurant / Food",
            "Retail",
            "Healthcare",
            "Construction / Trades",
            "Real Estate",
            "Logistics / Delivery",
            "Agriculture",
            "Education",
            "Finance / Fintech",
            questionary.Separator(),
            "Other",
        ],
    )
    if industry == "Other":
        industry = ask(questionary.text, message="Describe your industry:")

    _track_step("business", 1, time.time() - _step_start, company)

    # ------------------------------------------------------------------
    # Step 2: Stage
    # ------------------------------------------------------------------
    heading("2/8  Where you are")
    _step_start = time.time()

    stage = ask(
        questionary.select,
        message="Stage:",
        choices=[
            questionary.Choice("Idea -- nothing built yet", value="idea"),
            questionary.Choice("Early -- building or just launched", value="early"),
            questionary.Choice("Growing -- working, need to scale", value="growing"),
            questionary.Choice("Established -- profitable, optimizing", value="established"),
            questionary.Choice("Scaling -- rapid growth", value="scaling"),
        ],
    )

    team_size = int(
        ask(
            questionary.text,
            message="Team size (humans):",
            default="1",
            validate=lambda t: t.isdigit() and int(t) >= 1 or "Enter a number >= 1",
        )
    )
    geo = ask(questionary.text, message="Where do you operate?", default="Global")

    _track_step("stage", 2, time.time() - _step_start, stage)

    # ------------------------------------------------------------------
    # Step 3: Operating Style
    # ------------------------------------------------------------------
    heading("3/8  Operating style")
    _step_start = time.time()

    dim("How should your AI workforce operate? Adjust each slider.")
    dim("Defaults are based on your business stage.")
    print()

    _style_defaults: dict[str, tuple[int, int, int]] = {
        "idea": (1, 1, 1),
        "early": (1, 1, 1),
        "growing": (2, 2, 2),
        "established": (3, 3, 2),
        "scaling": (3, 3, 2),
    }
    _risk_def, _horizon_def, _autonomy_def = _style_defaults.get(stage, (2, 2, 2))

    risk_val = _ask_slider(
        message="Risk appetite:",
        left_label="Move fast, break things",
        right_label="Careful and thorough",
        tooltip="How much experimentation vs. stability do you want?",
        position_labels=[
            "Move fast, break things",
            "Lean bold",
            "Balanced",
            "Lean careful",
            "Careful and thorough",
        ],
        default_idx=_risk_def,
    )

    horizon_val = _ask_slider(
        message="Planning horizon:",
        left_label="Focus on this quarter",
        right_label="5-year plan",
        tooltip="Short-term execution vs. long-term strategy?",
        position_labels=[
            "Focus on this quarter",
            "Near-term focus",
            "Balanced",
            "Long-term leaning",
            "5-year plan",
        ],
        default_idx=_horizon_def,
    )

    autonomy_val = _ask_slider(
        message="AI autonomy:",
        left_label="Ask me everything",
        right_label="Just do it",
        tooltip="How much should the AI decide on its own?",
        position_labels=[
            "Ask me everything",
            "Check on big calls",
            "Balanced",
            "Mostly autonomous",
            "Just do it",
        ],
        default_idx=_autonomy_def,
    )

    operating_style = {
        "risk_tolerance": risk_val,
        "time_horizon": horizon_val,
        "autonomy": autonomy_val,
    }

    print()
    dim("These can be changed anytime in Settings.")

    _track_step(
        "operating_style",
        3,
        time.time() - _step_start,
        f"risk={risk_val},horizon={horizon_val},autonomy={autonomy_val}",
    )

    # ------------------------------------------------------------------
    # Step 4: Project state
    # ------------------------------------------------------------------
    heading("4/8  Starting point")
    _step_start = time.time()

    project_type = ask(
        questionary.select,
        message="Project state:",
        choices=[
            questionary.Choice("Greenfield -- starting fresh", value="greenfield"),
            questionary.Choice("Brownfield -- have existing tools/code", value="brownfield"),
        ],
    )

    existing_tools: list[str] = []
    database_url: str = ""
    if project_type == "brownfield":
        tools_str = ask(questionary.text, message="Current tools (comma-separated):", default="")
        existing_tools = [t.strip() for t in tools_str.split(",") if t.strip()]

        print()
        dim("Connect your existing database so Nucleus can learn your domain.")
        dim("Supported: PostgreSQL, SQLite. Leave blank to skip (add later).")
        print()

        def _validate_db_url(value: str) -> bool | str:
            v = value.strip()
            if not v:
                return True
            if v.lower().endswith((".db", ".sqlite", ".sqlite3", ".s3db")):
                return True
            if v.startswith(("postgresql://", "postgres://")):
                return True
            if v.startswith("sqlite:///"):
                return True
            return "Enter a PostgreSQL URL (postgresql://...) or SQLite path (.db/.sqlite)"

        raw_db_url = ask(
            questionary.text,
            message="Database connection string (or Enter to skip):",
            default="",
            validate=_validate_db_url,
        )
        database_url = raw_db_url.strip()

    _track_step("project", 4, time.time() - _step_start, project_type)

    # ------------------------------------------------------------------
    # Step 5: Mission
    # ------------------------------------------------------------------
    heading("5/8  Mission")
    _step_start = time.time()

    mission_stmt = ask(
        questionary.text,
        message="Why does your business exist?",
        validate=lambda t: len(t.strip()) > 0 or "Required",
    )
    values_str = ask(
        questionary.text, message="Core values (comma-separated):", default="quality, speed"
    )
    values = [v.strip() for v in values_str.split(",") if v.strip()]

    _track_step("mission", 5, time.time() - _step_start, mission_stmt[:50])

    # ------------------------------------------------------------------
    # Step 6: Goals
    # ------------------------------------------------------------------
    heading("6/8  Goals")
    _step_start = time.time()

    goal1 = ask(
        questionary.text,
        message="Top priority this month:",
        validate=lambda t: len(t.strip()) > 0 or "Required",
    )
    goal2 = ask(questionary.text, message="Second priority (optional):", default="")

    _track_step("goals", 6, time.time() - _step_start, goal1[:50])

    # ------------------------------------------------------------------
    # Step 7: Pillars & autonomy
    # ------------------------------------------------------------------
    heading("7/8  AI workforce")
    _step_start = time.time()

    default_pillars = ["Operations"]
    if stage in ("idea", "early"):
        default_pillars += ["Engineering", "Product"]
    elif stage == "growing":
        default_pillars += ["Revenue", "Customer Success"]
    elif stage in ("established", "scaling"):
        default_pillars += ["Data", "Revenue"]
        if team_size >= 3:
            default_pillars.append("People")

    all_pillars = [
        questionary.Choice(
            "Engineering -- code, CI/CD, DevOps",
            value="Engineering",
            checked="Engineering" in default_pillars,
        ),
        questionary.Choice(
            "Product -- roadmap, specs, research",
            value="Product",
            checked="Product" in default_pillars,
        ),
        questionary.Choice(
            "Data -- analytics, reporting, ML", value="Data", checked="Data" in default_pillars
        ),
        questionary.Choice(
            "Revenue -- sales, marketing, pricing",
            value="Revenue",
            checked="Revenue" in default_pillars,
        ),
        questionary.Choice(
            "Customer Success -- support, retention",
            value="Customer Success",
            checked="Customer Success" in default_pillars,
        ),
        questionary.Choice(
            "Operations -- finance, scheduling",
            value="Operations",
            checked="Operations" in default_pillars,
        ),
        questionary.Choice(
            "People -- hiring, culture, performance",
            value="People",
            checked="People" in default_pillars,
        ),
    ]

    enabled_names = ask(questionary.checkbox, message="Activate pillars:", choices=all_pillars)
    enabled_pillars = [n.lower().replace(" ", "_") for n in enabled_names]

    autonomy = ask(
        questionary.select,
        message="Autonomy level:",
        choices=[
            questionary.Choice("Cautious -- AI proposes, you approve everything", value="hitl"),
            questionary.Choice(
                "Balanced -- AI handles routine, asks for big decisions", value="hotl"
            ),
            questionary.Choice(
                "Autonomous -- AI runs independently, daily summary", value="autonomous"
            ),
        ],
    )

    _track_step("pillars", 7, time.time() - _step_start, ",".join(enabled_pillars))

    # ------------------------------------------------------------------
    # Step 8: Credentials & plan
    # ------------------------------------------------------------------
    heading("8/8  Connect")
    _step_start = time.time()

    dim("Nucleus uses Claude as its AI backbone.")
    dim("Get your API key at: https://console.anthropic.com/settings/keys")
    print()
    api_key = ask(
        questionary.password,
        message="Anthropic API key:",
        validate=lambda t: len(t.strip()) > 0 or "Required",
    )

    add_gh = ask(questionary.confirm, message="Add GitHub token?", default=False)
    gh_token = ""
    if add_gh:
        gh_token = ask(questionary.password, message="GitHub token:")

    add_tg = ask(
        questionary.confirm,
        message="Add Telegram bot? (notifications, approvals, intake)",
        default=False,
    )
    tg_token = ""
    tg_group = ""
    if add_tg:
        print()
        dim("Telegram connects Nucleus to your team for notifications,")
        dim("approval workflows, and content intake.")
        print()
        dim("To set up:")
        dim("  1. Open Telegram -> message @BotFather -> /newbot")
        dim("  2. Name it e.g. 'MyCompany Nucleus Bot'")
        dim("  3. Copy the bot token (format: 123456789:ABCdef...)")
        print()
        tg_token = ask(questionary.password, message="Bot token (from @BotFather):")
        print()
        dim("For the group ID:")
        dim("  1. Create a Telegram group (or supergroup with topics)")
        dim("  2. Add your bot to the group as admin")
        dim("  3. Send a message in the group, then visit:")
        dim("     https://api.telegram.org/bot<TOKEN>/getUpdates")
        dim("  4. Find the 'chat' -> 'id' field (starts with -100...)")
        print()
        tg_group = ask(questionary.text, message="Group ID (e.g. -1001234567890):", default="")
        if tg_group:
            dim("Tip: Enable topics in the group for organized channels")
            dim("(Group Settings -> Topics -> Enable)")

    neo4j_pw = "nucleus-kg-" + _secrets.token_hex(4)

    plan = ask(
        questionary.select,
        message="Plan:",
        choices=[
            questionary.Choice("Free -- testing, 50 recs/month, 1 pillar", value="free"),
            questionary.Choice("Pro -- full AI workforce, all 7 pillars, $49/mo", value="pro"),
            questionary.Choice("Team -- 5 seats, priority support, $149/mo", value="team"),
            questionary.Choice(
                "Enterprise -- self-hosted, custom SLAs, SSO, $499/mo",
                value="enterprise",
            ),
            questionary.Choice(
                "Enterprise Plus -- white-label, phone support, $999/mo",
                value="enterprise_plus",
            ),
        ],
    )

    _track_step("connect", 8, time.time() - _step_start, plan)

    # ------------------------------------------------------------------
    # Generate config
    # ------------------------------------------------------------------
    heading("Generating config...")

    instance_id = slugify(company)
    port = find_free_port()
    (REPO_ROOT / "data").mkdir(exist_ok=True)

    # mission.json
    all_pillar_names = [
        "engineering",
        "product",
        "data",
        "revenue",
        "customer_success",
        "operations",
        "people",
    ]
    objectives = [{"id": "obj-1", "title": goal1, "pillar": "", "priority": 1, "status": "active"}]
    if goal2:
        objectives.append(
            {"id": "obj-2", "title": goal2, "pillar": "", "priority": 2, "status": "active"}
        )

    mission = {
        "instance_id": instance_id,
        "mission": {"statement": mission_stmt, "vision": "", "values": values},
        "context": {
            "company_name": company,
            "tagline": tagline,
            "industry": industry,
            "stage": stage,
            "team_size": team_size,
            "geography": geo,
            "tech_stack": existing_tools,
            "project_type": project_type,
            "brownfield": {
                "has_database": bool(database_url),
                "database_type": (
                    "postgresql"
                    if database_url.startswith(("postgresql://", "postgres://"))
                    else "sqlite"
                    if database_url
                    else ""
                ),
            },
        },
        "objectives": objectives,
        "operating_style": operating_style,
        "governance": {"initial_trust": autonomy},
        "pillar_customizations": {
            p: {"pillar": p, "enabled": p in enabled_pillars} for p in all_pillar_names
        },
    }
    MISSION_FILE.write_text(json.dumps(mission, indent=2) + "\n")
    os.chmod(MISSION_FILE, 0o644)
    ok("data/mission.json")

    # .env.nucleus
    _version_file = REPO_ROOT / "VERSION"
    _pinned_version = "latest"
    if _version_file.exists():
        _pinned_version = f"v{_version_file.read_text().strip()}"
    env_lines = [
        f"# Nucleus -- {company}",
        f"# Generated {time.strftime('%Y-%m-%d %H:%M')}",
        "",
        f"INSTANCE_ID={instance_id}",
        f"PLAN={plan}",
        f"ORCHESTRATOR_PORT={port}",
        f"NUCLEUS_VERSION={_pinned_version}",
        "SINGLE_INSTANCE=true",
        "",
        f"ANTHROPIC_API_KEY={api_key}",
        "",
        "DOLT_HOST=dolt",
        "DOLT_PORT=3306",
        "DOLT_USER=root",
        "DOLT_DB=enterprise_ai",
    ]
    if database_url:
        env_lines.extend(["", f"DATABASE_URL={database_url}"])
    if gh_token:
        env_lines.extend(["", f"GH_TOKEN={gh_token}"])
    if tg_token:
        env_lines.extend(["", f"TELEGRAM_BOT_TOKEN={tg_token}", f"TG_GROUP_ID={tg_group}"])
    env_lines.extend(
        [
            "",
            "# Neo4j knowledge graph (always-on)",
            "NEO4J_URI=bolt://localhost:7687",
            "NEO4J_USER=neo4j",
            f"NEO4J_PASSWORD={neo4j_pw}",
        ]
    )
    env_lines.append("")
    ENV_FILE.write_text("\n".join(env_lines))
    ok(".env.nucleus")

    # Emit wizard completion analytics
    _wizard_completed = True
    _emit_wizard_analytics(instance_id, completed=True)
    ok("wizard analytics recorded")

    ok("Neo4j knowledge graph will be provisioned inside k3s by the bootstrap")

    # ------------------------------------------------------------------
    # Summary
    # ------------------------------------------------------------------
    print()
    print(f"  {CYAN}+{'=' * 42}+{RESET}")
    print(f"  {CYAN}|  {BOLD}{company[:38]:<38s}{RESET}{CYAN}  |{RESET}")
    print(f"  {CYAN}|  {instance_id[:38]:<38s}  |{RESET}")
    print(f"  {CYAN}|  {DIM}Pillars: {', '.join(enabled_pillars)[:29]:<29s}{RESET}{CYAN}  |{RESET}")
    print(f"  {CYAN}|  {DIM}Plan: {plan:<33s}{RESET}{CYAN}  |{RESET}")
    print(f"  {CYAN}|  {DIM}Port: {port:<33}{RESET}{CYAN}  |{RESET}")
    print(f"  {CYAN}+{'=' * 42}+{RESET}")
    print()

    # ------------------------------------------------------------------
    # Launch
    # ------------------------------------------------------------------
    if not docker_ok:
        dim("Start Docker, then run:")
        dim("docker compose --env-file .env.nucleus up -d")
        print()
        return

    launch = ask(questionary.confirm, message="Start Nucleus now?", default=True)
    if not launch:
        dim("Start later: docker compose --env-file .env.nucleus up -d")
        print()
        return

    compose_cmd = ["docker", "compose", "-f", str(COMPOSE_FILE), "--env-file", str(ENV_FILE)]

    dim("Starting containers...")
    result = subprocess.run(compose_cmd + ["up", "-d"], cwd=str(REPO_ROOT))

    if result.returncode != 0:
        err("Failed to start -- check docker logs")
        print()
        return

    ok("Containers started")

    # Wait for bootstrap to finish
    dim("Waiting for bootstrap to configure k3s...")
    import urllib.error
    import urllib.request

    for i in range(90):
        check = subprocess.run(
            compose_cmd + ["ps", "bootstrap", "--format", "json"],
            capture_output=True,
            text=True,
            cwd=str(REPO_ROOT),
        )
        if check.returncode == 0 and check.stdout.strip():
            try:
                info = json.loads(check.stdout.strip().splitlines()[-1])
                state = info.get("State", "")
                if state == "exited":
                    exit_code = info.get("ExitCode", 1)
                    if exit_code == 0:
                        ok("Bootstrap complete")
                    else:
                        err(f"Bootstrap failed (exit {exit_code})")
                        dim("Check logs: docker compose --env-file .env.nucleus logs bootstrap")
                    break
            except (json.JSONDecodeError, KeyError):
                pass

        time.sleep(2)
        if i % 5 == 4:
            print(f"  {DIM}  ...waiting ({i + 1}s){RESET}")
    else:
        warn("Bootstrap still running after 180s -- check logs")

    # Health check
    dim("Checking health...")
    health_ok = False
    for i in range(15):
        try:
            resp = urllib.request.urlopen(f"http://localhost:{port}/health", timeout=3)
            if resp.status == 200:
                ok(f"Health check passed (http://localhost:{port}/health)")
                health_ok = True
                break
        except (urllib.error.URLError, OSError):
            pass
        time.sleep(2)

    if not health_ok:
        warn("Health endpoint not reachable yet -- orchestrator may still be starting")
        dim(f"Try: curl http://localhost:{port}/health")

    # Telegram test
    if tg_token and tg_group:
        dim("Sending test message to Telegram...")
        try:
            tg_body = json.dumps(
                {
                    "chat_id": tg_group,
                    "text": (
                        f"Nucleus instance '{instance_id}' is online.\n\n"
                        f"Pillars: {', '.join(enabled_pillars)}\nPlan: {plan}"
                    ),
                }
            ).encode()
            req = urllib.request.Request(
                f"https://api.telegram.org/bot{tg_token}/sendMessage",
                data=tg_body,
                headers={"Content-Type": "application/json"},
            )
            resp = urllib.request.urlopen(req, timeout=10)
            if resp.status == 200:
                ok("Telegram test message sent!")
            else:
                warn("Telegram responded but with unexpected status")
        except Exception as e:
            warn(f"Telegram test failed: {e}")
            dim("Check your bot token and group ID")

    # Final summary
    print()
    if health_ok:
        ok("Nucleus is running!")
    else:
        ok("Nucleus is starting up")
    print()
    print(f"  {BOLD}Quick links:{RESET}")
    print(f"  Dashboard:  http://localhost:{port}/admin")
    print(f"  Health:     http://localhost:{port}/health")
    print(f"  API docs:   http://localhost:{port}/docs")
    print()
    print(f"  {BOLD}Next steps:{RESET}")
    print("  1. Open the dashboard to see your pillars")
    print("  2. Wire your project repo:")
    print(f"     cd ~/Code/my-project && {REPO_ROOT}/nucleus-init.sh --api http://localhost:{port}")
    if tg_token and tg_group:
        print("  3. Send /help to your bot in the Telegram group")
    print()
    dim(f"Logs: docker compose --env-file .env.nucleus logs -f")
    dim(f"Stop: docker compose --env-file .env.nucleus down")
    print()


if __name__ == "__main__":
    run()
