-- mpris.lua: control and watch media players (org.mpris.MediaPlayer2.*) on the session bus.
-- Needs dbus.lua. Players are found by name, read once with Properties.GetAll, and then kept current
-- from PropertiesChanged; Position is not signalled by MPRIS, so it is read when you ask for it.
--
--   local mpris = require("mpris")
--   mpris.start{ on_change = function(players) window.request_redraw() end }
--   function update(dt) mpris.update() end
--
--   local p = mpris.active()          -- the playing player, else the most recently active one
--   p.identity, p.status, p.metadata.title, p.metadata.artist, p.metadata.length (µs), p.volume ...
--   mpris.play_pause()  mpris.next()  mpris.previous()  mpris.stop()   -- on the active player, or pass a player
--   mpris.seek(10e6)    mpris.set_position(0)  mpris.set_volume(0.5)  mpris.raise()  mpris.quit()
--   mpris.position(p)                 -- seconds, read now (one short blocking call)
--
-- player fields: name (bus name), id, owner, identity, desktop_entry, status ("Playing", "Paused",
-- "Stopped"), loop, shuffle, volume, rate, can_{control,play,pause,seek,go_next,go_previous,raise,quit},
-- metadata { title, artist (string, joined), artists (list), album, length (µs), art_url, track_id, url, raw },
-- last_active (monotonic seconds).

local dbus = require("dbus")

local M = {}

local PREFIX = "org.mpris.MediaPlayer2."
local PATH = "/org/mpris/MediaPlayer2"
local ROOT, PLAYER = "org.mpris.MediaPlayer2", "org.mpris.MediaPlayer2.Player"
local CALL_TIMEOUT = 400 -- ms; players are other processes and may be busy

local bus
local players = {}      -- bus name -> player
local by_owner = {}     -- unique name -> player
local opts = {}
local clock = 0         -- advances on every poll; orders "most recently active"
local dirty = false

local function normalize_metadata(raw)
    raw = raw or {}
    local artists = raw["xesam:artist"]
    if type(artists) == "string" then artists = { artists } end
    artists = artists or {}
    return {
        title = raw["xesam:title"], artists = artists, artist = table.concat(artists, ", "),
        album = raw["xesam:album"], length = raw["mpris:length"], art_url = raw["mpris:artUrl"],
        track_id = raw["mpris:trackid"], url = raw["xesam:url"], raw = raw,
    }
end

local function apply_player_props(p, props)
    for k, v in pairs(props) do
        if k == "PlaybackStatus" then
            if v ~= p.status then
                p.status = v
                clock = clock + 1
                if v == "Playing" then p.last_active = clock end
            end
        elseif k == "Metadata" then p.metadata = normalize_metadata(v)
        elseif k == "LoopStatus" then p.loop = v
        elseif k == "Shuffle" then p.shuffle = v
        elseif k == "Volume" then p.volume = v
        elseif k == "Rate" then p.rate = v
        elseif k == "CanControl" then p.can_control = v
        elseif k == "CanPlay" then p.can_play = v
        elseif k == "CanPause" then p.can_pause = v
        elseif k == "CanSeek" then p.can_seek = v
        elseif k == "CanGoNext" then p.can_go_next = v
        elseif k == "CanGoPrevious" then p.can_go_previous = v
        end
    end
end

local function apply_root_props(p, props)
    for k, v in pairs(props) do
        if k == "Identity" then p.identity = v
        elseif k == "DesktopEntry" then p.desktop_entry = v
        elseif k == "CanRaise" then p.can_raise = v
        elseif k == "CanQuit" then p.can_quit = v
        end
    end
end

