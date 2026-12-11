# Changelog

What changed in this repository, newest first. Each entry names the public
commit that carried it. From 2026-12-11 on the commit messages say this
themselves; the five commits before that are titled only "Sync to DATE", so
they are spelled out here.

An image's build id is the commit of a private working repository; every
public commit ends with a `Private-commit:` line, so
`git log --grep <build id>` finds the public commit an image belongs to (an
image built between two publishes belongs to the next public commit).

## 2026-12-11

`0161c41` A review pass over the build and the on-box scripts, with offline tests
- `GLKVM_ALLOW_NO_KMODS=1` leaves both sets of kernel modules out even when
  they are cached; cached open-kernel modules are checked for their release
  and firmware before they are accepted.
- `scripts/build.sh --rebuild` checks package names and can be given more
  than once.
- `scripts/verify-image.sh` stops on an extraction error instead of checking
  a partial tree, and removes its temporary files.
- Wi-Fi setup: the lock is held from the request through the trial, a stale
  address no longer counts as a connection, and a failed save puts the old
  settings back.
- The idle power-off holds when kvmd's session answer is incomplete.
- DHCP hooks: time servers are kept per link, the DNS filter keeps the
  resolver's position.
- The one-boot trial hook treats a malformed boot counter as spent.
- `tests/`: `python3 -B -m unittest discover -s tests` (no device needed).
- README and `docs/DESIGN.md` corrected where they had fallen behind.

`48c70d9` A lost HDMI signal is noticed and shown
- Rackside-RM10's kernel and streamer patches (`kernel/open/patches/ORIGIN`):
  the capture driver reads the chip's status, and viewers get a "no video
  from host" frame when the signal goes, H.264 included. The kernel and the
  streamer halves belong together.
- `glkvm-reboot-loader` returns to an SSH caller before it restarts.

## 2026-12-10

`d364a6e` `glkvm-splitter` tunes its receiver when a clock arrives without a
steady picture. Before, about half of the returns of a signal that had gone
away left the KVM dark until the output was set again.

`ff947c0` Variable bit rate and 4K30
- The open streamer encodes H.264 at a variable bit rate (Rackside-RM10's
  patch).
- Docs: a 3840x2160 at 30 Hz input tried and working.

## 2026-12-09

`bf1d49e` The open kernel
- A second kernel, Rockchip's public 6.1 tree with no closed module
  (`kernel/open/`), with an open capture path beside the vendor one: open
  MPP and upstream ustreamer. One image serves both kernels.
- `glkvm-splitter`: our own program for the HDMI splitter in place of the
  vendor's; the EDID the computer sees becomes a file.
- nginx's workers run as `www-data`.
- A browser video test and a plain-Node runner for the page tests
  (`scripts/pw-run.js`).
- Fixed: a helper that called itself kept kvmd, Janus and nginx from
  starting.

Earlier commits carry their own descriptions.
