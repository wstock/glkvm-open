# Design

## Scope

This document is about the root filesystem: a squashfs meant for the unit's
1 GiB `rootfs` partition. It runs on two kernels and finds out at start which
one it is on (`vendor_kernel` in `/etc/init.d/glkvm-functions`): the open one
in `kernel/open/` (6.1.172, capture through open code) and the
vendor-compatible one in `kernel/` (6.1.141, the vendor's closed capture
modules). Kernels and U-Boot have their own READMEs. Nothing in this
repository flashes anything.

## Layout

- `/` is a read-only gzip squashfs (the compression the vendor's own rootfs
  uses, so the kernel is known to have it). Merged `/usr`.
- `/run`, `/tmp`, `/var/*` are tmpfs.
- `/userdata` is the vendor's ext4 partition, mounted `noatime,commit=5`
  after `e2fsck -p`. We only use `/userdata/glkvm-open/`; the vendor's
  `/userdata/overlay` is left alone so the stock firmware still finds its
  state after a flash back.
- Persistent pieces are bind mounts from there: `/etc/kvmd/user` (htpasswd,
  TOTP secret, override.yaml, TLS certificate), `/etc/dropbear` (host keys),
  Tailscale state.
- If `/userdata` cannot be mounted the same directories come up on tmpfs with
  the seed htpasswd, so the console still works after a damaged partition.
- The five-second journal commit interval sets a target for metadata
  commits. It gives no hard bound on data loss after a power cut.

## Boot order (`/etc/init.d`)

