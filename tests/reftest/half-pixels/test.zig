//! Boxes out of flow that stand between device pixels, and the pictures in them.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = &.{comptime .fromName("page")} });
    defer ui.close(page);
    inline for (.{ "bare", "held", "end", "all", "fits", "nest", "low", "middle", "last" }, 0..) |kind, row| {
        inline for (.{ "s", "t" }, 0..) |size, half| inline for (.{ "a", "b", "c" }, 0..) |place, third| {
            const names: []const zui.Tape.Class = &.{ comptime .fromName("box"), comptime .fromName(kind), comptime .fromName(place), comptime .fromName(size) };
            cell(ui, (6 * row) + (3 * half) + third, names, row != 0 and row != 7);
        };
    }
    inline for (.{ false, true }, 54..) |is_holding, index| cell(ui, index, &.{ comptime .fromName("box"), comptime .fromName("moved") }, is_holding);
}

fn cell(ui: *zui.Ui, index: u32, names: []const zui.Tape.Class, is_holding: bool) void {
    const around = ui.open(.{ .id = .index(index), .classes = &.{comptime .fromName("cell")} });
    defer ui.close(around);
    const box = ui.open(.{ .classes = names });
    defer ui.close(box);
    if (is_holding) ui.close(ui.open(.{ .classes = &.{comptime .fromName("dot")} }));
}
