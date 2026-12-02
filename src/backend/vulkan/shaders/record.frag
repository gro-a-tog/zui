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
const uint kind_ramp = 5;
const uint kind_styled = 6;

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

// The signed distance from a pixel's center to the edge of a rectangle
// with rounded corners, negative inside, from the terms of `coverage`.
float edgeDistance(vec2 from_corner, vec2 corner_radii) {
    vec2 from_center = from_corner + corner_radii;
    if (min(corner_radii.x, corner_radii.y) > 0.0 && min(from_center.x, from_center.y) > 0.0) {
        float k0 = length(from_center / corner_radii);
        float k1 = length(from_center / (corner_radii * corner_radii));
        return max(k0 * (k0 - 1.0) / k1, max(from_corner.x, from_corner.y));
    }
    return max(from_corner.x, from_corner.y);
}

// Where WebKit's `GraphicsContextSkia::drawLine` starts the dashes of a
// line `line` long within their pattern of a dash and a gap each `pattern`
// long, so that they are balanced between its ends.
float patternOffset(float pattern, float line) {
    float offset = pattern;
    float segments = floor(line / pattern);
    float remainder = line - segments * pattern;
    bool is_odd = mod(segments, 2.0) == 1.0;
    if (is_odd && remainder != 0.0) {
        offset -= remainder / 2.0;
    } else if (!is_odd) {
        offset += remainder != 0.0 ? offset - (pattern + remainder) / 2.0 : pattern / 2.0;
    }
    return offset;
}

// How much of a pixel `along` a dashed or dotted side of `side_length` and
// `width` covers: a whole piece at each corner, then dashes and gaps of one
// length between them, as `software/Renderer.zig` lays them out after
// WebKit.
float dashCoverage(float along, float side_length, float width, bool dotted) {
    float corner = dotted ? width : min(2.0 * width, max(width, side_length / 3.0));
    float ends = max(clamp(corner - along + 0.5, 0.0, 1.0), clamp(along - (side_length - corner) + 0.5, 0.0, 1.0));
    float between = side_length - 2.0 * corner;
    float pattern = dotted ? width : min(3.0 * width, max(width, between / 3.0));
    if (between <= pattern + 1.0) return ends;
    if (along < corner || along > side_length - corner) return ends;
    float phase = mod(along - corner + patternOffset(pattern, between), 2.0 * pattern);
    float inside = phase < pattern ? min(phase, pattern - phase) : -min(phase - pattern, 2.0 * pattern - phase);
    return max(ends, clamp(inside + 0.5, 0.0, 1.0));
}

