//! Opens one window with a text field, a button and a command palette, to
//! show the keymap: chords, actions with data, the actions a window knows,
//! and shortcuts that follow the keyboard's layout.
//!
//! Ctrl+Shift+P opens the palette, which lists every action the window
//! knows with the keys that send it from the focus now and whether it is
//! available there, and Escape closes it. Ctrl+K then Ctrl+C is a chord
//! that comments, and Ctrl+K alone goes on to the field as typed once the
//! chord's second has passed. Ctrl+G goes to the line its binding names,
//! and Ctrl+[ renames, which a German layout presses as Ctrl+Ü. Ctrl+L
//! clears the field, and only while the field has the focus.
//!
//! The status line under the field says what the last action did and what
//! the last keystroke came to. The page and the palette count the times
//! their bodies run and log each run, so a chord that waits shows that it
//! runs none.

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const Native = @import("native");
const Color = zui.geometry.Color;
const Ui = zui.Ui;
const input = zui.input;

const log = std.log.scoped(.palette);

const open_palette: input.Action = .named("palette.open");
const comment: input.Action = .named("palette.comment");
const rename: input.Action = .named("palette.rename");
const clear: input.Action = .named("palette.clear");

/// An action with data: the line to go to, which its binding gives.
const GoToLine = struct {
    pub const action_name = "palette.go_to_line";
    line: u32 = 1,
};

/// The actions of the window, which the palette lists.
const actions = input.actions.known ++ input.Known.list(.{ "palette.open", "palette.comment", GoToLine, "palette.rename", "palette.clear" });

const keymap = input.default_keymap ++ zui.field.keymap ++ input.keymap(.{
    .{ "ctrl+shift+p", open_palette },
    .{ "escape", input.actions.dismiss },
    .{ "ctrl+k ctrl+c", comment },
    .{ "ctrl+g", GoToLine{ .line = 12 } },
    .{ "ctrl+[", rename },
    .{ "ctrl+l", clear, "zui.field" },
});

pub fn main(init: std.process.Init) !void {
    var state: State = .{ .gpa = init.gpa };
    defer state.deinit();
    var app: zui.App(Native) = try .init(init.gpa, init.io, .{ .app_id = "dev.zui.palette" });
    defer app.deinit();
    defer log.info("{d} wakeups, {d} events, {d} frames, {d} bodies rendered, {d} bodies in event passes", .{
        app.stats.wakeups,
        app.stats.events,
        app.stats.frames,
        app.stats.views_rendered,
        app.stats.event_views,
    });
    _ = try app.openWindow(Page, .{ .state = &state }, .{
        .title = "Palette",
        .size = .{ .w = 640, .h = 480 },
        .keymap = &keymap,
        .actions = &actions,
    });
    try app.run();
}

/// What the app keeps: the field's text and caret, whether the palette is
/// open, the status line, and how often each body ran.
const State = struct {
    gpa: Allocator,
    text: std.ArrayList(u8) = .empty,
    model: zui.edit.Field = .{},
    is_palette_open: bool = false,
    did: Line = .{},
    keystroke: Line = .{},
    page_runs: u32 = 0,
    palette_runs: u32 = 0,

    fn deinit(state: *State) void {
        state.text.deinit(state.gpa);
    }
};

/// A line of text the app wrote, which the page shows.
const Line = struct {
    buffer: [96]u8 = undefined,
    len: usize = 0,

    fn set(line: *Line, comptime format: []const u8, args: anytype) void {
        // A line too long for the buffer shows as much as fits.
        line.len = if (std.mem.print(&line.buffer, format, args)) |written| written.len else |_| line.buffer.len;
    }

    fn slice(line: *const Line) []const u8 {
        return line.buffer[0..line.len];
    }
};

/// A keystroke as a menu writes it. The page writes it on no layout, since
/// asking for the layout would run its body whenever a modifier changes.
const Keys = struct {
    keystroke: input.Keystroke,

    pub fn format(keys: Keys, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try input.Layout.empty.writeKeystroke(w, keys.keystroke);
    }
};

