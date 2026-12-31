Wrap_Mode :: enum u8 {
    CLAMP;
    REPEAT;
    MIRROR;
}

Sampler_Filter :: enum u8 {
    NEAREST;
    LINEAR;
    TRILINEAR;
}

Sampler :: struct {
    min_filter: Sampler_Filter = .LINEAR;
    mag_filter: Sampler_Filter = .LINEAR;
    wrap_s:     Wrap_Mode = .CLAMP;
    wrap_t:     Wrap_Mode = .CLAMP;
}

gl_wrap :: (mode: Wrap_Mode) -> s32 {
    if mode == .REPEAT return cast(s32) GL_REPEAT;
    if mode == .MIRROR return cast(s32) GL_MIRRORED_REPEAT;
    return cast(s32) GL_CLAMP_TO_EDGE;
}

gl_filter :: (filter: Sampler_Filter, minification: bool) -> s32 {
    if filter == .NEAREST return cast(s32) GL_NEAREST;
    if filter == .TRILINEAR && minification return cast(s32) GL_LINEAR_MIPMAP_LINEAR;
    return cast(s32) GL_LINEAR;
}

sampler_apply :: (gl_handle: u32, s: Sampler) {
    glBindTexture(GL_TEXTURE_2D, gl_handle);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, gl_filter(s.min_filter, true));
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, gl_filter(s.mag_filter, false));
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, gl_wrap(s.wrap_s));
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, gl_wrap(s.wrap_t));
    glBindTexture(GL_TEXTURE_2D, 0);
}

sampler_generate_mipmaps :: (gl_handle: u32) {
    old_active: GLint;
    glGetIntegerv(GL_ACTIVE_TEXTURE, *old_active);
    glActiveTexture(GL_TEXTURE0);

    old_texture: GLuint;
    glGetIntegerv(GL_TEXTURE_BINDING_2D, xx *old_texture);
    glBindTexture(GL_TEXTURE_2D, gl_handle);
    glGenerateMipmap(GL_TEXTURE_2D);
    glBindTexture(GL_TEXTURE_2D, old_texture);

    glActiveTexture(cast(GLenum) old_active);
}

sampler_generate_mipmaps_if_needed :: (gl_handle: u32, s: Sampler) {
    if s.min_filter == .TRILINEAR sampler_generate_mipmaps(gl_handle);
}

parse_wrap :: (name: string, fallback: Wrap_Mode) -> Wrap_Mode {
    if name == "clamp" return .CLAMP;
    if name == "repeat" return .REPEAT;
    if name == "mirror" return .MIRROR;
    log_error("unknown wrap mode '%' (clamp, repeat or mirror)\n", name);
    return fallback;
}

sampler_filter_from_string :: (name: string, allow_trilinear: bool) -> Sampler_Filter {
    if name == "nearest" return .NEAREST;
    if name == "linear" return .LINEAR;
    if name == "trilinear" && allow_trilinear return .TRILINEAR;
    if allow_trilinear log_error("unknown minification filter '%' (nearest, linear or trilinear)\n", name);
    else                log_error("unknown magnification filter '%' (nearest or linear)\n", name);
    return .LINEAR;
}

// set_filter(handle, "nearest"|"linear"|"trilinear" [, mag]) (minification first)
lua_sampler_set_filter_from_lua :: (L: *Lua.lua_State, s: *Sampler) {
    min_name := Lua.check_string(L, 2);
    s.min_filter = sampler_filter_from_string(min_name, true);
    if Lua.lua_type(L, 3) == LUA_T_STRING {
        s.mag_filter = sampler_filter_from_string(Lua.to_string(L, 3), false);
    } else {
        s.mag_filter = ifx s.min_filter == .TRILINEAR then .LINEAR else s.min_filter;
    }
}

// set_wrap(handle, "clamp"|"repeat"|"mirror" [, t])  (S axis first; T defaults to the same)
lua_sampler_set_wrap_from_lua :: (L: *Lua.lua_State, s: *Sampler) {
    s_name := Lua.check_string(L, 2);
    t_name := ifx Lua.lua_type(L, 3) == LUA_T_STRING then Lua.to_string(L, 3) else s_name;
    s.wrap_s = parse_wrap(s_name, s.wrap_s);
    s.wrap_t = parse_wrap(t_name, s.wrap_t);
}

IMAGE_BASE :: 1 << 20; // image handles start here, buffer handles at 1, so one number says which it is

