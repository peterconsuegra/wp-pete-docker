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

# graceful reload (keeps current connections). A config with a syntax error
# is not loaded (Apache keeps the running config): say so, so that Pete Panel
# reports the failure and can undo the change that caused it (stack 1.3).
if sudo /usr/sbin/apachectl -k graceful >/dev/null 2>&1; then
  echo "Reloaded"
else
  echo "Reload failed: Apache rejected the new configuration (apachectl configtest)"
fi
