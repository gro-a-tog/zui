//! The flow-relative insets of css-logical-1 from a sheet read at run time,
//! on a box placed absolutely: its inline start is the left where the box
//! reads left to right, and the right where it reads right to left.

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
        .{ &.{"frame"}, &.{"placed"} },
        .{ &.{ "frame", "rtl" }, &.{"placed"} },
        .{ &.{"frame"}, &.{ "placed", "rtl" } },
        .{ &.{"frame"}, &.{"both"} },
        .{ &.{ "frame", "rtl" }, &.{"both"} },
    }) |pair| {
        const frame = ui.open(.{ .classes = classes(pair[0]) });
        defer ui.close(frame);
        ui.close(ui.open(.{ .classes = classes(pair[1]) }));
    }
}
