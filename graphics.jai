// draw.*, shader.*, buffer.*, and built-in require("surface") for Lua, built on Simp's immediate mode.
//
// Conventions (so Simp's own batching keeps working):
//  - Everything renders in .LEFT_HANDED coordinates (origin top-left, y down), like the windows.
//  - Handles given to Lua are plain integers. Buffers and shaders live in Jai, so a Lua hot reload
//    (same lua_State, globals kept) never leaks or invalidates GPU objects.
//  - Buffers hold premultiplied-alpha pixels (what alpha blending into a cleared RGBA8 target
//    produces). buffer.draw un-premultiplies while compositing, so translucent content looks right.

// ============================================================
// Embedded built-in Lua module: require("surface")
// ============================================================

BUILTIN_SURFACE_LUA :: #string LUA
local Surface = {}
Surface.__index = Surface

function Surface.new(opts)
    local self = setmetatable({}, Surface)
    self.w = opts.w
    self.h = opts.h
    self.buf = buffer.create(self.w, self.h)
    self.shader = opts.shader and shader.load(opts.shader) or nil
    self.uniforms = {}
    return self
end

function Surface:resize(w, h)
    if self.w == w and self.h == h then return end
    self.w = w
    self.h = h
    buffer.resize(self.buf, w, h)
end

