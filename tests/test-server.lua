-- server/main.lua を FiveM の疑似環境で動かすテスト（fengari / Lua 5.3）
-- qbx_core・ox_inventory・oxmysql・ox_lib は、使っている関数だけを本物の引数に合わせて疑似する
local pass, fail = 0, 0
local function ok(cond, msg)
  if cond then pass = pass + 1 else fail = fail + 1; io.write('NG: ' .. msg .. '\n') end
end

assert(load(SOURCES['config.lua']))()
assert(load(SOURCES['shared/mount.lua']))()

-- ---- FiveM ----
local events, handlers, threads, sent, printed, commands = {}, {}, {}, {}, {}, {}
function RegisterNetEvent(name, fn) events[name] = fn end
function AddEventHandler(name, fn) handlers[name] = fn end
function CreateThread(fn) threads[#threads + 1] = coroutine.create(fn) end
function Wait() coroutine.yield() end
function TriggerClientEvent(name, target, ...) sent[#sent + 1] = { name = name, target = target, args = { ... } } end
function TriggerLatentClientEvent(name, target, bps, ...) sent[#sent + 1] = { name = name, target = target, bps = bps, latent = true, args = { ... } } end
function RegisterCommand(name, fn) commands[name] = fn end
function print(...) printed[#printed + 1] = table.concat({ ... }, ' ') end
local clock = 100000      -- GetGameTimer（ミリ秒）
local now = 1000          -- os.time（秒）
function GetGameTimer() return clock end
os.time = function() return now end
local function later(ms) clock = clock + ms; now = now + math.floor(ms / 1000) end

local aces = {}           -- src → 管理者か（本物と同じく 1 を返す）
function IsPlayerAceAllowed(src, ace) return (ace == Config.AdminAce and aces[tonumber(src)]) and 1 or 0 end

local pos = {}            -- src → 位置
function GetPlayerPed(src) return src end
function GetEntityCoords(ped) return pos[ped] end

-- ---- qbx_core / ox_inventory ----
local players = {}        -- src → { PlayerData }
local items = {}          -- src → ホワイトボードの数
local full = {}           -- src → 持ち物がいっぱい
local function addPlayer(src, cid, first, last, at, count)
  players[src] = { PlayerData = { citizenid = cid, charinfo = { firstname = first, lastname = last } } }
  pos[src] = at or { x = 0.0, y = 0.0, z = 0.0 }
  items[src] = count or 5
end
exports = {
  qbx_core = { GetPlayer = function(_, src) return players[src] end },
  ox_inventory = {
    RemoveItem = function(_, src, name, n)
      if name ~= Config.Item or (items[src] or 0) < n then return false end
      items[src] = items[src] - n
      return true
    end,
    AddItem = function(_, src, name, n) items[src] = (items[src] or 0) + n; return true end,
    CanCarryItem = function(_, src) return not full[src] end,
  },
}

-- ---- ox_lib ----
local callbacks = {}
lib = { callback = { register = function(name, fn) callbacks[name] = fn end } }
local function call(name, src, ...) return callbacks[name](src, ...) end

-- ---- oxmysql（表 1 つを疑似する） ----
local rows, nextId, sqls, insertFails = {}, 1, {}, false
local hasMountColumn = false -- 1.0 の表（mount 列なし）から始める
local readyFn
MySQL = {
  ready = function(fn) readyFn = fn end,
  query = { await = function(q, p)
    sqls[#sqls + 1] = q
    if q:find('^%s*CREATE') then return true end
    if q:find('^ALTER') then hasMountColumn = true; return true end
    if q:find('^SELECT') then
      local list = {}
      for _, r in pairs(rows) do list[#list + 1] = r end
      table.sort(list, function(a, b) return a.id < b.id end)
      return list
    end
    if q:find('^DELETE') then rows[p[1]] = nil; return { affectedRows = 1 } end
  end },
  insert = { await = function(q, p)
    if insertFails then return nil end
    local id = nextId
    nextId = nextId + 1
    rows[id] = { id = id, owner_cid = p[1], owner_name = p[2], mount = p[3], x = p[4], y = p[5], z = p[6], heading = p[7], version = 0 }
    return id
  end },
  update = { await = function(q, p)
    local r = rows[p[3]]
    if r then r.image, r.version = p[1], p[2] end
    return r and 1 or 0
  end },
  scalar = { await = function(q, p)
    sqls[#sqls + 1] = q
    if q:find('information_schema') then return hasMountColumn and 1 or 0 end
    local r = rows[p[1]]
    return r and r.image or nil
  end },
}

-- 前からあったボードが 1 台ある状態で起動する
rows[1] = { id = 1, owner_cid = 'OLD', owner_name = '昔の人', x = 100.0, y = 100.0, z = 10.0, heading = 0.0, version = 2, image = 'data:image/png;base64,AAAAAAAAAAAAAAAAAAAA' }
nextId = 2

assert(load(SOURCES['server/main.lua']))()
source = nil

local function lastSent(name)
  for i = #sent, 1, -1 do if sent[i].name == name then return sent[i] end end
end
local function count(name)
  local n = 0
  for _, s in ipairs(sent) do if s.name == name then n = n + 1 end end
  return n
end
local function fire(name, src, ...) source = src; events[name](...); source = nil end
local function replyOf(reqId)
  for i = #sent, 1, -1 do
    local s = sent[i]
    if s.name == 'ta-whiteboard:client:reply' and s.args[1] == reqId then return s.args[2], s end
  end
end
local PNG = 'data:image/png;base64,' .. ('A'):rep(40)

-- ================== 起動 ==================
ok(readyFn ~= nil, 'MySQL.ready を待つ')
readyFn()
ok(sqls[1]:find('CREATE TABLE IF NOT EXISTS ta_whiteboards') ~= nil, '表を作る')
ok(sqls[1]:find("mount VARCHAR%(8%) NOT NULL DEFAULT 'stand'") ~= nil, '新しい表には置き方の列がある')
ok(sqls[2]:find('information_schema') ~= nil and sqls[3]:find('^ALTER TABLE ta_whiteboards ADD COLUMN mount') ~= nil,
  '1.0 の表には置き方の列を足す（先に列があるかを見る）')
ok(sqls[4]:find('mount') ~= nil and not sqls[4]:find('image'), '起動時は置き方と位置を読み、絵は読まない')
ok(lastSent('ta-whiteboard:client:reload') and lastSent('ta-whiteboard:client:reload').target == -1, '読み込み後に全員へ読み直しを送る')

addPlayer(1, 'CID1', '山田', '太郎', { x = 0.0, y = 0.0, z = 0.0 })
addPlayer(2, 'CID2', '佐藤', '花子', { x = 0.0, y = 0.0, z = 0.0 })
addPlayer(3, 'ADM', '管理', '者', { x = 500.0, y = 500.0, z = 0.0 }, 0)
aces[3] = true

local list = call('ta-whiteboard:list', 1)
ok(#list.boards == 1 and list.boards[1].id == 1 and list.boards[1].version == 2, '一覧に前からのボードが出る')
ok(list.cid == 'CID1' and list.admin == false, '一覧に自分の cid と管理者か')
ok(list.boards[1].image == nil, '一覧には絵を入れない')
ok(list.boards[1].mount == 'stand', '置き方の無い前からのボードは脚付き')
ok(call('ta-whiteboard:list', 3).admin == true, 'IsPlayerAceAllowed が 1 でも管理者になる')

-- ================== 絵を取る ==================
fire('ta-whiteboard:server:getImage', 1, 7, 1)
local res, s = replyOf(7)
ok(res and res.ok and res.version == 2 and res.image == rows[1].image, '絵を DB から読んで返す')
ok(s and s.latent and s.target == 1, '絵は Latent で頼んだ人にだけ返す')
fire('ta-whiteboard:server:getImage', 1, 8, 1)
ok(replyOf(8).busy == true, '同じ絵を 1 秒以内にもう一度頼むと busy')
later(1100)
fire('ta-whiteboard:server:getImage', 1, 9, 999)
ok(replyOf(9).ok == false, '無いボードは ok=false')
fire('ta-whiteboard:server:getImage', 1, 10, 'abc')
ok(replyOf(10).ok == false, '番号でない値は ok=false')

-- ================== 置く ==================
local function place(src, x, y, z, h, mount)
  later(1600)
  return call('ta-whiteboard:place', src, { x = x, y = y, z = z, heading = h or 90.0, mount = mount })
end
local r = place(1, 1.0, 0.0, 0.0, 370.0)
ok(r.ok and r.id == 2, '置ける')
ok(items[1] == 4, '置くとアイテムが 1 つ減る')
ok(rows[2] and rows[2].owner_cid == 'CID1' and rows[2].owner_name == '山田 太郎', 'DB に置いた人と名前が入る')
ok(rows[2].heading == 10.0, '向きは 360 で割った余り')
ok(rows[2].mount == 'stand', '置き方を送らない（1.0 の）クライアントは脚付き')
local added = lastSent('ta-whiteboard:client:added')
ok(added and added.target == -1 and added.args[1].id == 2 and added.args[1].version == 0, '置いたら全員に知らせる')

ok(call('ta-whiteboard:place', 1, { x = 3.0, y = 0.0, z = 0.0, heading = 0.0 }).ok == false, '1.5 秒以内に続けて置けない')
ok(not place(1, 9.0, 0.0, 0.0).ok, '遠すぎる所には置けない')
ok(not place(1, 1.5, 0.0, 0.0).ok, 'ほかのボードに近すぎると置けない')
ok(not place(1, 0 / 0, 0.0, 0.0).ok, 'NaN は断る')
ok(not place(1, math.huge, 0.0, 0.0).ok, '無限大は断る')
ok(place(1, 3.0, 0.0, 0.0, 0.0, 'ceiling').message == '置き方が正しくありません', '脚付きと壁掛け以外の置き方は断る')
ok(not place(1, 3.0, 0.0, 0.0, 0.0, 1).ok, '置き方が文字でなければ断る')
later(1600)
ok(not call('ta-whiteboard:place', 1, 'x').ok, '表でない値は断る')
ok(not place(99, 3.0, 0.0, 0.0).ok, 'キャラクターの無い人は置けない')

items[2] = 0
ok(place(2, 3.0, 0.0, 0.0).message == 'ホワイトボードを持っていません', '持っていないと置けない')
items[2] = 5
insertFails = true
local before = items[2]
ok(not place(2, 3.0, 0.0, 0.0).ok, 'DB に入らなければ失敗')
ok(items[2] == before, 'DB に入らなければアイテムを返す')
insertFails = false

-- 1 人 3 台まで
ok(place(1, 3.0, 0.0, 0.0).ok and place(1, -2.0, 0.0, 0.0).ok, '2 台目・3 台目も置ける')
ok(place(1, 0.0, 3.0, 0.0).message:find('1 人 3 台まで') ~= nil, '4 台目は置けない')
-- 管理者は 1 人の上限なし
pos[3] = { x = 50.0, y = 50.0, z = 0.0 }
items[3] = 10
for i = 1, 4 do
  pos[3] = { x = 50.0 + i * 2, y = 49.0, z = 0.0 }
  ok(place(3, 50.0 + i * 2, 50.0, 0.0).ok, '管理者は 1 人の上限を超えて置ける ' .. i)
end
-- 全体の上限
local saveMax = Config.MaxTotal
Config.MaxTotal = 8
ok(place(2, 3.0, 3.0, 0.0).message:find('サーバー全体') ~= nil, '全体の上限で置けない')
Config.MaxTotal = saveMax

-- ================== 壁掛け ==================
-- 向き 0 度の壁掛けは、表（-Y）が南を向き、+Y 側が壁。原点は壁の面・板の中心
addPlayer(10, 'CID10', '壁', '掛け', { x = 1001.0, y = -1.0, z = 0.0 })
addPlayer(11, 'CID11', '隣', '人', { x = 1001.0, y = -1.0, z = 0.0 })
local w = place(10, 1000.0, 0.0, 1.5, 0.0, 'wall')
ok(w.ok and rows[w.id].mount == 'wall', '壁掛けで掛けられる')
ok(lastSent('ta-whiteboard:client:added').args[1].mount == 'wall', '掛けたら置き方も全員に知らせる')
ok(place(11, 1001.85, 0.0, 1.5, 0.0, 'wall').message == 'ほかのボードに近すぎます', '同じ壁で枠が重なる所には掛けられない')
ok(place(10, 1001.86, 0.0, 1.5, 0.0, 'wall').ok, '同じ壁なら枠と枠の間 5 cm で横に並べられる')
ok(place(10, 1000.0, 0.0, 2.53, 0.0, 'wall').ok, '同じ壁なら上にも並べられる')
ok(place(11, 1000.0, 0.0, 0.6, 3.0, 'wall').message == 'ほかのボードに近すぎます', '少し向きが違っても同じ壁なら重なりで見る')
ok(not place(11, 1000.0, -0.6, 0.0, 0.0).ok, '壁掛けのすぐ前の床には脚付きを置けない')
ok(not place(11, 1000.0, 0.1, 1.5, 180.0, 'wall').ok, '壁の裏側の真後ろには掛けられない（中心どうしが近い）')
ok(call('ta-whiteboard:list', 1).boards ~= nil, '壁掛けがあっても一覧は読める')

-- ================== 書く ==================
local b2 = 2
local e = call('ta-whiteboard:beginEdit', 2, b2)
ok(e.ok and e.version == 0, 'だれでも書き始められる（置いた人でなくても）')
local ed = lastSent('ta-whiteboard:client:editing')
ok(ed and ed.target == -1 and ed.args[1] == b2 and ed.args[2] == '佐藤 花子', '書いている人を全員に知らせる')
ok(call('ta-whiteboard:list', 1).boards[1] ~= nil, '一覧は読める')
local found
for _, b in ipairs(call('ta-whiteboard:list', 1).boards) do if b.id == b2 then found = b end end
ok(found and found.editor == '佐藤 花子', '一覧にも書いている人が出る')

local other = call('ta-whiteboard:beginEdit', 1, b2)
ok(not other.ok and other.message == '佐藤 花子さんが書いています', 'ほかの人が書いている間は書けない')
ok(call('ta-whiteboard:beginEdit', 2, b2).ok, '同じ人はもう一度開ける')
pos[1] = { x = 100.0, y = 100.0, z = 10.0 }
ok(call('ta-whiteboard:beginEdit', 1, 1).ok, '別のボードなら別の人が書ける')
pos[1] = { x = 0.0, y = 0.0, z = 0.0 }
ok(not call('ta-whiteboard:beginEdit', 3, b2).ok, '管理者でも、ほかの人が書いている間は書けない')
pos[2] = { x = 30.0, y = 0.0, z = 0.0 }
ok(call('ta-whiteboard:beginEdit', 2, b2).message == '遠すぎます', '遠いと書き始められない')
pos[2] = { x = 0.0, y = 0.0, z = 0.0 }
ok(not call('ta-whiteboard:beginEdit', 2, 999).ok, '無いボードは書けない')

-- ほかの人は確定できない
fire('ta-whiteboard:server:save', 1, 20, { id = b2, image = PNG })
ok(replyOf(20).ok == false, '鍵を持たない人は確定できない')
ok(rows[b2].image == nil, '鍵を持たない人の絵は保存しない')
-- 形式の検査
fire('ta-whiteboard:server:save', 2, 21, { id = b2, image = 'data:image/jpeg;base64,' .. ('A'):rep(40) })
ok(replyOf(21).ok == false, 'png 以外は断る')
fire('ta-whiteboard:server:save', 2, 22, { id = b2, image = 'data:image/png;base64,AAAA<script>AAAAAAAAAAAAAAAA' })
ok(replyOf(22).ok == false, 'base64 以外の文字は断る')
fire('ta-whiteboard:server:save', 2, 23, { id = b2, image = 'data:image/png;base64,AAA' })
ok(replyOf(23).ok == false, '短すぎる絵は断る')
fire('ta-whiteboard:server:save', 2, 24, { id = b2, image = 'data:image/png;base64,' .. ('A'):rep(Config.MaxImageChars) })
ok(replyOf(24).ok == false, '上限を超える絵は断る')
fire('ta-whiteboard:server:save', 2, 25, 'x')
ok(replyOf(25).ok == false, '表でない値は断る')
ok(rows[b2].image == nil and rows[b2].version == 0, '断ったときは保存しない')

-- 確定
fire('ta-whiteboard:server:save', 2, 26, { id = b2, image = PNG })
local sr, ss = replyOf(26)
ok(sr.ok and sr.version == 1, '確定すると版が 1 になる')
ok(ss.target == 2, '答えは確定した人にだけ')
ok(rows[b2].image == PNG and rows[b2].version == 1, 'DB に絵と版が入る')
local up = lastSent('ta-whiteboard:client:updated')
ok(up and up.target == -1 and up.args[1] == b2 and up.args[2] == 1, '新しい版を全員に知らせる（絵は送らない）')
ok(up.args[3] == nil, '知らせに絵を入れない')
ed = lastSent('ta-whiteboard:client:editing')
ok(ed.args[1] == b2 and ed.args[2] == nil, '確定したら鍵を外して全員に知らせる')
ok(call('ta-whiteboard:beginEdit', 1, b2).ok, '鍵が外れたらほかの人が書ける')
later(2000)
fire('ta-whiteboard:server:getImage', 2, 27, b2)
ok(replyOf(27).image == PNG and replyOf(27).version == 1, '新しい絵が取れる')

-- 続けて確定（1 秒以内は断る）
call('ta-whiteboard:beginEdit', 1, b2)
fire('ta-whiteboard:server:save', 1, 28, { id = b2, image = PNG })
ok(replyOf(28).ok, '書き直して確定できる')
ok(rows[b2].version == 2, '版がまた 1 増える')
call('ta-whiteboard:beginEdit', 1, b2)
fire('ta-whiteboard:server:save', 1, 29, { id = b2, image = PNG })
ok(replyOf(29).ok == false, '1 秒以内に続けて確定はできない')
later(1100)

-- 取り消し
fire('ta-whiteboard:server:endEdit', 2, b2)
ok(not call('ta-whiteboard:beginEdit', 2, b2).ok, 'ほかの人の取り消しでは鍵は外れない')
fire('ta-whiteboard:server:endEdit', 1, b2)
ok(call('ta-whiteboard:beginEdit', 2, b2).ok, '取り消すと鍵が外れる')

-- 1 人が 2 台目を開いたら前の鍵を外す
pos[2] = { x = 1.0, y = 0.0, z = 0.0 }
call('ta-whiteboard:beginEdit', 2, 4) -- id 4 は (-2,0,0)
ok(call('ta-whiteboard:beginEdit', 1, b2).ok, '別のボードを開いたら前の鍵は外れる')

-- 時間切れ
ok(#threads == 1, '見回りのスレッドが 1 本')
coroutine.resume(threads[1])            -- 最初の Wait まで
now = now + 30
fire('ta-whiteboard:server:keepEdit', 1, b2)
now = now + 40
coroutine.resume(threads[1])
ok(not call('ta-whiteboard:beginEdit', 2, b2).ok, '合図があれば時間切れにならない')
now = now + 61
coroutine.resume(threads[1])
ok(call('ta-whiteboard:beginEdit', 2, b2).ok, '合図が途絶えたら鍵が外れる')
fire('ta-whiteboard:server:keepEdit', 1, b2)
ok(not call('ta-whiteboard:beginEdit', 1, b2).ok, 'ほかの人の合図では鍵を取れない')
-- 時間切れのあとの確定は断る
now = now + 61
coroutine.resume(threads[1])
fire('ta-whiteboard:server:save', 2, 30, { id = b2, image = PNG })
ok(replyOf(30).ok == false and replyOf(30).message:find('時間が切れました') ~= nil, '時間切れのあとは確定できない')

-- 落ちたら鍵を外す
call('ta-whiteboard:beginEdit', 2, b2)
source = 2
handlers['playerDropped']()
source = nil
ok(call('ta-whiteboard:beginEdit', 1, b2).ok, '落ちた人の鍵は外れる')
fire('ta-whiteboard:server:endEdit', 1, b2)

-- ================== 片付ける ==================
later(1100)
ok(call('ta-whiteboard:remove', 2, b2).message == '片付けられるのは置いた人だけです', '置いた人でなければ片付けられない')
later(1100)
call('ta-whiteboard:beginEdit', 2, b2)
ok(call('ta-whiteboard:remove', 1, b2).message == '佐藤 花子さんが書いているので片付けられません', 'ほかの人が書いている間は片付けられない')
fire('ta-whiteboard:server:endEdit', 2, b2)
later(1100)
pos[1] = { x = 20.0, y = 0.0, z = 0.0 }
ok(call('ta-whiteboard:remove', 1, b2).message == '遠すぎます', '遠いと片付けられない')
pos[1] = { x = 0.0, y = 0.0, z = 0.0 }
later(1100)
full[1] = true
ok(call('ta-whiteboard:remove', 1, b2).message:find('持ち物がいっぱい') ~= nil, '持てないときは片付けない')
ok(rows[b2] ~= nil, '持てないときは DB に残る')
full[1] = nil
later(1100)
local itemsBefore = items[1]
ok(call('ta-whiteboard:remove', 1, b2).ok, '置いた人は片付けられる')
ok(items[1] == itemsBefore + 1, '片付けるとアイテムに戻る')
ok(rows[b2] == nil, '片付けると DB から消える（内容も消える）')
local rm = lastSent('ta-whiteboard:client:removed')
ok(rm and rm.target == -1 and rm.args[1] == b2, '片付けたら全員に知らせる')
ok(call('ta-whiteboard:remove', 1, b2).ok == false, '1 秒以内に続けて片付けられない')
later(1100)
ok(call('ta-whiteboard:remove', 1, b2).message == 'そのボードはもうありません', '片付けたボードはもう無い')

-- 管理者はほかの人が書いていても片付けられる（その場で）
call('ta-whiteboard:beginEdit', 2, 3) -- id 3 は (3,0,0)
pos[3] = { x = 3.0, y = 1.0, z = 0.0 }
local admItems = items[3]
ok(call('ta-whiteboard:remove', 3, 3).ok, '管理者は他人のボードを、書いている人がいても片付けられる')
ok(items[3] == admItems + 1, 'その場で片付けた管理者にアイテムが入る')
fire('ta-whiteboard:server:save', 2, 31, { id = 3, image = PNG })
ok(replyOf(31).ok == false, '片付けたあとの確定は断る')

-- ================== 管理者 ==================
ok(call('ta-whiteboard:adminList', 1) == nil, '管理者でなければ一覧は nil')
local al = call('ta-whiteboard:adminList', 3)
local sorted = true
for i = 2, #al do if al[i - 1].id > al[i].id then sorted = false end end
ok(#al > 0 and sorted, '管理者の一覧は番号順')
ok(call('ta-whiteboard:adminRemove', 1, 1).ok == false, '管理者でなければ離れた所から片付けられない')
local adm = items[3]
ok(call('ta-whiteboard:adminRemove', 3, 1).ok and rows[1] == nil, '管理者は離れた所から片付けられる')
ok(items[3] == adm, '離れた所から片付けてもアイテムは戻らない')
ok(call('ta-whiteboard:adminRemove', 3, 1).ok == false, '無いボードは片付けられない')

-- /wbadmin
local cmd = commands[Config.AdminCommand]
ok(cmd ~= nil, '/wbadmin がある')
cmd(1, {})
local n = lastSent('ox_lib:notify')
ok(n and n.target == 1 and n.args[1].description == '管理者だけが使えます', '管理者でなければ断る')
cmd(3, {})
ok(lastSent('ta-whiteboard:client:adminMenu').target == 3, 'ゲーム内の管理者にはメニューを開かせる')
printed = {}
cmd(0, {})
ok(printed[#printed]:find('全部で') ~= nil, 'コンソールでは一覧を出す')
cmd(0, { 'remove', '4' })
ok(rows[4] == nil and printed[#printed]:find('ボード 4 を片付けました') ~= nil, 'コンソールから片付けられる')
cmd(0, { 'remove', 'x' })
ok(printed[#printed]:find('その番号のボードはありません') ~= nil, '番号が正しくなければ断る')

-- ================== 名前 ==================
later(1600)
addPlayer(5, 'CID5', ('あ'):rep(40), '', { x = 200.0, y = 0.0, z = 0.0 })
local pr = place(5, 200.0, 0.0, 0.0)
ok(pr.ok and utf8.len(rows[pr.id].owner_name) == 32, '長い名前は 32 文字に切る')
addPlayer(6, 'CID6', '', '', { x = 210.0, y = 0.0, z = 0.0 })
pr = place(6, 210.0, 0.0, 0.0)
ok(pr.ok and rows[pr.id].owner_name == '名無し', '名前が空なら「名無し」')
addPlayer(7, 'CID7', 'A\nB', 'C\0', { x = 220.0, y = 0.0, z = 0.0 })
pr = place(7, 220.0, 0.0, 0.0)
ok(pr.ok and rows[pr.id].owner_name == 'AB C', '名前の制御文字は取り除く')

io.write(('合格 %d / 失敗 %d\n'):format(pass, fail))
if fail > 0 then error('テスト失敗') end
