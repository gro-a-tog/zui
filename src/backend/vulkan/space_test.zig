//! CSS's 3D planes drawn by this renderer and by `zui.software.Renderer` and
//! compared pixel by pixel. The two smooth an edge differently, so a channel
//! may differ by two steps of 255, and on a face seen nearly edge on by
//! `edge_on_tolerance`. Each comparison saves three pictures under
//! `.verify/vulkan` and a line of a report.

const std = @import("std");
const testing = std.testing;
const gpa = testing.allocator;
const zui = @import("zui");
const Color = zui.geometry.Color;
const Mat4 = zui.space.Mat4;
const scene = zui.scene;
const build_options = @import("build_options");
const Renderer = @import("Renderer.zig");
const test_context = @import("test_context.zig");

/// The most the two pictures may differ in any channel of any pixel, but
/// for those that an `Allowance` covers.
const tolerance = 2;

/// The most the two pictures may differ near the cube's top face when the
/// cube is turned by 0.6, which the view sees nearly edge on. There the map
/// bends enough from one pixel to the next that the shader's difference of
/// neighboring points moves the smoothing of an edge by up to four steps of
/// 255 from where the software renderer's Jacobian at the center puts it.
const edge_on_tolerance = 4;

const paper: Color = .rgb(0xffffff);
const faces = [_]Color{ .rgb(0xd9534f), .rgb(0x5cb85c), .rgb(0x428bca), .rgb(0xf0ad4e), .rgb(0x9b59b6), .rgb(0x1abc9c) };
const edge: Color = .rgb(0xf4f4f4);

/// Two panels with round corners and a border that pass through each
/// other, each turned 43 degrees about its vertical middle, inside a stage
/// turned by `turn`, seen through a perspective of 600 pixels: the panels
/// of `src/space/test.zig`, with corners and borders.
const Crossing = struct {
    pub const Props = struct { turn: *const f32 };

    pub fn render(_: *Crossing, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .align_main = .center, .align_cross = .center, .perspective = 600 });
        defer ui.close(page);
        const stage = ui.open(.{
            .width = .{ .fixed = 200 },
            .height = .{ .fixed = 140 },
            .transform_style = .preserve_3d,
            .transform = Mat4.rotationX(-0.3).times(.rotationY(props.turn.*)),
        });
        defer ui.close(stage);
        // The second panel is laid out under the first, and its transform
        // moves it up onto the first.
        ui.close(ui.open(.{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 140 }, .background = faces[0], .radius = .all(14), .border = .{ .widths = .all(3), .color = edge }, .transform = .rotationY(0.75) }));
        ui.close(ui.open(.{
            .width = .{ .fixed = 200 },
            .height = .{ .fixed = 140 },
            .background = faces[2],
            .radius = .all(14),
            .border = .{ .widths = .all(3), .color = edge },
            .transform = Mat4.translation(.{ .x = 0, .y = -140, .z = 0 }).times(.rotationY(-0.75)),
        }));
    }
};

/// A cube of six panels 120 pixels wide with round corners and a border,
/// turned by `turn` about two axes, seen through a perspective of 500
/// pixels: the cube of `src/space/test.zig`, with corners and borders.
const Cube = struct {
    pub const Props = struct { turn: *const f32 };

    pub fn render(_: *Cube, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .align_main = .center, .align_cross = .center, .perspective = 500 });
        defer ui.close(page);
        const turn = props.turn.*;
        const cube = ui.open(.{
            .width = .{ .fixed = 120 },
            .height = .{ .fixed = 120 },
            .transform_style = .preserve_3d,
            .transform = Mat4.rotationX(-0.45 + 0.5 * @sin(turn)).times(.rotationY(turn)),
        });
        defer ui.close(cube);
        const sides = [6]Mat4{
            .identity,
            .rotationY(std.math.pi),
            .rotationY(std.math.pi / 2.0),
            .rotationY(-std.math.pi / 2.0),
            .rotationX(std.math.pi / 2.0),
            .rotationX(-std.math.pi / 2.0),
        };
        // Each face is laid out under the one before, and its transform
        // brings it back to the cube's middle and out to its side.
        for (sides, faces, 0..) |side, face, i| {
            const up: f32 = @floatFromInt(i * 120);
            ui.close(ui.open(.{
                .width = .{ .fixed = 120 },
                .height = .{ .fixed = 120 },
                .background = face,
                .radius = .all(10),
                .border = .{ .widths = .all(2), .color = edge },
                .transform = Mat4.translation(.{ .x = 0, .y = -up, .z = 0 }).times(side).times(.translation(.{ .x = 0, .y = 0, .z = 60 })),
            }));
        }
    }
};

