//! Tests of a sheet that another one takes the place of, or that goes, while
//! everything moves that points into it. Their windows are on the page
//! allocator, which unmaps what it frees, and each step reads all that the
//! elements and their motions point to, so that what points into a sheet that
//! went crashes. A new list of a decor, a record or a motion belongs in
//! `moving` below.

const std = @import("std");
const testing = std.testing;
const style = @import("../../style.zig");
const animation = @import("../../animation.zig");
const Core = @import("../../Window.zig");
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");
const examples = @import("examples.zig");
const Look = @import("Look.zig");
const stepTo = @import("font_size_examples.zig").stepTo;

const moving =
    \\@property --r { syntax: "<number>"; inherits: true; initial-value: 1 }
    \\@keyframes all { from {
    \\  transform: translateX(10%) rotate(3deg); translate: max(5px, 3%); filter: blur(1px); backdrop-filter: blur(3px); clip-path: circle(9px);
    \\  border-shape: polygon(0 0, 90% 0, 0 9px) circle(3px); offset-rotate: 10deg; border-radius: 1px; box-shadow: 0 3px red, 0 4px blue; text-shadow: 0 3px red, 0 4px blue; outline: 4px solid red; width: max(12px, 10%);
    \\  margin: calc(1px + 1%); opacity: 0.5; background-color: red; color: red; --r: 3;
    \\  gap: max(2px, 3%) 5px; transform-origin: max(2px, 3%) 5px; perspective-origin: 3px min(9px, 4%);
    \\  background-position: max(2px, 3%) 5px, 4px 1%; background-size: min(9px, 3%) 4px;
    \\  shape-outside: polygon(9px 0, 90% 0, 0 9px); shape-margin: 4px; shape-image-threshold: 0.5 } }
    \\@keyframes slide { from { translate: 0 40px } }
    \\@keyframes light { from { --r: 1 } to { --r: 9 } }
    \\@keyframes place { entry 0% { transform: translateX(10%) rotate(3deg); filter: blur(1px) contrast(0.5); width: calc(1px + 10%); box-shadow: 0 1px red, 0 2px red }
    \\  exit 100% { transform: translateX(90%) rotate(9deg); filter: blur(9px) contrast(1); width: calc(9px + 10%); box-shadow: 0 3px red, 0 4px red } }
    \\.page { width: 400px; height: 300px; background-image: linear-gradient(red, blue 20%, red), linear-gradient(red, blue); pointer-timeline: --page x; timeline-scope: --runs }
    \\.button { width: 20px; height: 20px; filter: blur(1px) contrast(0.5); animation: light linear both, all linear(0, 0.3, 1) both; animation-timeline: --page, pointer(y); background-image: linear-gradient(red calc(var(--r) * 1%), blue 20%, red) }
    \\.card, .runs { width: max(20px, 10%); translate: min(10%, 9px); height: 40px; display: grid; grid-template-columns: 1fr 2fr; margin: 1px; gap: 1px min(9px, 10%); transform-origin: 1px min(9px, 10%); background-position: 1px min(9px, 10%), 3px 4px; background-size: 5px 6px, min(9px, 10%);
    \\  transform: translateX(10%); clip-path: circle(10px); filter: blur(2px) contrast(0.5); backdrop-filter: blur(1px);
    \\  mask-image: linear-gradient(red, blue 20%, red); background-image: linear-gradient(red, blue 20%, red), linear-gradient(red, blue 30%, red);
    \\  offset-path: path("M 0 0 L 100 0 L 100 100"); offset-rotate: 0deg; border-radius: 20%; outline: 1px solid red;
    \\  box-shadow: 0 1px red, 0 2px red, 0 3px red; text-shadow: 0 1px red, 0 2px blue; font-family: "One", "Two"; --r: 2 }
    \\.card, .runs { border-shape: polygon(0 0, 100% 0, 0 100%) circle(5px); shape-outside: polygon(0 0, 100% 0, 0 100%); shape-margin: calc(var(--r) * 1px) }
    \\.card { transition: all 1s linear(0, 0.2, 1); view-transition-name: card; clip-path: polygon(0 0, 100% 0, 0 100%) }
    \\.card.on { shape-margin: calc(var(--r) * 3px); width: min(40px, 5%); translate: max(20%, 3px) 1px; grid-template-columns: 2fr 1fr; margin: 5%; gap: max(4px, 5%) 7px; transform-origin: max(4px, 5%) 7px; background-position: max(4px, 5%) 7px, 1px 2px; background-size: 9px max(4px, 5%), 3px;
    \\  border-shape: polygon(9px 0, 100% 0, 0 100%) circle(9px); shape-outside: linear-gradient(red, blue 20%, red);
    \\  transform: translateX(80%); clip-path: polygon(0 9px, 100% 0, 0 100%); filter: blur(6px) contrast(1); backdrop-filter: blur(4px);
    \\  mask-image: linear-gradient(blue, red 20%, blue); background-image: linear-gradient(blue, red 20%, blue), linear-gradient(red, blue 40%, red);
    \\  offset-path: path("M 0 0 L 0 100"); offset-rotate: 90deg; border-radius: 30px; outline: 3px solid blue;
    \\  box-shadow: 0 9px red, 0 8px red, 0 7px red; text-shadow: 0 9px red; --r: 5 }
    \\.runs { animation: all 700ms linear(0, 0.7, 1) infinite alternate }
    \\.inner { width: 5px; height: 5px; border-radius: inherit; filter: blur(calc(var(--r) * 1px)); clip-path: inset(calc(var(--r) * 1px)) }
    \\.runs { overflow-y: auto; scroll-timeline: --runs }
    \\.runs .inner { height: 90px; animation: place linear(0, 0.6, 1) both, all linear both; animation-timeline: view(), --runs }
    \\::view-transition-group(card) { animation: slide 1s linear(0, 0.3, 1) }
    \\
