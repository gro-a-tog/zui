#version 450

// Places the picture of a video as one rectangle of four strip vertices.
//
// The rectangle and the radii are in device pixels, measured from the
// target's top-left corner, as the record shader measures, so the viewport
// must start at the target's origin and cover all of it. The fragment stage
// reads the same block of push constants for the colors.

layout(push_constant) uniform Frame {
    // Where the picture draws: x, y, width, height.
    vec4 rect;
    // The target's size.
    vec2 target;
    // The quarter turns clockwise that show the stored picture upright,
    // and four more for a picture stored as red, green, blue and alpha.
    float turns;
    // How opaque the picture draws.
    float alpha;
    // The part of the video the rectangle shows: left, top, right, bottom,
    // each from 0 to 1 of the video as it shows.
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

// Where the vertex is in the stored picture, from 0 to 1 of the picture.
layout(location = 0) out vec2 stored;
// Where the vertex is from the rectangle's center, in device pixels.
layout(location = 1) out vec2 local;

void main() {
    vec2 corner = vec2(gl_VertexIndex & 1, gl_VertexIndex >> 1);
    vec2 shown = mix(frame.part.xy, frame.part.zw, corner);
    int turns = int(frame.turns) & 3;
    stored = turns == 0 ? shown
        : turns == 1 ? vec2(shown.y, 1.0 - shown.x)
        : turns == 2 ? vec2(1.0) - shown
        : vec2(1.0 - shown.y, shown.x);
    local = (corner - 0.5) * frame.rect.zw;
    vec2 position = frame.rect.xy + corner * frame.rect.zw;
    gl_Position = vec4(position / frame.target * 2.0 - 1.0, 0.0, 1.0);
}
