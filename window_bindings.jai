g_win: CWindow;
g_win_open := false;

// Lua: window_create(width, height, title, fps?) -> bool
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

// Lua: window_should_close() -> bool
lua_window_should_close :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        Lua.push_bool(L, !g_win_open || g_win.quit);
    }
    return 1;
}

// Lua: window_update()
lua_window_update :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        if g_win_open update(*g_win);
        reset_temporary_storage();
    }
    return 0;
}

// Lua: window_begin_drawing(r?, g?, b?, a?)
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

// Lua: window_end_drawing()
lua_window_end_drawing :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        if g_win_open end_drawing(*g_win);
    }
    return 0;
}

// Lua: window_destroy()
lua_window_destroy :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        if g_win_open {
            destroy_cwindow(*g_win);
            g_win_open = false;
        }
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

// Lua: window_set_ewmh_type("dock") or window_set_ewmh_type("dock", "desktop", ...)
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

        if flags != 0 {
            set_ewmh_window_type(*g_win, flags);
        }
    }
    return 0;
}

// Lua: window_set_fps(fps)
lua_window_set_fps :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        if g_win_open {
            g_win.fps = cast(s64) Lua.luaL_checkinteger(L, 1);
        }
    }
    return 0;
}

// Lua: window_get_fps(fps)
lua_window_get_fps :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        if g_win_open {
            Lua.lua_pushinteger(L, g_win.fps);
        } else {
            Lua.lua_pushinteger(L, 0);
        }
    }
    return 1;
}

// Lua: local w, h = window_get_size()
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

// Lua: window_set_size(w, h)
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

window_bindings_register :: (L: *lua_State) {
    Lua.register(L, "window_create",       lua_window_create);
    Lua.register(L, "window_should_close", lua_window_should_close);
    Lua.register(L, "window_update",       lua_window_update);
    Lua.register(L, "window_begin_drawing",lua_window_begin_drawing);
    Lua.register(L, "window_end_drawing",  lua_window_end_drawing);
    Lua.register(L, "window_destroy",      lua_window_destroy);
    Lua.register(L, "window_set_ewmh_type",lua_window_set_ewmh_type);
    Lua.register(L, "window_set_fps"      ,lua_window_get_fps);
    Lua.register(L, "window_get_fps"      ,lua_window_set_fps);
    Lua.register(L, "window_get_size"     ,lua_window_get_size);
    Lua.register(L, "window_set_size"     ,lua_window_set_size);

}

#import "luajit";
