# wine-env.sh — source this, or let bin/wine-custom source it for you.
#
# Sets the environment this Wine build was tuned for: quiet logs, the fast
# wineserver sync paths with a fallback when the kernel cannot support them,
# and balanced Box64 dynarec defaults for a big.LITTLE phone.
#
#   . /opt/wine-custom/wine-env.sh
#   wine-custom notepad.exe

_wine_root=$(cd "$(dirname "${BASH_SOURCE:-$0}")" 2>/dev/null && pwd)
[ -n "${_wine_root:-}" ] || _wine_root=/opt/wine-custom

# --- Wine itself ------------------------------------------------------------
export WINEDEBUG="${WINEDEBUG:--all}"
export WINEDLLOVERRIDES="${WINEDLLOVERRIDES:-winemenubuilder.exe=d}"
export WINEPREFIX="${WINEPREFIX:-$HOME/.wine-custom}"

# esync/fsync are compiled into this Wine; these switch them on. The fallback is
# automatic inside Wine: if the kernel has no futex2 (fsync) or the eventfd
# limits are wrong (esync), wineserver silently uses its old path, so both can
# stay set.
export WINEESYNC="${WINEESYNC:-1}"
export WINEFSYNC="${WINEFSYNC:-1}"

# Do not let Wine try to raise its own limits beyond what the phone allows.
export WINEDEBUG_NOFIXME="${WINEDEBUG_NOFIXME:-1}"

# --- Box64 (x86 and x86_64 Windows binaries are translated by Box64) --------
if [ -z "${BOX64_NOBANNER:-}" ]; then
  export BOX64_NOBANNER=1
  export BOX64_LOG=0
fi
if [ -z "${BOX64_DYNAREC:-}" ]; then
  export BOX64_DYNAREC=1
  export BOX64_DYNAREC_BIGBLOCK="${BOX64_DYNAREC_BIGBLOCK:-2}"
  export BOX64_DYNAREC_SAFEFLAGS="${BOX64_DYNAREC_SAFEFLAGS:-1}"
  export BOX64_DYNAREC_STRONGMEM="${BOX64_DYNAREC_STRONGMEM:-1}"
  export BOX64_DYNAREC_FASTNAN="${BOX64_DYNAREC_FASTNAN:-1}"
  export BOX64_DYNAREC_FASTROUND="${BOX64_DYNAREC_FASTROUND:-1}"
  export BOX64_DYNAREC_CALLRET="${BOX64_DYNAREC_CALLRET:-1}"
  export BOX64_DYNAREC_BLEEDING_EDGE="${BOX64_DYNAREC_BLEEDING_EDGE:-0}"
  export BOX64_DYNAREC_DF="${BOX64_DYNAREC_DF:-0}"
  # 32-bit Windows programs lean on x87; keep its precision exact.
  export BOX64_DYNAREC_X87DOUBLE="${BOX64_DYNAREC_X87DOUBLE:-1}"
fi

# --- Where this copy actually is -------------------------------------------
# Wine remembers the prefix it was built with (/usr), so a tree that has been
# unpacked anywhere else has to be told where its loader and its builtin dlls
# live, or every Windows program dies with c0000135.
if [ -d "$_wine_root/wine/lib/wine" ]; then
  export WINELOADER="$_wine_root/wine/bin/wine"
  export WINEDLLPATH="$_wine_root/wine/lib/wine"
fi

# --- Paths ------------------------------------------------------------------
case ":$PATH:" in
  *":$_wine_root/bin:"*) ;;
  *) PATH="$_wine_root/bin:$PATH" ;;
esac
export PATH

# Box64 looks for its own libraries next to itself; keep that working wherever
# the tree was unpacked.
if [ -d "$_wine_root/lib" ]; then
  case ":${LD_LIBRARY_PATH:-}:" in
    *":$_wine_root/lib:"*) ;;
    *) LD_LIBRARY_PATH="$_wine_root/lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" ;;
  esac
  export LD_LIBRARY_PATH
fi

unset _wine_root