;

/// A sheet that gives the same elements other values, the inner boxes none,
/// and the page and its button the same lists again.
const other =
    \\@keyframes all { to { filter: blur(9px); transform: translateX(50%); clip-path: circle(5px); border-radius: 9px; offset-rotate: 7deg; text-shadow: 0 1px blue; background-position: 9px 1% } }
    \\@keyframes place { cover 10% { filter: blur(3px) contrast(0.9); transform: translateX(20%) } }
    \\.page { width: 400px; height: 300px; background-image: linear-gradient(red, blue 20%, red), linear-gradient(red, blue); pointer-timeline: --page y }
    \\.button { width: 20px; height: 20px; filter: blur(1px) contrast(0.5); animation: all linear both; animation-timeline: --page }
    \\.card, .runs { width: max(30px, 10%); translate: clamp(1px, 5%, 9px); height: 40px; transform: translateX(30%); clip-path: circle(15px); filter: blur(1px) contrast(0.7); backdrop-filter: blur(1px);
    \\  offset-path: path("M 0 0 L 100 0 L 9 9"); offset-rotate: 5deg; border-radius: 25%; box-shadow: 0 1px blue, 0 2px red; text-shadow: 0 1px blue; transition: all 1s linear(0, 0.4, 1) }
    \\.card { border-shape: polygon(0 9px, 100% 0, 0 100%) circle(1px); clip-path: polygon(5px 5px, 100% 0, 0 100%) }
    \\.card, .runs { shape-outside: polygon(9px 0, 100% 0, 0 100%) }
    \\.runs { animation: all 700ms linear infinite; border-shape: path("M 0 0 H 9 V 9 Z"); overflow-y: auto }
    \\.runs .inner { height: 80px; animation: place linear both; animation-timeline: view() }
    \\::view-transition-group(card) { animation-duration: 2s }
    \\
;

/// Two boxes that a sheet moves, one of them in a view of its own, and a
/// button whose click does what `on_click` says.
const Page = struct {
    const look: Look = .{ .css = ".meter { height: 4px; filter: blur(1px) }" };

    const State = struct {
        on_click: enum { turn, turn_with_look, show } = .turn,
        is_on: bool = false,
        is_offered: bool = false,
    };

    pub const Props = struct { state: *State };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const state = props.state;
        const page = ui.open(.{ .classes = examples.classes(&.{"page"}) });
        defer ui.close(page);
        const button = ui.open(.{ .id = .named("button"), .classes = examples.classes(&.{"button"}), .clickable = true });
        ui.close(button);
        if (ui.wasClicked(button)) {
            state.is_on = !state.is_on;
            if (state.on_click == .turn_with_look) state.is_offered = true;
            if (state.on_click == .show) ui.startViewTransition();
        }
        box(ui, .named("card"), if (state.is_on) examples.classes(&.{ "card", "on" }) else examples.classes(&.{"card"}));
        _ = ui.mount(Runs, .{}, .{ .id = .named("runs") });
        if (!state.is_offered) return;
        _ = look.offer(ui);
        ui.close(ui.open(.{ .classes = examples.classes(&.{"meter"}) }));
    }

    fn box(ui: *Ui, id: Tape.Id, classes: []const Tape.Class) void {
        const outer = ui.open(.{ .id = id, .classes = classes });
        defer ui.close(outer);
        ui.write("text", .{});
        ui.close(ui.open(.{ .classes = examples.classes(&.{"inner"}) }));
    }
};

const Runs = struct {
    pub const Props = struct {};

    pub fn render(_: *Runs, ui: *Ui, _: Props) !void {
        Page.box(ui, .named("runs"), examples.classes(&.{"runs"}));
    }
};

