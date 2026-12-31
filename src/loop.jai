g_animating:     bool = true;
g_redraw:        bool = true;
g_wake_at:       float64 = -1;
g_monitors_changed: bool;

g_watch_fd: s32 = -1;

Watched_File :: struct {
    wd: s32;
    name: string;
}

g_watched_files: [..] Watched_File;

watch_init :: () {
    g_watch_fd = inotify_init1(O_NONBLOCK | O_CLOEXEC);
}

watch_available :: () -> bool { return g_watch_fd >= 0; }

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

Fd_Watch :: struct {
    fd:     s32;
    events: s16;
    ref:    s32 = LUA_NOREF_JOB;
}

g_fd_watches: [..] Fd_Watch;
g_fd_watch_L: *Lua.lua_State;

fd_watch_find :: (fd: s32) -> s64 {
    for g_fd_watches if it.fd == fd return it_index;
    return -1;
}

fd_watch_remove :: (index: s64) {
    if index < 0 || index >= g_fd_watches.count return;
    w := g_fd_watches[index];
    if g_fd_watch_L && w.ref != LUA_NOREF_JOB Lua.luaL_unref(g_fd_watch_L, LUA_REGISTRYINDEX, w.ref);
    array_ordered_remove_by_index(*g_fd_watches, index);
}

fd_watches_collect :: (fds: *[..] pollfd) {
    for g_fd_watches array_add(fds, .{fd = it.fd, events = it.events});
}

fd_watches_pump :: () -> bool {
    if !g_fd_watches.count || !g_fd_watch_L return false;
    L := g_fd_watch_L;

    fds: [..] pollfd;
    fds.allocator = temporary_allocator;
    fd_watches_collect(*fds);
    if poll(fds.data, cast(u64) fds.count, 0) <= 0 return false;

    ran := false;
    for fds {
        revents := it.revents;
        if !revents continue;
        index := fd_watch_find(it.fd);
        if index < 0 continue;
        if revents & POLLNVAL { fd_watch_remove(index); continue; } // invalid... maybe closed

        readable := (revents & (POLLIN | POLLPRI)) != 0;
        writable := (revents & POLLOUT) != 0;
        closed   := (revents & (POLLHUP | POLLERR)) != 0;

        Lua.lua_rawgeti(L, LUA_REGISTRYINDEX, g_fd_watches[index].ref);
        Lua.lua_pushinteger(L, it.fd);
        Lua.push_bool(L, readable);
        Lua.push_bool(L, writable);
        Lua.push_bool(L, closed);
        ok := Lua.lua_pcall(L, 4, 0, 0) == Lua.LUA_OK;
        ran = true;
        if !ok {
            err := copy_string(Lua.to_string(L, -1),, temporary_allocator);
            Lua.lua_pop(L, 1);
            log_error("Lua error in loop.watch_fd callback: %\n", err);
            error_set("loop.watch_fd callback", err);
        }
        if !ok || closed fd_watch_remove(fd_watch_find(it.fd));
    }
    return ran;
}

// Sleeps until the compositor, a watched file, a command or a timer has something.
// False once the connection is gone.
loop_wait :: (seconds: float64) -> bool {
    timeout := seconds;
    // Events already read but not handled: handle them and do not sleep on them.
    while wl_display_prepare_read(app.display) != 0 {
        if wl_display_dispatch_pending(app.display) < 0 return false;
        timeout = 0;
    }
    wl_display_flush(app.display);

    fds: [..] pollfd;
    fds.allocator = temporary_allocator;
    array_add(*fds, .{fd = wl_display_get_fd(app.display), events = POLLIN});
    if g_watch_fd >= 0 array_add(*fds, .{fd = g_watch_fd, events = POLLIN});
    jobs_collect_fds(*fds);
    fd_watches_collect(*fds);

    ready := poll(fds.data, cast(u64) fds.count, cast(s32) ceil(timeout * 1000));
    if ready > 0 && (fds[0].revents & (POLLIN | POLLHUP | POLLERR)) wl_display_read_events(app.display);
    else wl_display_cancel_read(app.display);
    return wl_display_dispatch_pending(app.display) >= 0;
}

loop_timeout :: (now: float64, next_frame: float64, fallback_poll: bool) -> float64 {
    timeout: float64 = 3600.0;
    // With every window waiting for its frame callback there is nothing to draw until one comes.
    if g_animating || g_redraw {
        if windows_can_draw() {
            timeout = next_frame - now;
        } else {
            // Ready windows that are only waiting for their own fps.
            for g_windows if it && !it.quit && surface_ready(it)  timeout = min(timeout, it.next_frame - now);
        }
    }
    if g_wake_at >= 0 timeout = min(timeout, g_wake_at - now);
    job_wake := jobs_next_wake();
    if job_wake >= 0 timeout = min(timeout, job_wake - now);
    repeat := input_next_repeat();
    if repeat >= 0 timeout = min(timeout, repeat - now);
    if fallback_poll timeout = min(timeout, RELOAD_POLL_SECONDS);
    return max(timeout, 0);
}

