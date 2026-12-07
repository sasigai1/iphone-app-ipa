import json, math, os, struct, zlib
S = 1024
out = "Sources/Assets.xcassets/AppIcon.appiconset"
os.makedirs(out, exist_ok=True)
json.dump({"info": {"author": "xcode", "version": 1}}, open("Sources/Assets.xcassets/Contents.json", "w"))
json.dump({"images": [{"filename": "Icon1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}], "info": {"author": "xcode", "version": 1}}, open(os.path.join(out, "Contents.json"), "w"))
def sd_rrect(px, py, x0, y0, x1, y1, r):
    cx=(x0+x1)/2; cy=(y0+y1)/2; hw=(x1-x0)/2-r; hh=(y1-y0)/2-r
    dx=abs(px-cx)-hw; dy=abs(py-cy)-hh
    return math.hypot(max(dx,0),max(dy,0))+min(max(dx,dy),0)-r
def cov(d):
    return max(0.0, min(1.0, 0.5-d))
raw = bytearray()
for y in range(S):
    raw.append(0)
    for x in range(S):
        t = (x*0.35 + y*0.65)/S
        r = 232 + (176-232)*t; g = 128 + (62-128)*t; b = 74 + (78-74)*t
        # two pages (open book)
        for (x0,x1,tilt) in ((200,506,1),(518,824,-1)):
            yo = 0
            d = sd_rrect(x, y, x0, 300, x1, 760, 36)
            a = cov(d)
            if a > 0:
                pr, pg, pb = 255, 249, 238
                r = r*(1-a)+pr*a; g = g*(1-a)+pg*a; b = b*(1-a)+pb*a
                # text lines
                for ly in range(380, 700, 64):
                    lx0 = x0+44; lx1 = x1-44
                    if ly == 380 and tilt == 1: lx1 = x0+190
                    la = cov(sd_rrect(x, y, lx0, ly, lx1, ly+20, 10))*a
                    if la > 0:
                        r = r*(1-la)+214*la; g = g*(1-la)+150*la; b = b*(1-la)+120*la
        # bookmark ribbon
        if 700 <= x <= 760 and 300 <= y <= 840:
            tip = 840 - abs(x-730)*1.2
            if y <= tip - 0 and y >= 296:
                if y < 800 or y < tip:
                    r, g, b = 196, 52, 60
        raw += bytes([max(0,min(255,int(r))), max(0,min(255,int(g))), max(0,min(255,int(b)))])
def chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag+data) & 0xffffffff)
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", S, S, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(bytes(raw), 6)) + chunk(b"IEND", b"")
open(os.path.join(out, "Icon1024.png"), "wb").write(png)
print("icon", len(png))
