#!/usr/bin/env bash
# bd-guard.sh — enforcement wrapper for bd create, bd close, bd update
#
# Enforcements:
#   bd create: requires --parent (auto-infers if missing)
#   bd close:  requires prior in_progress status change (refuses otherwise)
#   bd update --status=in_progress: calls claim API (POST /api/beads/claim)
#   bd close:  calls release API (POST /api/beads/release)
#
# Claim integration controlled by BEAD_CLAIM_MODE env var:
#   warn   — (default) attempt API, warn on failure
#   strict — fail if API unreachable (for K8s agents)
#   off    — skip all claim API calls (testing only)
#
# Install as alias:
#   alias bd='source /path/to/scripts/bd-guard.sh &&'
#
# Or source in .bashrc and use bd_create / bd_close directly.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"

# ---------------------------------------------------------------------------
# bd_close — enforce in_progress before close
# ---------------------------------------------------------------------------

bd_close() {
    local ids=()
    local pass_through_args=()
    local force=false

    # Parse args: collect issue IDs and flags
    for arg in "$@"; do
        case "$arg" in
            --force-close) force=true ;;
            --reason=*|--*) pass_through_args+=("$arg") ;;
            eai-*) ids+=("$arg") ;;
            *) pass_through_args+=("$arg") ;;
        esac
    done

    if [ ${#ids[@]} -eq 0 ]; then
        # No explicit IDs — let bd handle (it uses last-touched)
        bd close "$@"
        return $?
    fi

    local failed=false
    for id in "${ids[@]}"; do
        if ! $force; then
            # Check events backup for in_progress status change
            local events_file="$REPO_DIR/.beads/backup/events.jsonl"
            local went_wip=false

            if [ -f "$events_file" ]; then
                if grep -q "\"issue_id\":\"$id\"" "$events_file" 2>/dev/null; then
                    if grep "\"issue_id\":\"$id\"" "$events_file" | grep -q '"in_progress"' 2>/dev/null; then
                        went_wip=true
                    fi
                fi
            fi

            # Also check dolt events table directly (find beads db)
            if ! $went_wip; then
                local beads_db
                beads_db=$(find "$REPO_DIR/.beads" -name "enterprise_ai" -type d 2>/dev/null | head -1)
                if [ -n "$beads_db" ] && [ -d "$beads_db" ]; then
                    local dolt_check
                    dolt_check=$(cd "$beads_db" && \
                        dolt sql -q "SELECT COUNT(*) as c FROM events WHERE issue_id='$id' AND event_type='status_changed' AND new_value LIKE '%in_progress%'" -r csv 2>/dev/null | tail -1) || true
                    if [ "$dolt_check" != "0" ] && [ -n "$dolt_check" ]; then
                        went_wip=true
                    fi
                fi
            fi

            # Also check current status — if it's already in_progress, that counts
            local current_status
            current_status=$(bd show "$id" --json 2>/dev/null | python3 -c "import json,sys; print(json.load(sys.stdin)[0].get('status',''))" 2>/dev/null) || true
            if [ "$current_status" = "in_progress" ]; then
                went_wip=true
            fi

            if ! $went_wip; then
                echo "BLOCKED: $id was never marked in_progress." >&2
                echo "  Run: bd update $id --status=in_progress" >&2
                echo "  Then: bd close $id" >&2
                echo "  (or use --force-close to bypass)" >&2
                failed=true
                continue
            fi
        fi
    done

    if $failed; then
        return 1
    fi

    # All checks passed — close via bd, then release claim
    bd close "${ids[@]}" "${pass_through_args[@]}"
    local close_rc=$?

    # Release claims for successfully closed beads
    if [ $close_rc -eq 0 ]; then
        for id in "${ids[@]}"; do
            _claim_api_release "$id" "closed"
        done
    fi
    return $close_rc
}


# ---------------------------------------------------------------------------
# bd_update — intercept --status=in_progress to register claim
# ---------------------------------------------------------------------------

bd_update() {
    local issue_id=""
    local has_in_progress=false

    # Scan args for issue_id and --status=in_progress
    for arg in "$@"; do
        case "$arg" in
            eai-*) issue_id="$arg" ;;
            --status=in_progress) has_in_progress=true ;;
        esac
    done

    # Run the actual bd update first
    bd update "$@"
    local rc=$?

    # If transitioning to in_progress, register claim
    if [ $rc -eq 0 ] && $has_in_progress && [ -n "$issue_id" ]; then
        _claim_api_claim "$issue_id"
    fi

    return $rc
}


