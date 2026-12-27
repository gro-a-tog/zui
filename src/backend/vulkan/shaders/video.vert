#version 450

// Places the picture of a video as one rectangle of four strip vertices.
//
// Lengths are in device pixels, measured from the target's top-left corner
// as the record shader measures, so the viewport must start at the target's
// origin and cover all of it. The fragment stage reads the same block of
// push constants for the colors and the curves.
//
// The picture of a video in a plane of a 3D rendering context goes through
// the plane's map to the screen, as the plane's records do, and its lengths
// are the plane's device pixels. As in the record shader, `is_projective`
// picks one of the two paths when a pipeline is made.

layout(constant_id = 0) const bool is_projective = false;

layout(push_constant) uniform Frame {
    // The box whose corners cut the picture: x, y, width, height.
    vec4 rect;
    // The target's size: its width in the low half, its height in the high.
    uint target;
    // Where the curves of the rounded clips that cut the picture start in
    // the frame's buffer of planes. In a plane, where its map starts there,
    // which names the curves.
    uint cuts;
    // The quarter turns clockwise that show the stored picture upright,
    // and four more for a picture stored as red, green, blue and alpha.
    // The bits above those three are how many curves cut the picture, or in
    // a plane how many half-planes follow its map.
    uint turns;
    // How opaque the picture draws.
    float alpha;
    // The part of the video that would fill the rectangle: left, top, right,
    // bottom. It is from 0 to 1 of the video as it shows, and past them on a
    // side where the picture ends inside the rectangle.
    vec4 part;
    // The radii of the corners the picture is cut by: top-left, top-right,
    // bottom-right, bottom-left.
    vec4 radii;
    // What luma, the blue difference and the red difference each add to
    // red, green and blue, and the offset added after them. The fourth of
    // from_luma and of from_blue are the part of the planes that the
    // picture is, across and down: an image a GPU decoder made is larger
    // than its picture. The fourth of from_red and of offset say where
    // the color differences lie: see video.frag.
    vec4 from_luma;
    vec4 from_blue;
    vec4 from_red;
    vec4 offset;
} frame;

// The buffer of the record pipeline's set, which record.vert describes.
layout(std430, set = 1, binding = 4) readonly buffer Planes {
    vec4 planes[];
};

// Where the vertex is in the stored picture, from 0 to 1 of the picture.
layout(location = 0) out vec2 stored;
// Where the vertex is from the rectangle's center.
layout(location = 1) out vec2 local;

void main() {
    vec2 corner = vec2(gl_VertexIndex & 1, gl_VertexIndex >> 1);
    vec2 shown = mix(frame.part.xy, frame.part.zw, corner);
    if (is_projective) {
        // No scissor cuts along a plane's edges, so the quad ends where the
        // picture does.
        vec2 inside = clamp(shown, 0.0, 1.0);
        corner = mix(corner, (inside - frame.part.xy) / (frame.part.zw - frame.part.xy), notEqual(inside, shown));
        shown = inside;
    }
    uint turns = frame.turns & 3u;
    stored = turns == 0u ? shown
        : turns == 1u ? vec2(shown.y, 1.0 - shown.x)
        : turns == 2u ? vec2(1.0) - shown
        : vec2(1.0 - shown.y, shown.x);
    local = (corner - 0.5) * frame.rect.zw;
    vec2 position = frame.rect.xy + corner * frame.rect.zw;
    vec2 target = vec2(frame.target & 0xffffu, frame.target >> 16);
    if (is_projective) {
        // The map takes logical pixels.
        vec4 map_w = planes[frame.cuts + 2u];
        vec3 at = vec3(position / map_w.w, 1.0);
        vec3 placed = vec3(dot(planes[frame.cuts].xyz, at), dot(planes[frame.cuts + 1u].xyz, at), dot(map_w.xyz, at));
        gl_Position = vec4(placed.xy / target * 2.0 - placed.z, 0.0, placed.z);
        return;
    }
    gl_Position = vec4(position / target * 2.0 - 1.0, 0.0, 1.0);
}
