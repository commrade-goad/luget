-- pipewire.lua: volume, mute and output/input devices of a PipeWire (or PulseAudio) desktop.
--
--   local audio = require("pipewire")
--   audio.start{ on_change = function(s) window.request_redraw() end }     -- push updates
--   function update(dt) audio.update() end
--
--   local s = audio.get()                      -- cached default output: { volume, percent, muted } or nil
--   audio.get("source")                        -- the default input (microphone)
--   audio.set_volume(0.4)                      -- 0..1 (or up to opts.limit); unmutes unless { unmute = false }
--   audio.adjust(-0.05)                        -- relative, from the cached level
--   audio.set_mute(true) / audio.set_mute("toggle") / audio.toggle_mute()
--   audio.set_volume(0.8, { target = "source" })      -- "sink" (default), "source", or a node id / name
--   audio.devices(function(d) end)             -- d.sinks / d.sources: { id, name, default, volume, muted }
--   audio.set_default(id, function(ok) end)    -- make a device the default (wpctl)
--   audio.read_sync()                          -- one short blocking read, for scripts that need it right now
--
-- Why not libpipewire through ffi: setting a volume means building SPA pods (the builder is static inline,
-- so it is not exported), and its callbacks run on PipeWire's own thread, which LuaJIT callbacks must not.
-- `wpctl` (WirePlumber) already does all of it, so every read and write is one short `wpctl` run, and the
-- changes made by anybody else (a volume key, pavucontrol, a headset) arrive through one long-lived
-- `pactl subscribe`, which pipewire-pulse answers on a PipeWire system too. Without pipewire-pulse the module
-- polls instead. Without wpctl it falls back to `pactl` for volume and mute (devices need wpctl).
--
-- wpctl exits 0 even when it fails ("Translate ID error", "Node not found"), so output is parsed, never the
-- exit code.

local ffi = require("ffi")

-- Declared one at a time: another module may have declared the same function already.
for _, decl in ipairs({
    "int fork(void);",
    "void _exit(int status);",
    "int pipe(int fds[2]);",
    "int close(int fd);",
    "int dup2(int oldfd, int newfd);",
    "long read(int fd, void *buf, unsigned long n);",
    "int fcntl(int fd, int cmd, ...);",
    "int execvp(const char *file, char *const argv[]);",
    "int waitpid(int pid, int *status, int options);",
    "int kill(int pid, int sig);",
}) do
    pcall(ffi.cdef, decl)
end

local C = ffi.C
local F_SETFL, O_NONBLOCK, WNOHANG, SIGTERM = 4, 2048, 1, 15

local M = {}

local SINK, SOURCE = "@DEFAULT_AUDIO_SINK@", "@DEFAULT_AUDIO_SOURCE@"
local PULSE_SINK, PULSE_SOURCE = "@DEFAULT_SINK@", "@DEFAULT_SOURCE@"

local function now()
    local ok, sysfs = pcall(require, "sysfs")
    return ok and sysfs.now and sysfs.now() or os.clock()
end

-- ============================================================
-- Parsing (exported for tests)
-- ============================================================

-- "Volume: 0.45" / "Volume: 0.45 [MUTED]"
function M.parse_wpctl_volume(out)
    if not out then return nil end
    local level = out:match("Volume:%s*([%d%.]+)")
    if not level then return nil end
    level = tonumber(level)
    return { volume = level, percent = math.floor(level * 100 + 0.5), muted = out:find("%[MUTED%]") ~= nil }
end

-- pactl: "Volume: front-left: 29491 /  45% / -20.00 dB, ..." and "Mute: yes"
function M.parse_pactl(volume_out, mute_out)
    local pct = volume_out and volume_out:match("(%d+)%%")
    if not pct then return nil end
    pct = tonumber(pct)
    return { volume = pct / 100, percent = pct, muted = (mute_out or ""):find("Mute:%s*yes") ~= nil }
end

