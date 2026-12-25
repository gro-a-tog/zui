//! Floats whose shares of a width fill their block, whose edges are between
//! device pixels (CSS 2.2 §9.5.1).

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// An element with no child.
fn leaf(ui: *zui.Ui, comptime names: []const []const u8) void {
    ui.close(ui.open(.{ .classes = classes(names) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const row = ui.open(.{ .classes = classes(&.{ "row", "third" }) });
        defer ui.close(row);
        leaf(ui, &.{"half"});
        leaf(ui, &.{"half"});
    }
    {
        const row = ui.open(.{ .classes = classes(&.{ "row", "odd" }) });
        defer ui.close(row);
        for (0..4) |_| leaf(ui, &.{"quarter"});
    }
    {
        const row = ui.open(.{ .classes = classes(&.{ "row", "third" }) });
        defer ui.close(row);
        leaf(ui, &.{"half"});
        leaf(ui, &.{"right"});
    }
    {
        const row = ui.open(.{ .classes = classes(&.{ "row", "third" }) });
        defer ui.close(row);
        leaf(ui, &.{"half"});
        leaf(ui, &.{"rest"});
    }
    {
        const row = ui.open(.{ .classes = classes(&.{ "row", "odd", "shifted" }) });
        defer ui.close(row);
        for (0..4) |_| leaf(ui, &.{"quarter"});
    }
    {
        const row = ui.open(.{ .classes = classes(&.{ "row", "third" }) });
        defer ui.close(row);
        leaf(ui, &.{"half"});
        leaf(ui, &.{"half"});
        const text = ui.openParagraph(.{ .classes = classes(&.{"text"}) }, .{});
        defer ui.closeParagraph(text);
        ui.write("Under the two halves, which fill the block", .{});
    }
}