-- Store uniform values; flushed right before drawing.
-- The final argument may be a kind string: "int", "float", "vec2", "vec3", "vec4", "texture".
-- e.g. card:set("u_count", 3, "int") or card:set("u_tex", other_surface, "texture")
function Surface:set(name, ...)
    local args = { ... }
    if type(args[#args]) == "string" then
        args.__kind = table.remove(args)
    end
    self.uniforms[name] = args
    return self
end

function Surface:set_int(name, v)
    self.uniforms[name] = { v, __kind = "int" }
    return self
end

function Surface:set_float(name, v)
    self.uniforms[name] = { v, __kind = "float" }
    return self
end

function Surface:set_vec2(name, x, y)
    self.uniforms[name] = { x, y, __kind = "vec2" }
    return self
end

function Surface:set_vec3(name, x, y, z)
    self.uniforms[name] = { x, y, z, __kind = "vec3" }
    return self
end

function Surface:set_vec4(name, x, y, z, w)
    self.uniforms[name] = { x, y, z, w, __kind = "vec4" }
    return self
end

-- Accepts a Surface, a raw buffer handle, or { buf = handle }.
function Surface:set_texture(name, buf, slot)
    self.uniforms[name] = { buf, slot, __kind = "texture" }
    return self
end

function Surface:begin_draw(r, g, b, a)
    buffer.begin(self.buf, r or 0, g or 0, b or 0, a or 0)
end

function Surface:end_draw()
    buffer.finish()
end

local function texture_handle(v)
    if type(v) == "table" then return v.buf end
    if type(v) == "number" then return v end
    return nil
end

local function apply_uniforms(sh, uniforms)
    local used_slots = {}
    local auto_textures = {}

    for name, args in pairs(uniforms) do
        local kind = args.__kind
        local n = #args
        local v1 = args[1]

        if kind == "texture" then
            local handle = texture_handle(v1)
            if handle then
                if args[2] ~= nil then
                    shader.set_texture(sh, name, handle, args[2])
                    used_slots[args[2]] = true
                else
                    auto_textures[#auto_textures + 1] = { name, handle }
                end
            end
        elseif kind == nil and n == 1 and type(v1) == "table" and v1.buf then
            auto_textures[#auto_textures + 1] = { name, v1.buf }
        elseif kind == "int" then
            local value = v1
            if type(value) == "boolean" then value = value and 1 or 0 end
            shader.set_int(sh, name, value)
        elseif kind == "float" then
            shader.set_float(sh, name, v1)
        elseif kind == "vec2" then
            shader.set_vec2(sh, name, args[1], args[2])
        elseif kind == "vec3" then
            shader.set_vec3(sh, name, args[1], args[2], args[3])
        elseif kind == "vec4" then
            shader.set_vec4(sh, name, args[1], args[2], args[3], args[4])
        elseif n == 1 then
            if type(v1) == "number" then
                shader.set_float(sh, name, v1)
            elseif type(v1) == "boolean" then
                shader.set_int(sh, name, v1 and 1 or 0)
            end
        elseif n == 2 then
            shader.set_vec2(sh, name, args[1], args[2])
        elseif n == 3 then
            shader.set_vec3(sh, name, args[1], args[2], args[3])
        elseif n == 4 then
            shader.set_vec4(sh, name, args[1], args[2], args[3], args[4])
        end
    end

    local tex_slot = 0
    for i = 1, #auto_textures do
        while used_slots[tex_slot] do tex_slot = tex_slot + 1 end
        local entry = auto_textures[i]
        shader.set_texture(sh, entry[1], entry[2], tex_slot)
        used_slots[tex_slot] = true
        tex_slot = tex_slot + 1
    end
end

function Surface:draw(x, y, w, h, override_shader)
    local sh = override_shader or self.shader
    if sh then
        shader.use(sh)
        shader.set_vec2(sh, "resolution", self.w, self.h)
        apply_uniforms(sh, self.uniforms)
    end

    buffer.draw(self.buf, x, y, w, h)

    if sh then
        shader.reset()
    end
end

-- Render this surface directly into another surface (for multi-pass / ping-pong)
function Surface:draw_to(dst, override_shader)
    dst:begin_draw(0, 0, 0, 0)
    self:draw(0, 0, dst.w, dst.h, override_shader)
    dst:end_draw()
end

function Surface:destroy()
    if self.buf then
        buffer.destroy(self.buf)
        self.buf = nil
    end
end

return Surface
LUA;

register_builtin_surface :: (L: *Lua.lua_State) {
    Lua.lua_getglobal(L, "package");
    if Lua.lua_type(L, -1) != LUA_T_TABLE {
        Lua.lua_pop(L, 1);
        log_error("register_builtin_surface: Lua 'package' table not found\n");
        return;
    }

    push_table_field(L, -1, "preload");
    if Lua.lua_type(L, -1) != LUA_T_TABLE {
        Lua.lua_pop(L, 2);
        log_error("register_builtin_surface: Lua 'package.preload' table not found\n");
        return;
    }

    if Lua.luaL_loadbuffer(L, BUILTIN_SURFACE_LUA.data, cast(u64) BUILTIN_SURFACE_LUA.count, "@builtin/surface.lua") != Lua.LUA_OK {
        err := Lua.to_string(L, -1);
        log_error("Failed to load built-in surface.lua: %\n", err);
        Lua.lua_pop(L, 3);
        return;
    }

    Lua.set_field(L, -2, "surface");
    Lua.lua_pop(L, 2);
}

// ============================================================
// draw.*
// ============================================================

// A window can draw in normalized coordinates (0..1 across the live window size). Buffers and
// Surfaces always keep their own pixel coordinates; returning false here means raw pixels.
draw_normalized_size :: () -> float, float, bool {
    if g_current_target != 0 return 1.0, 1.0, false;
    win := window_get_active();
    if !win || win.coords != .NORMALIZED || win.width <= 0 || win.height <= 0 return 1.0, 1.0, false;
    return cast(float) win.width, cast(float) win.height, true;
}

// r, g, b, a (numbers, a defaults to 1), or one "#rrggbb" / "#rrggbbaa" string.
draw_color :: (L: *Lua.lua_State, first: s32) -> Vector4 {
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
        c := draw_color(L, 5);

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
        c := draw_color(L, 6);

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
        c      := draw_color(L, 5);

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
                o0 := Vector3.{ cx + cos(a0) * radius, cy + sin(a0) * radius, 0 };
                o1 := Vector3.{ cx + cos(a1) * radius, cy + sin(a1) * radius, 0 };
                i0 := Vector3.{ cx + cos(a0) * inner,  cy + sin(a0) * inner,  0 };
                i1 := Vector3.{ cx + cos(a1) * inner,  cy + sin(a1) * inner,  0 };
                Simp.immediate_triangle(o0, o1, i0, c, c, c);
                Simp.immediate_triangle(o1, i1, i0, c, c, c);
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
        c      := draw_color(L, 4);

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
                .{ cx, cy, 0 },
                .{ cx + cos(a0) * radius, cy + sin(a0) * radius, 0 },
                .{ cx + cos(a1) * radius, cy + sin(a1) * radius, 0 },
                c, c, c);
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
        c  := draw_color(L, 6);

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

// ============================================================
// shader.*
// ============================================================

SHADER_PRELUDE :: #string GLSL
OUT_IN vec4 vertex_color;
OUT_IN vec2 texture_uv;
#ifdef VERTEX_SHADER
in vec3 position;
in vec4 color_scale;
in vec2 uv_0;
uniform mat4 transform;
void main() {
    gl_Position = transform * vec4(position, 1.0);
    vertex_color = color_scale;
    texture_uv = uv_0;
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
    rect_size_loc: s32 = -1;   // where the program has `rect_size`, if it uses it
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
            // Stop retrying through the pending path; the modtime poll picks it up once it exists.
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
    program := Simp.get_shader_program(source);
    if program == 0 return false;

    if entry.shader.gl_handle != 0 GL.gl.glDeleteProgram(entry.shader.gl_handle);

    entry.shader.gl_handle   = program;
    entry.shader.alpha_blend = true;
    Simp.backend_update_shader_parameter_locations(*entry.shader);
    entry.rect_size_loc = GL.gl.glGetUniformLocation(program, "rect_size");
    return true;
}

shader_get :: (handle: s64) -> *Shader_Entry {
    if handle < 1 || handle > g_shaders.count return null;
    return g_shaders[handle - 1];
}

shader_ready :: () {
    if g_composite return;
    Simp.ensure_renderer();
    g_composite = New(Shader_Entry);
    shader_compile(g_composite, COMPOSITE_SOURCE);
}

shaders_poll_reload :: () {
    if !window_has_active() return;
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
        if entry.shader.gl_handle != 0 GL.gl.glDeleteProgram(entry.shader.gl_handle);
        free(entry.path);
        free(entry);
    }
    array_reset(*g_shaders);
    if g_composite {
        if g_composite.shader.gl_handle != 0 GL.gl.glDeleteProgram(g_composite.shader.gl_handle);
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
                if window_has_active() && entry.pending {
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

        if window_has_active() {
            shader_ready();
            shader_compile_from_disk(entry);
        }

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

uniform_location :: (L: *Lua.lua_State) -> *Shader_Entry, s32 {
    entry := shader_get(cast(s64) Lua.luaL_checkinteger(L, 1));
    name  := Lua.check_string(L, 2);
    if !entry || entry.shader.gl_handle == 0 return null, -1;

    Simp.immediate_flush();
    GL.gl.glUseProgram(entry.shader.gl_handle);
    return entry, GL.gl.glGetUniformLocation(entry.shader.gl_handle, temp_c_string(name));
}

// shader.set_int(sh, name, v)
lua_shader_set_int :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        entry, loc := uniform_location(L);
        if entry && loc >= 0 GL.gl.glUniform1i(loc, cast(s32) Lua.luaL_checkinteger(L, 3));
    }
    return 0;
}

// shader.set_float(sh, name, v)
lua_shader_set_float :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        entry, loc := uniform_location(L);
        if entry && loc >= 0 GL.gl.glUniform1f(loc, cast(float) Lua.luaL_checknumber(L, 3));
    }
    return 0;
}

// shader.set_vec2(sh, name, x, y)
lua_shader_set_vec2 :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        entry, loc := uniform_location(L);
        if entry && loc >= 0 {
            GL.gl.glUniform2f(loc, cast(float) Lua.luaL_checknumber(L, 3), cast(float) Lua.luaL_checknumber(L, 4));
        }
    }
    return 0;
}

