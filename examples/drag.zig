//! Drag and drop, inside a window and between programs: a card that carries
//! a value of the app's own type, a bin that takes cards, a zone that takes
//! files from any program, and a chip of text for other programs and for the
//! field below it. Each drop is logged. `--file <path>` opens instead a small window with a chip that
//! carries that file out as a `text/uri-list`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const Native = @import("native");
const Ui = zui.Ui;
const Color = zui.geometry.Color;
const log = std.log.scoped(.drag);

const keymap = zui.input.default_keymap ++ zui.field.keymap;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var note: Note = .{};
    defer note.text.deinit(init.gpa);
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.drag" });
    defer app.deinit();
    if (args.len == 3 and std.mem.eql(u8, args[1], "--file")) {
        const paths = try std.mem.concat(init.arena.allocator(), u8, &.{ args[2], "\x00" });
        _ = try app.openWindow(Source, .{ .files = .{ .bytes = paths } }, .{ .title = "File source", .size = .{ .w = 360, .h = 200 }, .is_resizable = false });
    } else {
        _ = try app.openWindow(Board, .{ .note = &note, .gpa = init.gpa }, .{ .title = "Drag and drop", .size = .{ .w = 1000, .h = 640 }, .keymap = &keymap });
    }
    try app.run();
}

const theme = struct {
    const page: Color = .rgb(0xf3f4f6);
    const text: Color = .rgb(0x111827);
    const muted: Color = .rgb(0x6b7280);
    const card: Color = .rgb(0x2563eb);
    const ghost: Color = .rgba(0x2563eb80);
    const on_card: Color = .rgb(0xffffff);
    const target: Color = .rgb(0xffffff);
    const target_lit: Color = .rgb(0xdcfce7);
    const edge: Color = .rgb(0xd1d5db);
    const edge_lit: Color = .rgb(0x16a34a);
    const chip: Color = .rgb(0xfde68a);
};

/// What a card carries.
const Card = struct { number: u32 };

/// The text of the field, with its caret and selection.
const Note = struct {
    text: std.ArrayList(u8) = .empty,
    field: zui.edit.Field = .{},
};