# ---------------------------------------------------------------------------
# Claim API helpers
# ---------------------------------------------------------------------------

_claim_api_claim() {
    local issue_id="$1"
    local mode="${BEAD_CLAIM_MODE:-warn}"

    [ "$mode" = "off" ] && return 0

    local api_url="${BEAD_API_URL:-http://127.0.0.1:8100}"
    local agent_id
    agent_id="${BEAD_AGENT_ID:-claude-$(hostname -s)-$$}"

    local session_host
    session_host="$(hostname -s 2>/dev/null || echo 'unknown')"

    local resp
    resp=$(curl -s -w '\n%{http_code}' -X POST "${api_url}/api/beads/claim" \
        -H "Content-Type: application/json" \
        -d "{\"issue_id\": \"${issue_id}\", \"agent_id\": \"${agent_id}\", \"agent_type\": \"claude_code\", \"session_host\": \"${session_host}\"}" \
        --connect-timeout 3 --max-time 5 2>/dev/null) || {
        if [ "$mode" = "strict" ]; then
            echo "FATAL: Claim API unreachable for $issue_id (BEAD_CLAIM_MODE=strict)" >&2
            return 1
        else
            echo "WARNING: Claim API unreachable for $issue_id (continuing)" >&2
            return 0
        fi
    }

    local http_code
    http_code=$(echo "$resp" | tail -1)
    local body
    body=$(echo "$resp" | sed '$d')

    if [ "$http_code" = "409" ]; then
        echo "CONFLICT: $issue_id already claimed by another agent" >&2
        echo "$body" >&2
        [ "$mode" = "strict" ] && return 1
    fi

    return 0
}

_claim_api_release() {
    local issue_id="$1"
    local final_status="${2:-}"
    local mode="${BEAD_CLAIM_MODE:-warn}"

    [ "$mode" = "off" ] && return 0

    local api_url="${BEAD_API_URL:-http://127.0.0.1:8100}"
    local agent_id
    agent_id="${BEAD_AGENT_ID:-claude-$(hostname -s)-$$}"

    curl -s -X POST "${api_url}/api/beads/release" \
        -H "Content-Type: application/json" \
        -d "{\"issue_id\": \"${issue_id}\", \"agent_id\": \"${agent_id}\", \"final_status\": \"${final_status}\"}" \
        --connect-timeout 3 --max-time 5 \
        > /dev/null 2>&1 || {
        if [ "$mode" = "strict" ]; then
            echo "WARNING: Release API unreachable for $issue_id" >&2
        fi
    }

    return 0
}

# ---------------------------------------------------------------------------
# Background heartbeat daemon — keeps leases alive for long-running sessions
# ---------------------------------------------------------------------------

HEARTBEAT_PID_FILE="/tmp/bead-heartbeat-$$.pid"

