//! Keyframes between a math function of a length and a percentage and other
//! values (css-values-4 §combine-math), held at a quarter and at three quarters
//! of their way.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = &.{comptime .fromName("page")} });
    defer ui.close(page);
    inline for (.{ "corners", "shares", "cut", "disc", "wedge", "shift", "fill", "spread", "place" }, 0..) |name, index| {
        inline for (.{ "q1", "q3" }, 0..) |delay, second| {
            const row = ui.open(.{ .id = .index((2 * index) + second), .classes = &.{comptime .fromName("row")} });
            defer ui.close(row);
            const is_dots = comptime index == 7;
            const box = ui.open(.{ .classes = &.{ comptime .fromName(if (is_dots) "dots" else "box"), comptime .fromName(name), comptime .fromName(delay) } });
            defer ui.close(box);
            const dots: usize = if (is_dots) 3 else if (index == 6) 1 else 0;
            for (0..dots) |i| ui.close(ui.open(.{ .id = .index(i), .classes = &.{comptime .fromName("dot")} }));
        }
    }
}
