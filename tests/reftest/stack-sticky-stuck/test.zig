//! A sticky header that its inset holds away from where it lies is stuck,
//! and a `scroll-state(stuck: top)` query of it holds, which styles what is
//! inside it (css-conditional-5 section 6.2, css-position-3 section 3.4).
//! The sheet sets both: the first header is stuck to the top of its
//! scrollport, and its mark is wide and violet, and the second is stuck
//! nowhere, and its mark is narrow and blue. WebKitGTK implements no
//! `scroll-state()` query, so the page gives the stuck mark its look in a
//! style of its own, which zui does not read.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// An element of the classes `names`, with nothing inside.
fn leaf(ui: *zui.Ui, comptime names: []const []const u8) void {
    ui.close(ui.open(.{ .classes = classes(names) }));
}

fn list(ui: *zui.Ui, comptime inset: []const u8) void {
    const scroller = ui.open(.{ .classes = classes(&.{"list"}) });
    defer ui.close(scroller);
    leaf(ui, &.{"lead"});
    {
        const head = ui.open(.{ .classes = classes(&.{ "head", inset }) });
        defer ui.close(head);
        leaf(ui, &.{"mark"});
    }
    leaf(ui, &.{"rest"});
}

pub fn declare(ui: *zui.Ui) void {
    const pair = ui.open(.{ .classes = classes(&.{"pair"}) });
    defer ui.close(pair);
    list(ui, "low");
    list(ui, "high");
}
