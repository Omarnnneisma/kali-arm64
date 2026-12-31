# Changelog

What changed in the image and how it was proven. Each entry is one improvement
cycle: one real weakness, fixed and checked, not just present.

## Cycle 7 — the guest gets out of the app's way

**Weakness.** The guest's desktop sat inside an app that already has its own
dock, so a phone-sized screen was being eaten from both ends: the app's chrome
at the bottom, the guest's panel at the top, and a second title bar around every
window. Default XFCE also looked like 2010: purple folders next to blue window
buttons, a taskbar of window buttons, no accent anywhere.

**What changed.**
- The guest has one identity, written down in `scripts/theme/palette.env`:
  background, surfaces, borders, text, accent and fonts, plus the behaviour
  values below. The accent is the app's own colour; changing that one value
  changes the whole guest.
- Three directions ship in the image and can be switched with
  `exe2arm-theme calm|technical|focus`: a slim top bar, a left dock with a
  hairline status bar, and a single centred bottom dock.
- The panel auto-hides by default (calm and focus), because the app's dock is
  the one he uses. `exe2arm-panel show|hide|toggle` puts it back. The technical
  direction keeps its bar visible on purpose: its layout is the bar.
- Window titles are slimmer by default: smaller title font, negative title
  vertical offset, no full-width title, tight button spacing.
- The wallpaper is drawn by the image itself, in pure Python, at phone and
  landscape sizes, and `exe2arm-wallpaper` sets it on whatever monitors the
  session actually has instead of guessing a monitor name and silently showing
  a flat colour.
- Thunar's orange root-account banner is turned off where the setting exists.
- The menu button is a word, not an icon, so no stock XFCE logo appears and
  nothing in the panel depends on a mark that is still being redesigned. The
  mark itself lives in one place only: the wallpaper.

**Proof.** `.github/workflows/theme-preview.yml` boots an archive, applies a
direction, opens a file window and a terminal with real output, captures the
screen with `xwd` and converts it on the runner, so each direction is judged by
pixels from a real boot rather than by description. The session test also fails
if a terminal cannot open a shell.

## Cycle 6 — what the guest costs to start, measured natively

**Weakness.** Nobody knew how long Firefox or LibreOffice take to open on the
image, and the only guest tests that existed ran in a place that could not
answer it. A browser that takes a minute to draw is a different product from one
that takes five seconds, whatever the feature list says.

**What changed.**
- The guest tests run on an arm64 runner, so the image runs natively, exactly as
  it does on the phone. The smoke test now prints `uname -m` and whether any
  qemu binary is in the image, so a run cannot quietly be an emulated one.
- It measures cold start to the first window for Firefox and for LibreOffice,
  with the browser cache cleared first, and prints the milliseconds.
- Firefox's profile is seeded at build time with the first-run decisions already
  made (default-browser prompt off, welcome page off, telemetry off), so the
  first start does not stop to ask.
- `start-desktop.sh` detects proot by a non-zero `TracerPid` and only then
  disables Firefox's sandbox, because a traced process cannot use it. The
  session log says when that happened.

**Proof.** The numbers are printed in the CI session log next to the window they
were measured against: a run where no window appears still fails, and now the
time it took is in the record.

**What this does not prove.** The runner is a server CPU, not a phone, so the
number is a floor, not the figure he will feel. Only a run on the phone can
answer that, and the image now prints its own timings so the app can report it.

## Cycle 5 — sound that answers even when there is no speaker

**Weakness.** The desktop ran as root, and a per-user PulseAudio refuses to
start as root, so programs that asked for audio got a connection refused. On a
phone there is usually no ALSA card inside the container at all, which means a
program that needs a sink had nothing to open and no way to be told why.

**What changed.**
- PulseAudio now runs as a system instance with a socket at
  `/run/pulse/native`, and `PULSE_SERVER` is set for every program in
  `/etc/environment` and `/etc/profile.d`. `module-always-sink` keeps a sink
  available when the phone exposes no card, so a stream is accepted and
  discarded instead of failing.
- `alsa-ucm-conf` and `libasound2-plugins` are installed, so a phone that does
  expose a card has the use-case profiles and the PulseAudio ALSA plugin to
  reach it.
