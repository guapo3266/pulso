"""Draws the app icon (light, dark and tinted): a wrist band whose loop turns into a heartbeat.

    python Tools/make_icon.py
"""

import json
import pathlib

from PIL import Image, ImageChops, ImageDraw, ImageFilter

SIZE = 1024
SCALE = 3
OUT = pathlib.Path(__file__).resolve().parent.parent / "App/Resources/Assets.xcassets/AppIcon.appiconset"

# The heartbeat across the ring, in units of the icon
BEAT = [(0.335, 0.5), (0.40, 0.415), (0.475, 0.655), (0.555, 0.30), (0.625, 0.56), (0.665, 0.5)]


def gradient(top, bottom):
    column = Image.new("RGB", (1, SIZE))
    for y in range(SIZE):
        t = y / (SIZE - 1)
        column.putpixel((0, y), tuple(round(a + (b - a) * t) for a, b in zip(top, bottom)))
    return column.resize((SIZE, SIZE))


def polyline(draw, points, width):
    draw.line(points, fill=255, width=width, joint="curve")
    r = width / 2
    for x, y in points:
        draw.ellipse((x - r, y - r, x + r, y + r), fill=255)


def shape():
    n = SIZE * SCALE
    ring = Image.new("L", (n, n), 0)
    draw = ImageDraw.Draw(ring)
    outer, thickness = 0.345 * n, 0.062 * n
    c = n / 2
    draw.ellipse((c - outer, c - outer, c + outer, c + outer), fill=255)
    inner = outer - thickness
    draw.ellipse((c - inner, c - inner, c + inner, c + inner), fill=0)

    points = [(x * n, y * n) for x, y in BEAT]
    left = (c - outer + thickness / 2, c)
    right = (c + outer - thickness / 2, c)
    points = [left] + points + [right]
    beat = Image.new("L", (n, n), 0)
    polyline(ImageDraw.Draw(beat), points, round(thickness))
    return ImageChops.lighter(ring, beat).resize((SIZE, SIZE), Image.LANCZOS)


def main():
    OUT.mkdir(parents=True, exist_ok=True)
    mark = shape()
    white = Image.new("RGB", (SIZE, SIZE), "white")

    light = gradient((255, 106, 96), (222, 44, 78))
    shadow = Image.new("RGB", (SIZE, SIZE), (120, 10, 40))
    light.paste(shadow, (0, 14), mark.filter(ImageFilter.GaussianBlur(16)).point(lambda v: v * 0.30))
    light.paste(white, (0, 0), mark)
    light.save(OUT / "AppIcon.png")

    dark = gradient((34, 28, 32), (12, 10, 14))
    dark.paste(gradient((255, 122, 110), (232, 58, 88)), (0, 0), mark)
    dark.save(OUT / "AppIcon-dark.png")

    tinted = Image.new("RGB", (SIZE, SIZE), "black")
    tinted.paste(white, (0, 0), mark)
    tinted.convert("L").save(OUT / "AppIcon-tinted.png")

    images = [{"filename": "AppIcon.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}]
    for look in ("dark", "tinted"):
        images.append({"appearances": [{"appearance": "luminosity", "value": look}], "filename": f"AppIcon-{look}.png",
                       "idiom": "universal", "platform": "ios", "size": "1024x1024"})
    info = {"author": "xcode", "version": 1}
    (OUT / "Contents.json").write_text(json.dumps({"images": images, "info": info}, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
