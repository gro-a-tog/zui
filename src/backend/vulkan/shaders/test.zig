//! Pixel tests for the shaders that draw a `scene.Record`. Each test draws
//! a few records into a small image on a GPU and checks single pixels
//! against the geometry. A pixel's center is half a pixel past its
//! coordinates. Every image is also saved as a PNG, eight times its size.

const std = @import("std");
const zui = @import("zui");
const Color = zui.geometry.Color;
const Record = zui.scene.Record;
const Mat4 = zui.space.Mat4;
const build_options = @import("build_options");
const Host = @import("harness/Host.zig");

/// The side of the image every scene is drawn into, in device pixels.
const size = 64;

/// How far a channel may be from its expected value. One step covers the
/// rounding of a float to a byte, in the shader's output and in the blend.
const tolerance = 1;

const Program = struct {
    name: []const u8,
    shaders: Host.Shaders,
};

/// The same shader twice: the GLSL pair, and `record.zig` with both stages
/// in one module. Every expectation below holds for each.
const programs = [_]Program{
    .{ .name = "glsl", .shaders = .{
        .vertex = @embedFile("record.vert.spv"),
        .fragment = @embedFile("record.frag.spv"),
    } },
    .{ .name = "zig", .shaders = .{
        .vertex = @embedFile("record.zig.spv"),
        .vertex_entry = "vertex",
        .fragment = @embedFile("record.zig.spv"),
        .fragment_entry = "fragment",
    } },
};

const Scene = struct {
    name: []const u8,
    frame: Host.Frame = .{},
    uploads: []const Upload = &.{},
    records: []const Record = &.{},
    /// The passes of an effect group, drawn in place of `records`.
    passes: []const Pass = &.{},

    const Upload = struct {
        format: zui.scene.AtlasFormat,
        page: u16,
        rect: zui.scene.AtlasRect,
        texels: []const u8,
    };
};

/// A pass of an effect group, laid out as `scene.Record` is, as
/// `Effects.zig` writes one: `record.frag` says what each kind reads of
/// `a`, `b` and `flags`. Its kind is past those `scene.Record.Kind` names.
const Pass = extern struct {
    rect: zui.geometry.Rect,
    a: [4]u16,
    b: [4]u16 = @splat(0),
    color: Color = .transparent,
    border_color: Color = .transparent,
    kind: Kind,
    flags: u8 = 0,
    page: u16 = 0,
    end_color: Color = .transparent,

    const Kind = enum(u8) { blur_across = 16, blur_down = 17, color = 18, bake = 19, composite = 20, backdrop = 21, drop = 22, fold = 23 };

    /// No shape in `b[1]`.
    const no_shape = std.math.maxInt(u16);

    /// The pass of color function `function` with `amount`, as
    /// `Effects.zig` packs one.
    fn colorFunction(rect: zui.geometry.Rect, source: [4]u16, function: u16, amount: f32) Pass {
        const bits: u32 = @bitCast(amount);
        return .{ .rect = rect, .a = source, .b = .{ @truncate(bits), @truncate(bits >> 16), function, 0 }, .kind = .color };
    }
};

comptime {
    std.safety.assert(@sizeOf(Pass) == @sizeOf(Record));
    std.safety.assert(@offsetOf(Pass, "kind") == @offsetOf(Record, "kind"));
    std.safety.assert(@offsetOf(Pass, "flags") == @offsetOf(Record, "padding"));
    std.safety.assert(@offsetOf(Pass, "b") == @offsetOf(Record, "b"));
}

/// A pixel a test expects: x, y, then red, green, blue and alpha as the
/// target holds them, premultiplied.
const Pixel = struct { u32, u32, [4]u8 };

/// One host for every test in the binary: each host loads the driver, and
/// without a display NVIDIA's driver also loads EGL, whose static TLS runs
/// out after about twenty loads in a process. It lives to the end.
var host_instance: ?Host = null;

/// Each of `programs` on the shared host once a scene drew with it, since a
/// driver takes seconds to compile one.
var compiled_programs: [programs.len]?Host.Program = @splat(null);

/// The shared host. It outlives every test, so it takes the page allocator
/// that the test runner builds each test's allocator on, and not
/// `std.testing.allocator`, which checks for leaks when a test ends.
fn sharedHost() !*Host {
    if (host_instance == null) host_instance = try .init(std.heap.page_allocator, .{ .width = size, .height = size });
    return &host_instance.?;
}

/// What every program drew for one scene.
const Drawing = struct {
    pixels: [programs.len][size * size * 4]u8,

    fn init(scene: Scene) !Drawing {
        const host = try sharedHost();
        try host.reset();
        for (scene.uploads) |upload| try host.upload(upload.format, upload.page, upload.rect, upload.texels);

        const has_passes = scene.passes.len != 0;
        const bytes = if (has_passes) std.mem.sliceAsBytes(scene.passes) else std.mem.sliceAsBytes(scene.records);
        var frame = scene.frame;
        frame.draws_passes = has_passes;
        var drawing: Drawing = undefined;
        for (programs, &compiled_programs, &drawing.pixels) |program, *compiled, *pixels| {
            if (compiled.* == null) compiled.* = try .init(host, program.shaders);
            try host.draw(compiled.*.?, frame, bytes, pixels);
            try save(scene.name, program.name, pixels);
        }
        return drawing;
    }

    fn expectPixels(drawing: *const Drawing, expected: []const Pixel) !void {
        var failed = false;
        for (programs, &drawing.pixels) |program, *pixels| {
            for (expected) |pixel| {
                const x, const y, const color = pixel;
                const actual = pixels[(y * size + x) * 4 ..][0..4].*;
                for (color, actual) |want, got| {
                    if (@abs(@as(i16, want) - got) <= tolerance) continue;
                    std.debug.print("{s}: the pixel at {d}, {d} is {any}, expected {any}\n", .{ program.name, x, y, actual, color });
                    failed = true;
                    break;
                }
            }
        }
        if (failed) return error.TestExpectedEqual;
    }

    /// The largest difference in any channel of any pixel between what the
    /// GLSL shader drew and what the Zig shader drew.
    fn largestDifference(drawing: *const Drawing) u8 {
        var largest: u8 = 0;
        for (drawing.pixels[0], drawing.pixels[1]) |glsl, zig| {
            largest = @max(largest, @max(glsl, zig) - @min(glsl, zig));
        }
        return largest;
    }
};

/// Each pixel of a saved image is a square with this many pixels on a side,
/// so that a small image shows its pixels when opened.
const magnify = 8;

/// Saves what one program drew for one scene as a PNG.
fn save(scene: []const u8, program: []const u8, pixels: *const [size * size * 4]u8) !void {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, build_options.images_dir);

    const side = size * magnify;
    const enlarged = try gpa.alloc(u8, side * side * 4);
    defer gpa.free(enlarged);
    for (0..side) |y| {
        for (0..side) |x| {
            const pixel = pixels[((y / magnify) * size + x / magnify) * 4 ..][0..4].*;
            enlarged[(y * side + x) * 4 ..][0..4].* = straight(pixel);
        }
    }

    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try std.mem.print(&path_buffer, "{s}/{s}.{s}.png", .{ build_options.images_dir, scene, program });
    try zui.image.writePngFile(gpa, io, cwd, path, side, side, enlarged);
}

/// A pixel as a PNG holds it, with straight alpha, from one as a target
/// holds it, premultiplied.
fn straight(premultiplied: [4]u8) [4]u8 {
    const alpha: u32 = premultiplied[3];
    if (alpha == 0) return @splat(0);
    var result = premultiplied;
    for (result[0..3]) |*channel| {
        channel.* = @intCast(@min(255, (@as(u32, channel.*) * 255 + alpha / 2) / alpha));
    }
    return result;
}

test straight {
    try std.testing.expectEqual([4]u8{ 255, 0, 0, 255 }, straight(.{ 255, 0, 0, 255 }));
    // Green that covers half a pixel.
    try std.testing.expectEqual([4]u8{ 0, 255, 0, 128 }, straight(.{ 0, 128, 0, 128 }));
    try std.testing.expectEqual([4]u8{ 0, 0, 0, 0 }, straight(.{ 0, 0, 0, 0 }));
}

const nothing: [4]u8 = .{ 0, 0, 0, 0 };

const blue: Color = .rgb(0x2040c0);
const blue_pixel: [4]u8 = .{ 32, 64, 192, 255 };
/// Blue that covers half a pixel.
const half_blue: [4]u8 = .{ 16, 32, 96, 128 };
const yellow: Color = .rgb(0xffcc00);
const yellow_pixel: [4]u8 = .{ 255, 204, 0, 255 };
const orange: Color = .rgb(0xff8000);
const orange_pixel: [4]u8 = .{ 255, 128, 0, 255 };

/// Four by four texels of coverage inside a ring of full coverage. A lookup
/// that strays outside the four by four picks up the ring.
const glyph_texels = [6 * 6]u8{
    255, 255, 255, 255, 255, 255,
    255, 0,   64,  128, 255, 255,
    255, 255, 128, 64,  0,   255,
    255, 32,  32,  32,  32,  255,
    255, 255, 255, 255, 255, 255,
    255, 255, 255, 255, 255, 255,
};
const glyph_block: zui.scene.AtlasRect = .{ .x = 7, .y = 15, .w = 6, .h = 6 };
const glyph_source: zui.scene.AtlasRect = .{ .x = 8, .y = 16, .w = 4, .h = 4 };
/// Page 0 holds full coverage where page 1 holds the glyph, so a shader
/// that ignored the page would show a solid square.
const glyph_uploads = [_]Scene.Upload{
    .{ .format = .a8, .page = 0, .rect = glyph_block, .texels = &@as([6 * 6]u8, @splat(255)) },
    .{ .format = .a8, .page = 1, .rect = glyph_block, .texels = &glyph_texels },
};

