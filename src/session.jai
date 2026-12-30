// Locking the session (ext-session-lock-v1). Once locked, the compositor shows nothing but the lock
// surfaces and stays that way until unlock is asked for, even if this program dies.

Lock_State :: enum {
    UNLOCKED;
    LOCKING;   // Asked; the compositor has not confirmed that everything else is hidden.
    LOCKED;
}

g_lock: *ext_session_lock_v1;
g_lock_state: Lock_State;

session_lock :: () -> bool {
    if g_lock  return true;
    if !app.lock_manager  return false;
    g_lock = ext_session_lock_manager_v1_lock(app.lock_manager);
    ext_session_lock_v1_add_listener(g_lock, *lock_listener, null);
    g_lock_state = .LOCKING;
    wl_display_flush(app.display);
    return true;
}

session_unlock :: () -> bool {
    if !g_lock  return false;
    // `locked` may be on its way, and it decides which request is allowed.
    if g_lock_state == .LOCKING  wl_display_roundtrip(app.display);
    if !g_lock  return false;
    session_end(g_lock_state == .LOCKED);
    return true;
}

session_listeners_init :: () {
    lock_listener.locked = (data: *void, lock: *ext_session_lock_v1) #c_call {
        g_lock_state = .LOCKED;
        g_redraw = true;
    };
    // Refused (something else holds the lock) or taken away.
    lock_listener.finished = (data: *void, lock: *ext_session_lock_v1) #c_call {
        push_context {
            if lock != g_lock  return;
            log_error("the compositor refused or ended the session lock\n");
            session_end(g_lock_state == .LOCKED);
        }
    };
}

session_bindings_register :: (L: *Lua.lua_State) {
    register_module(L, "session", .[
        .{ "lock",      lua_session_lock },
        .{ "unlock",    lua_session_unlock },
        .{ "is_locked", lua_session_is_locked },
        .{ "state",     lua_session_state },
    ]);
}

#scope_file

lock_listener: ext_session_lock_v1_listener;

session_end :: (was_locked: bool) {
    if was_locked  ext_session_lock_v1_unlock_and_destroy(g_lock);
    else           ext_session_lock_v1_destroy(g_lock);
    g_lock = null;
    g_lock_state = .UNLOCKED;
    for g_windows  if it && it.is_lock {
        window_unmap(it);
        it.quit = true;
    }
    // Delivered now: a script may quit straight after unlocking.
    wl_display_roundtrip(app.display);
    g_redraw = true;
}

// session.lock() -> false when the compositor cannot lock. Then give every monitor a
// window.create{ layer = "lock", monitor = name }.
lua_session_lock :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context { Lua.push_bool(L, session_lock()); }
    return 1;
}

lua_session_unlock :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context { Lua.push_bool(L, session_unlock()); }
    return 1;
}

// True from the request on; false again if the compositor refuses.
lua_session_is_locked :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context { Lua.push_bool(L, g_lock_state != .UNLOCKED); }
    return 1;
}

// session.state() -> "unlocked" | "locking" | "locked"
lua_session_state :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        name: string;
        if g_lock_state == {
            case .UNLOCKED;  name = "unlocked";
            case .LOCKING;   name = "locking";
            case .LOCKED;    name = "locked";
        }
        lua_push_string(L, name);
    }
    return 1;
}
