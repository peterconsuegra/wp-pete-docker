#!/bin/bash
set -e

# 1) Wait for MySQL to be ready
echo "Waiting for MySQL..."
until mysqladmin --skip-ssl ping -h db --silent; do
  sleep 3
done

chown -R www-data:www-data /var/www/html /etc/apache2/sites-* 2>/dev/null || true

# 3) Full Pete install (only once)
if [ ! -f /var/www/html/.installed ]; then
  echo "#######################################"
  echo "Starting Pete Panel installation..."
  echo "#######################################"

  mkdir -p /var/www/html/wwwlog/Pete
  chown -R www-data:www-data /var/www/html/wwwlog
  rm -rf /var/www/html/Pete
  cd /var/www/html

  git clone https://github.com/peterconsuegra/pete-panel.git Pete
  cd Pete

  git fetch --tags
  latestTag=$(git describe --tags `git rev-list --tags --max-count=1`)
  git checkout $latestTag

  # Reset composer & env
  rm -f auth.json composer.json
  cp composer_original.json composer.json
  cp .env.example .env

  cat <<EOF >> .env
DB_CONNECTION=mysql
DB_HOST=db
DB_PORT=3306
DB_DATABASE=${PETE_DB_NAME}
DB_USERNAME=${PETE_DB_USER}
DB_PASSWORD=${PETE_DB_PASSWORD}
PETE_ROOT_PASS=${PETE_ROOT_PASSWORD}
APACHE_RELOAD_URL=${APACHE_RELOAD_URL}
APACHE_RELOAD_SECRET=${APACHE_RELOAD_SECRET}
APACHE_CERTBOT_URL=${APACHE_CERTBOT_URL}
PETE_DASHBOARD_URL=https://deploypete.com
PETE_DEMO=inactive
PETE_DEBUG=inactive
EOF

  # Install PHP deps & migrate
  rm -rf vendor

  mysql --protocol=TCP -h db -uroot -p"${PETE_ROOT_PASSWORD}" <<SQL