/// The crossing panels on a page with a background, each holding a box
/// that clips a strip wider than itself and, under it, a gradient on a
/// shadow, and after them a bar laid over the panels. Where a panel is
/// split, the strip's records are cut by the piece's half-plane and the
/// four of the clip.
const Clipped = struct {
    pub const Props = struct { turn: *const f32 };

    pub fn render(_: *Clipped, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .align_main = .center, .align_cross = .center, .perspective = 600, .background = .rgb(0xe8e4dc) });
        defer ui.close(page);
        {
            const stage = ui.open(.{
                .width = .{ .fixed = 200 },
                .height = .{ .fixed = 140 },
                .transform_style = .preserve_3d,
                .transform = Mat4.rotationX(-0.3).times(.rotationY(props.turn.*)),
            });
            defer ui.close(stage);
            for ([_]Mat4{ .rotationY(0.75), Mat4.translation(.{ .x = 0, .y = -140, .z = 0 }).times(.rotationY(-0.75)) }, [_]Color{ faces[0], faces[2] }, 0..) |transform, face, i| {
                const panel = ui.open(.{ .id = .index(i), .width = .{ .fixed = 200 }, .height = .{ .fixed = 140 }, .background = face, .padding = .all(20), .gap = 12, .transform = transform });
                defer ui.close(panel);
                {
                    const window = ui.open(.{ .width = .{ .fixed = 120 }, .height = .{ .fixed = 60 }, .clip = true, .background = .rgb(0x2b2b2b) });
                    defer ui.close(window);
                    ui.close(ui.open(.{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 24 }, .margin = .{ .top = .{ .fixed = 18 }, .left = .{ .fixed = -30 } }, .background = faces[3], .radius = .all(6) }));
                }
                ui.close(ui.open(.{
                    .width = .{ .fixed = 140 },
                    .height = .{ .fixed = 22 },
                    .radius = .all(11),
                    .gradient = .{ .angle = 90, .from = .rgb(0xffffff), .to = faces[4] },
                    .shadow = .{ .offset = .{ .y = 3 }, .blur = 6, .color = .rgba(0x000000a0) },
                }));
            }
        }
        // Over the lower part of the panels.
        ui.close(ui.open(.{ .width = .{ .fixed = 260 }, .height = .{ .fixed = 26 }, .margin = .{ .top = .{ .fixed = -40 } }, .background = .rgba(0x1d2433c0), .radius = .all(13) }));
    }
};

/// How far this renderer's picture strays from the software renderer's.
const Difference = struct {
    largest: u8 = 0,
    /// Over every channel of every pixel.
    mean: f64 = 0,
    /// The pixels where a channel differs by more than `tolerance`, other
    /// than those the allowance covers.
    over: usize = 0,
    x: usize = 0,
    y: usize = 0,
    /// The largest difference in any channel of the pixels the allowance
    /// covers, and how many of them differ by more than `tolerance`.
    allowed_largest: u8 = 0,
    allowed_over: usize = 0,

    /// Whether every pixel is within what it may differ by.
    fn isWithin(difference: Difference) bool {
        return difference.over == 0 and difference.allowed_largest <= edge_on_tolerance;
    }
};

