#!/bin/bash
# Packs the Classic+ Linux client as an AppImage. Run in WSL (Ubuntu 24.04) after stage_exedll_linux64.sh (the program,
# libmsquic and the cfg come from its output, pipeline/install/exedll_linux64, so the AppImage and the patch carry one build).
#
#   package_appimage.sh [output.AppImage]
#
# Layout of the AppImage:
#   usr/bin/ryzom_client         the client (static, FINAL_VERSION, stripped)
#   usr/bin/ryzom_client.version "<commit epoch> <short sha>": AppRun runs the patched copy in the profile (linux64/) only
#                                when it is not older than this one
#   usr/bin/client_default.cfg   the Classic+ cfg (pipeline/cfg_override, written by make_client_cfg.ps1). AppRun copies it
#                                into the profile: the patcher works in the directory that holds this file
#   usr/bin/sound_live/          sample banks and music: never patched, so read from the AppImage as they are
#   usr/lib/libmsquic.so.2       QUIC (the only shared library not linked in)
#   usr/share/ryzom-classicplus/seed/data/
#                                the current patch's files the login screen needs. AppRun copies the ones missing
#                                into ~/.local/share/Ryzom Classic+/data; on login the in-game patcher brings that
#                                folder up to date and downloads everything else. Not in usr/bin/data on purpose:
#                                the client searches its own directory, and old copies there would shadow patched files.
set -euo pipefail

ROOT=/mnt/e/ryzomcore_next
WORK="$HOME/classicplus-linux"
OUT="${1:-$WORK/Ryzom_Classic+-x86_64.AppImage}"
HERE="$(cd "$(dirname "$0")" && pwd)"
APPDIR="$WORK/AppDir.new"

STAGED="$ROOT/pipeline/install/exedll_linux64"   # written by stage_exedll_linux64.sh
CFG="$STAGED/client_default.cfg"
SOUND="$ROOT/pipeline/client_dev/sound_live"
BNP="$ROOT/pipeline/client_patch/bnp"        # the files of the newest patch
SEED_FILES="data_common.bnp fonts.bnp gamedev.bnp interfaces.bnp leveldesign.bnp outgame.bnp packedsheets.bnp sfx.bnp sky.bnp sound.bnp"

grep -q 'StartupHost = "https://ryzom.mepham.uk"' "$CFG" || { echo "$CFG is not the Classic+ cfg"; exit 1; }
grep -q '^PatchWanted = 1' "$CFG" || { echo "$CFG has no PatchWanted = 1"; exit 1; }
for f in ryzom_client libmsquic.so.2 ryzom_client.version; do
	[ -e "$STAGED/$f" ] || { echo "$STAGED/$f is missing: run stage_exedll_linux64.sh first"; exit 1; }
done
cmp -s "$CFG" "$ROOT/pipeline/cfg_override/client_default.cfg" || { echo "$CFG differs from pipeline/cfg_override: run stage_exedll_linux64.sh again"; exit 1; }

rm -rf "$APPDIR"
mkdir -p "$APPDIR/usr/bin" "$APPDIR/usr/lib" "$APPDIR/usr/share/ryzom-classicplus/seed/data"

install -m 755 "$STAGED/ryzom_client" "$APPDIR/usr/bin/ryzom_client"
install -m 644 "$STAGED/ryzom_client.version" "$APPDIR/usr/bin/ryzom_client.version"
cp -L "$STAGED/libmsquic.so.2" "$APPDIR/usr/lib/libmsquic.so.2"
install -m 644 "$CFG" "$APPDIR/usr/bin/client_default.cfg"
cp -r "$SOUND" "$APPDIR/usr/bin/sound_live"
for f in $SEED_FILES; do
	install -m 644 "$BNP/$f" "$APPDIR/usr/share/ryzom-classicplus/seed/data/$f"
done

install -m 755 "$HERE/AppRun" "$APPDIR/AppRun"
install -m 644 "$HERE/ryzom-classicplus.desktop" "$APPDIR/ryzom-classicplus.desktop"
install -m 644 "$HERE/ryzom-classicplus.png" "$APPDIR/ryzom-classicplus.png"

# every library the client needs must be on the system or in usr/lib
missing=$(LD_LIBRARY_PATH="$APPDIR/usr/lib" ldd "$APPDIR/usr/bin/ryzom_client" | grep "not found" || true)
[ -z "$missing" ] || { echo "missing libraries: $missing"; exit 1; }

rm -f "$OUT.tmp"
ARCH=x86_64 "$WORK/tools/appimagetool" --no-appstream "$APPDIR" "$OUT.tmp" >/dev/null
mv "$OUT.tmp" "$OUT"
rm -rf "$WORK/AppDir"; mv "$APPDIR" "$WORK/AppDir"
ls -l "$OUT"; sha256sum "$OUT"
