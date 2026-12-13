//! Three lists 200 high that must snap, each six rows 80 high and scrolled
//! by 100. The first has a padding of 30 at its top and rests with a row's
//! top 30 under it, at 130. The second's rows have a margin of 10 over
//! them, and it rests at 70. The third has a padding of a fifth of its
//! height at its bottom, and rests with a row's bottom 40 over it, at 80.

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
    inline for (.{ "padded", "margined", "share" }) |kind| {
        // The body scrolls it while it renders, which takes a container
        // that the body declares.
        const list = ui.open(.{ .id = .named(kind), .classes = classes(&.{ "list", kind }), .scroll = .vertical });
        defer ui.close(list);
        for (0..6) |i| ui.close(ui.open(.{ .id = .index(i), .classes = rowClasses("row", i) }));
        ui.scrollTo(list, .{ .y = 100 });
    }
}
