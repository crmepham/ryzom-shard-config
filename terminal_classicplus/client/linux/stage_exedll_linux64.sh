#!/bin/bash
# Builds the Classic+ Linux client and stages the files of the main_exedll_linux64 patch category. Run in WSL (Ubuntu 24.04);
# make_patch.ps1 does it before the patch is generated.
#
#   stage_exedll_linux64.sh [<commit>]
#
# <commit> (a full or short sha, default: origin/shard/merge-core4) must be on origin: the WSL tree fetches, then
# fast-forwards its current branch to it, so push the code first. Then ~/classicplus-linux/build.sh runs and
# pipeline/install/exedll_linux64/ gets:
#   ryzom_client          the client, stripped
#   libmsquic.so.2        QUIC (the only shared library not linked in)
#   client_default.cfg    the Classic+ cfg (pipeline/cfg_override)
#   ryzom_client.version  "<commit epoch> <short sha>" of the built commit; AppRun compares it with the AppImage's own
# BnpMake packs that folder into exedll_linux64.bnp (category main_exedll_linux64, unpacked into <profile>/linux64/), and
# package_appimage.sh takes the same files, so the AppImage and the patch carry one build.
set -euo pipefail

ROOT=/mnt/e/ryzomcore_next
WORK="$HOME/classicplus-linux"
TREE="$WORK/ryzomcore-classicplus"
BUILD="$TREE/build/ryzom-client"
CFG="$ROOT/pipeline/cfg_override/client_default.cfg"
DEST="$ROOT/pipeline/install/exedll_linux64"
WANT="${1:-}"

grep -q 'StartupHost = "https://ryzom.mepham.uk"' "$CFG" || { echo "$CFG is not the Classic+ cfg"; exit 1; }
grep -q '^PatchWanted = 1' "$CFG" || { echo "$CFG has no PatchWanted = 1"; exit 1; }

cd "$TREE"
[ -z "$(git status --porcelain --untracked-files=no)" ] || { echo "$TREE has uncommitted changes"; exit 1; }
git fetch origin
if [ -n "$WANT" ]; then
	TARGET="$(git rev-parse --verify --quiet "$WANT^{commit}" || true)"
	[ -n "$TARGET" ] || { echo "commit $WANT is not on origin: push the code first"; exit 1; }
else
	TARGET="$(git rev-parse origin/shard/merge-core4)"
fi
# the target has to be on some branch of origin, or the build could not be repeated from the fork
if [ -z "$(git branch -r --contains "$TARGET" 2>/dev/null)" ]; then
	echo "commit $TARGET is not on origin: push the code first"; exit 1
fi
git merge --ff-only "$TARGET" >/dev/null || { echo "$TARGET is not a fast-forward of $(git rev-parse --abbrev-ref HEAD): fix the WSL tree by hand"; exit 1; }
VERSION="$(git log -1 --format='%ct %h' HEAD)"
echo "building $VERSION"

bash "$WORK/build.sh"
BIN="$BUILD/bin/Release/ryzom_client"
LIB="$BUILD/vcpkg_installed/x64-linux/lib/libmsquic.so.2"
[ -x "$BIN" ] || { echo "no client at $BIN"; exit 1; }
[ -e "$LIB" ] || { echo "no $LIB"; exit 1; }

NEW="$DEST.new"
rm -rf "$NEW"; mkdir -p "$NEW"
install -m 755 "$BIN" "$NEW/ryzom_client"
strip "$NEW/ryzom_client"
cp -L "$LIB" "$NEW/libmsquic.so.2"
install -m 644 "$CFG" "$NEW/client_default.cfg"
printf '%s\n' "$VERSION" > "$NEW/ryzom_client.version"

missing=$(LD_LIBRARY_PATH="$NEW" ldd "$NEW/ryzom_client" | grep "not found" || true)
[ -z "$missing" ] || { echo "missing libraries: $missing"; rm -rf "$NEW"; exit 1; }

rm -rf "$DEST.old"
[ ! -e "$DEST" ] || mv "$DEST" "$DEST.old"
mv "$NEW" "$DEST"
rm -rf "$DEST.old"
ls -l "$DEST"
