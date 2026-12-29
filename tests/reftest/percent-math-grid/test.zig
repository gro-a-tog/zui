//! The columns, the tracks and the gutters of a grid and the gaps of a flex
//! container that a math function of a length and a percentage gives
//! (css-values-4 §10.9), in a page on each side of where it turns.

const zui = @import("zui");

fn boxes(ui: *zui.Ui, comptime name: []const u8, count: usize, comptime child: []const u8) void {
    const container = ui.open(.{ .classes = &.{comptime .fromName(name)} });
    defer ui.close(container);
    for (0..count) |index| ui.close(ui.open(.{ .id = .index(index), .classes = &.{comptime .fromName(child)} }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = &.{comptime .fromName("page")} });
    defer ui.close(page);
    boxes(ui, "cards", 3, "card");
    boxes(ui, "tracks", 5, "cell");
    boxes(ui, "row", 5, "item");
}
