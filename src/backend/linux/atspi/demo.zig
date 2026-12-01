//! A window that a screen reader can read and press: the counter of
//! `docs/design.md`, a label that reads "Clicked N times" above a button
//! that adds one to N, on the native backend with zui's AT-SPI provider.
//!
//! It is `examples/counter.zig` with two differences. The backend is the
//! native one with `Accessibility` declared, which the native backend
//! itself does not declare yet. And the button describes itself as a
//! button, which is how a tool finds it by its role.
//!
//! A tool reads it as the application `atspi-counter`, the program's name.
//! Run it inside a D-Bus session of its own, as
//! `.audit/probes/accessibility/session.sh` gives one, so that nothing
//! reaches the buses of the desktop.

const std = @import("std");
const zui = @import("zui");
const Color = zui.geometry.Color;
// The annotation is for the linter, which cannot follow a named import
// from a module that is not a program's root and would take this for a
// value.
const Native: type = @import("native");
const atspi = @import("atspi");

/// The native backend, with the provider that speaks to screen readers.
const Backend = struct {
    pub const Platform: type = Native.Platform;
    pub const Renderer: type = Native.Renderer;
    pub const Text: type = Native.Text;
    pub const Accessibility: type = atspi.Provider;
};

pub fn main(init: std.process.Init) !void {
    var app: zui.App(Backend) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.atspi-counter" });
    defer app.deinit();
    _ = try app.openWindow(Counter, .{}, .{ .title = "Counter" });
    try app.run();
}

const page: Color = .rgb(0x14161a);
const ink: Color = .rgb(0xe6e9ef);

const look = struct {
    const fill: Color = .rgb(0x3e63dd);
    const hover: Color = .rgb(0x30a46c);
    const pressed: Color = .rgb(0xe5484d);
    const focus_edge: Color = .rgb(0xf5a524);
};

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
        if (button(ui, "Increment", .named("increment"))) self.count += 1;
    }
};

/// Declares a button that reads `label`, and returns whether this run of
/// the body is for a click on it, from the pointer, the keyboard or a tool.
fn button(ui: *zui.Ui, label: []const u8, id: zui.Tape.Id) bool {
    const node = ui.open(.{
        .id = id,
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
    ui.describe(node, .{ .role = .button });
    ui.write(label, .{ .size = 16, .color = ink });
    return ui.wasClicked(node);
}
