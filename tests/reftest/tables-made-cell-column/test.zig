//! Columns under the cells and the rows that CSS makes, from a sheet read at run
//! time.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn open(ui: *zui.Ui, comptime names: []const []const u8) zui.Ui.Node {
    return ui.open(.{ .classes = classes(names) });
}

fn leaf(ui: *zui.Ui, comptime names: []const []const u8) void {
    ui.close(open(ui, names));
}

pub fn declare(ui: *zui.Ui) void {
    const page = open(ui, &.{"page"});
    defer ui.close(page);
    {
        const table = open(ui, &.{"table"});
        defer ui.close(table);
        leaf(ui, &.{ "column", "striped" });
        leaf(ui, &.{"bare"});
    }
    {
        const table = open(ui, &.{"table"});
        defer ui.close(table);
        leaf(ui, &.{"group"});
        ui.write("Alone", .{});
    }
    {
        const table = open(ui, &.{"table"});
        defer ui.close(table);
        {
            const group = open(ui, &.{"group"});
            defer ui.close(group);
            leaf(ui, &.{"column"});
            leaf(ui, &.{ "column", "striped" });
        }
        leaf(ui, &.{"bare"});
        {
            const row = open(ui, &.{"row"});
            defer ui.close(row);
            {
                const cell = open(ui, &.{"cell"});
                defer ui.close(cell);
                leaf(ui, &.{"box"});
            }
            {
                const cell = open(ui, &.{"cell"});
                defer ui.close(cell);
                leaf(ui, &.{"box"});
            }
        }
        leaf(ui, &.{"box"});
    }
    {
        const joined = open(ui, &.{"joined"});
        defer ui.close(joined);
        leaf(ui, &.{"group"});
        leaf(ui, &.{ "column", "striped" });
        {
            const row = open(ui, &.{"row"});
            defer ui.close(row);
            {
                const lined = open(ui, &.{"lined"});
                defer ui.close(lined);
                leaf(ui, &.{"box"});
            }
            {
                const lined = open(ui, &.{"lined"});
                defer ui.close(lined);
                leaf(ui, &.{"box"});
            }
        }
        leaf(ui, &.{"bare"});
    }
    {
        const table = open(ui, &.{"table"});
        defer ui.close(table);
        leaf(ui, &.{ "column", "striped" });
        {
            const rows = open(ui, &.{"rows"});
            defer ui.close(rows);
            leaf(ui, &.{"bare"});
            {
                const row = open(ui, &.{"row"});
                defer ui.close(row);
                {
                    const cell = open(ui, &.{"cell"});
                    defer ui.close(cell);
                    leaf(ui, &.{"box"});
                }
            }
        }
        leaf(ui, &.{"box"});
    }
}
