//! What the cells of a table hold with heights that are percents, and where
//! boxes out of flow stand between its rows and cells, as `test.html` says.

const zui = @import("zui");

const picture: zui.image.Source = .{ .bytes = @embedFile("picture.png") };

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// Opens an element of class `name`.
fn open(ui: *zui.Ui, comptime name: []const u8) zui.Ui.Node {
    return ui.open(.{ .classes = classes(&.{name}) });
}

pub fn declare(ui: *zui.Ui) void {
    const page = open(ui, "page");
    defer ui.close(page);
    {
        const table = open(ui, "table");
        defer ui.close(table);
        const row = open(ui, "row");
        defer ui.close(row);
        inline for (.{ "top", "middle", "bottom" }) |name| {
            const cell = open(ui, name);
            defer ui.close(cell);
            ui.close(open(ui, "block"));
        }
    }
    {
        const table = open(ui, "table");
        defer ui.close(table);
        const row = open(ui, "row");
        defer ui.close(row);
        inline for (.{ "top", "middle", "bottom" }) |name| {
            const text = ui.openParagraph(.{ .classes = classes(&.{ name, "line" }) }, .{});
            defer ui.closeParagraph(text);
            ui.close(open(ui, "inline"));
        }
    }
    {
        const table = open(ui, "free");
        defer ui.close(table);
        const row = open(ui, "row");
        defer ui.close(row);
        {
            const cell = open(ui, "top");
            defer ui.close(cell);
            _ = ui.image(picture, .{ .classes = classes(&.{"large"}) }, .{});
        }
        ui.close(open(ui, "high"));
    }
    const table = open(ui, "lone");
    defer ui.close(table);
    line(ui, &.{ "cell", "out" });
    ui.close(open(ui, "out"));
    line(ui, &.{"cell"});
}

/// A row of empty elements with the classes `names`.
fn line(ui: *zui.Ui, comptime names: []const []const u8) void {
    const row = open(ui, "row");
    defer ui.close(row);
    inline for (names) |name| ui.close(open(ui, name));
}
