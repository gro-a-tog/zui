//! Captions from a sheet read at run time (CSS 2.2 section 17.4): one
//! above the table box and one below it, as `caption-side` says, each as
//! wide as the table box, outside the table's border and background. The
//! second table sets the side on itself, which its caption takes.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn caption(ui: *zui.Ui, comptime names: []const []const u8, text: []const u8) void {
    const element = ui.open(.{ .classes = classes(names) });
    defer ui.close(element);
    ui.write(text, .{});
}

fn row(ui: *zui.Ui, count: usize) void {
    const element = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(element);
    for (0..count) |index| {
        const cell = ui.open(.{ .id = .index(index), .classes = classes(&.{"cell"}) });
        defer ui.close(cell);
        ui.close(ui.open(.{ .classes = classes(&.{"box"}) }));
    }
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const table = ui.open(.{ .classes = classes(&.{"table"}) });
        defer ui.close(table);
        caption(ui, &.{"caption"}, "Above");
        caption(ui, &.{ "caption", "below" }, "Below");
        row(ui, 3);
        row(ui, 3);
    }
    const table = ui.open(.{ .classes = classes(&.{ "table", "below" }) });
    defer ui.close(table);
    caption(ui, &.{"caption"}, "Under");
    row(ui, 2);
}
