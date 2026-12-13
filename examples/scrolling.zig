//! Opens one window that shows how a scroll moves by itself, styled by
//! `examples/scrolling.css`.
//!
//! On the left, a virtual list of five hundred rows. Two fingers that lift
//! from a touchpad while they move leave it coasting, and it slows to rest;
//! a press, a wheel or a page key stops it. A wheel never coasts. Under the
//! list, "Glide to the end" scrolls to the last row and lets the sheet's
//! `scroll-behavior: smooth` make it a glide, and "Jump to the top" asks
//! for the first row at once, which a call can.
//!
//! On the right, a strip of cards that snaps: wherever a flick or a wheel
//! leaves it, it comes to rest with a card at its left edge. Under it, a
//! page that scrolls two lists of its own. A scroll that reaches the end of
//! the first stays there, since the sheet gives it `overscroll-behavior:
//! contain`, and one that reaches the end of the second moves the page.
//!
//! None of it runs app code: zui moves the rows and composes the frame
//! again, and a window at rest draws nothing. When the window closes it
//! logs how often the app woke, how many frames it drew, and how many
//! times a view's body ran. The virtual list runs its body as rows come
//! into view, and nothing else runs one.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;

const sheet = @embedFile("scrolling.css");

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.scrolling" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
    });
    const window = try app.openWindow(Page, .{}, .{ .title = "Scrolling" });
    var diagnostics: zui.css.Diagnostics = .{};
    try window.content.setSheet(sheet, &diagnostics);
    // An error in the sheet drops what CSS drops for it, and the rest styles
    // the window.
    for (diagnostics.errors) |dropped| std.log.warn("examples/scrolling.css:{f}", .{diagnostics.fmt(dropped)});
    try app.run();
}

const look = struct {
    const page: Color = .rgb(0x14161a);
    const panel: Color = .rgb(0x1f2430);
    const ink: Color = .rgb(0xe6e9ef);
    const muted: Color = .rgb(0x8b93a1);
    const edge: Color = .rgb(0x3e63dd);
    const even: Color = .rgb(0x262b35);
    const odd: Color = .rgb(0x343b4a);
    const button: Color = .rgb(0x3e63dd);
    const button_hover: Color = .rgb(0x5472e4);
    /// The cards of the strip, one color after another.
    const cards = [_]Color{ .rgb(0x30a46c), .rgb(0xe5484d), .rgb(0xf5a524), .rgb(0x8e4ec6) };
};

const row_count = 500;
const row_height = 40;
const card_count = 12;

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// The window: the long list with its buttons on the left, and the strip
/// of cards over the page of two lists on the right.
const Page = struct {
    pub const Props = struct {};

    pub fn render(_: *Page, ui: *zui.Ui, _: Props) !void {
        const root = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .padding = .all(24), .gap = 24, .background = look.page });
        defer ui.close(root);
        feed(ui);

        const right = ui.open(.{ .width = .fill, .height = .fill, .gap = 24 });
        defer ui.close(right);
        strip(ui);
        nested(ui);
    }
};

/// The long list, which coasts after a flick, and the two buttons that
/// scroll it.
fn feed(ui: *zui.Ui) void {
    const column = ui.open(.{ .width = .{ .fixed = 400 }, .height = .fill, .gap = 12 });
    defer ui.close(column);
    title(ui, "Five hundred rows: flick, then press to stop");

    const list = ui.scrollList(.named("feed"), .{
        .count = row_count,
        .row_height = row_height,
        .box = .{ .classes = classes(&.{"feed"}), .width = .fill, .height = .fill, .border = .{ .widths = .all(2), .color = look.edge }, .radius = .all(8) },
    });
    for (list.first..list.end) |i| {
        const row = ui.open(.{
            .id = .index(i),
            .direction = .row,
            .width = .fill,
            .height = .{ .fixed = row_height },
            .padding = .symmetric(16, 0),
            .align_cross = .center,
            .background = if (i % 2 == 0) look.even else look.odd,
        });
        ui.print("Row {d}", .{i + 1}, .{ .size = 16, .color = look.ink });
        ui.close(row);
    }
    ui.close(list.node);

    const buttons = ui.open(.{ .direction = .row, .width = .fill, .gap = 12 });
    defer ui.close(buttons);
    // The sheet's `scroll-behavior` makes the first a glide, and the call
    // itself makes the second a jump.
    if (button(ui, "end", "Glide to the end")) ui.scrollToRow(list, row_count - 1);
    if (button(ui, "top", "Jump to the top")) ui.scrollToRowWith(list, 0, .{ .behavior = .instant });
}

