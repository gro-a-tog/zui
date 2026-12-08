//! Counters nest, counters() joins them with its separator, a counter-set
//! in the middle sets the innermost, and a sibling's reset takes the place
//! of the counter a sibling before it made, in a sheet read at run time.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn paragraph(ui: *zui.Ui, comptime class: []const u8, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{class}) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

/// An item of an outline, whose title shows where it stands.
fn item(ui: *zui.Ui, comptime names: []const []const u8, title: []const u8) zui.Ui.Node {
    const node = ui.open(.{ .classes = classes(names) });
    paragraph(ui, "title", title);
    return node;
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const outline = ui.open(.{ .classes = classes(&.{"outline"}) });
        defer ui.close(outline);
        ui.close(item(ui, &.{"item"}, "Scope"));
        {
            const method = item(ui, &.{"item"}, "Method");
            defer ui.close(method);
            const inner = ui.open(.{ .classes = classes(&.{"outline"}) });
            defer ui.close(inner);
            ui.close(item(ui, &.{"item"}, "Sampling"));
            ui.close(item(ui, &.{ "item", "jump" }, "Weighing"));
            const checking = item(ui, &.{"item"}, "Checking");
            defer ui.close(checking);
            const deepest = ui.open(.{ .classes = classes(&.{"outline"}) });
            defer ui.close(deepest);
            ui.close(item(ui, &.{"item"}, "Again"));
        }
        ui.close(item(ui, &.{"item"}, "Results"));
    }
    const parts = ui.open(.{ .classes = classes(&.{"parts"}) });
    defer ui.close(parts);
    paragraph(ui, "head", "one");
    paragraph(ui, "note", "first");
    paragraph(ui, "note", "second");
    paragraph(ui, "head", "two");
    paragraph(ui, "note", "third");
}
