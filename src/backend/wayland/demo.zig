//! Opens one window, shows a flat color in it, and prints every event the
//! platform reports, one a line. A press of the left button changes the
//! color, so that a click shows in a screenshot.
//!
//! The events also go to a zui window on the testing backend, which draws
//! nothing and lays out three regions side by side across the window: a
//! link with a pointing hand, a label with an I-beam, and a handle with an
//! open hand that can be dragged. What its view hears prints on lines that
//! start with `view:`, and each new shape of the pointer, which the demo
//! hands to the platform, on a line that starts with `shape`.
//!
//! It also drives the clipboard. Ctrl+C copies `copy_text` and Ctrl+L
//! copies `long_lines` numbered lines, 312,000 bytes. Ctrl+V pastes the
//! clipboard and a press of the middle button pastes the primary selection.
//! A paste prints its text, or its length and SHA-256 when it is long.
//!
//! And it drives what the window asks of the desktop. Ctrl+A holds the
//! screen awake and lets it go again, Ctrl+B rings the bell, Ctrl+I gives
//! the window the icon `icon_name` of the icon theme, Ctrl+P a picture of
//! its own, and Ctrl+N no icon. Each prints a line, and `WAYLAND_DEBUG=1`
//! shows what went to the compositor, which is nothing where it lacks the
//! protocol.
//!
//! It is the platform's proof before a renderer exists, and it runs only
//! inside the compositor of the `verify-zui` skill.

const std = @import("std");
const Io = std.Io;

const Platform = @import("wayland");
const zui = @import("zui");
const input = zui.input;
const Ui = zui.Ui;

const colors = [_]zui.geometry.Color{ .rgb(0x2d6cdf), .rgb(0xdf6c2d), .rgb(0x2ddf6c) };

const copy_text = "copied from the zui demo";

/// The icon Ctrl+I gives the window, by its name in the icon theme.
const icon_name = "media-playback-start";

/// The picture Ctrl+P gives the window as its icon: 16 by 16 pixels, from
/// blue at the top to orange at the foot.
const icon_picture: [16 * 16 * 4]u8 = picture: {
    var pixels: [16 * 16 * 4]u8 = undefined;
    for (0..16) |y| {
        const red: u8 = @intCast(0x2d + (0xdf - 0x2d) * y / 15);
        const blue: u8 = @intCast(0xdf - (0xdf - 0x2d) * y / 15);
        for (0..16) |x| pixels[(y * 16 + x) * 4 ..][0..4].* = .{ red, 0x6c, blue, 0xff };
    }
    break :picture pixels;
};

/// How many lines Ctrl+L copies, each as `longLine` writes it.
const long_lines = 12000;

/// Writes line `number` of what Ctrl+L copies, so that a shell can make the
/// same text: `seq -f 'zui long copy line %06g' 1 12000`.
fn longLine(out: *Io.Writer, number: usize) Io.Writer.Error!void {
    try out.print("zui long copy line {d:0>6}\n", .{number});
}

