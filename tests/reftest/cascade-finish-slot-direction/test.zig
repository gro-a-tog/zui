//! A view mounted inside an element that a sheet makes read right to left
//! reads right to left too, as an element declared there does: `direction`
//! inherits across the slot (css-writing-modes-4 §2.1).

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn paragraph(ui: *zui.Ui, comptime names: []const []const u8, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(names) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

/// A view of one paragraph, which declares no direction of its own.
const Note = struct {
    pub const Props = struct { words: []const u8 };

    pub fn render(_: *Note, ui: *zui.Ui, props: Props) !void {
        paragraph(ui, &.{ "para", "view" }, props.words);
    }
};

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const rtl = ui.open(.{ .classes = classes(&.{"rtl"}) });
        defer ui.close(rtl);
        paragraph(ui, &.{"para"}, "Lines read from the right, ok!");
        _ = ui.mount(Note, .{ .words = "A mounted view reads so too, ok!" }, .{ .id = .named("inside") });
    }
    _ = ui.mount(Note, .{ .words = "Outside, it reads from the left, ok!" }, .{ .id = .named("outside") });
}
