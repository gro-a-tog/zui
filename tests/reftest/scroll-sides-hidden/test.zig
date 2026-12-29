//! Boxes of `overflow: hidden` that a program scrolls from where they start,
//! one of `overflow: clip` that stays, and one that hides along one axis.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn leaf(ui: *zui.Ui, comptime names: []const []const u8) void {
    ui.close(ui.open(.{ .classes = classes(names) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    inline for (.{ .{ "down", 50 }, .{ "up", -50 }, .{ "left", -50 }, .{ "middle", 20 }, .{ "fixed", 50 }, .{ "mixed", 25 } }, 0..) |case, i| {
        const port = ui.open(.{ .id = .index(i), .classes = classes(&.{ "port", case[0] }) });
        defer ui.close(port);
        inline for (.{ "a", "b", "c", "d" }) |item| leaf(ui, &.{ "item", item });
        const start = ui.scrollStart(port);
        ui.scrollTo(port, .{ .x = start.x + case[1], .y = start.y + case[1] });
    }
}
