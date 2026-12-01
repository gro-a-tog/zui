//! A sheet read at run time sets `color` and `font-size` on elements, and
//! the texts of the views mounted inside them take both, two views down.
//! Each view's slot is one of the page's unnamed boxes, and the view's
//! first element the box inside it.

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
    ui.write("Blue at sixteen from the page", .{});
    _ = ui.mount(Outer, .{}, .{});
    ui.write("Blue again after the views", .{});
}

const Outer = struct {
    pub const Props = struct {};

    pub fn render(_: *Outer, ui: *zui.Ui, _: Props) !void {
        const root = ui.open(.{});
        defer ui.close(root);
        ui.write("A view takes the page's blue", .{});
        const warm = ui.open(.{ .classes = classes(&.{"warm"}) });
        defer ui.close(warm);
        ui.write("Red at twenty inside it", .{});
        _ = ui.mount(Inner, .{}, .{});
    }
};

const Inner = struct {
    pub const Props = struct {};

    pub fn render(_: *Inner, ui: *zui.Ui, _: Props) !void {
        const root = ui.open(.{});
        defer ui.close(root);
        ui.write("A view inside takes the red", .{});
        const quiet = ui.open(.{ .classes = classes(&.{"quiet"}) });
        defer ui.close(quiet);
        ui.write("Grey at twelve, two views down", .{});
    }
};
