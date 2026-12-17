//! One scene with every kind of record, drawn by this renderer and by
//! `zui.software.Renderer`, and compared pixel by pixel.
//!
//! The two renderers keep the same rules:
//!
//! - A corner's radius is limited to half the shorter side of its quad.
//! - The edges of a clip move to the nearest boundary between two device
//!   pixels.
//! - An atlas is sampled linearly, and never outside the source rectangle a
//!   record names: a lookup stops at the centers of the source's outermost
//!   texels, so that a neighbor in a packed atlas never shows.
//! - A quad's antialiasing reaches half a device pixel outside its
//!   rectangle.
//! - A pixel's coverage never exceeds the area of the shape inside it.
//!   Where the shape is a rectangle, the coverage is that area exactly: the
//!   share along one axis times the share along the other. Around an arc it
//!   is half a pixel less the distance to the arc, which for a quarter of an
//!   ellipse is the estimate that has a slope of one at the edge.
//! - The background of a quad takes the coverage of what its border
//!   surrounds, and the border takes the rest of the quad's.
//! - A gradient's background at a pixel mixes its two colors premultiplied,
//!   by how far along its line the pixel's center is, and its border is
//!   drawn over that.
//! - A shadow with a blur takes its alpha from the closed form of a blurred
//!   rounded rectangle that gpui uses, and draws out to three standard
//!   deviations and half a device pixel past its rectangle. With no blur it
//!   is a quad with no border.
//!
//! Where both keep the rules, a channel differs by at most one step, which is
//! the rounding of a float to a byte. The scene is a grid of cells, and each
//! cell holds one part: a few records that try one thing. Every part is held
//! to that one step. The report lists what each part measured at each scale,
//! and where its largest difference lies. Beside it go three pictures for
//! each scale: what each renderer drew, and where the two differ by more
//! than one step, brighter the more they differ.
//!
//! A length that must fall on a pixel boundary at every scale is an even
//! number of logical pixels.
//!
//! Modelled on the tests of `std/sort.zig`, which put one table of cases
//! through every implementation.

const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;
const zui = @import("zui");
const Color = zui.geometry.Color;
const Rect = zui.geometry.Rect;
const scene = zui.scene;
const build_options = @import("build_options");
const Renderer = @import("Renderer.zig");
const test_context = @import("test_context.zig");

/// The size of one cell, in logical pixels.
const cell_width = 64;
const cell_height = 48;
const columns = 4;

/// The scales the scene is drawn at. One and a half puts most edges between
/// two device pixels.
const scales = [_]f32{ 1, 1.5, 2 };

const Part = struct {
    name: []const u8,
    records: []const scene.Record,
    /// What the part shows of its cell, in the cell's coordinates. Null shows
    /// all of the cell.
    clip: ?Rect = null,
    opacity: f32 = 1,
    /// The curves of rounded clips that cut the part, in the cell's
    /// coordinates, outermost first, each inside the one before it. `clip`
    /// is then what their padding boxes share.
    curves: []const Curve = &.{},
    /// Rectangles of the cell, in the cell's coordinates, where every pixel
    /// whose center lies inside must have exactly one color in both
    /// pictures, opaque.
    solids: []const Solid = &.{},

    /// The border box of a rounded clip's element, its radii and its
    /// border's widths, as `scene.Curve` keeps them.
    const Curve = struct { rect: Rect, radii: zui.geometry.Corners, widths: zui.geometry.Edges = .{} };

    const Solid = struct { rect: Rect, color: Color };
};

/// The most the two pictures may differ in any channel of any pixel. One
/// step covers the rounding of a float to a byte, which the two renderers do
/// at different points: the shader once, as it writes, and the software
/// renderer after every blend.
const tolerance = 1;

const navy: Color = .rgb(0x102030);
const blue: Color = .rgb(0x2040c0);
const yellow: Color = .rgb(0xffcc00);
const orange: Color = .rgb(0xff8000);
const white: Color = .rgb(0xffffff);

/// Where the parts take their texels from. Each source has a ring of one
/// texel around it in its atlas page. Around the first glyph and the first
/// image the ring repeats the source's own edge, which is what a lookup that
/// stops at the source reads. Around the second of each it holds what the
/// source does not, as a neighbor in a packed atlas does.
const glyph_source: scene.AtlasRect = .{ .x = 40, .y = 80, .w = 12, .h = 12 };
const glyph_beside_others: scene.AtlasRect = .{ .x = 80, .y = 80, .w = 12, .h = 12 };
const glyph_page = 1;
const image_source: scene.AtlasRect = .{ .x = 200, .y = 100, .w = 12, .h = 12 };
const image_beside_others: scene.AtlasRect = .{ .x = 240, .y = 100, .w = 12, .h = 12 };
const image_page = 2;
/// Two glyphs packed side by side, with no texel between them: one of full
/// coverage on the left and one of none on the right.
const packed_first: scene.AtlasRect = .{ .x = 120, .y = 80, .w = 4, .h = 4 };
const packed_second: scene.AtlasRect = .{ .x = 124, .y = 80, .w = 4, .h = 4 };

