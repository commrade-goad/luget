-- brightness.lua: backlight and keyboard backlight, read from sysfs and written without root.
--
--   local brightness = require("brightness")
--   brightness.get()                      -- percent, raw, max   (first backlight)
--   brightness.set(40)                    -- percent; returns true, "logind" | "sysfs" | "brightnessctl"
--   brightness.set(30, { device = "intel_backlight" })
--   brightness.adjust(-5)                 -- relative, clamped to 1..100 so the screen never goes black
--   brightness.devices()                  -- { { class, name, kind, value, max, percent, power, path }, ... }
--   brightness.keyboard()                 -- keyboard backlight devices (leds/*kbd_backlight)
--   brightness.set(50, { device = "tpacpi::kbd_backlight", class = "leds" })
--   brightness.ddc_get(function(percent, max) end)       -- external monitors (ddcutil, slow: async)
--   brightness.ddc_set(60, { display = 1 }, function(ok) end)
--
-- Writing tries, in order: org.freedesktop.login1.Session.SetBrightness on the system bus (works for the
-- active session under systemd-logind and elogind), a direct sysfs write (needs a udev rule or root),
-- then `brightnessctl`. Change the order with opts.methods = { "sysfs", "logind" }.

local sysfs = require("sysfs")

local M = {}
M.root = "/sys/class"        -- tests point this at a fake tree

local RANK = { raw = 1, platform = 2, firmware = 3 }
local sysbus   -- system bus connection for logind, created on first use

local function read_device(class, name)
    local path = M.root .. "/" .. class .. "/" .. name
    local value, max = sysfs.read_num(path .. "/brightness"), sysfs.read_num(path .. "/max_brightness")
    if not value or not max or max <= 0 then return nil end
    return {
        class = class, name = name, path = path, value = value, max = max,
        percent = value * 100 / max,
        kind = class == "backlight" and "display" or "keyboard",
        type = sysfs.read(path .. "/type"),
        power = sysfs.read_num(path .. "/bl_power"),   -- 0 = on, 4 = off
    }
end

function M.devices()
    local out = {}
    for _, name in ipairs(sysfs.list(M.root .. "/backlight")) do
        local d = read_device("backlight", name)
        if d then out[#out + 1] = d end
    end
    table.sort(out, function(a, b)
        local ra, rb = RANK[a.type or ""] or 9, RANK[b.type or ""] or 9
        if ra ~= rb then return ra < rb end
        return a.name < b.name
    end)
    return out
end

function M.keyboard()
    local out = {}
    for _, name in ipairs(sysfs.list(M.root .. "/leds")) do
        if name:find("kbd_backlight", 1, true) then
            local d = read_device("leds", name)
            if d then out[#out + 1] = d end
        end
    end
    return out
end

local function find(opts)
    opts = opts or {}
    local class = opts.class or "backlight"
    if opts.device then return read_device(class, opts.device) end
    if class == "leds" then return M.keyboard()[1] end
    return M.devices()[1]
end

-- percent, raw, max (nil when there is no backlight)
function M.get(opts)
    local d = find(opts)
    if not d then return nil end
    return d.percent, d.value, d.max
end

local function via_logind(d, raw)
    local dbus = require("dbus")
    if not sysbus or not sysbus:connected() then
        local b, err = dbus.connect("system")
        if not b then return false, err end
        sysbus = b
    end
    local ok, r = sysbus:call("org.freedesktop.login1", "/org/freedesktop/login1/session/auto",
        "org.freedesktop.login1.Session", "SetBrightness", "ssu", { d.class, d.name, raw }, 500)
    if not ok then return false, r end
    return true
end

local function via_sysfs(d, raw) return sysfs.write(d.path .. "/brightness", raw) end

local function via_brightnessctl(d, raw)
    -- Fire and forget through the engine's job runner when there is one; otherwise block briefly.
    local cmd = { "brightnessctl", "-q", "-d", d.name, "-c", d.class, "set", tostring(raw) }
    if proc and proc.exec then proc.exec(cmd, { timeout = 3, queue = "brightness" }, function() end) return true end
    local ok = os.execute(table.concat(cmd, " ") .. " >/dev/null 2>&1")
    return ok == 0 or ok == true, "brightnessctl failed"
end

local WRITERS = { logind = via_logind, sysfs = via_sysfs, brightnessctl = via_brightnessctl }

-- value: percent 0..100, or { raw = n }. Returns true, method | false, error text.
function M.set(value, opts)
    opts = opts or {}
    local d = find(opts)
    if not d then return false, "no such device" end
    local raw
    if type(value) == "table" then raw = value.raw
    else
        local min = opts.min or 1   -- percent; a fully black screen is rarely what a slider means
        local pct = math.max(min, math.min(100, value))
        raw = math.floor(pct * d.max / 100 + 0.5)
    end
    raw = math.max(0, math.min(d.max, math.floor(raw)))
    local errs = {}
    for _, m in ipairs(opts.methods or { "logind", "sysfs", "brightnessctl" }) do
        local ok, err = WRITERS[m](d, raw)
        if ok then return true, m end
        errs[#errs + 1] = m .. ": " .. tostring(err)
    end
    return false, table.concat(errs, "; ")
end

function M.adjust(delta, opts)
    local pct = M.get(opts)
    if not pct then return false, "no such device" end
    return M.set(pct + delta, opts)
end

-- External monitors over DDC/CI (VCP feature 0x10). ddcutil takes seconds, so these run as jobs and
-- call back later: ddc_get(cb(percent, max)), ddc_set(percent, { display = n }, cb(ok)).
local function ddc_args(opts, ...)
    local a = { "ddcutil" }
    if opts and opts.display then a[#a + 1] = "--display"; a[#a + 1] = tostring(opts.display) end
    for _, v in ipairs({ ... }) do a[#a + 1] = v end
    return a
end

function M.ddc_get(opts, cb)
    if type(opts) == "function" then opts, cb = nil, opts end
    proc.exec(ddc_args(opts, "getvcp", "10", "--brief"), { timeout = 15, queue = "ddc" }, function(out, code)
        local cur, max = (out or ""):match("VCP%s+10%s+C%s+(%d+)%s+(%d+)")
        if code == 0 and cur then cb(tonumber(cur) * 100 / tonumber(max), tonumber(max)) else cb(nil) end
    end)
end

function M.ddc_set(percent, opts, cb)
    if type(opts) == "function" then opts, cb = nil, opts end
    percent = math.max(0, math.min(100, math.floor(percent + 0.5)))
    proc.exec(ddc_args(opts, "setvcp", "10", tostring(percent)), { timeout = 15, queue = "ddc" }, function(_, code)
        if cb then cb(code == 0) end
    end)
end

return M
