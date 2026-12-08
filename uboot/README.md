# U-Boot for the GL-RM10

Our own U-Boot proper, built from Rockchip's public tree
(`rockchip-linux/u-boot` `next-dev`, commit in `build.sh`, `rv1126b_defconfig`)
with the patches in `patches/`. GL.iNet publishes no U-Boot source for this
board. Flashed to the unit on 2026-12-07.

What is ours and what is not:

- **Ours:** the `uboot` payload of the FIT in the `uboot` partition (LBA 0x4000).
- **Still vendor bytes:** the ATF pieces and the U-Boot device tree in the same
  FIT (the vendor tree is Rockchip's `rv1126b-evb` minus the SD card), and
  everything before it: DDR init and SPL (`MiniLoaderAll.bin`, closed blobs).
- The partition holds two 2 MiB FIT copies. Copy 1 is ours, **copy 2 stays the
  vendor's**: SPL falls back to it if copy 1 fails its hashes.

What the vendor U-Boot had that this one does not: the reset-button menu on
the LCD ("release to loader/uboot" countdowns, factory reset) and the web
recovery page at 192.168.1.1. What replaces them: hold the reset button while
it powers on and it enters Rockchip loader mode (patch 0001; not yet tried by
hand). `reboot loader` from Linux works as before.

How to tell which U-Boot booted: `/proc/cmdline` has `glkvm_uboot=1` and
`androidboot.fwver=...uboot-1c535d65...`; the vendor's says `uboot-50620-dirt`.

## Build and pack

    uboot/build.sh                                           # on the build host; ~10 s, reproducible
    python3 -I uboot/mkimg.py uboot --vendor <unp>/uboot.img \
        --uboot u-boot-nodtb.bin --keep-vendor-copy --out output/uboot/uboot.img

`<unp>` is the unpacked official 1.10.3 firmware. Write with
`rkdt wl 0x4000 uboot.img`. Back to the vendor's: `wl 0x4000 <unp>/uboot.img`.

## Testing a build without writing the `uboot` partition

There is no serial console without opening the case, so a new build is first
started **by the installed U-Boot from the `recovery` slot**: a hang there
costs a plug cycle, nothing more.

    GLKVM_KCFLAGS="-DGLKVM_CHAIN" uboot/build.sh
    mkimg.py chain --template <unp>/boot.img --uboot u-boot-nodtb.bin \
        --dtb vendor.fdt --stub chainstub.bin --out recovery-chain.img
    rkdt wl 0x18000 recovery-chain.img; then reboot with the argument "recovery"

It should come up in Linux from `boot` with `glkvm_uboot=1`. Afterwards put the
stock kernel back in the slot (`wl 0x18000 <unp>/boot.img`).

Three things this route needs, all found the hard way on the unit:

1. The vendor U-Boot does not hand over everything it loads as "kernel": the
   device tree appended to U-Boot goes missing. `chainstub.S` is loaded at
   0x41000000 and copies U-Boot plus tree to 0x40200000 itself.
2. The notes SPL leaves in RAM (ATAGS) are wiped by then, so `dram_init` fails.
   `-DGLKVM_CHAIN` (patch 0003) re-creates the memory and boot-device notes.
   **Never define it for an image meant for the `uboot` partition.**
3. Progress is reported over USB: `-DGLKVM_DIAG_N=<n>` (patch 0002) reboots
   into loader mode just before init call n (1000 = start of late init, 1001 =
   enter our own rockusb instead). The host sees `2207:110f` or it does not.

Proven on the unit with the installed build (sha256 of `u-boot-nodtb.bin`
f7d6b5e3...): warm and cold boot, `reboot loader` and `rkdeveloptool`
`ppt`/`wl`/`rd` through our rockusb with read-back, the one-shot `recovery`
slot boot and return, HDMI capture 1080p60 and USB HID.
