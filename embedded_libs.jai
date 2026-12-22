// Lua libraries compiled into the executable.
//
// Every .lua file in example/lib is read at compile time (#run) and stored in the binary, so a
// script can `require("dbus")`, `require("pam")`, ... without shipping those files next to it.
//
// Lookup order of require(name): package.preload (surface), then files next to the script
// (<script dir>/?.lua, /lib/?.lua), then package.path, and only then the embedded libraries. A file
// of the same name next to the script therefore overrides the embedded one.
//
// Embedded libraries are loaded once per process and never hot reloaded: they have no file to watch
// and keep their state (dbus connections, watchers, ffi declarations) across reloads of the script.

Embedded_Lib :: struct {
    name:   string; // "dbus"
    source: string; // the file's text
}

EMBEDDED_LIBS_DIR :: "battery"; // relative to this file

collect_embedded_libs :: () -> [] Embedded_Lib {
    libs: [..] Embedded_Lib;

    dir := tprint("%/%", #filepath, EMBEDDED_LIBS_DIR);
    files := file_list(dir);
    for file: files {
        if !ends_with(file, ".lua") continue;

        text, ok := read_entire_file(file);
        if !ok {
            log_error("embedded_libs: can't read %\n", file);
            continue;
        }

        lib: Embedded_Lib;
        lib.name   = copy_string(path_strip_extension(path_filename(file)));
        lib.source = text;
        array_add(*libs, lib);
    }

    // file_list order depends on the file system; keep the build reproducible.
    for i: 1..libs.count - 1 {
        j := i;
        while j > 0 && embedded_name_less(libs[j].name, libs[j - 1].name) {
            tmp := libs[j];
            libs[j] = libs[j - 1];
            libs[j - 1] = tmp;
            j -= 1;
        }
    }

    return libs;
}

embedded_name_less :: (a: string, b: string) -> bool {
    n := min(a.count, b.count);
    for i: 0..n - 1 {
        if a[i] != b[i] return a[i] < b[i];
    }
    return a.count < b.count;
}

EMBEDDED_LIBS :: #run collect_embedded_libs();

// package.searchers entry: require("x") falls through to here when no file was found.
lua_builtin_searcher :: (L: *Lua.lua_State) -> s32 #c_call {
    push_context {
        name := Lua.check_string(L, 1);
        for lib: EMBEDDED_LIBS {
            if lib.name != name continue;
            chunk_name := tprint("@builtin/%.lua", name);
            // Leaves the loader function on the stack, or the error message if it does not compile.
            Lua.luaL_loadbuffer(L, lib.source.data, cast(u64) lib.source.count, temp_c_string(chunk_name));
            return 1;
        }
        message := tprint("\n\tno embedded library '%'", name);
        Lua.lua_pushlstring(L, message.data, cast(u64) message.count);
    }
    return 1;
}

install_embedded_libs :: (L: *Lua.lua_State) {
    Lua.lua_pushcclosure(L, lua_builtin_searcher, 0);
    Lua.lua_setglobal(L, "__builtin_searcher");
    // Appended last, so files next to the script and package.path win.
    code := "local t = package.searchers or package.loaders; t[#t + 1] = __builtin_searcher; __builtin_searcher = nil";
    ok, err := Lua.do_string(L, code, "@embedded_libs");
    if !ok log_error("Failed to install the embedded library searcher: %\n", err);
}
