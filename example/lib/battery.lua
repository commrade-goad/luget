-- battery.lua: battery and AC state from /sys/class/power_supply, with optional UPower push updates.
--
--   local battery = require("battery")
--   local b = battery.read()          -- first battery: percent, status, watts, time_remaining ...
--   battery.start{ on_change = function(b) window.request_redraw() end }
--   function update(dt) battery.update() end
--
-- battery.read([name]) -> {
--   name, status ("Charging" "Discharging" "Full" "Not charging" ...), percent, plugged (bool),
--   energy_now / energy_full / energy_full_design (Wh), watts (W, power draw), voltage (V),
--   time_remaining (seconds to empty or to full, nil when unknown), health (percent of design capacity),
--   cycle_count, technology, manufacturer, model, charge_start_threshold, charge_end_threshold }
-- battery.list() -> names of all batteries.   battery.ac() -> true when mains/USB power is online.
-- battery.set_charge_thresholds(start, stop)   (needs root or a udev rule; not all laptops have it)
-- battery.upower() -> list of UPower device property tables (State, Percentage, EnergyRate, Capacity ...).
--
-- start{} subscribes to UPower's PropertiesChanged/DeviceAdded/DeviceRemoved on the system bus when it
-- exists, so changes arrive as they happen, and re-reads sysfs at most every `poll` seconds as well
-- (default 30; `poll_discharging`, default 10, while on battery). Without UPower it just polls.

local sysfs = require("sysfs")

local M = {}
M.root = "/sys/class/power_supply"   -- tests point this at a fake tree

local function supply(name) return M.root .. "/" .. name end
local function type_of(name) return sysfs.read(supply(name) .. "/type") end

function M.list()
    local out = {}
    for _, name in ipairs(sysfs.list(M.root)) do
        if type_of(name) == "Battery" then out[#out + 1] = name end
    end
    return out
end

function M.ac()
    for _, name in ipairs(sysfs.list(M.root)) do
        local t = type_of(name)
        if t == "Mains" or t == "USB" or t == "USB_C" or t == "USB_PD" then
            if sysfs.read_num(supply(name) .. "/online") == 1 then return true end
        end
    end
    return false
end

function M.read(name)
    name = name or M.list()[1]
    if not name then return nil end
    local p = supply(name) .. "/"
    local n = function(f) return sysfs.read_num(p .. f) end

    local status = sysfs.read(p .. "status") or "Unknown"
    local volt = n("voltage_now")             -- µV
    local volt_design = n("voltage_min_design") or volt
    local e_now, e_full, e_design = n("energy_now"), n("energy_full"), n("energy_full_design")   -- µWh
    local power = n("power_now")              -- µW
    if not e_now then   -- charge-based batteries report µAh and µA
        local c_now, c_full, c_design, cur = n("charge_now"), n("charge_full"), n("charge_full_design"), n("current_now")
        if c_now and volt_design then
            e_now = c_now * volt_design / 1e6
            e_full = c_full and c_full * volt_design / 1e6
            e_design = c_design and c_design * volt_design / 1e6
        end
        if not power and cur and volt then power = math.abs(cur) * volt / 1e6 end
    end
    if power then power = math.abs(power) end

    local percent = n("capacity")
    if not percent and e_now and e_full and e_full > 0 then percent = e_now * 100 / e_full end

    local remaining
    if power and power > 0 and e_now and e_full then
        if status == "Discharging" then remaining = e_now / power * 3600
        elseif status == "Charging" then remaining = math.max(e_full - e_now, 0) / power * 3600 end
    end

    local b = {
        name = name, status = status, percent = percent,
        plugged = M.ac() or status == "Charging" or status == "Full",
        energy_now = e_now and e_now / 1e6, energy_full = e_full and e_full / 1e6,
        energy_full_design = e_design and e_design / 1e6,
        watts = power and power / 1e6, voltage = volt and volt / 1e6,
        time_remaining = remaining,
        health = (e_full and e_design and e_design > 0) and e_full * 100 / e_design or nil,
        cycle_count = n("cycle_count"), technology = sysfs.read(p .. "technology"),
        manufacturer = sysfs.read(p .. "manufacturer"), model = sysfs.read(p .. "model_name"),
        charge_start_threshold = n("charge_control_start_threshold") or n("charge_start_threshold"),
        charge_end_threshold = n("charge_control_end_threshold") or n("charge_stop_threshold"),
    }
    return b
end

function M.set_charge_thresholds(start, stop, name)
    name = name or M.list()[1]
    if not name then return false, "no battery" end
    local p = supply(name) .. "/"
    local ok, err = true, nil
    if start then ok, err = sysfs.write(p .. "charge_control_start_threshold", start) end
    if ok and stop then ok, err = sysfs.write(p .. "charge_control_end_threshold", stop) end
    return ok, err
end

-- UPower ------------------------------------------------------------------------------------------

local UPOWER, UPOWER_PATH = "org.freedesktop.UPower", "/org/freedesktop/UPower"
local STATES = { "Charging", "Discharging", "Empty", "Full", "Pending charge", "Pending discharge" }
local bus, opts, dirty = nil, {}, false
local last_key, next_read = nil, 0

local function connect_upower()
    if bus and bus:connected() then return bus end
    local ok, dbus = pcall(require, "dbus")
    if not ok then return nil end
    local b = dbus.connect(opts.upower_bus or "system")
    if not b then return nil end
    local ok2, res = b:call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                            "NameHasOwner", "s", { UPOWER }, 500)
    if not (ok2 and res[1]) then b:close(); return nil end
    bus = b
    return b
