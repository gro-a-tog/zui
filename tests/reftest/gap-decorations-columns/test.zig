//! Lines between columns and between the tiers of columns, around what spans the
//! columns, beside empty columns, from the right to the left, and in a subgrid
//! that columns break, with a gap that takes a line's width by its keyword
//! (css-gaps-1 §2.1, §3.2, §3.4, §3.6).

const zui = @import("zui");

fn container(ui: *zui.Ui, comptime classes: []const zui.Tape.Class, comptime items: []const []const u8) void {
    const box = ui.open(.{ .classes = classes });
    defer ui.close(box);
    inline for (items) |item| ui.close(ui.open(.{ .classes = &.{ .named("item"), .named(item) } }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = &.{.named("page")} });
    defer ui.close(page);
    container(ui, &.{ .named("columns"), .named("tiers") }, &(@as([8][]const u8, @splat("full"))));
    container(ui, &.{ .named("columns"), .named("across") }, &.{ "half", "half", "whole", "half", "half", "half" });
    container(ui, &.{ .named("columns"), .named("every") }, &.{"full"});
    container(ui, &.{ .named("columns"), .named("back") }, &(@as([3][]const u8, @splat("narrow"))));
    container(ui, &.{.named("thick")}, &(@as([3][]const u8, @splat("small"))));
    const broken = ui.open(.{ .classes = &.{ .named("columns"), .named("broken") } });
    defer ui.close(broken);
    const grid = ui.open(.{ .classes = &.{.named("grid")} });
    defer ui.close(grid);
    container(ui, &.{.named("sub")}, &(@as([3][]const u8, @splat("cell"))));
}
