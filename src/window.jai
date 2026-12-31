// The Lua `window`, `monitor`, `mouse`, `key` and `clipboard` modules.

DEFAULT_TARGET_FPS :: 60;
DEFAULT_WIDTH      :: 800;
DEFAULT_HEIGHT     :: 600;

LUA_REGISTRYINDEX :: -10000;
LUA_T_NIL         :: 0;
LUA_T_BOOLEAN     :: 1;
LUA_T_NUMBER      :: 3;
LUA_T_STRING      :: 4;
LUA_T_TABLE       :: 5;
WINDOW_MT_KEY     :: "cwindow.metatable";

Coord_System :: enum {
    PIXELS;
    NORMALIZED; // 0..1 across the window; evaluated against the live size
}

// Values of zwlr_layer_surface_v1.keyboard_interactivity.
Keyboard_Mode :: enum u32 {
    NONE      :: 0;
    EXCLUSIVE :: 1;
    ON_DEMAND :: 2;
}

Input_Region :: enum {
    ALL;
    NONE;
    RECTS;
}

Margins :: struct {
    top, right, bottom, left: s32;
}

Rect :: struct {
    x, y, w, h: s32;
}

Popup_Placement :: struct {
    x, y, w, h: s32;         // The rectangle of the parent it opens from.
    anchor, gravity: u32;    // Which point of that rectangle, and which way it grows.
    offset_x, offset_y: s32;
    grab: bool;              // Takes the keyboard and closes on a click outside.
}

CWindow :: struct {
    id:      s64;
    surface: *Surface;       // null while hidden or waiting for its monitor
    parent:  *CWindow;       // popups only
    popup:   Popup_Placement;

    want_w, want_h: s32;     // 0 stretches between two anchored edges
    width, height:  s64;     // what the compositor gave it
    layer:          u32;
    is_lock:        bool;  // A session lock surface; layer and anchors do not apply.
    anchors:        u32;
    margins:        Margins;
    exclusive:      s32;
    exclusive_auto: bool;
    keyboard:       Keyboard_Mode;
    namespace:      string;
    monitor_name:   string;  // "" lets the compositor choose
    closed_on:      u32;     // the output it was on when the compositor closed it

    coords:        Coord_System;
    cursor:        string;
    input_region:  Input_Region;
    input_rects:   [..] Rect;
    inhibit_idle:  bool;
    input:         Input_State;

    quit:         bool;
    hidden:       bool;
    drawing:      bool;
    on_screen:    bool;      // this frame goes to the surface, not to the scratch one
    missed_frame: bool;      // drawn while the compositor still owed a frame

    fps:              s64 = -1;    // -1 follows window.set_fps, 0 is unlimited
    next_frame:       float64;     // no frame is shown before this
    redraw_on_motion: bool = true;
    opaque:           bool;
}

g_windows:          [..] *CWindow; // handle = index + 1, null = free slot
g_active_window_id: s64;           // 0 = none
g_target_fps:       s64 = DEFAULT_TARGET_FPS;
g_ever_had_window:  bool;
g_app_quit:         bool;

window_damaged :: (win: *CWindow) {
    surface := win.surface;
    if surface && surface.configured {
        win.width  = surface.width;
        win.height = surface.height;
    }
    g_redraw = true;
}

window_for_surface :: (wl: *wl_surface) -> *CWindow {
    for win: g_windows  if win && win.surface && win.surface.wl == wl  return win;
    return null;
}

// Creates the Wayland surface. False when the monitor it belongs on is not there.
window_map :: (win: *CWindow) -> bool {
    if win.surface || win.quit || win.hidden  return true;
    if win.parent  return surface_create_popup(win, ifx win.popup.grab then g_input_serial else 0);
    if win.is_lock {
        if !surface_create_lock(win)  return false;
    } else if !surface_create_layer(win) {
        return false;
    }
    window_apply_input_region(win);
    idle_apply_inhibitor(win);
    return true;
}

// Popups have to go before what they hang from, the newest first.
window_close_children :: (win: *CWindow) {
    for < g_windows {
        if !it || it.parent != win  continue;
        it.quit = true;
        window_close_children(it);
        surface_destroy(it);
    }
}

window_unmap :: (win: *CWindow) {
    window_close_children(win);
    surface_destroy(win);
    g_redraw = true;
}

window_close :: (win: *CWindow) {
    win.quit = true;
    window_unmap(win);
}

window_set_input_region :: (win: *CWindow, region: Input_Region) {
    win.input_region = region;
    window_apply_input_region(win);
    if win.surface && win.surface.configured  wl_surface_commit(win.surface.wl);
}

window_apply_input_region :: (win: *CWindow) {
    if !win.surface  return;
    if win.input_region == .ALL {
        wl_surface_set_input_region(win.surface.wl, null);
        return;
    }
    region := wl_compositor_create_region(app.compositor);
    if win.input_region == .RECTS {
        for win.input_rects  wl_region_add(region, it.x, it.y, it.w, it.h);
    }
    wl_surface_set_input_region(win.surface.wl, region);
    wl_region_destroy(region);
}

// Pushes changed size, anchors and so on to the compositor.
window_layer_changed :: (win: *CWindow) {
    if !win.surface || !win.surface.layer  return;
    surface_apply_layer_state(win);
    wl_surface_commit(win.surface.wl);
    g_redraw = true;
}

window_register :: (win: *CWindow) -> s64 {
    slot := -1;
    for g_windows if !it { slot = it_index; break; }
    if slot < 0 {
        array_add(*g_windows, win);
        slot = g_windows.count - 1;
    } else {
        g_windows[slot] = win;
    }
    win.id = slot + 1;
    if !win.parent  g_ever_had_window = true;
    if g_active_window_id == 0 {
        g_active_window_id = win.id;
        shaders_poll_reload();
    }
    return win.id;
}

window_free :: (win: *CWindow) {
    window_unmap(win);
    for g_windows  if it && it.parent == win  it.parent = null;
    input_free(*win.input);
    array_free(win.input_rects);
    free(win.namespace);
    free(win.monitor_name);
    free(win.cursor);
    free(win);
}

window_destroy_slot :: (id: s64) {
    win := window_get(id);
    if !win return;
    window_free(win);
    g_windows[id - 1] = null;
    if g_active_window_id == id {
        g_active_window_id = 0;
        for g_windows  if it && !it.quit { g_active_window_id = it.id; break; }
    }
}

windows_destroy_all :: () {
    for < g_windows  if it  window_destroy_slot(it.id);
    array_reset(*g_windows);
}

// After events: takes down what the compositor dismissed, and puts windows back when their
// monitor returns.
windows_reap :: () {
    for < g_windows {
        win := it;
        if !win  continue;
        if win.quit { if win.surface  window_unmap(win); continue; }

        surface_output_lost := win.surface && win.surface.output_id && !output_by_id(win.surface.output_id);
        if win.surface && (win.surface.closed || surface_output_lost) {
            output_id := win.surface.output_id;
            was_closed := win.surface.closed;
            window_unmap(win);
            // The close may come before the news that its monitor is gone.
            if was_closed wl_display_roundtrip(app.display);
            // A compositor can close a layer surface without removing its output (for example
            // while switching VTs). Keep the window and recreate its surface in that case.
            if output_id && !output_by_id(output_id) win.closed_on = output_id;
            else                                  win.closed_on = 0;
            if win.is_lock && output_id && !output_by_id(output_id) win.quit = true;
        }
        // Lock surfaces get no `closed`; they just lose their monitor. The script makes new ones.
        if win.is_lock {
            if win.surface && !output_by_id(win.surface.output_id) {
                window_unmap(win);
                win.quit = true;
            }
            continue;
        }
        output_available := app.outputs.count > 0;
        if win.monitor_name.count output_available = output_by_name(win.monitor_name) != null;
        if !win.surface && !win.hidden && !win.parent && (!win.closed_on || output_available) {
            if window_map(win)  win.closed_on = 0;
        }
    }
}

