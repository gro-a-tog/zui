//! A field that holds `ab`, three Hebrew letters and `cd`, focused, with
//! `b`, the space and alef selected. Alef stands at the right end of the
//! reversed Hebrew, so the selection paints two stretches, `b` and the
//! space, and alef apart from them, and no caret shows.

const std = @import("std");
const zui = @import("zui");

pub const system_fonts = true;

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10) });
    defer ui.close(column);
    ui.styleText(.{ .font = .{ .family = .named("Inter") }, .line_height = 20 });
    _ = ui.mount(Field, .{}, .{ .id = .named("field") });
}

/// The field, with its text and its selection as the view's own state.
const Field = struct {
    buffer: [32]u8 = undefined,
    text: std.ArrayList(u8) = .empty,
    model: zui.edit.Field = .{},

    pub const Props = struct {};

    pub fn render(field: *Field, ui: *zui.Ui, _: Props) !void {
        if (field.text.capacity == 0) {
            field.text = .initBuffer(&field.buffer);
            field.text.appendSliceAssumeCapacity("ab \u{5d0}\u{5d1}\u{5d2} cd");
            field.model = .{ .anchor = 1, .caret = 5 };
        }
        // The page types nothing, so the text never grows.
        _ = ui.textField(.named("f"), &field.model, .{
            .text = &field.text,
            .gpa = .failing,
            .width = .{ .fixed = 200 },
            .look = .{ .font = .{ .family = .named("Inter") } },
        });
    }
};
