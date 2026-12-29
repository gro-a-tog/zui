//! Tests of the look that a sheet's `::selection` rules give the selected
//! text of a window, and of the element that gives each color.

const std = @import("std");
const testing = std.testing;
const field_keymap = @import("../field.zig").keymap;
const geometry = @import("../geometry.zig");
const input = @import("../input.zig");
const edit = @import("../edit.zig");
const Harness = @import("../testing.zig").Harness;
const Ui = @import("../Ui.zig");
const Color = geometry.Color;
const Point = geometry.Point;

/// A box around a mounted view, whose box holds a text and a text field.
const Page = struct {
    pub const Props = struct { field: *Field };

    const Field = struct {
        text: std.ArrayList(u8) = .empty,
        model: edit.Field = .{},

        fn deinit(field: *Field) void {
            field.text.deinit(testing.allocator);
            field.* = undefined;
        }
    };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const outer = ui.open(.{ .classes = &.{.named("outer")}, .width = .fill, .height = .fill });
        defer ui.close(outer);
        _ = ui.mount(Message, .{ .field = props.field }, .{ .width = .fill });
    }
};

const Message = struct {
    pub const Props = Page.Props;

    pub fn render(_: *Message, ui: *Ui, props: Props) !void {
        const inner = ui.open(.{ .classes = &.{.named("inner")}, .width = .fill });
        defer ui.close(inner);
        ui.write("message", .{ .size = 20, .line_height = 20, .color = .rgb(0x101010) });
        _ = ui.textField(.named("field"), &props.field.model, .{ .text = &props.field.text, .gpa = testing.allocator, .width = .{ .fixed = 100 } });
    }
};

const red: Color = .rgb(0xff0000);
const green: Color = .rgb(0x00ff00);

/// What the highlight of the text shows: the color of its background, or null
/// for none, and of its letters where it draws them again.
const Shown = struct {
    background: ?Color = null,
    letters: ?Color = null,

    fn of(w: *Harness.Driver) !Shown {
        var shown: Shown = .{};
        const lit = w.window.core.scene.inserted.highlight orelse return shown;
        if (lit.shown.items.len == 0) return shown;
        for (w.window.core.scene.segments.items[lit.segment].records.items) |record| switch (record.kind) {
            .glyph => shown.letters = record.color,
            else => shown.background = record.color,
        };
        return shown;
    }
};

test "each color of a selection comes from the innermost element whose rule gives it, through the views around the text (css-pseudo-4 §3.5)" {
    const accent: Color = .{ .r = 0x25, .g = 0x63, .b = 0xeb, .a = 77 };
    const Case = struct { sheet: []const u8, shown: Shown };
    const cases = [_]Case{
        .{ .sheet = "", .shown = .{ .background = accent } },
        .{ .sheet = ".outer::selection { background-color: #ff0000; color: #00ff00 }", .shown = .{ .background = red, .letters = green } },
        .{ .sheet = ".outer::selection { background-color: #ff0000 } .inner::selection { color: #00ff00 }", .shown = .{ .background = red, .letters = green } },
        .{ .sheet = ".outer::selection { background-color: #0000ff; color: #00ff00 } .inner::selection { background-color: #ff0000 }", .shown = .{ .background = red, .letters = green } },
        .{ .sheet = ".outer::selection { background-color: #ff0000; color: #00ff00 } .inner::selection { background-color: inherit; color: unset }", .shown = .{ .background = red, .letters = green } },
        .{ .sheet = ".outer::selection { background-color: #ff0000; color: #00ff00 } .inner::selection { background-color: unset; color: currentcolor }", .shown = .{ .background = red } },
        // A rule that says anything of either color takes away the default of
        // both, and one that goes back to the default does not (§3.3.1).
        .{ .sheet = ".outer::selection { color: #00ff00 }", .shown = .{ .letters = green } },
        .{ .sheet = ".inner::selection { color: inherit }", .shown = .{} },
        .{ .sheet = ".inner::selection { background-color: revert }", .shown = .{ .background = accent } },
        // A rule whose state does not hold says nothing.
        .{ .sheet = ".outer::selection { background-color: #ff0000 } .inner:focus-within::selection { background-color: #0000ff; color: #0000ff }", .shown = .{ .background = red } },
    };
    for (cases) |case| {
        errdefer std.debug.print("in the sheet {s}\n", .{case.sheet});
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        var field: Page.Field = .{};
        defer field.deinit();
        const w = try harness.openWindow(Page, .{ .field = &field }, .{ .size = .{ .w = 200, .h = 100 }, .sheet = case.sheet });
        const from: Point = .{ .x = 1, .y = 10 };
        const to: Point = .{ .x = 41, .y = 10 };
        try w.act(&.{
            .{ .pointer_move = from },
            .{ .pointer_button = .{ .position = from, .button = .left, .pressed = true } },
            .{ .pointer_move = to },
            .{ .pointer_button = .{ .position = to, .button = .left, .pressed = false } },
        });
        try testing.expectEqual(case.shown, try Shown.of(w));
    }
}

test "the selection of a text field takes the background that `::selection` gives an element around its view" {
    var harness: Harness = .init(testing.allocator, testing.io, .{ .keymap = &(input.default_keymap ++ field_keymap) });
    defer harness.deinit();
    var field: Page.Field = .{};
    defer field.deinit();
    try field.text.appendSlice(testing.allocator, "words");
    const w = try harness.openWindow(Page, .{ .field = &field }, .{ .size = .{ .w = 200, .h = 100 }, .sheet = ".outer::selection { background-color: #ff0000 }" });
    try testing.expect(!try hasRecordIn(w, red));
    try w.click(.{ .id = .named("field") });
    try w.key("ctrl+a");
    try testing.expect(try hasRecordIn(w, red));
}

/// Whether the window draws a record in `color`.
fn hasRecordIn(w: *Harness.Driver, color: Color) !bool {
    const records = try w.records(testing.allocator);
    defer testing.allocator.free(records);
    for (records) |record| {
        if (std.meta.eql(record.color, color)) return true;
    }
    return false;
}
