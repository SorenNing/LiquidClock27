#!/usr/bin/env python3
"""Test build.py USTAR tar packaging & verify.py verification pipeline cleanly in /tmp."""
from pathlib import Path
import shutil
import struct
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from build import make_deb  # noqa: E402


def fake_macho(arch: str) -> bytes:
    # Minimal thin ARM64 / ARM64E Mach-O with one LC_CODE_SIGNATURE stub command for packaging layout test
    sub = 0x80000002 if arch == "arm64e" else 0
    header = struct.pack("<IIIIIIII", 0xfeedfacf, 0x100000c, sub, 6, 1, 16, 0, 0)
    cmd = struct.pack("<IIII", 0x1d, 16, 48, 16)
    blob = b"\xfa\xde\x0c\xc0" + b"\x00" * 12
    return header + cmd + blob


def main():
    tmp = Path("/tmp/lqc_packaging_test")
    if tmp.exists():
        shutil.rmtree(tmp)
    try:
        for arch in ("arm64", "arm64e"):
            stage = tmp / arch / "stage"
            root = stage / ("var/jb" if arch == "arm64" else "")
            lib = root / "Library/MobileSubstrate/DynamicLibraries"
            pref = root / "Library/PreferenceBundles/LiquidClockPrefs.bundle"
            entry = root / "Library/PreferenceLoader/Preferences"
            docs = root / "usr/share/doc/com.ning.liquidclock"
            for d in [lib, pref, entry, docs]:
                d.mkdir(parents=True, exist_ok=True)

            macho = fake_macho(arch)
            (lib / "LiquidClockFrontend.dylib").write_bytes(macho)
            (lib / "LiquidClockBackboard.dylib").write_bytes(macho)
            (pref / "LiquidClockPrefs").write_bytes(macho)
            shutil.copyfile(ROOT / "LiquidClockFrontend.plist", lib / "LiquidClockFrontend.plist")
            shutil.copyfile(ROOT / "LiquidClockBackboard.plist", lib / "LiquidClockBackboard.plist")
            shutil.copyfile(ROOT / "resources/ADTNumeric.ttc", lib / "LiquidClock-ADTNumeric.ttc")

            for fn in ("LiquidClock.plist", "Defaults.plist", "Info.plist"):
                shutil.copyfile(ROOT / "prefs" / fn, pref / fn)
            shutil.copyfile(ROOT / "resources/LiquidClockPrefs.plist", entry / "LiquidClockPrefs.plist")
            for fn in ("Rim-LICENSE", "Rim-NOTICE"):
                shutil.copyfile(ROOT / "resources" / fn, docs / fn)

            out_deb = tmp / f"test_{arch}.deb"
            make_deb(stage, out_deb, arch, verify_resource_match=True)

        print("PACKAGING_TEST_OK arm64 + arm64e deb generation and verify_deb roundtrip passed")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
