//! Translations and origins that a math function of a length and a percentage
//! gives (css-transforms-1 §transform-functions), in a page on each side of
//! where it turns.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = &.{comptime .fromName("page")} });
    defer ui.close(page);
    inline for (.{ "moved", "stepped", "about", "kept" }, 0..) |name, index| {
        const row = ui.open(.{ .id = .index(index), .classes = &.{comptime .fromName("row")} });
        defer ui.close(row);
        ui.close(ui.open(.{ .classes = &.{ comptime .fromName("shown"), comptime .fromName(name) } }));
    }
}
