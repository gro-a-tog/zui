//! Fields that read right to left, as an input with `dir="rtl"`: an empty
//! one, focused, whose placeholder and caret stand at the right, and three
//! that hold Hebrew, Latin, and both, each ending at the right.

const std = @import("std");
const zui = @import("zui");

pub const system_fonts = true;

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 10 });
    defer ui.close(column);
    ui.styleText(.{ .font = .{ .family = .named("Inter") }, .line_height = 20 });
    _ = ui.mount(Fields, .{}, .{ .id = .named("fields") });
}

const values = [_][]const u8{ "", "\u{5e9}\u{5dc}\u{5d5}\u{5dd} \u{5e2}\u{5d5}\u{5dc}\u{5dd}", "abc def", "\u{5e9}\u{5dc}\u{5d5}\u{5dd} abc" };

/// The fields, with their texts as the view's own state.
const Fields = struct {
    buffers: [values.len][32]u8 = undefined,
    texts: [values.len]std.ArrayList(u8) = @splat(.empty),
    models: [values.len]zui.edit.Field = @splat(.{}),

    pub const Props = struct {};

    pub fn render(fields: *Fields, ui: *zui.Ui, _: Props) !void {
        const column = ui.open(.{ .gap = 10 });
        defer ui.close(column);
        for (values, &fields.buffers, &fields.texts, &fields.models, 0..) |value, *buffer, *text, *model, i| {
            if (text.capacity == 0) {
                text.* = .initBuffer(buffer);
                text.appendSliceAssumeCapacity(value);
            }
            const reading = ui.open(.{ .id = .index(@intCast(i)) });
            defer ui.close(reading);
            ui.styleDirection(.right_to_left);
            // The page types nothing, so no text grows.
            _ = ui.textField(.named("f"), model, .{
                .text = text,
                .gpa = .failing,
                .placeholder = "\u{5d7}\u{5d9}\u{5e4}\u{5d5}\u{5e9}",
                .width = .{ .fixed = 200 },
                .look = .{ .font = .{ .family = .named("Inter") } },
            });
        }
    }
};
