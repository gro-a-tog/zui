//! Motions of `transform-origin` and `perspective-origin`, which move by their
//! computed values, two lengths or percentages and a depth
//! (css-transforms-1 §transform-origin-property, css-transforms-2
//! §perspective-origin-property).

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const space = @import("../../space.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const font_size_examples = @import("font_size_examples.zig");
const Dial = font_size_examples.Dial;
const stepTo = font_size_examples.stepTo;
const Element = examples.Element;
const classes = examples.classes;

/// A motion of 4 seconds and where the box inside its element shows one, two and
/// three seconds into it: how far right of and below the card around it, and its
/// size. WebKitGTK shows the same.
pub const Case = struct {
    /// The keyframes of the element, and of an animation over it.
    frames: []const u8 = "",
    second: []const u8 = "",
    /// What its starting style declares.
    start: []const u8 = "",
    /// What its own rule declares, and that of the card.
    own: []const u8 = "",
    around: []const u8 = "",
    /// The origin whose place in the element's box, and depth, `shows` has in
    /// their stead. WebKitGTK tells no depth of a box that it shows nowhere.
    reads: ?style.Animatable = null,
    shows: [3][4]f32,
};

const cases = [_]Case{
    .{ .frames = "to { transform-origin: 20px 20px }", .own = "transform: rotate(180deg); transform-origin: 10px 30px", .shows = .{ .{ 45, 65, 80, 40 }, .{ 50, 60, 80, 40 }, .{ 55, 55, 80, 40 } } },
    .{ .frames = "from { transform-origin: initial } to { transform-origin: 20px 20px }", .own = "transform: rotate(180deg); transform-origin: 10px 30px", .shows = .{ .{ 90, 50, 80, 40 }, .{ 80, 50, 80, 40 }, .{ 70, 50, 80, 40 } } },
    .{ .frames = "from { transform-origin: inherit } to { transform-origin: 20px 20px }", .own = "transform: rotate(180deg)", .around = "transform-origin: 30px 10px", .shows = .{ .{ 75, 35, 80, 40 }, .{ 70, 40, 80, 40 }, .{ 65, 45, 80, 40 } } },
    .{ .frames = "from { transform-origin: top left } to { transform-origin: bottom right }", .own = "transform: rotate(180deg)", .shows = .{ .{ 60, 30, 80, 40 }, .{ 100, 50, 80, 40 }, .{ 140, 70, 80, 40 } } },
    .{ .frames = "from { transform-origin: center center } to { transform-origin: 0% 100px }", .own = "transform: rotate(180deg)", .shows = .{ .{ 80, 90, 80, 40 }, .{ 60, 130, 80, 40 }, .{ 40, 170, 80, 40 } } },
    .{ .frames = "from { transform-origin: 0% 50% 5px } to { transform-origin: 100% 150% 0px }", .own = "transform: rotateX(180deg)", .around = "perspective: 200px", .reads = .transform_origin, .shows = .{ .{ 20, 30, 3.75, 0 }, .{ 40, 40, 2.5, 0 }, .{ 60, 50, 1.25, 0 } } },
    .{ .frames = "from { transform-origin: 60px 40px } to { transform-origin: 160px 140px 40px }", .own = "transform: rotateX(180deg); transform-origin: 40px 60px; animation-composition: add", .around = "perspective: 400px", .reads = .transform_origin, .shows = .{ .{ 125, 125, 10, 0 }, .{ 150, 150, 20, 0 }, .{ 175, 175, 30, 0 } } },
    .{ .frames = "from { transform-origin: left top 80px } to { transform-origin: right bottom 20px }", .own = "transform: rotateX(180deg); transform-origin: top right 20px; animation-composition: accumulate", .around = "perspective: 400px", .reads = .transform_origin, .shows = .{ .{ 100, 10, 85, 0 }, .{ 120, 20, 70, 0 }, .{ 140, 30, 55, 0 } } },
    .{ .frames = "from { transform-origin: 0px 0px } to { transform-origin: 40px 80px }", .second = "to { transform-origin: 80px 0px }", .own = "transform: rotate(180deg)", .shows = .{ .{ 75, 40, 80, 40 }, .{ 120, 50, 80, 40 }, .{ 155, 40, 80, 40 } } },
    .{ .frames = "from { transform-origin: 0px 0px } to { transform-origin: 40px 80px }", .second = "from { transform-origin: 10% 10px } to { transform-origin: 80px 0px }", .own = "transform: rotate(180deg); animation-composition: replace, add", .shows = .{ .{ 92, 65, 80, 40 }, .{ 148, 100, 80, 40 }, .{ 204, 135, 80, 40 } } },
    .{ .frames = "from { transform-origin: min(20%, 30px) 10px } to { transform-origin: 40px max(10%, 20px) }", .own = "transform: rotate(180deg)", .shows = .{ .{ 64, 35, 80, 40 }, .{ 76, 40, 80, 40 }, .{ 88, 45, 80, 40 } } },
    .{ .frames = "to { transform-origin: 40px 10px 20px }", .own = "transform: rotateX(180deg); transform-origin: max(10%, 20px) 100%", .around = "perspective: 400px", .reads = .transform_origin, .shows = .{ .{ 25, 32.5, 5, 0 }, .{ 30, 25, 10, 0 }, .{ 35, 17.5, 15, 0 } } },
    .{ .frames = "from { transform-origin: 2em 1em } to { transform-origin: var(--to) 1em }", .own = "transform: rotate(180deg); font-size: 10px; --to: 60px", .shows = .{ .{ 80, 30, 80, 40 }, .{ 100, 30, 80, 40 }, .{ 120, 30, 80, 40 } } },
    .{ .frames = "from { transform-origin: calc(50% - 10px) calc(10px + 1em) } to { transform-origin: 10px 0 }", .own = "transform: rotate(180deg); font-size: 10px", .shows = .{ .{ 70, 40, 80, 40 }, .{ 60, 30, 80, 40 }, .{ 50, 20, 80, 40 } } },
    .{ .frames = "from { transform-origin: 20px 20px } to { transform-origin: 40px 40px }", .own = "transform: rotate(180deg); transform-origin: 5px 5px !important", .shows = .{ .{ 30, 20, 80, 40 }, .{ 30, 20, 80, 40 }, .{ 30, 20, 80, 40 } } },
    .{ .frames = "from { transform-origin: 0 0; transform: none } to { transform-origin: 100% 100%; transform: rotate(90deg) }", .shows = .{ .{ 90.04, 43.11, 89.22, 67.57 }, .{ 97.57, 27.57, 84.85, 84.85 }, .{ 127.8, 13.09, 67.57, 89.22 } } },
    .{ .frames = "from { transform-origin: 0 0 } 50% { transform-origin: 80px 20px } to { transform-origin: 20px 40px }", .own = "rotate: 180deg", .shows = .{ .{ 100, 30, 80, 40 }, .{ 180, 50, 80, 40 }, .{ 120, 70, 80, 40 } } },
    .{ .frames = "from { transform-origin: 0 0; scale: 1 } to { transform-origin: 100% 100%; scale: 2 }", .own = "translate: 5px 6px", .shows = .{ .{ 100, 53.5, 100, 50 }, .{ 85, 46, 120, 60 }, .{ 60, 33.5, 140, 70 } } },
    .{ .frames = "from { transform-origin: 0 0 } to { transform-origin: 40px 40px }", .own = "offset-path: path('M10 10H100'); offset-distance: 20px", .shows = .{ .{ 120, 50, 80, 40 }, .{ 110, 40, 80, 40 }, .{ 100, 30, 80, 40 } } },
    .{ .frames = "from { transform-origin: 0 0 } to { transform-origin: 100% 40px }", .own = "transform: rotate(180deg); padding: 10px; transform-box: content-box", .shows = .{ .{ 80, 60, 60, 20 }, .{ 110, 80, 60, 20 }, .{ 140, 100, 60, 20 } } },
    .{ .frames = "from { transform-origin: 0 10% } to { transform-origin: 40px 40px }", .own = "transform: rotate(180deg); zoom: 2", .shows = .{ .{ 80, 72, 160, 80 }, .{ 120, 108, 160, 80 }, .{ 160, 144, 160, 80 } } },
    .{ .frames = "from { transform-origin: 0 0 } to { transform-origin: foo }", .own = "transform: rotate(180deg); transform-origin: 40px 40px", .shows = .{ .{ 40, 30, 80, 40 }, .{ 60, 50, 80, 40 }, .{ 80, 70, 80, 40 } } },
    .{ .frames = "from { transform-origin: 0 0; width: 60px } to { transform-origin: 100% 100%; width: 100px }", .own = "transform: rotate(180deg)", .shows = .{ .{ 65, 30, 70, 40 }, .{ 100, 50, 80, 40 }, .{ 145, 70, 90, 40 } } },
    .{ .start = "transform-origin: 0 0", .own = "transform: rotate(180deg); transform-origin: 40px 100%", .shows = .{ .{ 40, 30, 80, 40 }, .{ 60, 50, 80, 40 }, .{ 80, 70, 80, 40 } } },
    .{ .start = "transform-origin: 2em 0", .own = "transform: rotate(180deg); font-size: 10px", .shows = .{ .{ 70, 20, 80, 40 }, .{ 80, 30, 80, 40 }, .{ 90, 40, 80, 40 } } },
    .{ .start = "transform-origin: max(10%, 20px) 0; transform: none", .own = "transform: rotate(180deg); transform-origin: 0 40px", .shows = .{ .{ 83.18, 42.32, 84.85, 84.85 }, .{ 90, 60, 40, 80 }, .{ 44.9, 69.39, 84.85, 84.85 } } },
    .{ .start = "transform-origin: 0 0", .own = "transform: rotate(180deg); transition-property: transform-origin", .shows = .{ .{ 40, 20, 80, 40 }, .{ 60, 30, 80, 40 }, .{ 80, 40, 80, 40 } } },
    .{ .start = "transform-origin: 0 0; perspective-origin: 0 0", .own = "transform: rotate(180deg); transition-property: perspective-origin", .shows = .{ .{ 100, 50, 80, 40 }, .{ 100, 50, 80, 40 }, .{ 100, 50, 80, 40 } } },
    .{ .frames = "to { perspective-origin: 20px 20px }", .own = "perspective: 100px; perspective-origin: 10px 30px", .reads = .perspective_origin, .shows = .{ .{ 12.5, 27.5, 0, 0 }, .{ 15, 25, 0, 0 }, .{ 17.5, 22.5, 0, 0 } } },
    .{ .frames = "from { perspective-origin: initial } to { perspective-origin: 20px 20px }", .own = "perspective: 100px; perspective-origin: 10px 30px", .reads = .perspective_origin, .shows = .{ .{ 35, 20, 0, 0 }, .{ 30, 20, 0, 0 }, .{ 25, 20, 0, 0 } } },
    .{ .frames = "from { perspective-origin: inherit } to { perspective-origin: 20px 20px }", .own = "perspective: 100px", .around = "perspective-origin: 30px 10px", .reads = .perspective_origin, .shows = .{ .{ 27.5, 12.5, 0, 0 }, .{ 25, 15, 0, 0 }, .{ 22.5, 17.5, 0, 0 } } },
    .{ .frames = "from { perspective-origin: 0% 50% } to { perspective-origin: 100% 150% }", .own = "perspective: 100px", .reads = .perspective_origin, .shows = .{ .{ 20, 30, 0, 0 }, .{ 40, 40, 0, 0 }, .{ 60, 50, 0, 0 } } },
    .{ .frames = "from { perspective-origin: top right } to { perspective-origin: min(10%, 40px) calc(100% - 1em) }", .own = "perspective: 100px; font-size: 10px", .reads = .perspective_origin, .shows = .{ .{ 62, 7.5, 0, 0 }, .{ 44, 15, 0, 0 }, .{ 26, 22.5, 0, 0 } } },
    .{ .frames = "from { perspective-origin: 10px 0px } to { perspective-origin: 20px 40px }", .own = "perspective: 100px; perspective-origin: 5px 5px; animation-composition: add", .reads = .perspective_origin, .shows = .{ .{ 17.5, 15, 0, 0 }, .{ 20, 25, 0, 0 }, .{ 22.5, 35, 0, 0 } } },
    .{ .frames = "from { perspective-origin: 0 0; transform-origin: 0 0 } to { perspective-origin: 40px 40px; transform-origin: 80px 0 }", .own = "perspective: 100px; transform: rotate(180deg)", .reads = .perspective_origin, .shows = .{ .{ 10, 10, 0, 0 }, .{ 20, 20, 0, 0 }, .{ 30, 30, 0, 0 } } },
    .{ .start = "perspective-origin: 0 0", .own = "perspective: 100px", .reads = .perspective_origin, .shows = .{ .{ 10, 5, 0, 0 }, .{ 20, 10, 0, 0 }, .{ 30, 15, 0, 0 } } },
    .{ .start = "perspective-origin: 0 1em", .own = "perspective: 100px; font-size: 10px; perspective-origin: 80px 0; transition-property: perspective-origin", .reads = .perspective_origin, .shows = .{ .{ 20, 7.5, 0, 0 }, .{ 40, 5, 0, 0 }, .{ 60, 2.5, 0, 0 } } },
};

const page_sheet =
    \\.page { display: block; position: relative; width: 400px }
    \\.card { position: relative; width: 400px; height: 200px }
    \\.shown { display: block; box-sizing: border-box; position: absolute; left: 100px; top: 50px; width: 80px; height: 40px; animation: 4s linear paused }
    \\.inside { display: block; width: 100%; height: 100% }
    \\.started { transition: all 4000s linear }
    \\
;

test "transform-origin and perspective-origin move by their computed values, in keyframes and from a starting style (css-transforms-1 §transform-origin-property)" {
    try expectShown(&cases);
}

/// Fails unless each of `motions` shows what it says.
pub fn expectShown(motions: []const Case) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var sheet: std.Io.Writer.Allocating = .init(arena);
    const out = &sheet.writer;
    try out.writeAll(page_sheet);
    var cards: std.ArrayList(Element) = .empty;
    for (motions, 0..) |*case, i| {
        try out.print("@keyframes first{d} {{ {s} }} @keyframes second{d} {{ {s} }} .around{d} {{ {s} }} ", .{ i, case.frames, i, case.second, i, case.around });
        try out.print(".shown{d} {{ ", .{i});
        if (case.frames.len != 0) try out.print("animation-name: first{d}", .{i});
        if (case.second.len != 0) try out.print(", second{d}", .{i});
        try out.print("; {s} }} @starting-style {{ .shown{d} {{ {s} }} }}\n", .{ case.own, i, case.start });
        for (1..4) |second| {
            const list = try arena.dupe(Tape.Class, &.{ .fromName("shown"), .fromName(try arena.print("shown{d}", .{i})), .fromName(try arena.print("at{d}", .{second})), .fromName(if (case.start.len != 0) "started" else "animated") });
            const shown = try arena.create(Element);
            shown.* = .{ .box = .{ .classes = list }, .children = &.{.{ .box = .{ .classes = classes(&.{"inside"}) } }} };
            const around = try arena.dupe(Tape.Class, &.{ .fromName("card"), .fromName(try arena.print("around{d}", .{i})) });
            try cards.append(arena, .{ .box = .{ .id = .index(cards.items.len), .classes = around }, .children = shown[0..1] });
        }
    }
    for (1..4) |second| try out.print(".at{d} {{ animation-delay: -{d}s; transition-delay: -{d}000s }}\n", .{ second, second, second });

    var window = try examples.open(&.{ .box = .{ .id = .named("page"), .classes = classes(&.{"page"}) }, .children = cards.items }, sheet.written());
    defer window.deinit();
    // The paint that finds a transform starts its transition, which the next
    // frame shows.
    try stepTo(&window, 0);
    var node = examples.find(&window, .named("page")) + 1;
    for (motions) |*case| for (case.shows) |wanted| {
        const shown = if (case.reads) |origin| pointOf(&window, node + 1, origin) else placeOf(&window, node, node + 2);
        errdefer std.debug.print("{s} | {s} | {s} | {s}: {any} is not {any}\n", .{ case.frames, case.second, case.start, case.own, shown, wanted });
        for (wanted, shown) |a, b| try testing.expectApproxEqAbs(a, b, 0.06);
        node += 3;
    };
}