/// The pixels where a comparison allows `edge_on_tolerance` in place of
/// `tolerance`: those whose center lies on one face of a 3D context, or
/// within a pixel of its outline on screen, where the face's smoothed edge
/// still covers part of the pixel. A face seen nearly edge on is a sliver
/// thinner than a pixel near its corners, which a test of pixel centers
/// alone would miss.
const Allowance = struct {
    /// The face's corners on screen, in device pixels, in order around it.
    corners: [4]Vec2,

    const Vec2 = @Vector(2, f32);

    /// The allowance for the face whose quad has the background `color`,
    /// among the planes of the root view's 3D contexts.
    fn of(window: *zui.testing.Window, color: Color) !Allowance {
        const drawn = &window.core.scene;
        const index = window.core.views.items(.segment)[0];
        var finder: Finder = .{ .drawn = drawn, .color = color };
        var half_planes: std.ArrayList(zui.space.HalfPlane) = .empty;
        defer half_planes.deinit(gpa);
        for (0..drawn.spatial.items[index].contexts.items.len) |which| {
            try scene.emitContext(drawn, gpa, &half_planes, index, @intCast(which), .{}, &finder);
        }
        const map: zui.space.Homography = .of(finder.matrix orelse return error.NoSuchFace);
        const r = finder.rect;
        var allowance: Allowance = undefined;
        for (&allowance.corners, [4]Vec2{ .{ r.x, r.y }, .{ r.x + r.w, r.y }, .{ r.x + r.w, r.y + r.h }, .{ r.x, r.y + r.h } }) |*corner, at| {
            const q = map.apply(at[0], at[1]);
            if (!(q[2] > 0)) return error.FaceBehindViewer;
            corner.* = .{ q[0] / q[2], q[1] / q[2] };
        }
        return allowance;
    }

    /// Whether the allowance covers the pixel at `x`, `y`.
    fn covers(allowance: Allowance, x: usize, y: usize) bool {
        const center: Vec2 = .{ @as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(y)) + 0.5 };
        var has_left = false;
        var has_right = false;
        for (allowance.corners, 0..) |from, i| {
            const line = allowance.corners[(i + 1) % allowance.corners.len] - from;
            const to = center - from;
            const along = std.math.clamp(dot(to, line) / dot(line, line), 0, 1);
            const off = to - line * @as(Vec2, @splat(along));
            if (dot(off, off) <= 1) return true;
            const turn = line[0] * to[1] - line[1] * to[0];
            has_left = has_left or turn < 0;
            has_right = has_right or turn > 0;
        }
        // The face is convex, so a center inside it is on one side of
        // every edge.
        return !(has_left and has_right);
    }

    fn dot(a: Vec2, b: Vec2) f32 {
        return a[0] * b[0] + a[1] * b[1];
    }

    /// What `scene.emitContext` hands the runs of a context to: it keeps
    /// the matrix of the run that holds a quad of the color it looks for,
    /// and the quad's rectangle.
    const Finder = struct {
        drawn: *const scene.Scene,
        color: Color,
        matrix: ?Mat4 = null,
        rect: zui.geometry.Rect = .{},

        pub fn drawItem(finder: *Finder, item: scene.PlaneItem) void {
            for (finder.drawn.segments.items[item.segment].records.items[item.first..][0..item.len]) |record| {
                if (record.kind != .quad or !std.meta.eql(record.color, finder.color)) continue;
                finder.matrix = item.matrix;
                finder.rect = record.rect;
            }
        }
    };
};

/// Draws the window's scene with this renderer and with the software
/// renderer, saves the pictures as `name`, adds a line to the report, and
/// returns how far apart the two are. Where `allowance` covers a pixel, its
/// channels may differ by `edge_on_tolerance`.
fn compare(window: *zui.testing.Window, name: []const u8, allowance: ?Allowance, report: *std.Io.Writer) !Difference {
    const io = testing.io;
    const drawn = &window.core.scene;
    const size = drawn.pixelSize();

    var vulkan: Renderer = try .init(gpa, io, try test_context.get(), .headless, size);
    defer vulkan.deinit();
    try vulkan.draw(drawn);
    const vulkan_pixels = try vulkan.readPixels(gpa);
    defer gpa.free(vulkan_pixels);
    Renderer.unpremultiply(vulkan_pixels);

    var software: zui.software.Renderer = try .init(gpa, io, .headless, size);
    defer software.deinit();
    try software.draw(drawn);
    const software_pixels = software.pixels();

    // Opaque black wherever the two agree.
    const difference_pixels = try gpa.alloc(u8, vulkan_pixels.len);
    defer gpa.free(difference_pixels);
    @memset(std.mem.bytesAsSlice([4]u8, difference_pixels), .{ 0, 0, 0, 255 });
    var difference: Difference = .{};
    var sum: u64 = 0;
    for (0..size[1]) |y| {
        for (0..size[0]) |x| {
            const at = (y * size[0] + x) * 4;
            var largest: u8 = 0;
            for (vulkan_pixels[at..][0..4], software_pixels[at..][0..4]) |a, b| {
                const apart = @max(a, b) - @min(a, b);
                largest = @max(largest, apart);
                sum += apart;
            }
            const is_allowed = if (allowance) |face| face.covers(x, y) else false;
            if (is_allowed) {
                difference.allowed_largest = @max(difference.allowed_largest, largest);
            }
            if (largest > tolerance) {
                if (is_allowed) difference.allowed_over += 1 else difference.over += 1;
                difference_pixels[at..][0..3].* = @splat(@intCast(@min(255, 63 + @as(u32, largest) * 4)));
            }
            if (largest > difference.largest) {
                difference.largest = largest;
                difference.x = x;
                difference.y = y;
            }
        }
    }
    difference.mean = @as(f64, @floatFromInt(sum)) / @as(f64, @floatFromInt(vulkan_pixels.len));

    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, build_options.images_dir);
    inline for (.{ "vulkan", "software", "difference" }, .{ vulkan_pixels, software_pixels, difference_pixels }) |kind, pixels| {
        var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
        const path = try std.mem.print(&path_buffer, "{s}/space-{s}.{s}.png", .{ build_options.images_dir, name, kind });
        try zui.image.writePngFile(gpa, io, cwd, path, size[0], size[1], pixels);
    }
    try report.print("{s}: {d} by {d}, largest difference {d} at {d}, {d}, mean {d:.4}, {d} pixels over {d}", .{
        name, size[0], size[1], difference.largest, difference.x, difference.y, difference.mean, difference.over, tolerance,
    });
    if (allowance != null) {
        try report.print(", and near the edge-on face largest {d} of the {d} allowed, {d} pixels over {d}", .{
            difference.allowed_largest, edge_on_tolerance, difference.allowed_over, tolerance,
        });
    }
    try report.writeByte('\n');
    return difference;
}