-- The Audio part of `wpctl status`:
--   Audio
--    ├─ Sinks:
--    │  *   52. Built-in Audio Analog Stereo        [vol: 0.40]
--    │      53. HDMI / DisplayPort                  [vol: 1.00 MUTED]
function M.parse_status(text)
    local result = { sinks = {}, sources = {} }
    local domain, section
    for line in (text or ""):gmatch("[^\n]+") do
        if not line:match("^[%s│├└─]") then
            domain = line:match("^(%a+)")            -- "Audio", "Video", "Settings"; "PipeWire ..." too
            section = nil
        else
            local header = line:match("(%a[%a ]-):%s*$")
            if header then
                section = header
            elseif domain == "Audio" and (section == "Sinks" or section == "Sources") then
                local star, id, rest = line:match("^[^%w%*]*(%*?)%s*(%d+)%.%s+(.-)%s*$")
                if id then
                    local vol, flags = rest:match("%[vol:%s*([%d%.]+)([^%]]*)%]%s*$")
                    local name = (vol and rest:gsub("%s*%[vol:[^%]]*%]%s*$", "") or rest)
                    local d = {
                        id = tonumber(id), name = name, default = star == "*",
                        volume = vol and tonumber(vol) or nil,
                        muted = flags ~= nil and flags:find("MUTED") ~= nil,
                    }
                    local list = section == "Sinks" and result.sinks or result.sources
                    list[#list + 1] = d
                end
            end
        end
    end
    return result
end

-- ============================================================
-- Backend and commands
-- ============================================================

local backend      -- "wpctl" | "pactl" | false, found on first use

local function have(cmd)
    local p = io.popen("command -v " .. cmd .. " >/dev/null 2>&1 && echo yes")
    if not p then return false end
    local out = p:read("*a") or ""
    p:close()
    return out:find("yes") ~= nil
end

function M.backend()
    if backend == nil then
        backend = have("wpctl") and "wpctl" or (have("pactl") and "pactl" or false)
    end
    return backend or nil
end

local function quote(s) return "'" .. tostring(s):gsub("'", "'\\''") .. "'" end

-- "sink" | "source" | node id | node name | nil -> the wpctl/pactl target, and which kind it is
local function target_of(t)
    if t == nil or t == "sink" then return SINK, PULSE_SINK, "sink" end
    if t == "source" then return SOURCE, PULSE_SOURCE, "source" end
    return tostring(t), tostring(t), type(t) == "number" and "node" or "node"
end

local function read_command(kind_or_target)
    local wp, pa, kind = target_of(kind_or_target)
    if M.backend() == "wpctl" then
        return "wpctl get-volume " .. quote(wp) .. " 2>&1", kind
    elseif M.backend() == "pactl" and kind ~= "node" then
        local v = kind == "source" and "get-source-volume" or "get-sink-volume"
        local m = kind == "source" and "get-source-mute" or "get-sink-mute"
        return string.format("pactl %s %s 2>&1; pactl %s %s 2>&1", v, pa, m, pa), kind
    end
end

local function parse_read(out)
    if M.backend() == "wpctl" then return M.parse_wpctl_volume(out) end
    local vol, mute = (out or ""):match("^(.-Volume:.-)\nMute:(.*)$")
    if vol then return M.parse_pactl(vol, "Mute:" .. mute) end
    return M.parse_pactl(out, out)
end

-- ============================================================
-- State
-- ============================================================

local opts = {}
local cache = { sink = nil, source = nil }
local on_change_cb

local function same(a, b)
    if a == nil or b == nil then return a == b end
    return a.percent == b.percent and a.muted == b.muted
end

local function publish(kind, s)
    local changed = not same(cache[kind], s)
    cache[kind] = s
    if changed then
        if on_change_cb then on_change_cb({ sink = cache.sink, source = cache.source }, kind) end
        if window and window.request_redraw then window.request_redraw() end
    end
    return changed
end

function M.get(kind)
    return cache[kind or "sink"]
end

function M.read_sync(kind)
    local cmd, k = read_command(kind)
    if not cmd then return nil, "no wpctl or pactl" end
    local p = io.popen("timeout 2 " .. cmd)
    if not p then return nil, "cannot run " .. (M.backend() or "wpctl") end
    local out = p:read("*a")
    p:close()
    local s = parse_read(out)
    if s and (k == "sink" or k == "source") then cache[k] = s end
    return s, s == nil and (out or ""):gsub("%s+$", "") or nil
end

-- One async read of the default sink/source (or a given target), `cb(state | nil, err)`.
function M.read(kind, cb)
    local cmd, k = read_command(kind)
    if not cmd then if cb then cb(nil, "no wpctl or pactl") end return end
    proc.exec(cmd, { timeout = 3, queue = "pipewire-read" }, function(out)
        local s = parse_read(out)
        if s and (k == "sink" or k == "source") then publish(k, s) end
        if cb then cb(s, s == nil and (out or ""):gsub("%s+$", "") or nil) end
    end)
end

-- Refreshes sink and source; one run in flight, and events that arrive meanwhile cost one more run.
local refreshing, refresh_again = false, false
local function refresh()
    if refreshing then refresh_again = true return end
    refreshing = true
    local pending = 2
    local function done()
        pending = pending - 1
        if pending > 0 then return end
        refreshing = false
        if refresh_again then refresh_again = false; refresh() end
    end
    M.read("sink", done)
    M.read("source", done)
end
M.refresh = refresh

-- ============================================================
-- Writing
-- ============================================================

-- Volume writes are coalesced per target: while one runs, only the newest level waits behind it, so
-- dragging a slider never piles up processes.
local writes = {}   -- key -> { running = bool, level = n | nil, args = {...} }

local function volume_command(wp, pa, kind, level, limit, unmute)
    if M.backend() == "wpctl" then
        local pre = unmute and ("wpctl set-mute " .. quote(wp) .. " 0 >/dev/null 2>&1; ") or ""
        return string.format("%swpctl set-volume -l %.2f %s %.4f 2>&1", pre, limit, quote(wp), level)
    elseif M.backend() == "pactl" and kind ~= "node" then
        local sv = kind == "source" and "set-source-volume" or "set-sink-volume"
        local sm = kind == "source" and "set-source-mute" or "set-sink-mute"
        local pre = unmute and string.format("pactl %s %s 0 >/dev/null 2>&1; ", sm, pa) or ""
        return string.format("%spactl %s %s %d%% 2>&1", pre, sv, pa, math.floor(level * 100 + 0.5))
    end
end

local function flush_write(key)
    local w = writes[key]
    if not w or w.running or not w.level then return end
    local level, cmd = w.level, w.build(w.level)
    w.level = nil
    if not cmd then return end
    w.running = true
    proc.exec(cmd, { timeout = 3 }, function()
        w.running = false
        if w.level then flush_write(key) else refresh() end
    end)
end

function M.set_volume(level, o)
    o = o or {}
    local wp, pa, kind = target_of(o.target)
    local limit = o.limit or 1.0
    level = math.max(0, math.min(tonumber(level) or 0, limit))
    local unmute = o.unmute ~= false

    if kind == "sink" or kind == "source" then   -- show the new level at once; the next read confirms it
        publish(kind, { volume = level, percent = math.floor(level * 100 + 0.5),
                        muted = (unmute and false) or (cache[kind] and cache[kind].muted) or false })
    end

    local key = wp
    local w = writes[key]
    if not w then w = { running = false }; writes[key] = w end
    w.build = function(l) return volume_command(wp, pa, kind, l, math.max(limit, 1.0), unmute) end
    w.level = level
    flush_write(key)
    return level
end

function M.adjust(delta, o)
    o = o or {}
    local _, _, kind = target_of(o.target)
    local s = cache[kind] or M.read_sync(o.target)
    if not s then return nil end
    return M.set_volume(s.volume + delta, o)
end

function M.set_mute(state, o)
    o = o or {}
    local wp, pa, kind = target_of(o.target)
    local value = state == "toggle" and "toggle" or (state and "1" or "0")
    if (kind == "sink" or kind == "source") and cache[kind] then
        local s = cache[kind]
        local muted = state == "toggle" and not s.muted or (state ~= "toggle" and state and true or false)
        publish(kind, { volume = s.volume, percent = s.percent, muted = muted })
    end
    local cmd
    if M.backend() == "wpctl" then
        cmd = string.format("wpctl set-mute %s %s 2>&1", quote(wp), value)
    elseif M.backend() == "pactl" and kind ~= "node" then
        cmd = string.format("pactl %s %s %s 2>&1", kind == "source" and "set-source-mute" or "set-sink-mute", pa, value)
    end
    if not cmd then return false end
    proc.exec(cmd, { timeout = 3, queue = "pipewire-write" }, function() refresh() end)
    return true
end

function M.toggle_mute(o) return M.set_mute("toggle", o) end

-- ============================================================
-- Devices
-- ============================================================

-- cb({ sinks = { { id, name, default, volume, muted }, ... }, sources = { ... } } | nil, err)
function M.devices(cb)
    if M.backend() ~= "wpctl" then if cb then cb(nil, "devices needs wpctl") end return end
    proc.exec("wpctl status 2>&1", { timeout = 3, queue = "pipewire-read" }, function(out)
        local d = M.parse_status(out)
        if cb then
            if #d.sinks + #d.sources == 0 then cb(nil, (out or ""):gsub("%s+$", "")) else cb(d) end
        end
    end)
end

function M.set_default(id, cb)
    if M.backend() ~= "wpctl" then if cb then cb(false) end return end
    proc.exec("wpctl set-default " .. quote(id) .. " 2>&1", { timeout = 3, queue = "pipewire-write" }, function(out)
        local ok = not (out or ""):find("failed") and not (out or ""):find("not")
        refresh()
        if cb then cb(ok, ok and nil or (out or ""):gsub("%s+$", "")) end
    end)
end

-- ============================================================
-- Change events: `pactl subscribe`
-- ============================================================

local stream            -- { pid, fd, buf }
local retry_at = 0
local retry_every = 2
local next_poll = 0

local function stream_close()
    if not stream then return end
    loop.unwatch_fd(stream.fd)
    C.close(stream.fd)
    C.kill(stream.pid, SIGTERM)
    C.waitpid(stream.pid, nil, WNOHANG)
    stream = nil
end

local relevant = { sink = true, source = true, server = true }

local function on_line(line)
    local facility = line:match("^Event '%a+' on ([%w%-]+)")
    if facility and relevant[facility] then refresh() end
end

local function on_readable(fd, readable, writable, closed)
    local buf = ffi.new("char[4096]")
    if readable and stream then
        while true do
            local n = tonumber(C.read(fd, buf, 4096))
            if n <= 0 then break end
            stream.buf = stream.buf .. ffi.string(buf, n)
            for line in stream.buf:gmatch("([^\n]*)\n") do on_line(line) end
            stream.buf = stream.buf:match("[^\n]*$")
            if n < 4096 then break end
        end
    end
    if closed and stream and stream.fd == fd then
        -- the server went away (pipewire-pulse restarted, no pactl): poll meanwhile, try again later
        C.close(fd)
        C.waitpid(stream.pid, nil, WNOHANG)
        stream = nil
        retry_at = now() + retry_every
        retry_every = math.min(retry_every * 2, 30)
        next_poll = 0
    end
end

local function stream_open()
    local fds = ffi.new("int[2]")
    if C.pipe(fds) ~= 0 then return false end
    local args = { "sh", "-c", "exec pactl subscribe 2>/dev/null" }
    local argv = ffi.new("char *[?]", #args + 1)
    local keep = {}
    for i, a in ipairs(args) do
        keep[i] = ffi.new("char[?]", #a + 1, a)
        argv[i - 1] = keep[i]
    end
    argv[#args] = nil

    local pid = C.fork()
    if pid == 0 then
        C.dup2(fds[1], 1)
        C.close(fds[0]); C.close(fds[1])
        C.execvp("sh", argv)
        C._exit(127)
    end
    C.close(fds[1])
    if pid < 0 then C.close(fds[0]) return false end
    C.fcntl(fds[0], F_SETFL, ffi.cast("int", O_NONBLOCK))
    stream = { pid = pid, fd = fds[0], buf = "" }
    loop.watch_fd(fds[0], on_readable)
    retry_every = 2
    return true
end

-- ============================================================
-- Lifecycle
-- ============================================================

-- start{ on_change = fn(state, kind), events = true, poll = 5 }: reads the current state, then keeps it
-- current from pactl events (true is returned when the event stream started) or, without them, by polling
-- every `poll` seconds.
function M.start(o)
    opts = o or {}
    opts.poll = opts.poll or 5
    on_change_cb = opts.on_change
    next_poll = 0
    refresh()
    local events = false
    if opts.events ~= false and not stream then events = stream_open() end
    return events or stream ~= nil
end

function M.stop()
    stream_close()
    on_change_cb = nil
end

-- Call from update(dt): restarts the event stream after it ended and polls while there is none.
function M.update()
    local t = now()
    if stream then
        -- reap nothing here: the fd callback sees the hang-up
    elseif opts.events ~= false and on_change_cb ~= nil and t >= retry_at then
        stream_open()
        retry_at = t + retry_every
    end
    if not stream and t >= next_poll then
        refresh()
        next_poll = t + (opts.poll or 5)
    end
    if window and window.wake_in and not stream and (on_change_cb ~= nil) then
        window.wake_in(math.max(math.min(next_poll, retry_at > t and retry_at or next_poll) - t, 0.05))
    end
end

return M
