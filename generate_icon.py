#!/usr/bin/env python3
# 热感 图标：Big Sur 圆角方 + 橙红渐变 + 扁平白色火焰
from PIL import Image, ImageDraw
import os, math

S = 1024
R = int(S * 0.225)

# 渐变底（顶橙 -> 底红）
top = (255, 138, 50)
bot = (224, 38, 38)
base = Image.new("RGB", (S, S))
px = base.load()
for y in range(S):
    t = y / (S - 1)
    r = int(top[0] + (bot[0]-top[0])*t)
    g = int(top[1] + (bot[1]-top[1])*t)
    b = int(top[2] + (bot[2]-top[2])*t)
    for x in range(S):
        px[x, y] = (r, g, b)

# 顶部高光
hi = Image.new("L", (S, S), 0)
hd = ImageDraw.Draw(hi)
hd.ellipse([-S*0.3, -S*0.7, S*1.3, S*0.5], fill=70)
base = Image.composite(Image.new("RGB", (S, S), (255, 200, 160)), base, hi)

# 圆角遮罩
mask = Image.new("L", (S, S), 0)
md = ImageDraw.Draw(mask)
md.rounded_rectangle([0, 0, S-1, S-1], radius=R, fill=255)

img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
img.paste(base, (0, 0), mask)

# 扁平白色火焰
d = ImageDraw.Draw(img)
cx = S/2
# 火焰外形（右半，自顶向下），再镜像
right = [
    (0,    -0.300),
    (0.075,-0.150),
    (0.150, 0.000),
    (0.180, 0.130),
    (0.150, 0.245),
    (0.075, 0.330),
    (0.030, 0.300),  # 小回勾
    (0.000, 0.355),
]
def pts(scale_y_off):
    out = []
    for dx, dy in right:
        out.append((cx + dx*S, S/2 + dy*S))
    for dx, dy in reversed(right):
        out.append((cx - dx*S, S/2 + dy*S))
    return out
d.polygon(pts(0), fill=(255, 255, 255, 255))

# 内焰留白（轻微镂空，增加层次但仍是白）—— 用底色提一点暖白
inner = [
    (0,    -0.140),
    (0.085, 0.020),
    (0.095, 0.150),
    (0.000, 0.250),
]
io = []
for dx, dy in inner:
    io.append((cx + dx*S, S/2 + dy*S))
for dx, dy in reversed(inner):
    io.append((cx - dx*S, S/2 + dy*S))
d.polygon(io, fill=(255, 226, 196, 235))

os.makedirs("AppIcon.iconset", exist_ok=True)
sizes = [16, 32, 64, 128, 256, 512, 1024]
for sz in sizes:
    im = img.resize((sz, sz), Image.LANCZOS)
    if sz == 16:  im.save("AppIcon.iconset/icon_16x16.png")
    if sz == 32:  im.save("AppIcon.iconset/icon_16x16@2x.png"); im.save("AppIcon.iconset/icon_32x32.png")
    if sz == 64:  im.save("AppIcon.iconset/icon_32x32@2x.png")
    if sz == 128: im.save("AppIcon.iconset/icon_128x128.png")
    if sz == 256: im.save("AppIcon.iconset/icon_128x128@2x.png"); im.save("AppIcon.iconset/icon_256x256.png")
    if sz == 512: im.save("AppIcon.iconset/icon_256x256@2x.png"); im.save("AppIcon.iconset/icon_512x512.png")
    if sz == 1024:im.save("AppIcon.iconset/icon_512x512@2x.png")
print("iconset done")
