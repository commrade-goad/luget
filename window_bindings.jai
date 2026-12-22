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
    lower := to_lower_copy(name,, temp);
    if lower == {
        case "esc";       #through;
        case "escape";    return XK_Escape;
        case "enter";     #through;
        case "return";    return XK_Return;
        case "kp_enter";  #through;
        case "keypadenter"; return XK_KP_Enter;
        case "space";     #through;
        case "spacebar";  return XK_space;
        case "tab";       return XK_Tab;
        case "backtab";   return XK_ISO_Left_Tab;
        case "backspace"; #through;
        case "bksp";      #through;
        case "back";      return XK_BackSpace;
        case "delete";    #through;
        case "del";       return XK_Delete;
        case "insert";    #through;
        case "ins";       return XK_Insert;
        case "left";      #through;
        case "arrowleft"; #through;
        case "leftarrow"; return XK_Left;
        case "right";      #through;
        case "arrowright"; #through;
        case "rightarrow"; return XK_Right;
        case "up";        #through;
        case "arrowup";   #through;
        case "uparrow";   return XK_Up;
        case "down";      #through;
        case "arrowdown"; #through;
        case "downarrow"; return XK_Down;
        case "home";      return XK_Home;
        case "end";       return XK_End;
        case "begin";     return XK_Begin;
        case "pageup";    #through;
        case "page_up";   #through;
        case "pgup";      #through;
        case "prior";     return XK_Page_Up;
        case "pagedown";  #through;
        case "page_down"; #through;
        case "pgdn";      #through;
        case "next";      return XK_Page_Down;
        case "shift";     #through;
        case "lshift";    #through;
        case "shift_l";   return XK_Shift_L;
        case "rshift";    #through;
        case "shift_r";   return XK_Shift_R;
        case "ctrl";      #through;
        case "control";   #through;
        case "lctrl";     #through;
        case "control_l"; return XK_Control_L;
        case "rctrl";     #through;
        case "control_r"; return XK_Control_R;
        case "alt";       #through;
        case "lalt";      #through;
        case "alt_l";     return XK_Alt_L;
        case "ralt";      #through;
        case "alt_r";     return XK_Alt_R;
        case "meta";      #through;
        case "lmeta";     #through;
        case "meta_l";    return XK_Meta_L;
        case "rmeta";     #through;
        case "meta_r";    return XK_Meta_R;
        case "super";     #through;
        case "win";       #through;
        case "windows";   #through;
        case "cmd";       #through;
        case "command";   #through;
        case "lsuper";    #through;
        case "super_l";   return XK_Super_L;
        case "rsuper";    #through;
        case "super_r";   return XK_Super_R;
        case "capslock";  #through;
        case "caps";      return XK_Caps_Lock;
        case "numlock";   return XK_Num_Lock;
        case "scrolllock"; return XK_Scroll_Lock;
        case "pause";     return XK_Pause;
        case "print";     #through;
        case "printscreen"; #through;
        case "sysrq";     return XK_Print;
        case "menu";      return XK_Menu;
        case "0"; return XK_0; case "1"; return XK_1;
        case "2"; return XK_2; case "3"; return XK_3;
        case "4"; return XK_4; case "5"; return XK_5;
        case "6"; return XK_6; case "7"; return XK_7;
        case "8"; return XK_8; case "9"; return XK_9;
        case "f1";  return XK_F1;  case "f2";  return XK_F2;
        case "f3";  return XK_F3;  case "f4";  return XK_F4;
        case "f5";  return XK_F5;  case "f6";  return XK_F6;
        case "f7";  return XK_F7;  case "f8";  return XK_F8;
        case "f9";  return XK_F9;  case "f10"; return XK_F10;
        case "f11"; return XK_F11; case "f12"; return XK_F12;
        case "kp0"; return XK_KP_0; case "kp1"; return XK_KP_1;
        case "kp2"; return XK_KP_2; case "kp3"; return XK_KP_3;
        case "kp4"; return XK_KP_4; case "kp5"; return XK_KP_5;
        case "kp6"; return XK_KP_6; case "kp7"; return XK_KP_7;
        case "kp8"; return XK_KP_8; case "kp9"; return XK_KP_9;
        case "kp_add"; return XK_KP_Add;
        case "kp_subtract"; #through;
        case "kp_sub";      return XK_KP_Subtract;
        case "kp_multiply"; #through;
        case "kp_mul";      return XK_KP_Multiply;
        case "kp_divide";   #through;
        case "kp_div";      return XK_KP_Divide;
        case "kp_decimal";  #through;
        case "kp_period";   return XK_KP_Decimal;
        case "kp_separator"; return XK_KP_Separator;
        case "kp_equal"; return XK_KP_Equal;
        case "f13"; return XK_F13; case "f14"; return XK_F14;
        case "f15"; return XK_F15; case "f16"; return XK_F16;
        case "f17"; return XK_F17; case "f18"; return XK_F18;
        case "f19"; return XK_F19; case "f20"; return XK_F20;
        case "f21"; return XK_F21; case "f22"; return XK_F22;
        case "f23"; return XK_F23; case "f24"; return XK_F24;
    }
    // XLookupKeysym(.., 0) always reports the unshifted keysym, so "A" has to mean `a`.
    if name.count == 1 && name[0] >= #char "A" && name[0] <= #char "Z" return XStringToKeysym(temp_c_string(lower));
    return XStringToKeysym(temp_c_string(name));
}

