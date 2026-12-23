-- idle_inhibit.lua: serves org.freedesktop.ScreenSaver on the session bus (what browsers, mpv, video
-- players call to keep the screen awake) and keeps the X screensaver / DPMS timers from firing
-- while anyone holds an inhibitor. Built on dbus.lua and xss.lua.
--
--   local inhibit = require("idle_inhibit")
--   inhibit.start{ poll = 0.25, keepalive = 30, on_change = function(active, list) end }
--   function update(dt) inhibit.update() end
--
--   inhibit.active()        -- true while any inhibitor is held
--   inhibit.list()          -- { { cookie, app, reason, sender, since }, ... }
--   local h = inhibit.hold("my widget", "playing")   -- an inhibitor of our own
--   h:release()
--
-- Inhibitors owned by a client that exits or crashes are dropped when its bus name disappears.

local dbus = require("dbus")
local xss = require("xss")

local M = {}

local bus
local inhibitors = {}   -- cookie -> record
local next_cookie = 1
local opts
local next_keepalive = 0
local last_active = false

local function active() return next(inhibitors) ~= nil end
M.active = active

function M.list()
    local out = {}
    for cookie, r in pairs(inhibitors) do
        out[#out + 1] = { cookie = cookie, app = r.app, reason = r.reason, sender = r.sender, since = r.since }
    end
    table.sort(out, function(a, b) return a.cookie < b.cookie end)
    return out
end

local function changed()
    local now_active = active()
    xss.suspend(now_active)
    if now_active then next_keepalive = 0 end   -- reset the timers right away
    last_active = now_active
    if opts.on_change then opts.on_change(now_active, M.list()) end
    if window and window.request_redraw then window.request_redraw() end
end

local function add(app, reason, sender)
    local cookie = next_cookie
    next_cookie = next_cookie + 1
    inhibitors[cookie] = { app = app, reason = reason, sender = sender, since = os.time() }
    changed()
    return cookie
end

local function remove(cookie)
    if inhibitors[cookie] then
        inhibitors[cookie] = nil
        changed()
        return true
    end
    return false
end

-- An inhibitor held by this script itself.
function M.hold(app, reason)
    local cookie = add(app or "luajit", reason or "", "local")
    return { cookie = cookie, release = function() remove(cookie) end }
end

local PATHS = { "/org/freedesktop/ScreenSaver", "/ScreenSaver" }  -- KDE/Firefox style and GNOME style
local IFACE = "org.freedesktop.ScreenSaver"

function M.start(o)
    opts = o or {}
    opts.poll = opts.poll or 0.25
    opts.keepalive = opts.keepalive or 30
    if bus then return true end

    local b, err = dbus.connect("session")
    if not b then return false, err end
    local owned, why = b:request_name(IFACE)
    if not owned then
        b:close()
        return false, "org.freedesktop.ScreenSaver is already owned by another service (" .. tostring(why) .. ")"
    end
    bus = b

    for _, path in ipairs(PATHS) do
        b:on_method(path, IFACE, "Inhibit", function(args, info)
            return "u", add(args[1] or "?", args[2] or "", info.sender)
        end)
        b:on_method(path, IFACE, "UnInhibit", function(args)
            remove(args[1])
        end)
        b:on_method(path, IFACE, "GetActive", function() return "b", false end)  -- we never show a saver of our own
        b:on_method(path, IFACE, "GetSessionIdleTime", function()
            return "u", math.floor((xss.idle() or 0))
        end)
        b:on_method(path, IFACE, "GetActiveTime", function() return "u", 0 end)
        b:on_method(path, IFACE, "SimulateUserActivity", function() xss.reset() end)
        b:on_method(path, IFACE, "Lock", function() if opts.on_lock then opts.on_lock() end end)
        b:on_method(path, IFACE, "SetActive", function(args)
            if args[1] and opts.on_lock then opts.on_lock() end
            return "b", args[1] and opts.on_lock ~= nil or false
        end)
    end

    -- A client that exits without calling UnInhibit loses its bus name: drop what it held.
    b:subscribe({ interface = "org.freedesktop.DBus", member = "NameOwnerChanged" }, function(info)
        local name, new_owner = info.args[1], info.args[3]
        if new_owner == "" then
            local dropped = false
            for cookie, r in pairs(inhibitors) do
                if r.sender == name then inhibitors[cookie] = nil; dropped = true end
            end
            if dropped then changed() end
        end
    end)
    return true
end

function M.stop()
    if bus then bus:close(); bus = nil end
    inhibitors = {}
    xss.suspend(false)
end

-- Call from update(). Pumps the bus, keeps the screensaver quiet while inhibited, and re-arms the wake-up.
function M.update()
    if not bus then return end
    local ok, err = bus:poll()
    if ok == nil then
        io.stderr:write("idle_inhibit: bus ", tostring(err), "\n")
        M.stop()
        return
    end
    local wait
    if active() then
        local t = xss.now()
        if t >= next_keepalive then
            xss.reset()    -- also covers servers where XScreenSaverSuspend is missing
            next_keepalive = t + opts.keepalive
        end
        wait = math.max(next_keepalive - t, 0.05)   -- the only timer needed: the next keepalive
    end
    if not bus.watched then wait = opts.poll end     -- no loop.watch_fd: poll the bus
    if wait and window and window.wake_in then window.wake_in(wait) end
end

return M
