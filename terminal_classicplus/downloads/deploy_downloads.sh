#!/bin/bash
# Serves the Classic+ downloads (/download/) and client patches (/patch/) on https://ryzom.mepham.uk behind
# one shared basic-auth login, read from ~/.ryzom_secrets/classicplus_download ("user:password", one line).
# Files live in /srv/classicplus-dl/{download,patch}, owned by ryzom so they can be uploaded with rsync as ryzom.
# Changing the password means rebuilding the installer and updating the nel.domain patch URLs.
# Safe to rerun.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
SECRET=$HOME/.ryzom_secrets/classicplus_download
DST=/srv/classicplus-dl
HTPASSWD=/etc/nginx/classicplus-downloads.htpasswd
SITE=https://ryzom.mepham.uk

[ -s "$SECRET" ] || { echo "missing $SECRET (user:password)" >&2; exit 1; }
IFS=: read -r DL_USER DL_PASS < "$SECRET"
[ -n "$DL_USER" ] && [ -n "$DL_PASS" ] || { echo "$SECRET must be user:password" >&2; exit 1; }

echo "== folders"
sudo mkdir -p "$DST/download" "$DST/patch"
sudo chown ryzom:ryzom "$DST" "$DST/download" "$DST/patch"
sudo chmod 755 "$DST" "$DST/download" "$DST/patch"

echo "== htpasswd"
HASH=$(printf '%s' "$DL_PASS" | openssl passwd -apr1 -stdin)
printf '%s:%s\n' "$DL_USER" "$HASH" | sudo tee "$HTPASSWD" >/dev/null
sudo chown root:www-data "$HTPASSWD"
sudo chmod 640 "$HTPASSWD"

echo "== nginx"
sudo install -m 644 "$HERE/nginx_downloads.conf" /etc/nginx/snippets/ryzomweb-public-downloads.conf
sudo nginx -t
sudo systemctl reload nginx
sleep 1

echo "== check"
PROBE=$DST/download/probe.txt
echo ok > "$PROBE"
echo ok > "$DST/download/.probe"
code() { curl -s -o /dev/null -w "%{http_code}" "$@"; }
echo "no login:   $(code "$SITE/download/probe.txt") (want 401)"
echo "wrong pass: $(code -u "$DL_USER:wrong" "$SITE/download/probe.txt") (want 401)"
echo "login:      $(code -u "$DL_USER:$DL_PASS" "$SITE/download/probe.txt") (want 200)"
echo "dotfile:    $(code -u "$DL_USER:$DL_PASS" "$SITE/download/.probe") (want 404)"
echo "listing:    $(code -u "$DL_USER:$DL_PASS" "$SITE/patch/") (want 403)"
echo "site still: $(code "$SITE/") (want 200)"
unlink "$PROBE"
unlink "$DST/download/.probe"
