#!/usr/bin/env python3
"""Make the app icons (iPhone + web app) from one square artwork file.

The artwork may come with its own rounded corners, frame and dark outside area baked in
(as exported from most icon makers). iOS and the web add their own rounded mask and want
a square, opaque image, so this:
  1. trims the straight frame along the edges (`--inset`, in source pixels),
  2. finds the leftover corner areas (near-black outside + bright frame line, flood-filled
     from each corner) and paints them with the surrounding background,
  3. writes the iPhone AppIcon (1024, no alpha) and the web icons.

Needs Pillow and numpy. Re-run after swapping the artwork:

    python3 ios/tools/make_icon.py brand/app-icon-source.png
"""
import argparse
import json
from pathlib import Path

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
IOS_SET = ROOT / "ios/TiffTok/Assets.xcassets/AppIcon.appiconset"
WEB = ROOT / "web/public"


def corner_mask(rgb: np.ndarray, size: int) -> np.ndarray:
    """True where a corner is outside the artwork's own rounded shape."""
    h, w, _ = rgb.shape
    r, g, b = (rgb[..., i].astype(int) for i in range(3))
    outside = (r + g + b < 60) | ((r > 180) & (r > g + 60))  # black outside or bright frame line
    mask = np.zeros((h, w), bool)
    for ys, xs in ((slice(0, size), slice(0, size)), (slice(0, size), slice(w - size, w)),
                   (slice(h - size, h), slice(0, size)), (slice(h - size, h), slice(w - size, w))):
        cand = outside[ys, xs]
        seed = np.zeros_like(cand)
        cy = 0 if ys.start == 0 else size - 1
        cx = 0 if xs.start == 0 else size - 1
        seed[cy, cx] = cand[cy, cx]
        while True:  # flood fill by repeated 4-neighbour growth inside the candidates
            grown = seed.copy()
            grown[1:] |= seed[:-1]; grown[:-1] |= seed[1:]
            grown[:, 1:] |= seed[:, :-1]; grown[:, :-1] |= seed[:, 1:]
            grown &= cand
            if (grown == seed).all():
                break
            seed = grown
        mask[ys, xs] = seed
    # grow 4 px to swallow the anti-aliased rim
    for _ in range(4):
        m = mask.copy()
        m[1:] |= mask[:-1]; m[:-1] |= mask[1:]; m[:, 1:] |= mask[:, :-1]; m[:, :-1] |= mask[:, 1:]
        mask = m
    return mask


def box_blur(a: np.ndarray, k: int) -> np.ndarray:
    for axis in (0, 1):
        c = np.cumsum(np.pad(a, [(k + 1, k) if i == axis else (0, 0) for i in range(a.ndim)], mode="edge"), axis=axis)
        hi = np.take(c, range(2 * k + 1, c.shape[axis]), axis=axis)
        lo = np.take(c, range(0, c.shape[axis] - 2 * k - 1), axis=axis)
        a = (hi - lo) / (2 * k + 1)
    return a


def fill(rgb: np.ndarray, mask: np.ndarray) -> np.ndarray:
    """Paint masked pixels from nearby unmasked ones (normalised blur, coarse to fine)."""
    out = rgb.astype(np.float32)
    known = (~mask).astype(np.float32)
    result = out.copy()
    todo = mask.copy()
    for k in (6, 12, 24, 48, 96):
        num = box_blur(out * known[..., None], k)
        den = box_blur(known, k)[..., None]
        ok = todo & (den[..., 0] > 0.05)
        result[ok] = (num / np.maximum(den, 1e-6))[ok]
        todo &= ~ok
    return np.clip(result, 0, 255).astype(np.uint8)


def flatten(src: Path, inset: int) -> Image.Image:
    im = Image.open(src).convert("RGB")
    side = min(im.size)
    im = im.crop((0, 0, side, side))
    a = np.asarray(im)[inset:side - inset, inset:side - inset]
    mask = corner_mask(a, size=a.shape[0] // 4)
    return Image.fromarray(fill(a, mask))


def save(img: Image.Image, path: Path, size: int) -> None:
    img.resize((size, size), Image.LANCZOS).save(path)
    print("wrote", path.relative_to(ROOT))


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("src", type=Path)
    p.add_argument("--inset", type=int, default=18, help="source pixels of frame to trim from each edge")
    args = p.parse_args()

    icon = flatten(args.src, args.inset)
    save(icon, IOS_SET / "AppIcon.png", 1024)
    (IOS_SET / "Contents.json").write_text(json.dumps({
        "images": [{"filename": "AppIcon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}],
        "info": {"author": "xcode", "version": 1},
    }, indent=2) + "\n")

    save(icon, WEB / "icon-512.png", 512)
    save(icon, WEB / "icon-192.png", 192)
    save(icon, WEB / "apple-touch-icon.png", 180)
    save(icon, WEB / "favicon-32.png", 32)
    # maskable: Android may crop to a circle of 80%, so shrink the art onto a soft, enlarged
    # copy of itself so the seam doesn't show
    maskable = icon.resize((24, 24), Image.BILINEAR).resize(icon.size, Image.BICUBIC)
    inner = round(icon.width * 0.84)
    off = (icon.width - inner) // 2
    maskable.paste(icon.resize((inner, inner), Image.LANCZOS), (off, off))
    save(maskable, WEB / "icon-maskable-512.png", 512)


if __name__ == "__main__":
    main()
