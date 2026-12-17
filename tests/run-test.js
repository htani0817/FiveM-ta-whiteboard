// fengari で Lua のテストを動かす。node tests/run-test.js <リソースのフォルダ> <テスト.lua>
// テストからは SOURCES['server/main.lua'] のようにリソースのファイルを読める
// CfxLua の `名前`（joaat）は素の Lua では読めないので、数字に置き換えて渡す
const fs = require('fs'), path = require('path');
const { lua, lauxlib, lualib, to_luastring } = require('fengari');
const [dir, test] = process.argv.slice(2);
const L = lauxlib.luaL_newstate();
lualib.luaL_openlibs(L);
lua.lua_newtable(L);
for (const f of ['config.lua', 'shared/mount.lua', 'server/main.lua', 'client/main.lua']) {
  const text = fs.readFileSync(path.join(dir, f), 'utf8').replace(/`[^`\n]+`/g, '12345');
  lua.lua_pushstring(L, to_luastring(text));
  lua.lua_setfield(L, -2, to_luastring(f));
}
lua.lua_setglobal(L, to_luastring('SOURCES'));
if (lauxlib.luaL_loadstring(L, to_luastring(fs.readFileSync(test, 'utf8'))) !== 0 || lua.lua_pcall(L, 0, 0, 0) !== 0) {
  console.error('エラー:', lua.lua_tojsstring(L, -1));
  process.exit(1);
}
