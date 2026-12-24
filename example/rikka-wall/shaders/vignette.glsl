// The popup's backdrop: white, 94% opaque in the middle and fading to nothing toward the edges and
// corners, so the desktop shows through around the rim. Draw it with draw.shader_rect over the window.
void main() {
    vec2 p = (texture_uv - 0.5) * 2.0;          // 0 at the center, 1 at the edges, ~1.41 in the corners
    float fade = smoothstep(1.6, 0.92, length(p));
    result = vec4(1.0, 1.0, 1.0, 0.94 * fade);
}
