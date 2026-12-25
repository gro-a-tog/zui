//! Lines whose lists of text shadows a transition moves, held half way: from
//! a list, from none, taken over from the box around, and in `currentcolor`.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// Whether a click turned the page on, as its `onclick` toggles its class.
var is_on = false;

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = if (is_on) classes(&.{ "page", "on" }) else classes(&.{"page"}), .clickable = true });
    defer ui.close(page);
    if (ui.wasClicked(page)) is_on = !is_on;
    {
        const line = ui.open(.{ .classes = classes(&.{"t1"}) });
        defer ui.close(line);
        ui.write("Two shadows", .{});
    }
    {
        const line = ui.open(.{ .classes = classes(&.{"t2"}) });
        defer ui.close(line);
        ui.write("From none", .{});
    }
    {
        const line = ui.open(.{ .classes = classes(&.{"t3"}) });
        defer ui.close(line);
        const inner = ui.open(.{});
        defer ui.close(inner);
        ui.write("Taken over", .{});
    }
    const line = ui.open(.{ .classes = classes(&.{"t4"}) });
    defer ui.close(line);
    ui.write("One", .{});
}
