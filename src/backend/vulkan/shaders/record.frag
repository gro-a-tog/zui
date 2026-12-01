#version 450

// Colors one pixel of a `scene.Record`. The output is premultiplied, for
// blending with source `ONE` and destination `ONE_MINUS_SRC_ALPHA`.
//
// `record.vert` describes what each input holds.

layout(set = 0, binding = 0) uniform sampler2DArray a8;
layout(set = 0, binding = 1) uniform sampler2DArray rgba8;

layout(location = 0) in vec2 texel;
layout(location = 1) flat in vec4 texel_bounds;
layout(location = 2) flat in vec4 outer;
layout(location = 3) flat in vec4 inner;
layout(location = 4) flat in vec4 radii;
layout(location = 5) flat in vec4 widths;
layout(location = 6) flat in vec2 limits;
layout(location = 7) flat in vec4 fill;
layout(location = 8) flat in vec4 band;
layout(location = 9) flat in uint record_kind;
layout(location = 10) flat in float layer;

layout(location = 0) out vec4 pixel;

const uint kind_quad = 0;
const uint kind_glyph = 1;

// The radius of the corner in the quadrant that `p` is in, where `p` is
// measured from the center of the rectangle.
float cornerRadius(vec2 p) {
    return p.x < 0.0
        ? (p.y < 0.0 ? radii.x : radii.w)
        : (p.y < 0.0 ? radii.y : radii.z);
}

// The signed distance from a point to the edge of a rectangle near one of
// its corners, negative inside. `from_corner` is the vector from that corner
// to the point, positive on each axis where the point is past the edge, and
// `corner_radii` are the two radii of the ellipse that rounds the corner.
float cornerDistance(vec2 from_corner, vec2 corner_radii) {
    float straight = max(from_corner.x, from_corner.y);
    if (min(corner_radii.x, corner_radii.y) <= 0.0) {
        return length(max(from_corner, 0.0)) + min(straight, 0.0);
    }
    vec2 from_center = from_corner + corner_radii;
    if (min(from_center.x, from_center.y) <= 0.0) return straight;
    // An ellipse has no closed-form distance. This is its implicit function
    // divided by the length of its gradient, which is exact for a circle and
    // has a slope of one at the edge of any ellipse, so the edge is
    // antialiased over one pixel all the way around.
    float k0 = length(from_center / corner_radii);
    float k1 = length(from_center / (corner_radii * corner_radii));
    // Far inside a thin ellipse the estimate runs deeper than the rectangle
    // itself, which bounds it.
    return max(k0 * (k0 - 1.0) / k1, straight);
}

void main() {
    if (record_kind == kind_quad) {
        vec2 from_outer = gl_FragCoord.xy - outer.xy;
        float outer_distance = cornerDistance(
            abs(from_outer) - outer.zw, vec2(cornerRadius(from_outer)));
        float outer_coverage = clamp(0.5 - outer_distance, 0.0, limits.x);

        // What the border surrounds: the rectangle moved in by the width of
        // each side, with each corner's radius less the two widths that
        // meet there.
        vec2 from_inner = gl_FragCoord.xy - inner.xy;
        vec2 width = vec2(
            from_inner.x < 0.0 ? widths.w : widths.y,
            from_inner.y < 0.0 ? widths.x : widths.z);
        float inner_distance = cornerDistance(
            abs(from_inner) - inner.zw, max(cornerRadius(from_inner) - width, 0.0));
        float inner_coverage = clamp(
            0.5 - inner_distance, 0.0, min(limits.y, outer_coverage));

        pixel = fill * inner_coverage + band * (outer_coverage - inner_coverage);
    } else {
        vec2 at = clamp(texel, texel_bounds.xy, texel_bounds.zw);
        // The atlases have one level, and naming it keeps the lookup free of
        // derivatives, which are undefined inside a branch.
        if (record_kind == kind_glyph) {
            vec3 uv = vec3(at / vec2(textureSize(a8, 0).xy), layer);
            pixel = fill * textureLod(a8, uv, 0.0).r;
        } else {
            vec3 uv = vec3(at / vec2(textureSize(rgba8, 0).xy), layer);
            vec4 straight = textureLod(rgba8, uv, 0.0);
            pixel = fill * vec4(straight.rgb * straight.a, straight.a);
        }
    }
}