// shader.set_vec3(sh, name, x, y, z)
lua_shader_set_vec3 :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        entry, loc := uniform_location(L);
        if entry && loc >= 0 {
            GL.gl.glUniform3f(loc,
                cast(float) Lua.luaL_checknumber(L, 3), cast(float) Lua.luaL_checknumber(L, 4),
                cast(float) Lua.luaL_checknumber(L, 5));
        }
    }
    return 0;
}

// shader.set_vec4(sh, name, x, y, z, w)
lua_shader_set_vec4 :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        entry, loc := uniform_location(L);
        if entry && loc >= 0 {
            GL.gl.glUniform4f(loc,
                cast(float) Lua.luaL_checknumber(L, 3), cast(float) Lua.luaL_checknumber(L, 4),
                cast(float) Lua.luaL_checknumber(L, 5), cast(float) Lua.luaL_checknumber(L, 6));
        }
    }
    return 0;
}

// shader.set_texture(sh, name, buf_or_image, slot?)
lua_shader_set_texture :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        entry, loc := uniform_location(L);
        gl_texture := texture_gl_handle(cast(s64) Lua.luaL_checkinteger(L, 3)); // a buffer or an image
        slot := cast(s32) Lua.luaL_optinteger(L, 4, 0);
        if entry && loc >= 0 && gl_texture != 0 {
            unit := slot + 1;
            GL.gl.glActiveTexture(cast(u32) (GL.GL_TEXTURE0 + unit));
            GL.glBindTexture(GL.GL_TEXTURE_2D, gl_texture);
            GL.gl.glActiveTexture(GL.GL_TEXTURE0);
            GL.gl.glUniform1i(loc, unit);
        }
    }
    return 0;
}

// ============================================================
// buffer.* (offscreen RGBA8 render targets)
// ============================================================

Buffer :: struct {
    texture: Simp.Texture;
    w, h:    s32;
    sampler: Sampler;   // kept here: a resize makes a new texture, which gets the same settings
}

g_buffers:           [..] *Buffer;
g_target_stack:      [..] s64;
g_current_target:    s64;
g_warned_unfinished: bool;

