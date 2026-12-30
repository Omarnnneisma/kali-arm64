# rust-kernel-mod — a Rust kernel module template

This is the kernel-side half of the project: a minimal, correct Rust-for-Linux
module that reports the phone's CPU topology to userspace, plus the build
plumbing needed to load it on a device that boots a kernel built with Rust
support.

It is a **template**, not a replacement for the running kernel. Two reasons:

1. A module only loads into the kernel it was built against. The ABI for Rust
   modules changes with the kernel version and with the exact `rustc` the kernel
   was built with, so this tree builds against *your* kernel headers, not mine.
2. Android phones ship kernels without `CONFIG_RUST`, and a module cannot add
   Rust support to a running kernel.

What it gives you, once the kernel supports it:

- `/sys/kernel/kali_topology/performance_mask` — the mask the desktop and Wine
  should be pinned to, computed in-kernel from the real CPU capacity data rather
  than guessed from cpufreq.
- `/sys/kernel/kali_topology/cores` — number of online CPUs.

## Files

    Kconfig              the option to add to drivers/Kconfig
    Makefile             the module build, for an out-of-tree build
    topology.rs          the module itself
    build.sh             build against the headers of a given kernel tree
    README.md            this file

## Building

Out-of-tree, against a kernel tree that was configured with Rust support:

    # kernel side: needs CONFIG_RUST=y and rustc/clang/bindgen of the right version
    make -C /path/to/linux M=$PWD modules

or with the helper:

    ./build.sh /path/to/linux [target-triple]

The module lands as `kali_topology.ko`. Load it with:

    insmod kali_topology.ko
    cat /sys/kernel/kali_topology/performance_mask

## In-tree

Copy the three files into the kernel tree:

    cp topology.rs  /path/to/linux/drivers/kali_topology.rs
    cp Kconfig      /path/to/linux/drivers/Kconfig.kali_topology
    cp Makefile     /path/to/linux/drivers/Makefile.kali_topology

then add to `drivers/Kconfig`:

    source "drivers/Kconfig.kali_topology"

and to `drivers/Makefile`:

    obj-$(CONFIG_KALI_TOPOLOGY) += kali_topology.o

## Why a module at all

`hw-detect` in userspace already reads `/sys/devices/system/cpu` and works on
every phone without root. The module exists for the case where the kernel has
better information than sysfs exposes — the scheduler's own capacity and
frequency-invariance data — and for the rooted chroot path where loading a
module is allowed. The two agree; the module is simply closer to the source.
