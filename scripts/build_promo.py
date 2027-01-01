#!/usr/bin/env python3
"""Generate the 30s Swiss-Rail Dispatch promo video and looping preview GIF for acts_at_capacity.

Outputs:
  - docs/promo/demo.mp4    (1920x1080, 30 fps, 30.0s, H.264 yuv420p, +faststart)
  - docs/promo/preview.gif (960px wide, 2-pass palettegen/paletteuse, < 3.5 MB)
"""

from __future__ import annotations

import argparse
import math
import os
import random
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Dict, List, Optional, Tuple

from PIL import Image, ImageDraw, ImageFont

# ---------------------------------------------------------------------------
# Brand Palette — Industrial Precision / Swiss-Rail Dispatch Control
# ---------------------------------------------------------------------------
BG = (13, 17, 23)              # #0D1117 Obsidian Slate
SURFACE = (22, 27, 34)         # #161B22 Elevated Panel
SURFACE_ALT = (28, 33, 42)     # Slightly lifted inner row
RECESSED = (10, 13, 18)        # Deep terminal / clock housing
BORDER = (33, 38, 45)          # #21262D Structural Hairline
BORDER_LIGHT = (48, 54, 61)    # #30363D Highlight Hairline

IVORY = (246, 244, 239)        # #F6F4EF Bone Ivory
STEEL = (139, 148, 158)        # #8B949E Cool Steel
STEEL_DIM = (88, 96, 105)      # Subtle helper text

AMBER = (245, 158, 11)         # #F59E0B Signal Amber
AMBER_BG = (48, 33, 12)        # Soft Amber tint
EMERALD = (16, 185, 129)       # #10B981 Emerald Open
EMERALD_BG = (12, 42, 33)      # Soft Emerald tint
CRIMSON = (225, 29, 72)        # #E11D48 Crimson Locked
CRIMSON_BG = (52, 16, 26)      # Soft Crimson tint

WIDTH = 1920
HEIGHT = 1080
FPS = 30
DURATION = 30.0
TOTAL_FRAMES = int(FPS * DURATION)  # 900 frames

REPO_ROOT = Path(__file__).resolve().parent.parent
OUT_DIR = REPO_ROOT / "docs" / "promo"
MP4_PATH = OUT_DIR / "demo.mp4"
GIF_PATH = OUT_DIR / "preview.gif"

# ---------------------------------------------------------------------------
# Easing & Color Helpers
# ---------------------------------------------------------------------------
def clamp(v: float, lo: float = 0.0, hi: float = 1.0) -> float:
    return max(lo, min(hi, v))


def ease_out_cubic(t: float) -> float:
    t = clamp(t)
    return 1.0 - (1.0 - t) ** 3


def ease_in_out_cubic(t: float) -> float:
    t = clamp(t)
    return 4.0 * t * t * t if t < 0.5 else 1.0 - (-2.0 * t + 2.0) ** 3 / 2.0


def ease_out_back(t: float, s: float = 1.45) -> float:
    t = clamp(t)
    c3 = s + 1.0
    return 1.0 + c3 * (t - 1.0) ** 3 + s * (t - 1.0) ** 2


def lerp(a: float, b: float, t: float) -> float:
    return a + (b - a) * t


def lerp_rgb(c1: Tuple[int, int, int], c2: Tuple[int, int, int], t: float) -> Tuple[int, int, int]:
    t = clamp(t)
    return (
        int(round(c1[0] + (c2[0] - c1[0]) * t)),
        int(round(c1[1] + (c2[1] - c1[1]) * t)),
        int(round(c1[2] + (c2[2] - c1[2]) * t)),
    )


def rgba(c: Tuple[int, int, int], a: float) -> Tuple[int, int, int, int]:
    return (c[0], c[1], c[2], int(clamp(a) * 255))


# ---------------------------------------------------------------------------
# Dynamic Font Loader (macOS system fonts with crisp weights & fallbacks)
# ---------------------------------------------------------------------------
class FontBank:
    def __init__(self) -> None:
        self.sans_candidates = [
            "/System/Library/Fonts/SFNS.ttf",
            "/System/Library/Fonts/HelveticaNeue.ttc",
            "/System/Library/Fonts/Helvetica.ttc",
            "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
            "/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
        ]
        self.mono_candidates = [
            "/System/Library/Fonts/SFNSMono.ttf",
            "/System/Library/Fonts/Menlo.ttc",
            "/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
            "/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf",
        ]
        self.sans_path = next((p for p in self.sans_candidates if os.path.exists(p)), None)
        self.mono_path = next((p for p in self.mono_candidates if os.path.exists(p)), None)
        self._cache: Dict[Tuple[str, int, str], ImageFont.FreeTypeFont] = {}

    def _load(self, family: str, size: int, weight: str) -> ImageFont.FreeTypeFont:
        key = (family, size, weight)
        if key in self._cache:
            return self._cache[key]

        path = self.sans_path if family == "sans" else self.mono_path
        font: Optional[ImageFont.FreeTypeFont] = None
        if path:
            try:
                if path.endswith("SFNS.ttf"):
                    font = ImageFont.truetype(path, size)
                    wmap = {
                        "light": 300,
                        "regular": 400,
                        "medium": 500,
                        "semibold": 600,
                        "bold": 700,
                        "heavy": 800,
                    }
                    font.set_variation_by_axes([100, min(96, max(17, size)), 400, wmap.get(weight, 400)])
                elif path.endswith("SFNSMono.ttf"):
                    font = ImageFont.truetype(path, size)
                    wmap = {
                        "light": 300,
                        "regular": 400,
                        "medium": 500,
                        "semibold": 600,
                        "bold": 700,
                        "heavy": 800,
                    }
                    font.set_variation_by_axes([294, wmap.get(weight, 400)])
                elif path.endswith("HelveticaNeue.ttc"):
                    imap = {"light": 7, "regular": 0, "medium": 10, "semibold": 10, "bold": 1, "heavy": 1}
                    font = ImageFont.truetype(path, size, index=imap.get(weight, 0))
                elif path.endswith("Menlo.ttc"):
                    imap = {"regular": 0, "medium": 0, "semibold": 1, "bold": 1, "heavy": 1}
                    font = ImageFont.truetype(path, size, index=imap.get(weight, 0))
                else:
                    font = ImageFont.truetype(path, size)
            except Exception:
                font = None

        if font is None:
            font = ImageFont.load_default()
        self._cache[key] = font
        return font

    def sans(self, size: int, weight: str = "regular") -> ImageFont.FreeTypeFont:
        return self._load("sans", size, weight)

    def mono(self, size: int, weight: str = "regular") -> ImageFont.FreeTypeFont:
        return self._load("mono", size, weight)


FONTS = FontBank()


def text_size(draw: ImageDraw.ImageDraw, text: str, font: ImageFont.FreeTypeFont) -> Tuple[int, int]:
    bbox = draw.textbbox((0, 0), text, font=font)
    return bbox[2] - bbox[0], bbox[3] - bbox[1]


def draw_centered_text(
    draw: ImageDraw.ImageDraw,
    cx: float,
    cy: float,
    text: str,
    font: ImageFont.FreeTypeFont,
    fill: Tuple[int, int, int, int] | Tuple[int, int, int],
) -> None:
    bbox = draw.textbbox((0, 0), text, font=font)
    w = bbox[2] - bbox[0]
    h = bbox[3] - bbox[1]
    draw.text((cx - w / 2 - bbox[0], cy - h / 2 - bbox[1]), text, font=font, fill=fill)


def draw_text_xy(
    draw: ImageDraw.ImageDraw,
    x: float,
    y: float,
    text: str,
    font: ImageFont.FreeTypeFont,
    fill: Tuple[int, int, int, int] | Tuple[int, int, int],
    anchor: str = "lt",
) -> None:
    draw.text((x, y), text, font=font, fill=fill, anchor=anchor)


def measure_pill(
    draw: ImageDraw.ImageDraw,
    text: str,
    font: ImageFont.FreeTypeFont,
    pad_x: int = 16,
    pad_y: int = 8,
    has_dot: bool = False,
) -> Tuple[int, int]:
    tw, th = text_size(draw, text, font)
    dot_space = 18 if has_dot else 0
    return tw + pad_x * 2 + dot_space, th + pad_y * 2


def draw_pill(
    draw: ImageDraw.ImageDraw,
    anchor_x: float,
    cy: float,
    text: str,
    font: ImageFont.FreeTypeFont,
    bg: Tuple[int, int, int, int],
    border: Tuple[int, int, int, int],
    fg: Tuple[int, int, int, int],
    pad_x: int = 16,
    pad_y: int = 8,
    dot_color: Optional[Tuple[int, int, int, int]] = None,
    align: str = "center",
) -> Tuple[int, int, int, int]:
    """Draw a rounded status pill with optional leading dot and crisp left/center/right alignment."""
    pw, ph = measure_pill(draw, text, font, pad_x=pad_x, pad_y=pad_y, has_dot=(dot_color is not None))
    if align == "right":
        x0 = int(anchor_x - pw)
    elif align == "left":
        x0 = int(anchor_x)
    else:
        x0 = int(anchor_x - pw / 2)
    y0 = int(cy - ph / 2)
    x1 = x0 + pw
    y1 = y0 + ph
    r = int(ph / 2)

    draw.rounded_rectangle([x0, y0, x1, y1], radius=r, fill=bg, outline=border, width=2)
    if dot_color is not None:
        dx = x0 + pad_x + 4
        draw.ellipse([dx - 5, cy - 5, dx + 5, cy + 5], fill=dot_color)
        draw_text_xy(draw, dx + 13, cy, text, font, fg, anchor="lm")
    else:
        draw_centered_text(draw, (x0 + x1) / 2.0, cy, text, font, fg)
    return (x0, y0, x1, y1)


# ---------------------------------------------------------------------------
# Pre-rendered Static Assets (Background Grid & Supersampled Emblem)
# ---------------------------------------------------------------------------
def build_background() -> Image.Image:
    base = Image.new("RGBA", (WIDTH, HEIGHT), rgba(BG, 1.0))
    d = ImageDraw.Draw(base, "RGBA")

    # Subtle Swiss-rail blueprint dot matrix
    spacing = 48
    for y in range(24, HEIGHT, spacing):
        for x in range(24, WIDTH, spacing):
            d.ellipse([x - 1, y - 1, x + 1, y + 1], fill=(44, 52, 64, 125))

    # Very soft corner hairline ticks (technical drafting sheet feel)
    tick = 18
    c = (72, 82, 96, 125)
    for (cx, cy, sx, sy) in [
        (24, 24, 1, 1),
        (WIDTH - 24, 24, -1, 1),
        (24, HEIGHT - 24, 1, -1),
        (WIDTH - 24, HEIGHT - 24, -1, -1),
    ]:
        d.line([(cx, cy), (cx + sx * tick, cy)], fill=c, width=1)
        d.line([(cx, cy), (cx, cy + sy * tick)], fill=c, width=1)

    return base.convert("RGB")


def build_glow(color: Tuple[int, int, int], radius: int, peak_alpha: int) -> Image.Image:
    size = radius * 2
    img = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    d = ImageDraw.Draw(img, "RGBA")
    # Smooth radial alpha falloff using thin concentric translucent rings
    steps = 40
    for i in range(steps):
        frac = 1.0 - (i / steps)
        r = int(radius * frac)
        alpha = max(1, int(peak_alpha * (frac ** 2.4) / 14.0))
        if r > 0:
            d.ellipse([radius - r, radius - r, radius + r, radius + r], fill=(color[0], color[1], color[2], min(40, alpha)))
    return img


