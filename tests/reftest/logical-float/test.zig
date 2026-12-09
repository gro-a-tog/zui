//! `float` and `clear` take the inline sides of css-logical-1 from a sheet
//! read at run time, which name a side of the containing block: its left
//! where it reads left to right, and its right where it reads right to
//! left. A float that reads right to left itself, in a block that reads
//! left to right, floats to the left.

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
    inline for (.{ &.{"flow"}, &.{ "flow", "rtl" } }) |names| {
        const flow = ui.open(.{ .classes = classes(names) });
        defer ui.close(flow);
        ui.close(ui.open(.{ .classes = classes(&.{ "start", "tall" }) }));
        ui.close(ui.open(.{ .classes = classes(&.{"end"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"clear"}) }));
    }
    const flow = ui.open(.{ .classes = classes(&.{"flow"}) });
    defer ui.close(flow);
    ui.close(ui.open(.{ .classes = classes(&.{ "own", "rtl" }) }));
}
