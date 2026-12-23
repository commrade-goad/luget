DEFAULT_TARGET_FPS :: 60;

Monitor :: struct {
    x, y, w, h: s32;
    mm_w, mm_h: s32;
    primary:    bool;
    name:       string;
}

Coord_System :: enum {
    PIXELS;
    NORMALIZED; // 0..1 across the window; evaluated against the live size
}

CWindow :: struct {
    display          : *Display;
    window           : Window;
    colormap         : Colormap;
    close_atom       : Atom;

    xim              : XIM;
    xic              : XIC;

    x                : s64;
    y                : s64;
    width            : s64;
    height           : s64;
    focused          : bool;
    hovered          : bool;
    focus_pending    : bool;
    quit             : bool;
    accepts_input    : bool;
    resizable        : bool;
    coords           : Coord_System;
    background_pixel : u32;
    cursor           : Cursor;

    mouse_x          : s32;
    mouse_y          : s32;
    mouse_down       : [3] bool;
    mouse_pressed    : [3] bool;
    mouse_released   : [3] bool;
    wheel_delta      : s32;

    keys_down        : [..] KeySym;
    keys_pressed     : [..] KeySym;
    keys_released    : [..] KeySym;
    keys_repeat      : [..] KeySym;
    text_input       : [..] u8;

    root             : Window;
    occluding_rects  : [..] Rect;
    stacking_dirty   : bool;

    keep_below       : bool;   // put itself back at the bottom when something raises it (desktop windows)
    toplevel         : Window; // this window, or the frame a window manager reparented it into

    drawing          : bool;
    dirty            : bool;   // needs a frame: an Expose, input, a resize. Cleared when it is drawn.
};

EWMH_Window_Type :: enum_flags {
    DESKTOP;
    DOCK;
    TOOLBAR;
    MENU;
    UTILITY;
    SPLASH;
    DIALOG;
    DROPDOWN_MENU;
    POPUP_MENU;
    TOOLTIP;
    NOTIFICATION;
    COMBO;
    DND;
    NORMAL;
}

Strut_Edge :: enum {
    LEFT;
    RIGHT;
    TOP;
    BOTTOM;
}

Mouse_Button :: enum {
    LEFT   :: 0;
    MIDDLE :: 1;
    RIGHT  :: 2;
}

Rect :: struct {
    x, y, w, h: s32;
}

create_cwindow :: (
    width: int,
    height: int,
    title: string,
    x := 0,
    y := 0,
    parent: Window = 0,
    wanted_msaa: s32 = 0,
    override_redirect := false,
    map := true
) -> CWindow, bool {
    win: CWindow;
    if width <= 0 || height <= 0 || width > 0x7fffffff || height > 0x7fffffff return win, false;

    display := ensure_x_display();
    if !display return win, false;

    screen := XDefaultScreen(display);
    root   := XRootWindow(display, screen);

    attributes := s32.[
        GLX_X_RENDERABLE,  1,
        GLX_DRAWABLE_TYPE, GLX_WINDOW_BIT,
        GLX_RENDER_TYPE,   GLX_RGBA_BIT,
        GLX_X_VISUAL_TYPE, GLX_TRUE_COLOR,
        GLX_RED_SIZE,      8,
        GLX_GREEN_SIZE,    8,
        GLX_BLUE_SIZE,     8,
        GLX_ALPHA_SIZE,    8,
        GLX_DOUBLEBUFFER,  1,
        0
    ];

    count: s32;
    configs := glXChooseFBConfig(display, screen, attributes.data, *count);
    if !configs return win, false;
    defer XFree(configs);

    selected: *XVisualInfo;
    best_samples: s32 = -1;

    for index: 0..count - 1 {
        samples, buffers: s32;
        if glXGetFBConfigAttrib(display, configs[index], GLX_SAMPLE_BUFFERS, *buffers) != 0 continue;
        if buffers != 0 && glXGetFBConfigAttrib(display, configs[index], GLX_SAMPLES, *samples) != 0 continue;
        if samples > max(cast(s32) 0, wanted_msaa) || samples <= best_samples continue;

        visual := glXGetVisualFromFBConfig(display, configs[index]);
        if !visual continue;

        // Require a true 32-bit ARGB visual
        if visual.depth != 32 {
            XFree(visual);
            continue;
        }

        if selected XFree(selected);
        selected = visual;
        best_samples = samples;
    }

    if !selected return win, false;
    defer XFree(selected);

    colormap := XCreateColormap(display, root, selected.visual, AllocNone);
    if colormap == 0 return win, false;

    native: XSetWindowAttributes;
    native.colormap         = colormap;
    native.border_pixel     = 0; // Required for 32-bit child of a 24-bit root
    native.background_pixel = 0; // Transparent ARGB background
    native.bit_gravity      = NorthWestGravity; // Keep old pixels at top-left while resizing
    native.event_mask       = KeyPressMask | KeyReleaseMask | ButtonPressMask |
                              ButtonReleaseMask | PointerMotionMask |
                              StructureNotifyMask | FocusChangeMask | ExposureMask |
                              EnterWindowMask | LeaveWindowMask | PropertyChangeMask;

    valuemask: u64 = CWColormap | CWBorderPixel | CWBackPixel | CWBitGravity | CWEventMask;
    if override_redirect {
        native.override_redirect = 1;
        valuemask |= CWOverrideRedirect;
    }

    actual_parent := ifx parent != 0 then parent else root;

    window := XCreateWindow(
        display,
        actual_parent,
        cast(s32) x,
        cast(s32) y,
        cast(u32) width,
        cast(u32) height,
        0,
        selected.depth,
        InputOutput,
        selected.visual,
        valuemask,
        *native
    );
    if window == 0 {
        XFreeColormap(display, colormap);
        return win, false;
    }

    XStoreName(display, window, temp_c_string(title));

    close_atom := XInternAtom(display, "WM_DELETE_WINDOW", 0);
    if close_atom == 0 || XSetWMProtocols(display, window, *close_atom, 1) == 0 {
        XDestroyWindow(display, window);
        XFreeColormap(display, colormap);
        return win, false;
    }

    XMoveWindow(display, window, cast(s32) x, cast(s32) y);
    if map XMapWindow(display, window);
    XFlush(display);

    win.display    = display;
    win.window     = window;
    win.colormap   = colormap;
    win.close_atom = close_atom;
    win.x          = x;
    win.y          = y;
    win.width      = width;
    win.height     = height;
    win.accepts_input = true;
    win.resizable  = true;
    win.coords     = .PIXELS;

    root_attr: XWindowAttributes;
    if XGetWindowAttributes(display, root, *root_attr) != 0 {
        XSelectInput(display, root, root_attr.your_event_mask | SubstructureNotifyMask | PropertyChangeMask);
    } else {
        XSelectInput(display, root, SubstructureNotifyMask | PropertyChangeMask);
    }
    win.root           = root;
    win.stacking_dirty = true;

    init_text_input(*win);

    return win, true;
}

init_text_input :: (win: *CWindow) {
    setlocale(LC_CTYPE, "");
    if XSupportsLocale() == 0 return;
    XSetLocaleModifiers("");

    xim := XOpenIM(win.display, null, null, null);
    if !xim return;

    xic := XCreateIC(xim,
        XNInputStyle,   cast(u64) (XIMPreeditNothing | XIMStatusNothing),
        XNClientWindow, win.window,
        XNFocusWindow,  win.window,
        cast(*void) null);
    if !xic {
        XCloseIM(xim);
        return;
    }

    im_events: u64;
    if XGetICValues(xic, XNFilterEvents, *im_events, cast(*void) null) == null && im_events != 0 {
        attr: XWindowAttributes;
        if XGetWindowAttributes(win.display, win.window, *attr) != 0 {
            XSelectInput(win.display, win.window, attr.your_event_mask | cast(s64) im_events);
        }
    }

    XSetICFocus(xic);
    win.xim = xim;
    win.xic = xic;
}

destroy_cwindow :: (win: *CWindow) {
    if !win.display return;

    if win.xic { XDestroyIC(win.xic); win.xic = null; }
    if win.xim { XCloseIM(win.xim);   win.xim = null; }

    if win.window {
        XDestroyWindow(win.display, win.window);
        win.window = 0;
    }
    if win.cursor {
        XFreeCursor(win.display, win.cursor);
        win.cursor = 0;
    }
    if win.colormap {
        XFreeColormap(win.display, win.colormap);
        win.colormap = 0;
    }
    array_free(win.occluding_rects);
    array_free(win.keys_down);
    array_free(win.keys_pressed);
    array_free(win.keys_released);
    array_free(win.keys_repeat);
    array_free(win.text_input);
    XFlush(win.display);
}

show_window :: (win: *CWindow) {
    if !win.display || !win.window return;
    XMapWindow(win.display, win.window);
    XFlush(win.display);
}

hide_window :: (win: *CWindow) {
    if !win.display || !win.window return;
    XUnmapWindow(win.display, win.window);
    XFlush(win.display);
}

set_window_input_enabled :: (win: *CWindow, enabled: bool) -> bool {
    if !win.display || !win.window return false;
    if !ensure_xshape_loaded(win.display) {
        log_error("window: XShape extension unavailable; cannot change input passthrough\n");
        return false;
    }

    if enabled {
        // default input shape.
        g_xshape_combine_mask(win.display, win.window, XSHAPE_INPUT, 0, 0, None, XSHAPE_SET);
    } else {
        // clicks and motion pass through the window.
        g_xshape_combine_rectangles(win.display, win.window, XSHAPE_INPUT, 0, 0, null, 0, XSHAPE_SET, Unsorted);
    }
    win.accepts_input = enabled;
    XFlush(win.display);
    return true;
}

set_window_input_rects :: (win: *CWindow, rects: [] Rect) -> bool {
    if !win.display || !win.window return false;
    if rects.count == 0 return set_window_input_enabled(win, false);
    if !ensure_xshape_loaded(win.display) {
        log_error("window: XShape extension unavailable; cannot set input rectangles\n");
        return false;
    }

    xrects: [..] XRectangle;
    xrects.allocator = temp;
    for r: rects {
        if r.w <= 0 || r.h <= 0 continue;
        x := clamp(r.x, -32768, 32767);
        y := clamp(r.y, -32768, 32767);
        w := clamp(r.w, 0, 65535);
        h := clamp(r.h, 0, 65535);
        array_add(*xrects, XRectangle.{ x = cast(s16) x, y = cast(s16) y, width = cast(u16) w, height = cast(u16) h });
    }
    if xrects.count == 0 return set_window_input_enabled(win, false);

    g_xshape_combine_rectangles(
        win.display, win.window, XSHAPE_INPUT, 0, 0,
        xrects.data, cast(s32) xrects.count, XSHAPE_SET, Unsorted);
    win.accepts_input = true;
    XFlush(win.display);
    return true;
}

// Returns (glyph, ok) for the cursorfont glyph used by XCreateFontCursor.
cursor_glyph_for_name :: (name: string) -> u32, bool {
    lower := to_lower_copy(name,, temp);
    if lower == {
        case "default";   #through;
        case "arrow";     #through;
        case "left_ptr";  #through;
        case "normal";    return 68, true;  // XC_left_ptr
        case "pointer";   #through;
        case "hand";      #through;
        case "hand2";     #through;
        case "link";      return 60, true;  // XC_hand2
        case "grab";      #through;
        case "openhand";  #through;
        case "hand1";     return 58, true;  // XC_hand1
        case "grabbing";  #through;
        case "closedhand"; #through;
        case "fist";      return 60, true;
        case "text";      #through;
        case "ibeam";     #through;
        case "xterm";     #through;
        case "i-beam";    return 152, true; // XC_xterm
        case "move";      #through;
        case "fleur";     #through;
        case "all-scroll"; return 52, true; // XC_fleur
        case "crosshair"; #through;
        case "cross";     return 34, true;  // XC_crosshair
        case "wait";      #through;
        case "watch";     #through;
        case "busy";      return 150, true; // XC_watch
        case "help";      #through;
        case "question";  #through;
        case "question_arrow"; return 92, true; // XC_question_arrow
        case "ew-resize"; #through;
        case "h-resize";  #through;
        case "col-resize"; #through;
        case "sb_h_double_arrow"; return 108, true;
        case "ns-resize"; #through;
        case "v-resize";  #through;
        case "row-resize"; #through;
        case "sb_v_double_arrow"; return 116, true;
        case "nesw-resize"; #through;
        case "sw-resize"; #through;
        case "ne-resize"; return 136, true; // XC_top_right_corner ("/")
        case "nwse-resize"; #through;
        case "se-resize"; #through;
        case "nw-resize"; return 134, true; // XC_top_left_corner ("\")
        case "sizing";    #through;
        case "resize";    return 120, true; // XC_sizing
        case "pencil";    #through;
        case "edit";      return 86, true;  // XC_pencil
        case "target";    return 128, true; // XC_target
        case "cross-reverse"; return 32, true; // XC_cross_reverse
        case "right_ptr"; return 94, true;  // XC_right_ptr
        case "center_ptr"; return 22, true; // XC_center_ptr
        case "plus";      return 90, true;  // XC_plus
        case "exchange";  return 50, true;  // XC_exchange
    }
    return 0, false;
}