/// Reads `value` and all that it points to, as std/hash/auto_hash.zig follows
/// a key.
fn readAll(value: anytype) void {
    @setEvalBranchQuota(10_000);
    // The rest of its buffer is not written.
    if (@TypeOf(value) == animation.Running.Functions) return readAll(value.slice());
    switch (@typeInfo(@TypeOf(value))) {
        .@"struct" => |info| inline for (info.field_names) |name| readAll(@field(value, name)),
        .@"union" => |info| if (info.tag_type != null) switch (value) {
            inline else => |payload| readAll(payload),
        },
        .optional => if (value) |found| readAll(found),
        .array => for (value) |item| readAll(item),
        .pointer => |info| switch (info.size) {
            .one => switch (@typeInfo(info.child)) {
                .@"opaque", .@"fn" => {},
                else => readAll(value.*),
            },
            .slice => for (value) |item| readAll(item),
            .many, .c => {},
        },
        .@"fn", .@"opaque" => {},
        else => std.mem.doNotOptimizeAway(value),
    }
}

/// Reads the shapes and the shadows that `shown` points at, whose union has no
/// tag.
fn readHeld(shown: animation.Shown) void {
    switch (shown.class) {
        .shape => readAll(shown.held.clip),
        .border => readAll(shown.held.border),
        .shadow, .inset_shadow, .current_shadow => readAll(shown.held.list),
        .lengths => readAll(shown.held.lengths),
        else => {},
    }
}

/// Reads all that the elements of `window` and their motions point to.
fn readWindow(window: *const TestWindow) void {
    const core = &window.core;
    for (core.views.items(.tape), 0..) |*tape, row| {
        for (tape.decors.items) |decor| {
            readAll(decor);
            readAll(decor.effect.moreShadows());
        }
        readAll(tape.grids.items);
        readAll(@as([]const Tape.Transform, tape.declaredTransforms()));
        // A record that went leaves its lengths in the list, and no element
        // reads them.
        for (tape.rare_layouts.items) |*record| readAll(tape.lengthsOf(record));
        if (tape.text_shadows) |shadows| readAll(shadows.entries.items);
        if (core.styles) |styles| readAll(styles.motionsOf(@intCast(row)));
    }
    for (core.scene.animations.entries.values()) |entry| switch (entry.value) {
        .keyframes => |keyframed| {
            readAll(keyframed.keyframes);
            readAll(keyframed.easing);
            for ([_]animation.Property{ .clip_path, .border_shape, .shadow, .text_shadow, .width, .translate, .row_gap, .transform_origin, .background_position_x, .background_size }) |property| {
                if (keyframed.keyframes.sets(property)) readHeld(keyframed.base[@backingInt(property)]);
            }
        },
        .transform => |moved| readAll(moved.*),
        .property => |found| {
            // Not all of what a motion of a held value stores is written yet.
            var moved = found.*;
            if (moved.stored) |stored| readAll(stored.ends);
            moved.stored = null;
            readAll(moved);
            for ([_]?animation.Shown{ moved.declared, moved.target, moved.flips }) |shown| readHeld(shown orelse continue);
        },
        .unmoved => {},
    };
    for (core.scene.animations.stored.values()) |stored| readAll(stored.own);
    readAll(core.scene.animations.timelines.named.values());
}

/// A window over `Page`, whose clock each step moves on.
const Shown = struct {
    state: Page.State = .{},
    window: TestWindow = undefined,
    now: i96 = 0,

    fn init(shown: *Shown, sheet: []const u8) !void {
        shown.window = try .init(std.heap.page_allocator, testing.io, Page, .{ .state = &shown.state }, .{ .sheet = sheet });
        errdefer shown.window.deinit();
        try shown.settle();
    }

    /// Has the next restyle that may sweep the lists that no element has do so.
    fn crowd(shown: *Shown) void {
        if (shown.window.core.styles) |styles| styles.rules.templates.limit = 0;
    }

    fn settle(shown: *Shown) !void {
        for (0..16) |_| {
            if (!shown.window.needsFrame()) break;
            shown.crowd();
            try shown.window.frame();
            readWindow(&shown.window);
        }
    }

    fn step(shown: *Shown, milliseconds: i96) !void {
        shown.now += milliseconds;
        shown.crowd();
        try shown.window.runTimers(.fromNanoseconds(shown.now * std.time.ns_per_ms));
        readWindow(&shown.window);
        try shown.window.runFrameTimers();
        try shown.settle();
    }

    fn click(shown: *Shown, what: @FieldType(Page.State, "on_click")) !void {
        shown.state.on_click = what;
        for ([_]bool{ true, false }) |is_pressed| {
            try shown.window.dispatch(.{ .pointer_button = .{ .position = .{ .x = 5, .y = 5 }, .button = .left, .pressed = is_pressed } });
        }
        readWindow(&shown.window);
    }

    /// The part of a run in which everything rests, moves, turns back, moves
    /// under a view transition and rests again, by its number.
    fn play(shown: *Shown, part: usize) !void {
        switch (part) {
            0 => try shown.click(.turn),
            1, 5, 9 => try shown.settle(),
            2, 3, 6, 10, 11 => try shown.step(300),
            4 => try shown.click(.turn),
            7 => try shown.step(5000),
            8 => try shown.click(.show),
            12 => try shown.window.dispatch(.{ .pointer_move = .{ .x = 5, .y = 45 } }),
            else => try shown.step(5000),
        }
    }

    const parts = 14;
};

