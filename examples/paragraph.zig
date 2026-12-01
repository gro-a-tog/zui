//! Opens one window of text in three columns, with a real font: a paragraph
//! that wraps to its column, labels too long for their boxes that end in an
//! ellipsis, and a paragraph cut to three lines whose last line ends in one.
//!
//! The columns have fixed widths, so where the lines break does not depend
//! on the window's size. The first column fills what the other two leave,
//! so a narrower window wraps its paragraph again, and that runs no body.
//!
//! When the window closes it logs how often the app woke, how many frames it
//! drew, and how many times a view's body ran.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.paragraph" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
    });
    _ = try app.openWindow(Paragraphs, .{}, .{ .title = "Paragraphs" });
    try app.run();
}

const page: Color = .rgb(0x14161a);
const card: Color = .rgb(0x232731);
const label_box: Color = .rgb(0x303646);
const edge: Color = .rgb(0x3e63dd);
const ink: Color = .rgb(0xe6e9ef);
const muted: Color = .rgb(0x8b93a5);

const wrapped = "A paragraph wraps to the width of its column at the places where " ++
    "Unicode allows a line to break, which in English is between words. The " ++
    "column is as high as its rows, and a narrower window wraps the text again " ++
    "from the line that was shaped once, without running the view's body.";

const cut = "A paragraph that may show three lines and no more keeps the rows that " ++
    "fit, and its third row makes room for an ellipsis because the text goes on " ++
    "well past it, for several more lines that nobody will see.";

const labels = [_][]const u8{
    "Short label",
    "A label far too long for its box",
    "Another label that runs on and on",
    "Fits its box",
    "Supercalifragilisticexpialidocious",
};

/// The window: three columns side by side.
const Paragraphs = struct {
    pub const Props = struct {};

    pub fn render(_: *Paragraphs, ui: *zui.Ui, _: Props) !void {
        const root = ui.open(.{
            .direction = .row,
            .width = .fill,
            .height = .fill,
            .padding = .all(24),
            .gap = 24,
            .background = page,
        });
        defer ui.close(root);

        {
            const column = open(ui, .fill, "Wrapped");
            defer ui.close(column);
            ui.write(wrapped, .{ .size = 18, .color = ink, .width = .fill, .wrap = .words });
        }
        {
            const column = open(ui, .{ .fixed = 240 }, "Cut labels");
            defer ui.close(column);
            for (labels, 0..) |label, index| {
                const box = ui.open(.{
                    .id = .index(index),
                    .width = .fill,
                    .padding = .symmetric(10, 6),
                    .background = label_box,
                    .border = .{ .widths = .{ .left = 3 }, .color = edge },
                });
                defer ui.close(box);
                ui.write(label, .{ .size = 16, .color = ink, .width = .fill, .overflow = .ellipsis });
            }
        }
        {
            const column = open(ui, .{ .fixed = 320 }, "Three lines");
            defer ui.close(column);
            ui.write(cut, .{ .size = 18, .color = ink, .width = .fill, .wrap = .words, .overflow = .ellipsis, .max_lines = 3 });
        }
    }

    /// Opens a column `width` wide under a heading, and returns it to close.
    fn open(ui: *zui.Ui, width: zui.style.Sizing, heading: []const u8) zui.Ui.Node {
        const column = ui.open(.{ .width = width, .padding = .all(16), .gap = 12, .background = card, .radius = .all(8) });
        ui.write(heading, .{ .size = 14, .color = muted, .font = .{ .weight = .semibold } });
        return column;
    }
};
