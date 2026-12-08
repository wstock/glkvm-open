# Source drift: public GPL source 1.10.0 vs shipped firmware 1.10.3

kvmd here is built from the public fork `gl-inet/glkvm` at commit
`3e8dd23c4bd638a4650433664cc3b0f3b4d29395` (the newest public source, tagged
for firmware 1.10.0). The unit runs firmware 1.10.3, whose kvmd ships as
`.pyc` only. The two were compared module by module (code-object comparison of
the vendor's Python 3.12 bytecode against the source compiled with 3.12).

Result: 204 modules identical, 15 differ, none missing on our side apart from
`ipmi` and `vnc` (absent from the vendor image, removed from ours as well).

| module | what 1.10.3 has that the source lacks (as far as names show) |
|---|---|
| `kvmd/aioproc.py` | small changes |
| `kvmd/apps/__init__.py` | config scheme changes |
| `kvmd/apps/kvmd/server.py` | `__apply_streamer_params`, `__calc_internal_need`, `__handle_gl_webrtc_false`, `__write_bitrate` |
| `kvmd/apps/kvmd/streamer.py` | `sync_internal_required` |
| `kvmd/apps/kvmd/api/{fingerbot,init,switch,system,twofa,upgrade}.py` | handler changes (`upgrade.py` is removed here anyway) |
| `kvmd/apps/kvmd/switch/sysfs_device.py` | small changes |
| `kvmd/apps/otg/__init__.py` | gadget changes |
| `kvmd/apps/otgconf/__init__.py` | `__bind_dwc3`, `__recover_unbound_dwc3`, `__wait_udc` |
| `kvmd/htserver.py`, `kvmd/utils.py` | small changes (`has_screen`) |

What this means in practice, all of it unverified until the on-device test:

- **Streamer control.** 1.10.3's kvmd passes parameters to the vendor
  ustreamer in ways 1.10.0 does not. The vendor ustreamer binary in the image
  is the 1.10.3 one, driven by 1.10.0's kvmd. A mismatch in command line or
  bitrate handling shows as no video or a streamer restart loop.
- **USB gadget recovery.** 1.10.3 re-binds dwc3 when the UDC is missing.
  Without it, a gadget that fails to come up stays down until reboot.
- **Web UI.** The firmware's default UI is GL.iNet's closed `glweb` bundle,
  which is not in the GPL repository. This image serves the open `web/` tree
  from the source; 40 files differ from the vendor's copy of that tree.
- **nginx.** The location files come from the source's `configs/nginx`;
  `nginx.conf` and `ssl.conf` are our own.

Also different from the vendor: Python 3.12 and glibc 2.41 as on the device,
but from upstream Buildroot 2025.02, and upstream Janus 1.3.1 built here instead of the vendor's
build of the same version.

GL.iNet is obliged to publish the 1.10.3 source (kvmd is GPL-3.0). Asking for
it is the clean fix; when it appears, bump the commit in
`br-external/package/glkvm-kvmd/glkvm-kvmd.mk` and re-check both patches.
