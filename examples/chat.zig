//! Opens a chat window: messages of different heights in a list that
//! measures its rows, under a bar of buttons that explain themselves in
//! tooltips.
//!
//! The list stands at its bottom and follows its end, as a chat does: a
//! message that arrives while the list shows the last one comes in at the
//! bottom and pushes the others up. A scroll up stops that, so that a
//! person reads in peace while messages arrive, and a scroll back down to
//! the end starts it again. Messages arrive one at a time with the `Add`
//! button, the N key or the underlined link at the foot of the window, and
//! every half second while `Live` is on.
//!
//! Each button shows a tooltip once the pointer has rested on it for half a
//! second, and hides it when the pointer leaves, a button goes down or
//! Escape is pressed. The tooltip of `?` stays while the pointer is on it.
//! No body runs while a tooltip waits, and a scroll runs none unless it
//! leaves the messages the list declared. When the window closes it logs
//! how often the app woke, how many frames it drew, and how many times a
//! view's body ran, and how many messages there were.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Ui = zui.Ui;
const Color = zui.geometry.Color;

pub fn main(init: std.process.Init) !void {
    var log: Log = .{};
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.chat" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes; {d} messages", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
        log.count,
    });
    _ = try app.openWindow(Chat, .{ .log = &log }, .{ .title = "Chat", .size = .{ .w = 640, .h = 480 }, .keymap = &keymap });
    try app.run();
}

pub const actions = struct {
    pub const add = zui.input.Action.named("chat.add");
};
pub const keymap = zui.input.default_keymap ++ zui.input.keymap(.{
    .{ "n", actions.add },
});

/// The messages, which are the app's: how many there are, and whether one
/// arrives every half second.
pub const Log = struct {
    count: u32 = 40,
    is_live: bool = false,
};

const look = struct {
    const page: Color = .rgb(0x14161a);
    const bar: Color = .rgb(0x1f2430);
    const edge: Color = .rgb(0x2e333b);
    const ink: Color = .rgb(0xe6e9ef);
    const muted: Color = .rgb(0x8b93a1);
    const button: Color = .rgb(0x2b3240);
    const button_hover: Color = .rgb(0x394254);
    const live: Color = .rgb(0x30a46c);
    const link: Color = .rgb(0x7cb8ff);
    /// The bubbles of each author, in turn.
    const bubbles = [_]Color{ .rgb(0x262b35), .rgb(0x1e3a5f), .rgb(0x3b2f4a) };
    const authors = [_][]const u8{ "Ada", "Grace", "Linus" };
};

/// What the authors say, in turn: from a word to a paragraph, so that the
/// messages differ in height.
const sayings = [_][]const u8{
    "Morning!",
    "Did the build pass on master last night?",
    "It did, after the second try. The first one ran out of disk halfway through linking the tests, which is the third time this week.",
    "Ok.",
    "I moved the caches to the big drive and set the guard to clean up after every landing.",
    "Nice. How long does a cold build take now?",
    "About two minutes for the tests, and six for the benchmark in release mode, with the machine as loaded as it is today. Most of that is the compiler working through the CSS engine, and none of it is linking anymore.",
    "Lunch?",
    "Give me ten minutes, I am halfway through a list whose rows are all of different heights.",
};