const parts = parts: {
    // Every quad turns its lengths into fixed point while the table is made.
    @setEvalBranchQuota(20_000);
    break :parts [_]Part{
        .{
            .name = "fill",
            .records = &.{
                .quad(.{ .rect = .{ .x = 4, .y = 4, .w = 24, .h = 16 }, .background = orange }),
                // An edge between two pixels on one axis at a time.
                .quad(.{ .rect = .{ .x = 34.5, .y = 4, .w = 20.25, .h = 16 }, .background = .rgba(0xff800080) }),
                .quad(.{ .rect = .{ .x = 4, .y = 26.25, .w = 24, .h = 16.5 }, .background = .rgba(0xff800080) }),
                .quad(.{ .rect = .{ .x = 36, .y = 26, .w = 20, .h = 16 }, .background = .rgba(0x2040c080) }),
                .quad(.{ .rect = .{ .x = 44, .y = 30, .w = 16, .h = 14 }, .background = .rgba(0xffcc0080) }),
            },
        },
        .{
            .name = "square corner between pixels",
            .records = &.{
                .quad(.{ .rect = .{ .x = 4.75, .y = 4.75, .w = 20.5, .h = 14.5 }, .background = orange }),
                .quad(.{ .rect = .{ .x = 34.3, .y = 6.6, .w = 21.4, .h = 13.8 }, .background = orange }),
                // The inside of this border has such corners too.
                .quad(.{ .rect = .{ .x = 4, .y = 26, .w = 24, .h = 18 }, .background = blue, .border_color = yellow, .border_widths = .all(2.5) }),
            },
        },
        .{
            .name = "radius",
            .records = &.{
                .quad(.{ .rect = .{ .x = 4, .y = 4, .w = 24, .h = 24 }, .background = blue, .corner_radii = .all(8) }),
                // A radius past half the height makes a pill.
                .quad(.{ .rect = .{ .x = 34, .y = 4, .w = 26, .h = 12 }, .background = blue, .corner_radii = .all(100) }),
                .quad(.{ .rect = .{ .x = 34, .y = 22, .w = 24, .h = 22 }, .background = blue, .corner_radii = .{ .top_left = 2, .top_right = 6, .bottom_right = 10, .bottom_left = 14 } }),
            },
        },
        .{ .name = "radius between pixels", .records = &.{
            .quad(.{ .rect = .{ .x = 4.5, .y = 4.25, .w = 25.5, .h = 20.5 }, .background = blue, .corner_radii = .all(7.3) }),
            .quad(.{ .rect = .{ .x = 36.5, .y = 8.5, .w = 21, .h = 21 }, .background = blue, .corner_radii = .all(10.5) }),
        } },
        .{
            .name = "thinner than a pixel",
            .records = &.{
                .quad(.{ .rect = .{ .x = 10.25, .y = 4, .w = 0.5, .h = 30 }, .background = blue }),
                .quad(.{ .rect = .{ .x = 20, .y = 4, .w = 1, .h = 30 }, .background = blue }),
                .quad(.{ .rect = .{ .x = 30.5, .y = 4, .w = 1, .h = 30 }, .background = blue }),
                .quad(.{ .rect = .{ .x = 40.3, .y = 4, .w = 0.3, .h = 30 }, .background = blue }),
                .quad(.{ .rect = .{ .x = 4, .y = 40.25, .w = 50, .h = 0.5 }, .background = blue }),
            },
        },
        .{
            .name = "border",
            .records = &.{
                .quad(.{ .rect = .{ .x = 4, .y = 4, .w = 24, .h = 24 }, .background = blue, .border_color = yellow, .border_widths = .all(4) }),
                .quad(.{ .rect = .{ .x = 34, .y = 4, .w = 24, .h = 24 }, .background = blue, .border_color = .rgba(0xffcc0080), .border_widths = .all(4) }),
                .quad(.{ .rect = .{ .x = 4, .y = 32, .w = 24, .h = 12 }, .border_color = yellow, .border_widths = .all(2) }),
                // The inner edge is between two pixels on one axis.
                .quad(.{ .rect = .{ .x = 34, .y = 32, .w = 24, .h = 12 }, .background = blue, .border_color = yellow, .border_widths = .{ .top = 2, .right = 2.5, .bottom = 2, .left = 2.5 } }),
            },
        },
        .{ .name = "border on some sides", .records = &.{
            .quad(.{ .rect = .{ .x = 4, .y = 4, .w = 24, .h = 40 }, .background = blue, .border_color = yellow, .border_widths = .{ .top = 2, .right = 4, .bottom = 6, .left = 8 } }),
            .quad(.{ .rect = .{ .x = 34, .y = 4, .w = 24, .h = 18 }, .background = blue, .border_color = yellow, .border_widths = .{ .left = 4 } }),
            .quad(.{ .rect = .{ .x = 34, .y = 26, .w = 24, .h = 18 }, .background = blue, .border_color = yellow, .border_widths = .{ .bottom = 4 } }),
        } },
        .{
            .name = "side with no border between pixels",
            // Each top edge lies between two pixels at one of the scales, a
            // quarter of a pixel above a row of centers.
            .records = &.{
                .quad(.{ .rect = .{ .x = 4, .y = 4.75, .w = 16, .h = 15.25 }, .background = blue, .border_color = yellow, .border_widths = .{ .bottom = 4 } }),
                .quad(.{ .rect = .{ .x = 24, .y = 4.5, .w = 16, .h = 15.5 }, .background = blue, .border_color = yellow, .border_widths = .{ .bottom = 4 } }),
                .quad(.{ .rect = .{ .x = 44, .y = 4.375, .w = 16, .h = 15.625 }, .background = blue, .border_color = yellow, .border_widths = .{ .bottom = 4 } }),
            },
        },
        .{
            .name = "border that ends at a side between pixels",
            .records = &.{
                .quad(.{ .rect = .{ .x = 4.25, .y = 4, .w = 39.5, .h = 20 }, .background = blue, .border_color = yellow, .border_widths = .{ .bottom = 2.5 } }),
            },
        },
        .{ .name = "border around a radius", .records = &.{
            .quad(.{ .rect = .{ .x = 4, .y = 4, .w = 56, .h = 40 }, .background = blue, .border_color = yellow, .border_widths = .all(3), .corner_radii = .all(10) }),
        } },
        .{
            .name = "border of four widths around four radii",
            .records = &.{
                .quad(.{
                    .rect = .{ .x = 4, .y = 4, .w = 56, .h = 40 },
                    .background = blue,
                    .border_color = yellow,
                    .border_widths = .{ .top = 2, .right = 4, .bottom = 6, .left = 8 },
                    .corner_radii = .{ .top_left = 4, .top_right = 8, .bottom_right = 12, .bottom_left = 16 },
                }),
            },
        },
        .{ .name = "clip", .clip = .{ .x = 8.4, .y = 6.6, .w = 40.2, .h = 30.9 }, .records = &.{
            .quad(.{ .rect = .{ .x = -10, .y = -10, .w = 100, .h = 100 }, .background = orange }),
            .quad(.{ .rect = .{ .x = 20.5, .y = 20.5, .w = 60, .h = 60 }, .background = blue, .corner_radii = .all(9) }),
        } },
        .{ .name = "rounded clip", .clip = .{ .x = 7, .y = 7, .w = 50, .h = 34 }, .curves = &.{
            .{ .rect = .{ .x = 4, .y = 4, .w = 56, .h = 40 }, .radii = .all(14), .widths = .all(3) },
        }, .records = &.{
            .quad(.{ .rect = .{ .x = -10, .y = -10, .w = 100, .h = 100 }, .background = orange }),
            .quad(.{ .rect = .{ .x = 20.5, .y = 2.5, .w = 50, .h = 50 }, .background = blue }),
        } },
        .{ .name = "rounded clips nested", .clip = .{ .x = 20, .y = 10, .w = 22, .h = 32 }, .curves = &.{
            .{ .rect = .{ .x = 2, .y = 2, .w = 40, .h = 40 }, .radii = .all(16) },
            .{ .rect = .{ .x = 20, .y = 10, .w = 40, .h = 34 }, .radii = .{ .top_left = 12, .bottom_right = 20 } },
        }, .records = &.{
            .quad(.{ .rect = .{ .x = 0, .y = 0, .w = 64, .h = 48 }, .background = yellow }),
        } },
        .{ .name = "glyph", .records = &.{
            .glyph(.{ .x = 4, .y = 4, .w = 12, .h = 12 }, glyph_source, glyph_page, orange),
            .glyph(.{ .x = 4, .y = 24, .w = 12, .h = 12 }, glyph_source, glyph_page, .rgba(0xffffff80)),
            .glyph(.{ .x = 24.5, .y = 4.25, .w = 12, .h = 12 }, glyph_source, glyph_page, orange),
        } },
        .{ .name = "glyph of another size", .records = &.{
            .glyph(.{ .x = 4, .y = 4, .w = 24, .h = 24 }, glyph_source, glyph_page, orange),
            .glyph(.{ .x = 36, .y = 4, .w = 6, .h = 6 }, glyph_source, glyph_page, orange),
            .glyph(.{ .x = 36, .y = 16, .w = 18, .h = 30 }, glyph_source, glyph_page, orange),
        } },
        .{ .name = "glyphs whose coverage is corrected", .records = &.{
            .quad(.{ .rect = .{ .x = 0, .y = 24, .w = 64, .h = 24 }, .background = white }),
            corrected(.glyph(.{ .x = 4, .y = 4, .w = 12, .h = 12 }, glyph_source, glyph_page, white)),
            corrected(.glyph(.{ .x = 20, .y = 4, .w = 12, .h = 12 }, glyph_source, glyph_page, orange)),
            corrected(.glyph(.{ .x = 36.5, .y = 4.25, .w = 12, .h = 12 }, glyph_source, glyph_page, .rgba(0xffffff80))),
            corrected(.glyph(.{ .x = 4, .y = 28, .w = 12, .h = 12 }, glyph_source, glyph_page, .rgb(0x000000))),
            corrected(.glyph(.{ .x = 20, .y = 28, .w = 12, .h = 12 }, glyph_source, glyph_page, navy)),
            corrected(.glyph(.{ .x = 36, .y = 28, .w = 12, .h = 12 }, glyph_source, glyph_page, .rgb(0x777777))),
        } },
        .{ .name = "image", .records = &.{
            .image(.{ .x = 4, .y = 4, .w = 12, .h = 12 }, image_source, image_page, white),
            .image(.{ .x = 24, .y = 4, .w = 12, .h = 12 }, image_source, image_page, .rgba(0x80ffff80)),
            .image(.{ .x = 4.5, .y = 24.25, .w = 12, .h = 12 }, image_source, image_page, white),
        } },
        .{ .name = "image of another size", .records = &.{
            .image(.{ .x = 4, .y = 4, .w = 24, .h = 24 }, image_source, image_page, white),
            .image(.{ .x = 36, .y = 4, .w = 6, .h = 6 }, image_source, image_page, white),
            .image(.{ .x = 36, .y = 16, .w = 18, .h = 30 }, image_source, image_page, white),
        } },
        .{
            .name = "glyph and image beside other texels",
            .records = &.{
                .glyph(.{ .x = 4.5, .y = 4.25, .w = 12, .h = 12 }, glyph_beside_others, glyph_page, orange),
                .glyph(.{ .x = 24, .y = 4, .w = 18, .h = 18 }, glyph_beside_others, glyph_page, orange),
                .image(.{ .x = 4.5, .y = 28.25, .w = 12, .h = 12 }, image_beside_others, image_page, white),
                .image(.{ .x = 24, .y = 26, .w = 18, .h = 18 }, image_beside_others, image_page, white),
            },
        },
        .{
            .name = "glyphs packed side by side",
            // Stretched, and with edges inside pixels, so that the pixels
            // along the edge the two glyphs share sample less than half a
            // texel from the other glyph.
            .records = &.{
                .glyph(.{ .x = 2.25, .y = 4.25, .w = 26.5, .h = 26.5 }, packed_first, glyph_page, orange),
                .glyph(.{ .x = 34.25, .y = 4.25, .w = 26.5, .h = 26.5 }, packed_second, glyph_page, orange),
            },
            .solids = &.{
                .{ .rect = .{ .x = 2.25, .y = 4.25, .w = 26.5, .h = 26.5 }, .color = orange },
                .{ .rect = .{ .x = 34.25, .y = 4.25, .w = 26.5, .h = 26.5 }, .color = navy },
            },
        },
        .{ .name = "cut images", .records = &.{
            scene.Record.image(.{ .x = 4, .y = 4, .w = 13, .h = 13 }, image_source, image_page, white).cutBy(.{ .x = 4, .y = 4, .w = 26, .h = 26 }, .all(11)),
            scene.Record.image(.{ .x = 17, .y = 4, .w = 13, .h = 13 }, image_source, image_page, white).cutBy(.{ .x = 4, .y = 4, .w = 26, .h = 26 }, .all(11)),
            scene.Record.image(.{ .x = 4, .y = 17, .w = 13, .h = 13 }, image_source, image_page, white).cutBy(.{ .x = 4, .y = 4, .w = 26, .h = 26 }, .all(11)),
            scene.Record.image(.{ .x = 17, .y = 17, .w = 13, .h = 13 }, image_source, image_page, white).cutBy(.{ .x = 4, .y = 4, .w = 26, .h = 26 }, .all(11)),
            scene.Record.image(.{ .x = 38, .y = 6, .w = 12, .h = 12 }, image_source, image_page, white).cutBy(.{ .x = 36, .y = 4, .w = 24, .h = 40 }, .{ .top_left = 14, .bottom_right = 6 }),
        } },
        .{ .name = "opacity", .opacity = 0.5, .records = &.{
            .quad(.{ .rect = .{ .x = 4, .y = 4, .w = 24, .h = 24 }, .background = blue, .border_color = yellow, .border_widths = .all(4), .corner_radii = .all(6) }),
            .glyph(.{ .x = 36, .y = 4, .w = 12, .h = 12 }, glyph_source, glyph_page, orange),
            .image(.{ .x = 36, .y = 24, .w = 12, .h = 12 }, image_source, image_page, white),
        } },
        // A record antialiased over a pixel where the two renderers already
        // differ by a step can make it two, so no shadow here shares a
        // pixel with another record's edge.
        .{ .name = "shadow", .records = &.{
            .shadow(.{ .rect = .{ .x = 6, .y = 6, .w = 14, .h = 10 }, .blur = 4, .color = .rgba(0xffcc00c0) }),
            .shadow(.{ .rect = .{ .x = 38, .y = 8, .w = 16, .h = 28 }, .corner_radii = .all(6), .blur = 4, .color = yellow }),
            .shadow(.{ .rect = .{ .x = 8, .y = 32, .w = 14, .h = 8 }, .corner_radii = .all(3), .blur = 1.5, .color = white }),
        } },
        .{
            .name = "shadow under a quad",
            .records = &.{
                .shadow(.{ .rect = .{ .x = 9, .y = 12, .w = 44, .h = 26 }, .corner_radii = .all(8), .blur = 8, .color = .rgba(0x000000e0) }),
                .quad(.{ .rect = .{ .x = 8, .y = 8, .w = 44, .h = 26 }, .background = white }),
            },
            // The shadow is under the quad, which hides it.
            .solids = &.{.{ .rect = .{ .x = 8, .y = 8, .w = 44, .h = 26 }, .color = white }},
        },
        .{ .name = "shadow of four radii", .records = &.{
            .shadow(.{ .rect = .{ .x = 6.5, .y = 6.25, .w = 50.5, .h = 34.5 }, .corner_radii = .{ .top_left = 0, .top_right = 4, .bottom_right = 12, .bottom_left = 17 }, .blur = 5, .color = orange }),
        } },
        .{
            .name = "shadow with little or no blur",
            .records = &.{
                .shadow(.{ .rect = .{ .x = 4.5, .y = 4.5, .w = 24, .h = 18 }, .corner_radii = .all(5), .color = yellow }),
                .shadow(.{ .rect = .{ .x = 36.3, .y = 4.7, .w = 22, .h = 18 }, .corner_radii = .all(5), .blur = 0.25, .color = yellow }),
                // A long, thin shadow pulls its longer side in.
                .shadow(.{ .rect = .{ .x = 6, .y = 32, .w = 52, .h = 4 }, .blur = 3, .color = white }),
                .shadow(.{ .rect = .{ .x = 30, .y = 44, .w = 20, .h = 0 }, .blur = 3, .color = white }),
            },
        },
        // Two records of one border overlap at its corners, so each box
        // has its edges on whole device pixels at every scale, where the
        // two renderers cover a pixel alike.
        .{ .name = "blended corners", .records = &.{
            blended(.styledQuad(.{ .rect = .{ .x = 4, .y = 4, .w = 26, .h = 18 }, .background = white, .border_color = orange, .border_widths = .all(4), .corner_radii = .all(8) }, .{ .top = .solid, .right = .hidden, .bottom = .solid, .left = .hidden }), 0x0f),
            blended(.styledQuad(.{ .rect = .{ .x = 4, .y = 4, .w = 26, .h = 18 }, .border_color = blue, .border_widths = .all(4), .corner_radii = .all(8) }, .{ .top = .hidden, .right = .solid, .bottom = .hidden, .left = .solid }), 0xff),
            blended(.styledQuad(.{ .rect = .{ .x = 34, .y = 4, .w = 26, .h = 18 }, .background = white, .border_color = blue, .border_widths = .{ .top = 2, .right = 6, .bottom = 4, .left = 2 }, .corner_radii = .all(9) }, .{ .top = .hidden, .right = .solid, .bottom = .dashed, .left = .solid }), 0x0f),
            blended(.styledQuad(.{ .rect = .{ .x = 34, .y = 4, .w = 26, .h = 18 }, .border_color = yellow, .border_widths = .{ .top = 2, .right = 6, .bottom = 4, .left = 2 }, .corner_radii = .all(9) }, .{ .top = .solid, .right = .hidden, .bottom = .hidden, .left = .hidden }), 0x03),
            blended(.styledQuad(.{ .rect = .{ .x = 3, .y = 26, .w = 26, .h = 19 }, .background = white, .border_color = orange, .border_widths = .all(5), .corner_radii = .all(8) }, .all(.inset)), 0x0a),
            blended(.styledQuad(.{ .rect = .{ .x = 36, .y = 26, .w = 24, .h = 19 }, .background = white, .border_color = blue, .border_widths = .all(4) }, .{ .top = .dashed, .right = .solid, .bottom = .dotted, .left = .double }), 0x0f),
        } },
        .{ .name = "inset shadow", .records = &.{
            .insetShadow(.{ .rect = .{ .x = 3, .y = 3, .w = 26, .h = 19 }, .border_widths = .all(2), .offset = .{ .y = 4 }, .spread = 2, .color = yellow }),
            .insetShadow(.{ .rect = .{ .x = 34.5, .y = 3.25, .w = 26, .h = 19 }, .corner_radii = .all(8), .border_widths = .{ .top = 1, .right = 3, .bottom = 2, .left = 4 }, .offset = .{ .x = -2, .y = 1 }, .blur = 5, .spread = -1, .color = .rgba(0xffffffc0) }),
            .insetShadow(.{ .rect = .{ .x = 3, .y = 26, .w = 26, .h = 19 }, .corner_radii = .all(6), .offset = .{ .x = 3 }, .blur = 3, .spread = 3, .color = orange }),
            .insetShadow(.{ .rect = .{ .x = 36, .y = 26, .w = 22, .h = 19 }, .corner_radii = .all(5), .spread = 20, .blur = 2, .color = white }),
        } },
        .{ .name = "gradient", .records = &.{
            .gradient(.{ .rect = .{ .x = 4, .y = 4, .w = 26, .h = 18 } }, .{ .angle = 90, .from = orange, .to = blue }),
            .gradient(.{ .rect = .{ .x = 34, .y = 4, .w = 26, .h = 18 } }, .{ .angle = 0, .from = orange, .to = blue }),
            .gradient(.{ .rect = .{ .x = 4.5, .y = 26.25, .w = 25.5, .h = 18 }, .corner_radii = .all(6) }, .{ .angle = 45, .from = yellow, .to = .rgba(0x2040c040) }),
            .gradient(.{ .rect = .{ .x = 34, .y = 26, .w = 26, .h = 18 } }, .{ .angle = 211.5, .from = .rgba(0xffffff00), .to = white }),
        } },
        .{ .name = "gradient with a border", .records = &.{
            .gradient(.{ .rect = .{ .x = 4, .y = 4, .w = 52, .h = 18 }, .border_color = white, .border_widths = .all(2), .corner_radii = .all(9) }, .{ .from = yellow, .to = orange }),
            .gradient(.{ .rect = .{ .x = 4.25, .y = 26.5, .w = 52, .h = 18 }, .border_color = .rgba(0xffffff80), .border_widths = .{ .top = 1.5, .right = 4, .bottom = 2.5, .left = 0.5 } }, .{ .angle = 300, .from = blue, .to = yellow }),
        } },
        .{ .name = "opacity over shadows and gradients", .opacity = 0.5, .records = &.{
            .shadow(.{ .rect = .{ .x = 8, .y = 8, .w = 20, .h = 20 }, .corner_radii = .all(4), .blur = 6, .color = white }),
            .gradient(.{ .rect = .{ .x = 38, .y = 8, .w = 22, .h = 30 }, .border_color = white, .border_widths = .all(2) }, .{ .angle = 135, .from = orange, .to = blue }),
        } },
        .{ .name = "layers", .records = &.{
            .quad(.{ .rect = .{ .x = 4, .y = 4, .w = 40, .h = 30 }, .background = .rgba(0xff80004d) }),
            .quad(.{ .rect = .{ .x = 8, .y = 8, .w = 40, .h = 30 }, .background = .rgba(0x2040c04d) }),
            .quad(.{ .rect = .{ .x = 12, .y = 12, .w = 40, .h = 30 }, .background = .rgba(0xffcc004d) }),
            .quad(.{ .rect = .{ .x = 16, .y = 16, .w = 40, .h = 30 }, .background = .rgba(0xffffff4d) }),
            .glyph(.{ .x = 20, .y = 20, .w = 12, .h = 12 }, glyph_source, glyph_page, .rgba(0x00000080)),
            .image(.{ .x = 36, .y = 20, .w = 12, .h = 12 }, image_source, image_page, .rgba(0xffffff80)),
        } },
        .{ .name = "dashed and dotted sides", .records = &.{
            .styledQuad(.{ .rect = .{ .x = 4, .y = 4, .w = 56, .h = 18 }, .background = white, .border_color = blue, .border_widths = .all(3) }, .all(.dashed)),
            .styledQuad(.{ .rect = .{ .x = 4, .y = 26, .w = 56, .h = 18 }, .background = white, .border_color = navy, .border_widths = .all(2) }, .all(.dotted)),
        } },
        .{ .name = "double, groove and inset sides", .records = &.{
            .styledQuad(.{ .rect = .{ .x = 4, .y = 4, .w = 26, .h = 20 }, .background = white, .border_color = blue, .border_widths = .all(6) }, .all(.double)),
            .styledQuad(.{ .rect = .{ .x = 34, .y = 4, .w = 26, .h = 20 }, .background = white, .border_color = orange, .border_widths = .all(6) }, .all(.groove)),
            .styledQuad(.{ .rect = .{ .x = 4, .y = 26, .w = 56, .h = 18 }, .background = yellow, .border_color = navy, .border_widths = .all(4), .corner_radii = .all(6) }, .{ .top = .inset, .right = .outset, .bottom = .ridge, .left = .solid }),
        } },
        .{ .name = "ramps of a linear gradient", .records = &.{
            .ramp(.{ .x = 4, .y = 4, .w = 56, .h = 18 }, .all(4), .{ .shape = .linear, .extends_before = true, .origin = .{ .x = 0, .y = 0 }, .size = .{ 56, 18 }, .angle = 90, .range = .{ 0, 0.5 }, .from = orange, .to = yellow }),
            .ramp(.{ .x = 4, .y = 4, .w = 56, .h = 18 }, .all(4), .{ .shape = .linear, .extends_after = true, .origin = .{ .x = 0, .y = 0 }, .size = .{ 56, 18 }, .angle = 90, .range = .{ 0.5, 1 }, .from = yellow, .to = blue }),
            .ramp(.{ .x = 4, .y = 26, .w = 56, .h = 18 }, .{}, .{ .shape = .linear, .repeating = true, .origin = .{ .x = 0, .y = 0 }, .size = .{ 8, 0 }, .angle = 45, .range = .{ 0, 0.5 }, .from = navy, .to = navy }),
        } },
        .{ .name = "ramps of radial and conic gradients", .records = &.{
            .ramp(.{ .x = 4, .y = 4, .w = 26, .h = 40 }, .{}, .{ .shape = .radial, .extends_before = true, .extends_after = true, .origin = .{ .x = 13, .y = 20 }, .size = .{ 13, 20 }, .range = .{ 0, 1 }, .from = white, .to = navy }),
            .ramp(.{ .x = 34, .y = 4, .w = 26, .h = 40 }, .all(6), .{ .shape = .conic, .extends_before = true, .extends_after = true, .origin = .{ .x = 13, .y = 20 }, .size = .{ 1, 0 }, .angle = 30, .range = .{ 0, 1 }, .from = orange, .to = blue }),
        } },
    };
};

