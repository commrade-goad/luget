DEFAULT_TARGET_FPS :: 60;

CWindow :: struct {
    display:    *Display;
    window:     Window;
    colormap:   Colormap;
    close_atom: Atom;

    xim:        XIM;   // input method, null when the machine has none
    xic:        XIC;   // input context, needed for Xutf8LookupString

    width:      s64;
    height:     s64;
    fps:        s64;
    start_time: float64;
    quit:       bool;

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
    fps := DEFAULT_TARGET_FPS
) -> CWindow, bool {
    win: CWindow;
    if width <= 0 || height <= 0 || width > 0x7fffffff || height > 0x7fffffff return win, false;

    if !x_global_display {
        x_global_display = XOpenDisplay(null);
    }
    display := x_global_display;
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
    native.event_mask       = KeyPressMask | KeyReleaseMask | ButtonPressMask |
                              ButtonReleaseMask | PointerMotionMask |
                              StructureNotifyMask | FocusChangeMask | ExposureMask;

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
        CWColormap | CWBorderPixel | CWBackPixel | CWEventMask,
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

    XMapWindow(display, window);
    XFlush(display);

    win.display    = display;
    win.window     = window;
    win.colormap   = colormap;
    win.close_atom = close_atom;
    win.width      = width;
    win.height     = height;
    win.fps        = fps;
    win.start_time = seconds_since_init();

    // subscribe to some x11 event so we get the stacking clients info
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

libc :: #system_library "libc";
setlocale :: (category: s32, locale: *u8) -> *u8 #foreign libc;
LC_CTYPE :: 0; // glibc value

// Opens an X input method + context so key presses can be turned into UTF-8 text.
// If anything fails, xim/xic stay null and update() falls back to Latin-1 XLookupString.
init_text_input :: (win: *CWindow) {
    setlocale(LC_CTYPE, "");  // XIM needs the C locale to follow LANG/LC_*; harmless if already set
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

    // Let the input method ask for the extra events it needs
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

update :: (win: *CWindow) {
    win.mouse_pressed = .[false, false, false];
    win.wheel_delta   = 0;
    array_reset_keeping_memory(*win.keys_pressed);
    array_reset_keeping_memory(*win.keys_released);
    array_reset_keeping_memory(*win.text_input);

    event: XEvent;
    while XPending(win.display) > 0 {
        XNextEvent(win.display, *event);

        // Let the input method eat events it handles itself (dead keys, compose, IME)
        if XFilterEvent(*event, None) != 0 continue;

        if event.type == {
            case FocusIn;
            if win.xic XSetICFocus(win.xic);

            case FocusOut;
            if win.xic XUnsetICFocus(win.xic);

            case ClientMessage;
            if cast(Atom) event.xclient.data.l[0] == win.close_atom {
                win.quit = true;
            }

            case ConfigureNotify;
            if event.xconfigure.window == win.window {
                if event.xconfigure.width != win.width || event.xconfigure.height != win.height {
                    win.width  = event.xconfigure.width;
                    win.height = event.xconfigure.height;
                    Simp.update_window(win.window);
                }
            }
            win.stacking_dirty = true;

            case MapNotify; #through;
            case UnmapNotify; #through;
            case CirculateNotify; #through;
            case CreateNotify; #through;
            case DestroyNotify;
            win.stacking_dirty = true;

            case KeyPress;
            sym := XLookupKeysym(*event.xkey, 0);
            if sym != NoSymbol {
                if !array_find(win.keys_down, sym) {
                    array_add(*win.keys_down, sym);
                    array_add(*win.keys_pressed, sym);
                }
            }

            if !(event.xkey.state & (ControlMask | Mod1Mask)) {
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
                // Everything else, including multi-byte UTF-8 sequences, is appended as-is.
                if len > 0 && buf[0] >= 0x20 && buf[0] != 0x7f {
                    for i: 0..len - 1 array_add(*win.text_input, buf[i]);
                }
            }

            case KeyRelease;
            sym := XLookupKeysym(*event.xkey, 0);
            if sym != NoSymbol {
                // Skip X11 auto-repeat fake KeyRelease/KeyPress pairs
                if XPending(win.display) > 0 {
                    next: XEvent;
                    XPeekEvent(win.display, *next);
                    if next.type == KeyPress && next.xkey.time == event.xkey.time && next.xkey.keycode == event.xkey.keycode {
                        continue;
                    }
                }
                array_unordered_remove_by_value(*win.keys_down, sym);
                array_add(*win.keys_released, sym);
            }

            case MotionNotify;
            win.mouse_x = event.xmotion.x;
            win.mouse_y = event.xmotion.y;

            case ButtonPress;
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

begin_drawing :: (win: *CWindow, r: float = 0.0, g: float = 0.0, b: float = 0.0, a: float = 0.0) {
    Simp.set_render_target(win.window, .LEFT_HANDED);
    Simp.clear_render_target(r, g, b, a);
}

end_drawing :: (win: *CWindow) {
    Simp.immediate_flush();
    Simp.swap_buffers(win.window);

    if win.fps > 0 {
        frame_time := seconds_since_init() - win.start_time;
        remaining  := (1.0 / win.fps) - frame_time;
        if remaining > 0 {
            sleep_milliseconds(cast(s32) (remaining * 1000.0));
        }
    }
    win.start_time = seconds_since_init();
}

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

set_window_size :: (win: *CWindow, width: s64, height: s64) {
    if !win.display || !win.window return;
    if width <= 0 || height <= 0 return;

    win.width  = width;
    win.height = height;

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
