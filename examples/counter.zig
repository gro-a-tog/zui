//! Opens one window with a label that reads "Clicked N times" and a button
//! under it that adds one to N. It is the first call site of
//! `docs/design.md`, "Usage", made to run.
//!
//! The button is a function over `*Ui`, and its looks are data: the pointer
//! on it, a press, and the keyboard's focus each paint it another way and
//! run no app code. Tab moves the focus to it, and Enter or Space then
//! clicks it through the default keymap.
//!
//! When the window closes it logs how often the app woke, how many frames it
//! drew, and how many times a view's body ran, which is how a hover shows
//! that it ran nothing.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.counter" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
    });
    _ = try app.openWindow(Counter, .{}, .{ .title = "Counter" });
    try app.run();
}

const page: Color = .rgb(0x14161a);
const ink: Color = .rgb(0xe6e9ef);

/// The colors of a button: at rest, under the pointer, pressed, and the edge
/// it shows while it has the focus.
const look = struct {
    const fill: Color = .rgb(0x3e63dd);
    const hover: Color = .rgb(0x30a46c);
    const pressed: Color = .rgb(0xe5484d);
    const focus_edge: Color = .rgb(0xf5a524);
};

/// The window: the label above the button, in the middle.
const Counter = struct {
    count: u32 = 0,

    pub const Props = struct {};

    pub fn render(self: *Counter, ui: *zui.Ui, _: Props) !void {
        const root = ui.open(.{
            .width = .fill,
            .height = .fill,
            .align_main = .center,
            .align_cross = .center,
            .gap = 12,
            .background = page,
        });
        defer ui.close(root);
        ui.print("Clicked {d} times", .{self.count}, .{ .size = 18, .color = ink });
        if (button(ui, "Increment", .{ .id = .named("increment") })) self.count += 1;
    }
};

/// What a button takes beside its label.
pub const ButtonOptions = struct {
    /// Tells the button from its siblings across frames, which a button
    /// needs because it is clickable.
    id: zui.Tape.Id,
};

/// Declares a button that reads `label`, and returns whether this run of
/// the body is for a click on it.
pub fn button(ui: *zui.Ui, label: []const u8, options: ButtonOptions) bool {
    const node = ui.open(.{
        .id = options.id,
        .padding = .symmetric(16, 8),
        .background = look.fill,
        .border = .{ .widths = .all(3), .color = look.fill },
        .radius = .all(6),
        .hover = .{ .background = look.hover, .border_color = look.hover },
        .active = .{ .background = look.pressed, .border_color = look.pressed },
        .focus = .{ .border_color = look.focus_edge },
        .clickable = true,
        .focusable = true,
    });
    defer ui.close(node);
    ui.write(label, .{ .size = 16, .color = ink });
    return ui.wasClicked(node);
}
