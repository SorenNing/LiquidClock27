#!/usr/bin/env python3
"""Verify 27.3 ADTNumeric.ttc font collection faces, PostScript names, fvar axes, and HGHT scaling."""
from pathlib import Path
import struct
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
TTC = ROOT / "resources" / "ADTNumeric.ttc"
assert TTC.exists(), f"Missing {TTC}"

b = TTC.read_bytes()
assert b[:4] == b"ttcf", f"Expected TTC magic 'ttcf', got {b[:4]!r}"
nfonts = struct.unpack_from(">I", b, 8)[0]
assert nfonts == 13, f"Expected 13 TTC fonts, got {nfonts}"
offsets = struct.unpack_from(f">{nfonts}I", b, 12)

ps_map = {}
for idx, off in enumerate(offsets):
    ntables = struct.unpack_from(">H", b, off + 4)[0]
    ps = None
    axes_tags = {}
    for t in range(ntables):
        tname, _, toff, _ = struct.unpack_from(">4sIII", b, off + 12 + t * 16)
        if tname == b"name":
            _, cnt, str_off = struct.unpack_from(">HHH", b, toff)
            for r in range(cnt):
                pid, _, _, nid, length, roff = struct.unpack_from(">HHHHHH", b, toff + 6 + r * 12)
                if nid == 6 and pid in (1, 3):
                    raw = b[toff + str_off + roff : toff + str_off + roff + length]
                    s = raw.decode("utf-16-be" if pid == 3 else "latin1", "replace")
                    if pid == 3 or ps is None:
                        ps = s
        elif tname == b"fvar":
            axis_off, axis_cnt, axis_sz = struct.unpack_from(">HxxHH", b, toff + 4)
            for a in range(axis_cnt):
                tag, mn, df, mx = struct.unpack_from(">4siii", b, toff + axis_off + a * axis_sz)
                axes_tags[tag.decode()] = (mn / 65536.0, df / 65536.0, mx / 65536.0)
    ps_map[ps] = (idx, axes_tags)

required_ps = {
    ".SFAdaptiveNumeric-Regular": {"HGHT", "wdth", "wght", "GRAD"},
    ".SFAdaptiveSoftNumeric-Regular": {"HGHT", "wdth", "wght", "SOFT"},
    ".NewYorkNumeric-Light": {"HGHT", "wdth", "wght", "opsz"},
}
for ps_name, need_tags in required_ps.items():
    assert ps_name in ps_map, f"Missing PostScript name {ps_name}; found {sorted(ps_map)}"
    _, axes_tags = ps_map[ps_name]
    assert need_tags.issubset(axes_tags), f"{ps_name} missing axes {need_tags - set(axes_tags)}"
    assert axes_tags["HGHT"][0] == 100.0 and axes_tags["HGHT"][2] == 500.0


