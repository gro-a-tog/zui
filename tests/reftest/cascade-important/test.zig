//! Boxes where an important declaration of a sheet read at run time wins
//! over normal ones of higher specificity and later order, the later of two
//! important declarations of one specificity wins, and an element's own
//! fields, the Zig form of a style attribute, win over every normal rule
//! and lose to an important one.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// What the page's style attribute gives the two purple boxes.
const own: zui.style.Box = .{
    .width = .{ .fixed = 90 },
    .height = .{ .fixed = 70 },
    .background = .rgb(0xa855f7),
    .border = .{ .widths = .all(6), .color = .rgb(0x6b21a8) },
};

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const column = ui.open(.{ .classes = classes(&.{"column"}) });
        defer ui.close(column);
        ui.close(ui.open(.{ .classes = classes(&.{"box"}) }));
        ui.close(ui.open(.{ .id = .named("b"), .classes = classes(&.{"box"}) }));
    }
    {
        const column = ui.open(.{ .classes = classes(&.{"column"}) });
        defer ui.close(column);
        ui.close(ui.open(.{ .classes = classes(&.{ "box", "blue" }) }));
        ui.close(ui.open(.{ .id = .named("c"), .classes = classes(&.{ "box", "thick" }) }));
    }
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    ui.close(ui.open(own.with(.{ .classes = classes(&.{"own"}) })));
    ui.close(ui.open(own.with(.{ .classes = classes(&.{ "own", "forced" }) })));
}
