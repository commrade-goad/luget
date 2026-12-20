#import "Basic";
#import "Compiler";
#import "String";
#import "Process";

OUTPUT_NAME :: "antest";

operator == :: (a: string, b: string) -> bool {
    return equal(a, b);
}

#run {
    set_working_directory(#filepath);
    options := get_build_options();
    cmdline := options.compile_time_command_line;
    options.output_executable_name = "first";
    set_build_options(options);
    run := false;
    optimize := false;

    for cmdline {
        if it == "run" {
            run = true;
        } else if it == "opt" {
            optimize = true;
        }
    }

    w := compiler_create_workspace("Main Program");
    if !w {
        print("ERROR: Workspace creation failed.\n");
        return;
    }

    target_options := get_build_options(w);
    target_options.output_executable_name = OUTPUT_NAME;
    if optimize {
        set_optimization(*target_options, .OPTIMIZED);
    }
    set_build_options(target_options, w);

    // TODO Refactor to use for loops or something idk... for now its good enought
    add_build_file("main.jai", w);
    set_build_options_dc(.{ do_output = false });

    compiler_begin_intercept(w);
    while true {
        message := compiler_wait_for_message();
        if !message break;

        if message.kind == .COMPLETE {
            complete := cast(*Message_Complete) message;
            if complete.error_code != .NONE {
                print("Workspace compilation: %\n", complete.error_code);
            } else {
                if run {
                    result, out, err := run_command(tprint("./%", OUTPUT_NAME), capture_and_return_output = false);
                    if (err) {
                        print("Failed to run the process: %\n", err);
                    }
                }
            }
            break;
        }
    }

    compiler_end_intercept(w);
}
