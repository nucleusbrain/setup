#!/usr/bin/env bash
# brain.sh — CLI for querying the Nucleus Brain via API
#
# This is the instance-portable version. It reads the API URL from
# .nucleus/config.json and uses curl to talk to the Nucleus API.
# No enterprise_ai Python package required — only bash, curl, python3 stdlib.
#
# Usage:
#   brain.sh context           # Current state and priorities
#   brain.sh gaps              # Topic coverage / brain score
#   brain.sh search QUERY      # Search the knowledge store
#   brain.sh stats             # Brain statistics
#   brain.sh query "question"  # Natural language brain query
#   brain.sh health            # API health check
#   brain.sh --help            # Show this help

set -euo pipefail

# ── Colors ────────────────────────────────────────────────────────────────────
CYAN='\033[36m'
GREEN='\033[32m'
YELLOW='\033[33m'
RED='\033[31m'
DIM='\033[90m'
BOLD='\033[1m'
RESET='\033[0m'

# ── Resolve API URL ──────────────────────────────────────────────────────────

resolve_api_url() {
    # 1. Environment variable
    if [ -n "${NUCLEUS_API:-}" ]; then
        echo "$NUCLEUS_API"
        return
    fi

    # 2. .nucleus/config.json in current directory or parents
    local dir="$PWD"
    while [ "$dir" != "/" ]; do
        if [ -f "$dir/.nucleus/config.json" ]; then
            local url
            url=$(python3 -c "
import json
with open('$dir/.nucleus/config.json') as f:
    cfg = json.load(f)
url = cfg.get('api_url') or cfg.get('nucleus_api') or ''
print(url)
" 2>/dev/null)
            if [ -n "$url" ]; then
                echo "$url"
                return
            fi
        fi
        dir="$(dirname "$dir")"
    done

    # 3. Default fallback
    echo "http://localhost:8100"
}

API_URL="$(resolve_api_url)"

# ── Helpers ───────────────────────────────────────────────────────────────────

api_get() {
    local path="$1"
    curl -sf --connect-timeout 5 --max-time 15 "${API_URL}${path}" 2>/dev/null
}

api_post() {
    local path="$1"
    local data="$2"
    curl -sf --connect-timeout 5 --max-time 30 \
        -X POST "${API_URL}${path}" \
        -H "Content-Type: application/json" \
        -d "$data" 2>/dev/null
}

check_api() {
    if ! curl -sf --connect-timeout 3 --max-time 5 "${API_URL}/health" >/dev/null 2>&1; then
        echo -e "${RED}${BOLD}Error: Nucleus API unreachable at ${API_URL}${RESET}" >&2
        echo -e "${DIM}  Set NUCLEUS_API env var or check .nucleus/config.json${RESET}" >&2
        echo -e "${DIM}  Make sure the Nucleus instance is running${RESET}" >&2
        exit 1
    fi
}

# ── Commands ──────────────────────────────────────────────────────────────────

cmd_context() {
    check_api
    echo -e "${CYAN}${BOLD}Brain Context${RESET}"
    echo -e "${DIM}API: ${API_URL}${RESET}"
    echo ""

    local resp
    resp=$(api_post "/api/brain/query" '{"query": "current state, priorities, and key insights"}')
    if [ -n "$resp" ]; then
        python3 -c "
import json, sys
try:
    data = json.loads(sys.argv[1])
    answer = data.get('answer') or data.get('response') or data.get('result') or json.dumps(data, indent=2)
    print(answer)
except Exception as e:
    print(sys.argv[1])
" "$resp"
    else
        echo -e "${YELLOW}No response from brain query${RESET}"
    fi
}

cmd_gaps() {
    check_api
    echo -e "${CYAN}${BOLD}Brain Score / Topic Coverage${RESET}"
    echo -e "${DIM}API: ${API_URL}${RESET}"
    echo ""

    local resp
    resp=$(api_get "/brain/brain-score")
    if [ -n "$resp" ]; then
        python3 -c "
import json, sys
try:
    data = json.loads(sys.argv[1])
    score = data.get('brain_score', data.get('score', '?'))
    print(f'  Brain Score: {score}')
    print()

    components = data.get('components', data.get('details', {}))
    if isinstance(components, dict):
        for k, v in components.items():
            if isinstance(v, (int, float)):
                bar = '#' * int(v * 20) if v <= 1 else '#' * min(int(v), 20)
                print(f'  {k:25s} {v:6.3f}  {bar}')
            else:
                print(f'  {k:25s} {v}')

    gaps = data.get('gaps', data.get('topic_gaps', []))
    if gaps:
        print()
        print('  Topic Gaps:')
        for g in gaps[:10]:
            if isinstance(g, dict):
                topic = g.get('topic', g.get('name', '?'))
                gap = g.get('gap_score', g.get('gap', '?'))
                print(f'    {topic:30s} gap={gap}')
            else:
                print(f'    {g}')
except Exception as e:
    print(sys.argv[1])
" "$resp"
    else
        echo -e "${YELLOW}No response from brain-score endpoint${RESET}"
    fi
}

cmd_search() {
    local query="${1:?Usage: brain.sh search QUERY}"
    check_api

    echo -e "${CYAN}${BOLD}Search: ${query}${RESET}"
    echo ""

    local resp
    # Try the search endpoint
    resp=$(api_get "/brain/search?q=$(python3 -c "import urllib.parse; print(urllib.parse.quote('$query'))")")
    if [ -n "$resp" ]; then
        python3 -c "
import json, sys
try:
    data = json.loads(sys.argv[1])
    results = data if isinstance(data, list) else data.get('results', data.get('items', [data]))
    if not results:
        print('  No results found.')
        sys.exit(0)
    for i, r in enumerate(results[:15]):
        if isinstance(r, dict):
            title = r.get('title', r.get('name', r.get('source_url', '?')))
            score = r.get('relevance', r.get('score', ''))
            snippet = r.get('snippet', r.get('summary', r.get('content', '')))[:120]
            score_str = f' ({score:.2f})' if isinstance(score, (int, float)) else ''
            print(f'  {i+1:2d}. {title}{score_str}')
            if snippet:
                print(f'      {snippet}')
            print()
        else:
            print(f'  {i+1:2d}. {r}')
except Exception as e:
    print(sys.argv[1])
" "$resp"
    else
        echo -e "${YELLOW}No results from search endpoint${RESET}"
    fi
}

cmd_stats() {
    check_api
    echo -e "${CYAN}${BOLD}Brain Statistics${RESET}"
    echo -e "${DIM}API: ${API_URL}${RESET}"
    echo ""

    local resp
    resp=$(api_get "/brain/stats")
    if [ -n "$resp" ]; then
        python3 -c "
import json, sys
try:
    data = json.loads(sys.argv[1])
    for k, v in sorted(data.items()):
        if isinstance(v, dict):
            print(f'  {k}:')
            for k2, v2 in v.items():
                print(f'    {k2:25s} {v2}')
        elif isinstance(v, list):
            print(f'  {k}: ({len(v)} items)')
        else:
            print(f'  {k:30s} {v}')
except Exception as e:
    print(sys.argv[1])
" "$resp"
    else
        echo -e "${YELLOW}No response from stats endpoint${RESET}"
    fi
}

cmd_query() {
    local question="${1:?Usage: brain.sh query \"your question\"}"
    check_api

    echo -e "${CYAN}${BOLD}Query: ${question}${RESET}"
    echo ""

    local resp
    resp=$(api_post "/api/brain/query" "{\"query\": $(python3 -c "import json; print(json.dumps('$question'))")}")
    if [ -n "$resp" ]; then
        python3 -c "
import json, sys
try:
    data = json.loads(sys.argv[1])
    answer = data.get('answer') or data.get('response') or data.get('result') or json.dumps(data, indent=2)
    print(answer)
except Exception as e:
    print(sys.argv[1])
" "$resp"
    else
        echo -e "${YELLOW}No response from brain query${RESET}"
    fi
}

cmd_health() {
    echo -e "${CYAN}${BOLD}Nucleus Health${RESET}"
    echo -e "${DIM}API: ${API_URL}${RESET}"
    echo ""

    local resp
    resp=$(curl -sf --connect-timeout 5 --max-time 10 "${API_URL}/health" 2>/dev/null)
    if [ -n "$resp" ]; then
        python3 -c "
import json, sys
try:
    data = json.loads(sys.argv[1])
    status = data.get('status', '?')
    version = data.get('version', '?')
    color = '\033[32m' if status in ('healthy', 'ok') else '\033[33m' if status == 'degraded' else '\033[31m'
    print(f'  Status:  {color}{status}\033[0m')
    print(f'  Version: {version}')
    for k, v in data.items():
        if k not in ('status', 'version'):
            print(f'  {k:15s} {v}')
except Exception as e:
    print(sys.argv[1])
" "$resp"
    else
        echo -e "  ${RED}Status: unreachable${RESET}"
        echo -e "  ${DIM}URL: ${API_URL}${RESET}"
    fi
}

cmd_help() {
    echo -e "${CYAN}${BOLD}brain.sh${RESET} — Nucleus Brain CLI"
    echo ""
    echo "Usage: brain.sh <command> [args]"
    echo ""
    echo "Commands:"
    echo -e "  ${GREEN}context${RESET}           Current state and priorities"
    echo -e "  ${GREEN}gaps${RESET}              Topic coverage / brain score"
    echo -e "  ${GREEN}search${RESET} QUERY      Search the knowledge store"
    echo -e "  ${GREEN}stats${RESET}             Brain statistics"
    echo -e "  ${GREEN}query${RESET} \"question\"  Natural language brain query"
    echo -e "  ${GREEN}health${RESET}            API health check"
    echo ""
    echo "Configuration:"
    echo "  Reads API URL from (in order):"
    echo "    1. NUCLEUS_API environment variable"
    echo "    2. .nucleus/config.json (api_url or nucleus_api field)"
    echo "    3. Default: http://localhost:8100"
    echo ""
    echo "Requirements: bash, curl, python3 (stdlib only)"
}

# ── Main dispatch ─────────────────────────────────────────────────────────────

CMD="${1:-}"
shift 2>/dev/null || true

case "$CMD" in
    context)    cmd_context "$@" ;;
    gaps)       cmd_gaps "$@" ;;
    search)     cmd_search "$@" ;;
    stats)      cmd_stats "$@" ;;
    query)      cmd_query "$@" ;;
    health)     cmd_health "$@" ;;
    -h|--help)  cmd_help ;;
    "")         cmd_help ;;
    *)
        echo -e "${RED}Unknown command: ${CMD}${RESET}" >&2
        echo "" >&2
        cmd_help >&2
        exit 1
        ;;
esac
