// Images, textured and shader rectangles, sampler settings, and the clip stack.
//
//   local img, w, h = image.load("wall.png", { filter = "linear", wrap = "clamp" })   -- nil, message on failure
//   local img = image.from_rgba(w, h, bytes)         -- straight (not premultiplied) RGBA8, w * h * 4 bytes
//   image.size(img) -> w, h
//   image.destroy(img)
//   draw.image(img, x, y [, w, h [, tint]] [, { src = {x, y, w, h}, flip_x = false, flip_y = false }])
//   draw.shader_rect(x, y, w, h [, tint])            -- the active shader over a rectangle, no buffer needed
//
//   image.set_filter(img, "nearest" | "linear" [, mag_mode])        buffer.set_filter(buf, ...)
//   image.set_wrap(img, "clamp" | "repeat" | "mirror" [, t_mode])   buffer.set_wrap(buf, ...)
//
//   draw.push_clip(x, y, w, h)  ...  draw.pop_clip()  -- nested clips intersect; scoped to a target
//
//   shader.set_texture(sh, "name", img_or_buffer [, slot])  -- images and buffers both work
//
// What a texture is, here: every texture the engine hands to a shader, images and buffers alike, holds
// **premultiplied** RGBA8 and has its **top row at v = 1**, so `texture(tex, uv)` with the `texture_uv` of
// a quad shows it upright whatever it is. (A render target is stored that way by OpenGL; an image is
// flipped and premultiplied once when it is loaded. Premultiplied is what makes bilinear scaling not
// leave dark fringes around transparent edges.) The prelude's `unpremultiply(vec4)` gives straight
// colour back, and the default shader already does that.
//
// Shaders also get `rect_size` (the size in pixels of the quad being drawn) and `rect_pos()` (the pixel
// inside it, from its top-left), set for draw.image, draw.shader_rect and buffer.draw, so a rounded
// rectangle or a border is a few lines of GLSL:
//     float d = length(max(abs(rect_pos() - rect_size * 0.5) - (rect_size * 0.5 - 12.0), 0.0)) - 12.0;
//     result = vertex_color * (1.0 - smoothstep(-1.0, 1.0, d));

// ============================================================
// Sampler state
// ============================================================

Wrap_Mode :: enum u8 { CLAMP; REPEAT; MIRROR; }

Sampler :: struct {
    linear_min: bool = true;
    linear_mag: bool = true;
    wrap_s:     Wrap_Mode = .CLAMP;
    wrap_t:     Wrap_Mode = .CLAMP;
}

gl_wrap :: (mode: Wrap_Mode) -> s32 {
    if mode == .REPEAT return cast(s32) GL.GL_REPEAT;
    if mode == .MIRROR return cast(s32) GL.GL_MIRRORED_REPEAT;
    return cast(s32) GL.GL_CLAMP_TO_EDGE;
}

sampler_apply :: (gl_handle: u32, s: Sampler) {
    GL.glBindTexture(GL.GL_TEXTURE_2D, gl_handle);
    GL.glTexParameteri(GL.GL_TEXTURE_2D, GL.GL_TEXTURE_MIN_FILTER, cast(s32) ifx s.linear_min then GL.GL_LINEAR else GL.GL_NEAREST);
    GL.glTexParameteri(GL.GL_TEXTURE_2D, GL.GL_TEXTURE_MAG_FILTER, cast(s32) ifx s.linear_mag then GL.GL_LINEAR else GL.GL_NEAREST);
    GL.glTexParameteri(GL.GL_TEXTURE_2D, GL.GL_TEXTURE_WRAP_S, gl_wrap(s.wrap_s));
    GL.glTexParameteri(GL.GL_TEXTURE_2D, GL.GL_TEXTURE_WRAP_T, gl_wrap(s.wrap_t));
    GL.glBindTexture(GL.GL_TEXTURE_2D, 0);
}

parse_wrap :: (name: string, fallback: Wrap_Mode) -> Wrap_Mode {
    if name == "clamp" return .CLAMP;
    if name == "repeat" return .REPEAT;
    if name == "mirror" return .MIRROR;
    log_error("unknown wrap mode '%' (clamp, repeat or mirror)\n", name);
    return fallback;
}

// set_filter(handle, "nearest"|"linear" [, mag])  (minification first; magnification defaults to the same)
sampler_set_filter_from_lua :: (L: *Lua.lua_State, s: *Sampler) {
    min_name := Lua.check_string(L, 2);
    mag_name := ifx Lua.lua_type(L, 3) == LUA_T_STRING then Lua.to_string(L, 3) else min_name;
    s.linear_min = min_name != "nearest";
    s.linear_mag = mag_name != "nearest";
}

