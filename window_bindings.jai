// Multi-window pool, monitor.*, window.* (factory + metatable object methods),
// convenience mouse.* / key.* (focused window fallback), and clipboard.*.

LUA_REGISTRYINDEX :: -10000;
LUA_T_NIL         :: 0;
LUA_T_BOOLEAN     :: 1;
LUA_T_NUMBER      :: 3;
LUA_T_STRING      :: 4;
LUA_T_TABLE       :: 5;
WINDOW_MT_KEY     :: "cwindow.metatable";

g_windows:          [..] *CWindow; // handle = index + 1, null = free slot
g_active_window_id: s64;           // 0 = none
g_target_fps:       s64 = DEFAULT_TARGET_FPS;
g_ever_had_window:  bool;
g_app_quit:         bool;

// --- Small Lua table registration & inspection helpers ---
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

// ============================================================
// Window pool helpers (shared with main.jai & graphics_bindings.jai)
// ============================================================

window_get :: (id: s64) -> *CWindow {
    if id < 1 || id > g_windows.count return null;
    return g_windows[id - 1];
}

window_get_active :: () -> *CWindow {
    return window_get(g_active_window_id);
}

window_has_active :: () -> bool {
    return window_get_active() != null;
}

window_any_open :: () -> bool {
    for win: g_windows {
        if win && !win.quit return true;
    }
    return false;
}

window_collect_live :: (out: *[..] *CWindow) {
    for win: g_windows {
        if win array_add(out, win);
    }
}

window_get_focused_or_active :: () -> *CWindow {
    for win: g_windows {
        if win && !win.quit && win.focused return win;
    }
    return window_get_active();
}

window_destroy_slot :: (id: s64) {
    win := window_get(id);
    if !win return;

    if g_active_window_id == id {
        Simp.immediate_flush();
        Simp.immediate_set_texture(null);
    }

    destroy_cwindow(win);
    free(win);
    g_windows[id - 1] = null;

    if g_active_window_id == id {
        g_active_window_id = 0;
        for other, i: g_windows {
            if other && !other.quit {
                g_active_window_id = i + 1;
                Simp.set_render_target(other.window, .LEFT_HANDED);
                break;
            }
        }
    }
}

windows_destroy_all :: () {
    for win, i: g_windows {
        if win {
            destroy_cwindow(win);
            free(win);
            g_windows[i] = null;
        }
    }
    array_reset(*g_windows);
    g_active_window_id = 0;
}

// Accepts a window object ({ id = N }) or raw integer id.
lua_get_window_id :: (L: *Lua.lua_State, idx: s32) -> s64 {
    t := Lua.lua_type(L, idx);
    if t == LUA_T_TABLE {
        return opt_table_int(L, idx, "id", 0);
    }
    if Lua.lua_isnumber(L, idx) return cast(s64) Lua.lua_tointeger(L, idx);
    return 0;
}

lua_get_window_arg :: (L: *Lua.lua_State, idx: s32) -> *CWindow, s64 {
    id := lua_get_window_id(L, idx);
    return window_get(id), id;
}

push_window_object :: (L: *Lua.lua_State, id: s64) {
    Lua.lua_createtable(L, 0, 1);
    Lua.lua_pushinteger(L, id);
    Lua.set_field(L, -2, "id");

    Lua.lua_pushlstring(L, WINDOW_MT_KEY.data, cast(u64) WINDOW_MT_KEY.count);
    Lua.lua_gettable(L, LUA_REGISTRYINDEX);
    Lua.lua_setmetatable(L, -2);
}

// ============================================================
// Parsers
// ============================================================

parse_coord_system :: (name: string) -> Coord_System, bool {
    if name == "pixels" return .PIXELS, true;
    if name == "normalized" return .NORMALIZED, true;
    return .PIXELS, false;
}

coord_system_name :: (coords: Coord_System) -> string {
    if coords == .NORMALIZED return "normalized";
    return "pixels";
}

parse_ewmh_type :: (name: string) -> EWMH_Window_Type, bool {
    if name == {
        case "desktop";       return .DESKTOP, true;
        case "dock";          return .DOCK, true;
        case "toolbar";       return .TOOLBAR, true;
        case "menu";          return .MENU, true;
        case "utility";       return .UTILITY, true;
        case "splash";        return .SPLASH, true;
        case "dialog";        return .DIALOG, true;
        case "dropdown_menu"; return .DROPDOWN_MENU, true;
        case "popup_menu";    return .POPUP_MENU, true;
        case "tooltip";       return .TOOLTIP, true;
        case "notification";  return .NOTIFICATION, true;
        case "combo";         return .COMBO, true;
        case "dnd";           return .DND, true;
        case "normal";        return .NORMAL, true;
    }
    return 0, false;
}

parse_strut_edge :: (name: string) -> Strut_Edge, bool {
    if name == {
        case "left";   return .LEFT,   true;
        case "right";  return .RIGHT,  true;
        case "top";    return .TOP,    true;
        case "bottom"; return .BOTTOM, true;
    }
    return .TOP, false;
}

