//! `justify-items` of a block whose blocks stand among its text (css-align-3
//! §6.1).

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
    inline for (.{ &.{"center"}, &.{"end"}, &.{"left"}, &.{"safe"}, &.{"mirrored"}, &.{ "center", "mirrored" } }) |names| {
        const container = ui.openParagraph(.{ .classes = classes(names) }, .{});
        defer ui.closeParagraph(container);
        leaf(ui, "bar");
        held(ui, &.{"fit"});
        leaf(ui, "half");
        leaf(ui, "bar");
        leaf(ui, "bar");
        held(ui, &.{ "pushed", "fit" });
        held(ui, &.{ "own", "fit" });
        leaf(ui, "wide");
        leaf(ui, "bar");
    }
}
