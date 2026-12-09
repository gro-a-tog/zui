//! Underlines and overlines that cast the shadows of their text, as
//! css-text-decor-3 §4 shadows a text and all its decorations: an
//! underline whose shadow lies above it, an overline whose shadow lies
//! below it, a blurred shadow under an underline, and two shadows, one in
//! currentcolor. Each shadow touches no line or glyph but its own copies,
//! since WebKit paints each part's shadow just under that part and the
//! specification paints all of them under the text and its lines.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        line(ui, "under", "MNH");
        line(ui, "over", "MNH");
    }
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    line(ui, "blurred", "HIM");
    line(ui, "two", "HIT");
}

fn line(ui: *zui.Ui, comptime class: []const u8, bytes: []const u8) void {
    const box = ui.open(.{ .classes = classes(&.{class}) });
    defer ui.close(box);
    ui.write(bytes, .{});
}