/// Two by two texels with their alpha multiplied in inside a ring of opaque
/// white: red and half-transparent green over blue and nothing.
const image_texels = ring ++ ring ++ ring ++ ring ++
    ring ++ [4]u8{ 255, 0, 0, 255 } ++ [4]u8{ 0, 128, 0, 128 } ++ ring ++
    ring ++ [4]u8{ 0, 0, 255, 255 } ++ [4]u8{ 0, 0, 0, 0 } ++ ring ++
    ring ++ ring ++ ring ++ ring;
const ring = [4]u8{ 255, 255, 255, 255 };
const image_block: zui.scene.AtlasRect = .{ .x = 3, .y = 3, .w = 4, .h = 4 };
const image_source: zui.scene.AtlasRect = .{ .x = 4, .y = 4, .w = 2, .h = 2 };
const image_uploads = [_]Scene.Upload{
    .{ .format = .rgba8, .page = 0, .rect = image_block, .texels = &@as([4 * 4 * 4]u8, @splat(255)) },
    .{ .format = .rgba8, .page = 1, .rect = image_block, .texels = &image_texels },
};

const scenes = struct {
    pub const fill: Scene = .{
        .name = "fill",
        .frame = .{ .background = .rgb(0x202020) },
        .records = &.{
            .quad(.{ .rect = .{ .x = 4, .y = 8, .w = 24, .h = 40 }, .background = orange }),
            .quad(.{ .rect = .{ .x = 36, .y = 8, .w = 24, .h = 40 }, .background = .rgba(0xff800080) }),
        },
    };

    pub const corner: Scene = .{
        .name = "corner",
        .records = &.{
            .quad(.{ .rect = .{ .x = 4, .y = 4, .w = 32, .h = 32 }, .background = blue, .corner_radii = .all(12) }),
            // A radius past half the height makes a pill.
            .quad(.{ .rect = .{ .x = 4, .y = 44, .w = 40, .h = 12 }, .background = blue, .corner_radii = .all(100) }),
        },
    };

    pub const half: Scene = .{
        .name = "half",
        .records = &.{
            .quad(.{ .rect = .{ .x = 10.5, .y = 4, .w = 30, .h = 12 }, .background = blue }),
            .quad(.{ .rect = .{ .x = 10.25, .y = 20, .w = 30, .h = 12 }, .background = blue }),
            // A circle of radius 13 around 21.5, 49.5. The centers of the
            // pixels 5 and 12 away from that point lie on it.
            .quad(.{ .rect = .{ .x = 8.5, .y = 36.5, .w = 26, .h = 26 }, .background = blue, .corner_radii = .all(13) }),
        },
    };

    pub const thin: Scene = .{
        .name = "thin",
        .records = &.{
            .quad(.{ .rect = .{ .x = 20.25, .y = 4, .w = 0.5, .h = 20 }, .background = blue }),
            .quad(.{ .rect = .{ .x = 30.5, .y = 4, .w = 0, .h = 20 }, .background = blue }),
            .quad(.{ .rect = .{ .x = 40, .y = 4, .w = 1, .h = 20 }, .background = blue }),
            .quad(.{ .rect = .{ .x = 50.5, .y = 4, .w = 1, .h = 20 }, .background = blue }),
            .quad(.{ .rect = .{ .x = 4, .y = 40.25, .w = 56, .h = 0.5 }, .background = blue }),
            .quad(.{ .rect = .{ .x = 4, .y = 50.5, .w = 56, .h = 0 }, .background = blue }),
        },
    };

    pub const border: Scene = .{
        .name = "border",
        .records = &.{
            .quad(.{ .rect = .{ .x = 4, .y = 4, .w = 24, .h = 24 }, .background = blue, .border_color = yellow, .border_widths = .all(4) }),
            .quad(.{ .rect = .{ .x = 34, .y = 4, .w = 24, .h = 24 }, .background = blue, .border_color = .rgba(0xffcc0080), .border_widths = .all(4) }),
            .quad(.{ .rect = .{ .x = 4, .y = 34, .w = 24, .h = 24 }, .border_color = yellow, .border_widths = .all(2) }),
            .quad(.{ .rect = .{ .x = 34, .y = 34, .w = 24, .h = 24 }, .background = blue, .border_color = yellow, .border_widths = .all(4.5) }),
        },
    };

    pub const wide: Scene = .{
        .name = "wide",
        .records = &.{
            // A border wider than the quad leaves no room for a background.
            .quad(.{ .rect = .{ .x = 4, .y = 4, .w = 16, .h = 16 }, .background = blue, .border_color = yellow, .border_widths = .all(100) }),
            // A left border that reaches past the middle of the quad.
            .quad(.{ .rect = .{ .x = 28, .y = 4, .w = 16, .h = 16 }, .background = blue, .border_color = yellow, .border_widths = .{ .left = 12 } }),
        },
    };

    /// One quad from 4 to 60 on both axes, with a radius and a border width
    /// of its own at every corner and side.
    pub const crossing: Scene = .{
        .name = "crossing",
        .records = &.{
            // The left side lies a quarter of a pixel into column 4, and the
            // top of the border half way down row 21.
            .quad(.{ .rect = .{ .x = 4.25, .y = 4, .w = 39.5, .h = 20 }, .background = blue, .border_color = yellow, .border_widths = .{ .bottom = 2.5 } }),
        },
    };

    pub const corners: Scene = .{
        .name = "corners",
        .records = &.{.quad(.{
            .rect = .{ .x = 4, .y = 4, .w = 56, .h = 56 },
            .background = blue,
            .border_color = yellow,
            .border_widths = .{ .top = 2, .right = 4, .bottom = 6, .left = 8 },
            .corner_radii = .{ .top_left = 4, .top_right = 8, .bottom_right = 12, .bottom_left = 16 },
        })},
    };

    pub const glyph: Scene = .{
        .name = "glyph",
        .uploads = &glyph_uploads,
        .records = &.{
            .glyph(.{ .x = 20, .y = 24, .w = 4, .h = 4 }, glyph_source, 1, orange),
            // Twice the size, so that the filter reads between texels.
            .glyph(.{ .x = 36, .y = 24, .w = 8, .h = 8 }, glyph_source, 1, orange),
        },
    };

    pub const corrected: Scene = .{
        .name = "corrected",
        .uploads = &glyph_uploads,
        .records = &.{
            correctedGlyph(.{ .x = 20, .y = 24, .w = 4, .h = 4 }, .rgb(0xffffff)),
            correctedGlyph(.{ .x = 36, .y = 24, .w = 4, .h = 4 }, .rgb(0x000000)),
        },
    };

    pub const image: Scene = .{
        .name = "image",
        .uploads = &image_uploads,
        .records = &.{
            .image(.{ .x = 10, .y = 10, .w = 2, .h = 2 }, image_source, 1, .rgb(0xffffff)),
            .image(.{ .x = 20, .y = 10, .w = 2, .h = 2 }, image_source, 1, .rgba(0x80ffff80)),
            .image(.{ .x = 30, .y = 10, .w = 8, .h = 8 }, image_source, 1, .rgb(0xffffff)),
        },
    };

    pub const nearest_images: Scene = .{
        .name = "nearest images",
        .uploads = &image_uploads,
        .records = &.{
            // One and a half, two and a half and a half of its size.
            Record.image(.{ .x = 10, .y = 10, .w = 3, .h = 3 }, image_source, 1, .rgb(0xffffff)).sampled(true),
            Record.image(.{ .x = 20, .y = 10, .w = 5, .h = 5 }, image_source, 1, .rgb(0xffffff)).sampled(true),
            Record.image(.{ .x = 30, .y = 10, .w = 1, .h = 1 }, image_source, 1, .rgb(0xffffff)).sampled(true),
        },
    };

    pub const cut_images: Scene = .{
        .name = "cut images",
        .uploads = &image_uploads,
        .records = &.{
            // Four tiles of a box rounded by 12, each cut by the box.
            Record.image(.{ .x = 4, .y = 4, .w = 14, .h = 14 }, image_source, 1, .rgb(0xffffff)).cutBy(.{ .x = 4, .y = 4, .w = 28, .h = 28 }, .all(12)),
            Record.image(.{ .x = 18, .y = 4, .w = 14, .h = 14 }, image_source, 1, .rgb(0xffffff)).cutBy(.{ .x = 4, .y = 4, .w = 28, .h = 28 }, .all(12)),
            Record.image(.{ .x = 4, .y = 18, .w = 14, .h = 14 }, image_source, 1, .rgb(0xffffff)).cutBy(.{ .x = 4, .y = 4, .w = 28, .h = 28 }, .all(12)),
            Record.image(.{ .x = 18, .y = 18, .w = 14, .h = 14 }, image_source, 1, .rgba(0x80ffff80)).cutBy(.{ .x = 4, .y = 4, .w = 28, .h = 28 }, .all(12)),
            // A tile in the middle of a long box, cut by none of its corners.
            Record.image(.{ .x = 40, .y = 20, .w = 8, .h = 8 }, image_source, 1, .rgb(0xffffff)).cutBy(.{ .x = 36.5, .y = 2.5, .w = 25, .h = 59 }, .all(10)),
        },
    };

    pub const shadow: Scene = .{
        .name = "shadow",
        .records = &.{
            // Its top edge passes through the centers of row 8, and the
            // blur has a standard deviation of two pixels.
            .shadow(.{ .rect = .{ .x = 8, .y = 8.5, .w = 48, .h = 20 }, .blur = 4, .color = .rgb(0xffffff) }),
            .shadow(.{ .rect = .{ .x = 8, .y = 36, .w = 20, .h = 20 }, .corner_radii = .all(8), .color = yellow }),
            .shadow(.{ .rect = .{ .x = 36, .y = 36, .w = 20, .h = 20 }, .corner_radii = .{ .top_left = 2, .bottom_right = 9 }, .blur = 3, .color = orange }),
        },
    };

    pub const blended_corners: Scene = .{
        .name = "blended corners",
        .records = &.{
            cornered(.styledQuad(.{ .rect = .{ .x = 2, .y = 2, .w = 28, .h = 28 }, .background = .rgb(0xffffff), .border_color = orange, .border_widths = .all(5), .corner_radii = .all(10) }, .{ .top = .solid, .right = .hidden, .bottom = .solid, .left = .hidden }), 0x0f),
            cornered(.styledQuad(.{ .rect = .{ .x = 2, .y = 2, .w = 28, .h = 28 }, .border_color = yellow, .border_widths = .all(5), .corner_radii = .all(10) }, .{ .top = .hidden, .right = .solid, .bottom = .hidden, .left = .solid }), 0xff),
            cornered(.styledQuad(.{ .rect = .{ .x = 34, .y = 2, .w = 28, .h = 28 }, .background = .rgb(0xffffff), .border_color = orange, .border_widths = .{ .top = 3, .right = 7, .bottom = 5, .left = 2 }, .corner_radii = .all(12) }, .all(.outset)), 0x0a),
            cornered(.styledQuad(.{ .rect = .{ .x = 2, .y = 34, .w = 28, .h = 28 }, .background = .rgb(0xffffff), .border_color = yellow, .border_widths = .all(4) }, .{ .top = .dashed, .right = .solid, .bottom = .dotted, .left = .double }), 0x0f),
        },
    };

    pub const insets: Scene = .{
        .name = "insets",
        .records = &.{
            // No blur: the padding box from 4 to 30 across and 4 to 26
            // down, less a hole moved down by 6 and shrunk by 2.
            .insetShadow(.{ .rect = .{ .x = 2, .y = 2, .w = 30, .h = 26 }, .border_widths = .all(2), .offset = .{ .y = 6 }, .spread = 2, .color = yellow }),
            // Blurred, with rounded corners, a hole moved left and grown.
            .insetShadow(.{ .rect = .{ .x = 34, .y = 2, .w = 28, .h = 28 }, .corner_radii = .all(8), .border_widths = .{ .top = 1, .right = 3, .bottom = 2, .left = 4 }, .offset = .{ .x = -2 }, .blur = 4, .spread = -1, .color = .rgba(0xffffffc0) }),
            // A hole with no area fills the padding box.
            .insetShadow(.{ .rect = .{ .x = 2, .y = 34, .w = 28, .h = 28 }, .corner_radii = .all(6), .spread = 20, .blur = 2, .color = orange }),
            // A hole pushed out of the box by its offset.
            .insetShadow(.{ .rect = .{ .x = 34, .y = 34, .w = 28, .h = 28 }, .offset = .{ .x = 40 }, .color = orange }),
        },
    };

    pub const gradient: Scene = .{
        .name = "gradient",
        .records = &.{
            .gradient(.{ .rect = .{ .x = 0, .y = 0, .w = 64, .h = 16 } }, .{ .angle = 90, .from = .rgb(0x000000), .to = .rgb(0xffffff) }),
            .gradient(.{ .rect = .{ .x = 0, .y = 20, .w = 16, .h = 40 } }, .{ .angle = 0, .from = .rgb(0x000000), .to = .rgb(0xffffff) }),
            .gradient(.{ .rect = .{ .x = 24, .y = 24, .w = 36, .h = 36 }, .border_color = yellow, .border_widths = .all(2), .corner_radii = .all(6) }, .{ .angle = 45, .from = .rgba(0x00000000), .to = .rgb(0xffffff) }),
        },
    };

    pub const opacity: Scene = .{
        .name = "opacity",
        .frame = .{ .opacity = 0.5 },
        .uploads = &(glyph_uploads ++ image_uploads),
        .records = &.{
            .quad(.{ .rect = .{ .x = 4, .y = 4, .w = 12, .h = 12 }, .background = blue }),
            .quad(.{ .rect = .{ .x = 20, .y = 4, .w = 16, .h = 16 }, .background = blue, .border_color = yellow, .border_widths = .all(4) }),
            .glyph(.{ .x = 4, .y = 24, .w = 4, .h = 4 }, glyph_source, 1, orange),
            .image(.{ .x = 20, .y = 24, .w = 2, .h = 2 }, image_source, 1, .rgb(0xffffff)),
        },
    };

    /// A glyph and an image on each page with nothing uploaded, so every
    /// texel they sample is zero and they draw nothing.
    pub const unloaded: Scene = .{
        .name = "unloaded",
        .records = &.{
            .glyph(.{ .x = 20, .y = 24, .w = 4, .h = 4 }, glyph_source, 1, orange),
            .glyph(.{ .x = 28, .y = 24, .w = 4, .h = 4 }, glyph_source, 0, orange),
            .image(.{ .x = 30, .y = 10, .w = 8, .h = 8 }, image_source, 1, .rgb(0xffffff)),
            .image(.{ .x = 44, .y = 10, .w = 2, .h = 2 }, image_source, 0, .rgb(0xffffff)),
        },
    };

    /// Two device pixels for each logical pixel, and everything moved by
    /// 3, 5 logical pixels.
    pub const placement: Scene = .{
        .name = "placement",
        .frame = .{ .scale = 2, .offset = .{ .x = 3, .y = 5 } },
        .uploads = &glyph_uploads,
        .records = &.{
            .quad(.{ .rect = .{ .x = 1, .y = 1, .w = 10, .h = 8 }, .background = blue, .border_color = yellow, .border_widths = .all(1) }),
            .quad(.{ .rect = .{ .x = 14, .y = 14, .w = 12, .h = 12 }, .background = blue, .corner_radii = .all(3) }),
            .glyph(.{ .x = 1, .y = 12, .w = 2, .h = 2 }, glyph_source, 1, orange),
        },
    };

    /// One and a half device pixels for each logical pixel, which puts the
    /// edges of a whole-numbered rectangle on pixel centers.
    pub const fractional: Scene = .{
        .name = "fractional",
        .frame = .{ .scale = 1.5 },
        .records = &.{
            .quad(.{ .rect = .{ .x = 7, .y = 7, .w = 20, .h = 20 }, .background = blue, .border_color = yellow, .border_widths = .all(1) }),
        },
    };

    /// A quad drawn through a plane whose map doubles every length. Its
    /// left edge lands a quarter of a pixel into column 10 and its right
    /// edge a quarter of a pixel into column 50, as in `half`.
    pub const doubled: Scene = .{
        .name = "doubled",
        .frame = .{ .plane = .{ .matrix = .scaling(.{ .x = 2, .y = 2, .z = 1 }) } },
        .records = &.{
            .quad(.{ .rect = .{ .x = 5.125, .y = 4, .w = 20, .h = 10 }, .background = blue }),
        },
    };

    /// Pictures of one color drawn through the map of `doubled`: a whole one,
    /// one in two pieces, and one that ends inside the round box that cuts
    /// it. Each has its left edge a quarter of a pixel into a column, and
    /// the two pieces meet three quarters of a pixel into column 18.
    pub const pictured: Scene = .{
        .name = "pictured",
        .frame = .{ .plane = .{ .matrix = .scaling(.{ .x = 2, .y = 2, .z = 1 }) } },
        .uploads = &image_uploads,
        .records = &.{
            .image(.{ .x = 5.125, .y = 4, .w = 8, .h = 6 }, image_source, 0, orange),
            Record.image(.{ .x = 5.125, .y = 12, .w = 4.25, .h = 6 }, image_source, 0, orange).pieceOf(.{ .x = 5.125, .y = 12, .w = 8, .h = 6 }, .{}),
            Record.image(.{ .x = 9.375, .y = 12, .w = 3.75, .h = 6 }, image_source, 0, orange).pieceOf(.{ .x = 5.125, .y = 12, .w = 8, .h = 6 }, .{}),
            Record.image(.{ .x = 20.125, .y = 4, .w = 4, .h = 14 }, image_source, 0, orange).cutBy(.{ .x = 18.125, .y = 4, .w = 8, .h = 14 }, .all(4)),
        },
    };

    /// Two quads drawn through a plane whose map moves them by 8, 4, and cut
    /// by four half-planes that keep 20.3 to 40.6 across and 10 to 50 down
    /// in the records' coordinates.
    pub const cut: Scene = .{
        .name = "cut",
        .frame = .{ .plane = .{
            .matrix = .translation(.{ .x = 8, .y = 4, .z = 0 }),
            .half_planes = &.{
                .{ .a = 1, .b = 0, .c = -20.3 },
                .{ .a = 0, .b = 1, .c = -10 },
                .{ .a = -1, .b = 0, .c = 40.6 },
                .{ .a = 0, .b = -1, .c = 50 },
            },
        } },
        .records = &.{
            .quad(.{ .rect = .{ .x = 4, .y = 4, .w = 40, .h = 20 }, .background = blue }),
            .quad(.{ .rect = .{ .x = 4, .y = 30, .w = 40, .h = 26 }, .background = orange }),
        },
    };

    /// A plane that a map moves down by half a pixel and a half-plane cuts,
    /// whose letters the offset moves to whole pixels: a glyph, a letter in
    /// colors of its own, a picture and a quad.
    pub const lettered: Scene = .{
        .name = "lettered",
        .frame = .{ .offset = .{ .x = 0, .y = 0.5 }, .plane = .{
            .matrix = .translation(.{ .x = 0, .y = 0.5, .z = 0 }),
            .half_planes = &.{.{ .a = 0, .b = -1, .c = 26.75 }},
        } },
        .uploads = &(glyph_uploads ++ image_uploads),
        .records = &.{
            .glyph(.{ .x = 20, .y = 24, .w = 4, .h = 4 }, glyph_source, 1, orange),
            coloredLetter(.{ .x = 30, .y = 24, .w = 2, .h = 2 }),
            .image(.{ .x = 40, .y = 24, .w = 2, .h = 2 }, image_source, 1, .rgb(0xffffff)),
            .quad(.{ .rect = .{ .x = 50, .y = 24, .w = 8, .h = 8 }, .background = blue }),
        },
    };

    /// A card turned away about its middle and seen through a perspective,
    /// with every kind of record on it, and cut by a slanted half-plane.
    pub const turned: Scene = .{
        .name = "turned",
        .uploads = &(glyph_uploads ++ image_uploads),
        .frame = .{ .background = .rgb(0x202020), .plane = .{
            .matrix = Mat4.translation(.{ .x = 32, .y = 32, .z = 0 })
                .times(.perspective(90))
                .times(.rotationY(0.7))
                .times(.rotationX(-0.3))
                .times(.translation(.{ .x = -32, .y = -32, .z = 0 })),
            .half_planes = &.{.{ .a = 0.3, .b = -1, .c = 40 }},
        } },
        .records = &.{
            .shadow(.{ .rect = .{ .x = 8, .y = 10, .w = 48, .h = 44 }, .corner_radii = .all(6), .blur = 4, .color = .rgba(0x000000c0) }),
            .quad(.{ .rect = .{ .x = 6, .y = 6, .w = 52, .h = 46 }, .background = blue, .border_color = yellow, .border_widths = .{ .top = 2, .right = 3, .bottom = 4, .left = 1.5 }, .corner_radii = .{ .top_left = 3, .top_right = 9, .bottom_right = 12, .bottom_left = 5 } }),
            .gradient(.{ .rect = .{ .x = 12, .y = 12, .w = 40, .h = 10 }, .corner_radii = .all(5) }, .{ .angle = 90, .from = .rgb(0xff0000), .to = .rgb(0x00ff00) }),
            .glyph(.{ .x = 14, .y = 28, .w = 8, .h = 8 }, glyph_source, 1, orange),
            .image(.{ .x = 30, .y = 28, .w = 8, .h = 8 }, image_source, 1, .rgb(0xffffff)),
            .quad(.{ .rect = .{ .x = 40.5, .y = 30, .w = 0.5, .h = 12 }, .background = .rgb(0xffffff) }),
        },
    };

    /// A border in each style: dashed, dotted, a side of each of double,
    /// groove, ridge and inset, and outset beside a hidden side and none.
    pub const styled: Scene = .{
        .name = "styled",
        .frame = .{ .background = .rgb(0x202020) },
        .records = &.{
            .styledQuad(.{ .rect = .{ .x = 2, .y = 2, .w = 28, .h = 28 }, .background = blue, .border_color = yellow, .border_widths = .all(3) }, .all(.dashed)),
            .styledQuad(.{ .rect = .{ .x = 34, .y = 2, .w = 28, .h = 28 }, .border_color = orange, .border_widths = .all(4), .corner_radii = .all(6) }, .all(.dotted)),
            .styledQuad(.{ .rect = .{ .x = 2, .y = 34, .w = 28, .h = 28 }, .background = .rgb(0xe0e0e0), .border_color = .rgb(0x8040c0), .border_widths = .all(6) }, .{ .top = .double, .right = .groove, .bottom = .ridge, .left = .inset }),
            .styledQuad(.{ .rect = .{ .x = 34, .y = 34, .w = 28, .h = 28 }, .background = blue, .border_color = .rgb(0x808080), .border_widths = .{ .top = 5, .right = 5, .bottom = 3, .left = 3 } }, .{ .top = .outset, .right = .outset, .bottom = .hidden, .left = .none }),
        },
    };

    /// Sides as wide as their box, as a line in a gap is one: a double and a
    /// ridge along it, and a double and a groove down it.
    pub const sides: Scene = .{
        .name = "sides",
        .frame = .{ .background = .rgb(0x202020) },
        .records = &.{
            .styledQuad(.{ .rect = .{ .x = 4, .y = 4, .w = 56, .h = 6 }, .border_color = yellow, .border_widths = .{ .top = 6 } }, .{ .top = .double }),
            .styledQuad(.{ .rect = .{ .x = 4, .y = 16, .w = 56, .h = 6 }, .border_color = .rgb(0x808080), .border_widths = .{ .bottom = 6 } }, .{ .bottom = .ridge }),
            .styledQuad(.{ .rect = .{ .x = 4, .y = 28, .w = 6, .h = 32 }, .border_color = yellow, .border_widths = .{ .left = 6 } }, .{ .left = .double }),
            .styledQuad(.{ .rect = .{ .x = 16, .y = 28, .w = 6, .h = 32 }, .border_color = .rgb(0x808080), .border_widths = .{ .right = 6 } }, .{ .right = .groove }),
        },
    };

    /// Ramps, the spans of gradients of many stops: a line of three stops,
    /// a repeating line, a radial and a conic gradient.
    pub const ramps: Scene = .{
        .name = "ramps",
        .records = &.{
            .ramp(.{ .x = 0, .y = 2, .w = 64, .h = 12 }, .{}, .{ .shape = .linear, .origin = .{}, .size = .{ 64, 12 }, .angle = 90, .range = .{ 0, 0.5 }, .from = .rgb(0xff0000), .to = .rgb(0x00ff00), .extends_before = true }),
            .ramp(.{ .x = 0, .y = 2, .w = 64, .h = 12 }, .{}, .{ .shape = .linear, .origin = .{}, .size = .{ 64, 12 }, .angle = 90, .range = .{ 0.5, 1 }, .from = .rgb(0x00ff00), .to = .rgb(0x0000ff), .extends_after = true }),
            .ramp(.{ .x = 0, .y = 16, .w = 64, .h = 8 }, .{}, .{ .shape = .linear, .repeating = true, .origin = .{}, .size = .{ 8, 8 }, .angle = 90, .range = .{ 0, 1 }, .from = .rgb(0xffffff), .to = .rgb(0x000000), .extends_before = true, .extends_after = true }),
            .ramp(.{ .x = 0, .y = 26, .w = 30, .h = 36 }, .all(6), .{ .shape = .radial, .origin = .{ .x = 15, .y = 18 }, .size = .{ 14, 18 }, .range = .{ 0, 1 }, .from = .rgb(0xffcc00), .to = .rgba(0x2040c080), .extends_before = true, .extends_after = true }),
            .ramp(.{ .x = 32, .y = 26, .w = 32, .h = 36 }, .{}, .{ .shape = .conic, .origin = .{ .x = 16, .y = 18 }, .size = .{ 1, 0 }, .angle = 30, .range = .{ 0, 1 }, .from = .rgb(0xff0000), .to = .rgb(0x0000ff), .extends_before = true, .extends_after = true }),
        },
    };

    /// Steps of a blur across and down, wide and narrow, over the source
    /// of four colors, and two that mirror it at its edges.
    pub const blurs: Scene = .{
        .name = "blurs",
        .frame = .{ .source = .rgba8 },
        .uploads = &effect_uploads,
        .passes = &.{
            .{ .rect = .{ .x = 0, .y = 0, .w = 32, .h = 32 }, .a = effect_source, .b = .{ 128, 0, 0, 0 }, .kind = .blur_across },
            .{ .rect = .{ .x = 32, .y = 0, .w = 32, .h = 32 }, .a = effect_source, .b = .{ 128, 0, 0, 0 }, .kind = .blur_down },
            .{ .rect = .{ .x = 0, .y = 32, .w = 32, .h = 32 }, .a = effect_source, .b = .{ 32, 0, 0, 0 }, .kind = .blur_across },
            .{ .rect = .{ .x = 32, .y = 32, .w = 16, .h = 16 }, .a = effect_source, .b = .{ 512, 0, 0, 0 }, .flags = 1, .kind = .blur_across },
            .{ .rect = .{ .x = 48, .y = 32, .w = 16, .h = 16 }, .a = effect_source, .b = .{ 128, 0, 0, 0 }, .flags = 1, .kind = .blur_down },
        },
    };

    /// Each color function of filter-effects-1 on the source of four
    /// colors, and three of them at amounts between their ends.
    pub const colors: Scene = .{
        .name = "colors",
        .frame = .{ .source = .rgba8 },
        .uploads = &effect_uploads,
        .passes = &.{
            .colorFunction(.{ .x = 0, .y = 0, .w = 16, .h = 16 }, effect_source, 1, 1.5),
            .colorFunction(.{ .x = 16, .y = 0, .w = 16, .h = 16 }, effect_source, 2, 0.5),
            .colorFunction(.{ .x = 32, .y = 0, .w = 16, .h = 16 }, effect_source, 3, 1),
            .colorFunction(.{ .x = 48, .y = 0, .w = 16, .h = 16 }, effect_source, 4, 90),
            .colorFunction(.{ .x = 0, .y = 16, .w = 16, .h = 16 }, effect_source, 5, 1),
            .colorFunction(.{ .x = 16, .y = 16, .w = 16, .h = 16 }, effect_source, 6, 0.5),
            .colorFunction(.{ .x = 32, .y = 16, .w = 16, .h = 16 }, effect_source, 7, 2),
            .colorFunction(.{ .x = 48, .y = 16, .w = 16, .h = 16 }, effect_source, 8, 1),
            .colorFunction(.{ .x = 0, .y = 32, .w = 16, .h = 16 }, effect_source, 3, 0.5),
            .colorFunction(.{ .x = 16, .y = 32, .w = 16, .h = 16 }, effect_source, 5, 0.3),
            .colorFunction(.{ .x = 32, .y = 32, .w = 16, .h = 16 }, effect_source, 8, 0.4),
        },
    };

    /// The pass that multiplies a group by its mask and cuts it to its
    /// clip path: by the mask, by each shape of css-shapes-1, and by both.
    pub const bakes: Scene = .{
        .name = "bakes",
        .frame = .{ .source = .rgba8, .shapes = &bake_shapes },
        .uploads = &effect_uploads,
        .passes = &.{
            .{ .rect = .{ .x = 0, .y = 0, .w = 16, .h = 16 }, .a = effect_source, .b = .{ 48, Pass.no_shape, 0, 0 }, .flags = 1, .kind = .bake },
            .{ .rect = .{ .x = 16, .y = 0, .w = 16, .h = 16 }, .a = effect_source, .b = .{ 0, 0, 0, 0 }, .kind = .bake },
            .{ .rect = .{ .x = 32, .y = 0, .w = 16, .h = 16 }, .a = effect_source, .b = .{ 0, 3, 0, 0 }, .kind = .bake },
            .{ .rect = .{ .x = 48, .y = 0, .w = 16, .h = 16 }, .a = effect_source, .b = .{ 0, 5, 0, 0 }, .kind = .bake },
            .{ .rect = .{ .x = 0, .y = 16, .w = 16, .h = 16 }, .a = effect_source, .b = .{ 0, 9, 0, 0 }, .kind = .bake },
            .{ .rect = .{ .x = 16, .y = 16, .w = 16, .h = 16 }, .a = effect_source, .b = .{ 32, 11, 0, 0 }, .flags = 1, .kind = .bake },
            .{ .rect = .{ .x = 32, .y = 16, .w = 16, .h = 16 }, .a = effect_source, .b = .{ 0, 13, 0, 0 }, .kind = .bake },
            .{ .rect = .{ .x = 48, .y = 16, .w = 16, .h = 16 }, .a = effect_source, .b = .{ 0, 22, 0, 0 }, .kind = .bake },
        },
    };

    /// The pass that folds a layer of a mask into the mask the layers
    /// before it made, by each operator of css-masking-1
    /// §the-mask-composite, and a first layer of luminance taken as it is.
    /// The layer is the mask whose alpha rises to the right, and the mask
    /// before it the source's alpha.
    pub const folds: Scene = .{
        .name = "folds",
        .frame = .{ .source = .rgba8 },
        .uploads = &effect_uploads,
        .passes = &.{
            .{ .rect = .{ .x = 0, .y = 0, .w = 16, .h = 16 }, .a = effect_source, .b = .{ 0, 48, 0, 0 }, .kind = .fold },
            .{ .rect = .{ .x = 16, .y = 0, .w = 16, .h = 16 }, .a = effect_source, .b = .{ 0, 48, 1, 0 }, .kind = .fold },
            .{ .rect = .{ .x = 32, .y = 0, .w = 16, .h = 16 }, .a = effect_source, .b = .{ 0, 48, 2, 0 }, .kind = .fold },
            .{ .rect = .{ .x = 48, .y = 0, .w = 16, .h = 16 }, .a = effect_source, .b = .{ 0, 48, 3, 0 }, .kind = .fold },
            .{ .rect = .{ .x = 0, .y = 16, .w = 16, .h = 16 }, .a = effect_source, .b = .{ 0, 48, 12, 0 }, .kind = .fold },
        },
    };

    /// The source composited over the stripes with each blend mode of
    /// compositing-1, `normal` first.
    pub const composites: Scene = .{
        .name = "composites",
        .frame = .{ .source = .rgba8 },
        .uploads = &effect_uploads,
        .passes = &composite_passes,
    };

    /// The first step of a drop shadow: the source's alpha, moved and
    /// colored, at two offsets, and through a map that a perspective bends.
    pub const drops: Scene = .{
        .name = "drops",
        .frame = .{ .source = .rgba8, .shapes = &.{ .{ 1, 0, 9.25, 0 }, .{ 0, 1, 4, 0 }, .{ 0.004, 0, 1, 0 } } },
        .uploads = &effect_uploads,
        .passes = &.{
            .{ .rect = .{ .x = 0, .y = 0, .w = 24, .h = 24 }, .a = effect_source, .b = .{ 3, @bitCast(@as(i16, -2)), 0, 0 }, .color = .rgba(0x00000080), .kind = .drop },
            .{ .rect = .{ .x = 32, .y = 32, .w = 24, .h = 24 }, .a = effect_source, .b = .{ @bitCast(@as(i16, -4)), 5, 0, 0 }, .color = blue, .kind = .drop },
            .{ .rect = .{ .x = 32, .y = 0, .w = 24, .h = 24 }, .a = effect_source, .b = .{ 0, 0, 0, 1 }, .color = blue, .kind = .drop },
        },
    };

    /// A backdrop filter's picture, cut to a rounded border box, and one
    /// that its element's opacity fades by half.
    pub const backdrop: Scene = .{
        .name = "backdrop",
        .frame = .{ .source = .rgba8, .shapes = &.{ .{ 5, 0, 0, 0 }, .{ 4.5, 4, 40, 39.5 }, .{ 10, 4, 14, 0 }, .{ 5, 0, 0, 0 }, .{ 4, 46, 41, 16 }, .{ 0, 0, 0, 0 } } },
        .uploads = &effect_uploads,
        .passes = &.{
            .{ .rect = .{ .x = 4, .y = 4, .w = 41, .h = 40 }, .a = .{ 4, 4, 41, 40 }, .b = .{ 0, 0, 0, 0 }, .kind = .backdrop },
            .{ .rect = .{ .x = 4, .y = 46, .w = 41, .h = 16 }, .a = .{ 4, 4, 41, 16 }, .b = .{ 0, 3, 32768, 0 }, .kind = .backdrop },
        },
    };
};

