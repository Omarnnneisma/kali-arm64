# Changelog

What changed in the image and how it was proven. Each entry is one improvement
cycle: one real weakness, fixed and checked, not just present.

## Cycle 2 — the desktop starts its own components

**Weakness.** The desktop came up with a window manager and nothing else. Inside
the built image, `xfce4-session` launched `xfwm4` and stopped: `xfce4-panel` and
`xfdesktop` never appeared in `ps`, so the phone showed a bare screen with no
panel, no menu button and no icons. A probe run against the published archive
showed the session running only `xfce4-session` and `xfwm4`, while launching
`xfdesktop` by hand created a full `1080x2400` desktop window immediately. The
binaries, the panel plugin libraries, the panel config and the themes were all
present and correct; the session's client list was not being honoured.

**Fix.** `/usr/local/bin/start-desktop.sh`, the entry point the app's Install
button runs, now starts the desktop itself, in order and only when a component
is not already running: `xfsettingsd`, `xfwm4`, a short wait for the window
manager to take the selection, then `xfce4-panel` and `xfdesktop`. It keeps
running for as long as the window manager does, and falls back to
`xfce4-session` only if no window manager comes up. The session definition in
`/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-session.xml` stays as it is, so
a session started by other means still gets the same client list.

**Proof.** The CI session test now runs `start-desktop.sh` itself, under Xvfb at
the phone's 1080x2400, and fails unless all three processes are alive and the
panel window is at least 1000 pixels wide with a desktop window present, with
the measured geometry printed. A green run is the evidence; a run that cannot
measure the geometry fails rather than passing quietly.

## Cycle 1 — the image is built and published

Kali Rolling arm64 rootfs with a Wine 11.0 workstation layer, built in QEMU on
GitHub Actions and published to the private artifacts release as
`kali-custom-rootfs.tar.zst`, `kali-custom-rootfs.tar.xz` and
`wine-custom-arm64.tar.xz`, each with a `.sha256` beside it, alongside the
Android `workstation.apk`.

Proven by the build itself: the chroot smoke test reports `wine-11.0`,
`hw-detect --mask` returns `0xff` (every subsystem probed), and
`xfce4-session`, `xfce4-panel` and `exe-launcher` are on disk. The Wine archive
runs `wine cmd /c "echo exe2arm-smoke-ok"` in the same job that builds it.
