// Workspaces over ext-workspace-v1. Compositors without it report supported = false.

Workspace :: struct {
    handle: *ext_workspace_handle_v1;
    group:  *Workspace_Group;
    name:   string;
    coordinates: [..] u32;
    state:  u32;
}

Workspace_Group :: struct {
    handle: *ext_workspace_group_handle_v1;
    output: *wl_output;
}

g_workspace_dirty: bool;

workspace_attach :: () {
    ext_workspace_manager_v1_add_listener(app.workspaces, *manager_listener, null);
}

// on_workspace_changed(state), once per batch of changes.
workspace_poll :: (L: *Lua.lua_State) {
    if !g_workspace_dirty  return;
    g_workspace_dirty = false;

    Lua.lua_getglobal(L, "on_workspace_changed");
    if !Lua.lua_isfunction(L, -1) {
        Lua.lua_pop(L, 1);
        return;
    }
    push_workspace_state(L, "");
    if Lua.lua_pcall(L, 1, 0, 0) != Lua.LUA_OK {
        err := copy_string(Lua.to_string(L, -1),, temp);
        Lua.lua_pop(L, 1);
        log_error("on_workspace_changed: %\n", err);
        error_set("on_workspace_changed", err);
    }
    g_redraw = true;
}

workspace_bindings_register :: (L: *Lua.lua_State) {
    register_module(L, "workspace", .[
        .{ "state",       lua_workspace_state },
        .{ "switch",      lua_workspace_switch },
        .{ "set_current", lua_workspace_switch },
    ]);
}

workspace_listeners_init :: () {
    manager_listener.workspace_group = (data: *void, self: *ext_workspace_manager_v1, handle: *ext_workspace_group_handle_v1) #c_call {
        push_context {
            group := New(Workspace_Group);
            group.handle = handle;
            array_add(*groups, group);
            ext_workspace_group_handle_v1_add_listener(handle, *group_listener, group);
        }
    };
    manager_listener.workspace = (data: *void, self: *ext_workspace_manager_v1, handle: *ext_workspace_handle_v1) #c_call {
        push_context {
            workspace := New(Workspace);
            workspace.handle = handle;
            array_add(*workspaces, workspace);
            ext_workspace_handle_v1_add_listener(handle, *handle_listener, workspace);
        }
    };
    manager_listener.done = (data: *void, self: *ext_workspace_manager_v1) #c_call {
        g_workspace_dirty = true;
    };
    manager_listener.finished = (data: *void, self: *ext_workspace_manager_v1) #c_call {
        push_context {
            ext_workspace_manager_v1_destroy(self);
            app.workspaces = null;
        }
    };

    group_listener.output_enter = (data: *void, self: *ext_workspace_group_handle_v1, output: *wl_output) #c_call {
        (cast(*Workspace_Group) data).output = output;
    };
    group_listener.output_leave = (data: *void, self: *ext_workspace_group_handle_v1, output: *wl_output) #c_call {
        group := cast(*Workspace_Group) data;
        if group.output == output  group.output = null;
    };
    group_listener.workspace_enter = (data: *void, self: *ext_workspace_group_handle_v1, handle: *ext_workspace_handle_v1) #c_call {
        push_context {
            for workspaces  if it.handle == handle  it.group = cast(*Workspace_Group) data;
        }
    };
    group_listener.workspace_leave = (data: *void, self: *ext_workspace_group_handle_v1, handle: *ext_workspace_handle_v1) #c_call {
        push_context {
            for workspaces  if it.handle == handle && it.group == data  it.group = null;
        }
    };
    group_listener.removed = (data: *void, self: *ext_workspace_group_handle_v1) #c_call {
        push_context {
            group := cast(*Workspace_Group) data;
            for workspaces  if it.group == group  it.group = null;
            array_ordered_remove_by_value(*groups, group);
            ext_workspace_group_handle_v1_destroy(self);
            free(group);
        }
    };

    handle_listener.name = (data: *void, self: *ext_workspace_handle_v1, name: *u8) #c_call {
        push_context {
            workspace := cast(*Workspace) data;
            free(workspace.name);
            workspace.name = copy_string(to_string(name));
        }
    };
    handle_listener.coordinates = (data: *void, self: *ext_workspace_handle_v1, coordinates: *wl_array) #c_call {
        push_context {
            workspace := cast(*Workspace) data;
            array_reset_keeping_memory(*workspace.coordinates);
            values := cast(*u32) coordinates.data;
            for 0..cast(s64) (coordinates.size / 4) - 1  array_add(*workspace.coordinates, values[it]);
        }
    };
    handle_listener.state = (data: *void, self: *ext_workspace_handle_v1, state: u32) #c_call {
        (cast(*Workspace) data).state = state;
    };
    handle_listener.removed = (data: *void, self: *ext_workspace_handle_v1) #c_call {
        push_context {
            workspace := cast(*Workspace) data;
            array_ordered_remove_by_value(*workspaces, workspace);
            ext_workspace_handle_v1_destroy(self);
            free(workspace.name);
            array_free(workspace.coordinates);
            free(workspace);
        }
    };
}

