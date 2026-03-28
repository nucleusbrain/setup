#!/usr/bin/env bash
# onboard.sh — Self-service user provisioning for Enterprise AI.
#
# Usage:
#   ./scripts/onboard.sh                          # interactive
#   ./scripts/onboard.sh --name anthony --role admin
#   ./scripts/onboard.sh --name bot --role pillar_agent --pillars engineering,data
#
# Creates a user in data/users.json with a generated API key.
# Prints a connection card with everything the new user needs.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PYTHON="${REPO_ROOT}/venv/bin/python3"

# Fallback to system python if venv doesn't exist
if [ ! -f "$PYTHON" ]; then
    PYTHON="python3"
fi

exec "$PYTHON" "${REPO_ROOT}/scripts/_onboard.py" "$@"