| script | does |
|---|---|
| S00failsafe | starts the 15-minute loader timer on flashed boots. A persistent `flash-confirmed` marker cancels it |
| S01syslogd, S02klogd, S02sysctl | Buildroot's |
| S03hwinfo | reads MAC and board facts from the factory partition (`glkvm-hwinfo`); on the vendor kernel also loads `gl-hw-info.ko` for the vendor streamer |
| S04userdata | fsck, mount, bind the persistent paths, seed htpasswd |
| S05clock | clock = max(build time, last saved time, vendor timestamp). No RTC on this board |
| S06watchdog | feeds /dev/watchdog if there is one |
| S10udev | pivot-boot entry point (docs/PIVOT.md); nothing on a flashed image |
| S11udev | eudev |
| S20hdmi | reports the HDMI bridge version. Never reflashes it |
| S41network | MAC from the factory data, DHCP on eth0; which of the lease's DNS servers are used is `dns.conf` (hook `60-dns-pin`) |
| S45wifi | Wi-Fi as the fallback link, only if `/userdata/glkvm-open/wifi/wpa_supplicant.conf` exists (see "Wi-Fi") |
| S49chrony | NTP by IP literal and DHCP option 42; steps the clock |
| S50firewall | SSH and web answer only the tailnet, the USB link and the addresses in the two `access.conf` files (the image's site file and `/userdata`) (iptables; fails open and logs it) |
| S51dropbear | key-only SSH |
| S54usbfunc | selects USB extras for kvmd-otg and loads their modules on the vendor-compatible kernel |
| S55kvmd-otg | USB gadget (keyboard, mouse, mass storage) |
| S56lt86102 | starts `glkvm-splitter` by default or the vendor daemon on request |
| S60kvmd, S61kvmd-janus, S62kvmd-nginx | the KVM stack; capture modules are loaded by S60 |
| S65bluetooth | starts D-Bus and BlueZ for the Fingerbot dongle if present |
| S70tailscale | only if `/userdata/glkvm-open/tailscale/enabled` exists |
| S80glkvm-idle | asks the server to power the box down after 20 min without a session |
| S81glkvm-lcd | status on the front screen |
| S90clocksave, S98pivotwatch, S99ready | periodic clock save; pivot-boot watcher; boot marker |

Long-running daemons run under `/usr/sbin/glkvm-supervise` (restart with
backoff, logs to syslog).

## Access

- Web: nginx on 443 (self-signed certificate generated on first boot, kept in
  /userdata) and 80 redirecting. Login `admin`, hash supplied at build time.
- SSH: dropbear, keys only, root only. Two keys baked into the read-only
  root: one forced to `/sbin/poweroff`, one admin. They cannot be changed
  without a new image.
- Root has no password unless a hash is supplied at build time.
- Tailscale: upstream static build, off until enabled; every start re-asserts
  `--accept-routes=false --accept-dns=false --netfilter-mode=off`.
  The web UI's Tailscale window (kvmd patch 0014, `/api/system/tailscale`)
  and `glkvm-tailscale` over SSH switch it on and off. The helper talks to
  tailscaled's LocalAPI on its unix socket rather than running
  `tailscale up` (which refuses to run unless every setting changed earlier
  is named again). It sets the three fixed settings before it starts a
  sign-in, because a new registration would otherwise begin with Tailscale's
  defaults; an auth key reaches it on standard input and tailscaled over the
  socket, never as an argument or a file. After a Tailscale version bump,
  `scripts/tailscale-test.playwright.js` tries off and on against a box
  that is already registered; sign-in and log-out have only been tried
  against a throwaway daemon of the same version, not on the box.
- No STUN: Janus and kvmd default to 127.0.0.1, so WebRTC uses host
  candidates only (LAN and tailnet).

## Site settings

Nothing in git names an address, hostname or MAC of a particular network.
Those come from `inputs/site/*.conf` at build time (`inputs/README.md`) and
land in `/etc/glkvm-open/site/`; `access.conf`, `idle.conf`, `wake.conf` and
`lcd.conf` and `dns.conf` are read there first and then from `/userdata/glkvm-open/`, which
wins. An image built without them filters no LAN address, never asks to be
switched off and has nothing to wake.

## Idle power-off (`glkvm-idle`)

Optional, and off in an image built without a `url`: most KVMs are simply
left on. Ours is powered only when needed, from a smart plug the server
controls, and the box cannot cut its own power. Any switched outlet works:
what it needs is one HTTP endpoint that, on a POST, shuts the box down (the
poweroff-only SSH key is made for that) and then cuts the power. So
after `minutes` (default 20) with no web UI session and no SSH session it
POSTs `url` (ours is the server's `/kvm/api/off`; an image built without one
never asks), which shuts the box down over the forced
SSH key and then switches the plug off. If the server does not answer or
refuses, the box stays on and asks again every `retry_minutes`.

- Sessions come from kvmd's `/system/clients` over the unix socket (patch
  0005 lets the local Python daemons read it; over HTTP it stays refused).
  A browser tab counts as a session only while it is used: after
  `quiet_minutes` (40) with no key, mouse or command from it, it is treated
  as closed (kvmd patch 0010 reports `quiet_s` per client). So a forgotten
  tab switches the box off after about an hour, not never.
- It never asks while the image is unconfirmed (no `flash-confirmed`: the
  first-boot failsafe owns that window) or while kvmd cannot be asked.
  A missing client list or a count that disagrees with the list also
  holds the timer.
- The clock starts at boot, so a box switched on and never used goes off
  again after `minutes`.
- About once a minute (at once when the reason for staying on changes) it also
  POSTs its state to the server's `/kvm/api/idle`, so the power page shows the
  countdown or what is keeping the box on. Display only; `report=0` stops it.
- Settings: `/userdata/glkvm-open/idle.conf` over the image's
  `/etc/glkvm-open/site/idle.conf` (`enabled`, `minutes`,
  `quiet_minutes`, `retry_minutes`, `url`), read on every 15 s tick. State for the screen:
  `/run/glkvm/idle.json`. Log: syslog tag `glkvm-idle`.

## USB serial console and network link (`S54usbfunc`)

Over the cable that already carries keyboard and mouse, the box can also be a
USB serial port and a USB network card to the server.

