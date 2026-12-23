//! What a box does with what overflows it (css-overflow-3 and
//! css-overflow-4), as tests of what a user of zui sees. Each declares
//! elements in a window on the testing backend, styles it with a sheet read
//! at run time as `examples.zig` does, and reads back where its clips cut
//! and how far they scroll.

const std = @import("std");
const testing = std.testing;
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const geometry = @import("../../geometry.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Element = examples.Element;

/// An element named `name` with the class of that name, holding `children`.
fn box(comptime name: []const u8, comptime children: []const Element) Element {
    return .{ .box = .{ .id = .named(name), .classes = examples.classes(&.{name}) }, .children = children };
}

fn tapeOf(window: *const TestWindow) *const Tape {
    return &window.core.views.items(.tape)[Core.root];
}

/// The clip of the element named `name`.
fn clipOf(window: *const TestWindow, comptime name: []const u8) *const Tape.Clip {
    const tape = tapeOf(window);
    return &tape.clips.items[tape.clipOf(examples.find(window, .named(name))).?];
}

/// How far inside its element's border edge each side of the clip of the
/// element named `name` cuts.
fn insetsOf(window: *const TestWindow, comptime name: []const u8) geometry.Edges {
    const outer = examples.rect(window, .named(name));
    const inner = clipOf(window, name).rect;
    return .{
        .top = inner.y - outer.y,
        .right = outer.x + outer.w - inner.x - inner.w,
        .bottom = outer.y + outer.h - inner.y - inner.h,
        .left = inner.x - outer.x,
    };
}

test "`overflow-clip-margin` moves the edge that a clip cuts at, and of a scroll container none (css-overflow-4 §overflow-clip-margin)" {
    const names = [_][]const u8{ "plain", "past", "border", "content", "inside", "contained", "hidden" };
    const root = box("root", &.{ box("plain", &.{}), box("past", &.{}), box("border", &.{}), box("content", &.{}), box("inside", &.{}), box("contained", &.{}), box("hidden", &.{}) });
    var window = try examples.open(&root,
        \\.root { display: block }
        \\.root > * { display: block; box-sizing: border-box; width: 60px; height: 60px; padding: 3px; border: 5px solid black; border-radius: 12px; overflow: clip }
        \\.past { overflow-clip-margin: 10px }
        \\.border { overflow-clip-margin: border-box }
        \\.content { overflow-clip-margin: 1px content-box }
        \\.inside { overflow-clip-margin: -4px }
        \\.contained { overflow: visible; contain: paint; overflow-clip-margin: 2px }
        \\.hidden { overflow: hidden; overflow-clip-margin: 10px }
    );
    defer window.deinit();
    // How far each clip cuts inside the border edge, and how far along the
    // top its curve reaches.
    const insets = [_]f32{ 5, -5, 0, 7, 9, 3, 5 };
    const curves = [_]f32{ 7, 17, 12, 5, 3, 9, 7 };
    inline for (names, insets, curves) |name, inset, reach| {
        try testing.expectEqual(geometry.Edges.all(inset), insetsOf(&window, name));
        const clip = clipOf(&window, name);
        try testing.expect(clip.is_round);
        try testing.expect(clip.isInCurve(tapeOf(&window), .{ .x = clip.rect.x + reach + 0.5, .y = clip.rect.y + 0.01 }));
        try testing.expect(!clip.isInCurve(tapeOf(&window), .{ .x = clip.rect.x + (reach / 2), .y = clip.rect.y + 0.01 }));
    }
}

test "each side of `overflow-clip-margin` has its own edge, an inline one follows the direction, and a child may inherit it" {
    const root = box("root", &.{ box("sides", &.{}), box("axes", &.{}), box("rtl", &.{}), box("giver", &.{box("taker", &.{})}) });
    var window = try examples.open(&root,
        \\.root { display: block }
        \\.root > *, .taker { display: block; width: 60px; height: 60px; overflow: clip }
        \\.sides { overflow-clip-margin: 1px; overflow-clip-margin-top: 2px; overflow-clip-margin-inline-end: 3px }
        \\.axes { overflow-clip-margin-block: 4px; overflow-clip-margin-inline: -5px }
        \\.rtl { direction: rtl; overflow-clip-margin-inline-start: 6px; overflow-clip-margin-block-end: 7px }
        \\.root > .giver { overflow: visible; overflow-clip-margin: 8px }
        \\.taker { overflow-clip-margin: inherit }
    );
    defer window.deinit();
    try testing.expectEqual(geometry.Edges{ .top = -2, .right = -3, .bottom = -1, .left = -1 }, insetsOf(&window, "sides"));
    try testing.expectEqual(geometry.Edges{ .top = -4, .right = 5, .bottom = -4, .left = 5 }, insetsOf(&window, "axes"));
    try testing.expectEqual(geometry.Edges{ .top = 0, .right = -6, .bottom = -7, .left = 0 }, insetsOf(&window, "rtl"));
    try testing.expectEqual(null, tapeOf(&window).clipOf(examples.find(&window, .named("giver"))));
    try testing.expectEqual(geometry.Edges.all(-8), insetsOf(&window, "taker"));
}

test "`overflow: clip` on one axis leaves the other whole, with no corners, and paint containment closes it (css-overflow-3 §overflow-control)" {
    const root = box("root", &.{ box("across", &.{}), box("down", &.{}), box("contained", &.{}) });
    var window = try examples.open(&root,
        \\.root { display: block }
        \\.root > * { display: block; width: 60px; height: 60px; border-radius: 12px }
        \\.across { overflow-x: clip }
        \\.down { overflow-y: clip; overflow-clip-margin: 2px }
        \\.contained { overflow-x: clip; contain: paint }
    );
    defer window.deinit();
    const across = clipOf(&window, "across");
    try testing.expectEqual(geometry.Rect{ .x = 0, .y = across.rect.y, .w = 60, .h = across.rect.h }, across.rect);
    try testing.expect(across.rect.y < -1e6 and across.rect.y + across.rect.h > 1e6);
    const down = clipOf(&window, "down");
    try testing.expectEqual(geometry.Rect{ .x = down.rect.x, .y = 58, .w = down.rect.w, .h = 64 }, down.rect);
    try testing.expect(down.rect.x < -1e6 and down.rect.x + down.rect.w > 1e6);
    try testing.expect(!across.is_round and !down.is_round);
    try testing.expectEqual(geometry.Edges{}, insetsOf(&window, "contained"));
    try testing.expect(clipOf(&window, "contained").is_round);
}

test "a scroll container scrolls to what a clip inside it leaves past its box, and no farther (css-overflow-3 §scrollable)" {
    const inside = comptime box("content", &.{});
    const root = box("root", &.{
        box("cut", &.{box("clip", &.{inside})}),
        box("moved", &.{box("clip-margin", &.{inside})}),
        box("open", &.{box("clip-down", &.{inside})}),
    });
    var window = try examples.open(&root,
        \\.root { display: block }
        \\.root > * { display: block; width: 100px; height: 100px; overflow: auto }
        \\.clip, .clip-margin, .clip-down { display: block; width: 80px; height: 80px }
        \\.clip { overflow: clip }
        \\.clip-margin { overflow: clip; overflow-clip-margin: 40px }
        \\.clip-down { overflow-y: clip }
        \\.content { display: block; width: 300px; height: 300px }
    );
    defer window.deinit();
    try testing.expectEqual(geometry.Size{ .w = 100, .h = 100 }, clipOf(&window, "cut").content);
    try testing.expectEqual(geometry.Size{ .w = 120, .h = 120 }, clipOf(&window, "moved").content);
    try testing.expectEqual(geometry.Size{ .w = 300, .h = 100 }, clipOf(&window, "open").content);
}

test "a sharp corner that a clip margin moves out stays one, and a circle stays a circle (css-borders-4 §corner-shaping)" {
    const ClipShape = @import("../../scene.zig").ClipShape;
    const root = box("root", &.{ box("round", &.{}), box("sharp", &.{}), box("square", &.{}), box("circle", &.{}) });
    var window = try examples.open(&root,
        \\.root { display: block }
        \\.root > * { display: block; width: 60px; height: 60px; overflow: clip; overflow-clip-margin: 16px }
        \\.round { border-radius: 20px }
        \\.sharp { border-radius: 8px }
        \\.circle { border-radius: 30px; overflow-clip-margin: 100px }
    );
    defer window.deinit();
    const tape = tapeOf(&window);
    try testing.expectEqual(36, ClipShape.of(tape, clipOf(&window, "round")).radii.top_left);
    // 8 + 16 × (1 - (1 - 8 ÷ 16)³ × (1 - (2 × 8 ÷ 60)³)).
    try testing.expectApproxEqAbs(22.038, ClipShape.of(tape, clipOf(&window, "sharp")).radii.top_left, 0.001);
    try testing.expectEqual(130, ClipShape.of(tape, clipOf(&window, "circle")).radii.top_left);
    try testing.expectEqual(0, ClipShape.of(tape, clipOf(&window, "square")).radii.top_left);
}
