//! A strip of six cards 90 wide that must snap sideways, scrolled by 130,
//! which rests on the second card at 90, over three lists of rows 240
//! high. The first list snaps along the other axis and stays at the 110 it
//! was scrolled by, the second snaps by proximity and stays at 110, far
//! from any row's top, and the third, scrolled by 230, rests on the row
//! that starts at 240.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// The classes of row `index`, which give it one of six colors.
fn rowClasses(comptime kind: []const u8, index: usize) []const zui.Tape.Class {
    return switch (index % 6) {
        inline 0...5 => |color| classes(&.{ kind, "c" ++ .{'0' + color} }),
        else => unreachable,
    };
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        // The body scrolls it while it renders, which takes a container
        // that the body declares.
        const strip = ui.open(.{ .id = .named("strip"), .classes = classes(&.{"strip"}), .scroll = .horizontal });
        defer ui.close(strip);
        for (0..6) |i| ui.close(ui.open(.{ .id = .index(i), .classes = rowClasses("card", i) }));
        ui.scrollTo(strip, .{ .x = 130 });
    }
    const lists = ui.open(.{ .classes = classes(&.{"lists"}) });
    defer ui.close(lists);
    inline for (.{ "across", "far", "near" }, .{ 110, 110, 230 }) |kind, offset| {
        const list = ui.open(.{ .id = .named(kind), .classes = classes(&.{ "list", kind }), .scroll = .vertical });
        defer ui.close(list);
        for (0..3) |i| ui.close(ui.open(.{ .id = .index(i), .classes = rowClasses("row", i) }));
        ui.scrollTo(list, .{ .y = offset });
    }
}
