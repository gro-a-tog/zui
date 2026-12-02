//! The boxes CSS 2.2 section 17.2.1 makes around stray parts of a table,
//! from a sheet read at run time: cells with no row get a row, rows with no
//! group a group, a text and a box in a row a cell around both, and rows in
//! a block a table that shrinks to fit them, with no spacing.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn cell(ui: *zui.Ui, comptime width: []const u8) void {
    const element = ui.open(.{ .classes = classes(&.{"cell"}) });
    defer ui.close(element);
    ui.close(ui.open(.{ .classes = classes(&.{ "box", width }) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const table = ui.open(.{ .classes = classes(&.{"table"}) });
        defer ui.close(table);
        cell(ui, "w30");
        cell(ui, "w40");
        {
            const row = ui.open(.{ .classes = classes(&.{"row"}) });
            defer ui.close(row);
            ui.write("Text", .{});
            ui.close(ui.open(.{ .classes = classes(&.{"loose"}) }));
        }
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        cell(ui, "w60");
    }
    const block = ui.open(.{ .classes = classes(&.{"block"}) });
    defer ui.close(block);
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        cell(ui, "w30");
        cell(ui, "w60");
    }
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    cell(ui, "w40");
}
