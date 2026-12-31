#version 450
#extension GL_GOOGLE_include_directive : require
#extension GL_EXT_terminate_invocation : require

// Colors one pixel of a video's picture: samples its luma and its two
// color differences, each from a texture of its own, turns them into red,
// green and blue by the matrix of the file's color space and range, and
// cuts the picture by the rounded corners of its box and by the curves of
// the rounded clips around it.
//
// The two textures are the planes of a picture: the ones the renderer
// uploaded, or the planes of the image a GPU decoder wrote, through a view
// of each. A sample is a byte or two bytes, and the matrix is made for
// either. The color differences are sampled where the picture says they
// lie among its luma: a quarter of a pair left of the middle of their
// texels as H.264 sites them, or in the middle as JPEG does.
//
// A picture stored as red, green, blue and alpha is one texture, bound as
// both. The turns are then four more than they are, and its colors are
// read as they are, with the alpha multiplied into them.

// Whether the picture is in a plane, as video.vert says.
layout(constant_id = 0) const bool is_projective = false;

layout(set = 0, binding = 0) uniform sampler2D luma;
layout(set = 0, binding = 1) uniform sampler2D chroma;
// The buffer of the record pipeline's set, which record.vert describes.
layout(std430, set = 1, binding = 4) readonly buffer Planes {
    vec4 planes[];
};

layout(push_constant) uniform Frame {
    vec4 rect;
    uint target;
    uint cuts;
    uint turns;
    float alpha;
    vec4 part;
    vec4 radii;
    vec4 from_luma;
    vec4 from_blue;
    vec4 from_red;
    vec4 offset;
} frame;

layout(location = 0) in vec2 stored;
layout(location = 1) in vec2 local;

layout(location = 0) out vec4 color;

#include "curves.glsl"
#include "planes.glsl"

void main() {
    vec2 dx = vec2(0.0);
    vec2 dy = vec2(0.0);
    uvec2 curves = uvec2(frame.cuts, frame.turns >> 3);
    if (is_projective) {
        // How far the point of the plane under the pixel moves for a step of
        // one device pixel, as record.frag measures it.
        dx = dFdx(local);
        dy = dFdy(local);
        vec2 point = frame.rect.xy + frame.rect.zw * 0.5 + local;
        if (isCutAway(uvec2(frame.cuts + 3u, frame.turns >> 3), point)) terminateInvocation;
        curves = uvec2(planes[frame.cuts].w, planes[frame.cuts + 1u].w);
    }

    // The picture is the top-left part of its planes, and a sample stays
    // half a texel inside it, so that it mixes in nothing of what a decoder
    // left beside the picture.
    vec2 extent = vec2(frame.from_luma.a, frame.from_blue.a);
    vec2 within = stored * extent;
    vec4 texel = texture(luma, min(within, extent - 0.5 / vec2(textureSize(luma, 0))));
    if ((frame.turns & 4u) == 0u) {
        // The fourth of from_red and of offset say how far a pair lies
        // before the middle of its texels, across and down, in pairs.
        vec2 pairs = vec2(textureSize(chroma, 0));
        vec2 lies = vec2(frame.from_red.a, frame.offset.a) / pairs;
        vec2 differences = texture(chroma, min(within + lies, extent - 0.5 / pairs)).rg;
        texel = vec4(clamp(frame.from_luma.rgb * texel.r + frame.from_blue.rgb * differences.x + frame.from_red.rgb * differences.y + frame.offset.rgb, 0.0, 1.0), 1.0);
    }

    // The distance to a box with one radius for each corner, as the record
    // shader measures a quad's, and coverage over one device pixel.
    float radius = cornerOf(frame.radii, local);
    float coverage = 1.0;
    if (is_projective) {
        // In a plane the picture fades over a pixel too where it ends, which
        // is inside the rectangle where its part goes past 0 or 1.
        vec2 extent = frame.part.zw - frame.part.xy;
        vec2 low = max(-frame.part.xy / extent, 0.0);
        vec2 high = min((1.0 - frame.part.xy) / extent, 1.0);
        vec4 shape = vec4(low + high - 1.0, high - low) * 0.5 * frame.rect.zwzw;
        float rounded = 0.0;
        for (int i = 0; i < 2; i++) {
            coverage = min(coverage, coverageInPlane(local - shape.xy, shape.zw, rounded, dx, dy));
            if (frame.radii == vec4(0.0)) break;
            shape = vec4(0.0, 0.0, frame.rect.zw * 0.5);
            rounded = radius;
        }
    } else if (radius > 0.0) {
        vec2 from_corner = abs(local) - frame.rect.zw * 0.5 + radius;
        float distance = length(max(from_corner, 0.0)) + min(max(from_corner.x, from_corner.y), 0.0) - radius;
        coverage = clamp(0.5 - distance, 0.0, 1.0);
    }
    if (curves.y != 0u) coverage *= clipCoverage(curves, gl_FragCoord.xy);
    // The target blends colors that hold their alpha, as the texel does.
    color = texel * (frame.alpha * coverage);
}
