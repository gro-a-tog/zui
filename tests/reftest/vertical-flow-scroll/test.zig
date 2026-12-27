//! Scroll containers of each writing mode and both directions, whose content is
//! larger than they are both ways: each shows the start of its first block and
//! of its lines first (css-overflow-3 §2.2 and css-writing-modes-4 §7.1).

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
            const port = ui.open(.{ .classes = classes([_][]const u8{ "port", mode } ++ direction) });
            defer ui.close(port);
            inline for (0..4) |i| ui.close(ui.open(.{ .classes = if (i % 2 == 0) classes(&.{"strip"}) else classes(&.{ "strip", "odd" }) }));
        }
    }
}
