#!/bin/bash
# =================================================================
# SNIPER MONITOR: Instant Security Defense
# Bans INSTANTLY on forbidden-file / attack-signature requests.
#
# Changes vs previous version:
# - Removed over-broad patterns that caused false permanent bans:
#   "--" (any double hyphen in a URL slug), "order.*by", "alert("
#   are narrowed to real attack shapes.
# - Whitelist read from /etc/default/update-guard (WHITELIST="ip ip")
#   so your own IP is set once, not edited into every script.
# - Scanner user-agent detection added (sqlmap/nikto/nmap/...).
# - Alert message: attacker-controlled URI is stripped of Markdown
#   metacharacters so Telegram cannot reject the alert (HTTP 400).
# =================================================================

LOG_FILE="/var/log/apache2/access.log"
JAIL="apache-auth"
SERVER_NAME=$(hostname)
WHITELIST="127.0.0.1 ::1"
CONFIG_FILE="/etc/default/update-guard"
[ -r "$CONFIG_FILE" ] && . "$CONFIG_FILE"
WHITELIST="${WHITELIST} 127.0.0.1 ::1"

# 1. Sensitive files (anchored full path segment)
FILE_PATTERNS="\.env(\.[a-z]+)?|\.git|wp-config(\.php)?|config\.php|phpmyadmin|setup\.php|xmlrpc\.php|\.aws|\.ssh|id_rsa|\.sql|\.bak"

# 2. Attack signatures (narrowed: real shapes only, no bare "--")
ATTACK_PATTERNS="union[[:space:]]+(all[[:space:]]+)?select|information_schema|sleep\([0-9]+\)|@@version|order[[:space:]]+by[[:space:]]+[0-9]|<script|onerror=|onload=|javascript:|etc/passwd|etc/shadow|\.\./|%2e%2e%2f|%2e%2e/|\.\.%2f|php://filter|base64_decode|bin/bash|bin/sh|/etc/cron|wp-login\.php\?.*(redirect_to|reauth)"

# 3. Scanner user-agents (checked against the UA field of the log line)
UA_PATTERNS="sqlmap|nikto|nmap|masscan|zgrab|dirbuster|gobuster|hydra|acunetix|nessus"

echo "[$(date)] Sniper Monitor started. Watching $LOG_FILE..."

tail -Fn0 "$LOG_FILE" | while read -r line; do
    IP=$(echo "$line" | awk '{print $1}')
    FULL_REQUEST=$(echo "$line" | awk -F'"' '{print $2}')
    REQUEST_PATH=$(echo "$FULL_REQUEST" | awk '{print $2}')
    USER_AGENT=$(echo "$line" | awk -F'"' '{print $6}')

    if echo "$REQUEST_PATH" | grep -iE "(^|/)($FILE_PATTERNS)($|\?|/)" > /dev/null || \
       echo "$REQUEST_PATH" | grep -iE "($ATTACK_PATTERNS)" > /dev/null || \
       echo "$USER_AGENT" | grep -iE "($UA_PATTERNS)" > /dev/null; then

        if echo " $WHITELIST " | grep -Fq " $IP "; then
            continue
        fi

        sudo fail2ban-client set "$JAIL" banip "$IP" > /dev/null 2>&1

        DATE_STR=$(date +"%Y-%m-%d %H:%M:%S")
        # Strip Markdown metacharacters from attacker-controlled text
        SAFE_PATH=$(printf '%s' "$REQUEST_PATH" | tr -d '*_`[]()')
        MESSAGE="🛡️ *SNIPER BAN: Critical Intent Detected!* 🛡️

*Server:* $SERVER_NAME
*Time:* $DATE_STR
*Attacker IP:* $IP
*Target:* $SAFE_PATH

*Action:* Permanent ban applied inside jail [$JAIL] instantly."

        /var/www/html/notify.sh "$MESSAGE" > /dev/null 2>&1
        echo "[$DATE_STR] Banned $IP for attempting to access $REQUEST_PATH"
    fi
done
