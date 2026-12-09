//! State that elements keep and rectangles that bodies read, in a window of
//! components: three disclosures that each keep whether they are open with
//! `Ui.elementState`, a popover that stands under its anchor by the
//! anchor's rectangle from `Ui.elementRect`, and a long list in a scroll
//! container, whose overlay scrollbar shows while it scrolls and fades a
//! second after.
//!
//! Near the list's right edge the bar widens and shows its track, a press
//! on the track pages, and a drag of the thumb scrolls. A drag across the
//! rows selects them, and held past the list's edge it scrolls the list,
//! faster the farther the pointer goes. Neither the bar's fade nor its
//! thumb's drag runs a body, and each step of the autoscroll that moves the
//! list tells the drag where the pointer is, which runs this body alone, so
//! that the selection grows while the list scrolls.
//!
//! The button `Counters` logs the app's counters as the frames before the
//! click left them, so that two clicks around an action show how many
//! bodies it ran: the second shows one more body in event passes, the click
//! of the first, and nothing else when the action ran none.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Ui = zui.Ui;
const Color = zui.geometry.Color;
const log = std.log.scoped(.component);
/// The app's counters, which the window reads through its props.
const Stats = @FieldType(zui.App(Native), "stats");

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.component" });
    defer app.deinit();
    defer logCounters(&app.stats);
    _ = try app.openWindow(Page, .{ .stats = &app.stats }, .{ .title = "Components", .size = .{ .w = 960, .h = 600 } });
    try app.run();
}

fn logCounters(stats: *const Stats) void {
    log.info("{d} frames, {d} bodies rendered, {d} bodies in event passes, {d} layouts, {d} segments painted", .{
        stats.frames,
        stats.views_rendered,
        stats.event_views,
        stats.layouts,
        stats.segments_painted,
    });
}

const theme = struct {
    const page: Color = .rgb(0xf3f4f6);
    const text: Color = .rgb(0x111827);
    const muted: Color = .rgb(0x4b5563);
    const surface: Color = .rgb(0xffffff);
    const edge: Color = .rgb(0xd1d5db);
    const hover: Color = .rgb(0xe5e7eb);
    const accent: Color = .rgb(0x2563eb);
    const on_accent: Color = .rgb(0xffffff);
    const pop: Color = .rgb(0x1f2937);
    const row_even: Color = .rgb(0xffffff);
    const row_odd: Color = .rgb(0xf9fafb);
    const selected: Color = .rgb(0xbfdbfe);
};

/// How many rows the list holds, and how tall each is.
const rows = 200;
const row_height = 28;

const disclosures = [_]struct { id: []const u8, title: []const u8, lines: []const []const u8 }{
    .{ .id = "first", .title = "What element state is", .lines = &.{ "A value an element keeps", "from its first render", "until it goes." } },
    .{ .id = "second", .title = "Who runs when it changes", .lines = &.{"Only the view that owns it."} },
    .{ .id = "third", .title = "When it is freed", .lines = &.{ "When a render leaves", "its element out." } },
};

