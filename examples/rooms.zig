//! Opens a window that shows one of two rooms at a time, as a chat client
//! does: `Notes`, a long list of notes that reads from its top, and `Chat`,
//! messages that stand at the bottom and follow their end. Each room is a
//! view mounted under a key of its own, so the button of the other room
//! destroys the view of the one shown, and its button mounts a new one.
//!
//! A room shown again stands where it was left: its measured list keeps the
//! row at its top, and the window puts it back before the first frame that
//! shows it. `Add to chat`, or the A key, adds a message to the chat,
//! shown or not, and the chat shown again at its end shows the messages
//! that came while it was gone. `Older notes` puts a page of twenty older
//! notes in front of the notes, as a chat client puts a page of older
//! messages, and no view tells the list: each row's id is its note's
//! number, and the notes shown again find the note they left at their top.
//! When the window closes it logs how many times a view's body ran, and how
//! many notes and messages there were.

const std = @import("std");
const zui = @import("zui");
const Native = @import("native");
const Ui = zui.Ui;
const Color = zui.geometry.Color;

pub fn main(init: std.process.Init) !void {
    var rooms: Rooms = .{};
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.rooms" });
    defer app.deinit();
    defer std.log.info("{d} bodies rendered; {d} notes, {d} messages", .{ app.stats.views_rendered, rooms.notes(), rooms.messages });
    _ = try app.openWindow(Shell, .{ .rooms = &rooms }, .{ .title = "Rooms", .size = .{ .w = 640, .h = 480 }, .keymap = &keymap });
    try app.run();
}

pub const actions = struct {
    pub const add = zui.input.Action.named("rooms.add");
};
pub const keymap = zui.input.default_keymap ++ zui.input.keymap(.{
    .{ "a", actions.add },
});

/// The rooms, which are the app's: which one shows, and the rows of each,
/// by number. The notes run from `first_note` to note 1099, and the
/// messages from 1 to `messages`.
pub const Rooms = struct {
    shown: Kind = .notes,
    first_note: u32 = 1000,
    messages: u32 = 30,

    pub const Kind = enum { notes, chat };

    /// How many notes there are.
    pub fn notes(rooms: *const Rooms) u32 {
        return 1100 - rooms.first_note;
    }
};

/// How many older notes `Older notes` puts in front, as a page of history.
const page = 20;

const look = struct {
    const page: Color = .rgb(0x14161a);
    const bar: Color = .rgb(0x1f2430);
    const edge: Color = .rgb(0x2e333b);
    const ink: Color = .rgb(0xe6e9ef);
    const muted: Color = .rgb(0x8b93a1);
    const button: Color = .rgb(0x2b3240);
    const button_hover: Color = .rgb(0x394254);
    const lit: Color = .rgb(0x30a46c);
    /// The backgrounds of the rows, in turn.
    const rows = [_]Color{ .rgb(0x262b35), .rgb(0x1e3a5f), .rgb(0x3b2f4a) };
};

/// What the rows say, in turn: from a word to a few lines, so that the
/// rows differ in height.
const lines = [_][]const u8{
    "Short.",
    "A line long enough to say a little more than the one before it did.",
    "Three lines or so, at the width of the window: this row says what a longer note says, which is more than one line of text holds, and it wraps, so that the list measures it as taller than the rows around it.",
};