/// Writes the report of the comparisons under `name`.
fn saveReport(name: []const u8, report: []const u8) !void {
    const io = testing.io;
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(io, build_options.images_dir);
    var path_buffer: [std.Io.Dir.max_path_bytes]u8 = undefined;
    const path = try std.mem.print(&path_buffer, "{s}/{s}.txt", .{ build_options.images_dir, name });
    try cwd.writeFile(io, .{ .sub_path = path, .data = report });
}

/// The pieces of the root view's 3D contexts, and the most half-planes a
/// run of records that `scene.emitContext` hands out is cut by.
const Pieces = struct {
    runs: usize = 0,
    most_half_planes: usize = 0,

    fn of(window: *zui.testing.Window) !Pieces {
        const drawn = &window.core.scene;
        const index = window.core.views.items(.segment)[0];
        var counter: Counter = .{};
        var half_planes: std.ArrayList(zui.space.HalfPlane) = .empty;
        defer half_planes.deinit(gpa);
        for (0..drawn.spatial.items[index].contexts.items.len) |which| {
            try scene.emitContext(drawn, gpa, &half_planes, index, @intCast(which), .{}, &counter);
        }
        return counter.pieces;
    }

    const Counter = struct {
        pieces: Pieces = .{},

        pub fn drawItem(counter: *Counter, item: scene.PlaneItem) void {
            counter.pieces.runs += 1;
            counter.pieces.most_half_planes = @max(counter.pieces.most_half_planes, item.half_planes.len);
        }
    };
};

test "the crossing panels and the cube match the software renderer's pictures to within two steps, four near a face seen edge on" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    // Turned by 0.6, the cube shows its top face, the fifth, nearly edge on.
    const cubes = [_]struct { turn: f32, edge_on: ?Color }{
        .{ .turn = 4, .edge_on = null },
        .{ .turn = 0.6, .edge_on = faces[4] },
    };
    for ([_]f32{ 1, 2 }) |scale| {
        var turn: f32 = 0.25;
        var crossing: zui.testing.Window = try .init(gpa, testing.io, Crossing, .{ .turn = &turn }, .{ .size = .{ .w = 320, .h = 240 }, .scale = scale, .background = paper });
        defer crossing.deinit();
        try crossing.frame();
        // One panel is cut in two, as in the software renderer's own test.
        const index = crossing.core.views.items(.segment)[0];
        try testing.expectEqual(3, crossing.core.scene.spatial.items[index].pieces.items.len);
        var name_buffer: [32]u8 = undefined;
        const crossed = try compare(&crossing, try std.mem.print(&name_buffer, "crossing-{d}", .{scale}), null, &report.writer);
        failed = failed or !crossed.isWithin();

        for (cubes) |cube_case| {
            turn = cube_case.turn;
            var cube: zui.testing.Window = try .init(gpa, testing.io, Cube, .{ .turn = &turn }, .{ .size = .{ .w = 320, .h = 240 }, .scale = scale, .background = paper });
            defer cube.deinit();
            try cube.frame();
            const allowance: ?Allowance = if (cube_case.edge_on) |color| try Allowance.of(&cube, color) else null;
            const cubed = try compare(&cube, try std.mem.print(&name_buffer, "cube-{d}-{d}", .{ cube_case.turn, scale }), allowance, &report.writer);
            failed = failed or !cubed.isWithin();
        }
    }
    try saveReport("space-vs-software", report.written());
    if (failed) {
        std.debug.print("{s}", .{report.written()});
        return error.TestExpectedEqual;
    }
}

