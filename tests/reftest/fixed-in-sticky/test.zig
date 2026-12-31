//! A fixed box in a sticky element stays where the window has it, and what
//! scrolls the element does not cut it (css-position-3 section 2.1). The
//! margins of a sticky element stay in its containing block (section 3.4).

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// An element of the classes `names`, with nothing inside.
fn leaf(ui: *zui.Ui, comptime names: []const []const u8) void {
    ui.close(ui.open(.{ .classes = classes(names) }));
}

/// A list whose header has the classes `head` and holds an element of each of
/// `inside`, the first in one of the classes `around` when there are any.
fn list(ui: *zui.Ui, comptime head: []const []const u8, comptime around: []const []const u8, comptime inside: []const []const []const u8) void {
    const scroller = ui.open(.{ .classes = classes(&.{"list"}) });
    defer ui.close(scroller);
    leaf(ui, &.{"lead"});
    {
        const header = ui.open(.{ .classes = classes(head) });
        defer ui.close(header);
        inline for (inside, 0..) |names, i| {
            if (i == 0 and around.len != 0) {
                const holder = ui.open(.{ .classes = classes(around) });
                defer ui.close(holder);
                leaf(ui, names);
            } else leaf(ui, names);
        }
    }
    leaf(ui, &.{"rest"});
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        list(ui, &.{"head"}, &.{}, &.{ &.{ "box", "one" }, &.{"corner"} });
        list(ui, &.{ "head", "faded" }, &.{}, &.{&.{ "box", "two" }});
        list(ui, &.{ "head", "cuts" }, &.{}, &.{ &.{ "box", "three" }, &.{"corner"} });
    }
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        list(ui, &.{"head"}, &.{ "inner", "faded" }, &.{&.{ "box", "four" }});
        list(ui, &.{ "head", "under" }, &.{}, &.{&.{ "box", "five" }});
        const scroller = ui.open(.{ .classes = classes(&.{"list"}) });
        defer ui.close(scroller);
        const held = ui.open(.{ .classes = classes(&.{"held"}) });
        defer ui.close(held);
        leaf(ui, &.{"lead"});
        leaf(ui, &.{ "head", "margins" });
    }
}
