#!/usr/bin/env python3
"""Composite Podavio screenshots into README showcase cards."""

from __future__ import annotations

import os
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parents[2]
REAL = Path(os.environ.get("PODAVIO_REAL_SCREENSHOTS", "/cursor/stores/bot/real-screenshots"))
RAW = Path("/tmp/podavio-raw")
OUT = ROOT / "assets" / "screenshots"

FONT_BOLD = "/usr/share/fonts/truetype/macos/Inter-Bold.ttf"
FONT_MED = "/usr/share/fonts/truetype/macos/Inter-Medium.ttf"
FONT_REG = "/usr/share/fonts/truetype/macos/Inter-Regular.ttf"

GRAD_TOP = (247, 251, 248)
GRAD_MID = (191, 227, 206)
GRAD_BOT = (158, 212, 182)
HEADLINE = (27, 94, 64)
SUBTITLE = (46, 90, 70)

MOBILE = [
    (
        "01-home.png",
        "01-home.png",
        "Pick up where you left off",
        "Continue listening, latest episodes, and favorites",
    ),
    (
        "02-player.png",
        "02-player.png",
        "Immersive player",
        "Artwork-tinted player with speed, chapters, and effects",
    ),
    (
        "03-subscriptions.png",
        "03-subscriptions.png",
        "All your podcasts",
        "Filter subscriptions and automatic downloads",
    ),
    (
        "04-podcast.png",
        "04-podcast.png",
        "Every episode at a glance",
        "Track progress, downloads, and playback status",
    ),
    (
        "05-ad-skip.png",
        "05-ad-skip.png",
        "Skip ads on the waveform",
        "Mark an ad once on a downloaded episode",
    ),
    (
        "06-analysis.png",
        "06-analysis.png",
        "Automatic matching",
        "Find marked ads and jingles across downloads",
    ),
    (
        "07-library.png",
        "07-library.png",
        "Your offline library",
        "Favorites, downloads, playlists, and recent plays",
    ),
    (
        "08-stats.png",
        "08-stats.png",
        "Listening statistics",
        "Track listening time, streaks, and yearly activity",
    ),
    (
        "09-explore.png",
        "09-explore.png",
        "Discover podcasts",
        "Browse charts by category or add any RSS feed",
    ),
    (
        "10-episode.png",
        "10-episode.png",
        "Episode notes and actions",
        "Stream, download, queue, or read show notes",
    ),
    (
        "11-eco-mode.png",
        "11-eco-mode.png",
        "Built-in eco mode",
        "Pure black theme with fewer network requests",
    ),
    (
        "12-downloads.png",
        "12-downloads.png",
        "Offline downloads",
        "Listen anywhere without an internet connection",
    ),
]


def font(path: str, size: int) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(path, size)


def gradient(size: tuple[int, int]) -> Image.Image:
    width, height = size
    image = Image.new("RGB", size, GRAD_TOP)
    pixels = image.load()
    for y in range(height):
        for x in range(width):
            t = (x / max(width - 1, 1) * 0.35) + (y / max(height - 1, 1) * 0.65)
            if t < 0.55:
                u = t / 0.55
                color = tuple(
                    int(GRAD_TOP[i] + (GRAD_MID[i] - GRAD_TOP[i]) * u) for i in range(3)
                )
            else:
                u = (t - 0.55) / 0.45
                color = tuple(
                    int(GRAD_MID[i] + (GRAD_BOT[i] - GRAD_MID[i]) * u) for i in range(3)
                )
            pixels[x, y] = color
    return image


def wrap(draw: ImageDraw.ImageDraw, text: str, face: ImageFont.FreeTypeFont, width: int) -> list[str]:
    words = text.split()
    lines: list[str] = []
    current = ""
    for word in words:
        trial = word if not current else f"{current} {word}"
        if draw.textlength(trial, font=face) <= width:
            current = trial
        else:
            if current:
                lines.append(current)
            current = word
    if current:
        lines.append(current)
    return lines


def draw_centered_lines(
    draw: ImageDraw.ImageDraw,
    lines: list[str],
    face: ImageFont.FreeTypeFont,
    y: int,
    fill: tuple[int, int, int],
    canvas_width: int,
    leading: int,
) -> int:
    for line in lines:
        text_width = draw.textlength(line, font=face)
        draw.text(((canvas_width - text_width) / 2, y), line, font=face, fill=fill)
        y += leading
    return y


def rounded_mask(size: tuple[int, int], radius: int) -> Image.Image:
    mask = Image.new("L", size, 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, size[0] - 1, size[1] - 1), radius=radius, fill=255)
    return mask


def phone_bezel(screen: Image.Image) -> Image.Image:
    screen = screen.convert("RGBA")
    sw, sh = screen.size
    bezel = 18
    radius = 78
    frame_w, frame_h = sw + bezel * 2, sh + bezel * 2
    frame = Image.new("RGBA", (frame_w, frame_h), (0, 0, 0, 0))
    draw = ImageDraw.Draw(frame)
    draw.rounded_rectangle((0, 0, frame_w - 1, frame_h - 1), radius=radius, fill=(18, 20, 22, 255))
    draw.rounded_rectangle(
        (5, 5, frame_w - 6, frame_h - 6),
        radius=radius - 4,
        outline=(48, 52, 56, 255),
        width=2,
    )
    inner = Image.new("RGBA", (sw, sh), (0, 0, 0, 0))
    inner.paste(screen, (0, 0))
    inner.putalpha(rounded_mask((sw, sh), 28))
    frame.paste(inner, (bezel, bezel), inner)
    return frame


