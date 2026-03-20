#!/usr/bin/env python3
"""Nucleus Setup — Minimal installer.

Usage:
    curl -sSL https://nucleusbrain.com/setup.sh | bash

Collects only what's needed to start:
  - Instance name
  - Anthropic API key
  - Optional integrations (Telegram, GitHub, database)

Everything else (mission, values, priorities, operating style, pillars)
is handled by the Nucleus agent in conversation after startup.
"""

from __future__ import annotations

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
# Paths
# ---------------------------------------------------------------------------

REPO_ROOT = Path(__file__).resolve().parent
ENV_FILE = REPO_ROOT / ".env.nucleus"
COMPOSE_FILE = REPO_ROOT / "docker-compose.yml"
MISSION_FILE = REPO_ROOT / "data" / "mission.json"
VERSIONS_FILE = REPO_ROOT / "versions.json"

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


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------


def slugify(text: str) -> str:
    text = text.lower().strip()
    text = re.sub(r"[^\w\s-]", "", text)
    text = re.sub(r"[\s_]+", "-", text)
    return re.sub(r"-+", "-", text).strip("-")[:40]


def find_free_port() -> int:
    for port in range(8100, 8900, 100):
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


def get_toolkit_version() -> str:
    """Read toolkit version from versions.json."""
    try:
        v = json.loads(VERSIONS_FILE.read_text())
        return v.get("toolkit", "1.0.0")
    except Exception:
        return "1.0.0"


def get_platform_version() -> str:
    """Read recommended platform version from VERSION file."""
    try:
        return (REPO_ROOT / "VERSION").read_text().strip()
    except Exception:
        return "latest"


# ---------------------------------------------------------------------------
# The setup
# ---------------------------------------------------------------------------


