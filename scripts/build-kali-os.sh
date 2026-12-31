#!/bin/bash
# Assemble the custom Kali Rolling arm64 rootfs around the custom Wine.
#
# Produces, in --out:
#   kali-custom-rootfs.tar.xz
#   kali-custom-rootfs.tar.xz.sha256
#
# Must run as root on an aarch64 host (debootstrap of an arm64 suite). The
# GitHub workflow runs it on ubuntu-24.04-arm through sudo.
#
# Usage:
#   build-kali-os.sh --wine wine-custom-arm64.tar.xz [--rust DIR] [--out DIR]
#                    [--suite kali-rolling] [--mirror URL] [--keep-rootfs]
set -euo pipefail

SUITE="kali-rolling"
MIRROR="http://http.kali.org/kali"
OUT_DIR="out"
WINE_ARCHIVE=""
RUST_DIR=""
KEEP_ROOTFS=0
ROOTFS_NAME="rootfs"

log()  { printf '\033[1m==> %s\033[0m\n' "$*"; }
warn() { printf 'warning: %s\n' "$*" >&2; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }

while [ $# -gt 0 ]; do
  case "$1" in
    --wine)        WINE_ARCHIVE="${2:?}"; shift 2 ;;
    --rust)        RUST_DIR="${2:?}"; shift 2 ;;
    --out)         OUT_DIR="${2:?}"; shift 2 ;;
    --suite)       SUITE="${2:?}"; shift 2 ;;
    --mirror)      MIRROR="${2:?}"; shift 2 ;;
    --keep-rootfs) KEEP_ROOTFS=1; shift ;;
    -h|--help)     sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) die "unknown option $1" ;;
  esac
done

[ "$(id -u)" = "0" ] || die "must run as root"

# On an aarch64 host this is a plain debootstrap. On x86_64 the same work runs
# under qemu-user: binfmt hands every arm64 binary to qemu-aarch64-static, so
# debootstrap's second stage, apt and every chroot below behave normally.
HOST_ARCH="$(uname -m)"
EMULATED=0
case "$HOST_ARCH" in
  aarch64|arm64) ;;
  x86_64|amd64)  EMULATED=1 ;;
  *) die "unsupported host architecture $HOST_ARCH" ;;
esac

