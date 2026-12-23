RELOAD_POLL_SECONDS :: 0.1;

Script :: struct {
    path:        string;
    modtime:     Apollo_Time;
    initialized: bool;
    error_shown: bool;
}

Required_File :: struct {
    name:    string;
    path:    string;
    modtime: Apollo_Time;
    seen:    bool;
}

g_required_files: [..] Required_File;

REQUIRE_WRAPPER_LUA :: #string LUA
do
    local ffi = require("ffi")
    local real_cdef = ffi.cdef
    local declared = {}
    ffi.cdef = function(def, ...)
        if select("#", ...) == 0 and type(def) == "string" then
            if declared[def] then return end
            local ok, err = pcall(real_cdef, def)
            if not ok then
                if tostring(err):find("redefine", 1, true) then
                    err = tostring(err) .. "\n(an ffi.cdef changed after it was declared; hot reload cannot redeclare C types, restart the program)"
                end
                error(err, 2)
            end
            declared[def] = true
            return
        end
        return real_cdef(def, ...)
    end
end

local __orig_require = require
local __loading = {}      -- names of the modules being loaded right now (innermost last)
local __dependents = {}   -- __dependents[name][parent] = true: parent required name

function __require_invalidate(name, seen)
    seen = seen or {}
    if seen[name] then return end
    seen[name] = true
    package.loaded[name] = nil
    local parents = __dependents[name]
    if parents then
        for parent in pairs(parents) do __require_invalidate(parent, seen) end
    end
end

