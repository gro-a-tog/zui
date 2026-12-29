//! The radii of corners that a math function of a length and a percentage
//! gives (css-values-4 §10.9), in a page on each side of where it turns.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = &.{comptime .fromName("page")} });
    defer ui.close(page);
    inline for (.{ "all", "pair", "edged" }, 0..) |name, index| {
        ui.close(ui.open(.{ .id = .index(index), .classes = &.{ comptime .fromName("shown"), comptime .fromName(name) } }));
    }
    const cut = ui.open(.{ .classes = &.{ comptime .fromName("shown"), comptime .fromName("cut") } });
    defer ui.close(cut);
    ui.close(ui.open(.{ .classes = &.{comptime .fromName("inside")} }));
}