parse_mouse_button :: (name: string) -> Mouse_Button, bool {
    if name == {
        case "left";   return .LEFT,   true;
        case "middle"; return .MIDDLE, true;
        case "right";  return .RIGHT,  true;
    }
    return .LEFT, false;
}

parse_keysym :: (name: string) -> KeySym {
    if name == {
        case "esc";       #through;
        case "escape";    return XK_Escape;
        case "enter";     #through;
        case "return";    return XK_Return;
        case "space";     return XK_space;
        case "tab";       return XK_Tab;
        case "backspace"; return XK_BackSpace;
        case "left";      return XK_Left;
        case "right";     return XK_Right;
        case "up";        return XK_Up;
        case "down";      return XK_Down;
        case "shift";     return XK_Shift_L;
        case "ctrl";      return XK_Control_L;
        case "alt";       return XK_Alt_L;
    }
    return XStringToKeysym(temp_c_string(name));
}

// ============================================================
// monitor.*
// ============================================================

push_monitor_table :: (L: *Lua.lua_State, m: Monitor, id: s64) {
    Lua.lua_createtable(L, 0, 9);
    Lua.lua_pushinteger(L, id);     Lua.set_field(L, -2, "id");
    Lua.lua_pushinteger(L, m.x);    Lua.set_field(L, -2, "x");
    Lua.lua_pushinteger(L, m.y);    Lua.set_field(L, -2, "y");
    Lua.lua_pushinteger(L, m.w);    Lua.set_field(L, -2, "w");
    Lua.lua_pushinteger(L, m.h);    Lua.set_field(L, -2, "h");
    Lua.lua_pushinteger(L, m.mm_w); Lua.set_field(L, -2, "mm_w");
    Lua.lua_pushinteger(L, m.mm_h); Lua.set_field(L, -2, "mm_h");
    Lua.push_bool(L, m.primary);    Lua.set_field(L, -2, "primary");
    Lua.lua_pushlstring(L, m.name.data, cast(u64) m.name.count);
    Lua.set_field(L, -2, "name");
}

// monitor.get_all() -> { { id, x, y, w, h, mm_w, mm_h, primary, name }, ... }
lua_monitor_get_all :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        monitors := get_monitors(temp);
        Lua.lua_createtable(L, cast(s32) monitors.count, 0);
        for m, idx: monitors {
            push_monitor_table(L, m, idx + 1);
            Lua.lua_rawseti(L, -2, cast(s32) (idx + 1));
        }
    }
    return 1;
}

// monitor.get_primary() -> { id, x, y, w, h, mm_w, mm_h, primary, name } | nil
lua_monitor_get_primary :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        monitors := get_monitors(temp);
        if monitors.count == 0 {
            Lua.lua_pushnil(L);
            return 1;
        }

        primary_idx := 0;
        for m, idx: monitors {
            if m.primary {
                primary_idx = idx;
                break;
            }
        }
        push_monitor_table(L, monitors[primary_idx], primary_idx + 1);
    }
    return 1;
}

// ============================================================
// Monitor resolution helpers
// ============================================================

Monitor_Rect :: struct {
    x, y, w, h: s64;
}

Window_Rect :: struct {
    x, y, w, h: s64;
}

monitors_bounds :: (monitors: [] Monitor) -> Monitor_Rect, bool {
    if monitors.count == 0 return .{}, false;

    first := monitors[0];
    min_x := cast(s64) first.x;
    min_y := cast(s64) first.y;
    max_x := min_x + cast(s64) first.w;
    max_y := min_y + cast(s64) first.h;

    for m: monitors {
        x := cast(s64) m.x;
        y := cast(s64) m.y;
        if x < min_x min_x = x;
        if y < min_y min_y = y;
        if x + cast(s64) m.w > max_x max_x = x + cast(s64) m.w;
        if y + cast(s64) m.h > max_y max_y = y + cast(s64) m.h;
    }
    return .{ min_x, min_y, max_x - min_x, max_y - min_y }, true;
}

primary_monitor_rect :: () -> Monitor_Rect, bool {
    monitors := get_monitors(temp);
    if monitors.count == 0 return .{}, false;

    for m: monitors {
        if m.primary return .{ m.x, m.y, m.w, m.h }, true;
    }
    m := monitors[0];
    return .{ m.x, m.y, m.w, m.h }, true;
}

