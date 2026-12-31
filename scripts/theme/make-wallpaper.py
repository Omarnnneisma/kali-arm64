#!/usr/bin/env python3
"""Draw the guest's wallpaper.

Pure standard library on purpose: this runs inside the image build and inside
the guest, where nothing beyond python3 is guaranteed. It draws a vertical
gradient, a soft glow behind the mark, an optional grid, and the mark itself:
the same four-pane window the app's launcher icon uses, so the two read as one
product.

    make-wallpaper.py --mode calm --width 1080 --height 2400 --out wallpaper.png
"""

import argparse
import math
import struct
import zlib


def rgb(value):
    value = value.strip().lstrip("#")
    return (int(value[0:2], 16), int(value[2:4], 16), int(value[4:6], 16))


def mix(a, b, t):
    return (a[0] + (b[0] - a[0]) * t,
            a[1] + (b[1] - a[1]) * t,
            a[2] + (b[2] - a[2]) * t)


class Canvas:
    def __init__(self, width, height, top, bottom):
        self.w = width
        self.h = height
        self.rows = []
        for y in range(height):
            t = y / max(1, height - 1)
            colour = mix(top, bottom, t)
            self.rows.append([colour[0], colour[1], colour[2]] * width)

    def blend(self, x, y, colour, alpha):
        if alpha <= 0 or x < 0 or y < 0 or x >= self.w or y >= self.h:
            return
        if alpha > 1:
            alpha = 1.0
        i = x * 3
        row = self.rows[y]
        row[i] = row[i] + (colour[0] - row[i]) * alpha
        row[i + 1] = row[i + 1] + (colour[1] - row[i + 1]) * alpha
        row[i + 2] = row[i + 2] + (colour[2] - row[i + 2]) * alpha

    def glow(self, cx, cy, radius, colour, strength):
        """A soft radial wash, done in integer steps so it stays quick."""
        r2 = radius * radius
        x0, x1 = max(0, int(cx - radius)), min(self.w, int(cx + radius) + 1)
        y0, y1 = max(0, int(cy - radius)), min(self.h, int(cy + radius) + 1)
        step = 2 if radius > 200 else 1
        for y in range(y0, y1, step):
            dy = y - cy
            for x in range(x0, x1, step):
                dx = x - cx
                d2 = dx * dx + dy * dy
                if d2 >= r2:
                    continue
                falloff = 1.0 - math.sqrt(d2) / radius
                alpha = strength * falloff * falloff
                for yy in range(y, min(y + step, self.h)):
                    for xx in range(x, min(x + step, self.w)):
                        self.blend(xx, yy, colour, alpha)

    def grid(self, step, colour, alpha):
        for x in range(0, self.w, step):
            for y in range(0, self.h, 2):
                self.blend(x, y, colour, alpha)
                self.blend(x + 1, y, colour, alpha)
        for y in range(0, self.h, step):
            for x in range(0, self.w, 2):
                self.blend(x, y, colour, alpha)
                self.blend(x, y + 1, colour, alpha)

    def band(self, y0, height, colour, alpha):
        for y in range(max(0, y0), min(self.h, y0 + height)):
            for x in range(self.w):
                self.blend(x, y, colour, alpha)

    def _rounded_inside(self, x, y, left, top, right, bottom, radius):
        if x < left or x > right or y < top or y > bottom:
            return False
        for cx, cy, sx, sy in ((left + radius, top + radius, -1, -1),
                               (right - radius, top + radius, 1, -1),
                               (left + radius, bottom - radius, -1, 1),
                               (right - radius, bottom - radius, 1, 1)):
            if (x - cx) * sx > 0 and (y - cy) * sy > 0:
                if (x - cx) ** 2 + (y - cy) ** 2 > radius * radius:
                    return False
        return True

    def rounded_rect(self, left, top, right, bottom, radius, colour, alpha,
                     stroke=0):
        """Filled when stroke is 0, otherwise an outline of that thickness."""
        for y in range(max(0, int(top)), min(self.h, int(bottom) + 1)):
            for x in range(max(0, int(left)), min(self.w, int(right) + 1)):
                inside = self._rounded_inside(x, y, left, top, right, bottom, radius)
                if not inside:
                    continue
                if stroke:
                    inner = self._rounded_inside(
                        x, y, left + stroke, top + stroke, right - stroke,
                        bottom - stroke, max(0, radius - stroke))
                    if inner:
                        continue
                self.blend(x, y, colour, alpha)

    def mark(self, cx, cy, size, colour, deep, alpha):
        """The four-pane window: outline, three bright panes, one deep pane."""
        half = size / 2.0
        left, top = cx - half, cy - half
        right, bottom = cx + half, cy + half
        stroke = max(2.0, size * 0.045)
        radius = size * 0.18
        self.rounded_rect(left, top, right, bottom, radius, colour, alpha,
                          stroke=stroke)
        gap = size * 0.10
        inset = stroke + size * 0.10
        pane_l = left + inset
        pane_t = top + inset
        pane_r = right - inset
        pane_b = bottom - inset
        mid_x = cx - gap / 2.0
        mid_x2 = cx + gap / 2.0
        mid_y = cy - gap / 2.0
        mid_y2 = cy + gap / 2.0
        panes = (
            (pane_l, pane_t, mid_x, mid_y, alpha * 0.95, colour),
            (mid_x2, pane_t, pane_r, mid_y, alpha * 0.95, colour),
            (pane_l, mid_y2, mid_x, pane_b, alpha * 0.95, colour),
            (mid_x2, mid_y2, pane_r, pane_b, alpha * 0.75, deep),
        )
        for l, t, r, b, a, c in panes:
            self.rounded_rect(l, t, r, b, size * 0.04, c, a)

    def write(self, path):
        rows = []
        for row in self.rows:
            packed = bytearray(self.w * 3)
            for i in range(self.w * 3):
                v = row[i]
                packed[i] = 0 if v < 0 else (255 if v > 255 else int(v))
            rows.append(b"\x00" + bytes(packed))
        raw = zlib.compress(b"".join(rows), 9)

        def chunk(tag, data):
            payload = tag + data
            return (struct.pack(">I", len(data)) + payload
                    + struct.pack(">I", zlib.crc32(payload) & 0xFFFFFFFF))

        png = (b"\x89PNG\r\n\x1a\n"
               + chunk(b"IHDR", struct.pack(">IIBBBBB", self.w, self.h, 8, 2, 0, 0, 0))
               + chunk(b"IDAT", raw)
               + chunk(b"IEND", b""))
        with open(path, "wb") as handle:
            handle.write(png)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--mode", default="calm",
                        choices=["calm", "technical", "focus"])
    parser.add_argument("--width", type=int, default=1080)
    parser.add_argument("--height", type=int, default=2400)
    parser.add_argument("--out", required=True)
    parser.add_argument("--accent", default="039BE5")
    parser.add_argument("--accent-deep", default="0277BD")
    parser.add_argument("--bg", default="0B0F14")
    parser.add_argument("--bg2", default="101822")
    args = parser.parse_args()

    accent = rgb(args.accent)
    deep = rgb(args.accent_deep)
    canvas = Canvas(args.width, args.height, rgb(args.bg), rgb(args.bg2))
    short = min(args.width, args.height)

    wide = args.width > args.height

    if args.mode == "calm" and wide:
        # On a wide, short screen the windows open across the top and the dock
        # owns the bottom centre, so the mark goes low and to the right: below
        # the window band, clear of the dock, and inside the frame.
        canvas.glow(args.width * 0.78, args.height * 0.70, short * 0.70,
                    accent, 0.11)
        canvas.mark(args.width * 0.78, args.height * 0.70, short * 0.30,
                    accent, deep, 0.22)
    elif args.mode == "focus" and wide:
        # Same rule as calm: the mark lives where a window does not open, low
        # and right, above the dock rather than behind the first window.
        canvas.glow(args.width * 0.82, args.height * 0.78, short * 0.62,
                    accent, 0.13)
        canvas.mark(args.width * 0.82, args.height * 0.78, short * 0.26,
                    accent, deep, 0.18)
        canvas.band(int(args.height * 0.90), max(2, short // 400), accent, 0.10)
    elif args.mode == "calm":
        # The mark sits centred and low, with a wide, quiet glow behind it.
        canvas.glow(args.width * 0.5, args.height * 0.46, short * 0.75,
                    accent, 0.10)
        canvas.mark(args.width * 0.5, args.height * 0.46, short * 0.30,
                    accent, deep, 0.20)
    elif args.mode == "technical":
        canvas.grid(max(16, short // 45), accent, 0.035)
        canvas.glow(args.width * 0.22, args.height * 0.18, short * 0.55,
                    accent, 0.07)
        canvas.mark(args.width * 0.22, args.height * 0.18, short * 0.16,
                    accent, deep, 0.28)
        # A single hairline under the mark, like a rule on a drawing.
        canvas.band(int(args.height * 0.18 + short * 0.12), max(1, short // 540),
                    accent, 0.35)
    else:
        # Focus: the mark large and off centre, one diagonal wash, no grid.
        canvas.glow(args.width * 0.78, args.height * 0.30, short * 0.85,
                    accent, 0.13)
        canvas.mark(args.width * 0.78, args.height * 0.30, short * 0.42,
                    accent, deep, 0.16)
        canvas.band(int(args.height * 0.62), max(2, short // 400), accent, 0.10)

    canvas.write(args.out)


if __name__ == "__main__":
    main()
