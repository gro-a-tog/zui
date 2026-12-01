//! What an element declares in Zig against the rules of a sheet read at run
//! time. Its own fields are its style attribute: they win over every normal
//! rule, whatever its specificity or layer, lose to an important rule, and
//! leave each field the element did not set to the rules.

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
    {
        const strip = ui.open(.{ .classes = classes(&.{"strip"}) });
        defer ui.close(strip);
        ui.close(ui.open(.{ .id = .named("a"), .classes = classes(&.{"chip"}), .background = .rgb(0x3b82f6) }));
        ui.close(ui.open(.{ .classes = classes(&.{"chip"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{ "chip", "loud" }), .background = .rgb(0x3b82f6), .radius = .all(25) }));
    }
    const strip = ui.open(.{ .classes = classes(&.{ "strip", "tight" }), .gap = 30 });
    defer ui.close(strip);
    ui.close(ui.open(.{ .classes = classes(&.{ "chip", "wide" }), .height = .{ .fixed = 70 } }));
    ui.close(ui.open(.{ .classes = classes(&.{"chip"}), .width = .{ .fixed = 40 } }));
}
