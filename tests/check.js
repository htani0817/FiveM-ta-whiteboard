// Lua の構文と、知らないグローバルの参照を調べる（ta-dealer の check.js と同じ方法）
// node tests/check.js       … luaparse が要る（NODE_PATH に入れたフォルダを向ける）
const fs = require('fs');
const path = require('path');
const luaparse = require('luaparse');
const dir = path.join(__dirname, '..');
const files = ['fxmanifest.lua', 'config.lua', 'shared/mount.lua', 'server/main.lua', 'client/main.lua', 'install/ox_inventory-items.lua'];
const known = new Set((
  // このリソースのグローバル
  'Config Mount ' +
  // ox_lib・qbx_core・oxmysql・FiveM の Lua
  'lib cache qbx exports json source MySQL vec2 vec3 vec4 vector2 vector3 vector4 joaat Entity Player GlobalState LocalPlayer ' +
  'print pairs ipairs type tostring tonumber math table string os next select error assert pcall setmetatable rawget utf8 ' +
  'CreateThread Wait SetTimeout GetGameTimer TriggerClientEvent TriggerServerEvent TriggerEvent AddEventHandler RegisterNetEvent ' +
  'TriggerLatentClientEvent RegisterCommand GetCurrentResourceName GetResourceState GetPlayers GetPlayerName IsPlayerAceAllowed ' +
  // server の native
  'GetPlayerPed GetEntityCoords GetEntityHeading ' +
  // client の native（必要になったものだけ）
  'SendNUIMessage RegisterNUICallback SetNuiFocus SetNuiFocusKeepInput IsNuiFocused IsPauseMenuActive ' +
  'CreateDui DestroyDui GetDuiHandle IsDuiAvailable SendDuiMessage CreateRuntimeTxd CreateRuntimeTextureFromDuiHandle ' +
  'DrawSpritePoly DrawSpritePoly_2 SetEntityDrawOutline ' +
  'CreateObject CreateObjectNoOffset DeleteEntity DoesEntityExist SetEntityHeading SetEntityCoords SetEntityAlpha ResetEntityAlpha ' +
  'SetEntityCollision FreezeEntityPosition SetEntityAsMissionEntity PlaceObjectOnGroundProperly SetModelAsNoLongerNeeded ' +
  'GetOffsetFromEntityInWorldCoords GetEntityRotation GetEntityForwardVector PlayerPedId ' +
  'GetGameplayCamCoord GetGameplayCamRot GetFinalRenderedCamCoord GetFinalRenderedCamRot GetShapeTestResult StartShapeTestLosProbe ' +
  'StartExpensiveSynchronousShapeTestLosProbe IsControlJustPressed IsControlPressed IsDisabledControlJustPressed IsDisabledControlPressed ' +
  'DisableControlAction DisableAllControlActions EnableControlAction GetGroundZFor_3dCoord ' +
  'GetScreenCoordFromWorldCoord World3dToScreen2d IsEntityOnScreen HasEntityClearLosToEntity ' +
  'Citizen promise DrawTexturedPoly NetworkIsPlayerActive PlayerId IsPedInAnyVehicle SetEntityCoordsNoOffset SetEntityVisible ' +
  'DrawMarker GetFrameTime TriggerLatentServerEvent SetNewWaypoint ' +
  // fxmanifest
  'fx_version game lua54 name description author version ui_page files shared_scripts client_scripts server_scripts dependencies data_file'
).split(/\s+/));
let bad = 0;
for (const f of files) {
  const src = fs.readFileSync(path.join(dir, f), 'utf8');
  if (src.charCodeAt(0) === 0xfeff) { console.log(f, 'BOM あり'); bad++; }
  if (src.includes('\r')) { console.log(f, 'CR あり'); bad++; }
  let ast;
  try {
    // install/ の見本は「ox_inventory の items.lua の表に足す 1 項目」なので、表に包んで読む
    let body = f.startsWith('install/') ? 'return {\n' + src + '\n}' : src;
    // CfxLua の `名前`（joaat の書き方）は luaparse が読めないので、数に置き換えて読む
    body = body.replace(/`[A-Za-z0-9_]+`/g, '0');
    ast = luaparse.parse(body, { scope: true, luaVersion: '5.3' });
  } catch (e) { console.log(f, '構文エラー', e.message); bad++; continue; }
  const globals = new Set();
  (function walk(n) {
    if (!n || typeof n !== 'object') return;
    if (Array.isArray(n)) return n.forEach(walk);
    if (n.type === 'Identifier' && n.isLocal === false && !known.has(n.name)) globals.add(n.name);
    for (const k in n) if (k !== 'type') walk(n[k]);
  })(ast.body);
  if (globals.size) bad++;
  console.log(f, 'OK', globals.size ? '未知のグローバル: ' + [...globals].join(', ') : '');
}
// NUI のファイルも BOM と CR を調べる
for (const f of ['html/index.html', 'html/board.html', 'html/style.css', 'html/app.js']) {
  const src = fs.readFileSync(path.join(dir, f), 'utf8');
  if (src.charCodeAt(0) === 0xfeff) { console.log(f, 'BOM あり'); bad++; }
  if (src.includes('\r')) { console.log(f, 'CR あり'); bad++; }
}
process.exit(bad ? 1 : 0);
