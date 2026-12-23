//! What `var()` makes of the odd values of css-variables-1 §3, a math
//! function in a media query, and the attributes that `attr()` reads as a
//! type, from a sheet read at run time.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    inline for (.{ "empty-fallback", "joined", "semicolon", "bang", "escaped", "inherit", "initial", "unset", "supports", "empty-value", "query", "narrow" }) |name| {
        const tile = ui.open(.{ .classes = classes(&.{ "tile", name }) });
        defer ui.close(tile);
    }
    const color: zui.Tape.Attribute.Name = .named("data-color");
    const width: zui.Tape.Attribute.Name = .named("data-width");
    ui.close(ui.open(.{ .classes = classes(&.{ "tile", "typed" }), .attributes = &.{.{ .name = color, .value = "#22c55e" }} }));
    ui.close(ui.open(.{ .classes = classes(&.{ "tile", "numbered" }), .attributes = &.{.{ .name = width, .value = "40" }} }));
    ui.close(ui.open(.{ .classes = classes(&.{ "tile", "mistyped" }), .attributes = &.{ .{ .name = width, .value = "wide" }, .{ .name = color, .value = "red" } } }));
}
