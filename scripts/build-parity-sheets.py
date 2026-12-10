#!/usr/bin/env python3
"""
Stitches 12 side-by-side iPad vs Fold visual parity diff sheets with 4x zoomed crops
(Waybar workspace/layout pills, Dock icon squares + centering crosshairs, and active
panel header / floating titlebar buttons), plus a standalone HTML visual review report.

Usage:
    python3 scripts/build-parity-sheets.py \
        --manifest docs/PARITY-SCENES.json \
        --ipad-dir ~/scratch/opad-parity/ipad \
        --fold-dir ~/scratch/opad-parity/fold \
        --out-dir ./parity/diff \
        --html ./parity/report.html
"""
import argparse
import html
import json
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

BG = (22, 22, 29)
SURFACE = (31, 31, 40)
BORDER = (84, 84, 109)
ACCENT = (126, 156, 216)
FG = (220, 215, 186)
MUTED = (140, 140, 160)
CROSSHAIR = (122, 168, 159)


def load_font(size: int):
    for candidate in [
        "/usr/share/fonts/TTF/JetBrainsMonoNerdFont-Regular.ttf",
        "/usr/share/fonts/TTF/DejaVuSansMono.ttf",
        "/System/Library/Fonts/Menlo.ttc",
    ]:
        if Path(candidate).is_file():
            try:
                return ImageFont.truetype(candidate, size)
            except Exception:
                pass
    return ImageFont.load_default()


def crop_zoom(img: Image.Image, box_norm: tuple[float, float, float, float], target_w: int, target_h: int, draw_crosshairs: bool = False) -> Image.Image:
    w, h = img.size
    x0 = max(0, int(w * box_norm[0]))
    y0 = max(0, int(h * box_norm[1]))
    x1 = min(w, int(w * box_norm[2]))
    y1 = min(h, int(h * box_norm[3]))
    crop = img.crop((x0, y0, max(x0 + 1, x1), max(y0 + 1, y1)))
    # Fit inside target box preserving aspect ratio (nearest-neighbor for crisp 4x pixel inspection)
    scale = min(target_w / crop.width, target_h / crop.height)
    nw = max(1, int(crop.width * scale))
    nh = max(1, int(crop.height * scale))
    resized = crop.resize((nw, nh), Image.Resampling.NEAREST)

    tile = Image.new("RGB", (target_w, target_h), SURFACE)
    ox = (target_w - nw) // 2
    oy = (target_h - nh) // 2
    tile.paste(resized, (ox, oy))

    if draw_crosshairs:
        d = ImageDraw.Draw(tile)
        # Subtle centering reference grid across Dock squares
        cy = oy + nh // 2
        d.line([(ox, cy), (ox + nw, cy)], fill=CROSSHAIR, width=1)
        for frac in [0.10, 0.23, 0.36, 0.50, 0.64, 0.77, 0.90]:
            cx = ox + int(nw * frac)
            d.line([(cx, oy + 4), (cx, oy + nh - 4)], fill=CROSSHAIR, width=1)
    return tile


def fit_panel(img: Image.Image, target_h: int) -> Image.Image:
    scale = target_h / img.height
    nw = max(1, int(img.width * scale))
    return img.resize((nw, target_h), Image.Resampling.LANCZOS)