register_arm64_binfmt() {
  command -v qemu-aarch64-static >/dev/null 2>&1 \
    || die "qemu-aarch64-static is missing (apt-get install qemu-user-static)"
  if [ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then
    return 0
  fi
  mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc 2>/dev/null || true
  if command -v update-binfmts >/dev/null 2>&1; then
    update-binfmts --enable qemu-aarch64 2>/dev/null || true
  fi
  if [ ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then
    printf '%s' ':qemu-aarch64:M::\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00:\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff:/usr/bin/qemu-aarch64-static:F' \
      > /proc/sys/fs/binfmt_misc/register 2>/dev/null || true
  fi
  [ -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ] \
    || die "cannot register arm64 binfmt; the emulated build needs it"
}
[ -n "$WINE_ARCHIVE" ] || die "--wine <wine-custom-arm64.tar.xz> is required"
[ -f "$WINE_ARCHIVE" ] || die "no such file: $WINE_ARCHIVE"

WORK="$(mktemp -d /var/tmp/kali-rootfs.XXXXXX)"
ROOTFS="$WORK/$ROOTFS_NAME"
MOUNTS=()

cleanup() {
  set +e
  for m in "${MOUNTS[@]}"; do
    umount -lf "$m" 2>/dev/null
  done
  if [ "$KEEP_ROOTFS" = "1" ]; then
    warn "rootfs kept at $ROOTFS"
  else
    rm -rf "$WORK"
  fi
}
trap cleanup EXIT INT TERM

mkdir -p "$OUT_DIR" "$ROOTFS"

# --- keyring ---------------------------------------------------------------
log "fetching the Kali archive keyring"
KEYRING_DIR="$WORK/keyring"
mkdir -p "$KEYRING_DIR"
KEYRING_DEB="$WORK/kali-archive-keyring.deb"
curl -sSfL -o "$WORK/Packages.gz" "$MIRROR/dists/$SUITE/main/binary-arm64/Packages.gz"
# No early exit in the awk: a reader that closes the pipe makes gzip fail, and
# with pipefail set that failure is the whole build's.
KEYRING_URL="$(gzip -dc "$WORK/Packages.gz" \
  | awk '/^Package: kali-archive-keyring$/{f=1} f&&/^Filename: /&&!done{print $2; done=1}')"
[ -n "$KEYRING_URL" ] || die "cannot find kali-archive-keyring in $MIRROR"
curl -sSfL -o "$KEYRING_DEB" "$MIRROR/$KEYRING_URL"
dpkg-deb -x "$KEYRING_DEB" "$KEYRING_DIR"
KEYRING="$KEYRING_DIR/usr/share/keyrings/kali-archive-keyring.gpg"
[ -f "$KEYRING" ] || die "keyring not found inside the package"

# --- bootstrap -------------------------------------------------------------
if [ "$EMULATED" = "1" ]; then
  register_arm64_binfmt
  log "debootstrap $SUITE arm64 under qemu (this is the slow part)"
  debootstrap --arch=arm64 --variant=minbase --keyring="$KEYRING" --foreign \
    --include=ca-certificates,apt-utils,locales,tzdata \
    "$SUITE" "$ROOTFS" "$MIRROR"
  install -m 0755 "$(command -v qemu-aarch64-static)" "$ROOTFS/usr/bin/qemu-aarch64-static"
  chroot "$ROOTFS" /debootstrap/debootstrap --second-stage
else
  log "debootstrap $SUITE arm64 (this is the slow part)"
  debootstrap --arch=arm64 --variant=minbase --keyring="$KEYRING" \
    --include=ca-certificates,apt-utils,locales,tzdata \
    "$SUITE" "$ROOTFS" "$MIRROR"
fi

for d in dev dev/pts proc sys run; do
  mkdir -p "$ROOTFS/$d"
  mount --bind "/$d" "$ROOTFS/$d"
  MOUNTS+=("$ROOTFS/$d")
done

# kali-rolling has no -updates suite (asking for one is a 404), and apt needs
# to be pointed at the Kali keyring explicitly or it looks for the signing key
# in the wrong place and refuses the repository.
cat > "$ROOTFS/etc/apt/sources.list" <<EOF
deb [signed-by=/usr/share/keyrings/kali-archive-keyring.gpg] $MIRROR $SUITE main contrib non-free non-free-firmware
EOF

cat > "$ROOTFS/etc/apt/apt.conf.d/99custom" <<'EOF'
APT::Sandbox::User "root";
Dpkg::Options { "--path-exclude=/usr/share/doc/*"; "--path-exclude=/usr/share/man/*"; "--path-exclude=/usr/share/locale/*/LC_MESSAGES/*.mo"; };
APT::Install-Recommends "false";
APT::Install-Suggests "false";
Acquire::Languages "none";
EOF

mkdir -p "$ROOTFS/usr/share/keyrings"
cp "$KEYRING" "$ROOTFS/usr/share/keyrings/kali-archive-keyring.gpg"

# --- package set -----------------------------------------------------------
# Essentials, then the desktop, then the hardware/driver layer, then the
# arsenal. One apt run, so the dependency resolution happens once.
PKGS_ESSENTIALS="
7zip unzip zip tar xz-utils zstd curl wget git nano vim sudo
ca-certificates gnupg lsb-release dbus dbus-x11 procps psmisc less
python3 python3-pip python3-venv net-tools iproute2 iputils-ping
build-essential pkg-config make cmake file tree rsync
locales tzdata console-setup htop fastfetch bash-completion
fonts-noto fonts-noto-color-emoji fonts-noto-core fonts-dejavu-core
fonts-liberation fonts-noto-extra fonts-hosny-amiri
"

PKGS_DESKTOP="
xfce4 xfce4-goodies xfce4-terminal thunar thunar-archive-plugin
thunar-volman xfce4-taskmanager xfce4-pulseaudio-plugin pcmanfm
desktop-file-utils shared-mime-info xdg-utils x11-xserver-utils
xserver-xorg-core xserver-xorg-video-dummy xinit
kali-themes xfce4-whiskermenu-plugin gnome-themes-extra xvfb x11-utils x11-apps feh bubblewrap
"

# A desktop without a browser and without a way to open a document is not a
# workstation, whatever else is on it.
PKGS_APPS="
firefox-esr
libreoffice-writer libreoffice-calc libreoffice-gtk3
"

PKGS_DRIVERS="
mesa-utils libgl1-mesa-dri libglx-mesa0 libegl1 libgles2
vulkan-tools libvulkan1 mesa-vulkan-drivers
pulseaudio pulseaudio-utils alsa-utils alsa-ucm-conf libasound2-plugins
pciutils usbutils
box64 proot
"

PKGS_ARSENAL="
nmap sqlmap hydra john gobuster nikto aircrack-ng
wireshark-common tshark tcpdump netcat-openbsd socat whois bind9-dnsutils
metasploit-framework
"

# The package lists above are written across several lines for readability. A
# heredoc inserts a variable's value literally, newlines and all, so they have to
# be flattened first: otherwise the chroot script receives "nmap sqlmap ..." as
# its own line and tries to run nmap as a command.
PKGS_WANTED_FLAT="$(printf '%s' "$PKGS_ESSENTIALS $PKGS_DESKTOP $PKGS_DRIVERS $PKGS_APPS" | tr '\n' ' ')"
PKGS_ARSENAL_FLAT="$(printf '%s' "$PKGS_ARSENAL" | tr '\n' ' ')"

log "installing packages (apt inside the chroot)"
chroot "$ROOTFS" /bin/bash -euo pipefail <<CHROOT
export DEBIAN_FRONTEND=noninteractive
apt-get update
# One wrong name would abort the whole install and cost the entire build, so
# check each one against what this suite actually carries first.
WANTED="$PKGS_WANTED_FLAT"
KEEP=""; DROP=""
for p in \$WANTED; do
  if apt-cache show "\$p" >/dev/null 2>&1; then KEEP="\$KEEP \$p"; else DROP="\$DROP \$p"; fi
done
if [ -n "\$DROP" ]; then echo "not in this suite, skipped:\$DROP" >&2; fi
apt-get install -y --no-install-recommends \$KEEP
apt-get install -y --no-install-recommends $PKGS_ARSENAL_FLAT || {
  echo "warning: part of the arsenal failed to install; retrying individually" >&2
  for p in $PKGS_ARSENAL_FLAT; do
    apt-get install -y --no-install-recommends "\$p" || echo "warning: \$p unavailable" >&2
  done
}
apt-get clean
rm -rf /var/lib/apt/lists/*
CHROOT

# --- strip the bloat -------------------------------------------------------
log "removing daemons and services that cannot work under proot"
chroot "$ROOTFS" /bin/bash -euo pipefail <<'CHROOT'
export DEBIAN_FRONTEND=noninteractive
for p in cups cups-daemon cups-browsed bluetooth bluez snapd avahi-daemon \
         modemmanager systemd-timesyncd packagekit ufw rsyslog; do
  # Refuse to remove anything the desktop depends on: apt would happily take
  # xfce4-session out with it and leave a rootfs that cannot start.
  plan="$(apt-get -s purge "$p" 2>/dev/null || true)"
  [ -n "$plan" ] || continue
  if printf '%s\n' "$plan" | grep -qE '^Remv (xfce4-session|xfce4-panel|xfwm4|xfdesktop4|thunar|xfce4-terminal|xserver-xorg-core|libgl1) '; then
    echo "keeping $p: removing it would take the desktop with it" >&2
    continue
  fi
  apt-get purge -y "$p" >/dev/null 2>&1 || true
done
apt-get autoremove -y >/dev/null 2>&1 || true
# Nothing in this rootfs boots through systemd: proot has no init, and chroot
# users start the desktop with start-desktop.sh.
rm -f /etc/systemd/system/multi-user.target.wants/* 2>/dev/null || true
mkdir -p /etc/systemd/system
ln -sfn /dev/null /etc/systemd/system/systemd-remount-fs.service 2>/dev/null || true
CHROOT

# --- system configuration --------------------------------------------------
log "writing system configuration"
cat > "$ROOTFS/etc/hosts" <<'EOF'
127.0.0.1 localhost kali
::1       localhost ip6-localhost
EOF
cat > "$ROOTFS/etc/resolv.conf" <<'EOF'
nameserver 1.1.1.1
nameserver 8.8.8.8
nameserver 9.9.9.9
EOF
chmod 0644 "$ROOTFS/etc/resolv.conf"

install -d -m 1777 "$ROOTFS/tmp" "$ROOTFS/var/tmp"
install -d -m 0755 "$ROOTFS/dev/shm"

cat > "$ROOTFS/etc/sysctl.d/99-kali-mobile.conf" <<'EOF'
vm.swappiness = 60
vm.vfs_cache_pressure = 50
vm.dirty_ratio = 15
vm.dirty_background_ratio = 5
fs.file-max = 262144
fs.inotify.max_user_watches = 131072
net.core.somaxconn = 1024
net.ipv4.tcp_fastopen = 3
kernel.sched_autogroup_enabled = 0
EOF

chroot "$ROOTFS" /bin/bash -euo pipefail <<'CHROOT'
sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
sed -i 's/^# *ar_EG.UTF-8 UTF-8/ar_EG.UTF-8 UTF-8/' /etc/locale.gen
locale-gen
update-locale LANG=en_US.UTF-8 LANGUAGE=en_US:en
echo "LANG=en_US.UTF-8" > /etc/environment
echo "LC_ALL=en_US.UTF-8" >> /etc/environment
echo "XDG_RUNTIME_DIR=/tmp/runtime-root" >> /etc/environment
CHROOT

# --- desktop: dark, quiet, no animations -----------------------------------
log "tuning XFCE"
install -d "$ROOTFS/etc/xdg/xfce4" "$ROOTFS/etc/skel/.config/xfce4/xfconf/xfce-perchannel-xml"

cat > "$ROOTFS/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfwm4.xml" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xfwm4" version="1.0">
  <property name="general" type="empty">
    <property name="use_compositing" type="bool" value="false"/>
    <property name="frame_opacity" type="int" value="100"/>
    <property name="move_opacity" type="int" value="100"/>
    <property name="popup_opacity" type="int" value="100"/>
    <property name="resize_opacity" type="int" value="100"/>
    <property name="show_frame_shadow" type="bool" value="false"/>
    <property name="show_popup_shadow" type="bool" value="false"/>
    <property name="cycle_preview" type="bool" value="false"/>
    <property name="box_move" type="bool" value="false"/>
    <property name="box_resize" type="bool" value="false"/>
    <property name="theme" type="string" value="Kali-Dark"/>
    <property name="title_font" type="string" value="Noto Sans 10"/>
  </property>
</channel>
EOF

cat > "$ROOTFS/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xsettings.xml" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xsettings" version="1.0">
  <property name="Net" type="empty">
    <property name="ThemeName" type="string" value="Kali-Dark"/>
    <property name="IconThemeName" type="string" value="Flat-Remix-Blue-Dark"/>
  </property>
  <property name="Xft" type="empty">
    <property name="DPI" type="int" value="-1"/>
    <property name="Antialias" type="int" value="1"/>
    <property name="HintStyle" type="string" value="hintslight"/>
    <property name="RGBA" type="string" value="rgb"/>
  </property>
</channel>
EOF

# No compositor, no splash, no session restore: the desktop must appear fast.
# This file has to carry the session's client list. Without it xfce4-session
# starts, finds nothing to launch, and the user gets an empty screen: no window
# manager, no panel, no desktop.
cat > "$ROOTFS/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-session.xml" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xfce4-session" version="1.0">
  <property name="general" type="empty">
    <property name="FailsafeSessionName" type="string" value="Failsafe"/>
    <property name="SessionName" type="string" value="Default"/>
    <property name="SaveOnExit" type="bool" value="false"/>
    <property name="AutoSave" type="bool" value="false"/>
  </property>
  <property name="sessions" type="empty">
    <property name="Failsafe" type="empty">
      <property name="IsFailsafe" type="bool" value="true"/>
      <property name="Count" type="int" value="5"/>
      <property name="Client0_Command" type="array">
        <value type="string" value="xfwm4"/>
      </property>
      <property name="Client0_PerScreen" type="bool" value="false"/>
      <property name="Client0_Priority" type="int" value="0"/>
      <property name="Client0_RestartStyle" type="string" value="Failsafe"/>
    </property>
    <property name="Default" type="empty">
      <property name="Clients" type="array">
        <value type="string" value="xfwm4"/>
        <value type="string" value="xfce4-panel"/>
        <value type="string" value="xfdesktop"/>
        <value type="string" value="thunar --daemon"/>
      </property>
    </property>
  </property>
  <property name="splash" type="empty">
    <property name="Engine" type="string" value="none"/>
  </property>
</channel>
EOF

# --- a panel that loads, and a desktop that is dark ------------------------
# The stock panel references applicationsmenu, which fails to load in this
# image and greets a new user with a "could not be loaded, remove it?" dialog.
# This panel names only plugins the image is guaranteed to carry, and the build
# fails if any of them is missing rather than shipping the dialog.
install -d "$ROOTFS/etc/xdg/xfce4/panel" "$ROOTFS/etc/xdg/xfce4/terminal"
CONF="$ROOTFS/etc/xdg/xfce4/xfconf/xfce-perchannel-xml"
install -d "$CONF"
cat > "$CONF/xfce4-panel.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xfce4-panel" version="1.0">
  <property name="configdir" type="string" value=""/>
  <property name="panels" type="array">
    <value type="int" value="1"/>
    <property name="panel-1" type="empty">
      <property name="position" type="string" value="p=6;x=0;y=0"/>
      <property name="length" type="double" value="100"/>
      <property name="position-locked" type="bool" value="true"/>
      <property name="size" type="uint" value="36"/>
      <property name="icon-size" type="uint" value="22"/>
      <property name="background-style" type="uint" value="0"/>
      <property name="background-rgba" type="array">
        <value type="double" value="0.070588"/>
        <value type="double" value="0.074510"/>
        <value type="double" value="0.090196"/>
        <value type="double" value="1.000000"/>
      </property>
      <property name="plugin-ids" type="array">
        <value type="int" value="1"/>
        <value type="int" value="2"/>
        <value type="int" value="3"/>
        <value type="int" value="4"/>
        <value type="int" value="5"/>
      </property>
    </property>
  </property>
  <property name="plugins" type="empty">
    <property name="plugin-1" type="string" value="whiskermenu"/>
    <property name="plugin-2" type="string" value="tasklist"/>
    <property name="plugin-3" type="string" value="separator"/>
    <property name="plugin-4" type="string" value="systray"/>
    <property name="plugin-5" type="string" value="clock"/>
  </property>
</channel>
XML

cat > "$ROOTFS/etc/xdg/xfce4/panel/default.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xfce4-panel" version="1.0">
  <property name="configdir" type="string" value=""/>
  <property name="panels" type="array">
    <value type="int" value="1"/>
    <property name="panel-1" type="empty">
      <property name="position" type="string" value="p=6;x=0;y=0"/>
      <property name="length" type="double" value="100"/>
      <property name="position-locked" type="bool" value="true"/>
      <property name="size" type="uint" value="36"/>
      <property name="plugin-ids" type="array">
        <value type="int" value="1"/>
        <value type="int" value="2"/>
        <value type="int" value="3"/>
        <value type="int" value="4"/>
        <value type="int" value="5"/>
      </property>
    </property>
  </property>
  <property name="plugins" type="empty">
    <property name="plugin-1" type="string" value="whiskermenu"/>
    <property name="plugin-2" type="string" value="tasklist"/>
    <property name="plugin-3" type="string" value="separator"/>
    <property name="plugin-4" type="string" value="systray"/>
    <property name="plugin-5" type="string" value="clock"/>
  </property>
</channel>
XML

# A plain dark wallpaper, generated here so the image carries its own look and
# does not depend on any upstream picture being installed.
install -d "$ROOTFS/usr/share/backgrounds"
python3 - "$ROOTFS/usr/share/backgrounds/exe2arm-dark.png" <<'PYPIC'
import struct, sys, zlib

width, height = 1080, 2400
top = (16, 18, 22)
bottom = (26, 30, 38)

def chunk(tag, data):
    payload = tag + data
    return struct.pack(">I", len(data)) + payload + struct.pack(">I", zlib.crc32(payload) & 0xFFFFFFFF)

rows = []
for y in range(height):
    t = y / (height - 1)
    r = int(top[0] + (bottom[0] - top[0]) * t)
    g = int(top[1] + (bottom[1] - top[1]) * t)
    b = int(top[2] + (bottom[2] - top[2]) * t)
    rows.append(b"\x00" + bytes([r, g, b]) * width)

raw = zlib.compress(b"".join(rows), 9)
png = (b"\x89PNG\r\n\x1a\n"
       + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
       + chunk(b"IDAT", raw)
       + chunk(b"IEND", b""))
with open(sys.argv[1], "wb") as handle:
    handle.write(png)
PYPIC

# A dark desktop that stays dark even if the monitor name is one xfdesktop does
# not recognise: the solid colour is the fallback, the picture is the intent.
cat > "$CONF/xfce4-desktop.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<channel name="xfce4-desktop" version="1.0">
  <property name="backdrop" type="empty">
    <property name="screen0" type="empty">
      <property name="monitor0" type="empty">
        <property name="workspace0" type="empty">
          <property name="last-image" type="string" value="/usr/share/backgrounds/exe2arm-dark.png"/>
          <property name="image-style" type="int" value="5"/>
          <property name="color-style" type="int" value="0"/>
          <property name="rgba1" type="array">
            <value type="double" value="0.062745"/>
            <value type="double" value="0.070588"/>
            <value type="double" value="0.086275"/>
            <value type="double" value="1.000000"/>
          </property>
        </property>
      </property>
    </property>
  </property>
  <property name="desktop-icons" type="empty">
    <property name="style" type="int" value="2"/>
    <property name="file-icons" type="empty">
      <property name="show-filesystem" type="bool" value="false"/>
      <property name="show-home" type="bool" value="true"/>
      <property name="show-trash" type="bool" value="false"/>
    </property>
  </property>
</channel>
XML

# The terminal palette Kali already ships is the dark one; take it if present.
if [ -f "$ROOTFS/usr/share/kali-themes/etc/xdg/xfce4/terminal/terminalrc" ]; then
  cp "$ROOTFS/usr/share/kali-themes/etc/xdg/xfce4/terminal/terminalrc" \
     "$ROOTFS/etc/xdg/xfce4/terminal/terminalrc"
fi

for d in "$ROOTFS/root" "$ROOTFS/etc/skel"; do
  install -d "$d/.config/xfce4/xfconf/xfce-perchannel-xml"
  cp "$ROOTFS/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/"*.xml \
     "$d/.config/xfce4/xfconf/xfce-perchannel-xml/" 2>/dev/null || true
done

# --- the look --------------------------------------------------------------
# One coherent identity for the whole desktop, applied from one palette file.
# The theme lives in the image so it can be switched on the device, and the
# build applies one direction now so a fresh install already looks deliberate.
THEME_DIR="$(dirname "$(readlink -f "$0")")/theme"
if [ -d "$THEME_DIR" ]; then
  install -d "$ROOTFS/usr/local/share/exe2arm/theme"
  install -m 0755 "$THEME_DIR/apply-theme.sh" "$ROOTFS/usr/local/share/exe2arm/theme/apply-theme.sh"
  install -m 0644 "$THEME_DIR/palette.env" "$ROOTFS/usr/local/share/exe2arm/theme/palette.env"
  install -m 0755 "$THEME_DIR/make-wallpaper.py" "$ROOTFS/usr/local/share/exe2arm/theme/make-wallpaper.py"
  install -m 0755 "$THEME_DIR/apply-theme.sh" "$ROOTFS/usr/local/bin/exe2arm-theme"
  EXE2ARM_THEME="${EXE2ARM_THEME:-calm}"
  bash "$THEME_DIR/apply-theme.sh" "$EXE2ARM_THEME" "$ROOTFS" \
    || die "the $EXE2ARM_THEME theme did not apply"
  # The installed copy is a different file from the one in the repository: it
  # finds palette.env in the share directory. Run it, so a path bug is caught
  # here instead of on the phone.
  chroot "$ROOTFS" /usr/local/bin/exe2arm-theme "$EXE2ARM_THEME" >/dev/null \
    || die "the installed theme switcher does not work"
  # An unparseable panel file is invisible: the panel starts with nothing on it
  # and the desktop looks bare. Parse every config the theme wrote, and insist
  # the panel actually has a panel with plugins in it.
  python3 - "$ROOTFS" <<'PYCHECK'
import glob, sys, xml.etree.ElementTree as ET
root = sys.argv[1]
files = glob.glob(f"{root}/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/*.xml")
files.append(f"{root}/etc/xdg/xfce4/panel/default.xml")
for path in files:
    try:
        ET.parse(path)
    except Exception as error:
        sys.exit(f"theme wrote invalid XML at {path}: {error}")
panel = ET.parse(f"{root}/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-panel.xml")
ids = panel.findall(".//property[@name='plugin-ids']/value")
if len(ids) < 2:
    sys.exit("the panel config has no plugins, so the desktop would come up bare")
print(f"theme config is valid: {len(files)} files, {len(ids)} panel plugins")
PYCHECK
  log "applied the $EXE2ARM_THEME theme"
fi

# GTK theme for a fresh user, written where GTK looks before any session runs.
for d in "$ROOTFS/root" "$ROOTFS/etc/skel"; do
  install -d "$d/.config/gtk-3.0" "$d/.config/gtk-2.0"
  cat > "$d/.config/gtk-3.0/settings.ini" <<'GTK'
[Settings]
gtk-theme-name=Kali-Dark
gtk-icon-theme-name=Flat-Remix-Blue-Dark
gtk-font-name=Noto Sans 10
gtk-application-prefer-dark-theme=1
gtk-cursor-theme-name=Adwaita
GTK
  cat > "$d/.config/gtk-2.0/gtkrc" <<'GTK2'
gtk-theme-name="Kali-Dark"
gtk-icon-theme-name="Flat-Remix-Blue-Dark"
gtk-font-name="Noto Sans 10"
GTK2
done

cat > "$ROOTFS/usr/local/bin/xfce-dpi-autoset" <<'EOF'
#!/bin/sh
# Pick a font DPI from the actual screen size so the desktop is readable on a
# phone panel without touching it by hand.
conf="$HOME/.config/xfce4/xfconf/xfce-perchannel-xml/xsettings.xml"
[ -f "$conf" ] || exit 0
dpi=$(/usr/local/bin/hw-detect --dpi 2>/dev/null || echo 0)
[ "${dpi:-0}" -gt 0 ] 2>/dev/null || exit 0
sed -i "s|<property name=\"DPI\" type=\"int\" value=\"[0-9-]*\"/>|<property name=\"DPI\" type=\"int\" value=\"$dpi\"/>|" "$conf"
EOF
chmod 0755 "$ROOTFS/usr/local/bin/xfce-dpi-autoset"

# --- Wine, hidden and transparent -----------------------------------------
log "installing the custom Wine"
install -d "$ROOTFS/opt/wine-custom"
tar -C "$ROOTFS/opt/wine-custom" --numeric-owner -xJf "$WINE_ARCHIVE"

chroot "$ROOTFS" /bin/bash -euo pipefail <<'CHROOT'
set -e
WINE_ROOT=/opt/wine-custom
[ -x "$WINE_ROOT/wine/bin/wine" ] || { echo "wine tree missing at $WINE_ROOT" >&2; exit 1; }
mkdir -p /opt/wine-custom/bin
ln -sf /opt/wine-custom/wine/bin/wine /opt/wine-custom/bin/wine
ln -sf /opt/wine-custom/wine/bin/wineboot /opt/wine-custom/bin/wineboot 2>/dev/null || true
chmod 0755 /opt/wine-custom/wine-env.sh
# A base prefix, created once at build time so the first .exe a user opens does
# not pay for wineboot.
export HOME=/root
. /opt/wine-custom/wine-env.sh
WINEPREFIX=/opt/wine-custom/prefix WINEDLLOVERRIDES="mscoree,mshtml=" \
  /opt/wine-custom/wine/bin/wineboot -u >/dev/null 2>&1 || \
  echo "warning: wineboot did not complete at build time; it will run on first use" >&2
chmod -R a+rX /opt/wine-custom/prefix 2>/dev/null || true
# Wine's loader and builtin dlls are looked up at the prefix it was configured
# with (/usr), so point those paths at the tree we actually shipped.
mkdir -p /usr/lib
[ -e /usr/lib/wine ] || ln -sfn /opt/wine-custom/wine/lib/wine /usr/lib/wine
[ -e /usr/bin/wine ] || ln -sfn /opt/wine-custom/wine/bin/wine /usr/bin/wine
[ -e /usr/bin/wineserver ] || ln -sfn /opt/wine-custom/wine/bin/wineserver /usr/bin/wineserver
CHROOT

# --- binfmt_misc and the .exe association ---------------------------------
log "registering .exe handling (binfmt_misc + Thunar)"
install -m 0755 "$(dirname "$(readlink -f "$0")")/exe-launcher" "$ROOTFS/usr/local/bin/exe-launcher"
install -m 0644 "$(dirname "$(readlink -f "$0")")/binfmt-wine.conf" "$ROOTFS/usr/lib/binfmt.d/wine.conf" 2>/dev/null || {
  install -d "$ROOTFS/usr/lib/binfmt.d"
  install -m 0644 "$(dirname "$(readlink -f "$0")")/binfmt-wine.conf" "$ROOTFS/usr/lib/binfmt.d/wine.conf"
}
install -m 0755 "$(dirname "$(readlink -f "$0")")/register-binfmt.sh" "$ROOTFS/usr/local/bin/register-binfmt.sh"

# A handler with NoDisplay=true: .exe opens in Wine, nothing appears in the
# menus.
install -d "$ROOTFS/usr/share/applications"
cat > "$ROOTFS/usr/share/applications/wine-exe.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=Windows program
Exec=/usr/local/bin/exe-launcher %f
MimeType=application/x-ms-dos-executable;application/x-msdownload;application/vnd.microsoft.portable-executable;
NoDisplay=true
Terminal=false
Categories=Utility;
EOF

cat > "$ROOTFS/usr/share/mime/packages/wine-exe.xml" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<mime-info xmlns="http://www.freedesktop.org/standards/shared-mime-info">
  <mime-type type="application/x-ms-dos-executable">
    <comment>Windows executable</comment>
    <magic priority="60">
      <match value="MZ" type="string" offset="0"/>
    </magic>
    <glob pattern="*.exe"/>
  </mime-type>
</mime-info>
EOF

chroot "$ROOTFS" /bin/bash -euo pipefail <<'CHROOT'
update-mime-database /usr/share/mime >/dev/null 2>&1 || true
update-desktop-database /usr/share/applications >/dev/null 2>&1 || true
xdg-mime default wine-exe.desktop application/x-ms-dos-executable 2>/dev/null || true
# The browser is what the "web browser" menu entry opens, so it has to be the
# default handler for a link, not merely installed.
xdg-settings set default-web-browser firefox-esr.desktop >/dev/null 2>&1 || true
xdg-mime default firefox-esr.desktop x-scheme-handler/http >/dev/null 2>&1 || true
xdg-mime default firefox-esr.desktop x-scheme-handler/https >/dev/null 2>&1 || true
xdg-mime default firefox-esr.desktop text/html >/dev/null 2>&1 || true
xdg-mime default libreoffice-writer.desktop application/msword >/dev/null 2>&1 || true
xdg-mime default libreoffice-writer.desktop application/vnd.oasis.opendocument.text >/dev/null 2>&1 || true
xdg-mime default libreoffice-calc.desktop application/vnd.oasis.opendocument.spreadsheet >/dev/null 2>&1 || true
# Thunar paints a hard-coded "you are using the root account" banner whenever it
# runs as root, and this desktop runs as root, so the file manager is pcmanfm:
# same job, no warning about a situation that is not going to change.
xdg-mime default pcmanfm.desktop inode/directory >/dev/null 2>&1 || true
# The XFCE menu opens whatever the default browser entry names, and Kali ships
# its own default-browser.desktop, so point the alternative and the per-user
# list at Firefox as well instead of relying on one of them alone.
mkdir -p /root/.config
cat > /root/.config/mimeapps.list <<'MIMEAPPS'
[Default Applications]
x-scheme-handler/http=firefox-esr.desktop
x-scheme-handler/https=firefox-esr.desktop
text/html=firefox-esr.desktop
MIMEAPPS
cp /root/.config/mimeapps.list /etc/xdg/mimeapps.list 2>/dev/null || true
# Thunar paints an orange "you are using the root account" banner across its
# window, which is the loudest thing on a fresh desktop. Turn it off if the
# setting exists in this Thunar.
xfconf-query -c thunar -p /misc-root-warning -n -t bool -s false >/dev/null 2>&1 || true
xfconf-query -c thunar -p /misc-single-click -n -t bool -s false >/dev/null 2>&1 || true
# Thunar hard-codes that banner when it runs as root, and the guest does run as
# root. There is no setting for it, so it is styled away: the bar takes the
# window colour and its text the same, which leaves the window clean without
# touching any other infobar in any other program.
cat >> /etc/gtk-3.0/gtk.css <<'CSS'

/* The root-account banner in Thunar: same colour as the window it sits in. */
/* Thunar's banner is a GtkInfoBar at the top of its window. Name the window
   class the way GTK names it, and fall back to any info bar in a Thunar
   window, which is the same widget either way. */
window.ThunarWindow infobar,
window.thunar infobar,
window.ThunarWindow infobar > revealer > box,
window.thunar infobar > revealer > box {
  background-image: none;
  background-color: @theme_bg_color;
  border-color: @theme_bg_color;
  box-shadow: none;
}
window.ThunarWindow infobar label,
window.thunar infobar label { color: @theme_bg_color; }
CSS
update-alternatives --set x-www-browser /usr/bin/firefox-esr >/dev/null 2>&1 || true
# Kali's own default-browser helper reads the user out of $XAUTHORITY and then
# calls runuser. With no X authority file, which is the normal case here, find
# walks the filesystem and runuser fails, so the Web Browser entry opens
# nothing. The alternatives system already knows the browser, so replace the
# helper with one that just runs it.
cat > /usr/share/kali-themes/default-browser <<'BROWSER'
#!/bin/sh
# Runs whatever the x-www-browser alternative points at, which this image sets
# to Firefox. Kali's original helper guessed a user from $XAUTHORITY and failed
# when there was none.
exec x-www-browser "$@"
BROWSER
chmod 0755 /usr/share/kali-themes/default-browser
# Firefox's first run builds a profile and can stop on a "set as default
# browser" prompt, which on a phone under emulation is a stall the user sees as
# a hang. Seed the profile with those decisions already made.
mkdir -p /root/.mozilla/firefox/exe2arm.default
cat > /root/.mozilla/firefox/profiles.ini <<'PROFILES'
[Profile0]
Name=exe2arm
IsRelative=0
Path=/root/.mozilla/firefox/exe2arm.default
Default=1

[General]
StartWithLastProfile=1
Version=2
PROFILES
cat > /root/.mozilla/firefox/exe2arm.default/user.js <<'USERJS'
// Decided at build time so the first start does not stop to ask.
user_pref("browser.shell.checkDefaultBrowser", false);
user_pref("browser.startup.homepage_override.mstone", "ignore");
user_pref("browser.aboutwelcome.enabled", false);
user_pref("datareporting.policy.dataSubmissionEnabled", false);
user_pref("toolkit.telemetry.enabled", false);
user_pref("app.update.enabled", false);
user_pref("browser.startup.page", 0);
USERJS
# Build the font, icon and linker caches now rather than on the phone's first
# start: that is most of the difference between a slow and a quick session.
fc-cache -f >/dev/null 2>&1 || true
gtk-update-icon-cache -f -t /usr/share/icons/* >/dev/null 2>&1 || true
ldconfig 2>/dev/null || true
CHROOT

# --- the desktop has to be able to start on its own ------------------------
log "checking the desktop pieces"
PLUGIN_DIR="$(ls -d "$ROOTFS"/usr/lib/*/xfce4/panel/plugins 2>/dev/null | head -1)"
[ -n "$PLUGIN_DIR" ] || die "no xfce4 panel plugin directory in the image"
for plugin in whiskermenu tasklist separator systray clock; do
  [ -f "$PLUGIN_DIR/lib$plugin.so" ] \
    || die "the panel configuration names $plugin but the image has no lib$plugin.so"
done
[ -d "$ROOTFS/usr/share/themes/Kali-Dark" ] || die "Kali-Dark theme is not in the image"
[ -d "$ROOTFS/usr/share/icons/Flat-Remix-Blue-Dark" ] || die "the dark icon theme is not in the image"
[ -s "$ROOTFS/usr/share/backgrounds/exe2arm-${EXE2ARM_THEME:-calm}.png" ] \
  || [ -s "$ROOTFS/usr/share/backgrounds/exe2arm-dark.png" ] \
  || die "the wallpaper was not generated"

# The guest is a device, not the machine it was built on. Without this the
# terminal prompt shows the build runner's hostname.
printf 'exe2arm\n' > "$ROOTFS/etc/hostname"
if ! grep -q '\bexe2arm\b' "$ROOTFS/etc/hosts" 2>/dev/null; then
  printf '127.0.1.1\texe2arm\n' >> "$ROOTFS/etc/hosts"
fi

# A browser and an office suite are the two things a person opens first, so
# check them by name after the install rather than trusting the package list.
log "checking the programs a person would look for"
[ -x "$ROOTFS/usr/bin/firefox-esr" ] || die "firefox-esr is not in the image"
[ -x "$ROOTFS/usr/bin/libreoffice" ] || die "libreoffice is not in the image"
for app in firefox-esr.desktop libreoffice-writer.desktop libreoffice-calc.desktop; do
  entry="$ROOTFS/usr/share/applications/$app"
  [ -f "$entry" ] || die "the menu has no $app, so nothing would launch"
  exec_line="$(awk -F= '/^Exec=/{print $2; exit}' "$entry")"
  binary="$(printf '%s' "$exec_line" | sed 's/^env //; s/%[a-zA-Z]//g' | awk '{print $1}')"
  case "$binary" in
    /*) [ -x "$ROOTFS$binary" ] || die "$app points at $binary, which is not in the image" ;;
    *) [ -n "$binary" ] || die "$app has no Exec line"
       if [ ! -x "$ROOTFS/usr/bin/$binary" ] \
          && [ ! -x "$ROOTFS/usr/local/bin/$binary" ] \
          && [ ! -x "$ROOTFS/bin/$binary" ]; then
         die "$app points at $binary, which is not in the image"
       fi ;;
  esac
done

# xfconfd is started by D-Bus through a service file. Without it xfce4-session
# gives up before the panel ever appears.
XFCONFD="$(ls "$ROOTFS"/usr/lib/*/xfce4/xfconf/xfconfd 2>/dev/null | head -1)"
if [ -n "$XFCONFD" ]; then
  SERVICE="$ROOTFS/usr/share/dbus-1/services/org.xfce.Xfconf.service"
  if [ ! -f "$SERVICE" ]; then
    install -d "$(dirname "$SERVICE")"
    printf '[D-BUS Service]\nName=org.xfce.Xfconf\nExec=%s\n' \
      "/${XFCONFD#$ROOTFS/}" > "$SERVICE"
    log "wrote the missing xfconfd D-Bus service file"
  fi
  EXEC="$(awk -F= '/^Exec=/{print $2}' "$SERVICE" | head -1)"
  [ -x "$ROOTFS$EXEC" ] || die "the xfconf D-Bus service points at $EXEC, which is not in the image"
