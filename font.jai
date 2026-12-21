// font.* and draw.text / draw.text_wrapped, built on Simp's dynamic fonts.
//
//   local f = font.load("Noto Serif", { size = 32, bold = true, italic = true })
//   font.load("/path/to/file.ttf", { size = 20 })      -- a file path: its style is what it is
//   draw.text(f, "hello", x, y, r, g, b, a, { align = "center", underline = true })
//   draw.text(f, "hello", x, y, "#ff8800")             -- or a colour string: #rgb #rrggbb #rrggbbaa
//   draw.text_wrapped(f, text, x, y, max_w, r, g, b, a, { align = "right", line_height = 28 })
//   w, h        = font.measure(f, text)                -- also f:measure(text)
//   w, h, lines = font.measure_wrapped(f, text, max_w)
//   lines       = font.wrap(f, text, max_w)            -- a plain table of strings
//   ascent, descent, line_height = font.metrics(f)
//   f:destroy()
//
// (x, y) is the top-left of the first line. "\n" always breaks a line. `bold` and `italic` pick the
// real face through fontconfig (nothing is synthesised) and do nothing for a file path.
//
// A character the font lacks is drawn from another font that has it (CJK, symbols, arrows, ...),
// asked of fontconfig (`fc-match sans:charset=<char>`) once per character, in the background: the
// frame that first meets it shows the font's own replacement glyph, a later one the real thing.
// Only scalable fonts are used, so bitmap emoji fonts are skipped. Zero-width characters are not
// drawn.

#import "Process";
#import "Hash_Table";
Unicode :: #import "Unicode";
FT :: #import "freetype";

// ============================================================
// Fonts
// ============================================================

Font_Entry :: struct {
    file:  string;
    size:  int;
    font:  *Simp.Dynamic_Font;
    alive: bool;
}

g_fonts:       [..] *Font_Entry;        // handle = index + 1
g_font_files:  Table(string, string);   // fontconfig pattern -> file
g_warned_font_handle: bool;