def run():
    os.system("clear" if os.name != "nt" else "cls")
    print(BANNER)

    toolkit_ver = get_toolkit_version()
    platform_ver = get_platform_version()
    dim(f"Toolkit v{toolkit_ver} | Platform v{platform_ver}")
    print()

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
        warn("Docker not running -- configure now, launch later")

    # ------------------------------------------------------------------
    # Step 1: Name your instance
    # ------------------------------------------------------------------
    heading("Step 1 of 3 -- Name")

    company = ask(
        questionary.text,
        message="Company or project name:",
        validate=lambda t: len(t.strip()) > 0 or "Required",
    )
    instance_id = slugify(company)
    ok(f"Instance ID: {instance_id}")

    # ------------------------------------------------------------------
    # Step 2: API key
    # ------------------------------------------------------------------
    heading("Step 2 of 3 -- API key")

    dim("Nucleus uses Claude as its AI backbone.")
    dim("Get your API key at: https://console.anthropic.com/settings/keys")
    print()
    api_key = ask(
        questionary.password,
        message="Anthropic API key:",
        validate=lambda t: len(t.strip()) > 0 or "Required",
    )
    ok("API key set")

    # ------------------------------------------------------------------
    # Step 3: Optional integrations
    # ------------------------------------------------------------------
    heading("Step 3 of 3 -- Integrations (all optional)")

    dim("Press Enter to skip any of these. Add them later in .env.nucleus.")
    print()

    # GitHub
    gh_token = ask(
        questionary.text,
        message="GitHub token (for PRs -- Enter to skip):",
        default="",
    ).strip()
    if gh_token:
        ok("GitHub token set")

    # Telegram
    tg_token = ask(
        questionary.text,
        message="Telegram bot token (for notifications -- Enter to skip):",
        default="",
    ).strip()
    tg_group = ""
    if tg_token:
        tg_group = ask(
            questionary.text,
            message="Telegram group ID (starts with -100, Enter to skip):",
            default="",
        ).strip()
        ok("Telegram configured")

    # Database
    database_url = ""
    dim("")
    dim("Brownfield? Connect your existing database so Nucleus can learn your domain.")
    dim("Supported: PostgreSQL, SQLite. Leave blank for greenfield.")
    print()
    raw_db = ask(
        questionary.text,
        message="Database URL (Enter to skip):",
        default="",
    ).strip()
    if raw_db:
        database_url = raw_db
        ok("Database URL set")

    # ------------------------------------------------------------------
    # Generate config
    # ------------------------------------------------------------------
    heading("Generating config...")

    port = find_free_port()
    neo4j_pw = "nucleus-kg-" + _secrets.token_hex(4)
    (REPO_ROOT / "data").mkdir(exist_ok=True)

    # Minimal mission.json -- Nucleus agent handles the real onboarding
    mission = {
        "instance_id": instance_id,
        "setup_complete": False,
        "mission": {
            "statement": "",
            "vision": "",
            "values": [],
        },
        "context": {
            "company_name": company,
            "tagline": "",
            "industry": "",
            "stage": "",
            "team_size": 1,
            "geography": "",
            "tech_stack": [],
            "project_type": "greenfield" if not database_url else "brownfield",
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
        "objectives": [],
        "operating_style": {
            "risk_tolerance": 0.5,
            "time_horizon": 0.5,
            "autonomy": 0.25,
        },
        "governance": {"initial_trust": "hitl"},
        "pillar_customizations": {
            p: {"pillar": p, "enabled": True}
            for p in [
                "engineering",
                "product",
                "data",
                "revenue",
                "customer_success",
                "operations",
                "people",
            ]
        },
    }
    MISSION_FILE.write_text(json.dumps(mission, indent=2) + "\n")
    os.chmod(MISSION_FILE, 0o644)
    ok("data/mission.json (minimal -- Nucleus will complete this)")

    # .env.nucleus
    env_lines = [
        f"# Nucleus -- {company}",
        f"# Generated {time.strftime('%Y-%m-%d %H:%M')}",
        f"# Toolkit v{toolkit_ver}",
        "",
        f"INSTANCE_ID={instance_id}",
        "PLAN=pro",
        f"ORCHESTRATOR_PORT={port}",
        f"NUCLEUS_VERSION=v{platform_ver}",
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
            "NEO4J_URI=bolt://localhost:7687",
            "NEO4J_USER=neo4j",
            f"NEO4J_PASSWORD={neo4j_pw}",
            "",
        ]
    )
    ENV_FILE.write_text("\n".join(env_lines))
    ok(".env.nucleus")

    # ------------------------------------------------------------------
    # Summary
    # ------------------------------------------------------------------
    print()
    print(f"  {CYAN}+{'=' * 42}+{RESET}")
    print(f"  {CYAN}|  {BOLD}{company[:38]:<38s}{RESET}{CYAN}  |{RESET}")
    print(f"  {CYAN}|  {DIM}{instance_id[:38]:<38s}{RESET}{CYAN}  |{RESET}")
    print(f"  {CYAN}|  {DIM}Port: {port:<33}{RESET}{CYAN}  |{RESET}")
    print(f"  {CYAN}|  {DIM}Toolkit: v{toolkit_ver:<29s}{RESET}{CYAN}  |{RESET}")
    print(f"  {CYAN}|  {DIM}Platform: v{platform_ver:<28s}{RESET}{CYAN}  |{RESET}")
    print(f"  {CYAN}+{'=' * 42}+{RESET}")
    print()

    # ------------------------------------------------------------------
    # Launch
    # ------------------------------------------------------------------
    if not docker_ok:
        dim("Start Docker, then run:")
        dim(f"  cd {REPO_ROOT}")
        dim("  docker compose --env-file .env.nucleus up -d")
        print()
        _print_next_steps(port, tg_token, tg_group)
        return

    launch = ask(questionary.confirm, message="Start Nucleus now?", default=True)
    if not launch:
        dim("Start later: nucleus start")
        print()
        _print_next_steps(port, tg_token, tg_group)
        return

    compose_cmd = ["docker", "compose", "-f", str(COMPOSE_FILE), "--env-file", str(ENV_FILE)]

    dim("Starting containers...")
    result = subprocess.run(compose_cmd + ["up", "-d"], cwd=str(REPO_ROOT))

    if result.returncode != 0:
        err("Failed to start -- check docker logs")
        print()
        return

    ok("Containers started")

    # Wait for bootstrap
    dim("Waiting for k3s bootstrap (~90 seconds)...")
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
                        dim("Check logs: nucleus logs bootstrap")
                    break
            except (json.JSONDecodeError, KeyError):
                pass

        time.sleep(2)
        if i % 5 == 4:
            print(f"  {DIM}  ...waiting ({i + 1}s){RESET}")
    else:
        warn("Bootstrap still running after 180s -- check: nucleus logs")

    # Health check
    dim("Checking health...")
    health_ok = False
    for i in range(15):
        try:
            resp = urllib.request.urlopen(f"http://localhost:{port}/health", timeout=3)
            if resp.status == 200:
                ok(f"Healthy (http://localhost:{port}/health)")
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
        dim("Testing Telegram...")
        try:
            tg_body = json.dumps(
                {
                    "chat_id": tg_group,
                    "text": f"Nucleus instance '{instance_id}' is online.",
                }
            ).encode()
            req = urllib.request.Request(
                f"https://api.telegram.org/bot{tg_token}/sendMessage",
                data=tg_body,
                headers={"Content-Type": "application/json"},
            )
            resp = urllib.request.urlopen(req, timeout=10)
            if resp.status == 200:
                ok("Telegram connected")
        except Exception as e:
            warn(f"Telegram test failed: {e}")

    print()
    _print_next_steps(port, tg_token, tg_group)


def _print_next_steps(port: int, tg_token: str = "", tg_group: str = ""):
    """Print post-setup instructions."""
    print(f"  {BOLD}Nucleus is ready.{RESET}")
    print()
    print(f"  Dashboard:  {CYAN}http://localhost:{port}/admin{RESET}")
    print(f"  API docs:   {CYAN}http://localhost:{port}/docs{RESET}")
    print()
    print(f"  {BOLD}Next: wire your project and start the AI CEO{RESET}")
    print()
    print(f"    cd ~/Code/my-project")
    print(f"    nucleus init --api http://localhost:{port}")
    print(f"    claude --agent nucleus")
    print()
    dim("Nucleus will ask about your mission, priorities, and goals")
    dim("in conversation -- no forms needed.")
    print()
    dim(f"Manage: nucleus start | stop | status | logs")
    print()


if __name__ == "__main__":
    run()