/// The strip of cards, which rests on a card.
fn strip(ui: *zui.Ui) void {
    title(ui, "Twelve cards: the strip rests on a card");
    const cards = ui.scroll(.{
        .id = .named("strip"),
        .classes = classes(&.{"strip"}),
        .direction = .row,
        .width = .fill,
        .height = .{ .fixed = 180 },
        .padding = .all(16),
        .gap = 16,
        .background = look.panel,
        .radius = .all(8),
    });
    defer ui.close(cards);
    for (0..card_count) |i| {
        const card = ui.open(.{
            .id = .index(i),
            .classes = classes(&.{"card"}),
            .width = .{ .fixed = 260 },
            .height = .fill,
            .padding = .all(16),
            .background = look.cards[i % look.cards.len],
            .radius = .all(8),
        });
        ui.print("Card {d}", .{i + 1}, .{ .size = 22, .color = look.ink });
        ui.close(card);
    }
}

/// The page that scrolls two lists: the first keeps a scroll that reached
/// its end, and the second passes it on to the page.
fn nested(ui: *zui.Ui) void {
    title(ui, "A page of two lists: the left one keeps its scroll");
    const page = ui.scroll(.{
        .id = .named("page"),
        .width = .fill,
        .height = .fill,
        .padding = .all(16),
        .gap = 16,
        .background = look.panel,
        .radius = .all(8),
    });
    defer ui.close(page);
    {
        const lists = ui.open(.{ .direction = .row, .width = .fill, .gap = 16 });
        defer ui.close(lists);
        short(ui, "kept", classes(&.{"kept"}), "Kept {d}");
        short(ui, "passed", &.{}, "Passed on {d}");
    }
    for (0..12) |i| {
        const line = ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = row_height }, .padding = .symmetric(16, 0), .align_main = .center, .background = if (i % 2 == 0) look.even else look.odd });
        ui.print("The page goes on: line {d}", .{i + 1}, .{ .size = 16, .color = look.muted });
        ui.close(line);
    }
}

/// A list of twenty rows, 160 high, with `class` for the sheet.
fn short(ui: *zui.Ui, comptime name: []const u8, class: []const zui.Tape.Class, comptime fmt: []const u8) void {
    const list = ui.scroll(.{
        .id = .named(name),
        .classes = class,
        .width = .fill,
        .height = .{ .fixed = 160 },
        .border = .{ .widths = .all(2), .color = look.edge },
        .radius = .all(6),
    });
    defer ui.close(list);
    for (0..20) |i| {
        const row = ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = row_height }, .padding = .symmetric(16, 0), .align_main = .center, .background = if (i % 2 == 0) look.even else look.odd });
        ui.print(fmt, .{i + 1}, .{ .size = 16, .color = look.ink });
        ui.close(row);
    }
}

/// A line of text over a part of the window.
fn title(ui: *zui.Ui, text: []const u8) void {
    ui.print("{s}", .{text}, .{ .size = 15, .color = look.muted });
}

/// A button that reads `label`, and whether a click just landed on it.
fn button(ui: *zui.Ui, comptime name: []const u8, label: []const u8) bool {
    const node = ui.open(.{
        .id = .named(name),
        .width = .fill,
        .height = .{ .fixed = 44 },
        .align_main = .center,
        .align_cross = .center,
        .radius = .all(8),
        .background = look.button,
        .hover = .{ .background = look.button_hover },
        .clickable = true,
    });
    defer ui.close(node);
    ui.print("{s}", .{label}, .{ .size = 16, .color = look.ink });
    return ui.wasClicked(node);
}
