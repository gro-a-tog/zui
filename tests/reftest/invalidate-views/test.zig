//! Each of three cards mounts its title and its badge as views of their
//! own. The pointer rests on the second card, and rules on its hover
//! restyle the title and the badge inside it, whose bodies do not run.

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
    for (0..3) |i| {
        const card = ui.open(.{ .id = .index(i), .classes = classes(&.{"card"}) });
        defer ui.close(card);
        _ = ui.mount(Part, .{ .class = "title" }, .{});
        _ = ui.mount(Part, .{ .class = "badge" }, .{});
    }
}

const Part = struct {
    pub const Props = struct { class: []const u8 };

    pub fn render(_: *Part, ui: *zui.Ui, props: Props) !void {
        ui.close(ui.open(.{ .classes = &.{zui.Tape.Class.fromName(props.class)} }));
    }
};
