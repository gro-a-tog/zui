//! Opens one window, shows a flat color in it, and prints every event the
//! platform reports, one a line. A press of the left button changes the
//! color, so that a click shows in a screenshot.
//!
//! It is the platform's proof before a renderer exists, and it runs only
//! inside the compositor of the `verify-zui` skill.

const std = @import("std");
const Io = std.Io;

const Platform = @import("wayland");
const zui = @import("zui");
const input = zui.input;

const colors = [_]zui.geometry.Color{ .rgb(0x2d6cdf), .rgb(0xdf6c2d), .rgb(0x2ddf6c) };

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

    var color: usize = 0;
    var envelopes: [32]input.Envelope = undefined;
    while (true) {
        const count = try platform.wait(.none, &envelopes);
        for (envelopes[0..count]) |envelope| {
            try printEnvelope(out, envelope);
            switch (envelope.event) {
                .resize => {
                    try window.fill(colors[color]);
                    window.requestFrame();
                },
                .pointer_button => |button| if (button.pressed and button.button == .left) {
                    color = (color + 1) % colors.len;
                    try window.fill(colors[color]);
                    window.requestFrame();
                },
                .close_requested => return out.flush(),
                else => {},
            }
        }
        try out.flush();
    }
}

fn printEnvelope(out: *Io.Writer, envelope: input.Envelope) Io.Writer.Error!void {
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
        .text => |text| try out.print("text \"{s}\"", .{text.slice()}),
        .resize => |resize| try out.print("resize {d}x{d} scale {d}", .{ resize.size.w, resize.size.h, resize.scale }),
        .frame_ready => try out.writeAll("frame_ready"),
        .close_requested => try out.writeAll("close_requested"),
    }
    try out.writeByte('\n');
}

test printEnvelope {
    var buffer: [256]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    const window: input.WindowId = @fromBackingInt(3);
    try printEnvelope(&out, .{ .window = window, .event = .{ .resize = .{ .size = .{ .w = 1280, .h = 720 }, .scale = 1.5 } } });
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
    try std.testing.expectEqualStrings(
        \\window 3: resize 1280x720 scale 1.5
        \\window 3: pointer_button left pressed at 10.5,20
        \\window 3: key ctrl+shift+'p' pressed repeat
        \\window 3: key enter released
        \\window 3: key ctrl+U+0000 pressed
        \\window 3: text "é"
        \\
    , out.buffered());
}
