//! `min-content`, `max-content` and `fit-content` sizes and limits in a
//! block, a narrower block, a flex row and a grid (css-sizing-3 §3.2), from
//! a sheet read at run time.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn wrap(ui: *zui.Ui, comptime size: []const u8) void {
    const row = ui.open(.{ .classes = classes(&.{ "wrap", size }) });
    defer ui.close(row);
    inline for (.{ "a", "b", "c" }) |name| ui.close(ui.open(.{ .classes = classes(&.{name}) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const block = ui.open(.{ .classes = classes(&.{"block"}) });
        defer ui.close(block);
        inline for (.{ "min", "max", "fit", "floor", "ceiling" }) |size| wrap(ui, size);
    }
    {
        const narrow = ui.open(.{ .classes = classes(&.{"narrow"}) });
        defer ui.close(narrow);
        wrap(ui, "fit");
    }
    inline for (.{ "flexrow", "grid" }) |name| {
        const parent = ui.open(.{ .classes = classes(&.{name}) });
        defer ui.close(parent);
        wrap(ui, "min");
        wrap(ui, "fit");
    }
}
