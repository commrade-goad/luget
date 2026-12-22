-- xss.lua: X11 idle time through the MIT-SCREEN-SAVER extension (libXss), in pure LuaJIT ffi.
-- It opens a connection of its own, so it never touches the engine's display.
--
--   local xss = require("xss")
--   xss.idle()                       -- seconds since the last keyboard/mouse input (nil if unavailable)
--   xss.reset()                      -- same effect as input activity for the screensaver/DPMS timers
--   xss.suspend(true)                -- ask the server not to blank while this client is connected
--   local w = xss.watch{ after = 300, poll = 1, on_idle = function() end, on_active = function() end }
--   w:stop()
--   function update(dt) xss.update() end    -- drives the watchers, and re-arms window.wake_in()

local ffi = require("ffi")

ffi.cdef[[
typedef struct _XDisplay Display;
typedef struct {
    unsigned long window;
    int state;
    int kind;
    unsigned long til_or_since;
    unsigned long idle;
    unsigned long eventMask;
} XScreenSaverInfo;
Display *XOpenDisplay(const char *name);
int XCloseDisplay(Display *dpy);
unsigned long XDefaultRootWindow(Display *dpy);
int XResetScreenSaver(Display *dpy);
int XFlush(Display *dpy);
int XScreenSaverQueryExtension(Display *dpy, int *event_base, int *error_base);
int XScreenSaverQueryInfo(Display *dpy, unsigned long drawable, XScreenSaverInfo *info);
void XScreenSaverSuspend(Display *dpy, int suspend);
typedef struct { long tv_sec; long tv_nsec; } xss_timespec;
int clock_gettime(int clk, xss_timespec *ts);
]]

local M = {}

local x11, xs
local dpy, root
local info = ffi.new("XScreenSaverInfo[1]")
local ts = ffi.new("xss_timespec[1]")
local has_suspend = false

local function now()
    ffi.C.clock_gettime(1, ts) -- CLOCK_MONOTONIC
    return tonumber(ts[0].tv_sec) + tonumber(ts[0].tv_nsec) * 1e-9
end
M.now = now

local function connect()
    if dpy ~= nil then return dpy ~= false end
    local ok1, a = pcall(ffi.load, "libX11.so.6")
    local ok2, b = pcall(ffi.load, "libXss.so.1")
    if not ok1 or not ok2 then dpy = false; return false end
    x11, xs = a, b
    local d = x11.XOpenDisplay(nil)
    if d == nil then dpy = false; return false end
    local e1, e2 = ffi.new("int[1]"), ffi.new("int[1]")
    if xs.XScreenSaverQueryExtension(d, e1, e2) == 0 then
        x11.XCloseDisplay(d); dpy = false; return false
    end
    dpy = d
    root = x11.XDefaultRootWindow(d)
    has_suspend = (pcall(function() return xs.XScreenSaverSuspend end))  -- missing in old libXss
    return true
end

function M.available() return connect() end

-- Milliseconds since the last input, or nil when there is no X display / no MIT-SCREEN-SAVER.
function M.idle_ms()
    if not connect() then return nil end
    if xs.XScreenSaverQueryInfo(dpy, root, info) == 0 then return nil end
    return tonumber(info[0].idle)
end

function M.idle()
    local ms = M.idle_ms()
    return ms and ms / 1000 or nil
end

function M.reset()
    if not connect() then return false end
    x11.XResetScreenSaver(dpy)
    x11.XFlush(dpy)
    return true
end

-- Suspends/resumes the screensaver for as long as this client stays connected (XScreenSaverSuspend).
-- Returns false when libXss is too old for it; use xss.reset() on a timer then.
function M.suspend(on)
    if not connect() or not has_suspend then return false end
    xs.XScreenSaverSuspend(dpy, on and 1 or 0)
    x11.XFlush(dpy)
    return true
end

function M.close()
    if dpy and dpy ~= false then x11.XCloseDisplay(dpy) end
    dpy = nil
end

-- Watchers ---------------------------------------------------------------------------------------

local watchers = {}
local Watcher = {}
Watcher.__index = Watcher

function Watcher:stop()
    for i, w in ipairs(watchers) do
        if w == self then table.remove(watchers, i) break end
    end
end

-- opts: after (seconds of idleness, default 300), poll (seconds between checks, default 1),
--       on_idle(idle_seconds), on_active(idle_seconds)
function M.watch(opts)
    local w = setmetatable({
        after = opts.after or 300,
        poll = opts.poll or 1,
        on_idle = opts.on_idle,
        on_active = opts.on_active,
        idle_now = false,
        next_check = 0,
    }, Watcher)
    watchers[#watchers + 1] = w
    return w
end

-- Call from update(). Cheap: it only talks to X when a watcher is due, and it asks the engine
-- to wake up at the next due time, so an idle engine still sleeps in between.
function M.update()
    if #watchers == 0 then return end
    local t = now()
    local soonest = math.huge
    for _, w in ipairs(watchers) do
        if t >= w.next_check then
            local idle = M.idle()
            if idle then
                local is_idle = idle >= w.after
                if is_idle and not w.idle_now and w.on_idle then w.on_idle(idle) end
                if not is_idle and w.idle_now and w.on_active then w.on_active(idle) end
                w.idle_now = is_idle
                -- No point checking sooner than the moment idleness could first reach `after`.
                local wait = w.poll
                if not is_idle then wait = math.min(w.poll, math.max(w.after - idle, 0.05)) end
                w.next_check = t + math.max(wait, 0.05)
            else
                w.next_check = t + 5
            end
        end
        soonest = math.min(soonest, w.next_check)
    end
    if soonest < math.huge and window and window.wake_in then
        window.wake_in(math.max(soonest - now(), 0.02))
    end
end

return M