/// Where in its box the origin `property` of element `node` is, and its depth.
fn pointOf(window: *const TestWindow, node: u32, property: style.Animatable) [4]f32 {
    const tape = &window.core.views.items(.tape)[0];
    const declared = &tape.declaredTransforms()[tape.transformOf(node).?];
    const rect = tape.nodes.items(.rect)[node];
    const point = (if (property == .transform_origin) declared.origin else declared.perspective_origin).in(rect);
    return .{ point.x - rect.x, point.y - rect.y, point.z, 0 };
}

/// How far right of and below element `around` element `inner` shows, which one
/// of the planes around it moves, and its size.
fn placeOf(window: *const TestWindow, around: u32, inner: u32) [4]f32 {
    const tape = &window.core.views.items(.tape)[0];
    const nodes = tape.nodes.slice();
    const rect = nodes.items(.rect)[inner];
    var at = inner;
    const plane = while (at != around) : (at = nodes.items(.parent)[at]) {
        const declared = if (tape.transformOf(at)) |found| tape.declaredTransforms()[found] else continue;
        if (declared.plane != Tape.Transform.none) break declared.plane;
    } else return .{ rect.x - nodes.items(.rect)[around].x, rect.y - nodes.items(.rect)[around].y, rect.w, rect.h };
    const placed = window.core.scene.spatial.items[window.core.views.items(.segment)[0]].planes.items[plane].placed;
    var low: geometry.Point = .{ .x = std.math.inf(f32), .y = std.math.inf(f32) };
    var high: geometry.Point = .{ .x = -std.math.inf(f32), .y = -std.math.inf(f32) };
    for ([_]space.Vec3{ .{ .x = rect.x, .y = rect.y, .z = 0 }, .{ .x = rect.x + rect.w, .y = rect.y, .z = 0 }, .{ .x = rect.x, .y = rect.y + rect.h, .z = 0 }, .{ .x = rect.x + rect.w, .y = rect.y + rect.h, .z = 0 } }) |corner| {
        const point = placed.timesVec4(.{ .x = corner.x, .y = corner.y, .z = corner.z, .w = 1 });
        low = .{ .x = @min(low.x, point.x / point.w), .y = @min(low.y, point.y / point.w) };
        high = .{ .x = @max(high.x, point.x / point.w), .y = @max(high.y, point.y / point.w) };
    }
    const outer = nodes.items(.rect)[around];
    return .{ low.x - outer.x, low.y - outer.y, high.x - low.x, high.y - low.y };
}

