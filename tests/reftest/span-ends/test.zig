//! Inline boxes with no text where a line wraps: they stay on the line that
//! the wrap ends, and the boxes around them end there too, unless a box that
//! holds the next word starts first.

const zui = @import("zui");

const Piece = union(enum) { text: []const u8, open: []const u8, close };

const cases = [_]struct { is_centered: bool = false, pieces: []const Piece }{
    .{ .pieces = &.{ .{ .open = "mark" }, .{ .text = "Across " }, .{ .open = "empty" }, .close, .close, .{ .text = "spans" } } },
    .{ .pieces = &.{ .{ .open = "mark" }, .{ .text = "Across " }, .{ .open = "edge" }, .close, .close, .{ .text = "spans" } } },
    .{ .pieces = &.{ .{ .text = "Across " }, .{ .open = "edge" }, .close, .{ .text = "spans" } } },
    .{ .pieces = &.{ .{ .open = "mark" }, .{ .text = "Across " }, .{ .open = "edge" }, .close, .{ .text = "spans" }, .close } },
    .{ .pieces = &.{ .{ .text = "Across " }, .{ .open = "mark" }, .{ .open = "edge" }, .close, .{ .text = "spans" }, .close } },
    .{ .pieces = &.{ .{ .text = "Across " }, .{ .open = "edge" }, .close, .{ .open = "mark" }, .{ .text = "spans" }, .close } },
    .{ .pieces = &.{ .{ .open = "mark" }, .{ .text = "Across " }, .{ .open = "raised" }, .close, .close, .{ .text = "spans" } } },
    .{ .is_centered = true, .pieces = &.{ .{ .open = "mark" }, .{ .text = "Across " }, .{ .open = "edge" }, .close, .close, .{ .text = "spans" } } },
    .{ .pieces = &.{ .{ .open = "mark" }, .{ .text = "Across " }, .{ .open = "empty" }, .{ .open = "edge" }, .close, .close, .close, .{ .text = "spans" } } },
};

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = &.{comptime .fromName("page")} });
    defer ui.close(page);
    inline for (cases) |case| {
        const p = ui.openParagraph(.{ .classes = if (case.is_centered) &.{ comptime .fromName("box"), comptime .fromName("center") } else &.{comptime .fromName("box")} }, .{});
        defer ui.closeParagraph(p);
        var opened: [3]zui.Tape.Node = undefined;
        comptime var depth: usize = 0;
        inline for (case.pieces) |piece| switch (piece) {
            .text => |text| ui.write(text, .{}),
            .open => |class| {
                opened[depth] = ui.open(.{ .classes = &.{comptime .fromName(class)} });
                depth += 1;
            },
            .close => {
                depth -= 1;
                ui.close(opened[depth]);
            },
        };
    }
}
