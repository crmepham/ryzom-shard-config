#!/bin/bash
# Deploys the game web (code/web of the checkout) to /srv/ryzomweb and serves it: the whole of it on
# 127.0.0.1:9042 for the services, and the player pages (login, account, webig, ring) on https://ryzom.mepham.uk
# through the splash site's server, which includes snippets/ryzomweb-public*.conf.
# PHP runs as the system user ryzomweb, never as ryzom (which has sudo). Run setup_database.sh once before the
# first deploy: its install writes config.php into the checkout, and this moves it here. Safe to rerun.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=/home/ryzom/ryzomcore
SRC=$ROOT/code/web
DST=/srv/ryzomweb
PHP_VERSION=8.3
# the files the installer writes into public_php, kept across deploys
STATE="config.php config_user.php is_installed db_version_lib db_version_ring db_version_shard db_version_tool db_version_web role_service role_support role_admin role_domain"
WRITABLE="admin/graphs_output admin/templates/default_c"

echo "== user ryzomweb"
id ryzomweb >/dev/null 2>&1 || sudo useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin ryzomweb

echo "== copy the web to $DST"
sudo mkdir -p "$DST/public_php" "$DST/private_php" "$DST/logs"
for f in $STATE; do
	if [ -f "$SRC/public_php/$f" ] && [ ! -f "$DST/public_php/$f" ]; then
		sudo cp "$SRC/public_php/$f" "$DST/public_php/$f"
	fi
done
[ -f "$DST/public_php/config.php" ] || { echo "no config.php: run setup_database.sh first" >&2; exit 1; }
EXCLUDES=()
for f in $STATE; do EXCLUDES+=(--exclude="/$f"); done
for d in $WRITABLE; do EXCLUDES+=(--exclude="/$d/"); done
sudo rsync -a --delete --chown=root:root "${EXCLUDES[@]}" "$SRC/public_php/" "$DST/public_php/"
sudo rsync -a --delete --chown=root:root --exclude=/setup_install_key.txt "$SRC/private_php/" "$DST/private_php/"

echo "== paths and permissions"
sudo sed -i -e "s#$SRC/#$DST/#g" "$DST/public_php/config.php"
sudo chmod -R u=rwX,go=rX "$DST/public_php" "$DST/private_php"
for f in config.php config_user.php; do
	[ -f "$DST/public_php/$f" ] && sudo chown root:ryzomweb "$DST/public_php/$f" && sudo chmod 640 "$DST/public_php/$f"
done
for d in $WRITABLE logs tickets; do
	case "$d" in logs|tickets) p="$DST/$d" ;; *) p="$DST/public_php/$d" ;; esac
	sudo mkdir -p "$p" && sudo chown ryzomweb:ryzomweb "$p" && sudo chmod 750 "$p"
done

echo "== mail and forum folder, shared with the mail_forum_service"
# The service (user ryzom) writes the mail and forum of each player under shard_live/www; the webig pages (user
# ryzomweb) read them and drop mail sent from the web into its incoming folder. /home/ryzom is closed to ryzomweb,
# so the folder lives in /srv/classicplus-www and shard_live/www links to it (the service's "../www" resolves
# through the link). Default ACLs give both users read and write on everything created inside, whatever the
# creator's umask.
WWW=/srv/classicplus-www
SHARD_WWW=$ROOT/pipeline/shard_live/www
command -v setfacl >/dev/null || sudo apt-get install -y -qq acl
sudo mkdir -p "$WWW"
if [ -d "$SHARD_WWW" ] && [ ! -L "$SHARD_WWW" ]; then
	# first run: copy what the service has written, switch to the link, then copy again anything written meanwhile
	sudo rsync -a "$SHARD_WWW/" "$WWW/"
	mv "$SHARD_WWW" "$SHARD_WWW.moved"
	ln -s "$WWW" "$SHARD_WWW"
	sudo rsync -a "$SHARD_WWW.moved/" "$WWW/"
	echo "the old folder is kept as $SHARD_WWW.moved: delete it once the mail works"
fi
[ -L "$SHARD_WWW" ] || ln -s "$WWW" "$SHARD_WWW"
sudo mkdir -p "$WWW/incoming"
sudo chown -R ryzom:ryzomweb "$WWW"
sudo chmod 2770 "$WWW"
sudo setfacl -R -m u:ryzom:rwX,u:ryzomweb:rwX,g::rwX,o::- "$WWW"
sudo setfacl -R -d -m u:ryzom:rwX,u:ryzomweb:rwX,g::rwX,o::- "$WWW"
sudo sed -i -E "s#^\\\$USERS_DIR = .*#\$USERS_DIR = '$WWW';#" "$DST/public_php/config.php"
sudo grep -qF "\$USERS_DIR = '$WWW';" "$DST/public_php/config.php" || { echo "config.php: USERS_DIR is not $WWW" >&2; exit 1; }

echo "== php-fpm pool"
sudo install -m 644 "$HERE/php_pool.conf" /etc/php/$PHP_VERSION/fpm/pool.d/ryzomweb.conf
sudo php-fpm$PHP_VERSION -t 2>&1 | tail -1
sudo systemctl reload php$PHP_VERSION-fpm
for i in 1 2 3 4 5; do [ -S /run/php/ryzomweb.sock ] && break; sleep 1; done
[ -S /run/php/ryzomweb.sock ] || { echo "php-fpm did not open /run/php/ryzomweb.sock" >&2; exit 1; }

echo "== nginx"
sudo install -m 644 "$HERE/nginx_http.conf" /etc/nginx/conf.d/ryzomweb.conf
sudo install -m 644 "$HERE/nginx_php.conf" /etc/nginx/snippets/ryzomweb-php.conf
sudo install -m 644 "$HERE/nginx_public.conf" /etc/nginx/snippets/ryzomweb-public.conf
sudo install -m 644 "$HERE/nginx_internal.conf" /etc/nginx/sites-available/ryzomweb
sudo ln -sf /etc/nginx/sites-available/ryzomweb /etc/nginx/sites-enabled/ryzomweb
sudo nginx -t
sudo systemctl reload nginx
grep -q "ryzomweb-public" /etc/nginx/sites-enabled/classicplus \
	|| echo "NOTE: the splash site's server does not include snippets/ryzomweb-public*.conf yet: the player pages are not public"

echo "== check"
curl -s -o /dev/null -w "internal /login/r2_login.php: %{http_code}\n" http://localhost:9042/login/r2_login.php
curl -s -o /dev/null -w "internal /admin/: %{http_code}\n" http://localhost:9042/admin/
