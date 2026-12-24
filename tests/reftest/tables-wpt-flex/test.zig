//! Tables as flex items, and one that a percent column widens, from a sheet
//! read at run time.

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
        const line = open(ui, &.{"line"});
        defer ui.close(line);
        {
            const table = open(ui, &.{"table"});
            defer ui.close(table);
            {
                const row = open(ui, &.{"row"});
                defer ui.close(row);
                {
                    const cell = open(ui, &.{"cell"});
                    defer ui.close(cell);
                    leaf(ui, &.{ "box", "w80" });
                }
                {
                    const cell = open(ui, &.{"cell"});
                    defer ui.close(cell);
                    leaf(ui, &.{ "box", "w30" });
                }
            }
        }
        leaf(ui, &.{ "box", "w30" });
    }
    {
        const stack = open(ui, &.{"stack"});
        defer ui.close(stack);
        {
            const table = open(ui, &.{ "table", "high" });
            defer ui.close(table);
            {
                const caption = open(ui, &.{"caption"});
                defer ui.close(caption);
                leaf(ui, &.{ "box", "w60" });
            }
            {
                const row = open(ui, &.{"row"});
                defer ui.close(row);
                {
                    const cell = open(ui, &.{"cell"});
                    defer ui.close(cell);
                    leaf(ui, &.{ "box", "w80" });
                }
                {
                    const cell = open(ui, &.{"cell"});
                    defer ui.close(cell);
                    leaf(ui, &.{ "box", "w30" });
                }
            }
        }
    }
    {
        const block = open(ui, &.{"block"});
        defer ui.close(block);
        {
            const table = open(ui, &.{"table"});
            defer ui.close(table);
            {
                const row = open(ui, &.{"row"});
                defer ui.close(row);
                {
                    const cell = open(ui, &.{ "cell", "half" });
                    defer ui.close(cell);
                    leaf(ui, &.{ "box", "w30" });
                }
                {
                    const cell = open(ui, &.{"cell"});
                    defer ui.close(cell);
                    leaf(ui, &.{ "box", "w60" });
                }
            }
        }
    }
}