begin_drawing :: (win: *CWindow) {
    now := seconds_since_init();
    ready := surface_ready(win);
    win.on_screen = ready && window_due(win, now);
    if ready && !win.on_screen  g_redraw = true; // too early for its fps: again later

    if win.on_screen {
        rate := window_fps(win);
        if rate > 0 {
            interval := 1.0 / cast(float64) rate;
            win.next_frame = min(max(win.next_frame + interval, now), now + interval);
        }
        surface_bind(win);
        window_damaged_size(win);
    } else {
        context_surface_bind();
        if win.surface && win.surface.callback  win.missed_frame = true;
    }
    win.drawing = true;
}

window_damaged_size :: (win: *CWindow) {
    win.width  = win.surface.width;
    win.height = win.surface.height;
}

end_drawing :: (win: *CWindow) {
    draw_error_banner(win, false);
    Simp.immediate_flush();
    win.drawing = false;
    if win.on_screen  surface_commit_frame(win);
    win.on_screen = false;
}

// Simp's target when no buffer is being drawn into.
window_target_apply :: (win: *CWindow) {
    if win && win.on_screen && win.surface  target_window(*win.surface.window, win.surface.scale);
    else                                    context_surface_bind();
}

// Pixels per logical unit for what is drawn now.
window_scale :: () -> float {
    win := window_get_active();
    if win && win.surface  return win.surface.scale;
    return default_scale();
}

parse_mouse_button :: (name: string) -> Mouse_Button, bool {
    if name == {
        case "left";   return .LEFT,   true;
        case "middle"; return .MIDDLE, true;
        case "right";  return .RIGHT,  true;
    }
    return .LEFT, false;
}


is_bare_modifier_name :: (name: string) -> bool {
    lower := to_lower_copy(name,, temp);
    return lower == "shift" || lower == "ctrl" || lower == "control" || lower == "alt" ||
           lower == "meta" || lower == "super" || lower == "win" || lower == "windows" ||
           lower == "cmd" || lower == "command";
}


window_get :: (id: s64) -> *CWindow {
    if id < 1 || id > g_windows.count return null;
    return g_windows[id - 1];
}

window_get_active :: () -> *CWindow {
    return window_get(g_active_window_id);
}

window_has_active :: () -> bool {
    return window_get_active() != null;
}

window_any_open :: () -> bool {
    for win: g_windows {
        if win && !win.quit return true;
    }
    return false;
}

window_collect_live :: (out: *[..] *CWindow) {
    for win: g_windows {
        if win array_add(out, win);
    }
}

window_get_focused_or_active :: () -> *CWindow {
    for win: g_windows {
        if win && !win.quit && win.input.focused return win;
    }
    return window_get_active();
}

parse_keysym :: (name: string) -> u32 {
    lower := to_lower_copy(name,, temp);
    xkb_name: string;
    if lower == {
        case "esc";       #through;
        case "escape";    xkb_name = "Escape";
        case "enter";     #through;
        case "return";    xkb_name = "Return";
        case "kp_enter";  #through;
        case "keypadenter"; xkb_name = "KP_Enter";
        case "space";     #through;
        case "spacebar";  xkb_name = "space";
        case "backtab";   xkb_name = "ISO_Left_Tab";
        case "backspace"; #through;
        case "bksp";      #through;
        case "back";      xkb_name = "BackSpace";
        case "del";       xkb_name = "Delete";
        case "ins";       xkb_name = "Insert";
        case "arrowleft"; #through;
        case "leftarrow"; xkb_name = "Left";
        case "arrowright"; #through;
        case "rightarrow"; xkb_name = "Right";
        case "arrowup";   #through;
        case "uparrow";   xkb_name = "Up";
        case "arrowdown"; #through;
        case "downarrow"; xkb_name = "Down";
        case "pageup";    #through;
        case "page_up";   #through;
        case "pgup";      xkb_name = "Prior";
        case "pagedown";  #through;
        case "page_down"; #through;
        case "pgdn";      xkb_name = "Next";
        case "shift";     #through;
        case "lshift";    xkb_name = "Shift_L";
        case "rshift";    xkb_name = "Shift_R";
        case "ctrl";      #through;
        case "control";   #through;
        case "lctrl";     xkb_name = "Control_L";
        case "rctrl";     xkb_name = "Control_R";
        case "alt";       #through;
        case "lalt";      xkb_name = "Alt_L";
        case "ralt";      xkb_name = "Alt_R";
        case "meta";      #through;
        case "lmeta";     xkb_name = "Meta_L";
        case "rmeta";     xkb_name = "Meta_R";
        case "super";     #through;
        case "win";       #through;
        case "windows";   #through;
        case "cmd";       #through;
        case "command";   #through;
        case "lsuper";    xkb_name = "Super_L";
        case "rsuper";    xkb_name = "Super_R";
        case "capslock";  #through;
        case "caps";      xkb_name = "Caps_Lock";
        case "numlock";   xkb_name = "Num_Lock";
        case "scrolllock"; xkb_name = "Scroll_Lock";
        case "printscreen"; #through;
        case "sysrq";     xkb_name = "Print";
        case "kp_sub";    xkb_name = "KP_Subtract";
        case "kp_mul";    xkb_name = "KP_Multiply";
        case "kp_div";    xkb_name = "KP_Divide";
        case "kp_period"; xkb_name = "KP_Decimal";
        case;
            // "kp0" is KP_0 to xkb. Keys report their unshifted symbol, so "A" means `a`.
            if lower.count == 3 && begins_with(lower, "kp") && lower[2] >= #char "0" && lower[2] <= #char "9"
                xkb_name = tprint("KP_%", slice(lower, 2, 1));
            else
                xkb_name = ifx name.count == 1 then lower else name;
    }
    sym := xkb_keysym_from_name(temp_c_string(xkb_name), XKB_KEYSYM_NO_FLAGS);
    if !sym  sym = xkb_keysym_from_name(temp_c_string(xkb_name), XKB_KEYSYM_CASE_INSENSITIVE);
    return sym;
}

// "shift", "ctrl", "alt", "super" name both keys of the pair.
key_pair_other :: (sym: u32) -> u32 {
    if sym == {
        case 0xFFE1; return 0xFFE2;  // Shift_L, Shift_R
        case 0xFFE3; return 0xFFE4;  // Control
        case 0xFFE7; return 0xFFE8;  // Meta
        case 0xFFE9; return 0xFFEA;  // Alt
        case 0xFFEB; return 0xFFEC;  // Super
    }
    return 0;
}