def shadow(image: Image.Image, blur: int = 28, offset: tuple[int, int] = (0, 18), opacity: int = 90) -> Image.Image:
    canvas = Image.new("RGBA", (image.width + blur * 4, image.height + blur * 4), (0, 0, 0, 0))
    shade = Image.new("RGBA", image.size, (20, 40, 30, opacity))
    shade.putalpha(image.split()[-1].point(lambda a: int(a * opacity / 255)))
    canvas.paste(shade, (blur * 2 + offset[0], blur * 2 + offset[1]), shade)
    canvas = canvas.filter(ImageFilter.GaussianBlur(blur))
    canvas.paste(image, (blur * 2, blur * 2), image)
    return canvas


def compose_mobile(source: Path, out_name: str, headline: str, subtitle: str) -> None:
    canvas_w, canvas_h = 607, 1080
    canvas = gradient((canvas_w, canvas_h)).convert("RGBA")
    draw = ImageDraw.Draw(canvas)

    title_face = font(FONT_BOLD, 36)
    sub_face = font(FONT_REG, 20)
    y = 36
    y = draw_centered_lines(
        draw,
        wrap(draw, headline, title_face, canvas_w - 48),
        title_face,
        y,
        HEADLINE,
        canvas_w,
        42,
    )
    y += 4
    text_bottom = draw_centered_lines(
        draw,
        wrap(draw, subtitle, sub_face, canvas_w - 56),
        sub_face,
        y,
        SUBTITLE,
        canvas_w,
        26,
    )

    # Real phone captures already include the Android status bar.
    screen = Image.open(source).convert("RGBA")
    # Keep the whole phone on the card so bottom controls stay readable.
    target_h = 800
    scale = target_h / screen.height
    screen = screen.resize((int(screen.width * scale), target_h), Image.Resampling.LANCZOS)
    framed = shadow(phone_bezel(screen), blur=22, offset=(0, 14), opacity=80)
    x = (canvas_w - framed.width) // 2
    y_phone = canvas_h - framed.height - 12
    min_top = max(128, text_bottom + 12)
    if y_phone < min_top:
        y_phone = min_top
    canvas.alpha_composite(framed, (x, y_phone))
    canvas.convert("RGB").save(OUT / out_name, "PNG", optimize=True)


def compose_desktop() -> None:
    canvas_w, canvas_h = 1920, 1080
    canvas = gradient((canvas_w, canvas_h)).convert("RGBA")
    draw = ImageDraw.Draw(canvas)
    title_face = font(FONT_BOLD, 64)
    sub_face = font(FONT_REG, 28)
    draw_centered_lines(draw, ["Desktop app"], title_face, 48, HEADLINE, canvas_w, 72)
    draw_centered_lines(
        draw,
        ["Available for Windows and Linux"],
        sub_face,
        124,
        SUBTITLE,
        canvas_w,
        36,
    )

    screen = Image.open(RAW / "desktop.png").convert("RGBA")
    # Leave the headline fully visible above the window.
    top_reserve = 188
    bottom_margin = 28
    bar_h = 44
    max_win_h = canvas_h - top_reserve - bottom_margin - bar_h
    max_win_w = 1680
    scale = min(max_win_w / screen.width, max_win_h / screen.height)
    win_w = int(screen.width * scale)
    win_h = int(screen.height * scale)
    screen = screen.resize((win_w, win_h), Image.Resampling.LANCZOS)

    radius = 18
    window = Image.new("RGBA", (win_w, win_h + bar_h), (0, 0, 0, 0))
    wdraw = ImageDraw.Draw(window)
    wdraw.rounded_rectangle((0, 0, win_w - 1, win_h + bar_h - 1), radius=radius, fill=(28, 30, 32, 255))
    wdraw.rectangle((0, bar_h - radius, win_w, bar_h), fill=(28, 30, 32, 255))
    for i, color in enumerate(((255, 95, 87), (255, 189, 46), (40, 200, 64))):
        cx = 22 + i * 22
        wdraw.ellipse((cx, 14, cx + 14, 28), fill=color)
    title = "Podavio"
    title_face_bar = font(FONT_MED, 18)
    tw = wdraw.textlength(title, font=title_face_bar)
    wdraw.text(((win_w - tw) / 2, 12), title, font=title_face_bar, fill=(220, 224, 222, 255))

    body = Image.new("RGBA", (win_w, win_h), (0, 0, 0, 0))
    body.paste(screen, (0, 0))
    mask = Image.new("L", (win_w, win_h + bar_h), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, win_w - 1, win_h + bar_h - 1), radius=radius, fill=255)
    window.paste(body, (0, bar_h))
    window.putalpha(mask)

    framed = shadow(window, blur=30, offset=(0, 18), opacity=100)
    x = (canvas_w - framed.width) // 2
    y = canvas_h - framed.height + 24
    if y < top_reserve - 40:
        y = top_reserve - 40
    canvas.alpha_composite(framed, (x, y))
    canvas.convert("RGB").save(OUT / "13-desktop.png", "PNG", optimize=True)


def main() -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    desktop_card = OUT / "13-desktop.png"
    previous_desktop = OUT / "05-desktop.png"
    kept_desktop = None
    if desktop_card.exists():
        kept_desktop = Image.open(desktop_card).copy()
    elif previous_desktop.exists():
        kept_desktop = Image.open(previous_desktop).copy()
    for stale in OUT.glob("*.png"):
        stale.unlink()
    for source_name, out_name, headline, subtitle in MOBILE:
        compose_mobile(REAL / source_name, out_name, headline, subtitle)
    if kept_desktop is not None:
        kept_desktop.save(OUT / "13-desktop.png", "PNG", optimize=True)
    elif (RAW / "desktop.png").exists():
        compose_desktop()
    print(f"wrote cards to {OUT}")


if __name__ == "__main__":
    main()
