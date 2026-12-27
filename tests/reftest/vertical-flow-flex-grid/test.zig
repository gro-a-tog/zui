//! A flex container whose rows run along the lines of its writing mode, and a
//! grid whose columns stand along them, in each mode: gaps, shares, wrapping
//! and alignment follow the flow (css-flexbox-1 §3 and css-grid-2 §3).

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn container(ui: *zui.Ui, comptime kind: []const u8, comptime children: []const []const []const u8) void {
    inline for (.{ "htb", "vrl", "vlr", "srl", "slr" }) |mode| {
        const box = ui.open(.{ .classes = classes(&.{ kind, mode }) });
        defer ui.close(box);
        inline for (children) |names| ui.close(ui.open(.{ .classes = classes(names) }));
    }
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    container(ui, "flex", &.{ &.{"item"}, &.{ "item", "wide" }, &.{ "item", "last" } });
    container(ui, "grid", &.{ &.{"cell"}, &.{ "cell", "span" }, &.{"cell"}, &.{ "cell", "end" } });
}
