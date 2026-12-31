draw_normalized_size :: () -> float, float, bool {
    if g_current_target != 0 return 1.0, 1.0, false;
    win := window_get_active();
    if !win || win.coords != .NORMALIZED || win.width <= 0 || win.height <= 0 return 1.0, 1.0, false;
    return cast(float) win.width, cast(float) win.height, true;
}

// Internally used, not binded...
// r, g, b, a (numbers, a defaults to 1), or one "#rrggbb" / "#rrggbbaa" string.
lua_draw_color :: (L: *Lua.lua_State, first: s32) -> Vector4 {
    if Lua.lua_type(L, first) == LUA_T_STRING return parse_hex_color(Lua.to_string(L, first));
    return .{
        cast(float) Lua.luaL_optnumber(L, first + 0, 1.0),
        cast(float) Lua.luaL_optnumber(L, first + 1, 1.0),
        cast(float) Lua.luaL_optnumber(L, first + 2, 1.0),
        cast(float) Lua.luaL_optnumber(L, first + 3, 1.0),
    };
}

// draw.rect(x, y, w, h, r, g, b, a)
lua_draw_rect :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        x := cast(float) Lua.luaL_checknumber(L, 1);
        y := cast(float) Lua.luaL_checknumber(L, 2);
        w := cast(float) Lua.luaL_checknumber(L, 3);
        h := cast(float) Lua.luaL_checknumber(L, 4);
        c := lua_draw_color(L, 5);

        nw, nh, normalized := draw_normalized_size();
        if normalized {
            x *= nw; y *= nh;
            w *= nw; h *= nh;
        }

        Simp.set_shader_for_color(true);
        Simp.immediate_quad(x, y, x + w, y + h, c);
    }
    return 0;
}

// draw.rect_outline(x, y, w, h, thickness, r, g, b, a): four quads inside the box edge
lua_draw_rect_outline :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        x := cast(float) Lua.luaL_checknumber(L, 1);
        y := cast(float) Lua.luaL_checknumber(L, 2);
        w := cast(float) Lua.luaL_checknumber(L, 3);
        h := cast(float) Lua.luaL_checknumber(L, 4);
        t := cast(float) Lua.luaL_checknumber(L, 5);
        c := lua_draw_color(L, 6);

        nw, nh, normalized := draw_normalized_size();
        if normalized {
            x *= nw; y *= nh;
            w *= nw; h *= nh;
            t *= min(nw, nh);
        }

        t = min(max(t, 0), min(w, h) * 0.5);
        if t > 0 {
            Simp.set_shader_for_color(true);
            Simp.immediate_quad(x,         y,         x + w,     y + t,     c);   // top
            Simp.immediate_quad(x,         y + h - t, x + w,     y + h,     c);   // bottom
            Simp.immediate_quad(x,         y + t,     x + t,     y + h - t, c);   // left
            Simp.immediate_quad(x + w - t, y + t,     x + w,     y + h - t, c);   // right
        }
    }
    return 0;
}

// draw.circle_outline(cx, cy, radius, thickness, r, g, b, a, segments?): a ring inside the radius
lua_draw_circle_outline :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        cx     := cast(float) Lua.luaL_checknumber(L, 1);
        cy     := cast(float) Lua.luaL_checknumber(L, 2);
        radius := cast(float) Lua.luaL_checknumber(L, 3);
        t      := cast(float) Lua.luaL_checknumber(L, 4);
        c      := lua_draw_color(L, 5);

        nw, nh, normalized := draw_normalized_size();
        if normalized {
            cx *= nw; cy *= nh;
            radius *= min(nw, nh);
            t      *= min(nw, nh);
        }

        auto := clamp(cast(s32) (radius * 1.5), 16, 128);
        segments := cast(s32) Lua.luaL_optinteger(L, 9, auto);
        if segments < 3 segments = 3;
        t = min(max(t, 0), radius);
        inner := radius - t;

        if t > 0 {
            Simp.set_shader_for_color(true);
            step := TAU / cast(float) segments;
            for i: 0..segments - 1 {
                a0 := step * cast(float) i;
                a1 := step * cast(float) (i + 1);
                o0 := Vector2.{ cx + cos(a0) * radius, cy + sin(a0) * radius };
                o1 := Vector2.{ cx + cos(a1) * radius, cy + sin(a1) * radius };
                i0 := Vector2.{ cx + cos(a0) * inner,  cy + sin(a0) * inner };
                i1 := Vector2.{ cx + cos(a1) * inner,  cy + sin(a1) * inner };
                Simp.immediate_triangle(o0, o1, i0, c);
                Simp.immediate_triangle(o1, i1, i0, c);
            }
        }
    }
    return 0;
}

