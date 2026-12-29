//! Keyframes and a starting style that set some sides or corners of a property
//! alone (css-animations-1 §keyframes), held at a quarter and at three quarters
//! of their way.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = &.{comptime .fromName("page")} });
    defer ui.close(page);
    inline for (.{ "place", "shift", "fill", "frame", "corners", "apart", "flow", "share", "start" }, 0..) |name, index| {
        inline for (.{ "q1", "q3" }, 0..) |delay, second| {
            const row = ui.open(.{ .id = .index((2 * index) + second), .classes = &.{comptime .fromName("row")} });
            defer ui.close(row);
            const box = ui.open(.{ .classes = &.{ comptime .fromName("box"), comptime .fromName(name), comptime .fromName(delay) } });
            defer ui.close(box);
            if (index == 2 or index == 6) ui.close(ui.open(.{ .classes = &.{comptime .fromName("dot")} }));
        }
    }
}