const rows = (parts.len + columns - 1) / columns;

/// `record`, a glyph, asking for its coverage to be corrected by the
/// luminance of its color, as a glyph of text with darkened stems does.
fn corrected(record: scene.Record) scene.Record {
    var marked = record;
    marked.padding = scene.Record.corrected_flag;
    return marked;
}

/// The side of a source and of the block that holds it with its ring.
const source_side = 12;
const block_side = source_side + 2;

/// The coverage of the glyph at one texel of its source: a ramp from the
/// top-left corner to the bottom-right one.
fn glyphTexel(x: usize, y: usize) u8 {
    return @intCast(@min((x + y) * 12, 255));
}

/// The color of the image at one texel of its source, with straight alpha:
/// tiles of two colors, one of them translucent, and a transparent corner.
fn imageTexel(x: usize, y: usize) Color {
    if (x >= 8 and y >= 8) return .transparent;
    return if ((x / 3 + y / 3) % 2 == 0) .rgba(0x61afefff) else .rgba(0xc678dd99);
}

/// The place in a source that a texel of its block shows: its own, or for
/// the ring the nearest one.
fn nearestInSource(block_x: usize, block_y: usize) [2]usize {
    return .{
        std.math.clamp(block_x, 1, source_side) - 1,
        std.math.clamp(block_y, 1, source_side) - 1,
    };
}

