// The seat: pointer, keyboard (xkbcommon, with key repeat and compose), text input and cursors.

Mouse_Button :: enum {
    LEFT   :: 0;
    MIDDLE :: 1;
    RIGHT  :: 2;
}

Input_State :: struct {
    hovered, focused: bool;
    mouse_x, mouse_y: float;
    mouse_down:     [3] bool;
    mouse_pressed:  [3] bool;
    mouse_released: [3] bool;
    wheel_delta:    s32;

    keys_down:     [..] u32;  // Keysyms.
    keys_pressed:  [..] u32;
    keys_released: [..] u32;
    keys_repeat:   [..] u32;
    text_input:    [..] u8;
}

g_input_serial: u32;  // Of the last click or key press: popups grabs and selections want one.

seat_attach :: () {
    wl_seat_add_listener(app.seat, *seat_listener, null);
}

// Milliseconds until a held key repeats again, or -1.
input_next_repeat :: () -> float64 {
    return ifx repeat_key then repeat_at else -1;
}

input_pump_repeat :: (now: float64) {
    if !repeat_key || now < repeat_at || !keyboard_focus || repeat_rate <= 0  return;
    win := keyboard_focus;
    sym := key_symbol(repeat_key);
    if sym  array_add_if_unique(*win.input.keys_repeat, sym);
    append_key_text(win, repeat_key);
    repeat_at = max(repeat_at + 1.0 / repeat_rate, now);
    g_redraw = true;
}

clear_input_edges :: (input: *Input_State) {
    input.mouse_pressed  = .[false, false, false];
    input.mouse_released = .[false, false, false];
    input.wheel_delta    = 0;
    array_reset_keeping_memory(*input.keys_pressed);
    array_reset_keeping_memory(*input.keys_released);
    array_reset_keeping_memory(*input.keys_repeat);
    array_reset_keeping_memory(*input.text_input);
}

has_input_edges :: (input: Input_State) -> bool {
    for input.mouse_pressed   if it  return true;
    for input.mouse_released  if it  return true;
    return input.wheel_delta != 0 || input.keys_pressed.count > 0 || input.keys_released.count > 0
        || input.keys_repeat.count > 0 || input.text_input.count > 0;
}

input_free :: (input: *Input_State) {
    array_free(input.keys_down);
    array_free(input.keys_pressed);
    array_free(input.keys_released);
    array_free(input.keys_repeat);
    array_free(input.text_input);
}

input_forget_surface :: (win: *CWindow) {
    if pointer_focus == win {
        pointer_focus = null;
        cursor_serial = 0;
    }
    if keyboard_focus == win  lose_keyboard(win);
    win.input.hovered = false;
    win.input.mouse_down = .[false, false, false];
}

window_with_keyboard :: () -> *CWindow { return keyboard_focus; }

// The modifiers held right now, as xkb names them.
modifier_active :: (name: string) -> bool {
    if !keyboard_state  return false;
    return xkb_state_mod_name_is_active(keyboard_state, temp_c_string(name), XKB_STATE_MODS_EFFECTIVE) > 0;
}

