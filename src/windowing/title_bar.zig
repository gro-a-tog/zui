//! The title bar zui draws when the window's decorations are its own: the
//! window's title, and a button for each of minimize, maximize and close
//! that the compositor's `wm_capabilities` allows. A drag of the bar moves
//! the window with `xdg_toplevel.move`, a double click maximizes it or
//! gives it back its size, and a right click opens the compositor's window
//! menu with `show_window_menu`.
//!
//! It is a view, so it runs again only when what it reads changes: the
//! window's state and title, which it asks of `windowing`, and the theme in
//! its props. A sheet styles it through its classes: `zui-title-bar`,
//! `zui-title`, `zui-title-button` and each button's own, such as
//! `zui-title-close`, and `zui-backdrop` on the bar while the window is not
//! the one its user works in, as GTK names that state.
//!
//! An app that draws its own title bar opens its window with `title_bar =
//! .app`. zui then draws only the edges that resize the window around the
//! root, and the app's bar behaves as zui's does where its body hands the
//! bar's element to `TitleBar.drive`, as gpui leaves a client-decorated
//! window's title bar to the app and gives it `start_window_move` and
//! `show_window_menu`.

const Theme = @import("../theme.zig").Theme;
const Ui = @import("../Ui.zig");
const Tape = @import("../Tape.zig");
const icon = @import("../icon.zig");
const style = @import("../style.zig");
const windowing = @import("../windowing.zig");

/// Who draws the title bar of a window whose decorations are client side.
pub const Owner = enum {
    zui,
    /// The root's body draws one of its own, or none.
    app,
};

/// Whether a change of the window's state from `last` to `next` shows or
/// hides what the framed root declares: the title bar and the edges while
/// the decorations are zui's, and the edges alone where the window stops
/// or starts floating, since a maximized window does not resize.
pub fn reframes(last: windowing.State, next: windowing.State) bool {
    if (last.isFramed() != next.isFramed()) return true;
    return next.isFramed() and last.isFloating() != next.isFloating();
}

/// The view. It keeps no state of its own.
pub const TitleBar = struct {
    pub const Props = struct {
        theme: Theme,
    };

    /// The height of the bar in logical pixels.
    pub const height = 34;

    pub fn render(_: *TitleBar, ui: *Ui, props: Props) !void {
        const theme = props.theme;
        const now = windowing.state(ui);
        const is_active = now.activated;
        const bar = ui.open(.{
            .id = .named("bar"),
            .direction = .row,
            .width = .fill,
            .height = .{ .fixed = height },
            .padding = .{ .left = theme.spacing.medium, .right = theme.spacing.smallest },
            .gap = theme.spacing.smallest,
            .align_cross = .center,
            .background = if (is_active) theme.surface.rest else theme.background,
            .border = .{ .widths = .{ .bottom = 1 }, .color = theme.border.rest },
            .clickable = true,
            .draggable = true,
            .classes = if (is_active) &.{.named("zui-title-bar")} else &.{ .named("zui-title-bar"), .named("zui-backdrop") },
        });
        defer ui.close(bar);
        // The title and the buttons' glyphs take this, and a button's hover
        // look recolors its glyph.
        ui.styleText(.{ .size = theme.type_scale.body, .color = if (is_active) theme.text.primary else theme.text.muted });
        drive(ui, bar);

        {
            const label = ui.open(.{ .id = .named("title"), .width = .fill, .clip = true, .classes = &.{.named("zui-title")} });
            defer ui.close(label);
            ui.write(windowing.title(ui), .{ .weight = .semibold, .overflow = .ellipsis, .wrap = .none });
        }

        if (now.controls.minimize) {
            const node = button(ui, .named("minimize"), .named("zui-title-minimize"), theme, false);
            defer ui.close(node);
            ui.icon(icon.set.minus, .{ .size = 16 });
            if (ui.wasClicked(node)) windowing.minimize(ui);
        }
        if (canMaximize(ui, now)) {
            const node = button(ui, .named("maximize"), .named("zui-title-maximize"), theme, false);
            defer ui.close(node);
            maximizeGlyph(ui, theme, now.maximized);
            if (ui.wasClicked(node)) windowing.setMaximized(ui, !now.maximized);
        }
        {
            const node = button(ui, .named("close"), .named("zui-title-close"), theme, true);
            defer ui.close(node);
            ui.icon(icon.set.close, .{ .size = 16 });
            if (ui.wasClicked(node)) windowing.requestClose(ui);
        }
    }

    /// Makes `bar`, an element its caller declared clickable and draggable,
    /// behave as zui's title bar does: a drag moves the window, a double
    /// click maximizes it or gives it back its size, and a right click opens
    /// the compositor's window menu where the compositor has one. It reads
    /// the window's state, so the body that calls it runs again when the
    /// state changes.
    pub fn drive(ui: *Ui, bar: Ui.Node) void {
        const now = windowing.state(ui);
        if (ui.dragged(bar)) |drag| {
            if (drag.phase == .start) windowing.startMove(ui);
        }
        if (ui.clicked(bar)) |click| switch (click.button) {
            .right => if (now.controls.window_menu) windowing.showMenu(ui, click.position),
            .left => if (click.count == 2 and canMaximize(ui, now)) windowing.setMaximized(ui, !now.maximized),
            .middle => {},
        };
    }
};

