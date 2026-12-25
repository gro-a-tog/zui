//! Generated content, a counter and a list style that two scopes set,
//! where the nearer scoping root wins over the order of the rules, in a
//! sheet read at run time.

const zui = @import("zui");

pub const files: []const zui.text.File = &.{.{ .name = "Inter-Whole-Subset.ttf", .bytes = @embedFile("Inter-Whole-Subset.ttf") }};

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn empty(ui: *zui.Ui, comptime class: []const u8) void {
    ui.close(ui.open(.{ .classes = classes(&.{class}) }));
}

/// A scope of class `outer` that holds one of class `inner`, which holds a
/// box that may show a block before it, a box that shows a counter, and a
/// list of one item that says `words`.
fn nest(ui: *zui.Ui, comptime outer: []const u8, comptime inner: []const u8, words: []const u8) void {
    const around = ui.open(.{ .classes = classes(&.{outer}) });
    defer ui.close(around);
    const within = ui.open(.{ .classes = classes(&.{inner}) });
    defer ui.close(within);
    empty(ui, "mark");
    empty(ui, "count");
    const list = ui.open(.{ .classes = classes(&.{"list"}) });
    defer ui.close(list);
    const item = ui.openParagraph(.{ .classes = classes(&.{"item"}) }, .{});
    defer ui.closeParagraph(item);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    nest(ui, "light", "dark", "dark");
    nest(ui, "dark", "light", "light");
}