cursor_shape_for_name :: (name: string) -> u32, bool {
    lower := to_lower_copy(name,, temp);
    if lower == {
        case "default"; #through; case "arrow"; #through; case "left_ptr"; #through;
        case "normal";           return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_DEFAULT, true;
        case "context-menu";     return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_CONTEXT_MENU, true;
        case "pointer"; #through; case "hand"; #through; case "hand2"; #through;
        case "link";             return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_POINTER, true;
        case "progress";         return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_PROGRESS, true;
        case "grab"; #through; case "openhand"; #through;
        case "hand1";            return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_GRAB, true;
        case "grabbing"; #through; case "closedhand"; #through;
        case "fist";             return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_GRABBING, true;
        case "text"; #through; case "ibeam"; #through; case "xterm"; #through;
        case "i-beam";           return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_TEXT, true;
        case "move";             return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_MOVE, true;
        case "fleur"; #through;
        case "all-scroll";       return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_ALL_SCROLL, true;
        case "crosshair"; #through;
        case "cross";            return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_CROSSHAIR, true;
        case "cell"; #through;
        case "plus";             return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_CELL, true;
        case "wait"; #through; case "watch"; #through;
        case "busy";             return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_WAIT, true;
        case "help"; #through; case "question"; #through;
        case "question_arrow";   return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_HELP, true;
        case "not-allowed";      return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_NOT_ALLOWED, true;
        case "no-drop";          return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_NO_DROP, true;
        case "copy";             return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_COPY, true;
        case "alias";            return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_ALIAS, true;
        case "vertical-text";    return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_VERTICAL_TEXT, true;
        case "ew-resize"; #through; case "h-resize"; #through;
        case "sb_h_double_arrow";  return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_EW_RESIZE, true;
        case "col-resize";       return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_COL_RESIZE, true;
        case "ns-resize"; #through; case "v-resize"; #through;
        case "sb_v_double_arrow";  return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_NS_RESIZE, true;
        case "row-resize";       return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_ROW_RESIZE, true;
        case "nesw-resize";      return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_NESW_RESIZE, true;
        case "ne-resize";        return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_NE_RESIZE, true;
        case "sw-resize";        return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_SW_RESIZE, true;
        case "nwse-resize"; #through; case "sizing"; #through;
        case "resize";           return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_NWSE_RESIZE, true;
        case "nw-resize";        return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_NW_RESIZE, true;
        case "se-resize";        return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_SE_RESIZE, true;
        case "n-resize";         return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_N_RESIZE, true;
        case "s-resize";         return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_S_RESIZE, true;
        case "e-resize";         return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_E_RESIZE, true;
        case "w-resize";         return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_W_RESIZE, true;
        case "zoom-in";          return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_ZOOM_IN, true;
        case "zoom-out";         return WP_CURSOR_SHAPE_DEVICE_V1_SHAPE_ZOOM_OUT, true;
    }
    return 0, false;
}

// Shows `win`'s cursor if the pointer is over it. The compositor forgets it on every enter.
cursor_apply :: (win: *CWindow) {
    if pointer_focus != win || !cursor_serial || !pointer  return;
    if win.cursor == "none" || win.cursor == "hidden" {
        wl_pointer_set_cursor(pointer, cursor_serial, null, 0, 0);
        return;
    }
    if !cursor_device  return;
    shape, ok := cursor_shape_for_name(ifx win.cursor then win.cursor else "default");
    if ok  wp_cursor_shape_device_v1_set_shape(cursor_device, cursor_serial, shape);
}

text_input_attach :: () {
    if !app.text_input_manager || !app.seat || text_input  return;
    text_input = zwp_text_input_manager_v3_get_text_input(app.text_input_manager, app.seat);
    zwp_text_input_v3_add_listener(text_input, *text_input_listener, null);
}

