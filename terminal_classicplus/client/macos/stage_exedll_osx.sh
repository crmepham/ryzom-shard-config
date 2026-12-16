#!/bin/bash
# Stages the files of the main_exedll_osx patch category from the CI build of the macOS client. Run from Git Bash on Windows
# (gh is installed there); make_patch.ps1 does it before the patch is generated.
#
#   stage_exedll_osx.sh <code commit sha>
#
# The workflow classicplus-macos.yml on crmepham/ryzomcore builds the universal app on every push to shard/merge-core4. This
# finds the successful run for exactly that commit (waits for one that is still running), downloads its artifact
# classicplus-macos-universal and writes pipeline/install/exedll_osx/:
#   ryzom_client          the universal client, ad-hoc signed on its own
#   ryzom_client.version  "<commit epoch> <short sha>"; the app runs the patched copy only when its epoch is not older than its own
#   client_default.cfg    the Classic+ cfg (pipeline/cfg_override)
# BnpMake packs that folder into exedll_osx.bnp (category main_exedll_osx, unpacked into <profile>/osx/). The app archive of the
# run is kept in pipeline/client_patch/macos/ (not served: only patch/ is uploaded) for macos/package_macos.sh.
set -euo pipefail

ROOT=/e/ryzomcore_next
REPO=crmepham/ryzomcore
WF=classicplus-macos.yml
ART=classicplus-macos-universal
CFG="$ROOT/pipeline/cfg_override/client_default.cfg"
DEST="$ROOT/pipeline/install/exedll_osx"
KEEP="$ROOT/pipeline/client_patch/macos"
SHA="${1:-}"
[ -n "$SHA" ] || { echo "usage: $0 <code commit sha>"; exit 1; }

grep -q 'StartupHost = "https://ryzom.mepham.uk"' "$CFG" || { echo "$CFG is not the Classic+ cfg"; exit 1; }
grep -q '^PatchWanted = 1' "$CFG" || { echo "$CFG has no PatchWanted = 1"; exit 1; }

# gh and git are Windows programs: give them Windows paths (MSYS does not always convert them, e.g. under make_patch.ps1)
winpath() { cygpath -m "$1" 2>/dev/null || printf '%s
' "$1"; }

# gh --commit wants the full sha
FULL="$(git -C "$(winpath "$ROOT/code")" rev-parse --verify --quiet "$SHA^{commit}" || true)"
[ -n "$FULL" ] || FULL="$SHA"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP" "$DEST.new" "$DEST.old"' EXIT

run_id() { # $1 = status
	gh run list -R "$REPO" -w "$WF" --commit "$FULL" --status "$1" -L 1 --json databaseId --jq '.[0].databaseId // empty'
}
RUN="$(run_id success)"
if [ -z "$RUN" ]; then
	for st in in_progress queued; do
		RUN="$(run_id $st)"
		[ -z "$RUN" ] || break
	done
	if [ -z "$RUN" ]; then
		echo "no run of $WF for commit $FULL: push the code to the fork first (shard/merge-core4 triggers the macOS build)"
		exit 1
	fi
	echo "waiting for run $RUN of $WF ($FULL)"
	gh run watch -R "$REPO" "$RUN" --exit-status >/dev/null || { echo "run $RUN of $WF failed"; exit 1; }
fi
echo "using run $RUN of $WF ($FULL)"

gh run download -R "$REPO" "$RUN" -n "$ART" -D "$(winpath "$TMP/art")"
for f in classicplus-macos-app.tar.gz exedll_osx/ryzom_client exedll_osx/ryzom_client.version; do
	[ -s "$TMP/art/$f" ] || { echo "artifact $ART has no $f"; exit 1; }
done

NEW="$DEST.new"
rm -rf "$NEW" "$DEST.old"; mkdir -p "$NEW"
cp "$TMP/art/exedll_osx/ryzom_client" "$NEW/ryzom_client"
cp "$CFG" "$NEW/client_default.cfg"
VER="$(tr -s ' \r\n' ' ' < "$TMP/art/exedll_osx/ryzom_client.version" | sed 's/ *$//')"
printf '%s\n' "$VER" > "$NEW/ryzom_client.version"
case "$FULL" in "$(echo "$VER" | awk '{print $2}')"*) ;; *) echo "warning: the build is $VER, not $FULL" ;; esac

[ ! -e "$DEST" ] || mv "$DEST" "$DEST.old"
mv "$NEW" "$DEST"
rm -rf "$DEST.old"

mkdir -p "$KEEP"
rm -f "$KEEP"/*.tar.gz
cp "$TMP/art/classicplus-macos-app.tar.gz" "$KEEP/classicplus-macos-app.tar.gz"
ls -l "$DEST" "$KEEP"
