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
    display:    *Display;
    window:     Window;
    colormap:   Colormap;
    close_atom: Atom;

    xim:        XIM;   // input method, null when the machine has none
    xic:        XIC;   // input context, needed for Xutf8LookupString

    x:          s64;
    y:          s64;
    width:      s64;
    height:     s64;
    focused:    bool;
    hovered:    bool;
    focus_pending: bool; // focus() was called before the window was viewable
    quit:       bool;
    accepts_input: bool;
    resizable:  bool;
    coords:     Coord_System;
    background_pixel: u32; // last clear color, painted into newly exposed resize areas
    cursor:     Cursor;    // current cursor shape, freed when replaced/destroyed

    mouse_x:        s32;
    mouse_y:        s32;
    mouse_down:     [3] bool;
    mouse_pressed:  [3] bool;
    mouse_released: [3] bool;
    wheel_delta:    s32;

    keys_down:     [..] KeySym;
    keys_pressed:  [..] KeySym;
    keys_released: [..] KeySym;
    keys_repeat:   [..] KeySym;
    text_input:    [..] u8;

    root:            Window;
    occluding_rects: [..] Rect;
    stacking_dirty:  bool;

    drawing:         bool;   // begin_drawing() was called and end_drawing() has not been yet
    dirty:           bool;   // needs a frame: an Expose, input, a resize. Cleared when it is drawn.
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

// ============================================================
// libc / XRandR (runtime-loaded so no libXrandr-dev needed)
// ============================================================

libc :: #system_library "libc";
setlocale :: (category: s32, locale: *u8) -> *u8 #foreign libc;
dlopen    :: (filename: *u8, flags: s32) -> *void #foreign libc;
dlsym     :: (handle: *void, symbol: *u8) -> *void #foreign libc;
LC_CTYPE  :: 0; // glibc value
RTLD_LAZY :: 1;

// Exact LP64 x86_64 layout from <X11/extensions/Xrandr.h>
XRRMonitorInfo :: struct {
    name:      Atom;
    primary:   s32;
    automatic: s32;
    noutput:   s32;
    x:         s32;
    y:         s32;
    width:     s32;
    height:    s32;
    mwidth:    s32;
    mheight:   s32;
    outputs:   *u64;
}

XRRQueryExtension_Fn :: #type (dpy: *Display, event_base: *s32, error_base: *s32) -> s32 #c_call;
XRRQueryVersion_Fn   :: #type (dpy: *Display, major: *s32, minor: *s32) -> s32 #c_call;
XRRGetMonitors_Fn    :: #type (dpy: *Display, window: Window, get_active: s32, nmonitors: *s32) -> *XRRMonitorInfo #c_call;
XRRFreeMonitors_Fn   :: #type (monitors: *XRRMonitorInfo) -> void #c_call;

g_xrandr_checked:         bool;
g_xrandr_handle:          *void; // kept open for process lifetime (libX11 extension hooks)
g_xrr_query_extension:    XRRQueryExtension_Fn;
g_xrr_query_version:      XRRQueryVersion_Fn;
g_xrr_get_monitors:       XRRGetMonitors_Fn;
g_xrr_free_monitors:      XRRFreeMonitors_Fn;
XRRSelectInput_Fn :: #type (dpy: *Display, window: Window, mask: s32) -> void #c_call;
g_xrr_select_input:       XRRSelectInput_Fn;
g_randr_event_base:       s32 = -1;  // -1: not listening (no RandR, or not set up yet)
g_randr_listening:        bool;

// XShape (libXext) for click-through windows: an empty ShapeInput region makes input pass through.
XShapeQueryExtension_Fn :: #type (dpy: *Display, event_base: *s32, error_base: *s32) -> s32 #c_call;
XShapeCombineRectangles_Fn :: #type (dpy: *Display, dest: Window, dest_kind: s32, x_off: s32, y_off: s32, rects: *XRectangle, n_rects: s32, op: s32, ordering: s32) -> void #c_call;
XShapeCombineMask_Fn :: #type (dpy: *Display, dest: Window, dest_kind: s32, x_off: s32, y_off: s32, src: Pixmap, op: s32) -> void #c_call;

XSHAPE_INPUT :: 2;
XSHAPE_SET   :: 0;

g_xshape_checked:             bool;
g_xshape_available:           bool;
g_xshape_handle:              *void;
g_xshape_query_extension:     XShapeQueryExtension_Fn;
g_xshape_combine_rectangles:  XShapeCombineRectangles_Fn;
g_xshape_combine_mask:        XShapeCombineMask_Fn;

