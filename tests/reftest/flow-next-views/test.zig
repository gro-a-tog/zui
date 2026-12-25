//! Mounted views that fit their content in slots with less room than it,
//! which take what the same boxes take in a page: the room of the slot, down
//! to a longest word (css-flexbox-1 §4.5, css-sizing-3 §5.1).

const zui = @import("zui");

const gray: zui.geometry.Color = .rgb(0xe2e8f0);

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .padding = .all(8), .gap = 8 });
    defer ui.close(page);
    {
        const row = openRow(ui, 200);
        defer ui.close(row);
        note(ui, "a note beside a box that wraps");
        side(ui);
    }
    {
        const row = openRow(ui, 200);
        defer ui.close(row);
        {
            const column = ui.open(.{ .width = .fill, .background = .rgb(0xbfdbfe) });
            defer ui.close(column);
            note(ui, "a note in a column that fills");
        }
        side(ui);
    }
    {
        const row = openRow(ui, 150);
        defer ui.close(row);
        note(ui, "unbreakable words");
        side(ui);
        side(ui);
    }
    {
        const row = openRow(ui, 200);
        defer ui.close(row);
        _ = ui.mount(Note, .{ .text = "a slot that makes no box", .fills = true }, .{ .display = .contents });
        side(ui);
    }
    {
        const row = openRow(ui, 240);
        defer ui.close(row);
        _ = ui.mount(Around, .{}, .{});
        side(ui);
    }
    const column = ui.open(.{ .position = .relative, .width = .{ .fixed = 130 }, .height = .{ .fixed = 68 }, .background = gray });
    defer ui.close(column);
    note(ui, "a note in a narrow column");
    _ = ui.mount(Note, .{ .text = "one out of flow" }, .{ .position = .absolute, .inset = &.{ .left = .{ .fixed = 60 }, .bottom = .{ .fixed = 0 } } });
}

fn openRow(ui: *zui.Ui, width: f32) zui.Tape.Node {
    return ui.open(.{ .direction = .row, .width = .{ .fixed = width }, .background = gray });
}

fn note(ui: *zui.Ui, text: []const u8) void {
    _ = ui.mount(Note, .{ .text = text }, .{});
}

fn side(ui: *zui.Ui) void {
    ui.close(ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 }, .background = .rgb(0x1e3a8a) }));
}

const Note = struct {
    pub const Props = struct { text: []const u8, fills: bool = false };

    pub fn render(_: *Note, ui: *zui.Ui, props: Props) !void {
        const box = ui.open(.{ .width = if (props.fills) .fill else .auto, .padding = .symmetric(4, 0), .background = .rgb(0xfde68a) });
        defer ui.close(box);
        ui.write(props.text, .{});
    }
};

/// A view that mounts a note in a row of its own.
const Around = struct {
    pub const Props = struct {};

    pub fn render(_: *Around, ui: *zui.Ui, _: Props) !void {
        const row = ui.open(.{ .direction = .row, .gap = 6, .padding = .all(4), .background = .rgb(0xbbf7d0) });
        defer ui.close(row);
        ui.close(ui.open(.{ .width = .{ .fixed = 16 }, .height = .{ .fixed = 16 }, .background = .rgb(0x3b82f6) }));
        note(ui, "a note in a view of a view");
    }
};
