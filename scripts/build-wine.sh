#!/bin/bash
# Build a lean, hardware-tuned Wine for ARM64 (aarch64, glibc) with modern
# WoW64, and pack it into a relocatable prefix.
#
# What it produces, in --out-dir:
#   wine-custom-arm64.tar.xz
#   wine-custom-arm64.tar.xz.sha256
#
# The archive contains:
#   bin/wine-custom        the launcher wrapper
#   wine-env.sh            the runtime environment (WINEDEBUG, esync/fsync, BOX64_*)
#   wine/                  the staged prefix (bin, lib, share)
#   BUILD-INFO             how it was configured, for the record
#
# On a native aarch64 host this is a plain native build. On x86_64 it
# cross-compiles: Wine refuses to cross-compile without a native build of its
# own tools, so this script builds those first and passes --with-wine-tools.
#
# Usage:
#   build-wine.sh [--jobs N] [--out-dir DIR] [--cache-dir DIR] [--wine-version X]
#                 [--lto] [--with-gstreamer] [--keep-build] [--no-strip]
set -euo pipefail

WINE_VERSION="11.0"
WINE_SHA256="c07a6857933c1fc60dff5448d79f39c92481c1e9db5aa628db9d0358446e0701"
JOBS="$(nproc)"
OUT_DIR="out"
CACHE_DIR="cache"
USE_LTO=0
WITH_GSTREAMER=0
KEEP_BUILD=0
DO_STRIP=1
FORCE_NATIVE=0
TARGET_TRIPLET="aarch64-linux-gnu"
PREFIX_IN_ARCHIVE="wine"

CFLAGS_BASE="-O3 -pipe -march=armv8.2-a -mtune=cortex-a78 -fomit-frame-pointer"

log()  { printf '\033[1m==> %s\033[0m\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }

usage() {
  sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
  exit 0
}

while [ $# -gt 0 ]; do
  case "$1" in
    --jobs)           JOBS="${2:?--jobs needs a number}"; shift 2 ;;
    --out-dir)        OUT_DIR="${2:?}"; shift 2 ;;
    --cache-dir)      CACHE_DIR="${2:?}"; shift 2 ;;
    --wine-version)   WINE_VERSION="${2:?}"; shift 2 ;;
    --lto)            USE_LTO=1; shift ;;
    --with-gstreamer) WITH_GSTREAMER=1; shift ;;
    --keep-build)     KEEP_BUILD=1; shift ;;
    --no-strip)       DO_STRIP=0; shift ;;
    --force-native)   FORCE_NATIVE=1; shift ;;
    -h|--help)        usage ;;
    *) die "unknown option $1 (try --help)" ;;
  esac
done

# --- host detection ---------------------------------------------------------
HOST_ARCH="$(uname -m)"
if [ "$FORCE_NATIVE" = "1" ]; then
  # Set when this script is re-entered inside an arm64 chroot under qemu: the
  # kernel still reports the host's architecture, but everything built here is
  # aarch64, so a native build is the correct mode.
  BUILD_MODE="native"
  HOST_ARCH="aarch64 (emulated)"
else
case "$HOST_ARCH" in
  aarch64|arm64) BUILD_MODE="native" ;;
  x86_64|amd64)  BUILD_MODE="cross" ;;
  *) die "unsupported host architecture $HOST_ARCH; aarch64 or x86_64 only" ;;
esac
fi
log "host $HOST_ARCH, target aarch64, mode $BUILD_MODE, jobs $JOBS"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/wine-build.XXXXXX")"
cleanup() {
  if [ "$KEEP_BUILD" = "1" ]; then
    warn "build tree kept at $WORK"
  else
    rm -rf "$WORK"
  fi
}
trap cleanup EXIT

mkdir -p "$OUT_DIR" "$CACHE_DIR"

# --- host dependencies ------------------------------------------------------
need_tools=(make gcc g++ flex bison pkg-config tar xz sha256sum)
if [ "$BUILD_MODE" = "cross" ]; then
  need_tools+=(aarch64-linux-gnu-gcc aarch64-linux-gnu-g++)
fi
missing=()
for t in "${need_tools[@]}"; do command -v "$t" >/dev/null 2>&1 || missing+=("$t"); done
if [ "${#missing[@]}" -gt 0 ]; then
  cat >&2 <<EOF
error: missing build tools: ${missing[*]}

On Debian/Ubuntu install them with:

  sudo apt-get update
  sudo apt-get install -y --no-install-recommends \\
    build-essential gcc g++ gcc-mingw-w64-i686 gcc-mingw-w64-x86-64 \\
    flex bison pkg-config gettext autoconf \\
    libx11-dev libxext-dev libxrender-dev libxfixes-dev libxi-dev \\
    libxrandr-dev libxcomposite-dev libxcursor-dev libxinerama-dev \\
    libxkbcommon-dev libxkbcommon-x11-dev \\
    libfreetype-dev libfontconfig-dev libpulse-dev libasound2-dev \\
    libgl-dev libegl-dev libvulkan-dev \\
    libgnutls28-dev libssl-dev libxml2-dev libpng-dev libjpeg-dev \\
    xz-utils file

