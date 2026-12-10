//! A text that is no paragraph shows a hyphen at the end of a row that a
//! soft hyphen ends under `hyphens: manual`, in its own font, as a
//! paragraph does (css-text-3 §5.4), and breaks no word under `none`.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn line(ui: *zui.Ui, comptime class: []const zui.Tape.Class, words: []const u8) void {
    const box = ui.open(.{ .classes = class });
    defer ui.close(box);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    line(ui, classes(&.{ "line", "manual" }), "Extra\u{ad}ordinary hyphen\u{ad}ation");
    line(ui, classes(&.{ "line", "none" }), "Extra\u{ad}ordinary hyphen\u{ad}ation");
}
