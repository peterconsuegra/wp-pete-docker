#!/bin/bash
set -e

# Wait until PHP (Pete installer) has populated the volume
echo "Waiting for Pete document root…"
while [ ! -d "/var/www/html/Pete/public" ]; do
  sleep 2
done

mkdir -p /var/log/apache2
touch    /var/log/apache2/modsec_audit.log
chown -R www-data:www-data /var/log/apache2
chmod 750 /var/log/apache2

# Ensure log directory exists
mkdir -p /var/www/html/wwwlog/Pete

mkdir -p /var/cache/apache2/mod_cache_disk/tmp
chown -R www-data:www-data /var/cache/apache2
chmod -R 750 /var/cache/apache2  
chmod 750 /var/cache/apache2/mod_cache_disk/tmp


# --- ADD THIS BLOCK ---------------------------------------------------
# Lightweight logrotate scheduler (no cron needed)
if command -v logrotate >/dev/null 2>&1; then
  LOGROTATE_CONF="/etc/logrotate.conf"
  LOGROTATE_STATE="/var/lib/logrotate/status"
  INTERVAL="${LOGROTATE_INTERVAL:-86400}"    # seconds; default: 24h

  (
    # Run once immediately to catch an oversized file at boot
    /usr/sbin/logrotate -s "$LOGROTATE_STATE" "$LOGROTATE_CONF" || true
    # Then loop forever
    while sleep "$INTERVAL"; do
      /usr/sbin/logrotate -s "$LOGROTATE_STATE" "$LOGROTATE_CONF" || true
    done
  ) &
fi

# Clear runtime files left by the previous run of this container. A host
# reboot or `docker restart` reuses the container (pete-panel.service starts
# the stack with --no-recreate), so /var/run/apache2 still holds the old pid
# file and mod_cgid socket. Apache gets the same PID again (19), mod_cgid
# cannot bind socks/cgisock.<pid> ("Address already in use", AH01243 then
# AH01238), and every CGI answers 503: internal-reload (new vhosts never
# load), internal-certbot (SSL) and modsecurity-status. Nothing of Apache
# runs in this container yet, so these files are always stale here.
rm -f /var/run/apache2/apache2.pid /var/run/apache2/socks/cgisock.*

exec apachectl -D FOREGROUND




