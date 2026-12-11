"""生成舆情哨兵 App 图标：深海军蓝渐变 + 雷达环 + 扫描扇区 + 信号点（纯 Python，无依赖）"""
import json, math, os, struct, zlib

S = 1024
out = "Sources/Assets.xcassets/AppIcon.appiconset"
os.makedirs(out, exist_ok=True)
json.dump({"info": {"author": "xcode", "version": 1}}, open("Sources/Assets.xcassets/Contents.json", "w"))
json.dump({"images": [{"filename": "Icon1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}],
           "info": {"author": "xcode", "version": 1}}, open(os.path.join(out, "Contents.json"), "w"))
acc = "Sources/Assets.xcassets/AccentColor.colorset"
os.makedirs(acc, exist_ok=True)
json.dump({"colors": [{"idiom": "universal", "color": {"color-space": "srgb", "components": {"red": "0.130", "green": "0.860", "blue": "0.980", "alpha": "1.000"}}}],
           "info": {"author": "xcode", "version": 1}}, open(os.path.join(acc, "Contents.json"), "w"))

CX, CY = 512.0, 540.0
SWEEP_END = math.radians(-50)       # 扫描线角度（屏幕坐标，y 向下）
SWEEP_LEN = math.radians(70)        # 扫描尾迹长度
BLIPS = [(690, 380, 30, (255, 82, 96)), (380, 700, 22, (255, 186, 60)), (640, 690, 18, (60, 230, 150))]


def mix(a, b, t):
    return a + (b - a) * t


def clamp(v):
    return 0 if v < 0 else 255 if v > 255 else int(v)


raw = bytearray()
for y in range(S):
    raw.append(0)
    for x in range(S):
        # 背景：深海军蓝 → 靛紫 对角渐变
        t = (x * 0.4 + y * 0.6) / S
        r = mix(6, 22, t); g = mix(16, 10, t); b = mix(44, 70, t)
        # 中心辉光
        dx = x - CX; dy = y - CY
        d = math.hypot(dx, dy)
        glow = max(0.0, 1 - d / 520)
        r += 10 * glow; g += 40 * glow; b += 60 * glow
        # 雷达环
        for rad, w, a in ((120, 5, 0.55), (230, 5, 0.45), (340, 5, 0.35), (430, 4, 0.22)):
            k = max(0.0, 1 - abs(d - rad) / w)
            if k > 0:
                r = mix(r, 40, k * a); g = mix(g, 225, k * a); b = mix(b, 250, k * a)
        # 十字线
        if d < 440:
            for k in (max(0.0, 1 - abs(dx) / 2.2), max(0.0, 1 - abs(dy) / 2.2)):
                if k > 0:
                    r = mix(r, 40, k * 0.25); g = mix(g, 225, k * 0.25); b = mix(b, 250, k * 0.25)
        # 扫描扇区（青→紫尾迹）
        if 0 < d < 440:
            ang = math.atan2(dy, dx)
            diff = (SWEEP_END - ang) % (2 * math.pi)
            if diff < SWEEP_LEN:
                f = 1 - diff / SWEEP_LEN
                fade = f ** 1.6 * (0.85 - 0.35 * d / 440)
                cr = mix(150, 34, f); cg = mix(110, 230, f); cb = mix(255, 252, f)
                r = mix(r, cr, fade); g = mix(g, cg, fade); b = mix(b, cb, fade)
            # 扫描亮线
            if diff < 0.025 or diff > 2 * math.pi - 0.006:
                r = mix(r, 200, 0.9); g = mix(g, 255, 0.9); b = mix(b, 255, 0.9)
        # 中心点
        kc = max(0.0, min(1.0, 22 - d))
        if kc > 0:
            r = mix(r, 220, kc); g = mix(g, 255, kc); b = mix(b, 255, kc)
        # 信号点（带光晕）
        for bx, by, br, col in BLIPS:
            dd = math.hypot(x - bx, y - by)
            if dd < br * 3:
                halo = max(0.0, 1 - dd / (br * 3)) ** 2 * 0.6
                r = mix(r, col[0], halo); g = mix(g, col[1], halo); b = mix(b, col[2], halo)
            core = max(0.0, min(1.0, br - dd))
            if core > 0:
                r = mix(r, min(255, col[0] + 40), core); g = mix(g, min(255, col[1] + 40), core); b = mix(b, min(255, col[2] + 40), core)
        raw += bytes((clamp(r), clamp(g), clamp(b)))


def chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xffffffff)


png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", S, S, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(bytes(raw), 6)) + chunk(b"IEND", b"")
open(os.path.join(out, "Icon1024.png"), "wb").write(png)
print("icon", len(png))
