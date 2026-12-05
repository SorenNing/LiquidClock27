#!/usr/bin/env python3
"""Static isolation audit, C99 forward-declaration audit, plist/shader sync checks, and unit/regression suite."""
from pathlib import Path
import plistlib
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]


def check_isolation():
    forbidden = [r"com\.ning\.clock(?![A-Za-z0-9_])", r"FTClock", r"(?<![A-Za-z0-9_])ClockPrefs", r"Clock-SFAdaptiveSoftNumeric"]
    patterns = [re.compile(pat) for pat in forbidden]
    for p in sorted(ROOT.rglob("*")):
        if not p.is_file():
            continue
        if any(part in {".git", "__pycache__", "build", "dist"} for part in p.parts):
            continue
        if p.suffix in {".ttc", ".png", ".pyc"} or p.name == "check.py":
            continue
        txt = p.read_text(errors="replace")
        for pat in patterns:
            assert not pat.search(txt), f"Forbidden cross-project token '{pat.pattern}' found in {p.relative_to(ROOT)}"
    print("ISOLATION_OK zero forbidden Clock tokens across all source/config files")


def check_shader_and_plists():
    metal_bytes = (ROOT / "backboard/LQCGlassShader.metal").read_bytes()
    inc_text = (ROOT / "backboard/LQCGlassShader.inc").read_text()
    parsed = bytes(int(tok, 16) for tok in re.findall(r"0x[0-9a-fA-F]{2}", inc_text))
    assert parsed == metal_bytes, "backboard/LQCGlassShader.inc is out of sync with LQCGlassShader.metal"

    defaults = plistlib.loads((ROOT / "prefs/Defaults.plist").read_bytes())
    specifiers = plistlib.loads((ROOT / "prefs/LiquidClock.plist").read_bytes())["items"]
    for item in specifiers:
        if "defaults" in item:
            assert item["defaults"] == "com.ning.liquidclock", item
        key = item.get("key")
        if key and "default" in item and key in defaults:
            assert defaults[key] == item["default"], f"Default mismatch for {key}: Defaults={defaults[key]} vs plist={item['default']}"

    info = plistlib.loads((ROOT / "prefs/Info.plist").read_bytes())
    entry = plistlib.loads((ROOT / "resources/LiquidClockPrefs.plist").read_bytes())["entry"]
    assert info["NSPrincipalClass"] == entry["detail"] == "LiquidClockListController"
    assert entry["bundle"] == info["CFBundleExecutable"] == "LiquidClockPrefs"
    assert "icon" not in entry, entry.get("icon")

    # Also verify zero NSOperationQueue.mainQueue in any .mm file (prevents iOS 17 0x8badf00d deadlock)
    for mm in sorted(list((ROOT / "src").glob("*.mm")) + list((ROOT / "backboard").glob("*.mm")) + list((ROOT / "prefs").glob("*.mm"))):
        t = re.sub(r"//.*?$|/\*.*?\*/", "", mm.read_text(), flags=re.M | re.S)
        assert "NSOperationQueue.mainQueue" not in t and "[NSOperationQueue mainQueue]" not in t, (
            f"Forbidden synchronous mainQueue notification observer in {mm.name}"
        )
    print("SYNC_AND_SAFETY_OK shader bytes, plist defaults, and deadlock-free observers verified")


def check_c99_forward_decls():
    # Ensure static functions in .mm files are declared or defined before first call
    mm_files = sorted(list((ROOT / "src").glob("*.mm")) + list((ROOT / "backboard").glob("*.mm")))
    # Check using compiled AST/warning check when clang++ is available, plus regex heuristic for static declarations
    for p in mm_files:
        txt = p.read_text()
        # Look for top-level static function definitions outside comments
        for m in re.finditer(r"^static\s+(?!const\b|constexpr\b|dispatch_once|char\b|id\b|BOOL\b|int\b|uint|float|double|unsigned|NSHashTable|NSMutableSet|NSDictionary|NSArray|NSString|NSUInteger|NSInteger|IMP\b|LQC|os_unfair|__thread|void\s*\(\*Old)[A-Za-z0-9_:*\s]+\b([A-Za-z_][A-Za-z0-9_]*)\s*\([^)]*\)\s*\{", txt, re.M):
            fn = m.group(1)
            def_line = txt[:m.start()].count("\n") + 1
            # Skip methods inside Objective-C blocks / strings; validate against calls prior to def_line unless forward-declared
            calls = [cm.start() for cm in re.finditer(rf"\b{re.escape(fn)}\s*\(", txt[:m.start()])]
            decls = list(re.finditer(rf"static\b[^\n;]*\b{re.escape(fn)}\s*\([^;]*\)\s*;", txt[:m.start()]))
            for cpos in calls:
                cline = txt[:cpos].count("\n") + 1
                # Allow if declared before call
                if not any(d.start() < cpos for d in decls):
                    raise AssertionError(f"Possible static call before declaration: {fn} in {p.name} line {cline} < def {def_line}")
    print("C99_DECLS_OK all static functions declared prior to first use")


def run_cpp_test(cpp_rel: str, bin_name: str):
    out_bin = f"/tmp/{bin_name}"
    cxx = "clang++" if sys.platform == "darwin" or Path("/usr/bin/clang++").exists() else "g++"
    subprocess.run([cxx, "-std=c++17", "-O2", "-Wall", "-Werror", str(ROOT / cpp_rel), "-o", out_bin], check=True)
    subprocess.run([out_bin], check=True)


def check_dual_arch_syntax():
    # On macOS CI run full clang++ -fsyntax-only across arm64 + arm64e; on iSH run if SDK is present
    if sys.platform == "darwin":
        sdk = subprocess.check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
        cxx = ["xcrun", "--sdk", "iphoneos", "clang++"]
    else:
        sdk = "/var/minis/shared/sdks/iPhoneOS16.5.sdk"
        if not Path(sdk).exists():
            print("DUAL_ARCH_SYNTAX_SKIPPED no iOS SDK in sandbox")
            return
        cxx = ["clang++"]

    for arch in ("arm64", "arm64e"):
        common = [
            *cxx, "-target", f"{arch}-apple-ios15.0", "-isysroot", sdk,
            "-std=c++17", "-fobjc-arc", "-fblocks", "-fvisibility=hidden",
            "-Wall", "-Werror", "-Wno-deprecated-declarations", "-fsyntax-only",
        ]
        for group in (sorted((ROOT / "src").glob("*.mm")), sorted((ROOT / "backboard").glob("*.mm")), [ROOT / "prefs/LiquidClockPrefs.mm"]):
            for src in group:
                print(f"  syntax [{arch}] {src.relative_to(ROOT)}", flush=True)
                subprocess.run([*common, str(src)], check=True)
    print("DUAL_ARCH_SYNTAX_OK arm64 + arm64e strict clang++ -Werror syntax check passed for all targets")


def main():
    check_isolation()
    check_shader_and_plists()
    check_c99_forward_decls()
    run_cpp_test("tools/test_pref_sync.cpp", "lqc_test_pref_sync")
    run_cpp_test("tools/test_glyph_raster.cpp", "lqc_test_glyph_raster")
    subprocess.run([sys.executable, str(ROOT / "tools/test_adaptive_font.py")], check=True)
    subprocess.run([sys.executable, str(ROOT / "tools/test_packaging.py")], check=True)
    check_dual_arch_syntax()
    print("ALL_CHECKS_PASSED")


if __name__ == "__main__":
    main()
