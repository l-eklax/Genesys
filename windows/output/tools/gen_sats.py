# Спутники для фона Genesys: рисуются в 4x и уменьшаются. Нос ВСЕГДА справа. Запуск: python gen_sats.py <папка engine/bg>
import sys, math, numpy as np
from PIL import Image, ImageDraw, ImageFilter
OUT = sys.argv[1] if len(sys.argv) > 1 else '.'
SS = 4
W, H = 360, 200            # итоговый размер (после уменьшения)
def canvas(): return Image.new('RGBA', (W * SS, H * SS), (0, 0, 0, 0))
def S(v): return int(round(v * SS))
def pts(p): return [(S(x), S(y)) for x, y in p]
def lerp(a, b, t): return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(len(a)))
def hexc(h): h = h.lstrip('#'); return tuple(int(h[i:i + 2], 16) for i in (0, 2, 4))

def grad_fill(im, mask, stops, angle_deg, box):
    """заливка маски линейным градиентом по stops=[(t,(r,g,b)),...] вдоль угла внутри box"""
    x0, y0, x1, y1 = [S(v) for v in box]
    Wd, Hd = im.size
    yy, xx = np.mgrid[0:Hd, 0:Wd].astype(np.float32)
    a = math.radians(angle_deg); dx, dy = math.cos(a), math.sin(a)
    cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
    ext = abs((x1 - x0) * dx) / 2 + abs((y1 - y0) * dy) / 2 + 1e-3
    t = np.clip(((xx - cx) * dx + (yy - cy) * dy) / (2 * ext) + 0.5, 0, 1)
    ts = [s[0] for s in stops]; out = np.zeros((Hd, Wd, 3), np.float32)
    for c in range(3): out[..., c] = np.interp(t, ts, [s[1][c] for s in stops])
    layer = Image.fromarray(out.astype(np.uint8), 'RGB').convert('RGBA')
    m = np.asarray(mask.convert('L'))
    la = np.asarray(layer).copy(); la[..., 3] = m
    im.alpha_composite(Image.fromarray(la, 'RGBA'))

def poly_mask(p):
    m = Image.new('L', (W * SS, H * SS), 0); ImageDraw.Draw(m).polygon(pts(p), fill=255); return m
def rect_mask(x0, y0, x1, y1, r=0):
    m = Image.new('L', (W * SS, H * SS), 0)
    d = ImageDraw.Draw(m)
    if r: d.rounded_rectangle([S(x0), S(y0), S(x1), S(y1)], radius=S(r), fill=255)
    else: d.rectangle([S(x0), S(y0), S(x1), S(y1)], fill=255)
    return m
def ell_mask(cx, cy, rx, ry):
    m = Image.new('L', (W * SS, H * SS), 0); ImageDraw.Draw(m).ellipse([S(cx - rx), S(cy - ry), S(cx + rx), S(cy + ry)], fill=255); return m
def line(im, a, b, col, wd):
    ImageDraw.Draw(im).line([(S(a[0]), S(a[1])), (S(b[0]), S(b[1]))], fill=col, width=max(1, S(wd)))
def cyl(im, x0, y0, x1, y1, base, hi, lo, r=2):
    """горизонтальный цилиндр: градиент поперёк с бликом"""
    stops = [(0, lo), (0.22, hi), (0.45, base), (0.8, lo), (1, tuple(int(c * 0.6) for c in lo))]
    grad_fill(im, rect_mask(x0, y0, x1, y1, r), stops, 90, (x0, y0, x1, y1))
def glow(im, cx, cy, rad, col, a=200):
    g = Image.new('RGBA', im.size, (0, 0, 0, 0)); d = ImageDraw.Draw(g)
    d.ellipse([S(cx - rad), S(cy - rad), S(cx + rad), S(cy + rad)], fill=col + (a,))
    g = g.filter(ImageFilter.GaussianBlur(S(rad * 0.7))); im.alpha_composite(g)
def finish(im, name):
    im = im.resize((W, H), Image.LANCZOS)
    # лёгкая тень снизу-справа для объёма не нужна: фон тёмный; чуть подчёркиваем резкость
    im = im.filter(ImageFilter.UnsharpMask(radius=0.8, percent=70, threshold=1))
    im.save(f'{OUT}/{name}.png', optimize=True)

