# The open kernel

A second kernel for the RM10, with no closed module: Rockchip's public
`develop-6.1` tree (Linux 6.1.172) plus the patches in `patches/`, and the
chip maker's public AIC8800 Wi-Fi driver as external modules.

    kernel/open/build.sh all        # on the build host, about 3 minutes
    kernel/open/mkfit.sh IMAGE DTB VENDOR_BOOT_IMG OUT

The idea and nine of the patches come from
[Rackside-RM10](https://github.com/Rackside-KVM/Rackside-RM10), which found
that the hardware H.264 encoder needs no closed code: the driver the vendor
ships as `kmpp.ko` is in Rockchip's public tree and only has to be switched
on (`CONFIG_ROCKCHIP_MPP_SERVICE`). `patches/ORIGIN` says where each patch
comes from. Ours on top: `rm10.config`'s last block, the build and packing
scripts, `../rsce.py`.

**This is the kernel in `boot` on our unit since 2026-12-09.** The other one
(`kernel/build.sh`, GL.iNet's tree brought to 6.1.141) exists to load the
vendor's closed capture modules; it moved to the `recovery` slot as the way
back.
The image runs on both: start scripts ask `vendor_kernel` (glkvm-functions)
and pick the capture path, see docs/DESIGN.md.

## What differs from the vendor-compatible kernel

| | `kernel/` (6.1.141) | `kernel/open/` (6.1.172) |
| :--- | :--- | :--- |
| Capture | closed rockit + kmpp modules, vendor's closed ustreamer | Rockchip's `lt6911c` and `rkcif`, open `mpp_service`, upstream ustreamer with an MPP encoder (`ustreamer-mpp`) |
| Device tree | the vendor's shipped blob | built here from GL.iNet's board files, without the cloud-token and `gl_hw` nodes |
| Wi-Fi driver | GL.iNet's in-tree copy, our build | AICSemi's public source as Radxa packages it, with its firmware |
| USB serial and network functions | modules (the Image stays the vendor's byte for byte) | built in |
| `/dev/crypto` | there, world-writable until udev narrows it | not built |
| Mass storage | CD images to 700 MB | PiKVM's DVD and inquiry patches |
| Config | not readable on the device | `/proc/config.gz` |
| Front screen touch | no driver | read-only SPD2010 driver (we do not use it) |

## Found on our unit (2026-12-09)

- **U-Boot gives the kernel `rk-kernel.dtb` from the resource image, not the
  FIT's `fdt`.** A FIT with the new device tree only in `fdt` booted the new
  kernel with the vendor's device tree: everything came up except capture
  (the open driver binds `lontium,lt6911c`, the vendor's tree says
  `lontium, lt6911`). `mkfit.sh` puts the device tree in both places;
  `../rsce.py` is the tool for the resource image.
- From the `recovery` slot, on image `5b9abe4797ab`: SSH 28 s after the
  restart, wire and Wi-Fi on their usual addresses (Wi-Fi MAC is the factory
  MAC + 1, set by S45wifi), Tailscale connected, kvmd started `ustreamer-mpp`,
  a 1920x1080 snapshot with the right colours, 150 frames of valid H.264
  (Constrained Baseline, level 4.1) in 2.5 s, Janus loaded the 6.67 plugin,
  the server saw keyboard, mouse and the serial port, and
  `glkvm-reboot-loader` reached loader mode.
- Again on image `c2f704bbf3cf`, with our own splitter program and nginx's
  workers unprivileged: the same, the front screen and `glkvm-rescue status`
  show the HDMI mode (asked of the bridge through V4L2), and Janus answers a
  `watch` request with an H.264 offer.
- In headless Chrome (`scripts/video-test.playwright.js`): WebRTC H.264,
  1920x1080, 60 frames a second measured over 20 s. The rescue-macro page
  test passes, and a Shift keypress sent with `glkvm-rescue key` arrived at
  the server's X input.
- Written to `boot` on 2026-12-09 through loader mode, with the 6.1.141
  kernel written to `recovery`. Came up after a restart and after a power
  cycle at the plug; the fallback was started once from `recovery` and works.
- The streamer sends a constant bit rate (about 7 Mbit/s for a still desktop
  where the vendor's sent about 1.5): worth tuning.
- Not tried yet: 4K input, a virtual drive, the Fingerbot press, a day of
  uptime.

## Testing a build

While `recovery` holds the fallback kernel, a test there takes the fallback
away until it is written back. Write the FIT to `recovery` (`wl 0x18000`, or `dd` to `/dev/mmcblk0p4` on the
running box), then restart with the argument `recovery`: U-Boot boots that
slot once and any other restart, or a power cycle, returns to `boot`.

    sed 's/b"loader"/b"recovery"/' /usr/sbin/glkvm-reboot-loader > /tmp/rr; sh /tmp/rr
