//! Three pages that each fill the window with one look, for `bench.zig`: small
//! text, rounded boxes with a border and shadows, and rows that the rounded
//! corners of their cards cut.

const zui = @import("zui");
const Ui = zui.Ui;

pub const size: zui.geometry.Size = .{ .w = 1280, .h = 720 };

const lines = 40;
const boxes = 240;
const cards = 60;
const rows = 4;

pub const sheet =
    \\.page { width: 1280px; height: 720px; padding: 10px; background-color: #f8fafc; color: #0f172a; font-size: 13px; line-height: 17px }
    \\.boxes { flex-direction: row; flex-wrap: wrap; gap: 14px }
    \\.box { width: 49px; height: 44px; border-radius: 12px; border: 2px solid #64748b; background-color: #ffffff; box-shadow: 0 4px 12px #0f172a40, inset 0 2px 6px #0f172a30 }
    \\.box:nth-child(3n) { background-image: linear-gradient(120deg, #93c5fd, #c4b5fd) }
    \\.box:nth-child(4n) { border-style: dashed }
    \\.cards { flex-direction: row; flex-wrap: wrap; gap: 14px }
    \\.card { width: 112px; height: 102px; border-radius: 28px; border: 3px solid #64748b; overflow: hidden }
    \\.row { width: 112px; height: 24px; background-color: #93c5fd }
    \\.row:nth-child(2n) { background-image: linear-gradient(90deg, #fca5a5, #fdba74) }
;

/// Lines of text over all of the window.
pub const Text = struct {
    pub const Props = struct {};

    const line = "The quick brown fox jumps over the lazy dog, and the five boxing wizards jump quickly over the sphinx of black quartz that judges every vow they made in the evening of a day of rain.";

    pub fn render(_: *Text, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .classes = &.{.named("page")} });
        defer ui.close(page);
        for (0..lines) |_| ui.write(line, .{});
    }
};

/// Boxes with rounded corners, a border and two shadows.
pub const Boxes = struct {
    pub const Props = struct {};

    pub fn render(_: *Boxes, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .classes = &.{ .named("page"), .named("boxes") } });
        defer ui.close(page);
        for (0..boxes) |index| ui.close(ui.open(.{ .id = .index(index), .classes = &.{.named("box")} }));
    }
};

/// Cards whose rounded corners cut the rows of text that fill them.
pub const Cards = struct {
    pub const Props = struct {};

    pub fn render(_: *Cards, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .classes = &.{ .named("page"), .named("cards") } });
        defer ui.close(page);
        for (0..cards) |index| {
            const card = ui.open(.{ .id = .index(index), .classes = &.{.named("card")} });
            defer ui.close(card);
            for (0..rows) |row| {
                const opened = ui.open(.{ .id = .index(row), .classes = &.{.named("row")} });
                defer ui.close(opened);
                ui.write("Quick brown fox", .{});
            }
        }
    }
};
