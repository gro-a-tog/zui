//! A marker of a generated box, a first word beside a float, and `inherit` in
//! `content` and `counter-increment`, in a sheet read at run time (css-lists-3 §3,
//! css-cascade-5 §7.2).

const std = @import("std");
const zui = @import("zui");

/// What the page declares: a text, or a box or a paragraph of some classes
/// with what it holds.
const Item = union(enum) {
    text: []const u8,
    box: struct { []const u8, []const Item },
    paragraph: struct { []const u8, []const Item },
};

const items: []const Item = &.{
    .{ .box = .{ "page", &.{
        .{ .box = .{ "block", &.{
            .{ .paragraph = .{ "nested", &.{
                .{ .text = "one" },
            } } },
            .{ .paragraph = .{ "nested", &.{
                .{ .text = "two" },
            } } },
        } } },
        .{ .box = .{ "block narrow", &.{
            .{ .box = .{ "float", &.{} } },
            .{ .paragraph = .{ "li", &.{
                .{ .text = "Unbreakable" },
            } } },
        } } },
        .{ .box = .{ "count", &.{
            .{ .paragraph = .{ "step", &.{
                .{ .text = "six" },
            } } },
            .{ .paragraph = .{ "step", &.{
                .{ .text = "nine" },
            } } },
        } } },
        .{ .paragraph = .{ "says", &.{
            .{ .text = ", it says" },
        } } },
    } } },
};

fn classes(comptime names: []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: []const zui.Tape.Class = &.{};
        var words = std.mem.tokenizeScalar(u8, names, ' ');
        while (words.next()) |word| atoms = atoms ++ .{zui.Tape.Class.fromName(word)};
        break :list atoms;
    };
}

fn write(ui: *zui.Ui, comptime held: []const Item) void {
    inline for (held) |item| switch (item) {
        .text => |bytes| ui.write(bytes, .{}),
        .box => |box| {
            const opened = ui.open(.{ .classes = classes(box[0]) });
            defer ui.close(opened);
            write(ui, box[1]);
        },
        .paragraph => |paragraph| {
            const opened = ui.openParagraph(.{ .classes = classes(paragraph[0]) }, .{});
            defer ui.closeParagraph(opened);
            write(ui, paragraph[1]);
        },
    };
}

pub fn declare(ui: *zui.Ui) void {
    write(ui, items);
}