ensure_xshape_loaded :: (display: *Display) -> bool {
    if !g_xshape_checked {
        g_xshape_checked = true;
        g_xshape_handle = dlopen("libXext.so.6", RTLD_LAZY);
        if g_xshape_handle {
            g_xshape_query_extension    = cast(XShapeQueryExtension_Fn)    dlsym(g_xshape_handle, "XShapeQueryExtension");
            g_xshape_combine_rectangles = cast(XShapeCombineRectangles_Fn) dlsym(g_xshape_handle, "XShapeCombineRectangles");
            g_xshape_combine_mask       = cast(XShapeCombineMask_Fn)       dlsym(g_xshape_handle, "XShapeCombineMask");
        }
        if g_xshape_query_extension && g_xshape_combine_rectangles && g_xshape_combine_mask {
            event_base, error_base: s32;
            g_xshape_available = g_xshape_query_extension(display, *event_base, *error_base) != 0;
        }
    }
    return g_xshape_available;
}

// Xlib's default error handler prints and exits the whole process. That is wrong for a desktop
// shell: asking about a client that died a moment ago (BadWindow), focusing a window that
// is not viewable (BadMatch) or naming a stale atom (BadAtom) are ordinary races. Log and go on.
x_error_handler :: (display: *Display, event: *XErrorEvent) -> s32 #c_call {
    push_context {
        buffer: [128] u8;
        XGetErrorText(display, cast(s32) event.error_code, buffer.data, 128);
        log_error("X error: % (request %.%, resource 0x%)\n", to_string(buffer.data),
                  event.request_code, event.minor_code, FormatInt.{value = cast(s64) event.resourceid, base = 16});
    }
    return 0;
}

XkbSetDetectableAutoRepeat_Fn :: #type (display: *Display, detectable: s32, supported: *s32) -> s32 #c_call;

ensure_x_display :: () -> *Display {
    if !x_global_display {
        x_global_display = XOpenDisplay(null);
        if x_global_display {
            XSetErrorHandler(x_error_handler);
            // Held keys then send repeated KeyPress only, with no fake KeyRelease in between.
            x11 := dlopen("libX11.so.6", RTLD_LAZY);
            if x11 {
                detect := cast(XkbSetDetectableAutoRepeat_Fn) dlsym(x11, "XkbSetDetectableAutoRepeat");
                supported: s32;
                if detect detect(x_global_display, 1, *supported);
            }
        }
    }
    return x_global_display;
}

ensure_xrandr_loaded :: () -> bool {
    if !g_xrandr_checked {
        g_xrandr_checked = true;
        g_xrandr_handle = dlopen("libXrandr.so.2", RTLD_LAZY);
        if g_xrandr_handle {
            g_xrr_query_extension = cast(XRRQueryExtension_Fn) dlsym(g_xrandr_handle, "XRRQueryExtension");
            g_xrr_query_version   = cast(XRRQueryVersion_Fn)   dlsym(g_xrandr_handle, "XRRQueryVersion");
            g_xrr_get_monitors    = cast(XRRGetMonitors_Fn)    dlsym(g_xrandr_handle, "XRRGetMonitors");
            g_xrr_free_monitors   = cast(XRRFreeMonitors_Fn)   dlsym(g_xrandr_handle, "XRRFreeMonitors");
            g_xrr_select_input    = cast(XRRSelectInput_Fn)    dlsym(g_xrandr_handle, "XRRSelectInput");
        }
    }
    return g_xrr_query_extension != null && g_xrr_query_version != null &&
           g_xrr_get_monitors != null && g_xrr_free_monitors != null;
}

get_monitors :: (allocator := temp) -> [] Monitor {
    result: [..] Monitor;
    result.allocator = allocator;

    display := ensure_x_display();
    if !display return result;

    screen := XDefaultScreen(display);
    root   := XRootWindow(display, screen);

    if ensure_xrandr_loaded() {
        ev_base, err_base: s32;
        if g_xrr_query_extension(display, *ev_base, *err_base) != 0 {
            major, minor: s32;
            if g_xrr_query_version(display, *major, *minor) != 0 && (major > 1 || (major == 1 && minor >= 5)) {
                nmonitors: s32;
                infos := g_xrr_get_monitors(display, root, 1, *nmonitors);
                if infos && nmonitors > 0 {
                    defer g_xrr_free_monitors(infos);
                    for i: 0..nmonitors - 1 {
                        info := infos[i];
                        m: Monitor;
                        m.x       = info.x;
                        m.y       = info.y;
                        m.w       = info.width;
                        m.h       = info.height;
                        m.mm_w    = info.mwidth;
                        m.mm_h    = info.mheight;
                        m.primary = info.primary != 0;

                        name_ptr := XGetAtomName(display, info.name);
                        if name_ptr {
                            defer XFree(name_ptr);
                            m.name = copy_string(to_string(name_ptr),, allocator);
                        } else {
                            m.name = copy_string("unknown",, allocator);
                        }
                        array_add(*result, m);
                    }
                    return result;
                }
            }
        }
    }

    // Fallback: single logical screen
    array_add(*result, Monitor.{
        x       = 0,
        y       = 0,
        w       = XDisplayWidth(display, screen),
        h       = XDisplayHeight(display, screen),
        mm_w    = 0,
        mm_h    = 0,
        primary = true,
        name    = copy_string("default",, allocator),
    });
    return result;
}

