-- A top bar on every monitor. Edit and save while it runs to see it reload.

local HEIGHT = 30
local sans = font.load("sans", { size = 14 })

bars = bars or {}

local function add_missing_bars()
    for _, m in ipairs(monitor.get_all()) do
        if not (bars[m.name] and bars[m.name]:is_open()) then
            bars[m.name] = window.create({
                monitor = m.name,
                anchor = { "top", "left", "right" },
                h = HEIGHT,
                exclusive = true,
                keyboard = "none",
                namespace = "luget-bar",
            })
        end
    end
end

init = add_missing_bars
on_monitors_changed = add_missing_bars

local last = ""

function update()
    local now = os.date("%a %d %b  %H:%M:%S")
    if now ~= last then
        last = now
        window.request_redraw()
    end
    window.wake_in(0.5)
end

function render()
    for name, bar in pairs(bars) do
        if bar:is_open() then
            local w = bar:get_size()
            bar:begin_drawing(0.08, 0.08, 0.1, 1)
            draw.text(sans, name, 10, 6, 0.85, 0.85, 0.9, 1)
            local tw = font.measure(sans, last)
            draw.text(sans, last, w - tw - 10, 6, 1, 1, 1, 1)
            bar:end_drawing()
        end
    end
end
