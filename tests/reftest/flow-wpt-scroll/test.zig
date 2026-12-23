//! Scroll containers that scroll down alone, each to its end: past a box
//! whose rows stand past it, with and without a box after it, and past a box
//! that clips its rows (css-overflow-3 section 2.2).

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
    inline for (.{ "short", "short", "cut" }, 0..) |name, i| {
        const scroller = ui.open(.{ .id = .index(i), .classes = classes(&.{"scroller"}), .scroll = .vertical });
        defer ui.close(scroller);
        {
            const box = ui.open(.{ .classes = classes(&.{name}) });
            defer ui.close(box);
            for (0..4) |_| ui.close(ui.open(.{ .classes = classes(&.{"row"}) }));
            ui.close(ui.open(.{ .classes = classes(&.{ "row", "far" }) }));
        }
        if (i > 0) ui.close(ui.open(.{ .classes = classes(&.{"after"}) }));
        ui.scrollTo(scroller, .{ .y = 1000 });
    }
}
