#!/bin/sh
# Register the .exe handler with binfmt_misc.
#
# This is what makes `./app.exe` work from a terminal, with no wrapper in front
# of it. binfmt_misc needs a kernel module and root: it works in the chroot
# mode, and it is unavailable under proot (proot cannot mount filesystems), so
# there the desktop association and exe-launcher cover the same ground.
set -e

CONF="${BINFMT_CONF:-/usr/lib/binfmt.d/wine.conf}"

register_one() {
  entry="$1"
  [ -d /proc/sys/fs/binfmt_misc ] || return 1
  grep -q binfmt_misc /proc/mounts 2>/dev/null || mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc 2>/dev/null || return 1
  name=$(echo "$entry" | cut -d: -f2)
  if [ -f "/proc/sys/fs/binfmt_misc/$name" ]; then
    return 0
  fi
  echo "$entry" > /proc/sys/fs/binfmt_misc/register 2>/dev/null || return 1
  return 0
}

status=0
while IFS= read -r line; do
  case "$line" in
    ''|'#'*) continue ;;
  esac
  if ! register_one "$line"; then
    status=1
  fi
done < "$CONF"

if [ "$status" = "0" ]; then
  echo "binfmt_misc: Windows executables now run through Wine"
else
  echo "binfmt_misc: not available here (proot cannot mount it)." >&2
  echo "  .exe files still open through exe-launcher and the desktop association." >&2
fi
exit 0
