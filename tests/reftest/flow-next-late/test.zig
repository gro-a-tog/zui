//! Blocks of a paragraph beside a float that is a share of the paragraph's
//! height, which only the row around the paragraph gives it (CSS 2.2 §10.5,
//! css-flexbox-1 §9.8): on the left from the paragraph's own blocks, and on
//! the right from the bar beside it.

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
        const p = ui.openParagraph(.{ .classes = classes(&.{"paragraph"}) }, .{});
        defer ui.closeParagraph(p);
        leaf(ui, classes(&.{"float"}));
        block(ui, "Words that go around the first float and set the height");
        leaf(ui, classes(&.{ "float", "share" }));
        block(ui, "Beside a float half as high as all of it");
    }
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{"paragraph"}) }, .{});
        defer ui.closeParagraph(p);
        leaf(ui, classes(&.{ "float", "share" }));
        block(ui, "Beside half the height of the bar, which is more than these words take");
    }
    leaf(ui, classes(&.{"tall"}));
}

fn block(ui: *zui.Ui, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{"block"}) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

fn leaf(ui: *zui.Ui, names: []const zui.Tape.Class) void {
    ui.close(ui.open(.{ .classes = names }));
}