function require(name)
    local parent = __loading[#__loading]
    if parent and type(name) == "string" then
        local parents = __dependents[name]
        if not parents then parents = {}; __dependents[name] = parents end
        parents[parent] = true
    end

    local path = nil
    if type(name) == "string" and package.preload[name] == nil and package.searchpath then
        path = package.searchpath(name, package.path)
    end
    local loaded_before = package.loaded[name] ~= nil

    __loading[#__loading + 1] = name
    local ok, result = pcall(__orig_require, name)
    __loading[#__loading] = nil
    if not ok then error(result, 0) end

    if path ~= nil then
        __require_loaded(name, path, loaded_before)
    end
    return result
end
LUA;

lua_require_loaded :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        name := Lua.check_string(L, 1);
        path := Lua.check_string(L, 2);
        loaded_before := Lua.to_bool(L, 3);

        for *r: g_required_files {
            if r.name == name {
                r.seen = true;
                if r.path != path {
                    free(r.path);
                    r.path = copy_string(path);
                }
                if !loaded_before {
                    modtime, size, exists := file_modtime_and_size(r.path);
                    if exists && size > 0 r.modtime = modtime;
                }
                return 0;
            }
        }

        r: Required_File;
        r.name = copy_string(name);
        r.path = copy_string(path);
        r.seen = true;
        modtime, size, exists := file_modtime_and_size(r.path);
        if exists && size > 0 r.modtime = modtime;
        array_add(*g_required_files, r);
    }
    return 0;
}

install_require_wrapper :: (L: *Lua.lua_State) {
    Lua.lua_pushcclosure(L, lua_require_loaded, 0);
    Lua.lua_setglobal(L, "__require_loaded");
    ok, err := Lua.do_string(L, REQUIRE_WRAPPER_LUA, "@require_wrapper.lua");
    if !ok log_error("Failed to install require wrapper: %\n", err);
}

// True while package.loaded still holds the module.
lua_module_loaded :: (L: *Lua.lua_State, name: string) -> bool {
    loaded := false;
    Lua.lua_getglobal(L, "package");
    if Lua.lua_type(L, -1) == LUA_T_TABLE {
        push_table_field(L, -1, "loaded");
        if Lua.lua_type(L, -1) == LUA_T_TABLE {
            push_table_field(L, -1, name);
            loaded = Lua.lua_type(L, -1) != LUA_T_NIL;
            Lua.lua_pop(L, 1);
        }
        Lua.lua_pop(L, 1);
    }
    Lua.lua_pop(L, 1);
    return loaded;
}

invalidate_lua_module :: (L: *Lua.lua_State, name: string) {
    Lua.lua_getglobal(L, "__require_invalidate");
    if !Lua.lua_isfunction(L, -1) {
        Lua.lua_pop(L, 1);
        return;
    }
    Lua.lua_pushlstring(L, name.data, cast(u64) name.count);
    if Lua.lua_pcall(L, 1, 0, 0) != Lua.LUA_OK {
        log_error("require: %\n", Lua.to_string(L, -1));
        Lua.lua_pop(L, 1);
    }
}

script_report_error :: (script: *Script, where: string, err: string) {
    error_set(where, err);
    g_call_failed = true;
    if script.error_shown return;
    script.error_shown = true;
    log_error("Lua error in %: %\n", where, err);
}

g_script_dir: string;

resolve_path :: (path: string) -> string {
    if !path.count || path[0] == #char "/" || !g_script_dir.count return path;
    candidate := tprint("%/%", g_script_dir, path);
    if file_exists(candidate) return candidate;
    return path;
}

// Lets `require("x")` find x.lua next to the script, and in its lib/ directory.
set_package_path :: (L: *Lua.lua_State) {
    if !g_script_dir.count return;
    // The directory goes in as a value, not as source text: it may hold quotes or backslashes.
    Lua.lua_pushlstring(L, g_script_dir.data, cast(u64) g_script_dir.count);
    Lua.lua_setglobal(L, "__script_dir");
    code := "local d = __script_dir; __script_dir = nil; package.path = d .. '/?.lua;' .. d .. '/?/init.lua;' .. d .. '/lib/?.lua;' .. package.path";
    ok, err := Lua.do_string(L, code, "@package_path");
    if !ok log_error("package.path: %\n", err);
}

script_load :: (L: *Lua.lua_State, script: *Script) -> bool {
    for *r: g_required_files r.seen = false;

    ok, err := Lua.do_file(L, script.path);
    Lua.lua_settop(L, 0);
    if !ok {
        script.error_shown = false;
        script_report_error(script, script.path, err);
        return false;
    }

    i := 0;
    while i < g_required_files.count {
        r := g_required_files[i];
        if !r.seen && !lua_module_loaded(L, r.name) {
            free(r.name);
            free(r.path);
            g_required_files[i] = g_required_files[g_required_files.count - 1];
            g_required_files.count -= 1;
        } else {
            i += 1;
        }
    }

    script.error_shown = false;
    error_clear();
    return true;
}

script_call :: (L: *Lua.lua_State, script: *Script, name: string, dt: float64 = -1.0) -> bool {
    Lua.lua_getglobal(L, name);
    if !Lua.lua_isfunction(L, -1) {
        Lua.lua_pop(L, 1);
        return false;
    }

    nargs: s32 = 0;
    if dt >= 0 {
        Lua.lua_pushnumber(L, dt);
        nargs = 1;
    }

    if Lua.lua_pcall(L, nargs, 0, 0) != Lua.LUA_OK {
        err := Lua.to_string(L, -1);
        Lua.lua_pop(L, 1);
        script_report_error(script, name, err);
    }
    return true;
}

watch_script :: (script: *Script) {
    watch_path(script.path);
    for g_required_files watch_path(it.path);
}

script_changed :: (L: *Lua.lua_State, script: *Script) -> bool {
    changed := false;

    modtime, size, exists := file_modtime_and_size(script.path);
    // Ignore the brief empty/truncated state some editors produce while saving.
    if exists && size > 0 && compare_apollo_times(modtime, script.modtime) != 0 {
        script.modtime = modtime;
        changed = true;
    }

    // Only the modules whose file changed (and the modules requiring them) are loaded again. When
    // just the script changed, every module keeps its state and `require` returns it as it was.
    for *r: g_required_files {
        m, sz, ex := file_modtime_and_size(r.path);
        if !ex || sz == 0 continue;
        if compare_apollo_times(m, r.modtime) == 0 continue;
        r.modtime = m;
        changed = true;
        invalidate_lua_module(L, r.name);
    }

    return changed;
}
