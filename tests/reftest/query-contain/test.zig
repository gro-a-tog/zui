//! Size containment: a box with inline-size containment is as wide as its
//! padding and border, one with size containment as tall too, and a query
//! container of inline-size type is contained the same way. The content of
//! each is laid out all the same, past its edges.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn box(ui: *zui.Ui, comptime kind: []const u8) void {
    const node = ui.open(.{ .classes = classes(&.{ "box", kind }) });
    defer ui.close(node);
    ui.close(ui.open(.{ .classes = classes(&.{"fill"}) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    box(ui, "inline");
    box(ui, "both");
    box(ui, "sized");
    box(ui, "container");
}
