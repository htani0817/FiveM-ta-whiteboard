-- ta-whiteboard サーバー側
-- ボードの位置と絵は DB に持つ。再起動しても、片付けるまで同じ場所に残る
-- 書けるのは誰でも（同時に 1 人まで）。片付けられるのは置いた人と管理者
-- クライアントから来た値は必ずここで検査する

local boards = {}   -- [id] = { id, ownerCid, ownerName, mount, x, y, z, heading, version }
local images = {}   -- [id] = data URI（読んだものだけ覚えておく）
local editing = {}  -- [id] = { src, name, at }（書いている人の鍵）
local lastAt = {}   -- src → { 種類 → 最後に受けた時刻（ミリ秒） }

-- IsPlayerAceAllowed は true ではなく 1 を返す（2026-11-11 に実機で確認）。どちらでも通す
local function isAdmin(src)
    if src == 0 then return true end
    local allowed = IsPlayerAceAllowed(tostring(src), Config.AdminAce)
    return allowed == true or allowed == 1
end

-- 同じ種類の要求が間を空けずに来たら断る
local function tooSoon(src, kind, wait)
    local now = GetGameTimer()
    lastAt[src] = lastAt[src] or {}
    local last = lastAt[src][kind]
    if last and now - last < wait then return true end
    lastAt[src][kind] = now
    return false
end

-- ================== 入力の検査 ==================

-- data:image/〇〇;base64, で始まり、base64 の文字だけでできていて、上限以内か
local function isDataUri(value, max, types)
    if type(value) ~= 'string' or #value > max then return false end
    local kind, at = value:match('^data:image/(%a+);base64,()')
    if not kind or not types[kind] then return false end
    if #value - at + 1 < 16 then return false end
    return value:find('[^%w%+/=]', at) == nil
end

local IMAGE_TYPES = { png = true }

local function toId(value)
    local n = tonumber(value)
    if not n or n < 1 or n ~= math.floor(n) or n > 2147483647 then return nil end
    return n
end

-- 有限の数か（NaN と無限大は断る）
local function finite(value)
    local n = tonumber(value)
    if not n or n ~= n or n == math.huge or n == -math.huge then return nil end
    return n
end

local function dist(ax, ay, az, bx, by, bz)
    local dx, dy, dz = ax - bx, ay - by, az - bz
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- ================== qbx_core と ox_inventory ==================

local function getPlayer(src)
    return exports.qbx_core:GetPlayer(src)
end

local function nameOf(player)
    local info = player.PlayerData.charinfo or {}
    local name = ((info.firstname or '') .. ' ' .. (info.lastname or '')):gsub('%c', ''):gsub('^%s+', ''):gsub('%s+$', '')
    if name == '' then name = '名無し' end
    if utf8.len(name) and utf8.len(name) > 32 then name = name:sub(1, utf8.offset(name, 33) - 1) end
    return name
end

-- ================== 状態 ==================

-- クライアントへ送る形（絵は入れない。絵は別に、要る人だけが取りに来る）
local function publicBoard(b)
    local e = editing[b.id]
    return {
        id = b.id, ownerCid = b.ownerCid, ownerName = b.ownerName, mount = b.mount,
        x = b.x, y = b.y, z = b.z, heading = b.heading, version = b.version,
        editor = e and e.name or nil,
    }
end

local function countOf(cid)
    local total, mine = 0, 0
    for _, b in pairs(boards) do
        total = total + 1
        if b.ownerCid == cid then mine = mine + 1 end
    end
    return total, mine
end

local function setEditing(id, value)
    editing[id] = value
    TriggerClientEvent('ta-whiteboard:client:editing', -1, id, value and value.name or nil)
end

-- 書いている人がこの src で、まだ切れていないか
local function holdsLock(src, id)
    local e = editing[id]
    return e ~= nil and e.src == src
end

-- その src が持っている鍵を全部外す（落ちたとき）
local function releaseAll(src)
    for id, e in pairs(editing) do
        if e.src == src then setEditing(id, nil) end
    end
end

AddEventHandler('playerDropped', function()
    local src = source
    lastAt[src] = nil
    releaseAll(src)
end)

-- 合図が途絶えた鍵を外す
CreateThread(function()
    while true do
        Wait(5000)
        local now = os.time()
        for id, e in pairs(editing) do
            if now - e.at > Config.EditTimeout then setEditing(id, nil) end
        end
    end
end)