buffer_get :: (handle: s64) -> *Buffer {
    if handle < 1 || handle > g_buffers.count return null;
    return g_buffers[handle - 1];
}

buffer_set_linear :: (texture: *Simp.Texture) {
    GL.glBindTexture(GL.GL_TEXTURE_2D, texture.gl_handle);
    GL.glTexParameteri(GL.GL_TEXTURE_2D, GL.GL_TEXTURE_MIN_FILTER, cast(s32) GL.GL_LINEAR);
    GL.glTexParameteri(GL.GL_TEXTURE_2D, GL.GL_TEXTURE_MAG_FILTER, cast(s32) GL.GL_LINEAR);
    GL.glBindTexture(GL.GL_TEXTURE_2D, 0);
}

buffer_target_apply :: (handle: s64) {
    buf := buffer_get(handle);
    if handle == 0 || !buf {
        g_current_target = 0;
        win := window_get_active();
        if win Simp.set_render_target(win.window, .LEFT_HANDED);
    } else {
        g_current_target = handle;
        Simp.set_render_target(*buf.texture, .LEFT_HANDED);
    }
}

buffer_release_texture :: (buf: *Buffer) {
    Simp.immediate_set_texture(null);
    Simp.texture_destroy(*buf.texture);
}

buffer_make_texture :: (buf: *Buffer, w: s32, h: s32) -> bool {
    buf.texture = Simp.texture_create_render_target(w, h, .RGBA8);
    if buf.texture.gl_handle == 0 return false;

    buf.w = w;
    buf.h = h;
    sampler_apply(buf.texture.gl_handle, buf.sampler);

    previous := g_current_target;
    Simp.set_render_target(*buf.texture, .LEFT_HANDED);
    Simp.clear_render_target(0, 0, 0, 0);
    buffer_target_apply(previous);
    return true;
}

// buffer.create(w, h) -> handle | nil
lua_buffer_create :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        w := cast(s32) Lua.luaL_checkinteger(L, 1);
        h := cast(s32) Lua.luaL_checkinteger(L, 2);
        if w <= 0 || h <= 0 || !window_has_active() {
            Lua.lua_pushnil(L);
            return 1;
        }

        Simp.ensure_renderer();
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

        if !buf || w <= 0 || h <= 0 || handle == g_current_target || !window_has_active() {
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

        Simp.immediate_flush();
        array_add(*g_target_stack, g_current_target);
        buffer_target_apply(handle);
        clip_enter_target(); // before the clear: a scissor would limit it
        Simp.clear_render_target(
            cast(float) Lua.luaL_optnumber(L, 2, 0.0), cast(float) Lua.luaL_optnumber(L, 3, 0.0),
            cast(float) Lua.luaL_optnumber(L, 4, 0.0), cast(float) Lua.luaL_optnumber(L, 5, 0.0));
    }
    return 0;
}

buffer_finish :: () {
    Simp.immediate_flush();
    if g_target_stack.count == 0 return;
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

// buffer.set_filter(buf, "nearest"|"linear" [, mag])   buffer.set_wrap(buf, "clamp"|"repeat"|"mirror" [, t])
lua_buffer_set_filter :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        buf := buffer_get(cast(s64) Lua.luaL_checkinteger(L, 1));
        if buf {
            sampler_set_filter_from_lua(L, *buf.sampler);
            if window_has_active() sampler_apply(buf.texture.gl_handle, buf.sampler);
        }
    }
    return 0;
}

lua_buffer_set_wrap :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        buf := buffer_get(cast(s64) Lua.luaL_checkinteger(L, 1));
        if buf {
            sampler_set_wrap_from_lua(L, *buf.sampler);
            if window_has_active() sampler_apply(buf.texture.gl_handle, buf.sampler);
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
            if window_has_active() buffer_release_texture(buf);
            free(buf);
            g_buffers[handle - 1] = null;
        }
    }
    return 0;
}

// ============================================================
// Frame/lifetime hooks, called from main.jai & window_bindings.jai
// ============================================================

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
    has_ctx := window_has_active();
    images_shutdown();
    if has_ctx {
        Simp.immediate_flush();
        Simp.immediate_set_texture(null);
    }
    for buf: g_buffers if buf {
        if has_ctx Simp.texture_destroy(*buf.texture);
        free(buf);
    }
    array_reset(*g_buffers);
    array_reset(*g_target_stack);

    if has_ctx {
        shaders_free_all();
    } else {
        for entry: g_shaders {
            free(entry.path);
            free(entry);
        }
        array_reset(*g_shaders);
        if g_composite {
            free(g_composite);
            g_composite = null;
        }
        g_active_shader = null;
    }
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

    register_builtin_surface(L);
}

#import "File";
GL :: #import "GL";
