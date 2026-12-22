hex_digit :: (c: u8) -> int {
    if c >= #char "0" && c <= #char "9" return c - #char "0";
    if c >= #char "a" && c <= #char "f" return c - #char "a" + 10;
    if c >= #char "A" && c <= #char "F" return c - #char "A" + 10;
    return -1;
}

// "#rgb", "#rrggbb" or "#rrggbbaa" (the # is optional).
parse_hex_color :: (text: string) -> Vector4 {
    s := text;
    if s.count && s[0] == #char "#" s = slice(s, 1, s.count - 1);
    v: [8] int;
    n := min(s.count, 8);
    for 0..n - 1 { v[it] = hex_digit(s[it]); if v[it] < 0 return .{1, 1, 1, 1}; }
    if s.count == 3 return .{cast(float) (v[0] * 17) / 255, cast(float) (v[1] * 17) / 255, cast(float) (v[2] * 17) / 255, 1};
    if s.count == 6 || s.count == 8 {
        c: Vector4 = .{1, 1, 1, 1};
        c.x = cast(float) (v[0] * 16 + v[1]) / 255;
        c.y = cast(float) (v[2] * 16 + v[3]) / 255;
        c.z = cast(float) (v[4] * 16 + v[5]) / 255;
        if s.count == 8 c.w = cast(float) (v[6] * 16 + v[7]) / 255;
        return c;
    }
    return .{1, 1, 1, 1};
}

Lua_Reg :: struct {
    name: string;
    fn:   Lua.lua_CFunction;
}

register_module :: (L: *Lua.lua_State, mod_name: string, funcs: [] Lua_Reg) {
    Lua.lua_createtable(L, 0, cast(s32) funcs.count);
    for funcs {
        Lua.lua_pushcclosure(L, it.fn, 0);
        Lua.set_field(L, -2, it.name);
    }
    Lua.lua_setglobal(L, mod_name);
}

push_table_field :: (L: *Lua.lua_State, table_idx: s32, key: string) {
    abs_idx := ifx table_idx < 0 then Lua.lua_gettop(L) + table_idx + 1 else table_idx;
    Lua.lua_pushlstring(L, key.data, cast(u64) key.count);
    Lua.lua_gettable(L, abs_idx);
}

opt_table_int :: (L: *Lua.lua_State, table_idx: s32, key: string, default: s64) -> s64 {
    push_table_field(L, table_idx, key);
    defer Lua.lua_pop(L, 1);
    if Lua.lua_isnumber(L, -1) return cast(s64) Lua.lua_tointeger(L, -1);
    return default;
}

opt_table_bool :: (L: *Lua.lua_State, table_idx: s32, key: string, default: bool) -> bool {
    push_table_field(L, table_idx, key);
    defer Lua.lua_pop(L, 1);
    if Lua.lua_type(L, -1) == LUA_T_BOOLEAN return Lua.lua_toboolean(L, -1) != 0;
    return default;
}

opt_table_string :: (L: *Lua.lua_State, table_idx: s32, key: string, default: string) -> string {
    push_table_field(L, table_idx, key);
    defer Lua.lua_pop(L, 1);
    if Lua.lua_type(L, -1) == LUA_T_STRING return copy_string(Lua.to_string(L, -1),, temp);
    return default;
}

parse_coord_system :: (name: string) -> Coord_System, bool {
    if name == "pixels" return .PIXELS, true;
    if name == "normalized" return .NORMALIZED, true;
    return .PIXELS, false;
}

coord_system_name :: (coords: Coord_System) -> string {
    if coords == .NORMALIZED return "normalized";
    return "pixels";
}