#scope_file

manager_listener: ext_workspace_manager_v1_listener;
group_listener:   ext_workspace_group_handle_v1_listener;
handle_listener:  ext_workspace_handle_v1_listener;

workspaces: [..] *Workspace;
groups:     [..] *Workspace_Group;

monitor_name_of :: (workspace: *Workspace) -> string {
    if !workspace.group  return "";
    output := output_by_proxy(workspace.group.output);
    return ifx output then output.name else "";
}

// In the compositor's order: by coordinates where it gives them, by arrival otherwise.
// `monitor` keeps only that monitor's; "" keeps all.
workspaces_on :: (monitor: string) -> [] *Workspace {
    list: [..] *Workspace;
    list.allocator = temporary_allocator;
    for workspaces  if !monitor || monitor_name_of(it) == monitor  array_add(*list, it);

    comes_before :: (a: *Workspace, b: *Workspace) -> bool {
        count := min(a.coordinates.count, b.coordinates.count);
        // Listed x first; the last one varies slowest.
        for < 0..count - 1  if a.coordinates[it] != b.coordinates[it]  return a.coordinates[it] < b.coordinates[it];
        return false;
    }
    for i: 1..list.count - 1 {
        j := i;
        while j > 0 && comes_before(list[j], list[j - 1]) {
            list[j], list[j - 1] = list[j - 1], list[j];
            j -= 1;
        }
    }
    return list;
}

push_workspace_state :: (L: *Lua.lua_State, monitor: string) {
    list := workspaces_on(monitor);
    Lua.lua_createtable(L, 0, 8);
    Lua.push_bool(L, app.workspaces != null);      Lua.set_field(L, -2, "supported");
    Lua.lua_pushinteger(L, list.count);            Lua.set_field(L, -2, "number");
    Lua.lua_pushinteger(L, list.count);            Lua.set_field(L, -2, "count");

    Lua.lua_createtable(L, cast(s32) list.count, 0);
    for list {
        lua_push_string(L, it.name);
        Lua.lua_rawseti(L, -2, cast(s32) it_index + 1);
    }
    Lua.set_field(L, -2, "names");

    current := -1;
    Lua.lua_createtable(L, cast(s32) list.count, 0);
    for list {
        active := (it.state & EXT_WORKSPACE_HANDLE_V1_STATE_ACTIVE) != 0;
        if active && current < 0  current = it_index;
        Lua.lua_createtable(L, 0, 6);
        Lua.lua_pushinteger(L, it_index);          Lua.set_field(L, -2, "index");
        lua_push_string(L, it.name);               Lua.set_field(L, -2, "name");
        lua_push_string(L, monitor_name_of(it));   Lua.set_field(L, -2, "monitor");
        Lua.push_bool(L, active);                  Lua.set_field(L, -2, "active");
        Lua.push_bool(L, (it.state & EXT_WORKSPACE_HANDLE_V1_STATE_URGENT) != 0);  Lua.set_field(L, -2, "urgent");
        Lua.push_bool(L, (it.state & EXT_WORKSPACE_HANDLE_V1_STATE_HIDDEN) != 0);  Lua.set_field(L, -2, "hidden");
        Lua.lua_rawseti(L, -2, cast(s32) it_index + 1);
    }
    Lua.set_field(L, -2, "workspaces");

    if current >= 0 {
        Lua.lua_pushinteger(L, current);           Lua.set_field(L, -2, "current");
    }
}

// workspace.state(monitor_name?) -> { supported, number, current, names,
//     workspaces = { { index, name, monitor, active, urgent, hidden }, ... } }
// Indices are 0-based; `current` is nil when nothing is active.
lua_workspace_state :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        monitor := ifx Lua.lua_type(L, 1) == LUA_T_STRING then Lua.to_string(L, 1) else "";
        push_workspace_state(L, monitor);
    }
    return 1;
}

// workspace.switch(index | name, monitor_name?) -> bool
lua_workspace_switch :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        monitor := ifx Lua.lua_type(L, 2) == LUA_T_STRING then Lua.to_string(L, 2) else "";
        list := workspaces_on(monitor);
        target: *Workspace;
        if Lua.lua_type(L, 1) == LUA_T_STRING {
            name := Lua.to_string(L, 1);
            for list  if it.name == name { target = it; break; }
        } else {
            index := Lua.luaL_checkinteger(L, 1);
            if index >= 0 && index < list.count  target = list[index];
        }
        if target && app.workspaces {
            ext_workspace_handle_v1_activate(target.handle);
            ext_workspace_manager_v1_commit(app.workspaces);
        }
        Lua.push_bool(L, target != null);
    }
    return 1;
}