fn isRing(block_x: usize, block_y: usize) bool {
    return block_x == 0 or block_y == 0 or block_x == block_side - 1 or block_y == block_side - 1;
}

/// The texels of a glyph's block, row by row. `beside_others` fills the
/// ring with full coverage.
fn glyphBlock(beside_others: bool) [block_side * block_side]u8 {
    var texels: [block_side * block_side]u8 = undefined;
    for (&texels, 0..) |*texel, index| {
        const x = index % block_side;
        const y = index / block_side;
        const at = nearestInSource(x, y);
        texel.* = if (beside_others and isRing(x, y)) 255 else glyphTexel(at[0], at[1]);
    }
    return texels;
}

/// The texels of an image's block, row by row. `beside_others` fills the
/// ring with opaque white.
fn imageBlock(beside_others: bool) [block_side * block_side * 4]u8 {
    var texels: [block_side * block_side * 4]u8 = undefined;
    for (0..block_side * block_side) |index| {
        const x = index % block_side;
        const y = index / block_side;
        const at = nearestInSource(x, y);
        const color: Color = if (beside_others and isRing(x, y)) white else imageTexel(at[0], at[1]);
        texels[index * 4 ..][0..4].* = .{ color.r, color.g, color.b, color.a };
    }
    return texels;
}

