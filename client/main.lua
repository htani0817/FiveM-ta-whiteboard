-- ta-whiteboard クライアント側
-- ・ボードのモデルは近くに来た人が自分の画面にだけ出す（ネットワークの物体にしない）
-- ・絵は DUI（見えないブラウザ）に出して、板の上に貼る。近い順に Config.MaxRendered 台まで
-- ・書く画面と拡大表示は NUI（html/index.html）

local RES = GetCurrentResourceName()
local TXD_NAME = 'ta_whiteboard_txd'

local boards = {}   -- [id] = サーバーから来た情報 ＋ obj（出した物体）・geo（絵を貼る四隅）
local cache = {}    -- [id] = { version, image }（受け取った絵）
local fetching = {} -- [id] = true（取りに行っている最中）
local me = { cid = nil, admin = false }
local editingId = nil   -- 自分が書いているボード
local viewing = false   -- 拡大表示を開いているか
local placing = false   -- 置く場所を選んでいるか
local savingImage = {}  -- [id] = 確定で送った絵（届いた版を覚えるため）

-- 描画（DRAW_TEXTURED_POLY は古い名前 DrawSpritePoly でも呼べる）
local drawTexturedPoly = DrawTexturedPoly or DrawSpritePoly or function(...)
    Citizen.InvokeNative(0x29280002282F1928, ...)
end

local function notify(message, kind)
    lib.notify({ description = message, type = kind or 'inform' })
end

-- ================== サーバーとのやりとり ==================

local seq = 0
local pending = {} -- 要求の番号 → promise

-- サーバーに投げて、決まったイベントで返ってくる答えを待つ（latent の答えは lib.callback で受けられないため）
local function request(send, timeout)
    seq = seq + 1
    local id = seq
    local p = promise.new()
    pending[id] = p
    send(id)
    SetTimeout(timeout or 30000, function()
        if pending[id] then
            pending[id] = nil
            p:resolve({ ok = false, message = 'サーバーから応答がありません' })
        end
    end)
    return Citizen.Await(p)
end

RegisterNetEvent('ta-whiteboard:client:reply', function(id, res)
    local p = pending[id]
    if not p then return end
    pending[id] = nil
    p:resolve(type(res) == 'table' and res or { ok = false, message = '応答を読めませんでした' })
end)

-- 絵を手に入れる。版 0 は何も書いていない（白）。戻り値: 取れたか, 絵（白なら nil）
local function getImage(id)
    local b = boards[id]
    if not b then return false end
    if b.version == 0 then return true, nil end
    local c = cache[id]
    if c and c.version >= b.version then return true, c.image end
    -- 同じボードを二重に取りに行かない
    while fetching[id] do Wait(100) end
    c = cache[id]
    if c and boards[id] and c.version >= boards[id].version then return true, c.image end
    fetching[id] = true
    local res
    for _ = 1, 3 do
        res = request(function(r) TriggerServerEvent('ta-whiteboard:server:getImage', r, id) end, 60000)
        if not res.busy then break end
        Wait(1100)
    end
    fetching[id] = nil
    if not res.ok then return false end
    cache[id] = { version = res.version, image = res.image }
    return true, res.image
end

-- ================== DUI（板に貼る絵） ==================

local runtimeTxd = nil
local slots = {} -- [番号] = { object, tex, ready, board, version, editor }

local function createSlot(i)
    local url = ('https://cfx-nui-%s/html/board.html?slot=%d'):format(RES, i)
    local object = CreateDui(url, Config.DuiWidth, Config.DuiHeight)
    if not object then return nil end
    -- テクスチャ辞書は1回だけ作る（同名の再作成を避ける）
    if not runtimeTxd then runtimeTxd = CreateRuntimeTxd(TXD_NAME) end
    local tex = 'ta_whiteboard_' .. i
    CreateRuntimeTextureFromDuiHandle(runtimeTxd, tex, GetDuiHandle(object))
    local slot = { object = object, tex = tex, ready = false }
    slots[i] = slot

    -- IsDuiAvailable は「ブラウザが作られたか」だけ。ページの準備完了（duiReady）も待つ。届かない環境でも一定時間で進む
    CreateThread(function()
        local deadline = GetGameTimer() + 10000
        while slots[i] == slot and not IsDuiAvailable(object) and GetGameTimer() < deadline do Wait(0) end
        deadline = GetGameTimer() + 1500
        while slots[i] == slot and not slot.pageReady and GetGameTimer() < deadline do Wait(0) end
        slot.ready = true
    end)
    return slot