/// Whether the bar offers to maximize the window: the compositor lets it,
/// and the user may resize it.
fn canMaximize(ui: *const Ui, now: windowing.State) bool {
    return now.controls.maximize and ui.core.shell.is_resizable;
}

/// Opens one of the bar's buttons, which its caller fills and closes. A
/// close button turns the danger color under the pointer.
fn button(ui: *Ui, id: Tape.Id, class: Tape.Class, theme: Theme, is_close: bool) Ui.Node {
    const hover: style.Look = if (is_close)
        .{ .background = theme.danger.rest, .color = theme.text.on_danger }
    else
        .{ .background = theme.surface.hover };
    const active: style.Look = if (is_close)
        .{ .background = theme.danger.pressed, .color = theme.text.on_danger }
    else
        .{ .background = theme.surface.pressed };
    return ui.open(.{
        .id = id,
        .width = .{ .fixed = 30 },
        .height = .{ .fixed = 26 },
        .align_main = .center,
        .align_cross = .center,
        .radius = .all(theme.radii.small),
        .hover = hover,
        .active = active,
        .clickable = true,
        .cursor = .default,
        .classes = &.{ .named("zui-title-button"), class },
    });
}

/// A square for maximize, and two that overlap for giving the window its
/// size back, drawn as outlines in the text color.
fn maximizeGlyph(ui: *Ui, theme: Theme, is_maximized: bool) void {
    const color = theme.text.primary;
    if (!is_maximized) {
        ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .border = .{ .widths = .all(1.5), .color = color } }));
        return;
    }
    const pair = ui.open(.{ .width = .{ .fixed = 12 }, .height = .{ .fixed = 12 }, .position = .relative });
    defer ui.close(pair);
    ui.close(ui.open(.{ .width = .{ .fixed = 9 }, .height = .{ .fixed = 9 }, .position = .absolute, .inset = &restore_back, .border = .{ .widths = .all(1.5), .color = color } }));
    ui.close(ui.open(.{ .width = .{ .fixed = 9 }, .height = .{ .fixed = 9 }, .position = .absolute, .inset = &restore_front, .border = .{ .widths = .all(1.5), .color = color } }));
}

const restore_back: style.Inset = .{ .top = .{ .fixed = 0 }, .left = .{ .fixed = 3 } };
const restore_front: style.Inset = .{ .top = .{ .fixed = 3 }, .left = .{ .fixed = 0 } };

const std = @import("std");
const testing = std.testing;
const input = @import("../input.zig");
const TestWindow = @import("../testing.zig").Window;

/// A root that fills the window with one clickable box, as an app's would.
const Page = struct {
    pub const Props = struct {};

    pub fn render(_: *Page, ui: *Ui, _: Props) !void {
        const body = ui.open(.{ .id = .named("page"), .width = .fill, .height = .fill, .clickable = true });
        ui.close(body);
    }
};