Image :: struct {
    w, h:     s32;
    pixels:   [] u8;     // RGBA8, premultiplied, rows bottom to top; freed once it is on the graphics card
    texture:  Simp.Texture;
    uploaded: bool;
    sampler:  Sampler;
}

g_images: [..] *Image;

image_get :: (handle: s64) -> *Image {
    index := handle - IMAGE_BASE - 1;
    if index < 0 || index >= g_images.count return null;
    return g_images[index];
}

// The texture of an image. It goes to the graphics card on first use, because an image can be loaded
// before the first window exists (in init(), say); null if there is still no window.
image_texture :: (img: *Image) -> *Simp.Texture {
    if img.uploaded return *img.texture;

    bitmap: Simp.Bitmap;
    bitmap.data = img.pixels;
    bitmap.width, bitmap.height, bitmap.stride = img.w, img.h, img.w * 4;
    bitmap.format = .RGBA8;
    if !Simp.texture_load_from_bitmap(*img.texture, *bitmap) {
        log_error("image: could not upload a %x% image\n", img.w, img.h);
        return null;
    }
    sampler_apply(img.texture.gl_handle, img.sampler);
    sampler_generate_mipmaps_if_needed(img.texture.gl_handle, img.sampler);
    array_free(img.pixels);
    img.pixels = .[];
    img.uploaded = true;
    return *img.texture;
}

image_new :: (w: s32, h: s32) -> *Image {
    img := New(Image);
    img.w, img.h = w, h;
    img.pixels = NewArray(w * h * 4, u8);
    return img;
}

image_register :: (img: *Image) -> s64 {
    for g_images if !it { g_images[it_index] = img; return IMAGE_BASE + it_index + 1; }
    array_add(*g_images, img);
    return IMAGE_BASE + g_images.count;
}

image_fill :: (img: *Image, src: *u8, stride: s64, channels: int, straight_alpha: bool) {
    for y: 0..img.h - 1 {
        row := src + y * stride;
        out := img.pixels.data + (img.h - 1 - y) * img.w * 4;
        for x: 0..img.w - 1 {
            r, g, b, a: u8 = 255, 255, 255, 255;
            if channels == 1 { r = row[x]; g = r; b = r; }
            else if channels == 2 { r = row[x * 2]; g = r; b = r; a = row[x * 2 + 1]; }
            else if channels == 3 { r, g, b = row[x * 3], row[x * 3 + 1], row[x * 3 + 2]; }
            else { r, g, b, a = row[x * 4], row[x * 4 + 1], row[x * 4 + 2], row[x * 4 + 3]; }
            if straight_alpha && a != 255 {
                r = cast(u8) ((cast(u32) r * a + 127) / 255);
                g = cast(u8) ((cast(u32) g * a + 127) / 255);
                b = cast(u8) ((cast(u32) b * a + 127) / 255);
            }
            out[x * 4], out[x * 4 + 1], out[x * 4 + 2], out[x * 4 + 3] = r, g, b, a;
        }
    }
}

// Internal use
lua_image_options :: (L: *Lua.lua_State, index: s32, img: *Image) {
    if Lua.lua_type(L, index) != LUA_T_TABLE return;
    filter := opt_table_string(L, index, "filter", "linear");
    img.sampler.min_filter = sampler_filter_from_string(filter, true);
    img.sampler.mag_filter = ifx img.sampler.min_filter == .TRILINEAR then .LINEAR else img.sampler.min_filter;
    wrap := opt_table_string(L, index, "wrap", "clamp");
    img.sampler.wrap_s = parse_wrap(wrap, .CLAMP);
    img.sampler.wrap_t = img.sampler.wrap_s;
}

// image.load(path, [{ filter, wrap }]) -> handle, w, h  |  nil, message
lua_image_load :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        path := resolve_path(Lua.check_string(L, 1));
        bitmap: Simp.Bitmap;
        if !Simp.bitmap_load(*bitmap, path) {
            Lua.lua_pushnil(L);
            Lua.lua_pushstring(L, temp_c_string(tprint("cannot read or decode '%'", path)));
            return 2;
        }
        defer Simp.deinit(*bitmap);

        channels := 0;
        if bitmap.format == .R8 channels = 1;
        else if bitmap.format == .RG8 channels = 2;
        else if bitmap.format == .RGB8 channels = 3;
        else if bitmap.format == .RGBA8 channels = 4;
        if channels == 0 {
            Lua.lua_pushnil(L);
            Lua.lua_pushstring(L, temp_c_string(tprint("'%' has an unsupported pixel format", path)));
            return 2;
        }

        img := image_new(bitmap.width, bitmap.height);
        image_fill(img, bitmap.data.data, bitmap.stride, channels, true);
        lua_image_options(L, 2, img);
        Lua.lua_pushinteger(L, image_register(img));
        Lua.lua_pushinteger(L, img.w);
        Lua.lua_pushinteger(L, img.h);
    }
    return 3;
}

