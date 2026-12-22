// Script errors on screen. The text of the last error is drawn as a red banner over every window
// (and in a small window of its own when the script failed before it opened any), until a reload works.

g_error_text:      string;
g_error_window_id: s64;
g_call_failed:     bool;   // a script_call hit an error since this was last cleared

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

// Draws the banner on the window that is the current render target. `full`: cover all of it.
draw_error_banner :: (win: *CWindow, full: bool) {
    if !g_error_text.count return;
    file := find_font_file("mono");
    font := get_font(file, 14);
    if !font return;

    pad: s64 = 10;
    box := max(win.width - 2 * pad, 20);
    text := g_error_text;
    if full text = tprint("%\n\nFix the script and save it: it reloads by itself. Close this window to quit.", text);
    lines := layout_lines(font, text, box);

    line_h := font.default_line_spacing;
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
        draw_text_line(font, pad, pad + i * line_h + font.typical_ascender, line, .{1, 0.93, 0.9, 1});
    }
    Simp.immediate_flush();
}

// After a failed render(): every window gets finished, so the banner shows and nothing stays half drawn.
error_finish_frame :: () {
    graphics_end_frame();
    wins: [..] *CWindow;
    wins.allocator = temporary_allocator;
    window_collect_live(*wins);
    for win: wins {
        if win.quit continue;
        if !win.drawing {
            Simp.immediate_flush();
            g_active_window_id = 0;
            for g_windows if it == win { g_active_window_id = it_index + 1; break; }
            begin_drawing(win);
            Simp.clear_render_target(0.08, 0.08, 0.1, 1);
        }
        end_drawing(win);
    }
}

error_window_create :: (L: *Lua.lua_State) {
    id := create_window_in_rect(L, 0, false, 100, 100, 720, 240);
    if !id return;
    g_error_window_id = id;
    set_window_title(window_get(id), "animation-engine error");
    g_redraw = true;
}

error_window_draw :: () {
    win := window_get(g_error_window_id);
    if !win || win.quit return;
    graphics_end_frame();
    Simp.immediate_flush();
    g_active_window_id = g_error_window_id;
    begin_drawing(win);
    Simp.clear_render_target(0.08, 0.08, 0.1, 1);
    draw_error_banner(win, true);
    Simp.immediate_flush();
    Simp.swap_buffers(win.window);
    win.drawing = false;
}
