// The Wayland side of a window: a layer-shell surface or an xdg popup, with an EGL window.

Surface :: struct {
    wl:       *wl_surface;
    layer:    *zwlr_layer_surface_v1;
    xdg:      *xdg_surface;
    popup:    *xdg_popup;
    lock:     *ext_session_lock_surface_v1;
    viewport: *wp_viewport;
    fraction: *wp_fractional_scale_v1;
    callback: *wl_callback;  // Set while the compositor owes us a frame.
    inhibitor: *zwp_idle_inhibitor_v1;

    window:    LD.Window;
    output_id: u32;          // The output it was last shown on, 0 before that.

    width, height: s32;      // Logical size.
    scale: float = 1;
    configured, closed: bool;
    opaque_w, opaque_h: s32; // size the opaque region was set for
}

default_scale :: () -> float {
    scale: s32 = 1;
    for app.outputs  scale = max(scale, it.scale);
    return xx scale;
}

surface_create_layer :: (win: *CWindow) -> bool {
    output: *Output;
    if win.monitor_name {
        output = output_by_name(win.monitor_name);
        if !output  return false;
    }

    surface := surface_new(win);
    if output  surface.scale = xx output.scale;
    surface.width  = win.want_w;
    surface.height = win.want_h;

    wl_output_proxy: *wl_output;
    if output {
        wl_output_proxy = output.wl;
        surface.output_id = output.id;
    }
    surface.layer = zwlr_layer_shell_v1_get_layer_surface(app.layer_shell, surface.wl, wl_output_proxy, win.layer, temp_c_string(win.namespace));
    zwlr_layer_surface_v1_add_listener(surface.layer, *layer_listener, win);
    win.surface = surface;
    surface_apply_layer_state(win);
    wl_surface_commit(surface.wl);  // Asks for the first configure.
    return true;
}

// No first commit: a lock surface may only ever be committed with a buffer of the configured size.
surface_create_lock :: (win: *CWindow) -> bool {
    output := output_by_name(win.monitor_name);
    if !output && !win.monitor_name && app.outputs.count  output = app.outputs[0];
    if !g_lock || !output  return false;
    // A second one on the same output is a protocol error, which would end the connection.
    for g_windows  if it && it != win && it.surface && it.surface.lock && it.surface.output_id == output.id {
        log_error("monitor % already has a lock window\n", output.name);
        return false;
    }

    surface := surface_new(win);
    surface.scale     = xx output.scale;
    surface.output_id = output.id;
    surface.lock = ext_session_lock_v1_get_lock_surface(g_lock, surface.wl, output.wl);
    ext_session_lock_surface_v1_add_listener(surface.lock, *lock_surface_listener, win);
    win.surface = surface;
    return true;
}

// Size, anchors, margins, exclusive zone, keyboard. Takes effect with the next commit.
surface_apply_layer_state :: (win: *CWindow) {
    surface := win.surface;
    if !surface || !surface.layer  return;

    horizontal := ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT | ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT;
    vertical   := ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP  | ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM;
    width  := win.want_w;
    height := win.want_h;
    if width  == 0 && (win.anchors & horizontal) != horizontal  width  = DEFAULT_WIDTH;
    if height == 0 && (win.anchors & vertical)   != vertical    height = DEFAULT_HEIGHT;

    zwlr_layer_surface_v1_set_size(surface.layer, xx width, xx height);
    zwlr_layer_surface_v1_set_anchor(surface.layer, win.anchors);
    m := win.margins;
    zwlr_layer_surface_v1_set_margin(surface.layer, m.top, m.right, m.bottom, m.left);

    exclusive := win.exclusive;
    if win.exclusive_auto {
        // The thickness along the one edge the bar belongs to.
        top    := (win.anchors & ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP) != 0;
        bottom := (win.anchors & ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM) != 0;
        left   := (win.anchors & ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT) != 0;
        right  := (win.anchors & ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT) != 0;
        if      top != bottom && left == right  exclusive = height;
        else if left != right && top == bottom  exclusive = width;
        else if top != bottom                   exclusive = height;
        else                                    exclusive = 0;
    }
    zwlr_layer_surface_v1_set_exclusive_zone(surface.layer, exclusive);

    keyboard := win.keyboard;
    if keyboard == .ON_DEMAND && app.layer_version < 4  keyboard = .NONE;
    zwlr_layer_surface_v1_set_keyboard_interactivity(surface.layer, cast(u32) keyboard);
}