modifier_for_name :: (name: string) -> string, bool {
    lower := to_lower_copy(name,, temp);
    if lower == {
        case "shift";     return "Shift", true;
        case "ctrl";      #through;
        case "control";   return "Control", true;
        case "alt";       #through;
        case "mod1";      return "Mod1", true;
        case "super";     #through;
        case "meta";      #through;
        case "win";       #through;
        case "windows";   #through;
        case "cmd";       #through;
        case "command";   #through;
        case "mod4";      return "Mod4", true;
        case "altgr";     #through;
        case "mod5";      return "Mod5", true;
        case "caps";      #through;
        case "capslock";  #through;
        case "lock";      return "Lock", true;
        case "num";       #through;
        case "numlock";   #through;
        case "mod2";      return "Mod2", true;
        case "mod3";      return "Mod3", true;
    }
    return "", false;
}

// win:has_mod("shift", "ctrl", ...) -> true when all named modifiers are currently held.
// Modifiers are only known while the window has the keyboard.
lua_win_has_mod :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        argc := Lua.lua_gettop(L);
        held := argc >= 2 && win != null && win.input.focused;
        for i: 2..argc {
            name := Lua.check_string(L, i);
            modifier, ok := modifier_for_name(name);
            if !ok log_error("win:has_mod: unknown modifier '%'\n", name);
            held &&= ok && modifier_active(modifier);
        }
        Lua.push_bool(L, held);
    }
    return 1;
}

lua_push_string :: (L: *Lua.lua_State, s: string) {
    Lua.lua_pushlstring(L, s.data, cast(u64) s.count);
}

push_monitor_table :: (L: *Lua.lua_State, output: *Output, id: s64) {
    x, y, w, h := output_logical_rect(output);
    Lua.lua_createtable(L, 0, 11);
    Lua.lua_pushinteger(L, id);            Lua.set_field(L, -2, "id");
    Lua.lua_pushinteger(L, x);             Lua.set_field(L, -2, "x");
    Lua.lua_pushinteger(L, y);             Lua.set_field(L, -2, "y");
    Lua.lua_pushinteger(L, w);             Lua.set_field(L, -2, "w");
    Lua.lua_pushinteger(L, h);             Lua.set_field(L, -2, "h");
    Lua.lua_pushinteger(L, output.mm_w);   Lua.set_field(L, -2, "mm_w");
    Lua.lua_pushinteger(L, output.mm_h);   Lua.set_field(L, -2, "mm_h");
    Lua.push_bool(L, id == 1);             Lua.set_field(L, -2, "primary");
    Lua.lua_pushinteger(L, output.scale);  Lua.set_field(L, -2, "scale");
    lua_push_string(L, output.name);        Lua.set_field(L, -2, "name");
    lua_push_string(L, output.description); Lua.set_field(L, -2, "description");
}

// monitor.get_all() -> { { id, x, y, w, h, mm_w, mm_h, primary, scale, name, description }, ... }
lua_monitor_get_all :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        Lua.lua_createtable(L, cast(s32) app.outputs.count, 0);
        for app.outputs {
            push_monitor_table(L, it, it_index + 1);
            Lua.lua_rawseti(L, -2, cast(s32) (it_index + 1));
        }
    }
    return 1;
}

// Wayland has no primary monitor; this is the first one the compositor announced.
lua_monitor_get_primary :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        if app.outputs.count  push_monitor_table(L, app.outputs[0], 1);
        else                  Lua.lua_pushnil(L);
    }
    return 1;
}

// opts.monitor: a number, a name, "primary", or a table from `monitor`. Returns the name,
// "" when the option is absent, and whether it named a monitor that exists.
resolve_monitor_option :: (L: *Lua.lua_State, opts_idx: s32) -> string, bool {
    push_table_field(L, opts_idx, "monitor");
    defer Lua.lua_pop(L, 1);

    t := Lua.lua_type(L, -1);
    if t == LUA_T_NIL return "", true;

    if t == LUA_T_NUMBER {
        index := cast(s64) Lua.lua_tointeger(L, -1);
        if index < 1 || index > app.outputs.count {
            log_error("window.create: monitor index % is out of range (1..%)\n", index, app.outputs.count);
            return "", false;
        }
        return app.outputs[index - 1].name, true;
    }

    name: string;
    if t == LUA_T_STRING      name = Lua.to_string(L, -1);
    else if t == LUA_T_TABLE  name = opt_table_string(L, -1, "name", "");
    if name == "primary" && app.outputs.count  return app.outputs[0].name, true;
    output := output_by_name(name);
    if output  return output.name, true;
    log_error("window.create: unknown monitor '%'\n", name);
    return "", false;
}

parse_layer :: (name: string) -> u32, bool {
    if name == {
        case "background"; return ZWLR_LAYER_SHELL_V1_LAYER_BACKGROUND, true;
        case "bottom";     return ZWLR_LAYER_SHELL_V1_LAYER_BOTTOM, true;
        case "top";        return ZWLR_LAYER_SHELL_V1_LAYER_TOP, true;
        case "overlay";    return ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY, true;
    }
    log_error("unknown layer '%' (background, bottom, top or overlay)\n", name);
    return ZWLR_LAYER_SHELL_V1_LAYER_TOP, false;
}

parse_anchor :: (name: string) -> u32 {
    if name == {
        case "top";    return ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP;
        case "bottom"; return ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM;
        case "left";   return ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT;
        case "right";  return ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT;
        case "all";    return 15;
    }
    log_error("unknown anchor '%' (top, bottom, left, right or all)\n", name);
    return 0;
}

// The string, or list of strings, on top of the stack.
anchors_from_value :: (L: *Lua.lua_State) -> u32 {
    anchors: u32;
    t := Lua.lua_type(L, -1);
    if t == LUA_T_STRING  return parse_anchor(Lua.to_string(L, -1));
    if t == LUA_T_TABLE {
        for 1..cast(s64) Lua.lua_objlen(L, -1) {
            Lua.lua_rawgeti(L, -1, cast(s32) it);
            if Lua.lua_type(L, -1) == LUA_T_STRING  anchors |= parse_anchor(Lua.to_string(L, -1));
            Lua.lua_pop(L, 1);
        }
    }
    return anchors;
}

margins_from_table :: (L: *Lua.lua_State, idx: s32, base: Margins) -> Margins {
    m := base;
    m.top    = xx opt_table_int(L, idx, "top",    m.top);
    m.right  = xx opt_table_int(L, idx, "right",  m.right);
    m.bottom = xx opt_table_int(L, idx, "bottom", m.bottom);
    m.left   = xx opt_table_int(L, idx, "left",   m.left);
    return m;
}

// true: as thick as the bar. A number: that much. "ignore": lie over other bars.
read_exclusive_value :: (L: *Lua.lua_State, win: *CWindow) {
    t := Lua.lua_type(L, -1);
    if t == LUA_T_NIL  return;
    win.exclusive_auto = false;
    win.exclusive      = 0;
    if t == LUA_T_BOOLEAN      win.exclusive_auto = Lua.lua_toboolean(L, -1) != 0;
    else if t == LUA_T_NUMBER  win.exclusive = cast(s32) Lua.lua_tointeger(L, -1);
    else if t == LUA_T_STRING && Lua.to_string(L, -1) == "ignore"  win.exclusive = -1;
    else log_error("exclusive must be true, false, a number or \"ignore\"\n");
}