// Resolves opts.monitor into a root-coordinate rectangle.
// Returns (rect, present, ok). `present` is false when the option is absent.
resolve_monitor_option :: (L: *Lua.lua_State, opts_idx: s32) -> Monitor_Rect, bool, bool {
    push_table_field(L, opts_idx, "monitor");
    defer Lua.lua_pop(L, 1);

    t := Lua.lua_type(L, -1);
    if t == LUA_T_NIL return .{}, false, false;

    if t == LUA_T_NUMBER {
        idx := cast(s64) Lua.lua_tointeger(L, -1);
        monitors := get_monitors(temp);
        if idx < 1 || idx > monitors.count {
            log_error("window.create: monitor index % is out of range (1..%)\n", idx, monitors.count);
            return .{}, true, false;
        }
        m := monitors[idx - 1];
        return .{ m.x, m.y, m.w, m.h }, true, true;
    }

    if t == LUA_T_STRING {
        name := Lua.to_string(L, -1);
        monitors := get_monitors(temp);

        if name == "all" {
            rect, ok := monitors_bounds(monitors);
            if !ok {
                log_error("window.create: no monitors found for monitor='all'\n");
                return .{}, true, false;
            }
            return rect, true, true;
        }

        if name == "primary" {
            if monitors.count == 0 {
                log_error("window.create: no monitors found for monitor='primary'\n");
                return .{}, true, false;
            }
            for m: monitors {
                if m.primary return .{ m.x, m.y, m.w, m.h }, true, true;
            }
            m := monitors[0];
            return .{ m.x, m.y, m.w, m.h }, true, true;
        }

        for m: monitors {
            if m.name == name return .{ m.x, m.y, m.w, m.h }, true, true;
        }
        log_error("window.create: unknown monitor '%'\n", name);
        return .{}, true, false;
    }

    if t == LUA_T_TABLE {
        x := opt_table_int(L, -1, "x", 0);
        y := opt_table_int(L, -1, "y", 0);
        w := opt_table_int(L, -1, "w", 0);
        h := opt_table_int(L, -1, "h", 0);
        if w <= 0 || h <= 0 {
            log_error("window.create: monitor table needs x, y, w, h\n");
            return .{}, true, false;
        }
        return .{ x, y, w, h }, true, true;
    }

    log_error("window.create: monitor must be a number, string, or monitor table\n");
    return .{}, true, false;
}

window_rect_from_opts :: (L: *Lua.lua_State, opts_idx: s32, has_opts: bool) -> Window_Rect, bool {
    x: s64 = 0;
    y: s64 = 0;
    w: s64 = 800;
    h: s64 = 600;
    fullscreen := false;
    monitor := Monitor_Rect.{};
    has_monitor := false;

    if has_opts {
        x = opt_table_int(L, opts_idx, "x", 0);
        y = opt_table_int(L, opts_idx, "y", 0);
        w = opt_table_int(L, opts_idx, "w", 800);
        h = opt_table_int(L, opts_idx, "h", 600);
        fullscreen = opt_table_bool(L, opts_idx, "fullscreen", false);

        rect, present, ok := resolve_monitor_option(L, opts_idx);
        if present && !ok return .{}, false;
        if present {
            monitor = rect;
            has_monitor = true;
        }
    }

    if fullscreen {
        if !has_monitor {
            rect, ok := primary_monitor_rect();
            if !ok {
                log_error("window.create: no monitors found for fullscreen\n");
                return .{}, false;
            }
            monitor = rect;
            has_monitor = true;
        }
        return .{ monitor.x, monitor.y, monitor.w, monitor.h }, true;
    }

    if has_monitor {
        x += monitor.x;
        y += monitor.y;
    }
    return .{ x, y, w, h }, true;
}

// ============================================================
// window.* (module functions)
// ============================================================