/// The texels of both packed glyphs, row by row.
const packed_texels = texels: {
    var texels: [4 * 8]u8 = undefined;
    for (&texels, 0..) |*texel, index| texel.* = if (index % 8 < 4) 255 else 0;
    break :texels texels;
};

/// The block around `source`: the source and its ring.
fn blockOf(source: scene.AtlasRect) scene.AtlasRect {
    return .{ .x = source.x - 1, .y = source.y - 1, .w = block_side, .h = block_side };
}

/// Fills `drawn` with every part, each in its cell, and the texels the
/// parts read.
fn build(drawn: *scene.Scene, scale: f32) !void {
    drawn.viewport = .{ .w = columns * cell_width, .h = rows * cell_height };
    drawn.scale = scale;
    drawn.background = navy;

    inline for (.{
        .{ scene.AtlasFormat.a8, glyph_page, glyph_source, &glyphBlock(false) },
        .{ scene.AtlasFormat.a8, glyph_page, glyph_beside_others, &glyphBlock(true) },
        .{ scene.AtlasFormat.rgba8, image_page, image_source, &imageBlock(false) },
        .{ scene.AtlasFormat.rgba8, image_page, image_beside_others, &imageBlock(true) },
    }) |upload| {
        try drawn.uploads.append(gpa, .{
            .format = upload[0],
            .page = upload[1],
            .rect = blockOf(upload[2]),
            .start = @intCast(drawn.upload_bytes.items.len),
        });
        try drawn.upload_bytes.appendSlice(gpa, upload[3]);
    }
    try drawn.uploads.append(gpa, .{
        .format = .a8,
        .page = glyph_page,
        .rect = .{ .x = packed_first.x, .y = packed_first.y, .w = 8, .h = 4 },
        .start = @intCast(drawn.upload_bytes.items.len),
    });
    try drawn.upload_bytes.appendSlice(gpa, &packed_texels);

    for (parts, 0..) |part, index| {
        const origin = cellOrigin(index);
        const clip: Rect = part.clip orelse .{ .w = cell_width, .h = cell_height };
        var segment: scene.Segment = .{};
        errdefer segment.records.deinit(gpa);
        try segment.records.appendSlice(gpa, part.records);
        try drawn.segments.append(gpa, segment);
        try drawn.placements.append(gpa, .{
            .offset = .{ .x = origin[0], .y = origin[1] },
            .clip = .{ .x = origin[0] + clip.x, .y = origin[1] + clip.y, .w = clip.w, .h = clip.h },
            .opacity = part.opacity,
        });
        try drawn.items.append(gpa, .{
            .segment = @intCast(index),
            .first = 0,
            .len = @intCast(part.records.len),
            .placement = @intCast(index),
        });
        // As `scene.compose` hands out the curves of rounded clips: each
        // after the one around it, and each placement's innermost.
        var innermost: u32 = scene.Curve.none;
        for (part.curves) |curve| {
            const placed: Rect = .{ .x = origin[0] + curve.rect.x, .y = origin[1] + curve.rect.y, .w = curve.rect.w, .h = curve.rect.h };
            const shape: scene.Record = .curve(placed, curve.radii, curve.widths);
            try drawn.curves.append(gpa, .{ .rect = placed, .radii = shape.a, .widths = shape.b, .parent = innermost });
            innermost = @intCast(drawn.curves.items.len - 1);
        }
        try drawn.placement_curves.append(gpa, innermost);
        if (part.curves.len != 0) drawn.extras.curves = true;
    }
}

