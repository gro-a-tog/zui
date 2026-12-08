//! Opens one window of layers from `examples/layers.css`: a heading whose
//! gradient is clipped to its text, a card framed by a border image of a
//! striped gradient, and `examples/images.png` fitted by `object-fit:
//! cover` and cut by a mask of two layers, a soft disc and a band across
//! it.
//!
//!     example-layers [sheet.css]
//!
//! A sheet named on the command line takes the place of the embedded one.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");

const sheet = @embedFile("layers.css");

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len > 2) std.process.fatal("usage: {s} [sheet.css]", .{args[0]});
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.layers" });
    defer app.deinit();
    var photo: zui.image.Handle = undefined;
    const window = try app.openWindow(Layers, .{ .photo = &photo }, .{ .title = "zui layers", .size = .{ .w = 720, .h = 420 } });
    photo = try window.content.loadImage(.cwd(), "examples/images.png");
    if (args.len == 2) {
        const bytes = try std.Io.Dir.cwd().readFileAlloc(init.io, args[1], init.arena.allocator(), .limited(1 << 20));
        try window.content.setSheet(bytes, null);
        std.log.info("read {s}", .{args[1]});
    } else {
        try window.content.setSheet(sheet, null);
    }
    try app.run();
}

const Layers = struct {
    pub const Props = struct { photo: *const zui.image.Handle };

    pub fn render(_: *Layers, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .classes = &.{.named("page")} });
        defer ui.close(page);
        {
            const heading = ui.open(.{ .classes = &.{.named("heading")} });
            defer ui.close(heading);
            ui.write("Layers of paint", .{});
        }
        const row = ui.open(.{ .classes = &.{.named("row")} });
        defer ui.close(row);
        {
            const card = ui.open(.{ .classes = &.{.named("card")} });
            defer ui.close(card);
            {
                const title = ui.open(.{ .classes = &.{.named("card-title")} });
                defer ui.close(title);
                ui.write("A border image", .{});
            }
            ui.write("Sliced stripes, rounded.", .{});
        }
        _ = ui.image(.{ .handle = props.photo.* }, .{ .classes = &.{.named("photo")} }, .{});
    }
};