set_window_cursor :: (win: *CWindow, name: string) -> bool {
    if !win.display || !win.window return false;
    glyph, ok := cursor_glyph_for_name(name);
    if !ok {
        log_error("win:set_cursor: unknown cursor shape '%'\n", name);
        return false;
    }
    new_cursor := XCreateFontCursor(win.display, glyph);
    if new_cursor == 0 {
        log_error("win:set_cursor: XCreateFontCursor failed for '%'\n", name);
        return false;
    }
    XDefineCursor(win.display, win.window, new_cursor);
    if win.cursor != 0 XFreeCursor(win.display, win.cursor);
    win.cursor = new_cursor;
    XFlush(win.display);
    return true;
}

clear_window_cursor :: (win: *CWindow) {
    if !win.display || !win.window return;
    XUndefineCursor(win.display, win.window);
    if win.cursor != 0 {
        XFreeCursor(win.display, win.cursor);
        win.cursor = 0;
    }
    XFlush(win.display);
}

// WM_HINTS.input: whether the window manager should assign keyboard focus to this window.
// Setting it to false gives a bar/tool window that does not steal focus when mapped/clicked.
set_window_wm_input :: (win: *CWindow, enabled: bool) -> bool {
    if !win.display || !win.window return false;
    hints := XGetWMHints(win.display, win.window);
    if !hints hints = XAllocWMHints();
    if !hints {
        log_error("win:set_wm_input: failed to allocate WM_HINTS\n");
        return false;
    }
    defer XFree(hints);
    hints.flags |= InputHint;
    hints.input = cast(s32) ifx enabled then 1 else 0;
    XSetWMHints(win.display, win.window, hints);
    XFlush(win.display);
    return true;
}

get_window_wm_input :: (win: *CWindow) -> bool {
    if !win.display || !win.window return true;
    hints := XGetWMHints(win.display, win.window);
    if !hints return true; // ICCCM default when InputHint is absent
    defer XFree(hints);
    if (hints.flags & InputHint) == 0 return true;
    return hints.input != 0;
}

// Reinterprets a 32-bit unsigned value (desktop index, 0xFFFFFFFF = "all") as the signed
// 32-bit data.l[] word expected by XClientMessageEvent without a checked overflow.
u32_as_s32 :: (v: u32) -> s32 {
    if v <= 0x7FFFFFFF return cast(s32) v;
    return -cast(s32) (0xFFFFFFFF - v) - 1;
}

send_ewmh_client_message :: (
    win: *CWindow,
    message_atom: Atom,
    d0, d1, d2, d3, d4: s32
) {
    if !win.display || !win.window return;
    root := ifx win.root != 0 then win.root else XRootWindow(win.display, XDefaultScreen(win.display));

    event: XEvent;
    event.xclient.type         = ClientMessage;
    event.xclient.serial       = 0;
    event.xclient.send_event   = 1;
    event.xclient.display      = win.display;
    event.xclient.window       = win.window;
    event.xclient.message_type = message_atom;
    event.xclient.format       = 32;
    event.xclient.data.l[0]    = d0;
    event.xclient.data.l[1]    = d1;
    event.xclient.data.l[2]    = d2;
    event.xclient.data.l[3]    = d3;
    event.xclient.data.l[4]    = d4;

    XSendEvent(
        win.display, root, 0,
        SubstructureRedirectMask | SubstructureNotifyMask,
        *event);
    XFlush(win.display);
}

state_atom_for_name :: (display: *Display, name: string) -> Atom, bool {
    lower := to_lower_copy(name,, temp);
    full: string;
    if begins_with(lower, "_net_wm_state_") {
        full = to_upper_copy(lower,, temp);
    } else {
        full = tprint("_NET_WM_STATE_%", to_upper_copy(lower,, temp));
    }
    atom := XInternAtom(display, temp_c_string(full), 0);
    return atom, atom != 0;
}

window_is_unmapped :: (win: *CWindow) -> bool {
    attr: XWindowAttributes;
    if XGetWindowAttributes(win.display, win.window, *attr) == 0 return false;
    return attr.map_state == IsUnmapped;
}

set_window_state :: (win: *CWindow, name: string, enabled: bool) -> bool {
    if !win.display || !win.window return false;
    lower := to_lower_copy(name,, temp);
    action: s32 = cast(s32) (ifx enabled then 1 else 0); // _NET_WM_STATE_ADD / _NET_WM_STATE_REMOVE

    atom1, atom2: Atom;
    if lower == "maximized" || lower == "maximized_both" {
        atom1 = XInternAtom(win.display, "_NET_WM_STATE_MAXIMIZED_VERT", 0);
        atom2 = XInternAtom(win.display, "_NET_WM_STATE_MAXIMIZED_HORZ", 0);
    } else {
        ok: bool;
        atom1, ok = state_atom_for_name(win.display, name);
        if !ok {
            log_error("win:set_state: invalid state name '%'\n", name);
            return false;
        }
        atom2 = 0;
    }

    message_atom := XInternAtom(win.display, "_NET_WM_STATE", 0);

    if window_is_unmapped(win) {
        current: [..] s64;
        current.allocator = temp;
        data, actual_type, format, count, ok := read_x_property(win.display, win.window, message_atom);
        if ok {
            if actual_type == XA_ATOM && format == 32 for 0..cast(s64) count - 1 array_add(*current, (cast(*s64) data)[it]);
            XFree(data);
        }
        for wanted: Atom.[atom1, atom2] {
            if wanted == 0 continue;
            index := -1;
            for current if x_prop_u64(it) == wanted { index = it_index; break; }
            if enabled && index < 0 array_add(*current, cast(s64) wanted);
            if !enabled && index >= 0 array_ordered_remove_by_index(*current, index);
        }
        if current.count == 0 XDeleteProperty(win.display, win.window, message_atom);
        else XChangeProperty(win.display, win.window, message_atom, XA_ATOM, 32, PropModeReplace, cast(*u8) current.data, cast(s32) current.count);
        XFlush(win.display);
        return true;
    }

    send_ewmh_client_message(win, message_atom, action, cast(s32) atom1, cast(s32) atom2, 1, 0);
    return true;
}

// Reads the whole property. Returns (data, actual_type, format, count, ok); the caller frees
// `data` with XFree. Xlib hands format-32 items back as native longs (s64 on LP64).
read_x_property :: (display: *Display, window: Window, atom: Atom) -> *u8, Atom, s32, u64, bool {
    actual_type: Atom;
    actual_format: s32;
    count, remaining: u64;
    data: *u8;

    status := XGetWindowProperty(
        display, window, atom, 0, 1 << 20, 0, AnyPropertyType,
        *actual_type, *actual_format, *count, *remaining, *data);

    if status != Success || actual_type == None || !data {
        if data XFree(data);
        return null, 0, 0, 0, false;
    }
    return data, actual_type, actual_format, count, true;
}

x_prop_u64 :: (v: s64) -> u64 {
    return cast(u64) (v & 0xFFFFFFFF);
}

x_prop_u32 :: (v: s64) -> u32 {
    return cast(u32) (v & 0xFFFFFFFF);
}

get_x_window_desktop :: (display: *Display, window: Window) -> u32, bool {
    if !display || !window return 0, false;
    atom := XInternAtom(display, "_NET_WM_DESKTOP", 0);
    data, actual_type, format, count, ok := read_x_property(display, window, atom);
    if !ok return 0, false;
    defer XFree(data);
    if actual_type != XA_CARDINAL || format != 32 || count < 1 return 0, false;
    values := cast(*s64) data;
    return x_prop_u32(values[0]), true;
}

set_window_desktop :: (win: *CWindow, desktop: u32) -> bool {
    if !win.display || !win.window return false;
    atom := XInternAtom(win.display, "_NET_WM_DESKTOP", 0);
    value: s64 = cast(s64) cast(u32) desktop;
    // EWMH: before the window is mapped the client owns _NET_WM_DESKTOP; afterwards only the WM
    // writes it and clients ask with a message.
    if window_is_unmapped(win) {
        XChangeProperty(
            win.display, win.window, atom, XA_CARDINAL, 32, PropModeReplace,
            cast(*u8) *value, 1);
        XFlush(win.display);
        return true;
    }
    send_ewmh_client_message(win, atom, u32_as_s32(desktop), 1, 0, 0, 0);
    return true;
}

// The window that actually sits in the root's stacking order: the window itself, or the frame a
// window manager put it into. XRaiseWindow / XLowerWindow on a framed window only move it inside
// its frame, so they have to be applied to this one.
toplevel_of :: (win: *CWindow) -> Window {
    xid := win.window;
    while true {
        root, parent: Window;
        children: *Window;
        count: u32;
        if XQueryTree(win.display, xid, *root, *parent, *children, *count) == 0 break;
        if children XFree(children);
        if parent == 0 || parent == root break;
        xid = parent;
    }
    return xid;
}

raise_window :: (win: *CWindow) {
    if !win.display || !win.window return;
    win.toplevel = toplevel_of(win);
    XRaiseWindow(win.display, win.toplevel);
    win.stacking_dirty = true;
    XFlush(win.display);
}

lower_window :: (win: *CWindow) {
    if !win.display || !win.window return;
    win.toplevel = toplevel_of(win);
    XLowerWindow(win.display, win.toplevel);
    win.stacking_dirty = true;
    XFlush(win.display);
}

// ---- keep_below -------------------------------------------------------------------------------
// A wallpaper must stay under everything, but a window manager that restarts (awesome.restart(),
// a reload) restacks the windows it finds, and anything may raise one. The window is told about
// every restack of a top-level window (StructureNotify on itself, SubstructureNotify on the root,
// both already selected), and puts itself back when the order is no longer right:
//   - it was moved and now has a window below it that is not one of ours, or
//   - another window became the lowest one.
RELOWER_MAX_PER_SECOND :: 20;
g_relower_window_start: float64;
g_relower_count:        s32;
g_relower_warned:       bool;

is_keep_below_xid :: (windows: [] *CWindow, xid: Window) -> bool {
    for win: windows {
        if win && win.keep_below && (win.window == xid || win.toplevel == xid) return true;
    }
    return false;
}

relower_keep_below_windows :: (windows: [] *CWindow) {
    // A window manager that keeps raising us back must not turn this into a busy loop.
    now := seconds_since_init();
    if now - g_relower_window_start >= 1.0 {
        g_relower_window_start = now;
        g_relower_count = 0;
    }
    if g_relower_count >= RELOWER_MAX_PER_SECOND {
        if !g_relower_warned {
            g_relower_warned = true;
            log_error("keep_below: something keeps restacking a wallpaper window; not fighting it\n");
        }
        return;
    }
    g_relower_count += 1;

    for win: windows {
        if win && win.keep_below lower_window(win);
    }
}

// `child` was restacked and now sits directly above `above` (None: it is the lowest window).
keep_below_restacked :: (windows: [] *CWindow, child: Window, above: Window) {
    ours := is_keep_below_xid(windows, child);
    if ours {
        if above == None return;                         // already the lowest
        if is_keep_below_xid(windows, above) return;     // only other wallpaper windows below it
    } else {
        if above != None return;                         // someone else, but not at the bottom
        if !is_keep_below_xid(windows, child) {
            // a window that is not ours is now the lowest: nothing to do unless we have windows
            any := false;
            for win: windows if win && win.keep_below { any = true; break; }
            if !any return;
        }
    }
    relower_keep_below_windows(windows);
}

focus_window :: (win: *CWindow) {
    if !win.display || !win.window return;
    attr: XWindowAttributes;
    if XGetWindowAttributes(win.display, win.window, *attr) != 0 && attr.map_state != IsViewable {
        // XSetInputFocus on an unmapped window raises BadMatch (and Xlib's default handler
        // exits). Remember the request and apply it when MapNotify arrives.
        win.focus_pending = true;
        return;
    }
    win.focus_pending = false;
    XSetInputFocus(win.display, win.window, RevertToPointerRoot, CurrentTime);
    XFlush(win.display);
}

grab_window_input :: (win: *CWindow) -> bool {
    if !win.display || !win.window return false;
    attr: XWindowAttributes;
    if XGetWindowAttributes(win.display, win.window, *attr) == 0 || attr.map_state != IsViewable return false;

    keyboard := XGrabKeyboard(win.display, win.window, 1, GrabModeAsync, GrabModeAsync, CurrentTime);
    if keyboard != GrabSuccess return false;
    mask := cast(u32) (ButtonPressMask | ButtonReleaseMask | PointerMotionMask);
    pointer := XGrabPointer(win.display, win.window, 1, mask, GrabModeAsync, GrabModeAsync, 0, 0, CurrentTime);
    if pointer != GrabSuccess {
        XUngrabKeyboard(win.display, CurrentTime);
        XFlush(win.display);
        return false;
    }
    XFlush(win.display);
    return true;
}

ungrab_window_input :: (win: *CWindow) {
    if !win.display return;
    XUngrabPointer(win.display, CurrentTime);
    XUngrabKeyboard(win.display, CurrentTime);
    XFlush(win.display);
}

// Current modifier/button mask for the window. XQueryPointer gives the live server state
// (including modifier keys held before the window was focused); keys_down covers synthetic
// events and is merged in.
window_modifier_mask :: (win: *CWindow) -> u32 {
    mask: u32 = 0;
    if win && win.display && win.window {
        root := ifx win.root != 0 then win.root else XRootWindow(win.display, XDefaultScreen(win.display));
        rr, cr: Window;
        rx, ry, wx, wy: s32;
        pointer_mask: u32;
        if XQueryPointer(win.display, root, *rr, *cr, *rx, *ry, *wx, *wy, *pointer_mask) != 0 {
            mask |= pointer_mask;
        }
    }
    if win {
        if array_find(win.keys_down, XK_Shift_L) || array_find(win.keys_down, XK_Shift_R) mask |= ShiftMask;
        if array_find(win.keys_down, XK_Control_L) || array_find(win.keys_down, XK_Control_R) mask |= ControlMask;
        if array_find(win.keys_down, XK_Alt_L) || array_find(win.keys_down, XK_Alt_R) mask |= Mod1Mask;
        if array_find(win.keys_down, XK_Super_L) || array_find(win.keys_down, XK_Super_R) ||
           array_find(win.keys_down, XK_Meta_L) || array_find(win.keys_down, XK_Meta_R) mask |= Mod4Mask;
    }
    return mask;
}