def solar_panel(im, x0, y0, x1, y1, cols, rows, skew=0):
    p = [(x0, y0 + skew), (x1, y0), (x1, y1), (x0, y1 + skew)]
    grad_fill(im, poly_mask(p), [(0, hexc('#0d1b4a')), (0.5, hexc('#1f3f94')), (1, hexc('#0a1740'))], 35, (x0, y0, x1, y1))
    d = ImageDraw.Draw(im)
    for c in range(1, cols):
        t = c / cols; xa = x0 + (x1 - x0) * t
        d.line([(S(xa), S(y0 + skew * (1 - t))), (S(xa), S(y1 + skew * (1 - t)))], fill=(120, 160, 235, 150), width=max(1, S(0.35)))
    for r_ in range(1, rows):
        t = r_ / rows
        d.line([(S(x0), S(y0 + skew + (y1 - y0) * t)), (S(x1), S(y0 + (y1 - y0) * t))], fill=(120, 160, 235, 150), width=max(1, S(0.35)))
    d.polygon(pts(p), outline=(205, 220, 250, 230))
    # блик по диагонали
    sh = Image.new('RGBA', im.size, (0, 0, 0, 0)); dd = ImageDraw.Draw(sh)
    dd.polygon(pts([(x0 + (x1 - x0) * .15, y0 + skew * .85), (x0 + (x1 - x0) * .35, y0 + skew * .65), (x0 + (x1 - x0) * .12, y1 + skew * .9), (x0, y1 + skew)]), fill=(200, 225, 255, 55))
    clip = poly_mask(p); sa = np.asarray(sh).copy(); sa[..., 3] = (sa[..., 3].astype(np.float32) * np.asarray(clip) / 255).astype(np.uint8)
    im.alpha_composite(Image.fromarray(sa, 'RGBA'))

# --------------------------------------------------------------------- 1. Вояджер
def voyager():
    im = canvas(); d = ImageDraw.Draw(im)
    # стрела магнитометра (длинная ферма влево)
    line(im, (118, 92), (8, 62), (150, 158, 172, 255), 1.1); line(im, (118, 98), (8, 66), (150, 158, 172, 255), 1.1)
    for i in range(11):
        t = i / 10; xa = 118 + (8 - 118) * t
        line(im, (xa, 92 + (62 - 92) * t), (xa + 5, 98 + (66 - 98) * t - 0.4 * 0), (120, 128, 142, 255), 0.5)
    cyl(im, 2, 58, 12, 70, hexc('#8d95a3'), hexc('#d9dee8'), hexc('#454c59'), 1.5)
    # РТГ-стрела вниз-влево
    line(im, (122, 120), (40, 152), (140, 146, 160, 255), 1.4)
    for k in range(3):
        xa = 62 + k * 17; ya = 144 - k * 6
        cyl(im, xa, ya, xa + 14, ya + 8, hexc('#59616f'), hexc('#aab2c0'), hexc('#2b303a'), 1.5)
        for f in range(1, 4): line(im, (xa + f * 3.4, ya), (xa + f * 3.4, ya + 8), (30, 34, 42, 255), 0.5)
    # научная платформа вверх-влево
    line(im, (128, 82), (98, 38), (150, 158, 172, 255), 1.2)
    grad_fill(im, rect_mask(88, 26, 108, 42, 2), [(0, hexc('#cfd5df')), (1, hexc('#6b7482'))], 90, (88, 26, 108, 42))
    glow(im, 98, 34, 4, (120, 180, 255), 110); d.ellipse([S(95.5), S(31.5), S(100.5), S(36.5)], fill=(20, 30, 50, 255))
    # корпус: 10-гранник сбоку, золотая фольга
    stops = [(0, hexc('#5a4824')), (0.18, hexc('#d6b866')), (0.4, hexc('#a98a45')), (0.7, hexc('#6d5629')), (1, hexc('#33280f'))]
    grad_fill(im, rect_mask(118, 78, 182, 132, 3), stops, 90, (118, 78, 182, 132))
    for i in range(1, 6): line(im, (118 + i * 64 / 6, 78), (118 + i * 64 / 6, 132), (45, 34, 14, 120), 0.6)
    d.rectangle([S(124), S(94), S(140), S(104)], fill=(25, 28, 36, 255)); d.rectangle([S(150), S(100), S(172), S(112)], fill=(210, 214, 222, 255))
    # антенна: тарелка справа, видна почти ребром-3/4
    grad_fill(im, ell_mask(236, 105, 26, 82), [(0, hexc('#9aa1ae')), (0.35, hexc('#f4f5f8')), (1, hexc('#b4bac6'))], 0, (210, 23, 262, 187))
    grad_fill(im, ell_mask(231, 105, 21, 72), [(0, hexc('#d9dde6')), (0.5, hexc('#8890a0')), (1, hexc('#5c6474'))], 0, (210, 33, 252, 177))
    d = ImageDraw.Draw(im)
    for k in (-60, -30, 0, 30, 60):
        d.line([(S(236), S(105)), (S(236 - 4), S(105 + k))], fill=(70, 78, 92, 140), width=S(0.5))
    for sx, sy in ((322 - 80, 40), (322 - 80, 170), (255, 105)):
        pass
    line(im, (186, 110), (234, 106), (130, 136, 150, 255), 1.4)
    # фидер: три опоры к рупору
    for sy in (-34, 0, 34): line(im, (236, 105 + sy * 0.9), (312, 105), (190, 196, 208, 255), 0.7)
    d.ellipse([S(308), S(101), S(317), S(109)], fill=(235, 238, 244, 255))
    glow(im, 312, 105, 6, (255, 230, 170), 120)
    # маленькие сопла + огонёк
    for yy in (84, 126): d.ellipse([S(176), S(yy), S(181), S(yy + 3)], fill=(20, 20, 24, 255))
    glow(im, 160, 126, 3, (110, 255, 190), 170); d.ellipse([S(158.7), S(124.7), S(161.3), S(127.3)], fill=(230, 255, 240, 255))
    return im

