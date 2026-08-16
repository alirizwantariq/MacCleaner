#!/usr/bin/env python3
"""Generate MacCleaner's AppIcon.appiconset from a 1024x1024 master.

On macOS 26 the system masks the app icon itself, so the master must be FULL-BLEED —
artwork edge to edge, no transparent margins and no rounded corners of your own. Supply
a pre-shaped icon and you get an icon nested inside the system's container, with a dark
ring around it. This is the opposite of the pre-Tahoe convention, where the squircle
and its margins had to be baked in.

Usage:
    python3 Scripts/make-appicon.py Icon/AppIcon-1024.png            # full-bleed (macOS 26)
    python3 Scripts/make-appicon.py master.png --shape               # legacy pre-Tahoe look

--shape insets the artwork to 824x824 on a 1024 canvas and applies the rounded-square
mask. Only use it if you need to match the older style; it is wrong for macOS 26.

Requires Pillow:  python3 -m pip install --user Pillow
"""

import json
import sys
from pathlib import Path

try:
    from PIL import Image, ImageDraw
except ImportError:
    sys.exit("error: Pillow is required. Run: python3 -m pip install --user Pillow")

CANVAS = 1024
CONTENT = 824
RADIUS_RATIO = 0.2245  # matches the macOS squircle closely enough at every size

# (size, scale) -> rendered pixel dimension
SLOTS = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2),
         (256, 1), (256, 2), (512, 1), (512, 2)]


def shape_for_macos(img: Image.Image) -> Image.Image:
    """Legacy pre-Tahoe shaping: inset to 824x824 and bake in the rounded-square mask.

    Not used for macOS 26, which masks the icon itself — see the module docstring.
    """
    art = img.convert("RGB").resize((CONTENT, CONTENT), Image.LANCZOS)
    radius = round(CONTENT * RADIUS_RATIO)

    # Supersample the mask so the curve does not alias along the edge.
    supersample = 4
    mask = Image.new("L", (CONTENT * supersample, CONTENT * supersample), 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        [0, 0, CONTENT * supersample - 1, CONTENT * supersample - 1],
        radius=radius * supersample,
        fill=255,
    )
    mask = mask.resize((CONTENT, CONTENT), Image.LANCZOS)

    shaped = Image.new("RGBA", (CONTENT, CONTENT), (0, 0, 0, 0))
    shaped.paste(art, (0, 0), mask)

    canvas = Image.new("RGBA", (CANVAS, CANVAS), (0, 0, 0, 0))
    offset = (CANVAS - CONTENT) // 2
    canvas.paste(shaped, (offset, offset), shaped)
    return canvas


def main() -> None:
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    do_shape = "--shape" in sys.argv

    if len(args) != 1:
        sys.exit(__doc__)

    master_path = Path(args[0])
    if not master_path.is_file():
        sys.exit(f"error: no such file: {master_path}")

    repo = Path(__file__).resolve().parent.parent
    out_dir = repo / "MacCleaner" / "Assets.xcassets" / "AppIcon.appiconset"
    if not out_dir.is_dir():
        sys.exit(f"error: asset catalog not found at {out_dir}")

    master = Image.open(master_path)
    if master.size != (CANVAS, CANVAS):
        master = master.resize((CANVAS, CANVAS), Image.LANCZOS)
    if do_shape:
        master = shape_for_macos(master)
    master = master.convert("RGBA")

    for old in out_dir.glob("*.png"):
        old.unlink()

    images = []
    for size, scale in SLOTS:
        pixels = size * scale
        name = f"icon_{size}x{size}{'@2x' if scale == 2 else ''}.png"
        master.resize((pixels, pixels), Image.LANCZOS).save(out_dir / name)
        images.append({
            "filename": name,
            "idiom": "mac",
            "scale": f"{scale}x",
            "size": f"{size}x{size}",
        })
        print(f"  {name:<24} {pixels}x{pixels}")

    contents = {"images": images, "info": {"author": "xcode", "version": 1}}
    (out_dir / "Contents.json").write_text(json.dumps(contents, indent=2) + "\n")
    print(f"wrote {len(images)} images + Contents.json to {out_dir}")


if __name__ == "__main__":
    main()
