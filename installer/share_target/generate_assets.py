"""Generate Sparse MSIX PNG icon assets from the All Connect logo."""

from __future__ import annotations

import sys
from pathlib import Path
from PIL import Image


def main() -> int:
    if len(sys.argv) < 3:
        print("Usage: generate_assets.py <source_logo_or_ico> <assets_output_dir>")
        return 1

    src_path = Path(sys.argv[1]).resolve()
    out_dir = Path(sys.argv[2]).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    with Image.open(src_path) as img:
        rgba = img.convert("RGBA")
        # Crop transparent margin tightly if present, then pad slightly for clean Share Sheet tile framing
        bbox = rgba.getbbox()
        if bbox:
            rgba = rgba.crop(bbox)

        targets = {
            "Square44x44Logo.png": 44,
            "StoreLogo.png": 50,
            "Square150x150Logo.png": 150,
        }
        for filename, size in targets.items():
            inner = max(1, int(round(size * 0.84)))
            w, h = rgba.size
            scale = min(inner / max(1, w), inner / max(1, h))
            nw = max(1, int(round(w * scale)))
            nh = max(1, int(round(h * scale)))
            resized = rgba.resize((nw, nh), Image.Resampling.LANCZOS)
            canvas = Image.new("RGBA", (size, size), (0, 0, 0, 0))
            canvas.paste(resized, ((size - nw) // 2, (size - nh) // 2), resized)
            canvas.save(out_dir / filename, format="PNG")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