get_font :: (path: string, size: int) -> *Simp.Dynamic_Font {
    if !path.count return null;
    slash := find_index_from_right(path, #char "/");
    directory := ifx slash >= 0 then slice(path, 0, slash) else ".";
    name := ifx slash >= 0 then slice(path, slash + 1, path.count - slash - 1) else path;
    return Simp.get_font_at_size(directory, name, size);
}

// The file for a fontconfig pattern such as "Noto Serif:bold:italic". Asked once, then cached.
// A family fontconfig does not have is reported, and replaced by what it answers with.
find_font_file :: (pattern: string) -> string {
    found, cached := table_find(*g_font_files, pattern);
    if found return cached;

    result, output, error := run_command("fc-match", "-f", "%{file}\n%{family}", pattern, capture_and_return_output = true);
    file, family: string;
    if result.exit_code == 0 {
        lines := split(output, "\n");
        if lines.count > 0 file = trim(lines[0]);
        if lines.count > 1 family = trim(lines[1]);
    }

    colon := find_index_from_left(pattern, #char ":");
    wanted := to_lower_copy(ifx colon >= 0 then slice(pattern, 0, colon) else pattern,, temp);
    if wanted != "sans" && !contains(to_lower_copy(family,, temp), wanted) {
        log_error("font: no '%', using %\n", wanted, ifx family.count then family else "nothing");
    }
    table_add(*g_font_files, copy_string(pattern), copy_string(file));
    return file;
}

font_file_for :: (name: string, bold: bool, italic: bool) -> string {
    // A file (a path, or a name ending in .ttf/.otf/...): its style is what it is.
    lower := to_lower_copy(name,, temp);
    if find_index_from_left(name, #char "/") >= 0 || ends_with(lower, ".ttf") || ends_with(lower, ".otf")
        || ends_with(lower, ".ttc") || ends_with(lower, ".pfb") return resolve_path(name);
    family := ifx name.count then name else "sans";
    return find_font_file(tprint("%%%", family, ifx bold then ":bold" else "", ifx italic then ":italic" else ""));
}

font_entry :: (L: *Lua.lua_State, index: s32) -> *Font_Entry {
    id: s64;
    if Lua.lua_type(L, index) == LUA_T_TABLE {
        Lua.lua_pushlstring(L, "id".data, 2);
        Lua.lua_gettable(L, ifx index < 0 then index - 1 else index);
        id = cast(s64) Lua.lua_tointeger(L, -1);
        Lua.lua_pop(L, 1);
    } else {
        id = cast(s64) Lua.lua_tointeger(L, index);
    }
    if id < 1 || id > g_fonts.count || !g_fonts[id - 1].alive {
        if !g_warned_font_handle {
            g_warned_font_handle = true;
            log_error("font: invalid or destroyed font handle (reported once)\n");
        }
        return null;
    }
    return g_fonts[id - 1];
}

// ============================================================
// Fallback glyphs
// ============================================================

Fallback_State :: enum u8 { PENDING; FOUND; NONE; }

Fallback_Entry :: struct {
    state: Fallback_State;
    path:  string;
}

Fallback_Job :: struct {
    process: Process;      // must not move while running, hence heap allocated
    started: bool;
    code:    u32;
    deadline: float64;
    output:  [..] u8;
}

g_fallbacks:     Table(u32, Fallback_Entry);
g_fallback_jobs: [..] *Fallback_Job;

Text_Run :: struct {
    text: string;
    font: *Simp.Dynamic_Font;
}

// Never drawn: zero width characters, joiners, direction marks, variation selectors.
is_invisible :: (code: u32) -> bool {
    return code == 0x00AD || (code >= 0x200B && code <= 0x200F) || (code >= 0x202A && code <= 0x202E)
        || code == 0x2060 || code == 0xFEFF || (code >= 0xFE00 && code <= 0xFE0F)
        || (code >= 0xE0100 && code <= 0xE01EF);
}

// Spaces of other widths stay with the font asked for.
is_space :: (code: u32) -> bool {
    return code == 0xA0 || (code >= 0x2000 && code <= 0x200A) || code == 0x202F || code == 0x205F || code == 0x3000;
}

font_has :: (font: *Simp.Dynamic_Font, code: u32) -> bool {
    return FT.FT_Get_Char_Index(font.private1, code) != 0;
}

// A font for `code`, found by an earlier lookup. Null while it is being looked up, if there is
// none, or if it cannot be loaded.
fallback_font :: (code: u32, size: int) -> *Simp.Dynamic_Font {
    entry := table_find_pointer(*g_fallbacks, code);
    if !entry {
        table_add(*g_fallbacks, code, .{state = .PENDING});
        job := New(Fallback_Job);
        job.code = code;
        job.deadline = seconds_since_init() + 5.0;
        pattern := tprint("sans:charset=%", formatInt(cast(s64) code, base = 16));
        job.started = create_process(*job.process, "fc-match", "-f", "%{file}", pattern, capture_and_return_output = true);
        array_add(*g_fallback_jobs, job);
        return null;
    }
    if entry.state != .FOUND return null;
    font := get_font(entry.path, size);
    if font && font_has(font, code) return font;
    return null;
}

// Is this file one the glyph renderer can use, and does it have the character?
fallback_usable :: (path: string, code: u32) -> bool {
    Simp.ensure_fonts_are_initted();
    face: FT.FT_Face;
    if FT.FT_New_Face(Simp.font_library, temp_c_string(path), 0, *face) != 0 return false;
    defer FT.FT_Done_Face(face);
    if (face.face_flags & FT.FT_FACE_FLAG_SCALABLE) == 0 return false;
    return FT.FT_Get_Char_Index(face, code) != 0;
}

fallback_job_read :: (job: *Fallback_Job) -> bool {
    if !job.started return true;
    ok, result := get_process_result(*job.process, 0);
    exited := !ok || result.type != .STILL_RUNNING;
    out: [1024] u8;
    err: [1024] u8;
    while true {
        ok2, n, e := read_from_process(*job.process, out, err, 0);
        if !ok2 || (n == 0 && e == 0) break;
        for 0..min(n, 4096) - 1 array_add(*job.output, out[it]);
    }
    return exited;
}

// Call once per frame: collects the answers of the fontconfig lookups. True if a glyph that was
// missing is available now (the next frame draws it; a loop that only redraws on change should
// redraw).
fonts_poll :: () -> bool {
    changed := false;
    now := seconds_since_init();
    for < g_fallback_jobs {
        job := it;
        if job.started && now >= job.deadline kill_process(*job.process);
        if !fallback_job_read(job) continue;

        entry := table_find_pointer(*g_fallbacks, job.code);
        if entry {
            entry.state = .NONE;
            path := trim(string.{count = job.output.count, data = job.output.data});
            ok, result := get_process_result(*job.process, 0);
            if job.started && ok && result.type == .EXITED && result.exit_code == 0
                && path.count && fallback_usable(path, job.code) {
                entry.path = copy_string(path);
                entry.state = .FOUND;
                changed = true;
            }
        }
        if job.started deinit(*job.process);
        array_free(job.output);
        free(job);
        remove it;
    }
    return changed;
}

fonts_shutdown :: () {
    for g_fallback_jobs {
        if it.started { kill_process(*it.process); deinit(*it.process); }
        array_free(it.output);
        free(it);
    }
    array_reset(*g_fallback_jobs);
}

// ============================================================
// Layout
// ============================================================

// Cuts `text` into runs by the font each part is drawn with.
text_runs :: (font: *Simp.Dynamic_Font, text: string) -> [] Text_Run {
    runs: [..] Text_Run;
    runs.allocator = temporary_allocator;

    plain := true;
    for 0..text.count - 1 if text[it] >= 0x80 { plain = false; break; }
    if plain {
        if text.count array_add(*runs, .{text, font});
        return runs;
    }

    current := font;
    start := 0;
    i := 0;
    while i < text.count {
        code, count, status := Unicode.character_utf8_to_utf32(text.data + i, text.count - i, true);
        if status != .CONVERSION_OK { code = 0xFFFD; count = 1; }

        use := font;
        if code >= 0x80 && !is_space(code) && !is_invisible(code) && !font_has(font, code) {
            other := fallback_font(code, font.character_height);
            if other use = other;
        }

        if is_invisible(code) || use != current {
            if i > start array_add(*runs, .{slice(text, start, i - start), current});
            start = i;
            current = use;
            if is_invisible(code) { i += count; start = i; continue; }
        }
        i += count;
    }
    if text.count > start array_add(*runs, .{slice(text, start, text.count - start), current});
    return runs;
}

text_width :: (font: *Simp.Dynamic_Font, text: string) -> s64 {
    width: s64;
    for text_runs(font, text) width += Simp.prepare_text(it.font, it.text);
    return width;
}

// Draws one line, run by run, on the baseline `y`.
draw_text_line :: (font: *Simp.Dynamic_Font, x: s64, y: s64, text: string, color: Vector4) {
    pen := x;
    for text_runs(font, text) {
        width := Simp.prepare_text(it.font, it.text);
        Simp.draw_prepared_text(it.font, pen, y, color);
        pen += width;
    }
}

// Breaks at spaces, and inside a word only when the word alone is wider than the box.
// Never splits a UTF-8 sequence.
wrap_line :: (lines: *[..] string, font: *Simp.Dynamic_Font, text: string, max_width: s64) {
    if max_width <= 0 { array_add(lines, text); return; }

    start := 0;
    space := -1; // last space that fits on the current line
    i := 0;
    while i < text.count {
        next := i + 1;
        while next < text.count && (text[next] & 0xC0) == 0x80 next += 1;

        if text[i] == #char " " space = i;
        if text_width(font, slice(text, start, next - start)) > max_width && i > start {
            end := ifx space > start then space else i;
            array_add(lines, slice(text, start, end - start));
            start = end;
            while start < text.count && text[start] == #char " " start += 1;
            space = -1;
            i = start;
            continue;
        }
        i = next;
    }
    if start < text.count || text.count == 0 array_add(lines, slice(text, start, text.count - start));
}

// Splits `text` at "\n" and wraps each part to `box` pixels (0 = no wrapping).
layout_lines :: (font: *Simp.Dynamic_Font, text: string, box: s64) -> [] string {
    lines: [..] string;
    lines.allocator = temporary_allocator;
    start := 0;
    for i: 0..text.count {
        if i < text.count && text[i] != #char "\n" continue;
        wrap_line(*lines, font, slice(text, start, i - start), box);
        start = i + 1;
    }
    return lines;
}

// ============================================================
// Lua
// ============================================================

hex_digit :: (c: u8) -> int {
    if c >= #char "0" && c <= #char "9" return c - #char "0";
    if c >= #char "a" && c <= #char "f" return c - #char "a" + 10;
    if c >= #char "A" && c <= #char "F" return c - #char "A" + 10;
    return -1;
}

// "#rgb", "#rrggbb" or "#rrggbbaa" (the # is optional).
parse_hex_color :: (text: string) -> Vector4 {
    s := text;
    if s.count && s[0] == #char "#" s = slice(s, 1, s.count - 1);
    v: [8] int;
    n := min(s.count, 8);
    for 0..n - 1 { v[it] = hex_digit(s[it]); if v[it] < 0 return .{1, 1, 1, 1}; }
    if s.count == 3 return .{cast(float) (v[0] * 17) / 255, cast(float) (v[1] * 17) / 255, cast(float) (v[2] * 17) / 255, 1};
    if s.count == 6 || s.count == 8 {
        c: Vector4 = .{1, 1, 1, 1};
        c.x = cast(float) (v[0] * 16 + v[1]) / 255;
        c.y = cast(float) (v[2] * 16 + v[3]) / 255;
        c.z = cast(float) (v[4] * 16 + v[5]) / 255;
        if s.count == 8 c.w = cast(float) (v[6] * 16 + v[7]) / 255;
        return c;
    }
    return .{1, 1, 1, 1};
}

// The colour at `first`: a string, or r, g, b and an optional a. Returns where the next
// argument is.
text_color :: (L: *Lua.lua_State, first: s32) -> Vector4, s32 {
    if Lua.lua_type(L, first) == LUA_T_STRING return parse_hex_color(Lua.to_string(L, first)), first + 1;
    c := draw_color(L, first);
    return c, first + 4;
}

// font.__open(name, size, bold, italic) -> handle, or nil. (`font.load` in Lua wraps it.)
lua_font_open :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        name := ifx Lua.lua_type(L, 1) == LUA_T_STRING then Lua.to_string(L, 1) else "";
        size := cast(int) clamp(Lua.luaL_optnumber(L, 2, 16.0), 1.0, 1000.0);
        bold := Lua.lua_toboolean(L, 3) != 0;
        italic := Lua.lua_toboolean(L, 4) != 0;

        file := font_file_for(name, bold, italic);
        font := get_font(file, size);
        if !font {
            log_error("font.load: cannot load '%' (%)\n", name, file);
            Lua.lua_pushnil(L);
            return 1;
        }
        entry := New(Font_Entry);
        entry.file, entry.size, entry.font, entry.alive = copy_string(file), size, font, true;
        array_add(*g_fonts, entry);
        Lua.lua_pushinteger(L, g_fonts.count);
    }
    return 1;
}

lua_font_destroy :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        entry := font_entry(L, 1);
        if entry entry.alive = false;
    }
    return 0;
}