end

function M.upower()
    local b = connect_upower()
    if not b then return nil, "UPower is not running" end
    local ok, r = b:call(UPOWER, UPOWER_PATH, UPOWER, "EnumerateDevices", nil, nil, 1000)
    if not ok then return nil, r end
    local out = {}
    for _, path in ipairs(r[1]) do
        local ok2, props = b:get_all(UPOWER, path, "org.freedesktop.UPower.Device", 1000)
        if ok2 then
            props.path = path
            props.state_name = STATES[props.State]
            out[#out + 1] = props
        end
    end
    return out
end

-- Events / polling --------------------------------------------------------------------------------

local function key(b)
    if not b then return "none" end
    return table.concat({ b.status, math.floor((b.percent or -1) + 0.5), tostring(b.plugged),
                          math.floor((b.time_remaining or 0) / 60) }, "|")
end

local function snapshot()
    local b = M.read(opts.name)
    local k = key(b)
    if k ~= last_key then
        last_key = k
        if opts.on_change then opts.on_change(b) end
        if window and window.request_redraw then window.request_redraw() end
    end
    return b
end

function M.start(o)
    opts = o or {}
    opts.poll = opts.poll or 30
    opts.poll_discharging = opts.poll_discharging or 10
    opts.bus_poll = opts.bus_poll or 0.5
    local b = connect_upower()
    if b then
        local function mark() dirty = true end
        b:subscribe({ interface = "org.freedesktop.DBus.Properties", member = "PropertiesChanged" }, function(info)
            if info.path and info.path:sub(1, #UPOWER_PATH) == UPOWER_PATH then dirty = true end
        end)
        b:subscribe({ interface = UPOWER, member = "DeviceAdded" }, mark)
        b:subscribe({ interface = UPOWER, member = "DeviceRemoved" }, mark)
    end
    next_read = 0
    last_key = nil
    snapshot()
    return b ~= nil   -- true: push updates through UPower; false: polling only
end

function M.stop()
    if bus then bus:close() end
    bus = nil
end

function M.update()
    local clock = sysfs.now()
    if bus then
        if bus:poll() == nil then bus = nil end
    end
    local b
    if dirty or clock >= next_read then
        dirty = false
        b = snapshot()
        local every = (b and b.status == "Discharging") and opts.poll_discharging or opts.poll
        next_read = clock + every
    end
    if window and window.wake_in then
        local wait = math.max(next_read - clock, 0.05)
        if bus and not bus.watched then wait = math.min(wait, opts.bus_poll) end   -- unwatched bus: poll it
        window.wake_in(wait)
    end
end

return M