def measure_with_coretext():
    objc_src = r'''
#import <Foundation/Foundation.h>
#import <CoreText/CoreText.h>
#import <CoreGraphics/CoreGraphics.h>
#include <stdio.h>

static double measureFace(CTFontDescriptorRef baseDesc, double hght) {
    NSDictionary *vars = @{
        @(0x48474854u): @(hght),   // HGHT
        @(0x77647468u): @(100.0),  // wdth
        @(0x77676874u): @(480.0),  // wght
    };
    CTFontDescriptorRef varDesc = CTFontDescriptorCreateCopyWithAttributes(
        baseDesc, (__bridge CFDictionaryRef)@{(__bridge id)kCTFontVariationAttribute: vars});
    if (!varDesc) return -1.0;
    CTFontRef font = CTFontCreateWithFontDescriptor(varDesc, 100.0, NULL);
    CFRelease(varDesc);
    if (!font) return -2.0;
    NSAttributedString *s = [[NSAttributedString alloc]
        initWithString:@"19:52"
        attributes:@{(__bridge id)kCTFontAttributeName: (__bridge id)font}];
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)s);
    CGRect bounds = line ? CTLineGetBoundsWithOptions(line, kCTLineBoundsUseGlyphPathBounds) : CGRectZero;
    if (line) CFRelease(line);
    CFRelease(font);
    return CGRectGetHeight(bounds);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc < 2) return 2;
        NSData *data = [NSData dataWithContentsOfFile:[NSString stringWithUTF8String:argv[1]]];
        if (!data.length) return 3;
        CFArrayRef descs = CTFontManagerCreateFontDescriptorsFromData((__bridge CFDataRef)data);
        if (!descs) return 4;
        CTFontDescriptorRef targetSF = NULL;
        CTFontDescriptorRef targetSoft = NULL;
        CTFontDescriptorRef targetNY = NULL;
        CFIndex count = CFArrayGetCount(descs);
        if (count < 13) { fprintf(stderr, "count=%ld\n", (long)count); CFRelease(descs); return 5; }
        for (CFIndex i = 0; i < count; ++i) {
            CTFontDescriptorRef d = (CTFontDescriptorRef)CFArrayGetValueAtIndex(descs, i);
            NSString *ps = CFBridgingRelease(CTFontDescriptorCopyAttribute(d, kCTFontNameAttribute));
            if ([ps isEqualToString:@".SFAdaptiveNumeric-Regular"]) targetSF = d;
            else if ([ps isEqualToString:@".SFAdaptiveSoftNumeric-Regular"]) targetSoft = d;
            else if ([ps isEqualToString:@".NewYorkNumeric-Light"]) targetNY = d;
        }
        if (!targetSF || !targetSoft || !targetNY) {
            fprintf(stderr, "missing descriptors sf=%d soft=%d ny=%d (count=%ld)\n",
                    targetSF != NULL, targetSoft != NULL, targetNY != NULL, (long)count);
            CFRelease(descs);
            return 6;
        }
        double h100 = measureFace(targetSF, 100.0);
        double h300 = measureFace(targetSF, 300.0);
        double h500 = measureFace(targetSF, 500.0);
        CFRelease(descs);
        printf("%.2f %.2f %.2f\n", h100, h300, h500);
        return (h100 > 0 && h300 > h100 && h500 > h300) ? 0 : 7;
    }
}
'''
    with tempfile.TemporaryDirectory() as td:
        src = Path(td) / "probe.m"
        exe = Path(td) / "probe"
        src.write_text(objc_src)
        subprocess.run([
            "clang", "-fobjc-arc", "-O2", "-Wall", "-Werror", "-Wno-deprecated-declarations",
            "-framework", "Foundation", "-framework", "CoreText", "-framework", "CoreGraphics",
            str(src), "-o", str(exe),
        ], check=True)
        out = subprocess.check_output([str(exe), str(TTC)], text=True).strip()
        return [float(x) for x in out.split()]


def measure_with_pil():
    from PIL import Image, ImageDraw, ImageFont
    sf_idx = ps_map[".SFAdaptiveNumeric-Regular"][0]
    heights = []
    for hght in (100.0, 300.0, 500.0):
        f = ImageFont.truetype(str(TTC), size=100, index=sf_idx)
        f.set_variation_by_axes([hght, 100.0, 480.0, 400.0])
        img = Image.new("L", (800, 800), 0)
        d = ImageDraw.Draw(img)
        d.text((50, 50), "19:52", font=f, fill=255)
        bb = img.getbbox()
        assert bb is not None, f"Empty render at HGHT={hght}"
        heights.append(float(bb[3] - bb[1]))
    return heights


if sys.platform == "darwin":
    heights = measure_with_coretext()
    engine = "CoreText"
else:
    heights = measure_with_pil()
    engine = "PIL"

assert heights[0] < heights[1] < heights[2], f"Expected monotonically increasing height: {heights}"
ratio = heights[2] / float(heights[0])
assert ratio > 3.5, f"Unexpectedly small HGHT 500/100 ratio: {ratio:.2f} ({heights})"
print(f"ADAPTIVE_FONT_OK ({engine}) 13 faces verified; HGHT 100/300/500 heights={heights} (ratio={ratio:.2f}x)")
