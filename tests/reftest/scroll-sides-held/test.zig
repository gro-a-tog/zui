//! Containers that start at their bottom or their right, scrolled 50 from
//! there, and a box beside each that follows an anchor in it.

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
    inline for (.{ "up", "left", "turned", "wrapped" }, 0..) |name, i| {
        const port = ui.open(.{ .id = .index(i), .classes = classes(&.{ "port", name }) });
        defer ui.close(port);
        inline for (.{ "d", "b", "mark", "c", "d", "a" }) |item| leaf(ui, &.{ "item", item });
        const start = ui.scrollStart(port);
        ui.scrollTo(port, .{ .x = start.x - 50, .y = start.y - 50 });
    }
    inline for (.{ "of-up", "of-left", "of-turned", "of-wrapped" }) |name| leaf(ui, &.{ "beside", name });
}
