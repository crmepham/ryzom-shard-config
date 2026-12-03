#!/bin/bash
# MariaDB for the Classic+ prod domain on this machine: the users, the databases (nel, nel_tool, ring_prod)
# through the web installer (setup_cli.php, production mode), and the rows of the prod domain and its shards.
# Run configure_linux_shard.sh first: it makes the password of the shard user. Safe to rerun.
#
# Users (localhost only, MariaDB listens on 127.0.0.1):
#   ryzomweb  the web pages and the installer: all privileges on the three databases
#   shard     the services: SELECT, INSERT, UPDATE, DELETE on the three databases, no FILE
# Passwords: ~/.ryzom_secrets (mysql_ryzomweb, web_setup, web_admin) and shard_live/rc_mysql_password.txt
set -euo pipefail
ROOT=/home/ryzom/ryzomcore
SL=$ROOT/pipeline/shard_live
WEB=$ROOT/code/web/public_php
SECRETS=$HOME/.ryzom_secrets
PUBLIC_HOST=ryzom.mepham.uk
DATABASES="nel nel_tool ring_prod"

mkdir -p "$SECRETS" && chmod 700 "$SECRETS"
secret() { [ -s "$1" ] || (umask 077; openssl rand -base64 24 | tr -d '/+=\n' > "$1"); cat "$1"; }
[ -s "$SL/rc_mysql_password.txt" ] || { echo "run configure_linux_shard.sh first" >&2; exit 1; }
SHARD_PW=$(cat "$SL/rc_mysql_password.txt")
WEB_PW=$(secret "$SECRETS/mysql_ryzomweb")
SETUP_PW=$(secret "$SECRETS/web_setup")
ADMIN_PW=$(secret "$SECRETS/web_admin")

echo "== MariaDB listens on localhost only"
sudo mariadb -N -e "SELECT @@bind_address, @@port"
[ "$(sudo mariadb -N -e 'SELECT @@bind_address')" = "127.0.0.1" ] || { echo "MariaDB must bind 127.0.0.1" >&2; exit 1; }

echo "== users and grants"
{
	echo "DROP DATABASE IF EXISTS test;"
	echo "DELETE FROM mysql.global_priv WHERE User='';"
	echo "CREATE USER IF NOT EXISTS 'ryzomweb'@'localhost' IDENTIFIED BY '$WEB_PW';"
	echo "ALTER USER 'ryzomweb'@'localhost' IDENTIFIED BY '$WEB_PW';"
	echo "CREATE USER IF NOT EXISTS 'shard'@'localhost' IDENTIFIED BY '$SHARD_PW';"
	echo "ALTER USER 'shard'@'localhost' IDENTIFIED BY '$SHARD_PW';"
	for db in $DATABASES; do
		echo "GRANT ALL PRIVILEGES ON \`$db\`.* TO 'ryzomweb'@'localhost';"
		echo "GRANT SELECT, INSERT, UPDATE, DELETE ON \`$db\`.* TO 'shard'@'localhost';"
	done
	echo "FLUSH PRIVILEGES;"
} | sudo mariadb

echo "== databases and tables (web installer)"
if [ -f /srv/ryzomweb/public_php/config.php ]; then
	# deployed by web/deploy_web.sh: upgrade the deployed copy, which holds the installation state
	echo "web already installed and deployed, upgrading"
	cd /srv/ryzomweb/public_php
	sudo php setup/setup_cli.php upgrade   # it writes the db_version files, which root owns there
elif [ -f "$WEB/config.php" ]; then
	echo "web already installed, upgrading"
	cd "$WEB"
	php setup/setup_cli.php upgrade
else
	cd "$WEB"
	php setup/setup_cli.php install \
		--sql-host=localhost --sql-port=3306 --sql-user=ryzomweb --sql-pass="$WEB_PW" \
		--nel-db=nel --tool-db=nel_tool --domain-name=prod --domain-db=ring_prod \
		--users-dir="$SL/www" --setup-password="$SETUP_PW" --admin-user=admin --admin-pass="$ADMIN_PW"
fi

echo "== prod domain and shards"
if [ "$(sudo mariadb -N -e 'SELECT COUNT(*) FROM nel.domain WHERE domain_id = 60')" = "0" ]; then
	{
		cat <<EOF
-- The service ports are on 127.0.0.1 (BindAddress); the clients get the public host
USE nel;
INSERT INTO domain (domain_id, domain_name, status, patch_version, backup_patch_url, patch_urls, login_address, session_manager_address, ring_db_name, web_host, web_host_php, description)
	VALUES (60, 'prod', 'ds_open', 1, NULL, NULL, '127.0.0.1:46693', '127.0.0.1:46694', 'ring_prod', '$PUBLIC_HOST', '$PUBLIC_HOST', 'Classic+');
INSERT INTO shard (ShardId, domain_id, WsAddr, Name, State, MOTD) VALUES (601, 60, '$PUBLIC_HOST', 'Classic+', 'ds_open', '');

USE ring_prod;
INSERT INTO sessions (session_id, session_type, title, description) VALUES (601, 'st_mainland', 'Classic+', '');
INSERT INTO shard (shard_id, RequiredState, MOTD) VALUES (601, 'ds_open', '');

USE nel_tool;
INSERT INTO neltool_domains (domain_id, domain_name, domain_as_host, domain_as_port, domain_rrd_path, domain_las_admin_path, domain_las_local_path, domain_application, domain_sql_string, domain_hd_check, domain_mfs_web, domain_cs_sql_string)
	VALUES (60, 'prod', '127.0.0.1', '46699', '$SL/rrd_graphs', '', '', 'prod', 'mysql://ryzomweb:$WEB_PW@localhost:3306/ring_prod', 0, NULL, NULL);
INSERT INTO neltool_shards (shard_id, shard_name, shard_as_id, shard_domain_id, shard_lang, shard_restart) VALUES (600, 'Unifier', 'unifier', 60, 'en', 0);
INSERT INTO neltool_shards (shard_id, shard_name, shard_as_id, shard_domain_id, shard_lang, shard_restart) VALUES (601, 'Classic+', 'mainland', 60, 'en', 0);
EOF
		for g in 1 2 3 4 5 6 7 8 9; do
			echo "INSERT INTO neltool_group_domains (group_domain_group_id, group_domain_domain_id) VALUES ($g, 60);"
			for s in 600 601; do
				echo "INSERT INTO neltool_group_shards (group_shard_group_id, group_shard_shard_id, group_shard_domain_id) VALUES ($g, $s, 60);"
			done
		done
		echo "UPDATE neltool_groups SET group_default_domain_id = 60, group_default_shard_id = 601;"
	} | sudo mariadb
else
	echo "prod domain already present"
fi

echo "== check as the shard user"
mariadb -u shard -p"$SHARD_PW" -N -e "SELECT domain_id, domain_name, status, login_address, ring_db_name FROM nel.domain; SELECT ShardId, Name, State FROM nel.shard; SELECT shard_id, RequiredState FROM ring_prod.shard;"