const turning_sheet =
    \\.card { width: 200px; height: 100px; perspective: 200px; perspective-origin: 0 0; transform: rotateY(20deg); transform-style: preserve-3d }
    \\.inner { width: 80px; height: 40px; transform: rotateX(30deg) translateZ(20px); transform-origin: min(10%, 20px) 0 }
    \\.card, .inner { transition: perspective-origin 1s linear, transform-origin 1s linear }
    \\.on { perspective-origin: 100% 40px; transform-origin: 10px 20px 30px }
    \\.on .inner { transform-origin: max(50%, 10px) 100% 4px }
    \\
;

/// Fails unless a paint of `dial` now places each plane where it is. Returns the
/// place of the last.
fn expectSamePlanes(dial: *Dial) !space.Mat4 {
    const window = &dial.window;
    const spatial = &window.core.scene.spatial.items[window.core.views.items(.segment)[0]];
    const Placed = struct { origin: space.Vec3, perspective: space.Mat4, placed: space.Mat4 };
    var was: [8]Placed = undefined;
    const count = spatial.planes.items.len;
    for (was[0..count], spatial.planes.items) |*held, plane| held.* = .{ .origin = plane.origin, .perspective = plane.perspective, .placed = plane.placed };
    window.invalidate();
    try window.frame();
    try testing.expectEqual(count, spatial.planes.items.len);
    for (was[0..count], spatial.planes.items) |held, plane| {
        const now: Placed = .{ .origin = plane.origin, .perspective = plane.perspective, .placed = plane.placed };
        for (std.mem.bytesAsSlice(f32, std.mem.asBytes(&held)), std.mem.bytesAsSlice(f32, std.mem.asBytes(&now))) |a, b| try testing.expectApproxEqAbs(b, a, 0.01);
    }
    return was[count - 1].placed;
}

