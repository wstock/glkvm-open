# Closed files in the image

The goal is our own userland everywhere. On the vendor kernel that is not
fully reachable: HDMI capture goes through Rockchip's closed rockit stack and
GL.iNet's closed ustreamer build. This file lists **every** closed file the
image contains, why it is there, and what would replace it.

How they get in: the `glkvm-blobs` package downloads GL.iNet's official RM10
firmware 1.10.3 (`glkvm-RM10-1.10.3-1122-1795347044.img`, sha256
`6ef5d59f011440c3914713fa0bc0efee61ebd0d44567fc4eb157397876e889bd`), pulls
the squashfs rootfs out of the RKFW container, extracts **only** the paths in
`br-external/package/glkvm-blobs/blobs.manifest`, and fails the build if any
file's sha256 differs from its pin. No vendor file is in git.
`scripts/verify-image.sh` re-checks the built image: every ELF must have been
built from source by a Buildroot package, or be on this list with the pinned
hash (or be one of the two Tailscale binaries, below).

**On the open kernel (`kernel/open/`) the capture files below are not used
at all**: the image then runs `ustreamer-mpp` with Rockchip's open MPP
library and loads no closed module. That kernel is the one in `boot` since
2026-12-09. The files stay in the image because the `recovery` slot holds the
vendor-compatible kernel as the way back; what remains closed on the open
kernel is the Wi-Fi chip's firmware (data loaded into the chip) and, as a
way back only, `lt86102sxe_setup`.

All of these run as root, and five of them are kernel modules: they are
trusted code. What the project removes is the vendor's *network-facing and
cloud* software, not Rockchip's and GL.iNet's capture code.

## Always installed (set `core`)

### `/usr/bin/ustreamer`

