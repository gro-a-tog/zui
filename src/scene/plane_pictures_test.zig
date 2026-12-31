//! Tests of the edges of a picture in a plane, read from the software
//! renderer: a picture of one color has the pixels of a plain color as large,
//! whether one record draws it or several do.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const image = @import("../image.zig");
const Ui = @import("../Ui.zig");
const Color = geometry.Color;

const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("../software/Renderer.zig");
    pub const Text = @import("../testing/Text.zig");
};
const Window = @import("../Window.zig").Window(Software);

const blue: Color = .rgb(0x0000ff);
const white: Color = .rgb(0xffffff);

/// A card of the class `card` that holds a picture of the class `picture`,
/// or elements of the class `tile`.
const Card = struct {
    pub const Props = struct { picture: *const ?image.Handle, tiles: usize = 0 };

    pub fn render(_: *Card, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .perspective = 300 });
        defer ui.close(page);
        const card = ui.open(.{ .classes = &.{.fromName("card")} });
        defer ui.close(card);
        if (props.picture.*) |handle| _ = ui.image(.{ .handle = handle }, .{ .classes = &.{.fromName("picture")} }, .{});
        for (0..props.tiles) |_| ui.close(ui.open(.{ .classes = &.{.fromName("tile")} }));
    }
};

const turns = [_][]const u8{
    ".card { transform: rotateY(40deg) rotateX(20deg) }",
    ".card { transform: rotate(9deg) }",
    ".card { transform: rotateY(150deg) }",
};
const base = ".card { box-sizing: border-box; position: absolute; left: 20px; top: 20px; width: 90px; height: 60px }";

/// The pixels of a card that `sheet` styles, with a blue picture of `size`
/// texels in it unless one of them is 0.
fn draw(sheet: []const u8, size: [2]u32, tiles: usize, scale: f32) ![]u8 {
    var picture: ?image.Handle = null;
    var window: Window = try .init(testing.allocator, testing.io, Card, .{ .picture = &picture, .tiles = tiles }, .{ .size = .{ .w = 130, .h = 100 }, .scale = scale, .sheet = sheet });
    defer window.deinit();
    window.core.scene.background = white;
    if (size[0] * size[1] != 0) {
        const texels = try testing.allocator.alloc([4]u8, size[0] * size[1]);
        @memset(texels, .{ 0, 0, 255, 255 });
        picture = try window.addImage(.{ .width = size[0], .height = size[1], .pixels = std.mem.sliceAsBytes(texels) });
        window.invalidate();
    }
    try window.frame();
    return testing.allocator.dupe(u8, window.renderer.pixels());
}

/// Fails unless each byte of the two pictures is the same but for a rounding.
fn expectAlike(expected: []const u8, actual: []const u8, width: usize) !void {
    for (expected, actual, 0..) |a, b, at| if (@max(a, b) - @min(a, b) > 1) {
        const pixel = at / 4;
        std.debug.print("pixel {d}, {d}: {d} in place of {d}\n", .{ pixel % width, pixel / width, b, a });
        return error.TestExpectedEqual;
    };
}

/// A PNG of `size` blue texels a side, as a `data:` URL.
fn blueUrl(arena: std.mem.Allocator, size: u32) ![]const u8 {
    const texels = try arena.alloc([4]u8, size * size);
    @memset(texels, .{ 0, 0, 255, 255 });
    const file = try image.encodePng(arena, size, size, std.mem.sliceAsBytes(texels));
    const encoder = std.base64.standard.Encoder;
    return arena.print("url(data:image/png;base64,{s})", .{encoder.encode(try arena.alloc(u8, encoder.calcSize(file.len)), file)});
}

test "a picture in a plane fades over a pixel where it ends, as a plain color does, and has no seam between its pieces" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const url = try blueUrl(arena.allocator(), 8);
    for (turns) |turn| for ([_]f32{ 1, 2 }) |scale| {
        const width: usize = @intFromFloat(130 * scale);
        const plain = try draw(try arena.allocator().print("{s} {s} .card {{ background: blue }}", .{ base, turn }), .{ 0, 0 }, 0, scale);
        defer testing.allocator.free(plain);
        // Some pixels have a share of the color, so that the test sees an edge.
        var shares: usize = 0;
        for (std.mem.bytesAsSlice([4]u8, plain)) |pixel| shares += @intFromBool(pixel[0] > 60 and pixel[0] < 200);
        try testing.expect(shares > 40);

        // One record, and one for each of the tiles that the atlas keeps.
        for ([_][2]u32{ .{ 90, 60 }, .{ 900, 600 } }) |size| {
            const drawn = try draw(try arena.allocator().print("{s} {s} .picture {{ width: 90px; height: 60px }}", .{ base, turn }), size, 0, scale);
            defer testing.allocator.free(drawn);
            errdefer std.debug.print("a picture of {d} by {d} at scale {d} with {s}\n", .{ size[0], size[1], scale, turn });
            try expectAlike(plain, drawn, width);
        }
        for ([_][]const u8{
            "background: {url}",
            "background: {url} 3px 5px",
            "background: {url} 0 0 / 100% 100% no-repeat",
            "border: 10px solid; border-image: {url} 2 fill",
            "border: 10px solid; border-image: {url} 2 fill repeat",
        }) |look| {
            const named = try std.mem.replaceOwned(u8, arena.allocator(), look, "{url}", url);
            const drawn = try draw(try arena.allocator().print("{s} {s} .card {{ {s} }}", .{ base, turn, named }), .{ 0, 0 }, 0, scale);
            defer testing.allocator.free(drawn);
            errdefer std.debug.print("{s} at scale {d} with {s}\n", .{ look, scale, turn });
            try expectAlike(plain, drawn, width);
        }
    };
}

test "a picture in a plane that ends inside its box, one with round corners and copies that stand apart fade as plain colors do" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const url = try blueUrl(arena.allocator(), 8);
    for (turns) |turn| for ([_]f32{ 1, 2 }) |scale| {
        for ([_]struct { []const u8, []const u8, usize, [2]u32 }{
            .{ ".tile { width: 60px; height: 60px; margin-left: 15px; background: blue }", ".picture { width: 90px; height: 60px; object-fit: contain }", 1, .{ 60, 60 } },
            .{ ".tile { width: 90px; height: 60px; background: blue; border-radius: 20px 8px }", ".picture { width: 90px; height: 60px; border-radius: 20px 8px }", 1, .{ 90, 60 } },
            .{ ".tile { width: 40px; height: 40px; margin: 7px 0 0 11px; background: blue }", ".card { background: {url} 11px 7px / 40px 40px no-repeat }", 1, .{ 0, 0 } },
            .{ ".card { display: flex; flex-wrap: wrap; justify-content: space-between; align-content: space-between } .tile { width: 26px; height: 26px; background: blue }", ".card { background: {url} 0 0 / 26px 26px space }", 6, .{ 0, 0 } },
        }) |case| {
            const expected, const look, const tiles, const size = case;
            const plain = try draw(try arena.allocator().print("{s} {s} {s}", .{ base, turn, expected }), .{ 0, 0 }, tiles, scale);
            defer testing.allocator.free(plain);
            const named = try std.mem.replaceOwned(u8, arena.allocator(), look, "{url}", url);
            const drawn = try draw(try arena.allocator().print("{s} {s} {s}", .{ base, turn, named }), size, 0, scale);
            defer testing.allocator.free(drawn);
            errdefer std.debug.print("{s} at scale {d} with {s}\n", .{ look, scale, turn });
            try expectAlike(plain, drawn, @intFromFloat(130 * scale));
        }
    };
}
