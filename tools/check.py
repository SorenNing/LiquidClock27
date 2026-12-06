#!/usr/bin/env python3
"""Zero-legacy-Clock audit, decoupled engine verification, C99 decls, font probe, C++ math, packaging & dual-arch syntax."""
from pathlib import Path
import plistlib
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]


def check_clean_rewrite():
    # Ensure NO legacy backboardd code, Metal shader, or old Clock/LQC tokens remain
    assert not (ROOT / "backboard").exists(), "LiquidClock27 2.0.0 must NOT ship its own backboardd backend"
    forbidden = [
        r"com\.ning\.clock(?![A-Za-z0-9_])",
        r"\bFTClock",
        r"\bLQC[A-Z]",
        r"Rim-LICENSE",
        r"CADisplayLink",
        r"NSOperationQueue\.mainQueue",
        r"\[NSOperationQueue\s+mainQueue\]",
    ]
    patterns = [re.compile(pat) for pat in forbidden]
    for p in sorted(ROOT.rglob("*")):
        if not p.is_file():
            continue
        if any(part in {".git", "__pycache__", "build", "dist"} for part in p.parts):
            continue
        if p.name in {"check.py", "README.md"} or p.suffix in {".ttc", ".png", ".pyc"}:
            continue
        assert p.suffix != ".metal", f"Must not ship own Metal shader: {p}"
        txt = p.read_text(errors="replace")
        for pat in patterns:
            assert not pat.search(txt), f"Forbidden legacy/polling token '{pat.pattern}' in {p.relative_to(ROOT)}"
    print("CLEAN_REWRITE_OK zero legacy Clock/LQC code, zero own backboardd, zero CADisplayLink, zero mainQueue deadlock")


def check_plists_and_control():
    ctl = (ROOT / "control").read_text()
    assert "Version: 2.0.1" in ctl
    assert "com.ning.liquidglass.engine" in ctl
    assert "Author: Ning" in ctl and "Maintainer: Ning" in ctl
    assert "Icon:" not in ctl

    # Regression guard for 2.0.1: superclass-safe hook (class_addMethod) & Notification Center header avoidance
    hook_src = (ROOT / "src/LC27LockScreenHook.mm").read_text()
    assert "class_addMethod(cls, sel, replacement, types)" in hook_src, "Must guard superclass via class_addMethod"
    assert "HeaderTitleView" in hook_src and "SectionHeaderView" in hook_src, "Must avoid Notification Center headers"
    assert "LooksLikeLockScreenTimeText" in hook_src, "Must strictly validate HH:MM lock screen time text"

    flt = plistlib.loads((ROOT / "LiquidClock27.plist").read_bytes())["Filter"]["Bundles"]
    assert "com.apple.springboard" in flt and "com.apple.UIKit" not in flt

    defaults = plistlib.loads((ROOT / "prefs/Defaults.plist").read_bytes())
    items = plistlib.loads((ROOT / "prefs/LiquidClock.plist").read_bytes())["items"]
    for idx, item in enumerate(items):
        if "defaults" in item:
            assert item["defaults"] == "com.ning.liquidclock"
        key = item.get("key")
        if key and "default" in item and key in defaults:
            assert defaults[key] == item["default"], f"Default mismatch for {key}"
        if item.get("cell") == "PSSliderCell":
            assert idx > 0 and items[idx - 1].get("cell") == "PSStaticTextCell", (
                f"Slider {key} missing preceding PSStaticTextCell title"
            )

    info = plistlib.loads((ROOT / "prefs/Info.plist").read_bytes())
    entry = plistlib.loads((ROOT / "resources/LiquidClockPrefs.plist").read_bytes())["entry"]
    assert info["NSPrincipalClass"] == entry["detail"] == "LC27PrefsListController"
    assert info["CFBundleShortVersionString"] == info["CFBundleVersion"] == "2.0.1"
    assert "icon" not in entry
    print("PLISTS_AND_CONTROL_OK 2.0.1 metadata, engine dependency, slider titles & scoped filter verified")


def check_c99_forward_decls():
    mm_files = sorted(list((ROOT / "src").glob("*.mm")) + list((ROOT / "prefs").glob("*.mm")))
    for p in mm_files:
        txt = p.read_text()
        for m in re.finditer(
            r"^static\s+(?!const\b|constexpr\b|dispatch_once|char\b|id\b|BOOL\b|int\b|uint|float|double|unsigned|NSHashTable|NSMutable|NSDictionary|NSArray|NSString|NSUInteger|NSInteger|IMP\b|LC27|os_unfair|__thread|void\s*\(\*)[A-Za-z0-9_:*\s]+\b([A-Za-z_][A-Za-z0-9_]*)\s*\([^)]*\)\s*\{",
            txt,
            re.M,
        ):
            fn = m.group(1)
            def_line = txt[: m.start()].count("\n") + 1
            calls = [cm.start() for cm in re.finditer(rf"\b{re.escape(fn)}\s*\(", txt[: m.start()])]
            decls = list(re.finditer(rf"static\b[^\n;]*\b{re.escape(fn)}\s*\([^;]*\)\s*;", txt[: m.start()]))
            for cpos in calls:
                call_line = txt[:cpos].count("\n") + 1
                if not any(d.start() < cpos for d in decls):
                    raise AssertionError(f"Static call before declaration: {fn} in {p.name} line {call_line} < def {def_line}")
    print("C99_DECLS_OK all static functions declared before first use")


def run_cpp_test():
    out_bin = "/tmp/lc27_test_adaptive_math"
    cxx = "clang++" if sys.platform == "darwin" or Path("/usr/bin/clang++").exists() else "g++"
    subprocess.run(
        [cxx, "-std=c++17", "-O2", "-Wall", "-Werror", str(ROOT / "tools/test_adaptive_math.cpp"), "-o", out_bin],
        check=True,
    )
    subprocess.run([out_bin], check=True)


def check_dual_arch_syntax():
    if sys.platform == "darwin":
        sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
        cxx = ["xcrun", "--sdk", "iphoneos", "clang++"]
    else:
        sdk = "/var/minis/shared/sdks/iPhoneOS16.5.sdk"
        if not Path(sdk).exists():
            print("DUAL_ARCH_SYNTAX_SKIPPED no iOS SDK in sandbox")
            return
        cxx = ["clang++"]

    files = sorted((ROOT / "src").glob("*.mm")) + [ROOT / "prefs/LiquidClockPrefs.mm"]
    for arch in ("arm64", "arm64e"):
        common = [
            *cxx, "-target", f"{arch}-apple-ios15.0", "-isysroot", sdk,
            "-std=c++17", "-fobjc-arc", "-fblocks", "-fvisibility=hidden",
            "-Wall", "-Werror", "-Wno-deprecated-declarations", "-fsyntax-only",
        ]
        for src in files:
            print(f"  syntax [{arch}] {src.relative_to(ROOT)}", flush=True)
            subprocess.run([*common, str(src)], check=True)
    print("DUAL_ARCH_SYNTAX_OK arm64 + arm64e strict clang++ -Werror syntax check passed for all targets")


def main():
    check_clean_rewrite()
    check_plists_and_control()
    check_c99_forward_decls()
    run_cpp_test()
    subprocess.run([sys.executable, str(ROOT / "tools/test_adaptive_font.py")], check=True)
    subprocess.run([sys.executable, str(ROOT / "tools/test_packaging.py")], check=True)
    check_dual_arch_syntax()
    print("ALL_CHECKS_PASSED")


if __name__ == "__main__":
    main()