/// Page 0 of the `rgba8` atlas for the passes, premultiplied as the layers
/// of an effect group hold colors: stripes of red and blue four texels
/// wide in the top-left 48 by 48, the passes' backdrop; the source of four
/// colors, 16 by 16 at 48, 0: red, half-transparent green, blue and grey;
/// and a mask whose alpha rises to the right along the bottom.
const effect_page: [64 * 64 * 4]u8 = page: {
    @setEvalBranchQuota(100_000);
    var texels: [64 * 64 * 4]u8 = @splat(0);
    for (0..64) |y| for (0..64) |x| {
        const texel: [4]u8 = if (x < 48 and y < 48)
            (if ((x / 4) % 2 == 0) .{ 255, 0, 0, 255 } else .{ 0, 0, 255, 255 })
        else if (x >= 48 and y < 16)
            (if (y < 8) (if (x < 56) .{ 255, 0, 0, 255 } else .{ 0, 128, 0, 128 }) else (if (x < 56) .{ 0, 0, 255, 255 } else .{ 128, 128, 128, 255 }))
        else if (y >= 48 and x < 48)
            @splat(@intCast(x * 5))
        else
            @splat(0);
        texels[(y * 64 + x) * 4 ..][0..4].* = texel;
    };
    break :page texels;
};
const effect_uploads = [_]Scene.Upload{
    .{ .format = .rgba8, .page = 0, .rect = .{ .x = 0, .y = 0, .w = 64, .h = 64 }, .texels = &effect_page },
};
/// The source of four colors, as a pass reads it.
const effect_source: [4]u16 = .{ 48, 0, 16, 16 };