// draw.circle(cx, cy, radius, r, g, b, a, segments?)
lua_draw_circle :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        cx     := cast(float) Lua.luaL_checknumber(L, 1);
        cy     := cast(float) Lua.luaL_checknumber(L, 2);
        radius := cast(float) Lua.luaL_checknumber(L, 3);
        c      := lua_draw_color(L, 4);

        nw, nh, normalized := draw_normalized_size();
        if normalized {
            cx *= nw; cy *= nh;
            radius *= min(nw, nh);
        }

        auto := clamp(cast(s32) (radius * 1.5), 16, 128);
        segments := cast(s32) Lua.luaL_optinteger(L, 8, auto);
        if segments < 3 segments = 3;

        Simp.set_shader_for_color(true);
        step := TAU / cast(float) segments;
        for i: 0..segments - 1 {
            a0 := step * cast(float) i;
            a1 := step * cast(float) (i + 1);
            Simp.immediate_triangle(
                .{ cx, cy },
                .{ cx + cos(a0) * radius, cy + sin(a0) * radius },
                .{ cx + cos(a1) * radius, cy + sin(a1) * radius },
                c);
        }
    }
    return 0;
}

// draw.line(x1, y1, x2, y2, thickness, r, g, b, a)
lua_draw_line :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        x1 := cast(float) Lua.luaL_checknumber(L, 1);
        y1 := cast(float) Lua.luaL_checknumber(L, 2);
        x2 := cast(float) Lua.luaL_checknumber(L, 3);
        y2 := cast(float) Lua.luaL_checknumber(L, 4);
        t  := cast(float) Lua.luaL_optnumber(L, 5, 1.0);
        c  := lua_draw_color(L, 6);

        nw, nh, normalized := draw_normalized_size();
        if normalized {
            x1 *= nw; y1 *= nh;
            x2 *= nw; y2 *= nh;
            t  *= min(nw, nh);
        }

        dx := x2 - x1;
        dy := y2 - y1;
        len := sqrt(dx * dx + dy * dy);
        if len > 0.0001 {
            nx := -dy / len * t * 0.5;
            ny :=  dx / len * t * 0.5;

            Simp.set_shader_for_color(true);
            Simp.immediate_quad(
                .{ x1 + nx, y1 + ny }, .{ x2 + nx, y2 + ny },
                .{ x2 - nx, y2 - ny }, .{ x1 - nx, y1 - ny }, c);
        }
    }
    return 0;
}

SHADER_PRELUDE :: #string GLSL
OUT_IN vec4 vertex_color;
OUT_IN vec2 texture_uv;
#ifdef VERTEX_SHADER
layout(location = 0) in vec2 vert_position;
layout(location = 1) in vec4 vert_color;
layout(location = 2) in vec2 vert_uv0;
uniform mat4 projection;
void main() {
    gl_Position = projection * vec4(vert_position, 0.0, 1.0);
    vertex_color = vert_color;
    texture_uv = vert_uv0;
}
#else
out vec4 result;
uniform sampler2D diffuse_texture;
// Size in pixels of the quad being drawn (draw.image, draw.shader_rect, buffer.draw), and the
// pixel of it this fragment is, from its top-left.
uniform vec2 rect_size;
vec2 rect_pos() { return vec2(texture_uv.x, 1.0 - texture_uv.y) * rect_size; }
vec4 unpremultiply(vec4 c) {
    if (c.a > 0.0) c.rgb /= c.a;
    return c;
}
#line 1
GLSL;

