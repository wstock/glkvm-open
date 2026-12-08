# Build inputs (not in git)

`scripts/build.sh` looks here by default; each can be overridden with the
environment variable of the same name as in `br-external/board/rm10/post-build.sh`.

| file | what |
|---|---|
| `poweroff_key.pub` | OpenSSH public key. Installed with `command="/sbin/poweroff"`: authenticating with it shuts the KVM down and does nothing else. |
| `admin_key.pub` | OpenSSH public key with a normal root shell. Must be a different key. |
| `htpasswd` | Web UI logins, at least user `admin`. Make it with `htpasswd -5 -c inputs/htpasswd admin` (sha512). A file written by `kvmd-htpasswd` (`{SSHA512}`) also works. Hashes only; not bcrypt (`-B`), the image has no bcrypt module. |
| `root_hash` | Optional. A crypt(3) hash for root, used only by the serial console login. Without it root has no password. |

| `site/` | Optional directory of settings for your own installation, baked into the image as `/etc/glkvm-open/site/` (below). |

A build with any of the first three missing stops, unless
`GLKVM_ALLOW_UNPROVISIONED=1` is set: that gives a test image nobody can log
in to (marked by `/etc/glkvm-open/UNPROVISIONED`, and `verify-image.sh` says so).

## site/

The image carries no address, hostname or MAC of anybody's network. What an
installation needs goes here, as `key=value` files read *under* the file of
the same name in `/userdata/glkvm-open/` on the box (so a setting can still be
changed on a running KVM without a new image). No secrets: the build refuses
a file that looks like it holds one.

| file | keys | without it |
|---|---|---|
| `access.conf` | `allow=192.168.1.10 192.168.1.20` the LAN addresses that may reach SSH and the web UI (the tailnet and the USB link always may) | nothing is filtered |
| `idle.conf` | `url=https://server.example/kvm/api/off` what to POST when the box has been idle, so the server shuts it down and cuts its power | the box never asks to be switched off |
| `wake.conf` | `mac=` of a helper machine to wake, `server=` the machine this KVM looks after, `ports=22 443`, `broadcast=192.168.1.255` | the Wake button and the boot-time wake do nothing |
| `dns.conf` | `servers=first` use only the first DNS server of the DHCP lease (for a logging resolver that must see every lookup) | all the lease's servers are used |
| `lcd.conf` | `rotate=`, `brightness=`, `enabled=` | defaults |

## buildroot-release.asc

The public key(s) Buildroot releases are signed with (today Arnout Vandecappelle,
fingerprint `18C7 DF28 19C1 733D 822D 599E A500 D6EE 9CB0 E540`, from the URL each
`.sign` file names). The media server's `scripts/kvm_open_update.py` only bumps
`buildroot.pin` to a release whose `.tar.xz.sign` verifies against this file; checked
against the 2025.02.20 hash that was already pinned here. A release signed by anyone
else is reported and not installed: add their key here by hand after checking it.

