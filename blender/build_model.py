# -*- coding: utf-8 -*-
# 脚付きのホワイトボード ta_whiteboard と壁掛けの ta_whiteboard_wall を Blender で組み立て、Sollumz で FiveM 用に書き出す
# 先に py -3.13 make_textures.py でテクスチャを作ってから:
#   blender -b --python build_model.py  （--factory-startup を付けると Sollumz の依存 szio が読めない）
# 出力: ../stream/ta_whiteboard.ydr, ta_whiteboard_wall.ydr, ta_whiteboard.ytyp（archetype 2 つ）
#       ./ta_whiteboard.blend（Blender で開いて直せる）、./preview/*.png（確認用の描画）、../install/whiteboard.png（ox_inventory のアイコン）
#       ./stats.json（モデルごとの三角形の数と外形。verify_model.py が読み直した結果と比べる）
# 正面（書く面）は -Y、上は +Z。原点は脚付きが床の中心、壁掛けが壁に付く面の板の中心。寸法は PARTS.md
import bpy, bmesh, json, math, os, shutil, sys
from mathutils import Vector

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
TEX = os.path.join(HERE, "tex")
STREAM = os.path.join(ROOT, "stream")
PREVIEW = os.path.join(HERE, "preview")
INSTALL = os.path.join(ROOT, "install")
for p in (STREAM, PREVIEW, INSTALL):
    os.makedirs(p, exist_ok=True)

sys.path.insert(0, HERE)
import common
from common import add_bounds, convert_obj_to_drawable, create_shader

NAME = "ta_whiteboard"
WALL_NAME = "ta_whiteboard_wall"
LAYOUT = json.load(open(os.path.join(TEX, "layout.json"), encoding="utf-8"))
MAT = 0            # 材質は spec.sps の 1 つだけ
MAX_TRIS = 6000
SHARP_DEG = 40.0   # 面と面の角度がこれより大きい辺は角ばらせる（円柱の側面はなめらか、角と面取りは角ばる）
MAX_ERR = 0.001

# 板面（書ける所）。DUI の面もこの範囲（config.lua の Config.Surface と揃える）
SURF_X, SURF_Z = 0.88, (0.96, 1.84)
SURF_Y = -0.010
CZ = (SURF_Z[0] + SURF_Z[1]) / 2
HX, HZ = SURF_X, (SURF_Z[1] - SURF_Z[0]) / 2
POST_X = 0.935
CASTER_Y = 0.255

# 壁掛けは、板とトレーを脚付きと同じ形で作り、裏に掛け金具を付けてから動かす
# 金具の裏（y = WALL_BACK）が壁の面（y = 0）、板の中心（z = CZ）が原点の高さになる
WALL_BACK = 0.022
WALL_SHIFT = (0.0, -WALL_BACK, -CZ)

# 部品表の外形（PARTS.md）。ビルドの終わりに、できた形と比べる
EXPECT = {
    NAME: ((-0.9795, -0.310, 0.0), (0.9795, 0.310, 1.942)),
    WALL_NAME: ((-0.904, -0.1025, -0.5055), (0.904, 0.0, 0.464)),
}

common.reset_scene()


