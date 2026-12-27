//! Blocks with margins that collapse, a float, and boxes moved and pinned by
//! flow-relative insets, in each writing mode and both directions: every side
//! is the mode's (css-writing-modes-4 §6.4 and §7).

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
    inline for ([_][]const []const u8{ &.{}, &.{"rtl"} }) |direction| {
        inline for (.{ "htb", "vrl", "vlr", "srl", "slr" }) |mode| {
            const box = ui.open(.{ .classes = classes([_][]const u8{ "box", mode } ++ direction) });
            defer ui.close(box);
            inline for (.{ "float", "first", "second", "moved", "pinned" }) |name| ui.close(ui.open(.{ .classes = classes(&.{name}) }));
        }
    }
}