is_bare_modifier_name :: (name: string) -> bool {
    lower := to_lower_copy(name,, temp);
    return lower == "shift" || lower == "ctrl" || lower == "control" || lower == "alt" ||
           lower == "meta" || lower == "super" || lower == "win" || lower == "windows" ||
           lower == "cmd" || lower == "command";
}

// "shift", "ctrl", "alt", "super" name both keys of the pair.
key_pair_other :: (sym: KeySym) -> KeySym {
    if sym == XK_Shift_L   return XK_Shift_R;
    if sym == XK_Control_L return XK_Control_R;
    if sym == XK_Alt_L     return XK_Alt_R;
    if sym == XK_Meta_L    return XK_Meta_R;
    if sym == XK_Super_L   return XK_Super_R;
    return NoSymbol;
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
    wm_input := true;

    if has_opts {
        title             = opt_table_string(L, opts_idx, "title", "window");
        msaa              = cast(s32) opt_table_int(L, opts_idx, "msaa", 0);
        override_redirect = opt_table_bool(L, opts_idx, "override_redirect", false);
        resizable         = opt_table_bool(L, opts_idx, "resizable", true);
        wm_input          = opt_table_bool(L, opts_idx, "wm_input", true);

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

    type_flags: EWMH_Window_Type;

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
        type_flags = flags;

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
            start_pos := opt_table_int(L, tbl_idx, "start", -1);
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

    // Workspace and WM state, written before the window is mapped so the WM honours it from the start.
    //   desktop = "all" | n   the workspace (0-based); "all" is _NET_WM_DESKTOP = 0xFFFFFFFF
    //   sticky  = true        on every workspace (desktop = "all" plus the sticky state)
    //   state   = { "sticky", "below", "skip_taskbar", "skip_pager", "above", ... }  (replaces the defaults)
    // `desktop` and `dock` windows default to all workspaces, sticky, and hidden from taskbars and pagers;
    // `desktop` windows also stay below.
    {
        states: [..] string;
        states.allocator = temp;
        want_desktop: s64 = -2; // -2: leave it to the WM, -1: all workspaces, n: workspace n

        if (type_flags & .DESKTOP) != 0 || (type_flags & .DOCK) != 0 {
            want_desktop = -1;
            array_add(*states, "sticky");
            array_add(*states, "skip_taskbar");
            array_add(*states, "skip_pager");
            if (type_flags & .DESKTOP) != 0 array_add(*states, "below");
        }

        if has_opts {
            if opt_table_bool(L, opts_idx, "sticky", false) {
                want_desktop = -1;
                already := false;
                for states if it == "sticky" already = true;
                if !already array_add(*states, "sticky");
            }

            push_table_field(L, opts_idx, "desktop");
            dt := Lua.lua_type(L, -1);
            if dt == LUA_T_STRING {
                dname := to_lower_copy(Lua.to_string(L, -1),, temp);
                if dname == "all" || dname == "sticky" then want_desktop = -1;
                else log_error("window.create: desktop must be \"all\" or a workspace number, not '%'\n", dname);
            } else if dt == LUA_T_NUMBER {
                want_desktop = max(cast(s64) Lua.lua_tointeger(L, -1), 0);
            }
            Lua.lua_pop(L, 1);

            push_table_field(L, opts_idx, "state");
            st := Lua.lua_type(L, -1);
            if st == LUA_T_STRING {
                states.count = 0;
                array_add(*states, copy_string(Lua.to_string(L, -1),, temp));
            } else if st == LUA_T_TABLE {
                states.count = 0;
                tbl_idx := Lua.lua_gettop(L);
                i: s32 = 1;
                while true {
                    Lua.lua_rawgeti(L, tbl_idx, i);
                    if Lua.lua_type(L, -1) != LUA_T_STRING { Lua.lua_pop(L, 1); break; }
                    array_add(*states, copy_string(Lua.to_string(L, -1),, temp));
                    Lua.lua_pop(L, 1);
                    i += 1;
                }
            }
            Lua.lua_pop(L, 1);
        }

        if want_desktop == -1 set_window_desktop(win, 0xFFFFFFFF);
        else if want_desktop >= 0 set_window_desktop(win, cast(u32) want_desktop);
        for states set_window_state(win, it, true);
    }

    if !resizable set_window_resizable(win, false);
    if !wm_input set_window_wm_input(win, false);

    // Map only after WM_CLASS, _NET_WM_WINDOW_TYPE, size hints, strut, WM_HINTS and input shape
    // are set so the WM sees them at map time.
    show_window(win);

    return id;
}

// window.create({ x?, y?, w?, h?, title?, msaa?, fps?, override_redirect?, ewmh_type?, wm_class?, strut?, monitor?, fullscreen?, input?, click_through?, resizable?, coords?, wm_input?, desktop?, sticky?, state? }) -> win | nil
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

// win:set_input_rects(rects?) -> bool
// rects is a list of { x, y, w, h } (or { x, y, width, height }) input regions in window
// pixels. Input passes through outside them. nil resets the whole window as interactive;
// an empty table makes the whole window click-through.
lua_win_set_input_rects :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win return 0;

        t := Lua.lua_type(L, 2);
        if t <= 0 { // nil, or no argument at all
            Lua.push_bool(L, set_window_input_enabled(win, true));
            return 1;
        }
        if t != LUA_T_TABLE {
            log_error("win:set_input_rects: expected a table of { x, y, w, h } rects or nil\n");
            Lua.push_bool(L, false);
            return 1;
        }

        rects: [..] Rect;
        rects.allocator = temp;

        add_rect_from_table :: (L: *Lua.lua_State, idx: s32, rects: *[..] Rect) -> bool {
            x := opt_table_int(L, idx, "x", 0);
            y := opt_table_int(L, idx, "y", 0);
            w := opt_table_int(L, idx, "w", 0);
            if w <= 0 w = opt_table_int(L, idx, "width", 0);
            h := opt_table_int(L, idx, "h", 0);
            if h <= 0 h = opt_table_int(L, idx, "height", 0);
            if w <= 0 || h <= 0 return false;
            array_add(rects, Rect.{ cast(s32) x, cast(s32) y, cast(s32) w, cast(s32) h });
            return true;
        }

        // Accept either a single rect table or an array of rect tables.
        w := opt_table_int(L, 2, "w", 0);
        if w <= 0 w = opt_table_int(L, 2, "width", 0);
        h := opt_table_int(L, 2, "h", 0);
        if h <= 0 h = opt_table_int(L, 2, "height", 0);
        if w > 0 && h > 0 {
            add_rect_from_table(L, 2, *rects);
        } else {
            i: s32 = 1;
            while true {
                Lua.lua_rawgeti(L, 2, i);
                if Lua.lua_type(L, -1) != LUA_T_TABLE {
                    Lua.lua_pop(L, 1);
                    break;
                }
                add_rect_from_table(L, Lua.lua_gettop(L), *rects);
                Lua.lua_pop(L, 1);
                i += 1;
            }
        }

        ok := set_window_input_rects(win, rects);
        Lua.push_bool(L, ok);
    }
    return 1;
}