surface_create_popup :: (win: *CWindow, grab_serial: u32) -> bool {
    parent := win.parent.surface;
    if !app.wm_base || !parent || !parent.configured  return false;

    surface := surface_new(win);
    surface.scale  = parent.scale;
    surface.width  = win.want_w;
    surface.height = win.want_h;

    positioner := xdg_wm_base_create_positioner(app.wm_base);
    p := win.popup;
    xdg_positioner_set_size(positioner, win.want_w, win.want_h);
    xdg_positioner_set_anchor_rect(positioner, p.x, p.y, max(p.w, 1), max(p.h, 1));
    xdg_positioner_set_anchor(positioner, p.anchor);
    xdg_positioner_set_gravity(positioner, p.gravity);
    xdg_positioner_set_offset(positioner, p.offset_x, p.offset_y);
    xdg_positioner_set_constraint_adjustment(positioner,
        XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_SLIDE_X | XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_SLIDE_Y |
        XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_FLIP_X  | XDG_POSITIONER_CONSTRAINT_ADJUSTMENT_FLIP_Y);

    surface.xdg = xdg_wm_base_get_xdg_surface(app.wm_base, surface.wl);
    xdg_surface_add_listener(surface.xdg, *xdg_surface_listener_, win);
    surface.popup = xdg_surface_get_popup(surface.xdg, parent.xdg, positioner);  // No xdg parent on a layer surface;
    xdg_popup_add_listener(surface.popup, *popup_listener, win);
    if parent.layer  zwlr_layer_surface_v1_get_popup(parent.layer, surface.popup);  // the layer shell adopts it here.
    xdg_positioner_destroy(positioner);

    if grab_serial && app.seat  xdg_popup_grab(surface.popup, app.seat, grab_serial);
    win.surface = surface;
    wl_surface_commit(surface.wl);
    return true;
}

surface_destroy :: (win: *CWindow) {
    surface := win.surface;
    if !surface  return;
    win.surface = null;

    input_forget_surface(win);
    if surface.inhibitor  zwp_idle_inhibitor_v1_destroy(surface.inhibitor);
    if surface.callback   wl_callback_destroy(surface.callback);
    if surface.window.egl_window {
        LD.egl_window_destroy(*surface.window);
        context_surface_bind();
    }
    if surface.fraction  wp_fractional_scale_v1_destroy(surface.fraction);
    if surface.viewport  wp_viewport_destroy(surface.viewport);
    if surface.popup     xdg_popup_destroy(surface.popup);
    if surface.xdg       xdg_surface_destroy(surface.xdg);
    if surface.layer     zwlr_layer_surface_v1_destroy(surface.layer);
    if surface.lock      ext_session_lock_surface_v1_destroy(surface.lock);
    wl_surface_destroy(surface.wl);
    free(surface);
}

surface_ready :: (win: *CWindow) -> bool {
    return win.surface != null && win.surface.configured && !win.surface.callback;
}

// Points Simp at the window, sized for its current size and scale.
surface_bind :: (win: *CWindow) {
    surface := win.surface;
    width  := max(cast(s32) (surface.width  * surface.scale + 0.5), 1);
    height := max(cast(s32) (surface.height * surface.scale + 0.5), 1);
    if !surface.window.egl_window {
        LD.egl_window_create(*surface.window, surface.wl, width, height);
    } else if width != surface.window.width || height != surface.window.height {
        LD.egl_window_resize(*surface.window, width, height);
    }

    // The buffer is in real pixels; the viewport says how large that is on screen.
    if surface.viewport  wp_viewport_set_destination(surface.viewport, surface.width, surface.height);
    else                 wl_surface_set_buffer_scale(surface.wl, cast(s32) surface.scale);

    target_window(*surface.window, surface.scale);

    // Lets the compositor skip blending, and drawing what is underneath. Takes effect with the commit.
    if win.opaque && (surface.opaque_w != surface.width || surface.opaque_h != surface.height) {
        region := wl_compositor_create_region(app.compositor);
        wl_region_add(region, 0, 0, surface.width, surface.height);
        wl_surface_set_opaque_region(surface.wl, region);
        wl_region_destroy(region);
        surface.opaque_w, surface.opaque_h = surface.width, surface.height;
    }
}

surface_commit_frame :: (win: *CWindow) {
    surface := win.surface;
    surface.callback = wl_surface_frame(surface.wl);
    wl_callback_add_listener(surface.callback, *frame_listener, win);
    Simp.swap_buffers(*surface.window);  // Commits the surface.
}

target_window :: (window: *LD.Window, scale: float) {
    Simp.set_render_target(window);
    Simp.update_window(window);
    Simp.set_projection_scale(scale);
}

