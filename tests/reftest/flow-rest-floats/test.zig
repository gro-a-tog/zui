//! Floats beside boxes as wide as their content and in place of table cells, and a
//! sticky box in a box that hides its overflow, in a sheet read at run time
//! (CSS 2.2 §10.3.5, §9.7, css-position-3 §3.4).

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
        .{ .box = .{ "column", &.{
            .{ .box = .{ "flow", &.{
                .{ .box = .{ "float", &.{} } },
                .{ .box = .{ "wide", &.{
                    .{ .paragraph = .{ "", &.{
                        .{ .text = "Fourteen letters" },
                    } } },
                } } },
            } } },
            .{ .box = .{ "flow", &.{
                .{ .paragraph = .{ "wide", &.{
                    .{ .box = .{ "float", &.{} } },
                    .{ .text = "one\n" },
                    .{ .box = .{ "small", &.{} } },
                    .{ .text = "two more" },
                } } },
            } } },
            .{ .box = .{ "flow", &.{
                .{ .paragraph = .{ "wide indented", &.{
                    .{ .box = .{ "float", &.{} } },
                    .{ .text = "in" },
                } } },
            } } },
        } } },
        .{ .box = .{ "column", &.{
            .{ .box = .{ "table", &.{
                .{ .box = .{ "cell", &.{
                    .{ .paragraph = .{ "", &.{
                        .{ .text = "cell" },
                    } } },
                } } },
                .{ .box = .{ "cell left", &.{
                    .{ .paragraph = .{ "", &.{
                        .{ .text = "floats" },
                    } } },
                } } },
                .{ .box = .{ "cell", &.{
                    .{ .paragraph = .{ "", &.{
                        .{ .text = "last" },
                    } } },
                } } },
            } } },
            .{ .box = .{ "hides", &.{
                .{ .box = .{ "stuck", &.{} } },
                .{ .box = .{ "after", &.{} } },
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