end

local function sendDui(slot, message)
    SendDuiMessage(slot.object, json.encode(message))
end

RegisterNUICallback('duiReady', function(data, cb)
    local slot = slots[tonumber(type(data) == 'table' and data.slot or nil) or -1]
    if slot then slot.pageReady = true end
    cb('ok')
end)

-- 枠にボードを割り当てて、絵と「書いている人」を送る
-- 読み込み中は slot.loading。割り当てが変わったら token で古い読み込みを捨てる
local function showOnSlot(slot, id)
    if slot.board ~= id then slot.shown = false end
    slot.board, slot.loading = id, true
    local token = {}
    slot.token = token
    CreateThread(function()
        while not slot.ready do Wait(50) end
        local b = boards[id]
        if slot.token ~= token or not b then return end
        local version = b.version
        local ok, image = getImage(id)
        if slot.token ~= token then return end
        if not ok then
            -- 取れなかった。少し待ってから次の見回りでやり直す
            Wait(5000)
            if slot.token == token then slot.loading = false end
            return
        end
        sendDui(slot, { action = 'image', image = image })
        slot.version = version
        slot.editor = boards[id] and boards[id].editor or nil
        sendDui(slot, { action = 'editor', name = slot.editor })
        slot.shown, slot.loading = true, false
    end)
end

local function freeSlot(slot)
    slot.board, slot.shown, slot.version, slot.editor, slot.loading, slot.token = nil, false, nil, nil, false, nil
    if slot.ready then sendDui(slot, { action = 'image', image = nil }) end
end

