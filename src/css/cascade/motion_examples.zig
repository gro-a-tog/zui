//! Tests of the transitions and the animations that the cascade gives an
//! element.

const std = @import("std");
const testing = std.testing;
const animation = @import("../../animation.zig");
const geometry = @import("../../geometry.zig");
const scene = @import("../../scene.zig");
const space = @import("../../space.zig");
const style = @import("../../style.zig");
const Core = @import("../../Window.zig");
const Tape = @import("../../Tape.zig");
const Software = @import("../../software/Renderer.zig");
const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");
const examples = @import("examples.zig");
const Look = @import("Look.zig");
const font_size_examples = @import("font_size_examples.zig");
const Card = font_size_examples.Card;
const Dial = font_size_examples.Dial;
const stepTo = font_size_examples.stepTo;
const Color = geometry.Color;

/// What the sheet gives the element named `id` of the first view, or null
/// for no motion.
fn declared(window: *const TestWindow, id: Tape.Id) ?animation.Declared {
    const node = examples.find(window, id);
    return for (window.core.styles.?.motionsOf(0)) |found| {
        if (found.node == node) break found;
    } else null;
}

test "a longhand of motion that inherits takes the parent's, and its initial value where none sets it (css-cascade-5 §inheriting)" {
    var window = try examples.open(&.{ .box = .{ .id = .named("a"), .classes = examples.classes(&.{"a"}) }, .children = &.{
        .{ .box = .{ .id = .named("b"), .classes = examples.classes(&.{"b"}) }, .children = &.{
            .{ .box = .{ .id = .named("c"), .classes = examples.classes(&.{"c"}) } },
        } },
    } },
        \\@keyframes grow { to { width: 100px } }
        \\.a { animation-delay: 2s; transition: width 3s }
        \\.b { animation: grow 1s 5s; animation-delay: inherit; animation-direction: inherit; transition: inherit }
        \\.c { animation: inherit; transition-duration: inherit }
    );
    defer window.deinit();
    const b = declared(&window, .named("b")).?;
    try testing.expectEqual(std.Io.Duration.fromSeconds(2), b.animation.?.delay);
    try testing.expectEqual(.normal, b.animation.?.direction);
    try testing.expectEqual(std.Io.Duration.fromSeconds(3), b.transition.?.timing.eased.duration);
    try testing.expect(b.transition.?.properties.eql(.initOne(.width)));
    const c = declared(&window, .named("c")).?;
    try testing.expectEqualStrings("grow", c.animation.?.keyframes.name);
    try testing.expectEqual(std.Io.Duration.fromSeconds(1), c.animation.?.duration);
    try testing.expectEqual(std.Io.Duration.fromSeconds(2), c.animation.?.delay);
    // `transition-property` does not inherit, and its initial value is `all`.
    try testing.expectEqual(std.Io.Duration.fromSeconds(3), c.transition.?.timing.eased.duration);
    try testing.expect(c.transition.?.properties.eql(style.Animatable.interpolated));
    try testing.expectEqual(null, declared(&window, .named("a")).?.animation);
}

/// Checks the width and the height that the box inside the card shows, on
/// whole pixels.
fn expectInner(dial: *const Dial, width: f32, height: f32) !void {
    const rect = examples.rect(&dial.window, .named("inner"));
    try testing.expectEqual(.{ width, height }, .{ rect.w, rect.h });
}

test "a transition moves a size between pixels, a share and their sum (css-values-4 §combine-mixed)" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { width: 400px; height: 200px }
        \\.inner { width: 100px; height: 50%; transition: all 1s linear }
        \\.on .inner { width: 50%; height: calc(100% - 20px) }
    );
    defer dial.window.deinit();
    try expectInner(&dial, 100, 100);
    try dial.turn(true);
    try expectInner(&dial, 100, 100);
    try dial.step(500);
    try expectInner(&dial, 150, 140);
    // A body that runs meanwhile declares the end again.
    try dial.turn(true);
    try expectInner(&dial, 150, 140);
    try dial.step(1000);
    try expectInner(&dial, 200, 180);
    try dial.turn(false);
    try dial.step(1500);
    try expectInner(&dial, 150, 140);
    // On the way back it turns around from where it shows, for as long as
    // it was under way (css-transitions-1 §reversing).
    try dial.turn(true);
    try expectInner(&dial, 150, 140);
    try dial.step(1750);
    try expectInner(&dial, 175, 160);
    try dial.step(2000);
    try expectInner(&dial, 200, 180);
}

test "a size moves between pixels and a share of nothing" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes open { from { width: 0% } to { width: 200px } }
        \\.card { width: 400px; height: 200px }
        \\.inner { width: 100px; height: 40px; animation: open 1s linear; transition: height 1s linear }
        \\.on .inner { height: 0% }
    );
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(500);
    try expectInner(&dial, 100, 20);
    try dial.turn(false);
    try dial.step(750);
    try expectInner(&dial, 150, 30);
}

test "a frame of a size with a share or a calculation runs no body and allocates nothing" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var is_on = false;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Card, .{ .is_on = &is_on }, .{ .sheet =
        \\.card { width: 400px; height: 200px }
        \\.inner { width: 100px; height: min(50%, 80px); transition: all 1s linear }
        \\.on .inner { width: 50%; height: max(10%, 60px) }
    });
    defer window.deinit();
    try window.frame();
    is_on = true;
    window.invalidate();
    try window.frame();
    try stepTo(&window, 100);
    const allocated_bytes = failing.allocated_bytes;
    for (2..6) |frame| {
        try stepTo(&window, @intCast(frame * 100));
        try testing.expectEqual(0, window.core.stats.views_rendered);
        const inner = examples.rect(&window, .named("inner"));
        try testing.expectEqual(@as(f32, @floatFromInt(100 + (frame * 10))), inner.w);
        try testing.expectEqual(@as(f32, @floatFromInt(80 - (frame * 2))), inner.h);
    }
    try testing.expectEqual(allocated_bytes, failing.allocated_bytes);
}

test "a calculation on its way turns around, goes on to a third, and outlives the sheet it came from" {
    const from = ".card { width: 400px; height: 200px } .inner { width: min(100%, 200px); height: 10px; transition: width 1s linear } ";
    const to = from ++ ".on .inner { width: max(10%, 100px) }";
    var dial: Dial = .{};
    try dial.init(to);
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(500);
    try expectInner(&dial, 150, 10);
    // The sheet read again declares the same end, so the size goes on.
    try dial.window.setSheet(to ++ " .none { width: 1px }", null);
    try dial.window.frame();
    try expectInner(&dial, 150, 10);
    try dial.step(600);
    try expectInner(&dial, 140, 10);
    // Back to the start for as long as it was under way.
    try dial.turn(false);
    try expectInner(&dial, 140, 10);
    try dial.step(900);
    try expectInner(&dial, 170, 10);
    try dial.window.setSheet(from ++ ".card .inner { width: min(50%, 160px) }", null);
    try dial.window.frame();
    try expectInner(&dial, 170, 10);
    try dial.step(1400);
    try expectInner(&dial, 165, 10);
    try dial.step(2000);
    try expectInner(&dial, 160, 10);
    try testing.expect(!animation.isRunning(&dial.window.core.scene.animations));
}

test "keyframes move a size from pixels to a share, and what a share adds beside it" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes fill {
        \\  from { width: 0; height: 10px; margin-left: 0 }
        \\  to { width: calc(100% - 40px); height: 50%; margin-left: calc(10% - 20px) }
        \\}
        \\@keyframes widen { to { width: 50% } }
        \\@keyframes more { from, to { width: calc(25% + 10px) } }
        \\.card { width: 400px; height: 200px }
        \\.inner { width: 100px; height: 20px; animation: fill 1s linear both }
        \\.on .inner { animation: widen 1s linear both, more 2s; animation-composition: replace, add }
    );
    defer dial.window.deinit();
    try expectInner(&dial, 0, 10);
    try dial.step(500);
    try expectInner(&dial, 180, 55);
    try testing.expectEqual(10, examples.rect(&dial.window, .named("inner")).x);
    try dial.step(1000);
    try expectInner(&dial, 360, 100);
    // The element's own 100px stands at 0, and the second adds to the first.
    try dial.turn(true);
    try dial.step(1500);
    try expectInner(&dial, 150 + 110, 20);
}

test "zoom multiplies what a share adds in a keyframe, and the lengths of a calculation" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes sum { from, to { width: calc(50% - 10px); height: min(100%, 15px) } }
        \\.card { width: 400px; height: 200px }
        \\.inner { width: 50px; height: 10px; zoom: 2; animation: sum 1s }
    );
    defer dial.window.deinit();
    try expectInner(&dial, 180, 30);
}

test "a grid sizes its rows again for each frame of a calculation in motion" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { display: grid; grid-template-columns: 300px; align-content: end; width: 400px; height: 200px }
        \\.inner { width: min(100%, 200px); aspect-ratio: 2; transition: width 1s linear }
        \\.on .inner { width: max(10%, 100px) }
    );
    defer dial.window.deinit();
    try dial.turn(true);
    for ([_]f32{ 0.2, 0.6, 1 }) |at| {
        try dial.step(@intFromFloat(at * 1000));
        try expectInner(&dial, 200 - (100 * at), 100 - (50 * at));
        try testing.expectEqual(100 + (50 * at), examples.rect(&dial.window, .named("inner")).y);
    }
}

test "a transition under way keeps the points of its linear() when the sheet is read again" {
    const sheet = ".card { width: 400px } .inner { width: 100px; height: 10px; transition: width 1s linear(0, 0.2, 1) } .on .inner { width: 200px }";
    var dial: Dial = .{};
    try dial.init(sheet);
    defer dial.window.deinit();
    try dial.turn(true);
    try dial.step(500);
    try expectInner(&dial, 120, 10);
    try dial.window.setSheet(sheet ++ " .none { color: red }", null);
    try dial.window.frame();
    try expectInner(&dial, 120, 10);
    try dial.step(750);
    try expectInner(&dial, 160, 10);
}

/// A page with a bar in a view of its own, and a component that offers its
/// look once `is_offered`.
const Offered = struct {
    const look: Look = .{ .css = ".meter { height: 4px }" };

    pub const Props = struct { is_offered: *const bool };

    pub fn render(_: *Offered, ui: *Ui, props: Props) !void {
        const page = ui.open(.{});
        defer ui.close(page);
        _ = ui.mount(Bar, .{ .classes = examples.classes(&.{"bar"}) }, .{ .id = .named("bar") });
        if (!props.is_offered.*) return;
        _ = look.offer(ui);
        ui.close(ui.open(.{ .classes = examples.classes(&.{"meter"}) }));
    }
};

/// One box with `classes`.
const Bar = struct {
    pub const Props = struct { classes: []const Tape.Class };

    pub fn render(_: *Bar, ui: *Ui, props: Props) !void {
        ui.close(ui.open(.{ .classes = props.classes }));
    }
};

// The tests below open their windows on the page allocator, which unmaps what
// it frees, so that a read of what went with a sheet crashes.