test "a sheet that another replaces, or that goes, at any moment leaves nothing that reads it" {
    for ([_]?[]const u8{ other, moving, null }) |next| {
        for (0..Shown.parts) |moment| {
            var shown: Shown = .{};
            try shown.init(moving);
            defer shown.window.deinit();
            for (0..Shown.parts) |part| {
                if (part == moment) {
                    try shown.window.setSheet(next, null);
                    readWindow(&shown.window);
                }
                try shown.play(part);
            }
            // Back again, from what the sheet in its place gave.
            try shown.window.setSheet(moving, null);
            readWindow(&shown.window);
            try shown.settle();
            try shown.step(300);
        }
    }
}

test "a click whose body offers a look starts the transitions of its element from what the last sheet gave" {
    var shown: Shown = .{};
    try shown.init(moving);
    defer shown.window.deinit();
    try shown.click(.turn_with_look);
    try shown.settle();
    try testing.expectEqual(0, shown.window.core.kept.items.len);
    // Half the time is a fifth of the way.
    try shown.step(500);
    const tape = &shown.window.core.views.items(.tape)[Core.root];
    const node = examples.find(&shown.window, .named("card"));
    const effect = &tape.decors.items[tape.decorOf(node).?].effect;
    try testing.expectApproxEqAbs(1.8, effect.clip_path.?.shape.?.polygon.points[0].y.px, 0.01);
    const border = effect.images.?.contour.?.border_shape.?;
    try testing.expectApproxEqAbs(1.8, border.outer.shape.?.polygon.points[0].x.px, 0.01);
    try testing.expectApproxEqAbs(5.8, border.inner.?.shape.?.circle.radius.length.px, 0.01);
    try testing.expectApproxEqAbs(2.8, effect.filter[0].blur, 0.01);
    try testing.expectApproxEqAbs(0.6, effect.filter[1].contrast, 0.01);
    try testing.expectApproxEqAbs(18, tape.declaredTransforms()[tape.transformOf(node).?].individual.offset.?.rotate.angle, 0.01);
    try testing.expect(animation.isRunning(&shown.window.core.scene.animations));
}

/// A card that its body moves, and a button whose click has the body give it a
/// transition of its own.
const Taken = struct {
    const second: style.Transition = .{ .timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .linear } } };

    pub const Props = struct { is_on: *const bool };

    is_own: bool = false,

    pub fn render(taken: *Taken, ui: *Ui, props: Props) !void {
        const page = ui.open(.{});
        defer ui.close(page);
        const button = ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .clickable = true });
        ui.close(button);
        if (ui.wasClicked(button)) taken.is_own = true;
        ui.close(ui.open(.{
            .classes = examples.classes(&.{"card"}),
            .width = .{ .fixed = 50 },
            .height = .{ .fixed = 50 },
            .transform = .translation(.{ .x = if (props.is_on.*) 10 else 0, .y = 0, .z = 0 }),
            .transition = if (taken.is_own) &second else null,
        }));
    }
};

test "a transform that a body takes over from a sheet that goes ends along the easing it began with" {
    var is_on = false;
    var window: TestWindow = try .init(std.heap.page_allocator, testing.io, Taken, .{ .is_on = &is_on }, .{
        .sheet = ".card { transition: transform 1s linear(0, 0.2, 1) }",
    });
    defer window.deinit();
    try window.frame();
    is_on = true;
    window.invalidate();
    try window.frame();
    try stepTo(&window, 500);
    for ([_]bool{ true, false }) |is_pressed| {
        try window.dispatch(.{ .pointer_button = .{ .position = .{ .x = 5, .y = 5 }, .button = .left, .pressed = is_pressed } });
    }
    try window.setSheet(null, null);
    try window.frame();
    try stepTo(&window, 750);
    const planes = window.core.scene.spatial.items[window.core.views.items(.segment)[Core.root]].planes.items;
    try testing.expectApproxEqAbs(6, planes[0].transform.r0.w, 0.001);
}