input_listeners_init :: () {
    seat_listener.capabilities = (data: *void, seat: *wl_seat, capabilities: u32) #c_call {
        push_context { seat_capabilities(capabilities); }
    };

    pointer_listener.enter = (data: *void, self: *wl_pointer, serial: u32, surface: *wl_surface, x: s32, y: s32) #c_call {
        push_context {
            win := window_for_surface(surface);
            pointer_focus = win;
            cursor_serial = serial;
            if !win  return;
            win.input.hovered = true;
            win.input.mouse_x = x / 256.0;
            win.input.mouse_y = y / 256.0;
            cursor_apply(win);
            window_damaged(win);
        }
    };
    pointer_listener.leave = (data: *void, self: *wl_pointer, serial: u32, surface: *wl_surface) #c_call {
        push_context {
            win := pointer_focus;
            pointer_focus = null;
            cursor_serial = 0;
            if !win  return;
            win.input.hovered = false;
            win.input.mouse_down = .[false, false, false];
            window_damaged(win);
        }
    };
    pointer_listener.motion = (data: *void, self: *wl_pointer, time: u32, x: s32, y: s32) #c_call {
        push_context {
            win := pointer_focus;
            if !win  return;
            win.input.mouse_x = x / 256.0;
            win.input.mouse_y = y / 256.0;
            dragging := false;
            for win.input.mouse_down  if it  dragging = true;
            if win.redraw_on_motion || dragging  window_damaged(win);
        }
    };
    pointer_listener.button = (data: *void, self: *wl_pointer, serial: u32, time: u32, button: u32, state: u32) #c_call {
        push_context {
            win := pointer_focus;
            index := -1;
            if button == 0x110  index = cast(int) Mouse_Button.LEFT;    // BTN_LEFT
            if button == 0x111  index = cast(int) Mouse_Button.RIGHT;
            if button == 0x112  index = cast(int) Mouse_Button.MIDDLE;
            pressed := state == WL_POINTER_BUTTON_STATE_PRESSED;
            if pressed  g_input_serial = serial;
            if !win || index < 0  return;
            win.input.mouse_down[index] = pressed;
            if pressed  win.input.mouse_pressed[index]  = true;
            else        win.input.mouse_released[index] = true;
            window_damaged(win);
        }
    };
    // Wheels send whole notches (value120 or discrete steps), touchpads a distance.
    pointer_listener.axis = (data: *void, self: *wl_pointer, time: u32, axis: u32, value: s32) #c_call {
        if axis != WL_POINTER_AXIS_VERTICAL_SCROLL  return;
        axis_distance += value / 256.0;
        if app.seat_version < 5  { push_context { pointer_frame(); } }
    };
    pointer_listener.axis_discrete = (data: *void, self: *wl_pointer, axis: u32, discrete: s32) #c_call {
        if axis == WL_POINTER_AXIS_VERTICAL_SCROLL  axis_steps120 += discrete * 120;
    };
    pointer_listener.axis_value120 = (data: *void, self: *wl_pointer, axis: u32, value120: s32) #c_call {
        if axis == WL_POINTER_AXIS_VERTICAL_SCROLL  axis_steps120 += value120;
    };
    pointer_listener.frame = (data: *void, self: *wl_pointer) #c_call {
        push_context { pointer_frame(); }
    };

    keyboard_listener.keymap = (data: *void, self: *wl_keyboard, format: u32, fd: s32, size: u32) #c_call {
        push_context {
            defer Posix.close(fd);
            if format != WL_KEYBOARD_KEYMAP_FORMAT_XKB_V1  return;
            mapped := Posix.mmap(null, size, Posix.PROT_READ, Posix.MAP_PRIVATE, fd, 0);
            if mapped == Posix.MAP_FAILED  return;
            defer Posix.munmap(mapped, size);
            keymap := xkb_keymap_new_from_string(xkb, mapped, XKB_KEYMAP_FORMAT_TEXT_V1, 0);
            if !keymap  return;
            if keyboard_state   xkb_state_unref(keyboard_state);
            if keyboard_keymap  xkb_keymap_unref(keyboard_keymap);
            keyboard_keymap = keymap;
            keyboard_state  = xkb_state_new(keymap);
        }
    };
    keyboard_listener.enter = (data: *void, self: *wl_keyboard, serial: u32, surface: *wl_surface, keys: *wl_array) #c_call {
        push_context {
            win := window_for_surface(surface);
            keyboard_focus = win;
            g_input_serial = serial;
            if !win  return;
            win.input.focused = true;
            window_damaged(win);
        }
    };
    keyboard_listener.leave = (data: *void, self: *wl_keyboard, serial: u32, surface: *wl_surface) #c_call {
        push_context {
            if keyboard_focus  lose_keyboard(keyboard_focus);
        }
    };
    keyboard_listener.key = (data: *void, self: *wl_keyboard, serial: u32, time: u32, key: u32, state: u32) #c_call {
        push_context {
            code := key + 8;  // evdev to xkb.
            pressed := state == WL_KEYBOARD_KEY_STATE_PRESSED;
            if pressed  g_input_serial = serial;
            if !pressed && repeat_key == code  repeat_key = 0;

            win := keyboard_focus;
            if !win || !keyboard_keymap  return;
            sym := key_symbol(code);
            if pressed {
                if sym {
                    array_add_if_unique(*win.input.keys_down, sym);
                    array_add_if_unique(*win.input.keys_pressed, sym);
                }
                append_key_text(win, code);
                if repeat_rate > 0 && xkb_keymap_key_repeats(keyboard_keymap, code) {
                    repeat_key = code;
                    repeat_at  = seconds_since_init() + repeat_delay;
                }
            } else if sym {
                array_unordered_remove_by_value(*win.input.keys_down, sym);
                array_add(*win.input.keys_released, sym);
            }
            window_damaged(win);
        }
    };
    keyboard_listener.modifiers = (data: *void, self: *wl_keyboard, serial: u32, depressed: u32, latched: u32, locked: u32, group: u32) #c_call {
        push_context {
            if keyboard_state  xkb_state_update_mask(keyboard_state, depressed, latched, locked, 0, 0, group);
            if keyboard_focus  window_damaged(keyboard_focus);
        }
    };
    keyboard_listener.repeat_info = (data: *void, self: *wl_keyboard, rate: s32, delay: s32) #c_call {
        repeat_rate  = xx rate;
        repeat_delay = delay / 1000.0;
    };

    text_input_listener.enter = (data: *void, self: *zwp_text_input_v3, surface: *wl_surface) #c_call {
        push_context {
            zwp_text_input_v3_enable(self);
            zwp_text_input_v3_commit(self);
        }
    };
    text_input_listener.leave = (data: *void, self: *zwp_text_input_v3, surface: *wl_surface) #c_call {
        push_context {
            zwp_text_input_v3_disable(self);
            zwp_text_input_v3_commit(self);
        }
    };
    text_input_listener.commit_string = (data: *void, self: *zwp_text_input_v3, text: *u8) #c_call {
        push_context {
            array_reset_keeping_memory(*pending_commit);
            if !text  return;
            s := to_string(text);
            for 0..s.count - 1  array_add(*pending_commit, s[it]);
        }
    };
    text_input_listener.done = (data: *void, self: *zwp_text_input_v3, serial: u32) #c_call {
        push_context {
            if keyboard_focus && pending_commit.count {
                for pending_commit  array_add(*keyboard_focus.input.text_input, it);
                window_damaged(keyboard_focus);
            }
            array_reset_keeping_memory(*pending_commit);
        }
    };
}