// Creates the window for an already-resolved root-coordinate rectangle. Returns its id (0 on failure).
create_window_in_rect :: (L: *Lua.lua_State, opts_idx: s32, has_opts: bool, x, y, w, h: s64) -> s64 {
    title := "window";
    msaa: s32 = 0;
    override_redirect := false;
    resizable := true;
    coords := Coord_System.PIXELS;

    if has_opts {
        title             = opt_table_string(L, opts_idx, "title", "window");
        msaa              = cast(s32) opt_table_int(L, opts_idx, "msaa", 0);
        override_redirect = opt_table_bool(L, opts_idx, "override_redirect", false);
        resizable         = opt_table_bool(L, opts_idx, "resizable", true);

        coords_name := opt_table_string(L, opts_idx, "coords", "pixels");
        parsed_coords, coords_ok := parse_coord_system(coords_name);
        if !coords_ok {
            log_error("window.create: unknown coords '%' (expected 'pixels' or 'normalized')\n", coords_name);
            return 0;
        }
        coords = parsed_coords;

        push_table_field(L, opts_idx, "fps");
        if Lua.lua_isnumber(L, -1) {
            g_target_fps = cast(s64) Lua.lua_tointeger(L, -1);
        }
        Lua.lua_pop(L, 1);
    }

    raw_win, ok := create_cwindow(cast(int) w, cast(int) h, title, x = cast(int) x, y = cast(int) y, wanted_msaa = msaa, override_redirect = override_redirect, map = false);
    if !ok {
        log_error("window.create: failed to create %x% window '%'\n", w, h, title);
        return 0;
    }

    win := New(CWindow);
    win.* = raw_win;
    win.resizable = resizable;
    win.coords = coords;

    slot := -1;
    for g_windows if !it { slot = it_index; break; }
    if slot < 0 {
        array_add(*g_windows, win);
        slot = g_windows.count - 1;
    } else {
        g_windows[slot] = win;
    }
    id := slot + 1;
    g_ever_had_window = true;

    // Ensure a GL context is active immediately so init() can create Surface/buffer objects right away.
    if g_active_window_id == 0 {
        g_active_window_id = id;
        Simp.set_render_target(win.window, .LEFT_HANDED);
        shaders_poll_reload();
    }

    if has_opts {
        // ewmh_type = "dock" or ewmh_type = { "dock", "utility" }
        push_table_field(L, opts_idx, "ewmh_type");
        et := Lua.lua_type(L, -1);
        flags: EWMH_Window_Type;
        if et == LUA_T_STRING {
            name := Lua.to_string(L, -1);
            flag, fok := parse_ewmh_type(name);
            if fok flags |= flag;
            else log_error("Unknown EWMH window type: '%'\n", name);
        } else if et == LUA_T_TABLE {
            tbl_idx := Lua.lua_gettop(L);
            i: s32 = 1;
            while true {
                Lua.lua_rawgeti(L, tbl_idx, i);
                if Lua.lua_type(L, -1) != LUA_T_STRING {
                    Lua.lua_pop(L, 1);
                    break;
                }
                name := Lua.to_string(L, -1);
                flag, fok := parse_ewmh_type(name);
                if fok flags |= flag;
                else log_error("Unknown EWMH window type: '%'\n", name);
                Lua.lua_pop(L, 1);
                i += 1;
            }
        }
        Lua.lua_pop(L, 1);
        if flags != 0 set_ewmh_window_type(win, flags);

        // wm_class = { "res_name", "res_class" }
        push_table_field(L, opts_idx, "wm_class");
        if Lua.lua_type(L, -1) == LUA_T_TABLE {
            tbl_idx := Lua.lua_gettop(L);
            Lua.lua_rawgeti(L, tbl_idx, 1);
            res_name := ifx Lua.lua_type(L, -1) == LUA_T_STRING then copy_string(Lua.to_string(L, -1),, temp) else "";
            Lua.lua_pop(L, 1);

            Lua.lua_rawgeti(L, tbl_idx, 2);
            res_class := ifx Lua.lua_type(L, -1) == LUA_T_STRING then copy_string(Lua.to_string(L, -1),, temp) else "";
            Lua.lua_pop(L, 1);

            if res_name.count > 0 && res_class.count > 0 {
                set_wm_class(win, res_name, res_class);
            }
        }
        Lua.lua_pop(L, 1);

        // strut = { edge = "top", thickness = 32, start = 0, stop = -1 }
        push_table_field(L, opts_idx, "strut");
        if Lua.lua_type(L, -1) == LUA_T_TABLE {
            tbl_idx := Lua.lua_gettop(L);
            edge_name := opt_table_string(L, tbl_idx, "edge", "");
            edge, eok := parse_strut_edge(edge_name);
            thickness := opt_table_int(L, tbl_idx, "thickness", 0);
            start_pos := opt_table_int(L, tbl_idx, "start", 0);
            stop_pos  := opt_table_int(L, tbl_idx, "stop", -1);
            if eok && thickness > 0 {
                set_strut(win, edge, thickness, start_pos, stop_pos);
            }
        }
        Lua.lua_pop(L, 1);
    }

    if has_opts {
        accept_input := opt_table_bool(L, opts_idx, "input", true);
        if opt_table_bool(L, opts_idx, "click_through", false) accept_input = false;
        if !accept_input set_window_input_enabled(win, false);
    }

    if !resizable set_window_resizable(win, false);

    // Map only after WM_CLASS, _NET_WM_WINDOW_TYPE, size hints, strut and input shape are set
    // so the WM sees them at map time.
    show_window(win);

    return id;
}

// window.create({ x?, y?, w?, h?, title?, msaa?, fps?, override_redirect?, ewmh_type?, wm_class?, strut?, monitor?, fullscreen?, input?, click_through?, resizable?, coords? }) -> win | nil
lua_window_create :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        has_opts := Lua.lua_type(L, 1) == LUA_T_TABLE;
        rect, ok := window_rect_from_opts(L, 1, has_opts);
        if !ok {
            Lua.lua_pushnil(L);
            return 1;
        }

        id := create_window_in_rect(L, 1, has_opts, rect.x, rect.y, rect.w, rect.h);
        if id == 0 {
            Lua.lua_pushnil(L);
            return 1;
        }
        push_window_object(L, id);
    }
    return 1;
}