- `/userdata/glkvm-open/usb.conf`: `serial=1` (default) and `network=0`
  (default). `usb.conf.try` is the same file used for one start only and
  removed before anything is loaded: try a new setting with it, so a setting
  that stops the box from starting is gone on the next start.
- Serial: the server sees `/dev/ttyACM0`, this end is `/dev/ttyGS0`.
  `glkvm-rescue console` (needs `ssh -t`) or `glkvm-rescue serial 'line'`
  talk to whatever the server runs on its end (a getty: see the media
  server's `scripts/kvm-serial/`). Not a kernel console: no boot messages.
- Network: this end `usb0` 10.174.0.1/30, the server's 10.174.0.2 (MAC
  02:4b:56:4d:00:02). While it is on, dropbear allows local forwarding, so
  `ssh -J root@glkvm user@10.174.0.2` reaches the server's sshd with no
  server credential on this box. **It costs the endpoints a virtual drive
  needs** (10 in all: 3 HID, 3 serial, 3 network), so it is off unless asked
  for.
- The open kernel builds both functions in. On the vendor-compatible kernel
  they are modules (`kernel/build.sh kmods`, hashes in `kernel/kmods.sha256`).
- **Never restart kvmd-otg on a running box**: `S55kvmd-otg stop` hung it
  until the watchdog reset it (2026-12-07). A change to `usb.conf` needs a
  restart of the box.
- The firmware setup demonstration in the README used the serial function.
  If another machine fails to see the keyboard, try `serial=0` and restart.

## Wi-Fi

- The vendor-compatible kernel uses the aic8800 modules built from its
  tree and the firmware from `BR2_PACKAGE_GLKVM_BLOBS_WIFI`. The open kernel
  uses the driver and firmware staged by `kernel/open/build.sh`.
- On only when `/userdata/glkvm-open/wifi/wpa_supplicant.conf` exists
  (`country=`, one `network={}` block). No `ctrl_interface` line is needed:
  `S45wifi` gives the control socket on the command line
  (`wpa_cli -p /run/wpa_supplicant -i wlan0 status`).
- The file is written by hand, or by `glkvm-wifi` for the web UI: System
  menu, Wi-Fi (network name, typed or picked after Scan; passphrase; country
  code; Connect; Switch off) and `GET /api/system/wifi`,
  `GET /api/system/wifi/scan`, `POST /api/system/wifi`
  `{ssid, passphrase, country}`, `POST /api/system/wifi/off`. From a shell:
  `glkvm-wifi status|scan|off`, and
  `echo '{"ssid":"..","passphrase":"..","country":"GB"}' | glkvm-wifi set`.
- **A new network is tried before it replaces the old one.** The settings go
  to `wpa_supplicant.conf.new`, Wi-Fi restarts on them, and they become the
  settings only once the box is associated and holds a DHCP lease (45 s).
  Otherwise Wi-Fi retries the previous network and the page says why
  (not in range, refused, no DHCP answer). Restarting the old connection
  and obtaining another lease can take additional time. Switch off deletes
  the file and asks twice when Wi-Fi is the only link with an address.
- What `glkvm-wifi` stores is the key derived from the passphrase (PBKDF2,
  what `wpa_passphrase` prints), not the passphrase. The network name is
  stored as hex. A scan with Wi-Fi off switches the radio on for the scan
  only.
- Not supported: WPA3-only networks (wpa_supplicant is built without SAE,
  and a derived key cannot be used for it) and enterprise (802.1X) networks.
  A WPA2/WPA3 mixed network works as WPA2.
- Both links hold a lease on the same subnet. The wire is preferred: the
  Wi-Fi default route has metric 600 (udhcpc hook `70-wlan-metric`), each
  address is answered for on its own link only (`arp_ignore=1`,
  `arp_announce=2`) and routes over a link without carrier are ignored.
  Tried by taking eth0 down: the Wi-Fi address answered at once and the
  tailnet moved over. Not tried: a pulled cable.

## DNS

