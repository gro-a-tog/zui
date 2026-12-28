//! The styles of a line, which draws as the side of a border does (css-gaps-1
//! §4.2), from a list that `repeat()` writes (§4.5).

const zui = @import("zui");

fn leaf(ui: *zui.Ui, comptime name: []const u8) void {
    ui.close(ui.open(.{ .classes = &.{ .named("item"), .named(name) } }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = &.{.named("page")} });
    defer ui.close(page);
    inline for (.{ "rows", "columns", "thin" }, .{ "bar", "post", "bar" }, .{ 9, 9, 4 }) |name, item, count| {
        const box = ui.open(.{ .classes = &.{ .named("box"), .named(name) } });
        defer ui.close(box);
        for (0..count) |_| leaf(ui, item);
    }
}
