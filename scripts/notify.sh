#!/usr/bin/env bash
# notify.sh — Send a message to Telegram via Bot API
# Usage: notify.sh "message text"
#        notify.sh --instance derbyfish --channel alerts "message text"
#        notify.sh --buttons '[["Approve","reject"]]' "message text"
#
# Instance-aware routing:
#   --instance NAME    Look up TG target from instance config
#   --channel PURPOSE  Channel purpose: alerts, approvals, daily_digest, brain, intake
#
# Config lookup order:
#   1. K8s ConfigMap (via mounted /etc/enterprise-ai/instances/<name>/channels.json)
#   2. Environment variable INSTANCE_<NAME>_<PURPOSE>
#   3. Instance config file ~/.enterprise-ai/instances/<name>/channels.json
#   4. Fallback to NOTIFY_TARGET
#
# Environment overrides:
#   NOTIFY_TARGET    (required — no default, skips if unset)
#   TELEGRAM_BOT_TOKEN (required)

set -euo pipefail

TARGET="${NOTIFY_TARGET:-}"

# Parse arguments
BUTTONS=""
INSTANCE=""
CHAN_PURPOSE=""
while [[ $# -gt 1 ]]; do
    case "$1" in
        --buttons) BUTTONS="$2"; shift 2 ;;
        --instance) INSTANCE="$2"; shift 2 ;;
        --channel) CHAN_PURPOSE="$2"; shift 2 ;;
        *) break ;;
    esac
done

MESSAGE="${1:?Usage: notify.sh [--instance NAME] [--channel PURPOSE] [--buttons JSON] \"message\"}"

# Instance-aware target resolution
resolve_target() {
    local instance="$1"
    local purpose="${2:-general}"
    local upper_instance upper_purpose

    upper_instance="$(echo "$instance" | tr '[:lower:]-' '[:upper:]_')"
    upper_purpose="$(echo "$purpose" | tr '[:lower:]-' '[:upper:]_')"

    # 1. K8s ConfigMap mount
    local k8s_config="/etc/enterprise-ai/instances/${instance}/channels.json"
    if [ -f "$k8s_config" ]; then
        local target
        target=$(python3 -c "
import json
d=json.load(open('$k8s_config'))
gid=d.get('group_id','')
tid=d.get('topics',{}).get('$purpose','')
if gid and tid: print(f'{gid}:{tid}')
elif gid: print(gid)
" 2>/dev/null)
        if [ -n "$target" ]; then echo "$target"; return; fi
    fi

    # 2. Environment variable: INSTANCE_DERBYFISH_ALERTS
    local env_var="INSTANCE_${upper_instance}_${upper_purpose}"
    if [ -n "${!env_var:-}" ]; then echo "${!env_var}"; return; fi

    # 3. Local config file
    local local_config="${HOME}/.enterprise-ai/instances/${instance}/channels.json"
    if [ -f "$local_config" ]; then
        local target
        target=$(python3 -c "
import json
d=json.load(open('$local_config'))
gid=d.get('group_id','')
tid=d.get('topics',{}).get('$purpose','')
if gid and tid: print(f'{gid}:{tid}')
elif gid: print(gid)
" 2>/dev/null)
        if [ -n "$target" ]; then echo "$target"; return; fi
    fi

    echo ""
}

# Resolve target if instance specified
TOPIC_ID=""
if [ -n "$INSTANCE" ]; then
    RESOLVED=$(resolve_target "$INSTANCE" "${CHAN_PURPOSE:-alerts}")
    if [ -n "$RESOLVED" ]; then
        if [[ "$RESOLVED" == *:* ]]; then
            TARGET="${RESOLVED%%:*}"
            TOPIC_ID="${RESOLVED##*:}"
        else
            TARGET="$RESOLVED"
        fi
    else
        echo "notify: no channel config for instance=$INSTANCE purpose=${CHAN_PURPOSE:-alerts}, using default" >&2
    fi
fi

if [ -z "$TARGET" ]; then
    echo "notify: no NOTIFY_TARGET configured, skipping notification" >&2
    exit 0
fi

if [ -n "${TELEGRAM_BOT_TOKEN:-}" ]; then
    TG_JSON=$(python3 -c "
import json
body = {'chat_id': '$TARGET', 'text': '''$MESSAGE'''}
topic_id = '$TOPIC_ID'
if topic_id:
    body['message_thread_id'] = int(topic_id)
buttons = '''$BUTTONS'''
if buttons:
    body['reply_markup'] = json.loads(buttons)
body['parse_mode'] = 'Markdown'
print(json.dumps(body))
" 2>/dev/null) || TG_JSON=""

    if [ -n "$TG_JSON" ]; then
        TG_OUTPUT=$(curl -sf -X POST "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
            -H "Content-Type: application/json" -d "$TG_JSON" 2>&1) || {
            # Retry without Markdown parse mode
            TG_JSON_PLAIN=$(echo "$TG_JSON" | python3 -c "import json,sys; d=json.load(sys.stdin); d.pop('parse_mode',None); print(json.dumps(d))" 2>/dev/null)
            TG_OUTPUT=$(curl -sf -X POST "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
                -H "Content-Type: application/json" -d "${TG_JSON_PLAIN:-$TG_JSON}" 2>&1) || \
                echo "notify: Telegram API failed: $TG_OUTPUT" >&2
        }
    else
        # Fallback to simple form-encoded (no buttons)
        TG_ARGS=(-d chat_id="$TARGET" -d text="$MESSAGE")
        [ -n "$TOPIC_ID" ] && TG_ARGS+=(-d message_thread_id="$TOPIC_ID")
        TG_OUTPUT=$(curl -sf -X POST "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
            "${TG_ARGS[@]}" 2>&1) || \
            echo "notify: Telegram API failed: $TG_OUTPUT" >&2
    fi
else
    echo "notify: no TELEGRAM_BOT_TOKEN set — cannot send" >&2
    echo "notify: message was: $MESSAGE" >&2
fi