// A surface nobody sees. The GL context is current on it from the start, so textures and
// buffers work before the first window is configured, and drawing into a window that is not
// ready for a frame goes there and is dropped.
context_surface_create :: () -> bool {
    scratch_surface = wl_compositor_create_surface(app.compositor);
    LD.egl_window_create(*scratch_window, scratch_surface, 1, 1);
    target_window(*scratch_window, 1);
    return scratch_window.egl_surface != null;
}

context_surface_bind :: () {
    target_window(*scratch_window, 1);
}

#scope_file

scratch_surface: *wl_surface;
scratch_window:  LD.Window;

layer_listener:        zwlr_layer_surface_v1_listener;
surface_listener:      wl_surface_listener;
fraction_listener:     wp_fractional_scale_v1_listener;
frame_listener:        wl_callback_listener;
xdg_surface_listener_: xdg_surface_listener;
popup_listener:        xdg_popup_listener;
lock_surface_listener: ext_session_lock_surface_v1_listener;

surface_new :: (win: *CWindow) -> *Surface {
    surface := New(Surface);
    surface.scale = default_scale();
    surface.wl    = wl_compositor_create_surface(app.compositor);
    wl_surface_add_listener(surface.wl, *surface_listener, win);
    if app.viewporter && app.fractional {
        surface.viewport = wp_viewporter_get_viewport(app.viewporter, surface.wl);
        surface.fraction = wp_fractional_scale_manager_v1_get_fractional_scale(app.fractional, surface.wl);
        wp_fractional_scale_v1_add_listener(surface.fraction, *fraction_listener, win);
    }
    return surface;
}

#scope_export

surface_listeners_init :: () {
    layer_listener.configure = (data: *void, layer: *zwlr_layer_surface_v1, serial: u32, width: u32, height: u32) #c_call {
        push_context {
            win := cast(*CWindow) data;
            zwlr_layer_surface_v1_ack_configure(layer, serial);
            surface := win.surface;
            if width   surface.width  = xx width;
            if height  surface.height = xx height;
            surface.configured = true;
            window_damaged(win);
        }
    };
    layer_listener.closed = (data: *void, layer: *zwlr_layer_surface_v1) #c_call {
        (cast(*CWindow) data).surface.closed = true;
    };
    lock_surface_listener.configure = (data: *void, lock: *ext_session_lock_surface_v1, serial: u32, width: u32, height: u32) #c_call {
        push_context {
            win := cast(*CWindow) data;
            ext_session_lock_surface_v1_ack_configure(lock, serial);
            win.surface.width  = xx width;
            win.surface.height = xx height;
            win.surface.configured = true;
            window_damaged(win);
        }
    };
    xdg_surface_listener_.configure = (data: *void, xdg: *xdg_surface, serial: u32) #c_call {
        push_context {
            win := cast(*CWindow) data;
            xdg_surface_ack_configure(xdg, serial);
            win.surface.configured = true;
            window_damaged(win);
        }
    };
    popup_listener.configure = (data: *void, popup: *xdg_popup, x: s32, y: s32, width: s32, height: s32) #c_call {
        surface := (cast(*CWindow) data).surface;
        if width  > 0  surface.width  = width;
        if height > 0  surface.height = height;
    };
    popup_listener.popup_done = (data: *void, popup: *xdg_popup) #c_call {
        push_context {
            win := cast(*CWindow) data;
            win.quit = true;
            g_redraw = true;
        }
    };
    surface_listener.enter = (data: *void, wl: *wl_surface, output: *wl_output) #c_call {
        push_context {
            win := cast(*CWindow) data;
            found := output_by_proxy(output);
            if !found || !win.surface  return;
            win.surface.output_id = found.id;
            if !win.surface.fraction && app.compositor {
                win.surface.scale = xx found.scale;
                window_damaged(win);
            }
        }
    };
    // Compositors without fractional scaling still say which whole scale to use.
    surface_listener.preferred_buffer_scale = (data: *void, wl: *wl_surface, factor: s32) #c_call {
        win := cast(*CWindow) data;
        surface := win.surface;
        if surface && !surface.fraction && surface.scale != factor {
            surface.scale = xx factor;
            push_context { window_damaged(win); }
        }
    };
    fraction_listener.preferred_scale = (data: *void, fraction: *wp_fractional_scale_v1, scale: u32) #c_call {
        win := cast(*CWindow) data;
        win.surface.scale = cast(float) scale / 120;
        push_context { window_damaged(win); }
    };
    frame_listener.done = (data: *void, callback: *wl_callback, time: u32) #c_call {
        push_context {
            win := cast(*CWindow) data;
            wl_callback_destroy(callback);
            if win.surface  win.surface.callback = null;
            if win.missed_frame {
                win.missed_frame = false;
                g_redraw = true;
            }
        }
    };
}