/// The shapes of `scenes.bakes`, in device pixels of the target: an inset
/// with rounded corners at 0, an ellipse at 3, the lines of a triangle at 5,
/// a circle at 9, a circle at 11 that a pass cuts its masked source to, at
/// 13 a square with a square hole by the even-odd rule, and at 22 a strip
/// half a pixel wide.
const bake_shapes = [_][4]f32{
    .{ 1, 0, 0, 0 },           .{ 18, 2, 12, 12 },
    .{ 4, 2, 4, 0 },           .{ 2, 0, 0, 0 },
    .{ 40, 8, 7, 4.5 },        .{ 3, 3, 0, 0 },
    .{ 56, 1, 63, 15 },        .{ 63, 15, 49, 15 },
    .{ 49, 15, 56, 1 },        .{ 4, 0, 0, 0 },
    .{ 8, 24, 6.5, 0 },        .{ 4, 0, 0, 0 },
    .{ 24, 24, 7, 0 },         .{ 3, 8, 1, 0 },
    .{ 34, 18, 46, 18 },       .{ 46, 18, 46, 30 },
    .{ 46, 30, 34, 30 },       .{ 34, 30, 34, 18 },
    .{ 37, 21, 43, 21 },       .{ 43, 21, 43, 27 },
    .{ 43, 27, 37, 27 },       .{ 37, 27, 37, 21 },
    .{ 3, 4, 0, 0 },           .{ 52.25, 18, 52.75, 18 },
    .{ 52.75, 18, 52.75, 30 }, .{ 52.75, 30, 52.25, 30 },
    .{ 52.25, 30, 52.25, 18 },
};