Every resolver of the DHCP lease is used unless `dns.conf` says otherwise
(udhcpc hook `60-dns-pin`; the image's site file, then
`/userdata/glkvm-open/dns.conf`). Ours says `servers=first`: the lease names
a logging resolver first and a public one second, and every lookup has to
reach the log. With that one
resolver down nothing resolves on the box; Tailscale still joins through its
own relays (tried) and chrony has address-only sources.

## Front screen (`glkvm-lcd`)

Display only; the touch controller is not read. Pillow draws a 456x180
frame (LAN and tailnet address, HDMI input signal and mode, sessions or the
idle countdown, build id), rotates it and writes it to `/dev/fb0` (180x456,
32 bpp), only when something changed. Settings in
`/userdata/glkvm-open/lcd.conf`: `enabled`, `rotate` (90 or 270: which way
up the panel sits), `brightness` (0..255). `glkvm-lcd --png FILE` renders a
frame to a file. Without FreeType or the DejaVu files it falls back to
Pillow's bitmap font, scaled.

## Server rescue macros (web UI, Shortcuts menu)

kvmd patch 0006. "Safe reboot" types Alt+SysRq R, E, I, S, U, B with pauses
(1, 5, 3, 3, 3 s) and always asks first. "Boot menu" and "BIOS setup" tap
F7 / Delete for 30 s: start one, then reboot the server. The keys are the
media server's (BOSGAME B100); they are in `web/kvm/index.html`, so another
machine's keys mean editing patch 0006. Safe reboot only works on a Linux
machine with SysRq enabled. The Fingerbot and Wake buttons show only when a
dongle is plugged in / a helper is set in `wake.conf` (patch 0012,
`GET /api/system/rescue`).

## Rescue from a shell (`glkvm-rescue`)

The web UI's actions for a caller who only has SSH to the box: `status`,
`snapshot [FILE]`, `type 'text'`, `key Enter`, `reisub --yes`, `wake`,
`console` / `serial` (the USB serial login above) and `power [MS] --yes`
(Fingerbot). It talks to kvmd on its unix socket; kvmd trusts a caller on
that socket whose executable is the image's own Python, which only root can
run there (patch 0007). kvmd's general unix-socket trust (`auth.usc`) stays
off because the web proxy also connects over a unix socket. Its workers
run as `www-data`.

## Wake helper (`glkvm-wake`)

Wake-on-LAN to one machine named in `wake.conf` (`mac=`, `broadcast=`), from
the web UI, `glkvm-rescue wake` or `POST /api/system/wake` (patch 0008). At
power-on it also waits (`wait=90`) and sends the packet by itself when the
machine this KVM looks after (`server=`, `ports=`) answers on none of its
ports for a further minute; `auto=0` stops that. The point: with the main
machine down, powering the KVM brings up a second machine to work from.
With no `mac` nothing is sent and the button is hidden. Seen declining
(server up); a helper actually booting from the boot-time packet: not tried.

## Fingerbot

GL.iNet's FGB-01 button presser, whose USB dongle goes in the KVM. `S65bluetooth`
starts D-Bus and BlueZ only when the dongle is present; `/usr/sbin/fingerbot`
is our own client (`read` and `image-version` never move the arm). The web
UI's two buttons (0.5 s press, 6 s hold; both ask first) and
`glkvm-rescue power` press whatever the arm is mounted on. Powering a
machine on with it works. Whether a short press shuts a running Linux
machine down is not established here.

## Remembered logins

kvmd patch 0009. A session started with "Forever" on the login page is kept
as the SHA-256 of its token in `/userdata/glkvm-open/sessions.json`, so it
survives a power-off and a new image; the cookie has a 400-day max-age that
the page renews on each visit (`POST /api/auth/renew`), and `auth.expire: 0`
removes kvmd's 12-hour cap. Logout forgets that browser; any change to the
htpasswd file, or deleting `sessions.json` and restarting, ends them all.
Timed sessions are memory-only as before. The cost is plain: a stolen cookie
stays good until one of those happens.