const Page = struct {
    /// Where the popover stands, which its element's box points at.
    popover_inset: zui.style.Inset = .{},
    /// The rows a drag selected, from the one it started on to the one
    /// the pointer last reached, or null.
    selection: ?struct { start: u32, end: u32 } = null,

    pub const Props = struct { stats: *const Stats };

    pub fn render(page: *Page, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .direction = .row, .padding = .all(16), .gap = 16, .background = theme.page });
        defer ui.close(root);
        {
            const side = ui.open(.{ .width = .{ .fixed = 320 }, .height = .fill, .gap = 10 });
            defer ui.close(side);
            ui.write("Disclosures", .{ .size = 18, .color = theme.text });
            inline for (disclosures) |each| disclosure(ui, each.id, each.title, each.lines);
            // Above the popover's anchor, so that the popover never covers it.
            if (button(ui, "Counters", .named("counters"))) logCounters(props.stats);
            page.popover(ui);
        }
        page.list(ui);
    }

    /// A button that shows a popover under itself while it is on, placed
    /// by the rectangle the button had at the last layout.
    fn popover(page: *Page, ui: *Ui) void {
        const anchor = ui.open(.{ .id = .named("anchor"), .padding = .symmetric(14, 8), .background = theme.accent, .radius = .all(6), .clickable = true });
        const is_shown = ui.elementState(bool, anchor, false);
        if (ui.wasClicked(anchor)) is_shown.set(!is_shown.get());
        ui.write(if (is_shown.get()) "Hide the popover" else "Show the popover", .{ .size = 15, .color = theme.on_accent });
        ui.close(anchor);
        if (!is_shown.get()) return;
        const rect = ui.elementRect(anchor) orelse return;
        page.popover_inset = .{ .top = .{ .fixed = rect.y + rect.h + 6 }, .left = .{ .fixed = rect.x } };
        const pop = ui.open(.{ .id = .named("popover"), .position = .fixed, .inset = &page.popover_inset, .padding = .all(10), .gap = 4, .background = theme.pop, .radius = .all(6) });
        defer ui.close(pop);
        ui.write("A popover under its anchor,", .{ .size = 14, .color = theme.on_accent });
        ui.print("placed at {d:.0}, {d:.0} by its rectangle.", .{ rect.x, rect.y + rect.h + 6 }, .{ .size = 14, .color = theme.on_accent });
    }

    /// The list of rows, which a drag selects.
    fn list(page: *Page, ui: *Ui) void {
        const container = ui.scroll(.{ .id = .named("list"), .width = .fill, .height = .fill, .background = theme.surface, .border = .{ .widths = .all(1), .color = theme.edge }, .radius = .all(6) });
        defer ui.close(container);
        for (0..rows) |i| {
            const index: u32 = @intCast(i);
            const is_selected = if (page.selection) |range| index >= @min(range.start, range.end) and index <= @max(range.start, range.end) else false;
            const row = ui.open(.{
                .id = .index(i),
                .width = .fill,
                .height = .{ .fixed = row_height },
                .padding = .symmetric(12, 6),
                .background = if (is_selected) theme.selected else if (i % 2 == 0) theme.row_even else theme.row_odd,
                .draggable = true,
            });
            defer ui.close(row);
            if (ui.dragged(row)) |drag| {
                // The row under the pointer, from where it is in the row
                // the drag started on, which the scroll moved with the rest.
                const reached = @as(f32, @floatFromInt(index)) + @floor(drag.local.position.y / row_height);
                page.selection = .{ .start = index, .end = @intFromFloat(std.math.clamp(reached, 0, rows - 1)) };
            }
            ui.print("Row {d}", .{i + 1}, .{ .size = 14, .color = if (is_selected) theme.text else theme.muted });
        }
    }
};

/// A disclosure: a header that opens and closes it, and its lines while it
/// is open, which the disclosure's own element keeps.
fn disclosure(ui: *Ui, comptime id: []const u8, title: []const u8, lines: []const []const u8) void {
    const box = ui.open(.{ .id = .named(id), .width = .fill, .padding = .all(8), .gap = 6, .background = theme.surface, .border = .{ .widths = .all(1), .color = theme.edge }, .radius = .all(6) });
    defer ui.close(box);
    const is_open = ui.elementState(bool, box, false);
    const header = ui.open(.{ .id = .named("header"), .width = .fill, .direction = .row, .gap = 8, .padding = .all(4), .radius = .all(4), .clickable = true, .hover = .{ .background = theme.hover } });
    if (ui.wasClicked(header)) is_open.set(!is_open.get());
    ui.write(if (is_open.get()) "-" else "+", .{ .size = 15, .color = theme.accent });
    ui.write(title, .{ .size = 15, .color = theme.text });
    ui.close(header);
    if (!is_open.get()) return;
    for (lines) |line| ui.write(line, .{ .size = 14, .color = theme.muted });
}

fn button(ui: *Ui, label: []const u8, id: zui.Tape.Id) bool {
    const node = ui.open(.{ .id = id, .padding = .symmetric(14, 8), .background = theme.surface, .border = .{ .widths = .all(1), .color = theme.edge }, .radius = .all(6), .hover = .{ .background = theme.hover }, .clickable = true });
    defer ui.close(node);
    ui.write(label, .{ .size = 15, .color = theme.text });
    return ui.wasClicked(node);
}
