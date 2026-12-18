#!/bin/bash
# =================================================================
# PERSISTENCE GUARD (NEW): backdoor / persistence detection
# Attackers who get in usually leave a way back: a new SSH key, a
# cron job, or a systemd unit. This script hashes those locations;
# first run records a baseline, later runs alert via notify.sh on
# ANY change. Run daily from cron.
# Baseline: /var/lib/persistence-guard/hashes.txt
# After a change YOU made, refresh: sudo persistence_guard.sh --rebaseline
#
# Conditional auto-accept (snap noise only): if the ONLY changes are
# hash changes to existing /etc/systemd/system/snap.* units (nothing
# added or removed, no other file touched), `snap changes` shows a
# completed auto-refresh of that snap within the last 24 hours, and
# each changed .service still runs via /usr/bin/snap, the snap lines
# of the baseline are updated automatically and an ℹ️ notice (not a
# 🚨 alert) is sent. Anything else still alerts and waits for a
# manual --rebaseline after verification.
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

    # --- Conditional auto-accept: snap auto-refresh noise only ---
    # Every changed line must be a snap unit, and the set of snap
    # unit paths must be identical before and after (hash change
    # only -- an added/removed unit is never auto-accepted).
    AUTO_OK=1
    NON_SNAP=$(echo "$CHANGES" | grep -vE '^[<>] [0-9a-f]{64}  /etc/systemd/system/snap\.[^/]+\.(service|timer)$' || true)
    [ -n "$NON_SNAP" ] && AUTO_OK=0
    OLD_SNAP_PATHS=$(grep -E '^[0-9a-f]{64}  /etc/systemd/system/snap\.' "$HASH_FILE" | awk '{print $2}' | sort)
    NEW_SNAP_PATHS=$(grep -E '^[0-9a-f]{64}  /etc/systemd/system/snap\.' "$TMP_HASHES" | awk '{print $2}' | sort)
    [ "$OLD_SNAP_PATHS" != "$NEW_SNAP_PATHS" ] && AUTO_OK=0

    if [ "$AUTO_OK" = "1" ]; then
        # Each changed snap must have a completed auto-refresh in
        # the last 24 hours, and changed services must still run
        # through /usr/bin/snap.
        NOW_EPOCH=$(date +%s)
        SNAP_CHANGES=$(snap changes --abs-time 2>/dev/null || true)
        CHANGED_SNAPS=$(echo "$CHANGES" | awk '{print $3}' \
            | sed -E 's|.*/snap\.([^.]+)\..*|\1|' | sort -u)
        for snap_name in $CHANGED_SNAPS; do
            REFRESH_EPOCH=$(echo "$SNAP_CHANGES" | awk -v s="\"$snap_name\"" \
                '$2 == "Done" && $0 ~ /Auto-refresh/ && index($0, s) {print $3; exit}' \
                | xargs -r -I{} date -d "{}" +%s 2>/dev/null || true)
            if [ -z "$REFRESH_EPOCH" ] || [ $((NOW_EPOCH - REFRESH_EPOCH)) -gt 86400 ] \
               || [ "$REFRESH_EPOCH" -gt "$NOW_EPOCH" ]; then
                AUTO_OK=0
            fi
        done
        for unit in $(echo "$CHANGES" | awk '$3 ~ /\.service$/ {print $3}' | sort -u); do
            grep -qE '^ExecStart=/usr/bin/snap run' "$unit" 2>/dev/null || AUTO_OK=0
        done
    fi

    if [ "$AUTO_OK" = "1" ]; then
        # Update only the snap lines; every other baseline line is
        # carried over untouched.
        MERGED=$(mktemp)
        awk '
            NR == FNR {
                if ($2 ~ /^\/etc\/systemd\/system\/snap\./) snap[$2] = $0
                next
            }
            {
                if ($2 ~ /^\/etc\/systemd\/system\/snap\./ && ($2 in snap)) print snap[$2]
                else print
            }
        ' "$TMP_HASHES" "$HASH_FILE" > "$MERGED"
        sudo cp "$MERGED" "$HASH_FILE"
        rm -f "$MERGED"
        echo "    ℹ️ Snap auto-refresh detected; baseline snap entries auto-updated:"
        echo "$CHANGES"
        MESSAGE="ℹ️ *PERSISTENCE NOTICE* ℹ️

*Server:* $SERVER_NAME
*Time:* $(date +"%Y-%m-%d %H:%M:%S")

Only snap systemd units changed and a snap auto-refresh was verified in the last 24 hours, so the baseline snap entries were auto-updated. No other persistence locations changed:
$CHANGES"
        /var/www/html/notify.sh "$MESSAGE" > /dev/null 2>&1
        rm -f "$TMP_HASHES"
        echo "[$(date)] Persistence Guard complete."
        exit 0
    fi
    # --- End auto-accept; fall through to the normal alert ---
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
