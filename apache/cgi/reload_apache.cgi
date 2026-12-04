#!/bin/bash
# simple CGI that reloads Apache only if the shared secret matches

SECRET="__RELOAD_SECRET__"    # will be substituted in the Dockerfile

echo "Content-Type: text/plain"
# Always sent, even without the secret: Pete Panel probes this endpoint
# without a secret (no reload happens) to read the stack version.
echo "X-Pete-Stack: $(cat /etc/pete-stack-version 2>/dev/null || echo unknown)"
echo

if [ "$HTTP_X_RELOAD_SECRET" != "$SECRET" ]; then
  echo "Forbidden"
  exit 0
fi

# graceful reload (keeps current connections)
sudo /usr/sbin/apachectl -k graceful
echo "Reloaded"
