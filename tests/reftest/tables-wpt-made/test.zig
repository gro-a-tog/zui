//! The tables, rows and cells that CSS makes where a table lacks them, from a
//! sheet read at run time.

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
        const block = open(ui, &.{"block"});
        defer ui.close(block);
        leaf(ui, &.{"plain"});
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
        leaf(ui, &.{"plain"});
        {
            const row = open(ui, &.{"row"});
            defer ui.close(row);
            {
                const cell = open(ui, &.{"cell"});
                defer ui.close(cell);
                leaf(ui, &.{"box"});
            }
            leaf(ui, &.{"loose"});
            leaf(ui, &.{"loose"});
        }
    }
    {
        const table = open(ui, &.{"table"});
        defer ui.close(table);
        {
            const row = open(ui, &.{"row"});
            defer ui.close(row);
            {
                const cell = open(ui, &.{"cell"});
                defer ui.close(cell);
                {
                    const group = open(ui, &.{"group"});
                    defer ui.close(group);
                    {
                        const inner_row = open(ui, &.{"row"});
                        defer ui.close(inner_row);
                        {
                            const inner_cell = open(ui, &.{"cell"});
                            defer ui.close(inner_cell);
                            leaf(ui, &.{"box"});
                        }
                        {
                            const inner_cell = open(ui, &.{"cell"});
                            defer ui.close(inner_cell);
                            leaf(ui, &.{"box"});
                        }
                    }
                }
            }
            {
                const cell = open(ui, &.{"cell"});
                defer ui.close(cell);
                leaf(ui, &.{"box"});
            }
        }
        leaf(ui, &.{"loose"});
    }
}
