#!/usr/bin/env python3
"""Draw local podcast covers used by the README screenshot capture."""

from __future__ import annotations

import math
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

OUT = Path("/tmp/podavio-covers")
FONT_BOLD = "/usr/share/fonts/truetype/macos/Inter-Bold.ttf"
FONT_MED = "/usr/share/fonts/truetype/macos/Inter-Medium.ttf"

SHOWS = [
    ("night-shift", "NIGHT\nSHIFT", (18, 42, 48), (46, 137, 93), (232, 214, 164)),
    ("harbor-light", "HARBOR\nLIGHT", (22, 36, 64), (72, 132, 184), (236, 196, 120)),
    ("field-notes", "FIELD\nNOTES", (36, 52, 32), (92, 148, 78), (214, 196, 132)),
    ("quiet-workshop", "QUIET\nWORKSHOP", (48, 32, 28), (176, 92, 64), (232, 196, 156)),
    ("copper-pine", "COPPER\n& PINE", (28, 40, 36), (184, 112, 64), (120, 164, 132)),
    ("atlas-dark", "ATLAS\nAFTER DARK", (16, 20, 36), (88, 76, 164), (196, 168, 232)),
    ("paper-satellites", "PAPER\nSATELLITES", (32, 28, 48), (164, 84, 132), (236, 188, 164)),
    ("low-tide", "LOW TIDE\nSTORIES", (20, 44, 56), (56, 140, 156), (188, 220, 212)),
    ("northbound", "NORTH\nBOUND", (24, 32, 44), (64, 108, 156), (220, 228, 236)),
    ("signal-garden", "SIGNAL\nGARDEN", (28, 48, 36), (72, 156, 108), (232, 220, 140)),
    ("long-table", "THE LONG\nTABLE", (52, 36, 28), (168, 108, 72), (236, 208, 164)),
    ("ember-hours", "EMBER\nHOURS", (44, 24, 24), (196, 84, 56), (240, 188, 120)),
    ("blue-hour", "BLUE HOUR\nLAB", (16, 28, 52), (64, 112, 188), (164, 196, 236)),
    ("kindred-static", "KINDRED\nSTATIC", (36, 28, 44), (132, 88, 164), (220, 188, 228)),
    ("open-window", "OPEN\nWINDOW", (24, 44, 48), (48, 148, 140), (196, 228, 216)),
    ("second-sunrise", "SECOND\nSUNRISE", (48, 32, 24), (212, 124, 64), (248, 212, 148)),
]


def _font(path: str, size: int) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(path, size)


def draw_cover(slug: str, title: str, bg: tuple[int, int, int], accent: tuple[int, int, int], ink: tuple[int, int, int]) -> None:
    size = 1024
    image = Image.new("RGB", (size, size), bg)
    draw = ImageDraw.Draw(image, "RGBA")

    for i in range(8):
        radius = 180 + i * 70
        alpha = 28 + i * 6
        draw.ellipse(
            (size - radius - 40, -radius + 80, size + radius - 40, radius + 80),
            fill=(*accent, alpha),
        )

    draw.rounded_rectangle((72, 72, size - 72, size - 72), radius=48, outline=(*ink, 70), width=6)
    draw.polygon(
        [(0, 640), (280, 420), (520, 700), (780, 480), (1024, 760), (1024, 1024), (0, 1024)],
        fill=(*accent, 90),
    )
    draw.ellipse((120, 760, 280, 920), fill=(*ink, 40))

    mark = _font(FONT_MED, 42)
    draw.text((96, 108), "PODAVIO", font=mark, fill=(*ink, 210))

    title_font = _font(FONT_BOLD, 118 if "\n" in title and max(len(line) for line in title.splitlines()) <= 10 else 96)
    y = 280
    for line in title.splitlines():
        draw.text((96, y), line, font=title_font, fill=ink)
        y += int(title_font.size * 1.05)

    # Small waveform motif so covers stay distinct at thumbnail size.
    base_y = 860
    for x in range(96, 928, 18):
        height = 18 + int(42 * abs(math.sin((x + hash(slug) % 97) / 38)))
        draw.rounded_rectangle((x, base_y - height, x + 10, base_y + height), radius=4, fill=(*ink, 180))

    image.save(OUT / f"{slug}.png", "PNG")


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    for show in SHOWS:
        draw_cover(*show)
    print(f"wrote {len(SHOWS)} covers to {OUT}")


if __name__ == "__main__":
    main()
