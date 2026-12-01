//! Call site 9 of the design: an inspector panel that slides shut and open
//! again, beside the document menu of call site 5.
//!
//! The panel starts open, 280 wide. A click on `Inspector` narrows it to
//! nothing and fades it out over 180 milliseconds that slow to a stop, and
//! a second click brings it back the same way, from wherever it is. The
//! chart inside keeps its width of 280, so the panel's clip cuts it while
//! it moves. No frame of the slide runs app code: each lays the window out
//! again from the tapes it kept and paints it. When the window closes, the
//! example logs how often the app woke, how many frames it drew, how many
//! times a view's body ran, and how many tapes were laid out and segments
//! painted, which is how the slide shows that it ran no body.
//!
//! `Workspace` is the design's own, but for what the API names otherwise:
//! a transition is a pointer to a `zui.style.Transition`, the easing is
//! CSS's `cubic-bezier(0.33, 1, 0.68, 1)` for `.out_cubic`, and the chart
//! is drawn with boxes, since zui has no canvas.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const menu = @import("menu.zig");
const Ui = zui.Ui;
const Id = zui.Tape.Id;
const Color = zui.geometry.Color;
const theme = menu.theme;
const DocMenu = menu.DocMenu;
const Document = menu.Document;

pub fn main(init: std.process.Init) !void {
    var doc: Document = .{};
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.inspector" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes, {d} layouts, {d} segments painted", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
        app.stats.layouts,
        app.stats.segments_painted,
    });
    const samples = [_]f32{ 3, 4.5, 4, 6, 5.5, 7, 6.5, 8, 7.5, 9, 8, 6, 7, 8.5, 9.5, 9 };
    _ = try app.openWindow(Workspace, .{ .doc = &doc, .samples = &samples }, .{ .title = "Inspector", .size = .{ .w = 900, .h = 460 }, .keymap = &menu.keymap });
    try app.run();
}

/// A slide and a fade of 180 milliseconds that slow to a stop, of every
/// property that moves.
const slide: zui.style.Transition = .{ .timing = .{ .eased = .{ .duration = .fromMilliseconds(180), .easing = .{ .bezier = .{ .x1 = 0.33, .y1 = 1, .x2 = 0.68, .y2 = 1 } } } } };

// 9. An animated panel. zui interpolates from the current value whenever the
// target changes, and no app code runs while it plays: each frame relays out
// `Workspace` from its kept tape and patches the panel's opacity. The chart
// inside has a fixed width, so only its placement moves.

const Workspace = struct {
    inspector_open: bool = true,
    pub const Props = struct { doc: *Document, samples: []const f32 };
    pub fn render(self: *Workspace, ui: *Ui, props: Props) !void {
        const row = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .background = theme.page });
        defer ui.close(row);
        _ = ui.mount(DocMenu, .{ .doc = props.doc }, .{ .width = .fill, .height = .fill, .padding = .all(16) });
        const panel = ui.open(.{ .id = .named("inspector"), .width = .{ .fixed = if (self.inspector_open) 280 else 0 }, .height = .fill, .opacity = if (self.inspector_open) 1 else 0, .clip = true, .background = theme.surface_alt, .transition = &slide });
        _ = ui.mount(Chart, .{ .samples = props.samples, .max = 10 }, .{ .width = .{ .fixed = 280 } });
        ui.close(panel);
        if (button(ui, "Inspector", .{ .id = .named("toggle-inspector"), .variant = .ghost })) self.inspector_open = !self.inspector_open;
    }
};

/// The samples as bars from the bottom of a box 220 high, `max` at the top,
/// under the inspector's title.
const Chart = struct {
    pub const Props = struct { samples: []const f32, max: f32 };
    pub fn render(_: *Chart, ui: *Ui, props: Props) !void {
        const column = ui.open(.{ .width = .fill, .padding = .all(20), .gap = 12 });
        defer ui.close(column);
        ui.write("Inspector", .{ .size = 18, .color = theme.text });
        ui.write("Words a day", .{ .size = 14, .color = theme.muted });
        const chart_height = 220;
        const plot = ui.open(.{ .id = .named("chart"), .direction = .row, .width = .fill, .height = .{ .fixed = chart_height }, .gap = 4, .align_cross = .end, .padding = .all(8), .radius = .all(6), .background = theme.surface });
        defer ui.close(plot);
        for (props.samples, 0..) |sample, i| {
            const height = (chart_height - 16) * std.math.clamp(sample / props.max, 0, 1);
            ui.close(ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = height }, .radius = .all(2), .background = theme.accent }));
        }
    }
};

// 4. A component is a function over `*Ui`. Variants index a comptime table.
// Interaction styles are paint-only: hover and press run no app code.

pub const Variant = enum { primary, secondary, ghost, danger };

const Look = struct { fill: Color, hover: Color, pressed: Color, edge: Color, text: Color };
const looks: std.EnumArray(Variant, Look) = .init(.{
    .primary = .{ .fill = .rgb(0x2563eb), .hover = .rgb(0x1d4ed8), .pressed = .rgb(0x1e40af), .edge = .rgb(0x1e40af), .text = .rgb(0xffffff) },
    .secondary = .{ .fill = .rgb(0xf3f4f6), .hover = .rgb(0xe5e7eb), .pressed = .rgb(0xd1d5db), .edge = .rgb(0xd1d5db), .text = .rgb(0x111827) },
    .ghost = .{ .fill = .transparent, .hover = .rgb(0xe5e7eb), .pressed = .rgb(0xd1d5db), .edge = .transparent, .text = .rgb(0x374151) },
    .danger = .{ .fill = .rgb(0xdc2626), .hover = .rgb(0xb91c1c), .pressed = .rgb(0x991b1b), .edge = .rgb(0x991b1b), .text = .rgb(0xffffff) },
});

const focus_ring: Color = .rgb(0x93c5fd);

pub const ButtonOptions = struct { id: Id = .none, variant: Variant = .secondary };
/// A push button. True on the event pass that clicked it, by pointer or by
/// the `activate` action while it has focus.
pub fn button(ui: *Ui, label: []const u8, options: ButtonOptions) bool {
    const look = looks.get(options.variant);
    const node = ui.open(.{ .id = options.id, .padding = .symmetric(12, 6), .align_cross = .center, .radius = .all(6), .background = look.fill, .border = .{ .widths = .all(1), .color = look.edge }, .hover = .{ .background = look.hover }, .active = .{ .background = look.pressed }, .focus = .{ .border_color = focus_ring }, .clickable = true, .focusable = true, .cursor = .pointer });
    defer ui.close(node);
    ui.write(label, .{ .size = 14, .color = look.text });
    return ui.wasClicked(node);
}
