//! Basic shapes whose lengths a math function of a length and a percentage
//! gives (css-shapes-1 §3), in a page on each side of where it turns.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = &.{comptime .fromName("page")} });
    defer ui.close(page);
    inline for (.{ "inset", "placed", "circle", "ellipse", "polygon", "drawn" }, 0..) |name, index| {
        ui.close(ui.open(.{ .id = .index(index), .classes = &.{ comptime .fromName("shown"), comptime .fromName(name) } }));
    }
}
