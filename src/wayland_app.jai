// The connection: globals and outputs.

Output :: struct {
    wl:    *wl_output;
    xdg:   *zxdg_output_v1;
    id:    u32;             // Registry name, to know which one went.
    name:  string;
    description: string;
    scale: s32 = 1;
    x, y, w, h:  s32;       // Logical.
    mm_w, mm_h:  s32;
    mode_w, mode_h, transform: s32;
    ready: bool;
}

App :: struct {
    display:     *wl_display;
    registry:    *wl_registry;
    compositor:  *wl_compositor;
    layer_shell: *zwlr_layer_shell_v1;
    layer_version: u32;
    wm_base:     *xdg_wm_base;
    viewporter:  *wp_viewporter;
    fractional:  *wp_fractional_scale_manager_v1;
    seat:        *wl_seat;
    seat_version: u32;
    cursor_shape:  *wp_cursor_shape_manager_v1;
    output_manager: *zxdg_output_manager_v1;
    text_input_manager: *zwp_text_input_manager_v3;
    data_control:  *ext_data_control_manager_v1;
    data_devices:  *wl_data_device_manager;
    idle_notifier: *ext_idle_notifier_v1;
    idle_inhibit:  *zwp_idle_inhibit_manager_v1;
    lock_manager: *ext_session_lock_manager_v1;
    workspaces:    *ext_workspace_manager_v1;
    outputs:     [..] *Output;
    globals:     [..] string;
}

app: App;

app_connect :: () -> bool {
    wayland_init_interfaces();
    listeners_init();
    surface_listeners_init();
    input_listeners_init();
    clipboard_listeners_init();
    workspace_listeners_init();
    idle_listeners_init();
    session_listeners_init();

    app.display = wl_display_connect(null);
    if !app.display {
        log_error("No Wayland display.");
        return false;
    }
    app.registry = wl_display_get_registry(app.display);
    wl_registry_add_listener(app.registry, *registry_listener, null);
    wl_display_roundtrip(app.display);  // The globals,
    wl_display_roundtrip(app.display);  // then what the outputs and the seat say about themselves.

    if !app.compositor || !app.layer_shell {
        log_error("The compositor needs wl_compositor and wlr-layer-shell.");
        return false;
    }

    if app.output_manager {
        for app.outputs  output_watch_logical(it);
    }
    clipboard_attach();
    text_input_attach();
    wl_display_roundtrip(app.display);

    if !LD.egl_init(app.display) || !context_surface_create() {
        log_error("EGL could not be set up.");
        return false;
    }
    g_monitors_changed = false;
    return true;
}

// Position and size in the compositor's logical space.
output_logical_rect :: (output: *Output) -> s32, s32, s32, s32 {
    if output.w > 0  return output.x, output.y, output.w, output.h;
    w, h := output.mode_w, output.mode_h;
    if output.transform & 1  w, h = h, w;
    return output.x, output.y, w / max(output.scale, 1), h / max(output.scale, 1);
}

output_by_id :: (id: u32) -> *Output {
    for app.outputs  if it.id == id  return it;
    return null;
}

output_by_name :: (name: string) -> *Output {
    for app.outputs  if it.ready && it.name == name  return it;
    return null;
}

output_by_proxy :: (wl: *wl_output) -> *Output {
    for app.outputs  if it.wl == wl  return it;
    return null;
}

#scope_file

registry_listener:   wl_registry_listener;
output_listener:     wl_output_listener;
xdg_output_listener: zxdg_output_v1_listener;
wm_base_listener:    xdg_wm_base_listener;

output_watch_logical :: (output: *Output) {
    if output.xdg  return;
    output.xdg = zxdg_output_manager_v1_get_xdg_output(app.output_manager, output.wl);
    zxdg_output_v1_add_listener(output.xdg, *xdg_output_listener, output);
}

