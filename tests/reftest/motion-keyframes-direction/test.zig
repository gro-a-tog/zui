//! Bars that one animation of their width holds at sampled times in each
//! direction, iteration count and fill mode: forwards and backwards a
//! quarter in, alternate and alternate-reverse in their second iteration, a
//! fill of backwards and of none in the delay, and two and a half
//! alternating iterations held where they end.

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
    inline for (.{ "normal", "reverse", "alternate", "alternate-reverse", "backwards", "none", "ended" }) |name| ui.close(ui.open(.{ .classes = classes(&.{ "bar", name }) }));
}
