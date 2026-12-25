//! A menu and a tip of one view against the buttons of others in a list that
//! has scrolled, and a badge in each against its own, from a sheet read at run
//! time.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn open(ui: *zui.Ui, comptime names: []const []const u8) zui.Ui.Node {
    return ui.open(.{ .classes = classes(names) });
}

fn leaf(ui: *zui.Ui, comptime names: []const []const u8) void {
    ui.close(open(ui, names));
}

pub fn declare(ui: *zui.Ui) void {
    const page = open(ui, &.{"page"});
    defer ui.close(page);
    {
        const list = ui.open(.{ .classes = classes(&.{"list"}), .scroll = .vertical });
        defer ui.close(list);
        _ = ui.mount(Row, .{}, .{ .id = .named("first"), .classes = classes(&.{ "row", "first" }) });
        _ = ui.mount(Row, .{}, .{ .id = .named("second"), .classes = classes(&.{ "row", "second" }) });
        _ = ui.mount(Row, .{}, .{ .id = .named("third"), .classes = classes(&.{ "row", "third" }) });
        leaf(ui, &.{ "row", "fourth" });
        ui.scrollTo(list, .{ .y = 30 });
    }
    leaf(ui, &.{"menu"});
    leaf(ui, &.{"tip"});
}

/// A button and its badge.
const Row = struct {
    pub const Props = struct {};

    pub fn render(_: *Row, ui: *zui.Ui, _: Props) !void {
        const inner = open(ui, &.{"inner"});
        defer ui.close(inner);
        leaf(ui, &.{"button"});
        leaf(ui, &.{"badge"});
    }
};
