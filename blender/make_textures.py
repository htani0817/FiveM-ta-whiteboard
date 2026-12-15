# -*- coding: utf-8 -*-
# ホワイトボードのテクスチャを作る（Pillow）
# py -3.13 make_textures.py  → blender/tex/ta_whiteboard_d.dds（色）と ta_whiteboard_s.dds（つや）、確認用の .png、場所の表 layout.json
# 色とつやは同じ配置。つやの明るさで、場所ごとのつやの強さを変える（材質は spec.sps の 1 つだけ）
import json, os, random
from PIL import Image, ImageDraw, ImageFilter

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "tex")
os.makedirs(OUT, exist_ok=True)

SIZE = 512
D = Image.new("RGB", (SIZE, SIZE), (128, 128, 128))  # 色
S = Image.new("L", (SIZE, SIZE), 0)                  # つや
layout = {}
rnd = random.Random(11)  # 毎回同じ絵になるように


def put(name, im, spec, x, y):
    D.paste(im, (x, y))
    S.paste(spec if isinstance(spec, Image.Image) else Image.new("L", im.size, spec), (x, y))
    layout[name] = [x, y, im.width, im.height]


def grain(color, w, h, amount):
    # ごく弱いざらつき（単色のつるつるに見えないように）
    im = Image.new("RGB", (w, h), color)
    px = im.load()
    for yy in range(h):
        for xx in range(w):
            d = rnd.randint(-amount, amount)
            px[xx, yy] = tuple(max(0, min(255, c + d)) for c in color)
    return im


def brushed(color, w, h, amount, vertical=False):
    # 金属のヘアライン。一方向に伸びた細い筋
    im = Image.new("RGB", (w, h), color)
    px = im.load()
    n = w if vertical else h
    lines = [rnd.randint(-amount, amount) for _ in range(n)]
    for yy in range(h):
        for xx in range(w):
            d = lines[xx if vertical else yy] + rnd.randint(-1, 1)
            px[xx, yy] = tuple(max(0, min(255, c + d)) for c in color)
    return im


# 板面（白のホーロー）。周りにごく薄い消し跡のむらを入れる
enamel = grain((244, 245, 243), 128, 128, 1)
haze = Image.new("L", (128, 128), 0)
hd = ImageDraw.Draw(haze)
for _ in range(9):
    x, y = rnd.randint(0, 127), rnd.randint(0, 127)
    hd.ellipse((x - 26, y - 12, x + 26, y + 12), fill=rnd.randint(4, 9))
haze = haze.filter(ImageFilter.GaussianBlur(10))
enamel = Image.composite(Image.new("RGB", (128, 128), (226, 229, 232)), enamel, haze)
put("enamel", enamel, 150, 0, 0)

# 背板（灰色の鋼板）
put("back", grain((168, 171, 174), 128, 128, 3), 70, 128, 0)

# アルミの枠とトレー（横の筋）、支柱の鋼（縦の筋）
put("alu", brushed((198, 201, 205), 128, 64, 6), 210, 256, 0)
put("steel", brushed((214, 217, 221), 64, 128, 5, vertical=True), 220, 384, 0)
# 脚と横棒（濃い灰色の粉体塗装）
put("paint", grain((74, 77, 82), 64, 64, 4), 90, 448, 0)
put("paint2", grain((74, 77, 82), 64, 64, 4), 90, 448, 64)  # 予備（同じ色）

# 樹脂・ゴム
put("plastic", grain((48, 50, 54), 64, 64, 3), 45, 256, 64)
put("black", grain((24, 25, 27), 64, 64, 2), 30, 320, 64)
put("rubber", grain((20, 20, 21), 64, 64, 3), 8, 384, 128)
put("red", grain((176, 32, 30), 64, 64, 3), 60, 448, 128)

# 締めつまみの刻み（縦の溝）
knurl = Image.new("RGB", (64, 64), (48, 50, 54))
kd = ImageDraw.Draw(knurl)
for i in range(0, 64, 8):
    kd.rectangle((i, 0, i + 3, 63), fill=(30, 31, 34))
put("knurl", knurl, 40, 256, 128)

# 車輪の側面（ハブの輪）
hub = Image.new("RGB", (64, 64), (20, 20, 21))
hdw = ImageDraw.Draw(hub)
hdw.ellipse((14, 14, 50, 50), fill=(140, 144, 150))
hdw.ellipse((26, 26, 38, 38), fill=(90, 94, 100))
hub_s = Image.new("L", (64, 64), 8)
ImageDraw.Draw(hub_s).ellipse((14, 14, 50, 50), fill=170)
put("hub", hub, hub_s, 320, 128)

# マーカーの胴（白の樹脂）と、色ごとのキャップ
put("marker", grain((236, 236, 232), 64, 64, 2), 90, 0, 128)
put("cap_black", grain((28, 28, 31), 32, 32, 2), 80, 64, 128)
put("cap_red", grain((196, 34, 34), 32, 32, 2), 80, 96, 128)
put("cap_blue", grain((32, 74, 178), 32, 32, 2), 80, 64, 160)
put("cap_green", grain((30, 138, 70), 32, 32, 2), 80, 96, 160)

# マーカーの胴のラベル（色の帯と細い文字の線）。胴の円周を横、長さを縦に貼る
def label(color):
    im = grain((236, 236, 232), 64, 64, 2)
    d = ImageDraw.Draw(im)
    d.rectangle((0, 14, 63, 46), fill=color)
    d.rectangle((0, 50, 63, 52), fill=color)
    return im


put("label_black", label((30, 30, 34)), 90, 128, 128)
put("label_red", label((190, 36, 36)), 90, 192, 128)
put("label_blue", label((34, 76, 176)), 90, 128, 192)

# イレーザーのフェルト
put("felt", grain((112, 112, 115), 64, 64, 8), 0, 192, 192)

json.dump(layout, open(os.path.join(OUT, "layout.json"), "w", encoding="utf-8", newline="\n"), indent=1)
D.save(os.path.join(OUT, "ta_whiteboard_d.png"))
D.save(os.path.join(OUT, "ta_whiteboard_d.dds"), pixel_format="DXT1")
SS = S.convert("RGB")
SS.save(os.path.join(OUT, "ta_whiteboard_s.png"))
SS.save(os.path.join(OUT, "ta_whiteboard_s.dds"), pixel_format="DXT1")
print("ok", sorted(layout))