test "an animation goes on when the look of a component has the sheet read again" {
    var is_offered = false;
    var window: TestWindow = try .init(std.heap.page_allocator, testing.io, Offered, .{ .is_offered = &is_offered }, .{ .sheet =
        \\@keyframes grow { from { width: 0px } to { width: 100px } }
        \\.bar { height: 10px; animation: grow 1s linear }
    });
    defer window.deinit();
    try window.frame();
    try stepTo(&window, 500);
    const rects = window.core.views.items(.tape)[1].nodes.items(.rect);
    try testing.expectEqual(50, rects[0].w);
    is_offered = true;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(50, window.core.views.items(.tape)[1].nodes.items(.rect)[0].w);
    try stepTo(&window, 750);
    try testing.expectEqual(75, window.core.views.items(.tape)[1].nodes.items(.rect)[0].w);
}

test "an element that a sheet gives nothing but a transition of its transform keeps none of it under the next sheet" {
    var is_on = false;
    var window: TestWindow = try .init(std.heap.page_allocator, testing.io, Card, .{ .is_on = &is_on }, .{ .sheet =
        \\.card { transition: transform 1s linear }
        \\.card:hover { transform: translateX(100px) }
    });
    defer window.deinit();
    try window.frame();
    try window.setSheet(".card:hover { transform: translateX(100px) }", null);
    try window.frame();
    try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 5 } });
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expect(!animation.isRunning(&window.core.scene.animations));
    for (window.core.views.items(.tape)[Core.root].declaredTransforms()) |record| try testing.expectEqual(null, record.transition);
}

test "a mask of the next sheet reads nothing of the last sheet's" {
    const mask = ".card { width: 20px; height: 20px; mask-image: linear-gradient(red, blue 20%, red) }";
    var is_on = false;
    var window: TestWindow = try .init(std.heap.page_allocator, testing.io, Card, .{ .is_on = &is_on }, .{ .sheet = mask });
    defer window.deinit();
    try window.frame();
    try window.setSheet(mask ++ " .inner { height: 1px }", null);
    try window.frame();
}

/// Two boxes, each in a view of its own.
const Paths = struct {
    pub const Props = struct {};

    pub fn render(_: *Paths, ui: *Ui, _: Props) !void {
        const page = ui.open(.{});
        defer ui.close(page);
        _ = ui.mount(Bar, .{ .classes = examples.classes(&.{"a"}) }, .{ .id = .named("a") });
        _ = ui.mount(Bar, .{ .classes = examples.classes(&.{"b"}) }, .{ .id = .named("b") });
    }
};

test "an element keeps its motion path when the view after it is restyled" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paths, .{}, .{ .sheet =
        \\.a, .b { width: 40px; height: 20px }
        \\.a { offset-path: path("M 0 100 L 200 100") }
        \\.b { offset-path: path("M 0 0 L 0 50 L 9 9") }
    });
    defer window.deinit();
    try window.frame();
    for ([_]usize{ 2, 3 }, 1..) |points, row| {
        const record = window.core.views.items(.tape)[row].declaredTransforms()[0];
        try testing.expectEqual(points, record.individual.offset.?.path.line.path.commands.len);
    }
}

test "what a transition could move outlives it, once a state takes the transition away" {
    var is_on = false;
    var window: TestWindow = try .init(std.heap.page_allocator, testing.io, Card, .{ .is_on = &is_on }, .{ .sheet =
        \\.card { width: 50px; height: 50px }
        \\.inner { width: 10px; height: 10px; filter: blur(2px); backdrop-filter: blur(1px); clip-path: circle(10px); border-shape: polygon(0 0, 9px 0, 0 9px); offset-path: ray(90deg); offset-rotate: 45deg; transition: all 1s linear }
        \\.card:hover .inner { transition: none }
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(5, window.core.scene.animations.stored.count());
    try window.dispatch(.{ .pointer_move = .{ .x = 45, .y = 45 } });
    try window.frame();
    try testing.expectEqual(0, window.core.scene.animations.stored.count());
    const tape = &window.core.views.items(.tape)[Core.root];
    const node = examples.find(&window, .named("inner"));
    const effect = &tape.decors.items[tape.decorOf(node).?].effect;
    try testing.expectEqualSlices(style.Filter, &.{.{ .blur = 2 }}, effect.filter);
    try testing.expectEqualSlices(style.Filter, &.{.{ .blur = 1 }}, effect.backdrop_filter);
    try testing.expectEqual(10, effect.clip_path.?.shape.?.circle.radius.length.px);
    try testing.expectEqual(9, effect.images.?.contour.?.border_shape.?.outer.shape.?.polygon.points[1].x.px);
    try testing.expectEqual(45, tape.declaredTransforms()[tape.transformOf(node).?].individual.offset.?.rotate.angle);
}

test "keyframes that turn an element on its path fade it too" {
    var is_on = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Card, .{ .is_on = &is_on }, .{ .sheet =
        \\@keyframes enter { from { offset-rotate: 0deg; opacity: 0 } }
        \\.card { width: 50px; height: 50px; offset-path: ray(90deg); offset-rotate: 90deg; animation: enter 1s linear }
    });
    defer window.deinit();
    try window.frame();
    try stepTo(&window, 500);
    const tape = &window.core.views.items(.tape)[Core.root];
    const node = examples.find(&window, .named("card"));
    try testing.expectApproxEqAbs(0.5, tape.decors.items[tape.decorOf(node).?].opacity, 0.01);
    try testing.expectApproxEqAbs(45, tape.declaredTransforms()[tape.transformOf(node).?].individual.offset.?.rotate.angle, 0.1);
}

test "a restyle that changes nothing of what a transition could move paints nothing" {
    var is_on = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Card, .{ .is_on = &is_on }, .{ .sheet =
        \\.card { width: 50px; height: 50px }
        \\.inner { width: 10px; height: 10px; filter: blur(2px); backdrop-filter: blur(1px); clip-path: circle(10px); border-shape: polygon(0 0, 9px 0, 0 9px); offset-path: ray(90deg); transition: all 1s }
        \\.card:hover .inner { width: 10px }
    });
    defer window.deinit();
    try window.frame();
    try window.dispatch(.{ .pointer_move = .{ .x = 45, .y = 45 } });
    try window.frame();
    try testing.expectEqual(0, window.core.stats.segments_painted);
}

test "a transition that the next sheet brings starts from what the last sheet gave" {
    const size = ".card { width: 50px; height: 50px }\n";
    var is_on = false;
    var window: TestWindow = try .init(std.heap.page_allocator, testing.io, Card, .{ .is_on = &is_on }, .{
        .sheet = size ++ ".card { clip-path: circle(10px); transform: translateX(20%) }",
    });
    defer window.deinit();
    try window.frame();
    try window.setSheet(size ++ ".card { clip-path: circle(20px); transform: translateX(80%); transition: all 1s linear }", null);
    try window.frame();
    try stepTo(&window, 500);
    const tape = &window.core.views.items(.tape)[Core.root];
    const effect = &tape.decors.items[tape.decorOf(examples.find(&window, .named("card"))).?].effect;
    try testing.expectApproxEqAbs(15, effect.clip_path.?.shape.?.circle.radius.length.px, 0.01);
    const planes = window.core.scene.spatial.items[window.core.views.items(.segment)[Core.root]].planes.items;
    try testing.expectEqual(space.Mat4.translation(.{ .x = 25, .y = 0, .z = 0 }), planes[0].transform);
}

test "a window drops its sheet while a transform moves along the points of its linear()" {
    var is_on = false;
    var window: TestWindow = try .init(std.heap.page_allocator, testing.io, Card, .{ .is_on = &is_on }, .{ .sheet =
        \\.card { width: 50px; height: 50px; transition: transform 1s linear(0, 0.2, 1) }
        \\.card:hover { transform: translateX(10px) }
    });
    defer window.deinit();
    try window.frame();
    try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 5 } });
    try window.frame();
    try stepTo(&window, 500);
    try testing.expect(animation.isRunning(&window.core.scene.animations));
    try window.setSheet(null, null);
    try stepTo(&window, 600);
    try testing.expect(!animation.isRunning(&window.core.scene.animations));
}

/// Notes that move nothing over rows of buttons that a sheet gives
/// transitions, each row a view.
const Board = struct {
    const rows = 20;
    const buttons = 4;

    pub const Props = struct {};

    pub fn render(_: *Board, ui: *Ui, _: Props) !void {
        const board = ui.open(.{ .classes = examples.classes(&.{"board"}) });
        defer ui.close(board);
        for ([_]Tape.Id{ .named("first"), .named("second") }) |id| {
            const note = ui.open(.{ .id = id, .classes = examples.classes(&.{"note"}) });
            defer ui.close(note);
            ui.close(ui.open(.{ .classes = examples.classes(&.{"mark"}) }));
        }
        for (0..rows) |row| _ = ui.mount(Row, .{}, .{ .id = .index(row) });
    }

    const Row = struct {
        pub const Props = struct {};

        pub fn render(_: *Row, ui: *Ui, _: Row.Props) !void {
            const row = ui.open(.{ .classes = examples.classes(&.{"row"}) });
            defer ui.close(row);
            for (0..buttons) |button| ui.close(ui.open(.{ .id = .index(button), .classes = examples.classes(&.{"button"}) }));
        }
    };

    /// Notes 10 high, and then rows 10 high whose buttons are 20 wide.
    const sheet =
        \\.board { align-items: flex-start }
        \\.note, .mark, .button { width: 20px; height: 10px }
        \\.mark { opacity: 0 }
        \\.note:hover .mark { opacity: 1 }
        \\.row { flex-direction: row; transition: background-color 1s linear }
        \\.button { background-color: #000000; opacity: 0.5; transition: background-color 1s linear, opacity 1s linear }
        \\.button:hover { background-color: #ff0000; opacity: 1 }
    ;

    fn overNote(note: f32) geometry.Point {
        return .{ .x = 5, .y = (note * 10) + 5 };
    }

    fn overButton(row: f32, button: f32) geometry.Point {
        return .{ .x = (button * 20) + 5, .y = 20 + (row * 10) + 5 };
    }

    /// Moves the pointer to `point`, draws the frame that shows it, and
    /// returns what that did to the window's motions.
    fn hover(window: *TestWindow, point: geometry.Point) !animation.Stats {
        const table = &window.core.scene.animations;
        table.stats = .{};
        try window.dispatch(.{ .pointer_move = point });
        try window.frame();
        try testing.expectEqual(0, window.core.stats.views_rendered);
        try testing.expectEqual(0, window.core.stats.layouts);
        return table.stats;
    }
};

test "a hover does work for the motions of the elements it restyles, and for none at rest" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Board, .{}, .{ .sheet = Board.sheet });
    defer window.deinit();
    try window.frame();
    const table = &window.core.scene.animations;
    // Two for each button and one for each row.
    try testing.expectEqual(Board.rows * ((2 * Board.buttons) + 1), table.entries.count());
    const styles = window.core.styles.?;
    styles.stats = .{};
    try testing.expectEqual(animation.Stats{}, try Board.hover(&window, Board.overNote(0)));
    try testing.expectEqual(animation.Stats{}, try Board.hover(&window, Board.overNote(1)));
    // The mark of each note the pointer left or came to was restyled.
    try testing.expectEqual(3, styles.stats.alone);

    // A button that fades is taken in alone, and beside it the one that the
    // pointer left, whose two values were put back.
    try testing.expectEqual(animation.Stats{ .elements = 1 }, try Board.hover(&window, Board.overButton(4, 1)));
    try stepTo(&window, 500);
    const back = try Board.hover(&window, Board.overButton(5, 2));
    try testing.expectEqual(2, back.elements);
    try testing.expectEqual(2, back.restored);
    try testing.expectEqual(0, back.views);
    // While both fade, a hover of a note does nothing for either.
    try stepTo(&window, 600);
    try testing.expectEqual(1, (try Board.hover(&window, Board.overNote(0))).elements);
    try testing.expectEqual(animation.Stats{}, try Board.hover(&window, Board.overNote(1)));
    // A frame of the fades looks at the four values that move, and one after
    // them at none.
    table.stats = .{};
    try stepTo(&window, 700);
    try testing.expectEqual(animation.Stats{ .stepped = 4 }, table.stats);
    try stepTo(&window, 2000);
    try testing.expectEqual(0, table.active.items.len);
    table.stats = .{};
    try stepTo(&window, 2100);
    try testing.expectEqual(animation.Stats{}, table.stats);
}