pub fn main(init: std.process.Init) !void {
    const io = init.io;
    var stdout_buffer: [1024]u8 = undefined;
    // Streaming, so that the lines land after what else the session wrote
    // to the same log. A positional writer starts at the top of the file.
    var stdout = Io.File.stdout().writerStreaming(io, &stdout_buffer);
    const out = &stdout.interface;

    var platform: Platform = try .init(init.gpa, io, .{ .app_id = "dev.zui.wayland-demo" });
    defer platform.deinit();
    const window = try platform.openWindow(.{ .title = "zui wayland demo" });
    defer platform.closeWindow(window);
    var board: zui.testing.Window = try .init(init.gpa, io, Board, .{ .out = out }, .{ .size = window.size(), .scale = window.scale() });
    defer board.deinit();
    var shape: zui.backend.Cursor = .default;

    var long_copy: Io.Writer.Allocating = .init(init.gpa);
    defer long_copy.deinit();
    for (1..long_lines + 1) |number| try longLine(&long_copy.writer, number);

    var color: usize = 0;
    var is_awake = false;
    var envelopes: [32]input.Envelope = undefined;
    while (true) {
        const count = try platform.wait(.none, &envelopes);
        for (envelopes[0..count]) |envelope| {
            try printEnvelope(out, envelope);
            try board.dispatch(envelope.event);
            // The board lays out at once, so the next event finds what is
            // under the pointer.
            if (board.needsFrame()) try board.frame();
            if (board.core.pointer.shape != shape) {
                shape = board.core.pointer.shape;
                window.setCursor(shape);
                try out.print("shape {t}\n", .{shape});
            }
            switch (envelope.event) {
                .resize => {
                    try window.fill(colors[color]);
                    window.requestFrame();
                },
                .pointer_button => |button| if (button.pressed) switch (button.button) {
                    .left => {
                        color = (color + 1) % colors.len;
                        try window.fill(colors[color]);
                        window.requestFrame();
                    },
                    .middle => window.requestPaste(.primary),
                    .right => {},
                },
                .key => |key| if (key.pressed and key.keystroke.mods == input.Mods{ .ctrl = true }) switch (key.keystroke.key) {
                    input.Key.char('c') => try window.copy(.clipboard, copy_text),
                    input.Key.char('l') => try window.copy(.clipboard, long_copy.written()),
                    input.Key.char('v') => window.requestPaste(.clipboard),
                    input.Key.char('a') => {
                        is_awake = !is_awake;
                        try window.control(.{ .awake = is_awake });
                        try out.print("awake {} {s}\n", .{ is_awake, if (window.keepsAwake()) "through the compositor" else "nowhere, since the compositor has no idle inhibitor" });
                    },
                    input.Key.char('b') => {
                        try window.control(.bell);
                        try out.writeAll("bell\n");
                    },
                    input.Key.char('i') => {
                        try window.control(.{ .icon = .{ .name = icon_name } });
                        window.requestFrame();
                        try out.print("icon {s}\n", .{icon_name});
                    },
                    input.Key.char('p') => {
                        try window.control(.{ .icon = .{ .picture = .{ .width = 16, .height = 16, .pixels = &icon_picture } } });
                        window.requestFrame();
                        try out.writeAll("icon picture 16x16\n");
                    },
                    input.Key.char('n') => {
                        try window.control(.{ .icon = null });
                        window.requestFrame();
                        try out.writeAll("icon none\n");
                    },
                    else => {},
                },
                .close_requested => return out.flush(),
                else => {},
            }
        }
        try out.flush();
    }
}

/// Three regions of equal width side by side, which print what they hear.
/// A body fails only for want of memory, and a line that fails to print
/// fails the loop's next flush, so the prints here drop their errors.
const Board = struct {
    pub const Props = struct { out: *Io.Writer };

    pub fn render(_: *Board, ui: *Ui, props: Props) !void {
        const out = props.out;
        const row = ui.open(.{ .direction = .row, .width = .fill, .height = .fill });
        defer ui.close(row);
        const link = ui.open(.{ .id = .named("link"), .width = .fill, .height = .fill, .clickable = true, .cursor = .pointer });
        ui.close(link);
        if (ui.clicked(link)) |click| printClick(out, "link", click);
        ui.close(ui.open(.{ .id = .named("label"), .width = .fill, .height = .fill, .cursor = .text }));
        const handle = ui.open(.{ .id = .named("handle"), .width = .fill, .height = .fill, .clickable = true, .draggable = true, .cursor = .grab });
        ui.close(handle);
        if (ui.clicked(handle)) |click| printClick(out, "handle", click);
        if (ui.dragged(handle)) |drag| {
            const delta = drag.delta();
            out.print("view: handle drag {t} {t} by {d},{d}\n", .{ drag.phase, drag.button, delta.x, delta.y }) catch {};
        }
    }

    fn printClick(out: *Io.Writer, name: []const u8, click: zui.Pointer.Click) void {
        out.print("view: {s} click {t} count {d} at {d},{d}\n", .{ name, click.button, click.count, click.position.x, click.position.y }) catch {};
    }
};

