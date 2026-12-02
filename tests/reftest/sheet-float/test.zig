//! Floats and `clear` from a sheet read at run time: a float at each side,
//! a flow root that narrows between them, blocks that clear one side or
//! both, and a float that clears the float before it (CSS 2.2 sections
//! 9.5.1 and 9.5.2).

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
    inline for (.{ "left", "right", "beside", "past-right", "past-both", "small", "stacked", "last" }) |name| {
        ui.close(ui.open(.{ .classes = classes(&.{name}) }));
    }
}
