//! Pictures whose height, or a limit of it, is a share of their containing
//! block's (CSS 2.2 §10.4 to §10.7), as `test.html` says.

const zui = @import("zui");

const picture: zui.image.Source = .{ .bytes = @embedFile("picture.png") };

fn classes(comptime name: []const u8) []const zui.Tape.Class {
    return &.{comptime .fromName(name)};
}

fn hold(ui: *zui.Ui, comptime outer: []const u8, comptime inner: []const u8) void {
    const box = ui.open(.{ .classes = classes(outer) });
    defer ui.close(box);
    _ = ui.image(picture, .{ .classes = classes(inner) }, .{});
}

pub fn declare(ui: *zui.Ui) void {
    {
        const row = ui.open(.{ .classes = classes("row") });
        defer ui.close(row);
        hold(ui, "column", "full");
        hold(ui, "line", "full");
        hold(ui, "block", "full");
        hold(ui, "grid", "full");
    }
    {
        const row = ui.open(.{ .classes = classes("row") });
        defer ui.close(row);
        hold(ui, "column", "tall");
        hold(ui, "line", "tall");
        hold(ui, "block", "less");
        hold(ui, "block", "least");
    }
    {
        const row = ui.open(.{ .classes = classes("row") });
        defer ui.close(row);
        hold(ui, "block", "high");
        hold(ui, "column", "high");
        hold(ui, "grid", "high");
        hold(ui, "placed", "out");
    }
    {
        const row = ui.open(.{ .classes = classes("row") });
        defer ui.close(row);
        hold(ui, "part", "tall");
        hold(ui, "part-block", "tall");
        hold(ui, "auto", "tall");
    }
}