else
  die "xfconfd is not in the image"
fi

# --- Rust core -------------------------------------------------------------
if [ -n "$RUST_DIR" ]; then
  log "installing the Rust core from $RUST_DIR"
  install -d "$ROOTFS/usr/local/bin" "$ROOTFS/usr/local/share"
  for b in hw-detect core-supervisor; do
    if [ -f "$RUST_DIR/$b" ]; then
      install -m 0755 "$RUST_DIR/$b" "$ROOTFS/usr/local/bin/$b"
      # Static-ish: keep a copy of what it links against for the record.
      file "$RUST_DIR/$b" >> "$ROOTFS/usr/local/share/rust-core.txt" 2>/dev/null || true
    fi
  done
fi

install -m 0755 "$(dirname "$(readlink -f "$0")")/start-desktop.sh" "$ROOTFS/usr/local/bin/start-desktop.sh"
install -m 0755 "$(dirname "$(readlink -f "$0")")/gpu-setup.sh" "$ROOTFS/usr/local/bin/gpu-setup"
install -m 0755 "$(dirname "$(readlink -f "$0")")/audio-setup.sh" "$ROOTFS/usr/local/bin/audio-setup"
install -m 0755 "$(dirname "$(readlink -f "$0")")/exe2arm-wallpaper.sh" "$ROOTFS/usr/local/bin/exe2arm-wallpaper"
install -m 0755 "$(dirname "$(readlink -f "$0")")/exe2arm-panel.sh" "$ROOTFS/usr/local/bin/exe2arm-panel"

