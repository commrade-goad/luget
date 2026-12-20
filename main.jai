main :: () {
    args := get_command_line_arguments();
    if args.count < 2 {
        print("Usage: % <script.lua>\n", args[0]);
        return;
    }
    script_path := args[1];

    L := Lua.luaL_newstate();
    if !L {
        log_error("Failed to create Lua state.\n");
        return;
    }
    defer Lua.lua_close(L);

    Lua.luaL_openlibs(L);
    window_bindings_register(L);

    ok, err := Lua.do_file(L, script_path);
    if !ok {
        log_error("Lua error: %\n", err);
    }

    /*
    win, ok := create_cwindow(800, 600, "simp");
    if !ok {
        log_error("Failed to create window.\n");
        return;
    }
    defer destroy_cwindow(*win);

    set_wm_class(*win, "simp", "SimpApp");
    set_ewmh_window_type(*win, .NORMAL);

    Simp.set_render_target(win.window, .LEFT_HANDED);

    while !win.quit {
        update(*win);
        draw(*win);
        reset_temporary_storage();
    }
    */
}

#import "Basic";
Lua :: #import "luajit";
#load "window.jai";
#load "window_bindings.jai";