- sha256 `e344c69668eaf87171925f796d99a0a8e685af4692293ce97b897fe41e6815ab`
- What: GL.iNet's build of ustreamer "6.37": captures through Rockchip rockit (VI -> VENC), serves MJPEG/snapshots on a unix socket, writes H.264 to a shared-memory sink.
- Why kept: It is the only program that drives the hardware encoder. Its source is not published (GL's fork changes are not in gl-inet/glkvm).
- Replacement: Upstream ustreamer with a new rockit/MPP encoder backend, or V4L2 capture + software MJPEG (`/usr/bin/ustreamer-open` is in the image for exactly that experiment; expect a low frame rate on four A53 cores and no H.264).

### `/usr/lib/librockit.so`

- sha256 `a2bf0d85280a91749f464acf19d1489f42a20d0207a9b33bc2f50afa9c51c478`
- What: Rockchip's closed media framework (userspace half of rockit).
- Why kept: Linked by ustreamer; talks to the rockit kernel modules through /dev/mpi/*.
- Replacement: Nothing public. Goes away only with a capture path that does not use rockit (phase 4: mainline-style rkcif + V4L2 M2M/MPP encoder).

### `/usr/lib/libRkSwCac.so`

- sha256 `6655cb8dec7a53edae441611d4b8680ae8d60ded80b8e2c2be2baa7c1eb8b16b`
- What: Rockchip chromatic-aberration-correction library.
- Why kept: Hard DT_NEEDED of the vendor ustreamer, so the binary does not start without it. Not expected to do anything for HDMI capture.
- Replacement: Disappears with the vendor ustreamer.

### `/usr/lib/librockchip_mpp.so.0`

- sha256 `93f83e84e269d337a11162b9f24b4a2980b138c60f47b3be056673dba11707bb`
- What: Rockchip MPP (media process platform) userspace library, vendor build.
- Why kept: DT_NEEDED of librockit.so (as librockchip_mpp.so.1).
- Replacement: Open source exists (rockchip-linux/mpp, Apache-2.0). Kept as the vendor binary because librockit.so is closed and its exact MPP revision/ABI for RV1126B is not known; build from source once a matching revision is identified.

### `/usr/lib/librga.so.2.1.0`

- sha256 `05453c37e0ac332ec5502b5c8fc2e74641096b003b859756615d9bedc8d5b295`
- What: Rockchip RGA (2D accelerator) userspace library, vendor build.
- Why kept: dlopen()ed by librockit.so by name (`librga.so`).
- Replacement: Open source exists (airockchip/librga). Same reasoning as MPP. May turn out to be unused on this path: test by removing it.

### `/usr/lib/module/kmpp.ko`

- sha256 `8bfb3ff0e5885034a5e4016f7999959120d0a3784ad9a367b5217475de229600`
- What: Rockchip kernel-side MPP (encoder core), closed, vermagic 6.1.141.
- Why kept: rockit.ko depends on it; the H.264/MJPEG encoder lives here.
- Replacement: Phase 4 (own kernel): Rockchip's mpp_service/rkvenc drivers if they support RV1126B, else stays.

### `/usr/lib/module/kmpp_smart.ko`

- sha256 `bc47dfe034833adc6552b240b3115f2cf1a7d2f8d47f097054865b2d19573380`
- What: Rate-control helper for kmpp, closed.
- Why kept: Loaded with kmpp by the vendor; rockit may resolve symbols from it.
- Replacement: As kmpp. Try without it during the chroot test.

### `/usr/lib/module/rockit_osal.ko`

- sha256 `d7a8cca374ce098339ece37bb0e4bfb528f2c5c39bff5fb02ad34c5e85a7e0d8`
- What: rockit OS abstraction layer, closed.
- Why kept: Dependency of rockit_base.ko / rockit.ko.
- Replacement: As rockit.ko.

### `/usr/lib/module/rockit_base.ko`

- sha256 `70c25d17b449c3f2dc8f06bd1d79f56bfd0bce8b17d407424edc653cc9110d6c`
- What: rockit base module, closed.
- Why kept: Dependency of rockit.ko.
- Replacement: As rockit.ko.

### `/usr/lib/module/rockit.ko`

- sha256 `011bf4e3cf7d728870ba5dad331bb29ee82a9117b6fc3253da08bf430d1928d2`
- What: Kernel half of Rockchip rockit: creates /dev/mpi/* (vi, venc, vsys ...).
- Why kept: librockit.so cannot work without it.
- Replacement: Nothing public; goes with librockit.so.

### `/usr/lib/modules/6.1.141/gl-hw-info.ko`

- sha256 `0148447e7eca0011cecdd830f3a796ae62e3d3405881a19624f571d7b2f252cc`
- What: GL.iNet module exposing the factory partition (MAC, model, serial, USB ids, HDMI bridge path) as /proc/gl-hw-info/*.
- Why kept: Our network script takes the ethernet MAC from it (the DHCP reservations depend on that MAC); kvmd reads model, usb_pid and endpoint capabilities from it; the vendor ustreamer and janus plugin read `hdmipatch`.
- Replacement: A 50-line userspace parser of the 1 MiB factory partition, once its layout is read off a dump; kvmd would then get fixed values from its config. Needs the blobs above to stop reading /proc/gl-hw-info first.

### `/usr/sbin/lt86102sxe_setup`

- sha256 `005f1611c88b291cb1a008441efca5f50b4ec78da5abf2c874984c2b056088d7`
- What: GL.iNet daemon for the LT86102SXE HDMI splitter (I2C bus 3, GPIO 135/136); takes SIGUSR1/SIGUSR2 from kvmd around streaming.
- Why kept: as the way back only. Since 2026-12-09 the image starts our own `glkvm-splitter` instead (docs/DESIGN.md, "HDMI identity"); `program=vendor` in `/userdata/glkvm-open/splitter.conf` starts this one. It goes once ours has some weeks of use behind it.
- Replacement: `/usr/sbin/glkvm-splitter`, written from recordings of this program's I2C traffic (`tools/i2ctrace`).

### `/usr/lib/ustreamer/janus/libjanus_ustreamer.so`

- sha256 `e73c5e415aa44afd0da16a06dfe81611eb584f660c5aaee87dc24889c019a184`
- What: GL.iNet's build of the ustreamer Janus plugin (reads the H.264 memsink, sends RTP).
- Why kept: The open plugin cannot read this ustreamer's memsink out of the box: the vendor binary speaks memsink protocol 8 (found by disassembly: `cmp w1, #8` after the 0xCAFEBABE magic check) while upstream 6.37 speaks 7, and the vendor added H.265 payloading and a /proc/gl-hw-info lookup. Protocol 8 exists upstream in 6.56-6.61, but whether GL's struct layout is the same can only be tested on the device.
- Replacement: `/usr/lib/ustreamer/janus-open/libjanus_ustreamer.so` (upstream 6.61, protocol 8) is already in the image. If `ustreamer-dump --sink kvmd::ustreamer::h264` (also open, 6.61) reads frames on the device, point `janus.cmd --plugins-folder` at janus-open and drop this file. Note: the vendor plugin embeds the string `stun:stun.l.google.com:19302`.

Symlinks created by the package, not files from the vendor: `librockchip_mpp.so.1`, `librga.so.2`, `librga.so`.

## Optional, default off

### `/usr/bin/kvmd-media`

- sha256 `a09df0606162b75a14a56e104dd65b5fc0d01d63eec8ec4d21d95fd61704ba0b`
- What: GL.iNet's closed C reimplementation of kvmd-media (H.264 over WebSocket).
- Why kept: OPTIONAL, default off (`BR2_PACKAGE_GLKVM_BLOBS_MEDIA`). Only the web UI's "direct H.264" mode needs it; WebRTC and MJPEG do not. No init script or nginx location is installed for it yet.
- Replacement: kvmd's own Python `kvmd.apps.media` with the open ustreamer Python module, subject to the same memsink test as the janus plugin.

### Wi-Fi (set `wifi`, `BR2_PACKAGE_GLKVM_BLOBS_WIFI`)

Since 2026-12-07 the option is on and installs the chip's firmware files only. The driver is our own build of the aic8800 source in the kernel tree (`kernel/build.sh kmods`); the vendor's driver builds stay on the manifest as set `wifiko`, which is never installed. Wi-Fi is only used when `/userdata/glkvm-open/wifi/wpa_supplicant.conf` exists. The firmware stays closed.

| file | sha256 |
|---|---|

| `/usr/lib/modules/6.1.141/aic8800_bsp.ko` | `5d24cc3ffec05443cf317e74a73e128dda1fa87fc1845946e4d44af859fe31f2` |

| `/usr/lib/modules/6.1.141/aic8800_fdrv.ko` | `56edbe17ac82e56d6c7aa09237bf9e53b7b120a041caaf1da7bee74ab1c8eed3` |

| `/vendor/etc/firmware/aic_powerlimit_8800d80.txt` | `00c6e0a326ba67d7dc2fb28079e5f8e53aa2e4abe59603e5fb2b43db503e2324` |

| `/vendor/etc/firmware/aic_userconfig_8800d80.txt` | `e4235b641697974113c7852ee57f52605d10119d4a959f32406ce824686f8759` |

| `/vendor/etc/firmware/fmacfw_8800d80_h_u02.bin` | `19c6d662a8bfe1dd6a7d577d489065e3ae535732f08aef5647f0082830635b5d` |

| `/vendor/etc/firmware/fmacfw_8800d80_h_u02_ipc.bin` | `0b5bf84114f37cc8115f5e64d3977876196f52fca43eb59e7bfffb43f86cb285` |

| `/vendor/etc/firmware/fmacfw_8800d80_u02.bin` | `eca42fbbc756d18b94c63774e2be13a0aafa6112b8b0726d1954b54231dca431` |

| `/vendor/etc/firmware/fmacfw_8800d80_u02_ipc.bin` | `0c82e3cad475ae53cc8ec206a7db50581d56f4f03d4ca5be4863342a0eb5ab06` |

| `/vendor/etc/firmware/fmacfwbt_8800d80_h_u02.bin` | `ec4273f6245ded65daa086f45b79a75ed2140d8d3bbd98a1e78a0efb53392457` |

| `/vendor/etc/firmware/fmacfwbt_8800d80_u02.bin` | `64950726d8ffda41ebec7a0e21b2deea0678a3f37d188147c165a88e65de8640` |

| `/vendor/etc/firmware/fw_adid_8800d80_u02.bin` | `a526cbd02fcdc495f049f3ad6b5933cb08cd984b16790c716a060d582fee1a56` |

| `/vendor/etc/firmware/fw_patch_8800d80_u02.bin` | `273429affd1e6c8ed1948ec19435f817abfe837d2ed7fa588033f87f26e6e1bb` |

| `/vendor/etc/firmware/fw_patch_8800d80_u02_ext0.bin` | `bd4797a9b45f4589d5ff5f6c67b33b4e057297ddf5602e134bb569200b9d96a2` |

| `/vendor/etc/firmware/fw_patch_8800d80_u04.bin` | `3e3f966e18610f5cb154a47a884c8a805e9307223df3e17a703582778f162337` |

| `/vendor/etc/firmware/fw_patch_table_8800d80_u02.bin` | `54deb2424bef17df7f3b78be10b6da789808b554f498f45d36ba1c4420e92ebd` |

| `/vendor/etc/firmware/fw_patch_table_8800d80_u04.bin` | `6d7862576f665aa4a73ae4728ff418870c784fc6e2b965ed0417396fd7d5d9e2` |

| `/vendor/etc/firmware/lmacfw_rf_8800d80_u02.bin` | `af451879eaf132d6cec5888dbd8e88d870c2c2d188e1cebde343ca7e3693ab6b` |


## Prebuilt but open: Tailscale

`/usr/sbin/tailscaled` and `/usr/bin/tailscale` are the official static arm64
release (version and tarball sha256 pinned in
`br-external/package/glkvm-tailscale/`), not built here because Buildroot
's own tailscale package is an old release (1.78). Open source
(BSD-3-Clause); replacement is building it from source with a newer Go.

## Deliberately NOT taken from the vendor image

| vendor file | why not |
|---|---|
| `/usr/sbin/kvmd-load-rockit-modules`, `/usr/lib/module/insmod_ko.sh` | trivial shell; ours is `/usr/sbin/glkvm-load-capture-modules` |
| `/usr/bin/lt6911c_upgrade`, `/usr/share/hdmi_firmware/v3.bin`, `/usr/share/hdmi_edid/*.bin` | bridge firmware and EDID are already programmed on the unit (firmware 49.25.3.3.1 matches). The vendor's `S23hdmi` reflashes the bridge and reboots on a version mismatch; without the tool and the firmware in the image that cannot happen. Cost: the EDID cannot be changed and a bridge that somehow lost its firmware cannot be repaired from this image (flash the stock firmware for that). |
| `ustreamer.cpython-312-*.so` (vendor Python module) | not taken: the image uses the open module from upstream 6.61 |
| `/usr/share/kvmd/glweb` (GL.iNet's web UI bundle) | closed, minified; the open UI from the fork's `web/` is used instead |
| `gl_kvm_gui`, `gl-cloud`, `rtty`, `mptun`, `gl-p2p-daemon`, `gl-pion`, `eco`, cloudflared, zerotier, netbird, vendor tailscale, snmpd, repeater, the OTA client | the point of the project |
| `/oem` partition contents | never mounted by this image; untouched on flash |

## What the closed files can reach (audit of 2026-12-07)

None of these files can be read as source, so the audit looked at what they
ask for and what they do. `scripts/verify_image.py` section 5b now enforces
the static half on every build.

**Kernel modules** (`kmpp`, `kmpp_smart`, `rockit`, `rockit_base`,
`rockit_osal`, `gl-hw-info`): no imported symbol for sockets, netfilter,
network devices, starting a program (`call_usermodehelper`), credentials,
kallsyms, kprobes, or keyboard/tty/input hooks. `rockit_osal` and `kmpp`
import `filp_open`/`kernel_read` (`kmpp` also `kernel_write`); the only
paths in them are `/dev/mpi/*` and frame-dump names under `/userdata/`,
Rockchip's debug dumps. No URL, address or host name in any of them.

**Userland**: no closed file imports `connect()`, a resolver call, `exec*`,
`fork` or `popen`. What they do import:

| file | imports | used for |
|---|---|---|
| `ustreamer` | socket, bind, listen, accept, syscall | its HTTP server on kvmd's unix socket, a kernel uevent netlink socket, a unix listener `/tmp/gl_gui` (the vendor GUI's channel, nothing connects) |
| `librockit.so` | socket, bind, listen, accept, send, recv, inet_addr, system | Rockchip's `dumpsys` debug listener, `127.0.0.1:3893`, loopback only, inside the ustreamer process |
| `lt86102sxe_setup` | socket, sendto, system | syslog over the unix socket; `system()` runs fixed `echo N > /sys/class/gpio/...` lines |
| `libRkSwCac.so`, `librga.so`, `librockchip_mpp.so` | syscall | (thread ids and similar) |
| `libjanus_ustreamer.so` | none | |

**At runtime**, with a stream running, every socket on the box was mapped to
its owner: the closed processes hold no internet socket except that loopback
listener. The only connections leaving the box were tailscaled's (control
plane and relays). The media server's DNS log for the KVM over two days,
which spans the last hours of stock firmware, shows NTP, connman's
connectivity check and `wpad` (stock), Tailscale, the idle power-off's
server name, and reverse lookups of the server's address. Nothing else.

**Limits.** Import lists do not bind code that calls `syscall()` directly
(four files import it), a few minutes of observation is not a year, and the
KVM also has 1.1.1.1 as a second resolver, so the DNS log is not complete.
Not examined: GL.iNet's changes to the kernel source we build (a readable
diff, not yet read) and the boot chain blobs (DDR init, SPL, ATF). Those run
before or beneath the kernel and have no network driver of their own, so
they would need help from code we compile to reach anything.

## GL.iNet's changes to the kernel source (read 2026-12-07)

`gl-inet/kernel-6.1` at 72f030f4 was compared with the nearest commit of
Rockchip's public tree (`rockchip-linux/kernel` `develop-6.1` at 59200fb8b,
also 6.1.118): 375 of about 84,000 files differ. `kernel/`, `fs/`, `mm/`,
`security/`, `crypto/`, `init/`, `lib/`, `arch/arm64/kernel`, `drivers/char`,
`drivers/tty`, `drivers/base` and `drivers/firmware` are identical. Nothing in
the difference looks like a backdoor or covert channel: no sockets, no
starting programs, no credential changes, no hard-coded addresses, names or
passwords.

What GL added that is in our image: multi-WAN routing changes in `net/ipv4`
and `net/ipv6` (decisions only, no new interface; strict `rp_filter` is
slightly loosened), a NAT pre-routing hook that re-routes already-NATed
connections, a HID gadget `wakeup_on_write` attribute, and the fan, LT6911,
LT86102 and SPD2010 touch drivers (root-only sysfs and misc devices).

Worth knowing, none of it a backdoor:

- `gl-hw-info` (we load the vendor's closed build) publishes the unit's GL
  cloud certificate, private key and tokens from the factory partition as
  world-readable files under `/proc/gl-hw-info/`. Everything on the box runs
  as root, and the cloud is off, so this changes nothing today.
- `/dev/lt6911c` passes any ioctl number to a V4L2 control unchecked
  (root only; worst case an oops).
- GL's `lt6911uxc.c` binds the same compatible string as the driver from our
  patch 0004. Which one binds on the box has not been checked, and
  `kernel/README.md` calling the shipped driver "not published at all" may be
  wrong.
- The config is Rockchip's reference: no KASLR, no seccomp, no LSM,
  unrestricted `/dev/mem`, `DRM_IGNORE_IOTCL_PERMIT`, the FIQ debugger and
  SysRq on the UART pins, old read-write NTFS and a wide USB host surface.
  Hardening it is a kernel build and a `recovery`-slot test.

Not covered: the vendor's own 6.1.141 kernel (ours is built from this source,
so it matters only on stock), Rockchip's changes over kernel.org, the Wi-Fi
driver (not in our image), and memory safety of the driver bodies.