# PulseAudio runs in system mode here, because the desktop runs as root and a
# per-user daemon refuses to start as root. System mode needs a socket clients
# can reach without a login session, and a sink that exists even when the phone
# exposes no sound card, so nothing that asks for audio stalls.
SYSTEM_PA="$ROOTFS/etc/pulse/system.pa"
if [ -f "$SYSTEM_PA" ]; then
  grep -q 'socket=/run/pulse/native' "$SYSTEM_PA" \
    || printf 'load-module module-native-protocol-unix auth-anonymous=1 socket=/run/pulse/native\n' >> "$SYSTEM_PA"
  grep -q 'module-always-sink' "$SYSTEM_PA" \
    || printf 'load-module module-always-sink\n' >> "$SYSTEM_PA"
else
  die "the image has no /etc/pulse/system.pa, so system-mode audio cannot be configured"
fi
printf 'PULSE_SERVER=unix:/run/pulse/native\n' > "$ROOTFS/etc/environment"
mkdir -p "$ROOTFS/etc/profile.d"
cat > "$ROOTFS/etc/profile.d/90-exe2arm-audio.sh" <<'PROFILE'
# The sound server is a system instance; every program needs to know where it is.
export PULSE_SERVER="${PULSE_SERVER:-unix:/run/pulse/native}"
PROFILE

