//! A program that goes on when its window closes, as a chat client does.
//!
//! It takes the name `dev.zui.background` on the session bus. A second
//! launch finds the first, hands it its arguments and ends, and the first
//! shows the link it was handed and raises its window. The desktop file
//! beside this one, `background/dev.zui.background.desktop`, makes the
//! program the handler of links that start with `zui-background:`, so a
//! click on one anywhere is such a launch.
//!
//! "Close to the background" closes the window and the program stays.
//! Three seconds later a timer of the app's own, which no window keeps,
//! shows a notification with two buttons. "Open" opens the window again,
//! with the token the desktop sent so that the compositor raises it, and
//! "Quit" ends the program. With no window open the loop sleeps in the
//! platform, and only the timer, a launch and the notification wake it.
//!
//! The three buttons of the middle row keep a secret in the desktop's
//! keyring, read it back and forget it. The answer comes to the app as an
//! event, so no body waits for the keyring. The window says what came back
//! and never shows the secret, which is made up.
//!
//! The loop is `App.poll` and `App.takeEvent` by hand, where most programs
//! call `App.runWith`, since it also starts the timer when the last window
//! has closed. Each line the program logs says one thing that reached it.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;
const desktop = zui.desktop;
const App = zui.App(Native);

const app_id = "dev.zui.background";
const log = std.log.scoped(.background);

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var app: App = try .init(init.gpa, init.io, .{ .app_id = app_id });
    defer app.deinit();
    defer log.info("{d} wakeups, {d} frames", .{ app.stats.wakeups, app.stats.frames });
    app.is_staying = true;
    // The answer is the first event: this launch is the program, or it
    // handed its arguments to the one that runs and ends here.
    try app.ask(.none, .{ .claim = .{ .id = app_id, .arguments = args[1..] } });

    var program: Program = .{};
    while (app.isRunning()) {
        try app.poll(.none);
        while (app.takeEvent()) |taken| {
            var event = taken;
            defer event.deinit(init.gpa);
            try program.handle(&app, &event);
        }
        try program.remindLater(&app);
    }
}

const reminder: zui.Tape.Id = .named("reminder");
const reminder_delay: std.Io.Duration = .fromSeconds(3);
const notification_id = "still-running";

/// The secret the example keeps, which is made up, and what it is filed
/// under.
const made_up_secret = "zui-example-not-a-real-secret";
const secret_label = "zui background example";
const secret_attributes = [_]desktop.Secret.Attribute{
    .{ .name = "application", .value = app_id },
    .{ .name = "account", .value = "example" },
};

/// What the program knows outside its window, which the window's body
/// reads.
const Program = struct {
    state: State = .{},
    /// Whether a window was open at the last turn of the loop.
    has_window: bool = false,
    /// Whether the notification was asked for and not yet taken down.
    is_notified: bool = false,

    /// Takes one event of the app.
    fn handle(program: *Program, app: *App, event: *const desktop.Event) !void {
        const state = &program.state;
        switch (event.*) {
            .activate => |activation| {
                state.launches += 1;
                if (activation.err) |err| {
                    log.info("runs alone, since the name could not be taken: {t}", .{err});
                    state.setNote("Runs alone: {t}", .{err});
                }
                if (activation.uris.count() != 0) state.setLink(activation.uris.first());
                log.info("launch {d} with {d} links and the token '{s}'", .{ state.launches, activation.uris.count(), activation.token });
                try program.show(app, activation.token);
            },
            .handed_over => log.info("another instance runs and took the arguments", .{}),
            .timer => |id| if (id == reminder and app.windows.items.len == 0) {
                log.info("the reminder is due", .{});
                program.is_notified = true;
                try app.ask(.none, .{ .notify = .{
                    .id = notification_id,
                    .title = "Background still runs",
                    .body = "Its window is closed.",
                    .icon = "dialog-information",
                    .default_action = "open",
                    .buttons = &.{ .{ .label = "Open", .action = "open" }, .{ .label = "Quit", .action = "quit" } },
                } });
            },
            .woken => {},
            .notification => |acted| {
                log.info("notification {s}: {s} with the token '{s}'", .{ acted.id, acted.action, acted.token });
                if (std.mem.eql(u8, acted.action, "quit")) return app.quit();
                state.opened_from_notification += 1;
                try program.show(app, acted.token);
            },
            .notification_failed => |failed| {
                log.info("no notification {s}: {t}", .{ failed.id, failed.err });
                program.is_notified = false;
                state.setNote("No notification: {t}", .{failed.err});
                // Nothing would bring the window back, so it comes back.
                try program.show(app, "");
            },
            .secret => |answered| {
                state.secret = switch (answered.result) {
                    .stored => .stored,
                    .found => |bytes| if (std.mem.eql(u8, bytes, made_up_secret)) .read_back else .differs,
                    .missing => .missing,
                    .deleted => .deleted,
                    .failed => |err| failed: {
                        state.setNote("No secret: {t}", .{err});
                        break :failed .failed;
                    },
                };
                log.info("secret: {t}", .{state.secret});
                if (app.windows.items.len != 0) app.windows.items[0].invalidate();
            },
        }
    }

    /// Opens the window, or raises the one that is open and has it read
    /// the state again.
    fn show(program: *Program, app: *App, token: []const u8) !void {
        if (app.windows.items.len == 0) {
            const window = try app.openWindow(Panel, .{ .state = &program.state }, .{ .title = "Background" });
            try window.activate(token);
        } else {
            const window = app.windows.items[0];
            window.invalidate();
            try window.activate(token);
        }
        program.has_window = true;
        app.cancelTimer(reminder);
        if (program.is_notified) try app.ask(.none, .{ .withdraw = notification_id });
        program.is_notified = false;
    }

    /// Starts the reminder when the last window has closed since the turn
    /// before.
    fn remindLater(program: *Program, app: *App) !void {
        if (!program.has_window or app.windows.items.len != 0) return;
        program.has_window = false;
        if (!app.isRunning()) return;
        log.info("the window closed, and the program stays", .{});
        try app.runAfter(reminder, reminder_delay);
    }
};

