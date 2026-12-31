// How far a quad of a plane of a 3D rendering context grows to hold the
// smoothing of its edges, for the vertex stages that include this.

// What a device pixel is in the plane, square to the edges along its y and
// along its x, at the point that `map` takes to `at`, whose w is over zero. A
// step of one along the plane's x moves the point on screen by `along_x`, and
// one along its y by `along_y`. A step along x moves the point away from an
// edge along y by the area the two span over the length of `along_y`. On a
// plane seen nearly edge on the two are far from square, and growing along
// each axis alone cuts the smoothing short.
vec2 pixelInPlane(mat3 map, vec3 at) {
    vec2 on_screen = at.xy / at.z;
    vec2 along_x = (map[0].xy - on_screen * map[0].z) / at.z;
    vec2 along_y = (map[1].xy - on_screen * map[1].z) / at.z;
    return vec2(length(along_y), length(along_x)) / max(abs(along_x.x * along_y.y - along_x.y * along_y.x), 1e-6);
}