COMPOSITE_SOURCE :: #string GLSL
void main() {
    result = vertex_color * unpremultiply(texture(diffuse_texture, texture_uv));
}
GLSL;

Shader_Entry :: struct {
    path:          string;
    shader:        Simp.Shader;
    modtime:       Apollo_Time;
    pending:       bool;
    rect_size_loc:  s32 = -1;  // where the program has `rect_size`, if it uses it
    projection_loc: s32 = -1;
    diffuse_loc:    s32 = -1;
}

g_shaders:       [..] *Shader_Entry;
g_composite:     *Shader_Entry;
g_active_shader: *Shader_Entry;

shader_build_source :: (user: string) -> string {
    body := user;
    if begins_with(body, "#version") {
        found, _, right := split_from_left(body, #char "\n");
        body = ifx found then right else "";
    }
    return tprint("%1%2\n#endif\n", SHADER_PRELUDE, body);
}

shader_compile_from_disk :: (entry: *Shader_Entry) {
    is_initial := entry.pending;

    modtime, size, exists := file_modtime_and_size(entry.path);
    if !exists {
        if is_initial {
            log_error("shader.load: can't read '%'\n", entry.path);
            entry.pending = false;
        }
        return;
    }

    // Editors often truncate a file before writing the new contents. Wait for the next poll
    // instead of compiling an empty file and reporting a spurious shader error.
    if size == 0 return;

    text, ok := read_entire_file(entry.path);
    if !ok {
        log_error("shader.load: can't read '%'\n", entry.path);
        return;
    }
    defer free(text);

    entry.pending = false;
    entry.modtime = modtime;

    if shader_compile(entry, text) {
        if !is_initial log("Reloaded shader %\n", entry.path);
    } else {
        if is_initial log_error("shader.load: '%' failed to compile\n", entry.path);
        else log_error("Shader % failed to compile; keeping the previous version\n", entry.path);
    }
}

shader_compile :: (entry: *Shader_Entry, user_source: string) -> bool {
    source := shader_build_source(user_source);
    program := Simp.compile_shader_program(source);
    if program == 0 return false;

    if entry.shader.gl_handle != 0 glDeleteProgram(entry.shader.gl_handle);

    entry.shader.gl_handle       = program;
    entry.shader.alpha_blend     = true;
    entry.shader.position_loc    = 0;
    entry.shader.color_scale_loc = 1;
    entry.shader.uv_0_loc        = 2;
    entry.rect_size_loc  = glGetUniformLocation(program, "rect_size");
    entry.projection_loc = glGetUniformLocation(program, "projection");
    entry.diffuse_loc    = glGetUniformLocation(program, "diffuse_texture");
    return true;
}

// For the program in use.
shader_apply_uniforms :: (entry: *Shader_Entry, texture: *Simp.Texture, w: float, h: float) {
    width, height := Simp.render_target_size();
    projection := Simp.projection_matrix(width, height);
    if entry.projection_loc >= 0 glUniformMatrix4fv(entry.projection_loc, 1, GL_TRUE, *projection._11);
    if entry.rect_size_loc  >= 0 glUniform2f(entry.rect_size_loc, w, h);
    glActiveTexture(GL_TEXTURE0);
    glBindTexture(GL_TEXTURE_2D, texture.gl_handle);
    if entry.diffuse_loc >= 0 glUniform1i(entry.diffuse_loc, 0);
}

shader_get :: (handle: s64) -> *Shader_Entry {
    if handle < 1 || handle > g_shaders.count return null;
    return g_shaders[handle - 1];
}

shader_ready :: () {
    if g_composite return;
    g_composite = New(Shader_Entry);
    shader_compile(g_composite, COMPOSITE_SOURCE);
}

shaders_poll_reload :: () {
    shader_ready();

    for entry: g_shaders {
        if entry.pending {
            shader_compile_from_disk(entry);
            continue;
        }
        modtime, size, exists := file_modtime_and_size(entry.path);
        if !exists || size == 0 || compare_apollo_times(modtime, entry.modtime) == 0 continue;
        shader_compile_from_disk(entry);
    }
}

shaders_free_all :: () {
    for entry: g_shaders {
        if entry.shader.gl_handle != 0 glDeleteProgram(entry.shader.gl_handle);
        free(entry.path);
        free(entry);
    }
    array_reset(*g_shaders);
    if g_composite {
        if g_composite.shader.gl_handle != 0 glDeleteProgram(g_composite.shader.gl_handle);
        free(g_composite);
        g_composite = null;
    }
    g_active_shader = null;
}

// shader.load(path) -> handle
lua_shader_load :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        path := resolve_path(Lua.check_string(L, 1));

        for entry, i: g_shaders {
            if entry.path == path {
                if entry.pending {
                    shader_ready();
                    shader_compile_from_disk(entry);
                }
                Lua.lua_pushinteger(L, i + 1);
                return 1;
            }
        }

        watch_path(path); // edits reload it: inotify wakes the loop
        entry := New(Shader_Entry);
        entry.path    = copy_string(path);
        entry.pending = true;

        shader_ready();
        shader_compile_from_disk(entry);

        array_add(*g_shaders, entry);
        Lua.lua_pushinteger(L, g_shaders.count);
    }
    return 1;
}