_heartbeat_daemon_start() {
    local interval="${BEAD_HEARTBEAT_INTERVAL_S:-900}"  # 15 minutes default
    local mode="${BEAD_CLAIM_MODE:-warn}"
    local api_url="${BEAD_API_URL:-http://127.0.0.1:8100}"
    local agent_id="${BEAD_AGENT_ID:-claude-$(hostname -s)-$$}"

    [ "$mode" = "off" ] && { echo "BEAD_CLAIM_MODE=off — heartbeat daemon disabled"; return 0; }

    # Check if already running
    if [ -f "$HEARTBEAT_PID_FILE" ]; then
        local old_pid
        old_pid=$(cat "$HEARTBEAT_PID_FILE" 2>/dev/null)
        if kill -0 "$old_pid" 2>/dev/null; then
            echo "Heartbeat daemon already running (PID $old_pid)"
            return 0
        fi
        rm -f "$HEARTBEAT_PID_FILE"
    fi

    # Spawn background loop
    (
        trap 'rm -f "$HEARTBEAT_PID_FILE"; exit 0' TERM INT
        echo $$ > "$HEARTBEAT_PID_FILE"
        while true; do
            sleep "$interval"
            local resp
            resp=$(curl -s -w '\n%{http_code}' -X POST "${api_url}/api/beads/heartbeat" \
                -H "Content-Type: application/json" \
                -d "{\"agent_id\": \"${agent_id}\"}" \
                --connect-timeout 3 --max-time 5 2>/dev/null) || true
            local http_code
            http_code=$(echo "$resp" | tail -1)
            if [ "$http_code" = "200" ]; then
                local renewed
                renewed=$(echo "$resp" | sed '$d' | python3 -c "import json,sys; print(json.load(sys.stdin).get('renewed',0))" 2>/dev/null) || true
                [ -n "$renewed" ] && [ "$renewed" != "0" ] && \
                    echo "[heartbeat] Renewed $renewed claim(s) for $agent_id" >&2
            fi
        done
    ) &
    disown

    echo "Heartbeat daemon started (PID $(cat "$HEARTBEAT_PID_FILE" 2>/dev/null), interval=${interval}s)"
}

_heartbeat_daemon_stop() {
    if [ -f "$HEARTBEAT_PID_FILE" ]; then
        local pid
        pid=$(cat "$HEARTBEAT_PID_FILE" 2>/dev/null)
        if kill -0 "$pid" 2>/dev/null; then
            kill "$pid" 2>/dev/null
            rm -f "$HEARTBEAT_PID_FILE"
            echo "Heartbeat daemon stopped (PID $pid)"
        else
            rm -f "$HEARTBEAT_PID_FILE"
            echo "Heartbeat daemon was not running (stale PID file removed)"
        fi
    else
        echo "No heartbeat daemon running"
    fi
}

# ---------------------------------------------------------------------------
# bd_create — enforce --parent (delegates to bd-create-guard.sh)
# ---------------------------------------------------------------------------

bd_create() {
    source "$SCRIPT_DIR/bd-create-guard.sh"
    bd_create "$@"
}

# ---------------------------------------------------------------------------
# Main: route subcommand
# ---------------------------------------------------------------------------

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    subcmd="${1:-}"
    shift || true

    case "$subcmd" in
        create)
            bd_create "$@"
            ;;
        close)
            bd_close "$@"
            ;;
        update)
            bd_update "$@"
            ;;
        claim)
            # Explicit shorthand: bd claim <issue_id>
            _claim_api_claim "${1:?Usage: bd claim <issue_id>}"
            ;;
        heartbeat)
            # Manual heartbeat (single shot)
            api_url="${BEAD_API_URL:-http://127.0.0.1:8100}"
            agent_id="${BEAD_AGENT_ID:-claude-$(hostname -s)-$$}"
            curl -s -X POST "${api_url}/api/beads/heartbeat" \
                -H "Content-Type: application/json" \
                -d "{\"agent_id\": \"${agent_id}\"}" \
                --connect-timeout 3 --max-time 5 2>/dev/null || echo "Heartbeat failed" >&2
            ;;
        heartbeat-daemon)
            # Background heartbeat — renews leases every BEAD_HEARTBEAT_INTERVAL_S
            _heartbeat_daemon_start
            ;;
        heartbeat-stop)
            # Stop the background heartbeat daemon
            _heartbeat_daemon_stop
            ;;
        *)
            # Pass through to bd for all other commands
            bd "$subcmd" "$@"
            ;;
    esac
fi
