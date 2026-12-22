-- Battery, brightness and the active media player in one window (needs example/lib).
-- Scroll over the window to change the backlight.
local battery, brightness, mpris = require("battery"), require("brightness"), require("mpris")
local f

function init()
    f = font.load("sans", { size = 16 })
    win = window.create({ w = 460, h = 150, title = "system", ewmh_type = "normal" })
    battery.start{ on_change = function() end }
    mpris.start{}
end

function update(dt)
    battery.update()
    mpris.update()
end

function on_scroll(w, dx, dy)
    if dy ~= 0 then brightness.adjust(dy > 0 and -5 or 5); window.request_redraw() end
end

local function hm(s) return s and ("%dh%02dm"):format(math.floor(s / 3600), math.floor((s % 3600) / 60)) or "?" end

function render()
    win:begin_drawing(0.1, 0.11, 0.14, 1)
    local b = battery.read()
    draw.text(f, b and ("battery %d%%  %s  %s"):format(b.percent or 0, b.status, hm(b.time_remaining)) or "no battery", 16, 16, "#ffffff")
    local pct = brightness.get()
    draw.text(f, pct and ("backlight %d%%"):format(pct) or "no backlight", 16, 48, "#ffffff")
    local p = mpris.active()
    draw.text(f, p and (p.identity .. ": " .. (p.metadata.artist or "") .. " - " .. (p.metadata.title or "") .. "  [" .. p.status .. "]") or "no player", 16, 80, "#9fe0b0")
    win:end_drawing()
end
