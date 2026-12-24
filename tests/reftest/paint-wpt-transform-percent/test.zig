//! A percentage of `translate()` is of the element's own box
//! (css-transforms-1 §transform-property), wherever in the list it stands.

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
    inline for (.{ "badge", "after", "twice", "turned", "content", "calc" }) |name| {
        const frame = ui.open(.{ .classes = classes(&.{"frame"}) });
        defer ui.close(frame);
        ui.close(ui.open(.{ .classes = classes(&.{name}) }));
    }
}