test "a warm hover and the frames of its fade allocate nothing" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, Board, .{}, .{ .sheet = Board.sheet });
    defer window.deinit();
    try window.frame();
    var allocated_bytes: usize = 0;
    var time: i96 = 0;
    for (0..8) |round| {
        if (round == 2) allocated_bytes = failing.allocated_bytes;
        for ([_]geometry.Point{ Board.overNote(0), Board.overButton(3, 0), Board.overButton(4, 0), Board.overNote(1) }) |point| {
            _ = try Board.hover(&window, point);
            for (0..3) |_| {
                time += 100;
                try stepTo(&window, time);
            }
        }
    }
    try testing.expectEqual(allocated_bytes, failing.allocated_bytes);
}

/// A card with a box inside it and a view that shows two more.
const Family = struct {
    pub const Props = struct {};

    pub fn render(_: *Family, ui: *Ui, _: Props) !void {
        const card = ui.open(.{ .id = .named("card"), .classes = examples.classes(&.{"card"}) });
        defer ui.close(card);
        const inner = ui.open(.{ .id = .named("inner"), .classes = examples.classes(&.{"inner"}) });
        ui.close(ui.open(.{ .id = .named("leaf"), .classes = examples.classes(&.{"leaf"}) }));
        ui.close(inner);
        _ = ui.mount(Below, .{}, .{ .width = .fill });
    }

    const Below = struct {
        pub const Props = struct {};

        pub fn render(_: *Below, ui: *Ui, _: Below.Props) !void {
            const below = ui.open(.{});
            defer ui.close(below);
            ui.close(ui.open(.{ .classes = examples.classes(&.{"tinted"}) }));
            ui.close(ui.open(.{ .classes = examples.classes(&.{"sized"}) }));
        }
    };

    fn open(sheet: []const u8) !TestWindow {
        var window: TestWindow = try .init(testing.allocator, testing.io, Family, .{}, .{ .sheet = sheet });
        errdefer window.deinit();
        try window.frame();
        return window;
    }

    fn hover(window: *TestWindow, x: f32, y: f32) !void {
        try window.dispatch(.{ .pointer_move = .{ .x = x, .y = y } });
        try window.frame();
        try testing.expectEqual(0, window.core.stats.views_rendered);
    }

    fn opacity(window: *const TestWindow, id: Tape.Id) f32 {
        const tape = &window.core.views.items(.tape)[Core.root];
        return tape.decors.items[tape.decorOf(examples.find(window, id)) orelse return 1].opacity;
    }
};

