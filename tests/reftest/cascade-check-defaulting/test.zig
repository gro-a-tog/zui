//! The examples of css-cascade-5 on defaulting and layers that a page can
//! show, from a sheet read at run time: `all` that rolls every property
//! back to zui's defaults, a shorthand that gives the longhands it omits
//! their initial values, `inherit` of a border, and tiles whose colors
//! named, nested and anonymous layers decide.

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

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        leaf(ui, &.{"box"});
        leaf(ui, &.{ "box", "widget", "fill" });
        leaf(ui, &.{"reset"});
        const parent = ui.open(.{ .classes = classes(&.{"parent"}) });
        defer ui.close(parent);
        leaf(ui, &.{"child"});
    }
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    inline for (.{ "l1", "l2", "l3", "l4", "l5" }) |name| leaf(ui, &.{ "tile", name });
}
