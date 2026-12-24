//! `zoom` from a sheet read at run time (css-viewport-1 §zoom-property): it
//! multiplies the lengths of an element and of everything inside it.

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
    inline for (.{
        .{ "whole", "bar" },       .{ "twice", "bar" }, .{ "percent", "bar" }, .{ "half", "bar" }, .{ "around", "inner" },
        .{ "share", "half-wide" }, .{ "none", "bar" },  .{ "shadow", "bar" },
    }) |names| {
        const tile = ui.open(.{ .classes = classes(&.{ "tile", names[0] }) });
        defer ui.close(tile);
        ui.close(ui.open(.{ .classes = classes(&.{names[1]}) }));
    }
    const static = ui.open(.{ .classes = classes(&.{"static"}) });
    defer ui.close(static);
    ui.close(ui.open(.{ .classes = classes(&.{"named"}) }));
}
