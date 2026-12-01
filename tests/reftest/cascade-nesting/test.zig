//! Nested rules of a sheet read at run time against flat ones: an `&`,
//! written or implied by a selector that holds none, counts as the
//! specificity of the rule around it, so a nested rule beats a flat rule
//! of fewer classes, and a flat rule of the same specificity that comes
//! later beats it.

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
    const page = ui.open(.{ .id = .named("n"), .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const card = ui.open(.{ .classes = classes(&.{"card"}) });
        defer ui.close(card);
        ui.close(ui.open(.{ .classes = classes(&.{"dot"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{ "dot", "big" }) }));
    }
    {
        const card = ui.open(.{ .classes = classes(&.{ "card", "warn" }) });
        defer ui.close(card);
        ui.close(ui.open(.{ .classes = classes(&.{"dot"}) }));
    }
    ui.close(ui.open(.{ .classes = classes(&.{"card"}) }));
}
