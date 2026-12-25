//! Each function of css-shapes-1 that cuts a box (css-masking-1
//! §the-clip-path).

const zui = @import("zui");

fn classes(comptime name: []const u8) []const zui.Tape.Class {
    return comptime &.{zui.Tape.Class.fromName(name)};
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes("page") });
    defer ui.close(page);
    inline for (.{ "inset", "rect", "xywh", "far", "oval", "star", "solid", "path", "ring", "shape", "steps", "turned" }) |name| {
        ui.close(ui.open(.{ .classes = classes(name) }));
    }
}
