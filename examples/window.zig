//! Opens one window that shows what zui knows of its place on the desktop,
//! and lets a person control it: its title, its state as the compositor
//! last configured it, who draws its decorations, and the displays the
//! compositor has, with the ones the window is on marked.
//!
//! F toggles fullscreen, M maximized, T gives the window a new title, A asks
//! for attention, and D marks a document as having unsaved changes. While it
//! has them, a request to close the window, from the compositor, from zui's
//! title bar or from Ctrl+W, keeps it open once and drops the changes; the
//! next request closes it, as an app asks to save first.
//!
//! With `--zui-decorations` it asks for decorations that zui draws: a title
//! bar whose drag moves the window, whose double click maximizes it, whose
//! right click opens the compositor's window menu, and whose buttons
//! minimize, maximize and close it.
//!
//! It prints a line that starts with `window-control:` for each change it
//! sees: the state, the title, the displays, and what became of a close.

const std = @import("std");
const Io = std.Io;
const zui = @import("zui");
const Native = @import("native");
const windowing = zui.windowing;
const Theme = zui.theme.Theme;

const actions = struct {
    const fullscreen: zui.input.Action = .named("example.fullscreen");
    const maximize: zui.input.Action = .named("example.maximize");
    const title: zui.input.Action = .named("example.title");
    const attention: zui.input.Action = .named("example.attention");
    const dirty: zui.input.Action = .named("example.dirty");
    const close: zui.input.Action = .named("example.close");
};

const keymap = zui.input.default_keymap ++ zui.input.keymap(.{
    .{ "f", actions.fullscreen },
    .{ "m", actions.maximize },
    .{ "t", actions.title },
    .{ "a", actions.attention },
    .{ "d", actions.dirty },
    .{ "ctrl+w", actions.close },
});

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const is_zui = args.len == 2 and std.mem.eql(u8, args[1], "--zui-decorations");
    if (args.len > 2 or (args.len == 2 and !is_zui)) std.process.fatal("usage: example-window [--zui-decorations]", .{});

    var stdout_buffer: [1024]u8 = undefined;
    var stdout = Io.File.stdout().writerStreaming(init.io, &stdout_buffer);
    const out = &stdout.interface;

    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.window" });
    defer app.deinit();
    _ = try app.openWindow(Control, .{ .out = out }, .{
        .title = "Window control",
        .min_size = .{ .w = 320, .h = 240 },
        .decorations = if (is_zui) .client else .server,
        .theme = theme,
        .keymap = &keymap,
    });
    try app.run();
    try out.writeAll("window-control: closed\n");
    try out.flush();
}

const theme: Theme = .dark;

