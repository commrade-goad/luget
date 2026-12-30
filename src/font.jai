Font_Entry :: struct {
    file:  string;
    size:  int;
    font:  *Simp.Dynamic_Font;
    alive: bool;
}

g_fonts:       [..] *Font_Entry;        // handle = index + 1
g_font_files:  Table(string, string);   // fontconfig pattern -> file
g_font_data:   Table(string, string);   // file -> contents, which the font faces point into
g_warned_font_handle: bool;

// `size` is in pixels.
get_font :: (path: string, size: int) -> *Simp.Dynamic_Font {
    if !path.count return null;
    found, data := table_find(*g_font_data, path);
    if !found {
        data, _ = read_entire_file(path);
        table_add(*g_font_data, copy_string(path), data);
    }
    if !data.count return null;
    return Simp.get_font_at_size(path, data, max(size, 1));
}

// The font of a handle at the scale being drawn at.
scaled_font :: (entry: *Font_Entry) -> *Simp.Dynamic_Font, float {
    scale := window_scale();
    font := get_font(entry.file, cast(int) (entry.size * scale + 0.5));
    return ifx font then font else entry.font, scale;
}

fontconfig_match :: (pattern: string) -> file: string, family: string {
    parsed := FC.FcNameParse(temp_c_string(pattern));
    if !parsed return "", "";
    defer FC.FcPatternDestroy(parsed);

    FC.FcConfigSubstitute(null, parsed, .Pattern);
    FC.FcDefaultSubstitute(parsed);

    result: FC.FcResult;
    match := FC.FcFontMatch(null, parsed, *result);
    if !match return "", "";
    defer FC.FcPatternDestroy(match);

    file: string;
    text: *u8;
    if FC.FcPatternGetString(match, FC.FC_FILE.data, 0, *text) == .Match && text file = copy_string(to_string(text));

    families: [..] string;
    families.allocator = temporary_allocator;
    for 0..15 {
        text = null;
        if FC.FcPatternGetString(match, FC.FC_FAMILY.data, cast(s32) it, *text) != .Match || !text break;
        array_add(*families, to_string(text));
    }
    return file, join(..families, ",",, temp);
}

find_font_file :: (pattern: string) -> string {
    found, cached := table_find(*g_font_files, pattern);
    if found return cached;

    file, family := fontconfig_match(pattern);

    colon := find_index_from_left(pattern, #char ":");
    wanted := to_lower_copy(ifx colon >= 0 then slice(pattern, 0, colon) else pattern,, temp);
    if wanted != "sans" && !contains(to_lower_copy(family,, temp), wanted) {
        log_error("font: no '%', using %\n", wanted, ifx family.count then family else "nothing");
    }
    table_add(*g_font_files, copy_string(pattern), file);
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

Fallback_State :: enum u8 {
    FOUND;
    NONE;
}

Fallback_Entry :: struct {
    state: Fallback_State;
    path:  string;
}

g_fallbacks:      Table(u32, Fallback_Entry);  // code point -> the file that has it
g_fallback_files: [..] string;                 // the files found so far, tried before asking again

Text_Run :: struct {
    text: string;
    font: *Simp.Dynamic_Font;
}

is_invisible :: (code: u32) -> bool {
    return code == 0x00AD || (code >= 0x200B && code <= 0x200F) || (code >= 0x202A && code <= 0x202E)
        || code == 0x2060 || code == 0xFEFF || (code >= 0xFE00 && code <= 0xFE0F)
        || (code >= 0xE0100 && code <= 0xE01EF);
}

is_space :: (code: u32) -> bool {
    return code == 0xA0 || (code >= 0x2000 && code <= 0x200A) || code == 0x202F || code == 0x205F || code == 0x3000;
}

font_has :: (font: *Simp.Dynamic_Font, code: u32) -> bool {
    return Simp.font_has_glyph(font, code);
}

fallback_font :: (code: u32, size: int) -> *Simp.Dynamic_Font {
    entry := table_find_pointer(*g_fallbacks, code);
    if !entry {
        path := find_fallback_file(code, size);
        table_add(*g_fallbacks, code, .{state = ifx path.count then .FOUND else .NONE, path = path});
        entry = table_find_pointer(*g_fallbacks, code);
    }
    if entry.state != .FOUND return null;
    font := get_font(entry.path, size);
    if font && font_has(font, code) return font;
    return null;
}

find_fallback_file :: (code: u32, size: int) -> string {
    for g_fallback_files {
        font := get_font(it, size);
        if font && font_has(font, code) return it;
    }

    pattern := tprint("sans:charset=%", formatInt(cast(s64) code, base = 16));
    file, _ := fontconfig_match(pattern);
    if !file.count return "";
    if !fallback_usable(file, code) {
        free(file);
        return "";
    }
    array_add(*g_fallback_files, file);
    return file;
}

fallback_usable :: (path: string, code: u32) -> bool {
    return Simp.font_file_has_glyph(temp_c_string(path), code);
}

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

// Draws one line, run by run, on the baseline `y`. In pixels.
draw_text_line :: (font: *Simp.Dynamic_Font, x: s64, y: s64, text: string, color: Vector4) {
    pen := x;
    for text_runs(font, text) pen += Simp.draw_text_pixels(it.font, pen, y, it.text, color);
}

wrap_line :: (lines: *[..] string, font: *Simp.Dynamic_Font, text: string, max_width: s64) {
    if max_width <= 0 { array_add(lines, text); return; }

    start := 0;
    space := -1;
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

// The colour at `first`: a string, or r, g, b and an optional a. Returns where the next
// argument is.
lua_text_color :: (L: *Lua.lua_State, first: s32) -> Vector4, s32 {
    if Lua.lua_type(L, first) == LUA_T_STRING return parse_hex_color(Lua.to_string(L, first)), first + 1;
    c := lua_draw_color(L, first);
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
        font, scale := scaled_font(entry);
        lines := layout_lines(font, Lua.check_string(L, 2), 0);
        width: s64;
        for lines width = max(width, text_width(font, it));
        Lua.lua_pushnumber(L, width / cast(float64) scale);
        Lua.lua_pushnumber(L, lines.count * font.default_line_spacing / cast(float64) scale);
    }
    return 2;
}

// font.measure_wrapped(f, text, max_w) -> width, height, line count
lua_font_measure_wrapped :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        entry := font_entry(L, 1);
        if !entry { Lua.lua_pushnil(L); return 1; }
        font, scale := scaled_font(entry);
        box := cast(s64) (Lua.luaL_checknumber(L, 3) * scale);
        lines := layout_lines(font, Lua.check_string(L, 2), box);
        width: s64;
        for lines width = max(width, text_width(font, it));
        Lua.lua_pushnumber(L, width / cast(float64) scale);
        Lua.lua_pushnumber(L, lines.count * font.default_line_spacing / cast(float64) scale);
        Lua.lua_pushinteger(L, lines.count);
    }
    return 3;
}

