//! Opens a chat's composer under its messages: a text area that is one row
//! high while its text is short, grows as lines are typed up to three rows,
//! and scrolls past that. Enter sends the message and Shift with Enter
//! breaks its line, which the window's keymap says with
//! `zui.field.enter_sends`, as the area itself binds no Enter.
//!
//! The area takes text, pictures and files from the clipboard. A pasted
//! picture shows as a thumbnail above the text until the message is sent,
//! and then in the message. A pasted file shows as its path. A click on a
//! picture in a message puts it on the clipboard, where this window and any
//! other program paste it from.
//!
//! The program logs each attachment and each message it sends, and when the
//! window closes, how often the app woke, how many frames it drew, and how
//! many times a view's body ran.

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;
const Picture = zui.desktop.Picture;
const Ui = zui.Ui;

/// An area's keys, and a chat's choice for Enter.
const keymap = zui.input.default_keymap ++ zui.field.area_keymap ++ zui.field.enter_sends;

pub fn main(init: std.process.Init) !void {
    var room: Room = .init(init.gpa);
    defer room.deinit();
    try room.post("Morning! The composer below grows as you type lines, up to three rows.", null);
    try room.post("Shift with Enter breaks the line, and Enter sends.", null);
    try room.post("Click this picture to copy it, then paste it into the composer.", .{ .format = .png, .bytes = @embedFile("images.png") });

    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.composer" });
    defer app.deinit();
    defer std.log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes; {d} messages", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
        room.messages.items.len,
    });
    _ = try app.openWindow(Chat, .{ .room = &room }, .{ .title = "Composer", .size = .{ .w = 520, .h = 560 }, .keymap = &keymap });
    try app.run();
}

/// The messages and the draft, which are the app's.
const Room = struct {
    gpa: Allocator,
    /// Holds the text and the picture of every message, and every picture
    /// that was attached, until the program ends. A window keeps a picture
    /// by the address of its bytes, so none is freed while a window lives.
    kept: std.heap.ArenaAllocator,
    messages: std.ArrayList(Message) = .empty,
    /// What the composer holds: its text and caret, and what was pasted
    /// beside the text.
    draft: std.ArrayList(u8) = .empty,
    field: zui.edit.Field = .{},
    attached: ?Picture = null,
    /// The paths of the attached files, each followed by a NUL, as
    /// `zui.desktop.Paths` holds them.
    files: std.ArrayList(u8) = .empty,

    const Message = struct {
        text: []const u8,
        picture: ?Picture,
    };

    fn init(gpa: Allocator) Room {
        return .{ .gpa = gpa, .kept = .init(gpa) };
    }

    fn deinit(room: *Room) void {
        room.messages.deinit(room.gpa);
        room.draft.deinit(room.gpa);
        room.files.deinit(room.gpa);
        room.kept.deinit();
        room.* = undefined;
    }

    /// Adds a message of `text` and `picture`, whose bytes outlive the room.
    fn post(room: *Room, text: []const u8, picture: ?Picture) Allocator.Error!void {
        try room.messages.append(room.gpa, .{ .text = text, .picture = picture });
    }

    /// Keeps a copy of `picture`, which a paste brought, beside the draft.
    fn attach(room: *Room, picture: Picture) Allocator.Error!void {
        room.attached = .{ .format = picture.format, .bytes = try room.kept.allocator().dupe(u8, picture.bytes) };
        std.log.info("attached {s}, {d} bytes", .{ picture.format.mime(), picture.bytes.len });
    }

    /// Sends the draft with what is attached to it, and empties the
    /// composer. A draft of nothing sends nothing.
    fn send(room: *Room) Allocator.Error!void {
        const arena = room.kept.allocator();
        var text: std.ArrayList(u8) = .empty;
        try text.appendSlice(arena, std.mem.trim(u8, room.draft.items, " \n"));
        var paths = (zui.desktop.Paths{ .bytes = room.files.items }).iterator();
        while (paths.next()) |path| {
            if (text.items.len != 0) try text.append(arena, '\n');
            try text.print(arena, "File {s}", .{path});
        }
        if (text.items.len == 0 and room.attached == null) return;
        try room.post(text.items, room.attached);
        std.log.info("sent {d} lines, {d} bytes of text, {s}", .{
            std.mem.countScalar(u8, text.items, '\n') + 1,
            text.items.len,
            if (room.attached) |picture| picture.format.mime() else "no picture",
        });
        room.attached = null;
        room.files.clearRetainingCapacity();
        room.draft.clearRetainingCapacity();
        room.field = .{};
    }
};

const look = struct {
    const page: Color = .rgb(0x14161a);
    const bar: Color = .rgb(0x1f2430);
    const edge: Color = .rgb(0x2e333b);
    const ink: Color = .rgb(0xe6e9ef);
    const muted: Color = .rgb(0x8b93a1);
    const bubble: Color = .rgb(0x262b35);
    const button: Color = .rgb(0x2b3240);
    const button_hover: Color = .rgb(0x394254);
    /// The area, dark as the window is.
    const area: zui.field.Look = .{
        .size = 15,
        .color = ink,
        .placeholder = muted,
        .background = .rgb(0x14161a),
        .border = edge,
        .focus_border = .rgb(0x7cb8ff),
        .radius = 8,
        .padding = .symmetric(10, 8),
        .selection = .rgb(0x1e3a5f),
        .caret = ink,
    };
};