CREATE DATABASE IF NOT EXISTS \`${PETE_DB_NAME}\`
  CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

CREATE USER IF NOT EXISTS '${PETE_DB_USER}'@'%' IDENTIFIED BY '${PETE_DB_PASSWORD}';
GRANT ALL PRIVILEGES ON \`${PETE_DB_NAME}\`.* TO '${PETE_DB_USER}'@'%';
FLUSH PRIVILEGES;

USE \`${PETE_DB_NAME}\`;
CREATE TABLE IF NOT EXISTS \`options\` (
  \`id\` BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  \`option_name\` VARCHAR(191) NOT NULL UNIQUE,
  \`title\` VARCHAR(191) NULL,
  \`category\` VARCHAR(191) NULL,
  \`visible\` VARCHAR(191) NULL,
  \`option_value\` LONGTEXT NULL,
  \`option_date\` DATETIME NULL,
  \`version\` VARCHAR(50) NULL,
  \`created_at\` TIMESTAMP NULL,
  \`updated_at\` TIMESTAMP NULL,
  PRIMARY KEY (\`id\`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
SQL


  # 1) install vendor WITHOUT running composer scripts (avoids package:discover early)
  # Composer >= 2.9 blocks advisory-affected packages (Laravel 10.x is flagged);
  # disable the block if this composer supports the setting (no-op on 2.8).
  composer config -g policy.advisories.block false 2>/dev/null || true
  COMPOSER_CACHE_DIR=/dev/null composer install --ignore-platform-reqs --prefer-dist --no-dev --no-scripts

  # ensure DB + placeholder 'options' table exist before any artisan command


  # 2) app key first (so Laravel can boot)
  php artisan key:generate

  # 3) create tables BEFORE discovery; use --force in case APP_ENV=production
  php artisan migrate --force

  # 4) now it’s safe to run discovery (and any other composer scripts)
  php artisan package:discover --ansi
  # (optional but recommended)
  # config:cache is intentionally NOT run: Pete reads env() at runtime
  # (e.g. PETE_DASHBOARD_URL in PeteService), and a cached config makes
  # env() return null for .env values. Re-enable only after the app is
  # migrated to config() accessors.
  php artisan config:clear
  php artisan route:cache

  # Add general options
  php artisan addoption --option_name=os --option_value=docker
  php artisan addoption --option_name=server_status --option_value=off
  php artisan addoption --option_name=parent_version --option_value=13
  php artisan addoption --option_name=version --option_value="$latestTag"
  php artisan addoption --option_name=app_root --option_value=/var/www/html
  php artisan addoption --option_name=server_conf --option_value=/etc/apache2/sites-available
  php artisan addoption --option_name=server --option_value=apache
  php artisan addoption --option_name=server_version --option_value=24
  php artisan addoption --option_name=os_version --option_value=bionic
  php artisan addoption --option_name=os_distribution --option_value=ubuntu
  php artisan addoption --option_name=logs_route --option_value=/var/www/html/wwwlog
  php artisan addoption --option_name=os_stack --option_value=apache_mpm_prefork
  php artisan addoption --option_name=phpmyadmin_status --option_value=off

  # Create needed dirs & perms
  mkdir -p public/uploads public/export trash storage storage/logs
  touch storage/logs/laravel.log
  mkdir -p /var/www/html/wwwlog/Pete /var/www/html/wwwlog/example1
  composer dump-autoload --ignore-platform-reqs

  # Mark as installed
  chown -R www-data:www-data /var/www/html/Pete 
  rm -f /var/www/html/.installed   # www-data may have left a link there
  echo "done" > /var/www/html/.installed
  echo "#######################################"
  echo "WordPress Pete installation completed"
  echo "#######################################"

fi

# 4) Post-install setup
echo "#######################################"
echo "Launching Pete Panel..."
echo "#######################################"

# This script runs as root, and the web root and ~/.ssh belong to www-data. So everything that
# runs code from there, or writes there, runs as www-data: as root it would do what a file
# left there by a hacked site says.
as_www_data() {
  runuser -u www-data -- env HOME=/var/www "$@"
}

# SSH key (for private repos, if needed)
SSH_DIR="/var/www/.ssh"
install -d -m 700 -o www-data -g www-data "${SSH_DIR}"
chown -R www-data:www-data "${SSH_DIR}"

as_www_data sh -c '
  cd "$HOME/.ssh" || exit 1

  # Prefer ed25519; fall back to rsa if needed. Only generate if none exists.
  if [ ! -f id_ed25519.pub ] && [ ! -f id_rsa.pub ]; then
    name="www-data@$(hostname -f 2>/dev/null || hostname)"
    ssh-keygen -t ed25519 -N "" -C "$name" -f id_ed25519 >/dev/null 2>&1 ||
      ssh-keygen -t rsa -b 4096 -N "" -C "$name" -f id_rsa >/dev/null 2>&1
  fi

  # Preload known_hosts to avoid interactive prompts on first git fetch/clone
  # (add the hosts you use—Bitbucket/GitHub shown here)
  for host in github.com bitbucket.org; do
    ssh-keygen -F "$host" >/dev/null 2>&1 || ssh-keyscan -T 5 "$host" >> known_hosts 2>/dev/null
  done

  # Tighten permissions (SSH is strict)
  chmod 600 id_ed25519 id_rsa 2>/dev/null
  chmod 644 id_ed25519.pub id_rsa.pub known_hosts 2>/dev/null
  true
' || echo "Could not prepare ${SSH_DIR}"

# root uses the same keys: every docker-compose file mounts the same volume on /root/.ssh.

###############################################################################

# Turn ModSecurity on or off. Apache may still be starting; the secret goes through standard
# input because the process list shows arguments.
modsecurity() {
  printf 'X-Reload-Secret: %s\n' "${APACHE_RELOAD_SECRET}" |
    curl -s --retry 15 --retry-delay 2 --retry-connrefused -H @- "http://apache/modsecurity-status?sw=$1" ||
    echo "Could not switch ModSecurity $1: Apache did not answer"
}

#domain_template for development
cd /var/www/html/Pete
if [ "${PETE_ENVIRONMENT}" = "development" ]; then
  as_www_data php artisan addoption --option_name=domain_template --option_value=petelocal.net
  as_www_data php artisan addoption --option_name=environment --option_value=development
  modsecurity off
  as_www_data php artisan addoption --option_name=security_status --option_value=off
else
  as_www_data php artisan addoption --option_name=environment --option_value=production
  as_www_data php artisan addoption --option_name=security_status --option_value=on
  modsecurity on
fi

###############################################################################
# phpMyAdmin bootstrap (runs only once per empty pma_data volume)
###############################################################################
PMA_DIR="/usr/src/phpmyadmin"                      # shared volume mount-point
PMA_CFG_TMPL="/opt/pma-config/config.inc.php.custom"
PMA_CFG_DEST="${PMA_DIR}/config.inc.php"
PMA_VERSION="5.2.2"

if [ ! -f "${PMA_DIR}/index.php" ]; then
    echo "→ Installing phpMyAdmin ${PMA_VERSION} into ${PMA_DIR} …"
    curl -fsSL \
      "https://files.phpmyadmin.net/phpMyAdmin/${PMA_VERSION}/phpMyAdmin-${PMA_VERSION}-all-languages.tar.gz" \
      -o /tmp/pma.tar.gz
    mkdir -p "${PMA_DIR}"
    tar -xzf /tmp/pma.tar.gz --strip-components=1 -C "${PMA_DIR}"
    rm /tmp/pma.tar.gz
fi

# ---------------------------------------------------------------------------
# Copy / template the main config only if it does not exist yet
# ---------------------------------------------------------------------------
if [ ! -f "${PMA_CFG_DEST}" ] && [ -f "${PMA_CFG_TMPL}" ]; then
    echo "→ Creating phpMyAdmin config …"

    # Use the secret from .env, or generate one on the fly
    BF_SECRET=${BLOWFISH_SECRET:-$(head -c32 /dev/urandom | base64)}

    # Copy template → destination, substituting the placeholder
    sed "s#__BLOWFISH__#${BF_SECRET}#" "${PMA_CFG_TMPL}" > "${PMA_CFG_DEST}"
    chown www-data:www-data "${PMA_CFG_DEST}"
fi
###############################################################################


/usr/local/bin/install-cron.sh || true

# 5) Finally delegate to the official Apache entrypoint
exec php-fpm -F