// font.measure(f, text) -> width, height
lua_font_measure :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        entry := font_entry(L, 1);
        if !entry { Lua.lua_pushnil(L); return 1; }
        lines := layout_lines(entry.font, Lua.check_string(L, 2), 0);
        width: s64;
        for lines width = max(width, text_width(entry.font, it));
        Lua.lua_pushnumber(L, cast(float64) width);
        Lua.lua_pushnumber(L, cast(float64) (lines.count * entry.font.default_line_spacing));
    }
    return 2;
}

// font.measure_wrapped(f, text, max_w) -> width, height, line count
lua_font_measure_wrapped :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        entry := font_entry(L, 1);
        if !entry { Lua.lua_pushnil(L); return 1; }
        box := cast(s64) Lua.luaL_checknumber(L, 3);
        lines := layout_lines(entry.font, Lua.check_string(L, 2), box);
        width: s64;
        for lines width = max(width, text_width(entry.font, it));
        Lua.lua_pushnumber(L, cast(float64) width);
        Lua.lua_pushnumber(L, cast(float64) (lines.count * entry.font.default_line_spacing));
        Lua.lua_pushinteger(L, lines.count);
    }
    return 3;
}

// font.wrap(f, text, max_w) -> { line, line, ... }
lua_font_wrap :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        entry := font_entry(L, 1);
        if !entry { Lua.lua_pushnil(L); return 1; }
        box := cast(s64) Lua.luaL_checknumber(L, 3);
        lines := layout_lines(entry.font, Lua.check_string(L, 2), box);
        Lua.lua_createtable(L, cast(s32) lines.count, 0);
        for lines {
            Lua.lua_pushlstring(L, it.data, cast(u64) it.count);
            Lua.lua_rawseti(L, -2, cast(s32) it_index + 1);
        }
    }
    return 1;
}