/// The main window.
const Board = struct {
    /// The number of the card dropped last on the bin.
    binned: ?u32 = null,
    /// The paths dropped last on the zone, each followed by a NUL.
    files: [512]u8 = undefined,
    files_len: usize = 0,

    pub const Props = struct { note: *Note, gpa: Allocator };

    pub fn render(self: *Board, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(32), .gap = 24, .background = theme.page });
        defer ui.close(root);
        ui.write("Drag the card onto the bin, and files from another program onto the zone.", .{ .size = 18, .color = theme.text });
        {
            const row = ui.open(.{ .direction = .row, .gap = 24 });
            defer ui.close(row);
            card(ui);
            self.bin(ui);
        }
        {
            const row = ui.open(.{ .direction = .row, .gap = 24, .align_cross = .center });
            defer ui.close(row);
            self.zone(ui);
            textChip(ui);
        }
        const note = props.note;
        const result = ui.textField(.named("note"), &note.field, .{ .text = &note.text, .gpa = props.gpa, .placeholder = "Drop text here", .width = .{ .fixed = 420 } });
        if (result.changed) log.info("the note is \"{s}\"", .{note.text.items});
    }

    /// A card that carries `Card{ .number = 7 }`, with a ghost of it under
    /// the pointer while it is dragged.
    fn card(ui: *Ui) void {
        const node = ui.open(.{ .id = .named("card"), .width = .{ .fixed = 160 }, .height = .{ .fixed = 90 }, .padding = .all(12), .radius = .all(8), .background = theme.card, .draggable = true, .cursor = .grab });
        defer ui.close(node);
        ui.write("Card 7", .{ .size = 18, .color = theme.on_card });
        if (ui.dragged(node)) |drag| {
            if (drag.phase == .start) ui.carry(node, Card{ .number = 7 });
        }
        if (ui.isDragging(node)) {
            const ghost = ui.open(.{
                .id = .named("ghost"),
                .width = .{ .fixed = 160 },
                .height = .{ .fixed = 90 },
                .radius = .all(8),
                .background = theme.ghost,
                // Over the card itself, so that it follows the pointer from
                // where the drag took the card.
                .position = .{ .anchored = .{ .to = node, .side = .bottom, .gap = -90 } },
            });
            ui.close(ghost);
            ui.dragPreview(ghost);
        }
    }

    /// The bin, which takes cards.
    fn bin(self: *Board, ui: *Ui) void {
        const node = ui.open(.{ .id = .named("bin"), .width = .{ .fixed = 320 }, .height = .{ .fixed = 160 } });
        defer ui.close(node);
        ui.acceptDrops(node);
        const is_lit = ui.isDragOver(node, Card);
        const face = ui.open(targetFace(is_lit));
        defer ui.close(face);
        if (ui.dropped(node, Card)) |dropped| {
            self.binned = dropped.number;
            log.info("card {d} dropped on the bin", .{dropped.number});
        }
        if (self.binned) |number| {
            ui.print("Dropped card {d}", .{number}, .{ .size = 18, .color = theme.text });
        } else {
            ui.write(if (is_lit) "Release to drop the card" else "Drop a card here", .{ .size = 18, .color = theme.muted });
        }
    }

    /// The zone, which takes files.
    fn zone(self: *Board, ui: *Ui) void {
        const node = ui.open(.{ .id = .named("zone"), .width = .{ .fixed = 420 }, .height = .{ .fixed = 160 } });
        defer ui.close(node);
        ui.acceptDrops(node);
        const is_lit = ui.isDragOver(node, zui.Pointer.Files);
        const face = ui.open(targetFace(is_lit));
        defer ui.close(face);
        if (ui.dropped(node, zui.Pointer.Files)) |files| {
            const kept = @min(files.bytes.len, self.files.len);
            @memcpy(self.files[0..kept], files.bytes[0..kept]);
            self.files_len = kept;
            var each = files.iterator();
            while (each.next()) |path| log.info("file dropped on the zone: {s}", .{path});
        }
        if (self.files_len == 0) {
            ui.write(if (is_lit) "Release to drop the files" else "Drop files here", .{ .size = 18, .color = theme.muted });
            return;
        }
        ui.write("Dropped:", .{ .size = 18, .color = theme.text });
        var each = (zui.Pointer.Files{ .bytes = self.files[0..self.files_len] }).iterator();
        while (each.next()) |path| {
            const line = ui.open(.{ .width = .fill, .min_width = .{ .fixed = 0 }, .clip = true });
            defer ui.close(line);
            ui.write(path, .{ .size = 14, .color = theme.text, .overflow = .ellipsis, .wrap = .none });
        }
    }

    /// The box inside an element that takes a drop, lit while a drag it
    /// takes is over it.
    fn targetFace(is_lit: bool) zui.style.Box {
        return .{
            .width = .fill,
            // A path may be wider than the box, which keeps its width and
            // cuts what does not fit.
            .min_width = .{ .fixed = 0 },
            .clip = true,
            .height = .fill,
            .padding = .all(16),
            .gap = 6,
            .radius = .all(8),
            .background = if (is_lit) theme.target_lit else theme.target,
            .border = .{ .widths = .all(2), .color = if (is_lit) theme.edge_lit else theme.edge },
        };
    }

    /// A chip that carries text, which another program takes once the
    /// chip is dragged out of the window.
    fn textChip(ui: *Ui) void {
        const node = ui.open(.{ .id = .named("text-chip"), .padding = .symmetric(16, 10), .radius = .all(20), .background = theme.chip, .draggable = true, .cursor = .grab });
        defer ui.close(node);
        ui.write("Drag this text out", .{ .size = 16, .color = theme.text });
        if (ui.dragged(node)) |drag| {
            if (drag.phase == .start) ui.carry(node, "Text from zui's drag example");
        }
    }
};

/// The window of `--file`: a chip that carries one file.
const Source = struct {
    pub const Props = struct { files: zui.Pointer.Files };

    pub fn render(_: *Source, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(24), .gap = 16, .background = theme.page });
        defer ui.close(root);
        ui.write("Drag the file out of this window", .{ .size = 16, .color = theme.muted });
        const node = ui.open(.{ .id = .named("file-chip"), .padding = .symmetric(16, 12), .radius = .all(8), .background = theme.chip, .draggable = true, .cursor = .grab });
        defer ui.close(node);
        ui.write(std.Io.Dir.path.basename(props.files.first()), .{ .size = 18, .color = theme.text });
        if (ui.dragged(node)) |drag| {
            if (drag.phase == .start) {
                ui.carry(node, props.files);
                log.info("dragging {s}", .{props.files.first()});
            }
        }
    }
};
