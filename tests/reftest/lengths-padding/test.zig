//! Percentages of padding and of margins, from a sheet read at run time:
//! a box that fits its content with padding in percent around it, a block
//! with padding and margins in percent and one in a `calc()`, and flex
//! items whose padding is a share of the row's width, one of them with a
//! `content_box` width that its padding adds to (CSS 2.2 §8.3 and §8.4).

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

fn around(ui: *zui.Ui, comptime name: []const u8) void {
    const parent = ui.open(.{ .classes = classes(&.{name}) });
    defer ui.close(parent);
    leaf(ui, "dot");
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    around(ui, "pad");
    {
        const block = ui.open(.{ .classes = classes(&.{"block"}) });
        defer ui.close(block);
        around(ui, "inner");
        leaf(ui, "after");
    }
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    around(ui, "cell");
    leaf(ui, "fixed");
}
