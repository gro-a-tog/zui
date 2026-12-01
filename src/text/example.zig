//! Draws one frame of text with the software renderer and saves it as a
//! PNG, to show what `Ui.write` and `Ui.print` lay out and paint with no
//! GPU, no window and no font.
//!
//! The text stack is the testing one, so every glyph is a solid box half as
//! wide as the font size. The picture shows where text goes, how it wraps,
//! and that its glyphs reach a renderer, not what letters look like.
//!
//! Run it from the repository root:
//!
//!     zig run --dep zui -Mroot=src/text/example.zig -Mzui=src/root.zig -- text.png

const std = @import("std");
const zui = @import("zui");
const Color = zui.geometry.Color;

/// The software renderer and the text stack that needs no font, under the
/// frame pipeline a real window runs.
const Backend = struct {
    pub const Platform = zui.testing.Backend.Platform;
    pub const Renderer = zui.software.Renderer;
    pub const Text = zui.testing.Backend.Text;
};

/// The frame is 360 by 250 logical pixels, at two device pixels for each.
const options: zui.Window(Backend).Options = .{ .size = .{ .w = 360, .h = 250 }, .scale = 2, .background = .rgb(0x1e222a) };

const ink: Color = .rgb(0xe6e9ef);
const muted: Color = .rgb(0x8b93a5);
const accent: Color = .rgb(0x7aa2f7);
const card: Color = .rgb(0x2a2f3a);

const paragraph = "A paragraph wraps to the width of its column, at the places where " ++
    "Unicode allows a line to break, and the column is as high as the rows.";

const Sheet = struct {
    pub const Props = struct { clicks: u32 };

    pub fn render(_: *Sheet, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(16), .gap = 12 });
        defer ui.close(page);

        ui.write("zui text", .{ .size = 28, .color = ink });
        ui.print("Clicked {d} times", .{props.clicks}, .{ .size = 14, .color = muted });

        const columns = ui.open(.{ .direction = .row, .width = .fill, .gap = 12 });
        defer ui.close(columns);
        for ([_]f32{ 200, 116 }) |width| {
            const column = ui.open(.{ .width = .{ .fixed = width }, .padding = .all(8), .background = card, .radius = .all(6) });
            defer ui.close(column);
            ui.write(paragraph, .{ .size = 10, .color = ink, .width = .fill, .wrap = .words });
        }
    }
};

/// A label in a box that fits it, as a button is declared.
const Badge = struct {
    pub const Props = struct { label: []const u8 };

    pub fn render(_: *Badge, ui: *zui.Ui, props: Props) !void {
        const box = ui.open(.{ .padding = .symmetric(12, 6), .background = accent, .radius = .all(6) });
        defer ui.close(box);
        ui.write(props.label, .{ .size = 14, .color = .rgb(0x10131a) });
    }
};

const Root = struct {
    pub const Props = struct { clicks: u32 };

    pub fn render(_: *Root, ui: *zui.Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        _ = ui.mount(Sheet, .{ .clicks = props.clicks }, .{ .id = .named("sheet"), .width = .fill });
        const footer = ui.open(.{ .direction = .row, .width = .fill, .padding = .symmetric(16, 0), .gap = 8 });
        defer ui.close(footer);
        _ = ui.mount(Badge, .{ .label = "Increment" }, .{ .id = .named("increment") });
        _ = ui.mount(Badge, .{ .label = "Reset" }, .{ .id = .named("reset") });
    }
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2) std.process.fatal("usage: {s} <file.png>", .{args[0]});

    var window: zui.Window(Backend) = try .init(gpa, io, Root, .{ .clicks = 3 }, options);
    defer window.deinit();
    try window.frame();

    var glyphs: usize = 0;
    for (window.core.scene.segments.items) |segment| {
        for (segment.records.items) |record| glyphs += @intFromBool(record.kind == .glyph);
    }
    const stack = &window.text.stack;
    std.debug.print("{d} glyph records, {d} lines shaped, {d} glyphs rasterized\n", .{ glyphs, stack.shape_calls, stack.rasterize_calls });

    var file = try std.Io.Dir.cwd().createFile(io, args[1], .{});
    defer file.close(io);
    var buffer: [64 * 1024]u8 = undefined;
    var file_writer = file.writer(io, &buffer);
    const size = window.renderer.size;
    try zui.software.png.write(&file_writer.interface, size[0], size[1], window.renderer.pixels());
    try file_writer.interface.flush();
}
