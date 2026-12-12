#!/usr/bin/env python3
"""把品牌 Logo 生成 iOS AppIcon 全套尺寸（含 1024 市场图）。

用法（在 ios-app 目录下执行）：

    python3 scripts/make_appicon.py --src logo.png            # 只生成预览，不动工程
    python3 scripts/make_appicon.py --src logo.png --write    # 直接写入 AppIcon.appiconset
    python3 scripts/make_appicon.py --svg path/to/logo.svg --write

要点：
- iOS 应用图标不允许带透明通道，透明部分统一合到底色（默认白底）。
- 不要自己做圆角，iOS 会自动裁；自己裁会出现二次圆角的脏边。
- 等比缩放居中，四周留 white margin（--margin，默认 8%）。
"""
import argparse, json, pathlib, shutil, subprocess, sys
from PIL import Image, ImageDraw

SIZES = [
    ("AppIcon-20@2x.png", 40), ("AppIcon-20@3x.png", 60),
    ("AppIcon-29@2x.png", 58), ("AppIcon-29@3x.png", 87),
    ("AppIcon-40@2x.png", 80), ("AppIcon-40@3x.png", 120),
    ("AppIcon-60@2x.png", 120), ("AppIcon-60@3x.png", 180),
    ("AppIcon-76.png", 76), ("AppIcon-76@2x.png", 152),
    ("AppIcon-83.5@2x.png", 167), ("AppIcon-1024.png", 1024),
]
MASTER = 1024
ROOT = pathlib.Path(__file__).resolve().parent.parent
ICONSET = ROOT / "CloudInventory/Assets.xcassets/AppIcon.appiconset"


def render_svg(svg_path: pathlib.Path, out: pathlib.Path, box: int) -> pathlib.Path:
    """用 chromium 把 svg 渲染成透明底 png（PIL 读不了 svg）。"""
    html = f"""<html><body style="margin:0;background:transparent">
<div style="width:{MASTER}px;height:{MASTER}px;display:flex;align-items:center;justify-content:center;background:transparent">
{svg_path.read_text().replace('viewBox="0 0 64 64"', f'viewBox="0 0 64 64" width="{box}" height="{box}"')}
</div></body></html>"""
    tmp_html = out.with_suffix(".html")
    tmp_html.write_text(html)
    code = f"""
import asyncio
from playwright.async_api import async_playwright
async def main():
    async with async_playwright() as p:
        b = await p.chromium.launch(executable_path="/usr/local/bin/chromium", args=["--no-sandbox"])
        ctx = await b.new_context(viewport={{"width":{MASTER},"height":{MASTER}}})
        pg = await ctx.new_page()
        await pg.goto("file://{tmp_html}")
        await pg.wait_for_timeout(250)
        await pg.locator("div").first.screenshot(path="{out}", omit_background=True)
        await b.close()
asyncio.run(main())
"""
    subprocess.run([sys.executable, "-c", code], check=True)
    tmp_html.unlink(missing_ok=True)
    return out


def build_master(src: pathlib.Path, bg: str, margin: float) -> Image.Image:
    im = Image.open(src).convert("RGBA")
    # 按内容裁掉多余透明边，保证不同来源的图看起来一样大
    bbox = im.getbbox()
    if bbox:
        im = im.crop(bbox)
    inner = int(MASTER * (1 - margin * 2))
    scale = min(inner / im.width, inner / im.height)
    im = im.resize((max(1, round(im.width * scale)), max(1, round(im.height * scale)), ), Image.LANCZOS)
    # 不透明底：iOS 图标带 alpha 会被系统拒/转黑
    canvas = Image.new("RGBA", (MASTER, MASTER), bg)
    canvas.alpha_composite(im, ((MASTER - im.width) // 2, (MASTER - im.height) // 2))
    return canvas.convert("RGB")


def preview(master: Image.Image, out: pathlib.Path) -> pathlib.Path:
    """做一张对照图：1024/180/120/60/40 五个尺寸，带 iOS 圆角，方便肉眼验收。"""
    tiles = [(1024, 300), (180, 140), (120, 96), (60, 60), (40, 44)]
    gap, pad = 28, 40
    w = pad * 2 + sum(t[1] for t in tiles) + gap * (len(tiles) - 1)
    h = pad * 2 + max(t[1] for t in tiles) + 46
    sheet = Image.new("RGB", (w, h), "#f1f5f9")
    x = pad
    draw = ImageDraw.Draw(sheet)
    for size, shown in tiles:
        tile = master.resize((shown, shown), Image.LANCZOS)
        mask = Image.new("L", (shown, shown), 0)
        ImageDraw.Draw(mask).rounded_rectangle(
            (0, 0, shown - 1, shown - 1), radius=int(shown * 0.225), fill=255)
        sheet.paste(tile, (x, pad), mask)
        draw.text((x, pad + shown + 14), f"{size}px", fill="#64748b")
        x += shown + gap
    sheet.save(out)
    return out


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--src", help="logo 图片（png/jpg），也支持 data:image/... 的 txt 文件")
    ap.add_argument("--svg", help="logo 矢量文件（用 chromium 渲染）")
    ap.add_argument("--bg", default="#ffffff", help="底色，默认白；透明 logo 会铺这个底")
    ap.add_argument("--margin", type=float, default=0.08, help="四周留白比例，默认 0.08")
    ap.add_argument("--write", action="store_true", help="写入工程 AppIcon.appiconset")
    args = ap.parse_args()

    tmp = pathlib.Path("/tmp/appicon-src.png")
    if args.svg:
        render_svg(pathlib.Path(args.svg), tmp, box=int(MASTER * (1 - args.margin * 2)))
        src = tmp
    elif args.src:
        p = pathlib.Path(args.src)
        if p.suffix == ".txt" or p.read_text(errors="ignore").startswith("data:image"):
            import base64, re
            raw = p.read_text()
            data = re.sub(r"^data:image/[a-z+]+;base64,", "", raw.strip())
            tmp.write_bytes(base64.b64decode(data))
            src = tmp
        else:
            src = p
    else:
        ap.error("需要 --src 或 --svg")

    master = build_master(src, args.bg, args.margin)
    outp = pathlib.Path("/tmp/appicon-preview.png")
    print("预览：", preview(master, outp))

    if args.write:
        for name, px in SIZES:
            master.resize((px, px), Image.LANCZOS).save(ICONSET / name)
        print(f"已写入 {len(SIZES)} 个尺寸到 {ICONSET}")
        print("提示：在 Mac 上跑 ./make_unsigned_ipa.sh 重新出 IPA，图标才会生效。")


if __name__ == "__main__":
    main()