## HDMI identity (EDID) and the splitter (`glkvm-splitter`)

The computer's cable ends in an HDMI splitter (LT86102SXE) that feeds the
capture chip and the loop-out socket, and it is the splitter that tells the
computer which screen it is talking to. No kernel driver runs it: a program
sets it up over I2C at every start, loads an EDID into it, and re-tunes its
receiver when the input clock changes. Ours is `glkvm-splitter`, written from
recordings of the vendor program's I2C traffic (`tools/i2ctrace`) on our
unit; Rackside-RM10 showed that this could be done.

- Without a file of yours the computer sees what it saw under the vendor
  program: the first block of the capture chip's own EDID (kept in that
  chip's flash; ours names itself "ROG PG248Q") and the vendor program's
  second block, 1920x1080 at 60 Hz preferred, 150 MHz at most.
- `/userdata/glkvm-open/edid.bin` (128 or 256 bytes, or hex text) is served
  instead, as it is, after a check of header and checksums. Restart the box
  or `/etc/init.d/S56lt86102 restart`; the computer sees a replug.
- If the capture chip's EDID cannot be read, a plain 1920x1080 EDID named
  "glkvm-open" is served.
- Tried on the unit with signals arriving at 640x480, 720x576, 800x600,
  1024x768, 1280x720 and 1920x1080, and with 3840x2160 at 30 Hz (297 MHz),
  which the computer was made to send: the receiver locked and the picture
  reached a browser. The vendor program was never recorded above 150 MHz,
  because its EDID does not offer such modes; an `edid.bin` that offers 4K
  has not been served yet.
- A clock that arrives without a steady picture gets the receiver tuned
  anyway after a second, then again at growing intervals (to 30 s). Without
  that, about half of the returns of a signal that had gone away (an output
  switched off and on, as a restarting computer does) left the program
  waiting for a picture before tuning and the receiver waiting to be tuned:
  "no input" for good, no picture on the KVM until the computer changed
  its output again. Tried with 32 off-and-on cycles of the computer's
  output: none left dark, where 4 of 8 were before.
- The vendor program's privacy modes (loop-out off while someone watches) are
  not there: the two signals kvmd sends are accepted and ignored.
- `program=vendor` in `/userdata/glkvm-open/splitter.conf` starts the
  vendor's closed program instead, while the image still carries it.

An unpowered KVM cannot look connected, so the "always connected" half lives
on the computer: ours forces the connector on in its kernel with a copy of
the same EDID.

## Left out on purpose

gl-cloud, rtty, mptun, gl-p2p-daemon, gl-pion, the eco/Lua cloud scripts,
cloudflared, ZeroTier, NetBird, the vendor's Tailscale, gl_kvm_gui (the
vendor's touch GUI), repeater, snmpd, the OTA client and kvmd's `/upgrade/*`,
`/astrowarp`, `/netbird`, `/cloudflare`, `/zerotier`, `/tailscale` APIs
(patch 0001 plus deleted modules), IPMI, VNC, ATX.

## Known weaknesses

- GL.iNet's ATX power board does not work: kvmd's `glatx` driver for it calls
  the vendor's closed `/usr/sbin/atxpower`, which this image does not carry,
  and `atx` is `disabled` in `main.yaml`. Adding it would mean one more closed
  file in BLOBS.md and someone with the board to test it.
- The server sees a USB serial port beside keyboard and mouse (`usb.conf`
  `serial=0` removes it). Not tried: whether every BIOS still takes the
  keyboard with it present, and what Windows makes of it.

- kvmd and janus run as root, as on the vendor system. nginx does not: its workers are `www-data` and reach the sockets in `/run/kvmd` through that directory's group (tried 2026-12-09: pages, login, both websockets).
- Which way up the front screen's picture is has not been checked by eye
  (`rotate` in lcd.conf).
- Closed capture code remains: see BLOBS.md.
- kvmd source is 1.10.0, blobs are 1.10.3: see DRIFT.md.
