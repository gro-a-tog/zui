//! The outside marker of an item that is no paragraph, on the first
//! baseline of the item's first text in flow: below padding, beside a
//! larger font, in a taller line, in a paragraph, and past an element out
//! of flow.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn text(ui: *zui.Ui, comptime names: []const []const u8, words: []const u8) void {
    const box = ui.open(.{ .classes = classes(names) });
    defer ui.close(box);
    ui.write(words, .{});
}

fn item(ui: *zui.Ui, comptime list: []const []const u8) zui.Ui.Node {
    const ul = ui.open(.{ .classes = classes(list) });
    return ul;
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    inline for (.{
        .{ &.{"ul"}, "pad", "padded block" },
        .{ &.{ "ul", "num" }, "big", "large text" },
        .{ &.{ "ul", "num" }, "tall", "tall line" },
    }) |row| {
        const ul = item(ui, row[0]);
        defer ui.close(ul);
        const li = ui.open(.{ .classes = classes(&.{"li"}) });
        defer ui.close(li);
        text(ui, &.{row[1]}, row[2]);
    }
    {
        const ul = item(ui, &.{"ul"});
        defer ui.close(ul);
        const li = ui.open(.{ .classes = classes(&.{"li"}) });
        defer ui.close(li);
        const p = ui.openParagraph(.{ .classes = classes(&.{"pad"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write("padded paragraph", .{});
    }
    const ul = item(ui, &.{ "ul", "num" });
    defer ui.close(ul);
    const li = ui.open(.{ .classes = classes(&.{"li"}) });
    defer ui.close(li);
    text(ui, &.{"side"}, "out of flow");
    text(ui, &.{"pad"}, "after it");
}
