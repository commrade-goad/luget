-- Wallpaper-style windows: desktop type is sticky on all workspaces by default.
local windows = {
    window.create{ w = 300, h = 200, ewmh_type = "desktop", title = "ew-desk" },
    window.create{ w = 200, h = 100, ewmh_type = "dock", title = "ew-dock" },
    window.create{ w = 200, h = 100, sticky = true, state = { "above", "sticky" }, title = "ew-sticky" },
    window.create{ w = 200, h = 100, desktop = 2, title = "ew-ws2" },
}

function render()
    for _, w in ipairs(windows) do
        w:begin_drawing(0.1, 0.1, 0.1, 1)
        w:end_drawing()
    end
end
