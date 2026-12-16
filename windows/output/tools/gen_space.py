# Генератор фона и спутников Genesys (numpy + scipy + Pillow). Запуск: python gen_space.py <папка engine/bg>
import sys, numpy as np
from PIL import Image, ImageDraw, ImageFilter
from scipy.ndimage import map_coordinates, gaussian_filter
OUT = sys.argv[1] if len(sys.argv) > 1 else '.'

def fbm(h, w, rng, oct=6, base=160, pers=0.55):
    out = np.zeros((h, w), np.float32); amp = 1.0; tot = 0
    for o in range(oct):
        s = max(2, int(base / (2 ** o)))
        g = rng.random((h // s + 3, w // s + 3)).astype(np.float32)
        im = Image.fromarray(g, 'F').resize((w + 2 * s, h + 2 * s), Image.BICUBIC)
        a = np.asarray(im)[s:s + h, s:s + w]
        out += a * amp; tot += amp; amp *= pers
    return out / tot

def warp(f, rng, strength=60, base=200):
    h, w = f.shape
    dx = (fbm(h, w, rng, 4, base) - 0.5) * 2 * strength
    dy = (fbm(h, w, rng, 4, base) - 0.5) * 2 * strength
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    return map_coordinates(f, [yy + dy, xx + dx], order=1, mode='reflect')

def norm(a, lo=0.0, hi=1.0):
    a = (a - a.min()) / (a.max() - a.min() + 1e-6); return np.clip((a - lo) / (hi - lo), 0, 1)

def smooth(x, a, b): t = np.clip((x - a) / (b - a), 0, 1); return t * t * (3 - 2 * t)

# ------------------------------------------------------------------ туманность
def nebula(w, h, seed):
    rng = np.random.default_rng(seed)
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32); xn = xx / w; yn = yy / h
    img = np.zeros((h, w, 3), np.float32)
    base = np.array([2, 4, 10], np.float32) / 255 + (np.array([4, 8, 20], np.float32) / 255) * yn[..., None]
    img += base
    # крупные облака (3 цвета), каждое по своей маске
    def cloud(col, cx, cy, rx, ry, gain, seed2, pw=2.2):
        r2 = np.random.default_rng(seed2)
        n = warp(fbm(h, w, r2, 6, 220), r2, 90)
        n = norm(n)
        mask = np.exp(-(((xn - cx) / rx) ** 2 + ((yn - cy) / ry) ** 2))
        v = np.clip(n * 1.25 - 0.28, 0, 1) ** pw * mask
        return v[..., None] * np.array(col, np.float32) / 255 * gain
    img += cloud((40, 70, 190), 0.25, 0.22, 0.55, 0.35, 1.5, seed + 1)
    img += cloud((90, 45, 150), 0.80, 0.55, 0.60, 0.32, 1.25, seed + 2)
    img += cloud((20, 120, 130), 0.70, 0.12, 0.45, 0.22, 1.1, seed + 3)
    img += cloud((200, 90, 35), 0.90, 0.08, 0.30, 0.16, 0.95, seed + 4, 2.6)
    img += cloud((60, 90, 210), 0.35, 0.72, 0.55, 0.28, 0.9, seed + 5)
    # волокна (ridged noise), как на референсе
    r3 = np.random.default_rng(seed + 9)
    f1 = warp(fbm(h, w, r3, 7, 130), r3, 110, 150)
    ridge = 1 - np.abs(2 * norm(f1) - 1); ridge = ridge ** 6
    m = norm(warp(fbm(h, w, r3, 5, 260), r3, 80))
    fil = ridge * smooth(m, 0.38, 0.75)
    img += fil[..., None] * np.array([150, 175, 255], np.float32) / 255 * 0.85
    # тёплые прожилки
    f2 = warp(fbm(h, w, r3, 7, 150), r3, 120, 160)
    ridge2 = (1 - np.abs(2 * norm(f2) - 1)) ** 8
    m2 = smooth(norm(warp(fbm(h, w, r3, 5, 300), r3, 80)), 0.55, 0.85) * np.exp(-(((xn - 0.85) / 0.5) ** 2 + ((yn - 0.15) / 0.35) ** 2))
    img += (ridge2 * m2)[..., None] * np.array([255, 150, 90], np.float32) / 255 * 0.9
    # тёмные пылевые полосы
    d = norm(warp(fbm(h, w, r3, 6, 180), r3, 100))
    img *= (1 - 0.55 * smooth(d, 0.55, 0.8))[..., None]
    # блум
    bl = np.stack([gaussian_filter(img[..., c], 14) for c in range(3)], -1)
    img = img + bl * 0.55
    img = img / (1 + img * 0.55)        # мягкий тонемаппинг
    # мягкая виньетка
    vg = 1 - 0.55 * (((xn - 0.5) / 0.75) ** 2 + ((yn - 0.45) / 0.8) ** 2)
    img *= np.clip(vg, 0.35, 1)[..., None]
    img = np.clip(img * 0.82, 0, 1) ** 0.95
    return img

def detail(img, seed=77):
    h, w, _ = img.shape
    rng = np.random.default_rng(seed)
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32); xn = xx / w; yn = yy / h
    col = lambda *c: np.array(c, np.float32) / 255
    # млечный путь по диагонали с тёмными прожилками
    d = (yn - 0.52) * 0.85 + (xn - 0.5) * 0.55 + (fbm(h, w, rng, 5, 200) - 0.5) * 0.22
    band = np.exp(-(d / 0.11) ** 2)
    clump = norm(warp(fbm(h, w, rng, 8, 90, 0.68), rng, 45, 90))
    img = img + (band * smooth(clump, 0.35, 0.85))[..., None] * col(150, 135, 185) * 0.55
    lane = (1 - np.abs(2 * norm(warp(fbm(h, w, rng, 7, 90, 0.65), rng, 60, 110)) - 1)) ** 4
    img *= (1 - 0.6 * lane * np.exp(-(d / 0.07) ** 2))[..., None]
    # мелкая клочковатость газа
    fine = norm(warp(fbm(h, w, rng, 8, 60, 0.7), rng, 25, 60))
    img *= (0.78 + 0.5 * fine)[..., None]
    # звёздная пыль (гуще в полосе)
    n = 14000
    py = rng.integers(0, h, n); px = rng.integers(0, w, n)
    keep = rng.random(n) < 0.25 + 0.75 * band[py, px]
    val = (rng.random(n) ** 3 * 0.75 + 0.12) * keep
    tint = np.array([col(180, 200, 255), col(255, 255, 255), col(255, 200, 150)])[rng.integers(0, 3, n)]
    np.add.at(img, (py, px), val[:, None] * tint)
    # далёкая спиральная галактика
    gx, gy = (xx - w * 0.17), (yy - h * 0.40)
    u = gx * 0.87 + gy * 0.5; v = (-gx * 0.5 + gy * 0.87) * 2.4
    r = np.sqrt(u * u + v * v) + 1e-3
    arms = 0.5 + 0.5 * np.cos(2 * np.arctan2(v, u) - r * 0.22)
    img += (np.exp(-r / 17) * (0.25 + 0.75 * arms ** 2))[..., None] * col(170, 190, 255) * 0.9
    img += np.exp(-(r / 4.5) ** 2)[..., None] * col(255, 230, 200)
    # планета с кольцом (справа, за карточками не теряется)
    cx, cy, R = w * 0.83, h * 0.36, 30.0
    X, Y = xx - cx, yy - cy; dist = np.sqrt(X * X + Y * Y)
    disc = np.clip(R - dist, 0, 1)
    nz = np.sqrt(np.clip(1 - (dist / R) ** 2, 0, 1))
    light = np.clip(-X / R * 0.65 - Y / R * 0.5 + nz * 0.45, 0, 1)
    stripes = 0.82 + 0.18 * np.sin(Y * 0.42 + fbm(h, w, rng, 4, 40) * 7)
    body = col(95, 130, 210) * (0.07 + light * stripes)[..., None]
    img = img * (1 - disc[..., None]) + body * disc[..., None]
    img += (np.exp(-((dist - R) / 2.5) ** 2) * np.clip(light + 0.25, 0, 1))[..., None] * col(90, 160, 255) * 0.45
    ru = X * 0.94 - Y * 0.34; rv = (X * 0.34 + Y * 0.94) * 3.6
    rr = np.sqrt(ru * ru + rv * rv)
    ring = smooth(rr, 40, 44) * (1 - smooth(rr, 57, 62)) * (0.6 + 0.4 * np.sin(rr * 1.3))
    ring *= 1 - disc * (rv < 0)
    img = img * (1 - 0.6 * ring[..., None]) + col(200, 190, 215) * (0.6 * ring)[..., None]
    return np.clip(img, 0, 1)

