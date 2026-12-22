// EWMH workspace observation and switching.
//
// Watches these properties on the root window:
//   _NET_NUMBER_OF_DESKTOPS, _NET_CURRENT_DESKTOP, _NET_DESKTOP_NAMES,
//   _NET_CLIENT_LIST, _NET_CLIENT_LIST_STACKING, _NET_ACTIVE_WINDOW
// and _NET_WM_DESKTOP on every client in the two client lists (0xFFFFFFFF = "all").
// When one changes, the main loop calls the optional Lua hook on_workspace_changed(state),
// where state is the same table workspace.state() returns.

g_workspace_dirty:          bool;
g_workspace_watches_dirty:  bool = true;
g_workspace_watched:        [..] Window;

workspace_is_our_window :: (xid: Window) -> bool {
    for win: g_windows {
        if win && win.window == xid return true;
    }
    return false;
}

// Reads _NET_CLIENT_LIST / _NET_CLIENT_LIST_STACKING into `out`.
read_x_window_list :: (display: *Display, window: Window, prop_name: string, out: *[..] Window) {
    atom := XInternAtom(display, temp_c_string(prop_name), 0);
    data, actual_type, format, count, ok := read_x_property(display, window, atom);
    if !ok return;
    defer XFree(data);
    if format != 32 || count == 0 return;

    values := cast(*s64) data;
    for i: 0..cast(s64) count - 1 {
        xid := cast(Window) x_prop_u64(values[i]);
        if xid != 0 array_add(out, xid);
    }
}

workspace_ensure_root_watch :: (display: *Display) {
    if !display return;
    root := XRootWindow(display, XDefaultScreen(display));
    attr: XWindowAttributes;
    if XGetWindowAttributes(display, root, *attr) != 0 {
        if (attr.your_event_mask & PropertyChangeMask) == 0 {
            XSelectInput(display, root, attr.your_event_mask | SubstructureNotifyMask | PropertyChangeMask);
        }
    } else {
        XSelectInput(display, root, SubstructureNotifyMask | PropertyChangeMask);
    }
}

// Subscribes to PropertyChangeMask on top-level clients (our own windows already select it).
workspace_refresh_watches :: (display: *Display) {
    if !display return;
    root := XRootWindow(display, XDefaultScreen(display));

    desired: [..] Window;
    desired.allocator = temp;
    read_x_window_list(display, root, "_NET_CLIENT_LIST", *desired);
    read_x_window_list(display, root, "_NET_CLIENT_LIST_STACKING", *desired);

    for xid: desired {
        if xid == root || workspace_is_our_window(xid) continue;
        if array_find(g_workspace_watched, xid) continue;

        attr: XWindowAttributes;
        if XGetWindowAttributes(display, xid, *attr) == 0 continue;
        XSelectInput(display, xid, PropertyChangeMask);
        array_add(*g_workspace_watched, xid);
    }

    // Forget watches that are no longer in either client list.
    i := 0;
    while i < g_workspace_watched.count {
        if !array_find(desired, g_workspace_watched[i]) {
            g_workspace_watched[i] = g_workspace_watched[g_workspace_watched.count - 1];
            g_workspace_watched.count -= 1;
        } else {
            i += 1;
        }
    }
    g_workspace_watches_dirty = false;
}

workspace_note_structure_change :: () {
    g_workspace_watches_dirty = true;
}

// Interned once: every property change of every watched client passes through the handler below,
// and an XInternAtom per comparison is a server round trip each.
Workspace_Atoms :: struct {
    ready: bool;
    number_of_desktops, current_desktop, desktop_names, client_list, client_list_stacking, active_window, wm_desktop: Atom;
}
g_ws_atoms: Workspace_Atoms;

workspace_atoms :: (display: *Display) -> *Workspace_Atoms {
    if !g_ws_atoms.ready {
        g_ws_atoms.number_of_desktops   = XInternAtom(display, "_NET_NUMBER_OF_DESKTOPS", 0);
        g_ws_atoms.current_desktop      = XInternAtom(display, "_NET_CURRENT_DESKTOP", 0);
        g_ws_atoms.desktop_names        = XInternAtom(display, "_NET_DESKTOP_NAMES", 0);
        g_ws_atoms.client_list          = XInternAtom(display, "_NET_CLIENT_LIST", 0);
        g_ws_atoms.client_list_stacking = XInternAtom(display, "_NET_CLIENT_LIST_STACKING", 0);
        g_ws_atoms.active_window        = XInternAtom(display, "_NET_ACTIVE_WINDOW", 0);
        g_ws_atoms.wm_desktop           = XInternAtom(display, "_NET_WM_DESKTOP", 0);
        g_ws_atoms.ready = true;
    }
    return *g_ws_atoms;
}