const page_color: Color = .rgb(0xf8fafc);
const muted: Color = .rgb(0x52525b);
const ink: Color = .rgb(0x18181b);
const sheet_color: Color = .rgb(0xffffff);
const edge: Color = .rgb(0xd4d4d8);
const ring: Color = .rgb(0x2563eb);
const off: Color = .rgb(0xa1a1aa);

/// The window: the field, a button that takes the focus, the status lines
/// and the counts, and the palette under them while it is open.
const Page = struct {
    pub const Props = struct { state: *State };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const state = props.state;
        state.page_runs += 1;
        log.info("page body ran ({t}), {d} times in all", .{ ui.mode, state.page_runs });
        const column = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(20), .gap = 8, .background = page_color });
        defer ui.close(column);

        _ = ui.textField(.named("field"), &state.model, .{ .text = &state.text, .gpa = state.gpa, .placeholder = "Type here", .width = .{ .fixed = 360 } });
        const button = ui.open(.{ .id = .named("elsewhere"), .padding = .{ .left = 10, .right = 10, .top = 4, .bottom = 4 }, .border = .{ .widths = .all(1), .color = edge }, .focus = .{ .border_color = ring }, .focusable = true, .clickable = true });
        ui.write("Focus here", .{ .color = ink });
        ui.close(button);
        if (ui.wasClicked(button)) ui.focus(button);

        if (ui.wasAction(open_palette)) state.is_palette_open = true;
        if (ui.wasAction(input.actions.dismiss)) state.is_palette_open = false;
        if (ui.wasAction(comment)) state.did.set("Ctrl+K Ctrl+C commented", .{});
        if (ui.wasAction(rename)) state.did.set("renamed", .{});
        if (ui.wasAction(clear)) {
            state.text.clearRetainingCapacity();
            state.model = .{};
            state.did.set("cleared the field", .{});
        }
        if (ui.actionData(GoToLine)) |go| state.did.set("went to line {d}", .{go.line});
        if (ui.observedKeystroke()) |watched| {
            const keys: Keys = .{ .keystroke = watched.keystroke };
            if (watched.action != null) {
                state.keystroke.set("{f} ran an action", .{keys});
            } else {
                state.keystroke.set("{f} went on to the focus as typed", .{keys});
            }
        }

        ui.print("Did: {s}", .{state.did.slice()}, .{ .color = ink });
        ui.print("Keys: {s}", .{state.keystroke.slice()}, .{ .color = ink });
        ui.print("Page body runs: {d}, palette body runs: {d}", .{ state.page_runs, state.palette_runs }, .{ .color = muted });
        if (state.is_palette_open) _ = ui.mount(Palette, .{ .state = state }, .{ .id = .named("palette") });
    }
};

/// The actions the window knows, each with its shortcut from the focus now
/// and whether it is available there. It runs again when the focus moves
/// and when the keyboard's layout changes.
const Palette = struct {
    pub const Props = struct { state: *State };

    pub fn render(_: *Palette, ui: *Ui, props: Props) !void {
        const state = props.state;
        state.palette_runs += 1;
        log.info("palette body ran ({t}), {d} times in all", .{ ui.mode, state.palette_runs });
        const sheet = ui.open(.{ .width = .{ .fixed = 520 }, .padding = .all(12), .gap = 4, .background = sheet_color, .border = .{ .widths = .all(1), .color = edge } });
        defer ui.close(sheet);
        ui.print("Actions on the {s} layout", .{if (ui.keyboardLayout().name.len == 0) "default" else ui.keyboardLayout().name}, .{ .color = muted });
        for (ui.knownActions()) |known| {
            const row = ui.open(.{ .direction = .row, .gap = 12 });
            defer ui.close(row);
            const is_available = ui.isActionAvailable(known.action);
            const color = if (is_available) ink else off;
            const name = ui.open(.{ .width = .{ .fixed = 220 } });
            ui.write(known.name, .{ .color = color });
            ui.close(name);
            const keys = ui.open(.{ .width = .{ .fixed = 160 } });
            if (ui.shortcut(known.action)) |found| ui.print("{f}", .{found}, .{ .color = color }) else ui.write("-", .{ .color = color });
            ui.close(keys);
            ui.write(if (is_available) "available" else "not here", .{ .color = color });
        }
    }
};