listeners_init :: () {
    registry_listener.global = (data: *void, registry: *wl_registry, name: u32, interface_: *u8, version: u32) #c_call {
        push_context {
            add_global(registry, name, to_string(interface_), version);
        }
    };
    registry_listener.global_remove = (data: *void, registry: *wl_registry, name: u32) #c_call {
        push_context {
            for app.outputs {
                if it.id != name  continue;
                if it.xdg  zxdg_output_v1_destroy(it.xdg);
                wl_output_release(it.wl);
                free(it.name);
                free(it.description);
                free(it);
                remove it;
                g_monitors_changed = true;
            }
        }
    };
    output_listener.geometry = (data: *void, wl: *wl_output, x: s32, y: s32, mm_w: s32, mm_h: s32,
                                subpixel: s32, make: *u8, model: *u8, transform: s32) #c_call {
        output := cast(*Output) data;
        if !output.xdg  output.x, output.y = x, y;
        output.mm_w, output.mm_h = mm_w, mm_h;
        output.transform = transform;
    };
    output_listener.mode = (data: *void, wl: *wl_output, flags: u32, width: s32, height: s32, refresh: s32) #c_call {
        if !(flags & WL_OUTPUT_MODE_CURRENT)  return;
        output := cast(*Output) data;
        output.mode_w, output.mode_h = width, height;
    };
    output_listener.scale = (data: *void, wl: *wl_output, factor: s32) #c_call {
        (cast(*Output) data).scale = factor;
    };
    output_listener.name = (data: *void, wl: *wl_output, name: *u8) #c_call {
        push_context {
            output := cast(*Output) data;
            free(output.name);
            output.name = copy_string(to_string(name));
        }
    };
    output_listener.description = (data: *void, wl: *wl_output, description: *u8) #c_call {
        push_context {
            output := cast(*Output) data;
            free(output.description);
            output.description = copy_string(to_string(description));
        }
    };
    output_listener.done = (data: *void, wl: *wl_output) #c_call {
        (cast(*Output) data).ready = true;
        g_monitors_changed = true;
    };
    xdg_output_listener.logical_position = (data: *void, xdg: *zxdg_output_v1, x: s32, y: s32) #c_call {
        output := cast(*Output) data;
        if output.x != x || output.y != y  g_monitors_changed = true;
        output.x, output.y = x, y;
    };
    xdg_output_listener.logical_size = (data: *void, xdg: *zxdg_output_v1, w: s32, h: s32) #c_call {
        output := cast(*Output) data;
        if output.w != w || output.h != h  g_monitors_changed = true;
        output.w, output.h = w, h;
    };
    wm_base_listener.ping = (data: *void, wm: *xdg_wm_base, serial: u32) #c_call {
        push_context { xdg_wm_base_pong(wm, serial); }
    };
}

add_global :: (registry: *wl_registry, name: u32, interface_: string, version: u32) {
    array_add(*app.globals, sprint("% v%", interface_, version));

    bind :: (registry: *wl_registry, name: u32, interface_: *wl_interface, version: u32) -> *void #expand {
        return wl_registry_bind(registry, name, interface_, version);
    }

    if interface_ == {
        case "wl_compositor";
            app.compositor = xx bind(registry, name, *wl_compositor_interface, min(version, 6));
        case "zwlr_layer_shell_v1";
            app.layer_version = min(version, 4);
            app.layer_shell = xx bind(registry, name, *zwlr_layer_shell_v1_interface, app.layer_version);
        case "xdg_wm_base";
            app.wm_base = xx bind(registry, name, *xdg_wm_base_interface, min(version, 3));
            xdg_wm_base_add_listener(app.wm_base, *wm_base_listener, null);
        case "ext_session_lock_manager_v1";
            app.lock_manager = xx bind(registry, name, *ext_session_lock_manager_v1_interface, 1);
        case "wp_viewporter";
            app.viewporter = xx bind(registry, name, *wp_viewporter_interface, 1);
        case "wp_fractional_scale_manager_v1";
            app.fractional = xx bind(registry, name, *wp_fractional_scale_manager_v1_interface, 1);
        case "wl_seat";
            if app.seat  return;  // Only the first seat.
            app.seat_version = min(version, 8);
            app.seat = xx bind(registry, name, *wl_seat_interface, app.seat_version);
            seat_attach();
        case "wp_cursor_shape_manager_v1";
            app.cursor_shape = xx bind(registry, name, *wp_cursor_shape_manager_v1_interface, 1);
        case "zxdg_output_manager_v1";
            app.output_manager = xx bind(registry, name, *zxdg_output_manager_v1_interface, min(version, 3));
        case "zwp_text_input_manager_v3";
            app.text_input_manager = xx bind(registry, name, *zwp_text_input_manager_v3_interface, 1);
        case "ext_data_control_manager_v1";
            app.data_control = xx bind(registry, name, *ext_data_control_manager_v1_interface, 1);
        case "wl_data_device_manager";
            app.data_devices = xx bind(registry, name, *wl_data_device_manager_interface, min(version, 3));
        case "ext_idle_notifier_v1";
            app.idle_notifier = xx bind(registry, name, *ext_idle_notifier_v1_interface, 1);
        case "zwp_idle_inhibit_manager_v1";
            app.idle_inhibit = xx bind(registry, name, *zwp_idle_inhibit_manager_v1_interface, 1);
        case "ext_workspace_manager_v1";
            app.workspaces = xx bind(registry, name, *ext_workspace_manager_v1_interface, 1);
            workspace_attach();
        case "wl_output";
            output := New(Output);
            output.id = name;
            output.wl = xx bind(registry, name, *wl_output_interface, min(version, 4));
            wl_output_add_listener(output.wl, *output_listener, output);
            array_add(*app.outputs, output);
            if app.output_manager  output_watch_logical(output);
    }
}