/// Counts the pixels well inside the one quad that the crossing context's
/// split panel draws at half alpha over nothing, with every other record
/// made transparent, and those of them whose alpha is not half: drawn
/// twice, or not at all. With `has_half_planes` false, every half-plane of
/// the context keeps everything, so each piece draws the whole panel.
fn countSeam(has_half_planes: bool) !struct { inside: usize, wrong: usize } {
    var turn: f32 = 0.25;
    var window: zui.testing.Window = try .init(gpa, testing.io, Crossing, .{ .turn = &turn }, .{ .size = .{ .w = 320, .h = 240 } });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    const spatial = &drawn.spatial.items[window.core.views.items(.segment)[0]];
    const split = for (spatial.pieces.items) |piece| {
        if (piece.half_plane_len > 0) break piece.plane;
    } else return error.NothingSplit;
    const run = spatial.runs.items[spatial.planes.items[split].run];
    const held = &drawn.segments.items[spatial.segment];
    for (held.records.items, 0..) |*record, i| {
        const is_panel = i == run.first;
        record.color = if (is_panel) .rgba(0xffffff80) else .transparent;
        record.border_color = .transparent;
        // Square corners, so that no pixel near the panel's edge looks
        // inside.
        if (is_panel) record.a = @splat(0);
    }
    held.generation +%= 1;
    if (!has_half_planes) {
        for (spatial.half_planes.items) |*half| half.* = .{ .a = 0, .b = 0, .c = 1 };
    }

    const size = drawn.pixelSize();
    var renderer: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, size);
    defer renderer.deinit();
    try renderer.draw(drawn);
    const pixels = try renderer.readPixels(gpa);
    defer gpa.free(pixels);

    // Well inside: the pixel and its eight neighbors all have some alpha,
    // so no edge of the panel passes through it.
    const w = size[0];
    var inside: usize = 0;
    var wrong: usize = 0;
    for (1..size[1] - 1) |y| {
        for (1..w - 1) |x| {
            const is_inside = around: for (y - 1..y + 2) |ny| {
                for (x - 1..x + 2) |nx| {
                    if (pixels[(ny * w + nx) * 4 + 3] == 0) break :around false;
                }
            } else true;
            if (!is_inside) continue;
            inside += 1;
            const alpha = pixels[(y * w + x) * 4 + 3];
            if (alpha < 127 or alpha > 129) wrong += 1;
        }
    }
    return .{ .inside = inside, .wrong = wrong };
}

/// Boxes with a letter in the color of the text and one in colors of its own:
/// one that a transform moves by half a pixel at rest, one inside it that it moves
/// by less than half again, and one that turns, on a line each.
const Lettered = struct {
    pub const Props = struct {};

    pub fn render(_: *Lettered, ui: *zui.Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(20), .gap = 20, .background = .rgb(0xe8e4dc) });
        defer ui.close(page);
        {
            const outer = ui.open(.{ .gap = 20, .background = faces[1], .transform = .translation(.{ .x = 0.5, .y = 0.5, .z = 0 }) });
            defer ui.close(outer);
            ui.write("a\u{1F600}", .{ .size = 32 });
            const inner = ui.open(.{ .background = faces[3], .transform = .translation(.{ .x = 0.3, .y = 0.3, .z = 0 }) });
            defer ui.close(inner);
            ui.write("b\u{1F600}", .{ .size = 32 });
        }
        const turned = ui.open(.{ .background = faces[2], .transform = .rotationZ(0.2) });
        defer ui.close(turned);
        ui.write("c\u{1F600}", .{ .size = 32 });
    }
};

/// Uploads the texels of each letter of `drawn` again, since the window empties
/// what a frame uploads once it has drawn it, and returns how many letters it
/// has. Every other texel is empty, so that a letter between two pixels shows.
fn uploadLetters(drawn: *zui.scene.Scene) !usize {
    var count: usize = 0;
    for (drawn.segments.items) |segment| for (segment.records.items) |record| {
        if (!record.isLetter()) continue;
        count += 1;
        const across, const down = record.a[2..4].*;
        const start = drawn.upload_bytes.items.len;
        const each: usize = if (record.kind == .image) 4 else 1;
        const texels = try drawn.upload_bytes.addManyAsSlice(gpa, @as(usize, across) * down * each);
        for (texels, 0..) |*texel, i| {
            const at = i / each;
            texel.* = if ((at % across + at / across) % 2 == 0) 0 else 128;
        }
        try drawn.uploads.append(gpa, .{
            .format = if (record.kind == .image) .rgba8 else .a8,
            .page = record.page,
            .rect = .{ .x = record.a[0], .y = record.a[1], .w = across, .h = down },
            .start = @intCast(start),
        });
    };
    return count;
}

