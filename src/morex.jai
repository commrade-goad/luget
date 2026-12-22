// libc / XRandR (runtime-loaded so no libXrandr-dev needed)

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

XkbSetDetectableAutoRepeat_Fn :: #type (display: *Display, detectable: s32, supported: *s32) -> s32 #c_call;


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

// The default handle suckass so we use custom one.... the default one exit on error.. and error always happened
// oh my how good x11 api is...
x_error_handler :: (display: *Display, event: *XErrorEvent) -> s32 #c_call {
    push_context {
        buffer: [128] u8;
        XGetErrorText(display, cast(s32) event.error_code, buffer.data, 128);
        log_error("X error: % (request %.%, resource 0x%)\n", to_string(buffer.data),
                  event.request_code, event.minor_code, FormatInt.{value = cast(s64) event.resourceid, base = 16});
    }
    return 0;
}

ensure_x_display :: () -> *Display {
    if !x_global_display {
        x_global_display = XOpenDisplay(null);
        if x_global_display {
            XSetErrorHandler(x_error_handler);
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

