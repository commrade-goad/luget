local dbus = require("dbus")

local M = {}
local opts = {}

local bus
local inhibitors = {}   -- cookie -> record
local next_cookie = 1
local opts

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
    idle.set_inhibit(now_active)
    if opts and opts.on_change then opts.on_change(now_active, M.list()) end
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
            return "u", 0  -- Wayland only tells us when a timeout passes, not how long it has been
        end)
        b:on_method(path, IFACE, "GetActiveTime", function() return "u", 0 end)
        b:on_method(path, IFACE, "SimulateUserActivity", function() end)  -- no Wayland request for it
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
    idle.set_inhibit(false)
end

-- Call from update(). Pumps the bus. The inhibitor sits on the script's windows, so one has to be shown.
function M.update()
    if not bus then return end
    local ok, err = bus:poll()
    if ok == nil then
        io.stderr:write("idle_inhibit: bus ", tostring(err), "\n")
        M.stop()
        return
    end
    if not bus.watched and window and window.wake_in then window.wake_in(opts.poll) end -- no loop.watch_fd
end

return M
