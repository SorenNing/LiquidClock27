#!/usr/bin/env python3
"""Verify 27.3 ADTNumeric.ttc font collection faces, PostScript names, fvar axes, and HGHT scaling."""
from pathlib import Path
import struct
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parents[1]
TTC = ROOT / "resources" / "ADTNumeric.ttc"
assert TTC.exists(), f"Missing {TTC}"

b = TTC.read_bytes()
nfonts = struct.unpack_from(">I", b, 8)[0]
assert nfonts == 13, f"Expected 13 TTC fonts, got {nfonts}"
offsets = struct.unpack_from(f">{nfonts}I", b, 12)

ps_map = {}
faces = {}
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
    f = ImageFont.truetype(str(TTC), size=60, index=idx)
    pil_name = " ".join(f.getname())
    ps_map[ps] = (idx, axes_tags, pil_name)
    faces[pil_name] = (idx, f.get_variation_axes())

required_ps = {
    ".SFAdaptiveNumeric-Regular": {"HGHT", "wdth", "wght", "GRAD"},
    ".SFAdaptiveSoftNumeric-Regular": {"HGHT", "wdth", "wght", "SOFT"},
    ".NewYorkNumeric-Light": {"HGHT", "wdth", "wght", "opsz"},
}
for ps_name, need_tags in required_ps.items():
    assert ps_name in ps_map, f"Missing PostScript name {ps_name}; found {sorted(ps_map)}"
    _, axes_tags, _ = ps_map[ps_name]
    assert need_tags.issubset(axes_tags), f"{ps_name} missing axes {need_tags - set(axes_tags)}"
    assert axes_tags["HGHT"][0] == 100.0 and axes_tags["HGHT"][2] == 500.0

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
    heights.append(bb[3] - bb[1])

assert heights[0] < heights[1] < heights[2], f"Expected monotonically increasing height: {heights}"
ratio = heights[2] / float(heights[0])
assert ratio > 3.5, f"Unexpectedly small HGHT 500/100 ratio: {ratio:.2f} ({heights})"
print(f"ADAPTIVE_FONT_OK 13 faces verified; HGHT 100/300/500 px heights={heights} (ratio={ratio:.2f}x)")
