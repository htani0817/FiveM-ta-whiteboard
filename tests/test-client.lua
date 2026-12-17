-- client/main.lua を FiveM の疑似環境で動かすテスト（fengari / Lua 5.3）
-- スレッドはコルーチンにして pump() で少しずつ進める。サーバーの答えは responders で返す
local pass, fail = 0, 0
local function ok(cond, msg)
  if cond then pass = pass + 1 else fail = fail + 1; io.write('NG: ' .. msg .. '\n') end
end

assert(load(SOURCES['config.lua']))()
assert(load(SOURCES['shared/mount.lua']))()
-- テストでは `名前` がみな同じ数になるので、壁掛けのモデルだけ別の数にして見分ける
Config.WallModel = 54321

-- ---- ベクトル ----
local V = {}
V.__index = V
function vector3(x, y, z) return setmetatable({ x = x, y = y, z = z }, V) end
V.__sub = function(a, b) return vector3(a.x - b.x, a.y - b.y, a.z - b.z) end
V.__add = function(a, b) return vector3(a.x + b.x, a.y + b.y, a.z + b.z) end
V.__mul = function(a, k) return vector3(a.x * k, a.y * k, a.z * k) end
V.__len = function(a) return math.sqrt(a.x * a.x + a.y * a.y + a.z * a.z) end

