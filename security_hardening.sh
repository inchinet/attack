#!/bin/bash
# =================================================================
# SECURITY HARDENING: OS-Level Protection
#
# Changes vs previous version:
# - sysctl settings are now PERSISTED to /etc/sysctl.d/99-hardening.conf
#   (previous `sysctl -w` only lasted until reboot).
# - SSH check uses effective config (`sshd -T`) instead of grepping
#   sshd_config: a commented-out PasswordAuthentication (Ubuntu
#   default = yes) no longer reports a false "disabled". Also checks
#   PermitRootLogin.
# =================================================================

LOG_FILE="/var/log/security-hardening.log"
SYSCTL_FILE="/etc/sysctl.d/99-hardening.conf"
touch "$LOG_FILE" 2>/dev/null || LOG_FILE="/tmp/security-hardening.log"
exec > >(tee "$LOG_FILE") 2>&1
echo "[$(date)] Starting Security Hardening Check..."

apply_sysctl() {
    echo "[*] Applying + persisting Sysctl Hardening..."
    sudo tee "$SYSCTL_FILE" > /dev/null <<'EOF'
# Managed by security_hardening.sh
net.ipv4.icmp_echo_ignore_broadcasts = 1
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.tcp_syncookies = 1
net.ipv4.conf.all.log_martians = 1
EOF
    sudo sysctl -p "$SYSCTL_FILE" > /dev/null
    echo "    - Network hardening applied and persisted ($SYSCTL_FILE)."
}

check_ports() {
    echo "[*] Checking listening ports..."
    LISTENING_INFO=$(sudo ss -tulpn | grep LISTEN | awk '{print $5"|"$7}')
    FOUND_PORTS=""
    for entry in $LISTENING_INFO; do
        addr_port=$(echo $entry | cut -d'|' -f1)
        proc_info=$(echo $entry | cut -d'|' -f2)
        port=$(echo $addr_port | rev | cut -d: -f1 | rev)
        ip=$(echo $addr_port | rev | cut -d: -f2- | rev)
        FOUND_PORTS="$FOUND_PORTS $port"
        if [[ "$port" != "80" && "$port" != "443" && "$port" != "2345" && "$port" != "8080" && "$port" != "11434" && "$port" != "3306" && "$port" != "33060" && "$port" != "53" && "$port" != "9090" ]]; then
            echo "    ⚠️ ALERT: Unexpected port listening: $port ($proc_info)"
        fi
        if [[ "$port" == "11434" || "$port" == "3306" || "$port" == "33060" || "$port" == "9090" || "$port" == "3001" ]]; then
            if [[ "$ip" == "*" || "$ip" == "0.0.0.0" || "$ip" == "::" ]]; then
                echo "    🚨 SECURITY: Service on port $port ($proc_info) is PUBLICLY EXPOSED ($ip). Bind to 127.0.0.1 instead!"
            fi
        fi
    done
    CLEAN_PORTS=$(echo $FOUND_PORTS | tr ' ' '\n' | sort -un | xargs)
    echo "    ✅ Monitored ports found: $CLEAN_PORTS"
}

check_ssh() {
    echo "[*] Verifying SSH effective configuration (sshd -T)..."
    EFFECTIVE=$(sudo sshd -T 2>/dev/null)
    if [ -z "$EFFECTIVE" ]; then
        echo "    ⚠️ Could not read effective sshd config."
        return
    fi
    PASS_AUTH=$(echo "$EFFECTIVE" | awk '$1=="passwordauthentication" {print $2}')
    ROOT_LOGIN=$(echo "$EFFECTIVE" | awk '$1=="permitrootlogin" {print $2}')
    [ "$PASS_AUTH" = "yes" ] \
        && echo "    ❌ CRITICAL: PasswordAuthentication is ENABLED (effective). Disable it." \
        || echo "    ✅ SSH PasswordAuthentication disabled (effective: $PASS_AUTH)."
    [ "$ROOT_LOGIN" = "yes" ] \
        && echo "    ⚠️ PermitRootLogin is yes. Prefer prohibit-password or no." \
        || echo "    ✅ PermitRootLogin: $ROOT_LOGIN."
}

check_perms() {
    echo "[*] Checking for world-writable sensitive files..."
    WW_FILES=$(sudo find /etc -maxdepth 2 -perm -2 -type f 2>/dev/null)
    if [ -n "$WW_FILES" ]; then
        echo "    ⚠️ WARNING: Found world-writable files in /etc:"
        echo "$WW_FILES"
    else
        echo "    ✅ No world-writable files found in critical /etc paths."
    fi
}

apply_sysctl
check_ports
check_ssh
check_perms
echo "[$(date)] Hardening check complete."