/// A root that draws a title bar of its own, 40 high, and hands it to
/// `TitleBar.drive`.
const OwnBar = struct {
    pub const Props = struct { runs: *u32 };

    pub fn render(_: *OwnBar, ui: *Ui, props: Props) !void {
        if (ui.mode == .render) props.runs.* += 1;
        const bar = ui.open(.{ .id = .named("own_bar"), .width = .fill, .height = .{ .fixed = 40 }, .clickable = true, .draggable = true });
        TitleBar.drive(ui, bar);
        ui.close(bar);
        ui.close(ui.open(.{ .id = .named("page"), .width = .fill, .height = .fill }));
    }
};

fn move(window: *TestWindow, x: f32, y: f32) !void {
    try window.dispatch(.{ .pointer_move = .{ .x = x, .y = y } });
}

fn press(window: *TestWindow, x: f32, y: f32, pressed: bool) !void {
    try window.dispatch(.{ .pointer_button = .{ .position = .{ .x = x, .y = y }, .button = .left, .pressed = pressed } });
}

fn setState(window: *TestWindow, state: windowing.State) !void {
    try window.dispatch(.{ .state = state });
    try window.frame();
}

test "a maximized or tiled window has no edges, so the pointer shows no resize shape at its side and a drag there resizes nothing" {
    // With the app's title bar no body reads the state, so only the change
    // of what the frame declares runs the root again.
    for ([_]Owner{ .zui, .app }) |owner| try expectNoEdgesUnlessFloating(owner);
}

fn expectNoEdgesUnlessFloating(owner: Owner) !void {
    var window: TestWindow = try .init(testing.allocator, testing.io, windowing.Framed(Page), .{}, .{ .size = .{ .w = 400, .h = 300 } });
    defer window.deinit();
    window.core.shell.title_bar = owner;
    try setState(&window, .{ .decorations = .client, .activated = true });
    try move(&window, 399, 150);
    try testing.expectEqual(.e_resize, window.core.pointer.shape);
    try move(&window, 200, 150);
    try testing.expectEqual(.default, window.core.pointer.shape);

    for ([_]windowing.State{ .{ .maximized = true }, .{ .tiled_right = true } }) |kept| {
        var state = kept;
        state.decorations = .client;
        try setState(&window, state);
        try move(&window, 399, 150);
        try testing.expectEqual(.default, window.core.pointer.shape);
        try press(&window, 399, 150, true);
        try move(&window, 420, 150);
        try press(&window, 420, 150, false);
        try testing.expectEqual(null, window.core.shell.asked.resize);
        try move(&window, 200, 150);
    }

    // Floating again, the window has its edges again.
    try setState(&window, .{ .decorations = .client });
    try move(&window, 399, 150);
    try testing.expectEqual(.e_resize, window.core.pointer.shape);
}

test "a window whose app draws the title bar gets zui's edges and no bar of zui's, and the app's bar moves and maximizes it" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, windowing.Framed(OwnBar), .{ .runs = &runs }, .{ .size = .{ .w = 400, .h = 300 } });
    defer window.deinit();
    window.core.shell.title_bar = .app;
    try setState(&window, .{ .decorations = .client, .activated = true });
    // The root mounts no view: zui's title bar is a view of its own.
    try testing.expectEqual(1, window.core.views.len);
    try move(&window, 399, 150);
    try testing.expectEqual(.e_resize, window.core.pointer.shape);

    // A drag of the app's bar asks for a move once it has gone far enough.
    try move(&window, 100, 20);
    try press(&window, 100, 20, true);
    try move(&window, 140, 30);
    try testing.expect(window.core.shell.asked.move);
    try press(&window, 140, 30, false);
    window.core.shell.asked = .{};

    // A double click asks to maximize.
    for (0..2) |_| {
        try press(&window, 100, 20, true);
        try press(&window, 100, 20, false);
    }
    try testing.expectEqual(true, window.core.shell.asked.maximized);
    try window.frame();

    // The state it reads changes, and the body runs again for it.
    const before = runs;
    try setState(&window, .{ .decorations = .client, .maximized = true });
    try testing.expect(runs > before);
}

test reframes {
    const floating: windowing.State = .{ .decorations = .client };
    try testing.expect(reframes(floating, .{ .decorations = .client, .maximized = true }));
    try testing.expect(reframes(floating, .{}));
    try testing.expect(!reframes(floating, .{ .decorations = .client, .activated = true }));
    // Under the compositor's decorations zui draws nothing to change.
    try testing.expect(!reframes(.{}, .{ .maximized = true }));
    _ = input;
}