-- ---- スレッドと待ち ----
local threads = {}
function CreateThread(fn) threads[#threads + 1] = coroutine.create(fn) end
function Wait() if coroutine.isyieldable() then coroutine.yield() end end
local timers = {}
function SetTimeout(ms, fn) timers[#timers + 1] = fn end
local clock = 0
function GetGameTimer() clock = clock + 100; return clock end
local function pump(n)
  for _ = 1, n or 1 do
    for _, co in ipairs(threads) do
      if coroutine.status(co) == 'suspended' then
        local good, err = coroutine.resume(co)
        if not good then error(err) end
      end
    end
  end
end

-- promise（Citizen.Await はコルーチンの中なら解決まで待つ）
promise = { new = function()
  local p = { done = false }
  function p:resolve(v) self.done, self.value = true, v end
  return p
end }
Citizen = { Await = function(p)
  while not p.done do
    if not coroutine.isyieldable() then error('解決していない promise を外で待った') end
    coroutine.yield()
  end
  return p.value
end }

-- ---- イベントと NUI ----
local events, handlers, nui = {}, {}, {}
function RegisterNetEvent(name, fn) events[name] = fn end
function AddEventHandler(name, fn) handlers[name] = fn end
function RegisterNUICallback(name, fn) nui[name] = fn end
local function callNui(name, data) local res; nui[name](data, function(r) res = r end); return res end
local serverSent, responders = {}, {}
local function toServer(name, latentBps, ...)
  serverSent[#serverSent + 1] = { name = name, bps = latentBps, args = { ... } }
  if responders[name] then responders[name](...) end
end
function TriggerServerEvent(name, ...) toServer(name, nil, ...) end
function TriggerLatentServerEvent(name, bps, ...) toServer(name, bps, ...) end
local function reply(id, res) events['ta-whiteboard:client:reply'](id, res) end
local function sentCount(name)
  local n = 0
  for _, s in ipairs(serverSent) do if s.name == name then n = n + 1 end end
  return n
end
local function lastServer(name)
  for i = #serverSent, 1, -1 do if serverSent[i].name == name then return serverSent[i] end end
end

local nuiMessages, focus, notes = {}, false, {}
function SendNUIMessage(m) nuiMessages[#nuiMessages + 1] = m end
function SetNuiFocus(a) focus = a end
local function lastNui() return nuiMessages[#nuiMessages] end

-- ---- ゲーム ----
function GetCurrentResourceName() return 'ta-whiteboard' end
function PlayerPedId() return 1 end
function PlayerId() return 0 end
function NetworkIsPlayerActive() return true end
local me = vector3(0.0, 0.0, 0.0)
local objects, nextObj = {}, 100
function GetEntityCoords(e) if e == 1 then return me end return objects[e].pos end
function CreateObjectNoOffset(model, x, y, z) nextObj = nextObj + 1; objects[nextObj] = { model = model, pos = vector3(x, y, z) }; return nextObj end
function SetEntityHeading() end
function FreezeEntityPosition() end
function SetModelAsNoLongerNeeded() end
function DoesEntityExist(e) return objects[e] ~= nil end
function DeleteEntity(e) objects[e] = nil end
function GetOffsetFromEntityInWorldCoords(e, x, y, z) local p = objects[e].pos; return vector3(p.x + x, p.y + y, p.z + z) end
function IsPedInAnyVehicle() return false end
local waypoint
function SetNewWaypoint(x, y) waypoint = { x, y } end

-- DUI
local duis, duiMessages, polys = {}, {}, 0
function CreateDui(url, w, h) local d = { url = url, w = w, h = h }; duis[#duis + 1] = d; return d end
function IsDuiAvailable() return true end
function GetDuiHandle() return 'handle' end
function CreateRuntimeTxd(name) return name end
function CreateRuntimeTextureFromDuiHandle() end
function SendDuiMessage(d, text) duiMessages[#duiMessages + 1] = { dui = d, text = text } end
function DestroyDui(d) d.destroyed = true end
function DrawTexturedPoly() polys = polys + 1 end
json = { encode = function(t)
  -- テストで見たい項目だけを並べる
  return ('%s|%s|%s'):format(t.action, tostring(t.image), tostring(t.name))
end }

-- ---- ox_lib / ox_target ----
local callbackAnswers = {}
local alertAnswer = 'confirm'
lib = {
  notify = function(t) notes[#notes + 1] = t end,
  requestModel = function() return true end,
  callback = { await = function(name, _, ...) local f = callbackAnswers[name]; return f and f(...) end },
  alertDialog = function() return alertAnswer end,
  showTextUI = function(text) textUI = text end, hideTextUI = function() textUI = nil end,
  registerContext = function() end, showContext = function() end,
}
local targets = {}
exports = { ox_target = {
  addLocalEntity = function(_, obj, opts) targets[obj] = opts end,
  removeLocalEntity = function(_, obj) targets[obj] = nil end,
} }
local function lastNote() return notes[#notes] and notes[#notes].description end

-- ---- 読み込み ----
local list = {
  { id = 1, ownerCid = 'CID1', ownerName = '山田 太郎', x = 2.0, y = 0.0, z = 0.0, heading = 0.0, version = 0 },
  { id = 2, ownerCid = 'CID2', ownerName = '佐藤 花子', x = 0.0, y = 4.0, z = 0.0, heading = 0.0, version = 3 },
  { id = 3, ownerCid = 'CID2', ownerName = '佐藤 花子', x = 500.0, y = 0.0, z = 0.0, heading = 0.0, version = 1 },
}
callbackAnswers['ta-whiteboard:list'] = function() return { boards = list, cid = 'CID1', admin = false } end
local imageFor = { [2] = 'data:image/png;base64,TWO', [3] = 'data:image/png;base64,THREE' }
local versionFor = { [2] = 3, [3] = 1 }
responders['ta-whiteboard:server:getImage'] = function(reqId, id)
  reply(reqId, { ok = true, id = id, version = versionFor[id], image = imageFor[id] })
end

assert(load(SOURCES['client/main.lua']))()
ok(#threads == 3, '起動時のスレッドは 3 本（貼る・出し入れ・読み込み）')
pump(2) -- 1 回目で一覧を読み、2 回目で物体を出す
-- 位置から物体の番号を引く
local function objAt(x, y)
  for obj, o in pairs(objects) do if o.pos.x == x and o.pos.y == y then return obj end end
end
local obj1, obj2 = objAt(2.0, 0.0), objAt(0.0, 4.0)

-- ================== 出す・貼る ==================
ok(obj1 and obj2 and targets[obj1] ~= nil and targets[obj2] ~= nil, '近くのボードは物体を出して ox_target を付ける')
ok(objAt(500.0, 0.0) == nil, '80m より遠いボードは出さない')
local labels = {}
for _, o in ipairs(targets[obj1]) do labels[#labels + 1] = o.label end
ok(table.concat(labels, ',') == '書く,近づいて見る,片付ける', 'ox_target の項目')
local pickup1, pickup2 = targets[obj1][3], targets[obj2][3]
ok(pickup1.canInteract() == true and pickup2.canInteract() == false, '片付けは置いた人にだけ出る')

ok(#duis == 1, '絵のあるボード（版 1 以上）だけ DUI を作る')
ok(duis[1] and duis[1].w == Config.DuiWidth and duis[1].url:find('board.html%?slot=1') ~= nil, 'DUI は board.html を設定の大きさで')
callNui('duiReady', { slot = 1 })
pump(3)
ok(sentCount('ta-whiteboard:server:getImage') == 1, '絵を 1 回だけ取りに行く')
local shownImage = false
for _, m in ipairs(duiMessages) do if m.text == 'image|data:image/png;base64,TWO|nil' then shownImage = true end end
ok(shownImage, '取った絵を DUI に送る')
polys = 0
pump(1)
ok(polys == 2, '板に三角形 2 枚で貼る')

-- 書いている人が出ると、絵のないボードにも DUI を割り当てて帯を出す
events['ta-whiteboard:client:editing'](1, '佐藤 花子')
pump(3)
ok(#duis == 2, '書いている人がいるボードには DUI を割り当てる')
callNui('duiReady', { slot = 2 })
pump(3)
local band = false
for _, m in ipairs(duiMessages) do if m.dui == duis[2] and m.text == 'editor|nil|佐藤 花子' then band = true end end
ok(band, '「〇〇さんが書いています」を DUI に送る')
ok(sentCount('ta-whiteboard:server:getImage') == 1, '版 0 のボードは絵を取りに行かない')
events['ta-whiteboard:client:editing'](1, nil)
pump(2)
ok(duiMessages[#duiMessages].dui == duis[2] and duiMessages[#duiMessages].text == 'image|nil|nil', '書く人がいなくなった白いボードの枠は空ける')

-- 新しい版が来たら取り直す
events['ta-whiteboard:client:updated'](2, 4)
versionFor[2], imageFor[2] = 4, 'data:image/png;base64,TWO4'
pump(3)
ok(sentCount('ta-whiteboard:server:getImage') == 2, '新しい版が来たら取り直す')
ok(duiMessages[#duiMessages - 1].text == 'image|data:image/png;base64,TWO4|nil', '新しい絵を DUI に送る')

-- ================== 見る ==================
targets[obj2][2].onSelect()
ok(lastNui().action == 'view' and lastNui().image == 'data:image/png;base64,TWO4' and lastNui().owner == '佐藤 花子', '近づいて見るで絵と置いた人を出す')
ok(focus == true, '見る画面でフォーカスを取る')
ok(sentCount('ta-whiteboard:server:getImage') == 2, '見るときは覚えた絵を使う（取り直さない）')
callNui('closeView')
ok(focus == false and lastNui().action == 'hide', '閉じるとフォーカスを返す')

-- ================== 書く ==================
events['ta-whiteboard:client:editing'](2, '鈴木 一郎')
targets[obj2][1].onSelect()
ok(lastNote() == '鈴木 一郎さんが書いています', 'ほかの人が書いているときは開かない')
events['ta-whiteboard:client:editing'](2, nil)

callbackAnswers['ta-whiteboard:beginEdit'] = function() return { ok = true, version = 4 } end
targets[obj2][1].onSelect()
ok(lastNui().action == 'edit' and lastNui().id == 2 and lastNui().image == 'data:image/png;base64,TWO4', '書く画面に今の絵を渡す')
ok(lastNui().config.width == Config.ImageWidth and #lastNui().config.colors == #Config.Editor.colors, '書く画面に設定を渡す')
ok(focus == true, '書く画面でフォーカスを取る')
targets[obj1][1].onSelect()
ok(lastNui().action == 'edit' and lastNui().id == 2, '書いている間はほかのボードを開かない')

-- 確定
responders['ta-whiteboard:server:save'] = function(reqId, data)
  events['ta-whiteboard:client:updated'](data.id, 5)
  reply(reqId, { ok = true, version = 5 })
end
local res = callNui('commit', { image = 'data:image/png;base64,NEW' })
local save = lastServer('ta-whiteboard:server:save')
ok(save and save.bps == Config.TransferBps and save.args[2].id == 2 and save.args[2].image == 'data:image/png;base64,NEW', '確定は Latent で絵を送る')
ok(res.ok and focus == false and lastNui().action == 'hide', '確定できたら画面を閉じる')
ok(lastNote() == 'ボードに書きました', '確定の知らせ')
pump(3)
ok(sentCount('ta-whiteboard:server:getImage') == 2, '自分が確定した絵は取りに行かない')
ok(duiMessages[#duiMessages - 1].text == 'image|data:image/png;base64,NEW|nil', '自分が確定した絵をそのまま貼る')

-- 確定できなかったときは閉じない
targets[obj2][1].onSelect()
responders['ta-whiteboard:server:save'] = function(reqId) reply(reqId, { ok = false, message = '書く時間が切れました' }) end
res = callNui('commit', { image = 'data:image/png;base64,NG' })
ok(res.ok == false and res.message == '書く時間が切れました' and focus == true, '確定できなければ画面を残し、理由を返す')
-- 取り消し
callNui('cancel')
ok(lastServer('ta-whiteboard:server:endEdit').args[1] == 2 and focus == false, '取り消すと鍵を返して閉じる')
res = callNui('commit', { image = 'data:image/png;base64,X' })
ok(res.ok == false, '書いていないときの確定は断る')

-- 今の絵が取れないときは書かせない
callbackAnswers['ta-whiteboard:beginEdit'] = function() return { ok = true, version = 9 } end
responders['ta-whiteboard:server:getImage'] = function(reqId) reply(reqId, { ok = false }) end
local endsBefore = sentCount('ta-whiteboard:server:endEdit')
CreateThread(function() targets[obj2][1].onSelect() end)
pump(3)
ok(sentCount('ta-whiteboard:server:endEdit') == endsBefore + 1 and focus == false, '今の絵が取れなければ鍵を返して開かない')
ok(lastNote():find('読み込めませんでした') ~= nil, '取れなかった知らせ')

-- busy なら少し待って取り直す（3 回まで）
local tries = 0
responders['ta-whiteboard:server:getImage'] = function(reqId, id)
  tries = tries + 1
  if tries < 3 then return reply(reqId, { ok = false, busy = true }) end
  reply(reqId, { ok = true, id = id, version = 9, image = 'data:image/png;base64,NINE' })
end
CreateThread(function() targets[obj2][1].onSelect() end)
pump(12)
ok(tries >= 3 and lastNui().action == 'edit' and lastNui().image == 'data:image/png;base64,NINE', 'busy のときは待って取り直す')

-- 書いている間に片付けられた
events['ta-whiteboard:client:removed'](2)
ok(focus == false and lastNui().action == 'hide', '書いているボードが片付けられたら画面を閉じる')
ok(lastNote() == '書いていたボードが片付けられました', '片付けられた知らせ')
ok(objects[obj2] == nil and targets[obj2] == nil, '片付けられたボードの物体と ox_target を消す')
pump(2)
ok(callNui('commit', { image = 'data:image/png;base64,X' }).ok == false, '片付けられたあとは確定できない')

-- ================== 片付ける ==================
alertAnswer = 'cancel'
local removes = 0
callbackAnswers['ta-whiteboard:remove'] = function(id) removes = removes + 1; return { ok = true } end
pickup1.onSelect()
ok(removes == 0, '確認でやめたら片付けない')
alertAnswer = 'confirm'
pickup1.onSelect()
ok(removes == 1 and lastNote() == '片付けました', '確認したら片付ける')

-- ================== 読み直し ==================
list = { { id = 1, ownerCid = 'CID1', ownerName = '山田 太郎', x = 2.0, y = 0.0, z = 0.0, heading = 0.0, version = 0 } }
CreateThread(function() events['ta-whiteboard:client:reload']() end)
pump(1)
pump(1)
ok(objects[obj1] ~= nil, '読み直しで残るボードはそのまま')
events['ta-whiteboard:client:added']({ id = 7, ownerCid = 'CID9', ownerName = 'X', x = 0.0, y = -3.0, z = 0.0, heading = 0.0, version = 0 })
pump(1)
local has7 = false
for obj, o in pairs(targets) do if objects[obj] and objects[obj].pos.y == -3.0 then has7 = true end end
ok(has7, '置かれたボードを出す')

-- ================== 壁掛けのボードを出す ==================
events['ta-whiteboard:client:added']({ id = 8, ownerCid = 'CID9', ownerName = 'X', mount = 'wall', x = 0.0, y = -6.0, z = 1.5, heading = 0.0, version = 0 })
pump(1)
local wallObj = objAt(0.0, -6.0)
ok(wallObj and objects[wallObj].model == Config.WallModel, '壁掛けのボードは壁掛けのモデルで出す')
ok(objects[obj1].model == Config.Model, '置き方の無いボードは脚付きのモデル')

-- ================== 置く・掛ける ==================
-- 場面: y = 10 に壁（表が -Y 向き・x -5〜5・z 0〜5）、その手前は床（z = 0）
-- 棚: 壁の手前 10 cm に小さな板（x 0.8〜1.0・z 0.9〜1.1。板の右下の角に掛かる）。shelfOn のときだけある
local shelfOn = false
local function hitPlane(from, to, axis, value, lo1, hi1, lo2, hi2, normal)
  local a, b = from[axis], to[axis]
  if (a - value) * (b - value) > 0 or a == b then return nil end
  local t = (value - a) / (b - a)
  local p = vector3(from.x + (to.x - from.x) * t, from.y + (to.y - from.y) * t, from.z + (to.z - from.z) * t)
  local u, v
  if axis == 'y' then u, v = p.x, p.z else u, v = p.x, p.y end
  if u < lo1 or u > hi1 or v < lo2 or v > hi2 then return nil end
  return t, p, normal
end
local probeAt
function StartExpensiveSynchronousShapeTestLosProbe(fx, fy, fz, tx, ty, tz)
  probeAt = { vector3(fx, fy, fz), vector3(tx, ty, tz) }
  return 1
end
function GetShapeTestResult()
  local from, to = probeAt[1], probeAt[2]
  local best
  local tries = {
    { hitPlane(from, to, 'y', 10.0, -5.0, 5.0, 0.0, 5.0, vector3(0.0, -1.0, 0.0)) },
    { hitPlane(from, to, 'z', 0.0, -50.0, 50.0, -50.0, 10.0, vector3(0.0, 0.0, 1.0)) },
  }
  if shelfOn then tries[3] = { hitPlane(from, to, 'y', 9.9, 0.8, 1.0, 0.9, 1.1, vector3(0.0, -1.0, 0.0)) } end
  for _, h in ipairs(tries) do
    if h[1] and (not best or h[1] < best[1]) then best = h end
  end
  if not best then return 2, 0, vector3(0.0, 0.0, 0.0), vector3(0.0, 0.0, 0.0), 0 end
  return 2, 1, best[2], best[3], 0
end
local cam, camRot = vector3(0.0, 7.0, 1.5), vector3(0.0, 0.0, 0.0)
function GetGameplayCamCoord() return cam end
function GetGameplayCamRot() return camRot end
local pressed = {}
function IsDisabledControlJustPressed(_, c) return pressed[c] == true end
function IsDisabledControlPressed() return false end
function DisableControlAction() end
function GetEntityHeading() return 90.0 end
function GetEntityForwardVector() return vector3(0.0, 1.0, 0.0) end
function SetEntityAlpha() end
function SetEntityCollision() end
function SetEntityCoordsNoOffset() end
function SetEntityVisible() end
function DrawMarker() end
function GetFrameTime() return 0.016 end

local placed
callbackAnswers['ta-whiteboard:place'] = function(data) placed = data; return { ok = true, id = 99 } end
-- keys を押して 1 フレーム進め、もう 1 フレーム何も押さずに進める
-- （置く処理はキーを受けたフレームの終わりに Wait(0) を挟み、次のフレームで送る）
local function frame(keys)
  pressed = {}
  for _, k in ipairs(keys or {}) do pressed[k] = true end
  pump(1)
  pressed = {}
  pump(1)
end
local function ghostModel()
  for _, o in pairs(objects) do if o.pos.z < -4.0 then return o.model end end
end
local function startPlacing()
  placed = nil
  CreateThread(function() handlers['ta-whiteboard:client:use']() end)
end

me = vector3(0.0, 7.5, 0.0)
startPlacing()
frame()
ok(ghostModel() == Config.Model, '最初は脚付きの見本を出す')
ok(textUI and textUI:find('[G] 壁掛けにする', 1, true) ~= nil, '置く画面に G の案内がある')
frame({ 47 })
ok(ghostModel() == Config.WallModel, 'G で壁掛けの見本に替わる')
ok(textUI:find('[E] 掛ける', 1, true) ~= nil and textUI:find('ここには') == nil, '平らな壁なら掛けられる')
frame({ 38 })
ok(placed and placed.mount == 'wall' and placed.x == 0.0 and placed.y == 10.0 and placed.z == 1.5, '壁に当たった所を板の中心にして送る')
ok(placed and math.abs(placed.heading) < 0.001, '表が手前（壁の向き）を向く向きで送る')
ok(lastNote() == 'ホワイトボードを壁に掛けました', '掛けたら知らせる')
ok(ghostModel() == nil and textUI == nil, '終わったら見本と案内を消す')

-- 次も壁掛けから始まる。壁の端では掛けられない
startPlacing()
cam = vector3(4.7, 7.0, 1.5)
me = vector3(4.7, 7.5, 0.0)
frame()
ok(ghostModel() == Config.WallModel, '前に使った置き方から始める')
ok(textUI:find('ここには掛けられません') ~= nil, '板が壁からはみ出す所には掛けられない')
frame({ 38 })
ok(placed == nil and lastNote():find('ここには掛けられません') ~= nil, '掛けられない所で E を押すと理由を出す')
-- 手前に物があると掛けられない
cam = vector3(0.0, 7.0, 1.5)
me = vector3(0.0, 7.5, 0.0)
shelfOn = true
frame()
ok(textUI:find('ここには掛けられません') ~= nil, '板の裏に物があると掛けられない')
shelfOn = false
-- 床を向くと掛けられない
camRot = vector3(-45.0, 0.0, 0.0)
frame()
ok(textUI:find('壁に向けてください') ~= nil, '壁掛けで床を向くと掛けられない')
-- G で脚付きに戻して床に置く
frame({ 47 })
ok(ghostModel() == Config.Model, 'G で脚付きに戻る')
ok(textUI:find('[E] 置く', 1, true) ~= nil and textUI:find('\n') == nil, '脚付きなら床に置ける')
frame({ 38 })
ok(placed and placed.mount == 'stand' and math.abs(placed.y - 8.5) < 0.001 and placed.z == 0.0 and placed.heading == 90.0,
  '脚付きは床の点と自分の向きで送る')
ok(lastNote() == 'ホワイトボードを置きました', '置いたら知らせる')
-- Backspace でやめると何も送らない
startPlacing()
frame()
frame({ 177 })
ok(placed == nil and ghostModel() == nil, 'Backspace でやめると送らずに見本を消す')

-- ================== 後始末 ==================
handlers['onResourceStop']('ta-whiteboard')
ok(next(objects) == nil, '止めたら物体を全部消す')
ok(duis[1].destroyed and duis[2].destroyed, '止めたら DUI を壊す')

io.write(('合格 %d / 失敗 %d\n'):format(pass, fail))
if fail > 0 then error('テスト失敗') end
