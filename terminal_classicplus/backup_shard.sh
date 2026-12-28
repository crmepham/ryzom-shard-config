#!/bin/bash
# Nightly backup of the Classic+ shard on this machine, into ~/backups/classicplus/<date>/.
#
# What is in a backup:
#   db.sql.gz      the databases nel, nel_tool, ring_prod (accounts, shards, Ring) and the web's tables in them
#   saves.tar.gz   the character, guild and outpost saves of the backup service and the logger service
#                  (shard_live/save_shard*, incremental_backup, backup_lgs) and the mail and forum (shard_live/www,
#                  a link to /srv/classicplus-www)
#   signups.csv    the sign-ups of the splash site
# The characters themselves are files in save_shard_bs, not rows in MariaDB: a database dump alone does not keep them.
#
# Kept: every day for 14 days, then the Sunday backups for 8 weeks. The general server pulls the folder each night
# with a read-only key (see pull_backups_general.sh), so a copy lives off this machine.
#
#   backup_shard.sh                 make a backup now
#   backup_shard.sh --install-cron  add the nightly run (03:30) to this user's crontab (safe to rerun)
#
# Restore: stop the shard (shard.sh stop), unpack saves.tar.gz in shard_live except www (`--exclude=www`), unpack
# www into /srv (`tar -xzf saves.tar.gz --strip-components=1 -C /srv/classicplus-www www`, then rerun
# web/deploy_web.sh for its owner and ACLs), `gunzip -c db.sql.gz | sudo mariadb`, start the shard.
set -euo pipefail
ROOT=/home/ryzom/ryzomcore
SL=$ROOT/pipeline/shard_live
DEST=$HOME/backups/classicplus
DATABASES="nel nel_tool ring_prod"
SELF=$(readlink -f "$0")

if [ "${1:-}" = "--install-cron" ]; then
	line="30 3 * * * $SELF >> $HOME/backups/backup_shard.log 2>&1"
	mkdir -p "$HOME/backups"
	( crontab -l 2>/dev/null | grep -v -F "$SELF" || true; echo "$line" ) | crontab -
	crontab -l | grep -F "$SELF"
	exit 0
fi

day=$(date +%Y-%m-%d)
out=$DEST/$day
tmp=$DEST/.partial-$day
rm -rf "$tmp"
mkdir -p "$tmp"
chmod 700 "$DEST"

echo "== $(date -Is) backup to $out"

# --single-transaction: a consistent dump of the InnoDB tables without locking the services out
sudo mariadb-dump --single-transaction --routines --events --databases $DATABASES | gzip -9 > "$tmp/db.sql.gz"

# The shard keeps running: a save that is being written while tar reads it can be caught half-written. The other
# saves are whole, and the next night's backup has that one whole.
dirs=()
for d in save_shard save_shard_bs save_shard_lgs incremental_backup backup_lgs www; do
	[ -e "$SL/$d" ] && dirs+=("$d")
done
# --dereference: www is a link to /srv/classicplus-www (web/deploy_web.sh); keep its contents, not the link
# tar ends with 1 when a file changed or went away while it was read, which is normal here: go on, the archive is
# checked below. Anything higher is a real failure.
rc=0
tar -C "$SL" --dereference -czf "$tmp/saves.tar.gz" "${dirs[@]}" || rc=$?
if [ "$rc" -gt 1 ]; then
	echo "tar failed ($rc)"
	exit "$rc"
fi

if sudo test -f /var/lib/classicplus/signups.csv; then
	sudo cat /var/lib/classicplus/signups.csv > "$tmp/signups.csv"
fi

# Check what was written before it replaces anything
gzip -t "$tmp/db.sql.gz"
# grep -c, not -q: -q stops at the match, gunzip then ends on a broken pipe now and then and pipefail stops the backup
gunzip -c "$tmp/db.sql.gz" | grep -c "^CREATE DATABASE.*\`ring_prod\`" > /dev/null
chars=$(tar -tzf "$tmp/saves.tar.gz" | grep -c "^save_shard_bs/characters/.*_pdr\.bin$")
echo "$chars character files"
(cd "$tmp" && sha256sum -- * > SHA256SUMS)

rm -rf "$out"
mv "$tmp" "$out"
chmod -R go-rwx "$out"
du -sh "$out"

# Keep 14 days, and Sunday backups for 8 weeks
for b in "$DEST"/20??-??-??; do
	[ -d "$b" ] || continue
	d=$(basename "$b")
	age=$(( ( $(date -d "$day" +%s) - $(date -d "$d" +%s) ) / 86400 ))
	if [ "$age" -gt 56 ] || { [ "$age" -gt 14 ] && [ "$(date -d "$d" +%u)" != 7 ]; }; then
		rm -rf "$b"
		echo "removed $d"
	fi
done
echo "== done"
