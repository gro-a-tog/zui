//! A box on each kind of path that `offset-path` names
//! (motion-1 §offset-path-property).

const std = @import("std");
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
    inline for (.{ "edge", "around", "inset", "oval", "polygon", "rect", "xywh", "shape", "own", "contain", "sides", "path" }) |name| {
        const box = ui.open(.{ .classes = comptime classes(if (std.mem.eql(u8, name, "around")) &.{ "block", "square" } else &.{"block"}) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{ "box", name }) }));
    }
}
