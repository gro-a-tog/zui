//! Tests of the motions of `box-shadow`, `text-shadow` and the outline.

const std = @import("std");
const testing = std.testing;
const animation = @import("../../animation.zig");
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const scene = @import("../../scene.zig");
const Software = @import("../../software/Renderer.zig");
const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");
const Look = @import("Look.zig");
const examples = @import("examples.zig");
const font_size_examples = @import("font_size_examples.zig");
const expectSamePicture = @import("motion_examples.zig").expectSamePicture;
const Card = font_size_examples.Card;
const Dial = font_size_examples.Dial;
const stepTo = font_size_examples.stepTo;
const Color = geometry.Color;
const Shadow = style.Shadow;

/// The decor of the element named `id`, or one of nothing.
fn decorOf(window: *const TestWindow, id: Tape.Id) Tape.Decor {
    const tape = &window.core.views.items(.tape)[0];
    const node = examples.find(window, id);
    return if (tape.decorOf(node)) |found| tape.decors.items[found] else .init(node, .{});
}

/// Checks the shadows that the element named `id` of `window` shows.
fn expectShadows(window: *const TestWindow, id: Tape.Id, expected: []const Shadow) !void {
    const decor = decorOf(window, id);
    const more = decor.effect.moreShadows();
    errdefer std.debug.print("expected {any}, found {any} and {any}\n", .{ expected, decor.shadow, more });
    try testing.expectEqual(expected.len, more.len + @intFromBool(decor.shadow != null));
    for (expected, 0..) |wanted, i| try expectShadow(wanted, if (i == 0) decor.shadow.? else more[i - 1]);
}

fn expectShadow(wanted: Shadow, shown: Shadow) !void {
    try testing.expectApproxEqAbs(wanted.offset.x, shown.offset.x, 0.01);
    try testing.expectApproxEqAbs(wanted.offset.y, shown.offset.y, 0.01);
    try testing.expectApproxEqAbs(wanted.blur, shown.blur, 0.02);
    try testing.expectApproxEqAbs(wanted.spread, shown.spread, 0.02);
    try testing.expectEqual(wanted.inset, shown.inset);
    try expectColor(wanted.color, shown.color);
}

/// Checks a color within what rounding may take from a channel.
fn expectColor(wanted: Color, shown: Color) !void {
    inline for (.{ "r", "g", "b", "a" }) |channel| {
        errdefer std.debug.print("expected {any}, found {any}\n", .{ wanted, shown });
        try testing.expect(@abs(@as(i16, @field(wanted, channel)) - @field(shown, channel)) <= 1);
    }
}

fn cast(y: f32, blur: f16, spread: f16, color: Color) Shadow {
    return .{ .offset = .{ .x = 0, .y = y }, .blur = blur, .spread = spread, .color = color };
}

fn inset(y: f32, blur: f16, spread: f16, color: Color) Shadow {
    var shadow = cast(y, blur, spread, color);
    shadow.inset = true;
    return shadow;
}

/// The shadows of the text inside the element named `id`.
fn textShadows(window: *const TestWindow, id: Tape.Id) []const style.TextShadow {
    const tape = &window.core.views.items(.tape)[0];
    const shadows = tape.text_shadows orelse return &.{};
    return shadows.around(tape, examples.find(window, id) + 1).list();
}

fn expectTexts(shown: []const style.TextShadow, expected: []const style.TextShadow) !void {
    errdefer std.debug.print("expected {any}, found {any}\n", .{ expected, shown });
    try testing.expectEqual(expected.len, shown.len);
    for (expected, shown) |wanted, found| {
        try testing.expectApproxEqAbs(wanted.offset.x, found.offset.x, 0.01);
        try testing.expectApproxEqAbs(wanted.offset.y, found.offset.y, 0.01);
        try testing.expectApproxEqAbs(wanted.blur, found.blur, 0.02);
        try expectColor(wanted.color.?, found.color.?);
    }
}

/// Checks that the last frame ran no body and laid nothing out.
fn expectQuiet(window: *const TestWindow) !void {
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(0, window.core.stats.layouts);
}

const ring: Color = .rgb(0x4060ff);

