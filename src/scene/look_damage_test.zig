//! Tests that what changes under the pointer damages every pixel it changed, by
//! the picture of a renderer that draws only the damage, and no other row.

const std = @import("std");
const testing = std.testing;
const classesOf = @import("../css/cascade/examples.zig").classes;
const icon_set = @import("../icon.zig").set;
const input = @import("../input.zig");
const scene = @import("../scene.zig");
const style = @import("../style.zig");
const Ui = @import("../Ui.zig");

const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("../software/root.zig").Renderer;
    pub const Text = @import("../testing/Text.zig");
};
const Window = @import("../Window.zig").Window(Software);
/// Keeps the damage of a frame, which `Window` draws and clears.
const Kept = @import("../testing.zig").Window;

/// Three rows in a view. Each holds a text, an icon, a text in an element of
/// its own and, with `has_views`, one in a view and one in a view in that view.
/// With `are_lines` each is a line with a part of its own in the middle.
const Rows = struct {
    pub const Props = struct { look: style.Look = .{}, has_views: bool = false, are_lines: bool = false };

    pub fn render(_: *Rows, ui: *Ui, props: Props) !void {
        const list = ui.open(.{ .width = .fill, .height = .fill, .classes = classesOf(&.{"list"}) });
        defer ui.close(list);
        inline for (.{ "first", "second", "third" }) |name| {
            if (props.are_lines) {
                const line = ui.openParagraph(.{ .id = .named(name), .clickable = true, .classes = classesOf(&.{ "row", name }) }, .{});
                defer ui.closeParagraph(line);
                ui.write("ab", .{});
                const inside = ui.open(.{ .classes = classesOf(&.{"inside"}) });
                ui.write("cd", .{});
                ui.close(inside);
                ui.write("e", .{});
            } else {
                const row = ui.open(.{ .id = .named(name), .clickable = true, .direction = .row, .hover = props.look, .classes = classesOf(&.{ "row", name }) });
                defer ui.close(row);
                ui.write("ab", .{});
                ui.icon(icon_set.check, .{});
                {
                    const inside = ui.open(.{ .classes = classesOf(&.{"inside"}) });
                    defer ui.close(inside);
                    ui.write("cd", .{});
                    ui.icon(icon_set.plus, .{});
                }
                if (props.has_views) _ = ui.mount(Label, .{ .depth = 1 }, .{});
            }
        }
    }

    const Label = struct {
        pub const Props = struct { depth: u32 };

        pub fn render(_: *Label, ui: *Ui, props: Label.Props) !void {
            const label = ui.open(.{ .direction = .row, .classes = if (props.depth == 1) classesOf(&.{"label"}) else classesOf(&.{"deep"}) });
            defer ui.close(label);
            ui.write("ef", .{});
            if (props.depth != 0) _ = ui.mount(Label, .{ .depth = props.depth - 1 }, .{});
        }
    };
};

/// `Rows` in a view of its own.
const Page = struct {
    pub const Props = struct { rows: Rows.Props, is_nested: bool };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        if (!props.is_nested) return Rows.render(undefined, ui, props.rows);
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        _ = ui.mount(Rows, props.rows, .{ .width = .fill, .height = .fill });
    }
};

const base =
    \\.list { background: white; padding: 6px; font-size: 10px; color: black }
    \\.row { width: 120px; height: 14px; margin-bottom: 6px }
    \\
;

const window_size: @FieldType(Window.Options, "size") = .{ .w = 200, .h = 80 };

/// The pictures of a window with the pointer over the first row, over the second
/// and outside.
const Pictures = [3][]const u8;

const steps: [3]input.Event = .{ .{ .pointer_move = .{ .x = 100, .y = 12 } }, .{ .pointer_move = .{ .x = 100, .y = 32 } }, .pointer_leave };

/// Returns the pixels of a new window that shows `props` styled by `sheet`,
/// which the caller owns.
fn draw(gpa: std.mem.Allocator, props: Page.Props, sheet: []const u8) ![]const u8 {
    var window: Window = try .init(testing.allocator, testing.io, Page, props, .{ .size = window_size, .sheet = sheet });
    defer window.deinit();
    try window.frame();
    return gpa.dupe(u8, window.renderer.pixels());
}

