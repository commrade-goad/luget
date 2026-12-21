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
    quit:       bool;
    accepts_input: bool;
    resizable:  bool;
    coords:     Coord_System;
    background_pixel: u32; // last clear color, painted into newly exposed resize areas

    mouse_x:        s32;
    mouse_y:        s32;
    mouse_down:     [3] bool;
    mouse_pressed:  [3] bool;
    mouse_released: [3] bool;
    wheel_delta:    s32;

    keys_down:     [..] KeySym;
    keys_pressed:  [..] KeySym;
    keys_released: [..] KeySym;
    text_input:    [..] u8;

    root:            Window;
    occluding_rects: [..] Rect;
    stacking_dirty:  bool;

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

ensure_x_display :: () -> *Display {
    if !x_global_display {
        x_global_display = XOpenDisplay(null);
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
                              StructureNotifyMask | FocusChangeMask | ExposureMask;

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

    // Subscribe to root events once/idempotently so stacking updates fire for every window
    root_attr: XWindowAttributes;
    if XGetWindowAttributes(display, root, *root_attr) != 0 {
        XSelectInput(display, root, root_attr.your_event_mask | SubstructureNotifyMask);
    } else {
        XSelectInput(display, root, SubstructureNotifyMask);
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
    if win.colormap {
        XFreeColormap(win.display, win.colormap);
        win.colormap = 0;
    }
    array_free(win.occluding_rects);
    array_free(win.keys_down);
    array_free(win.keys_pressed);
    array_free(win.keys_released);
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

poll_events :: (windows: [] *CWindow) {
    if windows.count == 0 || !x_global_display return;
    display := x_global_display;
    monitor_events_init(display);

    for win: windows {
        if !win continue;
        win.mouse_pressed  = .[false, false, false];
        win.mouse_released = .[false, false, false];
        win.wheel_delta    = 0;
        array_reset_keeping_memory(*win.keys_pressed);
        array_reset_keeping_memory(*win.keys_released);
        array_reset_keeping_memory(*win.text_input);
    }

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
            || event.type == FocusOut || event.type == ConfigureNotify || event.type == MapNotify {
            dirty_window := find_window_by_xid(windows, event.xany.window);
            if dirty_window dirty_window.dirty = true;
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

            case MapNotify; #through;
            case UnmapNotify; #through;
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
                // We may lose the matching release if focus changes mid-press (e.g. Alt-Tab).
                win.mouse_down     = .[false, false, false];
                win.mouse_pressed  = .[false, false, false];
                win.mouse_released = .[false, false, false];
                win.wheel_delta    = 0;
                if win.xic XUnsetICFocus(win.xic);
            }

            case ClientMessage;
            win := find_window_by_xid(windows, event.xany.window);
            if win && cast(Atom) event.xclient.data.l[0] == win.close_atom {
                win.quit = true;
                hide_window(win);
            }

            case KeyPress;
            win := find_window_by_xid(windows, event.xany.window);
            if !win continue;

            sym := XLookupKeysym(*event.xkey, 0);
            if sym != NoSymbol {
                if !array_find(win.keys_down, sym) {
                    array_add(*win.keys_down, sym);
                    array_add(*win.keys_pressed, sym);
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

            sym := XLookupKeysym(*event.xkey, 0);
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
    Simp.immediate_flush();
    Simp.swap_buffers(win.window);
}

// ============================================================
// Geometry / EWMH struts / stacking occlusion
// ============================================================

set_strut :: (win: *CWindow, edge: Strut_Edge, thickness: s64, start: s64 = 0, end: s64 = -1) {
    if !win.display || !win.window return;

    screen := XDefaultScreen(win.display);
    span_end := end;
    if span_end < 0 {
        if edge == .TOP || edge == .BOTTOM {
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

    t := cast(u64) thickness;
    s := cast(u64) start;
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