// The share of a pixel that a rectangle with rounded corners covers, in a
// plane of a 3D context. `p` is the point of the plane from the
// rectangle's center, in the plane's device pixels, and `dx` and `dy` are
// how far that point moves for a step of one device pixel across and down
// the screen: the Jacobian of the inverse map, as the screen derivatives
// measure it. The distance to the edge is measured in the plane and turned
// into device pixels along the direction it grows fastest, and no
// rectangle covers more of a pixel than it is wide on screen.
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

    if (record_kind == kind_ramp) {
        // `record.vert` puts the ramp's origin and sizes in `texel_bounds`,
        // and its range, its angle and its flags in `inner`. The shape is
        // the quad's, with no border.
        vec2 from_outer = at_pixel - outer.xy;
        float covered = is_projective
            ? coverageInPlane(from_outer, outer.zw, cornerRadius(from_outer), dx, dy)
            : coverage(abs(from_outer) - outer.zw, vec2(cornerRadius(from_outer)), outer.zw, limits.x);
        uint flags = uint(inner.w + 0.5);
        uint shape = flags & 3u;
        bool repeating = (flags & 4u) != 0u;
        vec2 from_origin = at_pixel - texel_bounds.xy;
        float t;
        if (shape == 0u) {
            vec2 direction = vec2(sin(inner.z), -cos(inner.z));
            if (repeating) {
                t = dot(from_origin, direction) / max(texel_bounds.z, 1e-6);
            } else {
                // css-images-3: through the box's center, its ends where
                // lines across it through the farthest corners cross it.
                vec2 box_size = texel_bounds.zw;
                float line = max(abs(box_size.x * direction.x) + abs(box_size.y * direction.y), 1e-6);
                t = dot(from_origin - box_size * 0.5, direction) / line + 0.5;
            }
        } else if (shape == 1u) {
            t = length(from_origin / max(texel_bounds.zw, vec2(1e-6))) - inner.z;
        } else {
            float turn = atan(from_origin.x, -from_origin.y) / 6.28318530717959;
            t = mod(turn - inner.z, 1.0) / max(texel_bounds.z, 1e-6);
        }
        if (repeating) t -= floor(t);
        bool is_inside = ((flags & 8u) != 0u || t >= inner.x) && ((flags & 16u) != 0u || t < inner.y);
        float share = inner.y > inner.x ? clamp((t - inner.x) / (inner.y - inner.x), 0.0, 1.0) : (t >= inner.y ? 1.0 : 0.0);
        pixel = is_inside ? mix(fill, fill_end, share) * covered : vec4(0.0);
    } else if (record_kind == kind_quad || record_kind == kind_gradient || record_kind == kind_styled) {
        vec2 from_outer = at_pixel - outer.xy;
        float outer_coverage = is_projective
            ? coverageInPlane(from_outer, outer.zw, cornerRadius(from_outer), dx, dy)
            : coverage(abs(from_outer) - outer.zw, vec2(cornerRadius(from_outer)), outer.zw, limits.x);

        // What the border surrounds: the rectangle moved in by the width of
        // each side, with each corner's radius less the two widths that
        // meet there. In a plane the corner is round, less the wider of the
        // two.
        vec2 from_inner = at_pixel - inner.xy;
        vec2 width_at = vec2(
            from_inner.x < 0.0 ? widths.w : widths.y,
            from_inner.y < 0.0 ? widths.x : widths.z);
        float inner_coverage = min(outer_coverage, is_projective
            ? coverageInPlane(from_inner, inner.zw, max(cornerRadius(from_inner) - max(width_at.x, width_at.y), 0.0), dx, dy)
            : coverage(abs(from_inner) - inner.zw, max(cornerRadius(from_inner) - width_at, 0.0), inner.zw, limits.y));

        vec4 background = fill;
        vec4 border = band;
        if (record_kind == kind_styled && outer_coverage > inner_coverage) {
            // The side whose edge is nearest, as a share of its width, the
            // top or the left on a tie, as `software/Renderer.zig` says.
            vec2 box_min = outer.xy - outer.zw;
            vec2 box_max = outer.xy + outer.zw;
            vec4 distances = vec4(at_pixel.y - box_min.y, box_max.x - at_pixel.x, box_max.y - at_pixel.y, at_pixel.x - box_min.x);
            int side = 0;
            float best = 1e30;
            int order[4] = int[4](0, 3, 1, 2);
            for (int i = 0; i < 4; i++) {
                int candidate = order[i];
                if (widths[candidate] <= 0.0) continue;
                float share = distances[candidate] / widths[candidate];
                if (share < best) {
                    best = share;
                    side = candidate;
                }
            }
            float width = widths[side];
            // How far into the border the point is, along the way from the
            // outer shape to the inner one.
            float into = -edgeDistance(abs(from_outer) - outer.zw, vec2(cornerRadius(from_outer)));
            float out_of = edgeDistance(abs(from_inner) - inner.zw, max(cornerRadius(from_inner) - width_at, 0.0));
            float across = into + out_of > 0.0 ? width * clamp(into / (into + out_of), 0.0, 1.0) : 0.0;
            float along = (side == 0 || side == 2) ? at_pixel.x - box_min.x : at_pixel.y - box_min.y;
            float side_length = (side == 0 || side == 2) ? box_max.x - box_min.x : box_max.y - box_min.y;
            uint style = (uint(layer + 0.5) >> (4u * uint(side))) & 15u;
            // One less than `style.BorderStyle`: 0 none, 1 hidden, 2 solid,
            // 3 dashed, 4 dotted, 5 double, 6 groove, 7 ridge, 8 inset, 9
            // outset.
            style -= 1u;
            bool is_top_left = side == 0 || side == 3;
            float shown = 1.0;
            vec4 color = band;
            if (style <= 1u) {
                shown = 0.0;
            } else if (style == 3u || style == 4u) {
                shown = dashCoverage(along, side_length, width, style == 4u);
            } else if (style == 5u && width >= 3.0) {
                float outer_stripe = floor(width / 3.0);
                float inner_start = ceil(width * 2.0 / 3.0);
                shown = max(clamp(outer_stripe - across + 0.5, 0.0, 1.0), clamp(across - inner_start + 0.5, 0.0, 1.0));
            } else if (style == 8u || style == 9u) {
                color = (is_top_left == (style == 8u)) ? fill_end : band_end;
            } else if (style == 6u || style == 7u) {
                bool outer_darker = is_top_left == (style == 6u);
                vec4 outer_color = outer_darker ? fill_end : band_end;
                vec4 inner_color = outer_darker ? band_end : fill_end;
                color = mix(inner_color, outer_color, clamp(width / 2.0 - across + 0.5, 0.0, 1.0));
            }
            // The background reaches under the border, and the side's color
            // shows over it where its style says.
            border = mix(background, color, shown);
        }
        if (record_kind == kind_gradient) {
            // The border over a mix of two colors is the mix of the border
            // over each.
            float t = clamp(along, 0.0, 1.0);
            background = mix(fill, fill_end, t);
            border = mix(band, band_end, t);
        }
        pixel = background * inner_coverage + border * (outer_coverage - inner_coverage);
        // A styled border's background reaches under it, where `border`
        // already holds it.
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