fn printEnvelope(out: *Io.Writer, envelope: input.Envelope) Io.Writer.Error!void {
    // What the compositor says of the window's state, displays and
    // presented frames, and the keyboard's layout, print on lines of their
    // own, which the recipes that read the `window` lines leave out.
    switch (envelope.event) {
        .state => |state| return printState(out, envelope.window, state),
        .presented => |presented| {
            try out.print("presented {d}:", .{@backingInt(envelope.window)});
            if (presented.at) |at| try out.print(" at {d} ns", .{at.nanoseconds}) else try out.writeAll(" discarded or on another clock");
            return out.writeByte('\n');
        },
        .displays => |on| {
            try out.print("displays {d}:", .{@backingInt(envelope.window)});
            for (on.slice()) |display| try out.print(" {d}", .{@backingInt(display)});
            return out.writeByte('\n');
        },
        .keyboard_layout => |layout| return out.print("keyboard_layout {d}: {s}\n", .{ @backingInt(envelope.window), layout.name }),
        else => {},
    }
    try out.print("window {d}: ", .{@backingInt(envelope.window)});
    switch (envelope.event) {
        .pointer_move => |position| try out.print("pointer_move {d},{d}", .{ position.x, position.y }),
        .pointer_button => |button| try out.print("pointer_button {t} {s} at {d},{d}", .{
            button.button,
            if (button.pressed) "pressed" else "released",
            button.position.x,
            button.position.y,
        }),
        .pointer_leave => try out.writeAll("pointer_leave"),
        .scroll => |scroll| try out.print("scroll {d},{d} at {d},{d}", .{
            scroll.delta.x,
            scroll.delta.y,
            scroll.position.x,
            scroll.position.y,
        }),
        .scroll_from => |scroll| try out.print("scroll {d},{d} at {d},{d} from {t}{s}", .{
            scroll.delta.x,
            scroll.delta.y,
            scroll.position.x,
            scroll.position.y,
            scroll.source,
            if (scroll.has_ended) " ended" else "",
        }),
        .key => |key| {
            try out.writeAll("key ");
            const mods = key.keystroke.mods;
            if (mods.ctrl) try out.writeAll("ctrl+");
            if (mods.alt) try out.writeAll("alt+");
            if (mods.shift) try out.writeAll("shift+");
            if (mods.super) try out.writeAll("super+");
            const code_point = @backingInt(key.keystroke.key);
            if (std.enums.tagName(input.Key, key.keystroke.key)) |name| {
                try out.writeAll(name);
            } else if (code_point < 0x20) {
                // A key with no name and no character, such as a modifier.
                try out.print("U+{X:0>4}", .{code_point});
            } else {
                try out.print("'{u}'", .{@as(u21, @intCast(code_point))});
            }
            try out.writeAll(if (key.pressed) " pressed" else " released");
            if (key.repeat) try out.writeAll(" repeat");
        },
        .modifiers => |mods| try out.print("modifiers ctrl={} shift={} alt={} super={}", .{ mods.ctrl, mods.shift, mods.alt, mods.super }),
        .text => |text| try out.print("text \"{s}\"", .{text.slice()}),
        .commit => |text| try out.print("commit \"{s}\"", .{text}),
        .preedit => |preedit| {
            try out.print("preedit \"{s}\"", .{preedit.text});
            if (preedit.cursor) |cursor| try out.print(" cursor {d}..{d}", .{ cursor.begin, cursor.end });
        },
        .paste => |pasted| {
            try out.print("paste {t} ", .{pasted.selection});
            if (pasted.text.len <= 64 and std.mem.findScalar(u8, pasted.text, '\n') == null) {
                try out.print("\"{s}\"", .{pasted.text});
            } else {
                var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
                std.crypto.hash.sha2.Sha256.hash(pasted.text, &digest, .{});
                try out.print("{d} bytes sha256 {x}", .{ pasted.text.len, &digest });
            }
        },
        .resize => |resize| try out.print("resize {d}x{d} scale {d}", .{ resize.size.w, resize.size.h, resize.scale }),
        .focus => |is_focused| try out.writeAll(if (is_focused) "focus in" else "focus out"),
        .drag_over => |over| try out.print("drag_over {t} at {d},{d}", .{ over.offer, over.position.x, over.position.y }),
        .drag_leave => try out.writeAll("drag_leave"),
        .drop => |dropped| {
            try out.print("drop {t} at {d},{d}", .{ dropped.offer, dropped.position.x, dropped.position.y });
            switch (dropped.offer) {
                .text => try out.print(" \"{s}\"", .{dropped.bytes}),
                .files => {
                    var paths = (zui.desktop.Paths{ .bytes = dropped.bytes }).iterator();
                    while (paths.next()) |path| try out.print(" \"{s}\"", .{path});
                },
            }
        },
        .frame_ready => try out.writeAll("frame_ready"),
        .close_requested => try out.writeAll("close_requested"),
        .state, .displays, .presented, .keyboard_layout => unreachable,
    }
    try out.writeByte('\n');
}

