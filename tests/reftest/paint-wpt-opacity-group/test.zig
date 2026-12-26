//! Elements that an opacity fades with all they hold as one picture
//! (css-color-4 §3.3), and two whose parts lie beside each other.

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
        const card = ui.open(.{ .classes = classes(&.{"card"}) });
        defer ui.close(card);
        leaf(ui, &.{"part"});
        leaf(ui, &.{ "part", "after" });
    }
    {
        const card = ui.open(.{ .classes = classes(&.{ "card", "over" }) });
        defer ui.close(card);
        leaf(ui, &.{"part"});
    }
    leaf(ui, &.{ "card", "edge" });
    leaf(ui, &.{ "card", "cast" });
    {
        const card = ui.open(.{ .classes = classes(&.{ "card", "label" }) });
        defer ui.close(card);
        ui.write("Fade", .{});
    }
    {
        const card = ui.open(.{ .classes = classes(&.{ "card", "over" }) });
        defer ui.close(card);
        const inner = ui.open(.{ .classes = classes(&.{ "part", "inner" }) });
        defer ui.close(inner);
        leaf(ui, &.{ "part", "after" });
    }
    inline for (.{ "clip", "ring" }) |name| {
        const card = ui.open(.{ .classes = classes(&.{ "card", name }) });
        defer ui.close(card);
        leaf(ui, &.{"part"});
    }
    const card = ui.open(.{ .classes = classes(&.{ "card", "row" }) });
    defer ui.close(card);
    leaf(ui, &.{"half"});
    leaf(ui, &.{"half"});
}
