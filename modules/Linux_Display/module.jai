// The part of Focus's Linux_Display that Simp uses, done with EGL on Wayland.

GL :: #import "Linux_Display/GL";

JAI_STDLIB_INTEROP :: true;

// One EGL window per surface. `egl_window` comes from wl_egl_window_create.
Window :: struct {
    egl_window:    *wl_egl_window;
    egl_surface:   *void;
    width, height: s32;  // Buffer size in pixels.
}

wl_egl_window :: struct {}

// `native_display` is the wl_display. Call before anything is drawn.
egl_init :: (native_display: *void) -> bool {
    display = eglGetPlatformDisplay(EGL_PLATFORM_WAYLAND_KHR, native_display, null);
    if !display || !eglInitialize(display, null, null)  return false;
    if !eglBindAPI(EGL_OPENGL_API)  return false;

    attributes := s32.[
        EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
        EGL_RENDERABLE_TYPE, EGL_OPENGL_BIT,
        EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8,
        EGL_ALPHA_SIZE, 8,  // Widgets may be translucent.
        EGL_NONE,
    ];
    count: s32;
    return eglChooseConfig(display, attributes.data, *config, 1, *count) != 0 && count > 0;
}

egl_window_create :: (window: *Window, wl_surface: *void, width: s32, height: s32) {
    window.width      = width;
    window.height     = height;
    window.egl_window = wl_egl_window_create(wl_surface, width, height);
}

egl_window_resize :: (window: *Window, width: s32, height: s32) {
    window.width  = width;
    window.height = height;
    wl_egl_window_resize(window.egl_window, width, height, 0, 0);
}

egl_window_destroy :: (window: *Window) {
    if window.egl_surface {
        eglMakeCurrent(display, null, null, the_context);
        eglDestroySurface(display, window.egl_surface);
        window.egl_surface = null;
    }
    if window.egl_window  wl_egl_window_destroy(window.egl_window);
    window.egl_window = null;
}

// ---- what Simp calls

create_gl_context :: (major: int, minor: int) {
    attributes := s32.[
        EGL_CONTEXT_MAJOR_VERSION, cast(s32) major,
        EGL_CONTEXT_MINOR_VERSION, cast(s32) minor,
        EGL_CONTEXT_OPENGL_PROFILE_MASK, EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT,
        EGL_NONE,
    ];
    the_context = eglCreateContext(display, config, null, attributes.data);
    assert(the_context != null, "EGL could not create an OpenGL %.% context.", major, minor);
}

get_gl_context :: () -> *void {
    return the_context;
}

create_gl_surface :: (window: *Window) {
    if !window.egl_surface {
        window.egl_surface = eglCreatePlatformWindowSurface(display, config, window.egl_window, null);
    }
}

make_current :: (window: *Window) {
    create_gl_surface(window);
    eglMakeCurrent(display, window.egl_surface, window.egl_surface, the_context);
    // Frame callbacks pace drawing, so swapping must never block.
    eglSwapInterval(display, 0);
    if !loaded {
        GL.gl_load(*GL.gl_procs, eglGetProcAddress);
        loaded = true;
    }
}

swap_buffers :: (window: *Window) {
    eglSwapBuffers(display, window.egl_surface);
}

gl_initialized :: (window: *Window) -> bool {
    return window.egl_surface != null;
}

get_render_dimensions :: (window: *Window) -> s32, s32 {
    return window.width, window.height;
}

#scope_file

#import "Basic";

display, config, the_context: *void;
loaded: bool;

EGL_NONE                                :: cast(s32) 0x3038;
EGL_ALPHA_SIZE                          :: cast(s32) 0x3021;
EGL_BLUE_SIZE                           :: cast(s32) 0x3022;
EGL_GREEN_SIZE                          :: cast(s32) 0x3023;
EGL_RED_SIZE                            :: cast(s32) 0x3024;
EGL_SURFACE_TYPE                        :: cast(s32) 0x3033;
EGL_WINDOW_BIT                          :: cast(s32) 0x0004;
EGL_RENDERABLE_TYPE                     :: cast(s32) 0x3040;
EGL_OPENGL_BIT                          :: cast(s32) 0x0008;
EGL_OPENGL_API                          :: cast(u32) 0x30A2;
EGL_PLATFORM_WAYLAND_KHR                :: cast(u32) 0x31D8;
EGL_CONTEXT_MAJOR_VERSION               :: cast(s32) 0x3098;
EGL_CONTEXT_MINOR_VERSION               :: cast(s32) 0x30FB;
EGL_CONTEXT_OPENGL_PROFILE_MASK         :: cast(s32) 0x30FD;
EGL_CONTEXT_OPENGL_CORE_PROFILE_BIT     :: cast(s32) 0x0001;

libEGL :: #library,system "libEGL";
eglGetPlatformDisplay :: (platform: u32, native: *void, attributes: *s64) -> *void #foreign libEGL;
eglInitialize         :: (display: *void, major: *s32, minor: *s32) -> u32 #foreign libEGL;
eglBindAPI            :: (api: u32) -> u32 #foreign libEGL;
eglChooseConfig       :: (display: *void, attributes: *s32, configs: **void, size: s32, count: *s32) -> u32 #foreign libEGL;
eglCreateContext      :: (display: *void, config: *void, share: *void, attributes: *s32) -> *void #foreign libEGL;
eglCreatePlatformWindowSurface :: (display: *void, config: *void, window: *void, attributes: *s64) -> *void #foreign libEGL;
eglMakeCurrent        :: (display: *void, draw: *void, read: *void, context_: *void) -> u32 #foreign libEGL;
eglSwapBuffers        :: (display: *void, surface: *void) -> u32 #foreign libEGL;
eglSwapInterval       :: (display: *void, interval: s32) -> u32 #foreign libEGL;
eglDestroySurface     :: (display: *void, surface: *void) -> u32 #foreign libEGL;
eglGetProcAddress     :: (name: *u8) -> *void #c_call #foreign libEGL;

libwayland_egl :: #library,system "libwayland-egl";
wl_egl_window_create  :: (surface: *void, width: s32, height: s32) -> *wl_egl_window #foreign libwayland_egl;
wl_egl_window_resize  :: (window: *wl_egl_window, width: s32, height: s32, dx: s32, dy: s32) #foreign libwayland_egl;
wl_egl_window_destroy :: (window: *wl_egl_window) #foreign libwayland_egl;
