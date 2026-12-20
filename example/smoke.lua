-- No surface.lua file needed on disk; loaded from built-in package.preload["surface"]
local Surface = require("surface")

local PAD = 42
local CARD_W, CARD_H = 400, 200

state = state or { t = 0, frames = 0 }

local blur_h = shader.load("shaders/blur_h.glsl")
local blur_v = shader.load("shaders/blur_v.glsl")

function init()
    local monitors = monitor.get_all()
    for i, m in ipairs(monitors) do
        print(string.format("monitor[%d]: %s %dx%d+%d+%d primary=%s",
            i, m.name, m.w, m.h, m.x, m.y, tostring(m.primary)))
    end

    local m = monitor.get_primary()
    state.main = window.create({
        x = m.x + 80,
        y = m.y + 80,
        w = 800,
        h = 500,
        title = "animation-engine-main",
        ewmh_type = "normal",
        fps = 60,
    })

    state.popup = window.create({
        x = m.x + 920,
        y = m.y + 80,
        w = 320,
        h = 200,
        title = "animation-engine-popup",
        ewmh_type = "utility",
    })

    state.card = Surface.new({
        w = CARD_W + PAD * 2,
        h = CARD_H + PAD * 2,
        shader = "shaders/glow.glsl",
    })
    state.tmp = Surface.new({ w = state.card.w, h = state.card.h })
end

function on_reload()
    print("reloaded; main open:", state.main and state.main:is_open())
end

function update(dt)
    state.t = state.t + dt
    state.frames = state.frames + 1

    if state.popup and state.popup:is_open() and state.popup:is_key_pressed("escape") then
        state.popup:close()
    end
    if state.popup and state.popup:should_close() then
        state.popup:destroy()
        state.popup = nil
    end

    if state.main and state.main:is_key_pressed("escape") then
        state.main:close()
    end

    local limit = tonumber(os.getenv("SMOKE_FRAMES") or "")
    if limit and state.frames >= limit then
        window.quit()
    end
end

function render()
    if state.main and state.main:is_open() then
        state.main:begin_drawing(0.08, 0.08, 0.10, 1.0)

        local mx, my = state.main:get_mouse_pos()
        local ox, oy = 100, 100
        local hovered = mx >= ox and mx <= ox + CARD_W and my >= oy and my <= oy + CARD_H

        local card = state.card
        card:set("radius_px", 30.0)
        card:set("u_hover", hovered and 1.0 or 0.0)

        card:begin_draw(0, 0, 0, 0)
            draw.rect(PAD, PAD, CARD_W, CARD_H, 0.14, 0.14, 0.17, 1.0)
            draw.circle(PAD + 60, PAD + 60, 22, 0.95, 0.45, 0.35, 1.0)
            draw.line(PAD + 110, PAD + 60, PAD + 360, PAD + 60, 4, 0.9, 0.9, 0.95, 1.0)
            draw.rect(PAD + 110, PAD + 100, 180, 14, 0.30, 0.55, 1.0, 0.5)
        card:end_draw()

        card:draw(ox - PAD, oy - PAD)

        card:draw_to(state.tmp, blur_h)
        state.tmp:draw(60 - PAD, 330 - PAD, card.w * 0.5, card.h * 0.5, blur_v)

        local wob = math.sin(state.t * 2) * 20
        draw.circle(620 + wob, 150, 36, 0.3, 0.9, 0.5, 0.9)
        draw.line(520, 300, 740, 360, 6, 1, 1, 1, 1)
        draw.rect(520, 380, 220, 60, 0.9, 0.7, 0.2, 0.6)

        state.main:end_drawing()
    end

    if state.popup and state.popup:is_open() then
        state.popup:begin_drawing(0.11, 0.12, 0.16, 0.92)
            local px, py = state.popup:get_mouse_pos()
            draw.circle(px, py, 16, 0.95, 0.5, 0.3, 1.0)
            draw.rect(20, 20, 280, 30, 0.22, 0.28, 0.42, 0.9)
        state.popup:end_drawing()
    end
end

function shutdown()
    if state.card then state.card:destroy() end
    if state.tmp then state.tmp:destroy() end
    if state.popup then state.popup:destroy() end
    if state.main then state.main:destroy() end
end