test "a transition moves every shadow of a list, with no body and no layout" {
    for ([_][]const u8{ "box-shadow", "all" }) |name| {
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\.inner {{ width: 40px; height: 20px; box-shadow: 0 2px 4px #000000, 0 0 0 0px #4060ff; transition: {s} 1s linear }}
            \\.on .inner {{ box-shadow: 0 6px 8px 2px #ff0000, 0 0 0 4px #4060ff }}
        , .{name}));
        defer dial.window.deinit();
        const inner: Tape.Id = .named("inner");
        try dial.turn(true);
        try expectShadows(&dial.window, inner, &.{ cast(2, 4, 0, .rgb(0)), cast(0, 0, 0, ring) });
        try dial.step(500);
        try expectQuiet(&dial.window);
        try expectShadows(&dial.window, inner, &.{ cast(4, 6, 1, .rgb(0x800000)), cast(0, 0, 2, ring) });
        // A body that runs meanwhile declares the end again.
        try dial.turn(true);
        try expectShadows(&dial.window, inner, &.{ cast(4, 6, 1, .rgb(0x800000)), cast(0, 0, 2, ring) });
        // Sent back, it takes as long as it went (css-transitions-1
        // §reversing).
        try dial.turn(false);
        try dial.step(750);
        try expectShadows(&dial.window, inner, &.{ cast(3, 5, 0.5, .rgb(0x400000)), cast(0, 0, 1, ring) });
        try dial.step(1001);
        try expectShadows(&dial.window, inner, &.{ cast(2, 4, 0, .rgb(0)), cast(0, 0, 0, ring) });
        try testing.expectEqual(0, dial.window.core.scene.animations.active.items.len);
    }
}

test "a list and none, and lists of two lengths, move with transparent shadows of the same side (css-backgrounds-3 §shadow-interpolation)" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { box-shadow: 0 0 0 2px #ff0000; transition: box-shadow 1s linear }
        \\.on { box-shadow: 0 0 0 4px #ff0000, inset 0 0 0 8px #0000ff, 0 4px #00ff00 }
        \\.inner { box-shadow: 0 0 0 2px #ff0000, inset 0 4px #0000ff; transition: box-shadow 1s linear }
        \\.on .inner { box-shadow: none }
    );
    defer dial.window.deinit();
    const card: Tape.Id = .named("card");
    const inner: Tape.Id = .named("inner");
    try dial.turn(true);
    try expectShadows(&dial.window, card, &.{ cast(0, 0, 2, .rgb(0xff0000)), inset(0, 0, 0, .transparent), cast(0, 0, 0, .transparent) });
    try dial.step(500);
    try expectQuiet(&dial.window);
    try expectShadows(&dial.window, card, &.{ cast(0, 0, 3, .rgb(0xff0000)), inset(0, 0, 4, .rgba(0x0000ff80)), cast(2, 0, 0, .rgba(0x00ff0080)) });
    try expectShadows(&dial.window, inner, &.{ cast(0, 0, 1, .rgba(0xff000080)), inset(2, 0, 0, .rgba(0x0000ff80)) });
    try dial.step(1000);
    try expectShadows(&dial.window, card, &.{ cast(0, 0, 4, .rgb(0xff0000)), inset(0, 0, 8, .rgb(0x0000ff)), cast(4, 0, 0, .rgb(0x00ff00)) });
    try expectShadows(&dial.window, inner, &.{});
    try dial.turn(false);
    try dial.step(1500);
    try expectShadows(&dial.window, inner, &.{ cast(0, 0, 1, .rgba(0xff000080)), inset(2, 0, 0, .rgba(0x0000ff80)) });
    try dial.step(2000);
    try expectShadows(&dial.window, card, &.{cast(0, 0, 2, .rgb(0xff0000))});
}

test "a new list takes over from where the last one shows" {
    var dial: Dial = .{};
    try dial.init(
        \\.inner { box-shadow: 0 0 0 0px #000000, 0 8px #000000; transition: box-shadow 1s linear }
        \\.on .inner { box-shadow: 0 0 0 8px #000000, 0 0px #000000 }
        \\.inner:hover { box-shadow: 0 0 0 2px #000000, 0 0px #000000, 0 0 0 6px #000000 }
        \\.card { width: 100px; height: 100px }
        \\.inner { width: 40px; height: 40px }
    );
    defer dial.window.deinit();
    const inner: Tape.Id = .named("inner");
    try dial.turn(true);
    try dial.step(500);
    try expectShadows(&dial.window, inner, &.{ cast(0, 0, 4, .rgb(0)), cast(4, 0, 0, .rgb(0)) });
    try dial.window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 5 } });
    try dial.window.frame();
    try testing.expectEqual(0, dial.window.core.stats.views_rendered);
    try dial.step(1000);
    try expectQuiet(&dial.window);
    try expectShadows(&dial.window, inner, &.{ cast(0, 0, 3, .rgb(0)), cast(2, 0, 0, .rgb(0)), cast(0, 0, 3, .rgba(0x00000080)) });
    try dial.step(1500);
    try expectShadows(&dial.window, inner, &.{ cast(0, 0, 2, .rgb(0)), cast(0, 0, 0, .rgb(0)), cast(0, 0, 6, .rgb(0)) });
}

test "a transition jumps where an outer shadow meets an inset one, and turns halfway where it allows discrete values (css-transitions-2 §discrete)" {
    for ([_]bool{ false, true }) |is_allowed| {
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\.inner {{ box-shadow: 0 0 0 2px #ff0000, 0 4px #0000ff; transition: box-shadow 1s linear {s} }}
            \\.on .inner {{ box-shadow: 0 0 0 4px #ff0000, inset 0 8px #0000ff }}
        , .{if (is_allowed) "allow-discrete" else ""}));
        defer dial.window.deinit();
        const inner: Tape.Id = .named("inner");
        const before = [_]Shadow{ cast(0, 0, 2, .rgb(0xff0000)), cast(4, 0, 0, .rgb(0x0000ff)) };
        const after = [_]Shadow{ cast(0, 0, 4, .rgb(0xff0000)), inset(8, 0, 0, .rgb(0x0000ff)) };
        try dial.turn(true);
        try expectShadows(&dial.window, inner, if (is_allowed) &before else &after);
        try dial.step(400);
        try expectShadows(&dial.window, inner, if (is_allowed) &before else &after);
        try dial.step(600);
        try expectShadows(&dial.window, inner, &after);
        try dial.step(1000);
        try expectShadows(&dial.window, inner, &after);
    }
}

test "keyframes move a list, turn halfway between an outer and an inset shadow, and go back to what the sheet declares" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes pulse { from { box-shadow: 0 0 0 0px #ff0000, 0 2px #0000ff } to { box-shadow: 0 0 0 8px #ff000000, 0 6px #0000ff } }
        \\@keyframes flip { from { box-shadow: 0 2px #ff0000 } to { box-shadow: inset 0 4px #ff0000, 0 2px #0000ff } }
        \\.card { box-shadow: 0 1px #00ff00 }
        \\.on { animation: pulse 1s linear }
        \\.on .inner { animation: flip 1s linear }
    );
    defer dial.window.deinit();
    const card: Tape.Id = .named("card");
    const inner: Tape.Id = .named("inner");
    try dial.turn(true);
    try expectShadows(&dial.window, card, &.{ cast(0, 0, 0, .rgb(0xff0000)), cast(2, 0, 0, .rgb(0x0000ff)) });
    try dial.step(500);
    try expectQuiet(&dial.window);
    try expectShadows(&dial.window, card, &.{ cast(0, 0, 4, .rgba(0xff000080)), cast(4, 0, 0, .rgb(0x0000ff)) });
    try expectShadows(&dial.window, inner, &.{ inset(4, 0, 0, .rgb(0xff0000)), cast(2, 0, 0, .rgb(0x0000ff)) });
    try dial.step(501);
    try dial.turn(true);
    try dial.step(1001);
    try expectShadows(&dial.window, card, &.{cast(1, 0, 0, .rgb(0x00ff00))});
    try expectShadows(&dial.window, inner, &.{});
    try dial.turn(false);
    try dial.turn(true);
    try dial.step(1251);
    try expectShadows(&dial.window, inner, &.{cast(2, 0, 0, .rgb(0xff0000))});
}

test "keyframes add their shadows after the list of the sheet, or accumulate on it (web-animations-1 §composite-operations)" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes more { from { box-shadow: 0 0 0 2px #ff0000 } to { box-shadow: 0 0 0 6px #ff0000 } }
        \\@keyframes end { to { box-shadow: 0 0 0 6px #ff0000 } }
        \\.card, .inner { box-shadow: 0 2px #0000ff, inset 0 0 0 1px #00ff00 }
        \\.card { animation: more 1s linear infinite; animation-composition: add }
        \\.inner { animation: more 1s linear infinite; animation-composition: accumulate }
        \\.on .inner { animation: end 1s linear infinite; animation-composition: add }
    );
    defer dial.window.deinit();
    const card: Tape.Id = .named("card");
    const inner: Tape.Id = .named("inner");
    try dial.step(500);
    try expectQuiet(&dial.window);
    try expectShadows(&dial.window, card, &.{ cast(2, 0, 0, .rgb(0x0000ff)), inset(0, 0, 1, .rgb(0x00ff00)), cast(0, 0, 4, .rgb(0xff0000)) });
    try expectShadows(&dial.window, inner, &.{ cast(2, 0, 4, .rgb(0xff00ff)), inset(0, 0, 1, .rgb(0x00ff00)) });
    // A frame that names no list has the element's own, and shadows of
    // nothing stand across from what the other adds.
    try dial.turn(true);
    try dial.step(1000);
    try expectShadows(&dial.window, inner, &.{ cast(2, 0, 0, .rgb(0x0000ff)), inset(0, 0, 1, .rgb(0x00ff00)), cast(0, 0, 3, .rgba(0xff000080)) });
}

test "a list takes a variable and the text's color where an item names them, in the sheet and in a keyframe" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes glow { from { box-shadow: 0 0 0 var(--ring), 0 2px } to { box-shadow: 0 0 0 calc(var(--ring) * 3), 0 4px currentcolor } }
        \\.card { color: #ff0000; --ring: 2px; transition: box-shadow 1s linear; box-shadow: 0 0 0 var(--ring), 0 2px currentcolor }
        \\.on { --ring: 6px; color: #0000ff }
        \\.inner { animation: glow 1s linear infinite }
    );
    defer dial.window.deinit();
    const card: Tape.Id = .named("card");
    const inner: Tape.Id = .named("inner");
    try dial.step(500);
    try expectShadows(&dial.window, inner, &.{ cast(0, 0, 4, .rgb(0xff0000)), cast(3, 0, 0, .rgb(0xff0000)) });
    try dial.turn(true);
    try expectShadows(&dial.window, inner, &.{ cast(0, 0, 12, .rgb(0x0000ff)), cast(3, 0, 0, .rgb(0x0000ff)) });
    try dial.step(1000);
    try expectShadows(&dial.window, card, &.{ cast(0, 0, 4, .rgb(0x800080)), cast(2, 0, 0, .rgb(0x800080)) });
}

test "a shadow and an outline of a keyframe that name no color take that of each element" {
    for ([_][]const u8{ "box-shadow: 0 8px", "box-shadow: 0 8px, 0 0 0 4px #00ff00", "outline: 4px solid" }) |sets| {
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\@keyframes glow {{ to {{ {s} }} }}
            \\.card {{ color: #ff0000; box-shadow: 0 0; outline: 2px solid; animation: glow 1s linear }}
            \\.inner {{ color: #0000ff; box-shadow: 0 0; outline: 2px solid; animation: glow 1s linear }}
        , .{sets}));
        defer dial.window.deinit();
        try dial.step(500);
        for ([_]Tape.Id{ .named("card"), .named("inner") }, [_]Color{ .rgb(0xff0000), .rgb(0x0000ff) }) |id, color| {
            errdefer std.debug.print("{s} of {any}\n", .{ sets, color });
            const is_outline = std.mem.startsWith(u8, sets, "outline");
            try expectOutline(&dial.window, id, if (is_outline) 3 else 2, 0, .solid, color);
            try expectShadow(cast(if (is_outline) 0 else 4, 0, 0, color), decorOf(&dial.window, id).shadow.?);
        }
    }
}

test "a list starts from its starting style and from a look (css-transitions-2 §defining-before-change-style)" {
    var dial: Dial = .{};
    try dial.init(
        \\.inner { width: 40px; height: 20px; box-shadow: 0 0 0 2px #ff0000, 0 4px #0000ff; transition: box-shadow 1s linear }
        \\@starting-style { .inner { box-shadow: 0 0 0 6px #ff0000 } }
    );
    defer dial.window.deinit();
    const inner: Tape.Id = .named("inner");
    try expectShadows(&dial.window, inner, &.{ cast(0, 0, 6, .rgb(0xff0000)), cast(0, 0, 0, .transparent) });
    try dial.step(500);
    try expectQuiet(&dial.window);
    try expectShadows(&dial.window, inner, &.{ cast(0, 0, 4, .rgb(0xff0000)), cast(2, 0, 0, .rgba(0x0000ff80)) });
    try dial.step(1000);
    try expectShadows(&dial.window, inner, &.{ cast(0, 0, 2, .rgb(0xff0000)), cast(4, 0, 0, .rgb(0x0000ff)) });
}

test "a transition moves every shadow of a text, one that text inside takes over, and none (css-text-decor-3 §text-shadow-property)" {
    for ([_][]const u8{ "card", "inner" }) |class| {
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\.{s} {{ text-shadow: 0 2px 4px #000000, 1px 0 #ff0000; transition: text-shadow 1s linear }}
            \\.on.{s}, .on .{s} {{ text-shadow: 0 6px 0px #000000, 3px 0 #0000ff, 0 2px #00ff00 }}
        , .{ class, class, class }));
        defer dial.window.deinit();
        const inner: Tape.Id = .named("inner");
        try dial.turn(true);
        try dial.step(500);
        try expectQuiet(&dial.window);
        try expectTexts(textShadows(&dial.window, inner), &.{
            .{ .offset = .{ .x = 0, .y = 4 }, .blur = 2, .color = .rgb(0) },
            .{ .offset = .{ .x = 2, .y = 0 }, .color = .rgb(0x800080) },
            .{ .offset = .{ .x = 0, .y = 1 }, .color = .rgba(0x00ff0080) },
        });
        try dial.step(1000);
        try expectTexts(textShadows(&dial.window, inner), &.{
            .{ .offset = .{ .x = 0, .y = 6 }, .color = .rgb(0) },
            .{ .offset = .{ .x = 3, .y = 0 }, .color = .rgb(0x0000ff) },
            .{ .offset = .{ .x = 0, .y = 2 }, .color = .rgb(0x00ff00) },
        });
        try dial.turn(false);
        try dial.step(2000);
        try testing.expectEqual(2, textShadows(&dial.window, inner).len);
    }
}

test "a text's shadows come from none and go to none" {
    var dial: Dial = .{};
    try dial.init(
        \\.inner { color: #ff0000; transition: text-shadow 1s linear }
        \\.on .inner { text-shadow: 0 4px, 2px 0 #0000ff }
    );
    defer dial.window.deinit();
    const inner: Tape.Id = .named("inner");
    for (0..2) |round| {
        const start: i96 = @intCast(round * 2000);
        try dial.turn(true);
        try expectTexts(textShadows(&dial.window, inner), &.{ .{ .offset = .{ .x = 0, .y = 0 }, .color = .transparent }, .{ .offset = .{ .x = 0, .y = 0 }, .color = .transparent } });
        try dial.step(start + 500);
        try expectTexts(textShadows(&dial.window, inner), &.{ .{ .offset = .{ .x = 0, .y = 2 }, .color = .rgba(0xff000080) }, .{ .offset = .{ .x = 1, .y = 0 }, .color = .rgba(0x0000ff80) } });
        try dial.step(start + 1000);
        try dial.turn(false);
        try dial.step(start + 1500);
        try expectTexts(textShadows(&dial.window, inner), &.{ .{ .offset = .{ .x = 0, .y = 2 }, .color = .rgba(0xff000080) }, .{ .offset = .{ .x = 1, .y = 0 }, .color = .rgba(0x0000ff80) } });
        try dial.step(start + 2000);
        try expectTexts(textShadows(&dial.window, inner), &.{});
    }
}

/// Checks the outline that the element named `id` shows.
fn expectOutline(window: *const TestWindow, id: Tape.Id, width: f32, offset: f32, line: style.BorderStyle, color: Color) !void {
    const outline = decorOf(window, id).effect.outline orelse style.Outline{ .style = .none };
    errdefer std.debug.print("found {any}\n", .{outline});
    try testing.expectApproxEqAbs(width, outline.width, 0.01);
    try testing.expectApproxEqAbs(offset, outline.offset, 0.01);
    try testing.expectEqual(line, outline.style);
    try expectColor(color, outline.color);
}

test "a transition moves the width, the color and the offset of an outline, with no body and no layout (css-ui-4 §outline)" {
    var dial: Dial = .{};
    try dial.init(
        \\.inner { width: 40px; height: 20px; outline: 2px solid #ff0000; outline-offset: 0px; transition: outline 1s linear, outline-offset 1s linear }
        \\.on .inner { outline: 6px solid #0000ff; outline-offset: 4px }
    );
    defer dial.window.deinit();
    const inner: Tape.Id = .named("inner");
    try dial.turn(true);
    try expectOutline(&dial.window, inner, 2, 0, .solid, .rgb(0xff0000));
    try dial.step(500);
    try expectQuiet(&dial.window);
    try expectOutline(&dial.window, inner, 4, 2, .solid, .rgb(0x800080));
    try dial.turn(false);
    try dial.step(750);
    try expectOutline(&dial.window, inner, 3, 1, .solid, .rgb(0xbf0040));
    try dial.step(1001);
    try expectOutline(&dial.window, inner, 2, 0, .solid, .rgb(0xff0000));
    try testing.expectEqual(0, dial.window.core.scene.animations.active.items.len);
}

/// A card that holds a view of a text, which may sit in another view of its
/// own element.
const Nested = struct {
    pub const Props = struct { is_on: *const bool, renders: *u32 };

    pub fn render(_: *Nested, ui: *Ui, props: Props) !void {
        const card = ui.open(.{ .id = .named("card"), .classes = if (props.is_on.*) examples.classes(&.{ "card", "on" }) else examples.classes(&.{"card"}) });
        defer ui.close(card);
        _ = ui.mount(Middle, .{ .renders = props.renders }, .{ .id = .named("middle") });
    }

    const Middle = struct {
        pub const Props = struct { renders: *u32 };

        pub fn render(_: *Middle, ui: *Ui, props: Middle.Props) !void {
            props.renders.* += 1;
            const row = ui.open(.{});
            defer ui.close(row);
            _ = ui.mount(Leaf, .{ .renders = props.renders }, .{ .id = .named("leaf") });
        }
    };

    const Leaf = struct {
        pub const Props = struct { renders: *u32 };

        pub fn render(_: *Leaf, ui: *Ui, props: Leaf.Props) !void {
            props.renders.* += 1;
            const row = ui.open(.{ .classes = examples.classes(&.{"leaf"}) });
            defer ui.close(row);
            ui.write("a", .{});
        }
    };
};

/// The glyphs that the segments of `window` draw in each color but white,
/// from the left.
fn glyphsOf(window: *const TestWindow, buffer: []scene.Record) usize {
    var len: usize = 0;
    for (window.core.scene.segments.items) |*segment| for (segment.records.items) |record| {
        if (record.kind != .glyph) continue;
        buffer[len] = record;
        len += 1;
    };
    return len;
}

test "the text shadows an element moves reach the texts of the views mounted inside it, whose bodies do not run" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var is_on = false;
    var renders: u32 = 0;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Nested, .{ .is_on = &is_on, .renders = &renders }, .{ .sheet =
        \\.card { color: #ffffff; text-shadow: 0 2px #ff0000, 0 4px #0000ff; transition: text-shadow 1s linear }
        \\.on { text-shadow: 0 10px #ff0000, 0 24px #0000ff, 0 40px #00ff00 }
    });
    defer window.deinit();
    try window.frame();
    for (0..2) |round| {
        const start: i96 = @intCast(round * 2000);
        is_on = true;
        window.invalidate();
        try window.frame();
        renders = 0;
        for ([_]struct { i96, []const f32 }{
            .{ 250, &.{ 10, 9, 4 } },
            .{ 500, &.{ 20, 14, 6 } },
            .{ 1000, &.{ 40, 24, 10 } },
        }) |at| {
            const before = failing.allocations;
            try stepTo(&window, start + at[0]);
            if (round == 1 and at[0] == 500) try testing.expectEqual(before, failing.allocations);
            var buffer: [8]scene.Record = undefined;
            const glyphs = buffer[0..glyphsOf(&window, &buffer)];
            try testing.expectEqual(4, glyphs.len);
            // The last shadow lies under those before it, and the text over
            // all of them.
            for (glyphs[0..3], at[1]) |glyph, down| try testing.expectApproxEqAbs(down, glyph.rect.y - glyphs[3].rect.y, 0.5);
        }
        is_on = false;
        window.invalidate();
        try window.frame();
        try stepTo(&window, start + 2000);
        var buffer: [8]scene.Record = undefined;
        try testing.expectEqual(3, glyphsOf(&window, &buffer));
    }
    try testing.expectEqual(0, renders);
}

test "the views inside keep the text shadows that an ended animation holds while a transition moves under it" {
    // One shadow is handed by value and a list by where it is kept.
    for ([_][2][]const u8{ .{ "0 10px #ff0000", "" }, .{ "0 20px #0000ff", ", 0 10px #ff0000" } }) |held| {
        var buffer: [512]u8 = undefined;
        var is_on = false;
        var renders: u32 = 0;
        var window: TestWindow = try .init(testing.allocator, testing.io, Nested, .{ .is_on = &is_on, .renders = &renders }, .{ .sheet = try std.mem.print(&buffer,
            \\@keyframes held {{ to {{ text-shadow: {s}{s} }} }}
            \\.card {{ color: #ffffff; text-shadow: 0 2px #ff0000; transition: text-shadow 1s linear; animation: held 100ms linear forwards }}
            \\.on {{ text-shadow: 0 30px #ff0000 }}
        , .{ held[0], held[1] }) });
        defer window.deinit();
        try window.frame();
        for ([_]i96{ 200, 500, 700, 1200, 1400, 1600 }) |ms| {
            if (ms == 500) {
                is_on = true;
                window.invalidate();
            }
            try stepTo(&window, ms);
            errdefer std.debug.print("{s}{s} at {d} ms\n", .{ held[0], held[1], ms });
            var kept: [8]scene.Record = undefined;
            const glyphs = kept[0..glyphsOf(&window, &kept)];
            const downs: []const f32 = if (held[1].len == 0) &.{10} else &.{ 10, 20 };
            try testing.expectEqual(downs.len + 1, glyphs.len);
            for (glyphs[0..downs.len], downs) |glyph, down| try testing.expectApproxEqAbs(down, glyph.rect.y - glyphs[downs.len].rect.y, 0.5);
        }
    }
}

test "keyframes give text shadows to an element that no rule gives any, and to the views inside it" {
    var is_on = false;
    var renders: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Nested, .{ .is_on = &is_on, .renders = &renders }, .{ .sheet =
        \\@keyframes fall { from { text-shadow: 0 10px #ff0000 } to { text-shadow: 0 30px #ff0000, 0 20px #0000ff } }
        \\.card { color: #ffffff; animation: fall 1s linear }
    });
    defer window.deinit();
    try window.frame();
    for ([_]struct { i96, []const f32 }{ .{ 500, &.{ 10, 20 } }, .{ 1100, &.{} } }) |at| {
        try stepTo(&window, at[0]);
        var buffer: [8]scene.Record = undefined;
        const glyphs = buffer[0..glyphsOf(&window, &buffer)];
        try testing.expectEqual(at[1].len + 1, glyphs.len);
        for (glyphs[0..at[1].len], at[1]) |glyph, down| try testing.expectApproxEqAbs(down, glyph.rect.y - glyphs[at[1].len].rect.y, 0.5);
    }
}

test "a keyframe adds its shadows and its filters or replaces with them as it says itself (box-shadow-composition.html, filter-composition.html)" {
    const Said = struct { from: []const u8 = "", to: []const u8 = "", shows: []const Shadow, blurs: []const f32 };
    const under = cast(4, 8, 0, .rgb(0x204060));
    for ([_]Said{
        .{ .from = "animation-composition: add", .to = "animation-composition: add", .shows = &.{ under, cast(15, 30, 0, .rgb(0x808080)) }, .blurs = &.{ 5, 8 } },
        .{ .shows = &.{cast(15, 30, 0, .rgb(0x808080))}, .blurs = &.{8} },
        .{ .from = "animation-composition: accumulate", .to = "animation-composition: accumulate", .shows = &.{cast(19, 38, 0, .rgb(0xa0c0e0))}, .blurs = &.{13} },
        .{ .from = "animation-composition: accumulate", .shows = &.{cast(17, 34, 0, .rgb(0x90a0b0))}, .blurs = &.{10.5} },
    }) |said| {
        errdefer std.debug.print("{s} to {s}\n", .{ said.from, said.to });
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\@keyframes part {{ from {{ box-shadow: 0 10px 20px #404040; filter: blur(6px); {s} }} to {{ box-shadow: 0 20px 40px #c0c0c0; filter: blur(10px); {s} }} }}
            \\.inner {{ box-shadow: 0 4px 8px #204060; filter: blur(5px); animation: part 1s linear -0.5s paused }}
        , .{ said.from, said.to }));
        defer dial.window.deinit();
        try expectShadows(&dial.window, .named("inner"), said.shows);
        const filters = decorOf(&dial.window, .named("inner")).effect.filter;
        try testing.expectEqual(said.blurs.len, filters.len);
        for (said.blurs, filters) |wanted, filter| try testing.expectApproxEqAbs(wanted, filter.blur, 0.01);
    }
}

test "zoom scales the lengths of the shadows and the outlines of keyframes (css-viewport-1 §zoom-property)" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes grown {
        \\  from { box-shadow: 0 0 #ff0000, 0 0 #0000ff; outline: 2px solid #ff0000; outline-offset: 0 }
        \\  to { box-shadow: 0 4px 2px #ff0000, 0 8px 0 6px #0000ff; outline: 6px solid #ff0000; outline-offset: 10px }
        \\}
        \\.inner { zoom: 2; animation: grown 1s linear }
    );
    defer dial.window.deinit();
    try dial.step(500);
    const inner: Tape.Id = .named("inner");
    try expectShadows(&dial.window, inner, &.{ cast(4, 2, 0, .rgb(0xff0000)), cast(8, 0, 6, .rgb(0x0000ff)) });
    try expectOutline(&dial.window, inner, 8, 10, .solid, .rgb(0xff0000));
}

test "a text shadow in currentcolor takes the color of each text, at rest and between two in currentcolor" {
    for ([_][]const u8{ "0 2px", "0 2px, 2px 0" }) |list| {
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\.card {{ color: #ff0000; text-shadow: {s}; transition: all 1s linear }}
            \\.on {{ text-shadow: 0 6px, 6px 0 }}
            \\.inner {{ color: #0000ff }}
        , .{list}));
        defer dial.window.deinit();
        const inner: Tape.Id = .named("inner");
        for (textShadows(&dial.window, inner)) |shadow| try testing.expectEqual(null, shadow.color);
        try dial.turn(true);
        try dial.step(500);
        const shown = textShadows(&dial.window, inner);
        try testing.expectEqual(4, shown[0].offset.y);
        try testing.expectEqual(null, shown[0].color);
        // One that comes from nothing fades in, in the color of the text.
        if (std.mem.eql(u8, list, "0 2px")) try expectColor(.rgba(0x0000ff80), shown[1].color.?) else try testing.expectEqual(null, shown[1].color);
        try dial.step(1000);
        for (textShadows(&dial.window, inner)) |shadow| try testing.expectEqual(null, shadow.color);
        try testing.expectEqual(2, textShadows(&dial.window, inner).len);
    }
}

test "an outline grows out of an element that has none, whose style jumps, and the shorthand leaves its offset (css-ui-4 §outline)" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { transition: outline 1s linear, outline-offset 1s linear }
        \\.on { outline: 6px solid #0000ff; outline-offset: 4px }
        \\.inner { color: #ff0000; outline-width: 2px; transition: outline 1s linear }
        \\.on .inner { outline: 6px dashed #0000ff; outline-offset: 4px }
    );
    defer dial.window.deinit();
    const card: Tape.Id = .named("card");
    const inner: Tape.Id = .named("inner");
    try dial.turn(true);
    try expectOutline(&dial.window, inner, 2, 4, .dashed, .rgb(0xff0000));
    try dial.step(500);
    try expectQuiet(&dial.window);
    try expectOutline(&dial.window, card, 4, 2, .solid, .rgb(0x000080));
    try expectOutline(&dial.window, inner, 4, 4, .dashed, .rgb(0x800080));
    try dial.step(1000);
    try expectOutline(&dial.window, inner, 6, 4, .dashed, .rgb(0x0000ff));
    // The outline that goes shows no more, though its parts still move.
    try dial.turn(false);
    try testing.expectEqual(.none, (decorOf(&dial.window, card).effect.outline orelse style.Outline{ .style = .none }).style);
    try dial.step(1500);
    try dial.turn(true);
    try expectOutline(&dial.window, card, 4, 2, .solid, .rgb(0x000080));
}

/// How many parts of an outline the motions of `window` hold.
fn countOutlineEntries(window: *const TestWindow) usize {
    var count: usize = 0;
    for (window.core.scene.animations.entries.keys()) |key| switch (key.property) {
        .outline_color, .outline_width, .outline_offset, .outline_style => count += 1,
        else => {},
    };
    return count;
}

test "a transition of every property holds nothing of an outline that its element has not, before and after a change" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { width: 200px; height: 100px }
        \\.inner { width: 40px; height: 20px; transition: all 1s linear }
        \\.inner:hover { background-color: #ff0000 }
        \\.on .inner { outline: 4px solid #ff0000 }
    );
    defer dial.window.deinit();
    try testing.expect(dial.window.core.scene.animations.entries.count() != 0);
    try testing.expectEqual(0, countOutlineEntries(&dial.window));
    try dial.window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 5 } });
    try dial.window.frame();
    try dial.step(500);
    try testing.expectEqual(0, countOutlineEntries(&dial.window));
    // Its offset stays where it was.
    try dial.turn(true);
    try testing.expectEqual(3, countOutlineEntries(&dial.window));
}

test "a transition of every property moves an outline that comes and goes as one of the outline alone does" {
    const alone = "outline 1s linear, outline-offset 1s linear";
    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{ alone, "all 1s linear", "" },
        .{ alone, "color 1s linear, " ++ alone, "" },
        .{ "outline 1s linear allow-discrete, outline-offset 1s linear", "all 1s linear allow-discrete", "" },
        .{ alone, "all 1s linear", "@starting-style { .inner { outline: 9px dashed #00ff00 } }" },
        .{ alone, "all 1s linear", "@keyframes line { to { outline: 9px dashed #00ff00 } } .inner { animation: line 700ms linear 300ms }" },
        .{ alone, "all 1s linear", ".card { display: none } .on { display: flex }" },
    };
    for (cases) |case| for ([_]bool{ false, true }) |runs_body| {
        errdefer std.debug.print("{s}, {s}, a body runs: {}\n", .{ case[1], case[2], runs_body });
        var dials: [2]Dial = @splat(.{});
        var len: usize = 0;
        defer for (dials[0..len]) |*dial| dial.window.deinit();
        for (&dials, [_][]const u8{ case[0], case[1] }) |*dial, transition| {
            var buffer: [1024]u8 = undefined;
            try dial.init(try std.mem.print(&buffer,
                \\.card {{ width: 200px; height: 100px }}
                \\.inner {{ width: 40px; height: 20px; color: #ff0000; transition: {s} }}
                \\.on .inner, .inner:hover {{ outline: 7px solid #0000ff; outline-offset: 4px }}
                \\{s}
            , .{ transition, case[2] }));
            len += 1;
        }
        for ([_]?bool{ null, true, null, false, null, null, true, null, null, null, false, null, null }, 0..) |change, i| {
            errdefer std.debug.print("change {d}\n", .{i});
            var shown: [2]style.Outline = undefined;
            for (&dials, &shown) |*dial, *outline| {
                if (change) |is_on| if (runs_body) {
                    try dial.turn(is_on);
                } else {
                    try dial.window.dispatch(.{ .pointer_move = if (is_on) .{ .x = 5, .y = 5 } else .{ .x = 150, .y = 90 } });
                    try dial.window.frame();
                };
                outline.* = decorOf(&dial.window, .named("inner")).effect.outline orelse .{ .style = .none };
                try dial.step(@intCast((i + 1) * 400));
            }
            if (shown[0].style == .none and shown[1].style == .none) continue;
            try testing.expectEqual(shown[0], shown[1]);
        }
    };
}

test "a transition that starts to move an outline as it changes takes the one that was there" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { width: 200px; height: 100px }
        \\.inner { width: 40px; height: 20px; transition: all 1s linear }
        \\.inner:hover { transition: background-color 1s linear; outline: 2px solid #ff0000 }
        \\.on .inner:hover { transition: all 1s linear; outline: 6px solid #ff0000 }
    );
    defer dial.window.deinit();
    const inner: Tape.Id = .named("inner");
    try dial.window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 5 } });
    try dial.window.frame();
    try expectOutline(&dial.window, inner, 2, 0, .solid, .rgb(0xff0000));
    dial.window.core.allowKeep(0);
    try dial.turn(true);
    try dial.step(500);
    try expectOutline(&dial.window, inner, 4, 0, .solid, .rgb(0xff0000));

    // An outline that goes as the transition comes shows for half of it.
    var other: Dial = .{};
    try other.init(
        \\.card { width: 200px; height: 100px }
        \\.inner { width: 40px; height: 20px; color: #ff0000; transition: all 1s linear allow-discrete }
        \\.inner:hover { transition: none; outline: 7px dashed #ff0000 }
    );
    defer other.window.deinit();
    for ([_]geometry.Point{ .{ .x = 5, .y = 5 }, .{ .x = 150, .y = 90 } }) |at| {
        try other.window.dispatch(.{ .pointer_move = at });
        try other.window.frame();
        try expectOutline(&other.window, inner, 7, 0, .dashed, .rgb(0xff0000));
    }
    try other.step(250);
    try expectOutline(&other.window, inner, 6, 0, .dashed, .rgb(0xff0000));
}

test "an outline's style turns halfway where the transition allows discrete values, and in a keyframe (css-transitions-2 §discrete)" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes line { from { outline-style: solid } to { outline-style: dotted } }
        \\.card { outline: 4px solid #ff0000; transition: outline-style 1s linear allow-discrete }
        \\.on { outline-style: dashed }
        \\.inner { outline: 4px solid #ff0000; animation: line 1s linear infinite }
    );
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(400);
    try expectOutline(&dial.window, .named("card"), 4, 0, .solid, .rgb(0xff0000));
    try expectOutline(&dial.window, .named("inner"), 4, 0, .solid, .rgb(0xff0000));
    try dial.step(600);
    try expectQuiet(&dial.window);
    try expectOutline(&dial.window, .named("card"), 4, 0, .dashed, .rgb(0xff0000));
    try expectOutline(&dial.window, .named("inner"), 4, 0, .dotted, .rgb(0xff0000));
}

test "the parts of an outline interpolate and add as outline-*.html of web-platform-tests have it" {
    const Case = struct { []const u8, []const u8, []const u8, f32, f32, Color };
    const cases = [_]Case{
        // Of outline-width-interpolation.html and outline-width-composition.html.
        .{ "outline-width: 0px", "outline-width: 10px", "replace", 3, 0, .rgb(0xff0000) },
        .{ "outline-width: 100px", "outline-width: 200px", "add", 180, 0, .rgb(0xff0000) },
        // Of outline-offset-interpolation.html and outline-offset-composition.html.
        .{ "outline-offset: -5px", "outline-offset: 5px", "replace", 50, -2, .rgb(0xff0000) },
        .{ "outline-offset: 20px", "outline-offset: 40px", "add", 50, 26, .rgb(0xff0000) },
        // Of outline-color-interpolation.html and outline-color-composition.html.
        .{ "outline-color: #ffffff", "outline-color: #ffa500", "replace", 50, 0, .rgb(0xffe4b3) },
        .{ "outline-color: #000000", "outline-color: #0000ff", "replace", 50, 0, .rgb(0x00004d) },
        .{ "outline-color: #0000ff", "outline-color: #00ff00", "add", 50, 0, .rgb(0xff4db3) },
    };
    for (cases) |case| {
        errdefer std.debug.print("{s} to {s}\n", .{ case[0], case[1] });
        var buffer: [512]u8 = undefined;
        var dial: Dial = .{};
        try dial.init(try std.mem.print(&buffer,
            \\@keyframes part {{ from {{ {s} }} to {{ {s} }} }}
            \\.inner {{ outline: 50px solid #ff0000; animation: part 1s linear -0.3s paused; animation-composition: {s} }}
        , .{ case[0], case[1], case[2] }));
        defer dial.window.deinit();
        try expectOutline(&dial.window, .named("inner"), case[3], case[4], .solid, case[5]);
    }
}

test "an outline in currentcolor goes to a color and back, and follows the text's color with no transition of its own" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { color: #ff0000 }
        \\.on { color: #00ff00 }
        \\.inner { outline: 4px solid; transition: outline-color 1s linear }
        \\.on .inner { outline-color: #0000ff }
    );
    defer dial.window.deinit();
    const inner: Tape.Id = .named("inner");
    try expectOutline(&dial.window, inner, 4, 0, .solid, .rgb(0xff0000));
    try dial.turn(true);
    try dial.step(500);
    try expectOutline(&dial.window, inner, 4, 0, .solid, .rgb(0x800080));
}

test "a hover and a focus that change only shadows or the outline move them, with no body, no layout and no allocation" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var is_on = false;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Card, .{ .is_on = &is_on }, .{ .sheet =
        \\.card { width: 200px; height: 100px }
        \\.inner { width: 40px; height: 20px; box-shadow: 0 2px 4px #000000, 0 0 0 0px #4060ff, inset 0 2px #ffffff; outline: 0px solid #4060ff; transition: all 1s linear }
        \\.inner:hover { box-shadow: 0 6px 8px #000000, 0 0 0 4px #4060ff, inset 0 6px #ffffff; outline-width: 4px; outline-offset: 2px }
    });
    defer window.deinit();
    try window.frame();
    const inner: Tape.Id = .named("inner");
    for (0..3) |round| {
        const start: i96 = @intCast(round * 4000);
        inline for (.{ geometry.Point{ .x = 5, .y = 5 }, geometry.Point{ .x = 150, .y = 90 } }, 0..) |at, half| {
            try window.dispatch(.{ .pointer_move = at });
            try window.frame();
            try expectQuiet(&window);
            const before = failing.allocations;
            try stepTo(&window, start + half * 2000 + 250);
            try expectQuiet(&window);
            try stepTo(&window, start + half * 2000 + 500);
            try expectQuiet(&window);
            try expectShadows(&window, inner, &.{ cast(4, 6, 0, .rgb(0)), cast(0, 0, 2, ring), inset(4, 0, 0, .rgb(0xffffff)) });
            try expectOutline(&window, inner, 2, 1, .solid, ring);
            if (round == 2) try testing.expectEqual(before, failing.allocations);
            try stepTo(&window, start + half * 2000 + 2000);
        }
    }
    try expectShadows(&window, inner, &.{ cast(2, 4, 0, .rgb(0)), cast(0, 0, 0, ring), inset(2, 0, 0, .rgb(0xffffff)) });
}

/// A box that takes the pointer, whose records a look or a motion may rewrite
/// in place.
const Button = struct {
    pub const Props = struct {};

    pub fn render(_: *Button, ui: *Ui, _: Props) !void {
        ui.close(ui.open(.{ .id = .named("button"), .clickable = true, .classes = examples.classes(&.{"button"}) }));
    }
};

test "the records of a button follow its outline and each of its shadows in every frame of a motion" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Button, .{}, .{ .has_damage = true, .sheet =
        \\.button { width: 40px; height: 20px; margin: 20px; background-color: #ffffff; outline: 2px solid #ff0000; box-shadow: 0 0 0 0px #00ff00, 0 0 0 0px #0000ff; transition: outline 1s linear, outline-offset 1s linear, box-shadow 1s linear }
        \\.button:hover { outline: 6px solid #ff0000; outline-offset: 8px }
        \\.button:active { box-shadow: 0 0 0 4px #00ff00, 0 0 0 12px #0000ff }
    });
    defer window.deinit();
    try window.frame();
    const records = &window.core.scene.segments.items[window.core.views.items(.segment)[0]].records;
    try window.dispatch(.{ .pointer_move = .{ .x = 30, .y = 30 } });
    try window.frame();
    for ([_]i96{ 250, 500, 1000 }) |ms| {
        try stepTo(&window, ms);
        const out = @as(f32, @floatFromInt(ms)) / 1000 * 12 + 2;
        const outline = records.items[records.items.len - 1];
        try testing.expectEqual(Color.rgb(0xff0000), outline.border_color);
        try testing.expectEqual(geometry.Rect{ .x = 20 - out, .y = 20 - out, .w = 40 + 2 * out, .h = 20 + 2 * out }, outline.rect);
    }
    try window.dispatch(.{ .pointer_button = .{ .position = .{ .x = 30, .y = 30 }, .button = .left, .pressed = true } });
    try window.frame();
    try stepTo(&window, 1500);
    try testing.expectEqual(.shadow, records.items[0].kind);
    try testing.expectEqual(Color.rgb(0x0000ff), records.items[0].color);
    try testing.expectEqual(geometry.Rect{ .x = 14, .y = 14, .w = 52, .h = 32 }, scene.drawnRect(records.items[0]));
}

/// Two boxes, one below the other in the flow of a block.
const Neighbors = struct {
    pub const Props = struct {};

    pub fn render(_: *Neighbors, ui: *Ui, _: Props) !void {
        const block = ui.open(.{ .classes = examples.classes(&.{"block"}) });
        defer ui.close(block);
        ui.close(ui.open(.{ .id = .named("first"), .classes = examples.classes(&.{"first"}) }));
        ui.close(ui.open(.{ .classes = examples.classes(&.{"second"}) }));
    }
};

test "an outline that only a motion shows draws over the elements after its own, and one with no style asks for no step of its own" {
    for ([_]struct { []const u8, bool }{
        .{ "outline: 4px none #ff0000; outline-offset: 2px", false },
        .{ "animation: line 1s linear infinite", true },
        .{ "animation: line 1s linear infinite; outline-style: none", true },
    }) |case| {
        const declared, const shows = case;
        var buffer: [512]u8 = undefined;
        var window: TestWindow = try .init(testing.allocator, testing.io, Neighbors, .{}, .{ .sheet = try std.mem.print(&buffer,
            \\@keyframes line {{ to {{ outline: 4px solid #ff0000 }} }}
            \\.block {{ display: block; color: #ff0000 }}
            \\.first {{ width: 20px; height: 20px; background-color: #ffffff; {s} }}
            \\.second {{ width: 20px; height: 20px; background-color: #0000ff }}
        , .{declared}) });
        defer window.deinit();
        try window.frame();
        try stepTo(&window, 750);
        errdefer std.debug.print("{s}\n", .{declared});
        try testing.expectEqual(shows, window.core.views.items(.tape)[0].hasOutline());
        const records = window.core.scene.segments.items[window.core.views.items(.segment)[0]].records.items;
        const last = records[records.len - 1];
        try testing.expectEqual(if (shows) Color.rgb(0xff0000) else Color.transparent, last.border_color);
        try testing.expectEqual(if (shows) Color.transparent else Color.rgb(0x0000ff), last.color);
    }
}

test "outline-offset: inset in a keyframe takes the outline inside by its width (css-ui-4 §outline-offset)" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes line { to { outline: 4px solid #ff0000; outline-offset: inset } }
        \\.inner { outline: 4px solid #ff0000; animation: line 1s linear }
    );
    defer dial.window.deinit();
    try dial.step(500);
    try expectOutline(&dial.window, .named("inner"), 4, -2, .solid, .rgb(0xff0000));
}

/// Boxes that move their shadows and their outlines each in another way, over
/// a view of a text.
const Gallery = struct {
    /// With `takes_pointer` each box has records of its own that a motion may
    /// rewrite in place, as a button's.
    pub const Props = struct { is_on: *const bool, renders: *u32, takes_pointer: bool };

    const kinds = [_][]const u8{ "ring", "deep", "flip", "turned", "outlined", "dashed" };

    pub fn render(_: *Gallery, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = if (props.is_on.*) examples.classes(&.{ "page", "on" }) else examples.classes(&.{"page"}) });
        defer ui.close(page);
        inline for (kinds, 0..) |class, i| {
            const box = ui.open(.{ .id = .index(i), .clickable = props.takes_pointer, .classes = if (props.takes_pointer) comptime examples.classes(&.{ "box", "button", class }) else comptime examples.classes(&.{ "box", class }) });
            defer ui.close(box);
            ui.write("a", .{});
        }
        _ = ui.mount(Nested.Leaf, .{ .renders = props.renders }, .{ .id = .named("leaf") });
    }

    const sheet =
        \\.page { flex-direction: row; flex-wrap: wrap; gap: 16px; padding: 14px; width: 120px; height: 110px; background-color: #e0e4ec; font-size: 12px; color: #14161a; text-shadow: 0 1px #ff0000, 1px 0 #0000ff; transition: text-shadow 300ms linear }
        \\.on { text-shadow: 0 -9px #ff0000, 9px 0 #0000ff80, 0 12px 3px #00a000 }
        \\.box { width: 18px; height: 14px; border-radius: 3px; background-color: #3e63dd; text-shadow: none; transition: all 300ms linear }
        \\.button { transition: box-shadow 300ms linear, outline 300ms linear, outline-offset 300ms linear, opacity 300ms linear }
        \\.ring { box-shadow: 0 0 0 0px #ffffff, 0 0 0 0px #ff0000 }
        \\.ring:hover { box-shadow: 0 0 0 3px #ffffff, 0 0 0 7px #ff0000 }
        \\.deep { box-shadow: 0 1px 2px #00000080 }
        \\.deep:hover, .on .deep { box-shadow: 0 6px 9px #00000080, -8px 2px 3px #0000ff80, inset 0 4px 3px #ffffff }
        \\.flip { box-shadow: 0 0 0 5px #ff0000, 4px 4px #00a000; transition: box-shadow 300ms linear allow-discrete }
        \\.flip:hover, .on .flip { box-shadow: inset 0 0 0 5px #ff0000, 4px 4px #00a000 }
        \\.turned { transform: rotate(20deg); box-shadow: 2px 2px #ff0000, 4px 4px #00a000 }
        \\.turned:hover { box-shadow: none; outline: 3px solid #000000 }
        \\.outlined:hover { outline: 4px solid #a000a0; outline-offset: 5px }
        \\.dashed { outline: 2px dashed #a000a0; opacity: 0.6 }
        \\.dashed:hover, .on .dashed { outline: 5px dotted #00a0a0; outline-offset: -3px; opacity: 1 }
    ;
};

test "lists of shadows and outlines that move draw from their damage what a whole frame draws" {
    for ([_]f32{ 1, 1.5, 1 }, [_]bool{ false, true, true }) |scale, takes_pointer| {
        var is_on = false;
        var renders: u32 = 0;
        var window: TestWindow = try .init(testing.allocator, testing.io, Gallery, .{ .is_on = &is_on, .renders = &renders, .takes_pointer = takes_pointer }, .{ .sheet = Gallery.sheet, .has_damage = true, .size = .{ .w = 120, .h = 110 }, .scale = scale });
        defer window.deinit();
        const core = &window.core;
        var partial: Software = try .init(testing.allocator, testing.io, .headless, core.scene.pixelSize());
        defer partial.deinit();
        var whole: Software = try .init(testing.allocator, testing.io, .headless, core.scene.pixelSize());
        defer whole.deinit();
        try expectSamePicture(&window, &partial, &whole);

        var prng: std.Random.DefaultPrng = .init(1);
        const random = prng.random();
        var time: i96 = 0;
        var moves: usize = 0;
        for (0..80) |step| {
            errdefer std.debug.print("step {d} at {d} ms, scale {d}, buttons {}\n", .{ step, time, scale, takes_pointer });
            switch (random.uintLessThan(u8, 10)) {
                0...2 => {
                    const at = core.views.items(.tape)[0].nodes.items(.rect)[examples.find(&window, .index(random.uintLessThan(u32, Gallery.kinds.len)))];
                    try window.dispatch(.{ .pointer_move = .{ .x = at.x + 9, .y = at.y + 7 } });
                },
                3 => try window.dispatch(.{ .pointer_move = .{ .x = 1, .y = 1 } }),
                4 => {
                    is_on = !is_on;
                    window.invalidate();
                },
                else => {},
            }
            time += random.intRangeAtMost(i96, 0, 60);
            try window.runTimers(.fromNanoseconds(time * std.time.ns_per_ms));
            try window.runFrameTimers();
            moves += @intFromBool(core.scene.animations.active.items.len != 0);
            try expectSamePicture(&window, &partial, &whole);
            if (step % 3 != 0) continue;
            // Paint writes the records again as the motions left them.
            const kept = try testing.allocator.dupe(u8, whole.pixels());
            defer testing.allocator.free(kept);
            for (0..core.views.len) |row| {
                if (core.views.items(.tape)[row].nodes.len != 0) try animation.repaint(core, @intCast(row));
            }
            try expectSamePicture(&window, &partial, &whole);
            try testing.expectEqualSlices(u8, kept, whole.pixels());
        }
        try testing.expect(moves > 40);
    }
}

test "a transition that comes with new shadows starts from those before it, whether a body ran or a state changed" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { width: 200px; height: 100px }
        \\.inner { width: 40px; height: 40px; box-shadow: 0 2px #ff0000, 0 0 0 2px #ff0000; text-shadow: 0 2px #ff0000, 2px 0 #ff0000 }
        \\.on .inner, .inner:hover { box-shadow: 0 6px #ff0000, 0 0 0 6px #ff0000; text-shadow: 0 6px #ff0000, 6px 0 #ff0000; transition: all 1s linear }
    );
    defer dial.window.deinit();
    const inner: Tape.Id = .named("inner");
    for (0..2) |round| {
        errdefer std.debug.print("round {d}\n", .{round});
        const start: i96 = @intCast(round * 2000);
        if (round == 0) {
            // As the event pass of a click does before the bodies run.
            dial.window.core.allowKeep(0);
            try dial.turn(true);
        } else {
            try dial.turn(false);
            try dial.window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 5 } });
            try dial.window.frame();
        }
        try dial.step(start + 500);
        try expectShadows(&dial.window, inner, &.{ cast(4, 0, 0, .rgb(0xff0000)), cast(0, 0, 4, .rgb(0xff0000)) });
        try expectTexts(textShadows(&dial.window, inner), &.{ .{ .offset = .{ .x = 0, .y = 4 }, .color = .rgb(0xff0000) }, .{ .offset = .{ .x = 4, .y = 0 }, .color = .rgb(0xff0000) } });
        try dial.step(start + 2000);
    }
}

/// A sheet of a card whose inner element moves two shadows of its box and two
/// of its text to twice `size` pixels.
fn sheetOfSize(comptime size: []const u8) []const u8 {
    return ".card { width: 200px; height: 100px }" ++
        ".inner { width: 40px; height: 20px; box-shadow: 0 0 #ff0000, 0 0 0 0 #0000ff; text-shadow: 0 0 #ff0000, 0 0 #0000ff; transition: all 1s linear }" ++
        ".on .inner { box-shadow: 0 " ++ size ++ " #ff0000, 0 0 0 " ++ size ++ " #0000ff; text-shadow: 0 " ++ size ++ " #ff0000, " ++ size ++ " 0 #0000ff }";
}

/// Checks that the inner element of `window` shows its lists `size` pixels on
/// their way.
fn expectSize(window: *const TestWindow, size: f32) !void {
    const inner: Tape.Id = .named("inner");
    errdefer std.debug.print("at {d}\n", .{size});
    try expectShadows(window, inner, &.{ cast(size, 0, 0, .rgb(0xff0000)), cast(0, 0, @floatCast(size), .rgb(0x0000ff)) });
    try expectTexts(textShadows(window, inner), &.{ .{ .offset = .{ .x = 0, .y = size }, .color = .rgb(0xff0000) }, .{ .offset = .{ .x = size, .y = 0 }, .color = .rgb(0x0000ff) } });
}

test "a transition of lists of shadows goes on when its sheet goes" {
    var dial: Dial = .{};
    try dial.init(comptime sheetOfSize("8px"));
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(250);
    try expectSize(&dial.window, 2);
    // The same rules in another sheet leave it on its way.
    try dial.window.setSheet(comptime sheetOfSize("8px"), null);
    try dial.window.frame();
    try expectSize(&dial.window, 2);
    try dial.step(500);
    try expectSize(&dial.window, 4);
    // Other values take over from where it is.
    try dial.window.setSheet(comptime sheetOfSize("12px"), null);
    try dial.window.frame();
    try expectSize(&dial.window, 4);
    try dial.step(1000);
    try expectSize(&dial.window, 8);
    try dial.window.setSheet(null, null);
    try dial.window.frame();
    try dial.step(1250);
    try expectShadows(&dial.window, .named("inner"), &.{});
    try testing.expectEqual(0, textShadows(&dial.window, .named("inner")).len);
    for (dial.window.core.scene.animations.entries.keys()) |key| try testing.expectEqual(.transform, key.property);
}

test "an animation whose keyframes hold lists of shadows goes on when its sheet goes" {
    const inner = ".inner { width: 40px; height: 20px; --blue: #0000ff; color: #ff0000; animation: ";
    const sheets = [_][]const u8{
        "@keyframes size { from { box-shadow: 0 0 #ff0000, 0 0 0 0 #0000ff; text-shadow: 0 0 #ff0000, 0 0 #0000ff } to { box-shadow: 0 8px #ff0000, 0 0 0 8px #0000ff; text-shadow: 0 8px #ff0000, 8px 0 #0000ff } }" ++ inner ++ "size 1s linear }",
        // The keyframes of an element whose values only it knows.
        "@keyframes size { from { box-shadow: 0 0, 0 0 0 0 var(--blue); text-shadow: 0 0 #ff0000, 0 0 var(--blue) } to { box-shadow: 0 8px, 0 0 0 8px var(--blue); text-shadow: 0 8px #ff0000, 8px 0 var(--blue) } }" ++ inner ++ "size 1s linear }",
        "@keyframes size { to { box-shadow: 0 8px #ff0000, 0 0 0 8px #0000ff; text-shadow: 0 8px #ff0000, 8px 0 #0000ff } }" ++ inner ++ "size 1s linear; box-shadow: 0 0 #ff0000, 0 0 0 0 #0000ff; text-shadow: 0 0 #ff0000, 0 0 #0000ff }",
    };
    for (sheets, 0..) |sheet, i| for (sheets, 0..) |next, j| {
        errdefer std.debug.print("from sheet {d} to {d}\n", .{ i, j });
        var dial: Dial = .{};
        try dial.init(sheet);
        defer dial.window.deinit();
        try dial.step(250);
        try expectSize(&dial.window, 2);
        try dial.window.setSheet(next, null);
        try dial.window.frame();
        try expectSize(&dial.window, 2);
        try dial.step(500);
        try expectSize(&dial.window, 4);
        try dial.window.setSheet(if (j == 0) null else ".inner { width: 40px }", null);
        try dial.window.frame();
        try dial.step(750);
        try expectShadows(&dial.window, .named("inner"), &.{});
        try testing.expectEqual(0, textShadows(&dial.window, .named("inner")).len);
    };
}

test "an element moves lists of shadows, a clip path and a border shape at once" {
    const base = "width: 40px; height: 20px; ";
    const from = "box-shadow: 0 0 #ff0000, 0 0 0 0 #0000ff; text-shadow: 0 0 #ff0000, 0 0 #0000ff; clip-path: polygon(0 0, 100% 0, 0 100%); border-shape: polygon(0 0, 100% 0, 0 100%) inset(4px); ";
    const to = "box-shadow: 0 8px #ff0000, 0 0 0 8px #0000ff; text-shadow: 0 8px #ff0000, 8px 0 #0000ff; clip-path: polygon(0 0, 50% 0, 0 100%); border-shape: polygon(0 0, 50% 0, 0 100%) inset(12px); ";
    const sheets = [_][]const u8{
        ".inner { " ++ base ++ from ++ "transition: all 1s linear } .on .inner { " ++ to ++ "}",
        "@keyframes move { from { " ++ from ++ "} to { " ++ to ++ "} } .inner { " ++ base ++ "animation: move 1s linear }",
        "@keyframes move { to { " ++ to ++ "} } .inner { " ++ base ++ from ++ "animation: move 1s linear }",
    };
    // What the shapes are after a quarter and after half of the way.
    const still = [_][]const u8{
        ".inner { clip-path: polygon(0 0, 87.5% 0, 0 100%); border-shape: polygon(0 0, 87.5% 0, 0 100%) inset(6px) }",
        ".inner { clip-path: polygon(0 0, 75% 0, 0 100%); border-shape: polygon(0 0, 75% 0, 0 100%) inset(8px) }",
    };
    for (sheets, 0..) |sheet, i| {
        errdefer std.debug.print("in sheet {d}\n", .{i});
        var dial: Dial = .{};
        try dial.init(sheet);
        defer dial.window.deinit();
        try dial.turn(true);
        for (still, 1..) |shapes, quarters| {
            var wanted: Dial = .{};
            try wanted.init(shapes);
            defer wanted.window.deinit();
            try dial.step(@intCast(quarters * 250));
            // The second time in a sheet of the same rules, which takes them
            // on from where they are.
            for (0..2) |_| {
                try expectSize(&dial.window, @floatFromInt(quarters * 2));
                const shown = decorOf(&dial.window, .named("inner")).effect;
                const expected = decorOf(&wanted.window, .named("inner")).effect;
                try testing.expect(shown.clip_path.?.eql(expected.clip_path.?));
                try testing.expect(shown.images.?.contour.?.border_shape.?.eql(expected.images.?.contour.?.border_shape.?));
                try dial.window.setSheet(sheet, null);
                try dial.window.frame();
            }
        }
    }
}

test "a transition that comes with a new sheet starts from the lists of the last one" {
    var dial: Dial = .{};
    try dial.init(
        \\.inner { width: 40px; height: 20px; box-shadow: 0 2px #ff0000, 0 0 0 2px #0000ff; text-shadow: 0 2px #ff0000, 2px 0 #0000ff }
    );
    defer dial.window.deinit();
    try dial.window.setSheet(
        \\.inner { width: 40px; height: 20px; box-shadow: 0 6px #ff0000, 0 0 0 6px #0000ff; text-shadow: 0 6px #ff0000, 6px 0 #0000ff; transition: all 1s linear }
    , null);
    try dial.window.frame();
    try expectSize(&dial.window, 2);
    try dial.step(500);
    try expectSize(&dial.window, 4);
    try dial.step(1000);
    try expectSize(&dial.window, 6);
}

/// A box whose class `is_on` turns on, beside one that brings a component's
/// look with it.
const Arriving = struct {
    pub const Props = struct { is_on: *const bool };

    const look: Look = .{ .css = ".mark { width: 10px }" };

    pub fn render(_: *Arriving, ui: *Ui, props: Props) !void {
        const page = ui.open(.{});
        defer ui.close(page);
        const box = ui.open(.{ .id = .named("inner"), .classes = if (props.is_on.*) examples.classes(&.{ "inner", "on" }) else examples.classes(&.{"inner"}) });
        ui.write("a", .{});
        ui.close(box);
        if (!props.is_on.*) return;
        _ = look.offer(ui);
        ui.close(ui.open(.{ .classes = examples.classes(&.{"mark"}) }));
    }
};

/// Opens `window` with `sheet` and turns its class on in a frame whose body
/// offers a look, as a click does, so that the tape from before it stays for
/// what the transitions start from.
pub fn arrive(window: *TestWindow, is_on: *bool, sheet: []const u8) !void {
    window.* = try .init(testing.allocator, testing.io, Arriving, .{ .is_on = is_on }, .{ .sheet = sheet });
    errdefer window.deinit();
    try window.frame();
    window.core.allowKeep(0);
    is_on.* = true;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, window.core.component_looks.list.items.len);
}

test "a transition of lists of shadows that comes with a component's look starts from the sheet before it" {
    var is_on = false;
    var window: TestWindow = undefined;
    try arrive(&window, &is_on,
        \\.inner { width: 40px; height: 20px; box-shadow: 0 2px #ff0000, 0 0 0 2px #0000ff; text-shadow: 0 2px #ff0000, 2px 0 #0000ff }
        \\.on { box-shadow: 0 6px #ff0000, 0 0 0 6px #0000ff; text-shadow: 0 6px #ff0000, 6px 0 #0000ff; transition: all 1s linear }
    );
    defer window.deinit();
    for ([_]f32{ 2, 4, 6 }, 0..) |size, halves| {
        try stepTo(&window, @intCast(halves * 500));
        try expectSize(&window, size);
    }
}

test "a transition that comes with a component's look reads no freed value of an element, whatever it moves" {
    const Case = struct { was: []const u8, is: []const u8 };
    for ([_]Case{
        .{ .was = "filter: blur(2px) opacity(50%)", .is = "filter: blur(4px) opacity(20%)" },
        .{ .was = "clip-path: polygon(0 0, 50% 0, 50% 100%, 0 100%)", .is = "clip-path: circle(20px)" },
        .{ .was = "transform: perspective(400px) translateX(10%) rotateY(10deg)", .is = "transform: perspective(400px) translateX(50%) rotateY(90deg)" },
        .{ .was = "max-width: min(50%, 80px); height: calc(10px + 5%)", .is = "max-width: min(70%, 90px); height: calc(20px + 5%)" },
        .{ .was = "display: grid; grid-template-columns: 1fr 20px; grid-template-rows: repeat(3, 10px)", .is = "gap: 3px" },
        .{ .was = "background-image: linear-gradient(red, blue), linear-gradient(red, blue); background-position: 1px 2px, 3px 4px", .is = "background-position: 5px 5px, 6px 6px" },
        // What the new sheet gives as the last one did.
        .{ .was = "display: grid; grid-template-columns: 1fr 20px; transform: translateX(10%); width: min(50%, 80px); border-radius: 3px / 5px; mask-image: linear-gradient(red, blue)", .is = "color: red" },
    }) |case| {
        errdefer std.debug.print("from {s} to {s}\n", .{ case.was, case.is });
        var buffer: [512]u8 = undefined;
        const sheet = try std.mem.print(&buffer, ".inner {{ width: 40px; height: 20px; {s} }} .on {{ {s}; transition: all 1s linear }}", .{ case.was, case.is });
        var is_on = false;
        var window: TestWindow = undefined;
        try arrive(&window, &is_on, sheet);
        defer window.deinit();
        try stepTo(&window, 500);
        try stepTo(&window, 1500);
        try testing.expect(!animation.isRunning(&window.core.scene.animations));
    }
}

test "a frame that restyles a view twice, as one that forgets the values of a sheet does, starts no shadow of a text from none" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { --size: 2px }
        \\.inner { width: 40px; height: 20px; box-shadow: 0 var(--size) #ff0000, 0 0 0 2px #0000ff; text-shadow: 0 var(--size) #ff0000, 2px 0 #0000ff }
        \\.on .inner { box-shadow: 0 6px #ff0000, 0 0 0 6px #0000ff; text-shadow: 0 6px #ff0000, 6px 0 #0000ff; transition: all 1s linear }
    );
    defer dial.window.deinit();
    dial.window.core.styles.?.resolver.kept_limit = 0;
    try dial.turn(true);
    try expectSize(&dial.window, 6);
}
