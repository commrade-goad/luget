#load "luajit.jai";

// ---------------------------------------------------------------------------
// Missing Lua 5.1 C Macros
// ---------------------------------------------------------------------------

lua_pop :: (L: *lua_State, n: s32) #expand {
    lua_settop(L, -n - 1);
}

lua_newtable :: (L: *lua_State) #expand {
    lua_createtable(L, 0, 0);
}

lua_isnil :: (L: *lua_State, idx: s32) -> bool #expand {
    return lua_type(L, idx) == LUA_TNIL;
}

lua_isnone :: (L: *lua_State, idx: s32) -> bool #expand {
    return lua_type(L, idx) == LUA_TNONE;
}

lua_isnoneornil :: (L: *lua_State, idx: s32) -> bool #expand {
    return lua_type(L, idx) <= 0;
}

lua_istable :: (L: *lua_State, idx: s32) -> bool #expand {
    return lua_type(L, idx) == LUA_TTABLE;
}

lua_isfunction :: (L: *lua_State, idx: s32) -> bool #expand {
    return lua_type(L, idx) == LUA_TFUNCTION;
}

lua_isboolean :: (L: *lua_State, idx: s32) -> bool #expand {
    return lua_type(L, idx) == LUA_TBOOLEAN;
}

lua_setglobal :: (L: *lua_State, name: string) {
    lua_setfield(L, LUA_GLOBALSINDEX, temp_c_string(name));
}

lua_getglobal :: (L: *lua_State, name: string) {
    lua_getfield(L, LUA_GLOBALSINDEX, temp_c_string(name));
}

lua_pushcfunction :: (L: *lua_State, fn: lua_CFunction) #expand {
    lua_pushcclosure(L, fn, 0);
}

// ---------------------------------------------------------------------------
// Jai String & Bool Helpers
// ---------------------------------------------------------------------------

push_string :: (L: *lua_State, s: string) {
    lua_pushlstring(L, s.data, cast(u64) s.count);
}

push_bool :: (L: *lua_State, b: bool) {
    lua_pushboolean(L, ifx b then cast(s32) 1 else 0);
}

to_string :: (L: *lua_State, idx: s32) -> string {
    len: u64;
    ptr := lua_tolstring(L, idx, *len);
    if !ptr return "";
    return string.{cast(s64) len, ptr};
}

to_bool :: (L: *lua_State, idx: s32) -> bool {
    return lua_toboolean(L, idx) != 0;
}

check_string :: (L: *lua_State, arg: s32) -> string {
    len: u64;
    ptr := luaL_checklstring(L, arg, *len);
    return string.{cast(s64) len, ptr};
}

opt_string :: (L: *lua_State, arg: s32, def: string = "") -> string {
    len: u64;
    ptr := luaL_optlstring(L, arg, temp_c_string(def), *len);
    return string.{cast(s64) len, ptr};
}

set_field :: (L: *lua_State, table_idx: s32, key: string) {
    lua_setfield(L, table_idx, temp_c_string(key));
}

get_field :: (L: *lua_State, table_idx: s32, key: string) {
    lua_getfield(L, table_idx, temp_c_string(key));
}

// ---------------------------------------------------------------------------
// Registration & Execution
// ---------------------------------------------------------------------------

register :: (L: *lua_State, name: string, fn: lua_CFunction) {
    lua_pushcfunction(L, fn);
    lua_setglobal(L, name);
}

do_string :: (L: *lua_State, code: string, chunk_name := "chunk") -> bool, string {
    if luaL_loadbuffer(L, code.data, cast(u64) code.count, temp_c_string(chunk_name)) != LUA_OK {
        err := to_string(L, -1);
        lua_pop(L, 1);
        return false, err;
    }
    if lua_pcall(L, 0, LUA_MULTRET, 0) != LUA_OK {
        err := to_string(L, -1);
        lua_pop(L, 1);
        return false, err;
    }
    return true, "";
}

do_file :: (L: *lua_State, path: string) -> bool, string {
    if luaL_loadfile(L, temp_c_string(path)) != LUA_OK {
        err := to_string(L, -1);
        lua_pop(L, 1);
        return false, err;
    }
    if lua_pcall(L, 0, LUA_MULTRET, 0) != LUA_OK {
        err := to_string(L, -1);
        lua_pop(L, 1);
        return false, err;
    }
    return true, "";
}

// Calls a global Lua function with 0 args and 0 returns (e.g. "update" / "draw").
call_global :: (L: *lua_State, name: string) -> bool, string {
    lua_getglobal(L, name);
    if !lua_isfunction(L, -1) {
        lua_pop(L, 1);
        return false, "";
    }
    if lua_pcall(L, 0, 0, 0) != LUA_OK {
        err := to_string(L, -1);
        lua_pop(L, 1);
        return false, err;
    }
    return true, "";
}

#scope_file
#import "Basic";