class Builder(common.Builder):
    # 単色の場所は縁から 4px 内側を使う（DXT1 とミップマップで隣の色がにじまないように）
    def solid(self, name):
        x, y, w, h = self.layout[name]
        W, H = self.size
        return ((x + 4) / W, 1 - (y + h - 4) / H, (x + w - 4) / W, 1 - (y + 4) / H)

    def S(self, name):
        return (self.solid(name), MAT)

    # 面取りした箱。面の UV は rect の中に、いちばん近い軸の向きで平らに置く
    def bevel_box(self, mn, mx, r, rect, segs=1):
        before = set(self.bm.faces)
        mn, mx = Vector(mn), Vector(mx)
        res = bmesh.ops.create_cube(self.bm, size=1.0)
        for v in res["verts"]:
            v.co = Vector(((mn.x + mx.x) / 2 + v.co.x * (mx.x - mn.x), (mn.y + mx.y) / 2 + v.co.y * (mx.y - mn.y),
                           (mn.z + mx.z) / 2 + v.co.z * (mx.z - mn.z)))
        edges = list({e for v in res["verts"] for e in v.link_edges})
        bmesh.ops.bevel(self.bm, geom=edges + list(res["verts"]), offset=r, segments=segs, profile=0.5, affect="EDGES", clamp_overlap=True)
        u0, v0, u1, v1 = self._rect(rect[0])
        size = mx - mn
        for f in set(self.bm.faces) - before:
            f.material_index = rect[1]
            f.normal_update()
            n = f.normal
            ax = max(range(3), key=lambda i: abs(n[i]))
            a, b = [i for i in range(3) if i != ax]
            for loop in f.loops:
                p = loop.vert.co
                s = (p[a] - mn[a]) / max(size[a], 1e-6)
                t = (p[b] - mn[b]) / max(size[b], 1e-6)
                loop[self.uv].uv = (u0 + (u1 - u0) * s, v0 + (v1 - v0) * t)

    # 断面（2 次元の点の列）を板の長方形に沿って 1 周回す。点は (板面の縁からの外への距離 o, y)
    # 断面は閉じた多角形として向きを決め、最後の辺（閉じる辺）は作らない
    def frame_ring(self, profile, rect):
        area = sum(profile[i][0] * profile[(i + 1) % len(profile)][1] - profile[(i + 1) % len(profile)][0] * profile[i][1] for i in range(len(profile)))
        sign = 1 if area > 0 else -1
        u0, v0, u1, v1 = self._rect(rect[0])

        def corner(o, y, sx, sz):
            return Vector((sx * (HX + o), y, CZ + sz * (HZ + o)))

        # 4 辺（外向きの向き、始めの角、終わりの角）
        sides = [(Vector((0, 0, 1)), (-1, 1), (1, 1)), (Vector((1, 0, 0)), (1, 1), (1, -1)),
                 (Vector((0, 0, -1)), (1, -1), (-1, -1)), (Vector((-1, 0, 0)), (-1, -1), (-1, 1))]
        for i in range(len(profile) - 1):
            (oa, ya), (ob, yb) = profile[i], profile[i + 1]
            do, dy = ob - oa, yb - ya
            no, ny = dy * sign, -do * sign  # 断面の外向き
            for out, c0, c1 in sides:
                ps = [corner(oa, ya, *c0), corner(oa, ya, *c1), corner(ob, yb, *c1), corner(ob, yb, *c0)]
                hint = out * no + Vector((0, ny, 0))
                self.quad(ps, [(u0, v0), (u1, v0), (u1, v1), (u0, v1)], rect[1], hint)

    # 断面 (y, z) の閉じた多角形を x0〜x1 に伸ばす（両端のふたは作らない）
    def extrude_x(self, loop, x0, x1, rect):
        n = len(loop)
        area = sum(loop[i][0] * loop[(i + 1) % n][1] - loop[(i + 1) % n][0] * loop[i][1] for i in range(n))
        sign = 1 if area > 0 else -1
        u0, v0, u1, v1 = self._rect(rect[0])
        for i in range(n):
            (ya, za), (yb, zb) = loop[i], loop[(i + 1) % n]
            dy, dz = yb - ya, zb - za
            hint = Vector((0, dz * sign, -dy * sign))
            ps = [(x0, ya, za), (x1, ya, za), (x1, yb, zb), (x0, yb, zb)]
            self.quad(ps, [(u0, v0), (u1, v0), (u1, v1), (u0, v1)], rect[1], hint)

    # 長方形 1 枚（全体の UV を rect に）
    def plate(self, ps, rect, outward):
        u0, v0, u1, v1 = self._rect(rect[0])
        self.quad(ps, [(u0, v0), (u1, v0), (u1, v1), (u0, v1)], rect[1], Vector(outward))


def material(name):
    mat = create_shader("spec.sps")
    mat.name = name
    for node, tex in (("DiffuseSampler", "ta_whiteboard_d"), ("SpecSampler", "ta_whiteboard_s")):
        n = mat.node_tree.nodes.get(node)
        n.image = common.image(TEX, tex)
        n.texture_properties.embedded = True
    for k, v in (("specularIntensityMult", 1.0), ("specularFalloffMult", 60.0)):
        n = mat.node_tree.nodes.get(k)
        if n is not None:
            n.set("X", v)
    return mat


