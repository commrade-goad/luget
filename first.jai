// jacket jaic first.jai [- release bindings run]
//
// `bindings` regenerates modules/Wayland/bindings.jai from the protocol XML; it also
// happens when it is missing or wayland-protocols has changed version.
#import "Basic";
#import "Compiler";
#import "File";
#import "File_Utilities";
#import "Process";
#import "String";

#load "modules/Wayland/generate.jai";

#run build();

build :: () {
    set_build_options_dc(.{do_output=false});
    set_working_directory(#filepath);

    release, regenerate, run_after: bool;
    for get_build_options().compile_time_command_line {
        if it == {
            case "release";  release    = true;
            case "bindings"; regenerate = true;
            case "run";      run_after  = true;
            case;            compiler_report(tprint("Unknown argument '%'.", it));
        }
    }

    core      := pkg_config("--variable=pkgdatadir", "wayland-scanner");
    protocols := pkg_config("--variable=pkgdatadir", "wayland-protocols");
    xml := string.[
        tprint("%/wayland.xml", core),
        tprint("%/stable/xdg-shell/xdg-shell.xml", protocols),
        tprint("%/stable/viewporter/viewporter.xml", protocols),
        tprint("%/staging/fractional-scale/fractional-scale-v1.xml", protocols),
        "protocols/wlr-layer-shell-unstable-v1.xml",
        tprint("%/unstable/xdg-output/xdg-output-unstable-v1.xml", protocols),
        tprint("%/unstable/tablet/tablet-unstable-v2.xml", protocols),  // cursor-shape refers to it.
        tprint("%/staging/cursor-shape/cursor-shape-v1.xml", protocols),
        tprint("%/unstable/text-input/text-input-unstable-v3.xml", protocols),
        tprint("%/staging/ext-data-control/ext-data-control-v1.xml", protocols),
        tprint("%/staging/ext-workspace/ext-workspace-v1.xml", protocols),
        tprint("%/staging/ext-idle-notify/ext-idle-notify-v1.xml", protocols),
        tprint("%/unstable/idle-inhibit/idle-inhibit-unstable-v1.xml", protocols),
        tprint("%/staging/ext-session-lock/ext-session-lock-v1.xml", protocols),
    ];

    // Changes when the protocols or their version do.
    version := tprint("% %", pkg_config("--modversion", "wayland-protocols"), xml.count);
    stamp   := read_entire_file("modules/Wayland/bindings.stamp", log_errors=false);
    if regenerate || stamp != version || !file_exists("modules/Wayland/bindings.jai") {
        if !generate_wayland_bindings(xml, "modules/Wayland/bindings.jai")  compiler_report("Bindings generation failed.");
        write_entire_file("modules/Wayland/bindings.stamp", version);
    }

    w := compiler_create_workspace("luget");
    options := get_build_options(w);
    options.output_type            = .EXECUTABLE;
    options.output_executable_name = "luget";
    options.output_path            = tprint("%build/", #filepath);
    if release  set_optimization(*options, .OPTIMIZED);
    make_directory_if_it_does_not_exist(options.output_path, recursive=true);

    import_path: [..] string;
    array_add(*import_path, tprint("%modules", #filepath));
    array_add(*import_path, ..options.import_path);
    options.import_path = import_path;

    set_build_options(options, w);
    add_build_file(tprint("%src/main.jai", #filepath), w);

    if run_after  run_command(tprint("%build/luget", #filepath));
}

pkg_config :: (args: .. string) -> string {
    command: [..] string;
    array_add(*command, "pkg-config");
    array_add(*command, ..args);
    result, output, errors := run_command(..command, capture_and_return_output=true);
    if result.exit_code  compiler_report(tprint("pkg-config failed: %", errors));
    return trim(output);
}
