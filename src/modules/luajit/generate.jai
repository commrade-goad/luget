#import "Basic";
#import "Compiler";
#import "Bindings_Generator";

LUAJIT_DIR :: "./LuaJIT/src/";

#run {
    set_build_options_dc(.{do_output = false});
    if !generate_luajit_bindings() {
        compiler_set_workspace_status(.FAILED);
    }
}

generate_luajit_bindings :: () -> bool {
    opts: Generate_Bindings_Options;

    array_add(*opts.include_paths, LUAJIT_DIR);
    array_add(*opts.libpaths,      LUAJIT_DIR);
    array_add(*opts.libnames,      "libluajit"); // matches libluajit.a

    array_add(*opts.source_files,
        tprint("%/lua.h",     LUAJIT_DIR),
        tprint("%/lualib.h",  LUAJIT_DIR),
        tprint("%/lauxlib.h", LUAJIT_DIR),
    );

    // LuaJIT static lib on Linux usually needs libm / libdl (and gcc_s or similar if needed)
    array_add(*opts.extra_clang_arguments, "-xc");

    opts.auto_detect_enum_prefixes          = false;
    opts.log_stripped_declarations          = false;
    opts.generate_compile_time_struct_checks = false;

    return generate_bindings(opts, "luajit.jai");
}

