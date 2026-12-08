# glkvm-open

Our own userland for the GL.iNet Comet PRO (GL-RM10) IP-KVM: a Buildroot
root filesystem for the vendor's kernel, with every GL.iNet cloud and remote
access agent left out.

> **This is one person's firmware for one device, published as it is.**
> It is for the GL-RM10 (Comet PRO) only. Writing it replaces the vendor's
> root filesystem (and, if you go that far, kernel and U-Boot): a mistake can
> leave the box needing loader or maskrom mode over USB to recover, and
> GL.iNet will not support it afterwards. There is no updater on the box and
> none of the vendor's cloud features. Keep a copy of the official firmware,
> read `docs/DESIGN.md` and `docs/PIVOT.md` (try it without flashing first)
> and do not flash a device you cannot reach by hand. No warranty, no support.
>
> Not affiliated with or endorsed by GL.iNet. The image still contains closed
> vendor files for HDMI capture, fetched from the official firmware at build
> time and listed one by one in `docs/BLOBS.md`.

Status: flashed and in use since 2026-12-06, with our own kernel (`kernel/`)
and U-Boot (`uboot/`). Beyond the stock feature set it shows its status on the front
screen and has server rescue macros in the web UI, and, for a KVM that is
only powered when needed (ours sits on a smart plug), it can ask to be
switched off when idle (`docs/DESIGN.md`). That last part is off unless you
set it up: a KVM that is simply left on needs none of it.

- `br-external/` Buildroot external tree (`glkvm_rm10_defconfig`, packages,
  rootfs overlay, post-build script), for upstream Buildroot 2025.02.20
  (pinned in `buildroot.pin`)
- `scripts/build.sh` whole build from a clean checkout
- `scripts/verify-image.sh` static checks on the result (banned files and
  strings, provenance of every ELF, library and symbol resolution of the
  closed files, init scripts, logins)
- `scripts/import-test.sh` runs the image's Python under qemu-user: imports
  every kvmd module, validates the configuration, `nginx -t` (needs docker)
- `scripts/macro-test.playwright.js` drives the web UI's rescue macros with
  the key events recorded and dropped
- `scripts/chroot-test.sh` try the userland on a running stock system
  without flashing (runs on the KVM; read its header first)
- `scripts/pivot/` boot our userland once with no partition written
  (`docs/PIVOT.md`): the boot hook, `install.sh` (stage, dry-run, arm,
  uninstall) and `test-in-docker.sh` (simulation)
- `docs/DESIGN.md`, `docs/BLOBS.md` (every closed file and why),
  `docs/DRIFT.md` (public source vs shipped firmware)

## Build

Needs a Linux build host with a compiler, about 15 GB of disk and an hour.
Put the build inputs in `inputs/` (see `inputs/README.md`: your keys, your
web password hash, and optionally the settings of your own network), then:

    scripts/build.sh

Results land in `output/`. A test image without keys or password:

    GLKVM_ALLOW_UNPROVISIONED=1 scripts/build.sh

After changing a package: `scripts/build.sh --rebuild glkvm-kvmd`.

The build downloads GL.iNet's official firmware image to extract the closed
capture files listed in `docs/BLOBS.md`. No vendor file is kept in git.

## Before a first flash

- **Try it without writing anything first**: `docs/PIVOT.md` boots this
  userland once from `/userdata` on the stock firmware and any reboot
  returns to stock.
- **A flashed image must be confirmed within 15 minutes.** Until
  `/userdata/glkvm-open/flash-confirmed` exists, the box restarts into the
  Rockchip USB loader 15 minutes after power-on, so that a machine on its USB
  cable can write the stock root filesystem back (`rkdeveloptool`). If no
  such machine is there the screen just goes dark: cycle the power, log in
  and `touch /userdata/glkvm-open/flash-confirmed`.
- **Logins come from your build inputs.** SSH is key-only (your
  `admin_key.pub`); the web password is the `htpasswd` you supplied. Build
  with neither and nobody can log in.
- **Nothing updates itself.** There is no updater on the box and no OTA: an
  update is a new build written the same way. We do that from the server the
  KVM is attached to; that tooling is not part of this repository.
- **What the stock firmware has and this does not**: GL.iNet's cloud and app
  access, ZeroTier, NetBird and Cloudflare tunnels (Tailscale is the only
  remote path, and off until you enable it), the firmware upgrade page, the
  touch GUI on the front screen (ours is a status display), and the ATX
  power board. See "Left out on purpose" and "Known weaknesses" in
  `docs/DESIGN.md`.
- **Defaults are neutral.** With no `inputs/site/` settings the box answers
  every LAN address, uses every DNS server of its lease, never asks to be
  switched off and wakes nothing.

## Licence

Everything written for this project (the Buildroot external tree, the rootfs
overlay, scripts and docs) is GPL-3.0-or-later: see `LICENSE`. Patches carry
the licence of what they patch: `br-external/package/glkvm-kvmd/*.patch`
GPL-3.0-or-later (kvmd), `kernel/patches/` GPL-2.0 (Linux; three of them come
from macpit's RM1PE kernel work, see `kernel/patches/ORIGIN`), `uboot/patches/`
GPL-2.0-or-later (U-Boot), `br-external/board/rm10/patches/` that of the
package named by the directory. The closed files listed in `docs/BLOBS.md`
are not part of this repository and remain their owners'.
