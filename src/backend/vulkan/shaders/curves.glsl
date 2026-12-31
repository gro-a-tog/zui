// How the curves of the rounded clips around a draw cut it, for the
// fragment stages that include this, which declare `planes`, the frame's
// buffer that the renderer writes them into.
//
// NVIDIA's compiler copies a function into every place that calls it, and
// the time it takes grows faster than the code. So a function with a loop
// is called from one place, in a loop over what it is asked.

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

// Whether `p` is inside the outline of the `n` lines at `first` in `planes`,
// by the even-odd rule or the nonzero one.
bool isInsideLines(uint first, uint n, bool is_even_odd, vec2 p) {
    int winding = 0;
    for (uint i = 0u; i < n; i++) {
        vec4 line = planes[first + i];
        if ((line.y <= p.y) == (line.w <= p.y)) continue;
        vec2 edge = line.zw - line.xy;
        float side = edge.x * (p.y - line.y) - edge.y * (p.x - line.x);
        if (line.y <= p.y) {
            if (side > 0.0) winding += 1;
        } else if (side < 0.0) {
            winding -= 1;
        }
    }
    return is_even_odd ? (winding & 1) != 0 : winding != 0;
}

// How much of the pixel centered on `p` the outline of the `n` lines at
// `first` in `planes` covers. Where one line passes, or two that meet, it is
// the distance to the nearest, and where more do, the share of sixteen
// places of the pixel that are inside.
float linesCoverage(uint first, uint n, bool is_even_odd, vec2 p) {
    float nearest = 1e30;
    vec2 on_line = p;
    vec2 way = vec2(1.0, 0.0);
    uint passing = 0u;
    vec4 last = vec4(0.0);
    bool is_joined = true;
    for (uint i = 0u; i < n; i++) {
        vec4 line = planes[first + i];
        vec2 edge = line.zw - line.xy;
        float t = clamp(dot(p - line.xy, edge) / max(dot(edge, edge), 1e-12), 0.0, 1.0);
        vec2 to = line.xy + edge * t - p;
        float d = length(to);
        if (d < nearest) {
            nearest = d;
            on_line = p + to;
            // A line through the middle has no way to it but its normal.
            way = d > 1e-3 ? to / d : vec2(-edge.y, edge.x) / max(length(edge), 1e-6);
        }
        if (d >= 0.75) continue;
        passing += 1u;
        if (passing > 1u && line.xy != last.zw && line.zw != last.xy) is_joined = false;
        last = line;
    }
    // The places to ask about: the pixel's middle where no line passes, a
    // little to either side of a line that passes alone, to one side of two
    // that meet, and else sixteen.
    bool is_edge = passing != 0u && passing <= 2u && is_joined;
    uint places = passing == 0u ? 1u : is_edge ? 3u - passing : 16u;
    uint inside = 0u;
    bool is_first_inside = false;
    for (uint i = 0u; i < places; i++) {
        vec2 at = p;
        if (is_edge) {
            at = on_line + way * (i == 0u ? -0.01 : 0.01);
        } else if (passing != 0u) {
            at = p + (vec2(float(i & 3u), float(i >> 2u)) - 1.5) * 0.25;
        }
        if (!isInsideLines(first, n, is_even_odd, at)) continue;
        inside += 1u;
        if (i == 0u) is_first_inside = true;
    }
    // A line with the same on both of its sides is no edge.
    if (is_edge && (passing == 2u || inside == 1u)) return clamp(0.5 + (is_first_inside ? nearest : -nearest), 0.0, 1.0);
    return float(inside) / float(places);
}

// How far a point is from the stroke along lines, as `Meter` of
// `scene/Outline.zig` measures it, which has the comments.
struct Meter {
    vec2 point;
    float half_width;
    float miter;
    float nearest;
    float along;
    float walked;
};

void take(inout Meter meter, float distance, float along) {
    if (distance + 0.0009765625 >= meter.nearest) return;
    meter.nearest = distance;
    meter.along = along;
}

float crossOf(vec2 a, vec2 b) {
    return a.x * b.y - a.y * b.x;
}

// Where a line whose way is `way_in` meets at `at` one whose way is
// `way_out`.
void bend(inout Meter meter, vec2 at, vec2 way_in, vec2 way_out) {
    vec2 off = meter.point - at;
    if (!(dot(off, way_in) > 0.0 && dot(off, way_out) < 0.0)) return;
    if (meter.miter == 0.0) {
        take(meter, length(off), meter.walked);
        return;
    }
    float outward = crossOf(way_in, way_out) > 0.0 ? -1.0 : 1.0;
    float distance = max(outward * crossOf(way_in, off), outward * crossOf(way_out, off));
    float cosine = dot(way_in, way_out);
    if (meter.miter * meter.miter * (1.0 + cosine) < 2.0) {
        float cut = meter.half_width * (1.0 - sqrt(max((1.0 + cosine) * 0.5, 0.0)));
        vec2 middle = way_in - way_out;
        distance = max(distance, dot(middle / max(length(middle), 1e-6), off) + cut);
    }
    take(meter, distance, meter.walked);
}

