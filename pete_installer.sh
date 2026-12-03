#!/usr/bin/env bash

### 0. Helper: 32-char random alphanum
gen_pass() { tr -dc 'A-Za-z0-9' </dev/urandom | head -c32; }

MYSQL_ROOT_PASSWORD=$(gen_pass)
PETE_DB_PASS=$(gen_pass)
APACHE_RELOAD_SECRET=$(gen_pass)

###############################################################################
# 0.5 Detect server resources → pick the matching compose profile
#
#   Available profiles in wp-pete-docker:
#     • docker-compose.prod-4ram-2cpu.yml   (MVP tier: one or two small sites)
#     • docker-compose.prod-8ram-4cpu.yml
#     • docker-compose.prod-16ram-4cpu.yml
#     • docker-compose.prod-16ram-6cpu.yml
#     • docker-compose.prod-32ram-8cpu.yml
#
#   The selected profile is COPIED to docker-compose.yml (step 4), so every
#   later command — here, in the systemd unit, in the rerun job, and anything
#   an operator types by hand — is a plain `docker compose` with no -f flag.
#
#   Notes:
#     • RAM thresholds are BELOW nominal sizes on purpose: a "4GB" VPS
#       reports ~3.8 GiB in /proc/meminfo, an "8GB" one ~7.7 GiB, a "16GB"
#       one ~15.6 GiB, a "32GB" one ~31.3 GiB.
#     • Under 7000 MB the 8 GB profile would overrun RAM (1.5 GB MariaDB
#       buffer pool, 16 PHP workers), so those servers get 4ram-2cpu,
#       whose container caps total 3,072 MB.
#     • CPU is a hard constraint: a profile whose per-container `cpus`
#       exceeds the host's cores makes Docker refuse to start it, so on
#       a RAM/CPU mismatch we fall back to the profile both fit.
###############################################################################
MEM_MB=$(awk '/^MemTotal:/ {printf "%d", $2/1024}' /proc/meminfo)
CPUS=$(nproc)

if   [ "$MEM_MB" -ge 24576 ] && [ "$CPUS" -ge 8 ]; then
  PROFILE="32ram-8cpu"
elif [ "$MEM_MB" -ge 12288 ] && [ "$CPUS" -ge 6 ]; then
  PROFILE="16ram-6cpu"
elif [ "$MEM_MB" -ge 12288 ] && [ "$CPUS" -ge 4 ]; then
  PROFILE="16ram-4cpu"
elif [ "$MEM_MB" -ge 7000 ] && [ "$CPUS" -ge 2 ]; then
  PROFILE="8ram-4cpu"
else
  PROFILE="4ram-2cpu"
fi

# Source profile that will be copied to docker-compose.yml
COMPOSE_SRC="docker-compose.prod-${PROFILE}.yml"

echo "→ Detected resources : ${MEM_MB} MB RAM, ${CPUS} vCPU"
echo "→ Selected profile   : ${PROFILE}  (${COMPOSE_SRC})"

if [ "$MEM_MB" -lt 3500 ] || [ "$CPUS" -lt 2 ]; then
  echo "⚠ WARNING: server is below the minimum supported size (4GB RAM / 2 vCPU)."
  echo "  Proceeding with the smallest profile (${PROFILE}), but expect degraded performance."
elif [ "$PROFILE" = "4ram-2cpu" ]; then
  echo "→ 4 GB tier (MVP): sized for one or two small sites. Use 8 GB / 4 vCPU or more for stores."
fi

### 1. Base OS packages (non-interactive)
apt update -yq && \
apt install -yq ca-certificates curl gnupg git

### 2. Docker repo + engine
install -m0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg |
  gpg --dearmor -o /etc/apt/keyrings/docker.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] \
https://download.docker.com/linux/ubuntu $(lsb_release -cs) stable" \
  > /etc/apt/sources.list.d/docker.list

apt update -yq && \
apt install -yq docker-ce docker-ce-cli containerd.io \
               docker-buildx-plugin docker-compose-plugin
usermod -aG docker "$SUDO_USER"
docker version && docker compose version

### 3. Clone WordPress Pete stack
install -d -m 0755 /opt && cd /opt
git clone https://github.com/peterconsuegra/wp-pete-docker.git pete-panel
cd pete-panel

###############################################################################
# 4. Materialize the selected profile as docker-compose.yml
#
#    From here on the tier lives in exactly one place: the contents of
#    docker-compose.yml. Nothing downstream has to remember which profile
#    was chosen, and `docker compose <anything>` run by hand in
#    /opt/pete-panel always targets the right stack.
#
#    docker-compose.yml is git-ignored precisely because it is generated
#    here, so `git pull` upgrades never conflict with it.
###############################################################################

