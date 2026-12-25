//! A table that reads from right to left, with its borders apart and with
//! them collapsed, from a sheet read at run time.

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
        const table = open(ui, &.{ "table", "apart" });
        defer ui.close(table);
        {
            const row = open(ui, &.{"row"});
            defer ui.close(row);
            {
                const cell = open(ui, &.{"cell"});
                defer ui.close(cell);
                leaf(ui, &.{ "box", "w20" });
            }
            {
                const cell = open(ui, &.{"cell"});
                defer ui.close(cell);
                leaf(ui, &.{ "box", "w40" });
            }
            {
                const cell = open(ui, &.{"cell"});
                defer ui.close(cell);
                leaf(ui, &.{ "box", "w70" });
            }
        }
        {
            const row = open(ui, &.{"row"});
            defer ui.close(row);
            {
                const cell = open(ui, &.{"cell"});
                defer ui.close(cell);
                leaf(ui, &.{ "box", "w40" });
            }
            {
                const cell = open(ui, &.{"cell"});
                defer ui.close(cell);
                leaf(ui, &.{ "box", "w20" });
            }
        }
    }
    {
        const table = open(ui, &.{ "table", "joined" });
        defer ui.close(table);
        {
            const row = open(ui, &.{"row"});
            defer ui.close(row);
            {
                const cell = open(ui, &.{ "cell", "red" });
                defer ui.close(cell);
                leaf(ui, &.{ "box", "w20" });
            }
            {
                const cell = open(ui, &.{ "cell", "blue" });
                defer ui.close(cell);
                leaf(ui, &.{ "box", "w40" });
            }
            {
                const cell = open(ui, &.{ "cell", "red" });
                defer ui.close(cell);
                leaf(ui, &.{ "box", "w70" });
            }
        }
    }
}