// image.from_rgba(w, h, bytes, [{ filter, wrap }]) -> handle
lua_image_from_rgba :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        w := cast(s32) Lua.luaL_checkinteger(L, 1);
        h := cast(s32) Lua.luaL_checkinteger(L, 2);
        length: u64;
        data := Lua.lua_tolstring(L, 3, *length);
        if w <= 0 || h <= 0 || !data || length != cast(u64) w * cast(u64) h * 4 {
            log_error("image.from_rgba: expected % bytes for %x%\n", cast(s64) w * h * 4, w, h);
            Lua.lua_pushnil(L);
            return 1;
        }
        img := image_new(w, h);
        image_fill(img, cast(*u8) data, w * 4, 4, true);
        lua_image_options(L, 4, img);
        Lua.lua_pushinteger(L, image_register(img));
    }
    return 1;
}

lua_image_size :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        img := image_get(cast(s64) Lua.luaL_checkinteger(L, 1));
        if !img { Lua.lua_pushnil(L); return 1; }
        Lua.lua_pushinteger(L, img.w);
        Lua.lua_pushinteger(L, img.h);
    }
    return 2;
}

lua_image_destroy :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        handle := cast(s64) Lua.luaL_checkinteger(L, 1);
        img := image_get(handle);
        if img {
            if img.uploaded {
                Simp.immediate_flush();
                Simp.texture_destroy(*img.texture);
            }
            array_free(img.pixels);
            free(img);
            g_images[handle - IMAGE_BASE - 1] = null;
        }
    }
    return 0;
}

lua_image_set_filter :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        img := image_get(cast(s64) Lua.luaL_checkinteger(L, 1));
        if img {
            lua_sampler_set_filter_from_lua(L, *img.sampler);
            if img.uploaded {
                sampler_apply(img.texture.gl_handle, img.sampler);
                sampler_generate_mipmaps_if_needed(img.texture.gl_handle, img.sampler);
            }
        }
    }
    return 0;
}

lua_image_set_wrap :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        img := image_get(cast(s64) Lua.luaL_checkinteger(L, 1));
        if img {
            lua_sampler_set_wrap_from_lua(L, *img.sampler);
            if img.uploaded sampler_apply(img.texture.gl_handle, img.sampler);
        }
    }
    return 0;
}

images_shutdown :: () {
    for g_images if it {
        if it.uploaded Simp.texture_destroy(*it.texture);
        array_free(it.pixels);
        free(it);
    }
    array_reset(*g_images);
    Simp.texture_destroy(*g_white);
    g_white = .{};
}

texture_gl_handle :: (handle: s64) -> u32 {
    if handle >= IMAGE_BASE {
        img := image_get(handle);
        if !img return 0;
        texture := image_texture(img);
        return ifx texture then texture.gl_handle else 0;
    }
    buf := buffer_get(handle);
    return ifx buf then buf.texture.gl_handle else 0;
}

g_white: Simp.Texture; // 1x1, so a shader that samples diffuse_texture gets white where there is no image

white_texture :: () -> *Simp.Texture {
    if g_white.gl_handle == 0 {
        bitmap: Simp.Bitmap;
        Simp.bitmap_alloc(*bitmap, 1, 1, .RGBA8);
        for 0..bitmap.data.count - 1 bitmap.data[it] = 255;
        Simp.texture_load_from_bitmap(*g_white, *bitmap);
        Simp.deinit(*bitmap);
    }
    return *g_white;
}

// Draws `texture` over x, y, w, h with the active shader (the default one unpremultiplies and tints).
// `uv` are the texture coordinates of the top-left and bottom-right corners (v = 1 is the top).
draw_textured_quad :: (texture: *Simp.Texture, x: float, y: float, w: float, h: float, tint: Vector4, u0: float, v0: float, u1: float, v1: float) {
    shader_ready();
    entry := ifx g_active_shader then g_active_shader else g_composite;
    if entry.shader.gl_handle == 0 return;

    // Uniforms belong to the program, so what is queued must be drawn before they change.
    Simp.immediate_flush();
    Simp.immediate_set_shader(*entry.shader);
    shader_apply_uniforms(entry, texture, w, h);
    Simp.immediate_quad(
        .{ x, y }, .{ x + w, y }, .{ x + w, y + h }, .{ x, y + h }, tint,
        .{ u0, v0 }, .{ u1, v0 }, .{ u1, v1 }, .{ u0, v1 });
    Simp.immediate_flush();
}