// The end of an open contour, whose way out is `way`.
void openEnd(inout Meter meter, vec2 at, vec2 way, float along) {
    vec2 off = meter.point - at;
    float past = dot(off, way);
    if (past > 0.0 && past < 1.0) take(meter, max(abs(crossOf(way, off)), meter.half_width + past), along);
}

// How much of the pixel at `p` from the corner of an outline's box the edge
// that follows its lines covers, where `head` and `form` are the second and
// the third vector of its curve: where the lines are and how many, how far
// outside them the edge is or half the width of a stroke along them, how
// many the figure draws, its miter limit, and 1 for the even-odd rule, 2
// for a stroke, 4 for dashes and 8 where its calm rectangle is inside. The
// vector before the lines is that rectangle, and the one before it the
// dashes'. `coverage` of `scene/Outline.zig` measures the same.
float outlineCoverage(vec4 head, vec4 form, vec2 p) {
    uint first = uint(head.y + 0.5);
    uint n = uint(head.w + 0.5);
    uint drawn = uint(form.y + 0.5);
    uint flags = uint(form.w + 0.5);
    vec4 calm = planes[first - 1u];
    if (all(greaterThan(p, calm.xy)) && all(lessThan(p, calm.zw))) return (flags & 8u) != 0u ? 1.0 : 0.0;
    bool is_even_odd = (flags & 1u) != 0u;
    float by = form.x;
    float share = 0.0;
    // Whether the pixel is too far from the lines for how far the edge is
    // outside them to matter, as it is where the edge is on them.
    bool is_far = by == 0.0 && (flags & 2u) == 0u;
    if (!is_far) {
        float reach = abs(by);
        Meter meter = Meter(p, reach, form.z, 1e30, 0.0, 0.0);
        vec2 start = vec2(0.0);
        vec2 start_way = vec2(0.0);
        vec2 end = vec2(0.0);
        vec2 way = vec2(0.0);
        // One turn more than there are lines, which ends the last contour.
        for (uint i = 0u; i <= drawn; i++) {
            vec4 line = vec4(0.0);
            if (i < drawn) line = planes[first + i];
            vec2 edge = line.zw - line.xy;
            float size = length(edge);
            vec2 its = edge / size;
            bool goes_on = i != 0u && i < drawn && line.xy == end;
            if (i != 0u) {
                if (goes_on || start == end) {
                    bend(meter, end, way, goes_on ? its : start_way);
                } else {
                    openEnd(meter, start, -start_way, 0.0);
                    openEnd(meter, end, way, meter.walked);
                }
            }
            if (i == drawn) break;
            if (!goes_on) {
                start = line.xy;
                start_way = its;
            }
            vec2 off = p - line.xy;
            float t = dot(off, its);
            if (t >= 0.0 && t <= size) take(meter, abs(crossOf(its, off)), meter.walked + t);
            meter.walked += size;
            end = line.zw;
            way = its;
        }
        if ((flags & 2u) != 0u) {
            share = clamp(0.5 + by - meter.nearest, 0.0, 1.0);
            if ((flags & 4u) == 0u) return share;
            vec4 dash = planes[first - 2u];
            float from = abs(meter.along - dash.y * floor(meter.along / dash.y + 0.5));
            if (dash.z > 0.5) return clamp(0.5 + dash.x * 0.5 - length(vec2(from, meter.nearest)), 0.0, 1.0);
            return share * clamp(0.5 + dash.x * 0.5 - from, 0.0, 1.0);
        }
        is_far = 0.5 + reach - meter.nearest <= 0.0;
        if (drawn == n || !is_far) {
            bool is_inside = isInsideLines(first, n, is_even_odd, p);
            if (drawn == n && is_far) return is_inside ? 1.0 : 0.0;
            share = clamp(0.5 + by + (is_inside ? meter.nearest : -meter.nearest), 0.0, 1.0);
            if (drawn == n) return share;
        }
    }
    float fill = linesCoverage(first, n, is_even_odd, p);
    if (is_far) return fill;
    return by > 0.0 ? max(share, fill) : min(share, fill);
}

// How much of the pixel at `from_center` from the middle of a traced
// edge's box the edge lets through, where `box` is the first vector of its
// curve, `head` the second and `form` the third, which only an outline has.
// `scene/contour.zig` measures the same.
float tracedCoverage(vec4 box, vec4 head, vec4 form, vec2 from_center) {
    bool is_outside = head.z > 0.5;
    if (head.x < -1.5) {
        float inside = outlineCoverage(head, form, from_center + box.zw);
        return is_outside ? 1.0 - inside : inside;
    }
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
            share *= tracedCoverage(box, rx, ry, from_center);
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