modifier_mask_for_name :: (name: string) -> u32, bool {
    lower := to_lower_copy(name,, temp);
    if lower == {
        case "shift"; return ShiftMask, true;
        case "ctrl";      #through;
        case "control";   return ControlMask, true;
        case "alt";       #through;
        case "mod1";      return Mod1Mask, true;
        case "super";     #through;
        case "meta";      #through;
        case "win";       #through;
        case "windows";   #through;
        case "cmd";       #through;
        case "command";   #through;
        case "mod4";      return Mod4Mask, true;
        case "altgr";     #through;
        case "mod5";      return Mod5Mask, true;
        case "caps";      #through;
        case "capslock";  #through;
        case "lock";      return LockMask, true;
        case "num";       #through;
        case "numlock";   #through;
        case "mod2";      return Mod2Mask, true;
        case "mod3";      return Mod3Mask, true;
    }
    return 0, false;
}

get_pointer_global_pos :: (display: *Display) -> s32, s32 {
    if !display return 0, 0;
    root := XRootWindow(display, XDefaultScreen(display));
    root_return, child_return: Window;
    root_x, root_y, win_x, win_y: s32;
    mask: u32;
    if XQueryPointer(display, root, *root_return, *child_return, *root_x, *root_y, *win_x, *win_y, *mask) == 0 {
        return 0, 0;
    }
    return root_x, root_y;
}

set_window_title :: (win: *CWindow, title: string) {
    if !win.display || !win.window return;
    XStoreName(win.display, win.window, temp_c_string(title));
    XFlush(win.display);
}

set_wm_class :: (win: *CWindow, res_name: string, res_class: string) {
    if !win.display || !win.window return;

    hint := XAllocClassHint();
    if hint {
        defer XFree(hint);
        hint.res_name  = temp_c_string(res_name);
        hint.res_class = temp_c_string(res_class);
        XSetClassHint(win.display, win.window, hint);
        XFlush(win.display);
    }
}