input_init :: () {
    xkb = xkb_context_new(0);
    locale := Posix.getenv("LC_ALL");
    if !locale || !locale.*  locale = Posix.getenv("LC_CTYPE");
    if !locale || !locale.*  locale = Posix.getenv("LANG");
    if !locale || !locale.*  locale = "C".data;
    table := xkb_compose_table_new_from_locale(xkb, locale, 0);
    if table  compose = xkb_compose_state_new(table, 0);
}

#scope_file

seat_listener:       wl_seat_listener;
pointer_listener:    wl_pointer_listener;
keyboard_listener:   wl_keyboard_listener;
text_input_listener: zwp_text_input_v3_listener;

pointer:       *wl_pointer;
keyboard:      *wl_keyboard;
cursor_device: *wp_cursor_shape_device_v1;
text_input:    *zwp_text_input_v3;

pointer_focus:  *CWindow;
keyboard_focus: *CWindow;
cursor_serial:  u32;

xkb:             *xkb_context;
keyboard_keymap: *xkb_keymap;
keyboard_state:  *xkb_state;
compose:         *xkb_compose_state;

repeat_key:   u32;
repeat_at:    float64;
repeat_rate:  float64 = 25;
repeat_delay: float64 = 0.6;

axis_distance: float;
axis_steps120: s32;
wheel_rest:    float;

