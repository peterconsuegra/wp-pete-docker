#!/usr/bin/env bash
# Install a custom cron file, if there is one, in place of the image's own, and start cron.
#
# The web root belongs to www-data, so a cronjob.txt there may only hold www-data's jobs; lines
# for any other user are left out. The other two places can only be written by root.
set -e

CRON_DST="/etc/cron.d/pete-panel"
WEB_CRON="/var/www/html/cronjob.txt"

install_file() { # reads the new cron file from standard input
  local new
  new="$(mktemp)"
  cat > "$new"
  if [ -s "$new" ]; then
    install -o root -g root -m 0644 "$new" "$CRON_DST"
  fi
  rm -f "$new"
}

# Keep comments, variables and the jobs whose user is www-data; report the rest by line number.
# Also ends every line with a newline: cron ignores a last line without one.
only_www_data() {
  awk '
    { sub(/\r$/, "") }
    /^[ \t]*(#|$)/ { print; next }
    /^[ \t]*[A-Za-z_][A-Za-z0-9_]*[ \t]*=/ { print; next }
    /^[ \t]*@[a-z]+[ \t]+www-data[ \t]+[^ \t]/ { print; next }
    /^[ \t]*([0-9*][^ \t]*[ \t]+)([^ \t]+[ \t]+)([^ \t]+[ \t]+)([^ \t]+[ \t]+)([^ \t]+[ \t]+)www-data[ \t]+[^ \t]/ { print; next }
    { print "cronjob.txt line " NR " left out: only jobs of the user www-data are allowed there" > "/dev/stderr" }
  '
}

# Read as www-data, so that a link to a private file shows nothing.
if runuser -u www-data -- test -s "$WEB_CRON" 2>/dev/null; then
  echo "cronjob.txt found at $WEB_CRON, replacing $CRON_DST"
  runuser -u www-data -- cat "$WEB_CRON" | only_www_data | install_file
else
  for f in /opt/cronjob.txt /run/secrets/cronjob.txt; do
    if [ -s "$f" ]; then
      echo "cronjob.txt found at $f, replacing $CRON_DST"
      install_file < "$f"
      break
    fi
  done
fi

# Start cron (don’t fail container boot)
service cron start >/dev/null 2>&1 || cron || true

echo "Active cron file:"
cat "$CRON_DST"
