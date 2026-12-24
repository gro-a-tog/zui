// How the curves of the rounded clips around a draw cut it, for the
// fragment stages that include this, which declare `planes`, the frame's
// buffer that the renderer writes them into.

// The direction of corner `corner`, top-left, top-right, bottom-right or
// bottom-left from 0, from a rectangle's center.
vec2 cornerSign(int corner) {
    return vec2(corner == 1 || corner == 2 ? 1.0 : -1.0, corner >= 2 ? 1.0 : -1.0);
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
// across and down, in the order of `cornerSign`, or for a traced edge what
// `tracedCoverage` reads. Near a corner a curve lets through what the inner
// edge of its element's quad covers there, and elsewhere all of the pixel,
// since the scissor cuts its straight edges. `ClipCurve` in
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
