// proc.exec: commands that run in the background, so a slow program never stalls a frame.
//
//   proc.exec("pactl get-sink-volume @DEFAULT_SINK@", function(out, code, reason, err) ... end)
//   proc.exec({ "brightnessctl", "set", "40%" }, { timeout = 5, queue = "brightness" }, function(out, code) end)
//   local id = proc.exec("sleep 100", { timeout = 0 })   -- timeout 0: no limit
//   proc.cancel(id)                                       -- kills it; its callback does not run
//   proc.pending()                                        -- running + waiting
//   local pid = proc.spawn("mpv ~/video.mkv")              -- detached: no callback, outlives us
//
// A string goes to `/bin/sh -c`; a table of strings starts that program directly, no shell.
// Options: timeout (seconds, default 10), cwd (working directory for the command), queue (jobs with
// the same name run one after another, in order), max_output (bytes of stdout and of stderr kept,
// default 1 MiB).
// At most 8 commands run at once; the others wait their turn in the queue.
// The callback gets stdout, the exit code, a reason ("timeout", "signal", "failed" or nil) and
// stderr. It runs on the script's thread between frames and asks for a redraw.

MAX_RUNNING   :: 8;
JOB_POLL      :: 0.05; // the exit of a child that closed its pipes is found by looking
DEFAULT_MAX_OUTPUT :: 1024 * 1024;

Job :: struct {
    id:       s64;
    L:        *Lua.lua_State; // null once cancelled
    ref:      s32 = LUA_NOREF_JOB;
    args:     [] string;      // owned
    queue:    string;         // owned, "" = none
    cwd:      string;         // owned, "" = inherit
    timeout:  float64;
    max_output: int;
    deadline: float64;
    timed_out: bool;
    started:  bool;           // the process exists
    running:  bool;
    process:  Process;        // must not move while running, hence heap allocated
    output:   [..] u8;
    errout:   [..] u8;
}

LUA_NOREF_JOB :: -2;

g_jobs:        [..] *Job;
g_job_counter: s64;

// A process started with proc.spawn: detached, no output capture, no callback. It is only kept
// around so the loop can reap it when it exits.
Spawn :: struct {
    process: Process; // must not move, hence heap allocated
    pid:     s64;
}

g_spawns: [..] *Spawn;

job_destroy :: (job: *Job) {
    if job.L && job.ref != LUA_NOREF_JOB Lua.luaL_unref(job.L, LUA_REGISTRYINDEX, job.ref);
    if job.started deinit(*job.process);
    for job.args free(it);
    array_free(job.args);
    free(job.queue);
    free(job.cwd);
    array_free(job.output);
    array_free(job.errout);
    free(job);
}

// Can this waiting job start now?
job_may_start :: (job: *Job, running: int) -> bool {
    if running >= MAX_RUNNING return false;
    if job.queue.count {
        for g_jobs if it != job && it.running && it.queue == job.queue return false;
        // An earlier job of the same queue that has not started yet goes first.
        for g_jobs { if it == job break; if !it.running && it.queue == job.queue return false; }
    }
    return true;
}

job_start :: (job: *Job) {
    job.running = true;
    job.deadline = ifx job.timeout > 0 then seconds_since_init() + job.timeout else 1.0e18;
    job.started = create_process(*job.process, ..job.args, working_directory = job.cwd, capture_and_return_output = true);
}

// Reads what is waiting. True once the child has exited and its output is read. The exit is
// checked first: everything it wrote is in the pipe by then. A grandchild that keeps the pipe open
// (`cmd &`) does not hold the job up.
job_read :: (job: *Job) -> bool {
    if !job.started return true;
    ok, result := get_process_result(*job.process, 0);
    exited := !ok || result.type != .STILL_RUNNING;

    out: [4096] u8;
    err: [1024] u8;
    while true {
        ok2, n, e := read_from_process(*job.process, out, err, 0);
        if !ok2 || (n == 0 && e == 0) break;
        for 0..min(n, job.max_output - job.output.count) - 1 array_add(*job.output, out[it]);
        for 0..min(e, job.max_output - job.errout.count) - 1 array_add(*job.errout, err[it]);
    }
    return exited;
}

