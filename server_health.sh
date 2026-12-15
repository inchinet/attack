#!/bin/bash

# Configuration
SERVER_NAME=$(hostname)
LOG_FILE="/var/log/server-health.log"

# Thresholds
DISK_LIMIT=90
MEM_LOW_GB=2 # Alert if less than 2GB free
LOAD_LIMIT=4.0 # Alert if load is > 4.0 (for a 4-CPU system)
CERT_WARN_DAYS=14 # [ADDED] Alert if a TLS cert expires within this many days

# Ensure log file is writable
touch "$LOG_FILE" 2>/dev/null || LOG_FILE="/tmp/server-health.log"

# 1. Check Disk Usage
DISK_USAGE=$(df / | grep / | awk '{ print $5 }' | sed 's/%//')

# 2. Check RAM (Available GB)
MEM_AVAILABLE=$(free -g | grep Mem | awk '{print $7}')

# 3. Check Load Average (1 min)
LOAD_AVG=$(uptime | awk -F'load average:' '{ print $2 }' | cut -d, -f1 | xargs)

# 4. Check Services
APACHE_STATUS=$(systemctl is-active apache2)
F2B_STATUS=$(systemctl is-active fail2ban)

# 4b. Check Cron Service and Health
CRON_STATUS=$(systemctl is-active cron 2>/dev/null || systemctl is-active crond 2>/dev/null || echo "unknown")

# Look for errors in cron logs from the last hour using journalctl
CRON_ERRORS=$(journalctl -u cron --since "1 hour ago" 2>/dev/null | grep -iE "error|fail|timeout" | wc -l)

if [ "$CRON_ERRORS" -gt 0 ]; then
    CRON_HEALTH="⚠️ $CRON_ERRORS errors"
else
    CRON_HEALTH="OK"
fi

# 5. Check PM2 Status
if command -v pm2 &> /dev/null
then
    # PM2 is installed, check its status
    PM2_STATUS_RAW=$(pm2 list)
    if echo "$PM2_STATUS_RAW" | grep -q -E "stopped|errored"; then
        PM2_STATUS="Not OK"
    else
        PM2_STATUS="OK"
    fi
else
    # PM2 is not installed
    PM2_STATUS="N/A"
fi

# 5b. [ADDED] Check TLS certificate expiry (Let's Encrypt)
CERT_LINES=""
CERT_ALERT=false
if [ -d /etc/letsencrypt/live ]; then
    for cert in /etc/letsencrypt/live/*/cert.pem; do
        [ -f "$cert" ] || continue
        domain=$(basename "$(dirname "$cert")")
        end_epoch=$(date -d "$(openssl x509 -enddate -noout -in "$cert" 2>/dev/null | cut -d= -f2)" +%s 2>/dev/null)
        [ -n "$end_epoch" ] || continue
        days_left=$(( (end_epoch - $(date +%s)) / 86400 ))
        CERT_LINES="${CERT_LINES}
🔐 *Cert ${domain}:* ${days_left} days left"
        [ "$days_left" -lt "$CERT_WARN_DAYS" ] && CERT_ALERT=true
    done
fi

# 5c. [ADDED] Cert fallback: /etc/letsencrypt is usually root-only, so a
# non-root cron (e.g. ubuntuadmin) cannot read cert.pem and 5b silently
# finds nothing. If that happened, ask the live site instead: set
# CERT_DOMAINS="example.com www.example.com" in /etc/default/update-guard.
if [ -z "$CERT_LINES" ]; then
    CERT_DOMAINS=$(grep -E '^CERT_DOMAINS=' /etc/default/update-guard 2>/dev/null | tail -1 | cut -d= -f2- | tr -d '"'"'"'')
    for domain in $CERT_DOMAINS; do
        end_epoch=$(date -d "$(echo | timeout 10 openssl s_client -servername "$domain" -connect "${domain}:443" 2>/dev/null | openssl x509 -enddate -noout 2>/dev/null | cut -d= -f2)" +%s 2>/dev/null)
        [ -n "$end_epoch" ] || continue
        days_left=$(( (end_epoch - $(date +%s)) / 86400 ))
        CERT_LINES="${CERT_LINES}
🔐 *Cert ${domain}:* ${days_left} days left"
        [ "$days_left" -lt "$CERT_WARN_DAYS" ] && CERT_ALERT=true
    done
    # Still nothing: say so in the report instead of staying silent.
    [ -z "$CERT_LINES" ] && CERT_LINES="
🔐 *Cert:* not checked (set CERT_DOMAINS in /etc/default/update-guard)"
fi

# 6. Build the Health Message
DATE_STR=$(date +"%Y-%m-%d %H:%M")
STATUS_EMOJI="✅"
ALERT_FOUND=false

# Auto-detect if something is wrong
if [ "$DISK_USAGE" -gt "$DISK_LIMIT" ] || \
   [ "$MEM_AVAILABLE" -lt "$MEM_LOW_GB" ] || \
   [ "$(echo "$LOAD_AVG > $LOAD_LIMIT" | bc -l)" -eq 1 ] || \
   [ "$APACHE_STATUS" != "active" ] || \
   [ "$F2B_STATUS" != "active" ] || \
   [ "$PM2_STATUS" = "Not OK" ] || \
   [ "$CRON_STATUS" != "active" ] || \
   [ "$CRON_HEALTH" != "OK" ] || \
   [ "$CERT_ALERT" = true ]; then
    STATUS_EMOJI="⚠️"
    ALERT_FOUND=true
fi

# Construct Message
MESSAGE="[$SERVER_NAME] $STATUS_EMOJI *Server Health Report ($DATE_STR)*

📦 *Disk:* ${DISK_USAGE}% used
🧠 *RAM:* ${MEM_AVAILABLE}GB Available
📈 *Load:* ${LOAD_AVG}
🚀 *Apache:* ${APACHE_STATUS}
🛡️ *Fail2ban:* ${F2B_STATUS}
🤖 *pm2:* ${PM2_STATUS}
⏰ *Cron:* ${CRON_STATUS} (${CRON_HEALTH})${CERT_LINES}"

# Add specific warning text if alerts were found
if [ "$ALERT_FOUND" = true ]; then
    MESSAGE="${MESSAGE}

🛑 *Attention Required: One or more parameters exceed safe thresholds!*"
fi

echo "Sending health report via notify.sh..." >> "$LOG_FILE"
if /var/www/html/notify.sh "$MESSAGE" >> "$LOG_FILE" 2>&1; then
    echo "$(date): Health report delivered successfully." >> "$LOG_FILE"
else
    echo "$(date): Health report delivery failed." >> "$LOG_FILE"
fi

echo "Report finished."
