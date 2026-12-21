-- Background processes: proc.exec with options, and detached proc.spawn.
--
-- proc.exec(command, [options], callback) -> id
--   command: string (run through `/bin/sh -c`) or array of argv strings
--   options: timeout (seconds, 0 = none), cwd, queue, max_output
--   callback(stdout, exit_code, reason, stderr)
-- proc.cancel(id), proc.pending()
--
-- proc.spawn(command, [options]) -> pid (0 on failure)
--   detached process: no output capture, no callback, survives this program exiting.
--   options currently supports cwd. The main loop reaps exited children.
--
-- Escape quits; SMOKE_FRAMES=N auto-exits after N frames.

state = state or { frames = 0, lines = {} }

local SPAWN_FILE = "/tmp/animation_engine_spawn_example.txt"
local SPAWN_ARGV_FILE = "/tmp/animation_engine_spawn_argv_example.txt"

local function clean(s)
    local one = (s or ""):gsub("[\r\n]+", " ")
    return (one:gsub("%s+$", ""))
end

local function report(line)
    table.insert(state.lines, line)
    if #state.lines > 14 then table.remove(state.lines, 1) end
    print(line)
end

function init()
    state.start = window.get_time()
    state.frames = 0
    state.lines = {}
    state.spawn_checked = false

    state.win = window.create({
        x = 100, y = 100, w = 780, h = 430,
        title = "proc jobs", ewmh_type = "normal", fps = 60,
    })
    state.title = font.load("sans", { size = 22, bold = true })
    state.body  = font.load("sans", { size = 15 })
    state.small = font.load("sans", { size = 13 })

    -- proc.exec with cwd: run the command inside /tmp instead of the launch directory.
    proc.exec("pwd", { cwd = "/tmp" }, function(out, code)
        report("exec cwd=/tmp -> " .. clean(out) .. "  (code " .. code .. ")")
    end)

    -- queued commands with the same name run one after another, in order.
    proc.exec({ "sh", "-c", "echo queued-A; sleep 0.2; echo queued-A-done" }, { queue = "demo" },
        function(out, code)
            report("queue A -> " .. clean(out) .. "  (code " .. code .. ")")
        end)
    proc.exec("echo queued-B", { queue = "demo" }, function(out, code)
        report("queue B -> " .. clean(out) .. "  (code " .. code .. ")")
    end)

    -- timeout kills the command and reports reason = "timeout".
    proc.exec("sleep 2; echo too-late", { timeout = 0.25 }, function(out, code, reason)
        report("timeout 0.25s -> reason=" .. tostring(reason) .. " code=" .. tostring(code))
    end)

    -- proc.spawn: detached, no callback. A string goes through /bin/sh -c, so redirection works.
    os.remove(SPAWN_FILE)
    os.remove(SPAWN_ARGV_FILE)
    state.pid_shell = proc.spawn("echo spawned-by-shell > animation_engine_spawn_example.txt", { cwd = "/tmp" })
    -- An argv table starts the program directly; cwd also applies to it.
    state.pid_argv = proc.spawn({ "touch", "animation_engine_spawn_argv_example.txt" }, { cwd = "/tmp" })
    report(string.format("spawn shell pid=%d argv pid=%d", state.pid_shell, state.pid_argv))

    -- Short-lived detached children are reaped opportunistically by the main loop.
    for i = 1, 5 do proc.spawn("exit 0") end
end

function update(dt)
    state.frames = state.frames + 1
    local now = window.get_time()

    -- Give the detached spawns a moment, then verify they wrote their files with cwd=/tmp.
    if not state.spawn_checked and now - state.start > 0.45 then
        state.spawn_checked = true
        local f = io.open(SPAWN_FILE, "r")
        local content = f and clean(f:read("*a")) or "<missing>"
        if f then f:close() end
        local g = io.open(SPAWN_ARGV_FILE, "r")
        local exists = g ~= nil
        if g then g:close() end
        report("spawn verified: shell file = '" .. content .. "', argv file exists = " .. tostring(exists))
    end

    if state.win and state.win:is_key_pressed("escape") then window.quit() end
    local limit = tonumber(os.getenv("SMOKE_FRAMES") or "")
    if limit and state.frames >= limit then window.quit() end
end

function render()
    local w = state.win
    if not (w and w:is_open()) then return end

    local sw, sh = w:get_size()
    w:begin_drawing(0.07, 0.08, 0.11, 1)
        draw.rect(24, 24, sw - 48, sh - 48, 0.12, 0.14, 0.20, 1)
        draw.text(state.title, "proc.exec / proc.spawn", 40, 38, "#e8ecff")
        draw.text(state.small,
            string.format("pending jobs: %d    spawn pids: %d, %d    ESC quits",
                proc.pending(), state.pid_shell or 0, state.pid_argv or 0),
            40, 76, "#8fa3cc")
        local y = 110
        for _, line in ipairs(state.lines) do
            draw.text_wrapped(state.body, line, 40, y, sw - 80, "#c8d3ec")
            y = y + 24
        end
    w:end_drawing()
end

function shutdown()
    os.remove(SPAWN_FILE)
    os.remove(SPAWN_ARGV_FILE)
    if state.win then state.win:destroy() end
end
