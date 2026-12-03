//! Three tags that a sheet read at run time gives a `::before` mark, of
//! which `display: none` hides the second's and `content: none` the
//! third's.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn tag(ui: *zui.Ui, names: []const zui.Tape.Class, label: []const u8) void {
    const node = ui.open(.{ .classes = names });
    defer ui.close(node);
    ui.write(label, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    tag(ui, classes(&.{"tag"}), "marked");
    tag(ui, classes(&.{ "tag", "plain" }), "plain");
    tag(ui, classes(&.{ "tag", "off" }), "off");
}
