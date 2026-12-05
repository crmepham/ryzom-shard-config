#!/bin/bash
# Build the Classic+ shard binaries in WSL (Ubuntu 24.04) from the PC's checkout, and optionally deploy them.
#   build_server_wsl.sh [target]            build (default target: all server binaries)
#   build_server_wsl.sh [target] --deploy   also copy the built service(s) into ~/ryzomcore/build_server/bin on
#                                           ryzom-vps (the shard must then be restarted: shard.sh stop && start)
# The source is a clone in the WSL home (fast Linux filesystem) that fetches the current branch from the PC's
# checkout E:\ryzomcore_next\code: commit first, nothing needs to be pushed. Same cmake options as the VPS.
set -euo pipefail
PC_CODE=/mnt/e/ryzomcore_next/code
SRC=$HOME/ryzomcore/code
BUILD=$HOME/ryzomcore/build_server
TARGET=${1:-all}
DEPLOY=0; [ "${2:-}" = "--deploy" ] || [ "${1:-}" = "--deploy" ] && DEPLOY=1
[ "$TARGET" = "--deploy" ] && TARGET=all
SSH=/mnt/c/Windows/System32/OpenSSH/ssh.exe   # the Windows ssh: it has the ryzom-vps host and key

# PC_CODE is a git worktree whose .git file holds a Windows path (E:/...) that Linux git cannot follow, so read
# its branch from the worktree's HEAD file and fetch from the main repository (branches are shared).
GITDIR=$(sed -n 's/^gitdir: *//p' "$PC_CODE/.git" 2>/dev/null | tr -d '\r' | sed -E 's#^([A-Za-z]):#/mnt/\L\1#')
if [ -n "$GITDIR" ]; then
  REPO=${GITDIR%%/.git/*}
  BRANCH=$(sed -n 's#^ref: refs/heads/##p' "$GITDIR/HEAD" | tr -d '\r')
else
  REPO=$PC_CODE
  BRANCH=$(git -c safe.directory='*' -C "$PC_CODE" rev-parse --abbrev-ref HEAD)
fi
[ -n "$BRANCH" ] || { echo "cannot tell the branch of $PC_CODE (detached HEAD?)" >&2; exit 1; }
if [ ! -d "$SRC/.git" ]; then
  mkdir -p "$(dirname "$SRC")"
  git init -q "$SRC"
fi
git -c safe.directory='*' -C "$SRC" fetch -q "$REPO" "$BRANCH"
git -C "$SRC" checkout -q --detach FETCH_HEAD
echo "source: $BRANCH $(git -C "$SRC" log --oneline -1)"

if [ ! -f "$BUILD/build.ninja" ]; then
  mkdir -p "$BUILD"
  CC=/usr/lib/ccache/gcc CXX=/usr/lib/ccache/g++ cmake -S "$SRC" -B "$BUILD" -G Ninja -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_SUPPRESS_REGENERATION=ON \
    -DWITH_EXTERNAL=OFF -DWITH_STLPORT=OFF -DWITH_NEL_TESTS=OFF -DWITH_TESTING=OFF -DWITH_STATIC=ON \
    -DWITH_FFMPEG=OFF -DWITH_MSQUIC=ON -DWITH_QT=OFF -DWITH_QT5=OFF -DWITH_QT6=OFF \
    -DWITH_STATIC_DRIVERS=ON -DFINAL_VERSION=ON \
    -DWITH_LUA51=OFF -DWITH_LUA54=ON -DWITH_MFC=OFF \
    -DWITH_DRIVER_DIRECT3D=OFF -DWITH_DRIVER_DSOUND=OFF -DWITH_DRIVER_XAUDIO2=OFF \
    -DWITH_DRIVER_OPENGL=OFF -DWITH_DRIVER_OPENGL3=OFF -DWITH_DRIVER_OPENAL=OFF \
    -DWITH_RYZOM=ON -DWITH_RYZOM_CLIENT=OFF -DWITH_RYZOM_SERVER=ON \
    -DWITH_NEL_TOOLS=OFF -DWITH_RYZOM_TOOLS=OFF -DWITH_ASSIMP=OFF \
    -DWITH_NEL_SAMPLES=OFF -DWITH_SNOWBALLS=OFF -DWITH_NELNS=OFF -DWITH_NEL_MAXPLUGIN=OFF \
    > "$HOME/ryzomcore/log_configure.txt" 2>&1 || { tail -40 "$HOME/ryzomcore/log_configure.txt"; exit 1; }
else
  # the source lists are file globs, read when cmake runs: run it again so new source files are built and linked
  cmake "$BUILD" >> "$HOME/ryzomcore/log_configure.txt" 2>&1 || { tail -40 "$HOME/ryzomcore/log_configure.txt"; exit 1; }
fi

time cmake --build "$BUILD" --target "$TARGET" -j"$(nproc)"

if [ $DEPLOY = 1 ]; then
  if [ "$TARGET" = all ]; then FILES=$(cd "$BUILD/bin" && ls ryzom_*); else FILES=$TARGET; fi
  echo "deploy $FILES"
  # ONE ssh connection (ufw rate-limits ssh: one connection per file got blocked after 3). Unpack into a new
  # staging dir, then rename each file over the old one: a running service keeps its (old) binary until restarted.
  (cd "$BUILD/bin" && tar cf - $FILES) | "$SSH" ryzom-vps 'set -e; d=~/ryzomcore/build_server/bin; s=$(mktemp -d ~/ryzomcore/build_server/incoming.XXXX); tar xf - -C $s; for f in $s/ryzom_*; do mv "$f" "$d/$(basename "$f")"; done; rmdir $s; cd $d; sha256sum ryzom_*' > /tmp/deploy_remote_sums.txt
  (cd "$BUILD/bin" && sha256sum $FILES) | while read -r sum f; do
    grep -q "^$sum  $f\$" /tmp/deploy_remote_sums.txt || { echo "checksum differs on the VPS: $f" >&2; exit 1; }
  done
  echo "deployed; restart the shard on the VPS: ~/ryzomcore/patchman/terminal_classicplus/shard.sh stop && ~/ryzomcore/patchman/terminal_classicplus/shard.sh start"
fi
