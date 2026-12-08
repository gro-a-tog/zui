//! A table row that is hidden keeps its place and paints nothing. One that
//! collapses goes, and the rows after it move up, while the columns keep
//! the widths its cells asked for (css-tables-3 §8).

const zui = @import("zui");

pub const known_difference = "zui treats visibility: collapse as hidden, so the collapsed row keeps its height and the third row of the second table stands where WebKit's second row does, as .audit/probes/element-state/README.md says.";

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn row(ui: *zui.Ui, comptime row_classes: []const []const u8, comptime widths: []const []const u8) void {
    const element = ui.open(.{ .classes = classes(row_classes) });
    defer ui.close(element);
    inline for (widths) |width| {
        const cell = ui.open(.{ .classes = classes(&.{"cell"}) });
        defer ui.close(cell);
        ui.close(ui.open(.{ .classes = classes(&.{ "box", width }) }));
    }
}

fn table(ui: *zui.Ui, comptime middle: []const u8) void {
    const element = ui.open(.{ .classes = classes(&.{"table"}) });
    defer ui.close(element);
    row(ui, &.{"row"}, &.{ "narrow", "narrow" });
    row(ui, &.{ "row", middle }, &.{ "wide", "narrow" });
    row(ui, &.{"row"}, &.{ "narrow", "narrow" });
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    table(ui, "hidden");
    table(ui, "collapse");
}
