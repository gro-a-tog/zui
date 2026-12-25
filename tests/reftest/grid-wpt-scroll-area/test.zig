//! Scroll containers that scroll both ways, each to its end: past the margins
//! of a child in flow, to where a transform draws a child, and nowhere for a
//! child out of flow that covers the container or one above it
//! (css-overflow-3 section 2.2).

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
    inline for (.{ "block", "float", "flex", "grid", "moved", "turned", "cover", "away" }, 0..) |name, i| {
        const scroller = ui.open(.{ .id = .index(i), .classes = classes(&.{ "scroller", name }), .scroll = .both });
        defer ui.close(scroller);
        ui.close(ui.open(.{ .classes = classes(&.{"box"}) }));
        ui.scrollTo(scroller, .{ .x = 1000, .y = 1000 });
    }
}
