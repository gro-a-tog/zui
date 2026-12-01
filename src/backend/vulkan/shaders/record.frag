#version 450
#extension GL_EXT_terminate_invocation : require

// Colors one pixel of a `scene.Record`. The output is premultiplied, for
// blending with source `ONE` and destination `ONE_MINUS_SRC_ALPHA`.
//
// `record.vert` describes what each input holds, and `is_projective` and
// `planes`.

layout(constant_id = 0) const bool is_projective = false;

layout(set = 0, binding = 0) uniform sampler2DArray a8;
layout(set = 0, binding = 1) uniform sampler2DArray rgba8;
layout(std430, set = 0, binding = 2) readonly buffer Planes {
    vec4 planes[];
};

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
layout(location = 11) in float along;
layout(location = 12) flat in vec4 fill_end;
layout(location = 13) flat in vec4 band_end;
layout(location = 14) flat in uvec2 cuts;
layout(location = 15) in vec2 plane;

layout(location = 0) out vec4 pixel;

const uint kind_quad = 0;
const uint kind_glyph = 1;
const uint kind_shadow = 3;
const uint kind_gradient = 4;

// gpui's approximation of the error function, good to about one part in ten
// thousand.
float erf7(float value) {
    float x = clamp(value, -10.0, 10.0) * (2.0 / sqrt(3.14159265358979));
    float xx = x * x;
    float y = x + (0.24295 + (0.03395 + 0.0104 * xx) * xx) * (x * xx);
    return y / sqrt(1.0 + y * y);
}

// The radius of the corner in the quadrant that `p` is in, where `p` is
// measured from the center of the rectangle.
float cornerRadius(vec2 p) {
    return p.x < 0.0
        ? (p.y < 0.0 ? radii.x : radii.w)
        : (p.y < 0.0 ? radii.y : radii.z);
}

// The share of a pixel that a rectangle with rounded corners covers, near
// one of its corners. `from_corner` is the vector from that corner to the
// pixel's center, positive on each axis where the center is past the edge,
// `corner_radii` are the two radii of the ellipse that rounds the corner,
// `half_size` is half the rectangle's size, and `limit` is the most of a
// pixel the rectangle can cover.
float coverage(vec2 from_corner, vec2 corner_radii, vec2 half_size, float limit) {
    // Along each axis, no more of the pixel than the rectangle spans.
    vec2 span = clamp(2.0 * half_size, 0.0, 1.0);
    vec2 from_center = from_corner + corner_radii;
    if (min(corner_radii.x, corner_radii.y) > 0.0 && min(from_center.x, from_center.y) > 0.0) {
        // An ellipse has no closed-form distance. This is its implicit
        // function divided by the length of its gradient, which is exact
        // for a circle and has a slope of one at the edge of any ellipse,
        // so the edge is antialiased over one pixel all the way around.
        float k0 = length(from_center / corner_radii);
        float k1 = length(from_center / (corner_radii * corner_radii));
        // Far inside a thin ellipse the estimate runs deeper than the
        // rectangle itself, which bounds it.
        float distance = max(k0 * (k0 - 1.0) / k1, max(from_corner.x, from_corner.y));
        return clamp(0.5 - distance, 0.0, limit);
    }
    // Away from an arc the shape is a rectangle, and the share of a pixel
    // it covers is its share along one axis times its share along the
    // other. That holds where two edges cross the pixel as well as where
    // one does, and where both edges of one axis do.
    vec2 along = clamp(0.5 - from_corner, vec2(0.0), span);
    return along.x * along.y;
}

// The share of a pixel that a rectangle with rounded corners covers, in a
// plane of a 3D context. `p` is the point of the plane from the
// rectangle's center, in the plane's device pixels, and `dx` and `dy` are
// how far that point moves for a step of one device pixel across and down
// the screen: the Jacobian of the inverse map, as the screen derivatives
// measure it. The distance to the edge is
// measured in the plane and turned into device pixels along the direction
// it grows fastest, and no rectangle covers more of a pixel than it is
// wide on screen.
float coverageInPlane(vec2 p, vec2 half_size, float radius, vec2 dx, vec2 dy) {
    if (min(half_size.x, half_size.y) <= 0.0) return 0.0;
    vec2 s = vec2(p.x < 0.0 ? -1.0 : 1.0, p.y < 0.0 ? -1.0 : 1.0);
    vec2 q = abs(p) - half_size + radius;
    float d;
    vec2 g;
    if (q.x > 0.0 && q.y > 0.0) {
        float l = length(q);
        d = l - radius;
        g = s * q / l;
    } else if (q.x > q.y) {
        d = q.x - radius;
        g = vec2(s.x, 0.0);
    } else {
        d = q.y - radius;
        g = vec2(0.0, s.y);
    }
    float per_pixel = max(length(vec2(dot(g, dx), dot(g, dy))), 1e-6);
    float limit_x = clamp(2.0 * half_size.x / max(length(vec2(dx.x, dy.x)), 1e-6), 0.0, 1.0);
    float limit_y = clamp(2.0 * half_size.y / max(length(vec2(dx.y, dy.y)), 1e-6), 0.0, 1.0);
    return min(clamp(0.5 - d / per_pixel, 0.0, 1.0), limit_x * limit_y);
}