/// Four cards turned by `turn`, each with a picture: one that fills its box,
/// one with round corners that ends inside its box, one that the atlas keeps
/// in several tiles, and one that a layer repeats.
const Pictured = struct {
    pub const Props = struct { small: *const ?zui.image.Handle, large: *const ?zui.image.Handle, turn: Mat4 };

    layers: [1]zui.style.paint.Background = undefined,

    pub fn render(self: *Pictured, ui: *zui.Ui, props: Props) !void {
        const small = props.small.* orelse return;
        const large = props.large.* orelse return;
        const page = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .gap = 20, .padding = .all(20), .perspective = 400 });
        defer ui.close(page);
        const box: zui.style.Box = .{ .width = .{ .fixed = 70 }, .height = .{ .fixed = 50 }, .transform = props.turn };
        var look = box;
        _ = ui.image(.{ .handle = small }, look, .{});
        look.radius = .all(20);
        _ = ui.image(.{ .handle = small }, look, .{ .fit = .contain });
        look.radius = .all(9);
        _ = ui.image(.{ .handle = large }, look, .{});
        self.layers = .{.{ .image = .{ .picture = small }, .size = .{ .size = .{ .width = .{ .length = .pixels(24) }, .height = .{ .length = .pixels(18) } } } }};
        look = box;
        look.backgrounds = &self.layers;
        ui.close(ui.open(look));
    }
};

/// A picture whose colors change little from texel to texel, since a GPU
/// samples between texels in coarser steps than the software renderer.
fn gradual(width: u32, height: u32) !zui.image.Image {
    const pixels = try gpa.alloc(u8, @as(usize, width) * height * 4);
    for (std.mem.bytesAsSlice([4]u8, pixels), 0..) |*texel, at| {
        const across: f32 = @as(f32, @floatFromInt(at % width)) / @as(f32, @floatFromInt(width));
        const down: f32 = @as(f32, @floatFromInt(at / width)) / @as(f32, @floatFromInt(height));
        texel.* = .{ @trunc(20 + 60 * across), @trunc(30 + 60 * down), 120, 255 };
    }
    return .{ .width = width, .height = height, .pixels = pixels };
}

test "a picture in a plane, whole, rounded, in tiles and repeated, matches the software renderer's" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    for ([_]Mat4{ Mat4.rotationY(0.6).times(.rotationX(0.3)), .rotationZ(0.2), .rotationY(2.6) }, 0..) |turn, index| for ([_]f32{ 1, 2 }) |scale| {
        var small: ?zui.image.Handle = null;
        var large: ?zui.image.Handle = null;
        var window: zui.testing.Window = try .init(gpa, testing.io, Pictured, .{ .small = &small, .large = &large, .turn = turn }, .{ .size = .{ .w = 380, .h = 100 }, .scale = scale, .background = paper });
        defer window.deinit();
        small = try window.addImage(try gradual(60, 60));
        large = try window.addImage(try gradual(900, 700));
        window.invalidate();
        try window.frame();
        var name_buffer: [32]u8 = undefined;
        const difference = try compare(&window, try std.mem.print(&name_buffer, "pictured-{d}-{d}", .{ index, scale }), null, &report.writer);
        errdefer std.debug.print("{s}", .{report.written()});
        try testing.expect(difference.isWithin());
    };
    try saveReport("pictures-vs-software", report.written());
}

test "the letters of a box that a transform moves by half a pixel match the software renderer's, on whole pixels" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    for ([_]f32{ 1, 1.5 }) |scale| {
        var window: zui.testing.Window = try .init(gpa, testing.io, Lettered, .{}, .{ .size = .{ .w = 160, .h = 200 }, .scale = scale, .background = paper });
        defer window.deinit();
        try window.frame();
        try testing.expectEqual(6, try uploadLetters(&window.core.scene));
        var name_buffer: [32]u8 = undefined;
        const difference = try compare(&window, try std.mem.print(&name_buffer, "lettered-{d}", .{scale}), null, &report.writer);
        errdefer std.debug.print("{s}", .{report.written()});
        try testing.expect(difference.isWithin());
    }
    try saveReport("letters-vs-software", report.written());
}

