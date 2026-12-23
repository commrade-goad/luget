-- The scene the wallpaper, the popup and the lock screen share: the picture, the shadow behind its
-- subject, and the clock, date and battery between the two. Draws into a normalized-coordinates window.
local battery = require("battery")

local M = {}

M.WALL_W, M.WALL_H = 1920, 1080
M.SHADOW_RADIUS = 16         -- screen pixels, as in luawall's blur.glsl
M.FONT_MONO  = "New Heterodox Mono Plus"
M.FONT_SERIF = "Noto Serif"
M.INK, M.SOFT, M.FAINT, M.TRACK = "#262626", "#3a3a3a", "#9a9a9a", "#26262622"

local fonts = {}

function M.font(name, size)
    size = math.max(8, math.floor(size + 0.5))
    local key = name .. ":" .. size
    local f = fonts[key]
    if not f then
        f = font.load(name, { size = size })
        fonts[key] = f
    end
    return f
end

function M.load()
    M.picture = image.load("wall-no-bg.png")
    M.shadow = shader.load("shaders/shadow.glsl")
end

-- Layout of the 1920x1080 picture in window `w`, scaled to cover it (centered, overflow cropped).
-- X(1792) and Y(88) are where that point of the picture lands, as fractions of the window; s is the scale
-- in screen pixels per picture pixel; sw and sh are the window size in pixels.
function M.frame(w)
    local sw, sh = w:get_size()
    if sw <= 0 or sh <= 0 then return nil end
    local s = math.max(sw / M.WALL_W, sh / M.WALL_H)
    local pw, ph = M.WALL_W * s / sw, M.WALL_H * s / sh
    local px, py = (1 - pw) / 2, (1 - ph) / 2
    return {
        sw = sw, sh = sh, s = s, px = px, py = py, pw = pw, ph = ph,
        X = function(x) return px + x * s / sw end,
        Y = function(y) return py + y * s / sh end,
    }
end

local function battery_text()
    local b = battery.read()
    if not b or not b.percent then return nil end   -- a desktop has none
    local label = b.status == "Charging" and "Charging " or "Battery "
    return label .. math.floor(b.percent + 0.5) .. "%"
end

function M.draw_back(f)
    shader.use(M.shadow)
    shader.set_texture(M.shadow, "tex", M.picture, 0)
    shader.set_float(M.shadow, "radius_px", M.SHADOW_RADIUS)
    draw.shader_rect(f.px, f.py, f.pw, f.ph)
    shader.reset()

    draw.text(M.font(M.FONT_MONO, 300 * f.s), os.date("%H:%M"), f.X(1792), f.Y(88), M.INK, { align = "right" })
    draw.text(M.font(M.FONT_SERIF, 54 * f.s), os.date("%A, %d %B"), f.X(1792), f.Y(410), M.SOFT, { align = "right" })
    local bat = battery_text()
    if bat then
        draw.text(M.font(M.FONT_MONO, 24 * f.s), bat, f.X(1792), f.Y(488), M.SOFT, { align = "right" })
    end
end

function M.draw_front(f)
    draw.image(M.picture, f.px, f.py, f.pw, f.ph)
end

return M