# ---------------------------------------------------------------------------
# 部品
# ---------------------------------------------------------------------------
def board(B):
    # 板面（白）と背板（灰色）
    B.plate([(-HX, SURF_Y, SURF_Z[0]), (HX, SURF_Y, SURF_Z[0]), (HX, SURF_Y, SURF_Z[1]), (-HX, SURF_Y, SURF_Z[1])], (B.uvrect("enamel"), MAT), (0, -1, 0))
    B.plate([(-HX - 0.010, 0.012, SURF_Z[0] - 0.010), (HX + 0.010, 0.012, SURF_Z[0] - 0.010), (HX + 0.010, 0.012, SURF_Z[1] + 0.010),
             (-HX - 0.010, 0.012, SURF_Z[1] + 0.010)], B.S("back"), (0, 1, 0))
    # アルミの枠。板面の縁から面取り → 正面 → 外の面取り → 側面 → 後ろの面取り → 背板の縁
    B.frame_ring([(0.000, SURF_Y), (0.004, -0.016), (0.016, -0.017), (0.020, -0.013), (0.020, 0.011), (0.017, 0.014), (0.010, 0.014), (0.010, 0.012)], B.S("alu"))
    # 角のキャップ（濃い灰色の樹脂）
    for sx in (-1, 1):
        for sz in (-1, 1):
            x0, x1 = sorted((sx * (HX + 0.004), sx * (HX + 0.024)))
            z0, z1 = sorted((CZ + sz * (HZ + 0.004), CZ + sz * (HZ + 0.024)))
            B.bevel_box((x0, -0.0195, z0), (x1, 0.0165, z1), 0.004, B.S("plastic"), segs=2)


def tray(B):
    # ペントレー（アルミの U 字。後ろの立ち上がりは枠の下に付く）
    loop = [(-0.001, 0.940), (-0.001, 0.897), (-0.076, 0.897), (-0.078, 0.899), (-0.078, 0.912), (-0.0755, 0.912),
            (-0.0755, 0.8995), (-0.0035, 0.8995), (-0.0035, 0.940)]
    B.extrude_x(loop, -0.60, 0.60, B.S("alu"))
    for sx in (-1, 1):
        x0, x1 = sorted((sx * 0.600, sx * 0.611))
        B.bevel_box((x0, -0.0805, 0.8945), (x1, 0.0005, 0.9405), 0.003, B.S("plastic"), segs=2)

    # マーカー（胴は白、キャップは色、キャップの上にクリップ）。トレーの床は z = 0.8995
    R = 0.0095
    zc = 0.8995 + R
    for x0, y, color in ((0.06, -0.022, "black"), (0.25, -0.044, "red"), (0.40, -0.022, "blue")):
        lab = B.solid("label_" + color)
        B.cylinder((x0 + 0.050, y, zc), "X", R, 0.100, 14, (lab, MAT), B.S("marker"),
                   side_uv=lambda t, a, lab=lab: (lab[0] + a * (lab[2] - lab[0]), lab[1] + t * (lab[3] - lab[1])))
        B.cylinder((x0 + 0.100 + 0.019, y, zc), "X", R + 0.0007, 0.038, 14, B.S("cap_" + color), B.S("cap_" + color))
        B.cylinder((x0 - 0.003, y, zc), "X", R - 0.0015, 0.006, 14, B.S("cap_" + color), B.S("cap_" + color))  # 尻のふた
        B.bevel_box((x0 + 0.106, y - 0.0025, zc + R - 0.0005), (x0 + 0.132, y + 0.0025, zc + R + 0.0030), 0.001, B.S("cap_" + color))

    # イレーザー（灰色のフェルトの上に黒い持ち手）
    B.box((-0.47, -0.066, 0.8995), (-0.35, -0.016, 0.907), {}, B.S("felt"), skip=("bottom",))
    B.bevel_box((-0.468, -0.064, 0.907), (-0.352, -0.018, 0.930), 0.006, B.S("black"), segs=2)