get_primary_monitor :: (allocator := temp) -> Monitor, bool {
    monitors := get_monitors(allocator);
    if monitors.count == 0 return .{}, false;
    for m: monitors {
        if m.primary return m, true;
    }
    return monitors[0], true;
}

// ============================================================
// Window lifecycle
// ============================================================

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

    // Position before mapping so the window manager never shows a frame at (0, 0).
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

    // Subscribe to root events once/idempotently so stacking and EWMH workspace updates fire
    // for every window.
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

// Opens an X input method + context so key presses can be turned into UTF-8 text.
// If anything fails, xim/xic stay null and poll_events() falls back to Latin-1 XLookupString.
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

// When enabled is false, sets an empty XShape input region so pointer/keyboard input
// passes through to windows underneath (the window still renders normally).
set_window_input_enabled :: (win: *CWindow, enabled: bool) -> bool {
    if !win.display || !win.window return false;
    if !ensure_xshape_loaded(win.display) {
        log_error("window: XShape extension unavailable; cannot change input passthrough\n");
        return false;
    }

    if enabled {
        // Restore the default input shape (the full window rectangle).
        g_xshape_combine_mask(win.display, win.window, XSHAPE_INPUT, 0, 0, None, XSHAPE_SET);
    } else {
        // Empty input region: clicks and motion pass through the window.
        g_xshape_combine_rectangles(win.display, win.window, XSHAPE_INPUT, 0, 0, null, 0, XSHAPE_SET, Unsorted);
    }
    win.accepts_input = enabled;
    XFlush(win.display);
    return true;
}

// Replaces the XShape input region with exactly these window-local rectangles. Input is
// accepted inside them and passes through everywhere else. An empty list is the same as
// click-through; calling set_window_input_enabled(win, true) restores the whole window.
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
        // XRectangle uses signed 16-bit coordinates and unsigned 16-bit sizes.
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

// ============================================================
// Cursor shapes, WM hints and window-manager actions
// ============================================================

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

// Creates and applies a cursor from the X cursor font. The old cursor is freed.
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

// Resets the cursor to the parent's/root's default (XUndefineCursor).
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

// EWMH root/child client message helper.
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

// True until the window manager has mapped the window (map state is the server's, so after our own
// XMapWindow it stays IsUnmapped while a WM that redirects maps is still deciding).
window_is_unmapped :: (win: *CWindow) -> bool {
    attr: XWindowAttributes;
    if XGetWindowAttributes(win.display, win.window, *attr) == 0 return false;
    return attr.map_state == IsUnmapped;
}

// Adds/removes an EWMH state atom via a _NET_WM_STATE ClientMessage to the root window.
// `name` may be a short name ("above", "fullscreen") or a full atom name.
// "maximized" is a convenience for both MAXIMIZED_VERT and MAXIMIZED_HORZ.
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
        atom1, ok = state_atom_for_name(win.display, name); // assign: a new `atom1` here would shadow the outer one
        if !ok {
            log_error("win:set_state: invalid state name '%'\n", name);
            return false;
        }
        atom2 = 0;
    }

    message_atom := XInternAtom(win.display, "_NET_WM_STATE", 0);

    // Not mapped yet (or the WM has not mapped it yet): the WM ignores client messages for a window
    // it does not manage, but it reads the _NET_WM_STATE property when it maps the window.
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

// ============================================================
// X11 property helpers
// ============================================================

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

// Format-32 property data is returned as native longs; Xlib may sign-extend the high bit.
// Mask back to the low 32 bits before converting to unsigned IDs/indices/Atoms.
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

raise_window :: (win: *CWindow) {
    if !win.display || !win.window return;
    XRaiseWindow(win.display, win.window);
    win.stacking_dirty = true;
    XFlush(win.display);
}

lower_window :: (win: *CWindow) {
    if !win.display || !win.window return;
    XLowerWindow(win.display, win.window);
    win.stacking_dirty = true;
    XFlush(win.display);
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

// ============================================================
// Shared multi-window event pump
// ============================================================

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

// Monitors plugged in or out, modes changed: RandR tells the root window. Done once, when the
// first window exists. The event arrives as `g_monitors_changed`, which main hands to the script
// as on_monitors_changed().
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

// Clears the per-frame edge inputs after update()/render() consumed them. Held state
// (keys_down, mouse_down) is kept.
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

            case CirculateNotify; #through;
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

// ============================================================
// Rendering helpers (frame sleeping lives once in main.jai)
// ============================================================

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
    draw_error_banner(win, false); // only when a script error is showing
    Simp.immediate_flush();
    win.drawing = false;
    Simp.swap_buffers(win.window);
}

// ============================================================
// Geometry / EWMH struts / stacking occlusion
// ============================================================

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

    // Keep the min/max hints in sync with a fixed-size window explicitly resized by the script.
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

#import "Basic";
#import "Math";
#import "String";
#import "X11";
Simp :: #import "Simp";
