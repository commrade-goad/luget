-- Multiple textures in one Surface shader (and non-colliding texture slots).
--
-- Two separate Surface buffers are bound to u_a and u_b of the shader above.
-- u_b is assigned explicit texture slot 0; u_a is left to auto-assignment, which
-- must skip slot 0 and pick slot 1. If the slots collided, one texture would
-- overwrite the other and the output would lose the red or the blue pattern.
-- The output Surface's own buffer is the canvas the shader composites into.

local Surface = require("surface")

state = state or { frames = 0 }

function init()
    state.win = window.create({
        x = 100, y = 100, w = 520, h = 400,
        title = "multi-texture shader", ewmh_type = "normal", fps = 60,
    })
    state.title = font.load("sans", { size = 22, bold = true })
    state.body  = font.load("sans", { size = 16 })

    -- a: red background with a yellow disc
    state.a = Surface.new({ w = 256, h = 256 })
    state.a:begin_draw(0.8, 0.0, 0.0, 1.0)
        draw.circle(128, 128, 64, 1.0, 0.8, 0.2, 1.0)
    state.a:end_draw()

    -- b: blue background with a cyan vertical bar and green corner
    state.b = Surface.new({ w = 256, h = 256 })
    state.b:begin_draw(0.0, 0.0, 0.8, 1.0)
        draw.rect(112, 0, 32, 256, 0.2, 0.9, 1.0, 1.0)
        draw.rect(0, 0, 64, 64, 0.2, 1.0, 0.3, 1.0)
    state.b:end_draw()

    -- out: the shader samples u_a and u_b, plus the texture it is drawn with
    state.out = Surface.new({ w = 256, h = 256, shader = "shaders/multi_texture.glsl" })
    state.out:set_texture("u_b", state.b, 0) -- explicit slot 0
    state.out:set_texture("u_a", state.a)    -- auto slot (must become 1)
end

function update(dt)
    state.frames = state.frames + 1
    if state.win and state.win:is_key_pressed("escape") then state.win:close() end
    local limit = tonumber(os.getenv("SMOKE_FRAMES") or "")
    if limit and state.frames >= limit then window.quit() end
end

function render()
    local w = state.win
    if not (w and w:is_open()) then return end

    w:begin_drawing(0.07, 0.08, 0.11, 1)
        draw.rect(40, 40, 440, 320, 0.12, 0.14, 0.20, 1)
        draw.text(state.title, "Two Surface textures in one shader", 60, 58, "#e8ecff")
        draw.text(state.body, "u_b -> explicit slot 0", 280, 110, "#9fb8ff")
        draw.text(state.body, "u_a -> auto slot 1", 280, 136, "#ffb0a0")
        draw.text_wrapped(state.body,
            "Red/yellow from Surface A plus blue/cyan/green from Surface B; both arrive in the shader at once.",
            280, 170, 170, "#aab8d8")
        state.out:draw(60, 100)
    w:end_drawing()
end

function shutdown()
    if state.out then state.out:destroy() end
    if state.a then state.a:destroy() end
    if state.b then state.b:destroy() end
    if state.win then state.win:destroy() end
end