// window.create_mirror({ ...same options as window.create... }) -> { win, ... }
// Creates one window per targeted monitor. `monitor` omitted or "all" targets every monitor;
// a specific index/name/table targets just that monitor.
lua_window_create_mirror :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        has_opts := Lua.lua_type(L, 1) == LUA_T_TABLE;

        rects: [..] Monitor_Rect;
        defer array_free(rects);

        all_monitors := true;
        if has_opts {
            push_table_field(L, 1, "monitor");
            t := Lua.lua_type(L, -1);
            if t == LUA_T_NIL {
                all_monitors = true;
            } else if t == LUA_T_STRING && Lua.to_string(L, -1) == "all" {
                all_monitors = true;
            } else {
                all_monitors = false;
            }
            Lua.lua_pop(L, 1);
        }

        if all_monitors {
            monitors := get_monitors(temp);
            if monitors.count == 0 {
                log_error("window.create_mirror: no monitors found\n");
                Lua.lua_pushnil(L);
                return 1;
            }
            for m: monitors {
                array_add(*rects, Monitor_Rect.{ m.x, m.y, m.w, m.h });
            }
        } else {
            rect, present, ok := resolve_monitor_option(L, 1);
            if !present || !ok {
                Lua.lua_pushnil(L);
                return 1;
            }
            array_add(*rects, rect);
        }

        fullscreen := ifx has_opts then opt_table_bool(L, 1, "fullscreen", false) else false;
        base_x     := ifx has_opts then opt_table_int(L, 1, "x", 0)       else cast(s64) 0;
        base_y     := ifx has_opts then opt_table_int(L, 1, "y", 0)       else cast(s64) 0;
        base_w     := ifx has_opts then opt_table_int(L, 1, "w", 800)     else cast(s64) 800;
        base_h     := ifx has_opts then opt_table_int(L, 1, "h", 600)     else cast(s64) 600;

        Lua.lua_createtable(L, cast(s32) rects.count, 0);
        out_idx: s32 = 0;
        for r: rects {
            x, y, w, h: s64;
            if fullscreen {
                x = r.x;
                y = r.y;
                w = r.w;
                h = r.h;
            } else {
                x = r.x + base_x;
                y = r.y + base_y;
                w = base_w;
                h = base_h;
            }

            id := create_window_in_rect(L, 1, has_opts, x, y, w, h);
            if id != 0 {
                push_window_object(L, id);
                out_idx += 1;
                Lua.lua_rawseti(L, -2, out_idx);
            }
        }

        if out_idx == 0 {
            Lua.lua_pop(L, 1);
            Lua.lua_pushnil(L);
        }
    }
    return 1;
}

// window.set_fps(fps)
lua_window_set_fps :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        g_target_fps = cast(s64) Lua.luaL_checkinteger(L, 1);
    }
    return 0;
}

// window.get_fps() -> int
lua_window_get_fps :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        Lua.lua_pushinteger(L, g_target_fps);
    }
    return 1;
}

// window.get_time() -> seconds since program start
lua_window_get_time :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        Lua.lua_pushnumber(L, seconds_since_init());
    }
    return 1;
}

// window.quit()  -- exit the main loop regardless of open windows
lua_window_quit :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        g_app_quit = true;
    }
    return 0;
}

// ============================================================
// Window object methods (win:*)
// ============================================================

// win:is_open() -> bool
lua_win_is_open :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, win != null && !win.quit);
    }
    return 1;
}

// win:should_close() -> bool
lua_win_should_close :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, !win || win.quit);
    }
    return 1;
}

// win:close()
lua_win_close :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win {
            win.quit = true;
            hide_window(win);
        }
    }
    return 0;
}

// win:destroy()
lua_win_destroy :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        id := lua_get_window_id(L, 1);
        window_destroy_slot(id);
        if Lua.lua_type(L, 1) == LUA_T_TABLE {
            Lua.lua_pushinteger(L, 0);
            Lua.set_field(L, 1, "id");
        }
    }
    return 0;
}

// win:show()
lua_win_show :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win show_window(win);
    }
    return 0;
}

// win:hide() / win:unmap()
lua_win_hide :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win hide_window(win);
    }
    return 0;
}

// win:set_input_enabled(bool)
lua_win_set_input_enabled :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.luaL_checktype(L, 2, LUA_T_BOOLEAN);
        if win set_window_input_enabled(win, Lua.to_bool(L, 2));
    }
    return 0;
}

// win:set_click_through(bool)
lua_win_set_click_through :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.luaL_checktype(L, 2, LUA_T_BOOLEAN);
        if win set_window_input_enabled(win, !Lua.to_bool(L, 2));
    }
    return 0;
}

// win:is_input_enabled() -> bool
lua_win_is_input_enabled :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, win != null && win.accepts_input);
    }
    return 1;
}

// win:begin_drawing(r?, g?, b?, a?)  -- binds window; clears only if color args are provided
lua_win_begin_drawing :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, id := lua_get_window_arg(L, 1);
        if !win || win.quit return 0;

        graphics_end_frame();
        if g_active_window_id != id {
            Simp.immediate_flush();
        }
        g_active_window_id = id;
        begin_drawing(win);

        if Lua.lua_gettop(L) >= 2 {
            r := cast(float) Lua.luaL_optnumber(L, 2, 0.0);
            g := cast(float) Lua.luaL_optnumber(L, 3, 0.0);
            b := cast(float) Lua.luaL_optnumber(L, 4, 0.0);
            a := cast(float) Lua.luaL_optnumber(L, 5, 0.0);
            set_window_background_color(win, r, g, b, a);
            Simp.clear_render_target(r, g, b, a);
        }
    }
    return 0;
}

// win:clear(r?, g?, b?, a?)
lua_win_clear :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, id := lua_get_window_arg(L, 1);
        if !win || win.quit return 0;

        if g_current_target != 0 || g_active_window_id != id {
            graphics_end_frame();
            Simp.immediate_flush();
            g_active_window_id = id;
            begin_drawing(win);
        }

        r := cast(float) Lua.luaL_optnumber(L, 2, 0.0);
        g := cast(float) Lua.luaL_optnumber(L, 3, 0.0);
        b := cast(float) Lua.luaL_optnumber(L, 4, 0.0);
        a := cast(float) Lua.luaL_optnumber(L, 5, 0.0);
        set_window_background_color(win, r, g, b, a);
        Simp.clear_render_target(r, g, b, a);
    }
    return 0;
}