// win:clear_input_rects() -> reset the input shape to the full window
lua_win_clear_input_rects :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, win != null && set_window_input_enabled(win, true));
    }
    return 1;
}

// win:set_cursor(shape?) -- nil resets to the parent/default cursor
lua_win_set_cursor :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win return 0;
        if Lua.lua_type(L, 2) == LUA_T_STRING {
            name := Lua.to_string(L, 2);
            if name.count == 0 {
                clear_window_cursor(win);
            } else {
                set_window_cursor(win, name);
            }
        } else {
            clear_window_cursor(win);
        }
    }
    return 0;
}

// win:set_wm_input(bool) / win:is_wm_input() -- WM_HINTS.input (focusability hint)
lua_win_set_wm_input :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.luaL_checktype(L, 2, LUA_T_BOOLEAN);
        if win set_window_wm_input(win, Lua.to_bool(L, 2));
    }
    return 0;
}

lua_win_is_wm_input :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, win != null && get_window_wm_input(win));
    }
    return 1;
}

// win:set_state(name, enabled?) -- EWMH _NET_WM_STATE add/remove
lua_win_set_state :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win return 0;
        name := Lua.check_string(L, 2);
        enabled := true;
        if Lua.lua_gettop(L) >= 3 && Lua.lua_type(L, 3) != LUA_T_NIL {
            Lua.luaL_checktype(L, 3, LUA_T_BOOLEAN);
            enabled = Lua.to_bool(L, 3);
        }
        set_window_state(win, name, enabled);
    }
    return 0;
}