parse_keyboard :: (name: string) -> Keyboard_Mode, bool {
    if name == {
        case "none";      return .NONE, true;
        case "on_demand"; return .ON_DEMAND, true;
        case "exclusive"; return .EXCLUSIVE, true;
    }
    log_error("unknown keyboard mode '%' (none, on_demand or exclusive)\n", name);
    return .ON_DEMAND, false;
}

window_common_options :: (L: *Lua.lua_State, opts_idx: s32, win: *CWindow) -> bool {
    push_table_field(L, opts_idx, "fps");
    if Lua.lua_isnumber(L, -1)  win.fps = max(cast(s64) Lua.lua_tointeger(L, -1), 0);
    Lua.lua_pop(L, 1);
    win.redraw_on_motion = opt_table_bool(L, opts_idx, "redraw_on_motion", true);
    win.opaque           = opt_table_bool(L, opts_idx, "opaque", false);

    coords_name := opt_table_string(L, opts_idx, "coords", "pixels");
    coords, ok := parse_coord_system(coords_name);
    if !ok {
        log_error("window.create: unknown coords '%' (expected 'pixels' or 'normalized')\n", coords_name);
        return false;
    }
    win.coords = coords;

    cursor := opt_table_string(L, opts_idx, "cursor", "");
    if cursor  win.cursor = copy_string(cursor);
    if !opt_table_bool(L, opts_idx, "input", true) || opt_table_bool(L, opts_idx, "click_through", false)
        win.input_region = .NONE;
    win.inhibit_idle = opt_table_bool(L, opts_idx, "inhibit_idle", false);
    return true;
}

// Returns the new window's id, or 0.
create_layer_window :: (L: *Lua.lua_State, opts_idx: s32, has_opts: bool, monitor_name: string) -> s64 {
    win := New(CWindow);
    win.layer    = ZWLR_LAYER_SHELL_V1_LAYER_TOP;
    win.keyboard = .ON_DEMAND;
    win.want_w   = DEFAULT_WIDTH;
    win.want_h   = DEFAULT_HEIGHT;
    namespace := "luget";
    ok := true;

    if has_opts {
        namespace = opt_table_string(L, opts_idx, "namespace", opt_table_string(L, opts_idx, "title", "luget"));
        ok = window_common_options(L, opts_idx, win);

        layer_name := opt_table_string(L, opts_idx, "layer", "");
        if layer_name == "lock" {
            win.is_lock = true;
        } else if layer_name {
            layer, layer_ok := parse_layer(layer_name);
            win.layer = layer;
            ok &&= layer_ok;
        }
        push_table_field(L, opts_idx, "anchor");
        win.anchors = anchors_from_value(L);
        Lua.lua_pop(L, 1);

        push_table_field(L, opts_idx, "margin");
        if Lua.lua_type(L, -1) == LUA_T_NUMBER {
            m := cast(s32) Lua.lua_tointeger(L, -1);
            win.margins = .{m, m, m, m};
        } else if Lua.lua_type(L, -1) == LUA_T_TABLE {
            win.margins = margins_from_table(L, Lua.lua_gettop(L), .{});
        }
        Lua.lua_pop(L, 1);

        push_table_field(L, opts_idx, "exclusive");
        read_exclusive_value(L, win);
        Lua.lua_pop(L, 1);

        keyboard_name := opt_table_string(L, opts_idx, "keyboard", "");
        if keyboard_name {
            keyboard, keyboard_ok := parse_keyboard(keyboard_name);
            win.keyboard = keyboard;
            ok &&= keyboard_ok;
        }

        // x and y place a window that names no anchor, from the top-left of its monitor.
        push_table_field(L, opts_idx, "x");
        has_x := Lua.lua_isnumber(L, -1) != 0;
        Lua.lua_pop(L, 1);
        push_table_field(L, opts_idx, "y");
        has_y := Lua.lua_isnumber(L, -1) != 0;
        Lua.lua_pop(L, 1);
        if !win.anchors && (has_x || has_y) {
            win.anchors = ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT;
            win.margins.left = xx opt_table_int(L, opts_idx, "x", 0);
            win.margins.top  = xx opt_table_int(L, opts_idx, "y", 0);
        }

        horizontal := ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT | ZWLR_LAYER_SURFACE_V1_ANCHOR_RIGHT;
        vertical   := ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP  | ZWLR_LAYER_SURFACE_V1_ANCHOR_BOTTOM;
        if (win.anchors & horizontal) == horizontal  win.want_w = 0;
        if (win.anchors & vertical)   == vertical    win.want_h = 0;
        win.want_w = xx opt_table_int(L, opts_idx, "w", win.want_w);
        win.want_h = xx opt_table_int(L, opts_idx, "h", win.want_h);

        if opt_table_bool(L, opts_idx, "fullscreen", false) {
            win.anchors = 15;
            win.want_w, win.want_h = 0, 0;
            win.exclusive, win.exclusive_auto = -1, false;
        }
    }

    win.namespace    = copy_string(namespace);
    win.monitor_name = copy_string(monitor_name);

    if win.is_lock  win.want_w, win.want_h = 0, 0;
    win.width, win.height = win.want_w, win.want_h;
    output := output_by_name(monitor_name);
    if !output && app.outputs.count  output = app.outputs[0];
    if output {
        _, _, w, h := output_logical_rect(output);
        if !win.width   win.width  = w;
        if !win.height  win.height = h;
    }

    if !ok || !window_map(win) {
        window_free(win);
        return 0;
    }
    id := window_register(win);
    // Waits for the first configure, so the size is real when the script asks.
    wl_display_roundtrip(app.display);
    return id;
}

// Accepts a window object ({ id = N }) or raw integer id.
lua_get_window_id :: (L: *Lua.lua_State, idx: s32) -> s64 {
    t := Lua.lua_type(L, idx);
    if t == LUA_T_TABLE  return opt_table_int(L, idx, "id", 0);
    if Lua.lua_isnumber(L, idx)  return cast(s64) Lua.lua_tointeger(L, idx);
    return 0;
}

lua_get_window_arg :: (L: *Lua.lua_State, idx: s32) -> *CWindow, s64 {
    id := lua_get_window_id(L, idx);
    return window_get(id), id;
}

push_window_object :: (L: *Lua.lua_State, id: s64) {
    Lua.lua_createtable(L, 0, 1);
    Lua.lua_pushinteger(L, id);
    Lua.set_field(L, -2, "id");

    Lua.lua_pushlstring(L, WINDOW_MT_KEY.data, cast(u64) WINDOW_MT_KEY.count);
    Lua.lua_gettable(L, LUA_REGISTRYINDEX);
    Lua.lua_setmetatable(L, -2);
}

// window.create({ layer?, anchor?, margin?, exclusive?, keyboard?, w?, h?, x?, y?, monitor?, fullscreen?,
//                 namespace?, title?, fps?, coords?, cursor?, input?, click_through?, inhibit_idle? }) -> win | nil
lua_window_create :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        has_opts := Lua.lua_type(L, 1) == LUA_T_TABLE;
        monitor, ok := "", true;
        if has_opts  monitor, ok = resolve_monitor_option(L, 1);
        id := ifx ok then create_layer_window(L, 1, has_opts, monitor) else 0;
        if id  push_window_object(L, id);
        else   Lua.lua_pushnil(L);
    }
    return 1;
}