// font.metrics(f) -> ascent, descent, line height
lua_font_metrics :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        entry := font_entry(L, 1);
        if !entry { Lua.lua_pushnil(L); return 1; }
        Lua.lua_pushnumber(L, cast(float64) entry.font.typical_ascender);
        Lua.lua_pushnumber(L, cast(float64) entry.font.typical_descender);
        Lua.lua_pushnumber(L, cast(float64) entry.font.default_line_spacing);
    }
    return 3;
}

// Shared by draw.text and draw.text_wrapped. `box_f` is the width to wrap to (0 = never).
// In normalized window mode x, y, box and the returned w/h are 0..1; font pixel sizes stay as loaded.
draw_text_common :: (L: *Lua.lua_State, box_at: s32, color_at: s32) -> s32 {
    entry := font_entry(L, 1);
    if !entry return 0;
    font := entry.font;
    text := Lua.check_string(L, 2);
    x_f := cast(float) Lua.luaL_checknumber(L, 3);
    y_f := cast(float) Lua.luaL_checknumber(L, 4);
    box_f: float = 0.0;
    if box_at > 0 box_f = cast(float) Lua.luaL_checknumber(L, box_at);

    nw, nh, normalized := draw_normalized_size();
    if normalized {
        x_f *= nw; y_f *= nh;
        if box_f > 0.0 box_f *= nw;
    }
    x := cast(s64) x_f;
    y := cast(s64) y_f;
    box := cast(s64) box_f;
    color, next := text_color(L, color_at);

    align := "left";
    underline, strike := false, false;
    line_height := font.default_line_spacing;
    if Lua.lua_type(L, next) == LUA_T_TABLE {
        align = opt_table_string(L, next, "align", "left");
        underline = opt_table_bool(L, next, "underline", false);
        strike = opt_table_bool(L, next, "strike", false);
        line_height = opt_table_int(L, next, "line_height", line_height);
    }

    lines := layout_lines(font, text, box);
    thickness := max(1.0, cast(float) font.character_height / 18.0);
    widest: s64;
    for line, number: lines {
        width := text_width(font, line);
        widest = max(widest, width);
        line_x := x;
        if align == "center" line_x += box / 2 - width / 2;
        if align == "right"  line_x += box - width;
        baseline := y + number * line_height + font.typical_ascender;
        draw_text_line(font, line_x, baseline, line, color);

        if underline || strike {
            Simp.immediate_flush();
            Simp.set_shader_for_color(true);
            left := cast(float) line_x;
            if underline {
                top := cast(float) baseline + cast(float) font.character_height * 0.1;
                Simp.immediate_quad(left, top, left + cast(float) width, top + thickness, color);
            }
            if strike {
                top := cast(float) baseline - cast(float) font.typical_ascender * 0.3;
                Simp.immediate_quad(left, top, left + cast(float) width, top + thickness, color);
            }
            Simp.immediate_flush();
        }
    }
    ret_w := cast(float) widest;
    ret_h := cast(float) (lines.count * line_height);
    if normalized {
        ret_w /= nw;
        ret_h /= nh;
    }
    Lua.lua_pushnumber(L, cast(float64) ret_w);
    Lua.lua_pushnumber(L, cast(float64) ret_h);
    return 2;
}