def glow_layer(w, h, seed=91):
    rng = np.random.default_rng(seed)
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32); xn = xx / w; yn = yy / h
    tex = norm(warp(fbm(h, w, rng, 7, 100, 0.65), rng, 70, 130))
    rgb = np.zeros((h, w, 3), np.float32); al = np.zeros((h, w), np.float32)
    for x, y, r, c in [(.18, .16, .2, (90, 150, 255)), (.86, .56, .22, (190, 90, 255)), (.72, .10, .15, (255, 140, 70)),
                       (.12, .62, .18, (40, 220, 210)), (.52, .33, .24, (70, 110, 255))]:
        a = np.exp(-(((xn - x) ** 2 + (yn - y) ** 2) / r ** 2)) * smooth(tex, 0.4, 0.9)
        rgb += a[..., None] * np.array(c, np.float32) / 255; al += a
    rgb /= np.maximum(al[..., None], 1e-4)
    return (np.dstack([np.clip(rgb, 0, 1), np.clip(al * 0.6, 0, 1)]) * 255).astype(np.uint8)

def galaxy(w, h, seed=5):
    rng = np.random.default_rng(seed)
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    col = lambda *c: np.array(c, np.float32) / 255
    img = np.zeros((h, w, 3), np.float32) + col(1, 2, 5)
    a = np.radians(-28); R = 255.0
    X, Y = xx - w * 0.86, yy - h * 0.135
    u = (X * np.cos(a) + Y * np.sin(a)) / R
    v = (-X * np.sin(a) + Y * np.cos(a)) / (R * 0.36)
    u = u + (fbm(h, w, rng, 5, 120) - 0.5) * 0.16; v = v + (fbm(h, w, rng, 5, 120) - 0.5) * 0.3
    r = np.sqrt(u * u + v * v) + 1e-4; th = np.arctan2(v, u)
    swirl = th - 3.6 * np.log(r + 0.08)
    arms = (0.5 + 0.5 * np.cos(2 * swirl)) ** 2
    clump = norm(warp(fbm(h, w, rng, 8, 70, 0.7), rng, 30, 70))
    disk = np.exp(-(r / 0.62) ** 2)
    dens = disk * (0.35 + 0.65 * arms) * (0.45 + 1.1 * clump)
    t = smooth(r, 0.12, 0.85)[..., None]
    img += dens[..., None] * ((1 - t) * col(215, 165, 165) + t * col(95, 135, 215)) * 0.85
    lane = (0.5 + 0.5 * np.cos(2 * swirl + 1.5)) ** 6 * smooth(clump, 0.25, 0.75) * smooth(r, 0.1, 0.25) * disk
    img *= (1 - 0.72 * lane)[..., None]
    img += (np.exp(-(r / 0.2) ** 2) * 0.55)[..., None] * col(255, 215, 185) + np.exp(-(r / 0.075) ** 2)[..., None] * col(255, 248, 230) * 0.9
    # детали: мелкое зерно газа, рваные прожилки пыли, розовые области, скопления
    grain = norm(warp(fbm(h, w, rng, 6, 24, 0.8), rng, 10, 30))
    img += (dens * smooth(grain, 0.5, 0.85))[..., None] * col(190, 200, 255) * 0.45
    thin = (1 - np.abs(2 * norm(warp(fbm(h, w, rng, 7, 48, 0.7), rng, 35, 60)) - 1)) ** 7
    img *= (1 - 0.6 * thin * disk * smooth(r, 0.12, 0.3))[..., None]
    def dots(k, weight):
        pr = weight.ravel().astype(np.float64); i = rng.choice(w * h, k, p=pr / pr.sum())
        return i // w, i % w
    m = np.zeros((h, w), np.float32)
    ky, kx = dots(170, dens * arms * smooth(r, 0.2, 0.45)); m[ky, kx] = 1
    img += (gaussian_filter(m, 1.0) * 3.0)[..., None] * col(255, 110, 170)
    m[:] = 0; ky, kx = dots(420, dens * arms * smooth(r, 0.25, 0.5)); m[ky, kx] = 1
    img += (gaussian_filter(m, 0.8) * 3.5)[..., None] * col(150, 200, 255)
    # далёкие мини-галактики
    for _ in range(14):
        gx, gy, an = rng.random() * w, rng.random() * h * 0.75, rng.random() * 3.14
        U = (xx - gx) * np.cos(an) + (yy - gy) * np.sin(an); V = -(xx - gx) * np.sin(an) + (yy - gy) * np.cos(an)
        s1 = 1.6 + 3 * rng.random()
        img += (np.exp(-((U / s1) ** 2 + (V / (s1 * 0.35)) ** 2)) * 0.5)[..., None] * col(210, 200, 225)
    # еле заметная дымка в глубине
    haze = smooth(norm(warp(fbm(h, w, rng, 7, 220, 0.62), rng, 90)), 0.52, 0.95)
    img += haze[..., None] * col(40, 55, 110) * 0.22
    # яркие звёзды с лучами
    for _ in range(26):
        gx, gy, b = rng.random() * w, rng.random() * h, 0.35 + 0.65 * rng.random() ** 2
        dx, dy = np.abs(xx - gx), np.abs(yy - gy)
        g = np.exp(-(dx * dx + dy * dy) / 2.2) + 0.45 * (np.exp(-dy * 1.8 - dx / 6) + np.exp(-dx * 1.8 - dy / 6))
        img += (g * b)[..., None] * (col(190, 215, 255) if rng.random() < 0.7 else col(255, 210, 160))
    # два спутника галактики
    for px, py, rx, ry in [(.20, .17, 6, 6), (.74, .57, 8, 15)]:
        q = ((xx - w * px) / rx) ** 2 + ((yy - h * py) / ry) ** 2
        img += (np.exp(-q) + 0.35 * np.exp(-q / 6))[..., None] * col(220, 228, 255)
    # звёзды: тысячи точек, гуще внутри диска
    n = 24000
    px = rng.integers(0, w, n); py = rng.integers(0, h, n)
    extra = rng.choice(w * h, 22000, p=(dens / dens.sum()).ravel().astype(np.float64) / (dens / dens.sum()).ravel().astype(np.float64).sum())
    px = np.concatenate([px, extra % w]); py = np.concatenate([py, extra // w])
    val = rng.random(len(px)) ** 4 * 0.95 + 0.07
    tint = np.array([col(175, 200, 255), col(255, 255, 255), col(255, 205, 165)])[rng.integers(0, 3, len(px))]
    np.add.at(img, (py, px), val[:, None] * tint)
    bl = np.stack([gaussian_filter(img[..., c], 7) for c in range(3)], -1)
    return np.clip(img + bl * 0.3, 0, 1)

def rtx(img, seed=123):
    h, w, _ = img.shape
    rng = np.random.default_rng(seed)
    yy, xx = np.mgrid[0:h, 0:w].astype(np.float32)
    col = lambda *c: np.array(c, np.float32) / 255
    cx, cy = w * 0.86, h * 0.135          # источник света: ядро галактики
    # объёмные лучи из ядра
    ang = np.arctan2(yy - cy, xx - cx); d = np.hypot(xx - cx, yy - cy)
    prof = gaussian_filter(rng.random(720).astype(np.float32), 4, mode='wrap'); prof = norm(prof) ** 3
    ray = np.interp(ang, np.linspace(-np.pi, np.pi, 720), prof) * np.exp(-d / 330) * smooth(d, 20, 90)
    img = img + ray[..., None] * col(150, 165, 230) * 0.24
    # тёмные облака с подсвеченной кромкой (тени)
    n = norm(warp(fbm(h, w, rng, 7, 170, 0.62), rng, 70))
    zone = np.exp(-(((xx - w * 0.12) / (w * 0.5)) ** 2 + ((yy - h * 0.52) / (h * 0.2)) ** 2))
    dens = smooth(n * (0.55 + 0.75 * zone), 0.5, 0.8)
    lit = np.clip(dens - map_coordinates(dens, [yy - 11, xx + 11], order=1, mode='nearest'), 0, 1)
    img = img * (1 - 0.75 * dens)[..., None] + (dens * 0.11)[..., None] * col(70, 70, 130) + gaussian_filter(lit, 1.2)[..., None] * col(120, 160, 255) * 0.75
    # шар с освещением и тенью
    def sphere(img, px, py, R, base, rough, atm):
        X, Y = xx - px, yy - py; q = np.hypot(X, Y)
        nz = np.sqrt(np.clip(1 - (q / R) ** 2, 0, 1))
        lx, ly = cx - px, cy - py; L = np.hypot(lx, ly); lx, ly = lx / L * 0.85, ly / L * 0.85
        light = np.clip(X / R * lx + Y / R * ly + nz * 0.25, 0, 1)
        tex = norm(fbm(h, w, rng, 7, max(8, int(R * 0.8)), 0.68))
        body = col(*base) * (0.03 + light * (1 - rough + rough * 2 * tex))[..., None]
        a = np.clip(R - q, 0, 1)[..., None]
        img = img * (1 - a) + body * a
        if atm:
            side = np.clip((X * lx + Y * ly) / (q + 1e-3) + 0.25, 0, 1)
            img = img + ((np.exp(-((q - R) / 3) ** 2) + 0.35 * np.exp(-np.clip(q - R, 0, None) / 16) * (q > R)) * side)[..., None] * col(90, 170, 255) * 0.8
        return img
    for px, py, R in [(.22, .375, 9), (.27, .40, 4), (.17, .53, 6), (.93, .58, 13), (.88, .61, 5)]:
        img = sphere(img, w * px, h * py, R, (165, 140, 125), 0.8, False)
    # звёзды разного размера: ореол, лучи, диагональные лучики у крупных
    def star(px, py, s, c):
        nonlocal img
        dx, dy = xx - px, yy - py; r2 = dx * dx + dy * dy
        g = np.exp(-r2 / (2 * s * s)) * 1.3 + 0.22 * np.exp(-np.sqrt(r2) / (s * 4))
        g += 0.6 * (np.exp(-np.abs(dy) * 1.5 - np.abs(dx) / (s * 9)) + np.exp(-np.abs(dx) * 1.5 - np.abs(dy) / (s * 9)))
        if s > 2.4:
            u, v = (dx + dy) * 0.707, (dx - dy) * 0.707
            g += 0.25 * (np.exp(-np.abs(v) * 1.8 - np.abs(u) / (s * 4)) + np.exp(-np.abs(u) * 1.8 - np.abs(v) / (s * 4)))
        img = img + g[..., None] * col(*c)
    star(w * 0.19, h * 0.24, 4.6, (180, 210, 255))
    star(w * 0.90, h * 0.40, 3.0, (255, 205, 150))
    star(w * 0.30, h * 0.64, 2.6, (200, 220, 255))
    for _ in range(38):
        star(rng.random() * w, rng.random() * h * 0.85, 0.7 + 1.4 * rng.random() ** 2,
             [(175, 205, 255), (255, 250, 240), (255, 195, 140)][rng.integers(0, 3)])
    # блики объектива по линии от яркой звезды
    for t, R, c in [(0.35, 14, (90, 140, 255)), (0.6, 7, (150, 110, 255)), (0.95, 24, (70, 190, 210))]:
        q = np.hypot(xx - (w * 0.19 + t * w * 0.34), yy - (h * 0.24 + t * h * 0.19))
        img = img + ((np.clip(R - q, 0, 1) * 0.35 + np.exp(-((q - R) / 1.4) ** 2)) * 0.1)[..., None] * col(*c)
    # свечение (bloom)
    hi = np.clip(img - 0.5, 0, 1)
    img = img + np.stack([gaussian_filter(hi[..., k], 9) for k in range(3)], -1) * 0.8
    return np.clip(img, 0, 1)

def stars_layer(w, h, n, seed, rmin, rmax, spikes=0, warm=0.15, dim=1.0):
    rng = np.random.default_rng(seed)
    acc = np.zeros((h, w, 3), np.float32); al = np.zeros((h, w), np.float32)
    for i in range(n):
        x = rng.random() * w; y = rng.random() * h
        mag = rng.random() ** 3.2                         # мало ярких, много тусклых
        s = rmin + (rmax - rmin) * mag
        inten = (0.25 + 0.75 * mag) * dim
        t = rng.random()
        col = np.array([170, 195, 255]) if t < 0.55 else (np.array([255, 245, 235]) if t < 1 - warm else np.array([255, 190, 130]))
        col = col / 255.0
        R = int(max(2, s * 3.2 + (10 if i < spikes else 0)))
        ys = np.arange(-R, R + 1); xs = np.arange(-R, R + 1)
        X, Y = np.meshgrid(xs, ys); ix = int(round(x)); iy = int(round(y))
        fx = x - ix; fy = y - iy
        g = np.exp(-(((X - fx) ** 2 + (Y - fy) ** 2) / (2 * s * s)))
        if i < spikes:
            L = R
            sp = np.exp(-np.abs(Y - fy) * 1.6) * np.exp(-np.abs(X - fx) / (L * 0.45)) + np.exp(-np.abs(X - fx) * 1.6) * np.exp(-np.abs(Y - fy) / (L * 0.45))
            g = g + 0.35 * sp
        g = g * inten
        gy = (iy + ys) % h; gx = (ix + xs) % w
        GX, GY = np.meshgrid(gx, gy)
        np.add.at(al, (GY, GX), g)
        for c in range(3): np.add.at(acc[..., c], (GY, GX), g * col[c])
    al = np.clip(al, 0, 1)
    rgb = np.where(al[..., None] > 1e-4, acc / np.maximum(acc.max(axis=2, keepdims=True), 1e-4) * 1.0, 0)
    colr = np.clip(acc / np.maximum(al[..., None], 1e-4), 0, 1)
    out = np.dstack([colr, al])
    return (out * 255).astype(np.uint8)

if __name__ == '__main__' and 'sprites_only' not in sys.argv:
    img = rtx(galaxy(620, 940))
    Image.fromarray((img * 255).astype(np.uint8)).save(OUT + '/space.jpg', quality=92, optimize=True)
    Image.fromarray(glow_layer(620, 940), 'RGBA').save(OUT + '/glow.png', optimize=True)
    Image.fromarray(stars_layer(512, 800, 45, 21, 0.7, 1.8, 14, 0.2, 1.0)).save(OUT + '/twinkle_a.png', optimize=True)
    Image.fromarray(stars_layer(512, 800, 60, 34, 0.7, 1.5, 10, 0.3, 1.0)).save(OUT + '/twinkle_b.png', optimize=True)
    Image.fromarray(stars_layer(512, 800, 55, 55, 0.6, 1.5, 0, 1.0, 1.0)).save(OUT + '/embers.png', optimize=True)
    # полупрозрачный слой волокон
    rng = np.random.default_rng(31)
    h, w = 940, 620
    f = warp(fbm(h, w, rng, 7, 140), rng, 120, 160)
    ridge = (1 - np.abs(2 * norm(f) - 1)) ** 7
    m = smooth(norm(warp(fbm(h, w, rng, 5, 250), rng, 90)), 0.45, 0.8)
    a = np.clip(ridge * m * 0.9, 0, 1)
    rgba = np.zeros((h, w, 4), np.float32)
    rgba[..., 0] = 0.55; rgba[..., 1] = 0.66; rgba[..., 2] = 1.0; rgba[..., 3] = gaussian_filter(a, 1.2) * 0.75
    Image.fromarray((rgba * 255).astype(np.uint8), 'RGBA').save(OUT + '/nebula2.png', optimize=True)
    Image.fromarray(stars_layer(512, 800, 2600, 5, 0.45, 0.85, 0, 0.1, 0.8)).save(OUT + '/stars_far.png', optimize=True)
    Image.fromarray(stars_layer(512, 800, 230, 8, 0.8, 1.7, 16, 0.18, 1.0)).save(OUT + '/stars_near.png', optimize=True)
    print('bg ok')
