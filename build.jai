#run {
    set_build_options_dc(.{ do_output = false });
    w := compiler_create_workspace("kiln");
    options := get_build_options(w);
    options.output_executable_name = "kiln";
    options.output_path            = #filepath;
    set_optimization(*options, .OPTIMIZED);
    set_build_options(options, w);
    add_build_file(tprint("%kiln.jai", #filepath), w);
}

#import "Basic";
#import "Compiler";