// font.wrap(f, text, max_w) -> { line, line, ... }
lua_font_wrap :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        entry := font_entry(L, 1);
        if !entry { Lua.lua_pushnil(L); return 1; }
        font, scale := scaled_font(entry);
        box := cast(s64) (Lua.luaL_checknumber(L, 3) * scale);
        lines := layout_lines(font, Lua.check_string(L, 2), box);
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
        font, scale := scaled_font(entry);
        Lua.lua_pushnumber(L, font.typical_ascender / cast(float64) scale);
        Lua.lua_pushnumber(L, font.typical_descender / cast(float64) scale);
        Lua.lua_pushnumber(L, font.default_line_spacing / cast(float64) scale);
    }
    return 3;
}

draw_text_common :: (L: *Lua.lua_State, box_at: s32, color_at: s32) -> s32 {
    entry := font_entry(L, 1);
    if !entry return 0;
    font, scale := scaled_font(entry);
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
    // Text is laid out in pixels; the script speaks logical units.
    x := cast(s64) floor(x_f * scale + 0.5);
    y := cast(s64) floor(y_f * scale + 0.5);
    box := cast(s64) (box_f * scale);
    color, next := lua_text_color(L, color_at);

    align := "left";
    underline, strike := false, false;
    line_height := font.default_line_spacing;
    if Lua.lua_type(L, next) == LUA_T_TABLE {
        align = opt_table_string(L, next, "align", "left");
        underline = opt_table_bool(L, next, "underline", false);
        strike = opt_table_bool(L, next, "strike", false);
        push_table_field(L, next, "line_height");
        if Lua.lua_isnumber(L, -1) line_height = cast(s64) (Lua.lua_tonumber(L, -1) * scale + 0.5);
        Lua.lua_pop(L, 1);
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
            left := line_x / scale;
            right := left + width / scale;
            if underline {
                top := (baseline + font.character_height * 0.1) / scale;
                Simp.immediate_quad(left, top, right, top + thickness / scale, color);
            }
            if strike {
                top := (baseline - font.typical_ascender * 0.3) / scale;
                Simp.immediate_quad(left, top, right, top + thickness / scale, color);
            }
            Simp.immediate_flush();
        }
    }
    ret_w := widest / scale;
    ret_h := lines.count * line_height / scale;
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

#import "Process";
#import "Hash_Table";
Unicode :: #import "Unicode";
FC :: #import "fontconfig";
#import "File";
