#version 450

layout(location = 0) in vec4 v_color;
layout(location = 1) in vec2 v_texel;
layout(location = 2) flat in uint v_kind;
layout(location = 3) flat in uint v_page;

layout(push_constant) uniform Push {
    vec2 viewport;
    vec2 offset;
    float scale;
    float opacity;
} push;

layout(set = 0, binding = 0) uniform sampler2DArray atlas_a8;
layout(set = 0, binding = 1) uniform sampler2DArray atlas_rgba8;

layout(location = 0) out vec4 out_color;

const uint kind_glyph = 1u;
const uint kind_image = 2u;

void main() {
    // Straight alpha until the last line.
    vec4 result = v_color;
    if (v_kind == kind_glyph) {
        vec2 uv = v_texel / vec2(textureSize(atlas_a8, 0).xy);
        result.a *= texture(atlas_a8, vec3(uv, v_page)).r;
    } else if (v_kind == kind_image) {
        vec2 uv = v_texel / vec2(textureSize(atlas_rgba8, 0).xy);
        result *= texture(atlas_rgba8, vec3(uv, v_page));
    }
    result.a *= push.opacity;
    out_color = vec4(result.rgb * result.a, result.a);
}