test "the two pieces of a split plane draw every pixel inside it once, and drawn whole they draw each twice" {
    const cut = try countSeam(true);
    try testing.expect(cut.inside > 10_000);
    try testing.expectEqual(0, cut.wrong);
    // The control: with no half-plane, the pieces draw the panel twice.
    const whole = try countSeam(false);
    try testing.expect(whole.inside > 10_000);
    try testing.expect(whole.wrong * 10 > whole.inside * 9);
}

test "records cut by more than two half-planes, and an item drawn in parts around its context, match the software renderer's pictures" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var failed = false;
    for ([_]f32{ 0.25, -0.4 }) |start| {
        var turn = start;
        var window: zui.testing.Window = try .init(gpa, testing.io, Clipped, .{ .turn = &turn }, .{ .size = .{ .w = 320, .h = 240 }, .background = paper });
        defer window.deinit();
        try window.frame();
        const pieces: Pieces = try .of(&window);
        // A split panel's strip is cut by its piece's half-plane and the
        // clip's four.
        try testing.expect(pieces.most_half_planes > 2);
        var name_buffer: [32]u8 = undefined;
        const difference = try compare(&window, try std.mem.print(&name_buffer, "clipped-{d}", .{start}), null, &report.writer);
        failed = failed or !difference.isWithin();
    }
    try saveReport("space-clipped-vs-software", report.written());
    if (failed) {
        std.debug.print("{s}", .{report.written()});
        return error.TestExpectedEqual;
    }
}

/// A page that covers the window, a view with a box turned in 3D, or in its
/// place rows of squares, each a view of its own, as `page` says. The page
/// has the key of the first row, so each unmounts the other where it mounts
/// and takes its row.
const Covered = struct {
    pub const Props = struct { page: *const bool };

    pub fn render(_: *Covered, ui: *zui.Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .gap = 4, .padding = .all(4) });
        defer ui.close(root);
        if (props.page.*) {
            _ = ui.mount(Page, .{}, .{ .id = .index(0), .width = .fill, .height = .fill });
            return;
        }
        for (0..3) |i| _ = ui.mount(Row, .{}, .{ .id = .index(i), .width = .fill, .height = .{ .fixed = 24 } });
    }

    const Page = struct {
        pub const Props = struct {};

        pub fn render(_: *Page, ui: *zui.Ui, _: Page.Props) !void {
            const page = ui.open(.{ .width = .fill, .height = .fill, .perspective = 300, .background = faces[3] });
            defer ui.close(page);
            ui.close(ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 40 }, .background = faces[0], .transform = .rotationY(0.5) }));
        }
    };

    const Row = struct {
        pub const Props = struct {};

        pub fn render(_: *Row, ui: *zui.Ui, _: Row.Props) !void {
            const row = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .gap = 4, .padding = .all(4), .background = faces[1] });
            defer ui.close(row);
            for (0..6) |_| ui.close(ui.open(.{ .width = .{ .fixed = 16 }, .height = .{ .fixed = 16 }, .background = faces[2] }));
        }
    };
};

test "rows that mount again where a page with a 3D context stood draw every record of their own, as the software renderer does" {
    var report: std.Io.Writer.Allocating = .init(gpa);
    defer report.deinit();
    var page = false;
    var window: zui.testing.Window = try .init(gpa, testing.io, Covered, .{ .page = &page }, .{ .size = .{ .w = 160, .h = 100 }, .background = paper });
    defer window.deinit();
    try window.frame();
    // The page takes the first row's row, and the first row takes it back,
    // with the segment where the page's context stood.
    page = true;
    window.invalidate();
    try window.frame();
    page = false;
    window.invalidate();
    try window.frame();
    const difference = try compare(&window, "covered", null, &report.writer);
    try saveReport("space-covered-vs-software", report.written());
    if (!difference.isWithin()) {
        std.debug.print("{s}", .{report.written()});
        return error.TestExpectedEqual;
    }
}

test "a moving context draws only what it covered before and covers now, and that frame is the frame drawn whole" {
    var turn: f32 = 0.6;
    var window: zui.testing.Window = try .init(gpa, testing.io, Cube, .{ .turn = &turn }, .{ .size = .{ .w = 320, .h = 240 }, .background = paper, .has_damage = true });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    const size = drawn.pixelSize();
    var renderer: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, size);
    defer renderer.deinit();
    try renderer.draw(drawn);
    drawn.damage.clear();

    // What an animation of the cube's transform does each frame.
    const core = &window.core;
    const root = for (core.tapeOf(0).declaredTransforms()) |declared| {
        if (declared.role == .root) break declared.plane;
    } else unreachable;
    try core.movePlane(0, root, Mat4.rotationX(0.2).times(.rotationY(1.4)));
    try window.frame();
    try testing.expectEqual(0, core.stats.views_rendered);
    try testing.expect(!drawn.damage.isEmpty());
    try renderer.draw(drawn);
    const partial = try renderer.readPixels(gpa);
    defer gpa.free(partial);
    // Less than the window, and more than nothing.
    const drawn_pixels = try renderer.pixelsDrawn();
    try testing.expect(drawn_pixels > 0);
    try testing.expect(drawn_pixels < @as(u64, size[0]) * size[1]);

    var whole: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, size);
    defer whole.deinit();
    try whole.draw(drawn);
    const all = try whole.readPixels(gpa);
    defer gpa.free(all);
    try testing.expectEqualSlices(u8, all, partial);
}

