//! Percent heights of floats and of inline blocks in boxes that have a height
//! only from layout (CSS 2.2 §10.5, css-flexbox-1 §9.8, css-grid-2 §6.2,
//! css-position-3 §4.1).

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn leaf(ui: *zui.Ui, comptime class: []const u8) void {
    ui.close(ui.open(.{ .classes = classes(&.{class}) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    inline for (.{ &.{"row"}, &.{"column"}, &.{"grid"}, &.{"around"}, &.{ "row", "content" } }) |names| {
        const container = ui.open(.{ .classes = classes(names) });
        defer ui.close(container);
        {
            const lines = ui.openParagraph(.{ .classes = classes(&.{"lines"}) }, .{});
            defer ui.closeParagraph(lines);
            inline for (.{ "side", "bar", "short" }) |name| leaf(ui, name);
        }
        const box = ui.open(.{ .classes = classes(&.{"box"}) });
        defer ui.close(box);
        leaf(ui, "side");
        const half = ui.open(.{ .classes = classes(&.{"half"}) });
        leaf(ui, "side");
        ui.close(half);
        if (names.len == 2) leaf(ui, "tall");
    }
}