job_finish :: (job: *Job) {
    code, reason := -1, "failed";
    if job.started {
        ok, result := get_process_result(*job.process, 0);
        if !ok { code, reason = -1, "failed"; }
        else if job.timed_out { code, reason = -1, "timeout"; }
        else if result.type == .SIGNALED { code, reason = -1, "signal"; }
        else { code, reason = result.exit_code, ""; }
    }
    if !job.L || job.ref == LUA_NOREF_JOB return;

    L := job.L;
    Lua.lua_rawgeti(L, LUA_REGISTRYINDEX, job.ref);
    Lua.lua_pushlstring(L, job.output.data, cast(u64) job.output.count);
    Lua.lua_pushnumber(L, cast(float64) code);
    if reason.count Lua.lua_pushstring(L, temp_c_string(reason)); else Lua.lua_pushnil(L);
    Lua.lua_pushlstring(L, job.errout.data, cast(u64) job.errout.count);
    Lua.luaL_unref(L, LUA_REGISTRYINDEX, job.ref); // the function itself is on the stack now
    job.ref = LUA_NOREF_JOB;
    // Stack: function, out, code, reason, err. lua_rawgeti pushed the function first.
    if Lua.lua_pcall(L, 4, 0, 0) != Lua.LUA_OK {
        log_error("Lua error in proc.exec callback: %\n", Lua.to_string(L, -1));
        Lua.lua_pop(L, 1);
    }
}

jobs_collect_fds :: (fds: *[..] pollfd) {
    for g_jobs {
        if !it.started continue;
        // A pipe at its end would report POLLHUP forever.
        if !it.process.output.eof array_add(fds, .{fd = it.process.output.handle, events = POLLIN});
        if !it.process.error.eof array_add(fds, .{fd = it.process.error.handle, events = POLLIN});
    }
}

// Reaps detached children that have exited. Their exit does not need a redraw.
spawn_pump :: () {
    for < g_spawns {
        ok, result := get_process_result(*it.process, 0);
        if !ok || (result.type != .EXITED && result.type != .SIGNALED) continue;
        deinit(*it.process);
        free(it);
        remove it;
    }
}

// Starts what may start, enforces timeouts, reads output and delivers results. True if a callback ran.
jobs_pump :: (now: float64) -> bool {
    changed := false;
    spawn_pump();

    running := 0;
    for g_jobs if it.running running += 1;
    for g_jobs {
        if it.running continue;
        if job_may_start(it, running) { job_start(it); running += 1; }
    }

    for < g_jobs {
        job := it;
        if !job.running continue;
        if job.started && !job.timed_out && now >= job.deadline {
            job.timed_out = true;
            kill_process(*job.process);
        }
        if !job_read(job) continue;
        job_finish(job);
        changed = true;
        job_destroy(job);
        remove it;
    }
    return changed;
}

// When the loop has to look again: the next deadline, or soon if a child has closed its pipes but
// is still running. -1 if there is nothing to wait for.
jobs_next_wake :: () -> float64 {
    wake: float64 = -1;
    now := seconds_since_init();
    running := 0;
    for g_jobs if it.running running += 1;
    for g_jobs {
        // Waiting behind another job: that one finishing wakes the loop. Only one that can start now is a reason to wake.
        if !it.running { if job_may_start(it, running) wake = now; continue; }
        if !it.started { wake = now; continue; } // failed to launch: report it
        w := it.deadline;
        if it.process.output.eof && it.process.error.eof w = min(w, now + JOB_POLL);
        if wake < 0 || w < wake wake = w;
    }
    // Spawned children are reaped on the next wake-up; they are detached and do not wake the
    // loop just for their exit (an idle script stays idle while they run).
    return wake;
}

jobs_shutdown :: () {
    for g_jobs {
        if it.started kill_process(*it.process);
        job_destroy(it);
    }
    array_reset(*g_jobs);
    // Detached children outlive us; only release the ones that already finished. The rest are
    // released by the OS when this process exits (deinit would wait for them).
    for g_spawns {
        ok, result := get_process_result(*it.process, 0);
        if ok && (result.type == .EXITED || result.type == .SIGNALED) deinit(*it.process);
        free(it);
    }
    array_reset(*g_spawns);
}