/// Fails unless a window that shows `props` styled by `sheet` draws `pictures`
/// as the pointer goes over its rows, and renders no view for it. What `moves`
/// has a second to end.
fn expectPictures(pictures: Pictures, props: Page.Props, sheet: []const u8, moves: bool) !void {
    var window: Window = try .init(testing.allocator, testing.io, Page, props, .{ .size = window_size, .sheet = sheet });
    defer window.deinit();
    try window.frame();
    for (steps, pictures, 0..) |event, picture, step| {
        errdefer std.debug.print("step {d}, a look of the body {}\n", .{ step, props.rows.look.isSet() });
        try window.dispatch(event);
        try window.frame();
        if (moves) for (1..4) |part| {
            try window.runTimers(.fromNanoseconds(@as(i96, step * 3 + part) * 400 * std.time.ns_per_ms));
            try window.runFrameTimers();
            try window.frame();
        };
        try testing.expectEqual(0, window.core.stats.views_rendered);
        try testing.expectEqualSlices(u8, picture, window.renderer.pixels());
    }
}

const Change = struct {
    sheet: []const u8,
    /// What of the row under the pointer takes `declarations`.
    part: []const u8 = "",
    declarations: []const u8,
    /// The look of the rows' body that says the same, if one can.
    look: ?style.Look = null,
    moves: bool = false,
    is_nested: bool = false,
    has_views: bool = false,
    are_lines: bool = false,
};

/// Fails unless rows show `change` under the pointer as a new window does whose
/// sheet gives it to that row.
fn expectChange(change: Change) !void {
    errdefer std.debug.print("{s} with {s}, nested {}, with views {}\n", .{ change.sheet, change.declarations, change.is_nested, change.has_views });
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const props: Page.Props = .{ .is_nested = change.is_nested, .rows = .{ .has_views = change.has_views, .are_lines = change.are_lines } };
    const rest = try std.mem.concat(gpa, u8, &.{ base, change.sheet, " " });
    const pictures: Pictures = .{
        try draw(gpa, props, try std.mem.concat(gpa, u8, &.{ rest, ".row.first", change.part, " { ", change.declarations, " }" })),
        try draw(gpa, props, try std.mem.concat(gpa, u8, &.{ rest, ".row.second", change.part, " { ", change.declarations, " }" })),
        try draw(gpa, props, rest),
    };
    for (pictures[0..2]) |picture| try testing.expect(!std.mem.eql(u8, picture, pictures[2]));
    try expectPictures(pictures, props, try std.mem.concat(gpa, u8, &.{ rest, ".row:hover", change.part, " { ", change.declarations, " }" }), change.moves);
    const look = change.look orelse return;
    try expectPictures(pictures, .{ .is_nested = change.is_nested, .rows = .{ .has_views = change.has_views, .look = look } }, rest, change.moves);
}

const blue: style.Look = .{ .color = .rgb(0x0000ff) };
const blue_on_yellow: style.Look = .{ .color = .rgb(0x0000ff), .background = .rgb(0xffff00) };

test "a look that colors a row and what is inside it draws all that it changed" {
    for ([_][]const u8{
        "",
        ".inside { position: relative; top: 10px }",
        ".inside { transform: translate(20px, 8px) }",
        ".row { transform: rotate(4deg) scale(1.2) }",
        ".row { transform: rotate(10deg); text-decoration: underline; text-shadow: 4px 9px }",
        ".row { text-shadow: 3px 10px } .inside { text-shadow: 4px 9px 2px; margin-left: 100px }",
        ".row { text-decoration: underline; text-underline-offset: 8px } .inside { color: red; margin-left: 100px }",
        ".label { text-decoration: underline; text-underline-offset: 8px; margin-left: 90px }",
        ".label { text-shadow: 4px 9px } .deep { margin-left: 90px }",
        ".label { color: green }",
        ".row { filter: drop-shadow(0 9px 2px red) } .inside { filter: blur(2px) }",
        ".row { opacity: 0.5 } .label { opacity: 0.5; margin-left: 90px }",
        ".row { overflow: hidden; border-radius: 5px } .inside { margin-left: 100px }",
        ".row { transform: perspective(100px) rotateY(20deg) }",
        ".inside, .label { transform: perspective(100px) rotateY(20deg) }",
        ".row { position: relative; z-index: 1 } .label { position: absolute; right: -40px }",
        ".row { display: block } .inside, .label { display: inline }",
        ".list { overflow: hidden; height: 30px } .row { mix-blend-mode: multiply }",
        ".row { position: relative } .inside { position: absolute; right: -40px; text-shadow: 4px 9px; text-decoration: underline }",
        ".row { position: relative; text-decoration: underline } .inside { position: relative; top: 9px; color: red }",
        ".label { position: relative } .deep { position: absolute; right: -40px }",
    }) |sheet| {
        try expectChange(.{ .sheet = sheet, .declarations = "color: blue", .look = blue });
        try expectChange(.{ .sheet = sheet, .declarations = "background: yellow; color: blue", .look = blue_on_yellow, .is_nested = true });
        try expectChange(.{ .sheet = sheet, .declarations = "background: yellow; color: blue", .look = blue_on_yellow, .is_nested = true, .has_views = true });
    }
}

