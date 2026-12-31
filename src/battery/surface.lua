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

function Surface:set_filter(min_mode, mag_mode)
    if self.buf then buffer.set_filter(self.buf, min_mode, mag_mode) end
    return self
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
