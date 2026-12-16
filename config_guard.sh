#!/bin/bash
# =================================================================
# CONFIG GUARD: Web Configuration Auditor
#
# Changes vs previous version:
# - Audits the REAL docroots (WordPress + Nextcloud + /var/www/html),
#   skipping any that do not exist on this host. Override with
#   WEB_ROOTS="..." in /etc/default/update-guard.
# - Permission check fixed: warns when the "others" digit grants any
#   access (previous numeric -gt 640 test missed e.g. 604/644).
# - Wider net: .env.*, wp-config.php, Nextcloud config.php,
#   *.sql.gz / *.tar.gz backups, .save leftovers.
# - File-integrity hashes for wp-config.php / NC config.php /
#   .htaccess: first run records a baseline, later runs alert on
#   change. Baseline: /var/lib/config-guard/hashes.txt
# - After a change YOU made and verified, refresh the baseline:
#   sudo /var/www/html/config_guard.sh --rebaseline
# =================================================================

WEB_ROOTS="/var/www/wordpress /var/www/nextcloud /var/www/html"
LOG_FILE="/var/log/config-guard.log"
CONFIG_FILE="/etc/default/update-guard"
[ -r "$CONFIG_FILE" ] && . "$CONFIG_FILE"
HASH_DIR="/var/lib/config-guard"
HASH_FILE="$HASH_DIR/hashes.txt"

REBASELINE=false
case "$1" in
    "") ;;
    --rebaseline) REBASELINE=true ;;
    *) echo "Usage: $0 [--rebaseline]" >&2; exit 1 ;;
esac

touch "$LOG_FILE" 2>/dev/null || LOG_FILE="/tmp/config-guard.log"
exec > >(tee "$LOG_FILE") 2>&1
echo "[$(date)] Starting Config Guard Audit..."

check_secret_perms() {
    # $1 = file; warn if group/other can read it
    perms=$(stat -c "%a" "$1")
    others=${perms: -1}
    group=${perms: -2:1}
    if [ "$others" -ne 0 ] || [ "$group" -gt 4 ]; then
        echo "    ⚠️ DANGER: $1 permissions $perms (group/other access). Should be 600 or 640."
    else
        echo "    ✅ $1 permissions are secure ($perms)."
    fi
}

for ROOT in $WEB_ROOTS; do
    [ -d "$ROOT" ] || continue
    echo "[*] Auditing $ROOT"

    echo "  - Secret config files:"
    sudo find "$ROOT" \( -name ".env" -o -name ".env.*" -o -name "wp-config.php" \
        -o -path "*/config/config.php" \) -type f 2>/dev/null | while read -r f; do
        check_secret_perms "$f"
    done

    echo "  - Exposed .git directories:"
    GIT_DIRS=$(sudo find "$ROOT" -name ".git" -type d 2>/dev/null)
    [ -n "$GIT_DIRS" ] && echo "    ⚠️ WARNING: $GIT_DIRS" || echo "    ✅ None."

    echo "  - Backup/leftover files:"
    BACKUPS=$(sudo find "$ROOT" -regex ".*\.\(sql\|sql\.gz\|zip\|tar\|tar\.gz\|bak\|old\|save\)$" 2>/dev/null)
    [ -n "$BACKUPS" ] && echo "    ⚠️ WARNING: $BACKUPS" || echo "    ✅ None."
done

# --- Integrity baseline for critical config files ---
echo "[*] Integrity check (wp-config / NC config / .htaccess)..."
sudo mkdir -p "$HASH_DIR"
TMP_HASHES=$(mktemp)
for ROOT in $WEB_ROOTS; do
    [ -d "$ROOT" ] || continue
    sudo find "$ROOT" -maxdepth 3 \( -name "wp-config.php" -o -name ".htaccess" \
        -o -path "*/config/config.php" \) -type f 2>/dev/null
done | sort -u | while read -r f; do
    sudo sha256sum "$f" 2>/dev/null
done > "$TMP_HASHES"

if [ "$REBASELINE" = true ] || [ ! -f "$HASH_FILE" ]; then
    sudo cp "$TMP_HASHES" "$HASH_FILE"
    echo "    ℹ️ Baseline recorded ($(wc -l < "$TMP_HASHES") files). Future changes will alert."
else
    if ! diff -q "$HASH_FILE" "$TMP_HASHES" > /dev/null 2>&1; then
        echo "    🚨 CHANGED since baseline:"
        diff "$HASH_FILE" "$TMP_HASHES" | grep -E '^[<>]' || true
        echo "    If YOU made this change and verified it, refresh the baseline:"
        echo "    sudo $0 --rebaseline"
    else
        echo "    ✅ No changes since baseline."
    fi
fi
rm -f "$TMP_HASHES"

echo "[$(date)] Config Guard Audit complete."
