g_error_text:      string;
g_error_window_id: s64;
g_call_failed:     bool;

ERROR_TEXT_MAX :: 1500;

error_set :: (where: string, err: string) {
    free(g_error_text);
    text := tprint("Lua error in %:\n%", where, err);
    if text.count > ERROR_TEXT_MAX text = slice(text, 0, ERROR_TEXT_MAX);
    g_error_text = copy_string(text);
    g_redraw = true;
}

error_clear :: () {
    if g_error_text.count g_redraw = true;
    free(g_error_text);
    g_error_text = "";
    if g_error_window_id {
        window_destroy_slot(g_error_window_id);
        g_error_window_id = 0;
    }
}

draw_error_banner :: (win: *CWindow, full: bool) {
    if !g_error_text.count return;
    file := find_font_file("mono");
    scale := window_scale();
    font := get_font(file, cast(int) (14 * scale + 0.5));
    if !font return;

    pad: s64 = 10;
    box := max(win.width - 2 * pad, 20);
    text := g_error_text;
    if full text = tprint("%\n\nFix the script and save it: it reloads by itself. Close this window to quit.", text);
    lines := layout_lines(font, text, cast(s64) (box * scale));

    line_h := cast(s64) (font.default_line_spacing / scale + 0.5);
    height := lines.count * line_h + 2 * pad;
    if full height = win.height;
    else height = min(height, win.height * 6 / 10);
    shown := max((height - 2 * pad) / line_h, 1);

    Simp.immediate_flush();
    Simp.set_shader_for_color(true);
    Simp.immediate_quad(0, 0, cast(float) win.width, cast(float) height, .{0.45, 0.07, 0.07, 0.94});
    Simp.immediate_quad(0, cast(float) height - 2, cast(float) win.width, cast(float) height, .{1, 0.35, 0.3, 1});
    Simp.immediate_flush();

    for line, i: lines {
        if i >= shown break;
        draw_text_line(font, cast(s64) (pad * scale), cast(s64) ((pad + i * line_h) * scale) + font.typical_ascender, line, .{1, 0.93, 0.9, 1});
    }
    Simp.immediate_flush();
}

error_finish_frame :: () {
    graphics_end_frame();
    for win: g_windows {
        if !win || win.quit continue;
        Simp.immediate_flush();
        g_active_window_id = win.id;
        if !win.drawing {
            begin_drawing(win);
            Simp.clear_render_target(0.08, 0.08, 0.1, 1);
        } else {
            window_target_apply(win);
        }
        end_drawing(win);
    }
}

error_window_create :: (L: *Lua.lua_State) {
    id := create_layer_window(L, 0, false, "");
    if !id return;
    g_error_window_id = id;
    win := window_get(id);
    win.layer = ZWLR_LAYER_SHELL_V1_LAYER_OVERLAY;
    win.want_w, win.want_h = 720, 240;
    window_unmap(win);
    window_map(win);
    wl_display_roundtrip(app.display);
    g_redraw = true;
}

error_window_draw :: () {
    win := window_get(g_error_window_id);
    if !win || win.quit || !surface_ready(win) return;
    graphics_end_frame();
    Simp.immediate_flush();
    g_active_window_id = g_error_window_id;
    begin_drawing(win);
    Simp.clear_render_target(0.08, 0.08, 0.1, 1);
    draw_error_banner(win, true);
    Simp.immediate_flush();
    win.drawing = false;
    surface_commit_frame(win);
    win.on_screen = false;
}
