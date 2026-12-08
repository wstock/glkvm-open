# Pivot boot: try our userland for one boot, with no partition written

The stock firmware stays installed and stays the default. Our root
filesystem is an unpacked directory on `/userdata`; a small hook in the
stock firmware's boot sequence switches the root to it when, and only when,
a one-shot flag is set. A power cycle at any point brings the stock system
back.

Status: run on our unit on 2026-12-06, on stock firmware 1.10.3 with that
day's image, before anything was flashed: web UI up 37 s after `reboot`,
1920x1080 at 60 fps captured and encoded, a key press reached the server,
and the next power-on was stock again with no filesystem recovery. It has
not been repeated with later images (which add our own kernel's modules for
USB serial and Wi-Fi; on the stock kernel expect those two to be absent).
The logic is also tested in a container simulation
(`scripts/pivot/test-in-docker.sh`, real hook, real `install.sh`, real
`pivot_root` and mount moves, x86 busybox standing in for both systems).

## How it works

The stock PID 1 is busybox init. Its `rcS` expands `/etc/init.d/S??*` once
and runs the names in order. `S08overlayfs` switches to the overlay root
(squashfs below, `/userdata/overlay/upper` on top; the squashfs stays at
`/rom`). The next name is `S09re-mountall.sh`, sourced in a subshell.

`scripts/pivot/S09re-mountall.sh` replaces that file (written through the
mounted overlay). At boot it:

1. runs the stock script from `/rom` first, unchanged (in a subshell, because
   it ends in `exit`);
2. decides: **stock** unless `/userdata/glkvm/try-once` exists (trial), or
   `/userdata/glkvm/boot-ours` exists and `boot-count` is below 2 (persistent);
3. records the decision before anything else: deletes `try-once` (and a stale
   `confirmed`), or increments `boot-count`; `sync`. If that cannot be
   recorded, stock boot;
