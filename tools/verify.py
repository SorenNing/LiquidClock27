#!/usr/bin/env python3
"""Strict serialized .deb verifier for LiquidClock27 2.0.1 (decoupled from backboardd, depends on LiquidGlassEngine)."""
from pathlib import Path, PurePosixPath
import hashlib
import io
import plistlib
import struct
import tarfile

TTC_SHA256 = "e8fec7d634a1b2497a61a70cf9c215d8adeabcc2fc72b46d1220f78da0f8ac06"


def unpack_tar(data: bytes):
    files = {}
    directories = set()
    seen = set()
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as t:
        for item in t:
            name = item.name.removeprefix("./").rstrip("/") or "."
            path = PurePosixPath(name)
            assert not path.is_absolute() and ".." not in path.parts, ("unsafe tar path", name)
            assert name not in seen, ("duplicate tar path", name)
            seen.add(name)
            assert item.uid == 0 and item.gid == 0, ("non-root owner", name)
            for parent in path.parents:
                assert str(parent) in directories, ("missing preceding directory", name, str(parent))
            if item.isdir():
                assert (item.mode & 0o777) == 0o755, ("directory permissions", name)
                directories.add(name)
            else:
                assert item.isfile(), ("unexpected tar type", name)
                assert (item.mode & 0o777) in (0o644, 0o755), ("file permissions", name)
                files[name] = t.extractfile(item).read()
    return files, directories


def verify_deb(path, arch: str, check_resource_match: bool = True):
    b = Path(path).read_bytes()
    assert b[:8] == b"!<arch>\n"
    at = 8
    parts = {}
    while at < len(b):
        h = b[at : at + 60]
        assert len(h) == 60 and h[58:] == b"`\n"
        n = int(h[48:58])
        name = h[:16].decode().strip().rstrip("/")
        parts[name] = b[at + 60 : at + 60 + n]
        at += 60 + n + (n % 2)
    assert set(parts) == {"debian-binary", "control.tar.gz", "data.tar.gz"}
    assert parts["debian-binary"] == b"2.0\n"

    control_files, _ = unpack_tar(parts["control.tar.gz"])
    c = control_files["control"].decode()
    fields = dict(line.split(": ", 1) for line in c.splitlines() if ": " in line)
    assert fields["Package"] == "com.ning.liquidclock"
    assert fields["Name"] == "液态时钟"
    assert fields["Version"] == "2.0.1"
    assert fields["Architecture"] == "iphoneos-" + arch
    assert fields["Author"] == "Ning" and fields["Maintainer"] == "Ning"
    assert "com.ning.liquidglass.engine" in fields.get("Depends", ""), fields.get("Depends")
    assert "Icon" not in fields, fields.get("Icon")
    assert not fields.get("Conflicts") and not fields.get("Replaces") and not fields.get("Breaks")

    files, directories = unpack_tar(parts["data.tar.gz"])
    prefix = "var/jb/" if arch == "arm64" else ""
    lib = prefix + "Library/MobileSubstrate/DynamicLibraries/"
    pref = prefix + "Library/PreferenceBundles/LiquidClockPrefs.bundle/"
    entry_path = prefix + "Library/PreferenceLoader/Preferences/LiquidClockPrefs.plist"
    doc_path = prefix + "usr/share/doc/com.ning.liquidclock/README.md"

    # Must NOT bundle any backboardd dylib/plist (strictly decoupled onto LiquidGlassEngine)
    for nm in files:
        assert "Backboard" not in nm and "backboard" not in nm, ("must not ship backboardd binary", nm)

    flt = plistlib.loads(files[lib + "LiquidClock27.plist"])["Filter"]["Bundles"]
    assert "com.apple.springboard" in flt
    assert "com.apple.UIKit" not in flt, "Must not inject into all UIKit apps"

    for name in [lib + "LiquidClock27.dylib", pref + "LiquidClockPrefs"]:
        data = files[name]
        magic, cpu, sub = struct.unpack_from("<III", data)
        assert magic == 0xfeedfacf and cpu == 0x100000c, (name, hex(magic), hex(cpu))
        assert sub == (0x80000002 if arch == "arm64e" else 0), (name, hex(sub), arch)
        ncmds = struct.unpack_from("<I", data, 16)[0]
        off = 32
        has_sig = False
        for _ in range(ncmds):
            cmd, size = struct.unpack_from("<II", data, off)
            assert size >= 8
            if cmd == 0x1d:
                pos, length = struct.unpack_from("<II", data, off + 8)
                has_sig = length > 0 and pos + length <= len(data)
            off += size
        assert has_sig, ("missing LC_CODE_SIGNATURE", name)

    assert hashlib.sha256(files[lib + "LiquidClock-ADTNumeric.ttc"]).hexdigest() == TTC_SHA256

    entry = plistlib.loads(files[entry_path])["entry"]
    assert entry["isController"] and entry["detail"] == "LC27PrefsListController"
    assert entry["bundle"] == "LiquidClockPrefs" and entry["label"] == "液态时钟"
    assert "icon" not in entry, entry.get("icon")

    info = plistlib.loads(files[pref + "Info.plist"])
    assert info["CFBundleIdentifier"] == "com.ning.liquidclock.preferences"
    assert info["CFBundleExecutable"] == "LiquidClockPrefs"
    assert info["NSPrincipalClass"] == "LC27PrefsListController"
    assert info["CFBundleShortVersionString"] == info["CFBundleVersion"] == fields["Version"]

    for spec in plistlib.loads(files[pref + "LiquidClock.plist"])["items"]:
        if "defaults" in spec:
            assert spec["defaults"] == "com.ning.liquidclock"

    expected = {
        lib + "LiquidClock27.dylib",
        lib + "LiquidClock27.plist",
        lib + "LiquidClock-ADTNumeric.ttc",
        pref + "LiquidClockPrefs",
        pref + "LiquidClock.plist",
        pref + "Defaults.plist",
        pref + "Info.plist",
        entry_path,
        doc_path,
    }
    if check_resource_match:
        root = Path(__file__).resolve().parents[1]
        assert files[doc_path] == (root / "README.md").read_bytes()
    assert set(files) == expected, ("unexpected payload", set(files) ^ expected)
    print("PASS serialized package:", Path(path).name, len(files), "files", len(directories), "directories")
