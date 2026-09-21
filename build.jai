#run {
    set_build_options_dc(.{ do_output = false });

    w := compiler_create_workspace("kiln");

    options := get_build_options(w);
    options.output_executable_name  = "kiln";
    options.output_path             = #filepath;
    options.use_custom_link_command = true;
    set_optimization(*options, .OPTIMIZED);

    set_build_options(options, w);

    compiler_begin_intercept(w);

    add_build_file(tprint("%kiln.jai", #filepath), w);

    while true {
        message := compiler_wait_for_message();
        if message.kind == {
          case .PHASE;
            phase := cast(*Message_Phase) message;
            if phase.phase == .READY_FOR_CUSTOM_LINK_COMMAND {
                link_with_clang(w, phase, options);
            }
          case .COMPLETE;
            break;
        }
    }

    compiler_end_intercept(w);
}

link_with_clang :: (w: Workspace, phase: *Message_Phase, options: Build_Options) {
    cmd: [..]string;

    array_add(*cmd, "clang", "-o", tprint("%1%2", options.output_path, options.output_executable_name));
    array_add(*cmd, ..phase.compiler_generated_object_files);
    array_add(*cmd, ..phase.support_object_files);
    array_add(*cmd, "-Wl,-dead_strip");

    result := run_command(..cmd);
    if result.exit_code != 0 {
        compiler_report("Linking with clang failed.");
    }

    compiler_custom_link_command_is_complete(w);
}

#import "Basic";
#import "Compiler";
#import "Process";
