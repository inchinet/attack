#!/bin/bash
# =================================================================
# NOTIFY: Shared notification dispatcher
# Config: /etc/default/update-guard
#   oracloud2 → WhatsApp via wa-gateway, auto-fallback to Telegram
#   cwchin    → Telegram only
#
# Change vs previous version:
# - Telegram Markdown send that fails (e.g. attacker text broke the
#   Markdown) is automatically retried as plain text, so an alert
#   is never silently lost.
# =================================================================

CONFIG_FILE="/etc/default/update-guard"
CURL_TIMEOUT=20
[ -r "$CONFIG_FILE" ] && . "$CONFIG_FILE"

MESSAGE="$1"
if [ -z "$MESSAGE" ]; then
    echo "Usage: $0 \"message text\""
    exit 1
fi
[ -n "${FINAL_URL:-}" ] && MESSAGE="${MESSAGE}
${FINAL_URL}"

# --- WhatsApp via wa-gateway ---
if [ -n "${WA_GATEWAY_URL:-}" ] && [ -n "${WA_CHAT_ID:-}" ] && [ -n "${WA_TOKEN:-}" ]; then
    if command -v jq > /dev/null 2>&1; then
        SAFE_MSG=$(printf '%s' "$MESSAGE" | jq -Rs .)
        RESULT=$(curl -sS --max-time "$CURL_TIMEOUT" -X POST "${WA_GATEWAY_URL}" \
            -H "Content-Type: application/json" \
            -H "x-token: ${WA_TOKEN}" \
            -d "{\"chatId\": \"${WA_CHAT_ID}\", \"message\": ${SAFE_MSG}}" 2>&1)
        if [ $? -eq 0 ] && echo "$RESULT" | grep -q '"success":true'; then
            echo "WhatsApp Result: OK"
            exit 0
        fi
        echo "WhatsApp unavailable (${RESULT}), falling back to Telegram..."
    else
        echo "Warning: jq not installed, skipping WhatsApp."
    fi
fi

# --- Telegram (Markdown, plain-text retry on failure) ---
if [ -z "${TG_TOKEN:-}" ] || [ -z "${TG_CHAT_ID:-}" ]; then
    echo "Error: Telegram not configured (TG_TOKEN or TG_CHAT_ID missing)."
    exit 1
fi

RESULT=$(curl -sS --max-time "$CURL_TIMEOUT" -X POST "https://api.telegram.org/bot${TG_TOKEN}/sendMessage" \
    --data-urlencode "chat_id=${TG_CHAT_ID}" \
    --data-urlencode "text=${MESSAGE}" \
    --data-urlencode "parse_mode=Markdown" 2>&1)

if echo "$RESULT" | grep -q '"ok":true'; then
    echo "Telegram Result: OK"
    exit 0
fi

echo "Telegram Markdown send failed, retrying as plain text..."
RESULT=$(curl -sS --max-time "$CURL_TIMEOUT" -X POST "https://api.telegram.org/bot${TG_TOKEN}/sendMessage" \
    --data-urlencode "chat_id=${TG_CHAT_ID}" \
    --data-urlencode "text=${MESSAGE}" 2>&1)
echo "Telegram Result: $RESULT"
echo "$RESULT" | grep -q '"ok":true'