window_fps :: (win: *CWindow) -> s64 {
    return ifx win.fps >= 0 then win.fps else g_target_fps;
}

// Input is shown at once, whatever the fps. The slack covers timer rounding.
window_due :: (win: *CWindow, now: float64) -> bool {
    return window_fps(win) <= 0 || now >= win.next_frame - 0.003 || has_input_edges(win.input);
}

// The loop runs as fast as its fastest window on screen; 0 is unlimited.
loop_interval :: () -> float64 {
    fastest: s64 = -1;
    for g_windows if it && !it.quit && it.surface {
        rate := window_fps(it);
        if rate <= 0 return 0;
        fastest = max(fastest, rate);
    }
    if fastest < 0 fastest = g_target_fps;
    return ifx fastest > 0 then 1.0 / cast(float64) fastest else 0.0;
}

windows_can_draw :: () -> bool {
    // The window in use is on screen, so its frame callback is coming: wait for it. Drawing now,
    // because some other (idle, or covered) window is ready, would throw that window's frame away.
    for g_windows if it && !it.quit && (it.input.hovered || it.input.focused) {
        if it.surface && it.surface.callback return false;
    }
    now := seconds_since_init();
    any := false;
    for g_windows if it && !it.quit {
        if surface_ready(it) && window_due(it, now) return true;
        any = true;
    }
    return !any; // without windows the script's render() still runs
}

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

lua_loop_watch_fd :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        fd := cast(s32) Lua.luaL_checknumber(L, 1);
        if !Lua.lua_isfunction(L, 2) {
            Lua.luaL_error(L, "loop.watch_fd(fd, fn, mode?): fn must be a function");
            return 0;
        }
        events: s16 = POLLIN;
        if Lua.lua_type(L, 3) == LUA_T_STRING {
            mode := to_string(Lua.lua_tolstring(L, 3, null));
            events = 0;
            for 0..mode.count - 1 {
                if mode[it] == #char "r" events |= POLLIN;
                if mode[it] == #char "w" events |= POLLOUT;
            }
            if !events events = POLLIN;
        }
        if fd < 0 {
            Lua.push_bool(L, false);
            return 1;
        }

        g_fd_watch_L = L;
        Lua.lua_pushvalue(L, 2);
        ref := Lua.luaL_ref(L, LUA_REGISTRYINDEX);
        index := fd_watch_find(fd);
        if index >= 0 {
            Lua.luaL_unref(L, LUA_REGISTRYINDEX, g_fd_watches[index].ref);
            g_fd_watches[index].ref = ref;
            g_fd_watches[index].events = events;
        } else {
            array_add(*g_fd_watches, .{fd = fd, events = events, ref = ref});
        }
        Lua.push_bool(L, true);
    }
    return 1;
}

lua_loop_unwatch_fd :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        index := fd_watch_find(cast(s32) Lua.luaL_checknumber(L, 1));
        found := index >= 0;
        fd_watch_remove(index);
        Lua.push_bool(L, found);
    }
    return 1;
}

loop_bindings_register :: (L: *Lua.lua_State) {
    register_module(L, "loop", .[
        .{ "watch_fd",   lua_loop_watch_fd },
        .{ "unwatch_fd", lua_loop_unwatch_fd },
    ]);
    Lua.lua_getglobal(L, "window");
    Lua.lua_pushcclosure(L, lua_window_animate, 0);        Lua.set_field(L, -2, "animate");
    Lua.lua_pushcclosure(L, lua_window_is_animating, 0);   Lua.set_field(L, -2, "is_animating");
    Lua.lua_pushcclosure(L, lua_window_request_redraw, 0); Lua.set_field(L, -2, "request_redraw");
    Lua.lua_pushcclosure(L, lua_window_wake_in, 0);        Lua.set_field(L, -2, "wake_in");
    Lua.lua_pop(L, 1);
}

IN_CLOSE_WRITE :: 0x8;
IN_MOVED_TO    :: 0x80;
IN_CREATE      :: 0x100;

inotify_event :: struct {
    wd:     s32;
    mask:   u32;
    cookie: u32;
    len:    u32;
}

libc_ :: #library,system "libc";
inotify_init1     :: (flags: s32) -> s32 #foreign libc_;
inotify_add_watch :: (fd: s32, path: *u8, mask: u32) -> s32 #foreign libc_;
