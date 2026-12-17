-- 置き方（脚付き stand・壁掛け wall）ごとの値と、ボードどうしの間隔の判定
-- クライアント（置く画面）とサーバー（置く要求の検査）で同じ判定を使う
-- ボードの位置 x, y, z はモデルの原点。脚付きは床の中心、壁掛けは壁の面・板の中心

Mount = {}

Mount.STAND = 'stand'
Mount.WALL = 'wall'

function Mount.valid(mount)
    return mount == Mount.STAND or mount == Mount.WALL
end

-- 古いデータ（置き方の無いボード）は脚付き
function Mount.of(board)
    return board and board.mount == Mount.WALL and Mount.WALL or Mount.STAND
end

function Mount.model(mount)
    return mount == Mount.WALL and Config.WallModel or Config.Model
end

function Mount.surface(mount)
    return mount == Mount.WALL and Config.WallSurface or Config.Surface
end

-- 向き heading（度）のときのモデルの右（+X）と奥（+Y）。正面（書く面）は奥の逆
-- GTA の heading は z 軸まわりに左回り。0 度で +Y が北を向く
function Mount.axes(heading)
    local h = math.rad(heading or 0.0)
    local c, s = math.cos(h), math.sin(h)
    return c, s, -s, c -- 右 x, 右 y, 奥 x, 奥 y
end

-- 板の面の中心（ワールド座標）
function Mount.center(board)
    local mount = Mount.of(board)
    local surf = Mount.surface(mount)
    local _, _, bx, by = Mount.axes(board.heading)
    return board.x + bx * surf.y, board.y + by * surf.y, board.z + (surf.top + surf.bottom) / 2
end

-- 2 つの角度の差（0〜180 度）
local function angleDiff(a, b)
    return math.abs((a - b + 180.0) % 360.0 - 180.0)
end

-- a と b（どちらも { mount, x, y, z, heading }）が近すぎるか
-- 同じ壁に並ぶ壁掛けどうしは、枠の長方形が重ならなければよい（横や上下にすき間なく並べられる）
-- それ以外は、板の中心どうしが Config.Place.minSpacing より近ければ近すぎる
function Mount.tooClose(a, b)
    local ax, ay, az = Mount.center(a)
    local bx, by, bz = Mount.center(b)
    local dx, dy, dz = bx - ax, by - ay, bz - az
    if Mount.of(a) == Mount.WALL and Mount.of(b) == Mount.WALL and angleDiff(a.heading, b.heading) <= 15.0 then
        local rx, ry, nx, ny = Mount.axes(a.heading)
        -- 壁に垂直な向きの差が小さければ同じ壁
        if math.abs(dx * nx + dy * ny) < 0.15 then
            local box, gap = Config.WallBox, Config.Place.wallGap
            local across = math.abs(dx * rx + dy * ry)
            return across < box.halfWidth * 2 + gap and math.abs(dz) < (box.top - box.bottom) + gap
        end
    end
    return math.sqrt(dx * dx + dy * dy + dz * dz) < Config.Place.minSpacing
end
