//! Lists that must snap, which the sheet alone makes scroll containers,
//! each resting on a snap position from its first layout: a row's start,
//! center and end.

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
