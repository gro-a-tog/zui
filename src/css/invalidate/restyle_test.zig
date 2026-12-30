//! Tests that a restyle lays out where it changed what layout reads, and only
//! paints where it did not, by the picture of a renderer that draws only the
//! damage.

const std = @import("std");
const testing = std.testing;
const classesOf = @import("../cascade/examples.zig").classes;
const Ui = @import("../../Ui.zig");

const Software = struct {
    pub const Platform = @import("../../testing/Platform.zig");
    pub const Renderer = @import("../../software/root.zig").Renderer;
    pub const Text = @import("../../testing/Text.zig");
};
const Window = @import("../../Window.zig").Window(Software);

/// A row under the pointer over a table, a box with a box out of flow, and a
/// view as wide as `width` says, between a line of text and another.
const Page = struct {
    pub const Props = struct { width: *const f32 };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .classes = classesOf(&.{"page"}) });
        defer ui.close(page);
        ui.write("ab", .{});
        {
            const row = ui.open(.{ .id = .named("row"), .classes = classesOf(&.{"row"}) });
            defer ui.close(row);
            ui.write("cd", .{});
            {
                const box = ui.open(.{ .classes = classesOf(&.{"box"}) });
                defer ui.close(box);
                ui.write("e", .{});
                ui.close(ui.open(.{ .classes = classesOf(&.{"out"}) }));
            }
            {
                const table = ui.open(.{ .classes = classesOf(&.{"table"}) });
                defer ui.close(table);
                inline for (.{ "first", "second" }) |name| {
                    const line = ui.open(.{ .classes = classesOf(&.{ "line", name }) });
                    defer ui.close(line);
                    ui.close(ui.open(.{ .classes = classesOf(&.{"cell"}) }));
                }
            }
            _ = ui.mount(Label, .{ .width = props.width.* }, .{});
        }
        ui.write("ij", .{});
    }

    const Label = struct {
        pub const Props = struct { width: f32 };

        pub fn render(_: *Label, ui: *Ui, props: Label.Props) !void {
            const label = ui.open(.{ .width = .{ .fixed = props.width }, .classes = classesOf(&.{"label"}) });
            defer ui.close(label);
            ui.write("gh", .{});
            ui.close(ui.open(.{ .classes = classesOf(&.{"mark"}) }));
        }
    };
};

const base =
    \\.page { background: white; color: black; font-size: 10px; padding: 4px }
    \\.row { background: silver; --size: 20px }
    \\.box { width: 30px; height: 12px; border: 0 solid gray }
    \\.out { position: absolute; right: 0; top: 2px; width: 6px; height: 6px; background: currentcolor }
    \\.table { display: table } .line { display: table-row } .cell { display: table-cell; width: 20px; height: 5px; background: teal }
    \\.mark { width: 5px; height: 5px; background: currentcolor }
    \\
;

/// Fails unless a window whose row a rule for the pointer gives `color` and
/// `look`, beside the rules `inside`, shows what a new window shows whose row has
/// them at rest, and lays out only if `lays_out`, and so once the pointer is gone.
/// A color restyles the view whole, since what is inside the row inherits it.
fn expectRestyled(comptime color: []const u8, comptime look: []const u8, comptime inside: []const u8, lays_out: bool) !void {
    const pointed = base ++ inside ++ " .row:hover { " ++ color ++ look ++ " }";
    const resting = [_][]const u8{ base ++ inside ++ " .row { " ++ color ++ look ++ " }", base ++ inside };
    const width: f32 = 20;
    const size: @FieldType(Window.Options, "size") = .{ .w = 80, .h = 100 };
    var window: Window = try .init(testing.allocator, testing.io, Page, .{ .width = &width }, .{ .size = size, .sheet = pointed });
    defer window.deinit();
    try window.frame();
    for (resting, [_]bool{ true, false }) |sheet, is_over| {
        errdefer std.debug.print("{s}{s} {s} {}\n", .{ color, look, inside, is_over });
        try window.dispatch(if (is_over) .{ .pointer_move = .{ .x = 8, .y = 22 } } else .pointer_leave);
        try window.frame();
        try testing.expectEqual(0, window.core.stats.views_rendered);
        var renewed: Window = try .init(testing.allocator, testing.io, Page, .{ .width = &width }, .{ .size = size, .sheet = sheet });
        defer renewed.deinit();
        try renewed.frame();
        try testing.expectEqualSlices(u8, renewed.renderer.pixels(), window.renderer.pixels());
        try testing.expectEqual(lays_out, window.core.stats.layouts != 0);
    }
}