/// The source composited with each blend mode, in cells of 12 by 12, four
/// across, `normal` first.
const composite_passes: [12]Pass = passes: {
    var made: [12]Pass = undefined;
    for (&made, 0..) |*pass, mode| {
        const x: f32 = @floatFromInt((mode % 4) * 12);
        const y: f32 = @floatFromInt((mode / 4) * 12);
        pass.* = .{ .rect = .{ .x = x, .y = y, .w = 12, .h = 12 }, .a = .{ 50, 2, 12, 12 }, .b = .{ mode, 0, 0, 0 }, .kind = .composite };
    }
    break :passes made;
};

test "a quad shows its background inside its rectangle and nothing outside" {
    const drawing: Drawing = try .init(scenes.fill);
    const background: [4]u8 = .{ 32, 32, 32, 255 };
    try drawing.expectPixels(&.{
        .{ 16, 28, orange_pixel },
        .{ 4, 8, orange_pixel },
        .{ 27, 47, orange_pixel },
        .{ 3, 28, background },
        .{ 28, 28, background },
        .{ 16, 7, background },
        .{ 16, 48, background },
        // Half-transparent orange, premultiplied, over the gray.
        .{ 48, 28, .{ 144, 80, 16, 255 } },
    });
}

test "a rounded corner leaves the pixels outside its arc uncovered" {
    const drawing: Drawing = try .init(scenes.corner);
    try drawing.expectPixels(&.{
        // The top-left arc has its center at 16, 16.
        .{ 4, 4, nothing },
        .{ 6, 7, nothing },
        .{ 8, 8, blue_pixel },
        // 0.02 of a pixel outside the arc.
        .{ 7, 7, .{ 15, 31, 92, 122 } },
        .{ 35, 4, nothing },
        .{ 4, 35, nothing },
        .{ 35, 35, nothing },
        .{ 4, 20, blue_pixel },
        .{ 20, 4, blue_pixel },
        .{ 20, 20, blue_pixel },
        // The pill's left cap has its center at 10, 50.
        .{ 4, 44, nothing },
        .{ 4, 55, nothing },
        .{ 5, 49, blue_pixel },
        .{ 24, 50, blue_pixel },
        .{ 43, 44, nothing },
    });
}

