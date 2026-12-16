#!/bin/bash
# Packs the Classic+ macOS client download. Run in WSL (Ubuntu 24.04) after stage_exedll_osx.sh (make_patch.ps1 runs that; the
# CI app archive it keeps is the input here, so the download and the patch carry one build).
#
#   package_macos.sh [output.zip]      default ~/classicplus-linux/Ryzom_ClassicPlus-macOS.zip
#
# Takes pipeline/client_patch/macos/classicplus-macos-app.tar.gz ("Ryzom Classic+.app", universal arm64+x86_64, ad-hoc signed by
# CI) and changes, inside Contents/Resources:
#   client_default.cfg   the Classic+ cfg (pipeline/cfg_override) instead of the core4 one
#   sound_live/          sample banks and music: never patched, so read from the app as they are
#   data/                seed .bnp files, the newest patch's files the login screen needs. The app's patcher reads them
#                        (read-only base data) and downloads everything else into ~/Library/Application Support/Ryzom Classic+
# Then the bundle is signed ad-hoc again with rcodesign (apple-codesign, pinned release; the seal must cover the new files) and
# zipped with the exec bits and symlinks kept. There is no Apple certificate: players allow the app once in System Settings ->
# Privacy & Security -> Open Anyway (see the Clients page and README.md).
set -euo pipefail

ROOT=/mnt/e/ryzomcore_next
WORK="$HOME/classicplus-linux"
OUT="${1:-$WORK/Ryzom_ClassicPlus-macOS.zip}"
APP_NAME="Ryzom Classic+.app"
TAR="${CLASSICPLUS_MACOS_TAR:-$ROOT/pipeline/client_patch/macos/classicplus-macos-app.tar.gz}"   # written by stage_exedll_osx.sh (override: tests)
CFG="$ROOT/pipeline/cfg_override/client_default.cfg"
SOUND="$ROOT/pipeline/client_dev/sound_live"
BNP="$ROOT/pipeline/client_patch/bnp"        # the files of the newest patch
SEED_FILES="data_common.bnp fonts.bnp gamedev.bnp interfaces.bnp leveldesign.bnp outgame.bnp packedsheets.bnp sfx.bnp sky.bnp sound.bnp"

RC_VER=0.29.0
RC_NAME="apple-codesign-$RC_VER-x86_64-unknown-linux-musl"
RC_SHA256=dbe85cedd8ee4217b64e9a0e4c2aef92ab8bcaaa41f20bde99781ff02e600002   # of the .tar.gz (the release's .sha256 file)
RC="$WORK/tools/rcodesign-$RC_VER"

grep -q 'StartupHost = "https://ryzom.mepham.uk"' "$CFG" || { echo "$CFG is not the Classic+ cfg"; exit 1; }
grep -q '^PatchWanted = 1' "$CFG" || { echo "$CFG has no PatchWanted = 1"; exit 1; }
[ -s "$TAR" ] || { echo "$TAR is missing: run stage_exedll_osx.sh first"; exit 1; }
[ -d "$SOUND" ] || { echo "$SOUND is missing"; exit 1; }
for f in $SEED_FILES; do
	[ -s "$BNP/$f" ] || { echo "$BNP/$f is missing: run make_patch.ps1 first"; exit 1; }
done

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"; rm -f "$OUT.tmp"' EXIT

# rcodesign: one pinned release, checked by sha256
if [ ! -x "$RC" ]; then
	mkdir -p "$WORK/tools"
	URL="https://github.com/indygreg/apple-platform-rs/releases/download/apple-codesign%2F$RC_VER/$RC_NAME.tar.gz"
	curl -fsSL -o "$TMP/rc.tar.gz" "$URL"
	echo "$RC_SHA256  $TMP/rc.tar.gz" | sha256sum -c - >/dev/null || { echo "rcodesign download does not match the pinned sha256"; exit 1; }
	tar -xzf "$TMP/rc.tar.gz" -C "$TMP" "$RC_NAME/rcodesign"
	install -m 755 "$TMP/$RC_NAME/rcodesign" "$RC"
fi

mkdir "$TMP/app"
tar -xzf "$TAR" -C "$TMP/app"
APP="$TMP/app/$APP_NAME"
[ -d "$APP/Contents" ] || { echo "$TAR has no $APP_NAME"; exit 1; }
RES="$APP/Contents/Resources"
[ -s "$RES/ryzom_client.version" ] || { echo "$APP_NAME has no Contents/Resources/ryzom_client.version"; exit 1; }

install -m 644 "$CFG" "$RES/client_default.cfg"
rm -rf "$RES/sound_live" "$RES/data"
cp -r "$SOUND" "$RES/sound_live"
mkdir "$RES/data"
for f in $SEED_FILES; do
	install -m 644 "$BNP/$f" "$RES/data/$f"
done
find "$RES/sound_live" -type d -exec chmod 755 {} +
find "$RES/sound_live" -type f -exec chmod 644 {} +

# ad-hoc signature over the whole bundle (no certificate given). rcodesign rewrites the files it signs without their exec bit:
# note the executables first and restore them
( cd "$APP" && find . -type f -perm -u+x ) > "$TMP/exec.list"
[ -s "$TMP/exec.list" ] || { echo "$APP_NAME has no executable files"; exit 1; }
"$RC" sign "$APP"
while IFS= read -r f; do chmod 755 "$APP/$f"; done < "$TMP/exec.list"
[ -s "$APP/Contents/_CodeSignature/CodeResources" ] || { echo "no CodeResources seal in $APP_NAME after signing"; exit 1; }
# rcodesign verify is unusable here (bundles unsupported, and it reports an error for every ad-hoc signature): check that the
# seal exists and that the program carries a signature
for exe in "$APP"/Contents/MacOS/*; do
	"$RC" print-signature-info "$exe" | grep -q 'CodeDirectory' || { echo "no code signature on $exe"; exit 1; }
done

mkdir -p "$(dirname "$OUT")"
rm -f "$OUT.tmp"
( cd "$TMP/app" && zip -q -r -y -X "$OUT.tmp" "$APP_NAME" )
EXE="$(zipinfo "$OUT.tmp" | grep -E "^-.* [^ ]*Contents/MacOS/[^/]+$" | head -1 || true)"
echo "$EXE" | grep -q '^-rwxr-xr-x' || { echo "the program in the zip is not executable: $EXE"; exit 1; }
mv "$OUT.tmp" "$OUT"
cat "$RES/ryzom_client.version"
ls -l "$OUT"; sha256sum "$OUT"