def stand(B):
    for sx in (-1, 1):
        x = sx * POST_X
        # 支柱（鋼）、上のキャップ、根元の樹脂
        B.cylinder((x, 0.0, (0.115 + 1.930) / 2), "Z", 0.016, 1.930 - 0.115, 16, B.S("steel"), None)
        B.cylinder((x, 0.0, 1.934), "Z", 0.0175, 0.008, 16, B.S("plastic"), B.S("plastic"))
        B.cylinder((x, 0.0, 1.940), "Z", 0.0150, 0.004, 16, B.S("plastic"), B.S("plastic"))
        B.cylinder((x, 0.0, 0.1325), "Z", 0.021, 0.035, 16, B.S("plastic"), B.S("plastic"))

        # 板を留める軸・支柱の輪・板の横の受け・外の締めつまみ
        bx0, bx1 = sorted((sx * (HX + 0.020), sx * (POST_X - 0.016)))
        B.bevel_box((bx0, -0.012, CZ - 0.030), (bx1, 0.012, CZ + 0.030), 0.003, B.S("plastic"))
        B.cylinder((x, 0.0, CZ), "Z", 0.0205, 0.040, 16, B.S("plastic"), B.S("plastic"))
        B.cylinder((sx * (POST_X + 0.0235), 0.0, CZ), "X", 0.007, 0.010, 12, B.S("steel"), B.S("steel"))
        kn = B.solid("knurl")  # 縁は隣の色がにじむので内側だけ
        B.cylinder((sx * (POST_X + 0.0365), 0.0, CZ), "X", 0.022, 0.016, 16, (kn, MAT), B.S("plastic"),
                   side_uv=lambda t, a, kn=kn: (kn[0] + a * (kn[2] - kn[0]), kn[1] + t * (kn[3] - kn[1])))

        # 横棒の受け
        B.cylinder((x, 0.0, 0.300), "Z", 0.020, 0.030, 16, B.S("plastic"), B.S("plastic"))

        # 脚（前後方向）と端のキャップ
        B.bevel_box((x - 0.0175, -0.290, 0.085), (x + 0.0175, 0.290, 0.115), 0.005, B.S("paint"))
        for sy in (-1, 1):
            y0, y1 = sorted((sy * 0.290, sy * 0.310))
            B.bevel_box((x - 0.0185, y0, 0.084), (x + 0.0185, y1, 0.116), 0.005, B.S("black"), segs=2)
            caster(B, x, sy * CASTER_Y, sy)

    # 横棒
    B.cylinder((0.0, 0.0, 0.300), "X", 0.013, 2 * (POST_X - 0.020), 16, B.S("paint"), None)


def hanger(B):
    # 壁掛けの裏の金具（鋼）。縦の 2 本と上の横棒。背板（y = 0.012）と枠の後ろ（y = 0.014）から壁（y = WALL_BACK）まで
    for sx in (-1, 1):
        x0, x1 = sorted((sx * 0.52, sx * 0.58))
        B.bevel_box((x0, 0.0135, CZ - 0.32), (x1, WALL_BACK, CZ + 0.32), 0.003, B.S("steel"))
    B.bevel_box((-0.52, 0.0135, CZ + 0.24), (0.52, WALL_BACK, CZ + 0.30), 0.003, B.S("steel"))


def caster(B, x, y, sy):
    # 台座の板 → 旋回部 → フォーク 2 枚 → 車輪（ハブの絵は車輪の側面）→ 軸 → ストッパーのレバー
    B.bevel_box((x - 0.020, y - 0.020, 0.080), (x + 0.020, y + 0.020, 0.085), 0.002, B.S("steel"))
    B.cylinder((x, y, 0.076), "Z", 0.018, 0.008, 16, B.S("steel"), B.S("steel"))
    wy = y - sy * 0.010  # 車輪の中心は旋回の軸から少しずらす（キャスターの後ろ引き）
    for fx in (-1, 1):
        x0, x1 = sorted((x + fx * 0.0125, x + fx * 0.0150))
        B.bevel_box((x0, wy - 0.012, 0.030), (x1, y + 0.016, 0.072), 0.002, B.S("steel"))
    B.cylinder((x, wy, 0.035), "X", 0.035, 0.022, 20, B.S("rubber"), (B.uvrect("hub"), MAT))
    B.cylinder((x, wy, 0.035), "X", 0.004, 0.032, 8, B.S("steel"), B.S("steel"))
    y0, y1 = sorted((y + sy * 0.014, y + sy * 0.040))
    B.bevel_box((x - 0.010, y0, 0.058), (x + 0.010, y1, 0.066), 0.002, B.S("red"))


def to_object(B, name, mats):
    bm = B.bm
    bmesh.ops.dissolve_degenerate(bm, edges=bm.edges, dist=1e-7)
    bad = [f for f in bm.faces if f.calc_area() < 1e-10]
    if bad:
        bmesh.ops.delete(bm, geom=bad, context="FACES")
    bm.normal_update()
    lim = math.radians(SHARP_DEG)
    for f in bm.faces:
        f.smooth = True
    for e in bm.edges:
        lf = e.link_faces
        e.smooth = not (len(lf) != 2 or lf[0].normal.angle(lf[1].normal, 0.0) > lim)
    bmesh.ops.triangulate(bm, faces=bm.faces)
    me = bpy.data.meshes.new(name)
    bm.to_mesh(me)
    bm.free()
    col = me.color_attributes.new(name="Color 1", type="BYTE_COLOR", domain="CORNER")
    for d in col.data:
        d.color = (1.0, 1.0, 1.0, 1.0)
    for m in mats:
        me.materials.append(m)
    obj = bpy.data.objects.new(name, me)
    bpy.context.collection.objects.link(obj)
    return obj


