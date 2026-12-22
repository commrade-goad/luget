-- Wallpaper-style windows: desktop type is sticky on all workspaces by default.
local w = window.create{ w = 300, h = 200, ewmh_type = "desktop", title = "ew-desk" }
local d = window.create{ w = 200, h = 100, ewmh_type = "dock", title = "ew-dock" }
local s = window.create{ w = 200, h = 100, sticky = true, state = { "above", "sticky" }, title = "ew-sticky" }
local n = window.create{ w = 200, h = 100, desktop = 2, title = "ew-ws2" }
function render() draw.clear(0.1,0.1,0.1,1) end
