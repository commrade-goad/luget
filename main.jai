main :: () {
    win, ok := create_cwindow(800, 600, "simp");
    if !ok {
        log_error("Failed to create window.\n");
        return;
    }
    defer destroy_cwindow(*win);

    set_wm_class(*win, "simp", "SimpApp");
    set_ewmh_window_type(*win, .NORMAL);

    Simp.set_render_target(win.window, .LEFT_HANDED);

    while !win.quit {
        update(*win);
        draw(*win);
        reset_temporary_storage();
    }
}

#import "Basic";
#load "window.jai";
