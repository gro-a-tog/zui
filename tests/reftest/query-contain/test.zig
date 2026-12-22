//! Size containment: a box with inline-size or size containment, or a query
//! container of inline-size type, is sized as if empty, while its content
//! still lays out past its edges.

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
