# wp-pete-docker

The Docker stack (PHP-FPM, Apache with ModSecurity, MariaDB, Redis) that runs
[Pete Panel](https://github.com/peterconsuegra/pete-panel) and the sites it manages, on a Mac for development and on
Ubuntu servers in production. It also holds the Claude Code skills in `.claude/skills/`.

## Rules

1. **No production writes without the owner's approval.** `.claude/hooks/remote_writes.py` stops `ssh`, `scp`, `sftp` and `rsync`
   commands that are not plain reads. If it asks or refuses, show the owner the command; never look for a way around it.
2. **`master` is a release.** New installs clone it, so a push ships at once. Work on a branch and ask before you push.
3. **`www-data` has no root.** Every site's PHP runs as `www-data`, so whatever it can run with sudo, or edit and root runs
   later, gives a hacked site the whole container. The one sudo rule is `/usr/local/sbin/pete-modsec-log`. Files that root runs belong to
   root; at start-up, work inside `/var/www` goes through `as_www_data`.
4. The panel's files stay owned by `www-data`: the panel updates itself with `git checkout`.
5. **No shell commands built from strings**, and no secret in an argument or in the container log. Apache's CGIs check
   `X-Reload-Secret` before anything else.
6. Never run `php artisan config:cache` in Pete Panel: it reads `env()` while it runs.
7. No personal paths, server addresses or customer names in what is committed: this repository is public.

## Architecture

- `php/Dockerfile`, `php/pete_install.sh`: the PHP image and its start-up script (runs as root on every start: installs the
  panel the first time, then applies settings, cron and starts PHP-FPM). `php/install-cron.sh` accepts only `www-data` jobs from the web root.
- `apache/`: vhosts, ModSecurity rules and `cgi/`, the small endpoints the panel calls at `http://apache/…` (reload, certificates, switches).
- `apache/STACK_VERSION`: raise it when servers must rebuild. The panel compares it with its `DockerStack::REQUIRED_VERSION` and
  shows the administrator the update command.
- `docker-compose-dev.yml` for the Mac; `docker-compose.prod-<RAM>-<CPU>.yml` for servers, with matching folders of settings
  in `php/`, `apache/` and `db/`. `pete_installer.sh` picks one and copies it to `docker-compose.yml` (generated, ignored by Git).

## Tests

```bash
python3 .claude/hooks/test_remote_writes.py
docker run --rm -v "$PWD:/mnt:ro" -w /mnt koalaman/shellcheck:stable -S error php/*.sh php/pete-modsec-log apache/*.sh pete_installer.sh
```

There is no automatic test of the images. Before a release, build them as a separate Compose project
(`docker compose -p some-test-name …`, other ports, its own `.env`) and check: a new install; an update of an installed stack; create,
clone, back up, restore, export, import and delete a site; the firewall, phpMyAdmin and server-status switches; the
firewall report; the panel's own update. Never test in the project that runs real sites.

## How a release reaches servers

1. The panel tag first, if both change: a panel must keep working on the previous stack.
2. Raise `apache/STACK_VERSION`, merge to `master`, push (new installs have it from then on).
3. Existing servers change only when someone runs the update command that the panel shows. It rebuilds images and restarts
   PHP and Apache, so sites are down for a moment, and files added by hand inside a container (for example in `/etc/cron.d`) are lost:
   put jobs in `cronjob.txt` instead.