// win:get_states() -> { "above", "maximized_vert", ... }
lua_win_get_states :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.lua_createtable(L, 4, 0);
        if !win || !win.display || !win.window return 1;

        atom := XInternAtom(win.display, "_NET_WM_STATE", 0);
        data, actual_type, format, count, ok := read_x_property(win.display, win.window, atom);
        if !ok return 1;
        defer XFree(data);
        if actual_type != XA_ATOM || format != 32 {
            return 1;
        }

        values := cast(*s64) data;
        for i: 0..cast(s64) count - 1 {
            state_atom := cast(Atom) x_prop_u64(values[i]);
            if state_atom == 0 continue;
            name_ptr := XGetAtomName(win.display, state_atom);
            if !name_ptr continue;
            raw := copy_string(to_string(name_ptr),, temp);
            XFree(name_ptr);
            lower := to_lower_copy(raw,, temp);
            if begins_with(lower, "_net_wm_state_") {
                lower = slice(lower, 14, lower.count - 14);
            }
            Lua.lua_pushlstring(L, lower.data, cast(u64) lower.count);
            Lua.lua_rawseti(L, -2, cast(s32) (i + 1));
        }
    }
    return 1;
}

// win:set_desktop(n | "all")
lua_win_set_desktop :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win return 0;

        desktop: u32;
        if Lua.lua_type(L, 2) == LUA_T_STRING {
            name := to_lower_copy(Lua.to_string(L, 2),, temp);
            if name == "all" || name == "any" || name == "sticky" {
                desktop = 0xFFFFFFFF;
            } else {
                log_error("win:set_desktop: expected a desktop index or 'all', got '%'\n", name);
                return 0;
            }
        } else {
            n := Lua.luaL_checkinteger(L, 2);
            if n < 0 || n > 0xFFFFFFFE {
                log_error("win:set_desktop: desktop index out of range: %\n", n);
                return 0;
            }
            desktop = cast(u32) n;
        }
        set_window_desktop(win, desktop);
    }
    return 0;
}

// win:get_desktop() -> index | "all" | nil
lua_win_get_desktop :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win {
            Lua.lua_pushnil(L);
            return 1;
        }
        desktop, ok := get_x_window_desktop(win.display, win.window);
        if !ok {
            Lua.lua_pushnil(L);
        } else if desktop == 0xFFFFFFFF {
            Lua.lua_pushlstring(L, "all", 3);
        } else {
            Lua.lua_pushinteger(L, cast(s64) desktop);
        }
    }
    return 1;
}

// win:raise() / win:lower() / win:focus()
lua_win_raise :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); if win raise_window(win); } return 0; }
lua_win_lower :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); if win lower_window(win); } return 0; }
lua_win_focus :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); if win focus_window(win); } return 0; }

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
        start_pos := cast(s64) Lua.luaL_optinteger(L, 4, -1);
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

push_key_flag :: (L: *Lua.lua_State, win: *CWindow, arg_idx: s32, kind: enum { DOWN; PRESSED; RELEASED; REPEATED; }) -> s32 {
    sym := parse_keysym(Lua.check_string(L, arg_idx));
    val := false;
    if win && sym != NoSymbol {
        other := key_pair_other(sym);
        // Bare "shift" etc. is the left key in parse_keysym; accept the right one as well.
        name_is_bare := other != NoSymbol && is_bare_modifier_name(Lua.check_string(L, arg_idx));
        for candidate: KeySym.[sym, ifx name_is_bare then other else NoSymbol] {
            if candidate == NoSymbol continue;
            if kind == {
                case .DOWN;     val ||= array_find(win.keys_down, candidate);
                case .PRESSED;  val ||= array_find(win.keys_pressed, candidate);
                case .RELEASED; val ||= array_find(win.keys_released, candidate);
                case .REPEATED; val ||= array_find(win.keys_repeat, candidate);
            }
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
lua_win_is_key_repeated   :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return push_key_flag(L, win, 2, .REPEATED); } }
lua_win_get_text          :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return push_text_input(L, win); } }
lua_win_is_hovered        :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); Lua.push_bool(L, win != null && win.hovered); return 1; } }