/// The window: the messages, which follow their end, over the composer.
const Chat = struct {
    pub const Props = struct { room: *Room };

    pub fn render(_: *Chat, ui: *Ui, props: Props) !void {
        const room = props.room;
        const root = ui.open(.{ .width = .fill, .height = .fill, .background = look.page });
        defer ui.close(root);

        const list = ui.measuredList(.named("messages"), .{
            .count = @intCast(room.messages.items.len),
            .estimate = 60,
            .alignment = .bottom,
            .follow = .end,
            .box = .{ .width = .fill, .height = .fill, .padding = .symmetric(16, 8) },
        });
        for (list.first..list.end) |i| {
            _ = ui.mount(Sent, .{ .room = room, .index = @intCast(i) }, .{ .id = .index(i), .width = .fill, .padding = .symmetric(0, 4) });
        }
        ui.close(list.node);

        _ = ui.mount(Composer, .{ .room = room }, .{ .id = .named("composer"), .width = .fill });
    }
};

/// One message: its text in a bubble, over its picture when it has one. A
/// click on the picture copies it.
const Sent = struct {
    pub const Props = struct { room: *Room, index: u32 };

    pub fn render(_: *Sent, ui: *Ui, props: Props) !void {
        const message = props.room.messages.items[props.index];
        const bubble = ui.open(.{ .width = .fill, .padding = .symmetric(12, 8), .gap = 6, .radius = .all(8), .background = look.bubble });
        defer ui.close(bubble);
        if (message.text.len != 0) ui.write(message.text, .{ .width = .fill, .wrap = .words, .size = 15, .color = look.ink });
        const picture = message.picture orelse return;
        const frame = ui.open(.{ .id = .named("picture"), .clickable = true, .cursor = .pointer });
        defer ui.close(frame);
        show(ui, picture, 120);
        ui.tooltip(frame, "Click to copy the picture", .{});
        if (ui.wasClicked(frame)) {
            ui.copyPicture(.clipboard, picture);
            std.log.info("copied {s}, {d} bytes", .{ picture.format.mime(), picture.bytes.len });
        }
    }
};

/// The composer: what is attached to the draft, over the area and the
/// button that sends.
const Composer = struct {
    pub const Props = struct { room: *Room };

    pub fn render(_: *Composer, ui: *Ui, props: Props) !void {
        const room = props.room;
        const box = ui.open(.{ .width = .fill, .padding = .symmetric(16, 10), .gap = 8, .background = look.bar, .border = .{ .widths = .{ .top = 1 }, .color = look.edge } });
        defer ui.close(box);

        if (room.attached) |picture| {
            const row = ui.open(.{ .id = .named("attached"), .direction = .row, .gap = 8, .align_cross = .end });
            defer ui.close(row);
            show(ui, picture, 72);
            if (ui.wasClicked(button(ui, "Remove", .named("remove")))) room.attached = null;
        }
        var paths = (zui.desktop.Paths{ .bytes = room.files.items }).iterator();
        while (paths.next()) |path| ui.print("File {s}", .{path}, .{ .size = 13, .color = look.muted });

        // Named, so that the area in it stays the same element, with its
        // focus and its caret, when an attachment appears above it.
        const row = ui.open(.{ .id = .named("entry"), .direction = .row, .width = .fill, .gap = 8, .align_cross = .end });
        defer ui.close(row);
        const result = ui.textArea(.named("message"), &room.field, .{
            .text = &room.draft,
            .gpa = room.gpa,
            .placeholder = "Message",
            .look = look.area,
            .rows = .{ .least = 1, .most = 3 },
            .pastes = .full,
        });
        if (result.picture) |picture| try room.attach(picture);
        if (result.files) |files| try room.files.appendSlice(room.gpa, files.bytes);
        const send = button(ui, "Send", .named("send"));
        if (result.submitted or ui.wasClicked(send)) try room.send();
    }
};

/// Draws `picture` `height` high and as wide as its proportions make it,
/// or says why it does not show.
fn show(ui: *Ui, picture: Picture, height: f32) void {
    switch (ui.image(.{ .bytes = picture.bytes }, .{ .height = .{ .fixed = height }, .radius = .all(6) }, .{})) {
        .shown => {},
        .loading, .missing => ui.write("Loading the picture", .{ .size = 13, .color = look.muted }),
        .failed => ui.write("A picture zui cannot read", .{ .size = 13, .color = look.muted }),
    }
}

/// A button that reads `label`.
fn button(ui: *Ui, label: []const u8, id: zui.Tape.Id) Ui.Node {
    const node = ui.open(.{
        .id = id,
        .padding = .symmetric(12, 8),
        .radius = .all(8),
        .background = look.button,
        .hover = .{ .background = look.button_hover },
        .clickable = true,
    });
    defer ui.close(node);
    ui.write(label, .{ .size = 15, .color = look.ink });
    return node;
}
