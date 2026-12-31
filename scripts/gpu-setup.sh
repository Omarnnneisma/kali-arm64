#!/bin/sh
# gpu-setup: work out which GPU this device actually has, prove whether it
# renders, and say so plainly.
#
# A phone's GPU is reachable in three ways from a Linux userspace:
#   /dev/kgsl-3d0   Qualcomm Adreno through the kgsl kernel driver (Mesa's
#                   freedreno backend, kgsl_dri.so and libvulkan_freedreno.so)
#   /dev/mali0      ARM Mali (Mesa's panfrost or panthor, by kernel generation)
#   /dev/dri/*      any GPU behind a normal DRM node, which is what most
#                   mainline phone kernels expose for both of the above
# If none of them is there, the honest answer is software rendering, and this
# says that instead of naming a GPU that cannot be used.
#
# It writes what it found to /etc/exe2arm/gpu.json so the app and hw-detect can
# read the same facts without probing again.

set -u

STRICT=0
QUIET=0
for arg in "$@"; do
  case "$arg" in
    --strict) STRICT=1 ;;
    --quiet) QUIET=1 ;;
    -h|--help)
      cat <<'USAGE'
gpu-setup [--quiet] [--strict]

Reports the GPU device nodes, the kernel driver behind them, the OpenGL
renderer and the Vulkan device, then states whether rendering is on hardware or
in software. --strict exits 1 when there is no usable hardware GPU, which is
what a test wants and what a "is the GPU working" question needs. --quiet only
writes the JSON file.
USAGE
      exit 0 ;;
  esac
done

say() { [ "$QUIET" = "1" ] || printf '%s\n' "$*"; }

STATE_DIR=/etc/exe2arm
JSON="$STATE_DIR/gpu.json"
mkdir -p "$STATE_DIR" 2>/dev/null || JSON=/tmp/gpu.json

# --- 1. which device nodes exist -------------------------------------------
NODES=""
for node in /dev/kgsl-3d0 /dev/mali0 /dev/dri/renderD128 /dev/dri/card0; do
  [ -e "$node" ] && NODES="$NODES $node"
done
NODES=$(echo "$NODES" | sed 's/^ *//')

# --- 2. which kernel driver sits behind them -------------------------------
DRIVERS=""
for link in /sys/class/drm/renderD*/device/driver \
            /sys/class/drm/card*/device/driver \
            /sys/class/kgsl/kgsl-3d0/device/driver; do
  [ -e "$link" ] || continue
  name=$(basename "$(readlink -f "$link" 2>/dev/null)" 2>/dev/null)
  [ -n "$name" ] || continue
  case " $DRIVERS " in *" $name "*) ;; *) DRIVERS="$DRIVERS $name" ;; esac
done
DRIVERS=$(echo "$DRIVERS" | sed 's/^ *//')

# The GPU model, when the kernel is willing to say.
MODEL=""
for f in /sys/class/kgsl/kgsl-3d0/gpu_model \
         /sys/class/drm/renderD128/device/of_node/compatible; do
  [ -r "$f" ] || continue
  MODEL=$(tr -d '\0' < "$f" 2>/dev/null | head -1)
  [ -n "$MODEL" ] && break
done

# --- 3. what actually renders ----------------------------------------------
GL_RENDERER=""
if command -v glxinfo >/dev/null 2>&1 && [ -n "${DISPLAY:-}" ]; then
  GL_RENDERER=$(glxinfo -B 2>/dev/null \
    | sed -n 's/^ *OpenGL renderer string: *//p' | head -1)
fi

VK_DEVICE=""
if command -v vulkaninfo >/dev/null 2>&1; then
  VK_OUT=$(vulkaninfo --summary 2>&1 || true)
  # vulkaninfo pads the field names with spaces, and the driver line is the
  # useful one when the device name is generic, so take whichever is there.
  VK_DEVICE=$(printf '%s\n' "$VK_OUT" \
    | sed -n 's/^[[:space:]]*deviceName[[:space:]]*=[[:space:]]*//p' | head -1)
  if [ -z "$VK_DEVICE" ]; then
    VK_DEVICE=$(printf '%s\n' "$VK_OUT" \
      | sed -n 's/^[[:space:]]*driverName[[:space:]]*=[[:space:]]*//p' | head -1)
  fi
fi

is_software() {
  case "$1" in
    *llvmpipe*|*softpipe*|*swrast*|*lavapipe*|*SwiftShader*) return 0 ;;
  esac
  return 1
}

# --- 4. the verdict --------------------------------------------------------
VERDICT=software
WHY="no GPU device node was found, so rendering is in software"

if [ -n "$NODES" ]; then
  if [ -n "$GL_RENDERER" ] && ! is_software "$GL_RENDERER"; then
    VERDICT=hardware
    WHY="OpenGL is running on $GL_RENDERER"
  elif [ -n "$VK_DEVICE" ] && ! is_software "$VK_DEVICE"; then
    VERDICT=hardware
    WHY="Vulkan is running on $VK_DEVICE"
  else
    VERDICT=unproven
    WHY="a GPU node is present ($NODES, driver ${DRIVERS:-unknown}) but nothing rendered on it yet"
  fi
fi

say "gpu nodes:   ${NODES:-none}"
say "kernel driver: ${DRIVERS:-unknown}"
[ -n "$MODEL" ] && say "gpu model:   $MODEL"
say "opengl:      ${GL_RENDERER:-not measured}"
say "vulkan:      ${VK_DEVICE:-not measured}"
say "verdict:     $VERDICT ($WHY)"

json_escape() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g'; }
cat > "$JSON" <<JSONEOF
{
  "nodes": "$(json_escape "$NODES")",
  "kernel_driver": "$(json_escape "$DRIVERS")",
  "model": "$(json_escape "$MODEL")",
  "opengl_renderer": "$(json_escape "$GL_RENDERER")",
  "vulkan_device": "$(json_escape "$VK_DEVICE")",
  "verdict": "$VERDICT",
  "why": "$(json_escape "$WHY")"
}
JSONEOF

[ "$STRICT" = "1" ] && [ "$VERDICT" != "hardware" ] && exit 1
exit 0
