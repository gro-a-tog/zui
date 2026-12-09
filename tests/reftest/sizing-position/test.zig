//! A sticky header keeps calc(10% + 5px) of its scrollport above it, and an
//! absolutely positioned box with both insets takes its padding of 10% from
//! its containing block, not from the room the insets leave
//! (css-position-3 §3.4, CSS 2.2 §8.4).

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
        const list = ui.open(.{ .classes = classes(&.{"list"}) });
        defer ui.close(list);
        leaf(ui, "header");
        for (0..6) |_| leaf(ui, "row");
    }
    const block = ui.open(.{ .classes = classes(&.{"block"}) });
    defer ui.close(block);
    const out = ui.open(.{ .classes = classes(&.{"out"}) });
    defer ui.close(out);
    leaf(ui, "inside");
}
