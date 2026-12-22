RELOAD_POLL_SECONDS :: 0.1;

Script :: struct {
    path:        string;
    modtime:     Apollo_Time;
    initialized: bool;
    error_shown: bool;
}

Required_File :: struct {
    name:    string;
    path:    string;
    modtime: Apollo_Time;
    seen:    bool;
}

g_required_files: [..] Required_File;

REQUIRE_WRAPPER_LUA :: #string LUA
-- ffi.cdef: a hot reload runs a module again, and declaring the same C types a second time is an
-- error ("attempt to redefine"). The C type namespace belongs to the Lua state and survives the
-- reload, so a declaration that was already made, word for word, is skipped.
do
    local ffi = require("ffi")
    local real_cdef = ffi.cdef
    local declared = {}
    ffi.cdef = function(def, ...)
        if select("#", ...) == 0 and type(def) == "string" then
            if declared[def] then return end
            local ok, err = pcall(real_cdef, def)
            if not ok then
                if tostring(err):find("redefine", 1, true) then
                    err = tostring(err) .. "\n(an ffi.cdef changed after it was declared; hot reload cannot redeclare C types, restart the program)"
                end
                error(err, 2)
            end
            declared[def] = true
            return
        end
        return real_cdef(def, ...)
    end
end

-- require: remembers which module requires which, so that when a file changes only that module
-- and the modules that (directly or not) require it are loaded again. Modules the edited file
-- has nothing to do with keep their state and are not run twice.
local __orig_require = require
local __loading = {}      -- names of the modules being loaded right now (innermost last)
local __dependents = {}   -- __dependents[name][parent] = true: parent required name

function __require_invalidate(name, seen)
    seen = seen or {}
    if seen[name] then return end
    seen[name] = true
    package.loaded[name] = nil
    local parents = __dependents[name]
    if parents then
        for parent in pairs(parents) do __require_invalidate(parent, seen) end
    end
end

