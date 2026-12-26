//! A button of `pointer-events: auto` inside a card of `none` is pressed: it
//! and the card take their hover and pressed looks, and the box under the card
//! neither.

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
    ui.close(ui.open(.{ .classes = classes(&.{"under"}), .clickable = true }));
    const card = ui.open(.{ .classes = classes(&.{"card"}), .clickable = true });
    defer ui.close(card);
    button(ui, classes(&.{ "button", "on" }), "Inside");
    button(ui, classes(&.{"button"}), "Beside");
}

fn button(ui: *zui.Ui, names: []const zui.Tape.Class, label: []const u8) void {
    const node = ui.open(.{ .classes = names, .clickable = true });
    defer ui.close(node);
    ui.write(label, .{});
}