/// Prints `state <window>:` and the states that hold, the decorations, and
/// the controls the compositor allows.
fn printState(out: *Io.Writer, window: input.WindowId, state: zui.windowing.State) Io.Writer.Error!void {
    try out.print("state {d}:", .{@backingInt(window)});
    inline for (.{ "maximized", "fullscreen", "activated", "resizing", "suspended", "tiled_left", "tiled_right", "tiled_top", "tiled_bottom" }) |name| {
        if (@field(state, name)) try out.writeAll(" " ++ name);
    }
    try out.print(" decorations={t} controls=", .{state.decorations});
    inline for (.{ "window_menu", "maximize", "fullscreen", "minimize" }, 0..) |name, i| {
        if (i != 0) try out.writeByte(',');
        try out.writeAll(if (@field(state.controls, name)) name else "-");
    }
    try out.writeByte('\n');
}

test printEnvelope {
    var buffer: [1024]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    const window: input.WindowId = @fromBackingInt(3);
    try printEnvelope(&out, .{ .window = window, .event = .{ .resize = .{ .size = .{ .w = 1280, .h = 720 }, .scale = 1.5 } } });
    try printEnvelope(&out, .{ .window = window, .event = .{ .focus = true } });
    try printEnvelope(&out, .{ .window = window, .event = .{ .focus = false } });
    try printEnvelope(&out, .{ .window = window, .event = .{ .pointer_button = .{
        .position = .{ .x = 10.5, .y = 20 },
        .button = .left,
        .pressed = true,
    } } });
    try printEnvelope(&out, .{ .window = window, .event = .{ .key = .{
        .keystroke = .{ .key = .char('p'), .mods = .{ .ctrl = true, .shift = true } },
        .pressed = true,
        .repeat = true,
    } } });
    try printEnvelope(&out, .{ .window = window, .event = .{ .key = .{
        .keystroke = .{ .key = .enter },
        .pressed = false,
        .repeat = false,
    } } });
    try printEnvelope(&out, .{ .window = window, .event = .{ .key = .{
        .keystroke = .{ .key = .char(0), .mods = .{ .ctrl = true } },
        .pressed = true,
        .repeat = false,
    } } });
    try printEnvelope(&out, .{ .window = window, .event = .{ .text = .init("é") } });
    try printEnvelope(&out, .{ .window = window, .event = .{ .commit = "日本" } });
    try printEnvelope(&out, .{ .window = window, .event = .{ .preedit = .{ .text = "にほ", .cursor = .{ .begin = 3, .end = 6 } } } });
    try printEnvelope(&out, .{ .window = window, .event = .{ .preedit = .{} } });
    try printEnvelope(&out, .{ .window = window, .event = .{ .paste = .{ .selection = .primary, .text = "hi" } } });
    try printEnvelope(&out, .{ .window = window, .event = .{ .paste = .{ .selection = .clipboard, .text = "a\nb" } } });
    try printEnvelope(&out, .{ .window = window, .event = .{ .state = .{ .maximized = true, .activated = true, .decorations = .client, .controls = .{ .minimize = false } } } });
    var on: zui.windowing.DisplaySet = .empty;
    _ = on.add(@fromBackingInt(26));
    _ = on.add(@fromBackingInt(31));
    try printEnvelope(&out, .{ .window = window, .event = .{ .displays = on } });
    try std.testing.expectEqualStrings(
        \\window 3: resize 1280x720 scale 1.5
        \\window 3: focus in
        \\window 3: focus out
        \\window 3: pointer_button left pressed at 10.5,20
        \\window 3: key ctrl+shift+'p' pressed repeat
        \\window 3: key enter released
        \\window 3: key ctrl+U+0000 pressed
        \\window 3: text "é"
        \\window 3: commit "日本"
        \\window 3: preedit "にほ" cursor 3..6
        \\window 3: preedit ""
        \\window 3: paste primary "hi"
        \\window 3: paste clipboard 3 bytes sha256 7e18f737311b2dc3b2f269dd78396b0351f14fb66efa879f768cb23181883c78
        \\state 3: maximized activated decorations=client controls=window_menu,maximize,fullscreen,-
        \\displays 3: 26 31
        \\
    , out.buffered());
}

test longLine {
    var buffer: [64]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try longLine(&out, 7);
    try longLine(&out, long_lines);
    try std.testing.expectEqualStrings("zui long copy line 000007\nzui long copy line 012000\n", out.buffered());
}