lua_table_number_at :: (L: *Lua.lua_State, table: s32, index: s32, fallback: float) -> float {
    Lua.lua_rawgeti(L, table, index);
    defer Lua.lua_pop(L, 1);
    if Lua.lua_type(L, -1) != LUA_T_NUMBER return fallback;
    return cast(float) Lua.lua_tonumber(L, -1);
}

// draw.image(img, x, y, [w, h, [tint]], [{ src = {x, y, w, h}, flip_x, flip_y }])
lua_draw_image :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        img := image_get(cast(s64) Lua.luaL_checkinteger(L, 1));
        if !img { log_error("draw.image: invalid image\n"); return 0; }
        texture := image_texture(img);
        if !texture return 0;

        x := cast(float) Lua.luaL_checknumber(L, 2);
        y := cast(float) Lua.luaL_checknumber(L, 3);

        // Where the source rectangle is (image pixels, from the top-left), so the size defaults to it.
        sx, sy, sw, sh: float = 0, 0, cast(float) img.w, cast(float) img.h;
        flip_x, flip_y := false, false;
        tint: Vector4 = .{1, 1, 1, 1};

        next: s32 = 6;
        if Lua.lua_type(L, 6) == LUA_T_STRING { tint = parse_hex_color(Lua.to_string(L, 6)); next = 7; }
        else if Lua.lua_type(L, 6) == LUA_T_NUMBER { tint = lua_draw_color(L, 6); next = 10; }
        if Lua.lua_type(L, next) == LUA_T_TABLE || Lua.lua_type(L, 4) == LUA_T_TABLE {
            opts_at := ifx Lua.lua_type(L, 4) == LUA_T_TABLE then cast(s32) 4 else next;
            flip_x = opt_table_bool(L, opts_at, "flip_x", false);
            flip_y = opt_table_bool(L, opts_at, "flip_y", false);
            push_table_field(L, opts_at, "src");
            if Lua.lua_type(L, -1) == LUA_T_TABLE {
                sx = lua_table_number_at(L, -1, 1, sx);
                sy = lua_table_number_at(L, -1, 2, sy);
                sw = lua_table_number_at(L, -1, 3, sw);
                sh = lua_table_number_at(L, -1, 4, sh);
            }
            Lua.lua_pop(L, 1);
        }
        w, h := sw, sh;
        has_w := Lua.lua_type(L, 4) == LUA_T_NUMBER;
        has_h := has_w && Lua.lua_type(L, 5) == LUA_T_NUMBER;
        if has_w {
            w = cast(float) Lua.luaL_checknumber(L, 4);
            h = cast(float) Lua.luaL_optnumber(L, 5, cast(float64) sh);
        }

        // On a normalized window explicit sizes are fractions like the position; omitted sizes
        // keep the image's native pixel dimensions.
        nw, nh, normalized := draw_normalized_size();
        if normalized {
            x *= nw; y *= nh;
            if has_w w *= nw;
            if has_h h *= nh;
        }

        iw, ih := cast(float) img.w, cast(float) img.h;
        u0, u1 := sx / iw, (sx + sw) / iw;
        v0, v1 := 1.0 - sy / ih, 1.0 - (sy + sh) / ih; // v = 1 is the top row
        if flip_x { t := u0; u0 = u1; u1 = t; }
        if flip_y { t := v0; v0 = v1; v1 = t; }
        draw_textured_quad(texture, x, y, w, h, tint, u0, v0, u1, v1);
    }
    return 0;
}

// draw.shader_rect(x, y, w, h, [tint])
lua_draw_shader_rect :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        x := cast(float) Lua.luaL_checknumber(L, 1);
        y := cast(float) Lua.luaL_checknumber(L, 2);
        w := cast(float) Lua.luaL_checknumber(L, 3);
        h := cast(float) Lua.luaL_checknumber(L, 4);
        nw, nh, normalized := draw_normalized_size();
        if normalized {
            x *= nw; y *= nh;
            w *= nw; h *= nh;
        }
        draw_textured_quad(white_texture(), x, y, w, h, lua_draw_color(L, 5), 0, 1, 1, 0);
    }
    return 0;
}