-- 近い順にボードを選んで枠に割り当てる
local function assignSlots()
    local pos = GetEntityCoords(PlayerPedId())
    local list = {}
    for id, b in pairs(boards) do
        if b.geo and (b.version > 0 or b.editor) then
            local d = #(pos - b.geo.center)
            if d <= Config.ViewDistance then list[#list + 1] = { id = id, d = d } end
        end
    end
    table.sort(list, function(a, c) return a.d < c.d end)
    local wanted = {}
    for i = 1, math.min(#list, Config.MaxRendered) do wanted[list[i].id] = true end

    -- 要らなくなった枠を空ける。残る枠は新しい版・書いている人の変化を送り直す
    local placed = {}
    for _, slot in pairs(slots) do
        if slot.board then
            local b = boards[slot.board]
            if not wanted[slot.board] or not b then
                freeSlot(slot)
            else
                placed[slot.board] = true
                if not slot.loading and b.version ~= slot.version then
                    showOnSlot(slot, slot.board)
                elseif not slot.loading and b.editor ~= slot.editor then
                    slot.editor = b.editor
                    sendDui(slot, { action = 'editor', name = b.editor })
                end
            end
        end
    end
    -- 新しく見えるボードを空いた枠へ
    for id in pairs(wanted) do
        if not placed[id] then
            local free = nil
            for i = 1, Config.MaxRendered do
                if not slots[i] then free = createSlot(i) break end
                if not slots[i].board then free = slots[i] break end
            end
            if free then showOnSlot(free, id) end
        end
    end
end

-- 板の四隅（物体は動かないので、出したときに一度だけ求める）
local function surfaceOf(obj, mount)
    local s = Mount.surface(mount)
    local function at(x, z) return GetOffsetFromEntityInWorldCoords(obj, x, s.y, z) end
    return {
        tl = at(-s.halfWidth, s.top), tr = at(s.halfWidth, s.top),
        bl = at(-s.halfWidth, s.bottom), br = at(s.halfWidth, s.bottom),
        center = at(0.0, (s.top + s.bottom) / 2),
    }
end

-- 毎フレーム、割り当てた枠の絵を板に貼る（表から見える向きの三角形 2 枚）
CreateThread(function()
    while true do
        local drew = false
        for _, slot in pairs(slots) do
            local b = slot.shown and boards[slot.board]
            if b and b.geo then
                local g = b.geo
                drawTexturedPoly(g.tl.x, g.tl.y, g.tl.z, g.bl.x, g.bl.y, g.bl.z, g.tr.x, g.tr.y, g.tr.z,
                    255, 255, 255, 255, TXD_NAME, slot.tex, 0.0, 0.0, 1.0, 0.0, 1.0, 1.0, 1.0, 0.0, 1.0)
                drawTexturedPoly(g.tr.x, g.tr.y, g.tr.z, g.bl.x, g.bl.y, g.bl.z, g.br.x, g.br.y, g.br.z,
                    255, 255, 255, 255, TXD_NAME, slot.tex, 1.0, 0.0, 1.0, 0.0, 1.0, 1.0, 1.0, 1.0, 1.0)
                drew = true
            end
        end
        Wait(drew and 0 or 300)
    end
end)

-- ================== 物体を出す・しまう ==================

local startEdit, openView, pickUp -- 前方宣言

local function despawn(b)
    if b.obj and DoesEntityExist(b.obj) then
        exports.ox_target:removeLocalEntity(b.obj)
        DeleteEntity(b.obj)
    end
    b.obj, b.geo = nil, nil
end

local function canPickUp(b)
    return me.admin or (me.cid ~= nil and b.ownerCid == me.cid)
end

local function spawn(b)
    local mount = Mount.of(b)
    local model = Mount.model(mount)
    if not pcall(lib.requestModel, model, 10000) then
        print('[ta-whiteboard] モデルを読み込めません。stream/ と data_file を確かめてください')
        return
    end
    local obj = CreateObjectNoOffset(model, b.x, b.y, b.z, false, false, false)
    SetEntityHeading(obj, b.heading)
    FreezeEntityPosition(obj, true)
    SetModelAsNoLongerNeeded(model)
    b.obj = obj
    b.geo = surfaceOf(obj, mount)

    local id = b.id
    exports.ox_target:addLocalEntity(obj, {
        {
            name = 'ta_whiteboard_write', icon = 'fa-solid fa-pen', label = '書く', distance = Config.InteractDistance,
            onSelect = function() startEdit(id) end,
        },
        {
            name = 'ta_whiteboard_view', icon = 'fa-solid fa-magnifying-glass-plus', label = '近づいて見る', distance = Config.InteractDistance,
            onSelect = function() openView(id) end,
        },
        {
            name = 'ta_whiteboard_pickup', icon = 'fa-solid fa-box', label = '片付ける', distance = Config.InteractDistance,
            canInteract = function() return boards[id] ~= nil and canPickUp(boards[id]) end,
            onSelect = function() pickUp(id) end,
        },
    })
end

-- 近くのボードだけ出す
CreateThread(function()
    while true do
        local pos = GetEntityCoords(PlayerPedId())
        for _, b in pairs(boards) do
            local d = #(pos - vector3(b.x, b.y, b.z))
            if not b.obj and d <= Config.SpawnDistance then
                spawn(b)
            elseif b.obj and d > Config.SpawnDistance + 10.0 then
                despawn(b)
            end
        end
        assignSlots()
        Wait(500)
    end
end)

local function setBoard(data)
    local old = boards[data.id]
    if old then
        -- 位置は変わらない。版と書いている人だけ入れ替える
        old.version, old.editor, old.ownerName = data.version, data.editor, data.ownerName
        return
    end
    boards[data.id] = data
end

local function forget(id)
    local b = boards[id]
    if not b then return end
    despawn(b)
    boards[id] = nil
    cache[id] = nil
    for _, slot in pairs(slots) do
        if slot.board == id then freeSlot(slot) end
    end
end

local function loadAll()
    local res = lib.callback.await('ta-whiteboard:list', false)
    if not res then return end
    me.cid, me.admin = res.cid, res.admin == true
    local keep = {}
    for _, data in ipairs(res.boards or {}) do
        keep[data.id] = true
        setBoard(data)
    end
    for id in pairs(boards) do
        if not keep[id] then forget(id) end
    end
end

RegisterNetEvent('ta-whiteboard:client:reload', loadAll)
AddEventHandler('QBCore:Client:OnPlayerLoaded', loadAll)
CreateThread(function()
    while not NetworkIsPlayerActive(PlayerId()) do Wait(500) end
    loadAll()
end)

RegisterNetEvent('ta-whiteboard:client:added', function(data)
    if type(data) == 'table' and data.id then setBoard(data) end
end)

local closeUi -- 前方宣言

RegisterNetEvent('ta-whiteboard:client:removed', function(id)
    if editingId == id then
        editingId = nil
        closeUi()
        notify('書いていたボードが片付けられました', 'error')
    end
    forget(id)
end)

RegisterNetEvent('ta-whiteboard:client:updated', function(id, version)
    local b = boards[id]
    if not b then return end
    b.version = version
    -- 自分が確定した絵は、取りに行かずにそのまま覚える
    if savingImage[id] then
        cache[id] = { version = version, image = savingImage[id] }
        savingImage[id] = nil
    end
end)

RegisterNetEvent('ta-whiteboard:client:editing', function(id, name)
    local b = boards[id]
    if b then b.editor = name end
end)

-- ================== 置く（置き場所のプレビュー） ==================

local function rotationToDirection(rot)
    local x, z = math.rad(rot.x), math.rad(rot.z)
    local c = math.abs(math.cos(x))
    return vector3(-math.sin(z) * c, math.cos(z) * c, math.sin(x))
end

-- カメラの向きの先で、床や壁に当たった所
local function castFromCamera(distance, ignore)
    local from = GetGameplayCamCoord()
    local to = from + rotationToDirection(GetGameplayCamRot(2)) * distance
    local handle = StartExpensiveSynchronousShapeTestLosProbe(from.x, from.y, from.z, to.x, to.y, to.z, 1 | 16, ignore, 7)
    local _, hit, coords, normal = GetShapeTestResult(handle)
    return hit == 1, coords, normal
end

-- 2 点の間を線で調べる（床・壁・物に当たったか）
local function probe(from, to, ignore)
    local handle = StartExpensiveSynchronousShapeTestLosProbe(from.x, from.y, from.z, to.x, to.y, to.z, 1 | 16, ignore, 7)
    local _, hit, coords, normal = GetShapeTestResult(handle)
    return hit == 1, coords, normal
end

-- 置き場所を探す（脚付き）。カメラの先が床で、近ければそこ。
-- 空を向いている・遠すぎるときは、向いている方向の手前で真下の床を探す
local function findSpot(ghost)
    local pos = GetEntityCoords(PlayerPedId())
    local maxDist = Config.Place.maxDistance
    local hit, coords, normal = castFromCamera(maxDist + 6.0, ghost)
    if hit and #(pos - coords) <= maxDist then return true, coords, normal end

    local dir = hit and (coords - pos) or rotationToDirection(GetGameplayCamRot(2))
    local flat = vector3(dir.x, dir.y, 0.0)
    local len = #flat
    if len < 0.01 then
        flat = GetEntityForwardVector(PlayerPedId())
        len = 2.0
    else
        flat = flat / len
    end
    local reach = hit and math.min(len, maxDist - 0.5) or 2.0
    local above = pos + flat * reach + vector3(0.0, 0.0, 0.5)

    -- 自分とその場所の間に壁があれば置かない（壁の向こうに置かないため）
    if probe(pos + vector3(0.0, 0.0, 0.5), above, ghost) then return false end

    return probe(above, above - vector3(0.0, 0.0, 3.5), ghost)
end

-- 壁の向き（当たった面の向き）から、板の表が手前を向く heading を求める
-- 表（-Y）の向きは (sin h, -cos h) なので、それが面の向き (nx, ny) になる h
local function wallHeading(normal)
    return math.deg(math.atan(normal.x, -normal.y)) % 360.0
end

-- 掛け場所を探す（壁掛け）。カメラの先の壁に当たった所が板の中心になる
-- 戻り値: 見つかったか, 当たった所, 面の向き, heading
local function findWallSpot(ghost)
    local hit, coords, normal = castFromCamera(Config.Place.maxDistance + 6.0, ghost)
    if not hit then return false end
    local flat = #vector3(normal.x, normal.y, 0.0)
    if flat < 0.01 then return true, coords, normal, nil end -- 床か天井。heading は決まらない
    return true, coords, normal, wallHeading(normal)
end

-- 板の四隅と真ん中で、壁が平らに続いていて手前に物が無いか
-- 板の外形の各点で、壁の手前 25 cm から奥 10 cm へ線を引き、壁に当たった深さを見る
local function wallFits(coords, heading, ghost)
    local rx, ry, nx, ny = Mount.axes(heading)
    local front = vector3(-nx, -ny, 0.0) -- 表の向き（壁から手前へ）
    local right = vector3(rx, ry, 0.0)
    local box, tol = Config.WallBox, Config.Place.wallFlatness
    local w, top, bottom = box.halfWidth, box.top, box.bottom
    local points = { { -w, top }, { w, top }, { -w, bottom }, { w, bottom }, { 0.0, 0.0 }, { 0.0, top }, { 0.0, bottom } }
    for _, p in ipairs(points) do
        local at = coords + right * p[1] + vector3(0.0, 0.0, p[2])
        local hit, hitAt = probe(at + front * 0.25, at - front * 0.10, ghost)
        if not hit then return false end
        -- 当たった所の、壁の面からの手前への距離（＋なら手前に何かある、－なら壁がへこんでいる）
        local d = (hitAt.x - at.x) * front.x + (hitAt.y - at.y) * front.y
        if math.abs(d) > tol then return false end
    end
    return true
end

-- 置けるか（距離・床や壁の傾き・ほかのボードとの間）。置けなければ理由を返す
local function placeProblem(mount, coords, normal, heading, ghost)
    local pos = GetEntityCoords(PlayerPedId())
    if #(pos - coords) > Config.Place.maxDistance then return '遠すぎます' end
    if mount == Mount.WALL then
        if not heading or math.abs(normal.z) > Config.Place.wallMaxTilt then return '壁に向けてください' end
        if not wallFits(coords, heading, ghost) then return 'ここには掛けられません（壁が平らでないか、周りに物があります）' end
    elseif normal.z < 0.8 then
        return '平らな床に置いてください'
    end
    local here = { mount = mount, x = coords.x, y = coords.y, z = coords.z, heading = heading or 0.0 }
    for _, b in pairs(boards) do
        if Mount.tooClose(here, b) then return 'ほかのボードに近すぎます' end
    end
    return nil
end

local CONTROLS_BLOCKED = { 14, 15, 16, 17, 24, 25, 37, 38, 44, 47, 140, 141, 142, 177, 191, 199, 200, 257, 263 }

local lastMount = Mount.STAND -- 前に使った置き方（次に置くときもそこから始める）

local function makeGhost(mount)
    local model = Mount.model(mount)
    if not pcall(lib.requestModel, model, 10000) then return nil end
    local start = GetEntityCoords(PlayerPedId())
    local ghost = CreateObjectNoOffset(model, start.x, start.y, start.z - 5.0, false, false, false)
    SetEntityAlpha(ghost, 170, false)
    SetEntityCollision(ghost, false, false)
    FreezeEntityPosition(ghost, true)
    SetModelAsNoLongerNeeded(model)
    return ghost
end

local function placeBoard()
    if placing or editingId or viewing then return end
    if IsPedInAnyVehicle(PlayerPedId(), false) then return notify('乗り物の中では置けません', 'error') end
    local mount = lastMount
    local ghost = makeGhost(mount)
    if not ghost then return notify('モデルを読み込めませんでした', 'error') end
    placing = true

    -- 脚付きは板の表（-Y）が自分の方を向くように置く。壁掛けは壁の向きで決まる
    local heading = GetEntityHeading(PlayerPedId())
    local lastText = nil
    local result = nil

    while placing do
        for _, c in ipairs(CONTROLS_BLOCKED) do DisableControlAction(0, c, true) end

        -- G で脚付きと壁掛けを切り替える（見本のモデルも入れ替える）
        if IsDisabledControlJustPressed(0, 47) then
            local other = mount == Mount.WALL and Mount.STAND or Mount.WALL
            local g = makeGhost(other)
            if g then
                DeleteEntity(ghost)
                ghost, mount, lastMount = g, other, other
            else
                notify('モデルを読み込めませんでした', 'error')
            end
        end

        local hit, coords, normal, wallH
        if mount == Mount.WALL then
            hit, coords, normal, wallH = findWallSpot(ghost)
        else
            hit, coords, normal = findSpot(ghost)
        end
        local useHeading = mount == Mount.WALL and wallH or heading

        -- 「hit and placeProblem() or ...」と書くと、置ける（nil）ときも右側になるので分けて書く
        local problem
        if hit then
            problem = placeProblem(mount, coords, normal, useHeading, ghost)
        else
            problem = mount == Mount.WALL and '壁が見つかりません' or '床が見つかりません'
        end
        if hit and useHeading then
            SetEntityCoordsNoOffset(ghost, coords.x, coords.y, coords.z, false, false, false)
            SetEntityHeading(ghost, useHeading)
            SetEntityVisible(ghost, true, false)
            if mount == Mount.WALL then
                -- 掛けられないときは見本を薄くする
                SetEntityAlpha(ghost, problem and 90 or 190, false)
            else
                local r, g = problem and 220 or 60, problem and 60 or 200
                DrawMarker(25, coords.x, coords.y, coords.z + 0.02, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
                    2.0, 0.8, 1.0, r, g, 80, 120, false, false, 2, false, nil, nil, false)
            end
        else
            SetEntityVisible(ghost, false, false)
        end

        local keys
        if mount == Mount.WALL then
            keys = '[E] 掛ける　[G] 脚付きにする　[Backspace] やめる'
        else
            keys = '[E] 置く　[ホイール / ← →] 回す　[G] 壁掛けにする　[Backspace] やめる'
        end
        local text = keys .. (problem and ('\n' .. problem) or '')
        if text ~= lastText then
            lib.showTextUI(text, { position = 'left-center' })
            lastText = text
        end

        if mount == Mount.STAND then
            if IsDisabledControlJustPressed(0, 15) then heading = heading + Config.Place.rotateStep end
            if IsDisabledControlJustPressed(0, 14) then heading = heading - Config.Place.rotateStep end
            if IsDisabledControlPressed(0, 174) then heading = heading + 90.0 * GetFrameTime() end
            if IsDisabledControlPressed(0, 175) then heading = heading - 90.0 * GetFrameTime() end
            heading = heading % 360.0
        end

        if IsDisabledControlJustPressed(0, 177) or IsDisabledControlJustPressed(0, 200) or IsDisabledControlJustPressed(0, 25) then
            placing = false
        elseif (IsDisabledControlJustPressed(0, 38) or IsDisabledControlJustPressed(0, 191)) and hit then
            if problem then
                notify(problem, 'error')
            else
                result = { mount = mount, x = coords.x, y = coords.y, z = coords.z, heading = useHeading }
                placing = false
            end
        end
        Wait(0)
    end

    lib.hideTextUI()
    DeleteEntity(ghost)
    if result then
        local res = lib.callback.await('ta-whiteboard:place', false, result)
        if res and res.ok then
            notify(result.mount == Mount.WALL and 'ホワイトボードを壁に掛けました' or 'ホワイトボードを置きました', 'success')
        else
            notify(res and res.message or '置けませんでした', 'error')
        end
    end
end

-- ox_inventory の items.lua で client = { event = 'ta-whiteboard:client:use' }
AddEventHandler('ta-whiteboard:client:use', function()
    placeBoard()
end)

-- ================== 片付ける ==================

pickUp = function(id)
    local b = boards[id]
    if not b then return end
    local answer = lib.alertDialog({
        header = 'ホワイトボードを片付ける',
        content = '書いてある内容は消えます。片付けるとアイテムに戻ります。',
        centered = true, cancel = true,
        labels = { confirm = '片付ける', cancel = 'やめる' },
    })
    if answer ~= 'confirm' then return end
    local res = lib.callback.await('ta-whiteboard:remove', false, id)
    if res and res.ok then
        notify('片付けました', 'success')
    else
        notify(res and res.message or '片付けられませんでした', 'error')
    end
end

-- ================== NUI（書く・見る） ==================

local function editorConfig()
    return {
        width = Config.ImageWidth, height = Config.ImageHeight,
        colors = Config.Editor.colors, recentColors = Config.Editor.recentColors,
        widths = Config.Editor.widths, textSizes = Config.Editor.textSizes,
        maxHistory = Config.Editor.maxHistory, maxChars = Config.MaxImageChars,
    }
end

closeUi = function()
    viewing = false
    SetNuiFocus(false, false)
    SendNUIMessage({ action = 'hide' })
end

RegisterNUICallback('ready', function(_, cb)
    cb(editorConfig())
end)

startEdit = function(id)
    if editingId or placing or viewing then return end
    local b = boards[id]
    if not b then return end
    if b.editor then return notify(('%sさんが書いています'):format(b.editor), 'error') end
    local res = lib.callback.await('ta-whiteboard:beginEdit', false, id)
    if not res or not res.ok then return notify(res and res.message or '書けませんでした', 'error') end
    boards[id].version = res.version
    local ok, image = getImage(id)
    if not ok then
        -- 今の絵が取れないまま書くと、上書きで消してしまう
        TriggerServerEvent('ta-whiteboard:server:endEdit', id)
        return notify('今の絵を読み込めませんでした。少し待ってからもう一度', 'error')
    end
    editingId = id
    SendNUIMessage({ action = 'edit', id = id, image = image, config = editorConfig() })
    SetNuiFocus(true, true)
    -- 書いている合図（落ちたときはサーバーが時間で鍵を外す）
    CreateThread(function()
        while editingId == id do
            Wait(15000)
            if editingId == id then TriggerServerEvent('ta-whiteboard:server:keepEdit', id) end
        end
    end)
end

openView = function(id)
    if editingId or placing or viewing then return end
    local b = boards[id]
    if not b then return end
    local ok, image = getImage(id)
    if not ok then return notify('絵を読み込めませんでした', 'error') end
    viewing = true
    SendNUIMessage({ action = 'view', image = image, owner = b.ownerName, editor = b.editor, config = editorConfig() })
    SetNuiFocus(true, true)
end

-- 確定: 絵を送って保存する
RegisterNUICallback('commit', function(data, cb)
    local id = editingId
    if not id or type(data) ~= 'table' or type(data.image) ~= 'string' then
        cb({ ok = false, message = '書いているボードがありません' })
        return
    end
    savingImage[id] = data.image
    local res = request(function(r)
        TriggerLatentServerEvent('ta-whiteboard:server:save', Config.TransferBps, r, { id = id, image = data.image })
    end, 60000)
    if res.ok then
        if not cache[id] or cache[id].version < res.version then cache[id] = { version = res.version, image = data.image } end
        savingImage[id] = nil
        editingId = nil
        closeUi()
        notify('ボードに書きました', 'success')
    else
        savingImage[id] = nil
    end
    cb(res)
end)

-- 取り消し: 下書きを捨てる
RegisterNUICallback('cancel', function(_, cb)
    if editingId then
        TriggerServerEvent('ta-whiteboard:server:endEdit', editingId)
        editingId = nil
    end
    closeUi()
    cb({ ok = true })
end)

RegisterNUICallback('closeView', function(_, cb)
    closeUi()
    cb({ ok = true })
end)

-- ================== 管理者 ==================

RegisterNetEvent('ta-whiteboard:client:adminMenu', function()
    local list = lib.callback.await('ta-whiteboard:adminList', false)
    if not list then return notify('管理者だけが使えます', 'error') end
    local pos = GetEntityCoords(PlayerPedId())
    local options = {}
    for _, b in ipairs(list) do
        local d = #(pos - vector3(b.x, b.y, b.z))
        local sub = 'ta_whiteboard_admin_' .. b.id
        lib.registerContext({
            id = sub, title = ('#%d %s'):format(b.id, b.ownerName), menu = 'ta_whiteboard_admin',
            options = {
                {
                    title = 'ウェイポイントを置く', icon = 'location-dot',
                    onSelect = function() SetNewWaypoint(b.x, b.y) notify('マップに印を付けました') end,
                },
                {
                    title = '片付ける（アイテムは戻らない）', icon = 'trash',
                    onSelect = function()
                        local answer = lib.alertDialog({
                            header = ('ボード #%d を片付ける'):format(b.id),
                            content = ('置いた人: %s\n書いてある内容も消えます。'):format(b.ownerName),
                            centered = true, cancel = true, labels = { confirm = '片付ける', cancel = 'やめる' },
                        })
                        if answer ~= 'confirm' then return end
                        local res = lib.callback.await('ta-whiteboard:adminRemove', false, b.id)
                        notify(res and res.ok and '片付けました' or (res and res.message or '片付けられませんでした'), res and res.ok and 'success' or 'error')
                    end,
                },
            },
        })
        options[#options + 1] = {
            title = ('#%d %s'):format(b.id, b.ownerName),
            description = ('%s・%.0f m 先・版 %d%s'):format(Mount.of(b) == Mount.WALL and '壁掛け' or '脚付き', d, b.version, b.editor and ('・%sさんが書いています'):format(b.editor) or ''),
            icon = 'chalkboard', menu = sub,
        }
    end
    if #options == 0 then options[1] = { title = '置かれたボードはありません', disabled = true } end
    lib.registerContext({ id = 'ta_whiteboard_admin', title = ('ホワイトボード（%d 台）'):format(#list), options = options })
    lib.showContext('ta_whiteboard_admin')
end)

-- ================== 後始末 ==================

AddEventHandler('onResourceStop', function(name)
    if name ~= RES then return end
    placing = false
    if editingId then TriggerServerEvent('ta-whiteboard:server:endEdit', editingId) end
    for _, b in pairs(boards) do despawn(b) end
    for _, slot in pairs(slots) do DestroyDui(slot.object) end
    SetNuiFocus(false, false)
end)
