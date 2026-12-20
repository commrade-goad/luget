// Jai owns the window and the main loop. The Lua script only provides callbacks:
//
//   init()       once, after the first successful load
//   on_reload()  after every successful hot reload (optional)
//   update(dt)   every frame, dt in seconds
//   draw()       every frame, between begin_drawing/end_drawing (use window.clear(r,g,b,a))
//   shutdown()   once, when the window closes (optional)
//
// The script file is polled for changes. On change it is re-run in the same Lua state, so keep
// persistent data in globals guarded with `state = state or {}`. A script that fails to compile or
// run is reported once and the previous callbacks keep running until the next save.

WINDOW_WIDTH  :: 800;
WINDOW_HEIGHT :: 600;
WINDOW_TITLE  :: "animation-engine";
RELOAD_POLL_SECONDS :: 0.1;

Script :: struct {
    path:        string;
    modtime:     Apollo_Time;
    initialized: bool;
    error_shown: bool; // avoid spamming the same callback error every frame
}

script_report_error :: (script: *Script, where: string, err: string) {
    if script.error_shown return;
    script.error_shown = true;
    log_error("Lua error in %: %\n", where, err);
}

// (Re)runs the script file. Returns false and leaves the old callbacks untouched if it does not compile.
script_load :: (L: *Lua.lua_State, script: *Script) -> bool {
    ok, err := Lua.do_file(L, script.path);
    Lua.lua_settop(L, 0);
    if !ok {
        script.error_shown = false;
        script_report_error(script, script.path, err);
        return false;
    }
    script.error_shown = false;
    return true;
}

// Calls a global Lua function with an optional number argument. A missing function is not an error.
script_call :: (L: *Lua.lua_State, script: *Script, name: string, dt: float64 = -1.0) {
    Lua.lua_getglobal(L, name);
    if !Lua.lua_isfunction(L, -1) {
        Lua.lua_pop(L, 1);
        return;
    }

    nargs: s32 = 0;
    if dt >= 0 {
        Lua.lua_pushnumber(L, dt);
        nargs = 1;
    }

    if Lua.lua_pcall(L, nargs, 0, 0) != Lua.LUA_OK {
        err := Lua.to_string(L, -1);
        Lua.lua_pop(L, 1);
        script_report_error(script, name, err);
    }
}

// True once per modification of the script file.
script_changed :: (script: *Script) -> bool {
    modtime, exists := file_modtime(script.path);
    if !exists return false;
    if compare_apollo_times(modtime, script.modtime) == 0 return false;
    script.modtime = modtime;
    return true;
}

main :: () {
    args := get_command_line_arguments();
    if args.count < 2 {
        print("Usage: % <script.lua>\n", args[0]);
        return;
    }

    script: Script;
    script.path = args[1];
    script.modtime, _ = file_modtime(script.path);

    L := Lua.luaL_newstate();
    if !L {
        log_error("Failed to create Lua state.\n");
        return;
    }
    defer Lua.lua_close(L);

    Lua.luaL_openlibs(L);
    window_bindings_register(L);

    win, ok := create_cwindow(WINDOW_WIDTH, WINDOW_HEIGHT, WINDOW_TITLE);
    if !ok {
        log_error("Failed to create window.\n");
        return;
    }
    g_win      = win;
    g_win_open = true;
    defer {
        g_win_open = false;
        destroy_cwindow(*g_win);
    }
    Simp.set_render_target(g_win.window, .LEFT_HANDED);

    // First load. If it fails we keep the window open and wait for the script to be fixed.
    if script_load(L, *script) {
        script_call(L, *script, "init");
        script.initialized = true;
    }

    last_frame := seconds_since_init();
    last_poll  := last_frame;

    while !g_win.quit {
        update(*g_win);
        reset_temporary_storage();

        now := seconds_since_init();
        dt  := now - last_frame;
        last_frame = now;

        if now - last_poll >= RELOAD_POLL_SECONDS {
            last_poll = now;
            if script_changed(*script) {
                if script_load(L, *script) {
                    if !script.initialized {
                        script_call(L, *script, "init");
                        script.initialized = true;
                    } else {
                        script_call(L, *script, "on_reload");
                    }
                    log("Reloaded %\n", script.path);
                }
            }
        }

        script_call(L, *script, "update", dt);

        begin_drawing(*g_win);
        script_call(L, *script, "draw");
        end_drawing(*g_win); // swaps buffers and sleeps to hit the target fps
    }

    script_call(L, *script, "shutdown");
}

#import "Basic";
#import "File_Utilities";
Lua :: #import "luajit";
#load "window.jai";
#load "lua_bindings.jai";
