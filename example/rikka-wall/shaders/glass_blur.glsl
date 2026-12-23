// Frosted glass blur of the wallpaper cutout, composited over white so transparent pixels stay white.
// Draw it clipped to the password box over the same rectangle as the wallpaper itself.
uniform sampler2D tex;
uniform float radius_px;   // blur radius in screen pixels

void main() {
    const int TAPS = 32;
    const float GOLDEN_ANGLE = 2.39996323;

    vec2 px = fwidth(texture_uv);

    // Per-pixel rotation (interleaved gradient noise) to avoid banding
    float noise = fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))));
    float angle = noise * 6.2831853;
    mat2 rot = mat2(cos(angle), -sin(angle), sin(angle), cos(angle));

    vec3 sum = vec3(0.0);
    float total_weight = 0.0;
    for (int i = 0; i < TAPS; i++) {
        float t = sqrt((float(i) + 0.5) / float(TAPS));
        float r = t * radius_px;
        float theta = float(i) * GOLDEN_ANGLE;
        float weight = exp(-3.5 * t * t);
        vec2 dir = rot * vec2(cos(theta), sin(theta));
        vec2 sample_uv = clamp(texture_uv + dir * r * px, 0.001, 0.999);
        vec4 c = texture(tex, sample_uv);
        sum += mix(vec3(1.0), c.rgb, c.a) * weight;
        total_weight += weight;
    }

    result = vec4(sum / total_weight, 1.0);
}