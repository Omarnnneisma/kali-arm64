#!/bin/bash
# Build the module against a specific kernel tree.
#
#   ./build.sh /path/to/linux [aarch64-linux-gnu-]
#
# The kernel tree must have been configured with CONFIG_RUST=y, and the rustc
# and bindgen versions it was built with must be the ones on PATH: a Rust module
# is not ABI-stable across either.
set -euo pipefail

KERNEL_DIR="${1:?usage: build.sh <kernel-tree> [cross-prefix]}"
CROSS="${2:-}"

if [ ! -f "$KERNEL_DIR/.config" ]; then
  echo "error: $KERNEL_DIR is not a configured kernel tree" >&2
  exit 1
fi
if ! grep -q '^CONFIG_RUST=y' "$KERNEL_DIR/.config"; then
  echo "error: that kernel was built without CONFIG_RUST, so it cannot load Rust modules" >&2
  echo "       rebuild it with CONFIG_RUST=y and a matching rustc/bindgen" >&2
  exit 1
fi

make -C "$KERNEL_DIR" M="$PWD" ARCH=arm64 CROSS_COMPILE="$CROSS" modules
ls -l kali_topology.ko