// shader.use(handle)
lua_shader_use :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        entry := shader_get(cast(s64) Lua.luaL_checkinteger(L, 1));
        Simp.immediate_flush();
        g_active_shader = ifx entry && entry.shader.gl_handle != 0 then entry else null;
    }
    return 0;
}

// shader.reset()
lua_shader_reset :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        Simp.immediate_flush();
        g_active_shader = null;
    }
    return 0;
}

// Internally used, not binded
lua_uniform_location :: (L: *Lua.lua_State) -> *Shader_Entry, s32 {
    entry := shader_get(cast(s64) Lua.luaL_checkinteger(L, 1));
    name  := Lua.check_string(L, 2);
    if !entry || entry.shader.gl_handle == 0 return null, -1;

    Simp.immediate_flush();
    glUseProgram(entry.shader.gl_handle);
    return entry, glGetUniformLocation(entry.shader.gl_handle, temp_c_string(name));
}

// shader.set_int(sh, name, v)
lua_shader_set_int :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        entry, loc := lua_uniform_location(L);
        if entry && loc >= 0 glUniform1i(loc, cast(s32) Lua.luaL_checkinteger(L, 3));
    }
    return 0;
}

// shader.set_float(sh, name, v)
lua_shader_set_float :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        entry, loc := lua_uniform_location(L);
        if entry && loc >= 0 glUniform1f(loc, cast(float) Lua.luaL_checknumber(L, 3));
    }
    return 0;
}

// shader.set_vec2(sh, name, x, y)
lua_shader_set_vec2 :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        entry, loc := lua_uniform_location(L);
        if entry && loc >= 0 {
            glUniform2f(loc, cast(float) Lua.luaL_checknumber(L, 3), cast(float) Lua.luaL_checknumber(L, 4));
        }
    }
    return 0;
}

// shader.set_vec3(sh, name, x, y, z)
lua_shader_set_vec3 :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        entry, loc := lua_uniform_location(L);
        if entry && loc >= 0 {
            glUniform3f(loc,
                cast(float) Lua.luaL_checknumber(L, 3), cast(float) Lua.luaL_checknumber(L, 4),
                cast(float) Lua.luaL_checknumber(L, 5));
        }
    }
    return 0;
}

