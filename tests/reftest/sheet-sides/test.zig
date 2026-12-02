//! One side of a border and of the padding at a time, from a sheet read at
//! run time: each side's shorthand, each side's width alone, the logical
//! longhands of the padding, sides over the shorthand that set them all,
//! and a shorthand of a higher specificity over the sides of a later rule.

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
    inline for (.{ "top", "right", "bottom", "left", "mixed", "block", "ranked" }) |name| {
        const box = ui.open(.{ .classes = classes(&.{ "box", name }) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"inner"}) }));
    }
}