test "a frame that moves an origin sorts the planes where a paint would place them, and paints nothing" {
    var dial: Dial = .{};
    try dial.init(turning_sheet);
    defer dial.window.deinit();
    try dial.turn(true);
    var last = try expectSamePlanes(&dial);
    for (1..12) |tenth| {
        try dial.step(@as(i96, tenth) * 100);
        try testing.expectEqual(0, dial.window.core.stats.views_rendered);
        try testing.expectEqual(0, dial.window.core.stats.layouts);
        try testing.expectEqual(0, dial.window.core.stats.segments_painted);
        const placed = try expectSamePlanes(&dial);
        try testing.expectEqual(tenth <= 10, !std.meta.eql(last, placed));
        last = placed;
    }
}

test "an origin that moves in a box that columns break is painted about each of its parts" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { display: block; width: 200px; height: 40px; columns: 2; column-fill: auto; column-gap: 0 }
        \\.inner { display: block; height: 60px; transform: rotate(180deg); transform-origin: 0 0; transition: transform-origin 1s linear }
        \\.on .inner { transform-origin: 100% 100% }
    );
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(500);
    const window = &dial.window;
    const planes = window.core.scene.spatial.items[window.core.views.items(.segment)[0]].planes.items;
    try testing.expectEqual(2, planes.len);
    try testing.expectEqual(space.Vec3{ .x = 50, .y = 20, .z = 0 }, planes[0].origin);
    try testing.expectEqual(space.Vec3{ .x = 150, .y = 10, .z = 0 }, planes[1].origin);
}