# Confirm the selected profile exists in the repo (fallback if not)
if [ ! -f "$COMPOSE_SRC" ]; then
  echo "⚠ ${COMPOSE_SRC} not found in the repo — falling back to docker-compose.prod-16ram-4cpu.yml"
  PROFILE="16ram-4cpu"
  COMPOSE_SRC="docker-compose.prod-${PROFILE}.yml"
fi

# Never silently discard an existing stack definition (hand-tuned limits,
# leftover from an older install, or a stray file shipped by the repo).
if [ -f docker-compose.yml ]; then
  COMPOSE_BACKUP="docker-compose.yml.bak.$(date +%Y%m%d%H%M%S)"
  cp docker-compose.yml "$COMPOSE_BACKUP"
  echo "→ Existing docker-compose.yml saved as ${COMPOSE_BACKUP}"
fi

cp "$COMPOSE_SRC" docker-compose.yml

# Record where docker-compose.yml came from (diagnostics + upgrades)
echo "$COMPOSE_SRC" > /opt/pete-panel/.compose_profile

echo "→ Active stack file  : docker-compose.yml (copied from ${COMPOSE_SRC})"

### 5. Prepare .env with secure credentials
cp .env.example.production .env
sed -i "s/^MYSQL_ROOT_PASSWORD=.*/MYSQL_ROOT_PASSWORD=${MYSQL_ROOT_PASSWORD}/" .env
sed -i "s/^PETE_DB_PASS=.*/PETE_DB_PASS=${PETE_DB_PASS}/"               .env
sed -i "s/^APACHE_RELOAD_SECRET=.*/APACHE_RELOAD_SECRET=${APACHE_RELOAD_SECRET}/" .env

### 6. Start the stack
docker compose pull
docker compose build
docker compose up -d

###############################################################################
# 6.1 Schedule a one-time rerun in 30 minutes (ensures limits are applied)
#     Uses 'atd' for a clean one-shot job. Idempotent via .rerun_scheduled.
#     The rerun operates on /opt/pete-panel/docker-compose.yml, i.e. exactly
#     the stack this installer materialized above.
###############################################################################
apt-get install -yq at >/dev/null 2>&1 || true
systemctl enable --now atd >/dev/null 2>&1 || true

STAMP="/opt/pete-panel/.rerun_scheduled"
RERUN_LOG="/var/log/pete-panel-rerun.log"
RERUN_SCRIPT="/opt/pete-panel/rerun_once.sh"

if [ ! -f "$STAMP" ]; then
  cat > "$RERUN_SCRIPT" <<'EOSH'
#!/usr/bin/env bash
set -euo pipefail

cd /opt/pete-panel

# The stack definition is docker-compose.yml, written at install time from
# the detected server profile (see /opt/pete-panel/.compose_profile).
if [ ! -f docker-compose.yml ]; then
  echo "[$(date -Iseconds)] Rerun aborted: /opt/pete-panel/docker-compose.yml is missing" \
    >> /var/log/pete-panel-rerun.log
  exit 1
fi

{
  echo "[$(date -Iseconds)] Rerun start (profile: $(cat /opt/pete-panel/.compose_profile 2>/dev/null || echo unknown))"
  /usr/bin/docker compose down || true
  /usr/bin/docker compose pull
  /usr/bin/docker compose build
  /usr/bin/docker compose up -d --force-recreate --remove-orphans
  echo "[$(date -Iseconds)] Rerun done"
} >> /var/log/pete-panel-rerun.log 2>&1

# Mark as completed so we never reschedule
touch /opt/pete-panel/.rerun_done || true
EOSH

  chmod +x "$RERUN_SCRIPT"
  install -d -m 0755 /var/log 2>/dev/null || true
  : > "$RERUN_LOG" || true

  # Schedule exactly once, 30 minutes from now
  echo "$RERUN_SCRIPT" | at now + 30 minutes >/dev/null 2>&1

  touch "$STAMP"
  echo "→ One-time Docker Compose re-run scheduled in 30 minutes via 'atd'."
  echo "  • Script : $RERUN_SCRIPT"
  echo "  • Log    : $RERUN_LOG"
fi
###############################################################################

### 7. Optional systemd service
#    The unit ships pointing at docker-compose.yml already; only the
#    human-readable description is stamped with the detected profile.
sed -e "s|^Description=.*|Description=Pete Panel - Docker Compose stack (profile: ${PROFILE})|" \
    pete-panel.service > /etc/systemd/system/pete-panel.service
systemctl daemon-reload
systemctl enable --now pete-panel.service

### 8. Show the generated secrets
echo -e "\n… Pete Panel is up.  Save these credentials:"
echo "   Profile in use: ${PROFILE} (docker-compose.yml ← ${COMPOSE_SRC})"
grep -E '^(MYSQL_ROOT_PASSWORD|PETE_DB_PASS|APACHE_RELOAD_SECRET)=' .env
echo

# tail logs for convenience (Ctrl-C to exit)
docker compose logs -f
