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
// An effect group's mask and its copy of what is behind it, which only its
// passes read, from layers whose top half is the window. A pass reads its
// source from `a8`, which its pipeline binds to a layer.
layout(set = 0, binding = 2) uniform sampler2DArray layer_mask;
layout(set = 0, binding = 3) uniform sampler2DArray layer_backdrop;
layout(std430, set = 0, binding = 4) readonly buffer Planes {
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
const uint kind_inset = 7;
// A glyph whose coverage `correctedCoverage` corrects.
const uint kind_corrected = 8;
// An image whose pixels take the texel nearest to them.
const uint kind_nearest = 9;
// An outer shadow that shows only outside the box that casts it.
const uint kind_cut = 10;
// The passes of an effect group, as `Effects.zig` numbers them.
const uint kind_blur_across = 16u;
const uint kind_blur_down = 17u;
const uint kind_color = 18u;
const uint kind_bake = 19u;
const uint kind_composite = 20u;
const uint kind_backdrop = 21u;
const uint kind_drop = 22u;
const uint kind_fold = 23u;
const uint kind_picture = 24u;

// The sRGB transfer function, from an encoded channel to linear light, and
// back.
float decodeSrgb(float encoded) {
    return encoded <= 0.04045 ? encoded / 12.92 : pow((encoded + 0.055) / 1.055, 2.4);
}
float encodeSrgb(float linear) {
    return linear <= 0.0031308 ? linear * 12.92 : 1.055 * pow(linear, 1.0 / 2.4) - 0.055;
}

// The coverage of a glyph of text in `color`, premultiplied, corrected by the
// luminance of the color as `Correction` in `src/software/Renderer.zig` says:
// Skia's correcting table with Skia's defaults, the sRGB curve and a contrast
// of one half, which guesses that the ground is the text's luminance turned
// over.
float correctedCoverage(float covered, vec4 color) {
    vec3 straight = color.a > 0.0 ? color.rgb / color.a : vec3(0.0);
    float linear_text = 0.2126 * decodeSrgb(straight.r) + 0.7152 * decodeSrgb(straight.g) + 0.0722 * decodeSrgb(straight.b);
    float text = encodeSrgb(linear_text);
    float ground = 1.0 - text;
    float linear_ground = decodeSrgb(ground);
    float boosted = covered + (1.0 - covered) * 0.5 * linear_ground * covered;
    if (abs(text - ground) < 1.0 / 256.0) return boosted;
    float linear = linear_text * boosted + linear_ground * (1.0 - boosted);
    return (encodeSrgb(linear) - ground) / (text - ground);
}

// A signed number of steps from 16 bits, as `record.vert` reads one.
float signed16(uint bits) {
    return float(int(bits) - (bits >= 32768u ? 65536 : 0));
}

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

// The value of `corners` for the corner in the quadrant that `p` is in, as
// `cornerRadius` picks one of `radii`.
float cornerOf(vec4 corners, vec2 p) {
    return p.x < 0.0
        ? (p.y < 0.0 ? corners.x : corners.w)
        : (p.y < 0.0 ? corners.y : corners.z);
}

// The alpha of a blurred rounded rectangle at `p`, from what `record.vert`
// worked out for its corners in `outer`, `radii`, `widths`, `inner` and
// `limits`.
float blurredAlpha(vec2 p) {
    vec2 from_center = p - outer.xy;
    int corner = from_center.x < 0.0 ? (from_center.y < 0.0 ? 0 : 3) : (from_center.y < 0.0 ? 1 : 2);
    float radius = radii[corner];
    float exponent = widths[corner];
    vec2 p0 = abs(from_center) - (outer.zw - radius);
    vec2 p1 = max(p0, 0.0);
    float outside = p1.x > 0.0 && p1.y > 0.0
        ? pow(pow(p1.x, exponent) + pow(p1.y, exponent), 1.0 / exponent)
        : p1.x + p1.y;
    float distance = outside + min(max(p0.x, p0.y), 0.0) - radius;
    return inner[corner] * (erf7(limits.x * (limits.y + distance)) - erf7(limits.x * distance));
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

// The direction of corner `corner`, top-left, top-right, bottom-right or
// bottom-left from 0, from a rectangle's center.
vec2 cornerSign(int corner) {
    return vec2(corner == 1 || corner == 2 ? 1.0 : -1.0, corner >= 2 ? 1.0 : -1.0);
}

// The factor `fitInner` scales a side's two radii by: one, or the side over
// their sum where that is longer.
float sideFactor(float side, float sum) {
    return sum > side ? max(side, 0.0) / sum : 1.0;
}

// The radii across, `rx`, and down, `ry`, of the corners of what a border
// of `widths` surrounds, a rectangle of `size`: each outer radius of
// `radii` less the two widths that meet at its corner, all scaled together
// where they overlap along a side, as `fitEllipses` in
// `software/Renderer.zig` scales them.
void fitInner(vec4 radii, vec4 widths, vec2 size, out vec4 rx, out vec4 ry) {
    rx = max(radii - widths.wyyw, 0.0);
    ry = max(radii - widths.xxzz, 0.0);
    float factor = min(min(sideFactor(size.x, rx.x + rx.y), sideFactor(size.y, ry.y + ry.z)), min(sideFactor(size.x, rx.z + rx.w), sideFactor(size.y, ry.w + ry.x)));
    if (factor < 1.0) {
        rx *= factor;
        ry *= factor;
    }
}

// The share of a pixel that a rectangle of `half_size` covers at `p` from
// its center, with each corner's radii across in `rx` and down in `ry`, as
// `coverageNear` in `software/Renderer.zig` measures it: each of the
// corner of its quarter and the two beside that one whose curve's box
// holds the pixel cuts it, the deepest cut counting, and the edges are the
// rectangle's own. Where only the quarter's own corner holds it, it is
// `coverage`.
float coverageNear(vec2 p, vec2 half_size, vec4 rx, vec4 ry, float limit) {
    vec2 edges = abs(p) - half_size;
    float distance = max(edges.x, edges.y);
    bool is_curved = false;
    bool is_left = p.x < 0.0;
    bool is_top = p.y < 0.0;
    int near[3] = int[3](
        is_top ? (is_left ? 0 : 1) : (is_left ? 3 : 2),
        !is_top ? (is_left ? 0 : 1) : (is_left ? 3 : 2),
        is_top ? (!is_left ? 0 : 1) : (!is_left ? 3 : 2));
    for (int i = 0; i < 3; i++) {
        int corner = near[i];
        vec2 r = vec2(rx[corner], ry[corner]);
        vec2 from_arc_center = cornerSign(corner) * p - half_size + r;
        if (!(min(r.x, r.y) > 0.0 && min(from_arc_center.x, from_arc_center.y) > 0.0)) continue;
        float k0 = length(from_arc_center / r);
        float k1 = length(from_arc_center / (r * r));
        distance = max(distance, k0 * (k0 - 1.0) / k1);
        is_curved = true;
    }
    if (is_curved) return clamp(0.5 - distance, 0.0, limit);
    vec2 along = clamp(0.5 - edges, vec2(0.0), clamp(2.0 * half_size, 0.0, 1.0));
    return along.x * along.y;
}

// `coverageNear` of what a border of `widths` surrounds, a rectangle of
// `half_size`, at `p` from its center, with its corners as `fitInner` takes
// them from the outer `radii`.
float innerCoverage(vec2 p, vec2 half_size, vec4 radii, vec4 widths, float limit) {
    vec4 rx;
    vec4 ry;
    fitInner(radii, widths, 2.0 * half_size, rx, ry);
    return coverageNear(p, half_size, rx, ry, limit);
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

// How far along a gradient's line the tile under the point starts, from
// the tile that is what the border surrounds. The gradient repeats past
// that box as css-backgrounds-3 §background-repeat tiles an image, over the
// tiles that reach into the border box, as `Gradient` in
// `software/Renderer.zig` finds them. With no border it is 0.
float tileShift(vec2 at_pixel) {
    vec2 tile = max(2.0 * inner.zw, 0.0);
    vec2 safe = max(tile, vec2(1e-6));
    vec2 tiles = clamp(floor((at_pixel - (inner.xy - inner.zw)) / safe), -ceil(widths.wx / safe), ceil(widths.yz / safe));
    tiles = mix(vec2(0.0), tiles, greaterThan(tile, vec2(0.0)));
    return dot(tiles * tile, texel_bounds.xy);
}

// The share of a pixel that a ramp cut by a corner of its box covers, as
// `RampShape` in `software/Renderer.zig` measures it: its rectangle with
// square corners, whose seams cut hard at the pixel's center, within the
// box that cuts it, which `record.vert` puts in `widths` and `radii`.
// `at_pixel` is the pixel's center, and `from_outer` that less the
// rectangle's center. A center on a left or a top seam is the ramp's, and
// one on a right or a bottom seam is not, so the two pieces of a tile take
// each pixel once.
float cutCoverage(vec2 at_pixel, vec2 from_outer, vec2 dx, vec2 dy) {
    uint seams = uint(band.x + 0.5);
    vec2 past = abs(from_outer) - outer.zw;
    bvec2 is_seam = bvec2(
        from_outer.x < 0.0 ? (seams & 1u) != 0u : (seams & 4u) != 0u,
        from_outer.y < 0.0 ? (seams & 2u) != 0u : (seams & 8u) != 0u);
    bvec2 is_inside = bvec2(
        from_outer.x < 0.0 ? past.x <= 0.0 : past.x < 0.0,
        from_outer.y < 0.0 ? past.y <= 0.0 : past.y < 0.0);
    float covered;
    if (is_projective) {
        if ((is_seam.x && !is_inside.x) || (is_seam.y && !is_inside.y)) return 0.0;
        // An edge past a seam is too far away to smooth.
        vec2 low = outer.xy - outer.zw;
        vec2 high = outer.xy + outer.zw;
        if ((seams & 1u) != 0u) low.x -= 4096.0;
        if ((seams & 2u) != 0u) low.y -= 4096.0;
        if ((seams & 4u) != 0u) high.x += 4096.0;
        if ((seams & 8u) != 0u) high.y += 4096.0;
        vec2 half_size = (high - low) * 0.5;
        covered = coverageInPlane(at_pixel - (low + half_size), half_size, 0.0, dx, dy);
    } else {
        vec2 along = clamp(0.5 - past, vec2(0.0), clamp(2.0 * outer.zw, 0.0, 1.0));
        if (is_seam.x) along.x = is_inside.x ? 1.0 : 0.0;
        if (is_seam.y) along.y = is_inside.y ? 1.0 : 0.0;
        covered = along.x * along.y;
    }
    if (!(max(max(radii.x, radii.y), max(radii.z, radii.w)) > 0.0)) return covered;
    vec2 from_cut = at_pixel - widths.xy;
    float cut = is_projective
        ? coverageInPlane(from_cut, widths.zw, cornerOf(radii, from_cut), dx, dy)
        : coverage(abs(from_cut) - widths.zw, vec2(cornerOf(radii, from_cut)), widths.zw, limits.y);
    return min(covered, cut);
}

// A texel of a pass's source, at the center `at` in texels, or nothing
// outside the source's rectangle, as the software renderer's layers are
// transparent past their edges.
vec4 sourceAt(vec2 at) {
    if (any(lessThan(at, texel_bounds.xy)) || any(greaterThanEqual(at, texel_bounds.xy + texel_bounds.zw))) return vec4(0.0);
    return textureLod(a8, vec3(at / vec2(textureSize(a8, 0).xy), 0.0), 0.0);
}

// Where a pass's source, mirrored at each of its edges, takes the texel for
// `at`: the software renderer's `Edge.mirrored`.
vec2 mirrored(vec2 at) {
    vec2 from = mod(at - texel_bounds.xy, 2.0 * texel_bounds.zw);
    return texel_bounds.xy + min(from, 2.0 * texel_bounds.zw - from);
}

// An estimate of the signed distance from a point to an ellipse, as the
// software renderer measures one.
float ellipseDistance(vec2 from_center, vec2 radii) {
    float k0 = length(from_center / radii);
    float k1 = length(from_center / (radii * radii));
    if (k1 == 0.0) return -min(radii.x, radii.y);
    return k0 * (k0 - 1.0) / k1;
}

// How far `from`, from a corner of a traced edge into its box, is from the
// corner's line, negative on the corner's side of it. The line is `count`
// pieces from `first` in `planes`.
float lineDistance(vec2 from, uint first, uint count) {
    vec2 last = planes[first + count - 1u].zw;
    bool is_cut = from.y < last.y && from.x < last.x;
    float nearest = 1e30;
    for (uint i = 0u; i < count; i++) {
        vec4 piece = planes[first + i];
        vec2 edge = piece.zw - piece.xy;
        vec2 to = from - piece.xy;
        float size = dot(edge, edge);
        vec2 away = to - edge * (size > 0.0 ? clamp(dot(to, edge) / size, 0.0, 1.0) : 0.0);
        nearest = min(nearest, dot(away, away));
        if ((piece.y <= from.y) != (piece.w <= from.y) && from.x < piece.x + edge.x * to.y / edge.y) is_cut = !is_cut;
    }
    return is_cut ? -sqrt(nearest) : sqrt(nearest);
}

// How much of the pixel at `from_center` from the middle of a traced
// edge's box the edge lets through, where `box` is the first vector of its
// curve and `head` the second. `scene/contour.zig` measures the same.
float tracedCoverage(vec4 box, vec4 head, vec2 from_center) {
    bool is_outside = head.z > 0.5;
    float share = 1.0;
    if (is_outside) {
        vec2 past = clamp(box.zw + from_center + 0.5, 0.0, 1.0) + clamp(box.zw - from_center + 0.5, 0.0, 1.0);
        vec2 along = max(past - 1.0, vec2(0.0));
        share = along.x * along.y;
    }
    uint at = uint(head.y + 0.5);
    for (int corner = 0; corner < 4; corner++) {
        vec4 cut = planes[at + uint(corner)];
        vec2 from = box.zw - cornerSign(corner) * from_center;
        if (cut.w == 0.0 || any(greaterThan(from, cut.xy + 1.0))) continue;
        share *= clamp(0.5 + lineDistance(from, uint(cut.z + 0.5), uint(cut.w + 0.5)), 0.0, 1.0);
    }
    return is_outside ? 1.0 - share : share;
}

// How much of the pixel centered on `p`, in device pixels of the target,
// the curves of the rounded clips that cut a record let through: the
// `curves.y` curves from `curves.x` in `planes`, three vectors each, the
// center and the half size of a padding box, then the radii of its corners
// across and down, in the order of `radii`, or for a traced edge what
// `tracedCoverage` reads. Near a corner a curve lets
// through what the inner edge of its element's quad covers there, by the
// distance `coverageNear` measures, and elsewhere all of the pixel, since
// the scissor cuts its straight edges. `ClipCurve` in
// `software/Renderer.zig` measures the same.
float clipCoverage(uvec2 curves, vec2 p) {
    float share = 1.0;
    for (uint i = 0u; i < curves.y; i++) {
        uint at = curves.x + 3u * i;
        vec4 box = planes[at];
        vec4 rx = planes[at + 1u];
        vec4 ry = planes[at + 2u];
        vec2 from_center = p - box.xy;
        if (rx.x < 0.0) {
            share *= tracedCoverage(box, rx, from_center);
            continue;
        }
        bool is_left = from_center.x < 0.0;
        bool is_top = from_center.y < 0.0;
        int near[3] = int[3](
            is_top ? (is_left ? 0 : 1) : (is_left ? 3 : 2),
            !is_top ? (is_left ? 0 : 1) : (is_left ? 3 : 2),
            is_top ? (!is_left ? 0 : 1) : (!is_left ? 3 : 2));
        float distance = -1e30;
        for (int j = 0; j < 3; j++) {
            int corner = near[j];
            vec2 r = vec2(rx[corner], ry[corner]);
            vec2 from_arc_center = cornerSign(corner) * from_center - box.zw + r;
            if (!(min(r.x, r.y) > 0.0 && min(from_arc_center.x, from_arc_center.y) > 0.0)) continue;
            distance = max(distance, ellipseDistance(from_arc_center, r));
        }
        share *= clamp(0.5 - distance, 0.0, 1.0);
    }
    return share;
}

// How much of the pixel centered on `p` the shape at `index` in `planes`
// covers, in device pixels of the window, as `software/effects.zig`'s
// `clipCoverage` measures a clip path's shapes.
float shapeCoverage(uint index, vec2 p) {
    vec4 head = planes[index];
    uint shape = uint(head.x + 0.5);
    if (shape == 1u || shape == 5u) {
        vec4 r = planes[index + 1u];
        vec4 corners = planes[index + 2u];
        vec2 half_size = r.zw * 0.5;
        if (min(half_size.x, half_size.y) <= 0.0) return 0.0;
        vec2 from_center = p - (r.xy + half_size);
        float radius = min(from_center.x < 0.0 ? (from_center.y < 0.0 ? corners.x : corners.w) : (from_center.y < 0.0 ? corners.y : corners.z), min(half_size.x, half_size.y));
        if (shape == 5u) {
            // A backdrop is cut as a quad is.
            return coverage(abs(from_center) - half_size, vec2(radius), half_size, 1.0);
        }
        vec2 q = abs(from_center) - half_size + radius;
        float d = length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - radius;
        return clamp(0.5 - d, 0.0, 1.0);
    }
    if (shape == 2u) {
        vec4 e = planes[index + 1u];
        if (!(e.z > 0.0 && e.w > 0.0)) return 0.0;
        return clamp(0.5 - ellipseDistance(p - e.xy, e.zw), 0.0, 1.0);
    }
    if (shape == 4u) {
        vec4 c = planes[index + 1u];
        return clamp(c.z - length(p - c.xy) + 0.5, 0.0, 1.0);
    }
    if (shape == 3u) {
        uint n = uint(head.y + 0.5);
        int winding = 0;
        float nearest = 1e30;
        for (uint i = 0u; i < n; i++) {
            vec2 a = planes[index + 1u + i].xy;
            vec2 b = planes[index + 1u + (i + 1u) % n].xy;
            vec2 edge = b - a;
            float t = clamp(dot(p - a, edge) / max(dot(edge, edge), 1e-12), 0.0, 1.0);
            nearest = min(nearest, length(p - (a + edge * t)));
            float cross_z = edge.x * (p.y - a.y) - edge.y * (p.x - a.x);
            if (a.y <= p.y) {
                if (b.y > p.y && cross_z > 0.0) winding += 1;
            } else if (b.y <= p.y && cross_z < 0.0) {
                winding -= 1;
            }
        }
        return clamp(0.5 + (winding != 0 ? nearest : -nearest), 0.0, 1.0);
    }
    return 1.0;
}

// A color function of filter-effects-1 on a premultiplied color, as
// `software/effects.zig`'s `colorMatrix` and `applyMatrix` do it: 1
// brightness, 2 contrast, 3 grayscale, 4 hue-rotate, 5 invert, 6 opacity,
// 7 saturate, 8 sepia, and 9 the matrix of `feColorMatrix`, whose four
// rows and then its constants start at vector `matrix` of the planes.
vec4 colorFunction(uint function, float amount, uint matrix, vec4 color) {
    if (color.a <= 0.0) return vec4(0.0);
    vec3 c = color.rgb / color.a;
    float alpha = color.a;
    mat3 m = mat3(1.0);
    vec3 add = vec3(0.0);
    if (function == 1u) {
        m = mat3(max(amount, 0.0));
    } else if (function == 2u) {
        float a = max(amount, 0.0);
        m = mat3(a);
        add = vec3(0.5 - 0.5 * a);
    } else if (function == 3u) {
        float g = 1.0 - clamp(amount, 0.0, 1.0);
        m = transpose(mat3(
            0.2126 + 0.7874 * g, 0.7152 - 0.7152 * g, 0.0722 - 0.0722 * g,
            0.2126 - 0.2126 * g, 0.7152 + 0.2848 * g, 0.0722 - 0.0722 * g,
            0.2126 - 0.2126 * g, 0.7152 - 0.7152 * g, 0.0722 + 0.9278 * g));
    } else if (function == 4u) {
        float r = amount * (6.28318530717959 / 360.0);
        float co = cos(r);
        float si = sin(r);
        m = transpose(mat3(
            0.213 + co * 0.787 - si * 0.213, 0.715 - co * 0.715 - si * 0.715, 0.072 - co * 0.072 + si * 0.928,
            0.213 - co * 0.213 + si * 0.143, 0.715 + co * 0.285 + si * 0.140, 0.072 - co * 0.072 - si * 0.283,
            0.213 - co * 0.213 - si * 0.787, 0.715 - co * 0.715 + si * 0.715, 0.072 + co * 0.928 + si * 0.072));
    } else if (function == 5u) {
        float a = clamp(amount, 0.0, 1.0);
        m = mat3(1.0 - 2.0 * a);
        add = vec3(a);
    } else if (function == 6u) {
        alpha *= clamp(amount, 0.0, 1.0);
    } else if (function == 7u) {
        float a = max(amount, 0.0);
        m = transpose(mat3(
            0.213 + 0.787 * a, 0.715 - 0.715 * a, 0.072 - 0.072 * a,
            0.213 - 0.213 * a, 0.715 + 0.285 * a, 0.072 - 0.072 * a,
            0.213 - 0.213 * a, 0.715 - 0.715 * a, 0.072 + 0.928 * a));
    } else if (function == 9u) {
        vec4 straight = vec4(c, alpha);
        vec4 constants = planes[matrix + 4u];
        vec4 result = clamp(vec4(
            dot(planes[matrix], straight) + constants.x,
            dot(planes[matrix + 1u], straight) + constants.y,
            dot(planes[matrix + 2u], straight) + constants.z,
            dot(planes[matrix + 3u], straight) + constants.w), 0.0, 1.0);
        return vec4(result.rgb * result.a, result.a);
    } else if (function == 8u) {
        float a = 1.0 - clamp(amount, 0.0, 1.0);
        m = transpose(mat3(
            0.393 + 0.607 * a, 0.769 - 0.769 * a, 0.189 - 0.189 * a,
            0.349 - 0.349 * a, 0.686 + 0.314 * a, 0.168 - 0.168 * a,
            0.272 - 0.272 * a, 0.534 - 0.534 * a, 0.131 + 0.869 * a));
    }
    vec3 out_color = clamp(m * c + add, 0.0, 1.0);
    alpha = clamp(alpha, 0.0, 1.0);
    return vec4(out_color * alpha, alpha);
}

// The separable blend function B(cb, cs) of compositing-1, for one channel.
float blendChannel(uint mode, float cb, float cs) {
    if (mode == 1u) return cb * cs;
    if (mode == 2u) return cb + cs - cb * cs;
    if (mode == 3u) return cb <= 0.5 ? cs * 2.0 * cb : cs + (2.0 * cb - 1.0) - cs * (2.0 * cb - 1.0);
    if (mode == 4u) return min(cb, cs);
    if (mode == 5u) return max(cb, cs);
    if (mode == 6u) return cb == 0.0 ? 0.0 : (cs >= 1.0 ? 1.0 : min(1.0, cb / (1.0 - cs)));
    if (mode == 7u) return cb >= 1.0 ? 1.0 : (cs <= 0.0 ? 0.0 : 1.0 - min(1.0, (1.0 - cb) / cs));
    if (mode == 8u) return cs <= 0.5 ? cb * 2.0 * cs : cb + (2.0 * cs - 1.0) - cb * (2.0 * cs - 1.0);
    if (mode == 9u) {
        if (cs <= 0.5) return cb - (1.0 - 2.0 * cs) * cb * (1.0 - cb);
        float d = cb <= 0.25 ? ((16.0 * cb - 12.0) * cb + 4.0) * cb : sqrt(cb);
        return cb + (2.0 * cs - 1.0) * (d - cb);
    }
    if (mode == 10u) return abs(cb - cs);
    if (mode == 11u) return cb + cs - 2.0 * cb * cs;
    return cs;
}

// `SetLum` of compositing-1 §blendingnonseparable: the color moved to a
// luminosity, and toward gray as far as that takes a channel out of range.
float luminosityOf(vec3 c) {
    return dot(c, vec3(0.3, 0.59, 0.11));
}
float saturationOf(vec3 c) {
    return max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b));
}
vec3 withLuminosity(vec3 c, float l) {
    vec3 moved = c + (l - luminosityOf(c));
    float low = min(moved.r, min(moved.g, moved.b));
    float high = max(moved.r, max(moved.g, moved.b));
    if (low < 0.0) moved = l + (moved - l) * (l / (l - low));
    if (high > 1.0) moved = l + (moved - l) * ((1.0 - l) / (high - l));
    return moved;
}

// `SetSat`: the color with its channels stretched to a saturation.
vec3 withSaturation(vec3 c, float s) {
    float range = saturationOf(c);
    return range <= 0.0 ? vec3(0.0) : (c - min(c.r, min(c.g, c.b))) * (s / range);
}

// The blend function B(cb, cs) of compositing-1.
vec3 blend(uint mode, vec3 cb, vec3 cs) {
    if (mode == 12u) return withLuminosity(withSaturation(cs, saturationOf(cb)), luminosityOf(cb));
    if (mode == 13u) return withLuminosity(withSaturation(cb, saturationOf(cs)), luminosityOf(cb));
    if (mode == 14u) return withLuminosity(cs, luminosityOf(cb));
    if (mode == 15u) return withLuminosity(cb, luminosityOf(cs));
    return vec3(blendChannel(mode, cb.r, cs.r), blendChannel(mode, cb.g, cs.g), blendChannel(mode, cb.b, cs.b));
}

// `source` added to `backdrop`, each channel held at 1, as the color that
// drawn over the backdrop gives that sum.
vec4 plusLighter(vec4 source, vec4 backdrop) {
    vec4 sum = min(source + backdrop, vec4(1.0));
    float alpha = backdrop.a < 1.0 ? (sum.a - backdrop.a) / (1.0 - backdrop.a) : 1.0;
    return vec4(sum.rgb - backdrop.rgb * (1.0 - alpha), alpha);
}

// The style of side `side` of a styled quad, one less than
// `style.BorderStyle`: 0 none, 1 hidden, 2 solid, 3 dashed, 4 dotted, 5
// double, 6 groove, 7 ridge, 8 inset, 9 outset.
uint sideStyle(int side) {
    return ((uint(layer + 0.5) >> (4u * uint(side))) & 15u) - 1u;
}

// What side `side` of a styled quad shows at `p`: its color, over the
// background, and in `shown` how much of it covers the background there.
// `into` and `out_of` are how far into the border `p` is from the outer
// shape and from the inner one.
vec4 sideLook(int side, vec2 p, float into, float out_of, out float shown) {
    vec2 box_min = outer.xy - outer.zw;
    vec2 box_max = outer.xy + outer.zw;
    float width = widths[side];
    float across = into + out_of > 0.0 ? width * clamp(into / (into + out_of), 0.0, 1.0) : 0.0;
    float along = (side == 0 || side == 2) ? p.x - box_min.x : p.y - box_min.y;
    float side_length = (side == 0 || side == 2) ? box_max.x - box_min.x : box_max.y - box_min.y;
    uint style = sideStyle(side);
    bool is_top_left = side == 0 || side == 3;
    shown = 1.0;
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
    return color;
}

// The border of a styled quad at `p`, over `background`, which reaches
// under it. A pixel belongs to the side whose edge is nearest, as a share
// of that side's width, the left, then the top and the bottom, on a tie, as
// `software/Renderer.zig` says. At a corner that `record.vert` marks in
// `texel_bounds.x`, the line between the two sides is antialiased instead,
// as WebKit's `clipBorderSidePolygon` clips each side, and the two sides
// are drawn one after the other: the top or the bottom first, as WebKit's
// `paintBorderSides` draws them. A side that another record draws is drawn
// as its share of that order, from the bit of the corner that says whether
// this record comes after that one.
vec4 styledBorder(vec2 p, vec4 background, vec2 from_outer, vec2 from_inner, vec2 width_at) {
    vec2 box_min = outer.xy - outer.zw;
    vec2 box_max = outer.xy + outer.zw;
    vec4 distances = vec4(p.y - box_min.y, box_max.x - p.x, box_max.y - p.y, p.x - box_min.x);
    // How far into the border the point is, along the way from the outer
    // shape to the inner one.
    float into = -edgeDistance(abs(from_outer) - outer.zw, vec2(cornerRadius(from_outer)));
    float out_of = edgeDistance(abs(from_inner) - inner.zw, max(cornerRadius(from_inner) - width_at, 0.0));
    int corner = from_outer.x < 0.0 ? (from_outer.y < 0.0 ? 0 : 3) : (from_outer.y < 0.0 ? 1 : 2);
    uint corner_flags = uint(texel_bounds.x + 0.5);
    if (((corner_flags >> uint(corner)) & 1u) != 0u) {
        int h = corner < 2 ? 0 : 2;
        int v = (corner == 0 || corner == 3) ? 3 : 1;
        // The share of the pixel on the top's or the bottom's side of the
        // line from the outer corner to the inner one.
        float s = widths[v] <= 0.0 ? 1.0 : (widths[h] <= 0.0 ? 0.0 : clamp(0.5 + (distances[v] / widths[v] - distances[h] / widths[h]) / sqrt(1.0 / (widths[h] * widths[h]) + 1.0 / (widths[v] * widths[v])), 0.0, 1.0));
        float shown_h;
        float shown_v;
        vec4 color_h = sideLook(h, p, into, out_of, shown_h);
        vec4 color_v = sideLook(v, p, into, out_of, shown_v);
        bool has_h = sideStyle(h) >= 2u;
        bool has_v = sideStyle(v) >= 2u;
        bool is_after = ((corner_flags >> uint(4 + corner)) & 1u) != 0u;
        if (has_h && has_v) return mix(mix(background, color_h, s * shown_h), color_v, (1.0 - s) * shown_v);
        if (has_h) return mix(background, color_h, (is_after ? s * s : s) * shown_h);
        if (has_v) {
            float y = (1.0 - s) * shown_v;
            return mix(background, color_v, is_after ? y : y / max(1.0 - s * (1.0 - y), 1e-6));
        }
        return background;
    }
    int side = 0;
    float best = 1e30;
    int order[4] = int[4](3, 0, 2, 1);
    for (int i = 0; i < 4; i++) {
        int candidate = order[i];
        if (widths[candidate] <= 0.0) continue;
        float share = distances[candidate] / widths[candidate];
        if (share < best) {
            best = share;
            side = candidate;
        }
    }
    float shown;
    vec4 color = sideLook(side, p, into, out_of, shown);
    // The background reaches under the border, and the side's color shows
    // over it where its style says.
    return mix(background, color, shown);
}

void main() {
    vec2 at_pixel = gl_FragCoord.xy;
    if (record_kind >= kind_blur_across) {
        // `record.vert` gives a pass its source's rectangle in
        // `texel_bounds`, where it draws in `outer`, and its `b` in
        // `widths`.
        vec2 at = texel_bounds.xy + (gl_FragCoord.xy - outer.xy);
        if (record_kind == kind_blur_across || record_kind == kind_blur_down) {
            float deviation = widths.x / 64.0;
            int radius = int(ceil(3.0 * deviation));
            vec2 step_by = record_kind == kind_blur_across ? vec2(1.0, 0.0) : vec2(0.0, 1.0);
            bool mirrors = (uint(inner.x + 0.5) & 1u) != 0u;
            vec4 sum = vec4(0.0);
            float total = 0.0;
            for (int i = -radius; i <= radius; i++) {
                float x = float(i);
                float weight = exp(-(x * x) / (2.0 * deviation * deviation));
                total += weight;
                vec2 tap = at + step_by * x;
                sum += sourceAt(mirrors ? mirrored(tap) : tap) * weight;
            }
            pixel = sum / total;
        } else if (record_kind == kind_color) {
            float amount = uintBitsToFloat(uint(widths.x + 0.5) | (uint(widths.y + 0.5) << 16));
            pixel = colorFunction(uint(widths.z + 0.5), amount, uint(widths.w + 0.5), sourceAt(at));
        } else if (record_kind == kind_bake) {
            vec4 color = sourceAt(at);
            if ((uint(inner.x + 0.5) & 1u) != 0u) {
                vec2 mask_at = gl_FragCoord.xy + vec2(0.0, widths.x);
                color *= textureLod(layer_mask, vec3(mask_at / vec2(textureSize(layer_mask, 0).xy), 0.0), 0.0).a;
            }
            if (widths.y < 65535.0) color *= shapeCoverage(uint(widths.y + 0.5), gl_FragCoord.xy);
            pixel = color;
        } else if (record_kind == kind_composite) {
            vec4 source = sourceAt(at);
            uint mode = uint(widths.x + 0.5);
            if (mode == 0u || source.a <= 0.0) {
                pixel = source;
            } else {
                // compositing-1 §generalformula: the source's colors mixed
                // with the backdrop's, which the blending then adds under.
                vec4 backdrop = textureLod(layer_backdrop, vec3(gl_FragCoord.xy / vec2(textureSize(layer_backdrop, 0).xy), 0.0), 0.0);
                vec3 cs = source.rgb / source.a;
                vec3 cb = backdrop.a > 0.0 ? backdrop.rgb / backdrop.a : vec3(0.0);
                pixel = mode == 16u
                    ? plusLighter(source, backdrop)
                    : vec4(source.a * ((1.0 - backdrop.a) * cs + backdrop.a * blend(mode, cb, cs)), source.a);
            }
        } else if (record_kind == kind_picture) {
            // A picture of a view transition (`scene.Picture`): the source
            // stretched over where the pass draws, between the centers of
            // its texels, and faded by `b.y` of 65535. With `b.x` set it
            // adds to what is behind it, as `mix-blend-mode: plus-lighter`
            // does. The pipeline draws the pixel over what is behind it,
            // so the pixel is the one that drawn over it gives the sum.
            vec2 spot = texel_bounds.xy + (gl_FragCoord.xy - outer.xy) / outer.zw * texel_bounds.zw - 0.5;
            vec2 low = texel_bounds.xy + 0.5;
            vec2 high = texel_bounds.xy + texel_bounds.zw - 0.5;
            vec2 first = floor(spot) + 0.5;
            vec2 part = spot - floor(spot);
            vec4 top = mix(sourceAt(clamp(first, low, high)), sourceAt(clamp(first + vec2(1.0, 0.0), low, high)), part.x);
            vec4 bottom = mix(sourceAt(clamp(first + vec2(0.0, 1.0), low, high)), sourceAt(clamp(first + vec2(1.0, 1.0), low, high)), part.x);
            vec4 source = mix(top, bottom, part.y) * (widths.y / 65535.0);
            if (widths.x < 0.5) {
                pixel = source;
            } else {
                vec4 backdrop = textureLod(layer_backdrop, vec3(gl_FragCoord.xy / vec2(textureSize(layer_backdrop, 0).xy), 0.0), 0.0);
                pixel = plusLighter(source, backdrop);
            }
        } else if (record_kind == kind_fold) {
            // A layer of a mask, read from the mask's home at `b.xy`, folded
            // into the mask the layers before it made, the source's alpha,
            // by the composite in `b.z`, as `scene.Record.MaskLook` says.
            uint flags = uint(widths.z + 0.5);
            vec2 layer_at = widths.xy + (gl_FragCoord.xy - outer.xy);
            vec4 drawn = textureLod(layer_mask, vec3(layer_at / vec2(textureSize(layer_mask, 0).xy), 0.0), 0.0);
            float source = (flags & 4u) != 0u ? 0.2125 * drawn.r + 0.7154 * drawn.g + 0.0721 * drawn.b : drawn.a;
            float destination = sourceAt(at).a;
            uint op = flags & 3u;
            float value = source;
            if ((flags & 8u) == 0u) {
                if (op == 0u) value = source + destination * (1.0 - source);
                else if (op == 1u) value = source * (1.0 - destination);
                else if (op == 2u) value = source * destination;
                else value = source * (1.0 - destination) + destination * (1.0 - source);
            }
            pixel = vec4(value);
        } else if (record_kind == kind_drop) {
            // A drop shadow's first step: the source's alpha under the
            // pixel the shadow moves to this one, by `b.xy`, signed device
            // pixels, or, when `b.w` is set, where the three rows from
            // `b.z` on in `planes` take this pixel, in the pass's color.
            if (widths.w < 0.5) {
                vec2 offset = vec2(signed16(uint(widths.x + 0.5)), signed16(uint(widths.y + 0.5)));
                pixel = fill * sourceAt(at - offset).a;
            } else {
                uint row = uint(widths.z + 0.5);
                vec3 here = vec3(gl_FragCoord.xy, 1.0);
                vec3 from = vec3(dot(planes[row].xyz, here), dot(planes[row + 1u].xyz, here), dot(planes[row + 2u].xyz, here));
                if (from.z <= 0.0) {
                    pixel = vec4(0.0);
                } else {
                    vec2 spot = from.xy / from.z - 0.5;
                    vec2 first = floor(spot) + 0.5;
                    vec2 part = spot - floor(spot);
                    float top = mix(sourceAt(first).a, sourceAt(first + vec2(1.0, 0.0)).a, part.x);
                    float bottom = mix(sourceAt(first + vec2(0.0, 1.0)).a, sourceAt(first + vec2(1.0, 1.0)).a, part.x);
                    pixel = fill * mix(top, bottom, part.y);
                }
            }
        } else {
            // A backdrop filter's picture inside the element's rounded
            // border box, and inside its clip path, the shape before `b.x`,
            // unless that is 0, faded by `b.z` of 65535.
            float covered = shapeCoverage(uint(widths.y + 0.5), gl_FragCoord.xy) * (1.0 - widths.z / 65535.0);
            if (widths.x > 0.5) covered *= shapeCoverage(uint(widths.x + 0.5) - 1u, gl_FragCoord.xy);
            pixel = sourceAt(at) * covered;
        }
        // A group's composite and its backdrop's picture are cut by the
        // curves around the group, which the renderer moved to where the
        // pass draws.
        if (cuts.y != 0u) pixel *= clipCoverage(cuts, gl_FragCoord.xy);
        return;
    }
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
        uint flags = uint(inner.w + 0.5);
        float covered;
        if ((flags & 32u) != 0u) {
            covered = cutCoverage(at_pixel, from_outer, dx, dy);
        } else {
            covered = is_projective
                ? coverageInPlane(from_outer, outer.zw, cornerRadius(from_outer), dx, dy)
                : coverageNear(from_outer, outer.zw, radii, radii, limits.x);
        }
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
            // In the gradient's own box, its stretch taken out across, or
            // down where `record.vert` made it negative.
            vec2 own = texel_bounds.w < 0.0 ? vec2(from_origin.x, from_origin.y * -texel_bounds.w) : vec2(from_origin.x * texel_bounds.w, from_origin.y);
            float turn = atan(own.x, -own.y) / 6.28318530717959;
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
            : coverageNear(from_outer, outer.zw, radii, radii, limits.x);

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
            : innerCoverage(from_inner, inner.zw, radii, widths, limits.y));

        vec4 background = fill;
        vec4 border = band;
        if (record_kind == kind_styled && outer_coverage > inner_coverage) {
            border = styledBorder(at_pixel, background, from_outer, from_inner, width_at);
        }
        if (record_kind == kind_gradient) {
            // The border over a mix of two colors is the mix of the border
            // over each. Past what the border surrounds, the gradient
            // starts again at each multiple of its size.
            float t = clamp(along - tileShift(at_pixel), 0.0, 1.0);
            background = mix(fill, fill_end, t);
            border = mix(band, band_end, t);
        }
        pixel = background * inner_coverage + border * (outer_coverage - inner_coverage);
        // A styled border's background reaches under it, where `border`
        // already holds it.
    } else if (record_kind == kind_shadow) {
        // `record.vert` says where each of the shadow's values is. In a
        // plane the blur is measured there.
        pixel = fill * blurredAlpha(at_pixel);
    } else if (record_kind == kind_cut) {
        // css-backgrounds-3 §shadow-shape: what of the shadow is outside the
        // border box, which is in `texel_bounds` with its corners in
        // `fill_end`.
        vec2 from_box = at_pixel - texel_bounds.xy;
        float box_coverage = is_projective
            ? coverageInPlane(from_box, texel_bounds.zw, cornerOf(fill_end, from_box), dx, dy)
            : coverageNear(from_box, texel_bounds.zw, fill_end, fill_end, band.x);
        float covered;
        if (layer > 0.5) {
            covered = blurredAlpha(at_pixel);
        } else {
            vec2 from_outer = at_pixel - outer.xy;
            covered = is_projective
                ? coverageInPlane(from_outer, outer.zw, cornerRadius(from_outer), dx, dy)
                : coverageNear(from_outer, outer.zw, radii, radii, limits.x);
        }
        pixel = fill * (covered * (1.0 - box_coverage));
    } else if (record_kind == kind_inset) {
        // css-backgrounds-3 §shadow-shape: the padding box less the hole,
        // blurred. The blur of what is outside the hole is one less the
        // blur of the hole. The padding box cuts it as a quad's border
        // surrounds it, from the border box and its widths in
        // `texel_bounds`, `fill_end` and `band_end`.
        vec2 from_box = at_pixel - texel_bounds.xy;
        float box_coverage = is_projective
            ? coverageInPlane(from_box, texel_bounds.zw, cornerOf(fill_end, from_box), dx, dy)
            : coverageNear(from_box, texel_bounds.zw, fill_end, fill_end, band.x);
        vec2 padding_center = texel_bounds.xy + vec2(band_end.w - band_end.y, band_end.x - band_end.z) * 0.5;
        vec2 padding_half = texel_bounds.zw - vec2(band_end.w + band_end.y, band_end.x + band_end.z) * 0.5;
        vec2 from_padding = at_pixel - padding_center;
        vec2 width_at = vec2(
            from_padding.x < 0.0 ? band_end.w : band_end.y,
            from_padding.y < 0.0 ? band_end.x : band_end.z);
        float inside = min(box_coverage, is_projective
            ? coverageInPlane(from_padding, padding_half, max(cornerOf(fill_end, from_padding) - max(width_at.x, width_at.y), 0.0), dx, dy)
            : innerCoverage(from_padding, padding_half, fill_end, band_end, band.y));
        float hole;
        if (layer > 0.5) {
            hole = blurredAlpha(at_pixel);
        } else {
            vec2 from_hole = at_pixel - outer.xy;
            hole = is_projective
                ? coverageInPlane(from_hole, outer.zw, cornerRadius(from_hole), dx, dy)
                : coverageNear(from_hole, outer.zw, radii, radii, limits.x);
        }
        pixel = fill * (inside * (1.0 - hole));
    } else {
        vec2 at = clamp(texel, texel_bounds.xy, texel_bounds.zw);
        // At the center of the texel it falls in, a lookup that mixes the
        // four nearest takes that texel alone.
        if (record_kind == kind_nearest) at = floor(at) + 0.5;
        // The atlases have one level, and naming it keeps the lookup free of
        // derivatives, which are undefined inside a branch.
        if (record_kind == kind_glyph || record_kind == kind_corrected) {
            vec3 uv = vec3(at / vec2(textureSize(a8, 0).xy), layer);
            float covered = textureLod(a8, uv, 0.0).r;
            if (record_kind == kind_corrected) covered = correctedCoverage(covered, fill);
            pixel = fill * covered;
        } else {
            vec3 uv = vec3(at / vec2(textureSize(rgba8, 0).xy), layer);
            vec4 straight = textureLod(rgba8, uv, 0.0);
            pixel = fill * vec4(straight.rgb * straight.a, straight.a);
            // `record.vert` gives an image cut by rounded corners their
            // radii and the box they round, and the rest none.
            if (radii != vec4(0.0)) {
                vec2 from_outer = at_pixel - outer.xy;
                pixel *= is_projective
                    ? coverageInPlane(from_outer, outer.zw, cornerRadius(from_outer), dx, dy)
                    : coverageNear(from_outer, outer.zw, radii, radii, limits.x);
            }
        }
    }
    // A rounded clip cuts what it holds by its curves, css-backgrounds-3
    // §corner-clipping. A piece of a plane keeps its half-planes in `cuts`,
    // and its map before them says where its curves are.
    uvec2 curves = cuts;
    if (is_projective) curves = uvec2(planes[cuts.x - 3u].w, planes[cuts.x - 2u].w);
    if (curves.y != 0u) pixel *= clipCoverage(curves, gl_FragCoord.xy);
}