local function add_player(name, owner)
    if players[name] or not owner or owner == "" then return end
    local p = { name = name, id = name:sub(#PREFIX + 1), owner = owner, status = "Stopped",
                metadata = normalize_metadata(nil), last_active = 0, identity = name:sub(#PREFIX + 1) }
    local ok, props = bus:get_all(name, PATH, ROOT, CALL_TIMEOUT)
    if ok then apply_root_props(p, props) end
    ok, props = bus:get_all(name, PATH, PLAYER, CALL_TIMEOUT)
    if ok then apply_player_props(p, props) end
    if p.status == "Playing" then clock = clock + 1; p.last_active = clock end
    players[name] = p
    by_owner[owner] = p
    dirty = true
end

local function remove_player(name)
    local p = players[name]
    if not p then return end
    players[name] = nil
    by_owner[p.owner] = nil
    dirty = true
end

function M.start(o)
    opts = o or {}
    opts.poll = opts.poll or 0.25
    if bus then return true end
    local b, err = dbus.connect("session")
    if not b then return false, err end
    bus = b

    b:subscribe({ interface = "org.freedesktop.DBus", member = "NameOwnerChanged" }, function(info)
        local name, old, new = info.args[1], info.args[2], info.args[3]
        if name:sub(1, #PREFIX) ~= PREFIX then return end
        if old ~= "" then remove_player(name) end
        if new ~= "" then add_player(name, new) end
    end)
    b:subscribe({ interface = "org.freedesktop.DBus.Properties", member = "PropertiesChanged", path = PATH }, function(info)
        local p = by_owner[info.sender]
        if not p then return end
        local iface, changed = info.args[1], info.args[2]
        if iface == PLAYER then apply_player_props(p, changed)
        elseif iface == ROOT then apply_root_props(p, changed)
        else return end
        dirty = true
    end)

    -- Players that are already running.
    local ok, r = b:call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "ListNames")
    if ok then
        for _, name in ipairs(r[1]) do
            if name:sub(1, #PREFIX) == PREFIX then
                local ok2, owner = b:call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                                          "GetNameOwner", "s", { name })
                if ok2 then add_player(name, owner[1]) end
            end
        end
    end
    return true
end

function M.stop()
    if bus then bus:close() end
    bus, players, by_owner = nil, {}, {}
end

function M.players()
    local out = {}
    for _, p in pairs(players) do out[#out + 1] = p end
    table.sort(out, function(a, b) return a.name < b.name end)
    return out
end

function M.active()
    local best
    for _, p in pairs(players) do
        if p.status == "Playing" then
            if not best or best.status ~= "Playing" or p.last_active > best.last_active then best = p end
        elseif not best or (best.status ~= "Playing" and p.last_active > best.last_active) then
            best = p
        end
    end
    return best
end

local function target(p) return p or M.active() end

local function control(method, p, sig, args)
    p = target(p)
    if not (p and bus) then return false end
    return bus:send(p.name, PATH, PLAYER, method, sig, args)
end

function M.play(p)       return control("Play", p) end
function M.pause(p)      return control("Pause", p) end
function M.play_pause(p) return control("PlayPause", p) end
function M.stop_playback(p) return control("Stop", p) end
function M.next(p)       return control("Next", p) end
function M.previous(p)   return control("Previous", p) end
-- seek by an offset in microseconds (negative = back)
function M.seek(us, p)   return control("Seek", p, "x", { math.floor(us) }) end
-- absolute position in microseconds; needs the current track id
function M.set_position(us, p)
    p = target(p)
    if not (p and p.metadata.track_id) then return false end
    return control("SetPosition", p, "ox", { p.metadata.track_id, math.floor(us) })
end
function M.set_volume(v, p)
    p = target(p)
    if not (p and bus) then return false end
    return bus:set(p.name, PATH, PLAYER, "Volume", "d", v, CALL_TIMEOUT)
end
function M.raise(p) p = target(p); if p and bus then return bus:send(p.name, PATH, ROOT, "Raise") end end
function M.quit(p)  p = target(p); if p and bus then return bus:send(p.name, PATH, ROOT, "Quit") end end

-- Current position in seconds (read from the player now), or nil.
function M.position(p)
    p = target(p)
    if not (p and bus) then return nil end
    local ok, v = bus:get(p.name, PATH, PLAYER, "Position", CALL_TIMEOUT)
    if ok and type(v) == "number" then return v / 1e6 end
end

-- Call from update(). Pumps the bus and re-arms the wake-up.
function M.update()
    if not bus then return end
    if bus:poll() == nil then M.stop(); return end   -- a no-op when the watcher already did it
    if dirty then
        dirty = false
        if opts.on_change then opts.on_change(M.players()) end
        if window and window.request_redraw then window.request_redraw() end
    end
    if not bus.watched and window and window.wake_in then window.wake_in(opts.poll) end
end

return M
