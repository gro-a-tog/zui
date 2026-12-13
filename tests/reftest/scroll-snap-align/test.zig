//! Three lists 200 high that must snap, each a dark head and six rows 80
//! high, which the sheet alone makes scroll containers. Each rests on a
//! snap position from its first layout: the first with a row's top at its
//! top, scrolled by the head's 70, the second with a row's middle at its
//! middle, scrolled by 10, and the third, whose head is 150 high, with a
//! row's bottom at its bottom, scrolled by 30.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// The classes of row `index`, which give it one of six colors.
fn rowClasses(comptime kind: []const u8, index: usize) []const zui.Tape.Class {
    return switch (index % 6) {
        inline 0...5 => |color| classes(&.{ kind, "c" ++ .{'0' + color} }),
        else => unreachable,
    };
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    inline for (.{ "start", "center", "end" }) |alignment| {
        const list = ui.open(.{ .id = .named(alignment), .classes = classes(&.{ "list", alignment }) });
        defer ui.close(list);
        ui.close(ui.open(.{ .classes = classes(&.{"head"}) }));
        for (0..6) |i| ui.close(ui.open(.{ .id = .index(i), .classes = rowClasses("row", i) }));
    }
}
