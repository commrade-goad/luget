// The wait between frames.
//
// Instead of sleeping a fixed time and looking at everything again, the loop sleeps in poll(2) on:
//   - the X connection (events, Expose, a monitor being plugged in)
//   - inotify (the script, the modules it requires, the shaders: changed on disk)
//   - the pipes of the commands started with proc.exec
// and wakes up for exactly one of those, or when the next frame is due.
//
// A script is either animating or idle:
//   window.animate(true)    frames at the target fps, whatever happens (the default: what a game
//                           or a clock with a ticking second hand wants)
//   window.animate(false)   no frames until there is a reason: an Expose, input, a resize, a
//                           finished command, a reload, window.request_redraw(), or the time set with
//                           window.wake_in(seconds). A window nobody looks at then costs no CPU.
// In both, `update(dt)` runs on every wake-up and `render()` only when a frame is due.

g_animating:     bool = true;
g_redraw:        bool = true;   // draw once more, whatever the mode
g_wake_at:       float64 = -1;  // a frame was asked for at this time (window.wake_in)
g_monitors_changed: bool;       // set by the X event loop, handed to the script by main

// ============================================================
// inotify: watch directories, not files, because editors save by renaming over the file
// ============================================================

g_watch_fd: s32 = -1;

Watched_File :: struct { wd: s32; name: string; }
g_watched_files: [..] Watched_File;

watch_init :: () {
    g_watch_fd = inotify_init1(O_NONBLOCK | O_CLOEXEC);
}

// Whether files are watched at all. Without inotify the loop falls back to looking every so often.
watch_available :: () -> bool { return g_watch_fd >= 0; }

// Watches the directory of `path` for that file. Adding a file twice is harmless.
watch_path :: (path: string) {
    if g_watch_fd < 0 || !path.count return;
    slash := find_index_from_right(path, #char "/");
    directory := ifx slash > 0 then slice(path, 0, slash) else ".";
    if slash == 0 directory = "/";
    name := ifx slash >= 0 then slice(path, slash + 1, path.count - slash - 1) else path;
    wd := inotify_add_watch(g_watch_fd, temp_c_string(directory), IN_CLOSE_WRITE | IN_MOVED_TO | IN_CREATE);
    if wd < 0 return;
    for g_watched_files if it.wd == wd && it.name == name return;
    array_add(*g_watched_files, .{wd, copy_string(name)});
}

// True if one of the watched files may have changed. Editor swap, lock and backup files do not count.
watch_changed :: () -> bool {
    changed := false;
    buffer: [4096] u8 #align 8;
    while g_watch_fd >= 0 {
        length := read(g_watch_fd, buffer.data, buffer.count);
        if length <= 0 break;
        offset := 0;
        while offset < length {
            event := cast(*inotify_event) (buffer.data + offset);
            offset += size_of(inotify_event) + event.len;
            if !event.len continue;
            name := to_string(cast(*u8) (buffer.data + offset - event.len));
            for g_watched_files if it.wd == event.wd && it.name == name changed = true;
        }
    }
    return changed;
}

// ============================================================
// poll(2)
// ============================================================

// Sleeps until something happens or `seconds` pass (0 or less: do not sleep). Returns at once if
// X already has events waiting.
loop_wait :: (seconds: float64, windows_exist: bool) {
    display := x_global_display;
    if display && windows_exist {
        XFlush(display);
        if XPending(display) > 0 return;
    }
    if seconds <= 0 return;

    fds: [..] pollfd;
    fds.allocator = temporary_allocator;
    if display && windows_exist array_add(*fds, .{fd = XConnectionNumber(display), events = POLLIN});
    if g_watch_fd >= 0 array_add(*fds, .{fd = g_watch_fd, events = POLLIN});
    jobs_collect_fds(*fds);
    if fds.count == 0 { sleep_milliseconds(cast(s32) (seconds * 1000)); return; }
    poll(fds.data, cast(u64) fds.count, cast(s32) (seconds * 1000) + 1);
}

// The longest the loop may sleep with nothing to do: `idle` seconds when something may be waiting
// (a window that is not open yet, say), bounded by timers the script and the job queue asked for.
loop_timeout :: (now: float64, next_frame: float64, fallback_poll: bool) -> float64 {
    timeout: float64 = 3600.0;
    // A frame is due at `next_frame`, never earlier: an event that asks for one only moves the loop
    // to that time, so a burst of pointer motion costs one frame per period, not one per event.
    if g_animating || g_redraw timeout = next_frame - now;
    if g_wake_at >= 0 timeout = min(timeout, g_wake_at - now);
    job_wake := jobs_next_wake();
    if job_wake >= 0 timeout = min(timeout, job_wake - now);
    if fallback_poll timeout = min(timeout, RELOAD_POLL_SECONDS); // no inotify
    return max(timeout, 0);
}

// ============================================================
// Lua: window.animate / window.is_animating / window.request_redraw / window.wake_in
// ============================================================

lua_window_animate :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        want := Lua.lua_toboolean(L, 1) != 0;
        if want && !g_animating g_redraw = true;
        g_animating = want;
    }
    return 0;
}

lua_window_is_animating :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context { Lua.push_bool(L, g_animating); }
    return 1;
}

// window.request_redraw(): one more frame, now.
lua_window_request_redraw :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context { g_redraw = true; }
    return 0;
}

// window.wake_in(seconds): a frame in that long (the soonest of several calls wins). In idle mode
// this is how a clock asks to be drawn again at the next full second.
lua_window_wake_in :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        at := seconds_since_init() + max(Lua.luaL_checknumber(L, 1), 0.0);
        if g_wake_at < 0 || at < g_wake_at g_wake_at = at;
    }
    return 0;
}

loop_bindings_register :: (L: *Lua.lua_State) {
    Lua.lua_getglobal(L, "window");
    Lua.lua_pushcclosure(L, lua_window_animate, 0);        Lua.set_field(L, -2, "animate");
    Lua.lua_pushcclosure(L, lua_window_is_animating, 0);   Lua.set_field(L, -2, "is_animating");
    Lua.lua_pushcclosure(L, lua_window_request_redraw, 0); Lua.set_field(L, -2, "request_redraw");
    Lua.lua_pushcclosure(L, lua_window_wake_in, 0);        Lua.set_field(L, -2, "wake_in");
    Lua.lua_pop(L, 1);
}
