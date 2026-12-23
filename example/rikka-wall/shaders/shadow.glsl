// The soft dark shadow behind the subject: a blur of the picture's alpha, drawn black at 35%.
// Ported from luawall's blur.glsl. The picture comes in as `tex`; draw it with draw.shader_rect over the
// same rectangle as the picture itself.
uniform sampler2D tex;
uniform float radius_px;   // how far the shadow reaches, in screen pixels

void main() {
    const int TAPS = 32;
    const float GOLDEN_ANGLE = 2.39996323;

    vec2 px = fwidth(texture_uv);   // one screen pixel, in texture coordinates

    // Per-pixel rotation (interleaved gradient noise) so the 32 taps leave no banding
    float noise = fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))));
    float angle = noise * 6.2831853;
    mat2 rot = mat2(cos(angle), -sin(angle), sin(angle), cos(angle));

    float sum = 0.0;
    float total_weight = 0.0;
    for (int i = 0; i < TAPS; i++) {
        float t = sqrt((float(i) + 0.5) / float(TAPS));
        float r = t * radius_px;
        float theta = float(i) * GOLDEN_ANGLE;
        float weight = exp(-3.5 * t * t);              // Gaussian falloff: the edge dissolves
        vec2 dir = rot * vec2(cos(theta), sin(theta));
        vec2 sample_uv = clamp(texture_uv + dir * r * px, 0.001, 0.999);
        sum += texture(tex, sample_uv).a * weight;     // premultiplied: alpha is all we need
        total_weight += weight;
    }

    float opacity = 0.35;
    result = vec4(0.0, 0.0, 0.0, (sum / total_weight) * opacity);
}