test "a color that moves over time colors all that is inside the row" {
    for ([_][]const u8{
        ".row { transition: color 1s }",
        ".row { transition: color 1s; text-decoration: underline; text-underline-offset: 8px } .inside { color: red; margin-left: 100px }",
        ".row { transition: color 1s; position: relative; text-decoration: underline } .inside { position: relative; top: 9px; color: red }",
        ".row { transition: color 1s; transform: rotate(10deg); text-decoration: underline; text-shadow: 4px 9px }",
        ".row { transition: color 1s; position: relative } .inside { position: absolute; right: -40px; text-shadow: 4px 9px; text-decoration: underline }",
    }) |sheet| for ([_]bool{ false, true }) |is_nested| {
        try expectChange(.{ .sheet = sheet, .declarations = "color: blue", .moves = true, .is_nested = is_nested });
    };
}

test "a clip path that comes and goes damages the letters outside its element" {
    for ([_][]const u8{
        ".inside { letter-spacing: -4px }",
        ".inside { letter-spacing: -4px; transition: clip-path 1s }",
        ".inside { letter-spacing: -4px; display: inline-block }",
        // The part paints after the letter that follows it once it has a clip path.
        ".row { position: relative; z-index: 1 } .inside { letter-spacing: -4px; margin-right: 20px }",
    }) |sheet| for ([_]bool{ false, true }) |is_nested| {
        try expectChange(.{ .sheet = sheet, .part = " .inside", .declarations = "clip-path: inset(1px)", .moves = true, .is_nested = is_nested, .are_lines = true });
    };
    for ([_][]const u8{ ".inside { margin-left: 100px }", ".label { margin-left: 100px }", ".deep { margin-left: 100px }" }) |sheet| for ([_]bool{ false, true }) |is_nested| {
        try expectChange(.{ .sheet = sheet, .declarations = "clip-path: inset(1px)", .is_nested = is_nested, .has_views = true });
    };
}

test "a row that takes a background and a color damages no other row" {
    for ([_]bool{ false, true }) |is_nested| for ([_]bool{ false, true }) |has_views| {
        errdefer std.debug.print("nested {}, with views {}\n", .{ is_nested, has_views });
        var window: Kept = try .init(testing.allocator, testing.io, Page, .{ .is_nested = is_nested, .rows = .{ .has_views = has_views, .look = blue_on_yellow } }, .{ .has_damage = true, .size = window_size, .sheet = base ++ ".row { height: 22px; margin: 0 }" });
        defer window.deinit();
        try window.frame();
        const first: scene.PixelRect = .{ .x = 6, .y = 6, .w = 120, .h = 22 };
        const second: scene.PixelRect = .{ .x = 6, .y = 28, .w = 120, .h = 22 };
        for (steps, [_][]const scene.PixelRect{ &.{first}, &.{ first, second }, &.{second} }) |event, rows| {
            window.core.scene.damage.clear();
            try window.dispatch(event);
            try window.frame();
            var area: usize = 0;
            for (window.core.scene.damage.rects()) |rect| area += @as(usize, rect.w) * rect.h;
            try testing.expectEqual(rows.len * 120 * 22, area);
            for (rows) |row| try testing.expect(for (window.core.scene.damage.rects()) |rect| {
                if (rect.contains(row)) break true;
            } else false);
        }
    };
}
