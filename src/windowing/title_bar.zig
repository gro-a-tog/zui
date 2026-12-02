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

const Theme = @import("../theme.zig").Theme;
const Ui = @import("../Ui.zig");
const Tape = @import("../Tape.zig");
const icon = @import("../icon.zig");
const style = @import("../style.zig");
const windowing = @import("../windowing.zig");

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
        if (ui.dragged(bar)) |drag| {
            if (drag.phase == .start) windowing.startMove(ui);
        }
        if (ui.clicked(bar)) |click| switch (click.button) {
            .right => if (now.controls.window_menu) windowing.showMenu(ui, click.position),
            .left => if (click.count == 2 and canMaximize(ui, now)) windowing.setMaximized(ui, !now.maximized),
            .middle => {},
        };

        {
            const label = ui.open(.{ .id = .named("title"), .width = .fill, .clip = true, .classes = &.{.named("zui-title")} });
            defer ui.close(label);
            ui.write(windowing.title(ui), .{ .weight = .semibold, .overflow = .ellipsis });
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
