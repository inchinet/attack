#!/bin/bash
# =================================================================
# PERSISTENCE GUARD (NEW): backdoor / persistence detection
# Attackers who get in usually leave a way back: a new SSH key, a
# cron job, or a systemd unit. This script hashes those locations;
# first run records a baseline, later runs alert via notify.sh on
# ANY change. Run daily from cron.
# Baseline: /var/lib/persistence-guard/hashes.txt
# After a change YOU made, refresh: sudo persistence_guard.sh --rebaseline
# =================================================================

LOG_FILE="/var/log/persistence-guard.log"
STATE_DIR="/var/lib/persistence-guard"
HASH_FILE="$STATE_DIR/hashes.txt"
SERVER_NAME=$(hostname)

touch "$LOG_FILE" 2>/dev/null || LOG_FILE="/tmp/persistence-guard.log"
exec > >(tee -a "$LOG_FILE") 2>&1
echo "[$(date)] Persistence Guard check..."

sudo mkdir -p "$STATE_DIR"
TMP_HASHES=$(mktemp)

{
    # SSH authorized_keys for root and all home users
    sudo ls /root/.ssh/authorized_keys /home/*/.ssh/authorized_keys 2>/dev/null
    # Crontabs: system + per-user spool
    sudo ls /etc/crontab /etc/cron.d/* /var/spool/cron/crontabs/* 2>/dev/null
    # Locally added systemd units (not package-shipped ones)
    sudo ls /etc/systemd/system/*.service /etc/systemd/system/*.timer 2>/dev/null
    # sudoers additions
    sudo ls /etc/sudoers.d/* 2>/dev/null
} | sort -u | while read -r f; do
    sudo sha256sum "$f" 2>/dev/null
done > "$TMP_HASHES"

# Also record the list of login-capable users (new account = red flag)
getent passwd | awk -F: '$7 ~ /(bash|sh|zsh)$/ {print "USER", $1, $3}' | sort >> "$TMP_HASHES"

if [ "$1" = "--rebaseline" ] || [ ! -f "$HASH_FILE" ]; then
    sudo cp "$TMP_HASHES" "$HASH_FILE"
    echo "    ℹ️ Baseline recorded ($(wc -l < "$TMP_HASHES") entries)."
    rm -f "$TMP_HASHES"
    exit 0
fi

if diff -q "$HASH_FILE" "$TMP_HASHES" > /dev/null 2>&1; then
    echo "    ✅ No persistence changes since baseline."
else
    CHANGES=$(diff "$HASH_FILE" "$TMP_HASHES" | grep -E '^[<>]' || true)
    echo "    🚨 CHANGES DETECTED:"
    echo "$CHANGES"
    MESSAGE="🚨 *PERSISTENCE ALERT* 🚨

*Server:* $SERVER_NAME
*Time:* $(date +"%Y-%m-%d %H:%M:%S")

SSH keys / cron / systemd / sudoers / users changed since baseline:
$CHANGES

If this was NOT you, investigate immediately.
If it was you: sudo persistence_guard.sh --rebaseline"
    /var/www/html/notify.sh "$MESSAGE" > /dev/null 2>&1
fi
rm -f "$TMP_HASHES"
echo "[$(date)] Persistence Guard complete."