const Control = struct {
    has_unsaved: bool = false,
    was_kept: bool = false,
    renames: u32 = 0,
    printed_state: ?windowing.State = null,
    printed_displays: u64 = 0,

    pub const Props = struct { out: *Io.Writer };

    pub fn render(self: *Control, ui: *zui.Ui, props: Props) !void {
        const out = props.out;
        self.react(ui, out);

        const state = windowing.state(ui);
        const displays = windowing.displays(ui);
        const on = windowing.windowDisplays(ui);
        if (ui.mode == .render) self.report(out, state, displays, on);

        const root = ui.open(.{
            .width = .fill,
            .height = .fill,
            .padding = .all(theme.spacing.large),
            .gap = theme.spacing.small,
            .background = if (self.has_unsaved) .rgb(0x3b2a12) else theme.background,
        });
        defer ui.close(root);
        const text: zui.style.Text = .{ .size = theme.type_scale.body, .color = theme.text.primary };
        const quiet: zui.style.Text = .{ .size = theme.type_scale.small, .color = theme.text.muted };
        ui.write("Window control", .{ .size = theme.type_scale.title, .weight = .semibold, .color = theme.text.primary });
        ui.print("Title: {s}", .{windowing.title(ui)}, text);
        ui.print("State: {f}", .{StateText{ .state = state }}, text);
        ui.print("Decorations: drawn by {s}", .{if (state.decorations == .client) "zui" else "the compositor"}, text);
        ui.write("Displays:", text);
        for (displays) |display| {
            ui.print("  {s}  {d}x{d} at {d}x, {d} Hz{s}", .{
                display.name,
                display.pixel_width,
                display.pixel_height,
                display.scale,
                display.refresh_millihertz / 1000,
                if (on.contains(display.id)) ", this window is on it" else "",
            }, text);
        }
        if (self.has_unsaved) ui.write("Unsaved changes: a close keeps the window open once.", text);
        if (self.was_kept) ui.write("A close was kept back, and the changes dropped. Close again to close.", text);
        ui.write("F fullscreen, M maximize, T title, A attention, D unsaved changes, Ctrl+W close", quiet);
    }

    /// Does what the event this body runs for asks.
    fn react(self: *Control, ui: *zui.Ui, out: *Io.Writer) void {
        const state = ui.core.shell.state;
        if (ui.wasAction(actions.fullscreen)) windowing.setFullscreen(ui, !state.fullscreen);
        if (ui.wasAction(actions.maximize)) windowing.setMaximized(ui, !state.maximized);
        if (ui.wasAction(actions.attention)) windowing.requestAttention(ui);
        if (ui.wasAction(actions.dirty)) self.has_unsaved = true;
        if (ui.wasAction(actions.close)) windowing.requestClose(ui);
        if (ui.wasAction(actions.title)) {
            self.renames += 1;
            var buffer: [32]u8 = undefined;
            const title = std.mem.print(&buffer, "Renamed {d}", .{self.renames}) catch unreachable;
            windowing.setTitle(ui, title);
            print(out, "window-control: title {s}\n", .{title});
        }
        if (windowing.wasCloseRequested(ui)) {
            if (self.has_unsaved) {
                windowing.keepOpen(ui);
                self.has_unsaved = false;
                self.was_kept = true;
                print(out, "window-control: close kept back\n", .{});
            } else {
                print(out, "window-control: close goes through\n", .{});
            }
        }
    }

    /// Prints the state and the displays when they differ from what it
    /// printed last.
    fn report(self: *Control, out: *Io.Writer, state: windowing.State, displays: []const windowing.Display, on: windowing.DisplaySet) void {
        if (self.printed_state != state) {
            self.printed_state = state;
            print(out, "window-control: state {f} decorations={t}\n", .{ StateText{ .state = state }, state.decorations });
        }
        var hasher: std.hash.Wyhash = .init(0);
        for (displays) |display| {
            hasher.update(display.name);
            std.hash.autoHash(&hasher, .{ display.id, display.pixel_width, display.pixel_height, display.refresh_millihertz, on.contains(display.id) });
        }
        const digest = hasher.final();
        if (digest == self.printed_displays) return;
        self.printed_displays = digest;
        for (displays) |display| {
            print(out, "window-control: display {s} {d}x{d} scale {d} refresh {d} mHz{s}\n", .{
                display.name,
                display.pixel_width,
                display.pixel_height,
                display.scale,
                display.refresh_millihertz,
                if (on.contains(display.id)) " on" else "",
            });
        }
    }
};

/// A line of output fails only when the terminal is gone, and the app then
/// has nobody to tell.
fn print(out: *Io.Writer, comptime fmt: []const u8, args: anytype) void {
    out.print(fmt, args) catch return;
    out.flush() catch {};
}

/// The states that hold, by name, or `floating` when none does.
const StateText = struct {
    state: windowing.State,

    pub fn format(text: StateText, writer: *Io.Writer) Io.Writer.Error!void {
        var any = false;
        inline for (.{ "maximized", "fullscreen", "activated", "resizing", "suspended", "tiled_left", "tiled_right", "tiled_top", "tiled_bottom" }) |name| {
            if (@field(text.state, name)) {
                if (any) try writer.writeByte(' ');
                try writer.writeAll(name);
                any = true;
            }
        }
        if (!any) try writer.writeAll("floating");
    }
};
