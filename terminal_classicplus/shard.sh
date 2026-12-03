#!/bin/bash
# Starts, stops and shows the Classic+ shard (pipeline/shard_live) with servdash_cli: one dashboard per shard,
# the unifier first, then the mainland once the unifier's services are up.
#   shard.sh start | stop | status | join [unifier|mainland]
# servdash_cli is built from the checkout (code/tool/servdash_cli, cargo build --release). The services are found
# on the PATH (build_server/bin). Dashboards keep running after logout: the user lingers (loginctl enable-linger).
set -euo pipefail
ROOT=/home/ryzom/ryzomcore
SL=$ROOT/pipeline/shard_live
SERVDASH=$ROOT/code/tool/servdash_cli/target/release/servdash_cli
export PATH="$ROOT/build_server/bin:$PATH"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
SHARDS="unifier mainland"
SELF=$(readlink -f "$0")
cd "$SL"

[ -x "$SERVDASH" ] || { echo "servdash_cli is not built: cd $ROOT/code/tool/servdash_cli && cargo build --release" >&2; exit 1; }
[ -d "$XDG_RUNTIME_DIR" ] || { echo "$XDG_RUNTIME_DIR is missing: sudo loginctl enable-linger $(id -un)" >&2; exit 1; }

# (the whole list first: grep -q in a pipe would cut it short, and with pipefail that reads as "not running")
running() { local list; list=$("$SERVDASH" --list 2>/dev/null || true); grep -q "/start_$1.ini\$" <<< "$list"; }

# waits until every process of the dashboard is Ready (--status: title line, then "<name> <state> <title>")
wait_ready() {
	local shard=$1 i
	for i in $(seq 1 150); do
		if "$SERVDASH" --status "start_$shard.ini" 2>/dev/null | awk 'NR > 1 && NF > 0 && $2 != "Ready" { bad = 1 } END { exit bad }'; then
			return 0
		fi
		sleep 2
	done
	echo "$shard is not ready after 5 minutes:" >&2
	"$SERVDASH" --status "start_$shard.ini" | awk 'NR > 1 && $2 != "Ready"' >&2
	return 1
}

case "${1:-status}" in
	start)
		for shard in $SHARDS; do
			if running "$shard"; then echo "$shard: already running"; continue; fi
			echo "$shard: starting"
			"$SERVDASH" -d "start_$shard.ini"
			wait_ready "$shard"
		done
		"$SELF" status
		;;
	stop)
		for shard in mainland unifier; do
			if running "$shard"; then echo "$shard: stopping"; "$SERVDASH" --shutdown "start_$shard.ini"; fi
		done
		;;
	status)
		for shard in $SHARDS; do
			echo "== $shard"
			if running "$shard"; then "$SERVDASH" --status "start_$shard.ini"; else echo "not running"; fi
		done
		;;
	join)
		exec "$SERVDASH" -a "start_${2:-mainland}.ini"
		;;
	*)
		echo "usage: $0 start | stop | status | join [unifier|mainland]" >&2
		exit 2
		;;
esac