// win:end_drawing()
lua_win_end_drawing :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win || win.quit return 0;

        graphics_end_frame();
        end_drawing(win);
    }
    return 0;
}

// win:set_pos(x, y)
lua_win_set_pos :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win {
            x := cast(s64) Lua.luaL_checkinteger(L, 2);
            y := cast(s64) Lua.luaL_checkinteger(L, 3);
            set_window_pos(win, x, y);
        }
    }
    return 0;
}

// win:get_pos() -> x, y
lua_win_get_pos :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win {
            x, y := get_window_pos(win);
            Lua.lua_pushinteger(L, x);
            Lua.lua_pushinteger(L, y);
        } else {
            Lua.lua_pushinteger(L, 0);
            Lua.lua_pushinteger(L, 0);
        }
    }
    return 2;
}

// win:get_time() -> seconds since program start
lua_win_get_time :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        Lua.lua_pushnumber(L, seconds_since_init());
    }
    return 1;
}

// win:set_size(w, h)
lua_win_set_size :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win {
            w := cast(s64) Lua.luaL_checkinteger(L, 2);
            h := cast(s64) Lua.luaL_checkinteger(L, 3);
            set_window_size(win, w, h);
        }
    }
    return 0;
}

// win:get_size() -> w, h
lua_win_get_size :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win {
            Lua.lua_pushinteger(L, win.width);
            Lua.lua_pushinteger(L, win.height);
        } else {
            Lua.lua_pushinteger(L, 0);
            Lua.lua_pushinteger(L, 0);
        }
    }
    return 2;
}

// win:set_coords("pixels" | "normalized")
lua_win_set_coords :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win return 0;
        name := Lua.check_string(L, 2);
        coords, ok := parse_coord_system(name);
        if !ok {
            log_error("win:set_coords: unknown coords '%' (expected 'pixels' or 'normalized')\n", name);
            return 0;
        }
        win.coords = coords;
    }
    return 0;
}

// win:get_coords() -> "pixels" | "normalized"
lua_win_get_coords :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        name := ifx win then coord_system_name(win.coords) else "pixels";
        Lua.lua_pushlstring(L, name.data, cast(u64) name.count);
    }
    return 1;
}

// win:set_resizable(bool)
lua_win_set_resizable :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.luaL_checktype(L, 2, LUA_T_BOOLEAN);
        if win set_window_resizable(win, Lua.to_bool(L, 2));
    }
    return 0;
}

// win:is_resizable() -> bool
lua_win_is_resizable :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, win != null && win.resizable);
    }
    return 1;
}

// win:set_title(title)
lua_win_set_title :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win set_window_title(win, Lua.check_string(L, 2));
    }
    return 0;
}

// win:set_ewmh_type("dock", ...)
lua_win_set_ewmh_type :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win return 0;

        flags: EWMH_Window_Type;
        argc := Lua.lua_gettop(L);
        for i: 2..argc {
            name := Lua.check_string(L, i);
            flag, ok := parse_ewmh_type(name);
            if ok flags |= flag;
            else log_error("Unknown EWMH window type: '%'\n", name);
        }
        if flags != 0 set_ewmh_window_type(win, flags);
    }
    return 0;
}

// win:set_wm_class(res_name, res_class)
lua_win_set_wm_class :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win {
            set_wm_class(win, Lua.check_string(L, 2), Lua.check_string(L, 3));
        }
    }
    return 0;
}

// win:set_strut(edge, thickness, start?, stop?)
lua_win_set_strut :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win return 0;

        edge, ok := parse_strut_edge(Lua.check_string(L, 2));
        if !ok {
            log_error("Unknown strut edge: '%'\n", Lua.check_string(L, 2));
            return 0;
        }
        thickness := cast(s64) Lua.luaL_checkinteger(L, 3);
        start_pos := cast(s64) Lua.luaL_optinteger(L, 4, 0);
        stop_pos  := cast(s64) Lua.luaL_optinteger(L, 5, -1);
        set_strut(win, edge, thickness, start_pos, stop_pos);
    }
    return 0;
}

// win:clear_strut()
lua_win_clear_strut :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win clear_strut(win);
    }
    return 0;
}

// win:is_focused() -> bool
lua_win_is_focused :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, win != null && win.focused);
    }
    return 1;
}

// win:is_covered() -> bool
lua_win_is_covered :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, win != null && is_window_covered(win));
    }
    return 1;
}

