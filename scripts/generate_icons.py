#!/usr/bin/env python3
"""Generates Option 01 Cupertino Liquid Monolith AppIcon & alternate icons for T-Sign."""
from pathlib import Path
import json
from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
RES = ROOT / "T-Sign" / "Resources"
ASSETS = RES / "Assets.xcassets"


def lerp_color(c1, c2, t):
    return tuple(int(c1[i] + (c2[i] - c1[i]) * t) for i in range(3))


def draw_icon(bg_top, bg_bot, accent, glyph_fg, rim_alpha=56, size=1024):
    img = Image.new("RGBA", (size, size), (*bg_top, 255))
    px = img.load()

    # Vertical gradient chassis
    for y in range(size):
        t = y / (size - 1)
        r, g, b = lerp_color(bg_top, bg_bot, t)
        for x in range(size):
            px[x, y] = (r, g, b, 255)

    draw = ImageDraw.Draw(img, "RGBA")

    # Subtle 1px top specular bevel inside icon artwork
    draw.rectangle([0, 0, size - 1, 2], fill=(255, 255, 255, rim_alpha))

    # Centered inner monolith lens card (rounded rect)
    pad = int(size * 0.16)
    rad = int(size * 0.17)
    card_fill = (255, 255, 255, 16) if sum(bg_top) < 300 else (15, 23, 42, 14)
    card_rim = (255, 255, 255, 34) if sum(bg_top) < 300 else (15, 23, 42, 24)
    draw.rounded_rectangle([pad, pad, size - pad, size - pad], radius=rad, fill=card_fill, outline=card_rim, width=3)

    # Geometric T-Sign monolith: top bar + vertical stem + subtle seal notch
    cx = size // 2
    cy = size // 2

    # Accent pillar dot top-right of inner lens
    dot_r = int(size * 0.036)
    dot_cx = size - pad - int(size * 0.115)
    dot_cy = pad + int(size * 0.115)
    draw.ellipse([dot_cx - dot_r, dot_cy - dot_r, dot_cx + dot_r, dot_cy + dot_r], fill=(*accent, 255))

    # Top crossbar of 'T'
    bar_w = int(size * 0.44)
    bar_h = int(size * 0.095)
    bar_x0 = cx - bar_w // 2
    bar_y0 = int(size * 0.305)
    draw.rounded_rectangle(
        [bar_x0, bar_y0, bar_x0 + bar_w, bar_y0 + bar_h],
        radius=bar_h // 2,
        fill=(*glyph_fg, 255),
    )

    # Vertical stem of 'T' with Signal Cyan accent base
    stem_w = int(size * 0.105)
    stem_h = int(size * 0.36)
    stem_x0 = cx - stem_w // 2
    stem_y0 = bar_y0 + bar_h + int(size * 0.032)
    draw.rounded_rectangle(
        [stem_x0, stem_y0, stem_x0 + stem_w, stem_y0 + stem_h],
        radius=stem_w // 2,
        fill=(*accent, 255),
    )

    # Crisp cryptographic seal bar below stem
    seal_w = int(size * 0.22)
    seal_h = int(size * 0.032)
    seal_x0 = cx - seal_w // 2
    seal_y0 = stem_y0 + stem_h + int(size * 0.042)
    draw.rounded_rectangle(
        [seal_x0, seal_y0, seal_x0 + seal_w, seal_y0 + seal_h],
        radius=seal_h // 2,
        fill=(*glyph_fg, 190),
    )

    return img.convert("RGB")


def main():
    appicon_dir = ASSETS / "AppIcon.appiconset"
    appicon_dir.mkdir(parents=True, exist_ok=True)
    ASSETS.mkdir(parents=True, exist_ok=True)
    (ASSETS / "Contents.json").write_text(
        json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2) + "\n",
        encoding="utf-8",
    )

    # Primary Smoked Obsidian + Signal Cyan (#06B6D4)
    main_icon = draw_icon(
        bg_top=(0x15, 0x19, 0x23),
        bg_bot=(0x0E, 0x11, 0x18),
        accent=(0x06, 0xB6, 0xD4),
        glyph_fg=(0xF4, 0xF6, 0xFA),
    )
    main_icon.save(appicon_dir / "AppIcon-1024.png", "PNG")

    appicon_contents = {
        "images": [
            {
                "filename": "AppIcon-1024.png",
                "idiom": "universal",
                "platform": "ios",
                "size": "1024x1024",
            }
        ],
        "info": {"author": "xcode", "version": 1},
    }
    (appicon_dir / "Contents.json").write_text(
        json.dumps(appicon_contents, indent=2) + "\n",
        encoding="utf-8",
    )

    # Alternate Icons (placed in Resources root for CFBundleAlternateIcons)
    alternates = {
        "TSignDark": ((0x09, 0x09, 0x0B), (0x00, 0x00, 0x00), (0x06, 0xB6, 0xD4), (0xFA, 0xFA, 0xFA), 42),
        "TSignPorcelain": ((0xFF, 0xFF, 0xFF), (0xE8, 0xEC, 0xF3), (0x08, 0x91, 0xB2), (0x11, 0x18, 0x27), 90),
        "TSignCyan": ((0x08, 0x91, 0xB2), (0x0E, 0x74, 0x90), (0xFF, 0xFF, 0xFF), (0xFF, 0xFF, 0xFF), 70),
    }
    for name, (c1, c2, acc, fg, rim) in alternates.items():
        alt_img = draw_icon(c1, c2, acc, fg, rim_alpha=rim, size=1024)
        alt_img.resize((120, 120), Image.Resampling.LANCZOS).save(RES / f"{name}@2x.png", "PNG")
        alt_img.resize((180, 180), Image.Resampling.LANCZOS).save(RES / f"{name}@3x.png", "PNG")

    print("[T-Sign] Generated AppIcon-1024.png + 3 alternate icon sets.")


if __name__ == "__main__":
    main()