workspace_handle_property_notify :: (display: *Display, event: XPropertyEvent) {
    if !display return;
    a := workspace_atoms(display);
    root := XRootWindow(display, XDefaultScreen(display));

    if event.window == root {
        if event.atom == a.number_of_desktops || event.atom == a.current_desktop || event.atom == a.desktop_names ||
           event.atom == a.client_list || event.atom == a.client_list_stacking || event.atom == a.active_window {
            g_workspace_dirty = true;
            if event.atom == a.client_list || event.atom == a.client_list_stacking {
                g_workspace_watches_dirty = true;
            }
        }
    } else if event.atom == a.wm_desktop {
        g_workspace_dirty = true; // a client moved between desktops
    }
}

// Reads a root CARDINAL/WINDOW property as a 32-bit value.
workspace_root_u32 :: (display: *Display, root: Window, name: string) -> u32, bool {
    atom := XInternAtom(display, temp_c_string(name), 0);
    data, actual_type, format, count, ok := read_x_property(display, root, atom);
    if !ok return 0, false;
    defer XFree(data);
    if format != 32 || count < 1 return 0, false;
    values := cast(*s64) data;
    return x_prop_u32(values[0]), true;
}

push_desktop_value :: (L: *Lua.lua_State, desktop: u32, valid: bool) {
    if !valid {
        Lua.lua_pushnil(L);
    } else if desktop == 0xFFFFFFFF {
        Lua.lua_pushlstring(L, "all", 3);
    } else {
        Lua.lua_pushinteger(L, cast(s64) desktop);
    }
}

push_xid_array_table :: (L: *Lua.lua_State, list: [] Window) {
    Lua.lua_createtable(L, cast(s32) list.count, 0);
    for xid, idx: list {
        Lua.lua_pushinteger(L, cast(s64) xid);
        Lua.lua_rawseti(L, -2, cast(s32) (idx + 1));
    }
}

push_workspace_state_table :: (L: *Lua.lua_State) {
    display := ensure_x_display();
    if !display {
        Lua.lua_createtable(L, 0, 0);
        return;
    }
    workspace_ensure_root_watch(display);
    if g_workspace_watches_dirty workspace_refresh_watches(display);

    root := XRootWindow(display, XDefaultScreen(display));

    number, has_number := workspace_root_u32(display, root, "_NET_NUMBER_OF_DESKTOPS");
    current, has_current := workspace_root_u32(display, root, "_NET_CURRENT_DESKTOP");
    active, has_active := workspace_root_u32(display, root, "_NET_ACTIVE_WINDOW");

    client_list: [..] Window;
    client_list.allocator = temp;
    stacking_list: [..] Window;
    stacking_list.allocator = temp;
    read_x_window_list(display, root, "_NET_CLIENT_LIST", *client_list);
    read_x_window_list(display, root, "_NET_CLIENT_LIST_STACKING", *stacking_list);

    all_clients: [..] Window;
    all_clients.allocator = temp;
    for xid: client_list array_add(*all_clients, xid);
    for xid: stacking_list {
        if !array_find(all_clients, xid) array_add(*all_clients, xid);
    }

    // Root table.
    Lua.lua_createtable(L, 0, 18);

    // Names table (_NET_DESKTOP_NAMES is a NUL-separated UTF-8 string list), also kept under
    // desktop_names.
    names_atom := XInternAtom(display, "_NET_DESKTOP_NAMES", 0);
    names_data, names_type, names_format, names_count, names_ok := read_x_property(display, root, names_atom);
    names_len: s32 = 0;
    Lua.lua_createtable(L, 0, 0);
    if names_ok {
        defer XFree(names_data);
        if names_format == 8 && names_count > 0 {
            start: u64 = 0;
            i: u64 = 0;
            idx: s32 = 0;
            while true {
                if i == names_count || names_data[i] == 0 {
                    if i < names_count || i > start {
                        idx += 1;
                        Lua.lua_pushlstring(L, cast(*u8) (names_data + start), i - start);
                        Lua.lua_rawseti(L, -2, idx);
                    }
                    start = i + 1;
                }
                if i == names_count break;
                i += 1;
            }
            names_len = idx;
        }
    }
    // Keep the same table under both `names` and `desktop_names`.
    Lua.lua_pushvalue(L, -1);
    Lua.set_field(L, -3, "names");
    Lua.set_field(L, -2, "desktop_names");

    actual_number := ifx has_number then number else cast(u32) names_len;
    actual_current := ifx has_current then current else cast(u32) 0;
    actual_active := ifx has_active then active else cast(u32) 0;

    push_ints :: (L: *Lua.lua_State, value: s64, names: [] string) {
        for names {
            Lua.lua_pushinteger(L, value);
            Lua.set_field(L, -2, it);
        }
    }

    push_ints(L, cast(s64) actual_number, .[ "number", "count", "number_of_desktops" ]);
    push_ints(L, cast(s64) actual_current, .[ "current", "current_desktop" ]);
    push_ints(L, cast(s64) actual_active, .[ "active", "active_window" ]);

    // Client lists.
    push_xid_array_table(L, client_list);
    Lua.set_field(L, -2, "client_list");

    push_xid_array_table(L, stacking_list);
    Lua.lua_pushvalue(L, -1);
    Lua.set_field(L, -3, "stacking");
    Lua.set_field(L, -2, "client_list_stacking");

    // One property read per client, used for both tables below.
    Client_Desktop :: struct { desktop: u32; valid: bool; }
    desktops: [..] Client_Desktop;
    desktops.allocator = temp;
    for xid: all_clients {
        d, ok := get_x_window_desktop(display, xid);
        array_add(*desktops, .{ d, ok });
    }

    // Per-client desktop values: array clients = { { window = xid, desktop = n | "all" }, ... }
    Lua.lua_createtable(L, cast(s32) all_clients.count, 0);
    for xid, idx: all_clients {
        desktop, has_desktop := desktops[idx].desktop, desktops[idx].valid;
        Lua.lua_createtable(L, 0, 2);
        Lua.lua_pushinteger(L, cast(s64) xid);
        Lua.set_field(L, -2, "window");
        push_desktop_value(L, desktop, has_desktop);
        Lua.set_field(L, -2, "desktop");
        Lua.lua_rawseti(L, -2, cast(s32) (idx + 1));
    }
    Lua.set_field(L, -2, "clients");

    // Map form: client_desktops[xid] = n | "all" | nil
    Lua.lua_createtable(L, 0, cast(s32) all_clients.count);
    for xid, idx: all_clients {
        desktop, has_desktop := desktops[idx].desktop, desktops[idx].valid;
        Lua.lua_pushinteger(L, cast(s64) xid);
        push_desktop_value(L, desktop, has_desktop);
        Lua.lua_settable(L, -3);
    }
    Lua.set_field(L, -2, "client_desktops");
}

