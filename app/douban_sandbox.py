"""Linux filesystem and TCP policy for Row 9's short-lived Douban ChromeDriver.

Run in a fresh interpreter before exec, never in a threaded web process. The
driver, Chromium and its subprocesses all inherit the same restrictions.
"""
import ctypes
import os
import platform
import re
import struct
import sys
from pathlib import Path


# Linux UAPI, linux/landlock.h. Row 9 publishes linux/amd64 and linux/arm64.
_CREATE, _ADD, _RESTRICT = 444, 445, 446
_VERSION, _PATH_BENEATH, _NET_PORT = 1, 1, 2
_EXECUTE, _WRITE, _READ, _LIST = 1, 2, 4, 8
_BIND_TCP, _CONNECT_TCP = 1, 2
_PR_SET_NO_NEW_PRIVS = 38
_DRIVER = "/usr/bin/chromedriver"
CHROME = "/usr/lib/chromium/chromium"
BROWSER_UID = 65532
PROFILES = Path("/config/.row9-douban")
_libc = ctypes.CDLL(None, use_errno=True)


def _checked(value):
    if value < 0:
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))
    return value


def abi():
    if sys.platform != "linux" or platform.machine() not in ("x86_64", "aarch64"):
        return 0
    try:
        return _checked(_libc.syscall(_CREATE, 0, 0, _VERSION))
    except OSError:
        return 0


def _allow(rules, path, access, optional=False):
    try:
        fd = os.open(path, os.O_PATH | os.O_CLOEXEC)
    except FileNotFoundError:
        if optional:
            return
        raise
    try:
        rule = struct.pack("=Qi", access, fd)
        _checked(_libc.syscall(_ADD, rules, _PATH_BENEATH, rule, 0))
    finally:
        os.close(fd)


def restrict(profile, home, port):
    version = abi()
    if version < 4:
        raise RuntimeError("Landlock ABI 4 or newer is required")
    # Deny all file operations handled through ABI 5 (including device
    # ioctls when available). Neither writable tree is executable.
    fs = (1 << (16 if version >= 5 else 15)) - 1
    writable = ((1 << 15) - 1) & ~(_EXECUTE | (1 << 6) | (1 << 11))  # no device nodes
    policy = struct.pack("=QQ", fs, _BIND_TCP | _CONNECT_TCP)
    if version >= 6:
        policy += struct.pack("=Q", 3)  # isolate signals and abstract Unix sockets
    rules = _checked(_libc.syscall(_CREATE, policy, len(policy), 0))
    try:
        for directory in (profile, home):
            _allow(rules, directory, writable)
        for path in ("/lib", "/usr/lib", "/usr/share/fonts", "/usr/share/fontconfig", "/var/cache/fontconfig",
                     "/etc/fonts", "/etc/ssl/certs", "/usr/share/zoneinfo", "/usr/share/mime"):
            _allow(rules, path, _READ | _LIST, optional=True)
        for path in ("/etc/hosts", "/etc/resolv.conf", "/etc/localtime", "/etc/passwd", "/etc/ssl/cert.pem",
                     "/dev/random", "/dev/urandom", "/proc/cpuinfo", "/proc/meminfo", "/proc/stat"):
            _allow(rules, path, _READ, optional=True)
        for path in ("/dev/null", "/dev/zero"):
            _allow(rules, path, _READ | _WRITE)
        for path in (_DRIVER, CHROME, "/lib/ld-musl-" + platform.machine() + ".so.1",
                     "/usr/lib/chromium/chrome_crashpad_handler"):
            _allow(rules, path, _READ | _EXECUTE, optional=path.endswith("crashpad_handler"))
        for access, number in ((_BIND_TCP, port), (_CONNECT_TCP, 443)):
            _checked(_libc.syscall(_ADD, rules, _NET_PORT, struct.pack("=QQ", access, number), 0))
        _checked(_libc.prctl(_PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0))
        _checked(_libc.syscall(_RESTRICT, rules, 0))
    finally:
        os.close(rules)


def launch(owner, port):
    if not re.fullmatch("[0-9a-f]{64}", owner) or not 1024 <= port <= 65535:
        raise ValueError("Invalid browser job")
    profile = PROFILES / owner / "profile"
    home = Path(os.environ["HOME"])
    os.umask(0o077)
    if os.geteuid() == 0:
        os.setgroups([])
        os.setgid(BROWSER_UID)
        os.setuid(BROWSER_UID)
    if not os.geteuid() or not os.getegid() or 0 in os.getgroups():
        raise PermissionError("Root browser denied")
    for path in (profile, home):
        if path.resolve(strict=True) != path or path.stat().st_uid != os.geteuid() or path.stat().st_mode & 0o077:
            raise PermissionError("Unsafe browser directory")
    os.chdir(home)
    restrict(profile, home, port)
    os.execv(_DRIVER, [_DRIVER, "--port=" + str(port)])


if __name__ == "__main__":
    launch(sys.argv[1], int(sys.argv[2]))
