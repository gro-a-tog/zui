//! Lines in the gaps of grids and flex containers that columns break: none stands
//! at the break, where its gap still takes a value of the list, and the others end
//! with the column (css-gaps-1 §3.6).

const zui = @import("zui");

fn container(ui: *zui.Ui, comptime place: []const u8, comptime classes: []const zui.Tape.Class, comptime items: []const []const u8) void {
    const columns = ui.open(.{ .classes = &.{ .named("columns"), .named(place) } });
    defer ui.close(columns);
    const box = ui.open(.{ .classes = classes });
    defer ui.close(box);
    inline for (items) |item| leaf(ui, item);
}

fn leaf(ui: *zui.Ui, comptime name: []const u8) void {
    ui.close(ui.open(.{ .classes = &.{ .named("item"), .named(name) } }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = &.{.named("page")} });
    defer ui.close(page);
    container(ui, "first", &.{ .named("box"), .named("grid") }, &(@as([12][]const u8, @splat("cell"))));
    container(ui, "second", &.{ .named("box"), .named("grid"), .named("empty") }, &.{});
    container(ui, "third", &.{ .named("box"), .named("flex") }, &.{ "short", "tall", "short" });
    container(ui, "fourth", &.{ .named("box"), .named("stack") }, &(@as([10][]const u8, @splat("piece"))));
}
