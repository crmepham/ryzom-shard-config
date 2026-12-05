#!/bin/bash
# One-off: set up an Ubuntu 24.04 WSL distro on the PC to build the Classic+ shard binaries for the VPS
# (ryzom-vps runs Ubuntu 24.04 too, so the binaries are compatible). Same packages and pins as the VPS
# build script (~/vps_build_server.sh on the VPS), without the web stack.
# Run inside WSL:  bash /mnt/e/ryzomcore_next/patchman/terminal_classicplus/build_wsl/setup_wsl_build.sh
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
CMAKE_VERSION=3.31.11
MSQUIC_VERSION=2.6.3
LUABIND_REV=af52fcf7cc903437d739ee2c9bee92e6025b4908
step() { echo "===== $* $(date +%T)"; }

grep -q 'VERSION_ID="24.04"' /etc/os-release || { echo "This must be Ubuntu 24.04, like the VPS" >&2; exit 1; }

step apt base
sudo apt-get update -q
sudo apt-get install -y -q software-properties-common wget curl git
if [ ! -f /etc/apt/sources.list.d/microsoft-prod.list ]; then
  wget -q -O /tmp/pmp.deb https://packages.microsoft.com/config/ubuntu/24.04/packages-microsoft-prod.deb
  sudo dpkg -i /tmp/pmp.deb && rm /tmp/pmp.deb
  sudo apt-get update -q
fi

step apt build deps
sudo apt-get install -y -q \
  ninja-build build-essential ccache bison autoconf automake pkg-config \
  libpng-dev libjpeg-dev libgif-dev libfreetype-dev \
  liblua5.4-dev libboost-dev libcpptest-dev \
  libmysqlclient-dev libxml2-dev libcurl4-openssl-dev libssl-dev \
  libsquish-dev liblzma-dev libgsf-1-dev zlib1g-dev \
  libogg-dev libvorbis-dev libopenal-dev \
  "libmsquic=${MSQUIC_VERSION}"
sudo apt-mark hold libmsquic

step msquic headers
for h in msquic.h msquic_posix.h quic_sal_stub.h; do
  [ -f /usr/include/$h ] || sudo wget -q -O /usr/include/$h https://raw.githubusercontent.com/microsoft/msquic/v${MSQUIC_VERSION}/src/inc/$h
done

step cmake ${CMAKE_VERSION}
if [ ! -x /opt/cmake-${CMAKE_VERSION}/bin/cmake ]; then
  wget -q -O /tmp/cmake.sh https://github.com/Kitware/CMake/releases/download/v${CMAKE_VERSION}/cmake-${CMAKE_VERSION}-linux-x86_64.sh
  sudo mkdir -p /opt/cmake-${CMAKE_VERSION}
  sudo sh /tmp/cmake.sh --skip-license --prefix=/opt/cmake-${CMAKE_VERSION} >/dev/null
  sudo ln -sf /opt/cmake-${CMAKE_VERSION}/bin/* /usr/local/bin
  rm /tmp/cmake.sh
fi
cmake --version | head -1

step luabind
if ! ls /usr/local/lib/libluabind* >/dev/null 2>&1; then
  rm -rf /tmp/luabind && mkdir /tmp/luabind
  curl -sL --fail --retry 3 https://github.com/ryzom/luabind/archive/${LUABIND_REV}.tar.gz | tar -xz -C /tmp/luabind --strip-components=1
  cmake -S /tmp/luabind -B /tmp/luabind/build -DCMAKE_BUILD_TYPE=Release -DLUABIND_DYNAMIC_LINK=OFF -DBUILD_TESTING=OFF >/dev/null
  cmake --build /tmp/luabind/build --parallel $(nproc) >/dev/null
  sudo cmake --install /tmp/luabind/build >/dev/null
  rm -rf /tmp/luabind
fi

step done
echo "Now build with: bash /mnt/e/ryzomcore_next/patchman/terminal_classicplus/build_wsl/build_server_wsl.sh [target]"