function require(name)
    local parent = __loading[#__loading]
    if parent and type(name) == "string" then
        local parents = __dependents[name]
        if not parents then parents = {}; __dependents[name] = parents end
        parents[parent] = true
    end

    local path = nil
    if type(name) == "string" and package.preload[name] == nil and package.searchpath then
        path = package.searchpath(name, package.path)
    end
    local loaded_before = package.loaded[name] ~= nil

    __loading[#__loading + 1] = name
    local ok, result = pcall(__orig_require, name)
    __loading[#__loading] = nil
    if not ok then error(result, 0) end

    if path ~= nil then
        __require_loaded(name, path, loaded_before)
    end
    return result
end
LUA;

// Called by the Lua require wrapper after a module loads. Tracks the backing file
// so edits to required files can trigger a hot reload too.
lua_require_loaded :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        name := Lua.check_string(L, 1);
        path := Lua.check_string(L, 2);
        loaded_before := Lua.to_bool(L, 3);

        for *r: g_required_files {
            if r.name == name {
                r.seen = true;
                if r.path != path {
                    free(r.path);
                    r.path = copy_string(path);
                }
                if !loaded_before {
                    modtime, size, exists := file_modtime_and_size(r.path);
                    if exists && size > 0 r.modtime = modtime;
                }
                return 0;
            }
        }

        r: Required_File;
        r.name = copy_string(name);
        r.path = copy_string(path);
        r.seen = true;
        modtime, size, exists := file_modtime_and_size(r.path);
        if exists && size > 0 r.modtime = modtime;
        array_add(*g_required_files, r);
    }
    return 0;
}

install_require_wrapper :: (L: *Lua.lua_State) {
    Lua.lua_pushcclosure(L, lua_require_loaded, 0);
    Lua.lua_setglobal(L, "__require_loaded");
    ok, err := Lua.do_string(L, REQUIRE_WRAPPER_LUA, "@require_wrapper.lua");
    if !ok log_error("Failed to install require wrapper: %\n", err);
}

// True while package.loaded still holds the module.
lua_module_loaded :: (L: *Lua.lua_State, name: string) -> bool {
    loaded := false;
    Lua.lua_getglobal(L, "package");
    if Lua.lua_type(L, -1) == LUA_T_TABLE {
        push_table_field(L, -1, "loaded");
        if Lua.lua_type(L, -1) == LUA_T_TABLE {
            push_table_field(L, -1, name);
            loaded = Lua.lua_type(L, -1) != LUA_T_NIL;
            Lua.lua_pop(L, 1);
        }
        Lua.lua_pop(L, 1);
    }
    Lua.lua_pop(L, 1);
    return loaded;
}

// Forgets the module and every module that requires it (see __require_invalidate above), so the
// next require runs them again. Nothing else is touched.
invalidate_lua_module :: (L: *Lua.lua_State, name: string) {
    Lua.lua_getglobal(L, "__require_invalidate");
    if !Lua.lua_isfunction(L, -1) {
        Lua.lua_pop(L, 1);
        return;
    }
    Lua.lua_pushlstring(L, name.data, cast(u64) name.count);
    if Lua.lua_pcall(L, 1, 0, 0) != Lua.LUA_OK {
        log_error("require: %\n", Lua.to_string(L, -1));
        Lua.lua_pop(L, 1);
    }
}

script_report_error :: (script: *Script, where: string, err: string) {
    error_set(where, err);
    g_call_failed = true;
    if script.error_shown return;
    script.error_shown = true;
    log_error("Lua error in %: %\n", where, err);
}

// The directory of the script. Relative paths for shaders, fonts, images and `require` are
// looked for here first, so it does not matter where the engine was started from.
g_script_dir: string;

resolve_path :: (path: string) -> string {
    if !path.count || path[0] == #char "/" || !g_script_dir.count return path;
    candidate := tprint("%/%", g_script_dir, path);
    if file_exists(candidate) return candidate;
    return path;
}

// Lets `require("x")` find x.lua next to the script, and in its lib/ directory.
set_package_path :: (L: *Lua.lua_State) {
    if !g_script_dir.count return;
    code := tprint("package.path = '%1/?.lua;%1/?/init.lua;%1/lib/?.lua;' .. package.path", g_script_dir);
    ok, err := Lua.do_string(L, code, "@package_path");
    if !ok log_error("package.path: %\n", err);
}

script_load :: (L: *Lua.lua_State, script: *Script) -> bool {
    for *r: g_required_files r.seen = false;

    ok, err := Lua.do_file(L, script.path);
    Lua.lua_settop(L, 0);
    if !ok {
        script.error_shown = false;
        script_report_error(script, script.path, err);
        return false;
    }

    // Forget files of modules that are gone. A module is gone when nothing loaded it again after it
    // was invalidated. One that is still in package.loaded stays tracked even if this run of the
    // script did not call require for it: it may be required by a module that was kept as it was.
    i := 0;
    while i < g_required_files.count {
        r := g_required_files[i];
        if !r.seen && !lua_module_loaded(L, r.name) {
            free(r.name);
            free(r.path);
            g_required_files[i] = g_required_files[g_required_files.count - 1];
            g_required_files.count -= 1;
        } else {
            i += 1;
        }
    }

    script.error_shown = false;
    error_clear();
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

// Puts the script and the files it requires under inotify.
watch_script :: (script: *Script) {
    watch_path(script.path);
    for g_required_files watch_path(it.path);
}

script_changed :: (L: *Lua.lua_State, script: *Script) -> bool {
    changed := false;

    modtime, size, exists := file_modtime_and_size(script.path);
    // Ignore the brief empty/truncated state some editors produce while saving.
    if exists && size > 0 && compare_apollo_times(modtime, script.modtime) != 0 {
        script.modtime = modtime;
        changed = true;
    }

    // Only the modules whose file changed (and the modules requiring them) are loaded again. When
    // just the script changed, every module keeps its state and `require` returns it as it was.
    for *r: g_required_files {
        m, sz, ex := file_modtime_and_size(r.path);
        if !ex || sz == 0 continue;
        if compare_apollo_times(m, r.modtime) == 0 continue;
        r.modtime = m;
        changed = true;
        invalidate_lua_module(L, r.name);
    }

    return changed;
}

main :: () {
    args := get_command_line_arguments();
    if args.count < 2 {
        print("Usage: % <script.lua>\n", args[0]);
        return;
    }

    // The script directory is used to resolve relative shader/font/image/require paths, so it
    // does not matter where the engine was started from (.xinitrc, a launcher, a terminal).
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
    text_edit_register(L);
    set_package_path(L);
    install_require_wrapper(L);
    install_embedded_libs(L);
    watch_init();

    // First load. If it fails we stay alive polling for fixes.
    if script_load(L, *script) {
        script_call(L, *script, "init");
        script.initialized = true;
    }
    watch_script(*script);

    live_windows: [..] *CWindow;
    defer array_reset(*live_windows);

    // Frames. `next_frame` is when the next one may be drawn: a frame period after the last one.
    // Animating scripts draw at every such time; idle ones only when something asked for a frame.
    last_update := seconds_since_init();
    next_frame  := last_update;
    last_poll   := last_update;
    fallback_poll := !watch_available(); // no inotify: look at the files every so often

    while !g_app_quit {
        now := seconds_since_init();
        array_reset_keeping_memory(*live_windows);
        window_collect_live(*live_windows);

        // Sleep until X, a file, a command or a timer has something for us.
        loop_wait(loop_timeout(now, next_frame, fallback_poll), live_windows.count > 0);
        now = seconds_since_init();

        if live_windows.count > 0 poll_events(live_windows);
        reset_temporary_storage();
        workspace_poll(L);

        if fonts_poll() g_redraw = true;   // a fallback glyph arrived
        if jobs_pump(now) g_redraw = true; // a command finished (and its callback ran)
        fd_watches_pump();                 // descriptors scripts asked to be woken for

        // Files changed on disk: inotify says so; only then is the modification time looked at.
        files_changed := watch_changed();
        if !files_changed && fallback_poll && now - last_poll >= RELOAD_POLL_SECONDS files_changed = true;
        if files_changed {
            last_poll = now;
            if window_has_active() shaders_poll_reload();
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
                watch_script(*script); // it may require other files now
            }
            g_redraw = true;
        }

        if g_monitors_changed {
            g_monitors_changed = false;
            // on_monitors_changed(monitors): the same list monitor.get_all() returns
            ok, err := Lua.do_string(L, "if on_monitors_changed then on_monitors_changed(monitor.get_all()) end", "@monitors");
            if !ok log_error("on_monitors_changed: %\n", err);
            g_redraw = true;
        }

        for live_windows if it.dirty g_redraw = true;
        if g_wake_at >= 0 && now >= g_wake_at { g_wake_at = -1; g_redraw = true; }

        // Exit once the script has opened at least one window and all of them have closed.
        if g_error_text.count && !g_ever_had_window && !g_error_window_id error_window_create(L);
        if g_ever_had_window && !window_any_open() break;

        interval: float64 = ifx g_target_fps > 0 then 1.0 / cast(float64) g_target_fps else 0.0;
        frame_due := now >= next_frame && (g_animating || g_redraw);

        // update() runs once per frame when animating, and on every wake-up when idle.
        updated := false;
        if frame_due || !g_animating {
            dt := now - last_update;
            last_update = now;
            script_call(L, *script, "update", dt);
            updated = true;
        }

        if frame_due && window_any_open() {
            // A script that stops animating inside update() still gets this frame.
            g_redraw = false;
            for live_windows it.dirty = false;
            g_call_failed = false;
            if !script_call(L, *script, "render") script_call(L, *script, "draw");
            if g_call_failed error_finish_frame();
            else graphics_end_frame();
            if g_error_window_id error_window_draw();
            next_frame = max(next_frame + interval, now); // steady rate, no catching up after a long frame
            if next_frame > now + interval next_frame = now + interval;
        }

        // Input edge flags stay valid through render() of the frame that consumed them.
        if updated clear_frame_input_edges();
    }

    script_call(L, *script, "shutdown");
    fonts_shutdown();
    jobs_shutdown();
    graphics_shutdown();
    windows_destroy_all();
    for r: g_required_files {
        free(r.name);
        free(r.path);
    }
    array_reset(*g_required_files);
}

#import "Basic";
#import "File_Utilities";
#import "POSIX";
Lua :: #import "luajit";
#load "workspace.jai";
#load "window.jai";
#load "window_bindings.jai";
#load "graphics_bindings.jai";
#load "font.jai";
#load "image.jai";
#load "loop.jai";
#load "jobs.jai";
#load "text_edit.jai";
#load "errors.jai";
#load "embedded_libs.jai";