# --------------------------------------------------------------------- 2. Спутник-1
def sputnik():
    im = canvas(); d = ImageDraw.Draw(im)
    cx, cy, r = 250, 100, 36
    for ang, ln in ((-22, 232), (-8, 245), (8, 245), (22, 232)):
        a = math.radians(180 + ang * 0.0)
        x1 = cx - r * 0.7 - ln * 0.98; y1 = cy + math.sin(math.radians(ang)) * ln * 0.55 * 1.0
        line(im, (cx - r * 0.8, cy + ang * 0.7), (x1, y1), (205, 214, 228, 255), 0.9)
        line(im, (cx - r * 0.8, cy + ang * 0.7), (x1, y1), (255, 255, 255, 90), 0.3)
        cyl(im, cx - r * 0.8 - 8, cy + ang * 0.7 - 2, cx - r * 0.8 + 2, cy + ang * 0.7 + 2, hexc('#8b94a3'), hexc('#d9dee8'), hexc('#3d4350'), 1)
    # шар: радиальный градиент + блик + отражение Земли снизу
    R = S(r); big = Image.new('RGBA', (2 * R, 2 * R), (0, 0, 0, 0))
    Y, X = np.mgrid[0:2 * R, 0:2 * R].astype(np.float32); dx = (X - R * 0.62) / R; dy = (Y - R * 0.48) / R
    dist = np.sqrt(dx * dx + dy * dy)
    lum = np.clip(1.05 - dist * 0.95, 0, 1)
    col = np.zeros((2 * R, 2 * R, 3), np.float32)
    col[..., 0] = 20 + 210 * lum ** 1.5; col[..., 1] = 38 + 215 * lum ** 1.4; col[..., 2] = 60 + 195 * lum ** 1.2
    earth = np.clip((Y / (2 * R) - 0.62) * 3, 0, 1) * 0.55       # голубой отсвет планеты снизу
    col[..., 0] += earth * 15; col[..., 1] += earth * 70; col[..., 2] += earth * 120
    ring = np.sqrt(((X - R) / R) ** 2 + ((Y - R) / R) ** 2)
    alpha = (ring <= 1.0).astype(np.float32); edge = np.clip((1.0 - ring) * R / 2, 0, 1)
    col *= (0.55 + 0.45 * np.clip(1 - np.maximum(ring - 0.78, 0) * 2.6, 0, 1))[..., None]
    arr = np.dstack([np.clip(col, 0, 255), alpha * edge * 255]).astype(np.uint8)
    big = Image.fromarray(arr, 'RGBA')
    im.alpha_composite(big, (S(cx) - R, S(cy) - R))
    # шов
    d = ImageDraw.Draw(im)
    d.arc([S(cx - r), S(cy - r), S(cx + r), S(cy + r)], 290, 70, fill=(20, 30, 50, 130), width=S(0.5))
    d.ellipse([S(cx - 20), S(cy - 22), S(cx - 6), S(cy - 12)], fill=(255, 255, 255, 120))
    glow(im, cx - 14, cy - 17, 6, (255, 255, 255), 130)
    return im