void main() {
    vec2 at_pixel = gl_FragCoord.xy;
    vec2 dx = vec2(0.0);
    vec2 dy = vec2(0.0);
    if (is_projective) {
        // The point of the plane under the center of the pixel, and how far
        // it moves for a step of one device pixel across and down the
        // screen: its difference from the point of the neighboring pixel.
        // The map bends between the two, so where a plane is seen nearly
        // edge on, an edge's smoothing strays a few steps of 255 from what
        // the Jacobian at the center gives. The inverse map would give that
        // and costs the GPU more, as `docs/research/css-3d.md` says.
        vec2 point = plane;
        dx = dFdx(plane);
        dy = dFdy(plane);
        // A pixel outside a half-plane shows nothing, and the rasterizer
        // draws none behind the viewer. A half-plane cuts hard. Two pieces
        // of a split plane draw the same quad with opposite half-planes, so
        // the center of a pixel passes the test of one of them.
        bool is_outside = false;
        for (uint i = 0u; i < cuts.y; i++) {
            vec3 half_plane = planes[cuts.x + i].xyz;
            if (half_plane.x * point.x + half_plane.y * point.y + half_plane.z < 0.0) is_outside = true;
        }
        if (is_outside) terminateInvocation;
        at_pixel = point;
    }

    if (record_kind == kind_quad || record_kind == kind_gradient) {
        vec2 from_outer = at_pixel - outer.xy;
        float outer_coverage = is_projective
            ? coverageInPlane(from_outer, outer.zw, cornerRadius(from_outer), dx, dy)
            : coverage(abs(from_outer) - outer.zw, vec2(cornerRadius(from_outer)), outer.zw, limits.x);

        // What the border surrounds: the rectangle moved in by the width of
        // each side, with each corner's radius less the two widths that
        // meet there. In a plane the corner is round, less the wider of the
        // two.
        vec2 from_inner = at_pixel - inner.xy;
        vec2 width = vec2(
            from_inner.x < 0.0 ? widths.w : widths.y,
            from_inner.y < 0.0 ? widths.x : widths.z);
        float inner_coverage = min(outer_coverage, is_projective
            ? coverageInPlane(from_inner, inner.zw, max(cornerRadius(from_inner) - max(width.x, width.y), 0.0), dx, dy)
            : coverage(abs(from_inner) - inner.zw, max(cornerRadius(from_inner) - width, 0.0), inner.zw, limits.y));

        vec4 background = fill;
        vec4 border = band;
        if (record_kind == kind_gradient) {
            // The border over a mix of two colors is the mix of the border
            // over each.
            float t = clamp(along, 0.0, 1.0);
            background = mix(fill, fill_end, t);
            border = mix(band, band_end, t);
        }
        pixel = background * inner_coverage + border * (outer_coverage - inner_coverage);
    } else if (record_kind == kind_shadow) {
        // `record.vert` says where each of the shadow's values is. In a
        // plane the blur is measured there.
        vec2 from_center = at_pixel - outer.xy;
        int corner = from_center.x < 0.0 ? (from_center.y < 0.0 ? 0 : 3) : (from_center.y < 0.0 ? 1 : 2);
        float radius = radii[corner];
        float exponent = widths[corner];
        vec2 p0 = abs(from_center) - (outer.zw - radius);
        vec2 p1 = max(p0, 0.0);
        float outside = p1.x > 0.0 && p1.y > 0.0
            ? pow(pow(p1.x, exponent) + pow(p1.y, exponent), 1.0 / exponent)
            : p1.x + p1.y;
        float distance = outside + min(max(p0.x, p0.y), 0.0) - radius;
        pixel = fill * (inner[corner] * (erf7(limits.x * (limits.y + distance)) - erf7(limits.x * distance)));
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
