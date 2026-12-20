Lua :: #import "luajit";

L := Lua.luaL_newstate();
defer Lua.lua_close(L);
Lua.luaL_openlibs(L);

ok, err := Lua.do_file(L, "main.lua");
if !ok log_error("Lua error: %\n", err);

// In your loop:
ok, err = Lua.call_global(L, "update");
if !ok && err.count log_error("update error: %\n", err);
