#!/usr/bin/env bash
# Nucleus Brain — One-line installer
#
# Usage:
#   curl -sSL https://nucleusbrain.com/setup.sh | bash
#
# Options:
#   NUCLEUS_DIR=~/myapp curl ... | bash   # Custom install directory
#
# What this does:
#   1. Checks prerequisites (Docker, Python 3.10+, git)
#   2. Clones the setup repo into ~/nucleus (or $NUCLEUS_DIR)
#   3. Creates a venv, installs the setup wizard
#   4. Runs the interactive wizard (8 questions, arrow-key menus)
#   5. Generates your config and starts the instance

set -euo pipefail

CYAN='\033[36m'
GREEN='\033[32m'
YELLOW='\033[33m'
RED='\033[31m'
DIM='\033[90m'
BOLD='\033[1m'
RESET='\033[0m'

ok()   { echo -e "${GREEN}  + $*${RESET}"; }
warn() { echo -e "${YELLOW}  ! $*${RESET}"; }
err()  { echo -e "${RED}  x $*${RESET}"; }
info() { echo -e "  ${DIM}$*${RESET}"; }

echo -e "${CYAN}"
cat << 'BANNER'

    +------------------------------------------+
    |                                          |
    |   NUCLEUS                                |
    |   AI Enterprise Brain                    |
    |                                          |
    |   nucleusbrain.com                       |
    +------------------------------------------+

BANNER
echo -e "${RESET}"

INSTALL_DIR="${NUCLEUS_DIR:-$HOME/nucleus}"

# --- Prerequisites ---
MISSING=0

if command -v docker &>/dev/null && docker info &>/dev/null 2>&1; then
    ok "Docker"
else
    err "Docker not running — https://docs.docker.com/get-docker/"
    MISSING=1
fi

docker compose version &>/dev/null 2>&1 && ok "Docker Compose" || { err "Docker Compose v2 required"; MISSING=1; }

PYTHON_CMD=""
for cmd in python3 python; do
    if command -v "$cmd" &>/dev/null; then
        PY_VER=$("$cmd" -c "import sys; v=sys.version_info; print(f'{v.major}.{v.minor}')" 2>/dev/null || echo "0.0")
        PY_MAJ=${PY_VER%%.*}; PY_MIN=${PY_VER##*.}
        if [ "$PY_MAJ" -ge 3 ] && [ "$PY_MIN" -ge 10 ]; then
            PYTHON_CMD="$cmd"; ok "Python $PY_VER"; break
        fi
    fi
done
[ -z "$PYTHON_CMD" ] && { err "Python 3.10+ required — https://python.org"; MISSING=1; }

command -v git &>/dev/null && ok "Git" || { err "Git required"; MISSING=1; }

echo ""
[ "$MISSING" -ne 0 ] && { err "Install missing prerequisites and try again"; exit 1; }

# --- Install ---
if [ -d "${INSTALL_DIR}/.git" ]; then
    info "Updating ${INSTALL_DIR}..."
    git -C "${INSTALL_DIR}" pull --ff-only -q 2>&1
    ok "Updated"
else
    if [ -d "${INSTALL_DIR}" ] && [ "$(ls -A "${INSTALL_DIR}" 2>/dev/null)" ]; then
        err "${INSTALL_DIR} exists and is not empty."
        err "Remove it or set a different path: NUCLEUS_DIR=~/other curl ... | bash"
        exit 1
    fi
    info "Installing to ${INSTALL_DIR}..."
    git clone --depth 1 -q https://github.com/nucleusbrain/setup.git "${INSTALL_DIR}" 2>&1
    ok "Installed"
fi

# --- Dependencies ---
VENV="${INSTALL_DIR}/.venv"
[ ! -d "$VENV" ] && { info "Creating venv..."; "$PYTHON_CMD" -m venv "$VENV"; }

info "Installing packages..."
"${VENV}/bin/pip" install --upgrade pip -q 2>/dev/null
"${VENV}/bin/pip" install questionary pyyaml httpx -q 2>/dev/null

if "${VENV}/bin/python" -c "import questionary" 2>/dev/null; then
    ok "Ready"
else
    warn "Retrying install..."
    "${VENV}/bin/pip" install questionary pyyaml httpx
    "${VENV}/bin/python" -c "import questionary" 2>/dev/null || { err "Failed to install dependencies"; exit 1; }
fi

echo ""

# --- Install nucleus command ---
NUCLEUS_SCRIPT="${INSTALL_DIR}/nucleus"
if [ -x "$NUCLEUS_SCRIPT" ]; then
    if ln -sf "$NUCLEUS_SCRIPT" /usr/local/bin/nucleus 2>/dev/null; then
        ok "nucleus command -> /usr/local/bin/nucleus"
    elif mkdir -p "$HOME/.local/bin" && cp "$NUCLEUS_SCRIPT" "$HOME/.local/bin/nucleus" && chmod +x "$HOME/.local/bin/nucleus"; then
        ok "nucleus command -> ~/.local/bin/nucleus"
        case ":$PATH:" in
            *":$HOME/.local/bin:"*) ;;
            *) warn "Add ~/.local/bin to your PATH: export PATH=\"\$HOME/.local/bin:\$PATH\"" ;;
        esac
    else
        warn "Could not install nucleus command — run manually: ${NUCLEUS_SCRIPT}"
    fi
fi

echo ""

# --- Wizard ---
cd "${INSTALL_DIR}"
"${VENV}/bin/python" setup-wizard.py </dev/tty
