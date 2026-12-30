// What luget needs on top of Focus's Simp.

set_projection_scale :: (scale: float) {
    CheckInit();
    if scale == projection_scale  return;
    immediate_flush();
    projection_scale      = scale;
    state.current_shader  = null;  // The next shader set picks up the new projection.
}

immediate_triangle :: (p0: Vector2, p1: Vector2, p2: Vector2, color: Vector4) {
    CheckSpace(3);
    put_vertex(*v[0], p0, color, 0, 0);
    put_vertex(*v[1], p1, color, 0, 0);
    put_vertex(*v[2], p2, color, 0, 0);
}

// `x` and `y` are the start of the baseline in pixels, so glyphs land on whole pixels at any scale.
draw_text_pixels :: (font: *Dynamic_Font, x: s64, y: s64, text: string, color: Vector4) -> width: s64 {
    width := prepare_text(font, text);
    generate_quads_for_prepared_text(font, x, y);

    // Quads come out with y going up; the projection has it going down.
    flip :: (p: *Vector2, baseline: float, scale: float) {
        p.x /= scale;
        p.y = (2*baseline - p.y) / scale;
    }
    for * font.current_quads {
        flip(*it.p0, cast(float) y, projection_scale);
        flip(*it.p1, cast(float) y, projection_scale);
        flip(*it.p2, cast(float) y, projection_scale);
        flip(*it.p3, cast(float) y, projection_scale);
    }

    palette: [1] Vector4;
    palette[0] = color;
    COLOR_MAP = palette;
    draw_generated_quads(font, 0);
    COLOR_MAP = .[];
    return width;
}

texture_destroy :: (texture: *Texture) {
    if !texture.gl_handle  return;
    glDeleteTextures(1, *texture.gl_handle);
    texture.gl_handle = 0;
}

font_has_glyph :: (font: *Dynamic_Font, code: u32) -> bool {
    return FT_Get_Char_Index(font.face, code) != 0;
}

// Whether `path` is a scalable font with a glyph for `code`.
font_file_has_glyph :: (path: *u8, code: u32) -> bool {
    ensure_fonts_are_initted();
    library: FT_Library;
    if FT_Init_FreeType(*library)  return false;
    defer FT_Done_FreeType(library);
    face: FT_Face;
    if FT_New_Face(library, path, 0, *face)  return false;
    defer FT_Done_Face(face);
    return (face.face_flags & FT_FACE_FLAG_SCALABLE) != 0 && FT_Get_Char_Index(face, code) != 0;
}