def build():
    B = Builder(LAYOUT, (512, 512))
    board(B)
    tray(B)
    stand(B)
    obj = to_object(B, NAME, [material(NAME)])
    d = convert_obj_to_drawable(obj)
    d.name = NAME
    add_bounds(d, [
        ((-0.91, -0.080, 0.890), (0.91, 0.016, 1.870)),                              # 板・枠・トレー
        ((-POST_X - 0.022, -0.022, 0.080), (-POST_X + 0.022, 0.022, 1.945)),         # 支柱
        ((POST_X - 0.022, -0.022, 0.080), (POST_X + 0.022, 0.022, 1.945)),
        ((-POST_X - 0.020, -0.310, 0.000), (-POST_X + 0.020, 0.310, 0.116)),         # 脚とキャスター
        ((POST_X - 0.020, -0.310, 0.000), (POST_X + 0.020, 0.310, 0.116)),
        ((-POST_X + 0.016, -0.014, 0.286), (POST_X - 0.016, 0.014, 0.314)),          # 横棒
    ], "METAL_SOLID_MEDIUM")
    return d


def build_wall():
    B = Builder(LAYOUT, (512, 512))
    board(B)
    tray(B)
    hanger(B)
    # 原点を壁の面・板の中心へ（金具の裏が y = 0、板の中心が z = 0）
    bmesh.ops.translate(B.bm, vec=Vector(WALL_SHIFT), verts=B.bm.verts)
    obj = to_object(B, WALL_NAME, [material(WALL_NAME)])
    d = convert_obj_to_drawable(obj)
    d.name = WALL_NAME
    dy, dz = WALL_SHIFT[1], WALL_SHIFT[2]
    add_bounds(d, [
        ((-0.905, -0.080 + dy, 0.890 + dz), (0.905, -0.002, 1.870 + dz)),  # 板・枠・トレー（壁の面からは 2mm 離す）
    ], "METAL_SOLID_MEDIUM")
    return d


wb = build()
wall = build_wall()

# ---------------------------------------------------------------------------
# 三角形の数と外形を部品表と比べる
# ---------------------------------------------------------------------------
bpy.context.view_layer.update()


def measure(d):
    model = [o for o in bpy.data.objects if o.type == "MESH" and o.parent == d and "bound" not in str(o.sollum_type).lower()]
    tris = 0
    mn, mx = Vector((9, 9, 9)), Vector((-9, -9, -9))
    for o in model:
        tris += sum(len(p.vertices) - 2 for p in o.data.polygons)
        for v in o.data.vertices:
            w = o.matrix_world @ v.co
            mn = Vector(map(min, mn, w))
            mx = Vector(map(max, mx, w))
    emn, emx = EXPECT[d.name]
    err = max(max(abs(a - b) for a, b in zip(mn, emn)), max(abs(a - b) for a, b in zip(mx, emx)))
    print("%s tris %d / %d" % (d.name, tris, MAX_TRIS))
    print("%s bounds min %s max %s" % (d.name, tuple(round(v, 4) for v in mn), tuple(round(v, 4) for v in mx)))
    print("%s size error %.2f mm / %.2f mm" % (d.name, err * 1000, MAX_ERR * 1000))
    assert tris <= MAX_TRIS, d.name + " の三角形が多すぎる"
    assert err <= MAX_ERR, d.name + " の外形が部品表と合わない"
    return {"meshes": len(model), "tris": tris, "min": [round(v, 4) for v in mn], "max": [round(v, 4) for v in mx]}


json.dump({d.name: measure(d) for d in (wb, wall)},
          open(os.path.join(HERE, "stats.json"), "w", encoding="utf-8", newline="\n"), indent=1)

# ---------------------------------------------------------------------------
# ytyp・書き出し・保存
# ---------------------------------------------------------------------------
ytyp = common.make_ytyp(NAME, (wb, wall))
for a in ytyp.archetypes:
    a.lod_dist = 120.0
    a.hd_texture_dist = 30.0
