//! A popover whose border, background and shadow run along its nub, and an
//! outline and a clip that follow a polygon (css-borders-4
//! §border-shape-prop).

const zui = @import("zui");

fn classes(comptime name: []const u8) []const zui.Tape.Class {
    return comptime &.{zui.Tape.Class.fromName(name)};
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes("page") });
    defer ui.close(page);
    ui.close(ui.open(.{ .classes = classes("pop") }));
    const sign = ui.open(.{ .classes = classes("sign") });
    defer ui.close(sign);
    ui.close(ui.open(.{ .classes = classes("child") }));
}
