# glkvm-open

Our own userland for the GL.iNet Comet PRO (GL-RM10) IP-KVM: a Buildroot
root filesystem with every GL.iNet cloud and remote access agent left out,
and our own builds of its kernel and U-Boot from the published sources.
The one remote path it keeps is upstream Tailscale, off until you switch it
on ("Remote access" below).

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
> vendor files, fetched from the official firmware at build time and listed
> one by one in `docs/BLOBS.md`: the vendor's HDMI capture stack (used only
> when the older, vendor-compatible kernel is booted) and the Wi-Fi chip's
> firmware. On the device the first
> boot stages (DDR init, SPL and Arm Trusted Firmware) are also still the
> vendor's binaries; `uboot/README.md` says what was and was not replaced.

**You can try it without writing a single partition.** `docs/PIVOT.md`
boots this userland once from a directory on the stock firmware's data
partition; the next power cycle is stock again. We did exactly that on our
own unit before flashing anything.

**It gets a machine into firmware setup from another room.** A reboot of the
host (a BOSGAME B100 mini PC, Intel N100, AMI Aptio) with this firmware
tapping Delete over USB: setup 29 seconds after the host went quiet, arrow
keys through the tabs, Escape, quit without saving. Stills taken through the
KVM's own capture, about one a second, cut together
([mp4](docs/media/bios-setup.mp4)); the USB serial function was enabled.

![Firmware setup entered and navigated through the KVM](docs/media/bios-setup.gif)

Status: flashed and in use on one unit since 2026-12-06, with our own kernel
(`kernel/`) and U-Boot (`uboot/`).

What it has beyond the stock feature set (each is described in
`docs/DESIGN.md`, and each is off or inert until you set it up):

- **Rescue macros** in the web UI (safe reboot by SysRq, boot menu, BIOS
  setup) and **`glkvm-rescue`**, the same from a root shell on the box:
  screenshot, type, press keys, with no web login.
- **A login on the host over the USB cable**: the KVM is also a USB serial
  port to the machine it looks after, so a shell is reachable with that
  machine's screen and network both dead. A USB network link is optional.
- **An allow list** for SSH and the web UI (the tailnet, the USB link and
  the LAN addresses you name; everything else gets no answer).
