//! A background color under a see-through border takes the clip of a
//! bottom layer of `none`, from the longhand and the shorthand, and draws
//! under the border with no clip.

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
