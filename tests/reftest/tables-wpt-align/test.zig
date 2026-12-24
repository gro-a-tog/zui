//! Lines of cells where `vertical-align` puts them, in tables that take their
//! spacing and their border model from around them, from a sheet read at run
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

fn text(ui: *zui.Ui, comptime names: []const []const u8, comptime words: []const u8) void {
    const paragraph = ui.openParagraph(.{ .classes = classes(names) }, .{});
    defer ui.closeParagraph(paragraph);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = open(ui, &.{"page"});
    defer ui.close(page);
    {
        const around = open(ui, &.{"around"});
        defer ui.close(around);
        {
            const table = open(ui, &.{"table"});
            defer ui.close(table);
            {
                const row = open(ui, &.{"row"});
                defer ui.close(row);
                text(ui, &.{ "cell", "tall", "top" }, "Top");
                text(ui, &.{ "cell", "middle" }, "Mid");
                text(ui, &.{ "cell", "bottom" }, "Low");
                text(ui, &.{ "cell", "tall", "middle" }, "Half");
            }
        }
    }
    {
        const joined = open(ui, &.{"joined"});
        defer ui.close(joined);
        {
            const table = open(ui, &.{"table"});
            defer ui.close(table);
            {
                const row = open(ui, &.{"row"});
                defer ui.close(row);
                text(ui, &.{ "cell", "top" }, "Top");
                text(ui, &.{ "cell", "baseline", "large" }, "Big");
                text(ui, &.{ "cell", "baseline" }, "Base");
                text(ui, &.{ "cell", "tall", "bottom" }, "Low");
            }
        }
    }
}
