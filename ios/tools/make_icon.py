#!/usr/bin/env python3
"""Make the 1024x1024 app icon from a logo PNG (transparent background works best).

Look: the logo in white on black, with a cyan copy offset up-left and a red copy offset
down-right behind it (the "glitch" treatment). The logo is the deployment's own artwork;
swap the input file to rebrand. Needs Pillow.

    python3 ios/tools/make_icon.py logo.png ios/TiffTok/Assets.xcassets/AppIcon.appiconset/AppIcon.png
"""
import json
import sys
from pathlib import Path

from PIL import Image, ImageChops, ImageOps

SIZE = 1024
CYAN = (37, 244, 238)
RED = (254, 44, 85)
BLACK = (0, 0, 0)


def silhouette(logo: Image.Image) -> Image.Image:
    """Alpha mask of the logo. Logos on a flat background get it keyed out by brightness."""
    logo = logo.convert("RGBA")
    alpha = logo.getchannel("A")
    if alpha.getextrema()[0] < 250:  # already has transparency
        return alpha
    grey = ImageOps.grayscale(logo)
    corner = grey.getpixel((0, 0))
    diff = ImageChops.difference(grey, Image.new("L", grey.size, corner))
    return diff.point(lambda v: 255 if v > 40 else 0)


def make_icon(src: Path, dst: Path, fill: float = 0.78, offset: int = 14) -> None:
    logo = Image.open(src).convert("RGBA")
    mask = silhouette(logo)
    box = mask.getbbox() or (0, 0, *logo.size)
    logo, mask = logo.crop(box), mask.crop(box)
    scale = min(SIZE * fill / logo.width, SIZE * fill / logo.height)
    size = (max(1, round(logo.width * scale)), max(1, round(logo.height * scale)))
    logo = logo.resize(size, Image.LANCZOS)
    mask = mask.resize(size, Image.LANCZOS)
    x = (SIZE - size[0]) // 2
    y = (SIZE - size[1]) // 2

    canvas = Image.new("RGB", (SIZE, SIZE), BLACK)
    for colour, dx, dy in ((CYAN, -offset, -offset), (RED, offset, offset)):
        layer = Image.new("RGB", size, colour)
        canvas.paste(layer, (x + dx, y + dy), mask)
    # Where cyan and red overlap the logo itself is drawn in its own colours (white stays white).
    canvas.paste(logo.convert("RGB"), (x, y), mask)
    dst.parent.mkdir(parents=True, exist_ok=True)
    canvas.save(dst, "PNG")

    contents = dst.parent / "Contents.json"
    contents.write_text(json.dumps({
        "images": [{"filename": dst.name, "idiom": "universal", "platform": "ios", "size": "1024x1024"}],
        "info": {"author": "xcode", "version": 1},
    }, indent=2) + "\n")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    make_icon(Path(sys.argv[1]), Path(sys.argv[2]))