// shader.set_vec4(sh, name, x, y, z, w)
lua_shader_set_vec4 :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        entry, loc := lua_uniform_location(L);
        if entry && loc >= 0 {
            glUniform4f(loc,
                cast(float) Lua.luaL_checknumber(L, 3), cast(float) Lua.luaL_checknumber(L, 4),
                cast(float) Lua.luaL_checknumber(L, 5), cast(float) Lua.luaL_checknumber(L, 6));
        }
    }
    return 0;
}

// shader.set_texture(sh, name, buf_or_image, slot?)
lua_shader_set_texture :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        entry, loc := lua_uniform_location(L);
        gl_texture := texture_gl_handle(cast(s64) Lua.luaL_checkinteger(L, 3)); // a buffer or an image
        slot := cast(s32) Lua.luaL_optinteger(L, 4, 0);
        if entry && loc >= 0 && gl_texture != 0 {
            unit := slot + 1;
            glActiveTexture(cast(u32) (GL_TEXTURE0 + unit));
            glBindTexture(GL_TEXTURE_2D, gl_texture);
            glActiveTexture(GL_TEXTURE0);
            glUniform1i(loc, unit);
        }
    }
    return 0;
}

Buffer :: struct {
    texture: Simp.Texture;
    w, h:    s32;    // logical
    scale:   float;  // pixels per unit it was made at
    sampler: Sampler; // kept here: a resize makes a new texture, which gets the same settings
}

g_buffers:           [..] *Buffer;
g_target_stack:      [..] s64;
g_current_target:    s64;
g_warned_unfinished: bool;

buffer_get :: (handle: s64) -> *Buffer {
    if handle < 1 || handle > g_buffers.count return null;
    return g_buffers[handle - 1];
}

buffer_target_apply :: (handle: s64) {
    buf := buffer_get(handle);
    if handle == 0 || !buf {
        g_current_target = 0;
        window_target_apply(window_get_active());
    } else {
        g_current_target = handle;
        Simp.set_render_target(*buf.texture);
        Simp.set_projection_scale(buf.scale);
    }
}

target_scale :: () -> float {
    buf := buffer_get(g_current_target);
    if buf return buf.scale;
    return window_scale();
}

buffer_release_texture :: (buf: *Buffer) {
    Simp.immediate_flush();
    Simp.texture_destroy(*buf.texture);
}

buffer_make_texture :: (buf: *Buffer, w: s32, h: s32) -> bool {
    scale := window_scale();
    made := Simp.texture_create_render_target(cast(s32) max(w * scale + 0.5, 1.0), cast(s32) max(h * scale + 0.5, 1.0), .RGBA8);
    buf.texture = made.*;
    free(made);
    if buf.texture.gl_handle == 0 return false;

    buf.w, buf.h = w, h;
    buf.scale = scale;
    sampler_apply(buf.texture.gl_handle, buf.sampler);

    previous := g_current_target;
    Simp.set_render_target(*buf.texture);
    Simp.clear_render_target(0, 0, 0, 0);
    sampler_generate_mipmaps_if_needed(buf.texture.gl_handle, buf.sampler);
    buffer_target_apply(previous);
    return true;
}

// buffer.create(w, h) -> handle | nil
lua_buffer_create :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        w := cast(s32) Lua.luaL_checkinteger(L, 1);
        h := cast(s32) Lua.luaL_checkinteger(L, 2);
        if w <= 0 || h <= 0 {
            Lua.lua_pushnil(L);
            return 1;
        }

        buf := New(Buffer);
        if !buffer_make_texture(buf, w, h) {
            free(buf);
            log_error("buffer.create: could not create a %x% render target\n", w, h);
            Lua.lua_pushnil(L);
            return 1;
        }

        slot := -1;
        for g_buffers if !it { slot = it_index; break; }
        if slot < 0 {
            array_add(*g_buffers, buf);
            slot = g_buffers.count - 1;
        } else {
            g_buffers[slot] = buf;
        }
        Lua.lua_pushinteger(L, slot + 1);
    }
    return 1;
}