# --------------------------------------------------------------------- 3. Связной с панелями
def comsat():
    im = canvas(); d = ImageDraw.Draw(im)
    solar_panel(im, 150, 4, 214, 78, 4, 6, -6); solar_panel(im, 150, 122, 214, 196, 4, 6, 6)
    line(im, (182, 78), (182, 94), (160, 168, 182, 255), 2); line(im, (182, 122), (182, 106), (160, 168, 182, 255), 2)
    # корпус в золотой фольге
    stops = [(0, hexc('#6b5320')), (0.2, hexc('#e8c773')), (0.42, hexc('#b78f3e')), (0.7, hexc('#7a5c22')), (1, hexc('#3a2a0c'))]
    grad_fill(im, rect_mask(138, 88, 236, 112, 3), stops, 90, (138, 88, 236, 112))
    rng = np.random.default_rng(3)
    for _ in range(36):
        x = rng.uniform(142, 232); y = rng.uniform(90, 110)
        line(im, (x, y), (x + rng.uniform(3, 8), y + rng.uniform(-2, 2)), (255, 232, 160, 90), 0.4)
    for i in range(1, 7): line(im, (138 + i * 14, 88), (138 + i * 14, 112), (60, 44, 14, 110), 0.5)
    # тарелка и штанга
    line(im, (236, 100), (262, 100), (170, 178, 192, 255), 1.2)
    grad_fill(im, ell_mask(272, 100, 12, 34), [(0, hexc('#a9b0bd')), (0.4, hexc('#f1f3f7')), (1, hexc('#8d95a5'))], 0, (260, 66, 284, 134))
    grad_fill(im, ell_mask(269, 100, 9, 28), [(0, hexc('#e3e7ee')), (1, hexc('#6f7888'))], 0, (260, 72, 278, 128))
    line(im, (272, 100), (296, 100), (190, 196, 208, 255), 0.8); d = ImageDraw.Draw(im); d.ellipse([S(295), S(98.5), S(299), S(101.5)], fill=(240, 240, 245, 255))
    # антенны сзади + огонёк
    line(im, (138, 96), (108, 80), (190, 198, 210, 255), 0.7); line(im, (138, 104), (108, 120), (190, 198, 210, 255), 0.7)
    for yy in (80, 120): d.ellipse([S(106.5), S(yy - 1.5), S(109.5), S(yy + 1.5)], fill=(230, 235, 245, 255))
    glow(im, 150, 100, 3, (255, 90, 80), 190); d.ellipse([S(148.8), S(98.8), S(151.2), S(101.2)], fill=(255, 220, 210, 255))
    return im

# --------------------------------------------------------------------- 4. Телескоп (Хаббл-подобный)
def hubble():
    im = canvas(); d = ImageDraw.Draw(im)
    solar_panel(im, 150, 8, 196, 80, 3, 7, -4); solar_panel(im, 150, 120, 196, 192, 3, 7, 4)
    line(im, (173, 80), (173, 90), (150, 158, 172, 255), 1.6); line(im, (173, 120), (173, 110), (150, 158, 172, 255), 1.6)
    cyl(im, 52, 82, 130, 118, hexc('#9aa3b2'), hexc('#eef1f6'), hexc('#4b5262'), 3)         # хвостовой отсек
    cyl(im, 126, 88, 306, 112, hexc('#aeb6c4'), hexc('#f6f8fb'), hexc('#555d6e'), 3)        # тубус
    for x in (150, 196, 242): line(im, (x, 88), (x, 112), (70, 76, 90, 120), 0.5)
    # золотистая секция
    grad_fill(im, rect_mask(210, 88, 232, 112, 1), [(0, hexc('#6b5320')), (0.25, hexc('#e8c773')), (0.6, hexc('#a07c33')), (1, hexc('#3a2a0c'))], 90, (210, 88, 232, 112))
    # апертура: тёмное кольцо и «бленда»
    cyl(im, 292, 84, 312, 116, hexc('#7d8697'), hexc('#cdd3de'), hexc('#363c49'), 3)
    grad_fill(im, ell_mask(312, 100, 5, 16), [(0, hexc('#0b0f18')), (1, hexc('#1b2433'))], 0, (307, 84, 317, 116))
    d = ImageDraw.Draw(im); d.arc([S(306), S(85), S(318), S(115)], 0, 360, fill=(230, 235, 245, 255), width=S(0.7))
    # антенны
    line(im, (160, 88), (134, 70), (200, 206, 218, 255), 0.7); line(im, (160, 112), (134, 130), (200, 206, 218, 255), 0.7)
    grad_fill(im, ell_mask(132, 68, 4, 6), [(0, hexc('#ffffff')), (1, hexc('#9aa1ae'))], 0, (128, 62, 136, 74))
    grad_fill(im, ell_mask(132, 132, 4, 6), [(0, hexc('#ffffff')), (1, hexc('#9aa1ae'))], 0, (128, 126, 136, 138))
    glow(im, 60, 100, 3, (110, 255, 190), 170); d.ellipse([S(58.8), S(98.8), S(61.2), S(101.2)], fill=(230, 255, 240, 255))
    return im

for fn, name in ((voyager, 'sat_voyager'), (sputnik, 'sat_sputnik'), (comsat, 'sat_comsat'), (hubble, 'sat_hubble')):
    finish(fn(), name)
print('sats ok')
