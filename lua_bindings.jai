g_win: CWindow;
g_win_open := false;

// --- Small Lua table registration helper ---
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

// ============================================================
// window.*
// ============================================================

// window.create(width, height, title, fps?) -> bool
lua_window_create :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        w     := cast(int) Lua.luaL_checkinteger(L, 1);
        h     := cast(int) Lua.luaL_checkinteger(L, 2);
        title := Lua.check_string(L, 3);
        fps   := cast(s64) Lua.luaL_optinteger(L, 4, DEFAULT_TARGET_FPS);

        win, ok := create_cwindow(w, h, title, fps = fps);
        if ok {
            g_win = win;
            g_win_open = true;
            Simp.set_render_target(g_win.window, .LEFT_HANDED);
        }
        Lua.push_bool(L, ok);
    }
    return 1;
}

// window.destroy()
lua_window_destroy :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        if g_win_open {
            destroy_cwindow(*g_win);
            g_win_open = false;
        }
    }
    return 0;
}

// window.close()
lua_window_close :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        if g_win_open g_win.quit = true;
    }
    return 0;
}

// window.should_close() -> bool
lua_window_should_close :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        Lua.push_bool(L, !g_win_open || g_win.quit);
    }
    return 1;
}

// window.update()
lua_window_update :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        if g_win_open update(*g_win);
        reset_temporary_storage();
    }
    return 0;
}

// window.begin_drawing(r?, g?, b?, a?)
lua_window_begin_drawing :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        if g_win_open {
            r := cast(float) Lua.luaL_optnumber(L, 1, 0.0);
            g := cast(float) Lua.luaL_optnumber(L, 2, 0.0);
            b := cast(float) Lua.luaL_optnumber(L, 3, 0.0);
            a := cast(float) Lua.luaL_optnumber(L, 4, 0.0);
            begin_drawing(*g_win, r, g, b, a);
        }
    }
    return 0;
}

// window.end_drawing()
lua_window_end_drawing :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        if g_win_open end_drawing(*g_win);
    }
    return 0;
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

// window.set_ewmh_type("dock", ...)
lua_window_set_ewmh_type :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        if !g_win_open return 0;

        flags: EWMH_Window_Type;
        argc := Lua.lua_gettop(L);

        for i: 1..argc {
            name := Lua.check_string(L, i);
            flag, ok := parse_ewmh_type(name);
            if ok {
                flags |= flag;
            } else {
                log_error("Unknown EWMH window type: '%'\n", name);
            }
        }

        if flags != 0 set_ewmh_window_type(*g_win, flags);
    }
    return 0;
}

// window.set_fps(fps)
lua_window_set_fps :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        if g_win_open g_win.fps = cast(s64) Lua.luaL_checkinteger(L, 1);
    }
    return 0;
}

// window.get_fps() -> int
lua_window_get_fps :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        Lua.lua_pushinteger(L, ifx g_win_open then g_win.fps else 0);
    }
    return 1;
}

// window.set_size(w, h)
lua_window_set_size :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        if g_win_open {
            w := cast(s64) Lua.luaL_checkinteger(L, 1);
            h := cast(s64) Lua.luaL_checkinteger(L, 2);
            set_window_size(*g_win, w, h);
        }
    }
    return 0;
}

// window.get_size() -> w, h
lua_window_get_size :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        if g_win_open {
            Lua.lua_pushinteger(L, g_win.width);
            Lua.lua_pushinteger(L, g_win.height);
        } else {
            Lua.lua_pushinteger(L, 0);
            Lua.lua_pushinteger(L, 0);
        }
    }
    return 2;
}

// window.is_covered() -> bool
lua_window_is_covered :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        Lua.push_bool(L, g_win_open && is_window_covered(*g_win));
    }
    return 1;
}

// window.get_occluding_rects() -> { { x, y, w, h }, ... }
lua_window_get_occluding_rects :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        if !g_win_open {
            Lua.lua_newtable(L);
            return 1;
        }

        rects := get_occluding_rects(*g_win);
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
// mouse.*
// ============================================================

parse_mouse_button :: (name: string) -> Mouse_Button, bool {
    if name == {
        case "left";   return .LEFT,   true;
        case "middle"; return .MIDDLE, true;
        case "right";  return .RIGHT,  true;
    }
    return .LEFT, false;
}

