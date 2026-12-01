"""Draws the app icon and writes icon/AppIcon.icns. Needs Pillow and macOS's iconutil.

The icon is a calendar page with one red block on it: the Busy block the app adds.
Run it only to change the icon: the .icns is committed, so a normal build doesn't need Pillow.
"""
import os
import subprocess
import tempfile

from PIL import Image, ImageDraw

SCALE = 2  # drawn at twice the size, then shrunk, for smooth edges
SIZE = 1024 * SCALE
NAVY, RED, WHITE, GREY = (24, 38, 66, 255), (229, 72, 77, 255), (255, 255, 255, 255), (206, 212, 224, 255)
# The calendar page on the 1024 grid.
PAGE = (252, 272, 772, 792)
HEADER_BOTTOM = 392


def box(left, top, right, bottom):
    """Converts a rectangle on the 1024 grid to drawing pixels."""
    return [int(value * SCALE) for value in (left, top, right, bottom)]


image = Image.new("RGBA", (SIZE, SIZE), (0, 0, 0, 0))
pen = ImageDraw.Draw(image)
# macOS icon grid: an 824-point rounded square centred on a 1024 canvas.
pen.rounded_rectangle(box(100, 100, 924, 924), radius=185 * SCALE, fill=NAVY)
pen.rounded_rectangle(box(*PAGE), radius=72 * SCALE, fill=WHITE)
# The page's header strip and its two binder rings.
pen.rounded_rectangle(box(PAGE[0], PAGE[1], PAGE[2], HEADER_BOTTOM), radius=72 * SCALE, fill=GREY)
pen.rectangle(box(PAGE[0], HEADER_BOTTOM - 72, PAGE[2], HEADER_BOTTOM), fill=GREY)
for centre in (392, 632):
    pen.rounded_rectangle(box(centre - 22, 222, centre + 22, 342), radius=22 * SCALE, fill=WHITE)
# Three slots of the day: the middle one is the Busy block.
pen.rounded_rectangle(box(312, 442, 712, 502), radius=24 * SCALE, fill=GREY)
pen.rounded_rectangle(box(312, 532, 712, 652), radius=32 * SCALE, fill=RED)
pen.rounded_rectangle(box(312, 682, 592, 742), radius=24 * SCALE, fill=GREY)

here = os.path.dirname(os.path.abspath(__file__))
with tempfile.TemporaryDirectory() as folder:
    iconset = os.path.join(folder, "AppIcon.iconset")
    os.mkdir(iconset)
    for points in (16, 32, 128, 256, 512):
        for factor in (1, 2):
            name = f"icon_{points}x{points}{'@2x' if factor == 2 else ''}.png"
            image.resize((points * factor, points * factor), Image.LANCZOS).save(os.path.join(iconset, name))
    subprocess.run(["iconutil", "-c", "icns", iconset, "-o", os.path.join(here, "AppIcon.icns")], check=True)
