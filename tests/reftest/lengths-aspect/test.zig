//! `aspect-ratio` from each side, from a sheet read at run time: a height
//! from a fixed width, a width from a fixed height, the ratio of the
//! content box with `auto` and under `content-box`, and of the border box
//! without, and a block whose width is `auto` taking its width from its
//! height, beside one taking its height from a width in percent
//! (css-sizing-4 §5).

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn leaf(ui: *zui.Ui, comptime name: []const u8) void {
    ui.close(ui.open(.{ .classes = classes(&.{name}) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        inline for (.{ "w", "h", "auto", "border", "content" }) |name| leaf(ui, name);
    }
    const block = ui.open(.{ .classes = classes(&.{"block"}) });
    defer ui.close(block);
    leaf(ui, "from-height");
    leaf(ui, "from-width");
}