test "a steady frame of a turning cube asks the renderer's allocator for nothing" {
    var failing: testing.FailingAllocator = .init(gpa, .{});
    var turn: f32 = 0;
    var window: zui.testing.Window = try .init(gpa, testing.io, Cube, .{ .turn = &turn }, .{ .size = .{ .w = 200, .h = 160 }, .background = paper });
    defer window.deinit();
    var renderer: Renderer = try .init(failing.allocator(), testing.io, try test_context.get(), .headless, .{ 200, 160 });
    defer renderer.deinit();
    const steps = 24;
    // A turn to warm up, which meets every shape the turn meets again.
    for (0..2) |round| {
        const before = failing.allocated_bytes;
        for (0..steps) |step| {
            turn = std.math.tau * @as(f32, @floatFromInt(step)) / steps;
            window.invalidate();
            try window.frame();
            window.core.scene.damageAll();
            try renderer.draw(&window.core.scene);
        }
        try renderer.waitIdle();
        if (round == 1) try testing.expectEqual(before, failing.allocated_bytes);
    }
}

test "a draw of a 3D context that runs out of memory leaves nothing of it to the next draw" {
    var turn: f32 = 0.25;
    var window: zui.testing.Window = try .init(gpa, testing.io, Clipped, .{ .turn = &turn }, .{ .size = .{ .w = 160, .h = 120 }, .background = paper });
    defer window.deinit();
    try window.frame();
    const drawn = &window.core.scene;
    const size = drawn.pixelSize();

    // A scene of one quad and no 3D context, with fewer segments than the
    // 3D scene draws.
    var flat: scene.Scene = .empty;
    defer flat.deinit(gpa);
    flat.viewport = drawn.viewport;
    flat.background = paper;
    try flat.segments.append(gpa, .{});
    try flat.segments.items[0].records.append(gpa, .quad(.{ .rect = .{ .x = 20, .y = 20, .w = 40, .h = 30 }, .background = faces[1] }));
    try flat.placements.append(gpa, .{ .clip = .{ .w = 4096, .h = 4096 } });
    try flat.items.append(gpa, .{ .segment = 0, .first = 0, .len = 1, .placement = 0 });

    var sound: Renderer = try .init(gpa, testing.io, try test_context.get(), .headless, size);
    defer sound.deinit();
    try sound.draw(drawn);
    const expected = try sound.readPixels(gpa);
    defer gpa.free(expected);
    // The renderer keeps the last frame and draws only the damage.
    flat.damageAll();
    try sound.draw(&flat);
    const expected_flat = try sound.readPixels(gpa);
    defer gpa.free(expected_flat);

    // Each allocation of the first draw fails in turn. The flat scene drawn
    // into the same frame after it must show nothing of the context, and
    // the 3D scene drawn again must show all of it.
    var failures: usize = 0;
    var index: usize = 0;
    while (true) : (index += 1) {
        var failing: testing.FailingAllocator = .init(gpa, .{ .fail_index = index });
        var renderer: Renderer = try .init(failing.allocator(), testing.io, try test_context.get(), .headless, size);
        defer renderer.deinit();
        renderer.draw(drawn) catch |err| switch (err) {
            error.OutOfMemory => {},
            else => return err,
        };
        if (!failing.has_induced_failure) break;
        failures += 1;
        failing.fail_index = std.math.maxInt(usize);
        flat.damageAll();
        try renderer.draw(&flat);
        const flat_pixels = try renderer.readPixels(gpa);
        defer gpa.free(flat_pixels);
        try testing.expectEqualSlices(u8, expected_flat, flat_pixels);
        drawn.damageAll();
        try renderer.draw(drawn);
        const pixels = try renderer.readPixels(gpa);
        defer gpa.free(pixels);
        try testing.expectEqualSlices(u8, expected, pixels);
    }
    try testing.expect(failures > 4);
}
