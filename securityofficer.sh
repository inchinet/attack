#!/bin/bash
# =================================================================
# SECURITY OFFICER: banned IPs + jail + country, last 24 hours
# Change vs previous version: also reads the rotated fail2ban.log.1
# so bans near midnight/log-rotation are not missed.
# =================================================================

CUTOFF_EPOCH=$(date -d '24 hours ago' +%s)

sudo grep -h -E 'fail2ban.actions.*\[.*\] (Ban|Drop)' \
    /var/log/fail2ban.log /var/log/fail2ban.log.1 2>/dev/null | \
awk -v cutoff_epoch="$CUTOFF_EPOCH" '
     BEGIN { FS="[ ,|]" }
     {
         split($1, date_parts, "-");
         split($2, time_parts, ":");
         sub(/[.,].*/, "", time_parts[3]);
         log_epoch = mktime(date_parts[1]" "date_parts[2]" "date_parts[3]" "time_parts[1]" "time_parts[2]" "time_parts[3]);
         if (log_epoch >= cutoff_epoch) {
             jail = "unknown"; ip = ""
             for (i=1; i<=NF; i++) {
                 if ($i ~ /^\[.*\]$/) jail = substr($i, 2, length($i)-2)
                 if (($i == "Ban" || $i == "Drop") && ($(i+1) ~ /^[0-9a-fA-F:.]+$/)) {
                     ip = $(i+1);
                     if (ip != "" && jail != "") { print jail, ip; break; }
                 }
             }
         }
     }' | sort -u | while read jail ip; do
    country=$(curl -s -m 5 "https://ipinfo.io/$ip/country" || echo "??")
    country=$(echo "$country" | tr -d '\n')
    echo "$ip ($country) [$jail]"
done