// workspace.state() -> { number, current, names, client_list, client_list_stacking,
//                        active_window, clients, client_desktops, ... }
lua_workspace_state :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        push_workspace_state_table(L);
    }
    return 1;
}

// workspace.switch(index) / workspace.set_current(index) -- 0-based desktop index
lua_workspace_switch :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        index := Lua.luaL_checkinteger(L, 1);
        if index < 0 || index > 0xFFFFFFFE {
            log_error("workspace.switch: desktop index out of range: %\n", index);
            return 0;
        }
        display := ensure_x_display();
        if !display return 0;
        workspace_ensure_root_watch(display);
        root := XRootWindow(display, XDefaultScreen(display));
        atom := XInternAtom(display, "_NET_CURRENT_DESKTOP", 0);

        event: XEvent;
        event.xclient.type         = ClientMessage;
        event.xclient.serial       = 0;
        event.xclient.send_event   = 1;
        event.xclient.display      = display;
        event.xclient.window       = root;
        event.xclient.message_type = atom;
        event.xclient.format       = 32;
        event.xclient.data.l[0]    = u32_as_s32(cast(u32) index);
        event.xclient.data.l[1]    = cast(s32) CurrentTime;
        event.xclient.data.l[2]    = 0;
        event.xclient.data.l[3]    = 0;
        event.xclient.data.l[4]    = 0;

        XSendEvent(
            display, root, 0,
            SubstructureRedirectMask | SubstructureNotifyMask,
            *event);
        XFlush(display);
    }
    return 0;
}

workspace_bindings_register :: (L: *Lua.lua_State) {
    register_module(L, "workspace", .[
        .{ "state",       lua_workspace_state },
        .{ "switch",      lua_workspace_switch },
        .{ "set_current", lua_workspace_switch },
    ]);
}

// Called once per main-loop iteration after poll_events().
workspace_poll :: (L: *Lua.lua_State) {
    display := x_global_display;
    if !display return;

    // Without a hook nobody listens: do not select PropertyChange on every client (each title change
    // of every window would wake the idle loop for nothing).
    Lua.lua_getglobal(L, "on_workspace_changed");
    if !Lua.lua_isfunction(L, -1) {
        Lua.lua_pop(L, 1);
        g_workspace_dirty = false;
        return;
    }

    if g_workspace_watches_dirty {
        workspace_ensure_root_watch(display);
        workspace_refresh_watches(display);
    }

    if g_workspace_dirty {
        g_workspace_dirty = false;
        push_workspace_state_table(L);
        if Lua.lua_pcall(L, 1, 0, 0) != Lua.LUA_OK {
            err := copy_string(Lua.to_string(L, -1),, temp);
            Lua.lua_pop(L, 1);
            log_error("on_workspace_changed: %\n", err);
            error_set("on_workspace_changed", err);
        }
        g_redraw = true;
    } else {
        Lua.lua_pop(L, 1);
    }
}

#import "Basic";
#import "String";
#import "X11";
#import "luajit";
