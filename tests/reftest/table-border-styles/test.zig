//! Collapsed borders in each style from a sheet read at run time (CSS 2.2
//! sections 17.6.2.1 and 17.6.3); inset and outset draw as ridge and groove.
//! A wide double border goes on the last cell only, since zui paints the
//! collapsed borders before its content and WebKit over it. The dashed
//! table's dashes end on whole pixels, since WebKit does not antialias them.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// A collapsing table of `rows` by `columns` cells, of the class `kind`,
/// whose cell at `wide` has the class `wide` too.
fn table(ui: *zui.Ui, comptime kind: []const u8, rows: usize, columns: usize, wide: ?[2]usize) void {
    const element = ui.open(.{ .classes = classes(&.{ "table", kind }) });
    defer ui.close(element);
    for (0..rows) |r| {
        const row = ui.open(.{ .id = .index(r), .classes = classes(&.{"row"}) });
        defer ui.close(row);
        for (0..columns) |c| {
            const is_wide = if (wide) |at| at[0] == r and at[1] == c else false;
            const cell = ui.open(.{ .id = .index(c), .classes = if (is_wide) classes(&.{ "cell", "wide" }) else classes(&.{"cell"}) });
            defer ui.close(cell);
            ui.close(ui.open(.{ .classes = classes(&.{"box"}) }));
        }
    }
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const line = ui.open(.{ .classes = classes(&.{"line"}) });
        defer ui.close(line);
        inline for (.{ "dashed", "dotted", "double", "groove" }) |kind| table(ui, kind, 2, 2, null);
    }
    const line = ui.open(.{ .classes = classes(&.{"line"}) });
    defer ui.close(line);
    inline for (.{ "ridge", "inset", "outset" }) |kind| table(ui, kind, 2, 2, null);
    table(ui, "mixed", 3, 3, .{ 2, 2 });
}