-- ================== DB ==================

MySQL.ready(function()
    MySQL.query.await([[
        CREATE TABLE IF NOT EXISTS ta_whiteboards (
            id INT UNSIGNED NOT NULL AUTO_INCREMENT,
            owner_cid VARCHAR(64) NOT NULL,
            owner_name VARCHAR(64) NOT NULL,
            mount VARCHAR(8) NOT NULL DEFAULT 'stand',
            x DOUBLE NOT NULL,
            y DOUBLE NOT NULL,
            z DOUBLE NOT NULL,
            heading DOUBLE NOT NULL,
            image MEDIUMTEXT NULL,
            version INT UNSIGNED NOT NULL DEFAULT 0,
            created_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
            updated_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
            PRIMARY KEY (id),
            KEY owner_cid (owner_cid)
        ) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci
    ]])
    -- 1.0 の表には置き方（mount）の列が無い。無ければ足す（今あるボードは脚付きになる）
    -- MySQL 8 は ADD COLUMN IF NOT EXISTS が使えないので、列があるかを先に見る
    local hasMount = MySQL.scalar.await([[
        SELECT COUNT(*) FROM information_schema.COLUMNS
        WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'ta_whiteboards' AND COLUMN_NAME = 'mount'
    ]])
    if tonumber(hasMount) == 0 then
        MySQL.query.await("ALTER TABLE ta_whiteboards ADD COLUMN mount VARCHAR(8) NOT NULL DEFAULT 'stand' AFTER owner_name")
        print('[ta-whiteboard] 表に置き方（mount）の列を足しました')
    end
    -- 絵は重いので、起動時は位置だけ読む
    local rows = MySQL.query.await('SELECT id, owner_cid, owner_name, mount, x, y, z, heading, version FROM ta_whiteboards') or {}
    for _, r in ipairs(rows) do
        boards[r.id] = {
            id = r.id, ownerCid = r.owner_cid, ownerName = r.owner_name,
            mount = Mount.valid(r.mount) and r.mount or Mount.STAND,
            x = r.x, y = r.y, z = r.z, heading = r.heading, version = r.version,
        }
    end
    print(('[ta-whiteboard] ボード %d 台を読み込みました'):format(#rows))
    TriggerClientEvent('ta-whiteboard:client:reload', -1)
end)

-- 絵を読む（覚えていなければ DB から）
local function imageOf(id)
    if images[id] == nil then
        local value = MySQL.scalar.await('SELECT image FROM ta_whiteboards WHERE id = ?', { id })
        images[id] = value or false
    end
    return images[id] or nil
end

-- ================== 一覧 ==================

lib.callback.register('ta-whiteboard:list', function(src)
    local player = getPlayer(src)
    local list = {}
    for _, b in pairs(boards) do list[#list + 1] = publicBoard(b) end
    return {
        boards = list,
        cid = player and player.PlayerData.citizenid or nil,
        admin = isAdmin(src),
    }
end)

-- 絵を取りに来る（大きいので Latent で返す）
RegisterNetEvent('ta-whiteboard:server:getImage', function(reqId, id)
    local src = source
    local function reply(res)
        TriggerLatentClientEvent('ta-whiteboard:client:reply', src, Config.TransferBps, reqId, res)
    end
    id = toId(id)
    local b = id and boards[id]
    if not b then return reply({ ok = false }) end
    if tooSoon(src, 'img' .. id, 1000) then return reply({ ok = false, busy = true }) end
    reply({ ok = true, id = id, version = b.version, image = imageOf(id) })
end)

-- ================== 置く ==================

lib.callback.register('ta-whiteboard:place', function(src, data)
    if tooSoon(src, 'place', 1500) then return { ok = false, message = '少し待ってからにしてください' } end
    local player = getPlayer(src)
    if not player then return { ok = false, message = 'キャラクターが読み込まれていません' } end
    if type(data) ~= 'table' then return { ok = false } end
    local x, y, z, heading = finite(data.x), finite(data.y), finite(data.z), finite(data.heading)
    if not (x and y and z and heading) then return { ok = false, message = '置く場所が正しくありません' } end
    heading = heading % 360.0
    -- 置き方は脚付きと壁掛けだけ。無ければ脚付き（1.0 のクライアント）
    local mount = data.mount == nil and Mount.STAND or data.mount
    if not Mount.valid(mount) then return { ok = false, message = '置き方が正しくありません' } end

    -- 自分の近くにしか置けない
    local ped = GetPlayerPed(src)
    local p = GetEntityCoords(ped)
    if dist(p.x, p.y, p.z, x, y, z) > Config.Place.maxDistance + 1.5 then
        return { ok = false, message = '遠すぎて置けません' }
    end

    local cid = player.PlayerData.citizenid
    local total, mine = countOf(cid)
    if total >= Config.MaxTotal then return { ok = false, message = ('サーバー全体のボードが上限（%d 台）です'):format(Config.MaxTotal) } end
    if mine >= Config.MaxPerPlayer and not isAdmin(src) then
        return { ok = false, message = ('ボードは 1 人 %d 台までです'):format(Config.MaxPerPlayer) }
    end
    local here = { mount = mount, x = x, y = y, z = z, heading = heading }
    for _, b in pairs(boards) do
        if Mount.tooClose(here, b) then
            return { ok = false, message = 'ほかのボードに近すぎます' }
        end
    end

    -- アイテムを 1 つ受け取ってから DB に入れる。入らなければ返す
    if not exports.ox_inventory:RemoveItem(src, Config.Item, 1) then
        return { ok = false, message = 'ホワイトボードを持っていません' }
    end
    local name = nameOf(player)
    local id = MySQL.insert.await(
        'INSERT INTO ta_whiteboards (owner_cid, owner_name, mount, x, y, z, heading) VALUES (?, ?, ?, ?, ?, ?, ?)',
        { cid, name, mount, x, y, z, heading })
    if not id then
        exports.ox_inventory:AddItem(src, Config.Item, 1)
        return { ok = false, message = '保存に失敗しました' }
    end

    local b = { id = id, ownerCid = cid, ownerName = name, mount = mount, x = x, y = y, z = z, heading = heading, version = 0 }
    boards[id] = b
    images[id] = false
    TriggerClientEvent('ta-whiteboard:client:added', -1, publicBoard(b))
    return { ok = true, id = id }
end)

-- ================== 片付ける ==================

-- 消して、みんなに知らせる
local function removeBoard(id)
    MySQL.query.await('DELETE FROM ta_whiteboards WHERE id = ?', { id })
    boards[id] = nil
    images[id] = nil
    editing[id] = nil
    TriggerClientEvent('ta-whiteboard:client:removed', -1, id)
end

-- その場で片付ける。片付けた人にアイテムが戻る
lib.callback.register('ta-whiteboard:remove', function(src, id)
    if tooSoon(src, 'remove', 1000) then return { ok = false, message = '少し待ってからにしてください' } end
    id = toId(id)
    local b = id and boards[id]
    if not b then return { ok = false, message = 'そのボードはもうありません' } end
    local player = getPlayer(src)
    if not player then return { ok = false } end
    local admin = isAdmin(src)
    if b.ownerCid ~= player.PlayerData.citizenid and not admin then
        return { ok = false, message = '片付けられるのは置いた人だけです' }
    end
    local e = editing[id]
    if e and e.src ~= src and not admin then
        return { ok = false, message = ('%sさんが書いているので片付けられません'):format(e.name) }
    end
    local p = GetEntityCoords(GetPlayerPed(src))
    if dist(p.x, p.y, p.z, b.x, b.y, b.z) > Config.InteractDistance + 3.0 then
        return { ok = false, message = '遠すぎます' }
    end
    if not exports.ox_inventory:CanCarryItem(src, Config.Item, 1) then
        return { ok = false, message = '持ち物がいっぱいで、ホワイトボードを持てません' }
    end
    removeBoard(id)
    exports.ox_inventory:AddItem(src, Config.Item, 1)
    return { ok = true }
end)

-- ================== 書く ==================

-- 書き始める。ほかの人が書いていれば断る
lib.callback.register('ta-whiteboard:beginEdit', function(src, id)
    id = toId(id)
    local b = id and boards[id]
    if not b then return { ok = false, message = 'そのボードはもうありません' } end
    local player = getPlayer(src)
    if not player then return { ok = false } end
    local e = editing[id]
    if e and e.src ~= src then
        return { ok = false, message = ('%sさんが書いています'):format(e.name) }
    end
    local p = GetEntityCoords(GetPlayerPed(src))
    if dist(p.x, p.y, p.z, b.x, b.y, b.z) > Config.InteractDistance + 3.0 then
        return { ok = false, message = '遠すぎます' }
    end
    -- 1 人が同時に 2 台を書くことはない。前の鍵は外す
    for other, oe in pairs(editing) do
        if oe.src == src and other ~= id then setEditing(other, nil) end
    end
    setEditing(id, { src = src, name = nameOf(player), at = os.time() })
    return { ok = true, version = b.version }
end)

-- 書いている合図（鍵を延ばす）
RegisterNetEvent('ta-whiteboard:server:keepEdit', function(id)
    local src = source
    id = toId(id)
    if id and holdsLock(src, id) then editing[id].at = os.time() end
end)

-- 書くのをやめる（取り消し）
RegisterNetEvent('ta-whiteboard:server:endEdit', function(id)
    local src = source
    id = toId(id)
    if id and holdsLock(src, id) then setEditing(id, nil) end
end)

-- 確定。絵を保存して、みんなに新しい版を知らせる
RegisterNetEvent('ta-whiteboard:server:save', function(reqId, data)
    local src = source
    local function reply(res)
        TriggerClientEvent('ta-whiteboard:client:reply', src, reqId, res)
    end
    if type(data) ~= 'table' then return reply({ ok = false }) end
    local id = toId(data.id)
    local b = id and boards[id]
    if not b then return reply({ ok = false, message = 'そのボードはもうありません' }) end
    if not holdsLock(src, id) then return reply({ ok = false, message = '書く時間が切れました。もう一度開いてください' }) end
    if not isDataUri(data.image, Config.MaxImageChars, IMAGE_TYPES) then
        return reply({ ok = false, message = '絵が大きすぎるか、形式が正しくありません' })
    end
    if tooSoon(src, 'save', 1000) then return reply({ ok = false, message = '少し待ってからにしてください' }) end

    local version = b.version + 1
    MySQL.update.await('UPDATE ta_whiteboards SET image = ?, version = ? WHERE id = ?', { data.image, version, id })
    b.version = version
    images[id] = data.image
    setEditing(id, nil)
    TriggerClientEvent('ta-whiteboard:client:updated', -1, id, version)
    reply({ ok = true, version = version })
end)

-- ================== 管理者 ==================

lib.callback.register('ta-whiteboard:adminList', function(src)
    if not isAdmin(src) then return nil end
    local list = {}
    for _, b in pairs(boards) do list[#list + 1] = publicBoard(b) end
    table.sort(list, function(a, c) return a.id < c.id end)
    return list
end)

-- 管理者が離れた所から片付ける。アイテムは戻らない
lib.callback.register('ta-whiteboard:adminRemove', function(src, id)
    if not isAdmin(src) then return { ok = false, message = '管理者だけが使えます' } end
    id = toId(id)
    if not id or not boards[id] then return { ok = false, message = 'そのボードはもうありません' } end
    removeBoard(id)
    return { ok = true }
end)

local function say(src, message, kind)
    if src == 0 then
        print('[ta-whiteboard] ' .. message)
    else
        TriggerClientEvent('ox_lib:notify', src, { description = message, type = kind or 'inform' })
    end
end

-- /wbadmin … 一覧（ゲーム内はメニュー）。サーバーのコンソールでは /wbadmin remove <番号> で片付ける
RegisterCommand(Config.AdminCommand, function(src, args)
    if not isAdmin(src) then return say(src, '管理者だけが使えます', 'error') end
    if args[1] == 'remove' then
        local id = toId(args[2])
        if not id or not boards[id] then return say(src, 'その番号のボードはありません', 'error') end
        removeBoard(id)
        return say(src, ('ボード %d を片付けました'):format(id), 'success')
    end
    if src ~= 0 then return TriggerClientEvent('ta-whiteboard:client:adminMenu', src) end
    local count = 0
    for _, b in pairs(boards) do
        count = count + 1
        print(('#%d  %s  %s  (%.1f, %.1f, %.1f)  版 %d'):format(b.id, b.ownerName,
            b.mount == Mount.WALL and '壁掛け' or '脚付き', b.x, b.y, b.z, b.version))
    end
    print(('[ta-whiteboard] 全部で %d 台'):format(count))
end, false)
