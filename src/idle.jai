// Idle notification (ext-idle-notify-v1) and idle inhibition (idle-inhibit-v1).

Idle_Watch :: struct {
    id:      s64;
    handle:  *ext_idle_notification_v1;
    on_idle, on_resume: s32 = LUA_NOREF_JOB;
    idle:    bool;
    pending: [..] bool;  // Changes not yet told to the script: true is idle, false is resumed.
}

g_idle_watches:   [..] *Idle_Watch;
g_idle_counter:   s64;
g_inhibit_all:    bool;

// An inhibitor hangs on a surface, so it only counts while that window is shown.
idle_apply_inhibitor :: (win: *CWindow) {
    surface := win.surface;
    if !surface || !app.idle_inhibit  return;
    wanted := g_inhibit_all || win.inhibit_idle;
    if wanted && !surface.inhibitor {
        surface.inhibitor = zwp_idle_inhibit_manager_v1_create_inhibitor(app.idle_inhibit, surface.wl);
    } else if !wanted && surface.inhibitor {
        zwp_idle_inhibitor_v1_destroy(surface.inhibitor);
        surface.inhibitor = null;
    }
}

// Runs the callbacks for what happened while events were read.
idle_dispatch :: (L: *Lua.lua_State) {
    // A callback may add or remove watches, so find them again by id.
    ids: [..] s64;
    ids.allocator = temporary_allocator;
    for g_idle_watches  if it.pending.count  array_add(*ids, it.id);

    for id: ids {
        while true {
            watch := idle_watch_find(id);
            if !watch || !watch.pending.count  break;
            idle := watch.pending[0];
            array_ordered_remove_by_index(*watch.pending, 0);
            ref := ifx idle then watch.on_idle else watch.on_resume;
            if ref == LUA_NOREF_JOB  continue;
            Lua.lua_rawgeti(L, LUA_REGISTRYINDEX, ref);
            if Lua.lua_pcall(L, 0, 0, 0) != Lua.LUA_OK {
                err := copy_string(Lua.to_string(L, -1),, temp);
                Lua.lua_pop(L, 1);
                log_error("Lua error in idle callback: %\n", err);
                error_set("idle callback", err);
            }
            g_redraw = true;
        }
    }
}

idle_listeners_init :: () {
    notification_listener.idled = (data: *void, self: *ext_idle_notification_v1) #c_call {
        push_context {
            watch := cast(*Idle_Watch) data;
            watch.idle = true;
            array_add(*watch.pending, true);
        }
    };
    notification_listener.resumed = (data: *void, self: *ext_idle_notification_v1) #c_call {
        push_context {
            watch := cast(*Idle_Watch) data;
            watch.idle = false;
            array_add(*watch.pending, false);
        }
    };
}

lua_win_inhibit_idle :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win {
            win.inhibit_idle = Lua.lua_type(L, 2) != LUA_T_BOOLEAN || Lua.to_bool(L, 2);
            idle_apply_inhibitor(win);
            if win.surface && win.surface.configured  wl_surface_commit(win.surface.wl);
        }
        Lua.push_bool(L, win != null && app.idle_inhibit != null);
    }
    return 1;
}

idle_bindings_register :: (L: *Lua.lua_State) {
    register_module(L, "idle", .[
        .{ "watch",       lua_idle_watch },
        .{ "unwatch",     lua_idle_unwatch },
        .{ "is_idle",     lua_idle_is_idle },
        .{ "set_inhibit", lua_idle_set_inhibit },
    ]);
}

#scope_file

notification_listener: ext_idle_notification_v1_listener;

idle_watch_find :: (id: s64) -> *Idle_Watch {
    for g_idle_watches  if it.id == id  return it;
    return null;
}

idle_watch_remove :: (L: *Lua.lua_State, watch: *Idle_Watch) {
    ext_idle_notification_v1_destroy(watch.handle);
    if watch.on_idle   != LUA_NOREF_JOB  Lua.luaL_unref(L, LUA_REGISTRYINDEX, watch.on_idle);
    if watch.on_resume != LUA_NOREF_JOB  Lua.luaL_unref(L, LUA_REGISTRYINDEX, watch.on_resume);
    array_ordered_remove_by_value(*g_idle_watches, watch);
    array_free(watch.pending);
    free(watch);
}

function_ref :: (L: *Lua.lua_State, index: s32) -> s32 {
    if !Lua.lua_isfunction(L, index)  return LUA_NOREF_JOB;
    Lua.lua_pushvalue(L, index);
    return Lua.luaL_ref(L, LUA_REGISTRYINDEX);
}

// idle.watch(seconds, on_idle, on_resume?) -> id | nil
lua_idle_watch :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        seconds := Lua.luaL_checknumber(L, 1);
        if !app.idle_notifier || !app.seat {
            Lua.lua_pushnil(L);
            return 1;
        }
        watch := New(Idle_Watch);
        g_idle_counter += 1;
        watch.id        = g_idle_counter;
        watch.on_idle   = function_ref(L, 2);
        watch.on_resume = function_ref(L, 3);
        watch.handle = ext_idle_notifier_v1_get_idle_notification(app.idle_notifier, cast(u32) max(seconds * 1000, 0.0), app.seat);
        ext_idle_notification_v1_add_listener(watch.handle, *notification_listener, watch);
        array_add(*g_idle_watches, watch);
        Lua.lua_pushinteger(L, watch.id);
    }
    return 1;
}

lua_idle_unwatch :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        watch := idle_watch_find(cast(s64) Lua.luaL_checkinteger(L, 1));
        if watch  idle_watch_remove(L, watch);
        Lua.push_bool(L, watch != null);
    }
    return 1;
}

// idle.is_idle(id?) -> whether that watch, or any, has fired and not resumed
lua_idle_is_idle :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        id := cast(s64) Lua.luaL_optinteger(L, 1, 0);
        idle := false;
        for g_idle_watches  if !id || it.id == id  idle ||= it.idle;
        Lua.push_bool(L, idle);
    }
    return 1;
}

// idle.set_inhibit(on) -> bool: inhibitors on every window, present and future.
lua_idle_set_inhibit :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        g_inhibit_all = Lua.lua_toboolean(L, 1) != 0;
        for g_windows  if it {
            idle_apply_inhibitor(it);
            if it.surface && it.surface.configured  wl_surface_commit(it.surface.wl);
        }
        Lua.push_bool(L, app.idle_inhibit != null);
    }
    return 1;
}
