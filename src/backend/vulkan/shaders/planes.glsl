// How a record of a plane of a 3D rendering context covers a pixel, for the
// fragment stages that include this, which declare `planes`, the frame's
// buffer that `record.vert` describes.

// The value of `corners`, top-left, top-right, bottom-right and bottom-left,
// for the corner in the quadrant that `p` is in, where `p` is measured from
// the center of the rectangle.
float cornerOf(vec4 corners, vec2 p) {
    return p.x < 0.0
        ? (p.y < 0.0 ? corners.x : corners.w)
        : (p.y < 0.0 ? corners.y : corners.z);
}

// Whether any of the `cuts.y` half-planes from `cuts.x` in `planes` cuts
// away the pixel over `point` of the plane, in the plane's device pixels.
// A half-plane cuts hard. Two pieces of a split plane draw the same quad
// with opposite half-planes, so the center of a pixel passes the test of
// one of them.
bool isCutAway(uvec2 cuts, vec2 point) {
    bool is_outside = false;
    for (uint i = 0u; i < cuts.y; i++) {
        vec3 half_plane = planes[cuts.x + i].xyz;
        if (half_plane.x * point.x + half_plane.y * point.y + half_plane.z < 0.0) is_outside = true;
    }
    return is_outside;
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