// mouse.get_pos() -> x, y
lua_mouse_get_pos :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        if g_win_open {
            Lua.lua_pushinteger(L, g_win.mouse_x);
            Lua.lua_pushinteger(L, g_win.mouse_y);
        } else {
            Lua.lua_pushinteger(L, 0);
            Lua.lua_pushinteger(L, 0);
        }
    }
    return 2;
}

// mouse.is_down(btn?) -> bool  (default "left")
lua_mouse_is_down :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        btn, ok := parse_mouse_button(Lua.opt_string(L, 1, "left"));
        Lua.push_bool(L, g_win_open && ok && g_win.mouse_down[btn]);
    }
    return 1;
}

// mouse.is_pressed(btn?) -> bool  (default "left")
lua_mouse_is_pressed :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        btn, ok := parse_mouse_button(Lua.opt_string(L, 1, "left"));
        Lua.push_bool(L, g_win_open && ok && g_win.mouse_pressed[btn]);
    }
    return 1;
}

// mouse.is_released(btn?) -> bool  (default "left")
lua_mouse_is_released :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        btn, ok := parse_mouse_button(Lua.opt_string(L, 1, "left"));
        Lua.push_bool(L, g_win_open && ok && g_win.mouse_released[btn]);
    }
    return 1;
}

// mouse.get_wheel() -> int
lua_mouse_get_wheel :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        Lua.lua_pushinteger(L, ifx g_win_open then g_win.wheel_delta else 0);
    }
    return 1;
}

// ============================================================
// key.*
// ============================================================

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

// key.is_down(name) -> bool
lua_key_is_down :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        sym := parse_keysym(Lua.check_string(L, 1));
        Lua.push_bool(L, g_win_open && sym != NoSymbol && array_find(g_win.keys_down, sym));
    }
    return 1;
}

// key.is_pressed(name) -> bool
lua_key_is_pressed :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        sym := parse_keysym(Lua.check_string(L, 1));
        Lua.push_bool(L, g_win_open && sym != NoSymbol && array_find(g_win.keys_pressed, sym));
    }
    return 1;
}

// key.is_released(name) -> bool
lua_key_is_released :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        sym := parse_keysym(Lua.check_string(L, 1));
        Lua.push_bool(L, g_win_open && sym != NoSymbol && array_find(g_win.keys_released, sym));
    }
    return 1;
}

// key.get_text() -> string (characters typed this frame, or "")
lua_key_get_text :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        if !g_win_open || g_win.text_input.count == 0 {
            Lua.lua_pushlstring(L, "", 0);
            return 1;
        }
        Lua.lua_pushlstring(L, g_win.text_input.data, cast(u64) g_win.text_input.count);
    }
    return 1;
}

// ============================================================
// clipboard.*
// ============================================================

// clipboard.get() -> string
lua_clipboard_get :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        if !g_win_open {
            Lua.lua_pushlstring(L, "", 0);
            return 1;
        }
        text := os_clipboard_get_text();
        defer free(text);
        Lua.lua_pushlstring(L, text.data, cast(u64) text.count);
    }
    return 1;
}

// clipboard.set(text)
lua_clipboard_set :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        if g_win_open {
            text := Lua.check_string(L, 1);
            os_clipboard_set_text(text);
        }
    }
    return 0;
}

// ============================================================
// Registration
// ============================================================

window_bindings_register :: (L: *Lua.lua_State) {
    register_module(L, "window", .[
            .{ "create",              lua_window_create },
            .{ "destroy",             lua_window_destroy },
            .{ "close",               lua_window_close },
            .{ "should_close",        lua_window_should_close },
            .{ "update",              lua_window_update },
            .{ "begin_drawing",       lua_window_begin_drawing },
            .{ "end_drawing",         lua_window_end_drawing },
            .{ "set_ewmh_type",       lua_window_set_ewmh_type },
            .{ "set_fps",             lua_window_set_fps },
            .{ "get_fps",             lua_window_get_fps },
            .{ "set_size",            lua_window_set_size },
            .{ "get_size",            lua_window_get_size },
            .{ "is_covered",          lua_window_is_covered },
            .{ "get_occluding_rects", lua_window_get_occluding_rects },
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