// draw.text(f, text, x, y, r, g, b, a | "#rrggbb", { align, underline, strike, line_height }) -> w, h
// With no box, `align` is relative to x.
lua_draw_text :: (L: *Lua.lua_State) -> s32 #c_call {
    result: s32;
    push_context { result = draw_text_common(L, 0, 5); }
    return result;
}

// draw.text_wrapped(f, text, x, y, max_w, r, g, b, a | "#rrggbb", { ... }) -> w, h
// `align` is relative to [x, x + max_w].
lua_draw_text_wrapped :: (L: *Lua.lua_State) -> s32 #c_call {
    result: s32;
    push_context { result = draw_text_common(L, 5, 6); }
    return result;
}

FONT_LUA :: #string LUA
local raw = font
function font.load(name, style)
  style = style or {}
  local id = raw.__open(name, style.size or 16, style.bold, style.italic)
  if not id then return nil end
  return setmetatable({ id = id, name = name, size = style.size or 16,
                        bold = style.bold, italic = style.italic }, { __index = font })
end
LUA;

font_bindings_register :: (L: *Lua.lua_State) {
    register_module(L, "font", .[
        .{ "__open",           lua_font_open },
        .{ "destroy",          lua_font_destroy },
        .{ "measure",          lua_font_measure },
        .{ "measure_wrapped",  lua_font_measure_wrapped },
        .{ "wrap",             lua_font_wrap },
        .{ "metrics",          lua_font_metrics },
    ]);
    ok, err := Lua.do_string(L, FONT_LUA, "@font.lua");
    if !ok log_error("font: %\n", err);
}
