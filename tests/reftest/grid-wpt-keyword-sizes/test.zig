//! `stretch` in lines of flex items, shares of a height that nothing makes
//! definite, and `fit-content` as a limit and as the size of a grid item
//! (css-sizing-3 section 3.2, css-sizing-4 section 6.1).

const zui = @import("zui");

const Box = struct { classes: []const []const u8, children: []const Box = &.{} };

const words: Box = .{ .classes = &.{"words"}, .children = &.{ .{ .classes = &.{"word"} }, .{ .classes = &.{ "word", "short" } } } };

const boxes = [_]Box{
    .{ .classes = &.{"columns"}, .children = &.{ .{ .classes = &.{"across"} }, .{ .classes = &.{"wide"} }, .{ .classes = &.{"across"} } } },
    .{ .classes = &.{"column"}, .children = &.{ .{ .classes = &.{ "low", "least" } }, .{ .classes = &.{ "high", "most" } }, .{ .classes = &.{"low"} } } },
    .{ .classes = &.{"around"}, .children = &.{ .{ .classes = &.{"none"}, .children = &.{words} }, .{ .classes = &.{"large"}, .children = &.{words} }, .{ .classes = &.{"half"}, .children = &.{words} } } },
    .{ .classes = &.{"grid"}, .children = &.{ .{ .classes = &.{"fitted"}, .children = &.{words} }, .{ .classes = &.{"beside"} } } },
};

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn declareBox(ui: *zui.Ui, comptime box: Box) void {
    const node = ui.open(.{ .classes = classes(box.classes) });
    defer ui.close(node);
    inline for (box.children) |child| declareBox(ui, child);
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    inline for (boxes) |box| declareBox(ui, box);
}