test "an edge through the center of a pixel covers half of it" {
    const drawing: Drawing = try .init(scenes.half);
    try drawing.expectPixels(&.{
        // Edges at 10.5 and 40.5.
        .{ 9, 10, nothing },
        .{ 10, 10, half_blue },
        .{ 11, 10, blue_pixel },
        .{ 39, 10, blue_pixel },
        .{ 40, 10, half_blue },
        .{ 41, 10, nothing },
        // Edges at 10.25 and 40.25.
        .{ 9, 26, nothing },
        .{ 10, 26, .{ 24, 48, 144, 191 } },
        .{ 40, 26, .{ 8, 16, 48, 64 } },
        .{ 41, 26, nothing },
        // The circle.
        .{ 16, 37, half_blue },
        .{ 9, 44, half_blue },
        .{ 26, 61, half_blue },
        .{ 21, 49, blue_pixel },
        .{ 9, 37, nothing },
    });
}

test "a quad thinner than a pixel covers no more than its area" {
    const drawing: Drawing = try .init(scenes.thin);
    try drawing.expectPixels(&.{
        // Half a pixel wide, inside one pixel.
        .{ 19, 10, nothing },
        .{ 20, 10, half_blue },
        .{ 21, 10, nothing },
        // No width at all, through the centers of a column.
        .{ 30, 10, nothing },
        // One pixel wide, on one column.
        .{ 39, 10, nothing },
        .{ 40, 10, blue_pixel },
        .{ 41, 10, nothing },
        // One pixel wide, half on each of two columns.
        .{ 50, 10, half_blue },
        .{ 51, 10, half_blue },
        .{ 30, 40, half_blue },
        .{ 30, 50, nothing },
    });
}

test "a border is drawn over the background, inside the shape" {
    const drawing: Drawing = try .init(scenes.border);
    try drawing.expectPixels(&.{
        // Four wide: 4 to 8 on the left, 24 to 28 on the right.
        .{ 3, 16, nothing },
        .{ 4, 16, yellow_pixel },
        .{ 7, 16, yellow_pixel },
        .{ 8, 16, blue_pixel },
        .{ 16, 16, blue_pixel },
        .{ 23, 16, blue_pixel },
        .{ 24, 16, yellow_pixel },
        .{ 28, 16, nothing },
        .{ 16, 5, yellow_pixel },
        .{ 16, 26, yellow_pixel },
        // Half-transparent yellow over the blue.
        .{ 36, 16, .{ 144, 134, 96, 255 } },
        .{ 46, 16, blue_pixel },
        // A border around no background.
        .{ 5, 46, yellow_pixel },
        .{ 6, 46, nothing },
        .{ 16, 46, nothing },
        // Four and a half wide: its inner edge passes through the center
        // of the pixel at 38, which shows half of each color.
        .{ 37, 46, yellow_pixel },
        .{ 38, 46, .{ 144, 134, 96, 255 } },
        .{ 39, 46, blue_pixel },
    });
}

test "a border wider than half the quad ends where its width says" {
    const drawing: Drawing = try .init(scenes.wide);
    try drawing.expectPixels(&.{
        .{ 4, 4, yellow_pixel },
        .{ 12, 12, yellow_pixel },
        .{ 19, 19, yellow_pixel },
        .{ 20, 12, nothing },
        // The quad covers 28 to 44, and its left border ends at 40, which
        // is right of its middle.
        .{ 28, 12, yellow_pixel },
        .{ 36, 4, yellow_pixel },
        .{ 39, 12, yellow_pixel },
        .{ 40, 12, blue_pixel },
        .{ 41, 4, blue_pixel },
        .{ 43, 19, blue_pixel },
        .{ 44, 12, nothing },
    });
}

test "where a border ends at an antialiased side, each color covers its share of the pixel" {
    const drawing: Drawing = try .init(scenes.crossing);
    try drawing.expectPixels(&.{
        // Three quarters of column 4 is inside the quad.
        .{ 4, 10, .{ 24, 48, 144, 191 } },
        .{ 4, 22, .{ 191, 153, 0, 191 } },
        // Half of that three quarters is background and half border.
        .{ 4, 21, .{ 108, 100, 72, 191 } },
        .{ 5, 21, .{ 144, 134, 96, 255 } },
    });
}

test "each corner has its own radius and each side its own border width" {
    const drawing: Drawing = try .init(scenes.corners);
    try drawing.expectPixels(&.{
        .{ 32, 32, blue_pixel },
        // The top border is 2 wide.
        .{ 32, 3, nothing },
        .{ 32, 4, yellow_pixel },
        .{ 32, 5, yellow_pixel },
        .{ 32, 6, blue_pixel },
        // The right border is 4 wide.
        .{ 60, 32, nothing },
        .{ 59, 32, yellow_pixel },
        .{ 56, 32, yellow_pixel },
        .{ 55, 32, blue_pixel },
        // The bottom border is 6 wide.
        .{ 32, 60, nothing },
        .{ 32, 59, yellow_pixel },
        .{ 32, 54, yellow_pixel },
        .{ 32, 53, blue_pixel },
        // The left border is 8 wide.
        .{ 3, 32, nothing },
        .{ 4, 32, yellow_pixel },
        .{ 11, 32, yellow_pixel },
        .{ 12, 32, blue_pixel },
        // For each corner, a pixel its radius leaves out and the next
        // smaller radius would cover, then one its radius covers and the
        // next larger would leave out.
        .{ 4, 4, nothing },
        .{ 5, 6, yellow_pixel },
        .{ 58, 5, nothing },
        .{ 56, 6, yellow_pixel },
        .{ 57, 56, nothing },
        .{ 56, 55, yellow_pixel },
        .{ 7, 55, nothing },
        .{ 9, 54, yellow_pixel },
        // The inside of the border. Top-left: the left border is wider
        // than the radius, so the corner is square. The others: an ellipse
        // whose radii are the corner's radius less each of the two widths.
        // For each, a pixel between the ellipse and the square corner, then
        // one inside the ellipse.
        .{ 12, 6, blue_pixel },
        .{ 55, 6, yellow_pixel },
        .{ 53, 9, blue_pixel },
        .{ 55, 53, yellow_pixel },
        .{ 52, 51, blue_pixel },
        .{ 13, 52, yellow_pixel },
        .{ 16, 50, blue_pixel },
    });
}

test "a glyph takes its coverage from the page of the a8 atlas it names" {
    const drawing: Drawing = try .init(scenes.glyph);
    try drawing.expectPixels(&.{
        .{ 19, 24, nothing },
        .{ 20, 24, nothing },
        .{ 21, 24, .{ 64, 32, 0, 64 } },
        .{ 22, 24, .{ 128, 64, 0, 128 } },
        .{ 23, 24, orange_pixel },
        .{ 24, 24, nothing },
        .{ 20, 25, orange_pixel },
        .{ 22, 25, .{ 64, 32, 0, 64 } },
        .{ 23, 25, nothing },
        .{ 21, 26, .{ 32, 16, 0, 32 } },
        .{ 20, 27, orange_pixel },
        .{ 20, 28, nothing },
        // At twice the size the outermost pixels hold the outermost texels
        // and none of the ring around them.
        .{ 36, 24, nothing },
        .{ 43, 24, orange_pixel },
        .{ 36, 31, orange_pixel },
        // A quarter of the way from a texel of 255 to a texel of 0.
        .{ 43, 26, .{ 64, 32, 0, 64 } },
    });
}

/// A glyph of `glyph_source` that asks for its coverage to be corrected by
/// the luminance of `color`.
fn correctedGlyph(rect: zui.geometry.Rect, color: Color) Record {
    var record: Record = .glyph(rect, glyph_source, 1, color);
    record.padding = Record.corrected_flag;
    return record;
}

test "a corrected glyph's coverage blends as in linear light, after Skia's contrast for dark text" {
    const drawing: Drawing = try .init(scenes.corrected);
    try drawing.expectPixels(&.{
        // White text: coverage 64, 128 and 32 of 255 is that share of the
        // light, which sRGB writes as 137, 188 and 99.
        .{ 20, 24, nothing },
        .{ 21, 24, .{ 137, 137, 137, 137 } },
        .{ 22, 24, .{ 188, 188, 188, 188 } },
        .{ 23, 24, .{ 255, 255, 255, 255 } },
        .{ 21, 26, .{ 99, 99, 99, 99 } },
        // Black text first gains a + (1 - a) a / 2, and covers what takes
        // that much light from white: 43, 91 and 21 of 255.
        .{ 36, 24, nothing },
        .{ 37, 24, .{ 0, 0, 0, 43 } },
        .{ 38, 24, .{ 0, 0, 0, 91 } },
        .{ 39, 24, .{ 0, 0, 0, 255 } },
        .{ 37, 26, .{ 0, 0, 0, 21 } },
    });
}