common.export(STREAM)
common.save_blend(os.path.join(HERE, NAME + ".blend"))

# ---------------------------------------------------------------------------
# 確認用の描画
# ---------------------------------------------------------------------------
shot = common.setup_render(PREVIEW)
scene = bpy.context.scene


def show(d, on):
    for o in [d] + list(d.children_recursive):
        if "bound" not in str(o.sollum_type).lower():
            o.hide_render = not on


show(wall, False)
scene.render.resolution_x, scene.render.resolution_y = 1200, 1000
c = (0.0, 0.0, 1.0)
shot("front", (0.0, -4.2, 1.2), c, 40)
shot("three_quarter", (2.4, -3.2, 1.7), c, 40)
shot("side", (4.0, 0.0, 1.1), c, 40)
shot("back", (-2.4, 3.2, 1.6), c, 40)
shot("tray", (0.10, -0.95, 1.25), (0.03, -0.04, 0.91), 35)
shot("caster", (1.30, -0.55, 0.30), (POST_X, -CASTER_Y, 0.06), 45)
shot("pivot", (1.35, -0.55, 1.55), (POST_X, 0.0, CZ), 50)

# ox_inventory のアイコン。背景は透明、斜め前から
scene.render.film_transparent = True
scene.render.resolution_x = scene.render.resolution_y = 256
scene.display.render_aa = "32"
shot("icon", (2.6, -3.6, 1.9), (0.0, 0.0, 0.98), 40)
shutil.copyfile(os.path.join(PREVIEW, "icon.png"), os.path.join(INSTALL, "whiteboard.png"))

# ---------------------------------------------------------------------------
# 壁掛けの写真。書き出しの後なので、壁と床（ただのメッシュ）を足し、モデルを動かしてよい
# ---------------------------------------------------------------------------
scene.render.film_transparent = False
scene.render.resolution_x, scene.render.resolution_y = 1200, 1000
scene.display.render_aa = "8"


def flat(name, ps, color):
    me = bpy.data.meshes.new(name)
    me.from_pydata(ps, [], [(0, 1, 2, 3)])
    m = bpy.data.materials.new(name)
    m.diffuse_color = color
    me.materials.append(m)
    o = bpy.data.objects.new(name, me)
    bpy.context.collection.objects.link(o)
    return o


WALL_Z = 1.45  # 壁掛けの板の中心の高さ（写真だけの値）
backwall = flat("photo_wall", [(-1.6, 0.0, 0.0), (1.6, 0.0, 0.0), (1.6, 0.0, 2.8), (-1.6, 0.0, 2.8)], (0.78, 0.76, 0.72, 1.0))
floor = flat("photo_floor", [(-1.6, -2.5, 0.0), (1.6, -2.5, 0.0), (1.6, 0.0, 0.0), (-1.6, 0.0, 0.0)], (0.45, 0.42, 0.40, 1.0))
show(wb, False)
show(wall, True)
wall.location = (0.0, 0.0, WALL_Z)
c = (0.0, 0.0, WALL_Z - 0.05)
shot("wall_front", (0.0, -3.4, 1.4), c, 40)
shot("wall_three_quarter", (2.0, -2.7, 1.8), c, 40)
shot("wall_side", (2.6, -0.9, 1.5), (0.0, -0.05, WALL_Z), 45)
backwall.hide_render = True  # 壁を隠して裏の金具を見る
shot("wall_back_hanger", (1.0, 1.2, 1.2), (0.0, 0.0, WALL_Z), 40)
backwall.hide_render = False

# 2 つを並べた写真（README の先頭）。脚付きは左、壁掛けは右の壁に
show(wb, True)
wb.location = (-1.25, -0.7, 0.0)
wall.location = (0.85, 0.0, WALL_Z)
backwall.data.vertices[0].co.x = backwall.data.vertices[3].co.x = -3.2  # 脚付きは壁から離して前に置く
backwall.data.vertices[1].co.x = backwall.data.vertices[2].co.x = 2.4
floor.data.vertices[0].co.x = floor.data.vertices[3].co.x = -3.2
floor.data.vertices[1].co.x = floor.data.vertices[2].co.x = 2.4
floor.data.vertices[0].co.y = floor.data.vertices[1].co.y = -4.0
scene.render.resolution_x, scene.render.resolution_y = 1600, 900
shot("lineup", (0.2, -5.4, 1.9), (-0.15, -0.3, 1.05), 38)
print("done")