4. checks the tree; any doubt is a stock boot:
   - the manifest's sha256 equals `tree.id` (written when staging verified
     every file),
   - `uname -r` equals the kernel the image was built for,
   - the number of entries in the tree equals `tree.count`,
   - mount-point directories, the entry script and `authorized_keys` exist,
   - 18 files the boot cannot do without (busybox, loader, libc, the early
     init scripts, dropbear, the keys, gl-hw-info.ko, nginx, kvmd's config)
     match the manifest by sha256.

   Hashing all 4,600 files would add several seconds of eMMC reads to every
   boot; that full check runs at staging time and in `dry-run --full`;
5. hands over: bind-mounts the tree on `/mnt`, remounts the bind read-only,
   puts fresh tmpfs on its `/run` and `/tmp`, writes the mode to
   `/run/glkvm-open/pivot`, `pivot_root /mnt /mnt/vendor`, then moves `/proc`,
   `/dev`, `/sys` and `/userdata` (with their submounts) across. Every step
   before `pivot_root` is undone on failure and the stock boot carries on.

After the hand-over the stock `rcS` is still running and still walking its
list of *vendor* names, now resolved in *our* root. Names that do not exist
are skipped. Exactly one exists: `S10udev`, the first one. In our tree that
file is the pivot entry (`rootfs-overlay/etc/init.d/pivot-entry`); it runs
`/usr/sbin/glkvm-pivot-rc`, which stops what the vendor started before the
hook and then runs our whole `/etc/init.d/S??*` sequence once. Our real udev
script is `S11udev`, our network and SSH scripts are `S41network` and
`S51dropbear`, so no other vendor name matches; `verify-image.sh` fails the
build if one ever does.

PID 1 remains the vendor's busybox init for the session. It then starts its
already-parsed `console::respawn:/sbin/getty` (ours, by path) and at
shutdown runs `/etc/init.d/rcK`, `/sbin/swapoff -a` and `/bin/umount -a -r`,
all resolved in our root. `poweroff` and `reboot` from our userland are
busybox applets that signal PID 1, which the vendor init understands; the
forced SSH key therefore still powers the box off cleanly.

## What of the vendor system is still running after the hand-over

| what | fate |
|---|---|
| PID 1 (busybox init) and the `rcS` shell | stay; they are the boot |
| `syslogd`, `klogd` (S01, S02) | stopped by `glkvm-pivot-rc`; ours start |
| `log-guardian` (S01) | stopped (any process whose executable is under `/vendor`) |
| `mount-helper`, `seedrng`, `sysctl`, `async-commit` (S00-S05) | one-shot, already finished |
| zram swap (S01zram) | kept: kernel state, harmless and useful |
| the vendor root at `/vendor`, squashfs at `/vendor/rom`, its `/run`, `/tmp`, `/var/log` tmpfs | stay mounted (PID 1 runs from there), unused |
| `/oem` | unmounted |
| everything from S10 on (udev, watchdog, gl-cloud, rtty, GUI, kvmd ...) | never started |

## Returning to stock

- Trial: the flag is already gone, so any reboot or power cycle is stock.
  `glkvm-pivot-watch` reboots by itself after 20 minutes (configurable)
  unless `/userdata/glkvm/confirmed` exists; `install.sh --confirm` creates it.
- Persistent (`boot-ours`): the hook counts each boot; our system resets the
  counter once eth0 has an address, sshd runs and :443 listens. If that does
  not happen within 5 minutes it reboots; at a count of 2 the hook boots stock.
- A hang with no network: cut the power at the plug. Stock comes back.
- `/userdata/glkvm/disabled` (any content) forces stock.

## Files on the KVM

`/userdata/glkvm/`: `root/` (the tree), `manifest.sha256`, `tree.id`,
`tree.count`, `kernel`, `hook.sh` (staged copy of the hook), `try-once`,
`boot-ours`, `boot-count`, `trial-minutes`, `confirmed`, `hook.log`,
`pivot.log`. Our persistent configuration is separate, in
`/userdata/glkvm-open/`, as on a flashed image.

The only thing changed in the stock system is the content of
`/etc/init.d/S09re-mountall.sh`. `--uninstall` writes the stock content back
through the overlay. It does not delete the file: a delete through overlayfs
leaves a whiteout and the stock script would disappear with it. The overlay
keeps its own (now identical) copy, so a later firmware update that changes
that script in the squashfs would be shadowed by it; remove the upper copy
at the next factory reset or accept it (the file is 30 lines and has not
changed between 1.10.0 and 1.10.3).

## Commands (media server; `KVM_SSH` is the root-shell command prefix)

    export KVM_SSH="ssh root@192.168.1.50"
    scripts/pivot/install.sh --status
    scripts/pivot/install.sh --stage              # upload + verify output/rootfs.tar
    scripts/pivot/install.sh --dry-run --full     # what the next boot would do
    scripts/pivot/install.sh --selftest           # every decision branch, on the KVM
    scripts/pivot/install.sh --install-hook       # inert until armed
    scripts/pivot/install.sh --arm 20             # next boot is ours, once
    $KVM_SSH reboot
    # ... on our system (KVM_SSH now needs the glkvm_admin key):
    scripts/pivot/install.sh --status
    scripts/pivot/install.sh --confirm            # or let it return by itself
    $KVM_SSH reboot                               # back to stock
    scripts/pivot/install.sh --disarm
    scripts/pivot/install.sh --uninstall [--purge]

The staged tree doubles as the root for `scripts/chroot-test.sh` (its default
`--dir`).

## Not known until it runs on the device

See the list in the round-2 hand-back; the main ones: that the vendor
`rcS` really is the published loop, that `pivot_root` is accepted from the
overlay root onto a bind of `/userdata`, that our kvmd-otg can build the USB
gadget from nothing (the chroot test kept the vendor's), that capture works
without the vendor's `S23hdmi` having run, and whether the hardware watchdog
needs feeding (our `S06watchdog` feeds it if `/dev/watchdog` exists).
