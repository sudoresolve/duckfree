#!/usr/bin/env python3
"""Regenerates the app icon (AppIcon.icns), the README logo and the menu-bar glyph from the SVG sources.
Needs `rsvg-convert` (librsvg). Run from anywhere:  python3 tools/make_icons.py
The .icns is written directly (PNG payloads), so macOS's `iconutil` is not required."""
import os, struct, subprocess, tempfile

root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
res = os.path.join(root, "Resources")

def render(svg, px, out):
    subprocess.run(["rsvg-convert", "-w", str(px), "-h", str(px), svg, "-o", out], check=True)

logo = os.path.join(res, "logo.svg")

# icns entry types that carry PNG data -> pixel size
ENTRIES = [("icp4", 16), ("icp5", 32), ("ic11", 32), ("ic12", 64), ("ic07", 128),
           ("ic13", 256), ("ic08", 256), ("ic14", 512), ("ic09", 512), ("ic10", 1024)]

with tempfile.TemporaryDirectory() as tmp:
    pngs = {}
    for px in sorted({p for _, p in ENTRIES}):
        path = os.path.join(tmp, f"{px}.png")
        render(logo, px, path)
        pngs[px] = open(path, "rb").read()
    body = b"".join(t.encode() + struct.pack(">I", 8 + len(pngs[p])) + pngs[p] for t, p in ENTRIES)
    with open(os.path.join(res, "AppIcon.icns"), "wb") as f:
        f.write(b"icns" + struct.pack(">I", 8 + len(body)) + body)

os.makedirs(os.path.join(root, "docs"), exist_ok=True)
render(logo, 512, os.path.join(root, "docs", "logo.png"))

print("icons written")
