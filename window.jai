DEFAULT_TARGET_FPS :: 60;

CWindow :: struct {
    display:    *Display;
    window:     Window;
    colormap:   Colormap;
    close_atom: Atom;

    width:      s64;
    height:     s64;
    fps:        s64;
    start_time: float64;
    quit:       bool;

    // Input state (ready for immediate-mode widgets)
    mouse_x:       s32;
    mouse_y:       s32;
    mouse_down:    [3] bool;
    mouse_pressed: [3] bool;
    wheel_delta:   s32;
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

    return win, true;
}

destroy_cwindow :: (win: *CWindow) {
    if !win.display return;

    if win.window {
        XDestroyWindow(win.display, win.window);
        win.window = 0;
    }
    if win.colormap {
        XFreeColormap(win.display, win.colormap);
        win.colormap = 0;
    }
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

    event: XEvent;
    while XPending(win.display) > 0 {
        XNextEvent(win.display, *event);

        if event.type == {
            case ClientMessage;
            if cast(Atom) event.xclient.data.l[0] == win.close_atom {
                win.quit = true;
            }

            case ConfigureNotify;
            if event.xconfigure.width != win.width || event.xconfigure.height != win.height {
                win.width  = event.xconfigure.width;
                win.height = event.xconfigure.height;
                Simp.update_window(win.window);
            }

            case KeyPress;
            sym := XLookupKeysym(*event.xkey, 0);
            if sym == XK_Escape {
                win.quit = true;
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
                case 1; win.mouse_down[Mouse_Button.LEFT]   = false;
                case 2; win.mouse_down[Mouse_Button.MIDDLE] = false;
                case 3; win.mouse_down[Mouse_Button.RIGHT]  = false;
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

#import "Basic";
#import "Math";
#import "String";
#import "X11";
Simp :: #import "Simp";
