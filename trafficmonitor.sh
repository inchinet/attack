#!/bin/bash
# =================================================================
# TRAFFIC MONITOR: volume-based ban (requests per minute per IP)
#
# Changes vs previous version:
# - Whitelist read from /etc/default/update-guard (WHITELIST="ip ip").
# - Static assets (css/js/images/fonts) are NOT counted, so a normal
#   page load or Nextcloud sync burst is far less likely to trip the
#   threshold. Raise THRESHOLD in the config file if still noisy:
#   TRAFFIC_THRESHOLD=60
# - 404-heavy scanners: an IP with many 404s in a minute is banned
#   even below the volume threshold (NOTFOUND_THRESHOLD, default 20).
# =================================================================

JAIL="apache-auth"
THRESHOLD=30
NOTFOUND_THRESHOLD=20
WHITELIST="127.0.0.1 ::1"
CONFIG_FILE="/etc/default/update-guard"
[ -r "$CONFIG_FILE" ] && . "$CONFIG_FILE"
THRESHOLD="${TRAFFIC_THRESHOLD:-$THRESHOLD}"
WHITELIST="${WHITELIST} 127.0.0.1 ::1"

sudo awk -v cutoff_epoch="$(date -d '1 hour ago' +%s)" ' \
     BEGIN {\
         split("Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec", month, " ");\
         for(i=1; i<=12; i++) m[month[i]]=i;\
     }\
     {\
         split(substr($4, 2), dt, ":");\
         split(dt[1], d, "/");\
         sub(/[ .,].*/, "", dt[4]);\
         log_epoch = mktime(d[3] " " m[d[2]] " " d[1] " " dt[2] " " dt[3] " " dt[4]);\
         if (log_epoch >= cutoff_epoch) {\
             path = $7;\
             is_asset = (path ~ /\.(css|js|png|jpg|jpeg|gif|svg|ico|woff|woff2|ttf|map)(\?|$)/);\
             formatted_dt = substr($4, 2, 11) "_" substr($4, 14, 5);\
             if (!is_asset) print "REQ", $1, formatted_dt;\
             if ($9 == 404) print "404", $1, formatted_dt;\
         }\
     }' /var/log/apache2/access.log | sort | uniq -c | \
awk -v limit="$THRESHOLD" -v nf_limit="$NOTFOUND_THRESHOLD" ' \
     {\
         if ($2 == "REQ" && $1 >= limit && !seen[$3]++) print $1, $3, $4, "volume";\
         if ($2 == "404" && $1 >= nf_limit && !seen[$3]++) print $1, $3, $4, "404-scan";\
     }' | while read count ip minute reason; do
    if [ -n "$ip" ]; then
        if echo " $WHITELIST " | grep -Fq " $ip "; then
            continue
        fi
        if ! sudo fail2ban-client status "$JAIL" | grep -Fq "$ip"; then
            echo "ALERT: $count ($reason) from $ip during minute ${minute/_/ }. Triggering ban..."
            sudo fail2ban-client set "$JAIL" banip "$ip" > /dev/null 2>&1
        fi
    fi
done
