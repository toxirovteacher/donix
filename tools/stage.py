"""Cut each AI-enlarged dish out of its menu background and set it on one dark 'grill' stage (960x720)."""
import numpy as np, os, sys
from PIL import Image, ImageFilter, ImageDraw
from scipy import ndimage as ndi

W, H = 960, 720
STAGE_EDGE = np.array([22, 19, 17], np.float32)      # #161311, the card colour, so photo and card are one surface
STAGE_GLOW = np.array([92, 38, 14], np.float32)       # warm ember in the middle

def hsv(a):
    r, g, b = a[..., 0], a[..., 1], a[..., 2]
    mx = a.max(-1); mn = a.min(-1); d = mx - mn + 1e-6
    h = np.where(mx == r, ((g - b) / d) % 6, np.where(mx == g, (b - r) / d + 2, (r - g) / d + 4)) * 60
    s = np.where(mx > 0, (mx - mn) / (mx + 1e-6), 0)
    return h, s, mx

def cutout(img, bright_only=False):
    a = np.asarray(img.convert('RGB')).astype(np.float32) / 255.0
    h, s, v = hsv(a)
    border = np.concatenate([a[0], a[-1], a[:, 0], a[:, -1]])
    bh, bs, bv = hsv(border[None])[0][0], hsv(border[None])[1][0], hsv(border[None])[2][0]
    white_bg = np.median(bs) < 0.2
    if white_bg:   # white menu card: bright and colourless (soft grey shadows count as background too)
        cand = (s < 0.14) & (v > 0.72)
    else:          # orange menu board: that hue, very saturated (its darker shadows included)
        cand = (h > 15) & (h < 32) & (s > 0.90) & (v > 0.40) & (a[..., 2] < 0.09)   # the board has almost no blue; bread does
        if bright_only: cand &= v > 0.88   # crusty bread as orange as the board: only the bright board is background
    lab, n = ndi.label(cand)
    edge_ids = np.unique(np.concatenate([lab[0], lab[-1], lab[:, 0], lab[:, -1]]))
    bg = np.isin(lab, edge_ids[edge_ids > 0])
    fg = ~bg
    fg = ndi.binary_opening(fg, iterations=2)
    fg = ndi.binary_fill_holes(fg)
    # keep the big pieces only (drops specks)
    lab2, n2 = ndi.label(fg)
    if n2:
        sizes = ndi.sum(fg, lab2, range(1, n2 + 1)); keep = np.isin(lab2, 1 + np.where(sizes > 0.004 * fg.size)[0])
        fg = keep
    fg = ndi.binary_erosion(fg, iterations=2)          # trims the white/orange fringe
    alpha = Image.fromarray((fg * 255).astype(np.uint8)).filter(ImageFilter.GaussianBlur(1.3))
    out = img.convert('RGBA'); out.putalpha(alpha)
    bb = alpha.point(lambda x: 255 if x > 20 else 0).getbbox()
    return out.crop(bb) if bb else out

def stage():
    yy, xx = np.mgrid[0:H, 0:W].astype(np.float32)
    d = np.sqrt(((xx - W / 2) / (W * 0.55)) ** 2 + ((yy - H * 0.56) / (H * 0.55)) ** 2)
    t = np.clip(1 - d, 0, 1) ** 1.6
    a = STAGE_EDGE[None, None] * (1 - t[..., None]) + STAGE_GLOW[None, None] * t[..., None]
    return Image.fromarray(a.round().astype(np.uint8), 'RGB')

def place(cut, fit_w=0.80, fit_h=0.74):
    base = stage().convert('RGBA')
    s = min(W * fit_w / cut.width, H * fit_h / cut.height)
    cut = cut.resize((round(cut.width * s), round(cut.height * s)), Image.LANCZOS)
    x, y = (W - cut.width) // 2, (H - cut.height) // 2 + 18
    # soft floor glow and contact shadow under the dish
    glow = Image.new('L', (W, H), 0); g = ImageDraw.Draw(glow)
    g.ellipse((x + cut.width * 0.08, y + cut.height * 0.78, x + cut.width * 0.92, y + cut.height * 1.08), fill=150)
    glow = glow.filter(ImageFilter.GaussianBlur(38))
    base = Image.composite(Image.new('RGBA', (W, H), (232, 70, 30, 255)), base, glow.point(lambda v: int(v * 0.55)))
    sh = Image.new('L', (W, H), 0); sh.paste(cut.getchannel('A'), (x, y + 14))
    sh = sh.filter(ImageFilter.GaussianBlur(16)).point(lambda v: int(v * 0.55))
    base = Image.composite(Image.new('RGBA', (W, H), (0, 0, 0, 255)), base, sh)
    base.alpha_composite(cut, (x, y))
    return base.convert('RGB')

if __name__ == '__main__':
    src, dst = sys.argv[1], sys.argv[2]
    os.makedirs(dst, exist_ok=True); os.makedirs('cut', exist_ok=True)
    for f in sorted(os.listdir(src)):
        if not f.endswith('.png'): continue
        k = f[:-4]
        c = cutout(Image.open(os.path.join(src, f)), bright_only=(k == 'haggi'))
        c.save(f'cut/{k}.png')
        place(c).save(os.path.join(dst, k + '.webp'), 'WEBP', quality=84, method=6)
        print(k, c.size)