/// The top-left corner of the cell of the part at `index`, in logical
/// pixels.
fn cellOrigin(index: usize) [2]f32 {
    return .{ @floatFromInt((index % columns) * cell_width), @floatFromInt((index / columns) * cell_height) };
}

/// The largest difference in one cell, and the pixel that has it.
const Difference = struct {
    largest: u8 = 0,
    x: usize = 0,
    y: usize = 0,
    vulkan: [4]u8 = @splat(0),
    software: [4]u8 = @splat(0),
};

/// A pixel with straight alpha as the premultiplied pixel it was made from.
/// `zui.software.Renderer` keeps premultiplied bytes while it draws and
/// divides by the alpha at the end. Multiplying again gives back the byte
/// it held, since the division moved it by less than half a step.
fn premultiplied(straight: [4]u8) [4]u8 {
    var pixel = straight;
    for (pixel[0..3]) |*channel| {
        channel.* = @round(@as(f32, channel.*) * @as(f32, straight[3]) / 255);
    }
    return pixel;
}

/// A pixel that has a color other than the one its place calls for.
const Stray = struct { x: usize, y: usize, pixel: [4]u8 };

/// The first pixel whose center lies inside `solid`, in the cell at
/// `origin`, and that does not have exactly the solid's color.
fn findStray(pixels: []const u8, width: u32, scale: f32, origin: [2]f32, solid: Part.Solid) ?Stray {
    const left = (origin[0] + solid.rect.x) * scale;
    const top = (origin[1] + solid.rect.y) * scale;
    // Pixel `i` has its center at `i + 0.5`.
    const first_x: usize = @ceil(left - 0.5);
    const end_x: usize = @ceil(left + solid.rect.w * scale - 0.5);
    const first_y: usize = @ceil(top - 0.5);
    const end_y: usize = @ceil(top + solid.rect.h * scale - 0.5);
    const expected: [4]u8 = .{ solid.color.r, solid.color.g, solid.color.b, 255 };
    for (first_y..end_y) |y| {
        for (first_x..end_x) |x| {
            const pixel = pixels[(y * width + x) * 4 ..][0..4].*;
            if (!std.mem.eql(u8, &pixel, &expected)) return .{ .x = x, .y = y, .pixel = pixel };
        }
    }
    return null;
}

