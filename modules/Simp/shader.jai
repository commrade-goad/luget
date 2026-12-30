#scope_export

Shader :: struct {
    using platform: Shader_Platform;
}

Extra_Draw_Info :: struct {
    is_background := false;  // This doesn't currently have any effect on drawing, but could be extended in future.
    is_translucent_on_the_right := false;
}

// luget: the origin is the top-left corner, and one unit is `projection_scale` pixels.
set_projection :: () {
    width, height := render_target_size();
    shader := context.simp.current_shader;
    if !shader  return;
    set_parameter(shader, "projection", projection_matrix(width, height));
}

render_target_size :: () -> s32, s32 {
    CheckInit();
    t := context.simp.texture_render_target;
    if t  return t.width, t.height;
    c := *context.simp.current_window_info;
    return c.window_width, c.window_height;
}

projection_matrix :: (width: s32, height: s32) -> Matrix4 {
    m := orthographic_projection_matrix(0, width / projection_scale, height / projection_scale, 0, -1.0, 1.0);
    return m;
}

projection_scale: float = 1;

set_shader_for_color :: (enable_blend := false, $extra_draw_info := Extra_Draw_Info.{}) {
    CheckInit();
    shader := ifx enable_blend then *shader_color_with_blend else *shader_color;
    if state.current_shader != shader {
        immediate_set_shader(shader);
        set_projection();
    }
}

set_shader_for_text :: () {
    CheckInit();
    target_shader: *Shader = ---;
    if #complete font_anti_aliasing == {
        case .lcd;      target_shader = *shader_text_lcd;
        case .normal;   target_shader = *shader_text_normal;
    }
    if state.current_shader != target_shader {
        immediate_set_shader(target_shader);
        set_projection();
    }
}

set_shader_for_images :: (texture: *Texture) {
    CheckInit();
    immediate_flush();
    if state.current_shader != *shader_sprite {
        immediate_set_shader(*shader_sprite);
        set_projection();
    }

    immediate_set_texture(texture);
}

set_shader_for_rects :: ($extra_draw_info := Extra_Draw_Info.{}) {
    CheckInit();
    if state.current_shader != *shader_rounded_rect {
        immediate_set_shader(*shader_rounded_rect);
        set_projection();
    }
}

set_shader_for_gradient :: (rect: Vector4, mode: u8, value: float) {
    CheckInit();
    immediate_set_shader(*shader_gradient);
    set_projection();
    loc := get_uniform_location(shader_gradient.gl_handle, "rect");
    glUniform4f(loc, rect.x, rect.y, rect.z, rect.w);
    loc = get_uniform_location(shader_gradient.gl_handle, "mode");
    glUniform1i(loc, mode);
    loc = get_uniform_location(shader_gradient.gl_handle, "value");
    glUniform1f(loc, value);
}


shader_sprite:            Shader;
shader_text_lcd:          Shader;
shader_text_normal:       Shader;
shader_color:             Shader;
shader_color_with_blend:  Shader;
shader_rounded_rect:      Shader;
shader_gradient:          Shader;
