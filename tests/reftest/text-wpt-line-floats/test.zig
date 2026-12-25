//! A float after text that has no room beside it goes below its line, one that
//! clears goes below the floats it clears (CSS 2.2 §9.5), a forced break in an
//! inline box gives its line the height of the box (§10.8), a block out of
//! flow after the edge of an inline box stands below its line (§10.6.4), and a
//! space before a float at the end of a line goes and takes the float no room
//! (css-text-3 §4.1.2).

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// What a paragraph of the page holds: a text, an empty box of a class, or a
/// text in one.
const Item = struct { class: ?[]const u8 = null, bytes: []const u8 = "", inside: ?[]const u8 = null };

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    inline for ([_]struct { []const []const u8, []const Item }{
        .{ &.{ "line", "holds" }, &.{ .{ .class = "near" }, .{ .bytes = "one" }, .{ .class = "wide" }, .{ .bytes = " two" } } },
        .{ &.{ "line", "holds" }, &.{ .{ .class = "near" }, .{ .class = "under" }, .{ .bytes = "Lines go around both floats and then on across." } } },
        .{ &.{"line"}, &.{ .{ .bytes = "one" }, .{ .class = "tall", .bytes = "\n" }, .{ .bytes = "two" } } },
        .{ &.{"line"}, &.{ .{ .class = "edge", .inside = "out", .bytes = "one" }, .{ .bytes = "\ntwo" } } },
        .{ &.{ "line", "center" }, &.{ .{ .bytes = "centered " }, .{ .class = "small" } } },
        .{ &.{ "line", "right" }, &.{ .{ .bytes = "to the right " }, .{ .class = "small" } } },
        .{ &.{"line"}, &.{ .{ .bytes = "fits beside " }, .{ .class = "beside" } } },
    }) |case| {
        const p = ui.openParagraph(.{ .classes = classes(case[0]) }, .{});
        defer ui.closeParagraph(p);
        inline for (case[1]) |item| {
            const opened: ?zui.Tape.Node = if (item.class) |class| ui.open(.{ .classes = classes(&.{class}) }) else null;
            defer if (opened) |node| ui.close(node);
            if (item.inside) |class| ui.close(ui.open(.{ .classes = classes(&.{class}) }));
            if (item.bytes.len != 0) ui.write(item.bytes, .{});
        }
    }
}