pending_commit: [..] u8;

seat_capabilities :: (capabilities: u32) {
    has_pointer  := (capabilities & WL_SEAT_CAPABILITY_POINTER) != 0;
    has_keyboard := (capabilities & WL_SEAT_CAPABILITY_KEYBOARD) != 0;

    if has_pointer && !pointer {
        pointer = wl_seat_get_pointer(app.seat);
        wl_pointer_add_listener(pointer, *pointer_listener, null);
        if app.cursor_shape  cursor_device = wp_cursor_shape_manager_v1_get_pointer(app.cursor_shape, pointer);
    } else if !has_pointer && pointer {
        if cursor_device  wp_cursor_shape_device_v1_destroy(cursor_device);
        cursor_device = null;
        wl_pointer_destroy(pointer);
        pointer = null;
        pointer_focus = null;
    }

    if has_keyboard && !keyboard {
        keyboard = wl_seat_get_keyboard(app.seat);
        wl_keyboard_add_listener(keyboard, *keyboard_listener, null);
    } else if !has_keyboard && keyboard {
        wl_keyboard_destroy(keyboard);
        keyboard = null;
        if keyboard_focus  lose_keyboard(keyboard_focus);
    }
}

lose_keyboard :: (win: *CWindow) {
    keyboard_focus = null;
    repeat_key = 0;
    win.input.focused = false;
    array_reset_keeping_memory(*win.input.keys_down);
    array_reset_keeping_memory(*win.input.keys_repeat);
    window_damaged(win);
}

pointer_frame :: () {
    if axis_steps120  wheel_rest -= axis_steps120 / 120.0;
    else              wheel_rest -= axis_distance / 15.0;
    axis_steps120 = 0;
    axis_distance = 0;

    notches := cast(s32) wheel_rest;
    wheel_rest -= notches;
    if notches && pointer_focus {
        pointer_focus.input.wheel_delta += notches;
        window_damaged(pointer_focus);
    }
}

// The key's symbol without Shift and friends, so "a" stays "a". Keypad keys have their navigation
// meaning there (KP_Home..KP_Delete) and the digit one level up; take the digit, so "kp7" matches
// whether or not NumLock is on.
key_symbol :: (code: u32) -> u32 {
    syms: *u32;
    layout := xkb_state_key_get_layout(keyboard_state, code);
    count := xkb_keymap_key_get_syms_by_level(keyboard_keymap, code, layout, 0, *syms);
    sym := ifx count > 0 then syms.* else 0;
    if sym >= 0xFF95 && sym <= 0xFF9F {
        count = xkb_keymap_key_get_syms_by_level(keyboard_keymap, code, layout, 1, *syms);
        if count > 0  sym = syms.*;
    }
    return sym;
}

append_key_text :: (win: *CWindow, code: u32) {
    if modifier_active("Control") || modifier_active("Mod1") || modifier_active("Mod4")  return;

    buffer: [64] u8;
    length: s32;
    composed := false;
    if compose && xkb_compose_state_feed(compose, xkb_state_key_get_one_sym(keyboard_state, code)) == XKB_COMPOSE_FEED_ACCEPTED {
        status := xkb_compose_state_get_status(compose);
        if status == XKB_COMPOSE_COMPOSING  return;
        if status == XKB_COMPOSE_CANCELLED  { xkb_compose_state_reset(compose); return; }
        if status == XKB_COMPOSE_COMPOSED {
            length = xkb_compose_state_get_utf8(compose, buffer.data, buffer.count);
            xkb_compose_state_reset(compose);
            composed = true;
        }
    }
    if !composed  length = xkb_state_key_get_utf8(keyboard_state, code, buffer.data, buffer.count);

    // Return, Tab, Backspace, Escape and the like are keys, not text.
    if length <= 0 || buffer[0] < 0x20 || buffer[0] == 0x7f  return;
    for 0..min(length, buffer.count - 1) - 1  array_add(*win.input.text_input, buffer[it]);
}
