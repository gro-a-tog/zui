//! Opens one window of two numbered lists, each in a view of its own,
//! styled by `examples/lists.css`. The page resets the counter `list-item`
//! and every item of either list is a list item that counts it
//! (css-lists-3 §4.6), so the second list goes on from where the first
//! stops. The button "Add an item" adds an item to the first list, which
//! runs the first view's body. The second list's numbers move up by one
//! with no run of its body, since the cascade walks the counters across
//! the views and writes each marker's text where it changed.
//!
//! When the window closes it logs how often the app woke, how many frames it
//! drew, how many times a view's body ran, and how many times each list's
//! body ran.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");

const sheet = @embedFile("lists.css");

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.lists" });
    defer app.deinit();
    var renders: [2]u32 = @splat(0);
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
    });
    defer std.log.info("the first list ran its body {d} times, the second {d} times", .{ renders[0], renders[1] });
    const window = try app.openWindow(Page, .{ .renders = &renders }, .{ .title = "Numbered lists" });
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(sheet, &diagnostics);
    // An error in the sheet drops what CSS drops for it, and the rest styles
    // the window.
    for (diagnostics.errors) |dropped| std.log.warn("examples/lists.css:{f}", .{diagnostics.fmt(dropped)});
    try app.run();
}

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// The window: the two lists side by side.
const Page = struct {
    pub const Props = struct { renders: *[2]u32 };

    pub fn render(_: *Page, ui: *zui.Ui, props: Props) !void {
        const page = ui.open(.{ .classes = classes(&.{"page"}), .width = .fill, .height = .fill });
        defer ui.close(page);
        _ = ui.mount(List, .{ .title = "To buy", .items = &.{ "Bread", "Apples", "Coffee" }, .renders = &props.renders[0], .can_add = true }, .{ .id = .named("first") });
        _ = ui.mount(List, .{ .title = "To do", .items = &.{ "Post the letter", "Water the plants", "Call the plumber" }, .renders = &props.renders[1], .can_add = false }, .{ .id = .named("second") });
    }
};

/// A card with a title, a numbered list and, in the first, a button that
/// adds an item.
const List = struct {
    added: u32 = 0,

    pub const Props = struct {
        title: []const u8,
        items: []const []const u8,
        renders: *u32,
        can_add: bool,
    };

    pub fn render(list: *List, ui: *zui.Ui, props: Props) !void {
        props.renders.* += 1;
        const card = ui.open(.{ .classes = if (props.can_add) classes(&.{"card"}) else classes(&.{ "card", "later" }) });
        defer ui.close(card);
        {
            const title = ui.openParagraph(.{ .classes = classes(&.{"title"}) }, .{});
            defer ui.closeParagraph(title);
            ui.write(props.title, .{});
        }
        if (props.can_add) {
            const add = ui.open(.{ .id = .named("add"), .classes = classes(&.{"add"}), .clickable = true });
            defer ui.close(add);
            ui.describe(add, .{ .role = .button });
            {
                const label = ui.openParagraph(.{ .classes = classes(&.{"label"}) }, .{});
                defer ui.closeParagraph(label);
                ui.write("Add an item", .{});
            }
            if (ui.wasClicked(add)) list.added += 1;
        }
        const items = ui.open(.{ .classes = classes(&.{"list"}) });
        defer ui.close(items);
        for (props.items, 0..) |words, i| item(ui, i, words);
        for (0..list.added) |i| {
            var buffer: [32]u8 = undefined;
            item(ui, props.items.len + i, std.mem.print(&buffer, "Added item {d}", .{i + 1}) catch unreachable);
        }
    }

    fn item(ui: *zui.Ui, index: usize, words: []const u8) void {
        const p = ui.openParagraph(.{ .id = .index(index), .classes = classes(&.{"item"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write(words, .{});
    }
};