// buffer.resize(buf, w, h) -> bool
lua_buffer_resize :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        handle := cast(s64) Lua.luaL_checkinteger(L, 1);
        w := cast(s32) Lua.luaL_checkinteger(L, 2);
        h := cast(s32) Lua.luaL_checkinteger(L, 3);
        buf := buffer_get(handle);

        if !buf || w <= 0 || h <= 0 || handle == g_current_target {
            Lua.push_bool(L, false);
            return 1;
        }
        if buf.w == w && buf.h == h {
            Lua.push_bool(L, true);
            return 1;
        }

        buffer_release_texture(buf);
        ok := buffer_make_texture(buf, w, h);
        if !ok log_error("buffer.resize: could not create a %x% render target\n", w, h);
        Lua.push_bool(L, ok);
    }
    return 1;
}

// buffer.begin(buf, r?, g?, b?, a?)
lua_buffer_begin :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        handle := cast(s64) Lua.luaL_checkinteger(L, 1);
        buf := buffer_get(handle);
        if !buf {
            log_error("buffer.begin: invalid buffer\n");
            return 0;
        }

        // The window it is drawn to moved to another scale: make the texture again.
        if buf.scale != window_scale() && handle != g_current_target {
            buffer_release_texture(buf);
            buffer_make_texture(buf, buf.w, buf.h);
        }

        Simp.immediate_flush();
        array_add(*g_target_stack, g_current_target);
        buffer_target_apply(handle);
        clip_enter_target();
        r := cast(float) Lua.luaL_optnumber(L, 2, 0.0);
        g := cast(float) Lua.luaL_optnumber(L, 3, 0.0);
        b := cast(float) Lua.luaL_optnumber(L, 4, 0.0);
        a := cast(float) Lua.luaL_optnumber(L, 5, 0.0);
        Simp.clear_render_target(r*a, g*a, b*a, a);
    }
    return 0;
}

buffer_finish :: () {
    Simp.immediate_flush();
    if g_target_stack.count == 0 return;
    buf := buffer_get(g_current_target);
    if buf sampler_generate_mipmaps_if_needed(buf.texture.gl_handle, buf.sampler);
    previous := g_target_stack[g_target_stack.count - 1];
    g_target_stack.count -= 1;
    buffer_target_apply(previous);
    clip_leave_target();
}

// buffer.finish()
lua_buffer_finish :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context { buffer_finish(); }
    return 0;
}

// buffer.draw(buf, x, y, w?, h?)
lua_buffer_draw :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        handle := cast(s64) Lua.luaL_checkinteger(L, 1);
        buf := buffer_get(handle);
        if !buf || handle == g_current_target {
            log_error("buffer.draw: invalid buffer, or it is the current target\n");
            return 0;
        }

        x := cast(float) Lua.luaL_checknumber(L, 2);
        y := cast(float) Lua.luaL_checknumber(L, 3);
        has_w := Lua.lua_type(L, 4) == LUA_T_NUMBER;
        has_h := Lua.lua_type(L, 5) == LUA_T_NUMBER;
        w := ifx has_w then cast(float) Lua.luaL_checknumber(L, 4) else cast(float) buf.w;
        h := ifx has_h then cast(float) Lua.luaL_checknumber(L, 5) else cast(float) buf.h;

        // On a normalized window explicit sizes are fractions like the position; omitted sizes
        // keep the buffer's native pixel dimensions.
        nw, nh, normalized := draw_normalized_size();
        if normalized {
            x *= nw; y *= nh;
            if has_w w *= nw;
            if has_h h *= nh;
        }

        draw_textured_quad(*buf.texture, x, y, w, h, .{ 1, 1, 1, 1 }, 0, 1, 1, 0);
    }
    return 0;
}

