#!/usr/bin/env python3
"""Make Reqly for Linux's app icon from the Icon Composer document.

design/logo/Reqly.icon is the icon's one source. Icon Composer renders it on a Mac, and this script
has it render the default appearance at each size GNOME shows app icons at, from 16 pixels in a
title bar to 512 in a software center, into linux/packaging/icons, laid out as the hicolor theme
lays them out:

    python3 tools/linux_icon.py
    python3 tools/linux_icon.py --devel

So linux/packaging/icons/hicolor/48x48/apps/net.reqly.Reqly.png is the 48-pixel one, named by the
app's ID. A package installs its icons in /usr/share/icons, and a run from the build folder finds
them in the checkout. Each size is drawn on its own, rather than scaled down from a big one, so the
small ones stay sharp, with a little room around it, as the Windows icon has.

With --devel, it makes a development build's icon instead, net.reqly.Reqly.Devel.png: the same,
with a band of black and yellow stripes across its foot, below the lens, as GNOME's own
development builds have.

It needs Xcode, for Icon Composer's renderer, and Pillow. Run it again, both ways, whenever
Reqly.icon changes. GNOME shows one icon in light and dark alike, so it's the default appearance.
"""
import argparse
import os
import subprocess
import sys
import tempfile

from PIL import Image, ImageChops, ImageDraw

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SOURCE = os.path.join(ROOT, "design", "logo", "Reqly.icon")
OUTPUT = os.path.join(ROOT, "linux", "packaging", "icons", "hicolor")
NAME = "net.reqly.Reqly.png"
DEVEL_NAME = "net.reqly.Reqly.Devel.png"
DEVELOPER = os.environ.get("DEVELOPER_DIR", "/Applications/Xcode.app/Contents/Developer")
ICTOOL = os.path.join(
    os.path.dirname(os.path.dirname(DEVELOPER)), "Contents", "Applications", "Icon Composer.app",
    "Contents", "Executables", "ictool")
# The sizes GNOME, KDE and Cinnamon draw app icons at, from the title bar to the software center.
SIZES = [16, 24, 32, 48, 64, 128, 256, 512]
# The room around the icon, as a part of its size: a pixel at 16, as tools/windows_icon.py has.
INSET = 1 / 16
# A development build's band: where it starts, as a part of the icon's height from its top, below
# the lens; each stripe's width, as a part of the icon's size; and its colors, GNOME's: a yellow
# that darkens downwards, and black stripes at 45 degrees, at 80% opacity.
BAND_TOP = 3 / 4
STRIPE = 1 / 8
YELLOW_TOP = (249, 240, 107)
YELLOW_BOTTOM = (245, 194, 17)
STRIPE_OPACITY = 0.8
# The band is drawn this many times bigger, then made smaller, so its edges are smooth.
SUPERSAMPLE = 4


def render(size):
    """The default appearance, `size` pixels square, as Icon Composer draws it."""
    with tempfile.TemporaryDirectory() as folder:
        path = os.path.join(folder, "icon.png")
        subprocess.run(
            [ICTOOL, SOURCE, "--export-image", "--output-file", path, "--platform", "macOS",
             "--rendition", "Default", "--width", str(size), "--height", str(size), "--scale", "1"],
            check=True, stdout=subprocess.DEVNULL)
        with Image.open(path) as image:
            return image.convert("RGBA")


def striped(icon):
    """`icon` with a development build's band across its foot, inside its own shape."""
    size = icon.width
    shape = icon.getchannel("A")
    # The icon's square, without the edge's soft pixels.
    _, top, _, bottom = shape.point(lambda alpha: 255 if alpha >= 128 else 0).getbbox()
    big = size * SUPERSAMPLE
    start = round((top + (bottom - top) * BAND_TOP) * SUPERSAMPLE)
    band = Image.new("RGBA", (big, big))
    draw = ImageDraw.Draw(band)
    for y in range(start, big):
        part = (y - start) / max(1, big - start - 1)
        color = tuple(round(a + (b - a) * part) for a, b in zip(YELLOW_TOP, YELLOW_BOTTOM))
        draw.line([(0, y), (big, y)], fill=color + (255,))
    stripes = Image.new("RGBA", (big, big))
    draw = ImageDraw.Draw(stripes)
    width = size * STRIPE * SUPERSAMPLE
    height = big - start
    x = -float(height)
    while x < big:
        draw.polygon(
            [(x, start), (x + width, start), (x + width + height, big), (x + height, big)],
            fill=(0, 0, 0, round(255 * STRIPE_OPACITY)))
        x += 2 * width
    band = Image.alpha_composite(band, stripes).resize((size, size), Image.LANCZOS)
    band.putalpha(ImageChops.multiply(band.getchannel("A"), shape))
    return Image.alpha_composite(icon, band)


def main():
    parser = argparse.ArgumentParser(description="Make Reqly for Linux's app icon.")
    parser.add_argument("--devel", action="store_true", help="a development build's icon, striped")
    devel = parser.parse_args().devel
    name = DEVEL_NAME if devel else NAME
    if not os.path.exists(ICTOOL):
        sys.exit(f"Icon Composer's renderer isn't at {ICTOOL}. Install Xcode, or set DEVELOPER_DIR.")
    for size in SIZES:
        inset = round(size * INSET)
        canvas = Image.new("RGBA", (size, size))
        canvas.paste(render(size - 2 * inset), (inset, inset))
        if devel:
            canvas = striped(canvas)
        folder = os.path.join(OUTPUT, f"{size}x{size}", "apps")
        os.makedirs(folder, exist_ok=True)
        canvas.save(os.path.join(folder, name), "PNG", optimize=True)
    print(f"wrote {name} in {os.path.relpath(OUTPUT, ROOT)}: {', '.join(map(str, SIZES))} px")


if __name__ == "__main__":
    main()