- **Wi-Fi as a fallback** beside the wire (our build of the driver, the
  vendor's firmware), set up from the web UI.
- **Status on the front screen**: addresses, HDMI input, sessions, build.
- **"Forever" web logins that survive a power cycle**, for a KVM that is
  switched off between uses.
- **Power-off when idle** and **Wake-on-LAN of a helper machine**, for a
  KVM on a smart plug: it can ask a server to cut its power after 20
  minutes unused, and wake a second machine when the one it looks after
  does not answer.
- **GL.iNet's Fingerbot** (the button presser) driven by our own client.

Wi-Fi and Tailscale are set up in the web UI (the names and addresses in
the picture are made up):

![The Tailscale window and the Wi-Fi section of the System menu](docs/media/web-ui-wifi-tailscale.png)

About the older kernel: GL.iNet's published tree lags the kernel the firmware
ships, so `kernel/` rebuilds it (same compiler, kernel.org's patches to the
shipped version, the missing configuration reconstructed) and compares the
result with the shipped one function by function: 96.4 % of 42,212 common
functions are instruction-identical, and `kernel/README.md` says what the
rest are and why that matters for the closed capture modules it has to load.

**The kernel we boot has no closed module, and capture runs on open code.**
`kernel/open/` builds Rockchip's public 6.1 tree with the hardware H.264
encoder's driver switched on, and the image's capture path for it is
Rockchip's open MPP library and upstream ustreamer with an MPP encoder. The
HDMI splitter is run by our own program (`glkvm-splitter`, "HDMI identity" in
`docs/DESIGN.md`), which also makes the screen the computer sees a file you
can replace. On our unit this is what `boot` holds since 2026-12-09: 1080p at
60 frames a second over WebRTC in Chrome, keyboard and mouse, Wi-Fi and
Tailscale (`kernel/open/README.md` has what was and was not tried).

The same image still runs on the older kernel in `kernel/`, which loads the
vendor's closed capture modules: it picks the path at start. We keep that
kernel in the `recovery` slot as the way back, and for that reason the closed
capture files are still in the image, unused on the open kernel.

That open path exists because of
[Rackside-RM10](https://github.com/Rackside-KVM/Rackside-RM10), a separate
project for the same device, which found that capture and encoding need no
closed code and published the kernel and ustreamer patches that prove it. We
use those patches (they are GPL, as what they patch) and say so where they
sit; everything else here is written independently, and Rackside's own
programs, which are under a different licence, are not used.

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
- `scripts/video-test.playwright.js` checks that video reaches a browser;
  `scripts/pw-run.js` runs these page tests with plain Node
- `scripts/chroot-test.sh` try the userland on a running stock system
  without flashing (runs on the KVM; read its header first)
- `scripts/pivot/` boot our userland once with no partition written
  (`docs/PIVOT.md`): the boot hook, `install.sh` (stage, dry-run, arm,
  uninstall) and `test-in-docker.sh` (simulation)
- `docs/DESIGN.md`, `docs/BLOBS.md` (every closed file and why),
  `docs/DRIFT.md` (public source vs shipped firmware)

## Build

Needs an x86-64 Linux build host with a compiler and about 20 GB of disk.
From a clean checkout into an empty work directory it took 25 minutes on a
16-thread machine (2026-12-08, the keyless command below; 17 GB used). Put
the build inputs in `inputs/` (see `inputs/README.md`: your keys, your web
password hash, and optionally the settings of your own network), then:

    scripts/build.sh

On a clean build the script also builds both kernels for their modules.
The vendor-compatible kernel supplies USB serial, USB networking and Wi-Fi.
The open kernel has those USB functions built in and supplies a separate
Wi-Fi driver. The image checks both sets of modules against
`kernel/kmods.sha256` and `kernel/open/kmods.sha256`.

`GLKVM_ALLOW_NO_KMODS=1` skips both module builds and omits both sets even
when cached. That disables Wi-Fi on both kernels and the extra USB functions
on the vendor-compatible kernel. Everything is built under
`~/glkvm-work` (`GLKVM_WORK`) and results land in `output/`. For a test
image with missing login inputs, use the following command. It still
includes any inputs you supply.

    GLKVM_ALLOW_UNPROVISIONED=1 scripts/build.sh

After changing a package: `scripts/build.sh --rebuild glkvm-kvmd`.

The build downloads GL.iNet's official firmware image to extract the closed
capture files listed in `docs/BLOBS.md`. No vendor file is kept in git.

## Offline tests

Run `python3 -B -m unittest discover -s tests -v` on a Linux host to check
module staging, image extraction, pivot decisions, DHCP hooks, session
counting and Wi-Fi changes.
The tests create temporary trees in the checkout and simulate the device
services. The SquashFS case needs `squashfs-tools` and skips if unavailable.

## Before a first flash

- **Try it without writing anything first** (`docs/PIVOT.md`, above).
- **A flashed image must be confirmed within 15 minutes.** Until
  `/userdata/glkvm-open/flash-confirmed` exists, the box restarts into the
  Rockchip USB loader 15 minutes after power-on, so that a machine on its USB
  cable can write the stock root filesystem back (`rkdeveloptool`). If no
  such machine is there the screen just goes dark: cycle the power, log in
  and `touch /userdata/glkvm-open/flash-confirmed`. The marker persists
  across image replacements. The timer applies again if the marker is removed.
- **Logins come from your build inputs.** SSH is key-only (your
  `admin_key.pub`); the web password is the `htpasswd` you supplied. Build
  with neither and a fresh installation has no SSH or web login. An existing
  web password in `/userdata` takes precedence over the image's seed.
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

## Remote access

The upstream static build of Tailscale is in the image and does nothing
until you switch it on: System menu, Tailscale, Switch on. Open the sign-in
link it shows (on any device), or paste an auth key from the Tailscale admin
console instead. The same window shows the tailnet address, switches it off
again (the registration is kept) and logs the box out. From a session that
came in through the tailnet it warns first that switching off ends that
session.

Over SSH, `glkvm-tailscale on` does the same and prints the link
(`status`, `off`, `logout`; an auth key goes in on standard input).

It accepts no routes and no DNS from the tailnet and leaves the box's own
packet filter alone. All three are set before a sign-in starts and
re-asserted on every start, and the page has no setting for them.

Wi-Fi is set up in the web UI: System menu, Wi-Fi. Give the network's name
(or Scan and pick it), the passphrase and the country code, and Connect. A
new network is tried first and the old one kept if it does not connect, so
a mistake does not cut off a KVM you reach over Wi-Fi. WPA/WPA2 with a
passphrase and open networks only ("Wi-Fi" in `docs/DESIGN.md`).

## Licence

Everything written for this project (the Buildroot external tree, the rootfs
overlay, scripts and docs) is GPL-3.0-or-later: see `LICENSE`. Patches carry
the licence of what they patch: `br-external/package/glkvm-kvmd/*.patch`
GPL-3.0-or-later (kvmd), `kernel/patches/` GPL-2.0 (Linux; three of them come
from macpit's RM1PE kernel work, see `kernel/patches/ORIGIN`),
`kernel/open/patches/` and `kernel/open/aic8800/` GPL-2.0 and
`br-external/package/ustreamer-mpp/*.patch` GPL-3.0-or-later (from
Rackside-RM10, some of them PiKVM's, see `kernel/open/patches/ORIGIN`), `uboot/patches/`
GPL-2.0-or-later (U-Boot), `br-external/board/rm10/patches/` that of the
package named by the directory. The closed files listed in `docs/BLOBS.md`
are not part of this repository and remain their owners'.
