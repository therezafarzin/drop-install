#!/usr/bin/env python3
"""Renders the DropInstall app icon (rounded square, gradient, arrow dropping into a tray)."""
import json, math, os, struct, sys, zlib

def png(path, size, px):
    raw = b"".join(b"\x00" + bytes(px[y * size * 4:(y + 1) * size * 4]) for y in range(size))
    def chunk(t, d): c = struct.pack(">I", len(d)) + t + d; return c + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
    open(path, "wb").write(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b""))

def smooth(d, aa): return max(0.0, min(1.0, 0.5 - d / aa))
def box(x, y, cx, cy, hw, hh, r):
    qx, qy = abs(x - cx) - hw + r, abs(y - cy) - hh + r
    return math.hypot(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0) - r

def render(size):
    px = bytearray(size * size * 4); aa = 1.2 * 1024 / size / (1024 / size)  # ~1px edge in output space
    s = 1.0 / size
    for j in range(size):
        for i in range(size):
            x, y = (i + .5) * s, (j + .5) * s
            d = box(x, y, .5, .5, .41, .41, .19) * size          # squircle-ish tile, in pixels
            a = smooth(d, 1.2)
            if a <= 0: continue
            t = y
            r, g, b = (0x3B + (0x1E - 0x3B) * t, 0x82 + (0x2A - 0x82) * t, 0xF6 + (0x8F - 0xF6) * t)   # blue -> indigo
            shade = 0.0
            # tray (U shape): bottom bar + two short sides
            tray = min(box(x, y, .5, .70, .22, .028, .02), box(x, y, .28, .64, .028, .085, .02), box(x, y, .72, .64, .028, .085, .02)) * size
            # arrow shaft + head
            shaft = box(x, y, .5, .36, .04, .13, .015) * size
            hx = abs(x - .5); head_d = max((y - .53) , (hx * 1.0 + (.40 - y) * 1.0 - .20 + .0)) * size * 0.7
            head = max(-(y - .40) * size, (hx - (.53 - y) * 1.0) * size * .7)
            w = max(smooth(tray, 1.2), smooth(shaft, 1.2), smooth(head, 1.2) if y < .53 else 0)
            r, g, b = r + (255 - r) * w, g + (255 - g) * w, b + (255 - b) * w
            o = (j * size + i) * 4
            px[o:o + 4] = bytes((int(r), int(g), int(b), int(a * 255)))
    return px

out = sys.argv[1] if len(sys.argv) > 1 else "App/Resources/Assets.xcassets/AppIcon.appiconset"
os.makedirs(out, exist_ok=True)
images = []
for pt in (16, 32, 128, 256, 512):
    for sc in (1, 2):
        px = pt * sc; name = f"icon_{pt}x{pt}@{sc}x.png"
        png(os.path.join(out, name), px, render(px))
        images.append({"idiom": "mac", "size": f"{pt}x{pt}", "scale": f"{sc}x", "filename": name})
json.dump({"images": images, "info": {"version": 1, "author": "xcode"}}, open(os.path.join(out, "Contents.json"), "w"), indent=2)
print("wrote", len(images), "icons")
