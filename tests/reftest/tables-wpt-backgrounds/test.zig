//! Backgrounds of the parts of a table, and the shadow of a cell whose borders
//! collapse, from a sheet read at run time.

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
        {
            const columns = open(ui, &.{"columns"});
            defer ui.close(columns);
            leaf(ui, &.{"column"});
            leaf(ui, &.{ "column", "striped" });
            leaf(ui, &.{"column"});
        }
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
            {
                const cell = open(ui, &.{"cell"});
                defer ui.close(cell);
                leaf(ui, &.{"box"});
            }
        }
        {
            const group = open(ui, &.{"group"});
            defer ui.close(group);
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
                {
                    const cell = open(ui, &.{"cell"});
                    defer ui.close(cell);
                    leaf(ui, &.{"box"});
                }
            }
            {
                const shaded = open(ui, &.{"shaded"});
                defer ui.close(shaded);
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
                {
                    const cell = open(ui, &.{"cell"});
                    defer ui.close(cell);
                    leaf(ui, &.{"box"});
                }
            }
        }
    }
    {
        const joined = open(ui, &.{"joined"});
        defer ui.close(joined);
        {
            const row = open(ui, &.{"row"});
            defer ui.close(row);
            {
                const cell = open(ui, &.{"cell"});
                defer ui.close(cell);
                leaf(ui, &.{"box"});
            }
            {
                const raised = open(ui, &.{"raised"});
                defer ui.close(raised);
                leaf(ui, &.{"box"});
            }
            {
                const cell = open(ui, &.{"cell"});
                defer ui.close(cell);
                leaf(ui, &.{"box"});
            }
        }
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
            {
                const cell = open(ui, &.{"cell"});
                defer ui.close(cell);
                leaf(ui, &.{"box"});
            }
        }
    }
}
