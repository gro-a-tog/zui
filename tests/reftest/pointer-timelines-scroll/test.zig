//! Bars and boxes that go as far as the containers around them are scrolled.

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
    // The body scrolls each while it renders, which takes a container that
    // the body declares.
    {
        const list = ui.open(.{ .id = .named("list"), .classes = classes(&.{"list"}), .scroll = .vertical });
        defer ui.close(list);
        {
            const top = ui.open(.{ .classes = classes(&.{"top"}) });
            defer ui.close(top);
            inline for (.{ "nearest", "named", "late" }) |name| ui.close(ui.open(.{ .classes = classes(&.{ "bar", name }) }));
        }
        ui.close(ui.open(.{ .classes = classes(&.{"tail"}) }));
        ui.scrollTo(list, .{ .y = 120 });
    }
    const strip = ui.open(.{ .id = .named("strip"), .classes = classes(&.{"strip"}), .scroll = .horizontal });
    defer ui.close(strip);
    inline for (.{ "first", "second", "third", "fourth", "fifth" }) |name| ui.close(ui.open(.{ .classes = classes(&.{ "box", name }) }));
    ui.scrollTo(strip, .{ .x = 75 });
}
