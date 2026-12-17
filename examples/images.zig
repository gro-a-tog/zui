//! Opens one window of pictures: `examples/images.png` in each of CSS's five
//! `object-fit` modes, a picture of 2600 by 2200 texels that is larger than
//! an atlas page both ways, drawn whole and at one texel a pixel across the
//! seams of its tiles, the photo with a tint, and a file that does not
//! decode.
//!
//! The photo and the broken file load off the frame through `std.Io`, so
//! the first frame shows "loading" in their places. The body logs each
//! time it runs, so the log shows that it ran once more when they arrived.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.images" });
    defer app.deinit();
    var pictures: Pictures = .{};
    const window = try app.openWindow(Gallery, .{ .pictures = &pictures }, .{ .title = "zui images", .size = .{ .w = 1000, .h = 640 } });
    pictures.photo = try window.content.loadImage(.cwd(), "examples/images.png");
    // The example's own source, which is no picture.
    pictures.broken = try window.content.loadImage(.cwd(), "examples/images.zig");
    pictures.large = try window.content.addImage(try makeLarge(init.gpa));
    try app.run();
}

/// The handles of the window's pictures, which `main` fills before the
/// first frame.
const Pictures = struct {
    photo: zui.image.Handle = undefined,
    broken: zui.image.Handle = undefined,
    large: zui.image.Handle = undefined,
};

/// The width and the height of the large picture, in texels.
const large_size = [2]u32{ 2600, 2200 };

/// A picture larger than an atlas page: a hue that turns across it and a
/// light that grows down it, and a dark line 12 texels wide every 256, one
/// of them 46 texels before the seam between two tiles each way, so that a
/// seam would show as a break in the pattern. Shrunk, a line stays wider
/// than the texels between two samples.
fn makeLarge(gpa: std.mem.Allocator) !zui.image.Image {
    const width, const height = large_size;
    const pixels = try gpa.alloc(u8, @as(usize, width) * height * 4);
    for (0..height) |y| for (0..width) |x| {
        const turn = @as(f32, @floatFromInt(x)) / @as(f32, @floatFromInt(width));
        const light = 0.35 + 0.4 * @as(f32, @floatFromInt(y)) / @as(f32, @floatFromInt(height));
        var color = zui.color.Hsl.init(turn * 360, 0.7, light).toColor();
        if ((x + 48) % 256 < 12 or (y + 48) % 256 < 12) color = .rgb(0x15171c);
        pixels[(y * width + x) * 4 ..][0..4].* = .{ color.r, color.g, color.b, 0xff };
    };
    return .{ .width = width, .height = height, .pixels = pixels };
}

const page: Color = .rgb(0x1e222a);
const tile: Color = .rgb(0x2c313a);
const ink: Color = .rgb(0xabb2bf);

/// The window: a row of the photo in each fit, and a row of the large
/// picture, the tinted photo and the broken file.
const Gallery = struct {
    runs: u32 = 0,

    pub const Props = struct { pictures: *const Pictures };

    pub fn render(self: *Gallery, ui: *zui.Ui, props: Props) !void {
        self.runs += 1;
        std.log.info("the body ran {d} times", .{self.runs});
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(20), .gap = 16, .background = page });
        defer ui.close(root);
        ui.styleText(.{ .color = ink, .size = 14 });
        const pictures = props.pictures.*;
        {
            const row = ui.open(.{ .direction = .row, .gap = 12 });
            defer ui.close(row);
            const fits = [_]struct { zui.image.Fit, []const u8 }{
                .{ .fill, "fill" },
                .{ .contain, "contain" },
                .{ .cover, "cover" },
                .{ .none, "none" },
                .{ .scale_down, "scale-down" },
            };
            for (fits) |entry| {
                const fit, const label = entry;
                labelled(ui, label, .{ .handle = pictures.photo }, .{ .fit = fit });
            }
        }
        const row = ui.open(.{ .direction = .row, .gap = 12 });
        defer ui.close(row);
        {
            const cell = ui.open(.{ .gap = 6 });
            defer ui.close(cell);
            show(ui, .{ .handle = pictures.large }, .{ .width = .{ .fixed = 372 }, .height = .{ .fixed = 258 }, .background = tile }, .{ .fit = .contain });
            ui.write("2600 by 2200, contain", .{});
        }
        // At one texel a pixel, with the corner where four tiles meet in
        // the middle of the box.
        labelled(ui, "tile seams, none", .{ .handle = pictures.large }, .{
            .fit = .none,
            .position = .{ .x = .{ .fixed = 90 - seam }, .y = .{ .fixed = 60 - seam } },
        });
        labelled(ui, "tint", .{ .handle = pictures.photo }, .{ .fit = .cover, .tint = .rgb(0x80c0ff) });
        labelled(ui, "not a picture", .{ .handle = pictures.broken }, .{});
    }
};

/// Where the first tile of a large picture ends, in texels.
const seam = zui.image.Store.tile_size;

/// A tile of 180 by 120 that shows `source` as `look` says, with `label`
/// under it.
fn labelled(ui: *zui.Ui, label: []const u8, source: zui.image.Source, look: zui.image.Look) void {
    const cell = ui.open(.{ .id = .index(std.hash.Wyhash.hash(0, label)), .gap = 6 });
    defer ui.close(cell);
    show(ui, source, .{ .width = .{ .fixed = 180 }, .height = .{ .fixed = 120 }, .background = tile }, look);
    ui.write(label, .{});
}

/// Shows `source` in `box`, or in its place a box that says why not.
fn show(ui: *zui.Ui, source: zui.image.Source, box: zui.style.Box, look: zui.image.Look) void {
    const message = switch (ui.image(source, box, look)) {
        .shown => return,
        .loading, .missing => "loading",
        .failed => "could not decode",
    };
    var stand_in = box;
    stand_in.align_main = .center;
    stand_in.align_cross = .center;
    const node = ui.open(stand_in);
    defer ui.close(node);
    ui.write(message, .{});
}
