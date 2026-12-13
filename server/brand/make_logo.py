"""Cut the P2P barbell mark out of the cover art as a transparent PNG (server/brand/logo.png).

    python server/brand/make_logo.py server/brand/cover.jpg server/brand/logo.png

The cover is 1254 px square; the regions below are in that image's pixels. Needs Pillow and numpy.
"""
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

CROP = (30, 55, 1225, 540)          # mark + ring, rack uprights mostly outside
THRESHOLD = 110                     # max(R, G, B) at or above this is artwork; the background is near black
PLATES = ((168, 442, 58, 246), (168, 442, 954, 1140))  # rows, cols of each plate stack (crop pixels)
BAR_ROWS = (282, 323)
CENTRE_COLS = (240, 962)            # letters and ring
OUT_WIDTH = 800
SHADOW = 16                         # px of soft black glow around the mark, for footage behind it


def make(src: str, dst: str) -> None:
    im = Image.open(src).convert("RGB").crop(CROP)
    a = np.asarray(im)
    h, w = a.shape[:2]
    fg = (a.max(axis=2) >= THRESHOLD).astype(np.uint8) * 255
    # everything not reachable from the border through dark pixels is part of the mark
    pad = Image.fromarray(np.pad(fg, 2)).copy()  # own buffer: floodfill must not write into numpy memory
    ImageDraw.floodfill(pad, (0, 0), 128)
    sil = np.asarray(pad)[2:-2, 2:-2] != 128
    # keep only the mark's regions: this drops the lit rack uprights and smoke
    keep = np.zeros((h, w), bool)
    keep[:, CENTRE_COLS[0]:CENTRE_COLS[1]] = True
    for y0, y1, x0, x1 in PLATES:
        keep[y0:y1, x0:x1] = True
    keep[BAR_ROWS[0]:BAR_ROWS[1], 8:w - 8] = True
    sil &= keep
    # plates: fill each row between its outer edges (the dark grooves are part of the art)
    for y0, y1, x0, x1 in PLATES:
        for y in range(y0, y1):
            xs = np.nonzero(sil[y, x0:x1])[0]
            if len(xs) > 1:
                sil[y, x0 + xs[0]:x0 + xs[-1] + 1] = True
    alpha = Image.fromarray((sil * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(0.8))
    mark = im.convert("RGBA")
    mark.putalpha(alpha)
    box = alpha.getbbox()
    mark, alpha = mark.crop(box), alpha.crop(box)

    p = SHADOW
    out = Image.new("RGBA", (mark.width + 2 * p, mark.height + 2 * p), (0, 0, 0, 0))
    glow = Image.new("L", out.size, 0)
    glow.paste(alpha, (p, p))
    glow = glow.filter(ImageFilter.MaxFilter(9)).filter(ImageFilter.GaussianBlur(5)).point(lambda v: int(v * 0.75))
    out = Image.composite(Image.new("RGBA", out.size, (0, 0, 0, 255)), out, glow)
    out.alpha_composite(mark, (p, p))
    out = out.resize((OUT_WIDTH, round(out.height * OUT_WIDTH / out.width)), Image.LANCZOS)
    out.save(dst)


if __name__ == "__main__":
    make(sys.argv[1], sys.argv[2])
