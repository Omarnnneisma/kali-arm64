#!/bin/bash
# Build the arm64 Wine archive on an x86_64 machine.
#
# A cross build of Wine needs arm64 development libraries for every feature it
# links, and the mingw toolchain on top of that. Instead of chasing that, this
# creates an arm64 chroot, hands arm64 binaries to qemu-aarch64-static, and runs
# the ordinary native build inside it. It is slow (everything is translated),
# but it needs no arm64 machine, which is the point.
#
# Produces the same two files as build-wine.sh, in --out-dir:
#   wine-custom-arm64.tar.xz
#   wine-custom-arm64.tar.xz.sha256
#
# Usage:
#   build-wine-in-qemu.sh [--jobs N] [--out-dir DIR] [--cache-dir DIR] [--suite S] [--mirror URL]
set -euo pipefail

JOBS="$(nproc)"
OUT_DIR="out"
CACHE_DIR="cache"
SUITE="kali-rolling"
MIRROR="http://http.kali.org/kali"
HERE="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"

log()  { printf '\033[1m==> %s\033[0m\n' "$*"; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case "$1" in
    --jobs)      JOBS="${2:?}"; shift 2 ;;
    --out-dir)   OUT_DIR="${2:?}"; shift 2 ;;
    --cache-dir) CACHE_DIR="${2:?}"; shift 2 ;;
    --suite)     SUITE="${2:?}"; shift 2 ;;
    --mirror)    MIRROR="${2:?}"; shift 2 ;;
    -h|--help)   sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option $1" ;;
  esac
done

[ "$(id -u)" = "0" ] || die "must run as root (it debootstraps and chroots)"
[ "$(uname -m)" = "x86_64" ] || die "this script is for an x86_64 host; use build-wine.sh on arm64"

mkdir -p "$OUT_DIR" "$CACHE_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
CACHE_DIR="$(cd "$CACHE_DIR" && pwd)"

WORK="$(mktemp -d /var/tmp/wine-qemu.XXXXXX)"
ROOTFS="$WORK/rootfs"
MOUNTS=()
cleanup() {
  set +e
  for m in "${MOUNTS[@]}"; do umount -lf "$m" 2>/dev/null; done
  rm -rf "$WORK"
}
trap cleanup EXIT INT TERM

# --- binfmt ---------------------------------------------------------------
log "registering arm64 binfmt"
command -v qemu-aarch64-static >/dev/null 2>&1 \
  || die "qemu-aarch64-static is missing (apt-get install qemu-user-static binfmt-support)"
if [ ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then
  mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc 2>/dev/null || true
  if command -v update-binfmts >/dev/null 2>&1; then
    update-binfmts --enable qemu-aarch64 2>/dev/null || true
  fi
  if [ ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then
    printf '%s' ':qemu-aarch64:M::\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00:\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff:/usr/bin/qemu-aarch64-static:F' \
      > /proc/sys/fs/binfmt_misc/register 2>/dev/null || true
  fi
  [ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ] || die "cannot register arm64 binfmt"
fi

# --- keyring --------------------------------------------------------------
log "fetching the Kali archive keyring"
KEYRING_DIR="$WORK/keyring"
mkdir -p "$KEYRING_DIR"
curl -sSfL -o "$WORK/Packages.gz" "$MIRROR/dists/$SUITE/main/binary-arm64/Packages.gz"
# No early exit in the awk: a reader that closes the pipe makes gzip fail, and
# with pipefail set that failure is the whole build's.
KEYRING_URL="$(gzip -dc "$WORK/Packages.gz" \
  | awk '/^Package: kali-archive-keyring$/{f=1} f&&/^Filename: /&&!done{print $2; done=1}')"
[ -n "$KEYRING_URL" ] || die "cannot find kali-archive-keyring in $MIRROR"
curl -sSfL -o "$WORK/kali-archive-keyring.deb" "$MIRROR/$KEYRING_URL"
dpkg-deb -x "$WORK/kali-archive-keyring.deb" "$KEYRING_DIR"
KEYRING="$KEYRING_DIR/usr/share/keyrings/kali-archive-keyring.gpg"
[ -f "$KEYRING" ] || die "keyring not found in the package"

# --- chroot ---------------------------------------------------------------
log "debootstrap $SUITE arm64 (emulated)"
debootstrap --arch=arm64 --variant=minbase --keyring="$KEYRING" --foreign \
  "$SUITE" "$ROOTFS" "$MIRROR"
install -m 0755 "$(command -v qemu-aarch64-static)" "$ROOTFS/usr/bin/qemu-aarch64-static"
chroot "$ROOTFS" /debootstrap/debootstrap --second-stage

for d in dev dev/pts proc sys; do
  mkdir -p "$ROOTFS/$d"
  mount --bind "/$d" "$ROOTFS/$d"
  MOUNTS+=("$ROOTFS/$d")
done

cat > "$ROOTFS/etc/apt/sources.list" <<EOF
deb $MIRROR $SUITE main contrib non-free non-free-firmware
EOF
cp "$KEYRING" "$ROOTFS/usr/share/keyrings/kali-archive-keyring.gpg"

log "installing the Wine build dependencies inside the chroot (slow)"
chroot "$ROOTFS" /bin/bash -euo pipefail <<'CHROOT'
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends \
  build-essential gcc g++ gcc-mingw-w64-i686 gcc-mingw-w64-x86-64 \
  flex bison pkg-config gettext autoconf automake libtool \
  libx11-dev libxext-dev libxrender-dev libxfixes-dev libxi-dev \
  libxrandr-dev libxcomposite-dev libxcursor-dev libxinerama-dev \
  libxkbcommon-dev libxkbcommon-x11-dev \
  libfreetype-dev libfontconfig-dev libpulse-dev libasound2-dev \
  libgl-dev libegl-dev libvulkan-dev \
  libgnutls28-dev libssl-dev libxml2-dev libpng-dev libjpeg-dev \
  xz-utils zstd file ca-certificates curl
apt-get clean
rm -rf /var/lib/apt/lists/*
CHROOT

# --- build ----------------------------------------------------------------
log "building Wine inside the chroot"
mkdir -p "$ROOTFS/work/scripts" "$ROOTFS/work/cache"
cp "$HERE/build-wine.sh" "$HERE/wine-env.sh" "$ROOTFS/work/scripts/"
if [ -n "$(ls -A "$CACHE_DIR" 2>/dev/null || true)" ]; then
  cp "$CACHE_DIR"/*.tar.xz "$ROOTFS/work/cache/" 2>/dev/null || true
fi

chroot "$ROOTFS" /bin/bash -euo pipefail <<CHROOT
cd /work
bash scripts/build-wine.sh --force-native --jobs "$JOBS" --cache-dir /work/cache --out-dir /work/out
CHROOT

cp "$ROOTFS/work/out/wine-custom-arm64.tar.xz" "$OUT_DIR/"
cp "$ROOTFS/work/out/wine-custom-arm64.tar.xz.sha256" "$OUT_DIR/"
cp "$ROOTFS/work/cache"/*.tar.xz "$CACHE_DIR/" 2>/dev/null || true

log "done"
ls -l "$OUT_DIR/wine-custom-arm64.tar.xz" "$OUT_DIR/wine-custom-arm64.tar.xz.sha256"
cat "$OUT_DIR/wine-custom-arm64.tar.xz.sha256"
