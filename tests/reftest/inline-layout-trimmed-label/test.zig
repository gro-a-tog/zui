//! A button whose label `text-box: trim-both cap alphabetic` cuts to the
//! capitals of its text and to its baseline, beside one whose label keeps
//! the leading of its line, and a block of two lines that `text-box-trim:
//! trim-end` ends at the descent of its last line (css-inline-3 §5).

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
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    inline for (.{ &.{ "label", "trimmed" }, &.{"label"} }) |names| {
        const button = ui.open(.{ .classes = classes(&.{"button"}) });
        defer ui.close(button);
        const label = ui.openParagraph(.{ .classes = classes(names) }, .{});
        defer ui.closeParagraph(label);
        ui.write("Save Draft", .{});
    }
    const p = ui.openParagraph(.{ .classes = classes(&.{"end"}) }, .{});
    defer ui.closeParagraph(p);
    ui.write("Two lines of text whose block ends at the descent of the last.", .{});
}