// window.create_mirror(opts) -> { win, ... }: one per monitor, or one on opts.monitor.
lua_window_create_mirror :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        has_opts := Lua.lua_type(L, 1) == LUA_T_TABLE;
        all := true;
        if has_opts {
            push_table_field(L, 1, "monitor");
            t := Lua.lua_type(L, -1);
            all = t == LUA_T_NIL || (t == LUA_T_STRING && Lua.to_string(L, -1) == "all");
            Lua.lua_pop(L, 1);
        }

        names: [..] string;
        names.allocator = temporary_allocator;
        if all {
            for app.outputs  array_add(*names, it.name);
        } else {
            name, ok := resolve_monitor_option(L, 1);
            if ok  array_add(*names, name);
        }

        Lua.lua_createtable(L, cast(s32) names.count, 0);
        created: s32;
        for names {
            id := create_layer_window(L, 1, has_opts, it);
            if !id  continue;
            push_window_object(L, id);
            created += 1;
            Lua.lua_rawseti(L, -2, created);
        }
        if !created {
            Lua.lua_pop(L, 1);
            Lua.lua_pushnil(L);
        }
    }
    return 1;
}

parse_popup_point :: (name: string) -> u32, bool {
    // xdg_positioner's anchor and gravity enums have the same values.
    if name == {
        case "center";       return XDG_POSITIONER_ANCHOR_NONE, true;
        case "top";          return XDG_POSITIONER_ANCHOR_TOP, true;
        case "bottom";       return XDG_POSITIONER_ANCHOR_BOTTOM, true;
        case "left";         return XDG_POSITIONER_ANCHOR_LEFT, true;
        case "right";        return XDG_POSITIONER_ANCHOR_RIGHT, true;
        case "top_left";     return XDG_POSITIONER_ANCHOR_TOP_LEFT, true;
        case "bottom_left";  return XDG_POSITIONER_ANCHOR_BOTTOM_LEFT, true;
        case "top_right";    return XDG_POSITIONER_ANCHOR_TOP_RIGHT, true;
        case "bottom_right"; return XDG_POSITIONER_ANCHOR_BOTTOM_RIGHT, true;
    }
    log_error("win:popup: unknown anchor or gravity '%'\n", name);
    return 0, false;
}

// A grabbing popup has to be the only one above its parent.
close_sibling_popups :: (parent: *CWindow) {
    for < g_windows {
        if !it || !it.parent || !it.popup.grab || !it.surface  continue;
        if it.parent == parent || (!parent.parent && !it.parent.parent)  window_close(it);
    }
}

// win:popup({ w, h, x?, y?, rect?, anchor?, gravity?, offset_x?, offset_y?, grab?, coords?, cursor? }) -> popup | nil
// With x and y it opens with its top-left there; with rect = { x, y, w, h } it opens below it.
lua_win_popup :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        parent, _ := lua_get_window_arg(L, 1);
        Lua.luaL_checktype(L, 2, LUA_T_TABLE);
        Lua.lua_pushnil(L);
        if !parent || !parent.surface || !parent.surface.configured  return 1;

        win := New(CWindow);
        win.parent = parent;
        win.want_w = xx opt_table_int(L, 2, "w", 200);
        win.want_h = xx opt_table_int(L, 2, "h", 100);
        win.width, win.height = win.want_w, win.want_h;
        ok := win.want_w > 0 && win.want_h > 0 && window_common_options(L, 2, win);

        p := *win.popup;
        p.x = xx opt_table_int(L, 2, "x", 0);
        p.y = xx opt_table_int(L, 2, "y", 0);
        anchor, gravity := "top_left", "bottom_right";
        push_table_field(L, 2, "rect");
        if Lua.lua_type(L, -1) == LUA_T_TABLE {
            p.x = xx opt_table_int(L, -1, "x", p.x);
            p.y = xx opt_table_int(L, -1, "y", p.y);
            p.w = xx opt_table_int(L, -1, "w", 1);
            p.h = xx opt_table_int(L, -1, "h", 1);
            anchor = "bottom_left";
        }
        Lua.lua_pop(L, 1);
        anchor_value, anchor_ok   := parse_popup_point(opt_table_string(L, 2, "anchor", anchor));
        gravity_value, gravity_ok := parse_popup_point(opt_table_string(L, 2, "gravity", gravity));
        p.anchor, p.gravity = anchor_value, gravity_value;
        p.offset_x = xx opt_table_int(L, 2, "offset_x", 0);
        p.offset_y = xx opt_table_int(L, 2, "offset_y", 0);
        // A submenu can only grab under a parent that did.
        p.grab = opt_table_bool(L, 2, "grab", false) && (!parent.parent || parent.popup.grab);

        if p.grab  close_sibling_popups(parent);
        if !ok || !anchor_ok || !gravity_ok || !window_map(win) {
            window_free(win);
            return 1;
        }
        window_register(win);
        wl_display_roundtrip(app.display);
        Lua.lua_pop(L, 1);
        push_window_object(L, win.id);
    }
    return 1;
}

// window.set_fps(fps)
lua_window_set_fps :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context { g_target_fps = cast(s64) Lua.luaL_checkinteger(L, 1); }
    return 0;
}

lua_window_get_fps :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context { Lua.lua_pushinteger(L, g_target_fps); }
    return 1;
}

// window.get_time() / win:get_time() -> seconds since program start
lua_window_get_time :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context { Lua.lua_pushnumber(L, seconds_since_init()); }
    return 1;
}

// window.quit()  -- exit the main loop regardless of open windows
lua_window_quit :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context { g_app_quit = true; }
    return 0;
}

lua_win_is_open :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, win != null && !win.quit);
    }
    return 1;
}

lua_win_should_close :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, !win || win.quit);
    }
    return 1;
}

lua_win_close :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win window_close(win);
    }
    return 0;
}

lua_win_destroy :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        id := lua_get_window_id(L, 1);
        window_destroy_slot(id);
        if Lua.lua_type(L, 1) == LUA_T_TABLE {
            Lua.lua_pushinteger(L, 0);
            Lua.set_field(L, 1, "id");
        }
    }
    return 0;
}

lua_win_show :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win {
            win.hidden = false;
            window_map(win);
            g_redraw = true;
        }
    }
    return 0;
}

lua_win_hide :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win {
            // A popup cannot come back: hiding one closes it.
            if win.parent { window_close(win); }
            else { win.hidden = true; window_unmap(win); }
        }
    }
    return 0;
}

lua_win_set_input_enabled :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.luaL_checktype(L, 2, LUA_T_BOOLEAN);
        if win window_set_input_region(win, ifx Lua.to_bool(L, 2) then Input_Region.ALL else .NONE);
    }
    return 0;
}

lua_win_set_click_through :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.luaL_checktype(L, 2, LUA_T_BOOLEAN);
        if win window_set_input_region(win, ifx Lua.to_bool(L, 2) then Input_Region.NONE else .ALL);
    }
    return 0;
}

lua_win_is_input_enabled :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, win != null && win.input_region != .NONE);
    }
    return 1;
}

