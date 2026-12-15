#!/bin/bash
# =================================================================
# UPDATE GUARD: Security update checker
#
# Changes vs previous version:
# - Also flags watched packages whose updates do NOT come from the
#   *-security repo: php8.5* (packages.sury.org), apache2,
#   linux-image-* (kernel), nodejs. Previously a PHP security
#   release from sury produced NO alert.
# - Reports reboot-required (with the triggering packages), so an
#   installed-but-not-booted kernel is visible.
# Config/secrets: /etc/default/update-guard (see notify.sh).
# =================================================================

LOG_FILE="/var/log/update-guard.log"
CONFIG_FILE="/etc/default/update-guard"
APT_UPDATE_TIMEOUT=${APT_UPDATE_TIMEOUT:-180}
WATCH_PATTERNS='^(php8\.[0-9]|apache2|linux-image|linux-headers|nodejs)'

[ -r "$CONFIG_FILE" ] && . "$CONFIG_FILE"
touch "$LOG_FILE" 2>/dev/null || LOG_FILE="/tmp/update-guard.log"
exec > >(tee "$LOG_FILE") 2>&1

echo "[$(date)] Checking for security updates..."

APT_GET="apt-get"
if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    command -v sudo >/dev/null 2>&1 && APT_GET="sudo apt-get" || {
        echo "    - Must run as root (apt lock)."; exit 1; }
fi

if ! timeout "$APT_UPDATE_TIMEOUT" $APT_GET update -qq; then
    echo "    - apt-get update failed; cannot determine pending updates."
    exit 1
fi

UPGRADABLE=$(apt list --upgradable 2>/dev/null | tail -n +2 || true)
SECURITY_LINES=$(printf '%s\n' "$UPGRADABLE" | grep -E '(^|,)[^ ]*-security' || true)
WATCH_LINES=$(printf '%s\n' "$UPGRADABLE" | grep -E "$WATCH_PATTERNS" || true)
PACKAGE_LIST=$(printf '%s\n%s\n' "$SECURITY_LINES" "$WATCH_LINES" | cut -d/ -f1 | sed '/^[[:space:]]*$/d' | sort -u)
COUNT=$(printf '%s\n' "$PACKAGE_LIST" | sed '/^[[:space:]]*$/d' | wc -l | tr -d ' ')

REBOOT_NOTE=""
if [ -f /var/run/reboot-required ]; then
    REBOOT_NOTE="

⚠️ Reboot required (triggered by: $(sort -u /var/run/reboot-required.pkgs 2>/dev/null | xargs))"
fi

if [ "$COUNT" -eq 0 ] && [ -z "$REBOOT_NOTE" ]; then
    echo "    - No pending security/watched updates, no reboot required."
    echo "[$(date)] Update Guard check finished."
    exit 0
fi

DATE_STR=$(date +"%Y-%m-%d %H:%M")
SERVER_NAME=${SERVER_NAME:-$(hostname -f 2>/dev/null || hostname)}
MESSAGE="[${SERVER_NAME}] Security Update Alert

Time: ${DATE_STR}
Found ${COUNT} pending security/watched patches.

Packages:
${PACKAGE_LIST}
${REBOOT_NOTE}

Action: Run 'sudo apt-get upgrade' to apply."

if /var/www/html/notify.sh "$MESSAGE"; then
    echo "    - Notification sent."
else
    echo "    - Notification failed."
fi
echo "[$(date)] Update Guard check finished."