def build_sheet(scene: dict, ipad_path: Path, fold_path: Path, out_path: Path):
    ipad = Image.open(ipad_path).convert("RGB")
    fold = Image.open(fold_path).convert("RGB")

    pad = 20
    header_h = 64
    label_h = 28
    top_h = 720

    ipad_top = fit_panel(ipad, top_h)
    fold_top = fit_panel(fold, top_h)

    content_w = max(ipad_top.width + pad + fold_top.width, 1600)
    zoom_row_h = 220
    zoom_section_h = label_h + zoom_row_h + pad

    total_w = content_w + pad * 2
    total_h = header_h + label_h + top_h + pad + zoom_section_h + pad

    canvas = Image.new("RGB", (total_w, total_h), BG)
    draw = ImageDraw.Draw(canvas)
    f_title = load_font(20)
    f_sub = load_font(13)
    f_label = load_font(14)

    # Header bar
    draw.rectangle([(0, 0), (total_w, header_h)], fill=SURFACE)
    draw.line([(0, header_h - 1), (total_w, header_h - 1)], fill=ACCENT, width=2)
    draw.text((pad, 10), f"{scene['id']}  —  {scene['title']}", fill=FG, font=f_title)
    draw.text((pad, 38), f"Focus: {scene['focus']}", fill=MUTED, font=f_sub)

    # Top row: [ iPad Reference | Fold Actual ]
    top_y = header_h + pad // 2
    x_ipad = pad
    x_fold = pad + ipad_top.width + pad

    draw.text((x_ipad, top_y), f"iPad Reference ({ipad.width}x{ipad.height})", fill=ACCENT, font=f_label)
    draw.text((x_fold, top_y), f"Fold Actual ({fold.width}x{fold.height})", fill=ACCENT, font=f_label)

    img_y = top_y + label_h
    canvas.paste(ipad_top, (x_ipad, img_y))
    draw.rectangle([(x_ipad - 1, img_y - 1), (x_ipad + ipad_top.width, img_y + ipad_top.height)], outline=BORDER, width=1)

    canvas.paste(fold_top, (x_fold, img_y))
    draw.rectangle([(x_fold - 1, img_y - 1), (x_fold + fold_top.width, img_y + fold_top.height)], outline=ACCENT, width=1)

    # Bottom row: 3 pairs of 4x zoomed crops (Waybar pills, Dock icons + crosshairs, Panel/Titlebar)
    zoom_y = img_y + top_h + pad
    col_w = (content_w - pad * 2) // 3
    sub_w = (col_w - 8) // 2
    crop_h = zoom_row_h - 24

    crop_specs = [
        ("4x Waybar Pills (iPad | Fold)", (0.0, 0.0, 0.28, 0.042), (0.0, 0.0, 0.34, 0.055), False),
        ("4x Dock Icons + Centering (iPad | Fold)", (0.24, 0.935, 0.76, 1.0), (0.24, 0.905, 0.76, 1.0), True),
        ("4x Active Header / Titlebar (iPad | Fold)", (0.14, 0.08, 0.86, 0.24), (0.16, 0.05, 0.84, 0.24), False),
    ]

    for idx, (label, ipad_box, fold_box, crosshairs) in enumerate(crop_specs):
        cx = pad + idx * (col_w + pad)
        draw.text((cx, zoom_y), label, fill=FG, font=f_label)
        cy = zoom_y + label_h

        z_ipad = crop_zoom(ipad, ipad_box, sub_w, crop_h, draw_crosshairs=crosshairs)
        z_fold = crop_zoom(fold, fold_box, sub_w, crop_h, draw_crosshairs=crosshairs)

        canvas.paste(z_ipad, (cx, cy))
        draw.rectangle([(cx, cy), (cx + sub_w - 1, cy + crop_h - 1)], outline=BORDER, width=1)
        draw.text((cx + 6, cy + crop_h + 4), "iPad", fill=MUTED, font=f_sub)

        fx = cx + sub_w + 8
        canvas.paste(z_fold, (fx, cy))
        draw.rectangle([(fx, cy), (fx + sub_w - 1, cy + crop_h - 1)], outline=ACCENT, width=1)
        draw.text((fx + 6, cy + crop_h + 4), "Fold", fill=ACCENT, font=f_sub)

    out_path.parent.mkdir(parents=True, exist_ok=True)
    canvas.save(out_path, format="PNG", optimize=True)