// set_wrap(handle, "clamp"|"repeat"|"mirror" [, t])  (S axis first; T defaults to the same)
sampler_set_wrap_from_lua :: (L: *Lua.lua_State, s: *Sampler) {
    s_name := Lua.check_string(L, 2);
    t_name := ifx Lua.lua_type(L, 3) == LUA_T_STRING then Lua.to_string(L, 3) else s_name;
    s.wrap_s = parse_wrap(s_name, s.wrap_s);
    s.wrap_t = parse_wrap(t_name, s.wrap_t);
}

// ============================================================
// Images
// ============================================================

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
    if !window_has_active() return null;

    Simp.ensure_renderer();
    bitmap: Simp.Bitmap;
    bitmap.data = img.pixels;
    bitmap.width, bitmap.height, bitmap.stride = img.w, img.h, img.w * 4;
    bitmap.format = .RGBA8;
    if !Simp.texture_load_from_bitmap(*img.texture, *bitmap) {
        log_error("image: could not upload a %x% image\n", img.w, img.h);
        return null;
    }
    sampler_apply(img.texture.gl_handle, img.sampler);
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

// Fills `img` from decoded pixels with 1 to 4 channels: premultiplied, flipped so the top row is last.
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

image_options :: (L: *Lua.lua_State, index: s32, img: *Image) {
    if Lua.lua_type(L, index) != LUA_T_TABLE return;
    filter := opt_table_string(L, index, "filter", "linear");
    img.sampler.linear_min = filter != "nearest";
    img.sampler.linear_mag = filter != "nearest";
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
        image_options(L, 2, img);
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
        image_options(L, 4, img);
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
            if img.uploaded && window_has_active() {
                Simp.immediate_flush();
                Simp.immediate_set_texture(null);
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
            sampler_set_filter_from_lua(L, *img.sampler);
            if img.uploaded && window_has_active() sampler_apply(img.texture.gl_handle, img.sampler);
        }
    }
    return 0;
}

lua_image_set_wrap :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        img := image_get(cast(s64) Lua.luaL_checkinteger(L, 1));
        if img {
            sampler_set_wrap_from_lua(L, *img.sampler);
            if img.uploaded && window_has_active() sampler_apply(img.texture.gl_handle, img.sampler);
        }
    }
    return 0;
}

images_shutdown :: () {
    has_ctx := window_has_active();
    for g_images if it {
        if it.uploaded && has_ctx Simp.texture_destroy(*it.texture);
        array_free(it.pixels);
        free(it);
    }
    array_reset(*g_images);
    if g_white.gl_handle != 0 && has_ctx Simp.texture_destroy(*g_white);
    g_white = .{};
}

// The GL texture behind a handle that is a buffer or an image, or 0.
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

// ============================================================
// Textured quads
// ============================================================

g_white: Simp.Texture; // 1x1, so a shader that samples diffuse_texture gets white where there is no image

white_texture :: () -> *Simp.Texture {
    if g_white.gl_handle == 0 {
        Simp.ensure_renderer();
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

    // `rect_size` changes the shader's uniforms, so what is queued must be drawn first.
    if entry.rect_size_loc >= 0 {
        Simp.immediate_flush();
        GL.gl.glUseProgram(entry.shader.gl_handle);
        GL.gl.glUniform2f(entry.rect_size_loc, w, h);
    }

    Simp.immediate_set_texture(texture);
    Simp.immediate_set_shader(*entry.shader);
    Simp.immediate_quad(
        .{ x, y }, .{ x + w, y }, .{ x + w, y + h }, .{ x, y + h }, tint,
        .{ u0, v0 }, .{ u1, v0 }, .{ u1, v1 }, .{ u0, v1 });
    if entry.rect_size_loc >= 0 Simp.immediate_flush();
}

table_number_at :: (L: *Lua.lua_State, table: s32, index: s32, fallback: float) -> float {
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
                sx = table_number_at(L, -1, 1, sx);
                sy = table_number_at(L, -1, 2, sy);
                sw = table_number_at(L, -1, 3, sw);
                sh = table_number_at(L, -1, 4, sh);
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

// ============================================================
// Clip stack
// ============================================================
// Each entry is already intersected with the ones below it. Coordinates are those of draw.* in the
// current target. A target has its own stack: buffer.begin starts an empty one, buffer.finish brings
// back the one it interrupted, and a new frame starts with none.

Clip_Rect :: struct { x0, y0, x1, y1: s32; }

g_clip:       [..] Clip_Rect;
g_clip_saved: [..] [] Clip_Rect;

clip_apply :: () {
    if g_clip.count == 0 { Simp.clear_scissor(); return; }
    c := g_clip[g_clip.count - 1];
    Simp.set_scissor(c.x0, c.y0, c.x1, c.y1);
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
        if window_has_active() Simp.clear_scissor();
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

// ============================================================
// Registration
// ============================================================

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
