//! Pictures that a sheet read at run time puts in content: the marker of a list
//! item, by `list-style-image` and by `content`, before and after a text, and in
//! the place of an element (css-lists-3 §2, css-content-3 §2).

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
        .{ .box = .{ "ul image", &.{
            .{ .paragraph = .{ "li", &.{
                .{ .text = "outside" },
            } } },
            .{ .paragraph = .{ "li large", &.{
                .{ .text = "large" },
            } } },
        } } },
        .{ .box = .{ "ul image inside", &.{
            .{ .paragraph = .{ "li", &.{
                .{ .text = "inside" },
            } } },
            .{ .paragraph = .{ "li large", &.{
                .{ .text = "large" },
            } } },
        } } },
        .{ .box = .{ "ul marked", &.{
            .{ .paragraph = .{ "li", &.{
                .{ .text = "outside" },
            } } },
            .{ .paragraph = .{ "li large", &.{
                .{ .text = "large" },
            } } },
        } } },
        .{ .box = .{ "lines", &.{
            .{ .paragraph = .{ "line", &.{
                .{ .text = "one" },
            } } },
            .{ .paragraph = .{ "line large", &.{
                .{ .text = "two" },
            } } },
        } } },
        .{ .box = .{ "swap", &.{
            .{ .paragraph = .{ "", &.{
                .{ .text = "This goes." },
            } } },
        } } },
        .{ .box = .{ "swap sized", &.{
            .{ .paragraph = .{ "", &.{
                .{ .text = "And this." },
            } } },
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
