//! Boxes out of flow among the lines of a paragraph: placed in an inline box
//! that a line breaks (CSS 2.2 §10.1) and where a line wraps (§10.3.7), and
//! notes that shrink to fit beside a float (§10.3.5).

const zui = @import("zui");

const gray: zui.geometry.Color = .rgb(0xe2e8f0);
const yellow: zui.geometry.Color = .rgb(0xfde68a);
const blue: zui.geometry.Color = .rgb(0x3b82f6);
const dark: zui.geometry.Color = .rgb(0x1e3a8a);

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .padding = .all(8), .gap = 8 });
    defer ui.close(page);
    linked(ui, 180, "The inline box here starts on ", "one line, runs over the next and ends on", " a third.");
    linked(ui, 130, "One that ends ", "before it starts", ", further left.");
    {
        const row = ui.open(.{ .direction = .row, .gap = 8 });
        defer ui.close(row);
        wrapped(ui, "Wraps after a ", " space");
        wrapped(ui, "Wraps after one-", "hyphen");
    }
    const row = ui.open(.{ .direction = .row, .gap = 8 });
    defer ui.close(row);
    for ([_]zui.style.Float{ .right, .left }) |side| {
        note(ui, side, null);
        note(ui, side, "The words go on under the float");
    }
}

/// A paragraph with a box in each corner of the inline box around `within`.
fn linked(ui: *zui.Ui, width: f32, before: []const u8, within: []const u8, after: []const u8) void {
    const p = ui.openParagraph(.{ .width = .{ .fixed = width }, .background = gray }, .{});
    defer ui.closeParagraph(p);
    ui.write(before, .{});
    {
        const link = ui.open(.{ .display = .@"inline", .position = .relative, .background = yellow });
        defer ui.close(link);
        ui.write(within, .{});
        const zero: zui.style.Length = .{ .fixed = 0 };
        mark(ui, blue, .{ .top = zero, .left = zero });
        mark(ui, dark, .{ .bottom = zero, .right = zero });
    }
    ui.write(after, .{});
}

/// A paragraph that wraps where a box out of flow stands.
fn wrapped(ui: *zui.Ui, before: []const u8, after: []const u8) void {
    const p = ui.openParagraph(.{ .width = .{ .fixed = 110 }, .background = gray }, .{});
    defer ui.closeParagraph(p);
    ui.write(before, .{});
    mark(ui, blue, .{});
    ui.write(after, .{});
}

fn mark(ui: *zui.Ui, color: zui.geometry.Color, inset: zui.style.Inset) void {
    ui.close(ui.open(.{ .position = .absolute, .inset = &inset, .width = .{ .fixed = 6 }, .height = .{ .fixed = 6 }, .background = color }));
}

/// A note at most 110 wide with a float of its own beside `text` or a box.
fn note(ui: *zui.Ui, side: zui.style.Float, text: ?[]const u8) void {
    const p = ui.openParagraph(.{ .max_width = .{ .fixed = 110 }, .background = yellow }, .{});
    defer ui.closeParagraph(p);
    ui.close(ui.open(.{ .float = side, .width = .{ .fixed = 30 }, .height = .{ .fixed = 12 }, .background = dark }));
    if (text) |words| return ui.write(words, .{});
    ui.close(ui.open(.{ .display = .inline_block, .width = .{ .fixed = 40 }, .height = .{ .fixed = 17 }, .background = blue }));
}
