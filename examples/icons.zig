//! Opens one window of zui's icons: the nine of `zui.icon.set` at 16, 24 and
//! 48 pixels, each on a tile, and under them a button whose icon and label
//! take another color while the pointer is on it.
//!
//! The icons are elements that `ui.icon` declares, drawn as glyph records.
//! Each takes its color from the text color the window hands down, as an
//! inline SVG takes `currentColor`, and the button's hover look sets a
//! color, so the pointer recolors its icon and its label and runs no app
//! code. The body logs each time it runs, so the log shows that a hover
//! adds no line, and a click adds two: the event pass and the render.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.icons" });
    defer app.deinit();
    _ = try app.openWindow(Icons, .{}, .{ .title = "zui icons", .size = .{ .w = 800, .h = 400 } });
    try app.run();
}

const page: Color = .rgb(0x1e222a);
const tile: Color = .rgb(0x2c313a);
const ink: Color = .rgb(0xabb2bf);
const lit: Color = .rgb(0x61afef);

/// The heights the rows of icons are drawn at, in logical pixels.
const sizes = [_]f32{ 16, 24, 48 };

/// The window: a row of the nine icons for each size, and the button.
const Icons = struct {
    runs: u32 = 0,
    saves: u32 = 0,

    pub const Props = struct {};

    pub fn render(self: *Icons, ui: *zui.Ui, _: Props) !void {
        self.runs += 1;
        std.log.info("the body ran {d} times", .{self.runs});
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(24), .gap = 16, .background = page });
        defer ui.close(root);
        ui.styleText(.{ .color = ink, .size = 18 });
        for (sizes) |size| {
            const row = ui.open(.{ .direction = .row, .gap = 12 });
            defer ui.close(row);
            inline for (comptime std.meta.declarations(zui.icon.set)) |name| {
                const cell = ui.open(.{ .padding = .all(8), .background = tile, .radius = .all(6) });
                defer ui.close(cell);
                ui.icon(@field(zui.icon.set, name), .{ .size = size });
            }
        }
        if (button(ui, "Save", .{ .id = .named("save") })) self.saves += 1;
        ui.print("Saved {d} times", .{self.saves}, .{ .size = 14 });
    }
};

/// What a button takes beside its label.
const ButtonOptions = struct {
    id: zui.Tape.Id,
};

/// Declares a button with a check icon before `label`, and returns whether
/// this run of the body is for a click on it. Under the pointer its border,
/// its icon and its label all turn `lit`, and no body runs for that.
fn button(ui: *zui.Ui, label: []const u8, options: ButtonOptions) bool {
    const node = ui.open(.{
        .id = options.id,
        .direction = .row,
        .align_cross = .center,
        .gap = 8,
        .padding = .symmetric(16, 8),
        .background = tile,
        .border = .{ .widths = .all(2), .color = tile },
        .radius = .all(6),
        .hover = .{ .border_color = lit, .color = lit },
        .clickable = true,
    });
    defer ui.close(node);
    ui.icon(zui.icon.set.check, .{});
    ui.write(label, .{});
    return ui.wasClicked(node);
}