test "a box that an origin on its way takes over the next one is over it from the start (CSS 2.2 Appendix E)" {
    const plain = ".page { display: block } .box, .inner { display: block; width: 100px; height: 100px } .box { transform: rotate(180deg) }";
    for ([_][]const u8{
        ".box { transition: transform-origin 1s linear } .box:hover { transform-origin: 50% 100% }",
        "@keyframes sway { to { transform-origin: 50% 100% } } .box:hover { animation: sway 1s linear }",
    }) |moved| {
        errdefer std.debug.print("{s}\n", .{moved});
        const sheet = try testing.allocator.print("{s} {s}", .{ plain, moved });
        defer testing.allocator.free(sheet);
        var window = try examples.open(&.{ .box = .{ .id = .named("page"), .classes = classes(&.{"page"}) }, .children = &.{
            .{ .box = .{ .id = .named("box"), .classes = classes(&.{"box"}) } },
            .{ .box = .{ .id = .named("inner"), .classes = classes(&.{"inner"}) } },
        } }, sheet);
        defer window.deinit();
        const box = examples.find(&window, .named("box"));
        const inner = examples.find(&window, .named("inner"));
        try testing.expect(!isOver(&window, box, inner));
        try window.dispatch(.{ .pointer_move = .{ .x = 50, .y = 50 } });
        try stepTo(&window, 0);
        try testing.expect(isOver(&window, box, inner));
        try stepTo(&window, 500);
        try testing.expect(isOver(&window, box, inner));
    }
}

/// Whether the last paint of `window` drew element `a` over element `b`, which
/// comes after it.
fn isOver(window: *const TestWindow, a: u32, b: u32) bool {
    const scratch = window.core.views.items(.tape)[0].positionScratch() orelse return false;
    return scratch.is_planned and scratch.rank.items[a] > scratch.rank.items[b];
}

test "a frame that moves origins allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var is_on = false;
    var window: TestWindow = try .init(failing.allocator(), testing.io, font_size_examples.Card, .{ .is_on = &is_on }, .{ .sheet = turning_sheet ++
        \\@keyframes sway { from { transform-origin: min(10%, 9px) 4px } to { transform-origin: 50% 2em 9px; perspective-origin: max(10%, 9px) 0 } }
        \\.card { animation: sway 300ms linear infinite alternate, sway 170ms linear infinite; animation-composition: replace, add }
    });
    defer window.deinit();
    try window.frame();
    is_on = true;
    window.invalidate();
    try window.frame();
    for (1..9) |tenth| {
        const before = failing;
        try stepTo(&window, @as(i96, tenth) * 100);
        if (tenth < 3) continue;
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}
