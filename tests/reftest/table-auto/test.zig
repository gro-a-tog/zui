//! Automatic table layout from a sheet read at run time (CSS 2.2 section
//! 17.5.2.2): a table as wide as its columns at their largest, one wider
//! that gives the rest to its columns by their largest widths, and one
//! narrower whose columns share the room by them too, so that the long
//! cell wraps. Text stands only in the first column, since WebKit draws
//! text at the fraction of a pixel where a column starts and zui at the
//! pixel.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// A row of a text and boxes of the widths the classes after it name.
fn row(ui: *zui.Ui, text: []const u8, comptime boxes: []const []const u8) void {
    const element = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(element);
    {
        const cell = ui.open(.{ .classes = classes(&.{"cell"}) });
        defer ui.close(cell);
        ui.write(text, .{ .wrap = .words });
    }
    inline for (boxes) |width| {
        const cell = ui.open(.{ .classes = classes(&.{"cell"}) });
        defer ui.close(cell);
        ui.close(ui.open(.{ .classes = classes(&.{ "box", width }) }));
    }
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    inline for (.{ &.{"table"}, &.{ "table", "wide" } }) |names| {
        const table = ui.open(.{ .classes = classes(names) });
        defer ui.close(table);
        row(ui, "Name", &.{ "w40", "w20" });
        row(ui, "Interface", &.{ "w25", "w30" });
    }
    const table = ui.open(.{ .classes = classes(&.{ "table", "narrow" }) });
    defer ui.close(table);
    row(ui, "A cell with a sentence long enough to wrap", &.{"w60"});
}
