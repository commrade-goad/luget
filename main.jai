RELOAD_POLL_SECONDS :: 0.1;

Script :: struct {
    path:        string;
    modtime:     Apollo_Time;
    initialized: bool;
    error_shown: bool;
}

script_report_error :: (script: *Script, where: string, err: string) {
    if script.error_shown return;
    script.error_shown = true;
    log_error("Lua error in %: %\n", where, err);
}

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

script_call :: (L: *Lua.lua_State, script: *Script, name: string, dt: float64 = -1.0) -> bool {
    Lua.lua_getglobal(L, name);
    if !Lua.lua_isfunction(L, -1) {
        Lua.lua_pop(L, 1);
        return false;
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
    return true;
}

script_changed :: (script: *Script) -> bool {
    modtime, size, exists := file_modtime_and_size(script.path);
    // Ignore the brief empty/truncated state some editors produce while saving.
    if !exists || size == 0 return false;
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
    graphics_bindings_register(L);

    // First load. If it fails we stay alive polling for fixes.
    if script_load(L, *script) {
        script_call(L, *script, "init");
        script.initialized = true;
    }

    live_windows: [..] *CWindow;
    defer array_reset(*live_windows);

    last_frame := seconds_since_init();
    last_poll  := last_frame;

    while !g_app_quit {
        frame_start := seconds_since_init();
        dt := frame_start - last_frame;
        last_frame = frame_start;

        array_reset_keeping_memory(*live_windows);
        window_collect_live(*live_windows);
        if live_windows.count > 0 {
            poll_events(live_windows);
        }
        reset_temporary_storage();

        if frame_start - last_poll >= RELOAD_POLL_SECONDS {
            last_poll = frame_start;
            if window_has_active() shaders_poll_reload();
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

        // Exit once the script has opened at least one window and all of them have closed.
        if g_ever_had_window && !window_any_open() break;

        if window_any_open() {
            if !script_call(L, *script, "render") script_call(L, *script, "draw");
            graphics_end_frame();
        }

        // Sleep once per frame for all windows combined.
        if g_target_fps > 0 {
            frame_time := seconds_since_init() - frame_start;
            remaining  := (1.0 / cast(float64) g_target_fps) - frame_time;
            if remaining > 0 {
                sleep_milliseconds(cast(s32) (remaining * 1000.0));
            }
        } else if !window_any_open() {
            sleep_milliseconds(16);
        }
    }

    script_call(L, *script, "shutdown");
    graphics_shutdown();
    windows_destroy_all();
}

#import "Basic";
#import "File_Utilities";
Lua :: #import "luajit";
#load "window.jai";
#load "window_bindings.jai";
#load "graphics_bindings.jai";