test "an image takes its texels from the rgba8 atlas and multiplies them by its tint" {
    const drawing: Drawing = try .init(scenes.image);
    try drawing.expectPixels(&.{
        .{ 10, 10, .{ 255, 0, 0, 255 } },
        .{ 11, 10, .{ 0, 128, 0, 128 } },
        .{ 10, 11, .{ 0, 0, 255, 255 } },
        .{ 11, 11, nothing },
        .{ 12, 10, nothing },
        // The tint halves red and alpha.
        .{ 20, 10, .{ 64, 0, 0, 128 } },
        .{ 21, 10, .{ 0, 64, 0, 64 } },
        .{ 20, 11, .{ 0, 0, 128, 128 } },
        // Four times the size.
        .{ 30, 10, .{ 255, 0, 0, 255 } },
        .{ 37, 10, .{ 0, 128, 0, 128 } },
        .{ 30, 17, .{ 0, 0, 255, 255 } },
        .{ 37, 17, nothing },
    });
}

test "an image by nearest texels takes the earlier of two that a pixel's center is between" {
    const drawing: Drawing = try .init(scenes.nearest_images);
    try drawing.expectPixels(&.{
        .{ 10, 10, .{ 255, 0, 0, 255 } },
        .{ 11, 11, .{ 255, 0, 0, 255 } },
        .{ 12, 11, .{ 0, 128, 0, 128 } },
        .{ 11, 12, .{ 0, 0, 255, 255 } },
        .{ 22, 12, .{ 255, 0, 0, 255 } },
        .{ 23, 12, .{ 0, 128, 0, 128 } },
        .{ 22, 13, .{ 0, 0, 255, 255 } },
        .{ 30, 10, .{ 255, 0, 0, 255 } },
    });
}

test "a box with rounded corners cuts each tile of a picture where its corners reach" {
    const drawing: Drawing = try .init(scenes.cut_images);
    try drawing.expectPixels(&.{
        // Outside the box's top-left arc, in the first tile, nothing.
        .{ 5, 5, nothing },
        // Where two tiles meet at the box's edge, far from a corner, the
        // picture.
        .{ 17, 5, .{ 0, 128, 0, 128 } },
        // The tile in the middle of the long box keeps every pixel.
        .{ 40, 20, .{ 255, 0, 0, 255 } },
    });
}

test "a shadow fades as a Gaussian does across a straight edge" {
    const drawing: Drawing = try .init(scenes.shadow);
    try drawing.expectPixels(&.{
        // Far inside, the shadow is whole.
        .{ 32, 18, .{ 255, 255, 255, 255 } },
        // On the edge, half of the Gaussian lies inside.
        .{ 32, 8, .{ 128, 128, 128, 128 } },
        // Two standard deviations out, 2.3% of it does.
        .{ 32, 4, .{ 6, 6, 6, 6 } },
        // Past three standard deviations nothing is drawn.
        .{ 32, 1, nothing },
        // With no blur, a shadow is a quad with rounded corners.
        .{ 18, 46, yellow_pixel },
        .{ 8, 36, nothing },
        // Past three standard deviations from a rounded corner, nothing.
        .{ 59, 59, nothing },
    });
}

test "an inset shadow fills its padding box outside its hole, blurred or not" {
    const drawing: Drawing = try .init(scenes.insets);
    try drawing.expectPixels(&.{
        // Above the hole, and beside it by the spread.
        .{ 16, 5, yellow_pixel },
        .{ 16, 11, yellow_pixel },
        .{ 5, 20, yellow_pixel },
        // In the hole, and on the border, nothing.
        .{ 16, 20, nothing },
        .{ 16, 2, nothing },
        // The blurred hole: nothing far inside it, all of the color at the
        // padding box's edge far from the hole.
        .{ 47, 16, nothing },
        // The closed hole fills the padding box, and the hole moved out of
        // the box leaves all of it shadowed.
        .{ 16, 48, .{ 255, 128, 0, 255 } },
        .{ 48, 48, .{ 255, 128, 0, 255 } },
        .{ 1, 48, nothing },
    });
}

test "a gradient mixes its colors along its line" {
    const drawing: Drawing = try .init(scenes.gradient);
    try drawing.expectPixels(&.{
        // At 90 degrees the line runs from the left edge to the right, and
        // the center of pixel 31 is 31.5 of its 64 pixels along.
        .{ 0, 8, .{ 2, 2, 2, 255 } },
        .{ 31, 8, .{ 126, 126, 126, 255 } },
        .{ 63, 8, .{ 253, 253, 253, 255 } },
        // At 0 it runs from the bottom up.
        .{ 8, 59, .{ 3, 3, 3, 255 } },
        .{ 8, 20, .{ 252, 252, 252, 255 } },
        // At 45 it runs from the bottom-left corner to the top-right, and
        // the colors mix with their alpha multiplied in.
        .{ 41, 41, .{ 128, 128, 128, 128 } },
        // 12.73 pixels past the center of a line that runs across the
        // padding box inside the border, 45.25 long, so 0.78 of the way.
        .{ 50, 32, .{ 199, 199, 199, 199 } },
        // The border is drawn over it.
        .{ 41, 24, yellow_pixel },
    });
}

test "opacity scales every kind of record" {
    const drawing: Drawing = try .init(scenes.opacity);
    try drawing.expectPixels(&.{
        .{ 10, 10, half_blue },
        .{ 22, 12, .{ 128, 102, 0, 128 } },
        .{ 28, 12, .{ 16, 32, 96, 128 } },
        .{ 7, 24, .{ 128, 64, 0, 128 } },
        .{ 20, 24, .{ 128, 0, 0, 128 } },
        .{ 21, 24, .{ 0, 64, 0, 64 } },
    });
}

test "a scene samples none of the texels an earlier scene uploaded" {
    // This scene uploads to both pages of both atlases, where the next
    // scene's records sample.
    _ = try Drawing.init(scenes.opacity);
    const drawing: Drawing = try .init(scenes.unloaded);
    try drawing.expectPixels(&.{
        .{ 23, 24, nothing },
        .{ 20, 25, nothing },
        .{ 29, 25, nothing },
        .{ 30, 10, nothing },
        .{ 37, 10, nothing },
        .{ 30, 17, nothing },
        .{ 44, 10, nothing },
        .{ 45, 11, nothing },
    });
}

test "scale and offset place a record in device pixels" {
    const drawing: Drawing = try .init(scenes.placement);
    try drawing.expectPixels(&.{
        // The first quad covers 8 to 28 across and 12 to 28 down, with a
        // border two device pixels wide.
        .{ 7, 20, nothing },
        .{ 8, 20, yellow_pixel },
        .{ 9, 20, yellow_pixel },
        .{ 10, 20, blue_pixel },
        .{ 25, 20, blue_pixel },
        .{ 26, 20, yellow_pixel },
        .{ 28, 20, nothing },
        .{ 20, 11, nothing },
        .{ 20, 13, yellow_pixel },
        .{ 20, 14, blue_pixel },
        // The second covers 34 to 58 and 38 to 62, with a radius of six
        // device pixels.
        .{ 35, 38, nothing },
        .{ 36, 40, blue_pixel },
        .{ 46, 50, blue_pixel },
        // The glyph covers 8 to 12 and 34 to 38, a device pixel a texel.
        .{ 8, 34, nothing },
        .{ 9, 34, .{ 64, 32, 0, 64 } },
        .{ 11, 34, orange_pixel },
        .{ 12, 34, nothing },
    });
}

test "a fractional scale antialiases the edges it puts between pixels" {
    const drawing: Drawing = try .init(scenes.fractional);
    try drawing.expectPixels(&.{
        // The quad covers 10.5 to 40.5, and its border ends at 12 and 39.
        .{ 9, 20, nothing },
        .{ 10, 20, .{ 128, 102, 0, 128 } },
        .{ 11, 20, yellow_pixel },
        .{ 12, 20, blue_pixel },
        .{ 38, 20, blue_pixel },
        .{ 39, 20, yellow_pixel },
        .{ 40, 20, .{ 128, 102, 0, 128 } },
        .{ 41, 20, nothing },
    });
}

test "through a plane, a quad lands where the map puts it and its edge is smoothed over one pixel on screen" {
    const drawing: Drawing = try .init(scenes.doubled);
    try drawing.expectPixels(&.{
        // A quarter of a pixel on screen is an eighth of the plane's unit,
        // so the edge must be measured on screen to cover three quarters.
        .{ 9, 16, nothing },
        .{ 10, 16, .{ 24, 48, 144, 191 } },
        .{ 11, 16, blue_pixel },
        .{ 49, 16, blue_pixel },
        .{ 50, 16, .{ 8, 16, 48, 64 } },
        .{ 51, 16, nothing },
        // From 8 to 28 down.
        .{ 30, 7, nothing },
        .{ 30, 8, blue_pixel },
        .{ 30, 27, blue_pixel },
        .{ 30, 28, nothing },
    });
}

test "through a plane, a picture's edge is smoothed as a quad's is, and its pieces meet with no share left out" {
    const drawing: Drawing = try .init(scenes.pictured);
    const most: [4]u8 = .{ 191, 96, 0, 191 };
    const least: [4]u8 = .{ 64, 32, 0, 64 };
    for ([_]u32{ 14, 30 }) |y| try drawing.expectPixels(&.{
        .{ 9, y, nothing },
        .{ 10, y, most },
        .{ 11, y, orange_pixel },
        .{ 18, y, orange_pixel },
        .{ 19, y, orange_pixel },
        .{ 25, y, orange_pixel },
        .{ 26, y, least },
        .{ 27, y, nothing },
    });
    try drawing.expectPixels(&.{
        .{ 14, 7, nothing },
        .{ 14, 8, orange_pixel },
        .{ 14, 19, orange_pixel },
        .{ 14, 20, nothing },
        .{ 14, 23, nothing },
        .{ 14, 24, orange_pixel },
        .{ 14, 35, orange_pixel },
        .{ 14, 36, nothing },
        .{ 39, 22, nothing },
        .{ 40, 22, most },
        .{ 41, 22, orange_pixel },
        .{ 47, 22, orange_pixel },
        .{ 48, 22, least },
        .{ 49, 22, nothing },
    });
}