// win:set_input_rects(rects?) -> bool
// rects is a { x, y, w, h } or a list of them (width/height work too). Input passes through
// outside them. nil makes the whole window interactive, an empty table none of it.
lua_win_set_input_rects :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win return 0;

        t := Lua.lua_type(L, 2);
        if t <= 0 { // nil, or no argument at all
            window_set_input_region(win, .ALL);
            Lua.push_bool(L, true);
            return 1;
        }
        if t != LUA_T_TABLE {
            log_error("win:set_input_rects: expected a table of { x, y, w, h } rects or nil\n");
            Lua.push_bool(L, false);
            return 1;
        }

        read_rect :: (L: *Lua.lua_State, idx: s32) -> Rect {
            r: Rect;
            r.x = xx opt_table_int(L, idx, "x", 0);
            r.y = xx opt_table_int(L, idx, "y", 0);
            r.w = xx opt_table_int(L, idx, "w", opt_table_int(L, idx, "width", 0));
            r.h = xx opt_table_int(L, idx, "h", opt_table_int(L, idx, "height", 0));
            return r;
        }

        array_reset_keeping_memory(*win.input_rects);
        single := read_rect(L, 2);
        if single.w > 0 && single.h > 0 {
            array_add(*win.input_rects, single);
        } else {
            i: s32 = 1;
            while true {
                Lua.lua_rawgeti(L, 2, i);
                if Lua.lua_type(L, -1) != LUA_T_TABLE {
                    Lua.lua_pop(L, 1);
                    break;
                }
                r := read_rect(L, Lua.lua_gettop(L));
                if r.w > 0 && r.h > 0  array_add(*win.input_rects, r);
                Lua.lua_pop(L, 1);
                i += 1;
            }
        }
        window_set_input_region(win, ifx win.input_rects.count then Input_Region.RECTS else .NONE);
        Lua.push_bool(L, true);
    }
    return 1;
}

lua_win_clear_input_rects :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win window_set_input_region(win, .ALL);
        Lua.push_bool(L, win != null);
    }
    return 1;
}

// win:set_cursor(shape?) -- nil or "" is the default arrow, "none" hides it
lua_win_set_cursor :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win return 0;
        name := ifx Lua.lua_type(L, 2) == LUA_T_STRING then Lua.to_string(L, 2) else "";
        if name == win.cursor  return 0;
        if name && name != "none" && name != "hidden" {
            _, ok := cursor_shape_for_name(name);
            if !ok {
                log_error("win:set_cursor: unknown cursor '%'\n", name);
                return 0;
            }
        }
        free(win.cursor);
        win.cursor = copy_string(name);
        cursor_apply(win);
    }
    return 0;
}

// win:set_keyboard("none" | "on_demand" | "exclusive")
lua_win_set_keyboard :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        name := Lua.check_string(L, 2);
        mode, ok := parse_keyboard(name);
        if win && ok {
            win.keyboard = mode;
            window_layer_changed(win);
        }
    }
    return 0;
}

lua_win_set_focusable :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.luaL_checktype(L, 2, LUA_T_BOOLEAN);
        if win {
            win.keyboard = ifx Lua.to_bool(L, 2) then Keyboard_Mode.ON_DEMAND else .NONE;
            window_layer_changed(win);
        }
    }
    return 0;
}

lua_win_is_focusable :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, win != null && win.keyboard != .NONE);
    }
    return 1;
}

// win:grab_input() -> bool: the keyboard goes to this window and stays until ungrab_input().
lua_win_grab_input :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        ok := win != null && !win.parent;
        if ok {
            win.keyboard = .EXCLUSIVE;
            window_layer_changed(win);
        }
        Lua.push_bool(L, ok);
    }
    return 1;
}

lua_win_ungrab_input :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win && win.keyboard == .EXCLUSIVE {
            win.keyboard = .ON_DEMAND;
            window_layer_changed(win);
        }
    }
    return 0;
}

// win:set_anchor("top", "left", ...)  or  win:set_anchor({ "top", "left" })
lua_win_set_anchor :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win return 0;
        anchors: u32;
        for 2..Lua.lua_gettop(L) {
            Lua.lua_pushvalue(L, cast(s32) it);
            anchors |= anchors_from_value(L);
            Lua.lua_pop(L, 1);
        }
        win.anchors = anchors;
        window_layer_changed(win);
    }
    return 0;
}

// win:set_margin(all)  win:set_margin(top, right, bottom, left)  win:set_margin({ left = 4 })
lua_win_set_margin :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win return 0;
        if Lua.lua_type(L, 2) == LUA_T_TABLE {
            win.margins = margins_from_table(L, 2, win.margins);
        } else {
            top := cast(s32) Lua.luaL_checkinteger(L, 2);
            right  := cast(s32) Lua.luaL_optinteger(L, 3, top);
            bottom := cast(s32) Lua.luaL_optinteger(L, 4, top);
            left   := cast(s32) Lua.luaL_optinteger(L, 5, right);
            win.margins = .{top, right, bottom, left};
        }
        window_layer_changed(win);
    }
    return 0;
}

// win:set_exclusive_zone(true | false | pixels | "ignore")
lua_win_set_exclusive_zone :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win return 0;
        Lua.lua_pushvalue(L, 2);
        read_exclusive_value(L, win);
        Lua.lua_pop(L, 1);
        window_layer_changed(win);
    }
    return 0;
}

lua_win_set_layer :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        name := Lua.check_string(L, 2);
        layer, ok := parse_layer(name);
        if win && ok && win.layer != layer {
            win.layer = layer;
            // Changing it in place needs version 2 of the protocol.
            if app.layer_version >= 2 && win.surface && win.surface.layer {
                zwlr_layer_surface_v1_set_layer(win.surface.layer, layer);
                window_layer_changed(win);
            } else if win.surface && !win.parent {
                window_unmap(win);
                window_map(win);
            }
        }
    }
    return 0;
}

lua_win_set_monitor :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win || win.parent return 0;
        Lua.lua_createtable(L, 0, 1);
        Lua.lua_pushvalue(L, 2);
        Lua.set_field(L, -2, "monitor");
        name, ok := resolve_monitor_option(L, Lua.lua_gettop(L));
        Lua.lua_pop(L, 1);
        if ok && name != win.monitor_name {
            free(win.monitor_name);
            win.monitor_name = copy_string(name);
            window_unmap(win);
            window_map(win);
        }
    }
    return 0;
}

// win:get_monitor() -> the monitor it is shown on, or nil
lua_win_get_monitor :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        while win && win.parent  win = win.parent;
        if win && win.surface {
            for app.outputs {
                if it.id != win.surface.output_id  continue;
                push_monitor_table(L, it, it_index + 1);
                return 1;
            }
        }
        Lua.lua_pushnil(L);
    }
    return 1;
}

lua_win_get_scale :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.lua_pushnumber(L, ifx win && win.surface then win.surface.scale else default_scale());
    }
    return 1;
}

// win:begin_drawing(r?, g?, b?, a?)  -- binds window; clears only if color args are provided
// win:begin_drawing([r, g, b, a]) -> false when what is drawn now will not be shown
lua_win_begin_drawing :: (L: *Lua.lua_State) -> s32 #c_call {
    shown: bool;
    push_context {
        win, id := lua_get_window_arg(L, 1);
        if !win || win.quit { Lua.push_bool(L, false); return 1; }

        graphics_end_frame();
        Simp.immediate_flush();
        g_active_window_id = id;
        begin_drawing(win);
        if Lua.lua_gettop(L) >= 2  clear_from_args(L);
        shown = win.on_screen;
        Lua.push_bool(L, shown);
    }
    return 1;
}

lua_win_set_fps :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win {
            win.fps = ifx Lua.lua_isnumber(L, 2) then max(cast(s64) Lua.lua_tointeger(L, 2), 0) else -1;
            win.next_frame = 0;
        }
    }
    return 0;
}

