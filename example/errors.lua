-- Outlines, and the error banner.
--   ERR=render  -> render() fails after a second
--   ERR=update  -> update() fails
--   (errors_syntax.lua: a syntax error before any window exists)
local mode = os.getenv("ERR")

local t = 0
function init()
    win = window.create({ w = 640, h = 360, title = "errors", ewmh_type = "normal", fps = 30 })
    window.animate(true)
end

function update(dt)
    t = t + dt
    if mode == "update" and t > 0.5 then error("update blew up at t=" .. t) end
end

function render()
    win:begin_drawing(0.12, 0.13, 0.16, 1)
    draw.rect_outline(20, 20, 200, 120, 1, "#ffffff")
    draw.rect_outline(240, 20, 200, 120, 6, 1, 0.6, 0.2, 1)
    draw.rect_outline(460, 20, 160, 120, 100, 0.3, 0.8, 1, 1)   -- thicker than half: clamped
    draw.circle_outline(120, 240, 70, 1, "#ffffff")
    draw.circle_outline(340, 240, 70, 10, 0.4, 1, 0.5, 1)
    draw.circle_outline(540, 240, 70, 4, 1, 1, 1, 0.4, 12)
    if mode == "render" and t > 0.5 then error("render blew up: nil value 'x'") end
    win:end_drawing()
end