def build_html(scenes: list[dict], out_dir: Path, html_path: Path):
    cards = []
    for s in scenes:
        sid = html.escape(s["id"])
        title = html.escape(s["title"])
        focus = html.escape(s["focus"])
        rel = f"../launch/parity/diff/{sid}.png"
        cards.append(f"""
        <section class="scene" id="{sid}">
          <div class="scene-head">
            <span class="scene-id">{sid}</span>
            <h2>{title}</h2>
            <p class="focus">{focus}</p>
          </div>
          <a href="{rel}" target="_blank">
            <img src="{rel}" alt="{sid}" loading="lazy" />
          </a>
        </section>""")

    doc = f"""<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>OPad Fold vs iPad — {len(scenes)}-Scene Visual Parity Report (Kanagawa)</title>
<style>
  :root {{ --bg:#16161d; --surface:#1f1f28; --fg:#dcd7ba; --muted:#9595a8; --accent:#7e9cd8; --border:#363646; }}
  * {{ box-sizing:border-box; }}
  body {{ margin:0; padding:24px; background:var(--bg); color:var(--fg); font-family:"JetBrains Mono", ui-monospace, monospace; }}
  header {{ border:2px solid var(--accent); background:var(--surface); padding:16px 20px; margin-bottom:24px; }}
  header h1 {{ margin:0 0 6px; font-size:1.3rem; color:var(--accent); }}
  header p {{ margin:0; color:var(--muted); font-size:0.88rem; }}
  nav {{ display:flex; flex-wrap:wrap; gap:8px; margin-top:14px; }}
  nav a {{ color:var(--fg); text-decoration:none; border:1px solid var(--border); padding:4px 8px; font-size:0.78rem; background:var(--bg); }}
  nav a:hover {{ border-color:var(--accent); color:var(--accent); }}
  .scene {{ border:1px solid var(--border); background:var(--surface); margin-bottom:24px; }}
  .scene-head {{ padding:12px 16px; border-bottom:1px solid var(--border); }}
  .scene-id {{ color:var(--accent); font-weight:700; font-size:0.82rem; }}
  .scene-head h2 {{ margin:4px 0; font-size:1rem; }}
  .focus {{ margin:0; color:var(--muted); font-size:0.8rem; }}
  .scene img {{ display:block; width:100%; height:auto; }}
</style>
</head>
<body>
<header>
  <h1>OPad Fold vs iPad — {len(scenes)}-Scene Visual Parity Diff Sheets</h1>
  <p>Kanagawa theme · Top row: [ iPad Reference | Fold Actual (816×616 dp @ 2x) ] · Bottom row: 4× zoomed Waybar pills, Dock squares with centering crosshairs, and active header/titlebar.</p>
  <nav>{"".join(f'<a href="#{html.escape(s["id"])}">{html.escape(s["id"])}</a>' for s in scenes)}</nav>
</header>
{"".join(cards)}
</body>
</html>
"""
    html_path.parent.mkdir(parents=True, exist_ok=True)
    html_path.write_text(doc, encoding="utf-8")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--manifest", required=True)
    ap.add_argument("--ipad-dir", required=True)
    ap.add_argument("--fold-dir", required=True)
    ap.add_argument("--out-dir", required=True)
    ap.add_argument("--html", required=True)
    args = ap.parse_args()

    manifest = json.loads(Path(args.manifest).read_text(encoding="utf-8"))
    scenes = manifest["scenes"]
    ipad_dir = Path(args.ipad_dir)
    fold_dir = Path(args.fold_dir)
    out_dir = Path(args.out_dir)
    html_path = Path(args.html)

    for s in scenes:
        sid = s["id"]
        ip = ipad_dir / f"{sid}.png"
        fp = fold_dir / f"{sid}.png"
        if not ip.is_file():
            raise FileNotFoundError(f"Missing iPad capture: {ip}")
        if not fp.is_file():
            raise FileNotFoundError(f"Missing Fold capture: {fp}")
        out_png = out_dir / f"{sid}.png"
        build_sheet(s, ip, fp, out_png)
        print(f"[parity-sheet] built {out_png}")

    build_html(scenes, out_dir, html_path)
    print(f"[parity-sheet] wrote report -> {html_path}")


if __name__ == "__main__":
    main()
