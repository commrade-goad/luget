-- logind.lua: org.freedesktop.login1 on the system bus (needs dbus.lua).
--
--   local logind = require("logind")
--   logind.start{ on_sleep = function() lock() end, on_resume = function() end,
--                 on_lock = function() end, on_unlock = function() end }
--   function update(dt) logind.update() end
--
-- on_sleep fires on PrepareForSleep(true) (lock before suspend), on_resume on PrepareForSleep(false);
-- Lock / Unlock are the signals `loginctl lock-session` sends. logind.inhibit_sleep() takes a "delay"
-- inhibitor so the lock screen can finish drawing before the machine suspends; release() lets it go.
local dbus = require("dbus")
local ffi = require("ffi")
ffi.cdef("int close(int fd);")

local M = {}
local bus

function M.start(o)
    if bus then return true end
    local b, err = dbus.connect("system")
    if not b then return false, err end
    bus = b
    b:subscribe({ interface = "org.freedesktop.login1.Manager", member = "PrepareForSleep" }, function(info)
        if info.args[1] then if o.on_sleep then o.on_sleep() end
        else if o.on_resume then o.on_resume() end end
    end)
    local function session_signal(member, fn)
        if fn then b:subscribe({ interface = "org.freedesktop.login1.Session", member = member }, function() fn() end) end
    end
    session_signal("Lock", o.on_lock)
    session_signal("Unlock", o.on_unlock)
    return true
end

-- Takes a logind inhibitor lock. what: "sleep", "idle", "shutdown", ... ; mode: "delay" | "block".
function M.inhibit(what, who, why, mode)
    if not bus then return nil, "logind.start() first" end
    local ok, r = bus:call("org.freedesktop.login1", "/org/freedesktop/login1", "org.freedesktop.login1.Manager",
        "Inhibit", "ssss", { what, who or "luajit", why or "", mode or "delay" })
    if not ok then return nil, r end
    local fd = r[1]
    return { fd = fd, release = function(self) if self.fd then ffi.C.close(self.fd); self.fd = nil end end }
end

function M.inhibit_sleep(who, why) return M.inhibit("sleep", who, why, "delay") end

function M.update()
    if not bus then return end
    if bus:poll() == nil then bus:close(); bus = nil; return end
    if not bus.watched and window and window.wake_in then window.wake_in(0.5) end
end

function M.stop() if bus then bus:close(); bus = nil end end

return M