test "a restyle that changes only what paint reads lays nothing out" {
    inline for (.{
        .{ "", "" },
        .{ "background: yellow", "" },
        .{ "background: yellow; border-color: blue; opacity: 0.5", "" },
        .{ "background: linear-gradient(red, blue)", "" },
        .{ "box-shadow: 0 0 6px teal", "" },
        .{ "outline: 5px solid teal", "" },
        .{ "outline: 5px solid", ".label { outline: 1px solid }" },
        .{ "text-shadow: 3px 9px", "" },
        .{ "", ".label { box-shadow: 0 0 6px } .box { border-width: 2px; border-color: currentcolor }" },
        .{ "--ink: blue", ".mark { background: var(--ink, green) } .label { border: 1px solid var(--ink, green) }" },
        .{ "clip-path: inset(3px)", "" },
    }) |case| inline for (.{ "color: red; ", "" }) |color| try expectRestyled(color, case[0], case[1], false);
}

test "a restyle that changes what layout reads lays out, whatever color comes with it" {
    inline for (.{
        .{ "font-size: 14px", "" },
        .{ "line-height: 2", "" },
        .{ "font-size: 14px", ".box { width: 2em }" },
        .{ "font-size: 14px", ".label { padding: 1em }" },
        .{ "--size: 32px", ".box { width: var(--size) }" },
        .{ "--size: 32px", ".label { height: var(--size) }" },
        .{ "border-width: 3px; border-style: solid; border-color: blue", "" },
        .{ "--edge: 3px", ".box { border-width: var(--edge, 1px); border-color: currentcolor }" },
        .{ "--edge: 3px", ".label { border: var(--edge, 1px) solid }" },
        .{ "padding: 5px", "" },
        .{ "visibility: collapse", "" },
        .{ "--shown: collapse", ".first { visibility: var(--shown, visible) }" },
        .{ "--line: double", ".table { border-collapse: collapse } .cell { border: 4px var(--line, solid) teal }" },
        .{ "--ink: blue", ".table { border-collapse: collapse } .cell { border: 2px solid var(--ink, green) }" },
        .{ "position: relative", "" },
        .{ "letter-spacing: 3px", "" },
        .{ "text-align: right", "" },
        .{ "--shift: 6px", ".label { display: block } .mark { display: inline-block; baseline-shift: var(--shift, 0) }" },
        .{ "dominant-baseline: hanging", ".label { display: block } .mark { display: inline-block }" },
        .{ "filter: blur(1px)", ".page { position: relative }" },
        .{ "outline: 5px solid; font-size: 14px", ".label { outline: 1em solid }" },
        .{ "--word: 'xyz'", ".box::before { content: var(--word, none) }" },
        .{ "--word: 'xyz'", ".label::before { content: var(--word, 'x') }" },
        .{ "border: 3px solid blue; padding: 2px", ".row { padding: 5px; position: relative }" },
    }) |case| inline for (.{ "color: red; ", "" }) |color| try expectRestyled(color, case[0], case[1], true);
}

test "a view whose props change in the frame that restyles it takes both" {
    const sheet = base ++ ".row:hover { color: red; background: yellow }";
    var width: f32 = 20;
    const size: @FieldType(Window.Options, "size") = .{ .w = 80, .h = 100 };
    var window: Window = try .init(testing.allocator, testing.io, Page, .{ .width = &width }, .{ .size = size, .sheet = sheet });
    defer window.deinit();
    try window.frame();
    for ([_]f32{ 50, 20 }, [_][]const u8{ base ++ ".row { color: red; background: yellow }", base }) |next, resting| {
        width = next;
        try window.dispatch(if (next == 50) .{ .pointer_move = .{ .x = 8, .y = 22 } } else .pointer_leave);
        window.invalidate();
        try window.frame();
        var renewed: Window = try .init(testing.allocator, testing.io, Page, .{ .width = &width }, .{ .size = size, .sheet = resting });
        defer renewed.deinit();
        try renewed.frame();
        try testing.expectEqualSlices(u8, renewed.renderer.pixels(), window.renderer.pixels());
    }
}
