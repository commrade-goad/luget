// luget: desktop widgets on wlr-layer-shell, scripted in Lua.
//
//   luget script.lua    run a script, reloading it when it changes
//   luget --globals     print what the compositor offers

main :: () {
    args := get_command_line_arguments();
    if args.count < 2 {
        print("Usage: % <script.lua>\n", args[0]);
        return;
    }

    input_init();
    signal(SIGPIPE, SIG_IGN);  // A paste target that goes away must not end us.
    // Subpixel text needs an opaque background, which widgets often do not have.
    Simp.set_anti_aliasing(.normal);
    if !app_connect()  exit(1);
    if args[1] == "--globals" {
        for app.globals  print("%\n", it);
        return;
    }

    script: Script;
    script.path = args[1];
    {
        slash := find_index_from_right(script.path, #char "/");
        directory := ifx slash > 0 then slice(script.path, 0, slash) else ifx slash == 0 then "/" else ".";
        real := realpath(temp_c_string(directory), null);
        if real {
            g_script_dir = copy_string(to_string(real));
        } else {
            g_script_dir = copy_string(directory);
        }
    }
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
    loop_bindings_register(L);
    jobs_bindings_register(L);
    set_package_path(L);
    install_require_wrapper(L);
    install_embedded_libs(L);
    watch_init();

    if script_load(L, *script) {
        script_call(L, *script, "init");
        script.initialized = true;
    }
    watch_script(*script);

    last_update   := seconds_since_init();
    next_frame    := last_update;
    last_poll     := last_update;
    fallback_poll := !watch_available(); // no inotify: look at the files every so often
    connection_lost := false;

    while !g_app_quit {
        now := seconds_since_init();
        if !loop_wait(loop_timeout(now, next_frame, fallback_poll)) {
            log_error("Lost the connection to the compositor.\n");
            connection_lost = true;
            break;
        }
        now = seconds_since_init();
        reset_temporary_storage();

        input_pump_repeat(now);
        windows_reap();
        workspace_poll(L);
        idle_dispatch(L);

        if jobs_pump(now) g_redraw = true; // a command finished (and its callback ran)
        fd_watches_pump();                 // descriptors scripts asked to be woken for

        files_changed := watch_changed();
        if !files_changed && fallback_poll && now - last_poll >= RELOAD_POLL_SECONDS files_changed = true;
        if files_changed {
            last_poll = now;
            shaders_poll_reload();
            if script_changed(L, *script) {
                if script_load(L, *script) {
                    if !script.initialized {
                        script_call(L, *script, "init");
                        script.initialized = true;
                    } else {
                        script_call(L, *script, "on_reload");
                    }
                    log("Reloaded %\n", script.path);
                }
                watch_script(*script);
            }
            g_redraw = true;
        }

        if g_monitors_changed {
            g_monitors_changed = false;
            ok, err := Lua.do_string(L, "if on_monitors_changed then on_monitors_changed(monitor.get_all()) end", "@monitors");
            if !ok log_error("on_monitors_changed: %\n", err);
            g_redraw = true;
        }

        if g_wake_at >= 0 && now >= g_wake_at { g_wake_at = -1; g_redraw = true; }

        if g_error_text.count && !g_ever_had_window && !g_error_window_id error_window_create(L);
        if g_ever_had_window && !window_any_open() break;

        interval := loop_interval();
        frame_due := now >= next_frame && (g_animating || g_redraw) && windows_can_draw();

        // update() runs once per frame when animating, and on every wake-up when idle.
        updated := false;
        if frame_due || !g_animating {
            dt := now - last_update;
            last_update = now;
            script_call(L, *script, "update", dt);
            updated = true;
        }

        // An update() that asked for a frame after a click or key press gets it now, even before next_frame:
        // render() has to see the edge flags that update() saw, and they are cleared after this iteration.
        if updated && !frame_due && g_redraw && windows_have_input_edges() && windows_can_draw() frame_due = true;

        if frame_due {
            g_redraw = false;
            g_call_failed = false;
            if !script_call(L, *script, "render") script_call(L, *script, "draw");
            if g_call_failed error_finish_frame();
            else graphics_end_frame();
            if g_error_window_id error_window_draw();
            next_frame = max(next_frame + interval, now);
            if next_frame > now + interval next_frame = now + interval;
        }

        // Input edge flags stay valid through render() of the frame that consumed them.
        if updated for g_windows if it clear_input_edges(*it.input);
    }

    script_call(L, *script, "shutdown");
    jobs_shutdown();
    graphics_shutdown();
    windows_destroy_all();
    wl_display_flush(app.display);
    for r: g_required_files {
        free(r.name);
        free(r.path);
    }
    array_reset(*g_required_files);
    if connection_lost exit(1);
}

windows_have_input_edges :: () -> bool {
    for g_windows  if it && has_input_edges(it.input)  return true;
    return false;
}

#import "Basic";
#import "File";
#import "File_Utilities";
#import "Hash_Table";
#import "Math";
#import "String";
#import "POSIX";
Posix :: #import "POSIX";
Lua :: #import "luajit";
Simp :: #import "Simp";
LD :: #import "Linux_Display";
#import "Wayland";
#import "Xkbcommon";

#load "wayland_app.jai";
#load "surface.jai";
#load "input.jai";
#load "clipboard.jai";
#load "window.jai";
#load "workspace.jai";
#load "idle.jai";
#load "session.jai";
#load "graphics.jai";
#load "font.jai";
#load "image.jai";
#load "loop.jai";
#load "jobs.jai";
#load "errors.jai";
#load "stdlib.jai";
#load "script.jai";
