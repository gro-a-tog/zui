//! The examples of css-variables-1 that a page can show, from a sheet read
//! at run time: a custom property that the cascade picks for each element
//! and that its descendants inherit, a `var()` that takes its fallback, a
//! cycle that makes its custom properties guaranteed-invalid, and a
//! `var()` that makes a value its property does not take, which unsets it.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn leaf(ui: *zui.Ui, box: zui.style.Box) void {
    ui.close(ui.open(box));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        leaf(ui, .{ .classes = classes(&.{"tile"}) });
        {
            const group = ui.open(.{ .classes = classes(&.{ "group", "row" }) });
            defer ui.close(group);
            leaf(ui, .{ .classes = classes(&.{"tile"}) });
        }
        const alert = ui.open(.{ .id = .named("alert"), .classes = classes(&.{"row"}) });
        defer ui.close(alert);
        leaf(ui, .{ .classes = classes(&.{"tile"}) });
        const group = ui.open(.{ .classes = classes(&.{"group"}) });
        defer ui.close(group);
        leaf(ui, .{ .classes = classes(&.{"tile"}) });
    }
    {
        const row = ui.open(.{ .classes = classes(&.{ "row", "component" }) });
        defer ui.close(row);
        leaf(ui, .{ .classes = classes(&.{ "tile", "header" }) });
        leaf(ui, .{ .classes = classes(&.{ "tile", "text" }) });
    }
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    leaf(ui, .{ .classes = classes(&.{"cycle"}) });
    leaf(ui, .{ .classes = classes(&.{"invalid"}) });
    leaf(ui, .{ .classes = classes(&.{"sized"}) });
}