# --- the graphics stack has to be able to reach a phone's GPU --------------
# A phone exposes its GPU as kgsl (Qualcomm Adreno), mali (ARM) or a plain DRM
# node. Mesa only drives those if the matching back ends and Vulkan drivers are
# actually in the image, so check for them by name instead of trusting the
# package list.
log "checking the GPU back ends"
DRI_DIR="$(ls -d "$ROOTFS"/usr/lib/*/dri 2>/dev/null | head -1)"
[ -n "$DRI_DIR" ] || die "there is no Mesa DRI directory in the image"
for drv in kgsl_dri.so msm_dri.so panfrost_dri.so panthor_dri.so swrast_dri.so; do
  [ -f "$DRI_DIR/$drv" ] || die "Mesa is missing $drv, so a phone GPU could not be driven"
done
ICD_DIR="$(ls -d "$ROOTFS"/usr/share/vulkan/icd.d 2>/dev/null | head -1)"
[ -n "$ICD_DIR" ] || die "there are no Vulkan drivers in the image"
for icd in freedreno panfrost lvp; do
  ls "$ICD_DIR/$icd"_icd*.json >/dev/null 2>&1 \
    || die "Vulkan is missing the $icd driver"
done
[ -x "$ROOTFS/usr/bin/vulkaninfo" ] || die "vulkaninfo is not in the image, so Vulkan cannot be checked on the phone"
[ -x "$ROOTFS/usr/bin/glxinfo" ] || die "glxinfo is not in the image, so OpenGL cannot be checked on the phone"