// buffer.set_filter(buf, "nearest"|"linear"|"trilinear" [, mag])   buffer.set_wrap(buf, "clamp"|"repeat"|"mirror" [, t])
lua_buffer_set_filter :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        buf := buffer_get(cast(s64) Lua.luaL_checkinteger(L, 1));
        if buf {
            lua_sampler_set_filter_from_lua(L, *buf.sampler);
            sampler_apply(buf.texture.gl_handle, buf.sampler);
            sampler_generate_mipmaps_if_needed(buf.texture.gl_handle, buf.sampler);
        }
    }
    return 0;
}

lua_buffer_set_wrap :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        buf := buffer_get(cast(s64) Lua.luaL_checkinteger(L, 1));
        if buf {
            lua_sampler_set_wrap_from_lua(L, *buf.sampler);
            sampler_apply(buf.texture.gl_handle, buf.sampler);
        }
    }
    return 0;
}

// buffer.destroy(buf)
lua_buffer_destroy :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        handle := cast(s64) Lua.luaL_checkinteger(L, 1);
        buf := buffer_get(handle);
        if buf && handle != g_current_target {
            buffer_release_texture(buf);
            free(buf);
            g_buffers[handle - 1] = null;
        }
    }
    return 0;
}

graphics_end_frame :: () {
    if g_target_stack.count > 0 {
        if !g_warned_unfinished {
            g_warned_unfinished = true;
            log_error("buffer.begin without buffer.finish; closing % open buffer(s)\n", g_target_stack.count);
        }
        while g_target_stack.count > 0 buffer_finish();
    }
    if g_current_target != 0 buffer_target_apply(0);
    clip_reset();
    g_active_shader = null;
}

graphics_shutdown :: () {
    context_surface_bind();
    images_shutdown();
    for buf: g_buffers if buf {
        Simp.texture_destroy(*buf.texture);
        free(buf);
    }
    array_reset(*g_buffers);
    array_reset(*g_target_stack);
    shaders_free_all();
}

graphics_bindings_register :: (L: *Lua.lua_State) {
    register_module(L, "draw", .[
        .{ "rect",   lua_draw_rect },
        .{ "circle", lua_draw_circle },
        .{ "rect_outline",   lua_draw_rect_outline },
        .{ "circle_outline", lua_draw_circle_outline },
        .{ "line",   lua_draw_line },
        .{ "text",         lua_draw_text },
        .{ "text_wrapped", lua_draw_text_wrapped },
    ]);

    font_bindings_register(L);
    image_bindings_register(L);

    register_module(L, "shader", .[
        .{ "load",        lua_shader_load },
        .{ "use",         lua_shader_use },
        .{ "reset",       lua_shader_reset },
        .{ "set_int",     lua_shader_set_int },
        .{ "set_float",   lua_shader_set_float },
        .{ "set_vec2",    lua_shader_set_vec2 },
        .{ "set_vec3",    lua_shader_set_vec3 },
        .{ "set_vec4",    lua_shader_set_vec4 },
        .{ "set_texture", lua_shader_set_texture },
    ]);

    register_module(L, "buffer", .[
        .{ "create",  lua_buffer_create },
        .{ "resize",  lua_buffer_resize },
        .{ "begin",   lua_buffer_begin },
        .{ "finish",  lua_buffer_finish },
        .{ "draw",    lua_buffer_draw },
        .{ "destroy", lua_buffer_destroy },
        .{ "set_filter", lua_buffer_set_filter },
        .{ "set_wrap",   lua_buffer_set_wrap },
    ]);
}

#import "File";
#import "GL";
GL :: #import "Linux_Display/GL";
using GL.gl_procs;
#load "shared.jai";