// win:has_mod("shift", "ctrl", ...) -> true when all named modifiers are currently held
lua_win_has_mod :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        argc := Lua.lua_gettop(L);
        if argc < 2 {
            Lua.push_bool(L, false);
            return 1;
        }

        required: u32 = 0;
        for i: 2..argc {
            name := Lua.check_string(L, i);
            mask, ok := modifier_mask_for_name(name);
            if !ok {
                log_error("win:has_mod: unknown modifier '%'\n", name);
                Lua.push_bool(L, false);
                return 1;
            }
            required |= mask;
        }
        held := ifx win then window_modifier_mask(win) else cast(u32) 0;
        Lua.push_bool(L, required != 0 && (held & required) == required);
    }
    return 1;
}

// Convenience globals mouse.* / key.* (read from the focused window, else active window)
lua_mouse_get_pos     :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_mouse_pos(L, window_get_focused_or_active()); } }
lua_mouse_get_global_pos :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        x, y := get_pointer_global_pos(ensure_x_display());
        Lua.lua_pushinteger(L, x);
        Lua.lua_pushinteger(L, y);
    }
    return 2;
}
lua_mouse_is_down     :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_mouse_flag(L, window_get_focused_or_active(), 1, .DOWN); } }
lua_mouse_is_pressed  :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_mouse_flag(L, window_get_focused_or_active(), 1, .PRESSED); } }
lua_mouse_is_released :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_mouse_flag(L, window_get_focused_or_active(), 1, .RELEASED); } }
lua_mouse_get_wheel   :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win := window_get_focused_or_active(); Lua.lua_pushinteger(L, ifx win then win.wheel_delta else 0); return 1; } }
lua_key_is_down       :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_key_flag(L, window_get_focused_or_active(), 1, .DOWN); } }
lua_key_is_pressed    :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_key_flag(L, window_get_focused_or_active(), 1, .PRESSED); } }
lua_key_is_released   :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_key_flag(L, window_get_focused_or_active(), 1, .RELEASED); } }
lua_key_is_repeated   :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_key_flag(L, window_get_focused_or_active(), 1, .REPEATED); } }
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
        .{ "set_input_rects",     lua_win_set_input_rects },
        .{ "clear_input_rects",   lua_win_clear_input_rects },
        .{ "set_click_through",   lua_win_set_click_through },
        .{ "is_input_enabled",    lua_win_is_input_enabled },
        .{ "set_cursor",          lua_win_set_cursor },
        .{ "set_wm_input",        lua_win_set_wm_input },
        .{ "set_focusable",       lua_win_set_wm_input },
        .{ "is_wm_input",         lua_win_is_wm_input },
        .{ "is_focusable",        lua_win_is_wm_input },
        .{ "set_state",           lua_win_set_state },
        .{ "get_states",          lua_win_get_states },
        .{ "set_desktop",         lua_win_set_desktop },
        .{ "get_desktop",         lua_win_get_desktop },
        .{ "raise",               lua_win_raise },
        .{ "lower",               lua_win_lower },
        .{ "focus",               lua_win_focus },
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
        .{ "is_hovered",          lua_win_is_hovered },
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
        .{ "is_key_repeated",     lua_win_is_key_repeated },
        .{ "has_mod",             lua_win_has_mod },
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
        .{ "get_pos",        lua_mouse_get_pos },
        .{ "get_global_pos", lua_mouse_get_global_pos },
        .{ "is_down",        lua_mouse_is_down },
        .{ "is_pressed",     lua_mouse_is_pressed },
        .{ "is_released",    lua_mouse_is_released },
        .{ "get_wheel",      lua_mouse_get_wheel },
    ]);

    register_module(L, "key", .[
        .{ "is_down",     lua_key_is_down },
        .{ "is_pressed",  lua_key_is_pressed },
        .{ "is_released", lua_key_is_released },
        .{ "is_repeated", lua_key_is_repeated },
        .{ "get_text",    lua_key_get_text },
    ]);

    register_module(L, "clipboard", .[
        .{ "get", lua_clipboard_get },
        .{ "set", lua_clipboard_set },
    ]);

    workspace_bindings_register(L);
}

#import "luajit";
#import "Clipboard";