lua_win_get_fps :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win  Lua.lua_pushinteger(L, window_fps(win));
        else    Lua.lua_pushnil(L);
    }
    return 1;
}

lua_win_set_redraw_on_motion :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win  win.redraw_on_motion = Lua.lua_toboolean(L, 2) != 0;
    }
    return 0;
}

// Wayland wants colors already multiplied by their alpha.
clear_from_args :: (L: *Lua.lua_State) {
    r := cast(float) Lua.luaL_optnumber(L, 2, 0.0);
    g := cast(float) Lua.luaL_optnumber(L, 3, 0.0);
    b := cast(float) Lua.luaL_optnumber(L, 4, 0.0);
    a := cast(float) Lua.luaL_optnumber(L, 5, 0.0);
    Simp.clear_render_target(r*a, g*a, b*a, a);
}

// win:clear(r?, g?, b?, a?)
lua_win_clear :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, id := lua_get_window_arg(L, 1);
        if !win || win.quit return 0;

        if g_current_target != 0 || g_active_window_id != id || !win.drawing {
            graphics_end_frame();
            Simp.immediate_flush();
            g_active_window_id = id;
            begin_drawing(win);
        }
        clear_from_args(L);
    }
    return 0;
}

lua_win_end_drawing :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win || win.quit || !win.drawing return 0;

        graphics_end_frame();
        end_drawing(win);
    }
    return 0;
}

// win:set_pos(x, y): distance from the left and top of its monitor.
lua_win_set_pos :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win && !win.parent {
            win.anchors      = ZWLR_LAYER_SURFACE_V1_ANCHOR_TOP | ZWLR_LAYER_SURFACE_V1_ANCHOR_LEFT;
            win.margins.left = cast(s32) Lua.luaL_checkinteger(L, 2);
            win.margins.top  = cast(s32) Lua.luaL_checkinteger(L, 3);
            if !win.want_w  win.want_w = xx win.width;
            if !win.want_h  win.want_h = xx win.height;
            window_layer_changed(win);
        }
    }
    return 0;
}

lua_win_get_pos :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.lua_pushinteger(L, ifx win then win.margins.left else 0);
        Lua.lua_pushinteger(L, ifx win then win.margins.top else 0);
    }
    return 2;
}

// win:set_size(w, h): 0 stretches a side that is anchored on both ends.
lua_win_set_size :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win {
            w := cast(s32) Lua.luaL_checkinteger(L, 2);
            h := cast(s32) Lua.luaL_checkinteger(L, 3);
            if w < 0 || h < 0 || (w == win.want_w && h == win.want_h)  return 0;
            if win.parent && (!w || !h)  return 0;
            win.want_w, win.want_h = w, h;
            if w  win.width  = w;
            if h  win.height = h;
            if win.parent {
                // A popup's size is fixed by its positioner: make it again.
                window_close_children(win);
                surface_destroy(win);
                window_map(win);
                g_redraw = true;
            } else {
                window_layer_changed(win);
            }
        }
    }
    return 0;
}

lua_win_get_size :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.lua_pushinteger(L, ifx win then win.width else 0);
        Lua.lua_pushinteger(L, ifx win then win.height else 0);
    }
    return 2;
}

lua_win_set_coords :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win return 0;
        name := Lua.check_string(L, 2);
        coords, ok := parse_coord_system(name);
        if !ok {
            log_error("win:set_coords: unknown coords '%' (expected 'pixels' or 'normalized')\n", name);
            return 0;
        }
        win.coords = coords;
    }
    return 0;
}

lua_win_get_coords :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        lua_push_string(L, ifx win then coord_system_name(win.coords) else "pixels");
    }
    return 1;
}

lua_win_is_focused :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, win != null && win.input.focused);
    }
    return 1;
}

lua_win_is_hovered :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, win != null && win.input.hovered);
    }
    return 1;
}

lua_push_mouse_pos :: (L: *Lua.lua_State, win: *CWindow) -> s32 {
    Lua.lua_pushinteger(L, ifx win then cast(s64) win.input.mouse_x else 0);
    Lua.lua_pushinteger(L, ifx win then cast(s64) win.input.mouse_y else 0);
    return 2;
}

lua_push_mouse_pos_norm :: (L: *Lua.lua_State, win: *CWindow) -> s32 {
    nx, ny: float64;
    if win && win.width > 0 && win.height > 0 {
        nx = win.input.mouse_x / cast(float64) win.width;
        ny = win.input.mouse_y / cast(float64) win.height;
    }
    Lua.lua_pushnumber(L, nx);
    Lua.lua_pushnumber(L, ny);
    return 2;
}

lua_push_mouse_flag :: (L: *Lua.lua_State, win: *CWindow, arg_idx: s32, kind: enum { DOWN; PRESSED; RELEASED; }) -> s32 {
    btn, ok := parse_mouse_button(Lua.opt_string(L, arg_idx, "left"));
    val := false;
    if win && ok {
        if kind == {
            case .DOWN;     val = win.input.mouse_down[btn];
            case .PRESSED;  val = win.input.mouse_pressed[btn];
            case .RELEASED; val = win.input.mouse_released[btn];
        }
    }
    Lua.push_bool(L, val);
    return 1;
}

push_key_flag :: (L: *Lua.lua_State, win: *CWindow, arg_idx: s32, kind: enum { DOWN; PRESSED; RELEASED; REPEATED; }) -> s32 {
    name := Lua.check_string(L, arg_idx);
    sym := parse_keysym(name);
    val := false;
    if win && sym {
        // Bare "shift" etc. is the left key in parse_keysym; accept the right one as well.
        other := ifx is_bare_modifier_name(name) then key_pair_other(sym) else 0;
        for candidate: u32.[sym, other] {
            if !candidate continue;
            if kind == {
                case .DOWN;     val ||= array_find(win.input.keys_down, candidate);
                case .PRESSED;  val ||= array_find(win.input.keys_pressed, candidate);
                case .RELEASED; val ||= array_find(win.input.keys_released, candidate);
                case .REPEATED; val ||= array_find(win.input.keys_repeat, candidate);
            }
        }
    }
    Lua.push_bool(L, val);
    return 1;
}

lua_push_text_input :: (L: *Lua.lua_State, win: *CWindow) -> s32 {
    lua_push_string(L, ifx win then cast(string) win.input.text_input else "");
    return 1;
}

lua_push_wheel :: (L: *Lua.lua_State, win: *CWindow) -> s32 {
    Lua.lua_pushinteger(L, ifx win then win.input.wheel_delta else 0);
    return 1;
}

lua_win_get_mouse_pos      :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return lua_push_mouse_pos(L, win); } }
lua_win_get_mouse_pos_norm :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return lua_push_mouse_pos_norm(L, win); } }
lua_win_is_mouse_down      :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return lua_push_mouse_flag(L, win, 2, .DOWN); } }
lua_win_is_mouse_pressed   :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return lua_push_mouse_flag(L, win, 2, .PRESSED); } }
lua_win_is_mouse_released  :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return lua_push_mouse_flag(L, win, 2, .RELEASED); } }
lua_win_get_mouse_wheel    :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return lua_push_wheel(L, win); } }
lua_win_is_key_down        :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return push_key_flag(L, win, 2, .DOWN); } }
lua_win_is_key_pressed     :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return push_key_flag(L, win, 2, .PRESSED); } }
lua_win_is_key_released    :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return push_key_flag(L, win, 2, .RELEASED); } }
lua_win_is_key_repeated    :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return push_key_flag(L, win, 2, .REPEATED); } }
lua_win_get_text           :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return lua_push_text_input(L, win); } }

