//! `vertical-align` from a sheet read at run time on mounted views, atomic
//! inlines whose slots the sheet aligns and whose elements it sizes.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// A box that the sheet sizes and colors by the class `name`.
fn Atom(comptime name: []const u8) type {
    return struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *zui.Ui, _: Props) !void {
            ui.close(ui.open(.{ .classes = classes(&.{name}) }));
        }
    };
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    inline for (.{ "baseline", "middle", "top", "bottom" }, 0..) |name, index| {
        const p = ui.openParagraph(.{ .id = .index(index), .classes = classes(&.{"para"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write("Text ", .{});
        _ = ui.mount(Atom("tall"), .{}, .{});
        ui.write(" and ", .{});
        _ = ui.mount(Atom("small"), .{}, .{ .classes = classes(&.{name}) });
        ui.write(" ", .{});
        ui.write(name, .{});
    }
}