def paste_glow(canvas: Image.Image, glow: Image.Image, cx: int, cy: int, scale: float = 1.0) -> None:
    if scale <= 0.01:
        return
    if abs(scale - 1.0) > 0.02:
        g = glow.copy()
        r, gr, b, a = g.split()
        a = a.point(lambda p: int(p * clamp(scale)))
        g = Image.merge("RGBA", (r, gr, b, a))
    else:
        g = glow
    canvas.alpha_composite(g, (cx - g.width // 2, cy - g.height // 2))


def make_emblem(size: int, slot_states: Optional[List[Tuple[int, int, int]]] = None) -> Image.Image:
    """Render a supersampled 4x Swiss-Rail 3x3 slot-grid emblem."""
    ss = 4
    s = size * ss
    img = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    d = ImageDraw.Draw(img, "RGBA")

    pad = int(s * 0.05)
    outer_r = int(s * 0.21)
    d.rounded_rectangle(
        [pad, pad, s - pad, s - pad],
        radius=outer_r,
        fill=(22, 27, 34, 255),
        outline=(54, 62, 74, 255),
        width=max(2, int(s * 0.028)),
    )

    in_pad = int(s * 0.16)
    gap = int(s * 0.055)
    grid_span = s - in_pad * 2
    cell = (grid_span - gap * 2) / 3.0
    cell_r = max(2, int(cell * 0.26))

    default_states = [
        EMERALD, EMERALD, EMERALD,
        EMERALD, EMERALD, AMBER,
        IVORY,   IVORY,   (44, 52, 64),
    ]
    colors = slot_states if slot_states is not None else default_states

    idx = 0
    for row in range(3):
        for col in range(3):
            x0 = in_pad + col * (cell + gap)
            y0 = in_pad + row * (cell + gap)
            x1 = x0 + cell
            y1 = y0 + cell
            c = colors[idx]
            d.rounded_rectangle([x0, y0, x1, y1], radius=cell_r, fill=(c[0], c[1], c[2], 255))
            if sum(c) > 220:
                hi_h = max(2, int(cell * 0.14))
                d.rounded_rectangle(
                    [x0 + cell * 0.18, y0 + cell * 0.14, x1 - cell * 0.18, y0 + cell * 0.14 + hi_h],
                    radius=max(1, hi_h // 2),
                    fill=(255, 255, 255, 65),
                )
            idx += 1

    return img.resize((size, size), Image.Resampling.LANCZOS)


def draw_check_circle(
    draw: ImageDraw.ImageDraw,
    cx: float,
    cy: float,
    r: float,
    bg: Tuple[int, int, int, int],
    fg: Tuple[int, int, int, int],
) -> None:
    draw.ellipse([cx - r, cy - r, cx + r, cy + r], fill=bg)
    pts = [
        (cx - r * 0.42, cy + r * 0.02),
        (cx - r * 0.12, cy + r * 0.34),
        (cx + r * 0.46, cy - r * 0.32),
    ]
    draw.line(pts, fill=fg, width=max(2, int(r * 0.22)), joint="curve")


def draw_lock_icon(draw: ImageDraw.ImageDraw, cx: float, cy: float, size: float, color: Tuple[int, int, int, int]) -> None:
    bw = size * 0.72
    bh = size * 0.54
    bx0 = cx - bw / 2
    by0 = cy - bh * 0.15
    bx1 = cx + bw / 2
    by1 = by0 + bh
    draw.rounded_rectangle([bx0, by0, bx1, by1], radius=max(2, int(size * 0.12)), fill=color)
    sw = bw * 0.56
    sh = size * 0.48
    draw.arc(
        [cx - sw / 2, by0 - sh * 0.65, cx + sw / 2, by0 + sh * 0.45],
        start=180,
        end=360,
        fill=color,
        width=max(2, int(size * 0.13)),
    )


def draw_cursor(draw: ImageDraw.ImageDraw, x: float, y: float, pressing: bool = False) -> None:
    s = 0.90 if pressing else 1.0
    pts = [
        (x, y),
        (x, y + 28 * s),
        (x + 7.5 * s, y + 21.5 * s),
        (x + 13 * s, y + 32 * s),
        (x + 17.5 * s, y + 29.5 * s),
        (x + 12 * s, y + 19.5 * s),
        (x + 21.5 * s, y + 19.5 * s),
    ]
    shadow = [(px + 2, py + 3) for px, py in pts]
    draw.polygon(shadow, fill=(0, 0, 0, 140))
    draw.polygon(pts, fill=(246, 244, 239, 255), outline=(13, 17, 23, 255), width=2)


# ---------------------------------------------------------------------------
# Cached Static Assets
# ---------------------------------------------------------------------------
BASE_BG = build_background()
GLOW_EMERALD = build_glow(EMERALD, 360, 110)
GLOW_AMBER = build_glow(AMBER, 340, 100)
GLOW_CRIMSON = build_glow(CRIMSON, 320, 95)
EMBLEM_28 = make_emblem(28)
EMBLEM_118 = make_emblem(118)
EMBLEM_132 = make_emblem(132)

# Deterministic race sequence for Scene 2 (exactly 5 winners, 45 rejected)
RACE_WINNERS = [6, 13, 22, 35, 43]  # 0-indexed -> T07, T14, T23, T36, T44
RNG = random.Random(202705)
THREAD_HIT_TIMES: List[float] = []
for _i in range(50):
    if _i in RACE_WINNERS:
        pos = RACE_WINNERS.index(_i)
        THREAD_HIT_TIMES.append(6.15 + pos * 0.42 + RNG.uniform(-0.04, 0.04))
    else:
        THREAD_HIT_TIMES.append(6.30 + RNG.uniform(0.0, 2.85))
THREAD_FLIGHT_DUR: List[float] = [RNG.uniform(0.42, 0.62) for _ in range(50)]
WINNER_SLOT_MAP = {thread_idx: slot_idx for slot_idx, thread_idx in enumerate(RACE_WINNERS)}

# ---------------------------------------------------------------------------
# Persistent Dispatch Chrome (Header + Bottom Progress Rail)
# ---------------------------------------------------------------------------
def draw_chrome(canvas: Image.Image, t: float, scene_label: str, minimal: bool = False) -> None:
    d = ImageDraw.Draw(canvas, "RGBA")

    # Bottom continuous Swiss-rail progress bar
    rail_y = HEIGHT - 5
    d.rectangle([0, rail_y, WIDTH, HEIGHT], fill=(24, 29, 38, 255))
    prog_w = int(WIDTH * clamp(t / DURATION))
    rail_color = EMERALD if t < 13.0 or t >= 27.0 else (AMBER if t < 21.0 else EMERALD)
    d.rectangle([0, rail_y, prog_w, HEIGHT], fill=rgba(rail_color, 0.95))

    # Segment notches at scene boundaries
    for b_t in (5.0, 13.0, 21.0, 27.0):
        nx = int(WIDTH * (b_t / DURATION))
        d.rectangle([nx - 1, rail_y - 2, nx + 1, HEIGHT], fill=rgba(IVORY, 0.45))

    if minimal:
        draw_text_xy(d, 56, 36, "SWISS-RAIL DISPATCH", FONTS.mono(14, "medium"), rgba(STEEL, 0.60), anchor="lm")
        draw_text_xy(d, WIDTH - 56, 36, f"00:{int(t):02d}:{int((t % 1) * FPS):02d}", FONTS.mono(14, "medium"), rgba(STEEL, 0.60), anchor="rm")
        return

    # Header bar
    hdr_h = 66
    d.rectangle([0, 0, WIDTH, hdr_h], fill=(13, 17, 23, 225))
    d.line([(0, hdr_h), (WIDTH, hdr_h)], fill=(38, 45, 56, 255), width=1)

    canvas.alpha_composite(EMBLEM_28, (54, (hdr_h - 28) // 2))
    draw_text_xy(d, 94, hdr_h // 2, "acts_at_capacity", FONTS.mono(19, "semibold"), rgba(IVORY, 0.96), anchor="lm")
    d.line([(304, 21), (304, hdr_h - 21)], fill=(48, 54, 61, 255), width=1)
    draw_text_xy(d, 322, hdr_h // 2, scene_label, FONTS.mono(15, "medium"), rgba(AMBER if "CUTOFF" in scene_label else STEEL, 0.95), anchor="lm")

    # Right telemetry — cleanly spaced with divider (zero overlap)
    tc = f"{int(t):02d}.{int((t % 1) * 100):02d}s / 30.00s"
    draw_text_xy(d, WIDTH - 54, hdr_h // 2, tc, FONTS.mono(14, "regular"), rgba(STEEL_DIM, 0.95), anchor="rm")
    d.line([(WIDTH - 212, 22), (WIDTH - 212, hdr_h - 22)], fill=(48, 54, 61, 255), width=1)
    pulse = 0.60 + 0.40 * math.sin(t * 5.0)
    draw_text_xy(d, WIDTH - 232, hdr_h // 2, "SYS: NOMINAL", FONTS.mono(14, "medium"), rgba(STEEL, 0.90), anchor="rm")
    d.ellipse([WIDTH - 362, hdr_h // 2 - 4, WIDTH - 354, hdr_h // 2 + 4], fill=rgba(EMERALD, pulse))


# ---------------------------------------------------------------------------
# Scene 1 (0–5s): Brand Reveal & 2-Command Install
# ---------------------------------------------------------------------------
def render_scene_1(t: float) -> Image.Image:
    canvas = BASE_BG.convert("RGBA")

    glow_in = ease_out_cubic(t / 0.9)
    paste_glow(canvas, GLOW_EMERALD, WIDTH // 2 - 220, 310, scale=0.85 * glow_in)
    paste_glow(canvas, GLOW_AMBER, WIDTH // 2 + 300, 420, scale=0.40 * glow_in)

    d = ImageDraw.Draw(canvas, "RGBA")

    lift_p = ease_in_out_cubic((t - 0.95) / 0.65)
    lockup_cy = lerp(475, 255, lift_p)
    lockup_alpha = ease_out_cubic(t / 0.55)

    wm_font = FONTS.sans(84, "bold")
    wm_text = "acts_at_capacity"
    wm_w, _ = text_size(d, wm_text, wm_font)
    emblem_size = 118
    gap = 34
    total_w = emblem_size + gap + wm_w
    start_x = (WIDTH - total_w) / 2.0

    emb_p = ease_out_back(t / 0.55, s=1.2)
    cur_emb_sz = max(12, int(emblem_size * clamp(emb_p, 0.2, 1.15)))
    emb_img = EMBLEM_118 if cur_emb_sz == 118 else make_emblem(cur_emb_sz)
    emb_cx = start_x + emblem_size / 2.0
    canvas.alpha_composite(emb_img, (int(emb_cx - emb_img.width / 2), int(lockup_cy - emb_img.height / 2)))

    wm_x = start_x + emblem_size + gap
    wm_dy = (1.0 - ease_out_cubic((t - 0.08) / 0.55)) * 18
    draw_text_xy(d, wm_x, lockup_cy - 6 + wm_dy, wm_text, wm_font, rgba(IVORY, lockup_alpha), anchor="lm")

    tag_p = ease_out_cubic((t - 0.28) / 0.55)
    tagline = "Atomic capacity caps, calendars, cutoffs, and checkout holds for Rails — zero oversells."
    draw_centered_text(
        d,
        WIDTH / 2.0,
        lockup_cy + 94 + (1.0 - tag_p) * 14,
        tagline,
        FONTS.sans(25, "regular"),
        rgba(STEEL, tag_p),
    )

    # Terminal Window
    term_p = ease_out_cubic((t - 1.05) / 0.55)
    if term_p > 0.01:
        tw, th = 1220, 380
        tx0 = (WIDTH - tw) // 2
        ty0 = int(lerp(560, 445, term_p))
        tx1, ty1 = tx0 + tw, ty0 + th

        d.rounded_rectangle([tx0 + 8, ty0 + 16, tx1 + 8, ty1 + 16], radius=18, fill=(0, 0, 0, int(110 * term_p)))
        d.rounded_rectangle(
            [tx0, ty0, tx1, ty1],
            radius=16,
            fill=rgba(SURFACE, 0.96 * term_p),
            outline=rgba(BORDER_LIGHT, term_p),
            width=2,
        )
        d.rounded_rectangle([tx0, ty0, tx1, ty0 + 48], radius=16, fill=rgba((28, 33, 42), term_p))
        d.rectangle([tx0, ty0 + 30, tx1, ty0 + 48], fill=rgba((28, 33, 42), term_p))
        d.line([(tx0, ty0 + 48), (tx1, ty0 + 48)], fill=rgba(BORDER, term_p), width=1)

        for idx, dc in enumerate([(225, 29, 72), (245, 158, 11), (16, 185, 129)]):
            cx = tx0 + 28 + idx * 24
            d.ellipse([cx - 6, ty0 + 18, cx + 6, ty0 + 30], fill=rgba(dc, 0.85 * term_p))
        draw_centered_text(
            d,
            WIDTH / 2.0,
            ty0 + 24,
            "~/fulfillment_app  —  zsh  —  2 commands to atomic capacity",
            FONTS.mono(15, "medium"),
            rgba(STEEL, term_p),
        )

        cmd1 = "bundle add acts_at_capacity"
        cmd2 = "bin/rails g acts_at_capacity:install && bin/rails db:migrate"

        c1_count = int(clamp((t - 1.40) / 0.65) * len(cmd1))
        c2_count = int(clamp((t - 2.38) / 0.95) * len(cmd2))
        show_out1 = t >= 2.15
        show_out2 = t >= 3.45

        f_mono = FONTS.mono(25, "medium")
        f_out = FONTS.mono(19, "regular")

        lx = tx0 + 42
        y1 = ty0 + 96
        draw_text_xy(d, lx, y1, "$", f_mono, rgba(EMERALD, term_p), anchor="lm")
        typed1 = cmd1[:c1_count]
        draw_text_xy(d, lx + 28, y1, typed1, f_mono, rgba(IVORY, term_p), anchor="lm")

        blink = (int(t * 4) % 2) == 0
        if 1.35 <= t < 2.28 and blink:
            cw, _ = text_size(d, typed1, f_mono)
            d.rectangle([lx + 32 + cw, y1 - 14, lx + 46 + cw, y1 + 14], fill=rgba(AMBER, 0.95))

        if show_out1:
            o1_p = ease_out_cubic((t - 2.15) / 0.20)
            draw_text_xy(
                d,
                lx + 28,
                y1 + 42,
                "→ Fetching gem metadata... Installed acts_at_capacity (0-dep core)",
                f_out,
                rgba(STEEL, o1_p),
                anchor="lm",
            )

        if t >= 2.32:
            y2 = y1 + 106
            draw_text_xy(d, lx, y2, "$", f_mono, rgba(EMERALD, term_p), anchor="lm")
            typed2 = cmd2[:c2_count]
            draw_text_xy(d, lx + 28, y2, typed2, f_mono, rgba(IVORY, term_p), anchor="lm")
            if t < 3.45 or (t >= 3.65 and blink):
                if t < 3.45:
                    cw2, _ = text_size(d, typed2, f_mono)
                    d.rectangle([lx + 32 + cw2, y2 - 14, lx + 46 + cw2, y2 + 14], fill=rgba(AMBER, 0.95))

        if show_out2:
            o2_p = ease_out_cubic((t - 3.45) / 0.25)
            draw_text_xy(d, lx + 28, y1 + 152, "✓ create  config/initializers/acts_at_capacity.rb", f_out, rgba(EMERALD, o2_p), anchor="lm")
            draw_text_xy(d, lx + 28, y1 + 186, "✓ migrate 5 portable tables created (0.0412s) — ready for dispatch", f_out, rgba(EMERALD, o2_p), anchor="lm")

    # Feature Checkmark Badge Strip below terminal (dynamically spaced & centered)
    badges = [
        ("5 portable tables", EMERALD),
        ("PG / SQLite / MySQL", AMBER),
        ("0-dep core", EMERALD),
    ]
    f_badge = FONTS.mono(19, "semibold")
    bgap = 26
    widths = [text_size(d, label, f_badge)[0] + 66 for label, _ in badges]
    total_bw = sum(widths) + bgap * (len(badges) - 1)
    bx = (WIDTH - total_bw) / 2.0
    badge_y = 898
    for idx, (label, dot_c) in enumerate(badges):
        pw = widths[idx]
        bp = ease_out_cubic((t - (3.62 + idx * 0.14)) / 0.35)
        if bp > 0.01:
            dy = (1.0 - bp) * 14
            bg = rgba(EMERALD_BG if dot_c == EMERALD else AMBER_BG, 0.92 * bp)
            br = rgba(dot_c, 0.78 * bp)
            cx = bx + pw / 2.0
            cy = badge_y + dy
            d.rounded_rectangle([cx - pw / 2, cy - 24, cx + pw / 2, cy + 24], radius=24, fill=bg, outline=br, width=2)
            draw_check_circle(d, cx - pw / 2 + 25, cy, 11, rgba(dot_c, bp), rgba(BG, bp))
            draw_text_xy(d, cx - pw / 2 + 46, cy, label, f_badge, rgba(IVORY, bp), anchor="lm")
        bx += pw + bgap

    if t > 3.9:
        fp = ease_out_cubic((t - 3.9) / 0.4)
        draw_centered_text(
            d,
            WIDTH / 2.0,
            968,
            "Ruby 3.2+  ·  Rails 7.1+  ·  No Redis required  ·  SQL-native atomic locking",
            FONTS.mono(16, "regular"),
            rgba(STEEL_DIM, fp),
        )

    draw_chrome(canvas, t, "01 / INSTALL")
    return canvas


# ---------------------------------------------------------------------------
# Scene 2 (5–13s): Real 50-Thread PostgreSQL Race for 5 Slots
# ---------------------------------------------------------------------------
def render_scene_2(t: float) -> Image.Image:
    canvas = BASE_BG.convert("RGBA")

    paste_glow(canvas, GLOW_EMERALD, 1520, 480, scale=0.68)
    paste_glow(canvas, GLOW_CRIMSON, 420, 500, scale=0.32 * clamp((t - 6.5) / 1.8))

    d = ImageDraw.Draw(canvas, "RGBA")

    in_p = ease_out_cubic((t - 5.0) / 0.45)
    dy_h = (1.0 - in_p) * 14
    draw_text_xy(d, 76, 116 + dy_h, "VERIFIED PHASE 2 STRESS TEST  ·  ZERO OVERSELLS", FONTS.mono(16, "semibold"), rgba(AMBER, in_p), anchor="lm")
    draw_text_xy(d, 76, 158 + dy_h, "50 concurrent threads racing for 5 slots.", FONTS.sans(46, "bold"), rgba(IVORY, in_p), anchor="lm")
    draw_text_xy(d, WIDTH - 76, 158 + dy_h, "FulfillmentHub.claim_capacity!(date: today)", FONTS.mono(18, "medium"), rgba(STEEL, in_p), anchor="rm")

    # Left panel: 50 Incoming Threads (5 columns x 10 rows)
    lp_x0, lp_y0, lp_x1, lp_y1 = 76, 224, 792, 764
    d.rounded_rectangle([lp_x0, lp_y0, lp_x1, lp_y1], radius=16, fill=rgba(SURFACE, 0.96), outline=rgba(BORDER_LIGHT, 1.0), width=2)
    draw_text_xy(d, lp_x0 + 26, lp_y0 + 30, "INCOMING CHECKOUT THREADS (50)", FONTS.mono(15, "semibold"), rgba(STEEL, 0.95), anchor="lm")
    draw_text_xy(d, lp_x1 - 26, lp_y0 + 30, "BURST: T+0ms", FONTS.mono(14, "medium"), rgba(AMBER, 0.95), anchor="rm")
    d.line([(lp_x0, lp_y0 + 54), (lp_x1, lp_y0 + 54)], fill=rgba(BORDER, 1.0), width=1)

    grid_x0 = lp_x0 + 26
    grid_y0 = lp_y0 + 74
    cols, rows = 5, 10
    cell_w, cell_h = 124, 38
    gx, gy = 11, 7

    confirmed_count = 0
    rejected_count = 0
    slot_fill_time: Dict[int, float] = {}

    # Circuit traces & flying pulses
    gate_x = 1046
    gate_y0, gate_y1 = 248, 740
    for i in range(50):
        r = i // cols
        c = i % cols
        row_cy = grid_y0 + r * (cell_h + gy) + cell_h / 2.0
        target_y = (330 + WINNER_SLOT_MAP[i] * 86) if i in WINNER_SLOT_MAP else (gate_y0 + 36 + (r * 46))

        hit_t = THREAD_HIT_TIMES[i]
        flight = THREAD_FLIGHT_DUR[i]
        launch_t = hit_t - flight

        if c == cols - 1:
            d.line([(lp_x1 + 2, row_cy), (gate_x - 64, row_cy)], fill=(42, 50, 62, 175), width=2)

        if launch_t <= t <= hit_t + 0.12:
            fp = clamp((t - launch_t) / flight)
            px = lerp(lp_x1 + 4, gate_x - 64, ease_in_out_cubic(fp))
            py = lerp(row_cy, target_y, fp * 0.15)
            p_color = EMERALD if i in WINNER_SLOT_MAP else AMBER
            d.line([(max(lp_x1 + 4, px - 42), py), (px, py)], fill=rgba(p_color, 0.85), width=3)
            d.ellipse([px - 5, py - 5, px + 5, py + 5], fill=rgba(IVORY, 0.95))

    # 50 Thread pills
    f_t = FONTS.mono(14, "semibold")
    f_ts = FONTS.mono(11, "medium")
    for i in range(50):
        r = i // cols
        c = i % cols
        x0 = grid_x0 + c * (cell_w + gx)
        y0 = grid_y0 + r * (cell_h + gy)
        x1 = x0 + cell_w
        y1 = y0 + cell_h
        hit_t = THREAD_HIT_TIMES[i]
        is_winner = i in WINNER_SLOT_MAP

        if t >= hit_t:
            flash = clamp(1.0 - (t - hit_t) / 0.35)
            if is_winner:
                confirmed_count += 1
                slot_fill_time[WINNER_SLOT_MAP[i]] = hit_t
                fill = lerp_rgb(EMERALD_BG, EMERALD, flash * 0.45)
                bdr = EMERALD
                fg = IVORY
                tag = "OK"
                tag_c = EMERALD
            else:
                rejected_count += 1
                fill = lerp_rgb(CRIMSON_BG, CRIMSON, flash * 0.42)
                bdr = lerp_rgb((150, 28, 56), CRIMSON, flash * 0.7 + 0.3)
                fg = (242, 200, 210)
                tag = "ERR"
                tag_c = CRIMSON
        elif t >= hit_t - THREAD_FLIGHT_DUR[i]:
            fill = (38, 34, 24)
            bdr = AMBER
            fg = IVORY
            tag = "RUN"
            tag_c = AMBER
        else:
            fill = (26, 31, 40)
            bdr = (48, 56, 68)
            fg = STEEL
            tag = "RDY"
            tag_c = STEEL_DIM

        d.rounded_rectangle([x0, y0, x1, y1], radius=7, fill=rgba(fill, 1.0), outline=rgba(bdr, 1.0), width=1 if t < hit_t else 2)
        draw_text_xy(d, x0 + 12, (y0 + y1) / 2, f"T{i + 1:02d}", f_t, rgba(fg, 1.0), anchor="lm")
        draw_text_xy(d, x1 - 11, (y0 + y1) / 2, tag, f_ts, rgba(tag_c, 1.0), anchor="rm")

    # Center Vertical Atomic Lock Gate
    gate_w = 128
    gx0 = gate_x - gate_w // 2
    gx1 = gate_x + gate_w // 2
    active_lock = 5.8 <= t <= 9.6
    gate_bdr = EMERALD if confirmed_count == 5 and t > 9.4 else (AMBER if active_lock else BORDER_LIGHT)
    d.rounded_rectangle([gx0, gate_y0, gx1, gate_y1], radius=18, fill=rgba(RECESSED, 0.96), outline=rgba(gate_bdr, 0.92), width=3)

    for bi in range(14):
        by = gate_y0 + 78 + bi * 26
        wave = 0.5 + 0.5 * math.sin(t * 9.0 - bi * 0.65)
        bc = AMBER if active_lock else (EMERALD if t > 9.4 else BORDER_LIGHT)
        d.rounded_rectangle([gx0 + 24, by, gx1 - 24, by + 6], radius=3, fill=rgba(bc, 0.25 + 0.6 * wave if (active_lock or t > 9.4) else 0.35))

    draw_centered_text(d, gate_x, gate_y0 + 36, "LOCK GATE", FONTS.mono(13, "bold"), rgba(IVORY, 0.95))
    draw_centered_text(d, gate_x, gate_y1 - 54, "ADVISORY /", FONTS.mono(12, "semibold"), rgba(AMBER if active_lock else STEEL, 0.95))
    draw_centered_text(d, gate_x, gate_y1 - 34, "IMMEDIATE", FONTS.mono(12, "semibold"), rgba(AMBER if active_lock else STEEL, 0.95))

    # Right panel: 5 Glowing Slot Buckets
    rp_x0, rp_y0, rp_x1, rp_y1 = 1236, 224, 1844, 764
    d.rounded_rectangle([rp_x0, rp_y0, rp_x1, rp_y1], radius=16, fill=rgba(SURFACE, 0.96), outline=rgba(BORDER_LIGHT, 1.0), width=2)
    draw_text_xy(d, rp_x0 + 26, rp_y0 + 30, "CAPACITY BUCKETS (CAP = 5)", FONTS.mono(15, "semibold"), rgba(STEEL, 0.95), anchor="lm")
    draw_text_xy(d, rp_x1 - 26, rp_y0 + 30, f"{confirmed_count} / 5 FILLED", FONTS.mono(14, "bold"), rgba(EMERALD if confirmed_count == 5 else IVORY, 0.95), anchor="rm")
    d.line([(rp_x0, rp_y0 + 54), (rp_x1, rp_y0 + 54)], fill=rgba(BORDER, 1.0), width=1)

    for slot_i in range(5):
        sy0 = rp_y0 + 78 + slot_i * 86
        sy1 = sy0 + 68
        sx0 = rp_x0 + 28
        sx1 = rp_x1 - 28
        scy = (sy0 + sy1) / 2.0

        filled = slot_i in slot_fill_time
        line_c = EMERALD if filled else (42, 50, 62)
        d.line([(gx1 + 2, scy), (rp_x0 - 2, scy)], fill=rgba(line_c, 0.9 if filled else 0.7), width=3 if filled else 2)

        if filled:
            hit_t = slot_fill_time[slot_i]
            fp = clamp(1.0 - (t - hit_t) / 0.45)
            winner_id = RACE_WINNERS[slot_i] + 1
            bg = lerp_rgb(EMERALD_BG, (24, 128, 92), fp * 0.6)
            d.rounded_rectangle([sx0, sy0, sx1, sy1], radius=12, fill=rgba(bg, 1.0), outline=rgba(EMERALD, 1.0), width=2)
            draw_check_circle(d, sx0 + 32, scy, 16, rgba(EMERALD, 1.0), rgba(BG, 1.0))
            draw_text_xy(d, sx0 + 62, scy - 10, f"SLOT 0{slot_i + 1}", FONTS.mono(18, "bold"), rgba(IVORY, 1.0), anchor="lm")
            draw_text_xy(d, sx0 + 62, scy + 13, f"Claimed by Thread T{winner_id:02d}  ·  Row locked", FONTS.mono(13, "regular"), rgba(EMERALD, 0.95), anchor="lm")
            draw_pill(d, sx1 - 18, scy, "CONFIRMED", FONTS.mono(12, "bold"), rgba((14, 58, 44), 1.0), rgba(EMERALD, 0.95), rgba(IVORY, 1.0), pad_x=14, pad_y=6, align="right")
        else:
            d.rounded_rectangle([sx0, sy0, sx1, sy1], radius=12, fill=rgba(RECESSED, 0.85), outline=rgba(BORDER_LIGHT, 1.0), width=2)
            d.ellipse([sx0 + 18, scy - 14, sx0 + 46, scy + 14], outline=rgba(STEEL_DIM, 0.7), width=2)
            draw_text_xy(d, sx0 + 62, scy - 10, f"SLOT 0{slot_i + 1}", FONTS.mono(18, "semibold"), rgba(STEEL, 0.85), anchor="lm")
            draw_text_xy(d, sx0 + 62, scy + 13, "Awaiting atomic claim...", FONTS.mono(13, "regular"), rgba(STEEL_DIM, 0.85), anchor="lm")
            draw_pill(d, sx1 - 18, scy, "OPEN", FONTS.mono(12, "semibold"), rgba((30, 36, 44), 0.9), rgba(BORDER_LIGHT, 0.9), rgba(STEEL, 0.9), pad_x=14, pad_y=6, align="right")

    if rejected_count > 0:
        draw_pill(
            d,
            gate_x,
            786,
            f"× {rejected_count} CapacityExceededError",
            FONTS.mono(13, "bold"),
            rgba(CRIMSON_BG, 0.96),
            rgba(CRIMSON, 0.92),
            rgba(IVORY, 0.96),
            pad_x=14,
            pad_y=7,
        )

    # Bottom Live Telemetry Strip (5 KPI tiles)
    strip_y0, strip_y1 = 830, 962
    gap = 18
    total_strip = WIDTH - 152
    kpis = [
        ("CONFIRMED", f"{confirmed_count} / 5", EMERALD, 0.82),
        ("REJECTED", f"{rejected_count}", CRIMSON, 0.82),
        ("OVERSELLS", "0", EMERALD, 0.78),
        ("LEDGER DRIFT", "0", EMERALD, 0.82),
        ("PG 18.7  ·  SQLITE 3.55 WAL", "63.12ms  ·  36.38ms", AMBER, 1.76),
    ]
    weight_sum = sum(k[3] for k in kpis)
    usable = total_strip - gap * (len(kpis) - 1)
    cx = 76.0
    for label, val, accent, w_frac in kpis:
        kw = usable * (w_frac / weight_sum)
        kx0, kx1 = int(cx), int(cx + kw)
        d.rounded_rectangle([kx0, strip_y0, kx1, strip_y1], radius=14, fill=rgba(SURFACE, 0.96), outline=rgba(BORDER_LIGHT, 1.0), width=2)
        d.rounded_rectangle([kx0 + 18, strip_y0, kx1 - 18, strip_y0 + 3], radius=2, fill=rgba(accent, 0.92))
        draw_text_xy(d, kx0 + 24, strip_y0 + 36, label, FONTS.mono(13, "semibold"), rgba(STEEL, 0.95), anchor="lm")
        v_font = FONTS.mono(30 if w_frac > 1.2 else 42, "bold")
        draw_text_xy(d, kx0 + 24, strip_y0 + 88, val, v_font, rgba(accent if w_frac < 1.2 else IVORY, 1.0), anchor="lm")
        cx += kw + gap

    draw_centered_text(
        d,
        WIDTH / 2.0,
        1012,
        "Verified Hardening Suite: 10 concurrency scenarios  ·  135 assertions  ·  0 oversells  ·  0 deadlocks  ·  0 ledger drift",
        FONTS.mono(15, "regular"),
        rgba(STEEL_DIM, 0.95),
    )

    draw_chrome(canvas, t, "02 / CONCURRENCY")
    return canvas


# ---------------------------------------------------------------------------
# Scene 3 (13–21s): Checkout Hold TTL & 14:00 Timezone Cutoff Rollover
# ---------------------------------------------------------------------------
def render_scene_3(t: float) -> Image.Image:
    canvas = BASE_BG.convert("RGBA")
    local_t = t - 13.0  # 0..8s
    rollover_done = local_t >= 3.85

    paste_glow(canvas, GLOW_EMERALD if not rollover_done else GLOW_AMBER, 1440, 460, scale=0.58)
    paste_glow(canvas, GLOW_EMERALD, 480, 450, scale=0.35)

    d = ImageDraw.Draw(canvas, "RGBA")

    in_p = ease_out_cubic((t - 13.0) / 0.45)
    dy_h = (1.0 - in_p) * 14
    draw_text_xy(d, 76, 116 + dy_h, "CHECKOUT SAFETY  &  TIMEZONE CUTOFFS", FONTS.mono(16, "semibold"), rgba(AMBER, in_p), anchor="lm")
    draw_text_xy(d, 76, 158 + dy_h, "Bounded checkout holds. Exact IANA cutoffs.", FONTS.sans(46, "bold"), rgba(IVORY, in_p), anchor="lm")

    lp = (76, 226, 944, 962)
    rp = (976, 226, 1844, 962)

    # ---------------- LEFT PANEL: HOLD TTL ----------------
    d.rounded_rectangle(lp, radius=18, fill=rgba(SURFACE, 0.96), outline=rgba(BORDER_LIGHT, 1.0), width=2)
    draw_text_xy(d, lp[0] + 30, lp[1] + 34, "CHECKOUT HOLD TTL", FONTS.mono(16, "semibold"), rgba(STEEL, 0.95), anchor="lm")
    draw_pill(d, lp[2] - 28, lp[1] + 34, "claim_hold!(ttl: 15.minutes)", FONTS.mono(13, "semibold"), rgba(RECESSED, 1.0), rgba(BORDER_LIGHT, 1.0), rgba(EMERALD, 0.95), pad_x=14, pad_y=6, align="right")
    d.line([(lp[0], lp[1] + 64), (lp[2], lp[1] + 64)], fill=rgba(BORDER, 1.0), width=1)

    # Track A: Hold -> Confirmed
    ta_y0, ta_y1 = lp[1] + 92, lp[1] + 294
    ta_confirmed = local_t >= 3.2
    ta_p = clamp((local_t - 0.3) / 2.9)
    ta_bdr = EMERALD if ta_confirmed else AMBER
    d.rounded_rectangle([lp[0] + 30, ta_y0, lp[2] - 30, ta_y1], radius=14, fill=rgba(RECESSED, 0.95), outline=rgba(ta_bdr, 0.72), width=2)

    draw_text_xy(d, lp[0] + 54, ta_y0 + 34, "TRACK A  ·  BakeryKitchen  ·  HOLD #1042", FONTS.mono(15, "semibold"), rgba(IVORY, 0.95), anchor="lm")
    if ta_confirmed:
        draw_pill(d, lp[2] - 54, ta_y0 + 34, "CONFIRMED", FONTS.mono(13, "bold"), rgba(EMERALD_BG, 1.0), rgba(EMERALD, 1.0), rgba(IVORY, 1.0), pad_x=16, pad_y=6, dot_color=rgba(EMERALD, 1.0), align="right")
    else:
        draw_pill(d, lp[2] - 54, ta_y0 + 34, "HELD", FONTS.mono(13, "bold"), rgba(AMBER_BG, 1.0), rgba(AMBER, 1.0), rgba(AMBER, 1.0), pad_x=16, pad_y=6, dot_color=rgba(AMBER, 1.0), align="right")

    a_secs = max(702, int(lerp(899, 702, ta_p)))
    a_clock = f"{a_secs // 60:02d}:{a_secs % 60:02d}"
    draw_text_xy(d, lp[0] + 54, ta_y0 + 82, "TTL REMAINING" if not ta_confirmed else "LOCKED BY confirm!", FONTS.mono(13, "medium"), rgba(STEEL if not ta_confirmed else EMERALD, 0.95), anchor="lm")
    draw_text_xy(d, lp[2] - 54, ta_y0 + 82, a_clock if not ta_confirmed else "COMMITTED", FONTS.mono(22, "bold"), rgba(AMBER if not ta_confirmed else EMERALD, 1.0), anchor="rm")

    bar_x0, bar_x1 = lp[0] + 54, lp[2] - 54
    bar_y0, bar_y1 = ta_y0 + 108, ta_y0 + 132
    d.rounded_rectangle([bar_x0, bar_y0, bar_x1, bar_y1], radius=12, fill=(28, 34, 44, 255))
    fill_frac_a = 1.0 if ta_confirmed else lerp(1.0, 0.78, ta_p)
    d.rounded_rectangle([bar_x0, bar_y0, int(bar_x0 + (bar_x1 - bar_x0) * fill_frac_a), bar_y1], radius=12, fill=rgba(EMERALD if ta_confirmed else AMBER, 0.95))

    delta_a = "Ledger delta: +1 hold  →  0 (promoted to confirmed)" if ta_confirmed else "Ledger delta: +1 hold reserved against daily cap"
    draw_text_xy(d, lp[0] + 54, ta_y0 + 166, delta_a, FONTS.mono(14, "medium"), rgba(EMERALD if ta_confirmed else STEEL, 0.95), anchor="lm")

    # Track B: Hold -> Expire Sweep
    tb_y0, tb_y1 = lp[1] + 322, lp[1] + 524
    tb_expired = local_t >= 4.4
    tb_swept = local_t >= 5.25
    tb_p = clamp((local_t - 0.3) / 4.1)
    tb_bdr = AMBER if (tb_expired and not tb_swept) else (STEEL if tb_swept else BORDER_LIGHT)
    d.rounded_rectangle([lp[0] + 30, tb_y0, lp[2] - 30, tb_y1], radius=14, fill=rgba(RECESSED, 0.95), outline=rgba(tb_bdr, 0.75), width=2)

    draw_text_xy(d, lp[0] + 54, tb_y0 + 34, "TRACK B  ·  BakeryKitchen  ·  HOLD #1043", FONTS.mono(15, "semibold"), rgba(IVORY, 0.95), anchor="lm")
    if tb_swept:
        draw_pill(d, lp[2] - 54, tb_y0 + 34, "EXPIRED", FONTS.mono(13, "bold"), rgba((34, 40, 48), 1.0), rgba(AMBER, 0.85), rgba(AMBER, 1.0), pad_x=16, pad_y=6, dot_color=rgba(AMBER, 1.0), align="right")
    elif tb_expired:
        draw_pill(d, lp[2] - 54, tb_y0 + 34, "EXPIRED", FONTS.mono(13, "bold"), rgba(AMBER_BG, 1.0), rgba(AMBER, 1.0), rgba(AMBER, 1.0), pad_x=16, pad_y=6, dot_color=rgba(AMBER, 1.0), align="right")
    else:
        draw_pill(d, lp[2] - 54, tb_y0 + 34, "HELD", FONTS.mono(13, "bold"), rgba(AMBER_BG, 1.0), rgba(AMBER, 0.85), rgba(AMBER, 0.95), pad_x=16, pad_y=6, dot_color=rgba(AMBER, 0.95), align="right")

    b_secs = max(0, int(lerp(899, 0, tb_p)))
    b_clock = f"{b_secs // 60:02d}:{b_secs % 60:02d}"
    lbl_b = "expire_holds! SWEPT" if tb_swept else ("TTL EXPIRED — SWEEPING..." if tb_expired else "TTL COUNTDOWN (ABANDONED CART)")
    draw_text_xy(d, lp[0] + 54, tb_y0 + 82, lbl_b, FONTS.mono(13, "medium"), rgba(AMBER if tb_expired else STEEL, 0.95), anchor="lm")
    draw_text_xy(d, lp[2] - 54, tb_y0 + 82, b_clock if not tb_swept else "00:00  ✓", FONTS.mono(22, "bold"), rgba(AMBER if tb_expired else IVORY, 1.0), anchor="rm")

    bbar_y0, bbar_y1 = tb_y0 + 108, tb_y0 + 132
    d.rounded_rectangle([bar_x0, bbar_y0, bar_x1, bbar_y1], radius=12, fill=(28, 34, 44, 255))
    rem_frac_b = 1.0 - tb_p
    if rem_frac_b > 0.01:
        bw = int((bar_x1 - bar_x0) * rem_frac_b)
        d.rounded_rectangle([bar_x0, bbar_y0, max(bar_x0 + 16, bar_x0 + bw), bbar_y1], radius=12, fill=rgba(AMBER if rem_frac_b > 0.2 else CRIMSON, 0.92))

    # Translucent silky sweep beam (dedicated overlay + alpha_composite for true transparency)
    if 4.42 <= local_t <= 5.25:
        sw_p = ease_in_out_cubic((local_t - 4.42) / 0.83)
        sw_x = int(lerp(bar_x0 + 8, bar_x1 - 8, sw_p))
        beam = Image.new("RGBA", (WIDTH, HEIGHT), (0, 0, 0, 0))
        bd = ImageDraw.Draw(beam)
        for k in range(1, 5):
            trail_w = k * 24
            bd.rectangle([max(lp[0] + 34, sw_x - trail_w), tb_y0 + 4, sw_x, tb_y1 - 4], fill=(AMBER[0], AMBER[1], AMBER[2], 14))
        bd.line([(sw_x, tb_y0 + 4), (sw_x, tb_y1 - 4)], fill=(AMBER[0], AMBER[1], AMBER[2], 235), width=3)
        canvas.alpha_composite(beam)
        d = ImageDraw.Draw(canvas, "RGBA")

    delta_b = "Ledger delta: +1  →  -1 (slot returned via expire_holds!)" if tb_swept else "Ledger delta: +1 hold (auto-reclaimed on expiry)"
    draw_text_xy(d, lp[0] + 54, tb_y0 + 166, delta_b, FONTS.mono(14, "medium"), rgba(AMBER if tb_swept else STEEL, 0.95), anchor="lm")

    # Append-only Ledger Strip
    log_y0, log_y1 = lp[1] + 550, lp[3] - 28
    d.rounded_rectangle([lp[0] + 30, log_y0, lp[2] - 30, log_y1], radius=12, fill=rgba((14, 18, 25), 0.98), outline=rgba(BORDER, 1.0), width=1)
    draw_text_xy(d, lp[0] + 50, log_y0 + 24, "APPEND-ONLY LEDGER JOURNAL", FONTS.mono(12, "semibold"), rgba(STEEL_DIM, 0.95), anchor="lm")
    draw_text_xy(d, lp[2] - 50, log_y0 + 24, "ZERO DRIFT", FONTS.mono(12, "semibold"), rgba(EMERALD, 0.95), anchor="rm")

    rows_data = [
        ("+1", "HOLD     #1042  BakeryKitchen  ttl=15m", EMERALD, local_t >= 0.1),
        ("+1", "HOLD     #1043  BakeryKitchen  ttl=15m", AMBER, local_t >= 0.2),
        (" 0", "CONFIRM  #1042  hold → confirmed", EMERALD, ta_confirmed),
        ("-1", "EXPIRE   #1043  expire_holds! sweep", AMBER, tb_swept),
    ]
    for ri, (delta, msg, dc, vis) in enumerate(rows_data):
        if not vis:
            continue
        ry = log_y0 + 54 + ri * 28
        draw_text_xy(d, lp[0] + 52, ry, delta, FONTS.mono(14, "bold"), rgba(dc, 0.95), anchor="lm")
        draw_text_xy(d, lp[0] + 92, ry, msg, FONTS.mono(14, "regular"), rgba(IVORY, 0.90), anchor="lm")

    # ---------------- RIGHT PANEL: IANA TIMEZONE CUTOFF CLOCK ----------------
    d.rounded_rectangle(rp, radius=18, fill=rgba(SURFACE, 0.96), outline=rgba(BORDER_LIGHT, 1.0), width=2)
    draw_text_xy(d, rp[0] + 30, rp[1] + 34, "IANA CUTOFF ROLLOVER", FONTS.mono(16, "semibold"), rgba(STEEL, 0.95), anchor="lm")
    draw_pill(d, rp[2] - 28, rp[1] + 34, "America/New_York", FONTS.mono(13, "semibold"), rgba(RECESSED, 1.0), rgba(BORDER_LIGHT, 1.0), rgba(IVORY, 0.95), pad_x=14, pad_y=6, align="right")
    d.line([(rp[0], rp[1] + 64), (rp[2], rp[1] + 64)], fill=rgba(BORDER, 1.0), width=1)

    if local_t < 1.35:
        clock_str = "13:59:57"
    elif local_t < 2.55:
        clock_str = "13:59:58"
    elif local_t < 3.85:
        clock_str = "13:59:59"
    elif local_t < 5.20:
        clock_str = "14:00:00"
    elif local_t < 6.60:
        clock_str = "14:00:01"
    else:
        clock_str = "14:00:02"

    ch_x0, ch_y0, ch_x1, ch_y1 = rp[0] + 30, rp[1] + 92, rp[2] - 30, rp[1] + 294
    clk_accent = AMBER if rollover_done else EMERALD
    d.rounded_rectangle([ch_x0, ch_y0, ch_x1, ch_y1], radius=16, fill=rgba(RECESSED, 0.98), outline=rgba(clk_accent, 0.80), width=2)
    draw_text_xy(d, ch_x0 + 28, ch_y0 + 30, "HUB LOCAL TIME  ·  EDT (UTC-04:00)", FONTS.mono(13, "semibold"), rgba(STEEL, 0.90), anchor="lm")
    draw_text_xy(d, ch_x1 - 28, ch_y0 + 30, "CUTOFF: 14:00:00", FONTS.mono(13, "bold"), rgba(AMBER, 0.95), anchor="rm")
    draw_centered_text(d, (ch_x0 + ch_x1) / 2.0, ch_y0 + 106, clock_str, FONTS.mono(84, "bold"), rgba(AMBER if rollover_done else IVORY, 1.0))

    tr_x0, tr_x1 = ch_x0 + 28, ch_x1 - 28
    tr_y = ch_y0 + 168
    d.rounded_rectangle([tr_x0, tr_y - 4, tr_x1, tr_y + 4], radius=4, fill=(30, 36, 46, 255))
    prog_cutoff = lerp(0.55, 1.0, clamp(local_t / 3.85))
    d.rounded_rectangle([tr_x0, tr_y - 4, int(lerp(tr_x0, tr_x1, prog_cutoff)), tr_y + 4], radius=4, fill=rgba(clk_accent, 0.95))
    d.rectangle([tr_x1 - 3, tr_y - 12, tr_x1, tr_y + 12], fill=rgba(AMBER, 1.0))

    # Today Dispatch Row (Friday May 14 matches May 2027 calendar in Scene 4!)
    flip_p = ease_in_out_cubic((local_t - 3.78) / 0.35)
    td_y0, td_y1 = rp[1] + 322, rp[1] + 452
    td_bg = lerp_rgb(EMERALD_BG, AMBER_BG, flip_p)
    td_bdr = lerp_rgb(EMERALD, AMBER, flip_p)
    d.rounded_rectangle([rp[0] + 30, td_y0, rp[2] - 30, td_y1], radius=14, fill=rgba(td_bg, 0.95), outline=rgba(td_bdr, 0.92), width=2)
    draw_text_xy(d, rp[0] + 56, td_y0 + 38, "TODAY  ·  FRI 14 MAY", FONTS.mono(19, "bold"), rgba(IVORY, 1.0), anchor="lm")
    sub_today = "Cutoff reached — same-day slots locked" if rollover_done else "Accepting same-day claims · 12 slots left"
    draw_text_xy(d, rp[0] + 56, td_y0 + 78, sub_today, FONTS.sans(19, "regular"), rgba(IVORY if rollover_done else STEEL, 0.92), anchor="lm")

    if flip_p < 0.5:
        draw_pill(d, rp[2] - 54, (td_y0 + td_y1) / 2, ":open", FONTS.mono(16, "bold"), rgba((14, 58, 44), 1.0), rgba(EMERALD, 1.0), rgba(IVORY, 1.0), pad_x=20, pad_y=10, dot_color=rgba(EMERALD, 1.0), align="right")
    else:
        draw_pill(d, rp[2] - 54, (td_y0 + td_y1) / 2, ":cutoff_passed", FONTS.mono(16, "bold"), rgba((64, 42, 14), 1.0), rgba(AMBER, 1.0), rgba(IVORY, 1.0), pad_x=18, pad_y=10, dot_color=rgba(AMBER, 1.0), align="right")

    # Next Day Row (Saturday May 15)
    nd_y0, nd_y1 = rp[1] + 474, rp[1] + 592
    nd_hi = ease_out_cubic((local_t - 4.0) / 0.4)
    d.rounded_rectangle([rp[0] + 30, nd_y0, rp[2] - 30, nd_y1], radius=14, fill=rgba(lerp_rgb(RECESSED, EMERALD_BG, nd_hi * 0.65), 0.95), outline=rgba(lerp_rgb(BORDER_LIGHT, EMERALD, nd_hi), 0.92), width=2)
    draw_text_xy(d, rp[0] + 56, nd_y0 + 38, "TOMORROW  ·  SAT 15 MAY", FONTS.mono(19, "bold"), rgba(IVORY, 0.98), anchor="lm")
    draw_text_xy(d, rp[0] + 56, nd_y0 + 76, "20 slots open · DST-safe IANA evaluation" if rollover_done else "Scheduled next dispatch day · 20 slots open", FONTS.sans(18, "regular"), rgba(STEEL, 0.92), anchor="lm")
    if rollover_done:
        draw_pill(d, rp[2] - 54, (nd_y0 + nd_y1) / 2, "EARLIEST DATE", FONTS.mono(13, "bold"), rgba((14, 58, 44), 1.0), rgba(EMERALD, 1.0), rgba(IVORY, 1.0), pad_x=16, pad_y=8, dot_color=rgba(EMERALD, 1.0), align="right")
    else:
        draw_pill(d, rp[2] - 54, (nd_y0 + nd_y1) / 2, ":open", FONTS.mono(15, "bold"), rgba(EMERALD_BG, 1.0), rgba(EMERALD, 0.78), rgba(IVORY, 1.0), pad_x=18, pad_y=8, dot_color=rgba(EMERALD, 1.0), align="right")

    # Live Ruby eval snippet
    ev_y0, ev_y1 = rp[1] + 616, rp[3] - 28
    d.rounded_rectangle([rp[0] + 30, ev_y0, rp[2] - 30, ev_y1], radius=12, fill=rgba((14, 18, 25), 0.98), outline=rgba(BORDER, 1.0), width=1)
    code_ret = "true  # → earliest: 2027-05-15" if rollover_done else "false # → accepts 2027-05-14"
    ret_c = AMBER if rollover_done else EMERALD
    draw_text_xy(d, rp[0] + 52, (ev_y0 + ev_y1) / 2 - 14, "hub.cutoff_passed?(Date.current)", FONTS.mono(16, "medium"), rgba(IVORY, 0.95), anchor="lm")
    draw_text_xy(d, rp[0] + 52, (ev_y0 + ev_y1) / 2 + 16, f"# => {code_ret}", FONTS.mono(15, "semibold"), rgba(ret_c, 0.98), anchor="lm")

    draw_chrome(canvas, t, "03 / HOLDS & CUTOFFS")
    return canvas


# ---------------------------------------------------------------------------
# Scene 4 (21–27s): Hotwire Calendar Toggle & Parent-Wins Hierarchy
# ---------------------------------------------------------------------------
def render_scene_4(t: float) -> Image.Image:
    canvas = BASE_BG.convert("RGBA")
    local_t = t - 21.0  # 0..6s

    holiday_closed = 1.20 <= local_t < 4.00
    hub_closed = local_t >= 2.00
    cascade_p = ease_in_out_cubic((local_t - 2.05) / 0.65)
    children_locked = local_t >= 2.65

    paste_glow(canvas, GLOW_CRIMSON if hub_closed else GLOW_EMERALD, 1450, 560, scale=0.48)
    paste_glow(canvas, GLOW_EMERALD, 520, 540, scale=0.35)

    d = ImageDraw.Draw(canvas, "RGBA")

    in_p = ease_out_cubic((t - 21.0) / 0.45)
    dy_h = (1.0 - in_p) * 14
    draw_text_xy(d, 76, 116 + dy_h, "ADMIN CALENDAR  &  HIERARCHY CASCADE", FONTS.mono(16, "semibold"), rgba(EMERALD, in_p), anchor="lm")
    draw_text_xy(d, 76, 158 + dy_h, "Turbo Stream toggles. Strict parent-wins.", FONTS.sans(46, "bold"), rgba(IVORY, in_p), anchor="lm")

    lp = (76, 226, 1084, 962)
    rp = (1116, 226, 1844, 962)

    # ---------------- LEFT PANEL: HOTWIRE CALENDAR ----------------
    d.rounded_rectangle(lp, radius=18, fill=rgba(SURFACE, 0.96), outline=rgba(BORDER_LIGHT, 1.0), width=2)
    draw_text_xy(d, lp[0] + 30, lp[1] + 36, "FulfillmentHub  ·  MAY 2027", FONTS.mono(18, "bold"), rgba(IVORY, 0.96), anchor="lm")
    draw_pill(d, lp[2] - 30, lp[1] + 36, "HOTWIRE / TURBO", FONTS.mono(12, "bold"), rgba(EMERALD_BG, 1.0), rgba(EMERALD, 0.85), rgba(EMERALD, 1.0), pad_x=14, pad_y=6, dot_color=rgba(EMERALD, 1.0), align="right")
    d.line([(lp[0], lp[1] + 68), (lp[2], lp[1] + 68)], fill=rgba(BORDER, 1.0), width=1)

    days_hdr = ["SUN", "MON", "TUE", "WED", "THU", "FRI", "SAT"]
    cal_x0 = lp[0] + 32
    cal_y0 = lp[1] + 108
    cw, ch = 127, 94
    cgap = 10
    for ci, dn in enumerate(days_hdr):
        cx = cal_x0 + ci * (cw + cgap) + cw / 2
        draw_centered_text(d, cx, cal_y0 - 18, dn, FONTS.mono(13, "semibold"), rgba(STEEL_DIM, 0.95))

    used_map = {
        2: 4, 3: 6, 4: 8, 5: 10, 6: 5, 7: 9, 8: 7,
        9: 4, 10: 5, 11: 9, 12: 7, 13: 8, 14: 10, 15: 6,
        16: 3, 17: 8, 18: 6, 19: 9, 20: 4, 21: 7, 22: 5,
        23: 2, 24: 0, 25: 5, 26: 7, 27: 8, 28: 9, 29: 4,
    }
    target_cell_center = (0, 0)
    for wi in range(4):
        for di in range(7):
            day_num = 2 + wi * 7 + di
            x0 = cal_x0 + di * (cw + cgap)
            y0 = cal_y0 + wi * (ch + cgap)
            x1 = x0 + cw
            y1 = y0 + ch
            is_holiday = day_num == 24
            is_cutoff = day_num == 14
            is_full = used_map[day_num] == 10

            if is_holiday:
                target_cell_center = ((x0 + x1) / 2.0, (y0 + y1) / 2.0)
                if holiday_closed:
                    bg, bdr, num_c, lbl, lbl_c = CRIMSON_BG, CRIMSON, IVORY, ":closed", CRIMSON
                else:
                    bg, bdr, num_c, lbl, lbl_c = EMERALD_BG, EMERALD, IVORY, ":open", EMERALD
                d.rounded_rectangle([x0 - 3, y0 - 3, x1 + 3, y1 + 3], radius=12, outline=rgba(bdr, 0.55), width=2)
            elif is_cutoff:
                bg, bdr, num_c, lbl, lbl_c = AMBER_BG, AMBER, IVORY, ":cutoff", AMBER
            elif is_full:
                bg, bdr, num_c, lbl, lbl_c = (28, 30, 36), (62, 68, 78), STEEL, "10 / 10", STEEL
            else:
                bg, bdr, num_c, lbl, lbl_c = RECESSED, BORDER_LIGHT, IVORY, f"{used_map[day_num]} / 10", STEEL

            d.rounded_rectangle([x0, y0, x1, y1], radius=10, fill=rgba(bg, 1.0), outline=rgba(bdr, 0.95), width=2 if (is_holiday or is_cutoff) else 1)
            draw_text_xy(d, x0 + 12, y0 + 20, f"{day_num:02d}", FONTS.mono(17, "bold"), rgba(num_c, 0.98), anchor="lm")
            if is_holiday:
                draw_text_xy(d, x1 - 10, y0 + 20, "HOL", FONTS.mono(10, "bold"), rgba(CRIMSON if holiday_closed else EMERALD, 0.95), anchor="rm")
            else:
                dot_c = AMBER if is_cutoff else (STEEL_DIM if is_full else EMERALD)
                d.ellipse([x1 - 18, y0 + 16, x1 - 10, y0 + 24], fill=rgba(dot_c, 0.95))

            draw_text_xy(d, x0 + 12, y1 - 30, lbl, FONTS.mono(12, "semibold"), rgba(lbl_c, 0.98), anchor="lm")

            bar_w = cw - 24
            d.rounded_rectangle([x0 + 12, y1 - 16, x0 + 12 + bar_w, y1 - 10], radius=3, fill=(32, 38, 48, 255))
            if is_holiday and holiday_closed:
                d.rounded_rectangle([x0 + 12, y1 - 16, x0 + 12 + bar_w, y1 - 10], radius=3, fill=rgba(CRIMSON, 0.72))
            else:
                fill_w = max(4, int(bar_w * (used_map[day_num] / 10.0))) if used_map[day_num] > 0 else int(bar_w * 0.15)
                bc = AMBER if is_cutoff else (STEEL_DIM if is_full else EMERALD)
                d.rounded_rectangle([x0 + 12, y1 - 16, x0 + 12 + fill_w, y1 - 10], radius=3, fill=rgba(bc, 0.9))

    # Turbo Stream Toast Notification Bar
    toast_y0, toast_y1 = lp[1] + 544, lp[1] + 610
    undo_btn_rect = (lp[2] - 134, toast_y0 + 12, lp[2] - 46, toast_y1 - 12)
    if local_t >= 1.20:
        tp = ease_out_cubic((local_t - 1.20) / 0.22)
        if local_t < 4.00:
            t_bg, t_bdr, t_msg = CRIMSON_BG, CRIMSON, 'turbo_stream.replace("aac_calendar_frame")  →  :closed'
        else:
            t_bg, t_bdr, t_msg = EMERALD_BG, EMERALD, 'turbo_stream.replace("aac_calendar_frame")  →  :open (undone)'
        d.rounded_rectangle([lp[0] + 32, toast_y0, lp[2] - 32, toast_y1], radius=12, fill=rgba(t_bg, 0.98 * tp), outline=rgba(t_bdr, 0.92 * tp), width=2)
        draw_text_xy(d, lp[0] + 54, (toast_y0 + toast_y1) / 2, t_msg, FONTS.mono(15, "semibold"), rgba(IVORY, tp), anchor="lm")
        if local_t < 4.00:
            d.rounded_rectangle(undo_btn_rect, radius=8, fill=rgba((78, 30, 44), 1.0), outline=rgba(IVORY, 0.85 * tp), width=1)
            draw_centered_text(d, (undo_btn_rect[0] + undo_btn_rect[2]) / 2, (undo_btn_rect[1] + undo_btn_rect[3]) / 2, "UNDO", FONTS.mono(13, "bold"), rgba(IVORY, tp))
    else:
        d.rounded_rectangle([lp[0] + 32, toast_y0, lp[2] - 32, toast_y1], radius=12, fill=rgba(RECESSED, 0.9), outline=rgba(BORDER, 1.0), width=1)
        draw_text_xy(d, lp[0] + 54, (toast_y0 + toast_y1) / 2, "Click any day to toggle :open / :closed live via Turbo Stream", FONTS.mono(15, "regular"), rgba(STEEL, 0.9), anchor="lm")

    # Legend row
    leg_y = lp[3] - 46
    legend = [(EMERALD, ":open"), (CRIMSON, ":closed"), (AMBER, ":cutoff_passed"), (CRIMSON, ":parent_closed")]
    lx = lp[0] + 44
    for lc, lt in legend:
        d.ellipse([lx, leg_y - 5, lx + 10, leg_y + 5], fill=rgba(lc, 0.95))
        draw_text_xy(d, lx + 18, leg_y, lt, FONTS.mono(14, "medium"), rgba(STEEL, 0.95), anchor="lm")
        lx += 205 if "cutoff" in lt else 150

    # Animated pointer cursor & click ripples
    ux = (undo_btn_rect[0] + undo_btn_rect[2]) / 2.0
    uy = (undo_btn_rect[1] + undo_btn_rect[3]) / 2.0
    if local_t < 1.1:
        cp = ease_in_out_cubic(local_t / 1.0)
        cur_x = lerp(lp[0] + 420, target_cell_center[0] + 10, cp)
        cur_y = lerp(lp[1] + 240, target_cell_center[1] + 8, cp)
    elif local_t < 3.1:
        cur_x, cur_y = target_cell_center[0] + 10, target_cell_center[1] + 8
    elif local_t < 3.9:
        cp = ease_in_out_cubic((local_t - 3.1) / 0.72)
        cur_x = lerp(target_cell_center[0] + 10, ux + 6, cp)
        cur_y = lerp(target_cell_center[1] + 8, uy + 4, cp)
    else:
        cur_x, cur_y = ux + 6, uy + 4

    for click_t, rx, ry, rc in [
        (1.20, target_cell_center[0], target_cell_center[1], CRIMSON),
        (4.00, ux, uy, EMERALD),
    ]:
        if click_t <= local_t <= click_t + 0.55:
            rp_f = (local_t - click_t) / 0.55
            rr = lerp(10, 48, ease_out_cubic(rp_f))
            d.ellipse([rx - rr, ry - rr, rx + rr, ry + rr], outline=rgba(rc, 1.0 - rp_f), width=3)

    pressing = (1.14 <= local_t <= 1.28) or (3.94 <= local_t <= 4.08)
    draw_cursor(d, cur_x, cur_y, pressing=pressing)

    # ---------------- RIGHT PANEL: PARENT-WINS HIERARCHY ----------------
    d.rounded_rectangle(rp, radius=18, fill=rgba(SURFACE, 0.96), outline=rgba(BORDER_LIGHT, 1.0), width=2)
    draw_text_xy(d, rp[0] + 30, rp[1] + 36, "PARENT-WINS HIERARCHY", FONTS.mono(16, "semibold"), rgba(STEEL, 0.95), anchor="lm")
    draw_pill(d, rp[2] - 28, rp[1] + 36, "STRICT CASCADE", FONTS.mono(12, "bold"), rgba(CRIMSON_BG if hub_closed else RECESSED, 1.0), rgba(CRIMSON if hub_closed else BORDER_LIGHT, 0.9), rgba(CRIMSON if hub_closed else STEEL, 1.0), pad_x=14, pad_y=6, align="right")
    d.line([(rp[0], rp[1] + 68), (rp[2], rp[1] + 68)], fill=rgba(BORDER, 1.0), width=1)

    rp_cx = (rp[0] + rp[2]) / 2.0

    # Parent node: FulfillmentHub
    pn = (rp[0] + 68, rp[1] + 114, rp[2] - 68, rp[1] + 244)
    p_bg = CRIMSON_BG if hub_closed else EMERALD_BG
    p_bdr = CRIMSON if hub_closed else EMERALD
    d.rounded_rectangle(pn, radius=16, fill=rgba(p_bg, 0.96), outline=rgba(p_bdr, 1.0), width=3)
    draw_text_xy(d, pn[0] + 28, pn[1] + 40, "FulfillmentHub", FONTS.mono(22, "bold"), rgba(IVORY, 1.0), anchor="lm")
    draw_text_xy(d, pn[0] + 28, pn[1] + 74, "Parent node  ·  cap: 50 / day", FONTS.mono(14, "regular"), rgba(STEEL, 0.95), anchor="lm")
    draw_text_xy(d, pn[0] + 28, pn[1] + 102, "hub.close_date!(may_24)" if hub_closed else "local status: open", FONTS.mono(13, "semibold"), rgba(CRIMSON if hub_closed else EMERALD, 0.95), anchor="lm")
    p_pill_bg = (68, 18, 32) if hub_closed else (14, 58, 44)
    draw_pill(d, pn[2] - 26, pn[1] + 44, ":closed" if hub_closed else ":open", FONTS.mono(14, "bold"), rgba(p_pill_bg, 1.0), rgba(p_bdr, 1.0), rgba(IVORY, 1.0), pad_x=16, pad_y=7, dot_color=rgba(p_bdr, 1.0), align="right")

    # Orthogonal cascade bus
    bus_y = pn[3] + 62
    child_w = 304
    child_gap = 38
    ca_cx = rp_cx - (child_w / 2 + child_gap / 2)
    cb_cx = rp_cx + (child_w / 2 + child_gap / 2)
    cn_y0, cn_y1 = bus_y + 62, bus_y + 218

    conn_c = CRIMSON if hub_closed else BORDER_LIGHT
    d.line([(rp_cx, pn[3]), (rp_cx, bus_y)], fill=rgba(conn_c, 0.9), width=3)
    d.line([(ca_cx, bus_y), (cb_cx, bus_y)], fill=rgba(conn_c, 0.9), width=3)
    d.line([(ca_cx, bus_y), (ca_cx, cn_y0)], fill=rgba(conn_c, 0.9), width=3)
    d.line([(cb_cx, bus_y), (cb_cx, cn_y0)], fill=rgba(conn_c, 0.9), width=3)

    if 2.02 <= local_t <= 2.75:
        for tcx in (ca_cx, cb_cx):
            if cascade_p < 0.35:
                py = lerp(pn[3], bus_y, cascade_p / 0.35)
                px = rp_cx
            elif cascade_p < 0.68:
                py = bus_y
                px = lerp(rp_cx, tcx, (cascade_p - 0.35) / 0.33)
            else:
                px = tcx
                py = lerp(bus_y, cn_y0, (cascade_p - 0.68) / 0.32)
            d.ellipse([px - 9, py - 9, px + 9, py + 9], fill=rgba(CRIMSON, 1.0))
            d.ellipse([px - 4, py - 4, px + 4, py + 4], fill=rgba(IVORY, 1.0))

    if hub_closed:
        draw_pill(d, rp_cx, bus_y, "CASCADE", FONTS.mono(11, "bold"), rgba(CRIMSON_BG, 1.0), rgba(CRIMSON, 1.0), rgba(IVORY, 1.0), pad_x=12, pad_y=4)

    # Child Nodes (centered status pills!)
    for zname, zcx in [("DeliveryZone A", ca_cx), ("DeliveryZone B", cb_cx)]:
        zx0, zx1 = int(zcx - child_w / 2), int(zcx + child_w / 2)
        if children_locked:
            zbg, zbdr = (36, 18, 25), CRIMSON
        else:
            zbg, zbdr = EMERALD_BG, EMERALD
        d.rounded_rectangle([zx0, cn_y0, zx1, cn_y1], radius=14, fill=rgba(zbg, 0.96), outline=rgba(zbdr, 0.95), width=2)
        draw_text_xy(d, zx0 + 22, cn_y0 + 36, zname, FONTS.mono(18, "bold"), rgba(IVORY, 1.0), anchor="lm")
        draw_text_xy(d, zx0 + 22, cn_y0 + 68, "own cap: 20 · local: :open", FONTS.mono(13, "regular"), rgba(STEEL, 0.92), anchor="lm")
        if children_locked:
            draw_lock_icon(d, zx1 - 30, cn_y0 + 34, 22, rgba(CRIMSON, 0.98))
            draw_pill(d, zcx, cn_y1 - 36, ":parent_closed", FONTS.mono(13, "bold"), rgba((58, 18, 30), 1.0), rgba(CRIMSON, 1.0), rgba(IVORY, 1.0), pad_x=16, pad_y=7, dot_color=rgba(CRIMSON, 1.0))
        else:
            draw_pill(d, zcx, cn_y1 - 36, ":open", FONTS.mono(13, "bold"), rgba((14, 58, 44), 1.0), rgba(EMERALD, 1.0), rgba(IVORY, 1.0), pad_x=18, pad_y=7, dot_color=rgba(EMERALD, 1.0))

    # Bottom rule summary card (arrow glyph supported by SFNSMono)
    rule_y0, rule_y1 = rp[3] - 120, rp[3] - 32
    d.rounded_rectangle([rp[0] + 34, rule_y0, rp[2] - 34, rule_y1], radius=12, fill=rgba(RECESSED, 0.96), outline=rgba(CRIMSON if children_locked else BORDER_LIGHT, 0.78), width=1)
    draw_centered_text(d, rp_cx, rule_y0 + 30, "Parent closed  →  children blocked", FONTS.mono(17, "bold"), rgba(IVORY if children_locked else STEEL, 0.98))
    draw_centered_text(d, rp_cx, rule_y0 + 62, "strict parent-wins · overrides child :open exceptions", FONTS.mono(13, "regular"), rgba(CRIMSON if children_locked else STEEL_DIM, 0.95))

    draw_chrome(canvas, t, "04 / CALENDAR & HIERARCHY")
    return canvas


# ---------------------------------------------------------------------------
# Scene 5 (27–30s): Launch End-Card
# ---------------------------------------------------------------------------
def render_scene_5(t: float) -> Image.Image:
    canvas = BASE_BG.convert("RGBA")
    local_t = t - 27.0  # 0..3s

    in_p = ease_out_cubic(local_t / 0.55)
    paste_glow(canvas, GLOW_EMERALD, WIDTH // 2 - 180, 440, scale=0.85 * in_p)
    paste_glow(canvas, GLOW_AMBER, WIDTH // 2 + 220, 490, scale=0.42 * in_p)

    d = ImageDraw.Draw(canvas, "RGBA")

    ey = 328 - (1.0 - in_p) * 14
    canvas.alpha_composite(EMBLEM_132, (WIDTH // 2 - 66, int(ey - 66)))

    draw_centered_text(d, WIDTH / 2.0, 474 + (1.0 - in_p) * 14, "acts_at_capacity", FONTS.sans(90, "bold"), rgba(IVORY, in_p))

    tp = ease_out_cubic((local_t - 0.18) / 0.5)
    draw_centered_text(d, WIDTH / 2.0, 566 + (1.0 - tp) * 10, "Zero oversells. Real Rails speed.", FONTS.sans(36, "medium"), rgba(EMERALD, tp))

    div_w = int(680 * ease_out_cubic((local_t - 0.30) / 0.45))
    d.line([(WIDTH / 2 - div_w / 2, 636), (WIDTH / 2 + div_w / 2, 636)], fill=rgba(BORDER_LIGHT, 0.95), width=2)

    mp = ease_out_cubic((local_t - 0.38) / 0.5)
    meta = "MIT License   ·   Ruby 3.2+   ·   Rails 7.1+   ·   github.com/QuintinAdam/acts_at_capacity"
    draw_centered_text(d, WIDTH / 2.0, 694, meta, FONTS.mono(22, "semibold"), rgba(IVORY, mp))

    # Evenly spaced badge strip (exact dynamic width measurement)
    bp = ease_out_cubic((local_t - 0.55) / 0.5)
    if bp > 0.01:
        f_bp = FONTS.mono(15, "semibold")
        pills = [
            ("147 unit tests · 0 failures", EMERALD_BG, EMERALD),
            ("0 oversells · 0 deadlocks", EMERALD_BG, EMERALD),
            ("0 RuboCop offenses", AMBER_BG, AMBER),
        ]
        pgap = 22
        pwidths = [measure_pill(d, label, f_bp, pad_x=20, pad_y=10, has_dot=True)[0] for label, _, _ in pills]
        total_pw = sum(pwidths) + pgap * (len(pills) - 1)
        px = (WIDTH - total_pw) / 2.0
        for (label, pbg, paccent), pw in zip(pills, pwidths):
            draw_pill(
                d,
                px,
                778,
                label,
                f_bp,
                rgba(pbg, 0.94 * bp),
                rgba(paccent, 0.88 * bp),
                rgba(IVORY, bp),
                pad_x=20,
                pad_y=10,
                dot_color=rgba(paccent, bp),
                align="left",
            )
            px += pw + pgap

    draw_centered_text(d, WIDTH / 2.0, 960, "Built by Quintin Adam  ·  CLEAN_ROOM_AUDIT_PASSED", FONTS.mono(15, "regular"), rgba(STEEL_DIM, mp * 0.9))

    draw_chrome(canvas, t, "05 / LAUNCH", minimal=True)
    return canvas


# ---------------------------------------------------------------------------
# Scene Compositor with Smooth Cross-Fade Transitions
# ---------------------------------------------------------------------------
def render_frame_at(t: float) -> Image.Image:
    t = clamp(t, 0.0, DURATION - 1e-4)
    xfade = 0.36

    if t < 5.0 - xfade:
        img = render_scene_1(t)
    elif t < 5.0:
        a = ease_in_out_cubic((t - (5.0 - xfade)) / xfade)
        img = Image.blend(render_scene_1(t), render_scene_2(5.0), a)
    elif t < 13.0 - xfade:
        img = render_scene_2(t)
    elif t < 13.0:
        a = ease_in_out_cubic((t - (13.0 - xfade)) / xfade)
        img = Image.blend(render_scene_2(t), render_scene_3(13.0), a)
    elif t < 21.0 - xfade:
        img = render_scene_3(t)
    elif t < 21.0:
        a = ease_in_out_cubic((t - (21.0 - xfade)) / xfade)
        img = Image.blend(render_scene_3(t), render_scene_4(21.0), a)
    elif t < 27.0 - xfade:
        img = render_scene_4(t)
    elif t < 27.0:
        a = ease_in_out_cubic((t - (27.0 - xfade)) / xfade)
        img = Image.blend(render_scene_4(t), render_scene_5(27.0), a)
    else:
        img = render_scene_5(t)

    if t < 0.25:
        black = Image.new("RGBA", (WIDTH, HEIGHT), rgba(BG, 1.0))
        img = Image.blend(black, img, ease_out_cubic(t / 0.25))

    return img.convert("RGB")


# ---------------------------------------------------------------------------
# Encoding Pipeline (MP4 via rawvideo stdin + 2-pass GIF under 3.5 MB)
# ---------------------------------------------------------------------------
def encode_mp4() -> None:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    cmd = [
        "ffmpeg",
        "-y",
        "-f", "rawvideo",
        "-vcodec", "rawvideo",
        "-pix_fmt", "rgb24",
        "-s", f"{WIDTH}x{HEIGHT}",
        "-r", str(FPS),
        "-i", "-",
        "-an",
        "-c:v", "libx264",
        "-preset", "medium",
        "-crf", "18",
        "-pix_fmt", "yuv420p",
        "-profile:v", "high",
        "-level", "4.1",
        "-movflags", "+faststart",
        str(MP4_PATH),
    ]
    print(f"[build_promo] Rendering {TOTAL_FRAMES} frames ({WIDTH}x{HEIGHT} @ {FPS}fps) -> {MP4_PATH}")
    proc = subprocess.Popen(cmd, stdin=subprocess.PIPE, stderr=subprocess.PIPE)
    assert proc.stdin is not None
    try:
        for idx in range(TOTAL_FRAMES):
            t = idx / FPS
            frame = render_frame_at(t)
            proc.stdin.write(frame.tobytes())
            if (idx + 1) % 150 == 0 or idx == TOTAL_FRAMES - 1:
                pct = (idx + 1) / TOTAL_FRAMES * 100.0
                print(f"  progress: {idx + 1}/{TOTAL_FRAMES} frames ({pct:.0f}%)", flush=True)
        proc.stdin.close()
        stderr = proc.stderr.read().decode("utf-8", errors="replace") if proc.stderr else ""
        ret = proc.wait()
        if ret != 0:
            raise RuntimeError(f"ffmpeg failed ({ret}):\n{stderr[-2000:]}")
    finally:
        if proc.poll() is None:
            proc.kill()
    print(f"[build_promo] MP4 done: {MP4_PATH.stat().st_size / (1024 * 1024):.2f} MB")


def encode_gif(max_bytes: int = 3_400_000) -> None:
    """2-pass palettegen/paletteuse GIF tuned to stay comfortably under 3.5 MB."""
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    presets = [
        (10, 96, "bayer:bayer_scale=3:diff_mode=rectangle"),
        (8, 80, "bayer:bayer_scale=3:diff_mode=rectangle"),
        (8, 64, "bayer:bayer_scale=4:diff_mode=rectangle"),
        (6, 64, "bayer:bayer_scale=4:diff_mode=rectangle"),
        (5, 48, "bayer:bayer_scale=4:diff_mode=rectangle"),
    ]
    with tempfile.TemporaryDirectory() as tmp:
        palette_path = Path(tmp) / "palette.png"
        for gif_fps, max_colors, dither_opts in presets:
            vf_base = f"fps={gif_fps},scale=960:-1:flags=lanczos"
            subprocess.run(
                [
                    "ffmpeg", "-y", "-i", str(MP4_PATH),
                    "-vf", f"{vf_base},palettegen=max_colors={max_colors}:stats_mode=diff",
                    str(palette_path),
                ],
                check=True,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            subprocess.run(
                [
                    "ffmpeg", "-y", "-i", str(MP4_PATH), "-i", str(palette_path),
                    "-lavfi", f"{vf_base} [x]; [x][1:v] paletteuse=dither={dither_opts}",
                    "-loop", "0",
                    str(GIF_PATH),
                ],
                check=True,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            size = GIF_PATH.stat().st_size
            print(f"  GIF pass fps={gif_fps} colors={max_colors} -> {size / (1024 * 1024):.2f} MB")
            if size < max_bytes:
                break
        else:
            print("[build_promo] WARNING: GIF still above target byte limit", file=sys.stderr)

    print(f"[build_promo] GIF done: {GIF_PATH.stat().st_size / (1024 * 1024):.2f} MB")


def dump_keyframes(out_prefix: str = "/tmp/aac_frame") -> None:
    times = [("2.5s", 2.5), ("9.5s", 9.5), ("17.5s", 17.5), ("24.0s", 24.0)]
    for label, ts in times:
        path = Path(f"{out_prefix}_{label}.png")
        render_frame_at(ts).save(path)
        print(f"  saved keyframe {path}")


def main() -> None:
    parser = argparse.ArgumentParser(description="Build acts_at_capacity promo video & preview GIF.")
    parser.add_argument("--keyframes-only", action="store_true", help="Only dump preview PNG keyframes to /tmp")
    parser.add_argument("--gif-only", action="store_true", help="Regenerate GIF from existing MP4")
    args = parser.parse_args()

    if args.keyframes_only:
        dump_keyframes()
        return

    if args.gif_only:
        encode_gif()
        return

    encode_mp4()
    encode_gif()


if __name__ == "__main__":
    main()
