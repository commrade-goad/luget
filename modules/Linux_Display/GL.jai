// The OpenGL loader from the Focus editor (GPL-3, see LICENSE.focus), without its EGL and GLX parts.
#module_parameters(DUMP_GL_ERRORS := false, ENABLE_ALL_EXTENSIONS := false);

gl_procs: GL_Procs;

GetProcAddressFunction :: #type (proc: *u8) -> *void #c_call;

DumpGLErrors :: inline (tag: string, loc := #caller_location) -> bool {
    return false;
}

gl_load :: (procs: *GL_Procs, GetProcAddress: GetProcAddressFunction) {
    info_struct := type_info(GL_Procs);

    dest_bytes := cast(*u8) procs;
    table := get_type_table();

    procs.glGetIntegerv = xx GetProcAddress("glGetIntegerv");
    procs.glGetString   = xx GetProcAddress("glGetString");
    procs.glGetStringi  = xx GetProcAddress("glGetStringi");
    gl_version_major, gl_version_minor := gl_get_version(procs);
    if gl_version_major == 0 return;

    for * info_struct.members {
        if it.flags & .CONSTANT continue;

        is_intentional_void_pointer := cast(bool)(it.flags & .PROCEDURE_WITH_VOID_POINTER_TYPE_INFO);
        if (it.type.type == .PROCEDURE) || is_intentional_void_pointer {
            ptype := cast(*Type_Info_Procedure) it.type;

            if !is_intentional_void_pointer {
                assert ((ptype.procedure_flags & .IS_ELSEWHERE) != 0,
                        "Proc '%' is not elsewhere! (member_address %, type_address %, procedure_flags = %, % arguments, % returns, index = %)",
                        it.name, it, ptype, formatInt(ptype.procedure_flags, base=16), ptype.argument_types.count, ptype.return_types.count,
                        array_find(table, it.type));
            }

            c_string := it.name.data;

            address := cast(generic_c_call) GetProcAddress(c_string);
            dest := cast(*generic_c_call) (dest_bytes + it.offset_in_bytes);
            dest.* = address;
        } else if it.type.type == .BOOL {
            value := false;

            if begins_with(it.name, "GL_VERSION_") {
                major, minor := gl_parse_version(it.name);
                value = ((gl_version_major >= major) || (gl_version_major == major && gl_version_minor >= minor));
            } else if begins_with(it.name, "GL_") || begins_with(it.name, "WGL_") || begins_with(it.name, "GLX_") {
                value = gl_supports_extension(procs, it.name);
            } else {
                assert(false, "Unexpected variable '%' in GL struct.", it.name);
            }

            if value {
                dest := cast(*bool) (dest_bytes + it.offset_in_bytes);
                dest.* = value;
            }
        } else {
            if !begins_with(it.name, "gl_version_") {
                builder: String_Builder;
                print_type_to_builder(*builder, it.type);
                type_string := builder_to_string(*builder);
                defer free(type_string);

                assert(false, "Unexpected variable '%' in GL struct. (The type was: %).", it.name, type_string);
            }
        }
    }

    procs.gl_version_major = gl_version_major;
    procs.gl_version_minor = gl_version_minor;
}

#scope_file
#import "Basic";
#import "String";
#import "POSIX";
#import "Compiler";

#if ENABLE_ALL_EXTENSIONS {
    #load "GL_full.jai";  // Compatibility + All extensions
} else {
    #load "GL_core.jai"; // Core + Some extensions
}

generic_c_call :: #type () #c_call;

gl_parse_version :: (version: string) -> major:s32, minor:s32 {
    major, minor : s32;
    scan2(version, "GL_VERSION_%_%", *major, *minor);
    return major, minor;
}

gl_get_version :: (using procs: *GL_Procs) -> major:s32, minor:s32 {
    major, minor: s32;

    if GL_VERSION_3_0 {
        assert(glGetIntegerv != null);
        glGetIntegerv(GL_MAJOR_VERSION, *major);
        glGetIntegerv(GL_MINOR_VERSION, *minor);
    } else {
        assert(glGetString != null);
        version_string := glGetString(GL_VERSION);
        if !version_string return major, minor;
        scan2(to_string(version_string), "%.%", *major, *minor);
    }

    return major, minor;
}

gl_supports_extension :: (using procs: *GL_Procs, ext: string) -> bool {
    if GL_VERSION_3_0 {
        num: s32 = 0;
        assert(glGetIntegerv != null);
        glGetIntegerv(GL_NUM_EXTENSIONS, *num);
        for 0..num-1 {
            exti := to_string(glGetStringi(GL_EXTENSIONS, xx it));
            if ext == exti return true;
        }
        return false;
    } else {
        extn := to_string(glGetString(GL_EXTENSIONS));
        return contains(extn, ext);
    }
}