test "the software renderer draws every kind of record as this one does" {
    const io = testing.io;
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, build_options.images_dir);
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    const out = &report.writer;

    var failed = false;
    var overall: Difference = .{};
    var overall_part: []const u8 = "";
    var overall_scale: f32 = 0;

    for (scales) |scale| {
        const size: [2]u32 = .{ @round(columns * cell_width * scale), @round(rows * cell_height * scale) };
        var drawn: scene.Scene = .empty;
        defer drawn.deinit(gpa);
        try build(&drawn, scale);

        var vulkan: Renderer = try .init(gpa, io, try test_context.get(), .headless, size);
        defer vulkan.deinit();
        try vulkan.draw(&drawn);
        const vulkan_pixels = try vulkan.readPixels(gpa);
        defer gpa.free(vulkan_pixels);

        var software: zui.software.Renderer = try .init(gpa, io, .headless, size);
        defer software.deinit();
        try software.draw(&drawn);
        const software_pixels = software.pixels();

        // Opaque black wherever the two agree.
        const difference_pixels = try gpa.alloc(u8, vulkan_pixels.len);
        defer gpa.free(difference_pixels);
        @memset(std.mem.bytesAsSlice([4]u8, difference_pixels), .{ 0, 0, 0, 255 });

        try out.print("scale {d}, {d} by {d} device pixels\n", .{ scale, size[0], size[1] });
        for (parts, 0..) |part, index| {
            const origin = cellOrigin(index);
            const left: usize = @round(origin[0] * scale);
            const top: usize = @round(origin[1] * scale);
            const right: usize = @round((origin[0] + cell_width) * scale);
            const bottom: usize = @round((origin[1] + cell_height) * scale);

            var difference: Difference = .{};
            var differing: usize = 0;
            for (top..bottom) |y| {
                for (left..right) |x| {
                    const at = (y * size[0] + x) * 4;
                    const ours = vulkan_pixels[at..][0..4].*;
                    const theirs = premultiplied(software_pixels[at..][0..4].*);
                    var largest: u8 = 0;
                    for (ours, theirs) |a, b| largest = @max(largest, @max(a, b) - @min(a, b));
                    if (largest > tolerance) {
                        differing += 1;
                        const brightness: u8 = @intCast(@min(255, 63 + @as(u32, largest) * 4));
                        difference_pixels[at..][0..3].* = @splat(brightness);
                    }
                    if (largest > difference.largest) {
                        difference = .{ .largest = largest, .x = x, .y = y, .vulkan = ours, .software = theirs };
                    }
                }
            }
            try out.print("  {s}: {d}", .{ part.name, difference.largest });
            if (difference.largest != 0) {
                try out.print(" at {d}, {d}, where Vulkan has {any} and software {any}", .{
                    difference.x, difference.y, difference.vulkan, difference.software,
                });
            }
            if (differing != 0) try out.print(", and {d} pixels differ by more than {d}", .{ differing, tolerance });
            if (difference.largest > tolerance) {
                try out.print(", which is over the tolerance of {d}", .{tolerance});
                failed = true;
            }
            try out.writeByte('\n');
            for (part.solids) |solid| {
                inline for (.{ "Vulkan", "software" }, .{ vulkan_pixels, software_pixels }) |name, pixels| {
                    if (findStray(pixels, size[0], scale, origin, solid)) |stray| {
                        try out.print("    {s} has {any} at {d}, {d}, where only {any} belongs\n", .{ name, stray.pixel, stray.x, stray.y, solid.color });
                        failed = true;
                    }
                }
            }
            if (difference.largest > overall.largest) {
                overall = difference;
                overall_part = part.name;
                overall_scale = scale;
            }
        }

        Renderer.unpremultiply(vulkan_pixels);
        inline for (.{ "vulkan", "software", "difference" }, .{ vulkan_pixels, software_pixels, difference_pixels }) |name, pixels| {
            var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
            const path = try std.mem.print(&path_buffer, "{s}/software-vs-vulkan.{d}.{s}.png", .{ build_options.images_dir, scale, name });
            try zui.image.writePngFile(gpa, io, cwd, path, size[0], size[1], pixels);
        }
    }
    try out.print("largest difference in any channel of any pixel, of 255: {d}", .{overall.largest});
    if (overall.largest != 0) {
        try out.print(", in \"{s}\" at scale {d}, at {d}, {d}", .{ overall_part, overall_scale, overall.x, overall.y });
    }
    try out.writeByte('\n');

    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try std.mem.print(&path_buffer, "{s}/software-vs-vulkan.txt", .{build_options.images_dir});
    try cwd.writeFile(io, .{ .sub_path = path, .data = report.written() });

    if (failed) {
        std.debug.print("{s}", .{report.written()});
        return error.TestExpectedEqual;
    }
}

/// `record` with `flags` as its corners to blend, as `scene.Record.corner_blend`
/// and `corner_after` mark them.
fn blended(record: scene.Record, flags: u8) scene.Record {
    var result = record;
    result.padding = flags;
    return result;
}