EOF
  exit 1
fi

# --- source -----------------------------------------------------------------
TARBALL="wine-${WINE_VERSION}.tar.xz"
SRC_URL="https://dl.winehq.org/wine/source/${WINE_VERSION%.*}.0/${TARBALL}"
[ -f "$CACHE_DIR/$TARBALL" ] || SRC_URL="https://dl.winehq.org/wine/source/${WINE_VERSION}/${TARBALL}"

log "fetching Wine $WINE_VERSION"
if [ ! -f "$CACHE_DIR/$TARBALL" ]; then
  curl -sSfL -o "$CACHE_DIR/$TARBALL" "$SRC_URL" \
    || die "cannot download $SRC_URL"
fi
if [ "$WINE_VERSION" = "11.0" ]; then
  echo "${WINE_SHA256}  $CACHE_DIR/$TARBALL" | sha256sum -c - >/dev/null \
    || die "checksum mismatch for $TARBALL"
else
  warn "no pinned checksum for Wine $WINE_VERSION; skipping verification"
fi

tar -C "$WORK" -xf "$CACHE_DIR/$TARBALL"
SRC="$WORK/wine-${WINE_VERSION}"
[ -d "$SRC" ] || die "unexpected archive layout: no wine-${WINE_VERSION}/ inside"

# --- configure flags --------------------------------------------------------
# Every flag below exists in the Wine version this script pins. Two flags people
# often add do not exist and would abort configure: there is no --without-ldap,
# and there is no --with-fsync/--with-esync (esync and fsync are compiled in
# unconditionally and switched on at runtime).
CONFIGURE_FLAGS=(
  "--prefix=/usr"
  # aarch64 is not optional on an arm64 host: Wine's own host-side programs
  # (wineboot, start, services) are PE files too, and without aarch64-windows
  # builtins the loader looks for them there and fails with c0000135.
  "--enable-archs=aarch64,i386,x86_64"
  "--disable-tests"
  "--disable-win16"
  "--without-cups"
  "--without-oss"
  "--without-capi"
  "--without-gphoto"
  "--without-sane"
  "--without-v4l2"
  "--without-netapi"
  "--without-krb5"
  "--without-udev"
  "--without-dbus"
)
if [ "$WITH_GSTREAMER" = "1" ]; then
  CONFIGURE_FLAGS+=("--with-gstreamer")
else
  CONFIGURE_FLAGS+=("--without-gstreamer")
fi

CFLAGS_FULL="$CFLAGS_BASE"
LDFLAGS_FULL=""
if [ "$USE_LTO" = "1" ]; then
  CFLAGS_FULL="$CFLAGS_FULL -flto=auto -ffat-lto-objects"
  LDFLAGS_FULL="-flto=auto"
fi

export CC CXX CFLAGS CXXFLAGS LDFLAGS
if [ "$BUILD_MODE" = "native" ]; then
  CC="${CC:-gcc}"
  CXX="${CXX:-g++}"
  export CFLAGS="$CFLAGS_FULL" CXXFLAGS="$CFLAGS_FULL" LDFLAGS="$LDFLAGS_FULL"
  log "configuring (native)"
  mkdir -p "$WORK/build"
  ( cd "$WORK/build" && "$SRC/configure" "${CONFIGURE_FLAGS[@]}" ) \
    > "$WORK/configure.log" 2>&1 || { tail -30 "$WORK/configure.log" >&2; die "configure failed"; }
  BUILD_DIR="$WORK/build"
else
  CC="aarch64-linux-gnu-gcc"
  CXX="aarch64-linux-gnu-g++"
  export CFLAGS="$CFLAGS_FULL" CXXFLAGS="$CFLAGS_FULL" LDFLAGS="$LDFLAGS_FULL"

  log "building the native Wine tools first (required for a cross build)"
  mkdir -p "$WORK/tools"
  ( cd "$WORK/tools" && "$SRC/configure" --enable-archs=x86_64 --disable-tests \
      --without-x --without-freetype --without-fontconfig --without-pulse \
      --without-alsa --without-cups --without-gstreamer --without-oss \
      --without-capi --without-gphoto --without-sane --without-v4l2 \
      --without-netapi --without-krb5 --without-vulkan --without-opengl ) \
    > "$WORK/tools-configure.log" 2>&1 || { tail -30 "$WORK/tools-configure.log" >&2; die "tools configure failed"; }
  ( cd "$WORK/tools" && make -j"$JOBS" \
      tools/winebuild/winebuild tools/widl/widl tools/wrc/wrc \
      tools/winegcc/winegcc tools/wmc/wmc tools/wine/wine tools/makedep \
      tools/make_xftmpl tools/sfnt2fon/sfnt2fon ) \
    > "$WORK/tools-make.log" 2>&1 || { tail -30 "$WORK/tools-make.log" >&2; die "native tools build failed"; }

  log "configuring (cross, host $TARGET_TRIPLET)"
  mkdir -p "$WORK/build"
  ( cd "$WORK/build" && "$SRC/configure" --host="$TARGET_TRIPLET" \
      --with-wine-tools="$WORK/tools" "${CONFIGURE_FLAGS[@]}" ) \
    > "$WORK/configure.log" 2>&1 || { tail -30 "$WORK/configure.log" >&2; die "configure failed"; }
  BUILD_DIR="$WORK/build"
