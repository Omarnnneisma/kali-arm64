# kali-arm64 — custom Kali Rolling rootfs for phones, with a custom Wine inside

A private build pipeline that produces two archives:

| archive | what it is |
| --- | --- |
| `wine-custom-arm64.tar.xz` | Wine 11.0 built for aarch64 glibc, WoW64 (`i386,x86_64` PE side), tuned for Cortex-A78, stripped, with `wine-env.sh` inside |
| `kali-custom-rootfs.tar.xz` | Kali Rolling arm64 rootfs: dark XFCE with compositing off, phone hardware auto-detection, the full arsenal, Box64 + the Wine above, and `.exe` files wired to run on double-click |

Both are published to this repository's Releases with `.sha256` files, built by
`.github/workflows/build-all.yml` on `ubuntu-24.04-arm`.

## Layout

    .github/workflows/build-all.yml   the pipeline: wine if missing, then rootfs, then release
    scripts/build-wine.sh             builds Wine (native aarch64, or cross from x86_64)
    scripts/wine-env.sh               the runtime environment Wine runs under
    scripts/build-kali-os.sh          assembles the rootfs (debootstrap + tuning + Wine + binfmt)
    scripts/start-desktop.sh          boots hw-detect, dbus, PulseAudio, XFCE
    scripts/exe-launcher              what binfmt_misc calls for a .exe
    scripts/register-binfmt.sh        registers the .exe handler
    scripts/binfmt-wine.conf          the binfmt_misc entry
    rust-core/                        hw-detect and core-supervisor (Rust, aarch64)
    rust-kernel-mod/                  Rust-for-Linux topology module template

## Create the private repository and run the pipeline

With the GitHub CLI authenticated (`gh auth login`), from the directory above
this repository:

```bash
cd kali-arm64
git init -b main
git add -A
git commit -m "custom Kali arm64 rootfs + custom Wine"

gh repo create kali-arm64 --private --source=. --remote=origin --push

# first build
git tag v1.0.0
git push origin v1.0.0
```

The tag push starts the workflow. To run it without a tag:

```bash
gh workflow run build-all.yml --ref main
gh run watch
```

To rebuild Wine even though an archive already exists:

```bash
gh workflow run build-all.yml --ref main -f force_wine_rebuild=true
```

Watch and collect the result:

```bash
gh run list --workflow build-all.yml --limit 5
gh run watch "$(gh run list --workflow build-all.yml --limit 1 --json databaseId --jq '.[0].databaseId')"

gh release view v1.0.0 --json assets \
  --jq '.assets[] | "\(.name)  \(.size) bytes  \(.url)"'
```

Download both archives:

```bash
gh release download v1.0.0 --pattern 'kali-custom-rootfs.tar.xz*'
gh release download v1.0.0 --pattern 'wine-custom-arm64.tar.xz*'
sha256sum -c kali-custom-rootfs.tar.xz.sha256
sha256sum -c wine-custom-arm64.tar.xz.sha256
```

## Using the rootfs on the phone

Unpack it anywhere and enter it. Under **proot** (no root):

```bash
proot --link2symlink -0 \
  -r kali-custom-rootfs \
  -b /dev -b /proc -b /sys -b /dev/urandom:/dev/random \
  -b /sdcard:/root/storage \
  -b "$TMPDIR:/tmp" \
  -w /root \
  /usr/bin/env -i HOME=/root TERM=xterm-256color PATH=/usr/local/bin:/usr/bin:/bin \
  /bin/bash -l
```

Inside, start the desktop (the X server lives on the Android side, so DISPLAY
points at the socket that was bound in):

```bash
start-desktop.sh :0
```

Under **chroot** on a rooted device, the same script is the entry point, and
`register-binfmt.sh` succeeds there: after it runs, `./app.exe` executes through
Wine with no wrapper in front of it.

## What runs where

- `hw-detect` runs first in every session: it reads the CPU clusters, picks the
  performance mask (`0xf0` on a 4+4 phone), works out a DPI from the real panel,
  finds the GPU path (Vulkan, GLES, or software), and exports all of it.
- `core-supervisor` runs the desktop session, restarts it if it dies, keeps
  PulseAudio alive, and forwards signals so closing the session ends it cleanly.
- Wine is hidden: no menu entries, no shortcuts. A `.exe` is registered as a
  foreign binary with `binfmt_misc`, and a `NoDisplay` desktop handler covers
  Thunar, so double-clicking a Windows program just runs it.

## Building the pieces by hand

Wine only:

```bash
bash scripts/build-wine.sh --jobs "$(nproc)" --out-dir out
```

Rootfs only, given a Wine archive (needs root on aarch64):

```bash
sudo bash scripts/build-kali-os.sh --wine out/wine-custom-arm64.tar.xz \
  --rust out/rust --out out
```

Rust core:

```bash
cd rust-core
cargo build --release --target aarch64-unknown-linux-gnu
```

## Notes that save time later

- Wine 11 has **no** `--without-ldap`, and **no** `--with-fsync` / `--with-esync`.
  Esync and fsync are compiled in unconditionally and switched on at runtime by
  `WINEESYNC=1` / `WINEFSYNC=1`, which `wine-env.sh` sets. Passing the flags
  that do not exist aborts `configure`.
- `--enable-archs=i386,x86_64` needs the mingw-w64 cross compilers; that is what
  makes 32-bit and 64-bit Windows programs both run through Box64 alone, with no
  box86 and no 32-bit Linux multiarch libraries.
- `binfmt_misc` needs a kernel module and root: it works in chroot mode, and it
  is unavailable under proot. There the desktop association and `exe-launcher`
  cover the same ground.
- The Rust kernel module is a template and builds only against a kernel with
  `CONFIG_RUST=y`, with the same `rustc`/`bindgen` that kernel was built with.