// A string is run by `/bin/sh -c`; a table of strings is one program and its arguments.
proc_args_from_lua :: (L: *Lua.lua_State, idx: s32) -> [..] string {
    args: [..] string;
    if Lua.lua_type(L, idx) == LUA_T_TABLE {
        for 1..cast(s64) Lua.lua_objlen(L, idx) {
            Lua.lua_rawgeti(L, idx, cast(s32) it);
            array_add(*args, copy_string(Lua.to_string(L, -1)));
            Lua.lua_pop(L, 1);
        }
    } else {
        array_add(*args, copy_string("/bin/sh"));
        array_add(*args, copy_string("-c"));
        array_add(*args, copy_string(Lua.check_string(L, idx)));
    }
    return args;
}

proc_args_free :: (args: [..] string) {
    for args free(it);
    array_free(args);
}

// proc.exec(command, [options], callback) -> id
lua_proc_exec :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        args := proc_args_from_lua(L, 1);

        // (command, callback) or (command, options, callback)
        callback_at: s32 = 2;
        options_at: s32 = 0;
        if Lua.lua_type(L, 2) == LUA_T_TABLE { options_at = 2; callback_at = 3; }

        job := New(Job);
        g_job_counter += 1;
        job.id = g_job_counter;
        job.L = L;
        job.args = args;
        job.timeout = 10.0;
        job.max_output = DEFAULT_MAX_OUTPUT;
        if options_at {
            push_table_field(L, options_at, "timeout");
            if Lua.lua_isnumber(L, -1) job.timeout = Lua.lua_tonumber(L, -1);
            Lua.lua_pop(L, 1);
            job.max_output = cast(int) opt_table_int(L, options_at, "max_output", DEFAULT_MAX_OUTPUT);
            job.queue = copy_string(opt_table_string(L, options_at, "queue", ""));
            job.cwd = copy_string(opt_table_string(L, options_at, "cwd", ""));
        }
        if Lua.lua_isfunction(L, callback_at) {
            Lua.lua_pushvalue(L, callback_at);
            job.ref = Lua.luaL_ref(L, LUA_REGISTRYINDEX);
        }
        array_add(*g_jobs, job);
        Lua.lua_pushnumber(L, cast(float64) job.id);
    }
    return 1;
}

// proc.spawn(command, [options]) -> pid (0 if it could not start)
// Starts a detached process: no output capture and no callback. It keeps running if this program exits.
lua_proc_spawn :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        args := proc_args_from_lua(L, 1);
        cwd := "";
        if Lua.lua_type(L, 2) == LUA_T_TABLE {
            cwd = opt_table_string(L, 2, "cwd", "");
        }

        spawn := New(Spawn);
        ok := create_process(*spawn.process, ..args, working_directory = cwd, capture_and_return_output = false, kill_process_if_parent_exits = false);
        proc_args_free(args);
        if !ok {
            free(spawn);
            Lua.lua_pushnumber(L, 0);
            return 1;
        }

        // The child gets end of file on stdin instead of a pipe nobody will write to.
        deinit(*spawn.process.input);
        spawn.pid = cast(s64) spawn.process.pid;
        array_add(*g_spawns, spawn);
        Lua.lua_pushnumber(L, cast(float64) spawn.pid);
    }
    return 1;
}

// proc.cancel(id) -> whether it was still there. Its callback does not run.
lua_proc_cancel :: (L: *Lua.lua_State) -> s32 #c_call {
    found := false;
    push_context {
        id := cast(s64) Lua.luaL_checknumber(L, 1);
        for < g_jobs {
            if it.id != id continue;
            if it.started kill_process(*it.process);
            job_destroy(it);
            remove it;
            found = true;
            break;
        }
        Lua.push_bool(L, found);
    }
    return 1;
}

lua_proc_pending :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context { Lua.lua_pushinteger(L, g_jobs.count); }
    return 1;
}

jobs_bindings_register :: (L: *Lua.lua_State) {
    register_module(L, "proc", .[
        .{ "exec",    lua_proc_exec },
        .{ "spawn",   lua_proc_spawn },
        .{ "cancel",  lua_proc_cancel },
        .{ "pending", lua_proc_pending },
    ]);
}
