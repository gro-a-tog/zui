//! `justify-items` of a block container (css-align-3 §6.1).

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

/// A box of the classes `names` around a dot.
fn held(ui: *zui.Ui, comptime names: []const []const u8) void {
    const box = ui.open(.{ .classes = classes(names) });
    defer ui.close(box);
    leaf(ui, "dot");
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    inline for (.{ &.{"center"}, &.{"end"}, &.{"left"}, &.{"safe"}, &.{ "start", "mirrored" }, &.{ "center", "mirrored" } }) |names| {
        const container = ui.open(.{ .classes = classes(names) });
        defer ui.close(container);
        held(ui, &.{"fit"});
        {
            const lines = ui.openParagraph(.{ .classes = classes(&.{"lines"}) }, .{});
            defer ui.closeParagraph(lines);
            leaf(ui, "bar");
            leaf(ui, "bar");
        }
        leaf(ui, "half");
        held(ui, &.{ "pushed", "fit" });
        held(ui, &.{ "own", "fit" });
        const through = ui.open(.{ .classes = classes(&.{"through"}) });
        held(ui, &.{"fit"});
        ui.close(through);
        held(ui, &.{"cell"});
        leaf(ui, "wide");
    }
}
