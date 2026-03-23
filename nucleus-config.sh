#!/usr/bin/env bash
# nucleus-config.sh — Manage .nucleus/config.json fields
#
# Usage:
#   scripts/nucleus-config.sh add-forbidden <url>
#   scripts/nucleus-config.sh list-forbidden
#   scripts/nucleus-config.sh remove-forbidden <url>
#
# URLs can be exact (https://prod.example.com) or wildcard patterns
# (*.production.example.com). Adding the same URL twice is a no-op.
#
# Requires: python3 (always available) or jq (preferred if present).

set -euo pipefail

# ── Locate config ─────────────────────────────────────────────────────────────

CONFIG_FILE="${NUCLEUS_CONFIG:-.nucleus/config.json}"

die() { echo "ERROR: $*" >&2; exit 1; }

ensure_config() {
    [ -f "$CONFIG_FILE" ] || die "Config not found at ${CONFIG_FILE}. Run nucleus-init.sh first."
}

# ── URL validation ────────────────────────────────────────────────────────────

validate_url() {
    local url="$1"
    # Allow wildcard patterns like *.example.com
    # Allow full URLs like https://prod.example.com or http://...
    # Allow bare hostnames like prod.example.com
    if [[ -z "$url" ]]; then
        die "URL must not be empty"
    fi
    # Must look like a URL or a hostname/wildcard pattern
    if [[ "$url" =~ ^https?:// ]] || [[ "$url" =~ ^(\*\.)?[a-zA-Z0-9]([a-zA-Z0-9._-]*[a-zA-Z0-9])?(\.[a-zA-Z]{2,})+$ ]]; then
        return 0
    fi
    die "Invalid URL or pattern: ${url}
  Expected: https://example.com, http://example.com, example.com, or *.example.com"
}

# ── JSON helpers (python3 fallback, jq preferred) ────────────────────────────

has_jq() { command -v jq &>/dev/null; }

# Read forbidden_urls array from config
read_forbidden() {
    ensure_config
    if has_jq; then
        jq -r '.forbidden_urls // [] | .[]' "$CONFIG_FILE"
    else
        python3 -c "
import json, sys
with open('$CONFIG_FILE') as f:
    cfg = json.load(f)
for u in cfg.get('forbidden_urls', []):
    print(u)
"
    fi
}

# Add a URL to forbidden_urls (idempotent)
_add_forbidden() {
    local url="$1"
    ensure_config
    if has_jq; then
        # Check if already present
        if jq -e --arg url "$url" '.forbidden_urls // [] | index($url)' "$CONFIG_FILE" >/dev/null 2>&1; then
            echo "Already present: ${url}"
            return 0
        fi
        local tmp
        tmp=$(mktemp)
        jq --arg url "$url" '
            .forbidden_urls //= [] |
            .forbidden_urls += [$url]
        ' "$CONFIG_FILE" > "$tmp" && mv "$tmp" "$CONFIG_FILE"
        echo "Added: ${url}"
    else
        python3 -c "
import json, sys
with open('$CONFIG_FILE') as f:
    cfg = json.load(f)
urls = cfg.setdefault('forbidden_urls', [])
url = '$url'
if url not in urls:
    urls.append(url)
    with open('$CONFIG_FILE', 'w') as f:
        json.dump(cfg, f, indent=2)
        f.write('\n')
    print('Added: ' + url)
else:
    print('Already present: ' + url)
"
    fi
}

# Remove a URL from forbidden_urls
_remove_forbidden() {
    local url="$1"
    ensure_config
    if has_jq; then
        # Check if present before removing
        if ! jq -e --arg url "$url" '.forbidden_urls // [] | index($url)' "$CONFIG_FILE" >/dev/null 2>&1; then
            echo "Not found: ${url}"
            return 1
        fi
        local tmp
        tmp=$(mktemp)
        jq --arg url "$url" '
            .forbidden_urls //= [] |
            .forbidden_urls -= [$url]
        ' "$CONFIG_FILE" > "$tmp" && mv "$tmp" "$CONFIG_FILE"
        echo "Removed: ${url}"
    else
        python3 -c "
import json, sys
with open('$CONFIG_FILE') as f:
    cfg = json.load(f)
urls = cfg.get('forbidden_urls', [])
url = '$url'
if url in urls:
    urls.remove(url)
    with open('$CONFIG_FILE', 'w') as f:
        json.dump(cfg, f, indent=2)
        f.write('\n')
    print('Removed: ' + url)
else:
    print('Not found: ' + url)
    sys.exit(1)
"
    fi
}

# ── Commands ──────────────────────────────────────────────────────────────────

cmd_add_forbidden() {
    [ $# -ge 1 ] || die "Usage: $0 add-forbidden <url>"
    local url="$1"
    validate_url "$url"
    _add_forbidden "$url"
}

cmd_list_forbidden() {
    local urls
    urls=$(read_forbidden)
    if [ -z "$urls" ]; then
        echo "No forbidden URLs configured."
        echo "Add one with: $0 add-forbidden <url>"
    else
        echo "Forbidden URLs:"
        echo "$urls" | while IFS= read -r u; do
            echo "  - ${u}"
        done
    fi
}

cmd_remove_forbidden() {
    [ $# -ge 1 ] || die "Usage: $0 remove-forbidden <url>"
    local url="$1"
    _remove_forbidden "$url"
}

cmd_help() {
    cat <<HELP
nucleus-config.sh — Manage .nucleus/config.json

Commands:
  add-forbidden <url>       Add a URL to forbidden_urls (idempotent)
  list-forbidden            List all forbidden URLs
  remove-forbidden <url>    Remove a URL from forbidden_urls
  help                      Show this help

Examples:
  $0 add-forbidden "https://prod.example.com"
  $0 add-forbidden "*.production.example.com"
  $0 list-forbidden
  $0 remove-forbidden "https://prod.example.com"

Environment:
  NUCLEUS_CONFIG    Override config path (default: .nucleus/config.json)
HELP
}

# ── Dispatch ──────────────────────────────────────────────────────────────────

case "${1:-help}" in
    add-forbidden)      shift; cmd_add_forbidden "$@" ;;
    list-forbidden)     cmd_list_forbidden ;;
    remove-forbidden)   shift; cmd_remove_forbidden "$@" ;;
    help|--help|-h)     cmd_help ;;
    *)                  die "Unknown command: $1. Run '$0 help' for usage." ;;
esac
