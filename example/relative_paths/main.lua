-- Relative require and relative shader paths.
--
-- Startup records the script's directory; `require("helper")` and `shader.load("tint.glsl")`
-- look for files next to the script first, without changing the engine's working directory.
-- Run it from anywhere, for example:
--     cd /tmp && /path/to/animation-engine/antest /path/to/animation-engine/example/relative_paths/main.lua
--     cd /path/to/animation-engine && ./antest example/relative_paths/main.lua
--
-- Escape quits; SMOKE_FRAMES=N auto-exits after N frames.

local Surface = require("surface")
local helper = require("helper")

state = state or { frames = 0 }

function init()
    state.win = window.create({
        x = 100, y = 100, w = 600, h = 400,
        title = "relative paths", ewmh_type = "normal", fps = 60,
    })
    state.title = font.load("sans", { size = 22, bold = true })
    state.body  = font.load("sans", { size = 16 })

    -- "tint.glsl" lives beside main.lua, not in the caller's working directory.
    state.card = Surface.new({ w = 320, h = 190, shader = "tint.glsl" })
    state.card:set("u_tint", 0.55, 0.85, 1.0)
    state.card:begin_draw(0.12, 0.14, 0.22, 1)
        draw.rect(16, 16, 288, 158, 0.18, 0.22, 0.34, 1)
        draw.circle(78, 95, 42, 0.95, 0.50, 0.30, 1)
        draw.rect(140, 44, 130, 22, 0.30, 0.60, 1.00, 0.9)
        draw.rect(140, 84, 100, 14, 0.40, 0.50, 0.80, 0.8)
        draw.rect(140, 114, 120, 14, 0.35, 0.40, 0.70, 0.8)
    state.card:end_draw()

    print("helper: " .. helper.value)
    print("shader: tint.glsl loaded relative to script directory")
end

function update(dt)
    state.frames = state.frames + 1
    if state.win and state.win:is_key_pressed("escape") then window.quit() end
    local limit = tonumber(os.getenv("SMOKE_FRAMES") or "")
    if limit and state.frames >= limit then window.quit() end
end

function render()
    local w = state.win
    if not (w and w:is_open()) then return end

    local sw, sh = w:get_size()
    w:begin_drawing(0.07, 0.08, 0.11, 1)
        draw.rect(24, 24, sw - 48, sh - 48, 0.12, 0.14, 0.20, 1)
        draw.text(state.title, "Paths resolve from the script directory", 40, 38, "#e8ecff")
        draw.text_wrapped(state.body, helper.value, 40, 78, sw - 80, "#c8d3ec")
        state.card:draw(48, 130, 320, 190)
        draw.text_wrapped(state.body,
            "The surface above uses tint.glsl from this directory. Its shapes stay in pixel coordinates; only the window placement uses pixels here.",
            400, 150, 160, "#aab8d8")
        draw.text(state.body, "ESC quits", 40, 350, "#6f82a8")
    w:end_drawing()
end

function shutdown()
    if state.card then state.card:destroy() end
    if state.win then state.win:destroy() end
end