test "what a hovered element hands down moves what is inside it, in the views below too, and turns around" {
    var window = try Family.open(
        \\.card { width: 200px; height: 60px; font-size: 10px; color: #000000; --size: 10px }
        \\.card:hover { font-size: 30px; color: #ff0000; --size: 50px }
        \\.inner { width: var(--size); height: 10px; transition: width 1s linear }
        \\.tinted { width: 10px; height: 10px; background-color: currentColor; transition: background-color 1s linear }
        \\.sized { width: 10px; height: 1em; transition: height 1s linear }
    );
    defer window.deinit();
    const nodes = &window.core.views.items(.tape)[1].nodes;
    const expect = struct {
        fn expect(shown: *const TestWindow, below: @TypeOf(nodes), width: f32, red: u8, height: f32) !void {
            try testing.expectApproxEqAbs(width, examples.rect(shown, .named("inner")).w, 0.01);
            try testing.expectEqual(Color.rgb(@as(u24, red) << 16), below.items(.paint)[1].background);
            try testing.expectApproxEqAbs(height, below.items(.rect)[2].h, 0.01);
        }
    }.expect;
    try Family.hover(&window, 5, 5);
    try expect(&window, nodes, 10, 0, 10);
    try stepTo(&window, 500);
    try expect(&window, nodes, 30, 0x80, 20);
    // Back over half the way takes half the time (css-transitions-1
    // §reversing).
    try Family.hover(&window, 500, 500);
    try expect(&window, nodes, 30, 0x80, 20);
    try stepTo(&window, 750);
    try expect(&window, nodes, 20, 0x40, 15);
    try stepTo(&window, 1000);
    try expect(&window, nodes, 10, 0, 10);
    try testing.expectEqual(0, window.core.scene.animations.active.items.len);
}

test "an element inside one that a hover displays starts from its starting style each time (css-transitions-2 §defining-before-change-style)" {
    var window = try Family.open(
        \\.card { width: 200px; height: 60px }
        \\.inner { display: none }
        \\.card:hover .inner { display: flex }
        \\.leaf { width: 10px; height: 10px; opacity: 1; transition: opacity 1s linear }
        \\@starting-style { .leaf { opacity: 0 } }
    );
    defer window.deinit();
    for ([_]i96{ 0, 2000 }) |start| {
        try stepTo(&window, start);
        try Family.hover(&window, 5, 5);
        try testing.expectEqual(0, Family.opacity(&window, .named("leaf")));
        try stepTo(&window, start + 500);
        try testing.expectEqual(0.5, Family.opacity(&window, .named("leaf")));
        try Family.hover(&window, 500, 500);
        try testing.expectEqual(0, window.core.scene.animations.active.items.len);
    }
}

test "a hover that takes an element's transition away drops it, and one that gives it back starts it" {
    var window = try Family.open(
        \\.card { width: 200px; height: 60px }
        \\.inner, .leaf { width: 10px; height: 10px; transition: width 1s linear, height 1s linear }
        \\.inner:hover { width: 50px; transition: height 1s linear }
    );
    defer window.deinit();
    const table = &window.core.scene.animations;
    try testing.expectEqual(4, table.entries.count());
    try Family.hover(&window, 5, 5);
    try testing.expectEqual(50, examples.rect(&window, .named("inner")).w);
    try testing.expectEqual(3, table.entries.count());
    try Family.hover(&window, 500, 500);
    try testing.expectEqual(4, table.entries.count());
    try stepTo(&window, 500);
    try testing.expectEqual(30, examples.rect(&window, .named("inner")).w);
}

test "inherit reads what an element in motion declares, in a restyle that does not reach that element" {
    var window = try Family.open(
        \\.card { width: 200px; height: 60px; background-color: #000000; opacity: 0.9; transition: background-color 1s linear }
        \\.card:hover { background-color: #ffffff; opacity: 1 }
        \\.inner { width: 50px; height: 50px; background-color: inherit }
        \\.inner:hover { opacity: 0.5 }
    );
    defer window.deinit();
    const paint = window.core.views.items(.tape)[Core.root].nodes.items(.paint);
    const card = examples.find(&window, .named("card"));
    const inner = examples.find(&window, .named("inner"));
    try Family.hover(&window, 150, 5);
    try stepTo(&window, 500);
    try testing.expectEqual(Color.rgb(0x808080), paint[card].background);
    try Family.hover(&window, 5, 5);
    try testing.expectEqual(Color.rgb(0xffffff), paint[inner].background);
    // The card moves on from where it was.
    try testing.expectEqual(Color.rgb(0x808080), paint[card].background);
    try stepTo(&window, 1000);
    try testing.expectEqual(Color.rgb(0xffffff), paint[card].background);
}

test "a hover that fades lays nothing out, whatever else the element could move" {
    for ([_][]const u8{
        "background-color 1s linear, transform 1s linear",
        "background-color 1s linear, translate 1s linear",
        "background-color 1s linear, margin 1s linear",
        "background-color 1s linear, min-width 1s linear",
        "background-color 1s linear, box-shadow 1s linear, opacity 1s linear",
        "all 1s linear",
    }) |transition| for ([_][]const u8{ "", "transform: translateZ(1px);" }) |rest| {
        errdefer std.debug.print("transition: {s}; {s}\n", .{ transition, rest });
        var buffer: [512]u8 = undefined;
        var window = try Family.open(try std.mem.print(&buffer,
            \\.card {{ width: 200px; height: 60px }}
            \\.inner {{ width: 50px; height: 50px; background-color: #000000; {s} transition: {s} }}
            \\.inner:hover {{ background-color: #ffffff; border-radius: 4px }}
            \\.leaf {{ width: 10px; height: 10px }}
        , .{ rest, transition }));
        defer window.deinit();
        const paint = window.core.views.items(.tape)[Core.root].nodes.items(.paint);
        const inner = examples.find(&window, .named("inner"));
        for ([_]geometry.Point{ .{ .x = 5, .y = 5 }, .{ .x = 150, .y = 5 }, .{ .x = 30, .y = 30 } }, 0..) |point, i| {
            const start: i96 = @intCast(i * 2000);
            try stepTo(&window, start);
            try Family.hover(&window, point.x, point.y);
            try testing.expectEqual(0, window.core.stats.layouts);
            try stepTo(&window, start + 500);
            try testing.expectEqual(0, window.core.stats.layouts);
            try testing.expectEqual(Color.rgb(0x808080), paint[inner].background);
        }
    };
}

/// A window that keeps damage, half a second into a second's fade of the
/// box inside `Family`'s card, which is 50 by 20 from (10, 10).
const Fading = struct {
    window: TestWindow,

    /// What a frame of the fade does: it rewrites the box's records.
    const frame_stats: Core.FrameStats = .{ .records_patched = 1 };

    /// Writes the sheet to `buffer`, which outlives the window, and fails
    /// unless the frame did what `frame_stats` says.
    fn open(buffer: []u8, inner: []const u8, hovered: []const u8) !Fading {
        const sheet = try std.mem.print(buffer,
            \\.card {{ width: 200px; height: 60px; padding: 10px }}
            \\.inner {{ width: 50px; height: 20px; background-color: #000000; {s} }}
            \\.inner:hover {{ {s} }}
        , .{ inner, hovered });
        var fading: Fading = .{ .window = try .init(testing.allocator, testing.io, Family, .{}, .{ .sheet = sheet, .has_damage = true }) };
        errdefer fading.window.deinit();
        try fading.window.frame();
        try Family.hover(&fading.window, 20, 15);
        try fading.expectShown(0);
        fading.window.core.scene.damage.clear();
        try stepTo(&fading.window, 500);
        try testing.expectEqual(frame_stats, fading.window.core.stats);
        return fading;
    }

    /// Fails unless the box's record is as gray as `level`.
    fn expectShown(fading: *const Fading, level: u8) !void {
        try expectGray(&fading.window, level);
    }

    /// Fails unless the damage since the last call is `expected`.
    fn expectDamage(fading: *Fading, expected: []const scene.PixelRect) !void {
        defer fading.window.core.scene.damage.clear();
        try testing.expectEqualSlices(scene.PixelRect, expected, fading.window.core.scene.damage.rects());
    }
};

test "a frame of a fade rewrites the records of the element that fades, and damages nothing else" {
    for ([_][2][]const u8{
        .{ "transition: background-color 1s linear", "background-color: #ffffff" },
        .{ "border: 1px solid #000000; transition: background-color 1s linear, border-color 1s linear", "border-color: #ff0000; background-color: #ffffff" },
        .{ "opacity: 0.2; transition: background-color 1s linear, opacity 1s linear", "opacity: 1; background-color: #ffffff" },
        // An element whose transform rests at none draws flat.
        .{ "transition: all 1s linear", "background-color: #ffffff" },
        .{ "transform: perspective(180px) translateZ(0); transition: background-color 1s linear", "background-color: #ffffff" },
        // One with a plane, whose soft edge reaches one pixel out.
        .{ "transform: translateZ(1px); transition: background-color 1s linear", "background-color: #ffffff" },
    }, 0..) |case, i| {
        errdefer std.debug.print("{s}; hover: {s}\n", .{ case[0], case[1] });
        var buffer: [512]u8 = undefined;
        var fading: Fading = try .open(&buffer, case[0], case[1]);
        defer fading.window.deinit();
        const box: scene.PixelRect = if (i < 5) .{ .x = 10, .y = 10, .w = 50, .h = 20 } else .{ .x = 9, .y = 9, .w = 52, .h = 22 };
        try fading.expectShown(0x80);
        try fading.expectDamage(&.{box});
        // The last frame leaves the element where the hover puts it, and one
        // after it has nothing to draw.
        try stepTo(&fading.window, 1000);
        try testing.expectEqual(Fading.frame_stats, fading.window.core.stats);
        try fading.expectShown(0xff);
        try fading.expectDamage(&.{box});
        try stepTo(&fading.window, 1100);
        try testing.expectEqual(Core.FrameStats{}, fading.window.core.stats);
        try fading.expectDamage(&.{});
    }
}

test "an element that can move its transform has a plane from the paint that starts the motion up to the first paint after it, and draws flat at rest" {
    for ([_][2][]const u8{
        .{ "transition: transform 1s linear", "transform: translateX(20px)" },
        .{ "transition: translate 1s linear", "translate: 20px" },
        .{ "transition: all 1s linear", "transform: translateX(20px)" },
        .{ "transform: perspective(180px) translateZ(0); transition: transform 1s linear", "transform: perspective(180px) translateX(20px)" },
        .{ "@starting-style { transform: none } transition: transform 1s linear", "transform: translateX(20px)" },
    }) |case| {
        errdefer std.debug.print("{s}; hover: {s}\n", .{ case[0], case[1] });
        var buffer: [512]u8 = undefined;
        const sheet = try std.mem.print(&buffer,
            \\.card {{ width: 200px; height: 60px; padding: 10px }}
            \\.inner {{ width: 50px; height: 20px; background-color: #000000; {s} }}
            \\.card:hover .inner {{ {s} }}
        , .{ case[0], case[1] });
        var window: TestWindow = try .init(testing.allocator, testing.io, Family, .{}, .{ .sheet = sheet });
        defer window.deinit();
        const core = &window.core;
        try window.frame();
        try testing.expectEqual(null, planeShift(&window));
        for ([_]geometry.Point{ .{ .x = 150, .y = 50 }, .{ .x = 350, .y = 190 } }, [_]f32{ 0, 20 }, [_]f32{ 20, 0 }, [_]i96{ 0, 1000 }) |pointer, from, to, start| {
            try window.dispatch(.{ .pointer_move = pointer });
            try window.frame();
            try testing.expectEqual(1, core.stats.segments_painted);
            try testing.expectApproxEqAbs(from, planeShift(&window) orelse return error.TestExpectedPlane, 1e-3);
            for ([_]i96{ 500, 1000 }, [_]f32{ (from + to) / 2, to }) |after, shift| {
                try stepTo(&window, start + after);
                try testing.expectEqual(0, core.stats.segments_painted);
                try testing.expectApproxEqAbs(shift, planeShift(&window) orelse return error.TestExpectedPlane, 1e-3);
            }
        }
        core.invalidate(Core.root);
        try window.frame();
        try testing.expectEqual(null, planeShift(&window));
    }
}

test "an element that turns all the way has a plane from the paint that starts the motion, though both ends show it alike" {
    for ([_][2][]const u8{ .{ "none", "rotate(360deg)" }, .{ "rotate(0deg)", "rotate(360deg)" }, .{ "scale(1) scale(1)", "scale(-1) scale(-1)" } }, [_]f32{ 0, 0, 0.25 }) |case, across| {
        errdefer std.debug.print("{s} to {s}\n", .{ case[0], case[1] });
        var buffer: [512]u8 = undefined;
        var window = try Family.open(try std.mem.print(&buffer,
            \\.card {{ width: 200px; height: 60px; padding: 10px }}
            \\.inner {{ width: 50px; height: 20px; background-color: #000000; transform: {s}; transition: transform 1s linear }}
            \\.card:hover .inner {{ transform: {s} }}
        , .{ case[0], case[1] }));
        defer window.deinit();
        try testing.expectEqual(null, planeShift(&window));
        try window.dispatch(.{ .pointer_move = .{ .x = 150, .y = 50 } });
        try window.frame();
        try testing.expect(planeShift(&window) != null);
        try stepTo(&window, 250);
        try testing.expectEqual(0, window.core.stats.segments_painted);
        try testing.expectApproxEqAbs(across, innerPlane(&window).r0.x, 1e-3);
    }
}

test "an element makes a stacking context while its transform moves it, and at rest only where it declares one (css-transforms-1 §transform-rendering)" {
    for ([_][]const u8{ "", "transform: translateX(0);" }) |transform| {
        errdefer std.debug.print("at rest: {s}\n", .{transform});
        var buffer: [512]u8 = undefined;
        const sheet = try std.mem.print(&buffer,
            \\.card {{ width: 200px; height: 60px; padding: 10px }}
            \\.inner {{ width: 50px; height: 20px; background-color: #000000; {s} transition: transform 1s linear }}
            \\.card:hover .inner {{ transform: translateX(20px) }}
            \\.leaf {{ width: 20px; height: 10px; background-color: #ff0000; position: relative; z-index: -1 }}
        , .{transform});
        var window = try Family.open(sheet);
        defer window.deinit();
        try testing.expectEqual(transform.len == 0, isLeafUnderInner(&window));
        try window.dispatch(.{ .pointer_move = .{ .x = 150, .y = 50 } });
        try window.frame();
        try testing.expect(!isLeafUnderInner(&window));
        try stepTo(&window, 500);
        try testing.expect(!isLeafUnderInner(&window));
        try window.dispatch(.{ .pointer_move = .{ .x = 350, .y = 190 } });
        try window.frame();
        try stepTo(&window, 1000);
        window.core.invalidate(Core.root);
        try window.frame();
        try testing.expectEqual(transform.len == 0, isLeafUnderInner(&window));
    }
}

/// Whether the red leaf of `window` paints before the black element around it.
fn isLeafUnderInner(window: *const TestWindow) bool {
    const drawn = &window.core.scene;
    const index = window.core.views.items(.segment)[Core.root];
    const plane: ?u32 = if (index < drawn.spatial.items.len) drawn.spatial.items[index].segment else null;
    for ([_]?u32{ index, plane }) |segment| {
        for (drawn.segments.items[segment orelse continue].records.items) |record| {
            if (std.meta.eql(record.color, Color.rgb(0xff0000))) return true;
            if (std.meta.eql(record.color, Color.rgb(0x000000))) return false;
        }
    }
    unreachable;
}

/// How far right the only plane of the root view of `window` is moved, or
/// null when the view has no plane.
fn planeShift(window: *const TestWindow) ?f32 {
    const index = window.core.views.items(.segment)[Core.root];
    if (index >= window.core.scene.spatial.items.len) return null;
    const planes = window.core.scene.spatial.items[index].planes.items;
    return if (planes.len == 0) null else planes[0].transform.r0.w;
}

test "a frame of a fade does nothing for the animations that ended" {
    const sheet = Board.sheet ++
        \\ .note { animation: rise 100ms linear both }
        \\ .row { animation: warm 100ms linear both }
        \\ @keyframes rise { from { transform: translateY(5px); opacity: 0 } to { transform: translateY(1px) } }
        \\ @keyframes warm { to { background-color: #403020 } }
    ;
    var window: TestWindow = try .init(testing.allocator, testing.io, Board, .{}, .{ .sheet = sheet });
    defer window.deinit();
    for ([_]i96{ 0, 50 }) |ms| try stepTo(&window, ms);
    const table = &window.core.scene.animations;
    table.stats = .{};
    try stepTo(&window, 100);
    try testing.expectEqual(Board.rows + 2, table.stats.animated);
    _ = try Board.hover(&window, Board.overButton(4, 1));
    try stepTo(&window, 200);
    table.stats = .{};
    try stepTo(&window, 300);
    try testing.expectEqual(0, table.stats.animated);
    try testing.expectEqual(Core.FrameStats{ .records_patched = 1 }, window.core.stats);
}

/// Fails unless the record of the box inside `Family`'s card is as gray as
/// `level`.
fn expectGray(window: *const TestWindow, level: u8) !void {
    const drawn = &window.core.scene;
    const tape = &window.core.views.items(.tape)[Core.root];
    const index = window.core.views.items(.segment)[Core.root];
    const target = tape.targetOf(examples.find(window, .named("inner"))).?;
    const segment, const record = scene.heldLook(drawn, index, @intCast(target)) orelse .{ index, tape.targets.items[target].record };
    const records = drawn.segments.items[segment].records.items[record..];
    const quad = if (records[0].kind == .shadow) records[1] else records[0];
    try testing.expectEqual([_]u8{ level, level, level }, [_]u8{ quad.color.r, quad.color.g, quad.color.b });
}

/// The transform of the plane of the box inside `Family`'s card.
fn innerPlane(window: *const TestWindow) space.Mat4 {
    const tape = &window.core.views.items(.tape)[Core.root];
    const declared_transform = tape.declaredTransforms()[tape.transformOf(examples.find(window, .named("inner"))).?];
    return window.core.scene.spatial.items[window.core.views.items(.segment)[Core.root]].planes.items[declared_transform.plane].transform;
}

test "an animation that ended or is paused shows over a transition of its element" {
    for ([_][]const u8{ "hold 100ms linear forwards", "hold 100ms linear -50ms paused" }) |held| {
        errdefer std.debug.print("animation: {s}\n", .{held});
        var buffer: [512]u8 = undefined;
        var window = try Family.open(try std.mem.print(&buffer,
            \\@keyframes hold {{ from, to {{ background-color: #808080; transform: translateX(10px) }} }}
            \\.card {{ width: 200px; height: 60px }}
            \\.inner {{ width: 50px; height: 20px; background-color: #000000; animation: {s}; transition: background-color 1s linear, transform 1s linear }}
            \\.inner:hover {{ background-color: #ffffff; transform: translateX(40px) }}
        , .{held}));
        defer window.deinit();
        for ([_]i96{ 0, 200, 300 }) |ms| try stepTo(&window, ms);
        try Family.hover(&window, 30, 15);
        for ([_]i96{ 400, 800, 1300, 1400 }) |ms| {
            try stepTo(&window, ms);
            try expectGray(&window, 0x80);
            try testing.expectEqual(space.Mat4.translation(.{ .x = 10, .y = 0, .z = 0 }), innerPlane(&window));
        }
    }
}

test "the transition of an element's own :hover rule times the way in, and the base rule the way out (css-transitions-1 §3)" {
    for ([_][]const u8{ "", "transform: translateZ(1px);" }) |plane| {
        errdefer std.debug.print("plane: {s}\n", .{plane});
        var buffer: [512]u8 = undefined;
        var window = try Family.open(try std.mem.print(&buffer,
            \\.card {{ width: 200px; height: 60px }}
            \\.inner {{ width: 50px; height: 20px; background-color: #000000; {s} transition: background-color 1s linear }}
            \\.inner:hover {{ background-color: #ffffff; transition-duration: 100ms }}
        , .{plane}));
        defer window.deinit();
        try Family.hover(&window, 5, 5);
        for ([_]i96{ 50, 100 }, [_]u8{ 0x80, 0xff }) |ms, level| {
            try stepTo(&window, ms);
            try expectGray(&window, level);
        }
        try Family.hover(&window, 500, 500);
        for ([_]i96{ 600, 1100 }, [_]u8{ 0x80, 0 }) |ms, level| {
            try stepTo(&window, ms);
            try expectGray(&window, level);
        }
    }
}

test "an animation that a :hover rule names runs while the pointer is over it, where nothing moved before" {
    for ([_][]const u8{ ".inner:hover", ".card:hover .inner" }) |subject| {
        errdefer std.debug.print("rule: {s}\n", .{subject});
        var buffer: [512]u8 = undefined;
        var window = try Family.open(try std.mem.print(&buffer,
            \\@keyframes light {{ from {{ background-color: #000000 }} to {{ background-color: #ffffff }} }}
            \\.card {{ width: 200px; height: 60px }}
            \\.inner {{ width: 50px; height: 20px; background-color: #202020 }}
            \\{s} {{ background-color: #404040; animation: light 1s linear }}
        , .{subject}));
        defer window.deinit();
        try expectQuad(&window, 0x20);
        try Family.hover(&window, 5, 5);
        try expectQuad(&window, 0);
        for ([_]i96{ 500, 1500 }, [_]u8{ 0x80, 0x40 }) |ms, level| {
            try stepTo(&window, ms);
            try expectQuad(&window, level);
        }
        try Family.hover(&window, 500, 500);
        try expectQuad(&window, 0x20);
        try testing.expectEqual(0, window.core.scene.animations.entries.count());
    }
}

/// Fails unless the first quad 50 pixels wide that the root of `window`
/// paints is as gray as `level`.
fn expectQuad(window: *const TestWindow, level: u8) !void {
    for (window.core.scene.segments.items[window.core.views.items(.segment)[Core.root]].records.items) |record| {
        if (record.kind != .quad or record.rect.w != 50) continue;
        return testing.expectEqual([_]u8{ level, level, level }, [_]u8{ record.color.r, record.color.g, record.color.b });
    }
    return error.TestExpectedQuad;
}

test "a property that an animation holds shows over a look, but not over one that is important (css-cascade-5 §6.1)" {
    for ([_][]const u8{ "", "transform: translateZ(1px);" }) |plane| {
        errdefer std.debug.print("plane: {s}\n", .{plane});
        var buffer: [640]u8 = undefined;
        for ([_][]const u8{ "", "!important" }, [_][3]u8{ .{ 0x40, 0x80, 0x80 }, .{ 0xff, 0xff, 0xff } }) |important, levels| {
            var window = try Family.open(try std.mem.print(&buffer,
                \\@keyframes light {{ from {{ background-color: #000000 }} to {{ background-color: #808080 }} }}
                \\.card {{ width: 200px; height: 60px }}
                \\.inner {{ width: 50px; height: 20px; {s} animation: light 1s linear forwards }}
                \\.inner:hover {{ background-color: #ffffff {s} }}
            , .{ plane, important }));
            defer window.deinit();
            try stepTo(&window, 500);
            try expectGray(&window, 0x40);
            try Family.hover(&window, 5, 5);
            try expectGray(&window, levels[0]);
            for ([_]i96{ 1000, 1500 }, levels[1..]) |ms, level| {
                try stepTo(&window, ms);
                try expectGray(&window, level);
            }
            try Family.hover(&window, 500, 500);
            try expectGray(&window, 0x80);
        }
    }
}

test "a look shows once the animation over it ends, unless the animation fills" {
    var window = try Family.open(
        \\@keyframes light { from, to { background-color: #808080 } }
        \\.card { width: 200px; height: 60px }
        \\.inner { width: 50px; height: 20px; background-color: #202020; animation: light 1s linear 500ms }
        \\.inner:hover { background-color: #ffffff }
    );
    defer window.deinit();
    // Before it starts, while it runs, as it ends and once it ended.
    for ([_]i96{ 200, 600, 1600, 1700 }, [_]u8{ 0x20, 0x80, 0x20, 0x20 }, [_]u8{ 0xff, 0x80, 0xff, 0xff }) |ms, rest, over| {
        try stepTo(&window, ms);
        try expectQuad(&window, if (ms == 1600) over else rest);
        try Family.hover(&window, 5, 5);
        try expectQuad(&window, over);
        if (ms == 600) continue;
        try Family.hover(&window, 500, 500);
        try expectQuad(&window, rest);
    }
}

test "a color that an animation holds shows over a look in the texts that take it" {
    var window = try Linked.open(
        \\@keyframes tint { from, to { color: #00ff00 } }
        \\.box { width: 50px; height: 20px }
        \\.link { width: 30px; height: 20px; color: #ff0000; animation: tint 1s linear forwards }
        \\.link:hover { color: #0000ff }
    );
    defer window.deinit();
    for ([_]i96{ 0, 500, 1500 }) |ms| {
        try stepTo(&window, ms);
        try Family.hover(&window, 5, 25);
        try expectTextColor(&window, .rgb(0x00ff00));
        try Family.hover(&window, 500, 500);
        try expectTextColor(&window, .rgb(0x00ff00));
    }
}

test "a color on its way shows over a look in the texts of a plane or of a clip that turns" {
    var window = try Linked.open(
        \\.page { width: 80px; overflow: hidden; transform: rotate(3deg) }
        \\.box { width: 50px; height: 20px }
        \\.link { width: 40px; height: 20px; color: #ff0000; text-decoration: underline; transition: color 1s linear }
        \\.link:hover { color: #0000ff }
    );
    defer window.deinit();
    for ([_]geometry.Point{ .{ .x = 30, .y = 30 }, .{ .x = 300, .y = 300 } }, [_][3]Color{
        .{ .rgb(0xff0000), .rgb(0x800080), .rgb(0x0000ff) },
        .{ .rgb(0x0000ff), .rgb(0x800080), .rgb(0xff0000) },
    }, 0..) |at, colors, turn| {
        try window.dispatch(.{ .pointer_move = at });
        for ([_]i96{ 0, 500, 1000 }, colors) |ms, color| {
            errdefer std.debug.print("turn {d} at {d} ms\n", .{ turn, ms });
            try stepTo(&window, @as(i96, @intCast(turn)) * 1000 + ms);
            try testing.expectEqual(0, glyphsOf(&window, Core.root));
            var seen: std.EnumSet(scene.Record.Kind) = .empty;
            for (window.core.scene.segments.items) |segment| for (segment.records.items) |record| {
                // The mark of a stacking context draws nothing.
                if (record.color.a == 0) continue;
                try testing.expectEqual(color, record.color);
                seen.insert(record.kind);
            };
            // The letters and the line under them.
            try testing.expect(seen.eql(.initMany(&.{ .glyph, .quad })));
        }
    }
}

/// How many glyphs the segment of view `view` of `window` holds.
fn glyphsOf(window: *const TestWindow, view: u32) usize {
    var glyphs: usize = 0;
    for (window.core.scene.segments.items[window.core.views.items(.segment)[view]].records.items) |record| glyphs += @intFromBool(record.kind == .glyph);
    return glyphs;
}

/// Fails unless each glyph that the root of `window` paints has `color`.
fn expectTextColor(window: *const TestWindow, color: Color) !void {
    var glyphs: usize = 0;
    for (window.core.scene.segments.items[window.core.views.items(.segment)[Core.root]].records.items) |record| {
        if (record.kind != .glyph) continue;
        try testing.expectEqual(color, record.color);
        glyphs += 1;
    }
    try testing.expect(glyphs != 0);
}

test "an animation that ended shows its other end once it runs the other way" {
    var window = try Family.open(
        \\@keyframes tint { from { background-color: #404040 } to { background-color: #808080 } }
        \\.card { width: 200px; height: 60px }
        \\.inner { width: 50px; height: 20px; animation: tint 100ms linear forwards }
        \\.inner:hover { border-color: #000000 }
        \\.card:hover .inner { animation-direction: reverse }
    );
    defer window.deinit();
    for ([_]i96{ 0, 200, 300 }) |ms| try stepTo(&window, ms);
    try expectGray(&window, 0x80);
    try Family.hover(&window, 20, 15);
    try expectGray(&window, 0x40);
}

test "a frame of a shadow that grows or shrinks damages where it was and where it is" {
    const small = "box-shadow: 0px 0px 0px 2px #000000";
    const large = "box-shadow: 0px 0px 0px 8px #000000";
    const transition = "; transition: box-shadow 1s linear";
    for ([_][2][]const u8{ .{ small ++ transition, large }, .{ large ++ transition, small } }, [_]scene.PixelRect{
        .{ .x = 5, .y = 5, .w = 60, .h = 30 },
        .{ .x = 2, .y = 2, .w = 66, .h = 36 },
    }) |case, expected| {
        var buffer: [512]u8 = undefined;
        var fading: Fading = try .open(&buffer, case[0], case[1]);
        defer fading.window.deinit();
        try fading.expectDamage(&.{expected});
        // What the segment covers holds the shadow at its largest.
        try stepTo(&fading.window, 1000);
        const index = fading.window.core.views.items(.segment)[Core.root];
        const bounds = fading.window.core.scene.segments.items[index].bounds;
        try testing.expect(bounds.x <= 2 and bounds.y <= 2);
    }
}

test "a shadow that grows in an element that fades as one picture shows as far as a paint draws it" {
    inline for (.{
        "",
        ".card { clip-path: inset(-12px) }",
        ".card { filter: blur(1px) }",
        ".card { mask-image: linear-gradient(#000000, #000000) }",
        // A plane in it that holds a group.
        ".leaf { width: 5px; height: 5px; background-color: #00ff00; filter: brightness(0.5); transform: translateZ(1px) }",
    }) |rules| {
        errdefer std.debug.print("{s}\n", .{rules});
        var window: TestWindow = try .init(testing.allocator, testing.io, Family, .{}, .{ .sheet =
            \\.card { width: 90px; height: 40px; margin: 40px; opacity: 0.5 }
            \\.inner { width: 50px; height: 20px; background-color: #ff0000; transition: box-shadow 1s linear; box-shadow: 0 0 0 #0000ff }
            \\.inner:hover { box-shadow: 4px 6px 20px 10px #0000ff }
        ++ "\n" ++ rules, .has_damage = true, .size = .{ .w = 200, .h = 140 } });
        defer window.deinit();
        const core = &window.core;
        var partial: Software = try .init(testing.allocator, testing.io, .headless, core.scene.pixelSize());
        defer partial.deinit();
        var whole: Software = try .init(testing.allocator, testing.io, .headless, core.scene.pixelSize());
        defer whole.deinit();
        try expectSamePicture(&window, &partial, &whole);
        try window.dispatch(.{ .pointer_move = .{ .x = 60, .y = 50 } });
        try expectSamePicture(&window, &partial, &whole);
        for ([_]i96{ 300, 700, 1000 }) |time| {
            try window.runTimers(.fromNanoseconds(time * std.time.ns_per_ms));
            try window.runFrameTimers();
            try expectSamePicture(&window, &partial, &whole);
            if (rules.len == 0) try testing.expectEqual(0, core.stats.segments_painted);
            const kept = try testing.allocator.dupe(u8, whole.pixels());
            defer testing.allocator.free(kept);
            core.invalidate(Core.root);
            try expectSamePicture(&window, &partial, &whole);
            try testing.expectEqualSlices(u8, kept, whole.pixels());
        }
    }
}

/// A box that fades over a link whose text casts a shadow 60 to its right.
const Linked = struct {
    pub const Props = struct {};

    pub fn render(_: *Linked, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .classes = examples.classes(&.{"page"}) });
        defer ui.close(page);
        ui.close(ui.open(.{ .classes = examples.classes(&.{"box"}) }));
        const link = ui.open(.{ .classes = examples.classes(&.{"link"}) });
        defer ui.close(link);
        ui.styleText(.{ .size = 16 });
        ui.write("abc", .{});
    }

    fn open(link: []const u8) !TestWindow {
        var window: TestWindow = try .init(testing.allocator, testing.io, Linked, .{}, .{ .sheet = link, .has_damage = true });
        errdefer window.deinit();
        try window.frame();
        return window;
    }
};

test "a frame that fades one element and shows the look of another damages all that the look recolors" {
    var window = try Linked.open(
        \\.box { width: 50px; height: 20px; background-color: #000000; transition: background-color 1s linear }
        \\.box:hover { background-color: #ffffff }
        \\.link { width: 30px; height: 20px; color: #ff0000; text-shadow: 60px 0 }
        \\.link:hover { color: #0000ff }
    );
    defer window.deinit();
    try Family.hover(&window, 5, 5);
    try stepTo(&window, 500);
    window.core.scene.damage.clear();
    try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 25 } });
    try stepTo(&window, 600);
    try testing.expectEqual(0, window.core.stats.segments_painted);
    const drawn = &window.core.scene;
    for ([_]geometry.Rect{ .{ .w = 50, .h = 20 }, .{ .y = 22, .w = 20, .h = 14 }, .{ .x = 62, .y = 22, .w = 20, .h = 14 } }) |rect| {
        try testing.expect(drawn.damage.holds(.of(rect, drawn.scale, drawn.pixelSize())));
    }
}

test "a frame of a color damages the text that takes it, and paints nothing" {
    var window = try Linked.open(
        \\.box { width: 50px; height: 20px }
        \\.link { width: 30px; height: 20px; color: #ff0000; transition: color 1s linear }
        \\.link:hover { color: #0000ff }
    );
    defer window.deinit();
    try Family.hover(&window, 5, 25);
    window.core.scene.damage.clear();
    try stepTo(&window, 500);
    try testing.expectEqual(Core.FrameStats{ .records_patched = 1 }, window.core.stats);
    const drawn = &window.core.scene;
    try testing.expectEqualSlices(scene.PixelRect, &.{.of(.{ .y = 20, .w = 24, .h = 12 }, drawn.scale, drawn.pixelSize())}, drawn.damage.rects());
}

/// A header of buttons over a list that scrolls, whose messages are views,
/// under a sheet that fades each in its own way.
const Chat = struct {
    pub const Props = struct { messages: *const [4]u8, shown: *const usize };

    pub fn render(_: *Chat, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = examples.classes(&.{"page"}) });
        defer ui.close(page);
        const header = ui.open(.{ .classes = examples.classes(&.{"header"}) });
        inline for (.{ "plain", "shaded", "framed", "deep" }, 0..) |class, i| {
            const button = ui.open(.{ .id = .index(i), .classes = comptime examples.classes(&.{ "button", class }) });
            defer ui.close(button);
            ui.write("ab", .{});
        }
        ui.close(header);
        const list = ui.scroll(.{ .id = .named("list"), .classes = examples.classes(&.{"list"}) });
        for (props.messages[0..props.shown.*]) |id| _ = ui.mount(Message, .{}, .{ .id = .index(id), .width = .fill });
        ui.close(list);
        const tools = ui.open(.{ .classes = examples.classes(&.{"tools"}) });
        defer ui.close(tools);
        inline for (.{ "deep", "raised", "bright", "risen" }, 0..) |class, i| {
            ui.close(ui.open(.{ .id = .index(10 + i), .classes = comptime examples.classes(&.{ "button", class }) }));
        }
        const holder = ui.open(.{ .classes = examples.classes(&.{"holder"}) });
        defer ui.close(holder);
        _ = ui.mount(Tool, .{}, .{});
    }

    const Tool = struct {
        pub const Props = struct {};

        pub fn render(_: *Tool, ui: *Ui, _: Tool.Props) !void {
            ui.close(ui.open(.{ .classes = examples.classes(&.{ "button", "plain" }) }));
        }
    };

    const Message = struct {
        pub const Props = struct {};

        pub fn render(_: *Message, ui: *Ui, _: Message.Props) !void {
            const row = ui.open(.{ .classes = examples.classes(&.{"message"}) });
            defer ui.close(row);
            ui.write("abc", .{});
            const bar = ui.open(.{ .classes = examples.classes(&.{"bar"}) });
            defer ui.close(bar);
            ui.close(ui.open(.{ .classes = examples.classes(&.{"dot"}) }));
        }
    };

    const sheet =
        \\.page { width: 120px; height: 136px; background-color: #14161ac0; font-size: 12px; color: #e6e9ef }
        \\.header { flex-direction: row; gap: 6px; padding: 5px; height: 26px }
        \\.button { width: 20px; height: 14px; border-radius: 3px; background-color: #3e63dd }
        \\.button:hover { background-color: #30a46c }
        \\.plain { transition: background-color 300ms linear, color 200ms linear }
        \\.plain:hover { color: #ff0000 }
        \\.shaded { box-shadow: 1px 1px 2px #000000; opacity: 0.6; transition: box-shadow 300ms linear, opacity 300ms linear }
        \\.shaded:hover { box-shadow: 3px 4px 9px 3px #30a46c; opacity: 1 }
        \\.framed { border: 2px solid #3e63dd; transition: all 300ms linear }
        \\.framed:hover { border-color: #ffffff; border-radius: 7px }
        \\.deep { transform: translateZ(1px); transition: background-color 300ms linear, transform 300ms linear }
        \\.list { width: 120px; height: 84px; padding: 2px; border: 1px solid #303030 }
        \\.message { flex-direction: row; width: 100%; height: 30px; background-color: #202830; transition: background-color 250ms linear }
        \\.message:hover { background-color: #405060 }
        \\.bar { width: 30px; height: 10px; background-color: #806040; opacity: 0; transition: opacity 300ms linear }
        \\.dot { width: 6px; height: 6px; background-color: #ffffff }
        \\.message:hover .bar { opacity: 1 }
        \\.tools { flex-direction: row; gap: 3px; padding: 5px; width: 120px; height: 26px; background-color: #60606060; backdrop-filter: blur(2px) }
        \\.raised { will-change: transform, opacity; transition: background-color 300ms linear }
        \\.bright { filter: brightness(1.2); transition: background-color 300ms linear }
        \\.risen { animation: rise 200ms linear both; transition: background-color 300ms linear }
        \\@keyframes rise { from { transform: translateY(6px); opacity: 0.2 } to { transform: translateY(0px) } }
        \\.holder { width: 20px; height: 14px; transform: translateZ(1px) }
    ;

    /// The same with messages, bars and tools that rest flat and move by a
    /// transform.
    const moving = sheet ++
        \\
        \\.message { position: relative; transition: background-color 250ms linear, transform 200ms linear }
        \\.message:hover { transform: translate(5px, 1px) }
        \\.bar { position: absolute; top: -5px; right: 9px; opacity: 1; transform: perspective(60px) translateZ(0); transition: transform 150ms linear }
        \\.bar:hover { transform: perspective(60px) translateZ(-9px) }
        \\.dot { transition: transform 150ms linear }
        \\.message:hover .dot { transform: translateY(3px) rotate(30deg) }
        \\.plain, .framed { transform: perspective(60px) translateZ(0); transition: all 200ms linear }
        \\.plain:hover, .framed:hover { transform: perspective(60px) translateZ(-7px) rotateX(20deg) }
        \\.holder { transition: transform 200ms linear; transform: none }
        \\.holder:hover { transform: scale(1.2) }
    ;

    /// The message the pointer is over, or null, as its place among those the
    /// list holds, in the order that they came in.
    fn hovered(core: *const Core) ?usize {
        const messages = core.views.items(.children)[Core.root].items;
        return for (core.pointer.hovered.items) |over| {
            if (std.mem.findScalar(u32, messages, core.by_key.get(over.ref.view) orelse continue)) |place| break place;
        } else null;
    }
};

/// Draws the frame of `window` that waits, if any, with `partial` from its
/// damage and with `whole` from nothing, the textures of its effect groups
/// too, and fails unless both give the same picture.
pub fn expectSamePicture(window: *TestWindow, partial: *Software, whole: *Software) !void {
    const core = &window.core;
    if (!try core.update(&window.text)) return;
    defer core.scene.damage.clear();
    try partial.draw(&core.scene);
    whole.is_kept = false;
    for (whole.kept.items) |*group| group.stamp +%= 1;
    try whole.draw(&core.scene);
    core.scene.uploads.clearRetainingCapacity();
    core.scene.upload_bytes.clearRetainingCapacity();
    try testing.expectEqualSlices(u8, whole.pixels(), partial.pixels());
}

test "hovers that fade or move draw from their damage what a whole frame draws, while messages come and go and the list scrolls" {
    for ([_][]const u8{ Chat.sheet, Chat.moving }, [_]f32{ 2, 1.25 }) |sheet, scale| {
        var ids: [4]u8 = .{ 0, 1, 2, 3 };
        var shown: usize = 3;
        var window: TestWindow = try .init(testing.allocator, testing.io, Chat, .{ .messages = &ids, .shown = &shown }, .{ .sheet = sheet, .has_damage = true, .size = .{ .w = 120, .h = 136 }, .scale = scale });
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
        var fades: usize = 0;
        var scrolled: usize = 0;
        for (0..150) |step| {
            errdefer std.debug.print("step {d} at {d} ms, scale {d}\n", .{ step, time, scale });
            // Over the header, over the tools, or anywhere.
            const top: f32, const height: f32 = switch (random.uintLessThan(u8, 3)) {
                0 => .{ 0, 20 },
                1 => .{ 115, 16 },
                else => .{ 0, 136 },
            };
            const at: geometry.Point = .{ .x = random.float(f32) * 120, .y = top + random.float(f32) * height };
            switch (random.uintLessThan(u8, 10)) {
                0...3 => try window.dispatch(.{ .pointer_move = at }),
                4 => try window.dispatch(.{ .scroll = .{ .position = .{ .x = 60, .y = 80 }, .delta = .{ .y = (random.float(f32) * 40) - 20 } } }),
                5 => {
                    std.mem.rotate(u8, &ids, 1);
                    shown = random.intRangeAtMost(usize, 2, 4);
                    window.invalidate();
                },
                else => {},
            }
            time += random.intRangeAtMost(i96, 0, 60);
            try window.runTimers(.fromNanoseconds(time * std.time.ns_per_ms));
            try window.runFrameTimers();
            fades += @intFromBool(core.scene.animations.active.items.len != 0);
            scrolled += @intFromBool(core.views.items(.tape)[Core.root].clips.items[0].offset.y != 0);
            try expectSamePicture(&window, &partial, &whole);
            if (step % 8 != 0) continue;
            // A hover that this frame found shows in the next.
            try expectSamePicture(&window, &partial, &whole);
            // Paint writes the records again as the fades left them.
            const kept = try testing.allocator.dupe(u8, whole.pixels());
            defer testing.allocator.free(kept);
            const over = Chat.hovered(core);
            for (0..core.views.len) |row| {
                if (core.views.items(.tape)[row].nodes.len != 0) try animation.repaint(core, @intCast(row));
            }
            try expectSamePicture(&window, &partial, &whole);
            try testing.expectEqualSlices(u8, kept, whole.pixels());
            try testing.expectEqual(over, Chat.hovered(core));
        }
        try testing.expect(fades > 40 and scrolled > 30);
    }
}

/// What an element declares, and the color or the radius that a hover gives it,
/// which it shows in more than its box and its first shadow.
const outreaching = [_][2][]const u8{
    .{ "background-image: linear-gradient(45deg, #ff0000, #0000ff); background-size: 9px 9px", "border-radius: 8px" },
    .{ "box-shadow: inset 0 0 5px #ff0000, 0 0 5px #0000ff", "border-radius: 8px" },
    .{ "outline: 2px solid #00a000", "border-radius: 8px" },
    .{ "border: 3px dotted #00a000; border-top-color: #ff0000", "border-radius: 8px" },
    .{ "border: 6px groove #00a000", "border-radius: 8px" },
    .{ "overflow: hidden", "border-radius: 8px" },
    .{ "backdrop-filter: invert(1)", "border-radius: 8px" },
    .{ "box-shadow: 3px 3px 2px #ff0000, 6px 6px 2px #0000ff", "background-color: #00800040" },
    .{ "background-image: linear-gradient(45deg, #ff0000, #0000ff); background-size: 9px 9px; background-blend-mode: multiply", "background-color: #ffff00" },
    .{ "background-clip: text; color: transparent", "background-color: #ff0000" },
    .{ "background-image: linear-gradient(45deg, #ff0000, #0000ff); background-size: 9px 9px; border: 4px solid #008000; border-radius: 6px", "border-color: #00800040" },
};

/// A window over a `Card` with a renderer that draws its damage and one that draws
/// all of it.
const Pictured = struct {
    is_on: bool,
    window: TestWindow,
    partial: Software,
    whole: Software,

    /// `pictured` stays where it is, since the window reads it.
    fn init(pictured: *Pictured, sheet: []const u8, is_on: bool) !void {
        pictured.is_on = is_on;
        pictured.window = try .init(testing.allocator, testing.io, Card, .{ .is_on = &pictured.is_on }, .{ .sheet = sheet, .has_damage = true, .size = .{ .w = 60, .h = 40 } });
        errdefer pictured.window.deinit();
        const size = pictured.window.core.scene.pixelSize();
        pictured.partial = try .init(testing.allocator, testing.io, .headless, size);
        errdefer pictured.partial.deinit();
        pictured.whole = try .init(testing.allocator, testing.io, .headless, size);
        errdefer pictured.whole.deinit();
        try pictured.draw();
    }

    fn deinit(pictured: *Pictured) void {
        pictured.whole.deinit();
        pictured.partial.deinit();
        pictured.window.deinit();
    }

    fn draw(pictured: *Pictured) !void {
        try expectSamePicture(&pictured.window, &pictured.partial, &pictured.whole);
    }
};

test "an element shows the color or the radius that a hover gives it in all that it draws with it, on the way and at once" {
    // A turned box that clips holds the records of what is in it.
    for (outreaching) |given| for ([_][]const u8{ "all 1s linear", "none" }) |transition| for ([_][]const u8{ "", "; overflow: hidden; transform: rotate(3deg)" }) |around| {
        errdefer std.debug.print("{s} | {s} | {s}{s}\n", .{ given[0], given[1], transition, around });
        var buffer: [1024]u8 = undefined;
        const sheet = try std.mem.print(&buffer,
            \\.card {{ width: 60px; height: 40px; padding: 10px; background-color: #ffffff{s} }}
            \\.inner {{ width: 30px; height: 20px; background-color: #008000; {s}; transition: {s} }}
            \\.on .inner, .inner:hover {{ {s} }}
        , .{ around, given[0], transition, given[1] });
        var hovered: Pictured = undefined;
        try hovered.init(sheet, false);
        defer hovered.deinit();
        // Its element declares from the start what the hover gives.
        var still: Pictured = undefined;
        try still.init(sheet, true);
        defer still.deinit();
        const window = &hovered.window;
        for ([_]geometry.Point{ .{ .x = 25, .y = 20 }, .{ .x = 1, .y = 1 } }, 0..) |at, turn| {
            try window.dispatch(.{ .pointer_move = at });
            for ([_]i96{ 0, 250, 750, 1000 }) |ms| {
                errdefer std.debug.print("turn {d} at {d} ms\n", .{ turn, ms });
                try window.runTimers(.fromNanoseconds((@as(i96, @intCast(turn)) * 1000 + ms) * std.time.ns_per_ms));
                try window.runFrameTimers();
                try hovered.draw();
                // Paint writes the records again as the hover left them.
                const kept = try testing.allocator.dupe(u8, hovered.whole.pixels());
                defer testing.allocator.free(kept);
                try animation.repaint(&window.core, Core.root);
                try hovered.draw();
                try testing.expectEqualSlices(u8, kept, hovered.whole.pixels());
            }
            if (turn == 0) try testing.expectEqualSlices(u8, still.whole.pixels(), hovered.whole.pixels());
        }
    };
}

test "a step of a color that an element shows in its box alone paints nothing" {
    const cases = [_][2][]const u8{
        .{ "background-image: linear-gradient(45deg, #ff0000, #0000ff); background-size: 9px 9px; border: 4px solid #008000", "border-color: #0000ff" },
        .{ "background-image: linear-gradient(45deg, #ff0000, #0000ff); background-size: 9px 9px; background-blend-mode: multiply; border: 4px solid #008000", "border-color: #0000ff" },
        .{ "box-shadow: 3px 3px 2px #ff0000, 6px 6px 2px #0000ff", "background-color: #0000ff" },
    };
    for (cases) |given| {
        errdefer std.debug.print("{s} | {s}\n", .{ given[0], given[1] });
        var buffer: [512]u8 = undefined;
        const sheet = try std.mem.print(&buffer,
            \\.card {{ width: 60px; height: 40px; padding: 10px; background-color: #ffffff }}
            \\.inner {{ width: 30px; height: 20px; background-color: #008000; {s}; transition: all 1s linear }}
            \\.inner:hover {{ {s} }}
        , .{ given[0], given[1] });
        var hovered: Pictured = undefined;
        try hovered.init(sheet, false);
        defer hovered.deinit();
        const window = &hovered.window;
        try window.dispatch(.{ .pointer_move = .{ .x = 25, .y = 20 } });
        try hovered.draw();
        for ([_]i96{ 250, 750 }) |ms| {
            const before = try testing.allocator.dupe(u8, hovered.whole.pixels());
            defer testing.allocator.free(before);
            try window.runTimers(.fromNanoseconds(ms * std.time.ns_per_ms));
            try window.runFrameTimers();
            try hovered.draw();
            try testing.expectEqual(0, window.core.stats.segments_painted);
            try testing.expect(!std.mem.eql(u8, before, hovered.whole.pixels()));
        }
    }
}

test "an element back from its motion draws in the plane it keeps what it draws flat" {
    const sheet =
        \\.page { width: 120px; height: 136px; padding: 3px; background-color: #14161a; font-size: 12px; color: #e6e9ef }
        \\.header { flex-direction: row; gap: 6px; padding: 5px; height: 40px }
        \\.header:hover .button { transform: translateY(7px) rotate(9deg) }
        \\.button { width: 21px; height: 17px; background-color: #3e63dd; transition: transform 100ms linear }
        \\.plain { color: #ff0000 }
        \\.shaded { box-shadow: 1px 1px 2px #000000; border-radius: 3px }
        \\.framed { border: 1px solid transparent; border-radius: 5px; background-image: linear-gradient(#3e63dd, #30a46c) }
        \\.deep { border: 2px solid #ffffff; transform: perspective(90px) translateZ(0) }
    ;
    for ([_]f32{ 1, 1.25, 1.5, 2 }) |scale| {
        errdefer std.debug.print("scale {d}\n", .{scale});
        var ids: [4]u8 = .{ 0, 1, 2, 3 };
        var shown: usize = 0;
        var window: TestWindow = try .init(testing.allocator, testing.io, Chat, .{ .messages = &ids, .shown = &shown }, .{ .sheet = sheet, .has_damage = true, .size = .{ .w = 120, .h = 136 }, .scale = scale });
        defer window.deinit();
        const core = &window.core;
        var partial: Software = try .init(testing.allocator, testing.io, .headless, core.scene.pixelSize());
        defer partial.deinit();
        var whole: Software = try .init(testing.allocator, testing.io, .headless, core.scene.pixelSize());
        defer whole.deinit();
        try expectSamePicture(&window, &partial, &whole);
        const flat = try testing.allocator.dupe(u8, whole.pixels());
        defer testing.allocator.free(flat);
        for ([_]f32{ 20, 130 }, [_]i96{ 50, 200 }) |y, end| {
            try window.dispatch(.{ .pointer_move = .{ .x = 60, .y = y } });
            for ([_]i96{ end, end + 100 }) |time| {
                try expectSamePicture(&window, &partial, &whole);
                try window.runTimers(.fromNanoseconds(time * std.time.ns_per_ms));
                try window.runFrameTimers();
                try expectSamePicture(&window, &partial, &whole);
                try testing.expect(!std.mem.eql(u8, flat, whole.pixels()) or time == 300);
            }
        }
        try testing.expectEqual(4, core.scene.spatial.items[core.views.items(.segment)[Core.root]].planes.items.len);
        try testing.expectEqualSlices(u8, flat, whole.pixels());
    }
}

test "a pointer at rest comes to the message that a new one or a scroll moves under it while a color fades" {
    var ids: [4]u8 = .{ 0, 1, 2, 3 };
    var shown: usize = 3;
    const sheet = Chat.sheet ++ "\n.bar { opacity: 1; transition: none } .risen { animation: none }";
    var window: TestWindow = try .init(testing.allocator, testing.io, Chat, .{ .messages = &ids, .shown = &shown }, .{ .sheet = sheet, .size = .{ .w = 120, .h = 110 } });
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    const rest: geometry.Point = .{ .x = 100, .y = 74 };
    try window.dispatch(.{ .pointer_move = rest });
    try stepTo(&window, 0);
    try stepTo(&window, 50);
    try testing.expectEqual(Core.FrameStats{ .records_patched = 1 }, core.stats);
    const first = core.pointer.hovered.items[0].ref.view;
    try testing.expectEqual(1, Chat.hovered(core));
    // Each message is 30 high, so the one above comes to its place.

    ids = .{ 3, 0, 1, 2 };
    shown = 4;
    window.invalidate();
    try stepTo(&window, 100);
    const second = core.pointer.hovered.items[0].ref.view;
    try testing.expect(second != first);
    try testing.expectEqual(0, Chat.hovered(core));
    try stepTo(&window, 150);
    try testing.expectEqual(0, core.stats.segments_painted);

    try window.dispatch(.{ .scroll = .{ .position = rest, .delta = .{ .y = 30 } } });
    try stepTo(&window, 200);
    try testing.expectEqual(1, Chat.hovered(core));
    try testing.expectEqual(first, core.pointer.hovered.items[0].ref.view);
    // It turns around, and the one it left goes back.
    const colors = struct {
        fn of(at: *const Core, view: Tape.Key) Color {
            return at.views.items(.tape)[at.by_key.get(view).?].nodes.items(.paint)[0].background;
        }
    };
    try stepTo(&window, 1000);
    try testing.expectEqual(Color.rgb(0x405060), colors.of(core, first));
    try testing.expectEqual(Color.rgb(0x202830), colors.of(core, second));
}

/// Two boxes with a text each, the first of which takes the pointer.
const Pair = struct {
    /// `fade` is a transition of the first box that its body declares.
    pub const Props = struct { fade: ?*const style.Transition = null };

    pub fn render(_: *Pair, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = examples.classes(&.{"page"}) });
        defer ui.close(page);
        inline for (.{ "moved", "still" }) |class| {
            const box = ui.open(.{ .id = .named(class), .classes = examples.classes(&.{class}), .transition = if (comptime std.mem.eql(u8, class, "moved")) props.fade else null });
            defer ui.close(box);
            ui.write("abc", .{});
        }
    }
};

/// Moves what `sheet` gives the first box of a `Pair` of `props` under the
/// pointer, and checks that each frame damages the `count` records it changes
/// and nothing of the second box. A frame that changes none, since what it
/// moves is of a group, damages every record of the first.
fn expectDamage(props: Pair.Props, sheet: []const u8, count: usize) !void {
    errdefer std.debug.print("{s}\n", .{sheet});
    var window: TestWindow = try .init(testing.allocator, testing.io, Pair, props, .{ .has_damage = true, .size = .{ .w = 300, .h = 200 }, .sheet = sheet });
    defer window.deinit();
    try window.frame();
    try window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 50 } });
    try window.frame();
    const drawn = &window.core.scene;
    const index = window.core.views.items(.segment)[0];
    const still = window.core.views.items(.tape)[0].nodes.items(.rect)[3];
    for ([_]i96{ 300, 600 }) |time| {
        const before = try testing.allocator.dupe(scene.Record, drawn.segments.items[index].records.items);
        defer testing.allocator.free(before);
        drawn.damage.clear();
        try stepTo(&window, time);
        try testing.expectEqual(0, window.core.stats.segments_painted);
        var changed: usize = 0;
        for (before, drawn.segments.items[index].records.items, 0..) |was, is, record| {
            const shown: scene.PixelRect = .of(scene.shownRecord(drawn, index, @intCast(record)), drawn.scale, drawn.pixelSize());
            const is_changed = !std.meta.eql(was, is);
            changed += @intFromBool(is_changed);
            if (is_changed or (count == 0 and !shown.overlaps(.of(still, drawn.scale, drawn.pixelSize())))) try testing.expect(drawn.damage.holds(shown));
        }
        try testing.expectEqual(count, changed);
        for (drawn.damage.rects()) |rect| try testing.expect(!rect.overlaps(.of(still, drawn.scale, drawn.pixelSize())));
    }
}

const pair_sheet =
    \\.page { flex-direction: column; width: 200px; height: 160px }
    \\.moved, .still { width: 200px; height: 80px }
    \\.moved { color: #ff0000; text-shadow: 6px 0; text-decoration: underline; text-underline-offset: 20px }
    \\
;

test "a color that moves damages the texts that take it, with their lines and their shadows, and not the rest of the view" {
    // Three glyphs and a line, and their shadows.
    try expectDamage(.{}, pair_sheet ++ ".moved { transition: color 1s linear } .moved:hover { color: #0000ff }", 8);
    // The same and the background.
    try expectDamage(.{}, pair_sheet ++ ".moved { background-color: #000000; transition: color 1s linear, background-color 1s linear } .moved:hover { color: #0000ff; background-color: #ffffff }", 9);
}

test "an opacity that moves damages the element and the texts it fades, and not the rest of the view" {
    const plain = ".page { flex-direction: column; width: 200px; height: 160px } .moved, .still { width: 200px; height: 80px } ";
    // Three glyphs, each faded alone, some of them out of their element.
    const fade: style.Transition = .{ .properties = .initOne(.opacity), .timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .linear } } };
    try expectDamage(.{ .fade = &fade }, plain ++ ".moved { width: 10px; height: 60px; opacity: 0.4 } .page:hover .moved { opacity: 1 }", 3);
    // A text on a background, which fade as one picture.
    try expectDamage(.{}, plain ++ ".moved { opacity: 0.4; background-color: #000000; transition: opacity 1s linear } .moved:hover { opacity: 1 }", 0);
    // One that hangs out of its element, with a line and a shadow.
    try expectDamage(.{}, pair_sheet ++ ".moved { width: 10px; height: 60px; opacity: 0.4; background-color: #000000; transition: opacity 1s linear } .moved:hover { opacity: 1 }", 0);
}

test "an element with a motion and no look is drawn again alone, whatever starts the motion" {
    const plain = ".page { flex-direction: column; width: 200px; height: 160px } .moved, .still { width: 200px; height: 80px } ";
    try expectDamage(.{}, plain ++ ".moved { background-color: #000000; transition: background-color 1s linear } .page:hover .moved { background-color: #ffffff }", 1);
    try expectDamage(.{}, plain ++ ".moved { width: 10px; height: 60px; opacity: 0.4; transition: opacity 1s linear } .page:hover .moved { opacity: 1 }", 3);
    try expectDamage(.{}, plain ++ ".moved { background-color: #000000; animation: turn 1s linear } @keyframes turn { to { background-color: #ffffff } }", 1);
}

test "a side of an inset or a margin that turns from auto or to it flips half way where the transition allows it, and the other sides move (css-transitions-2 §transition-behavior)" {
    var dial: Dial = .{};
    try dial.init(
        \\.card { position: relative; width: 200px; height: 100px }
        \\.inner { position: absolute; width: 40px; height: 10px; left: auto; top: 10px; transition: inset 1s linear allow-discrete }
        \\.on .inner { left: 60px; top: 30px }
    );
    defer dial.window.deinit();
    try dial.turn(true);
    for ([_]struct { i96, f32, f32 }{ .{ 0, 0, 10 }, .{ 250, 0, 15 }, .{ 750, 60, 25 }, .{ 1000, 60, 30 } }) |at| {
        errdefer std.debug.print("on, {d} ms\n", .{at[0]});
        try dial.step(at[0]);
        const rect = examples.rect(&dial.window, .named("inner"));
        try testing.expectEqual(.{ at[1], at[2] }, .{ rect.x, rect.y });
    }
    try dial.turn(false);
    for ([_]struct { i96, f32, f32 }{ .{ 1250, 60, 25 }, .{ 1750, 0, 15 }, .{ 2000, 0, 10 } }) |at| {
        errdefer std.debug.print("off, {d} ms\n", .{at[0]});
        try dial.step(at[0]);
        const rect = examples.rect(&dial.window, .named("inner"));
        try testing.expectEqual(.{ at[1], at[2] }, .{ rect.x, rect.y });
    }
}

test "the width of a border or an outline that moves is a whole number of device pixels, and none is thinner than one (css-values-4 §snap-a-length-as-a-border-width)" {
    var dial: Dial = .{};
    try dial.init(
        \\@keyframes grow { from { border-width: 0 1px 3px 5px; outline-width: 1px } to { border-width: 1px 2px 4px 10px; outline-width: 4px } }
        \\.card { width: 80px; height: 40px; border: 1px solid #000000; outline: 1px solid #ff0000; animation: grow 1s linear -0.5s paused }
    );
    defer dial.window.deinit();
    for ([_]f32{ 1, 2 }, [_]geometry.Edges{ .{ .top = 1, .right = 1, .bottom = 3, .left = 7 }, .{ .top = 0.5, .right = 1.5, .bottom = 3.5, .left = 7.5 } }, [_]f32{ 2, 2.5 }) |scale, widths, outline| {
        try dial.window.dispatch(.{ .resize = .{ .size = dial.window.core.scene.viewport, .scale = scale } });
        try dial.window.frame();
        const tape = &dial.window.core.views.items(.tape)[Core.root];
        const node = examples.find(&dial.window, .named("card"));
        try testing.expectEqual(widths, tape.nodes.items(.paint)[node].border_widths);
        try testing.expectEqual(outline, tape.decors.items[tape.decorOf(node).?].effect.outline.?.width);
    }
}