// Convenience globals mouse.* / key.* (read from the focused window, else active window)
lua_mouse_get_pos     :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return lua_push_mouse_pos(L, window_get_focused_or_active()); } }
lua_mouse_is_down     :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return lua_push_mouse_flag(L, window_get_focused_or_active(), 1, .DOWN); } }
lua_mouse_is_pressed  :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return lua_push_mouse_flag(L, window_get_focused_or_active(), 1, .PRESSED); } }
lua_mouse_is_released :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return lua_push_mouse_flag(L, window_get_focused_or_active(), 1, .RELEASED); } }
lua_mouse_get_wheel   :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return lua_push_wheel(L, window_get_focused_or_active()); } }
lua_key_is_down       :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_key_flag(L, window_get_focused_or_active(), 1, .DOWN); } }
lua_key_is_pressed    :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_key_flag(L, window_get_focused_or_active(), 1, .PRESSED); } }
lua_key_is_released   :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_key_flag(L, window_get_focused_or_active(), 1, .RELEASED); } }
lua_key_is_repeated   :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_key_flag(L, window_get_focused_or_active(), 1, .REPEATED); } }
lua_key_get_text      :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return lua_push_text_input(L, window_get_focused_or_active()); } }

// clipboard.get() -> string
lua_clipboard_get :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        text := clipboard_get();
        lua_push_string(L, text);
        free(text);
    }
    return 1;
}

lua_clipboard_set :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        length: u64;
        data := Lua.luaL_checklstring(L, 1, *length);
        clipboard_set(.{xx length, data});
    }
    return 0;
}

register_window_metatable :: (L: *Lua.lua_State) {
    methods := Lua_Reg.[
        .{ "is_open", lua_win_is_open },
        .{ "should_close", lua_win_should_close },
        .{ "close", lua_win_close },
        .{ "destroy", lua_win_destroy },
        .{ "show", lua_win_show },
        .{ "hide", lua_win_hide },
        .{ "map", lua_win_show },
        .{ "unmap", lua_win_hide },
        .{ "popup", lua_win_popup },
        .{ "set_input_enabled", lua_win_set_input_enabled },
        .{ "set_input_rects", lua_win_set_input_rects },
        .{ "clear_input_rects", lua_win_clear_input_rects },
        .{ "set_click_through", lua_win_set_click_through },
        .{ "is_input_enabled", lua_win_is_input_enabled },
        .{ "set_cursor", lua_win_set_cursor },
        .{ "set_fps", lua_win_set_fps },
        .{ "get_fps", lua_win_get_fps },
        .{ "set_redraw_on_motion", lua_win_set_redraw_on_motion },
        .{ "set_keyboard", lua_win_set_keyboard },
        .{ "set_focusable", lua_win_set_focusable },
        .{ "is_focusable", lua_win_is_focusable },
        .{ "grab_input", lua_win_grab_input },
        .{ "ungrab_input", lua_win_ungrab_input },
        .{ "set_anchor", lua_win_set_anchor },
        .{ "set_margin", lua_win_set_margin },
        .{ "set_exclusive_zone", lua_win_set_exclusive_zone },
        .{ "set_layer", lua_win_set_layer },
        .{ "set_monitor", lua_win_set_monitor },
        .{ "get_monitor", lua_win_get_monitor },
        .{ "get_scale", lua_win_get_scale },
        .{ "inhibit_idle", lua_win_inhibit_idle },
        .{ "begin_drawing", lua_win_begin_drawing },
        .{ "clear", lua_win_clear },
        .{ "end_drawing", lua_win_end_drawing },
        .{ "set_pos", lua_win_set_pos },
        .{ "get_pos", lua_win_get_pos },
        .{ "get_time", lua_window_get_time },
        .{ "get_size", lua_win_get_size },
        .{ "set_size", lua_win_set_size },
        .{ "set_coords", lua_win_set_coords },
        .{ "get_coords", lua_win_get_coords },
        .{ "is_focused", lua_win_is_focused },
        .{ "is_hovered", lua_win_is_hovered },
        .{ "get_mouse_pos", lua_win_get_mouse_pos },
        .{ "get_mouse_pos_norm", lua_win_get_mouse_pos_norm },
        .{ "is_mouse_down", lua_win_is_mouse_down },
        .{ "is_mouse_pressed", lua_win_is_mouse_pressed },
        .{ "is_mouse_released", lua_win_is_mouse_released },
        .{ "get_mouse_wheel", lua_win_get_mouse_wheel },
        .{ "is_key_down", lua_win_is_key_down },
        .{ "is_key_pressed", lua_win_is_key_pressed },
        .{ "is_key_released", lua_win_is_key_released },
        .{ "is_key_repeated", lua_win_is_key_repeated },
        .{ "has_mod", lua_win_has_mod },
        .{ "get_text", lua_win_get_text },
    ];

    Lua.lua_createtable(L, 0, cast(s32) methods.count + 1);
    for methods {
        Lua.lua_pushcclosure(L, it.fn, 0);
        Lua.set_field(L, -2, it.name);
    }

    // mt.__index = mt
    Lua.lua_pushvalue(L, -1);
    Lua.set_field(L, -2, "__index");

    // registry[WINDOW_MT_KEY] = mt
    Lua.lua_pushlstring(L, WINDOW_MT_KEY.data, cast(u64) WINDOW_MT_KEY.count);
    Lua.lua_pushvalue(L, -2);
    Lua.lua_settable(L, LUA_REGISTRYINDEX);
    Lua.lua_pop(L, 1);
}

window_bindings_register :: (L: *Lua.lua_State) {
    register_window_metatable(L);

    register_module(L, "monitor", .[
        .{ "get_all",     lua_monitor_get_all },
        .{ "get_primary", lua_monitor_get_primary },
    ]);

    register_module(L, "window", .[
        .{ "create",        lua_window_create },
        .{ "create_mirror", lua_window_create_mirror },
        .{ "set_fps",       lua_window_set_fps },
        .{ "get_fps",       lua_window_get_fps },
        .{ "get_time",      lua_window_get_time },
        .{ "quit",          lua_window_quit },
    ]);

    register_module(L, "mouse", .[
        .{ "get_pos",     lua_mouse_get_pos },
        .{ "is_down",     lua_mouse_is_down },
        .{ "is_pressed",  lua_mouse_is_pressed },
        .{ "is_released", lua_mouse_is_released },
        .{ "get_wheel",   lua_mouse_get_wheel },
    ]);

    register_module(L, "key", .[
        .{ "is_down",     lua_key_is_down },
        .{ "is_pressed",  lua_key_is_pressed },
        .{ "is_released", lua_key_is_released },
        .{ "is_repeated", lua_key_is_repeated },
        .{ "get_text",    lua_key_get_text },
    ]);

    register_module(L, "clipboard", .[
        .{ "get", lua_clipboard_get },
        .{ "set", lua_clipboard_set },
    ]);

    workspace_bindings_register(L);
    idle_bindings_register(L);
    session_bindings_register(L);
}