/// The window: a bar with the buttons, the messages, and a line that counts
/// them.
const Chat = struct {
    pub const Props = struct { log: *Log };

    pub fn render(_: *Chat, ui: *Ui, props: Props) !void {
        const log = props.log;
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = look.page });
        defer ui.close(root);

        if (ui.wasAction(actions.add)) log.count += 1;
        if (log.is_live) ui.runEvery(.named("live"), .fromMilliseconds(500));
        if (ui.isDue(.named("live"))) log.count += 1;

        {
            const bar = ui.open(.{ .direction = .row, .width = .fill, .padding = .symmetric(16, 10), .gap = 8, .align_cross = .center, .background = look.bar, .border = .{ .widths = .{ .bottom = 1 }, .color = look.edge } });
            defer ui.close(bar);
            ui.write("Chat", .{ .width = .fill, .size = 18, .color = look.ink });
            const add = button(ui, "Add", .named("add"), false);
            ui.tooltip(add, "Add a message, or press N", .{});
            if (ui.wasClicked(add)) log.count += 1;
            const live = button(ui, "Live", .named("live"), log.is_live);
            ui.tooltip(live, if (log.is_live) "Stop the messages" else "Add a message every half second", .{});
            if (ui.wasClicked(live)) log.is_live = !log.is_live;
            const help = button(ui, "?", .named("help"), false);
            if (ui.openTooltip(help, .{ .is_hoverable = true, .alignment = .end })) |tip| {
                defer ui.close(tip);
                const lines = ui.open(.{ .width = .{ .fixed = 260 }, .gap = 4 });
                defer ui.close(lines);
                ui.write("Messages arrive at the end, and the list follows them while it shows the last one.", .{ .width = .fill, .wrap = .words });
                ui.write("Scroll up to stop following, and back down to start again.", .{ .width = .fill, .wrap = .words });
            }
        }

        const list = ui.measuredList(.named("messages"), .{
            .count = log.count,
            .estimate = 60,
            .alignment = .bottom,
            .follow = .end,
            .box = .{ .width = .fill, .height = .fill, .padding = .symmetric(16, 8) },
        });
        for (list.first..list.end) |i| {
            _ = ui.mount(Message, .{ .index = @intCast(i) }, .{ .id = .index(i), .width = .fill, .padding = .symmetric(0, 4) });
        }
        // A person may select across more messages than the list declares.
        // A copy then asks for the text of the rest, as a message shows it.
        if (ui.rowsToCopy(list)) |rows| {
            var buffer: [512]u8 = undefined;
            for (rows.first..rows.end) |i| {
                const text = std.mem.print(&buffer, "#{d} {s}\n{s}", .{ i + 1, look.authors[i % look.authors.len], sayings[i % sayings.len] }) catch continue;
                ui.copyRow(list, i, text);
            }
        }
        ui.close(list.node);

        const footer = ui.open(.{ .direction = .row, .width = .fill, .padding = .symmetric(16, 8), .gap = 12, .background = look.bar, .border = .{ .widths = .{ .top = 1 }, .color = look.edge } });
        defer ui.close(footer);
        ui.print("{d} messages", .{log.count}, .{ .size = 14, .color = look.muted });
        // A link: text underlined in its own color, as a browser draws one.
        const more = ui.open(.{ .id = .named("more"), .clickable = true, .cursor = .pointer });
        ui.styleText(.{ .color = look.link });
        ui.decorateText(.underline);
        ui.write("add one more", .{ .size = 14 });
        ui.close(more);
        if (ui.wasClicked(more)) log.count += 1;
    }
};

/// One message: who wrote it and what, in a bubble as tall as its text.
const Message = struct {
    pub const Props = struct { index: u32 };

    pub fn render(_: *Message, ui: *Ui, props: Props) !void {
        const author = props.index % look.authors.len;
        const bubble = ui.open(.{ .width = .fill, .padding = .symmetric(12, 8), .gap = 4, .radius = .all(8), .background = look.bubbles[author] });
        defer ui.close(bubble);
        ui.print("#{d} {s}", .{ props.index + 1, look.authors[author] }, .{ .size = 13, .color = look.muted });
        ui.write(sayings[props.index % sayings.len], .{ .width = .fill, .wrap = .words, .size = 15, .color = look.ink });
    }
};

/// A button that reads `label`, lit while `is_on`.
fn button(ui: *Ui, label: []const u8, id: zui.Tape.Id, is_on: bool) zui.Ui.Node {
    const node = ui.open(.{
        .id = id,
        .padding = .symmetric(12, 6),
        .radius = .all(6),
        .background = if (is_on) look.live else look.button,
        .hover = if (is_on) .{} else .{ .background = look.button_hover },
        .clickable = true,
    });
    defer ui.close(node);
    ui.write(label, .{ .size = 15, .color = look.ink });
    return node;
}
