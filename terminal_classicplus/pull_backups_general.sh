#!/bin/bash
# Runs on the general server (mepham.uk): copies the Classic+ shard backups from the VPS (backup_shard.sh) to
# ~/backups/classicplus here, so a copy lives off the VPS.
#
# The key ~/.ssh/classicplus_backup can only read ~/backups/classicplus on the VPS: its line in the VPS's
# authorized_keys is   restrict,command="/usr/bin/rrsync -ro /home/ryzom/backups/classicplus" ssh-ed25519 ...
# Nothing is deleted here when the VPS deletes it (a wiped VPS does not wipe this copy); this side keeps 60 days.
#
#   pull_backups_general.sh                 pull now
#   pull_backups_general.sh --install-cron  add the nightly pull (04:30) to this user's crontab (safe to rerun)
set -euo pipefail
DEST=$HOME/backups/classicplus
KEY=$HOME/.ssh/classicplus_backup
VPS=ryzom@ryzom.mepham.uk
SELF=$(readlink -f "$0")

if [ "${1:-}" = "--install-cron" ]; then
	line="30 4 * * * $SELF >> $HOME/backups/pull_classicplus.log 2>&1"
	mkdir -p "$HOME/backups"
	( crontab -l 2>/dev/null | grep -v -F "$SELF" || true; echo "$line" ) | crontab -
	crontab -l | grep -F "$SELF"
	exit 0
fi

mkdir -p "$DEST"
chmod 700 "$DEST"
echo "== $(date -Is) pull"
# With rrsync the remote path is relative to the folder the key may read
rsync -a --exclude '.partial-*' -e "ssh -i $KEY -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=accept-new" "$VPS:" "$DEST/"
find "$DEST" -mindepth 1 -maxdepth 1 -type d -name '20??-??-??' -mtime +60 -exec rm -rf {} + -print
ls "$DEST" | tail -3
echo "== done"