/// The window: a bar with the rooms' buttons, the room shown, and a line
/// that counts the rows of both.
const Shell = struct {
    pub const Props = struct { rooms: *Rooms };

    pub fn render(_: *Shell, ui: *Ui, props: Props) !void {
        const rooms = props.rooms;
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = look.page });
        defer ui.close(root);
        if (ui.wasAction(actions.add)) rooms.messages += 1;

        {
            const bar = ui.open(.{ .direction = .row, .width = .fill, .padding = .symmetric(16, 10), .gap = 8, .align_cross = .center, .background = look.bar, .border = .{ .widths = .{ .bottom = 1 }, .color = look.edge } });
            defer ui.close(bar);
            ui.write("Rooms", .{ .width = .fill, .size = 18, .color = look.ink });
            if (ui.wasClicked(button(ui, "Notes", .named("notes"), rooms.shown == .notes))) rooms.shown = .notes;
            if (ui.wasClicked(button(ui, "Chat", .named("chat"), rooms.shown == .chat))) rooms.shown = .chat;
            if (ui.wasClicked(button(ui, "Add to chat", .named("add"), false))) rooms.messages += 1;
            if (ui.wasClicked(button(ui, "Older notes", .named("older"), false))) rooms.first_note -|= page;
        }

        // Each room under a key of its own: a switch destroys the view of
        // the room that showed.
        switch (rooms.shown) {
            .notes => _ = ui.mount(Room, .{ .first = rooms.first_note, .count = rooms.notes(), .kind = .notes }, .{ .id = .named("notes-room"), .width = .fill, .height = .fill }),
            .chat => _ = ui.mount(Room, .{ .first = 1, .count = rooms.messages, .kind = .chat }, .{ .id = .named("chat-room"), .width = .fill, .height = .fill }),
        }

        const footer = ui.open(.{ .direction = .row, .width = .fill, .padding = .symmetric(16, 8), .background = look.bar, .border = .{ .widths = .{ .top = 1 }, .color = look.edge } });
        defer ui.close(footer);
        ui.print("{d} notes, {d} messages", .{ rooms.notes(), rooms.messages }, .{ .size = 14, .color = look.muted });
    }
};

/// One room: a measured list of its rows, from the top for the notes and
/// standing at the bottom and following its end for the chat. Its rows are
/// numbered from `first`, and each row's id is its number, which stays with
/// the row when rows come in front of it.
const Room = struct {
    pub const Props = struct { first: u32, count: u32, kind: Rooms.Kind };

    pub fn render(_: *Room, ui: *Ui, props: Props) !void {
        const is_chat = props.kind == .chat;
        const list = ui.measuredList(.named("rows"), .{
            .count = props.count,
            .estimate = 50,
            .alignment = if (is_chat) .bottom else .top,
            .follow = if (is_chat) .end else .none,
            .box = .{ .width = .fill, .height = .fill, .padding = .symmetric(16, 8) },
        });
        defer ui.close(list.node);
        for (list.first..list.end) |i| {
            const number = props.first + @as(u32, @intCast(i));
            _ = ui.mount(Row, .{ .number = number, .kind = props.kind }, .{ .id = .index(number), .width = .fill, .padding = .symmetric(0, 4) });
        }
    }
};

/// One row: its number and its room, and a line or a few, in a box as tall
/// as its text, which its number chooses.
const Row = struct {
    pub const Props = struct { number: u32, kind: Rooms.Kind };

    pub fn render(_: *Row, ui: *Ui, props: Props) !void {
        const box = ui.open(.{ .width = .fill, .padding = .symmetric(12, 8), .gap = 4, .radius = .all(8), .background = look.rows[props.number % look.rows.len] });
        defer ui.close(box);
        ui.print("#{d} {s}", .{ props.number, if (props.kind == .chat) "Chat" else "Notes" }, .{ .size = 13, .color = look.muted });
        ui.write(lines[props.number % lines.len], .{ .width = .fill, .wrap = .words, .size = 15, .color = look.ink });
    }
};

/// A button that reads `label`, lit while `is_on`.
fn button(ui: *Ui, label: []const u8, id: zui.Tape.Id, is_on: bool) zui.Ui.Node {
    const node = ui.open(.{
        .id = id,
        .padding = .symmetric(12, 6),
        .radius = .all(6),
        .background = if (is_on) look.lit else look.button,
        .hover = if (is_on) .{} else .{ .background = look.button_hover },
        .clickable = true,
    });
    defer ui.close(node);
    ui.write(label, .{ .size = 15, .color = look.ink });
    return node;
}