// win:get_occluding_rects() -> { { x, y, w, h }, ... }
lua_win_get_occluding_rects :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win {
            Lua.lua_newtable(L);
            return 1;
        }

        rects := get_occluding_rects(win);
        Lua.lua_createtable(L, cast(s32) rects.count, 0);
        for r, idx: rects {
            Lua.lua_createtable(L, 0, 4);
            Lua.lua_pushinteger(L, r.x); Lua.set_field(L, -2, "x");
            Lua.lua_pushinteger(L, r.y); Lua.set_field(L, -2, "y");
            Lua.lua_pushinteger(L, r.w); Lua.set_field(L, -2, "w");
            Lua.lua_pushinteger(L, r.h); Lua.set_field(L, -2, "h");
            Lua.lua_rawseti(L, -2, cast(s32) (idx + 1));
        }
    }
    return 1;
}

// ============================================================
// Shared input helpers (used by both win:* methods and mouse.*/key.*)
// ============================================================

push_mouse_pos :: (L: *Lua.lua_State, win: *CWindow) -> s32 {
    if win {
        Lua.lua_pushinteger(L, win.mouse_x);
        Lua.lua_pushinteger(L, win.mouse_y);
    } else {
        Lua.lua_pushinteger(L, 0);
        Lua.lua_pushinteger(L, 0);
    }
    return 2;
}

push_mouse_pos_norm :: (L: *Lua.lua_State, win: *CWindow) -> s32 {
    if win && win.width > 0 && win.height > 0 {
        Lua.lua_pushnumber(L, cast(float64) win.mouse_x / cast(float64) win.width);
        Lua.lua_pushnumber(L, cast(float64) win.mouse_y / cast(float64) win.height);
    } else {
        Lua.lua_pushnumber(L, 0.0);
        Lua.lua_pushnumber(L, 0.0);
    }
    return 2;
}

push_mouse_flag :: (L: *Lua.lua_State, win: *CWindow, arg_idx: s32, kind: enum { DOWN; PRESSED; RELEASED; }) -> s32 {
    btn, ok := parse_mouse_button(Lua.opt_string(L, arg_idx, "left"));
    val := false;
    if win && ok {
        if kind == {
            case .DOWN;     val = win.mouse_down[btn];
            case .PRESSED;  val = win.mouse_pressed[btn];
            case .RELEASED; val = win.mouse_released[btn];
        }
    }
    Lua.push_bool(L, val);
    return 1;
}

push_key_flag :: (L: *Lua.lua_State, win: *CWindow, arg_idx: s32, kind: enum { DOWN; PRESSED; RELEASED; }) -> s32 {
    sym := parse_keysym(Lua.check_string(L, arg_idx));
    val := false;
    if win && sym != NoSymbol {
        if kind == {
            case .DOWN;     val = array_find(win.keys_down, sym);
            case .PRESSED;  val = array_find(win.keys_pressed, sym);
            case .RELEASED; val = array_find(win.keys_released, sym);
        }
    }
    Lua.push_bool(L, val);
    return 1;
}

push_text_input :: (L: *Lua.lua_State, win: *CWindow) -> s32 {
    if !win || win.text_input.count == 0 {
        Lua.lua_pushlstring(L, "", 0);
        return 1;
    }
    Lua.lua_pushlstring(L, win.text_input.data, cast(u64) win.text_input.count);
    return 1;
}

// Per-window input methods
lua_win_get_mouse_pos     :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return push_mouse_pos(L, win); } }
lua_win_get_mouse_pos_norm :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return push_mouse_pos_norm(L, win); } }
lua_win_is_mouse_down     :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return push_mouse_flag(L, win, 2, .DOWN); } }
lua_win_is_mouse_pressed  :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return push_mouse_flag(L, win, 2, .PRESSED); } }
lua_win_is_mouse_released :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return push_mouse_flag(L, win, 2, .RELEASED); } }
lua_win_get_mouse_wheel   :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); Lua.lua_pushinteger(L, ifx win then win.wheel_delta else 0); return 1; } }
lua_win_is_key_down       :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return push_key_flag(L, win, 2, .DOWN); } }
lua_win_is_key_pressed    :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return push_key_flag(L, win, 2, .PRESSED); } }
lua_win_is_key_released   :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return push_key_flag(L, win, 2, .RELEASED); } }
lua_win_get_text          :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return push_text_input(L, win); } }

// Convenience globals mouse.* / key.* (read from the focused window, else active window)
lua_mouse_get_pos     :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_mouse_pos(L, window_get_focused_or_active()); } }
lua_mouse_is_down     :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_mouse_flag(L, window_get_focused_or_active(), 1, .DOWN); } }
lua_mouse_is_pressed  :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_mouse_flag(L, window_get_focused_or_active(), 1, .PRESSED); } }
lua_mouse_is_released :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_mouse_flag(L, window_get_focused_or_active(), 1, .RELEASED); } }
lua_mouse_get_wheel   :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win := window_get_focused_or_active(); Lua.lua_pushinteger(L, ifx win then win.wheel_delta else 0); return 1; } }
lua_key_is_down       :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_key_flag(L, window_get_focused_or_active(), 1, .DOWN); } }
lua_key_is_pressed    :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_key_flag(L, window_get_focused_or_active(), 1, .PRESSED); } }
lua_key_is_released   :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_key_flag(L, window_get_focused_or_active(), 1, .RELEASED); } }
lua_key_get_text      :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_text_input(L, window_get_focused_or_active()); } }

// ============================================================
// clipboard.*
// ============================================================

