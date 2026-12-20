// Horizontal pass of a 9-tap gaussian blur. Use with blur_v.glsl (see smoke.lua).
uniform vec2 resolution;

void main() {
    float weights[5] = float[](0.227027, 0.1945946, 0.1216216, 0.054054, 0.016216);
    vec2 step = vec2(2.0 / resolution.x, 0.0);

    vec4 sum = texture(diffuse_texture, texture_uv) * weights[0];
    for (int i = 1; i < 5; i++) {
        sum += texture(diffuse_texture, texture_uv + step * float(i)) * weights[i];
        sum += texture(diffuse_texture, texture_uv - step * float(i)) * weights[i];
    }
    // The buffer is premultiplied, so blurring it is correct; output must be straight alpha
    result = vertex_color * unpremultiply(sum);
}