fi

grep -E '^configure: (Wine|X11|FreeType|Fontconfig|Pulse|Vulkan|GnuTLS)' "$WORK/configure.log" 2>/dev/null | head -20 || true

# --- compile ----------------------------------------------------------------
log "compiling with $JOBS jobs"
( cd "$BUILD_DIR" && make -j"$JOBS" ) > "$WORK/make.log" 2>&1 || { tail -40 "$WORK/make.log" >&2; die "compile failed"; }

# --- stage ------------------------------------------------------------------
STAGE="$WORK/stage"
log "installing into a relocatable prefix"
( cd "$BUILD_DIR" && make install DESTDIR="$STAGE" ) > "$WORK/install.log" 2>&1 \
  || { tail -30 "$WORK/install.log" >&2; die "install failed"; }

# Wine installs to /usr with this prefix; move it under wine/ so the archive is
# a self-contained tree that can be unpacked anywhere.
ARCHIVE_ROOT="$WORK/archive"
mkdir -p "$ARCHIVE_ROOT/$PREFIX_IN_ARCHIVE"
cp -a "$STAGE/usr/." "$ARCHIVE_ROOT/$PREFIX_IN_ARCHIVE/"

if [ "$DO_STRIP" = "1" ]; then
  if [ "$BUILD_MODE" = "cross" ]; then STRIP="aarch64-linux-gnu-strip"; else STRIP="strip"; fi
  log "stripping debug symbols with $STRIP"
  find "$ARCHIVE_ROOT/$PREFIX_IN_ARCHIVE" -type f \( -perm -u+x -o -name '*.so*' -o -name '*.dll' -o -name '*.exe' \) -print0 \
    | xargs -0 -r -n1 sh -c '"$0" --strip-unneeded "$1" 2>/dev/null || true' "$STRIP"
fi

# --- runtime environment and launcher --------------------------------------
log "writing wine-env.sh and the launcher"
cp "$(dirname "$(readlink -f "$0")")/wine-env.sh" "$ARCHIVE_ROOT/wine-env.sh"
chmod 0755 "$ARCHIVE_ROOT/wine-env.sh"

cat > "$ARCHIVE_ROOT/bin-wine-custom" <<'LAUNCHER'
#!/bin/sh
# wine-custom: run a Windows program through this Wine, with the tuned
# environment, from anywhere.
set -e
self=$(readlink -f "$0")
root=$(dirname "$(dirname "$self")")
. "$root/wine-env.sh"
exec "$root/wine/bin/wine" "$@"
LAUNCHER
mkdir -p "$ARCHIVE_ROOT/bin"
mv "$ARCHIVE_ROOT/bin-wine-custom" "$ARCHIVE_ROOT/bin/wine-custom"
chmod 0755 "$ARCHIVE_ROOT/bin/wine-custom"

{
  echo "wine version : $WINE_VERSION"
  echo "built on     : $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "host         : $HOST_ARCH ($BUILD_MODE)"
  echo "target       : aarch64-linux-gnu (glibc)"
  echo "archs        : aarch64,i386,x86_64 (WoW64, PE side via mingw-w64)"
  echo "cflags       : $CFLAGS_FULL"
  echo "lto          : $([ "$USE_LTO" = 1 ] && echo on || echo off)"
  echo "configure    : ${CONFIGURE_FLAGS[*]}"
} > "$ARCHIVE_ROOT/BUILD-INFO"

# --- pack -------------------------------------------------------------------
cd "$ARCHIVE_ROOT"
log "compressing with tar | xz -T0 -6"
tar --numeric-owner --xattrs -cf - . | xz -T0 -6 -c > "$OLDPWD/$OUT_DIR/wine-custom-arm64.tar.xz"
cd "$OLDPWD"
( cd "$OUT_DIR" && sha256sum wine-custom-arm64.tar.xz > wine-custom-arm64.tar.xz.sha256 )

log "done"
ls -l "$OUT_DIR/wine-custom-arm64.tar.xz" "$OUT_DIR/wine-custom-arm64.tar.xz.sha256"
cat "$OUT_DIR/wine-custom-arm64.tar.xz.sha256"