// clipboard.get() -> string
lua_clipboard_get :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        text := os_clipboard_get_text();
        defer free(text);
        Lua.lua_pushlstring(L, text.data, cast(u64) text.count);
    }
    return 1;
}

// clipboard.set(text)
lua_clipboard_set :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        text := Lua.check_string(L, 1);
        os_clipboard_set_text(text);
    }
    return 0;
}

// ============================================================
// Registration
// ============================================================

register_window_metatable :: (L: *Lua.lua_State) {
    methods := Lua_Reg.[
        .{ "is_open",             lua_win_is_open },
        .{ "should_close",        lua_win_should_close },
        .{ "close",               lua_win_close },
        .{ "destroy",             lua_win_destroy },
        .{ "show",                lua_win_show },
        .{ "hide",                lua_win_hide },
        .{ "map",                 lua_win_show },
        .{ "unmap",               lua_win_hide },
        .{ "set_input_enabled",   lua_win_set_input_enabled },
        .{ "set_click_through",   lua_win_set_click_through },
        .{ "is_input_enabled",    lua_win_is_input_enabled },
        .{ "begin_drawing",       lua_win_begin_drawing },
        .{ "clear",               lua_win_clear },
        .{ "end_drawing",         lua_win_end_drawing },
        .{ "set_pos",             lua_win_set_pos },
        .{ "get_pos",             lua_win_get_pos },
        .{ "get_time",            lua_win_get_time },
        .{ "set_size",            lua_win_set_size },
        .{ "get_size",            lua_win_get_size },
        .{ "set_coords",          lua_win_set_coords },
        .{ "get_coords",          lua_win_get_coords },
        .{ "set_resizable",       lua_win_set_resizable },
        .{ "is_resizable",        lua_win_is_resizable },
        .{ "set_title",           lua_win_set_title },
        .{ "set_ewmh_type",       lua_win_set_ewmh_type },
        .{ "set_wm_class",        lua_win_set_wm_class },
        .{ "set_wmclass",         lua_win_set_wm_class },
        .{ "set_strut",           lua_win_set_strut },
        .{ "clear_strut",         lua_win_clear_strut },
        .{ "is_focused",          lua_win_is_focused },
        .{ "is_covered",          lua_win_is_covered },
        .{ "get_occluding_rects", lua_win_get_occluding_rects },
        .{ "get_mouse_pos",       lua_win_get_mouse_pos },
        .{ "get_mouse_pos_norm",  lua_win_get_mouse_pos_norm },
        .{ "is_mouse_down",       lua_win_is_mouse_down },
        .{ "is_mouse_pressed",    lua_win_is_mouse_pressed },
        .{ "is_mouse_released",   lua_win_is_mouse_released },
        .{ "get_mouse_wheel",     lua_win_get_mouse_wheel },
        .{ "is_key_down",         lua_win_is_key_down },
        .{ "is_key_pressed",      lua_win_is_key_pressed },
        .{ "is_key_released",     lua_win_is_key_released },
        .{ "get_text",            lua_win_get_text },
    ];

    Lua.lua_createtable(L, 0, cast(s32) methods.count + 1);
    for methods {
        Lua.lua_pushcclosure(L, it.fn, 0);
        Lua.set_field(L, -2, it.name);
    }

    // mt.__index = mt
    Lua.lua_pushvalue(L, -1);
    Lua.set_field(L, -2, "__index");

    // registry[WINDOW_MT_KEY] = mt
    Lua.lua_pushlstring(L, WINDOW_MT_KEY.data, cast(u64) WINDOW_MT_KEY.count);
    Lua.lua_pushvalue(L, -2);
    Lua.lua_settable(L, LUA_REGISTRYINDEX);
    Lua.lua_pop(L, 1);
}

window_bindings_register :: (L: *Lua.lua_State) {
    register_window_metatable(L);

    register_module(L, "monitor", .[
        .{ "get_all",     lua_monitor_get_all },
        .{ "get_primary", lua_monitor_get_primary },
    ]);

    register_module(L, "window", .[
        .{ "create",        lua_window_create },
        .{ "create_mirror", lua_window_create_mirror },
        .{ "set_fps",       lua_window_set_fps },
        .{ "get_fps",       lua_window_get_fps },
        .{ "get_time",      lua_window_get_time },
        .{ "quit",          lua_window_quit },
    ]);

    register_module(L, "mouse", .[
        .{ "get_pos",     lua_mouse_get_pos },
        .{ "is_down",     lua_mouse_is_down },
        .{ "is_pressed",  lua_mouse_is_pressed },
        .{ "is_released", lua_mouse_is_released },
        .{ "get_wheel",   lua_mouse_get_wheel },
    ]);

    register_module(L, "key", .[
        .{ "is_down",     lua_key_is_down },
        .{ "is_pressed",  lua_key_is_pressed },
        .{ "is_released", lua_key_is_released },
        .{ "get_text",    lua_key_get_text },
    ]);

    register_module(L, "clipboard", .[
        .{ "get", lua_clipboard_get },
        .{ "set", lua_clipboard_set },
    ]);
}

#import "luajit";
#import "Clipboard";
