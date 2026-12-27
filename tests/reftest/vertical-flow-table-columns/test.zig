//! A table with collapsed borders and a caption, and blocks that break over two
//! columns with a rule between them, in each writing mode (CSS 2.2 §17 and
//! css-multicol-1 §2, which name their sides by the flow).

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn leaf(ui: *zui.Ui, comptime names: []const []const u8) void {
    ui.close(ui.open(.{ .classes = classes(names) }));
}

fn cell(ui: *zui.Ui, comptime names: []const []const u8, comptime ink: []const []const u8) void {
    const td = ui.open(.{ .classes = classes(names) });
    defer ui.close(td);
    leaf(ui, ink);
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    inline for (.{ "htb", "vrl", "vlr", "srl", "slr" }) |mode| {
        const table = ui.open(.{ .classes = classes(&.{ "table", mode }) });
        defer ui.close(table);
        leaf(ui, &.{"caption"});
        {
            const row = ui.open(.{ .classes = classes(&.{"row"}) });
            defer ui.close(row);
            cell(ui, &.{"td"}, &.{"ink"});
            cell(ui, &.{ "td", "two" }, &.{ "ink", "tall" });
        }
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        cell(ui, &.{"td"}, &.{ "ink", "tall" });
        cell(ui, &.{"td"}, &.{"ink"});
    }
    inline for (.{ "htb", "vrl", "vlr", "srl", "slr" }) |mode| {
        const columns = ui.open(.{ .classes = classes(&.{ "columns", mode }) });
        defer ui.close(columns);
        inline for (0..5) |i| leaf(ui, if (i % 2 == 0) &.{"block"} else &.{ "block", "b" });
    }
}