/// A letter of `image_source`, in colors of its own.
fn coloredLetter(rect: zui.geometry.Rect) Record {
    var record: Record = .image(rect, image_source, 1, .rgb(0xffffff));
    record.padding = 0;
    return record;
}

test "the offset of a plane moves its letters alone, and what cuts the plane stays" {
    const drawing: Drawing = try .init(scenes.lettered);
    try drawing.expectPixels(&.{
        // The glyph has its own pixels, a whole one down.
        .{ 20, 24, nothing },
        .{ 21, 25, .{ 64, 32, 0, 64 } },
        .{ 22, 25, .{ 128, 64, 0, 128 } },
        .{ 23, 25, orange_pixel },
        .{ 20, 26, orange_pixel },
        // The half-plane keeps what is above 27.25 on screen.
        .{ 20, 27, nothing },
        .{ 20, 28, nothing },
        .{ 30, 24, nothing },
        .{ 30, 25, .{ 255, 0, 0, 255 } },
        .{ 31, 25, .{ 0, 128, 0, 128 } },
        .{ 30, 26, .{ 0, 0, 255, 255 } },
        // The picture and the quad stay between two pixels: each covers half
        // of row 24, and the picture is halfway from red to blue in row 25.
        .{ 40, 24, .{ 128, 0, 0, 128 } },
        .{ 40, 25, .{ 128, 0, 128, 255 } },
        .{ 52, 24, half_blue },
        .{ 52, 25, blue_pixel },
    });
}

test "four half-planes cut a quad hard to their common part" {
    const drawing: Drawing = try .init(scenes.cut);
    try drawing.expectPixels(&.{
        // On screen the half-planes keep 28.3 to 48.6 across and 14 to 54
        // down, with no smoothing. The first quad lies from 12 to 52 across
        // and 8 to 28 down.
        .{ 12, 20, nothing },
        .{ 27, 20, nothing },
        .{ 28, 20, blue_pixel },
        .{ 48, 20, blue_pixel },
        .{ 49, 20, nothing },
        .{ 30, 13, nothing },
        .{ 30, 14, blue_pixel },
        .{ 30, 27, blue_pixel },
        .{ 30, 28, nothing },
        // The second lies from 34 to 60 down, so the last half-plane cuts
        // it at 54.
        .{ 27, 40, nothing },
        .{ 28, 40, orange_pixel },
        .{ 48, 40, orange_pixel },
        .{ 49, 40, nothing },
        .{ 40, 33, nothing },
        .{ 40, 34, orange_pixel },
        .{ 40, 53, orange_pixel },
        .{ 40, 54, nothing },
    });
}

test "a styled border draws each side in its style over the background" {
    const drawing: Drawing = try .init(scenes.styled);
    try drawing.expectPixels(&.{
        // A dashed side ends in a whole dash at each corner.
        .{ 3, 3, yellow_pixel },
        .{ 15, 15, blue_pixel },
        // An outset side at the top rises: WebKit's lighter grey.
        .{ 48, 35, .{ 212, 212, 212, 255 } },
        // A hidden side and a side of no style show the background.
        .{ 48, 61, blue_pixel },
        .{ 35, 48, blue_pixel },
    });
}

test "a double side as wide as its box shows both its lines" {
    const drawing: Drawing = try .init(scenes.sides);
    const between: [4]u8 = .{ 0x20, 0x20, 0x20, 255 };
    try drawing.expectPixels(&.{
        .{ 30, 4, yellow_pixel },
        .{ 30, 5, yellow_pixel },
        .{ 30, 6, between },
        .{ 30, 7, between },
        .{ 30, 8, yellow_pixel },
        .{ 30, 9, yellow_pixel },
        .{ 4, 44, yellow_pixel },
        .{ 6, 44, between },
        .{ 9, 44, yellow_pixel },
    });
}

test "a ramp draws its span of a gradient and leaves the rest to the next" {
    const drawing: Drawing = try .init(scenes.ramps);
    try drawing.expectPixels(&.{
        // Three stops along 64 pixels: red, green at the middle, blue.
        .{ 0, 8, .{ 251, 4, 0, 255 } },
        .{ 31, 8, .{ 4, 251, 0, 255 } },
        .{ 63, 8, .{ 0, 4, 251, 255 } },
        // A line that repeats every 8 pixels, from white to black.
        .{ 0, 20, .{ 239, 239, 239, 255 } },
        .{ 4, 20, .{ 112, 112, 112, 255 } },
        .{ 8, 20, .{ 239, 239, 239, 255 } },
    });
}

test "a blur pass mixes the source along its axis and reads nothing past it" {
    const drawing: Drawing = try .init(scenes.blurs);
    try drawing.expectPixels(&.{
        .{ 30, 2, nothing },
        // Within two texels of red on every side, a narrow blur is red.
        .{ 2, 34, .{ 255, 0, 0, 255 } },
    });
}

test "a color pass applies its function to the premultiplied source" {
    const drawing: Drawing = try .init(scenes.colors);
    try drawing.expectPixels(&.{
        // Brightness 1.5 keeps red and lightens grey.
        .{ 2, 2, .{ 255, 0, 0, 255 } },
        .{ 10, 10, .{ 192, 192, 192, 255 } },
        // Half-transparent green stays half transparent.
        .{ 10, 2, .{ 0, 128, 0, 128 } },
        // Grayscale makes red its luminance.
        .{ 34, 2, .{ 54, 54, 54, 255 } },
        // Invert makes blue yellow.
        .{ 2, 26, .{ 255, 255, 0, 255 } },
        // Opacity halves red.
        .{ 18, 18, .{ 128, 0, 0, 128 } },
    });
}

test "a bake pass multiplies the source by the mask and cuts it to its shape" {
    const drawing: Drawing = try .init(scenes.bakes);
    try drawing.expectPixels(&.{
        // The mask's alpha under the pixel is 10 of 255.
        .{ 2, 2, .{ 10, 0, 0, 10 } },
        .{ 16, 0, nothing },
        .{ 23, 7, .{ 255, 0, 0, 255 } },
        .{ 8, 24, .{ 128, 128, 128, 255 } },
        .{ 0, 16, nothing },
        .{ 56, 12, .{ 128, 128, 128, 255 } },
        .{ 50, 4, nothing },
        // The even-odd rule leaves the inner square out.
        .{ 35, 24, .{ 0, 0, 255, 255 } },
        .{ 40, 24, nothing },
        .{ 33, 24, nothing },
        // Half of each pixel of a strip half a pixel wide.
        .{ 52, 20, .{ 128, 0, 0, 128 } },
        .{ 51, 20, nothing },
    });
}

test "a fold pass meets a layer of a mask with the mask before it by its operator" {
    const drawing: Drawing = try .init(scenes.folds);
    try drawing.expectPixels(&.{
        // A layer of 50 of 255 over a mask of 128, added, subtracted,
        // intersected and excluded.
        .{ 10, 2, @splat(153) },
        .{ 26, 2, @splat(25) },
        .{ 42, 2, @splat(25) },
        .{ 58, 2, @splat(128) },
        // A layer of 10 over a mask of 255.
        .{ 2, 10, @splat(255) },
        .{ 18, 10, @splat(0) },
        .{ 34, 10, @splat(10) },
        .{ 50, 10, @splat(245) },
        // A first layer of luminance is its luminance.
        .{ 10, 18, @splat(50) },
    });
}

test "a composite pass mixes the source with the backdrop by its blend mode" {
    const drawing: Drawing = try .init(scenes.composites);
    try drawing.expectPixels(&.{
        .{ 1, 1, .{ 255, 0, 0, 255 } },
        // Red multiplied by blue is black.
        .{ 13, 1, .{ 0, 0, 0, 255 } },
        // Red screened over red is red, and over blue magenta.
        .{ 25, 1, .{ 255, 0, 0, 255 } },
        .{ 29, 1, .{ 255, 0, 255, 255 } },
    });
}

test "a drop pass takes the source's alpha from where its offset moves it, in its color" {
    const drawing: Drawing = try .init(scenes.drops);
    try drawing.expectPixels(&.{
        // From 50, 4 of the atlas, opaque red, in half-transparent black.
        .{ 5, 2, .{ 0, 0, 0, 128 } },
        // From 46, 4, left of the source.
        .{ 1, 2, nothing },
        // From 58, 0 of the atlas, half-transparent green, in blue.
        .{ 38, 37, .{ 16, 32, 96, 128 } },
    });
}

test "a backdrop pass shows the filtered picture inside the rounded box" {
    const drawing: Drawing = try .init(scenes.backdrop);
    try drawing.expectPixels(&.{
        .{ 20, 20, .{ 0, 0, 255, 255 } },
        .{ 4, 4, nothing },
    });
}

test "the Zig shader draws every scene as the GLSL shader does" {
    const gpa = std.testing.allocator;
    const io = std.testing.io;
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();

    var largest: u8 = 0;
    inline for (@typeInfo(scenes).@"struct".decl_names) |name| {
        const drawing: Drawing = try .init(@field(scenes, name));
        const difference = drawing.largestDifference();
        largest = @max(largest, difference);
        try report.writer.print("{s}: {d}\n", .{ name, difference });
    }
    try report.writer.print(
        "largest difference in any channel of any pixel, of 255: {d}\n",
        .{largest},
    );

    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try std.mem.print(&path_buffer, "{s}/zig-vs-glsl.txt", .{build_options.images_dir});
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = report.written() });

    try std.testing.expectEqual(0, largest);
}

/// `record` with `flags` as its corners to blend, as `scene.Record.corner_blend`
/// and `corner_after` mark them.
fn cornered(record: Record, flags: u8) Record {
    var result = record;
    result.padding = flags;
    return result;
}
