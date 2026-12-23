-- The popup: the wallpaper scene with the widgets on top (awake pill, workspaces, what is playing,
-- volume, brightness). It is a full-screen window per monitor that only exists on screen while it is
-- open: closing it unmaps the windows, and while they are unmapped nothing is drawn, polled or animated.
--
--   popup.start()                  once, from init(): serves org.rikka.Popup on the session bus
--   popup.update(dt)               from update(dt)
--   popup.render()                 from render()
--   popup.on_monitors_changed()    from on_monitors_changed()
--   popup.open() / close() / toggle() / is_open()
--
-- Open it from outside (bind this to a key in your WM):
--   dbus-send --session --type=method_call --dest=org.rikka.Popup /org/rikka/Popup org.rikka.Popup.Toggle
-- Escape, the X in the corner, or the same call again closes it.

local scene = require("scene")
local widgets = require("widgets")

popup_state = popup_state or { views = {}, open = false }
local P = popup_state

local M = {}

local function close_button()
    widgets.glow("close", 40, 40, 64, 64)
    widgets.rect(40, 40, 64, 64, widgets.HIT)
    widgets.text(scene.font(scene.FONT_MONO, 40), "X", 60, 48, widgets.INK)
    widgets.hit("close", 40, 40, 64, 64, { click = function() M.close() end })
end

local function draw_view(view)
    local w = view.win
    local f = widgets.begin(view)
    if not f then return end

    w:begin_drawing(0, 0, 0, 0)
    shader.use(P.vignette)
    draw.shader_rect(0, 0, 1, 1)
    shader.reset()
    scene.draw_back(f)
    scene.draw_front(f)
    close_button()
    widgets.draw{ workspaces = true, tray = true }
    w:end_drawing()
end

function M.render()
    if not P.open then return end
    for _, view in ipairs(P.views) do draw_view(view) end
end

function M.update(dt)
    if ok_systray then systray.update() end
    if not P.open then return end
    for _, view in ipairs(P.views) do
        if view.win:is_key_pressed("escape") then
            if widgets.menu_open() then widgets.close_menu() else M.close() end
            return
        end
    end
    widgets.update(P.views, dt)
end

-- ============================================================
-- Windows
-- ============================================================

local function create_views()
    for _, v in ipairs(P.views) do v.win:destroy() end
    P.views = {}
    for _, m in ipairs(monitor.get_all()) do
        local win = window.create({
            x = m.x, y = m.y, w = m.w, h = m.h,
            title = "popup " .. (m.name or m.id),
            wm_class = { "popup", "Rikka" },
            ewmh_type = "dialog",
            sticky = true,
            state = { "fullscreen", "above", "sticky", "skip_taskbar", "skip_pager" },
            coords = "normalized",
        })
        if win then P.views[#P.views + 1] = { win = win, hits = {} } end
    end
end

function M.is_open() return P.open end

function M.open()
    if P.open then return end
    if M.blocked and M.blocked() then return end
    P.open = true
    widgets.show()
    if #P.views == 0 then
        create_views()
    else
        for _, v in ipairs(P.views) do v.win:show() end
    end
    for _, v in ipairs(P.views) do v.win:raise() end
    if P.views[1] then P.views[1].win:focus() end
    window.request_redraw()
end

function M.close()
    if not P.open then return end
    P.open = false
    widgets.reset()
    for _, v in ipairs(P.views) do v.win:hide() end
    window.request_redraw()
end

function M.toggle()
    if P.open then M.close() else M.open() end
end

function M.on_monitors_changed()
    if #P.views == 0 then return end
    local was_open = P.open
    create_views()
    if not was_open then
        for _, v in ipairs(P.views) do v.win:hide() end
    end
end

function M.start()
    P.vignette = shader.load("shaders/vignette.glsl")

    local ok_systray, systray = pcall(require, "systray")
    if ok_systray then
        systray.start{ on_change = function() if P.open then window.request_redraw() end end }
    end

    local ok_dbus, dbus = pcall(require, "dbus")
    if not ok_dbus then return end
    local bus = dbus.connect("session")
    if not bus then return end
    if not bus:request_name("org.rikka.Popup") then
        bus:close()
        io.stderr:write("popup: org.rikka.Popup is already owned by another process\n")
        return
    end
    local path, iface = "/org/rikka/Popup", "org.rikka.Popup"
    bus:on_method(path, iface, "Toggle", function() M.toggle() end)
    bus:on_method(path, iface, "Open",   function() M.open() end)
    bus:on_method(path, iface, "Close",  function() M.close() end)
    M.bus = bus
end

return M