- `/usr/local/bin/audio-setup` reports the ALSA cards, the sinks, the default
  sink and a real one-second tone played through that sink, then states one of
  `hardware`, `null` or `none` with the reason. It writes
  `/etc/exe2arm/audio.json`. `--strict` exits non-zero unless the tone played.
- The desktop runs it at start, so the session log says where the sound goes.

**Proof, in two parts, kept apart on purpose.**
- The path works: the CI session test requires a one-second tone to play through
  the default sink, and the image to say where it went. Proven.
- Audible sound is not proven. On a machine with no card the tone plays into a
  null sink, which proves the server is up and a client can reach it, and proves
  nothing about a speaker. The image reports `null` in that case rather than
  claiming sound.
- The card path: PulseAudio normally finds a card through udev, which may not
  exist under proot, so `audio-setup` asks ALSA for the card directly when a card
  is present but no card sink appeared. That path is untested here, because
  there is no phone card in CI, and the image says so in `audio.json`.

What to expect the first time he tries it on the phone: if the phone exposes a
card to the container, `audio-setup` reports `hardware` and sound should reach
the speaker; if it does not, the report says `null`, the desktop does not hang
or error, and no sound comes out.

## Cycle 4 — the programs a person opens first

**Weakness.** The desktop had no browser and no office suite. The "web browser"
menu entry pointed at nothing, and a document could not be opened at all. A
workstation without those two is not usable for ordinary work, whatever else is
installed.

**What changed.**
- `firefox-esr` is installed and set as the default handler for `http`,
  `https`, `text/html` and as the default web browser, so a link opens it.
- `libreoffice-writer`, `libreoffice-calc` and `libreoffice-gtk3` are installed,
  and the office formats point at them by default.
- The build now fails if `firefox-esr` or `libreoffice` is missing, or if the
  `firefox-esr.desktop`, `libreoffice-writer.desktop` or
  `libreoffice-calc.desktop` menu entry is missing or points at a binary that is
  not in the image.

**Also fixed here.** Kali's `default-browser` helper, which the menu's Web
Browser entry runs, picked a user out of `$XAUTHORITY` and called `runuser`. With
no X authority file it walked the filesystem and then failed, so the entry
opened nothing even though it resolved. It is replaced with a helper that runs
the `x-www-browser` alternative, which this image points at Firefox.

**Proof.** The CI session test runs Firefox headless and requires it to render
a screenshot of a page, runs LibreOffice headless and requires it to convert a
document to PDF, resolves each of the three menu entries to its binary, follows
the default browser entry to the program it names, and lists every menu entry in
the image that points at nothing. A run where either program fails to produce
its output, or where a menu entry dangles, fails the build.

## Cycle 3 — the image knows which GPU it has, and says so

**Weakness.** The image carried Mesa and Vulkan but nothing connected them to a
phone's GPU, and nothing checked whether either worked. A user could not tell a
working GPU from a fallback to software rendering, and the build would have
shipped an image missing a back end just as happily as one with it.

**What changed.**
- `/usr/local/bin/gpu-setup` looks for `/dev/kgsl-3d0` (Qualcomm Adreno),
  `/dev/mali0` (ARM Mali) and the DRM nodes, reads the kernel driver behind
  them, measures the live OpenGL renderer and Vulkan device, and prints one
  verdict: `hardware`, `unproven`, or `software`. It records the same facts in
  `/etc/exe2arm/gpu.json`. `--strict` exits non-zero unless a GPU really
  rendered, so nothing can claim a GPU it does not have.
- `start-desktop.sh` runs it before anything draws, so the session log says
  which GPU the session is using.
- The build now fails if the back ends a phone needs are absent by name:
  `kgsl_dri.so`, `msm_dri.so`, `panfrost_dri.so`, `panthor_dri.so`,
  `swrast_dri.so`, the freedreno, panfrost and lvp Vulkan drivers, `vulkaninfo`
  and `glxinfo`.

**Proof.** The CI session test runs `gpu-setup`, prints the OpenGL renderer and
the Vulkan device, and requires that the image reports software in a machine
that has no GPU: a run where `gpu-setup --strict` succeeds there fails the
build, because that would mean it was lying to the phone. It also requires
Vulkan to expose a usable device and `gpu.json` to record the software verdict.

**What this does not prove.** There is no phone GPU in CI, so the hardware path
is untested end to end. What is proven is that the drivers are present, that
OpenGL and Vulkan actually render, and that the image reports honestly.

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
