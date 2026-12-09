# Kernel (phase 4): status and findings

**There are two kernels now.** This directory builds the one that loads the
vendor's closed capture modules; since 2026-12-09 it sits in the `recovery`
slot as the way back. `open/` builds the one that needs none of them and is
in `boot` (`open/README.md`). `rsce.py` here is for both: it
lists a Rockchip resource image and replaces a file in it, which is how a new
device tree reaches the kernel (U-Boot takes `rk-kernel.dtb` from there, not
from the FIT).

Nothing in this directory touches the KVM. It builds a kernel on the build
host and checks it against the vendor's closed modules.

**Read this as the notebook it is.** It was written on 2026-12-06, before the
first boot, and is kept for the findings and the reasoning. Since then the
kernel built here has been started through the `recovery` slot as described
under "Safest test of a new kernel" (that route works: the register is
honoured, a FIT without a ramdisk is accepted) and has run from `boot` on our
unit since 2026-12-06, with the vendor's device tree and closed capture
modules. Where a section below says "not done" or "unproven", that was the
state on the day it was written.

    kernel/build.sh all        # on the build host

`build.sh` stages: `tools` (ARM GNU 10.3-2021.07, the compiler named in the
vendor kernel's banner; flex), `src` (gl-inet/kernel-6.1 at a pinned commit),
`bump` (kernel.org incremental patches 6.1.118 -> 6.1.141, `-F0`), `patch`
(`patches/`, see `patches/ORIGIN`), `config` (`rv1126bp_gl_rm10_defconfig` +
`config.fragment`), `build` (Image, modules, `rv1126bp-gl-rm10.dtb`; 85 s on
16 threads), `check` (`check_modules.py`). Work directory
`~/glkvm-work/kernel` on the build host; the closed `.ko` files go in
`vendor-ko/` there, never in git.

## Modules for the rootfs (`build.sh kmods`, since 2026-12-07)

`config.fragment` asks for `USB_G_SERIAL=m` and `USB_G_NCM=m`, which builds
`u_serial.ko`, `usb_f_acm.ko` and `usb_f_ncm.ko` as modules without touching
the Image (checked: same sha256, aae9b1f9..., before and after). `kmods`
strips them and the two aic8800 Wi-Fi modules into `$KWORK/kmods`; the rootfs
build copies them to `/lib/modules/6.1.141/glkvm/` and refuses any whose hash
is not in `kernel/kmods.sha256`. After a rebuild that changes a module, copy
the new `SHA256SUMS` over that file on purpose.

The modules are stripped of debug info and of their build-id note. That note
is a hash over the debug info, which names the build directory: with it the
pins only held in one work directory (found by the first build from a clean
checkout, 2026-12-08). Without it the five files are byte-identical wherever
they are built. The Image still carries its build id and so differs between
work directories; nothing pins it.

## What the shipped kernel is (firmware 1.10.3)

- `Linux version 6.1.141 (vscode@ad634294c0db) (aarch64-none-linux-gnu-gcc ...
  10.3-2021.07 ...) #1 SMP Sun Nov 22 10:03:44 UTC 2026`, uncompressed arm64
  Image inside the `boot` FIT.
- No embedded config (no `IKCFG_ST` marker). vermagic of every vendor module:
  `6.1.141 SMP mod_unload aarch64`: no localversion, no preempt, **no
  modversions** (no `__versions` section in any `.ko`, no CRC strings in the
  image), **no module signatures**.
- No kexec (`machine_kexec`, `kernel_kexec`, `kimage_*` absent from its
  kallsyms), no loop driver.

## Source

- `gl-inet/kernel-6.1` (public, "Supports GL-RM1PE/GL-RM10/GL-RM10RC", last
  sync 2026-09-02, commit 72f030f4) is Rockchip's 6.1 BSP at **6.1.118** with
  the RM10 board files: `rv1126bp-gl-rm10{,-c4,-evt1}.dts`,
  `rv1126bp_gl_rm10_defconfig`, `drivers/gl-hw-info`, `drivers/kmwan`,
  `drivers/gl-fan-driver`, the aic8800 Wi-Fi driver, rkcif, rockchip MPP OSAL.
- It is **not** the source of the shipped kernel, which is 6.1.141 and newer
  in three ways (all read off the image's symbol table):
  1. stable level: closed by the kernel.org patches plus `patches/0001`, `0002`;
  2. configuration: about 45 options the published defconfig lacks
     (`config.fragment`);
  3. Rockchip/GL driver revisions: the shipped rkcif, rkisp, rkvpss, rga,
     rk-dma-heap, dvbm, otp and pwm drivers are later revisions, and the
     shipped LT6911C driver (binds `"lontium, lt6911"`, has the `version`,
     `resolution`, `real_resolution` sysfs files) is not published at all: the
     tree has Rockchip's 0.1.0 driver, which does not bind. `patches/0004`
     (from macpit/glkvm-rm1pe-kernel, a reconstruction for the sibling RM1PE)
     fills that one. 99 function names exist only in the vendor image.
- Rockchip's own public tree (`rockchip-linux/kernel` `develop-6.1`, now at
  6.1.172) has the RV1126B SoC and the `rv1126bp-evb-v14` board the RM10
  device tree claims to be (`model = "Rockchip RV1126B-P EVB V14 Board"`), but
  no GL board files. It is where the later driver revisions would come from.
- The published `rv1126bp-gl-rm10.dts` is also older than the shipped device
  tree: the shipped one adds `hwspinlock@21210000`, more OTP cells, OPP
  entries and `gl_hw/capability_data`. `-c4` and `-evt1` are further away.
  **A first boot should carry the device tree from the vendor `boot` image,
  not the one built here.**

## What was checked

- `check_modules.py`: all ten vendor modules have the built kernel's vermagic
  and every imported symbol is exported by the build (0 unresolved of 407
  distinct imports of the six capture modules). `CONFIG_ROCKCHIP_DVBM` is what
  makes kmpp's imports resolve.
- `compare_kernels.py`: function-by-function comparison of the vendor Image
  with ours (same compiler, address-dependent instructions masked). **96.4 %
  of 42,212 common functions are instruction-identical**, including 378 of
  379 `tcp_*`, 585 of 587 `ext4_*`, all `kobject*`. Before `config.fragment`
  it was 81 %: the missing options moved fields in `sk_buff` and friends.
  Of the 384 functions the closed capture modules import, 363 are identical.
  The 21 that differ are all in Rockchip media drivers (rkcif, rkisp, rkvpss,
  rga, rk-dma-heap, iommu) plus two with only data-address differences.

## What is not known

- Whether capture works. The closed `rockit_base.ko` talks to rkcif through
  `rkcif_rockit_*`; the shipped rkcif is a later revision with larger private
  structs (e.g. an offset 29608 where ours has 28648). If a struct shared
  across that interface changed, the modules load and then misbehave. Only a
  boot on the device answers it. The RM1PE project reports capture working on
  the same tree and modules; that is their claim, not our test.
- The exact vendor configuration. The symbol comparison finds options that
  add code, not ones that only change behaviour.

## Boot chain facts (from the 1.10.3 image and the recon dump)

- U-Boot 2017.09 (Rockchip), `bootcmd=boot_fit;boot_android ${devtype} ${devnum};`,
  `bootdelay=1`. `boot_fit` = "Boot FIT Image from memory or boot/recovery
  partition".
- `boot` is a FIT with **external data**: 0x800-byte header, then `fdt`,
  `kernel` (uncompressed Image), `resource` (type `multi`), each aligned to
  0x200 and each with a sha256 over the raw data (recomputed here: all three
  match). Built with the equivalent of `mkimage -E -p 0x800 -B 0x200`.
  The `signature` node under the configuration has no value, U-Boot's binary
  carries "Verified-boot requires CONFIG_FIT_SIGNATURE enabled": hashes are
  checked, signatures are not (not seen on a serial console by us).
- `resource` is a Rockchip RSCE image holding the boot-time bitmaps and
  **`rk-kernel.dtb`, a second copy of the device tree that U-Boot itself
  reads** (reset-button `gpio-keys` `KEY_RST`, the "release to loader"
  countdown). A changed device tree has to go in both places.
- `recovery` holds a complete second FIT: the same kernel and device tree
  plus a ramdisk. On the unit both `boot` and `recovery` are byte-identical to
  the official 1.10.3 image, so both can be restored from a public file.
- `misc` holds no boot command. `backup` (32 MiB) is empty and nothing in
  U-Boot's strings refers to it. No boot counter (`bootcount`, `bootlimit`,
  `altbootcmd` absent). A/B code is compiled in but there are no slots.
- Boot mode comes from the PMU register written by `syscon-reboot-mode`
  (`mode-recovery = 0x5242c303`, `mode-loader = 0x5242c301`; the loader value
  is proven on this unit) or from a `boot-recovery` command in `misc`.

## Safest test of a new kernel (not done)

Write the new FIT to **`recovery`**, leave `boot` alone, then restart with the
reboot argument `recovery`. U-Boot boots the `recovery` FIT once; our FIT has
no ramdisk and the usual `root=PARTUUID=...`, so it should come up on the
normal rootfs. If it hangs, cutting its power clears the register
and the next boot is the stock kernel from `boot`. Use the register, never
`misc`: a `misc` command persists across power cycles.

Unproven parts, in order of weight: that this U-Boot build honours
`recovery` from the register (only `loader` has been seen to work); that a
ramdisk-less FIT is accepted in that mode; that the register does not survive
the plug cycle. All three are settled by one harmless trial: `reboot
recovery` with the **stock** recovery image in place and watch what comes up.

kexec is not available: the running kernel has no kexec support and no way
to add it as a module.