set_ewmh_window_type :: (win: *CWindow, types: EWMH_Window_Type) {
    if !win.display || !win.window return;

    atoms: [..] Atom;
    atoms.allocator = temp;

    add :: (flag: EWMH_Window_Type, name: string) #expand {
        if `types & flag {
            array_add(*`atoms, XInternAtom(`win.display, temp_c_string(name), False));
        }
    }

    add(.DESKTOP,       "_NET_WM_WINDOW_TYPE_DESKTOP");
    add(.DOCK,          "_NET_WM_WINDOW_TYPE_DOCK");
    add(.TOOLBAR,       "_NET_WM_WINDOW_TYPE_TOOLBAR");
    add(.MENU,          "_NET_WM_WINDOW_TYPE_MENU");
    add(.UTILITY,       "_NET_WM_WINDOW_TYPE_UTILITY");
    add(.SPLASH,        "_NET_WM_WINDOW_TYPE_SPLASH");
    add(.DIALOG,        "_NET_WM_WINDOW_TYPE_DIALOG");
    add(.DROPDOWN_MENU, "_NET_WM_WINDOW_TYPE_DROPDOWN_MENU");
    add(.POPUP_MENU,    "_NET_WM_WINDOW_TYPE_POPUP_MENU");
    add(.TOOLTIP,       "_NET_WM_WINDOW_TYPE_TOOLTIP");
    add(.NOTIFICATION,  "_NET_WM_WINDOW_TYPE_NOTIFICATION");
    add(.COMBO,         "_NET_WM_WINDOW_TYPE_COMBO");
    add(.DND,           "_NET_WM_WINDOW_TYPE_DND");
    add(.NORMAL,        "_NET_WM_WINDOW_TYPE_NORMAL");

    if atoms.count == 0 return;

    wm_type_atom := XInternAtom(win.display, "_NET_WM_WINDOW_TYPE", False);
    XChangeProperty(
        win.display,
        win.window,
        wm_type_atom,
        XA_ATOM,
        32,
        PropModeReplace,
        cast(*u8) atoms.data,
        cast(s32) atoms.count,
    );
    XFlush(win.display);
}

// The unshifted keysym of a key event. Keypad keys report their navigation meaning (KP_End, KP_Left,
// ...) at index 0 while NumLock is off and the digit at index 1, so "kp1" would only match with
// NumLock on. Map them to the digit/KP_Decimal so a key means the same thing either way.
event_keysym :: (key: *XKeyEvent) -> KeySym {
    sym := XLookupKeysym(key, 0);
    if sym >= XK_KP_Home && sym <= XK_KP_Delete {
        numeric := XLookupKeysym(key, 1);
        if numeric != NoSymbol return numeric;
    }
    return sym;
}

find_window_by_xid :: (windows: [] *CWindow, xid: Window) -> *CWindow {
    for win: windows {
        if win && win.window == xid return win;
    }
    return null;
}

mark_all_stacking_dirty :: (windows: [] *CWindow) {
    for win: windows {
        if win win.stacking_dirty = true;
    }
}

monitor_events_init :: (display: *Display) {
    if g_randr_listening return;
    g_randr_listening = true;
    if !ensure_xrandr_loaded() || !g_xrr_select_input return;
    event_base, error_base: s32;
    if g_xrr_query_extension(display, *event_base, *error_base) == 0 return;
    // ScreenChange (1), CrtcChange (2), OutputChange (4)
    g_xrr_select_input(display, DefaultRootWindow(display), 1 | 2 | 4);
    g_randr_event_base = event_base;
}

clear_frame_input_edges :: () {
    for win: g_windows {
        if !win continue;
        win.mouse_pressed  = .[false, false, false];
        win.mouse_released = .[false, false, false];
        win.wheel_delta    = 0;
        array_reset_keeping_memory(*win.keys_pressed);
        array_reset_keeping_memory(*win.keys_released);
        array_reset_keeping_memory(*win.keys_repeat);
        array_reset_keeping_memory(*win.text_input);
    }
}

window_has_input_edges :: () -> bool {
    for win: g_windows {
        if !win continue;
        for win.mouse_pressed  if it return true;
        for win.mouse_released if it return true;
        if win.wheel_delta != 0 || win.keys_pressed.count || win.keys_released.count
            || win.keys_repeat.count || win.text_input.count return true;
    }
    return false;
}

poll_events :: (windows: [] *CWindow) {
    if windows.count == 0 || !x_global_display return;
    display := x_global_display;
    monitor_events_init(display);

    // Edge inputs (pressed/released/repeat/text) are accumulated across polls between
    // update() calls and cleared by clear_frame_input_edges() once a frame consumed them.
    // Otherwise an X event waking the loop before the next frame would be lost.

    event: XEvent;
    while XPending(display) > 0 {
        XNextEvent(display, *event);

        // Let the input method eat events it handles itself (dead keys, compose, IME)
        if XFilterEvent(*event, None) != 0 continue;

        // RRScreenChangeNotify and RRNotify
        if g_randr_event_base >= 0 && (event.type == g_randr_event_base || event.type == g_randr_event_base + 1) {
            g_monitors_changed = true;
            continue;
        }

        // Whatever the window did or was done to: it needs a frame. Exposure is the one that matters
        // for a window that is not animating: it is what shows the contents again after something
        // covered it, or after the server dropped them.
        if event.type == Expose || event.type == MotionNotify || event.type == KeyPress || event.type == KeyRelease
            || event.type == ButtonPress || event.type == ButtonRelease || event.type == FocusIn
            || event.type == FocusOut || event.type == ConfigureNotify || event.type == MapNotify
            || event.type == EnterNotify || event.type == LeaveNotify || event.type == PropertyNotify {
            if event.type == PropertyNotify {
                workspace_handle_property_notify(display, *event.xproperty);
            } else {
                dirty_window := find_window_by_xid(windows, event.xany.window);
                if dirty_window dirty_window.dirty = true;
            }
        }

        if event.type == {
            case ConfigureNotify;
            keep_below_restacked(windows, event.xconfigure.window, event.xconfigure.above);
            win := find_window_by_xid(windows, event.xconfigure.window);
            if win {
                if event.xconfigure.width != win.width || event.xconfigure.height != win.height {
                    win.width  = event.xconfigure.width;
                    win.height = event.xconfigure.height;
                    Simp.update_window(win.window);
                }
                // The window manager may have moved us (snapping, reparenting, etc.).
                // xconfigure.x/y are relative to the frame, so translate to root coords.
                px, py := get_window_pos(win);
                win.x = px;
                win.y = py;
            }
            mark_all_stacking_dirty(windows);

            case MapNotify;
            win := find_window_by_xid(windows, event.xany.window);
            if win && win.focus_pending {
                win.focus_pending = false;
                XSetInputFocus(win.display, win.window, RevertToPointerRoot, CurrentTime);
                XFlush(win.display);
            }
            mark_all_stacking_dirty(windows);

            case UnmapNotify;
            // No LeaveNotify arrives when a window is unmapped under the pointer; without this it
            // would stay "hovered" until the next crossing event.
            win := find_window_by_xid(windows, event.xany.window);
            if win win.hovered = false;
            mark_all_stacking_dirty(windows);

            case ReparentNotify;
            // A window manager put the window into a frame (or took it out again).
            win := find_window_by_xid(windows, event.xreparent.window);
            if win {
                win.toplevel = ifx event.xreparent.parent == win.root then win.window else event.xreparent.parent;
                // The frame is new, and new windows start on top: the lower() a script did right after
                // creating the window went to the window itself, before it was framed.
                if win.keep_below relower_keep_below_windows(windows);
            }
            mark_all_stacking_dirty(windows);

            case CirculateNotify;
            // Circulate has no sibling: on top means "above something", on the bottom "above nothing".
            keep_below_restacked(windows, event.xcirculate.window, ifx event.xcirculate.place == PlaceOnTop then cast(Window) 1 else cast(Window) None);
            mark_all_stacking_dirty(windows);

            case CreateNotify; #through;
            case DestroyNotify;
            mark_all_stacking_dirty(windows);

            case FocusIn;
            win := find_window_by_xid(windows, event.xany.window);
            if win {
                win.focused = true;
                if win.xic XSetICFocus(win.xic);
            }

            case FocusOut;
            win := find_window_by_xid(windows, event.xany.window);
            if win {
                win.focused = false;
                array_reset_keeping_memory(*win.keys_down);
                array_reset_keeping_memory(*win.keys_repeat);
                // We may lose the matching release if focus changes mid-press (e.g. Alt-Tab).
                win.mouse_down     = .[false, false, false];
                win.mouse_pressed  = .[false, false, false];
                win.mouse_released = .[false, false, false];
                win.wheel_delta    = 0;
                if win.xic XUnsetICFocus(win.xic);
            }

            case EnterNotify;
            win := find_window_by_xid(windows, event.xcrossing.window);
            if win {
                win.hovered  = true;
                win.mouse_x  = event.xcrossing.x;
                win.mouse_y  = event.xcrossing.y;
            }

            case LeaveNotify;
            win := find_window_by_xid(windows, event.xcrossing.window);
            if win {
                win.hovered = false;
                win.mouse_x = event.xcrossing.x; // where the pointer left, not the last motion event
                win.mouse_y = event.xcrossing.y;
            }

            case PropertyNotify;
            // Handled above before the per-window switch (root and foreign client properties).

            case ClientMessage;
            win := find_window_by_xid(windows, event.xany.window);
            if win && event.xclient.message_type == XInternAtom(win.display, "WM_PROTOCOLS", 0) &&
               x_prop_u64(event.xclient.data.l[0]) == win.close_atom {
                win.quit = true;
                hide_window(win);
            }

            case KeyPress;
            win := find_window_by_xid(windows, event.xany.window);
            if !win continue;

            sym := event_keysym(*event.xkey);
            if sym != NoSymbol {
                if !array_find(win.keys_down, sym) {
                    array_add(*win.keys_down, sym);
                    array_add(*win.keys_pressed, sym);
                } else if !array_find(win.keys_repeat, sym) {
                    // X11 auto-repeat sends KeyPress events while the key is held. Keep the
                    // initial press in keys_pressed and expose repeats separately.
                    array_add(*win.keys_repeat, sym);
                }
            }

            if !(event.xkey.state & (ControlMask | Mod1Mask | Mod4Mask)) {
                buf: [64] u8;
                len: s32;
                if win.xic {
                    status: s32;
                    len = Xutf8LookupString(win.xic, *event.xkey, buf.data, buf.count, null, *status);
                    if status != XLookupChars && status != XLookupBoth len = 0;
                } else {
                    len = XLookupString(*event.xkey, buf.data, buf.count, null, null);
                }

                // Control keys (Return, Tab, Backspace, Delete, Escape...) are not text.
                if len > 0 && buf[0] >= 0x20 && buf[0] != 0x7f {
                    for i: 0..len - 1 array_add(*win.text_input, buf[i]);
                }
            }

            case KeyRelease;
            win := find_window_by_xid(windows, event.xany.window);
            if !win continue;

            sym := event_keysym(*event.xkey);
            if sym != NoSymbol {
                // Skip X11 auto-repeat fake KeyRelease/KeyPress pairs for the same window
                if XPending(display) > 0 {
                    next: XEvent;
                    XPeekEvent(display, *next);
                    if next.type == KeyPress &&
                       next.xkey.window == event.xkey.window &&
                       next.xkey.time == event.xkey.time &&
                       next.xkey.keycode == event.xkey.keycode {
                        continue;
                    }
                }
                array_unordered_remove_by_value(*win.keys_down, sym);
                array_add(*win.keys_released, sym);
            }

            case MotionNotify;
            win := find_window_by_xid(windows, event.xany.window);
            if win {
                win.mouse_x = event.xmotion.x;
                win.mouse_y = event.xmotion.y;
            }

            case ButtonPress;
            win := find_window_by_xid(windows, event.xany.window);
            if !win continue;
            if event.xbutton.button == {
                case 1;
                win.mouse_down[Mouse_Button.LEFT]    = true;
                win.mouse_pressed[Mouse_Button.LEFT] = true;
                case 2;
                win.mouse_down[Mouse_Button.MIDDLE]    = true;
                win.mouse_pressed[Mouse_Button.MIDDLE] = true;
                case 3;
                win.mouse_down[Mouse_Button.RIGHT]    = true;
                win.mouse_pressed[Mouse_Button.RIGHT] = true;
                case 4;
                win.wheel_delta += 1;
                case 5;
                win.wheel_delta -= 1;
            }

            case ButtonRelease;
            win := find_window_by_xid(windows, event.xany.window);
            if !win continue;
            if event.xbutton.button == {
                case 1;
                win.mouse_down[Mouse_Button.LEFT]     = false;
                win.mouse_released[Mouse_Button.LEFT] = true;
                case 2;
                win.mouse_down[Mouse_Button.MIDDLE]     = false;
                win.mouse_released[Mouse_Button.MIDDLE] = true;
                case 3;
                win.mouse_down[Mouse_Button.RIGHT]     = false;
                win.mouse_released[Mouse_Button.RIGHT] = true;
            }
        }
    }
}

begin_drawing :: (win: *CWindow) {
    Simp.set_render_target(win.window, .LEFT_HANDED);
    win.drawing = true;
}

// Keep the X window background equal to the last clear color. The server fills newly exposed
// areas during a resize with this pixel before the next GL frame, avoiding transparent flashes.
set_window_background_color :: (win: *CWindow, r, g, b, a: float) {
    if !win.display || !win.window return;
    ri := clamp(cast(s32) (r * 255.0 + 0.5), 0, 255);
    gi := clamp(cast(s32) (g * 255.0 + 0.5), 0, 255);
    bi := clamp(cast(s32) (b * 255.0 + 0.5), 0, 255);
    ai := clamp(cast(s32) (a * 255.0 + 0.5), 0, 255);
    pixel := ((cast(s64) ai) << 24) | ((cast(s64) ri) << 16) | ((cast(s64) gi) << 8) | (cast(s64) bi);
    if cast(u64) pixel == cast(u64) win.background_pixel return;
    win.background_pixel = cast(u32) pixel;
    XSetWindowBackground(win.display, win.window, cast(u64) pixel);
    XFlush(win.display);
}

end_drawing :: (win: *CWindow) {
    draw_error_banner(win, false);
    Simp.immediate_flush();
    win.drawing = false;
    Simp.swap_buffers(win.window);
}

// Selects the monitor containing the window center (then the largest overlap, then primary).
monitor_for_window :: (win: *CWindow) -> Monitor, bool {
    monitors := get_monitors(temp);
    if monitors.count == 0 return .{}, false;

    cx := win.x + win.width / 2;
    cy := win.y + win.height / 2;
    for m: monitors {
        if cx >= cast(s64) m.x && cx < cast(s64) m.x + cast(s64) m.w &&
           cy >= cast(s64) m.y && cy < cast(s64) m.y + cast(s64) m.h return m, true;
    }

    best := monitors[0];
    best_area: s64 = -1;
    win_x2 := win.x + win.width;
    win_y2 := win.y + win.height;
    for m: monitors {
        ix1 := max(win.x, cast(s64) m.x);
        iy1 := max(win.y, cast(s64) m.y);
        ix2 := min(win_x2, cast(s64) m.x + cast(s64) m.w);
        iy2 := min(win_y2, cast(s64) m.y + cast(s64) m.h);
        area: s64 = 0;
        if ix2 > ix1 && iy2 > iy1 area = (ix2 - ix1) * (iy2 - iy1);
        if area > best_area {
            best_area = area;
            best = m;
        }
    }
    return best, true;
}

// start < 0 means "monitor edge", stop < 0 means "monitor far edge" (the per-monitor default).
set_strut :: (win: *CWindow, edge: Strut_Edge, thickness: s64, start: s64 = -1, end: s64 = -1) {
    if !win.display || !win.window return;

    horizontal := edge == .TOP || edge == .BOTTOM;
    span_start := start;
    span_end := end;

    // The strut distance counts from the edge of the whole screen, not of the monitor the bar is on:
    // a bar 32 px high at the bottom of a monitor that ends above the screen's bottom edge reserves
    // 32 + the gap.
    reserved := thickness;
    mon, has_mon := monitor_for_window(win);
    if has_mon {
        screen := XDefaultScreen(win.display);
        if edge == {
            case .LEFT;   reserved += cast(s64) mon.x;
            case .TOP;    reserved += cast(s64) mon.y;
            case .RIGHT;  reserved += cast(s64) XDisplayWidth(win.display, screen)  - (cast(s64) mon.x + cast(s64) mon.w);
            case .BOTTOM; reserved += cast(s64) XDisplayHeight(win.display, screen) - (cast(s64) mon.y + cast(s64) mon.h);
        }
    }

    if span_start < 0 || span_end < 0 {
        if has_mon {
            mon_start: s64 = ifx horizontal then mon.x else mon.y;
            mon_size:  s64 = ifx horizontal then mon.w else mon.h;
            if span_start < 0 span_start = mon_start;
            if span_end < 0 span_end = mon_start + mon_size - 1;
        }
    }
    if span_start < 0 span_start = 0;
    if span_end < 0 {
        screen := XDefaultScreen(win.display);
        if horizontal {
            span_end = XDisplayWidth(win.display, screen) - 1;
        } else {
            span_end = XDisplayHeight(win.display, screen) - 1;
        }
    }

    // _NET_WM_STRUT_PARTIAL:
    // [0] left, [1] right, [2] top, [3] bottom,
    // [4] left_start_y,   [5] left_end_y,
    // [6] right_start_y,  [7] right_end_y,
    // [8] top_start_x,    [9] top_end_x,
    // [10] bottom_start_x,[11] bottom_end_x
    partial: [12] u64;
    legacy:  [4]  u64;

    t := cast(u64) max(reserved, 0);
    s := cast(u64) span_start;
    e := cast(u64) span_end;

    if edge == {
        case .LEFT;
            partial[0] = t;  partial[4] = s;  partial[5] = e;
            legacy[0]  = t;
        case .RIGHT;
            partial[1] = t;  partial[6] = s;  partial[7] = e;
            legacy[1]  = t;
        case .TOP;
            partial[2] = t;  partial[8] = s;  partial[9] = e;
            legacy[2]  = t;
        case .BOTTOM;
            partial[3] = t;  partial[10] = s; partial[11] = e;
            legacy[3]  = t;
    }

    partial_atom := XInternAtom(win.display, "_NET_WM_STRUT_PARTIAL", False);
    legacy_atom  := XInternAtom(win.display, "_NET_WM_STRUT", False);

    XChangeProperty(
        win.display, win.window, partial_atom, XA_CARDINAL, 32, PropModeReplace,
        cast(*u8) partial.data, cast(s32) partial.count,
    );
    XChangeProperty(
        win.display, win.window, legacy_atom, XA_CARDINAL, 32, PropModeReplace,
        cast(*u8) legacy.data, cast(s32) legacy.count,
    );
    XFlush(win.display);
}

clear_strut :: (win: *CWindow) {
    if !win.display || !win.window return;

    XDeleteProperty(win.display, win.window, XInternAtom(win.display, "_NET_WM_STRUT_PARTIAL", False));
    XDeleteProperty(win.display, win.window, XInternAtom(win.display, "_NET_WM_STRUT", False));
    XFlush(win.display);
}

set_window_pos :: (win: *CWindow, x: s64, y: s64) {
    if !win.display || !win.window return;
    win.x = x;
    win.y = y;
    XMoveWindow(win.display, win.window, cast(s32) x, cast(s32) y);
    XFlush(win.display);
}

get_window_pos :: (win: *CWindow) -> s32, s32 {
    if !win.display || !win.window return 0, 0;
    rx, ry: s32;
    dummy: Window;
    root := ifx win.root != 0 then win.root else XRootWindow(win.display, XDefaultScreen(win.display));
    XTranslateCoordinates(win.display, win.window, root, 0, 0, *rx, *ry, *dummy);
    return rx, ry;
}

// Allows or prevents user/WM resizing with WM_NORMAL_HINTS. Not resizable pins min and max
// to the window's current size; resizable removes the constraint.
set_window_decorations :: (win: *CWindow, enabled: bool) {
    if !win.display || !win.window return;
    MWM_HINTS_DECORATIONS :: 2;
    hints: [5] u64;
    hints[0] = MWM_HINTS_DECORATIONS;
    hints[2] = ifx enabled then 1 else 0;
    atom := XInternAtom(win.display, "_MOTIF_WM_HINTS", False);
    XChangeProperty(win.display, win.window, atom, atom, 32, PropModeReplace, cast(*u8) hints.data, 5);
    XFlush(win.display);
}

set_window_resizable :: (win: *CWindow, resizable: bool) {
    if !win.display || !win.window return;
    win.resizable = resizable;

    if resizable {
        XDeleteProperty(win.display, win.window, XInternAtom(win.display, "WM_NORMAL_HINTS", False));
    } else {
        hints: XSizeHints;
        hints.flags      = PMinSize | PMaxSize;
        hints.min_width  = cast(s32) win.width;
        hints.min_height = cast(s32) win.height;
        hints.max_width  = cast(s32) win.width;
        hints.max_height = cast(s32) win.height;
        XSetWMNormalHints(win.display, win.window, *hints);
    }
    XFlush(win.display);
}

set_window_size :: (win: *CWindow, width: s64, height: s64) {
    if !win.display || !win.window return;
    if width <= 0 || height <= 0 return;

    win.width  = width;
    win.height = height;

    if !win.resizable set_window_resizable(win, false);

    XResizeWindow(win.display, win.window, cast(u32) width, cast(u32) height);
    XFlush(win.display);
    Simp.update_window(win.window);
}

get_toplevel_window :: (display: *Display, win: Window) -> Window {
    root, parent: Window;
    children: *Window;
    nchildren: u32;
    curr := win;

    while true {
        if XQueryTree(display, curr, *root, *parent, *children, *nchildren) == 0 break;
        if children XFree(children);
        if parent == root || parent == 0 return curr;
        curr = parent;
    }
    return win;
}

refresh_occluding_rects :: (win: *CWindow) {
    if !win.display || !win.window || !win.root return;

    array_reset_keeping_memory(*win.occluding_rects);
    win.stacking_dirty = false;

    our_x, our_y: s32;
    dummy: Window;
    XTranslateCoordinates(win.display, win.window, win.root, 0, 0, *our_x, *our_y, *dummy);
    our_x2 := our_x + cast(s32) win.width;
    our_y2 := our_y + cast(s32) win.height;

    top_self := get_toplevel_window(win.display, win.window);

    r, p: Window;
    children: *Window;
    count: u32;
    if XQueryTree(win.display, win.root, *r, *p, *children, *count) == 0 return;
    defer if children XFree(children);

    found_self := false;
    for i: 0..cast(s64) count - 1 {
        child := children[i];
        if !found_self {
            if child == top_self found_self = true;
            continue;
        }

        attr: XWindowAttributes;
        if XGetWindowAttributes(win.display, child, *attr) == 0 continue;
        if attr.map_state != IsViewable continue;
        if attr.class == InputOnly continue;

        ix1 := max(our_x, attr.x);
        iy1 := max(our_y, attr.y);
        ix2 := min(our_x2, attr.x + attr.width);
        iy2 := min(our_y2, attr.y + attr.height);

        if ix2 > ix1 && iy2 > iy1 {
            array_add(*win.occluding_rects, Rect.{
                x = ix1 - our_x,
                y = iy1 - our_y,
                w = ix2 - ix1,
                h = iy2 - iy1,
            });
        }
    }
}

get_occluding_rects :: (win: *CWindow) -> [] Rect {
    if win.stacking_dirty {
        refresh_occluding_rects(win);
    }
    return win.occluding_rects;
}

is_window_covered :: (win: *CWindow) -> bool {
    return get_occluding_rects(win).count > 0;
}

LUA_REGISTRYINDEX :: -10000;
LUA_T_NIL         :: 0;
LUA_T_BOOLEAN     :: 1;
LUA_T_NUMBER      :: 3;
LUA_T_STRING      :: 4;
LUA_T_TABLE       :: 5;
WINDOW_MT_KEY     :: "cwindow.metatable";

g_windows:          [..] *CWindow; // handle = index + 1, null = free slot
g_active_window_id: s64;           // 0 = none
g_target_fps:       s64 = DEFAULT_TARGET_FPS;
g_ever_had_window:  bool;
g_app_quit:         bool;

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
        if win && !win.quit && win.focused return win;
    }
    return window_get_active();
}

window_destroy_slot :: (id: s64) {
    win := window_get(id);
    if !win return;

    if g_active_window_id == id {
        Simp.immediate_flush();
        Simp.immediate_set_texture(null);
    }

    destroy_cwindow(win);
    free(win);
    g_windows[id - 1] = null;

    if g_active_window_id == id {
        g_active_window_id = 0;
        for other, i: g_windows {
            if other && !other.quit {
                g_active_window_id = i + 1;
                Simp.set_render_target(other.window, .LEFT_HANDED);
                break;
            }
        }
    }
}

windows_destroy_all :: () {
    for win, i: g_windows {
        if win {
            destroy_cwindow(win);
            free(win);
            g_windows[i] = null;
        }
    }
    array_reset(*g_windows);
    g_active_window_id = 0;
}

// Accepts a window object ({ id = N }) or raw integer id.
lua_get_window_id :: (L: *Lua.lua_State, idx: s32) -> s64 {
    t := Lua.lua_type(L, idx);
    if t == LUA_T_TABLE {
        return opt_table_int(L, idx, "id", 0);
    }
    if Lua.lua_isnumber(L, idx) return cast(s64) Lua.lua_tointeger(L, idx);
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

parse_ewmh_type :: (name: string) -> EWMH_Window_Type, bool {
    if name == {
        case "desktop";       return .DESKTOP, true;
        case "dock";          return .DOCK, true;
        case "toolbar";       return .TOOLBAR, true;
        case "menu";          return .MENU, true;
        case "utility";       return .UTILITY, true;
        case "splash";        return .SPLASH, true;
        case "dialog";        return .DIALOG, true;
        case "dropdown_menu"; return .DROPDOWN_MENU, true;
        case "popup_menu";    return .POPUP_MENU, true;
        case "tooltip";       return .TOOLTIP, true;
        case "notification";  return .NOTIFICATION, true;
        case "combo";         return .COMBO, true;
        case "dnd";           return .DND, true;
        case "normal";        return .NORMAL, true;
    }
    return 0, false;
}

parse_strut_edge :: (name: string) -> Strut_Edge, bool {
    if name == {
        case "left";   return .LEFT,   true;
        case "right";  return .RIGHT,  true;
        case "top";    return .TOP,    true;
        case "bottom"; return .BOTTOM, true;
    }
    return .TOP, false;
}

parse_mouse_button :: (name: string) -> Mouse_Button, bool {
    if name == {
        case "left";   return .LEFT,   true;
        case "middle"; return .MIDDLE, true;
        case "right";  return .RIGHT,  true;
    }
    return .LEFT, false;
}

parse_keysym :: (name: string) -> KeySym {
    lower := to_lower_copy(name,, temp);
    if lower == {
        case "esc";       #through;
        case "escape";    return XK_Escape;
        case "enter";     #through;
        case "return";    return XK_Return;
        case "kp_enter";  #through;
        case "keypadenter"; return XK_KP_Enter;
        case "space";     #through;
        case "spacebar";  return XK_space;
        case "tab";       return XK_Tab;
        case "backtab";   return XK_ISO_Left_Tab;
        case "backspace"; #through;
        case "bksp";      #through;
        case "back";      return XK_BackSpace;
        case "delete";    #through;
        case "del";       return XK_Delete;
        case "insert";    #through;
        case "ins";       return XK_Insert;
        case "left";      #through;
        case "arrowleft"; #through;
        case "leftarrow"; return XK_Left;
        case "right";      #through;
        case "arrowright"; #through;
        case "rightarrow"; return XK_Right;
        case "up";        #through;
        case "arrowup";   #through;
        case "uparrow";   return XK_Up;
        case "down";      #through;
        case "arrowdown"; #through;
        case "downarrow"; return XK_Down;
        case "home";      return XK_Home;
        case "end";       return XK_End;
        case "begin";     return XK_Begin;
        case "pageup";    #through;
        case "page_up";   #through;
        case "pgup";      #through;
        case "prior";     return XK_Page_Up;
        case "pagedown";  #through;
        case "page_down"; #through;
        case "pgdn";      #through;
        case "next";      return XK_Page_Down;
        case "shift";     #through;
        case "lshift";    #through;
        case "shift_l";   return XK_Shift_L;
        case "rshift";    #through;
        case "shift_r";   return XK_Shift_R;
        case "ctrl";      #through;
        case "control";   #through;
        case "lctrl";     #through;
        case "control_l"; return XK_Control_L;
        case "rctrl";     #through;
        case "control_r"; return XK_Control_R;
        case "alt";       #through;
        case "lalt";      #through;
        case "alt_l";     return XK_Alt_L;
        case "ralt";      #through;
        case "alt_r";     return XK_Alt_R;
        case "meta";      #through;
        case "lmeta";     #through;
        case "meta_l";    return XK_Meta_L;
        case "rmeta";     #through;
        case "meta_r";    return XK_Meta_R;
        case "super";     #through;
        case "win";       #through;
        case "windows";   #through;
        case "cmd";       #through;
        case "command";   #through;
        case "lsuper";    #through;
        case "super_l";   return XK_Super_L;
        case "rsuper";    #through;
        case "super_r";   return XK_Super_R;
        case "capslock";  #through;
        case "caps";      return XK_Caps_Lock;
        case "numlock";   return XK_Num_Lock;
        case "scrolllock"; return XK_Scroll_Lock;
        case "pause";     return XK_Pause;
        case "print";     #through;
        case "printscreen"; #through;
        case "sysrq";     return XK_Print;
        case "menu";      return XK_Menu;
        case "0"; return XK_0; case "1"; return XK_1;
        case "2"; return XK_2; case "3"; return XK_3;
        case "4"; return XK_4; case "5"; return XK_5;
        case "6"; return XK_6; case "7"; return XK_7;
        case "8"; return XK_8; case "9"; return XK_9;
        case "f1";  return XK_F1;  case "f2";  return XK_F2;
        case "f3";  return XK_F3;  case "f4";  return XK_F4;
        case "f5";  return XK_F5;  case "f6";  return XK_F6;
        case "f7";  return XK_F7;  case "f8";  return XK_F8;
        case "f9";  return XK_F9;  case "f10"; return XK_F10;
        case "f11"; return XK_F11; case "f12"; return XK_F12;
        case "kp0"; return XK_KP_0; case "kp1"; return XK_KP_1;
        case "kp2"; return XK_KP_2; case "kp3"; return XK_KP_3;
        case "kp4"; return XK_KP_4; case "kp5"; return XK_KP_5;
        case "kp6"; return XK_KP_6; case "kp7"; return XK_KP_7;
        case "kp8"; return XK_KP_8; case "kp9"; return XK_KP_9;
        case "kp_add"; return XK_KP_Add;
        case "kp_subtract"; #through;
        case "kp_sub";      return XK_KP_Subtract;
        case "kp_multiply"; #through;
        case "kp_mul";      return XK_KP_Multiply;
        case "kp_divide";   #through;
        case "kp_div";      return XK_KP_Divide;
        case "kp_decimal";  #through;
        case "kp_period";   return XK_KP_Decimal;
        case "kp_separator"; return XK_KP_Separator;
        case "kp_equal"; return XK_KP_Equal;
        case "f13"; return XK_F13; case "f14"; return XK_F14;
        case "f15"; return XK_F15; case "f16"; return XK_F16;
        case "f17"; return XK_F17; case "f18"; return XK_F18;
        case "f19"; return XK_F19; case "f20"; return XK_F20;
        case "f21"; return XK_F21; case "f22"; return XK_F22;
        case "f23"; return XK_F23; case "f24"; return XK_F24;
    }
    // XLookupKeysym(.., 0) always reports the unshifted keysym, so "A" has to mean `a`.
    if name.count == 1 && name[0] >= #char "A" && name[0] <= #char "Z" return XStringToKeysym(temp_c_string(lower));
    return XStringToKeysym(temp_c_string(name));
}

is_bare_modifier_name :: (name: string) -> bool {
    lower := to_lower_copy(name,, temp);
    return lower == "shift" || lower == "ctrl" || lower == "control" || lower == "alt" ||
           lower == "meta" || lower == "super" || lower == "win" || lower == "windows" ||
           lower == "cmd" || lower == "command";
}

// "shift", "ctrl", "alt", "super" name both keys of the pair.
key_pair_other :: (sym: KeySym) -> KeySym {
    if sym == XK_Shift_L   return XK_Shift_R;
    if sym == XK_Control_L return XK_Control_R;
    if sym == XK_Alt_L     return XK_Alt_R;
    if sym == XK_Meta_L    return XK_Meta_R;
    if sym == XK_Super_L   return XK_Super_R;
    return NoSymbol;
}

push_monitor_table :: (L: *Lua.lua_State, m: Monitor, id: s64) {
    Lua.lua_createtable(L, 0, 9);
    Lua.lua_pushinteger(L, id);     Lua.set_field(L, -2, "id");
    Lua.lua_pushinteger(L, m.x);    Lua.set_field(L, -2, "x");
    Lua.lua_pushinteger(L, m.y);    Lua.set_field(L, -2, "y");
    Lua.lua_pushinteger(L, m.w);    Lua.set_field(L, -2, "w");
    Lua.lua_pushinteger(L, m.h);    Lua.set_field(L, -2, "h");
    Lua.lua_pushinteger(L, m.mm_w); Lua.set_field(L, -2, "mm_w");
    Lua.lua_pushinteger(L, m.mm_h); Lua.set_field(L, -2, "mm_h");
    Lua.push_bool(L, m.primary);    Lua.set_field(L, -2, "primary");
    Lua.lua_pushlstring(L, m.name.data, cast(u64) m.name.count);
    Lua.set_field(L, -2, "name");
}

// monitor.get_all() -> { { id, x, y, w, h, mm_w, mm_h, primary, name }, ... }
lua_monitor_get_all :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        monitors := get_monitors(temp);
        Lua.lua_createtable(L, cast(s32) monitors.count, 0);
        for m, idx: monitors {
            push_monitor_table(L, m, idx + 1);
            Lua.lua_rawseti(L, -2, cast(s32) (idx + 1));
        }
    }
    return 1;
}

// monitor.get_primary() -> { id, x, y, w, h, mm_w, mm_h, primary, name } | nil
lua_monitor_get_primary :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        monitors := get_monitors(temp);
        if monitors.count == 0 {
            Lua.lua_pushnil(L);
            return 1;
        }

        primary_idx := 0;
        for m, idx: monitors {
            if m.primary {
                primary_idx = idx;
                break;
            }
        }
        push_monitor_table(L, monitors[primary_idx], primary_idx + 1);
    }
    return 1;
}

Monitor_Rect :: struct {
    x, y, w, h: s64;
}

Window_Rect :: struct {
    x, y, w, h: s64;
}

monitors_bounds :: (monitors: [] Monitor) -> Monitor_Rect, bool {
    if monitors.count == 0 return .{}, false;

    first := monitors[0];
    min_x := cast(s64) first.x;
    min_y := cast(s64) first.y;
    max_x := min_x + cast(s64) first.w;
    max_y := min_y + cast(s64) first.h;

    for m: monitors {
        x := cast(s64) m.x;
        y := cast(s64) m.y;
        if x < min_x min_x = x;
        if y < min_y min_y = y;
        if x + cast(s64) m.w > max_x max_x = x + cast(s64) m.w;
        if y + cast(s64) m.h > max_y max_y = y + cast(s64) m.h;
    }
    return .{ min_x, min_y, max_x - min_x, max_y - min_y }, true;
}

primary_monitor_rect :: () -> Monitor_Rect, bool {
    monitors := get_monitors(temp);
    if monitors.count == 0 return .{}, false;

    for m: monitors {
        if m.primary return .{ m.x, m.y, m.w, m.h }, true;
    }
    m := monitors[0];
    return .{ m.x, m.y, m.w, m.h }, true;
}

// Resolves opts.monitor into a root-coordinate rectangle.
// Returns (rect, present, ok). `present` is false when the option is absent.
resolve_monitor_option :: (L: *Lua.lua_State, opts_idx: s32) -> Monitor_Rect, bool, bool {
    push_table_field(L, opts_idx, "monitor");
    defer Lua.lua_pop(L, 1);

    t := Lua.lua_type(L, -1);
    if t == LUA_T_NIL return .{}, false, false;

    if t == LUA_T_NUMBER {
        idx := cast(s64) Lua.lua_tointeger(L, -1);
        monitors := get_monitors(temp);
        if idx < 1 || idx > monitors.count {
            log_error("window.create: monitor index % is out of range (1..%)\n", idx, monitors.count);
            return .{}, true, false;
        }
        m := monitors[idx - 1];
        return .{ m.x, m.y, m.w, m.h }, true, true;
    }

    if t == LUA_T_STRING {
        name := Lua.to_string(L, -1);
        monitors := get_monitors(temp);

        if name == "all" {
            rect, ok := monitors_bounds(monitors);
            if !ok {
                log_error("window.create: no monitors found for monitor='all'\n");
                return .{}, true, false;
            }
            return rect, true, true;
        }

        if name == "primary" {
            if monitors.count == 0 {
                log_error("window.create: no monitors found for monitor='primary'\n");
                return .{}, true, false;
            }
            for m: monitors {
                if m.primary return .{ m.x, m.y, m.w, m.h }, true, true;
            }
            m := monitors[0];
            return .{ m.x, m.y, m.w, m.h }, true, true;
        }

        for m: monitors {
            if m.name == name return .{ m.x, m.y, m.w, m.h }, true, true;
        }
        log_error("window.create: unknown monitor '%'\n", name);
        return .{}, true, false;
    }

    if t == LUA_T_TABLE {
        x := opt_table_int(L, -1, "x", 0);
        y := opt_table_int(L, -1, "y", 0);
        w := opt_table_int(L, -1, "w", 0);
        h := opt_table_int(L, -1, "h", 0);
        if w <= 0 || h <= 0 {
            log_error("window.create: monitor table needs x, y, w, h\n");
            return .{}, true, false;
        }
        return .{ x, y, w, h }, true, true;
    }

    log_error("window.create: monitor must be a number, string, or monitor table\n");
    return .{}, true, false;
}

window_rect_from_opts :: (L: *Lua.lua_State, opts_idx: s32, has_opts: bool) -> Window_Rect, bool {
    x: s64 = 0;
    y: s64 = 0;
    w: s64 = 800;
    h: s64 = 600;
    fullscreen := false;
    monitor := Monitor_Rect.{};
    has_monitor := false;

    if has_opts {
        x = opt_table_int(L, opts_idx, "x", 0);
        y = opt_table_int(L, opts_idx, "y", 0);
        w = opt_table_int(L, opts_idx, "w", 800);
        h = opt_table_int(L, opts_idx, "h", 600);
        fullscreen = opt_table_bool(L, opts_idx, "fullscreen", false);

        rect, present, ok := resolve_monitor_option(L, opts_idx);
        if present && !ok return .{}, false;
        if present {
            monitor = rect;
            has_monitor = true;
        }
    }

    if fullscreen {
        if !has_monitor {
            rect, ok := primary_monitor_rect();
            if !ok {
                log_error("window.create: no monitors found for fullscreen\n");
                return .{}, false;
            }
            monitor = rect;
            has_monitor = true;
        }
        return .{ monitor.x, monitor.y, monitor.w, monitor.h }, true;
    }

    if has_monitor {
        x += monitor.x;
        y += monitor.y;
    }
    return .{ x, y, w, h }, true;
}

// Creates the window for an already-resolved root-coordinate rectangle. Returns its id (0 on failure).
create_window_in_rect :: (L: *Lua.lua_State, opts_idx: s32, has_opts: bool, x, y, w, h: s64) -> s64 {
    title := "window";
    msaa: s32 = 0;
    override_redirect := false;
    resizable := true;
    coords := Coord_System.PIXELS;
    wm_input := true;
    decorations := true;

    if has_opts {
        title             = opt_table_string(L, opts_idx, "title", "window");
        msaa              = cast(s32) opt_table_int(L, opts_idx, "msaa", 0);
        override_redirect = opt_table_bool(L, opts_idx, "override_redirect", false);
        resizable         = opt_table_bool(L, opts_idx, "resizable", true);
        wm_input          = opt_table_bool(L, opts_idx, "wm_input", true);
        decorations       = opt_table_bool(L, opts_idx, "decorations", true);

        coords_name := opt_table_string(L, opts_idx, "coords", "pixels");
        parsed_coords, coords_ok := parse_coord_system(coords_name);
        if !coords_ok {
            log_error("window.create: unknown coords '%' (expected 'pixels' or 'normalized')\n", coords_name);
            return 0;
        }
        coords = parsed_coords;

        push_table_field(L, opts_idx, "fps");
        if Lua.lua_isnumber(L, -1) {
            g_target_fps = cast(s64) Lua.lua_tointeger(L, -1);
        }
        Lua.lua_pop(L, 1);
    }

    raw_win, ok := create_cwindow(cast(int) w, cast(int) h, title, x = cast(int) x, y = cast(int) y, wanted_msaa = msaa, override_redirect = override_redirect, map = false);
    if !ok {
        log_error("window.create: failed to create %x% window '%'\n", w, h, title);
        return 0;
    }

    win := New(CWindow);
    win.* = raw_win;
    win.resizable = resizable;
    win.coords = coords;

    slot := -1;
    for g_windows if !it { slot = it_index; break; }
    if slot < 0 {
        array_add(*g_windows, win);
        slot = g_windows.count - 1;
    } else {
        g_windows[slot] = win;
    }
    id := slot + 1;
    g_ever_had_window = true;

    if g_active_window_id == 0 {
        g_active_window_id = id;
        Simp.set_render_target(win.window, .LEFT_HANDED);
        shaders_poll_reload();
    }

    type_flags: EWMH_Window_Type;

    if has_opts {
        push_table_field(L, opts_idx, "ewmh_type");
        et := Lua.lua_type(L, -1);
        flags: EWMH_Window_Type;
        if et == LUA_T_STRING {
            name := Lua.to_string(L, -1);
            flag, fok := parse_ewmh_type(name);
            if fok flags |= flag;
            else log_error("Unknown EWMH window type: '%'\n", name);
        } else if et == LUA_T_TABLE {
            tbl_idx := Lua.lua_gettop(L);
            i: s32 = 1;
            while true {
                Lua.lua_rawgeti(L, tbl_idx, i);
                if Lua.lua_type(L, -1) != LUA_T_STRING {
                    Lua.lua_pop(L, 1);
                    break;
                }
                name := Lua.to_string(L, -1);
                flag, fok := parse_ewmh_type(name);
                if fok flags |= flag;
                else log_error("Unknown EWMH window type: '%'\n", name);
                Lua.lua_pop(L, 1);
                i += 1;
            }
        }
        Lua.lua_pop(L, 1);
        if flags != 0 set_ewmh_window_type(win, flags);
        type_flags = flags;

        push_table_field(L, opts_idx, "wm_class");
        if Lua.lua_type(L, -1) == LUA_T_TABLE {
            tbl_idx := Lua.lua_gettop(L);
            Lua.lua_rawgeti(L, tbl_idx, 1);
            res_name := ifx Lua.lua_type(L, -1) == LUA_T_STRING then copy_string(Lua.to_string(L, -1),, temp) else "";
            Lua.lua_pop(L, 1);

            Lua.lua_rawgeti(L, tbl_idx, 2);
            res_class := ifx Lua.lua_type(L, -1) == LUA_T_STRING then copy_string(Lua.to_string(L, -1),, temp) else "";
            Lua.lua_pop(L, 1);

            if res_name.count > 0 && res_class.count > 0 {
                set_wm_class(win, res_name, res_class);
            }
        }
        Lua.lua_pop(L, 1);

        push_table_field(L, opts_idx, "strut");
        if Lua.lua_type(L, -1) == LUA_T_TABLE {
            tbl_idx := Lua.lua_gettop(L);
            edge_name := opt_table_string(L, tbl_idx, "edge", "");
            edge, eok := parse_strut_edge(edge_name);
            thickness := opt_table_int(L, tbl_idx, "thickness", 0);
            start_pos := opt_table_int(L, tbl_idx, "start", -1);
            stop_pos  := opt_table_int(L, tbl_idx, "stop", -1);
            if eok && thickness > 0 {
                set_strut(win, edge, thickness, start_pos, stop_pos);
            }
        }
        Lua.lua_pop(L, 1);
    }

    if has_opts {
        accept_input := opt_table_bool(L, opts_idx, "input", true);
        if opt_table_bool(L, opts_idx, "click_through", false) accept_input = false;
        if !accept_input set_window_input_enabled(win, false);
    }

    // Workspace and WM state, written before the window is mapped so the WM honours it from the start.
    //   keep_below = true     put itself back at the bottom whenever something raises it (default for desktop)
    //   desktop = "all" | n   the workspace (0-based); "all" is _NET_WM_DESKTOP = 0xFFFFFFFF
    //   sticky  = true        on every workspace (desktop = "all" plus the sticky state)
    //   state   = { "sticky", "below", "skip_taskbar", "skip_pager", "above", ... }  (replaces the defaults)
    // `desktop` and `dock` windows default to all workspaces, sticky, and hidden from taskbars and pagers;
    // `desktop` windows also stay below.
    {
        states: [..] string;
        states.allocator = temp;
        want_desktop: s64 = -2; // -2: leave it to the WM, -1: all workspaces, n: workspace n

        if (type_flags & .DESKTOP) != 0 || (type_flags & .DOCK) != 0 {
            want_desktop = -1;
            array_add(*states, "sticky");
            array_add(*states, "skip_taskbar");
            array_add(*states, "skip_pager");
            if (type_flags & .DESKTOP) != 0 array_add(*states, "below");
        }

        if has_opts {
            if opt_table_bool(L, opts_idx, "sticky", false) {
                want_desktop = -1;
                already := false;
                for states if it == "sticky" already = true;
                if !already array_add(*states, "sticky");
            }

            push_table_field(L, opts_idx, "desktop");
            dt := Lua.lua_type(L, -1);
            if dt == LUA_T_STRING {
                dname := to_lower_copy(Lua.to_string(L, -1),, temp);
                if dname == "all" || dname == "sticky" then want_desktop = -1;
                else log_error("window.create: desktop must be \"all\" or a workspace number, not '%'\n", dname);
            } else if dt == LUA_T_NUMBER {
                want_desktop = max(cast(s64) Lua.lua_tointeger(L, -1), 0);
            }
            Lua.lua_pop(L, 1);

            push_table_field(L, opts_idx, "state");
            st := Lua.lua_type(L, -1);
            if st == LUA_T_STRING {
                states.count = 0;
                array_add(*states, copy_string(Lua.to_string(L, -1),, temp));
            } else if st == LUA_T_TABLE {
                states.count = 0;
                tbl_idx := Lua.lua_gettop(L);
                i: s32 = 1;
                while true {
                    Lua.lua_rawgeti(L, tbl_idx, i);
                    if Lua.lua_type(L, -1) != LUA_T_STRING { Lua.lua_pop(L, 1); break; }
                    array_add(*states, copy_string(Lua.to_string(L, -1),, temp));
                    Lua.lua_pop(L, 1);
                    i += 1;
                }
            }
            Lua.lua_pop(L, 1);
        }

        // keep_below: stay at the bottom of the stacking order. Default for `desktop` windows.
        win.keep_below = (type_flags & .DESKTOP) != 0;
        if has_opts win.keep_below = opt_table_bool(L, opts_idx, "keep_below", win.keep_below);
        win.toplevel = win.window;

        if want_desktop == -1 set_window_desktop(win, 0xFFFFFFFF);
        else if want_desktop >= 0 set_window_desktop(win, cast(u32) want_desktop);
        for states set_window_state(win, it, true);
    }

    if !resizable set_window_resizable(win, false);
    if !wm_input set_window_wm_input(win, false);
    if !decorations set_window_decorations(win, false);

    // Map only after WM_CLASS, _NET_WM_WINDOW_TYPE, size hints, strut, WM_HINTS and input shape
    // are set so the WM sees them at map time.
    show_window(win);

    return id;
}

// window.create({ x?, y?, w?, h?, title?, msaa?, fps?, override_redirect?, ewmh_type?, wm_class?, strut?, monitor?, fullscreen?, input?, click_through?, resizable?, coords?, wm_input?, decorations?, desktop?, sticky?, state? }) -> win | nil
lua_window_create :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        has_opts := Lua.lua_type(L, 1) == LUA_T_TABLE;
        rect, ok := window_rect_from_opts(L, 1, has_opts);
        if !ok {
            Lua.lua_pushnil(L);
            return 1;
        }

        id := create_window_in_rect(L, 1, has_opts, rect.x, rect.y, rect.w, rect.h);
        if id == 0 {
            Lua.lua_pushnil(L);
            return 1;
        }
        push_window_object(L, id);
    }
    return 1;
}

// window.create_mirror({ ...same options as window.create... }) -> { win, ... }
// Creates one window per targeted monitor. `monitor` omitted or "all" targets every monitor;
// a specific index/name/table targets just that monitor.
lua_window_create_mirror :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        has_opts := Lua.lua_type(L, 1) == LUA_T_TABLE;

        rects: [..] Monitor_Rect;
        defer array_free(rects);

        all_monitors := true;
        if has_opts {
            push_table_field(L, 1, "monitor");
            t := Lua.lua_type(L, -1);
            if t == LUA_T_NIL {
                all_monitors = true;
            } else if t == LUA_T_STRING && Lua.to_string(L, -1) == "all" {
                all_monitors = true;
            } else {
                all_monitors = false;
            }
            Lua.lua_pop(L, 1);
        }

        if all_monitors {
            monitors := get_monitors(temp);
            if monitors.count == 0 {
                log_error("window.create_mirror: no monitors found\n");
                Lua.lua_pushnil(L);
                return 1;
            }
            for m: monitors {
                array_add(*rects, Monitor_Rect.{ m.x, m.y, m.w, m.h });
            }
        } else {
            rect, present, ok := resolve_monitor_option(L, 1);
            if !present || !ok {
                Lua.lua_pushnil(L);
                return 1;
            }
            array_add(*rects, rect);
        }

        fullscreen := ifx has_opts then opt_table_bool(L, 1, "fullscreen", false) else false;
        base_x     := ifx has_opts then opt_table_int(L, 1, "x", 0)       else cast(s64) 0;
        base_y     := ifx has_opts then opt_table_int(L, 1, "y", 0)       else cast(s64) 0;
        base_w     := ifx has_opts then opt_table_int(L, 1, "w", 800)     else cast(s64) 800;
        base_h     := ifx has_opts then opt_table_int(L, 1, "h", 600)     else cast(s64) 600;

        Lua.lua_createtable(L, cast(s32) rects.count, 0);
        out_idx: s32 = 0;
        for r: rects {
            x, y, w, h: s64;
            if fullscreen {
                x = r.x;
                y = r.y;
                w = r.w;
                h = r.h;
            } else {
                x = r.x + base_x;
                y = r.y + base_y;
                w = base_w;
                h = base_h;
            }

            id := create_window_in_rect(L, 1, has_opts, x, y, w, h);
            if id != 0 {
                push_window_object(L, id);
                out_idx += 1;
                Lua.lua_rawseti(L, -2, out_idx);
            }
        }

        if out_idx == 0 {
            Lua.lua_pop(L, 1);
            Lua.lua_pushnil(L);
        }
    }
    return 1;
}

// window.set_fps(fps)
lua_window_set_fps :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        g_target_fps = cast(s64) Lua.luaL_checkinteger(L, 1);
    }
    return 0;
}

// window.get_fps() -> int
lua_window_get_fps :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        Lua.lua_pushinteger(L, g_target_fps);
    }
    return 1;
}

// window.get_time() -> seconds since program start
lua_window_get_time :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        Lua.lua_pushnumber(L, seconds_since_init());
    }
    return 1;
}

// window.quit()  -- exit the main loop regardless of open windows
lua_window_quit :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        g_app_quit = true;
    }
    return 0;
}

// win:is_open() -> bool
lua_win_is_open :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, win != null && !win.quit);
    }
    return 1;
}

// win:should_close() -> bool
lua_win_should_close :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, !win || win.quit);
    }
    return 1;
}

// win:close()
lua_win_close :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win {
            win.quit = true;
            hide_window(win);
        }
    }
    return 0;
}

// win:destroy()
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

// win:show()
lua_win_show :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win show_window(win);
    }
    return 0;
}

// win:hide() / win:unmap()
lua_win_hide :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win hide_window(win);
    }
    return 0;
}

// win:set_input_enabled(bool)
lua_win_set_input_enabled :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.luaL_checktype(L, 2, LUA_T_BOOLEAN);
        if win set_window_input_enabled(win, Lua.to_bool(L, 2));
    }
    return 0;
}

// win:set_input_rects(rects?) -> bool
// rects is a list of { x, y, w, h } (or { x, y, width, height }) input regions in window
// pixels. Input passes through outside them. nil resets the whole window as interactive;
// an empty table makes the whole window click-through.
lua_win_set_input_rects :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win return 0;

        t := Lua.lua_type(L, 2);
        if t <= 0 { // nil, or no argument at all
            Lua.push_bool(L, set_window_input_enabled(win, true));
            return 1;
        }
        if t != LUA_T_TABLE {
            log_error("win:set_input_rects: expected a table of { x, y, w, h } rects or nil\n");
            Lua.push_bool(L, false);
            return 1;
        }

        rects: [..] Rect;
        rects.allocator = temp;

        add_rect_from_table :: (L: *Lua.lua_State, idx: s32, rects: *[..] Rect) -> bool {
            x := opt_table_int(L, idx, "x", 0);
            y := opt_table_int(L, idx, "y", 0);
            w := opt_table_int(L, idx, "w", 0);
            if w <= 0 w = opt_table_int(L, idx, "width", 0);
            h := opt_table_int(L, idx, "h", 0);
            if h <= 0 h = opt_table_int(L, idx, "height", 0);
            if w <= 0 || h <= 0 return false;
            array_add(rects, Rect.{ cast(s32) x, cast(s32) y, cast(s32) w, cast(s32) h });
            return true;
        }

        // Accept either a single rect table or an array of rect tables.
        w := opt_table_int(L, 2, "w", 0);
        if w <= 0 w = opt_table_int(L, 2, "width", 0);
        h := opt_table_int(L, 2, "h", 0);
        if h <= 0 h = opt_table_int(L, 2, "height", 0);
        if w > 0 && h > 0 {
            add_rect_from_table(L, 2, *rects);
        } else {
            i: s32 = 1;
            while true {
                Lua.lua_rawgeti(L, 2, i);
                if Lua.lua_type(L, -1) != LUA_T_TABLE {
                    Lua.lua_pop(L, 1);
                    break;
                }
                add_rect_from_table(L, Lua.lua_gettop(L), *rects);
                Lua.lua_pop(L, 1);
                i += 1;
            }
        }

        ok := set_window_input_rects(win, rects);
        Lua.push_bool(L, ok);
    }
    return 1;
}

// win:clear_input_rects() -> reset the input shape to the full window
lua_win_clear_input_rects :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, win != null && set_window_input_enabled(win, true));
    }
    return 1;
}

// win:set_cursor(shape?) -- nil resets to the parent/default cursor
lua_win_set_cursor :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win return 0;
        if Lua.lua_type(L, 2) == LUA_T_STRING {
            name := Lua.to_string(L, 2);
            if name.count == 0 {
                clear_window_cursor(win);
            } else {
                set_window_cursor(win, name);
            }
        } else {
            clear_window_cursor(win);
        }
    }
    return 0;
}

// win:set_wm_input(bool) / win:is_wm_input() -- WM_HINTS.input (focusability hint)
lua_win_set_wm_input :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.luaL_checktype(L, 2, LUA_T_BOOLEAN);
        if win set_window_wm_input(win, Lua.to_bool(L, 2));
    }
    return 0;
}

lua_win_is_wm_input :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, win != null && get_window_wm_input(win));
    }
    return 1;
}

// win:set_state(name, enabled?) -- EWMH _NET_WM_STATE add/remove
lua_win_set_state :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win return 0;
        name := Lua.check_string(L, 2);
        enabled := true;
        if Lua.lua_gettop(L) >= 3 && Lua.lua_type(L, 3) != LUA_T_NIL {
            Lua.luaL_checktype(L, 3, LUA_T_BOOLEAN);
            enabled = Lua.to_bool(L, 3);
        }
        set_window_state(win, name, enabled);
    }
    return 0;
}

// win:get_states() -> { "above", "maximized_vert", ... }
lua_win_get_states :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.lua_createtable(L, 4, 0);
        if !win || !win.display || !win.window return 1;

        atom := XInternAtom(win.display, "_NET_WM_STATE", 0);
        data, actual_type, format, count, ok := read_x_property(win.display, win.window, atom);
        if !ok return 1;
        defer XFree(data);
        if actual_type != XA_ATOM || format != 32 {
            return 1;
        }

        values := cast(*s64) data;
        for i: 0..cast(s64) count - 1 {
            state_atom := cast(Atom) x_prop_u64(values[i]);
            if state_atom == 0 continue;
            name_ptr := XGetAtomName(win.display, state_atom);
            if !name_ptr continue;
            raw := copy_string(to_string(name_ptr),, temp);
            XFree(name_ptr);
            lower := to_lower_copy(raw,, temp);
            if begins_with(lower, "_net_wm_state_") {
                lower = slice(lower, 14, lower.count - 14);
            }
            Lua.lua_pushlstring(L, lower.data, cast(u64) lower.count);
            Lua.lua_rawseti(L, -2, cast(s32) (i + 1));
        }
    }
    return 1;
}

// win:set_desktop(n | "all")
lua_win_set_desktop :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win return 0;

        desktop: u32;
        if Lua.lua_type(L, 2) == LUA_T_STRING {
            name := to_lower_copy(Lua.to_string(L, 2),, temp);
            if name == "all" || name == "any" || name == "sticky" {
                desktop = 0xFFFFFFFF;
            } else {
                log_error("win:set_desktop: expected a desktop index or 'all', got '%'\n", name);
                return 0;
            }
        } else {
            n := Lua.luaL_checkinteger(L, 2);
            if n < 0 || n > 0xFFFFFFFE {
                log_error("win:set_desktop: desktop index out of range: %\n", n);
                return 0;
            }
            desktop = cast(u32) n;
        }
        set_window_desktop(win, desktop);
    }
    return 0;
}

// win:get_desktop() -> index | "all" | nil
lua_win_get_desktop :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win {
            Lua.lua_pushnil(L);
            return 1;
        }
        desktop, ok := get_x_window_desktop(win.display, win.window);
        if !ok {
            Lua.lua_pushnil(L);
        } else if desktop == 0xFFFFFFFF {
            Lua.lua_pushlstring(L, "all", 3);
        } else {
            Lua.lua_pushinteger(L, cast(s64) desktop);
        }
    }
    return 1;
}

// win:raise() / win:lower() / win:focus()
lua_win_raise :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); if win raise_window(win); } return 0; }
lua_win_lower :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); if win lower_window(win); } return 0; }

// win:set_keep_below(on): stay at the bottom, putting itself back whenever something raises it.
lua_win_set_keep_below :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win {
            win.keep_below = Lua.lua_toboolean(L, 2) != 0;
            if win.keep_below lower_window(win);
        }
    }
    return 0;
}
lua_win_focus :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); if win focus_window(win); } return 0; }

lua_win_grab_input :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, win != null && grab_window_input(win));
    }
    return 1;
}
lua_win_ungrab_input :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); if win ungrab_window_input(win); } return 0; }

// win:set_click_through(bool)
lua_win_set_click_through :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.luaL_checktype(L, 2, LUA_T_BOOLEAN);
        if win set_window_input_enabled(win, !Lua.to_bool(L, 2));
    }
    return 0;
}

// win:is_input_enabled() -> bool
lua_win_is_input_enabled :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, win != null && win.accepts_input);
    }
    return 1;
}

// win:begin_drawing(r?, g?, b?, a?)  -- binds window; clears only if color args are provided
lua_win_begin_drawing :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, id := lua_get_window_arg(L, 1);
        if !win || win.quit return 0;

        graphics_end_frame();
        if g_active_window_id != id {
            Simp.immediate_flush();
        }
        g_active_window_id = id;
        begin_drawing(win);

        if Lua.lua_gettop(L) >= 2 {
            r := cast(float) Lua.luaL_optnumber(L, 2, 0.0);
            g := cast(float) Lua.luaL_optnumber(L, 3, 0.0);
            b := cast(float) Lua.luaL_optnumber(L, 4, 0.0);
            a := cast(float) Lua.luaL_optnumber(L, 5, 0.0);
            set_window_background_color(win, r, g, b, a);
            Simp.clear_render_target(r, g, b, a);
        }
    }
    return 0;
}

// win:clear(r?, g?, b?, a?)
lua_win_clear :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, id := lua_get_window_arg(L, 1);
        if !win || win.quit return 0;

        if g_current_target != 0 || g_active_window_id != id {
            graphics_end_frame();
            Simp.immediate_flush();
            g_active_window_id = id;
            begin_drawing(win);
        }

        r := cast(float) Lua.luaL_optnumber(L, 2, 0.0);
        g := cast(float) Lua.luaL_optnumber(L, 3, 0.0);
        b := cast(float) Lua.luaL_optnumber(L, 4, 0.0);
        a := cast(float) Lua.luaL_optnumber(L, 5, 0.0);
        set_window_background_color(win, r, g, b, a);
        Simp.clear_render_target(r, g, b, a);
    }
    return 0;
}

// win:end_drawing()
lua_win_end_drawing :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win || win.quit return 0;

        graphics_end_frame();
        end_drawing(win);
    }
    return 0;
}

// win:set_pos(x, y)
lua_win_set_pos :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win {
            x := cast(s64) Lua.luaL_checkinteger(L, 2);
            y := cast(s64) Lua.luaL_checkinteger(L, 3);
            set_window_pos(win, x, y);
        }
    }
    return 0;
}

// win:get_pos() -> x, y
lua_win_get_pos :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win {
            x, y := get_window_pos(win);
            Lua.lua_pushinteger(L, x);
            Lua.lua_pushinteger(L, y);
        } else {
            Lua.lua_pushinteger(L, 0);
            Lua.lua_pushinteger(L, 0);
        }
    }
    return 2;
}

// win:get_time() -> seconds since program start
lua_win_get_time :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        Lua.lua_pushnumber(L, seconds_since_init());
    }
    return 1;
}

// win:set_size(w, h)
lua_win_set_size :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win {
            w := cast(s64) Lua.luaL_checkinteger(L, 2);
            h := cast(s64) Lua.luaL_checkinteger(L, 3);
            set_window_size(win, w, h);
        }
    }
    return 0;
}

// win:get_size() -> w, h
lua_win_get_size :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win {
            Lua.lua_pushinteger(L, win.width);
            Lua.lua_pushinteger(L, win.height);
        } else {
            Lua.lua_pushinteger(L, 0);
            Lua.lua_pushinteger(L, 0);
        }
    }
    return 2;
}

// win:set_coords("pixels" | "normalized")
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

// win:get_coords() -> "pixels" | "normalized"
lua_win_get_coords :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        name := ifx win then coord_system_name(win.coords) else "pixels";
        Lua.lua_pushlstring(L, name.data, cast(u64) name.count);
    }
    return 1;
}

// win:set_resizable(bool)
lua_win_set_resizable :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.luaL_checktype(L, 2, LUA_T_BOOLEAN);
        if win set_window_resizable(win, Lua.to_bool(L, 2));
    }
    return 0;
}

// win:is_resizable() -> bool
lua_win_is_resizable :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, win != null && win.resizable);
    }
    return 1;
}

// win:set_title(title)
lua_win_set_title :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win set_window_title(win, Lua.check_string(L, 2));
    }
    return 0;
}

// win:set_ewmh_type("dock", ...)
lua_win_set_ewmh_type :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win return 0;

        flags: EWMH_Window_Type;
        argc := Lua.lua_gettop(L);
        for i: 2..argc {
            name := Lua.check_string(L, i);
            flag, ok := parse_ewmh_type(name);
            if ok flags |= flag;
            else log_error("Unknown EWMH window type: '%'\n", name);
        }
        if flags != 0 set_ewmh_window_type(win, flags);
    }
    return 0;
}

// win:set_wm_class(res_name, res_class)
lua_win_set_wm_class :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win {
            set_wm_class(win, Lua.check_string(L, 2), Lua.check_string(L, 3));
        }
    }
    return 0;
}

// win:set_strut(edge, thickness, start?, stop?)
lua_win_set_strut :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win return 0;

        edge, ok := parse_strut_edge(Lua.check_string(L, 2));
        if !ok {
            log_error("Unknown strut edge: '%'\n", Lua.check_string(L, 2));
            return 0;
        }
        thickness := cast(s64) Lua.luaL_checkinteger(L, 3);
        start_pos := cast(s64) Lua.luaL_optinteger(L, 4, -1);
        stop_pos  := cast(s64) Lua.luaL_optinteger(L, 5, -1);
        set_strut(win, edge, thickness, start_pos, stop_pos);
    }
    return 0;
}

// win:clear_strut()
lua_win_clear_strut :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if win clear_strut(win);
    }
    return 0;
}

// win:is_focused() -> bool
lua_win_is_focused :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, win != null && win.focused);
    }
    return 1;
}

// win:is_covered() -> bool
lua_win_is_covered :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        Lua.push_bool(L, win != null && is_window_covered(win));
    }
    return 1;
}

// win:get_occluding_rects() -> { { x, y, w, h }, ... }
lua_win_get_occluding_rects :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        if !win {
            Lua.lua_newtable(L);
            return 1;
        }

        rects := get_occluding_rects(win);
        Lua.lua_createtable(L, cast(s32) rects.count, 0);
        for r, idx: rects {
            Lua.lua_createtable(L, 0, 4);
            Lua.lua_pushinteger(L, r.x); Lua.set_field(L, -2, "x");
            Lua.lua_pushinteger(L, r.y); Lua.set_field(L, -2, "y");
            Lua.lua_pushinteger(L, r.w); Lua.set_field(L, -2, "w");
            Lua.lua_pushinteger(L, r.h); Lua.set_field(L, -2, "h");
            Lua.lua_rawseti(L, -2, cast(s32) (idx + 1));
        }
    }
    return 1;
}

lua_push_mouse_pos :: (L: *Lua.lua_State, win: *CWindow) -> s32 {
    if win {
        Lua.lua_pushinteger(L, win.mouse_x);
        Lua.lua_pushinteger(L, win.mouse_y);
    } else {
        Lua.lua_pushinteger(L, 0);
        Lua.lua_pushinteger(L, 0);
    }
    return 2;
}

lua_push_mouse_pos_norm :: (L: *Lua.lua_State, win: *CWindow) -> s32 {
    if win && win.width > 0 && win.height > 0 {
        Lua.lua_pushnumber(L, cast(float64) win.mouse_x / cast(float64) win.width);
        Lua.lua_pushnumber(L, cast(float64) win.mouse_y / cast(float64) win.height);
    } else {
        Lua.lua_pushnumber(L, 0.0);
        Lua.lua_pushnumber(L, 0.0);
    }
    return 2;
}

lua_push_mouse_flag :: (L: *Lua.lua_State, win: *CWindow, arg_idx: s32, kind: enum { DOWN; PRESSED; RELEASED; }) -> s32 {
    btn, ok := parse_mouse_button(Lua.opt_string(L, arg_idx, "left"));
    val := false;
    if win && ok {
        if kind == {
            case .DOWN;     val = win.mouse_down[btn];
            case .PRESSED;  val = win.mouse_pressed[btn];
            case .RELEASED; val = win.mouse_released[btn];
        }
    }
    Lua.push_bool(L, val);
    return 1;
}

push_key_flag :: (L: *Lua.lua_State, win: *CWindow, arg_idx: s32, kind: enum { DOWN; PRESSED; RELEASED; REPEATED; }) -> s32 {
    sym := parse_keysym(Lua.check_string(L, arg_idx));
    val := false;
    if win && sym != NoSymbol {
        other := key_pair_other(sym);
        // Bare "shift" etc. is the left key in parse_keysym; accept the right one as well.
        name_is_bare := other != NoSymbol && is_bare_modifier_name(Lua.check_string(L, arg_idx));
        for candidate: KeySym.[sym, ifx name_is_bare then other else NoSymbol] {
            if candidate == NoSymbol continue;
            if kind == {
                case .DOWN;     val ||= array_find(win.keys_down, candidate);
                case .PRESSED;  val ||= array_find(win.keys_pressed, candidate);
                case .RELEASED; val ||= array_find(win.keys_released, candidate);
                case .REPEATED; val ||= array_find(win.keys_repeat, candidate);
            }
        }
    }
    Lua.push_bool(L, val);
    return 1;
}

lua_push_text_input :: (L: *Lua.lua_State, win: *CWindow) -> s32 {
    if !win || win.text_input.count == 0 {
        Lua.lua_pushlstring(L, "", 0);
        return 1;
    }
    Lua.lua_pushlstring(L, win.text_input.data, cast(u64) win.text_input.count);
    return 1;
}

// Per-window input methods
lua_win_get_mouse_pos     :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return lua_push_mouse_pos(L, win); } }
lua_win_get_mouse_pos_norm :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return lua_push_mouse_pos_norm(L, win); } }
lua_win_is_mouse_down     :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return lua_push_mouse_flag(L, win, 2, .DOWN); } }
lua_win_is_mouse_pressed  :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return lua_push_mouse_flag(L, win, 2, .PRESSED); } }
lua_win_is_mouse_released :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return lua_push_mouse_flag(L, win, 2, .RELEASED); } }
lua_win_get_mouse_wheel   :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); Lua.lua_pushinteger(L, ifx win then win.wheel_delta else 0); return 1; } }
lua_win_is_key_down       :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return push_key_flag(L, win, 2, .DOWN); } }
lua_win_is_key_pressed    :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return push_key_flag(L, win, 2, .PRESSED); } }
lua_win_is_key_released   :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return push_key_flag(L, win, 2, .RELEASED); } }
lua_win_is_key_repeated   :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return push_key_flag(L, win, 2, .REPEATED); } }
lua_win_get_text          :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); return lua_push_text_input(L, win); } }
lua_win_is_hovered        :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win, _ := lua_get_window_arg(L, 1); Lua.push_bool(L, win != null && win.hovered); return 1; } }

// win:has_mod("shift", "ctrl", ...) -> true when all named modifiers are currently held
lua_win_has_mod :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        win, _ := lua_get_window_arg(L, 1);
        argc := Lua.lua_gettop(L);
        if argc < 2 {
            Lua.push_bool(L, false);
            return 1;
        }

        required: u32 = 0;
        for i: 2..argc {
            name := Lua.check_string(L, i);
            mask, ok := modifier_mask_for_name(name);
            if !ok {
                log_error("win:has_mod: unknown modifier '%'\n", name);
                Lua.push_bool(L, false);
                return 1;
            }
            required |= mask;
        }
        held := ifx win then window_modifier_mask(win) else cast(u32) 0;
        Lua.push_bool(L, required != 0 && (held & required) == required);
    }
    return 1;
}

// Convenience globals mouse.* / key.* (read from the focused window, else active window)
lua_mouse_get_pos     :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return lua_push_mouse_pos(L, window_get_focused_or_active()); } }
lua_mouse_get_global_pos :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        x, y := get_pointer_global_pos(ensure_x_display());
        Lua.lua_pushinteger(L, x);
        Lua.lua_pushinteger(L, y);
    }
    return 2;
}
lua_mouse_is_down     :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return lua_push_mouse_flag(L, window_get_focused_or_active(), 1, .DOWN); } }
lua_mouse_is_pressed  :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return lua_push_mouse_flag(L, window_get_focused_or_active(), 1, .PRESSED); } }
lua_mouse_is_released :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return lua_push_mouse_flag(L, window_get_focused_or_active(), 1, .RELEASED); } }
lua_mouse_get_wheel   :: (L: *Lua.lua_State) -> s32 #c_call { push_context { win := window_get_focused_or_active(); Lua.lua_pushinteger(L, ifx win then win.wheel_delta else 0); return 1; } }
lua_key_is_down       :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_key_flag(L, window_get_focused_or_active(), 1, .DOWN); } }
lua_key_is_pressed    :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_key_flag(L, window_get_focused_or_active(), 1, .PRESSED); } }
lua_key_is_released   :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_key_flag(L, window_get_focused_or_active(), 1, .RELEASED); } }
lua_key_is_repeated   :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return push_key_flag(L, window_get_focused_or_active(), 1, .REPEATED); } }
lua_key_get_text      :: (L: *Lua.lua_State) -> s32 #c_call { push_context { return lua_push_text_input(L, window_get_focused_or_active()); } }

// clipboard.get() -> string
lua_clipboard_get :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        text := os_clipboard_get_text();
        defer free(text);
        Lua.lua_pushlstring(L, text.data, cast(u64) text.count);
    }
    return 1;
}

// clipboard.set(text)
lua_clipboard_set :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        text := Lua.check_string(L, 1);
        os_clipboard_set_text(text);
    }
    return 0;
}

register_window_metatable :: (L: *Lua.lua_State) {
    methods := Lua_Reg.[
        .{ "is_open",             lua_win_is_open },
        .{ "should_close",        lua_win_should_close },
        .{ "close",               lua_win_close },
        .{ "destroy",             lua_win_destroy },
        .{ "show",                lua_win_show },
        .{ "hide",                lua_win_hide },
        .{ "map",                 lua_win_show },
        .{ "unmap",               lua_win_hide },
        .{ "set_input_enabled",   lua_win_set_input_enabled },
        .{ "set_input_rects",     lua_win_set_input_rects },
        .{ "clear_input_rects",   lua_win_clear_input_rects },
        .{ "set_click_through",   lua_win_set_click_through },
        .{ "is_input_enabled",    lua_win_is_input_enabled },
        .{ "set_cursor",          lua_win_set_cursor },
        .{ "set_wm_input",        lua_win_set_wm_input },
        .{ "set_focusable",       lua_win_set_wm_input },
        .{ "is_wm_input",         lua_win_is_wm_input },
        .{ "is_focusable",        lua_win_is_wm_input },
        .{ "set_state",           lua_win_set_state },
        .{ "get_states",          lua_win_get_states },
        .{ "set_desktop",         lua_win_set_desktop },
        .{ "get_desktop",         lua_win_get_desktop },
        .{ "raise",               lua_win_raise },
        .{ "lower",               lua_win_lower },
        .{ "set_keep_below",      lua_win_set_keep_below },
        .{ "focus",               lua_win_focus },
        .{ "grab_input",          lua_win_grab_input },
        .{ "ungrab_input",        lua_win_ungrab_input },
        .{ "begin_drawing",       lua_win_begin_drawing },
        .{ "clear",               lua_win_clear },
        .{ "end_drawing",         lua_win_end_drawing },
        .{ "set_pos",             lua_win_set_pos },
        .{ "get_pos",             lua_win_get_pos },
        .{ "get_time",            lua_win_get_time },
        .{ "set_size",            lua_win_set_size },
        .{ "get_size",            lua_win_get_size },
        .{ "set_coords",          lua_win_set_coords },
        .{ "get_coords",          lua_win_get_coords },
        .{ "set_resizable",       lua_win_set_resizable },
        .{ "is_resizable",        lua_win_is_resizable },
        .{ "set_title",           lua_win_set_title },
        .{ "set_ewmh_type",       lua_win_set_ewmh_type },
        .{ "set_wm_class",        lua_win_set_wm_class },
        .{ "set_wmclass",         lua_win_set_wm_class },
        .{ "set_strut",           lua_win_set_strut },
        .{ "clear_strut",         lua_win_clear_strut },
        .{ "is_focused",          lua_win_is_focused },
        .{ "is_hovered",          lua_win_is_hovered },
        .{ "is_covered",          lua_win_is_covered },
        .{ "get_occluding_rects", lua_win_get_occluding_rects },
        .{ "get_mouse_pos",       lua_win_get_mouse_pos },
        .{ "get_mouse_pos_norm",  lua_win_get_mouse_pos_norm },
        .{ "is_mouse_down",       lua_win_is_mouse_down },
        .{ "is_mouse_pressed",    lua_win_is_mouse_pressed },
        .{ "is_mouse_released",   lua_win_is_mouse_released },
        .{ "get_mouse_wheel",     lua_win_get_mouse_wheel },
        .{ "is_key_down",         lua_win_is_key_down },
        .{ "is_key_pressed",      lua_win_is_key_pressed },
        .{ "is_key_released",     lua_win_is_key_released },
        .{ "is_key_repeated",     lua_win_is_key_repeated },
        .{ "has_mod",             lua_win_has_mod },
        .{ "get_text",            lua_win_get_text },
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
        .{ "get_pos",        lua_mouse_get_pos },
        .{ "get_global_pos", lua_mouse_get_global_pos },
        .{ "is_down",        lua_mouse_is_down },
        .{ "is_pressed",     lua_mouse_is_pressed },
        .{ "is_released",    lua_mouse_is_released },
        .{ "get_wheel",      lua_mouse_get_wheel },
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
}

#import "luajit";
#import "Clipboard";
#import "Basic";
#import "Math";
#import "String";
#import "X11";
Simp :: #import "Simp";
#load "morex.jai";
