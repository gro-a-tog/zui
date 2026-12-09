//! A row group that collapses takes its rows and their spacing out of the
//! table, and a column that collapses takes its width out, while the other
//! columns keep the widths the collapsed cells asked for (CSS 2.2
//! §17.5.5).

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

fn row(ui: *zui.Ui, comptime row_classes: []const []const u8, comptime widths: []const []const u8) void {
    const element = ui.open(.{ .classes = classes(row_classes) });
    defer ui.close(element);
    inline for (widths) |width| cell(ui, width);
}

fn groups(ui: *zui.Ui) void {
    const table = ui.open(.{ .classes = classes(&.{"table"}) });
    defer ui.close(table);
    {
        const group = ui.open(.{ .classes = classes(&.{"group"}) });
        defer ui.close(group);
        row(ui, &.{"row"}, &.{ "narrow", "narrow" });
    }
    {
        const group = ui.open(.{ .classes = classes(&.{ "group", "collapse" }) });
        defer ui.close(group);
        row(ui, &.{"row"}, &.{ "wide", "narrow" });
        row(ui, &.{"row"}, &.{ "narrow", "narrow" });
    }
    const group = ui.open(.{ .classes = classes(&.{"group"}) });
    defer ui.close(group);
    row(ui, &.{"row"}, &.{ "narrow", "wide" });
}

fn columns(ui: *zui.Ui) void {
    const table = ui.open(.{ .classes = classes(&.{"table"}) });
    defer ui.close(table);
    ui.close(ui.open(.{ .classes = classes(&.{"column"}) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "column", "collapse" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{"column"}) }));
    row(ui, &.{"row"}, &.{ "narrow", "wide", "narrow" });
    row(ui, &.{"row"}, &.{ "wide", "narrow", "narrow" });
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    groups(ui);
    columns(ui);
}
