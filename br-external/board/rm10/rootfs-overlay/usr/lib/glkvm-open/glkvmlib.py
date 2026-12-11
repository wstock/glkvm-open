"""Shared helpers for glkvm-idle and glkvm-lcd. Standard library only."""
import fcntl
import json
import math
import os
import socket
import struct

PERSIST = "/userdata/glkvm-open"
SITE = "/etc/glkvm-open/site"
RUN = "/run/glkvm"
KVMD_SOCK = "/run/kvmd/kvmd.sock"
BRIDGE = "/sys/bus/i2c/devices/1-002b"


def read_conf(name, defaults):
    """key=value settings: `defaults`, then the image's own SITE/name (baked in
    at build time from inputs/site/), then PERSIST/name on top. Unknown keys
    are ignored and a bad value keeps what was there."""
    conf = dict(defaults)
    for where in (SITE, PERSIST):
        try:
            with open(os.path.join(where, name)) as f:
                for line in f:
                    line = line.split("#", 1)[0].strip()
                    if "=" not in line:
                        continue
                    k, v = (x.strip() for x in line.split("=", 1))
                    if k not in defaults:
                        continue
                    try:
                        conf[k] = type(defaults[k])(v)
                    except ValueError:
                        pass
        except OSError:
            pass
    return conf


def kvmd_get(path, timeout=5.0):
    """GET on kvmd's unix socket. Returns the decoded JSON body or None."""
    s = None
    try:
        s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        s.settimeout(timeout)
        s.connect(KVMD_SOCK)
        s.sendall(("GET %s HTTP/1.0\r\nHost: localhost\r\n\r\n" % path).encode())
        buf = b""
        while True:
            chunk = s.recv(65536)
            if not chunk:
                break
            buf += chunk
        head, _, body = buf.partition(b"\r\n\r\n")
        if b" 200 " not in head.split(b"\r\n", 1)[0]:
            return None
        return json.loads(body)
    except (OSError, ValueError):
        return None
    finally:
        if s is not None:
            s.close()


def _web_clients():
    """An incomplete session list must never start the power-off timer."""
    reply = kvmd_get("/system/clients")
    if not isinstance(reply, dict) or reply.get("ok", True) is not True:
        return None
    result = reply.get("result", reply)
    if not isinstance(result, dict) or result.get("success") is not True:
        return None
    clients = result.get("clients")
    if not isinstance(clients, list) or not all(isinstance(c, dict) for c in clients):
        return None
    total = result.get("total_connections", len(clients))
    if type(total) is not int or total != len(clients):
        return None
    return clients


def web_sessions():
    """Number of web UI sessions (kvmd websockets), or None when kvmd cannot say."""
    clients = _web_clients()
    return len(clients) if clients is not None else None


def web_in_use(quiet_limit_s):
    """(sessions in use, sessions gone quiet), or None when kvmd cannot say.

    A session is in use while its client sent a key, the mouse or a command
    within quiet_limit_s (kvmd patch 0010 reports quiet_s per client). A kvmd
    without that field counts every session as in use.
    """
    clients = _web_clients()
    if clients is None:
        return None
    used = quiet = 0
    for c in clients:
        q = c.get("quiet_s")
        valid = type(q) is int or (isinstance(q, float) and math.isfinite(q))
        if valid and quiet_limit_s > 0 and q >= quiet_limit_s:
            quiet += 1
        else:
            used += 1
    return used, quiet


def ssh_sessions():
    """Established SSH connections: children of the dropbear listener."""
    try:
        with open("/run/dropbear.pid") as f:
            listener = f.read().strip()
    except OSError:
        return 0
    n = 0
    for pid in os.listdir("/proc"):
        if not pid.isdigit():
            continue
        try:
            with open("/proc/%s/stat" % pid) as f:
                stat = f.read()
        except OSError:
            continue
        # pid (comm) state ppid ...; comm may hold spaces and brackets
        rest = stat.rsplit(")", 1)[-1].split()
        if len(rest) > 1 and rest[1] == listener and "dropbear" in stat:
            n += 1
    return n


def _sysfs(path):
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return ""


def _dv_timings(dev="/dev/kvmd-video-subdev"):
    """(width, height, frames per second) the bridge measures on its input,
    asked the standard V4L2 way (VIDIOC_SUBDEV_QUERY_DV_TIMINGS). None when
    there is no signal or no such device."""
    try:
        fd = os.open(dev, os.O_RDWR | os.O_NONBLOCK)
    except OSError:
        return None
    try:
        buf = bytearray(132)  # struct v4l2_dv_timings, packed
        fcntl.ioctl(fd, 0x80845663, buf)
    except OSError:
        return None
    finally:
        os.close(fd)
    # type, then v4l2_bt_timings: width, height, interlaced, polarities,
    # pixelclock (u64), h front porch, h sync, h back porch, v front porch,
    # v sync, v back porch
    w, h, interlaced, _pol, clock, hfp, hs, hbp, vfp, vs, vbp = struct.unpack_from("<IIIIQIIIIII", buf, 4)
    total = (w + hfp + hs + hbp) * (h + vfp + vs + vbp)
    if not w or not h or not total:
        return None
    return w, h, clock / total


def hdmi():
    """(present, mode text) of the server's HDMI signal at the capture bridge.
    The vendor kernel's driver has a sysfs file for it; Rockchip's open
    driver is asked through its V4L2 subdevice."""
    res = _sysfs(BRIDGE + "/resolution")
    w = res.split("x", 1)[0]
    if w.isdigit() and int(w) > 0:
        return True, res
    if not res:
        t = _dv_timings()
        if t:
            return True, "%dx%d@%d" % (t[0], t[1], round(t[2]))
    return False, "no signal"


def iface_addr(ifname):
    """IPv4 address of an interface, or '' when it has none."""
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        packed = fcntl.ioctl(s.fileno(), 0x8915, struct.pack("256s", ifname.encode()[:15]))
        return socket.inet_ntoa(packed[20:24])
    except OSError:
        return ""
    finally:
        s.close()


def version():
    return _sysfs("/etc/glkvm-open/version") or "unknown"


def write_state(name, data):
    os.makedirs(RUN, exist_ok=True)
    tmp = os.path.join(RUN, name + ".tmp")
    with open(tmp, "w") as f:
        json.dump(data, f)
    os.replace(tmp, os.path.join(RUN, name))


def read_state(name):
    try:
        with open(os.path.join(RUN, name)) as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}
