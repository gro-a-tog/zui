//! A link whose body declares a transition of its color and an underline
//! in currentcolor, turned from red to blue by a click on the page and
//! held half way, where its underline shows the color its text shows.

const zui = @import("zui");

/// Whether a click turned the page on, as the page's `onclick` toggles its
/// class.
var is_on = false;

/// A transition of the color over a second, at an even pace.
const color_second: zui.style.Transition = .{ .properties = .initOne(.color), .timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .linear } } };

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .width = .{ .fixed = 400 }, .height = .{ .fixed = 300 }, .padding = .all(20), .clickable = true });
    defer ui.close(page);
    if (ui.wasClicked(page)) is_on = !is_on;
    const link = ui.open(.{ .transition = &color_second });
    defer ui.close(link);
    ui.styleText(.{ .size = 32, .color = if (is_on) .rgb(0x0000ff) else .rgb(0xff0000) });
    ui.decorateText(.{ .line = .{ .underline = true }, .thickness = .{ .length = 4 } });
    ui.write("Half way blue", .{});
}
