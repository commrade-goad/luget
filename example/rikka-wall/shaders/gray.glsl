// Album art in the same black and white as the rest. The image comes in as `tex`.
uniform sampler2D tex;

void main() {
    vec4 c = texture(tex, texture_uv);
    float g = dot(c.rgb, vec3(0.299, 0.587, 0.114));
    result = vec4(vec3(g), c.a);
}
