//! A background color under a border that shows the page through it, with
//! a bottom layer of `none` whose clip the color takes: the padding box,
//! the content box, the same from the shorthand, a gradient layer over a
//! layer of `none`, and no clip, which draws the color under the border.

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
    for ([_][]const zui.Tape.Class{
        classes(&.{ "card", "padding" }),
        classes(&.{ "card", "content" }),
        classes(&.{ "card", "short" }),
        classes(&.{ "card", "under" }),
        classes(&.{"card"}),
    }) |names| ui.close(ui.open(.{ .classes = names }));
}