Clip_Rect :: struct { x0, y0, x1, y1: s32; }

g_clip:       [..] Clip_Rect;
g_clip_saved: [..] [] Clip_Rect;

clip_apply :: () {
    Simp.immediate_flush();  // Simp.clear_scissor does not, and what is queued belongs under the old clip.
    if g_clip.count == 0 { Simp.clear_scissor(); return; }
    c := g_clip[g_clip.count - 1];
    scale := target_scale();
    _, height := Simp.render_target_size();
    Simp.set_scissor(cast(s32) floor(c.x0 * scale), height - cast(s32) ceil(c.y1 * scale),
                     cast(s32) ceil(c.x1 * scale), height - cast(s32) floor(c.y0 * scale));
}

clip_push :: (x: float, y: float, w: float, h: float) {
    c := Clip_Rect.{ cast(s32) floor(x), cast(s32) floor(y), cast(s32) ceil(x + w), cast(s32) ceil(y + h) };
    if g_clip.count > 0 {
        top := g_clip[g_clip.count - 1];
        c.x0, c.y0 = max(c.x0, top.x0), max(c.y0, top.y0);
        c.x1, c.y1 = min(c.x1, top.x1), min(c.y1, top.y1);
    }
    c.x1, c.y1 = max(c.x1, c.x0), max(c.y1, c.y0); // nothing left: an empty box, so nothing is drawn
    array_add(*g_clip, c);
    clip_apply();
}

clip_pop :: () -> bool {
    if g_clip.count == 0 return false;
    g_clip.count -= 1;
    clip_apply();
    return true;
}

// A render target is about to be drawn into: no clip there until it asks for one.
clip_enter_target :: () {
    array_add(*g_clip_saved, array_copy(g_clip));
    g_clip.count = 0;
    Simp.clear_scissor();
}

clip_leave_target :: () {
    if g_clip_saved.count == 0 return;
    saved := g_clip_saved[g_clip_saved.count - 1];
    g_clip_saved.count -= 1;
    g_clip.count = 0;
    for saved array_add(*g_clip, it);
    array_free(saved);
    clip_apply();
}

// The end of a frame, or a new window: no clip, whatever was left open.
clip_reset :: () {
    if g_clip.count > 0 || g_clip_saved.count > 0 {
        for g_clip_saved array_free(it);
        g_clip_saved.count = 0;
        g_clip.count = 0;
        Simp.immediate_flush();
        Simp.clear_scissor();
    }
}

g_warned_clip: bool;

lua_draw_push_clip :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        x := cast(float) Lua.luaL_checknumber(L, 1);
        y := cast(float) Lua.luaL_checknumber(L, 2);
        w := cast(float) Lua.luaL_checknumber(L, 3);
        h := cast(float) Lua.luaL_checknumber(L, 4);
        nw, nh, normalized := draw_normalized_size();
        if normalized {
            x *= nw; y *= nh;
            w *= nw; h *= nh;
        }
        clip_push(x, y, w, h);
    }
    return 0;
}

lua_draw_pop_clip :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        if !clip_pop() && !g_warned_clip {
            g_warned_clip = true;
            log_error("draw.pop_clip without draw.push_clip (reported once)\n");
        }
    }
    return 0;
}

lua_draw_clip_depth :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context { Lua.lua_pushinteger(L, g_clip.count); }
    return 1;
}

image_bindings_register :: (L: *Lua.lua_State) {
    register_module(L, "image", .[
        .{ "load",       lua_image_load },
        .{ "from_rgba",  lua_image_from_rgba },
        .{ "size",       lua_image_size },
        .{ "destroy",    lua_image_destroy },
        .{ "set_filter", lua_image_set_filter },
        .{ "set_wrap",   lua_image_set_wrap },
    ]);

    Lua.lua_getglobal(L, "draw");
    Lua.lua_pushcclosure(L, lua_draw_image, 0);       Lua.set_field(L, -2, "image");
    Lua.lua_pushcclosure(L, lua_draw_shader_rect, 0); Lua.set_field(L, -2, "shader_rect");
    Lua.lua_pushcclosure(L, lua_draw_push_clip, 0);   Lua.set_field(L, -2, "push_clip");
    Lua.lua_pushcclosure(L, lua_draw_pop_clip, 0);    Lua.set_field(L, -2, "pop_clip");
    Lua.lua_pushcclosure(L, lua_draw_clip_depth, 0);  Lua.set_field(L, -2, "clip_depth");
    Lua.lua_pop(L, 1);
}