# --- finish ----------------------------------------------------------------
log "cleaning up inside the rootfs"
chroot "$ROOTFS" /bin/bash -euo pipefail <<'CHROOT'
rm -rf /root/.cache /tmp/* /var/tmp/* 2>/dev/null || true
apt-get clean
rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*.deb 2>/dev/null || true
CHROOT

for m in "${MOUNTS[@]}"; do umount -lf "$m" 2>/dev/null || true; done
MOUNTS=()

# One plain tar, then two compressed copies. The phone unpacks zstd several
# times faster than xz for the same archive, so the app gets a .tar.zst and the
# .tar.xz stays for people and scripts.
log "packing the rootfs"
TARBALL="$WORK/rootfs.tar"
tar --numeric-owner --xattrs --xattrs-include='*' -cf "$TARBALL" -C "$ROOTFS" .
log "compressing with xz -T0 -6"
xz -T0 -6 -c "$TARBALL" > "$OUT_DIR/kali-custom-rootfs.tar.xz"
log "compressing with zstd -T0 -19"
zstd -T0 -19 --long=27 -q -f -o "$OUT_DIR/kali-custom-rootfs.tar.zst" "$TARBALL"
rm -f "$TARBALL"
# One line per sidecar. A sidecar that lists a second file fails sha256sum -c
# when only the file it names is present, which is how the app checks it.
( cd "$OUT_DIR" && sha256sum kali-custom-rootfs.tar.xz > kali-custom-rootfs.tar.xz.sha256 )
# One checksum file per archive as well, so a client that fetches the .tar.zst
# has something with exactly its name to verify against.
( cd "$OUT_DIR" && sha256sum kali-custom-rootfs.tar.zst > kali-custom-rootfs.tar.zst.sha256 )

log "done"
ls -lh "$OUT_DIR"/kali-custom-rootfs.tar.*
cat "$OUT_DIR/kali-custom-rootfs.tar.xz.sha256"