/// What the window shows.
const State = struct {
    launches: u32 = 0,
    opened_from_notification: u32 = 0,
    link_buffer: [256]u8 = undefined,
    link_len: usize = 0,
    note_buffer: [96]u8 = undefined,
    note_len: usize = 0,
    secret: enum { unasked, stored, read_back, differs, missing, deleted, failed } = .unasked,

    /// Keeps `uri`, cut where the buffer ends.
    fn setLink(state: *State, uri: []const u8) void {
        state.link_len = @min(uri.len, state.link_buffer.len);
        @memcpy(state.link_buffer[0..state.link_len], uri[0..state.link_len]);
    }

    fn setNote(state: *State, comptime fmt: []const u8, args: anytype) void {
        const text = std.mem.print(&state.note_buffer, fmt, args) catch &state.note_buffer;
        state.note_len = text.len;
    }
};

const page: Color = .rgb(0x14161a);
const ink: Color = .rgb(0xe6e9ef);
const faint: Color = .rgb(0x9aa2af);

/// The colors of a button: at rest, under the pointer, pressed, and the
/// edge it shows while it has the focus.
const look = struct {
    const fill: Color = .rgb(0x3e63dd);
    const hover: Color = .rgb(0x30a46c);
    const pressed: Color = .rgb(0xe5484d);
    const focus_edge: Color = .rgb(0xf5a524);
};

/// The window: what the program was opened with, what the keyring said,
/// and the buttons.
const Panel = struct {
    pub const Props = struct { state: *const State };

    pub fn render(_: *Panel, ui: *zui.Ui, props: Props) !void {
        const state = props.state;
        const root = ui.open(.{
            .width = .fill,
            .height = .fill,
            .align_main = .center,
            .align_cross = .center,
            .gap = 14,
            .background = page,
        });
        defer ui.close(root);
        ui.write("Background", .{ .size = 28, .color = ink });
        if (state.link_len == 0) {
            ui.write("Opened with no link", .{ .size = 18, .color = faint });
        } else {
            ui.print("Opened with {s}", .{state.link_buffer[0..state.link_len]}, .{ .size = 18, .color = ink });
        }
        ui.print("{d} launches, {d} times from the notification", .{ state.launches, state.opened_from_notification }, .{ .size = 16, .color = faint });
        ui.write(switch (state.secret) {
            .unasked => "The keyring was not asked",
            .stored => "The secret is stored",
            .read_back => "Read back the secret that was stored",
            .differs => "Read back another secret than was stored",
            .missing => "The keyring has no such secret",
            .deleted => "The secret is forgotten",
            .failed => "The keyring did not answer",
        }, .{ .size = 16, .color = ink });
        if (state.note_len != 0) ui.write(state.note_buffer[0..state.note_len], .{ .size = 16, .color = look.focus_edge });

        const secrets = ui.open(.{ .id = .named("secrets"), .direction = .row, .gap = 8 });
        if (button(ui, "Store a secret", .named("store"))) {
            ui.storeSecret(.named("secret"), .{ .label = secret_label, .attributes = &secret_attributes, .bytes = made_up_secret });
        }
        if (button(ui, "Read it back", .named("read"))) ui.lookupSecret(.named("secret"), &secret_attributes);
        if (button(ui, "Forget it", .named("forget"))) ui.deleteSecret(.named("secret"), &secret_attributes);
        ui.close(secrets);

        const life = ui.open(.{ .id = .named("life"), .direction = .row, .gap = 8 });
        if (button(ui, "Close to the background", .named("background"))) zui.windowing.close(ui);
        if (button(ui, "Quit", .named("quit"))) ui.quit();
        ui.close(life);
    }
};

/// Declares a button that reads `label`, and returns whether this run of
/// the body is for a click on it.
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
