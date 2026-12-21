-- Normalized drawing coordinates (0..1 across the live window) and fixed-size windows.
--
-- The main window uses coords = "normalized" and keeps the default resizable = true.
-- Every coordinate is resolved against the window size at draw time, so resizing it
-- reflows the whole scene automatically -- no resize callback or get_size math needed.
--   * x / y / w / h scale by width / height.
--   * circle radius and line thickness scale by min(width, height), so they stay round.
--   * text x / y scale with the window, but fonts keep the pixel size they were loaded at.
--   * Surfaces keep their own pixel buffer; only their placement rect is normalized.
--
-- The small window sets resizable = false: WM_NORMAL_HINTS pins min and max size to
-- 320x200, so the window manager will not let the user resize it.

local Surface = require("surface")

state = state or { t = 0, frames = 0 }

function init()
    state.title = font.load("sans", { size = 24, bold = true })
    state.body  = font.load("sans", { size = 16 })
    state.badge = font.load("sans", { size = 20, bold = true })

    local m = monitor.get_primary()
    state.main = window.create({
        x = m.x + 80, y = m.y + 60,
        w = 820, h = 500,
        title = "normalized (drag to resize)",
        ewmh_type = "normal",
        coords = "normalized",
        fps = 60,
    })
    state.fixed = window.create({
        x = m.x + 930, y = m.y + 60,
        w = 320, h = 200,
        title = "fixed size (resizable = false)",
        ewmh_type = "utility",
        resizable = false,
        coords = "normalized",
    })

    -- Padded pixel-sized surface with the glow shader (same pattern as smoke.lua).
    state.glow = Surface.new({ w = 300, h = 180, shader = "shaders/glow.glsl" })
end

function on_reload()
    print("reloaded")
end

function update(dt)
    state.t = state.t + dt
    state.frames = state.frames + 1

    if state.main and state.main:is_key_pressed("escape") then window.quit() end
    if state.fixed and state.fixed:is_key_pressed("escape") then window.quit() end

    local limit = tonumber(os.getenv("SMOKE_FRAMES") or "")
    if limit and state.frames >= limit then window.quit() end
end

function render()
    local t = state.t

    if state.main and state.main:is_open() then
        local w = state.main
        local sw, sh = w:get_size()
        local mx, my = w:get_mouse_pos_norm()

        w:begin_drawing(0.06, 0.07, 0.10, 1)

        -- Everything below is in 0..1 window space.
        draw.rect(0.03, 0.04, 0.94, 0.92, 0.10, 0.11, 0.16, 1)

        -- Header bar.
        draw.rect(0.03, 0.04, 0.94, 0.13, 0.15, 0.18, 0.28, 1)
        draw.text(state.title, "normalized coordinates", 0.06, 0.085, "#e8ecff")
        draw.text(state.body,
            string.format("%dx%d  coords=%s  resizable=%s", sw, sh,
                w:get_coords(), tostring(w:is_resizable())),
            0.97, 0.11, "#8fa3cc", { align = "right" })

        -- Sidebar with a hover highlight driven by normalized mouse coordinates.
        draw.rect(0.03, 0.20, 0.22, 0.73, 0.12, 0.14, 0.20, 1)
        local hot = mx >= 0.03 and mx <= 0.25 and my >= 0.20 and my <= 0.93
        draw.rect(0.06, 0.24, 0.16, 0.07, hot and 0.28 or 0.18, 0.45, 0.9, 0.9)
        draw.text(state.body, "mouse", 0.08, 0.255, "#eef3ff")
        draw.text(state.body, string.format("%.3f, %.3f", mx, my), 0.06, 0.34, "#aab8d8")
        for i = 1, 4 do
            draw.rect(0.06, 0.42 + (i - 1) * 0.11, 0.16, 0.015, 0.30, 0.36, 0.50, 0.7)
        end

        -- Three columns computed by splitting the normalized content width.
        local bx, by, bw = 0.28, 0.20, 0.69
        local gap = 0.025
        local cw = (bw - gap * 2) / 3
        for i = 1, 3 do
            local x = bx + (i - 1) * (cw + gap)
            local pulse = 0.5 + 0.5 * math.sin(t * 2 + i)

            draw.rect(x, by, cw, 0.30, 0.14, 0.16 + 0.03 * pulse, 0.24, 1)
            -- Radius uses min(width, height), so this stays a circle at any aspect ratio.
            draw.circle(x + cw * 0.5, by + 0.10, 0.045 + 0.01 * pulse,
                0.35, 0.65, 1.0, 0.95)
            draw.line(x + 0.03, by + 0.22, x + cw - 0.03, by + 0.22,
                0.005, 0.45, 0.55, 0.8, 1)
            draw.text(state.body, "card " .. i, x + 0.025, by + 0.24, "#dbe4ff")
        end

        -- Fixed-pixel Surface placed with normalized coordinates: its placement scales
        -- with the window while its 300x180 buffer and glow radius stay in pixels.
        local pulse = 0.5 + 0.5 * math.sin(t * 3)
        state.glow:set("radius_px", 24.0)
        state.glow:set("u_hover", pulse)
        state.glow:begin_draw(0, 0, 0, 0)
            draw.rect(20, 20, 260, 140, 0.16, 0.20, 0.30, 1)
            draw.circle(85, 90, 30 + 6 * pulse, 0.95, 0.55, 0.35, 1)
            draw.text(state.badge, "Surface", 140, 74, "#ffffff")
        state.glow:end_draw()
        state.glow:draw(0.65, 0.58, 0.28, 0.27)

        -- Normalized mouse location maps directly onto draw calls.
        draw.circle(mx, my, 0.015, 1, 1, 1, 0.25)

        w:end_drawing()
    end

    if state.fixed and state.fixed:is_open() then
        local f = state.fixed
        local fw, fh = f:get_size()
        f:begin_drawing(0.09, 0.10, 0.14, 1)
            draw.rect(0.08, 0.10, 0.84, 0.80, 0.14, 0.17, 0.25, 1)
            draw.circle(0.5, 0.44, 0.18, 0.95, 0.65, 0.30, 0.95)
            draw.text(state.badge, "fixed " .. fw .. "x" .. fh,
                0.5, 0.70, "#e8ecff", { align = "center" })
            draw.text(state.body, "resizable = false",
                0.5, 0.82, "#9fb0d0", { align = "center" })
        f:end_drawing()
    end
end

function shutdown()
    if state.glow then state.glow:destroy() end
    if state.fixed then state.fixed:destroy() end
    if state.main then state.main:destroy() end
end
