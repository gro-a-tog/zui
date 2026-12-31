//! Tests that nothing moves on an element that makes no box, and that it starts
//! anew once it has one (css-animations-1 §animations, css-transitions-1 §starting).

const std = @import("std");
const testing = std.testing;
const animation = @import("../../animation.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const TestWindow = @import("../../testing.zig").Window;
const Ui = @import("../../Ui.zig");
const examples = @import("examples.zig");
const stepTo = @import("font_size_examples.zig").stepTo;
const Style = @import("Style.zig");
const Styles = @import("Styles.zig");

/// A page with a card, which holds a box of its own, one in a view, and one in a
/// view inside that.
const Page = struct {
    const State = struct {
        hides: bool = false,
        goes: bool = false,
        has_views: bool = true,
        /// What the body gives the boxes to run.
        runs: ?*const style.Animation = null,
    };
    pub const Props = struct { state: *const State };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .classes = named(props.state.goes, "page", "go") });
        defer ui.close(page);
        const card = ui.open(.{ .classes = named(props.state.hides, "card", "on") });
        defer ui.close(card);
        box(ui, props.state);
        if (props.state.has_views) _ = ui.mount(Inner, .{ .state = props.state.*, .is_inmost = false }, .{ .id = .named("inner") });
    }

    fn named(has_both: bool, comptime always: []const u8, comptime sometimes: []const u8) []const Tape.Class {
        return if (has_both) examples.classes(&.{ always, sometimes }) else examples.classes(&.{always});
    }

    fn box(ui: *Ui, state: *const State) void {
        const outer = ui.open(.{ .classes = named(state.hides, "box", "off"), .animation = state.runs });
        defer ui.close(outer);
        ui.write("text", .{});
    }

    const Inner = struct {
        pub const Props = struct { state: State, is_inmost: bool };

        pub fn render(_: *Inner, ui: *Ui, props: Inner.Props) !void {
            const inner = ui.open(.{});
            defer ui.close(inner);
            box(ui, &props.state);
            if (!props.is_inmost) _ = ui.mount(Inner, .{ .state = props.state, .is_inmost = true }, .{ .id = .named("inmost") });
        }
    };
};

/// How the page hides its boxes.
const Change = enum { state, class, class_of_event };

const Stage = struct {
    state: Page.State = .{},
    window: TestWindow = undefined,

    const rules =
        \\@property --n { syntax: "<number>"; inherits: false; initial-value: 0 }
        \\.page { width: 200px; height: 100px }
        \\.card { width: 100px; height: 80px }
        \\.box { width: 50px; height: 20px }
        \\
    ;

    fn open(stage: *Stage, sheet: []const u8) !void {
        const source = try std.mem.concat(testing.allocator, u8, &.{ rules, sheet });
        defer testing.allocator.free(source);
        stage.window = try .init(testing.allocator, testing.io, Page, .{ .state = &stage.state }, .{ .sheet = source });
        errdefer stage.window.deinit();
        try stage.window.frame();
    }

    fn run(stage: *Stage) !void {
        stage.window.invalidate();
        try stage.window.frame();
    }

    fn hide(stage: *Stage, change: Change, hides: bool) !void {
        switch (change) {
            .state => try stage.window.dispatch(.{ .pointer_move = if (hides) .{ .x = 150, .y = 90 } else .{ .x = 350, .y = 190 } }),
            .class, .class_of_event => {
                stage.state.hides = hides;
                // An event pass keeps the tape of each view that it runs.
                if (change == .class_of_event) for (0..stage.window.core.views.len) |row| stage.window.core.allowKeep(@intCast(row));
                stage.window.invalidate();
            },
        }
        try stage.window.frame();
    }

    fn isMoving(stage: *const Stage) bool {
        return animation.isRunning(&stage.window.core.scene.animations) or stage.styles().isMovingCustoms();
    }

    fn styles(stage: *const Stage) *Styles {
        return stage.window.core.styles.?;
    }

    /// Checks what `moved` shows on the box of each view, from 0 to 1.
    fn expect(stage: *const Stage, moved: Moved, value: f32) !void {
        const core = &stage.window.core;
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        for (core.views.items(.tape), 0..) |*tape, row| {
            const text: u32 = @intCast(std.mem.findScalar(Tape.Kind, tape.nodes.items(.kind), .text).?);
            const node = tape.nodes.items(.parent)[text];
            const shown: f32 = switch (moved) {
                .opacity, .custom => if (tape.decorOf(node)) |decor| tape.decors.items[decor].opacity else 1,
                .font_size => core.groups.get(stage.styles().views.items[row].groups.items[node]).size / 100,
                .order => @as(f32, @floatFromInt((try Style.declared(arena.allocator(), tape, node)).order)) / 100,
            };
            errdefer std.debug.print("{t} of the box in view {d}\n", .{ moved, row });
            try testing.expectApproxEqAbs(value, shown, 0.02);
        }
    }
};

/// What moves from 0 to 1: a property that `animation` moves, and those that the
/// cascade does.
const Moved = enum {
    opacity,
    font_size,
    order,
    custom,

    fn name(moved: Moved) []const u8 {
        return switch (moved) {
            .opacity => "opacity",
            .font_size => "font-size",
            .order => "order",
            .custom => "--n",
        };
    }

    /// The declaration of `value` hundredths.
    fn at(moved: Moved, comptime value: u8) []const u8 {
        const number = std.fmt.comptimePrint("{d}", .{value});
        const share = std.fmt.comptimePrint("{d}.{d:0>2}", .{ value / 100, value % 100 });
        return switch (moved) {
            .opacity => "opacity: " ++ share,
            .font_size => "font-size: " ++ number ++ "px",
            .order => "order: " ++ number,
            .custom => "--n: " ++ share,
        };
    }

    fn reads(moved: Moved) []const u8 {
        return if (moved == .custom) "opacity: var(--n);" else "";
    }
};

/// The rule that hides the box of each view, and the one that hides the card.
const hiding = [_][]const u8{ ".page:hover .box, .off { display: none }", ".page:hover .card, .on { display: none }" };

test "an animation ends on an element that makes no box, there and in the views inside it, and starts anew once it has one" {
    for (std.enums.values(Moved)) |moved| {
        for (hiding) |hides| for (std.enums.values(Change)) |change| {
            errdefer std.debug.print("{t}, {s}, by a {t}\n", .{ moved, hides, change });
            var stage: Stage = .{};
            const sheet = try testing.allocator.print("@keyframes k {{ from {{ {s} }} to {{ {s} }} }} .box {{ {s} animation: k 1s linear both }} {s}", .{ moved.at(0), moved.at(100), moved.reads(), hides });
            defer testing.allocator.free(sheet);
            try stage.open(sheet);
            defer stage.window.deinit();
            try stepTo(&stage.window, 500);
            try stage.expect(moved, 0.5);
            try stage.hide(change, true);
            try stepTo(&stage.window, 600);
            try testing.expect(!stage.isMoving());
            try stepTo(&stage.window, 1200);
            try stage.hide(change, false);
            try stage.expect(moved, 0);
            try stepTo(&stage.window, 1700);
            try stage.expect(moved, 0.5);
            try stepTo(&stage.window, 2300);
            try stage.expect(moved, 1);
            try testing.expect(!stage.isMoving());
        };
    }
}

test "a transition ends on an element that makes no box, there and in the views inside it" {
    for (std.enums.values(Moved)) |moved| {
        for (hiding) |hides| for (std.enums.values(Change)) |change| {
            errdefer std.debug.print("{t}, {s}, by a {t}\n", .{ moved, hides, change });
            var stage: Stage = .{};
            const sheet = try testing.allocator.print(".box {{ {s}; {s} transition: {s} 1s linear }} .go .box {{ {s} }} {s}", .{ moved.at(0), moved.reads(), moved.name(), moved.at(100), hides });
            defer testing.allocator.free(sheet);
            try stage.open(sheet);
            defer stage.window.deinit();
            stage.state.goes = true;
            try stage.run();
            try stepTo(&stage.window, 500);
            try stage.expect(moved, 0.5);
            try stage.hide(change, true);
            try stepTo(&stage.window, 600);
            try testing.expect(!stage.isMoving());
            try stage.hide(change, false);
            try stage.expect(moved, 1);
            try testing.expect(!stage.isMoving());
            // The next change moves again.
            stage.state.goes = false;
            try stage.run();
            try stepTo(&stage.window, 1100);
            try stage.expect(moved, 0.5);
        };
    }
}

test "what changes with a display of none, or while there is one, starts no transition" {
    for (std.enums.values(Moved)) |moved| {
        for ([_][]const u8{ ".box", ".card" }) |hidden| for (std.enums.values(Change)) |change| {
            errdefer std.debug.print("{t}, {s}, by a {t}\n", .{ moved, hidden, change });
            var stage: Stage = .{};
            const sheet = try testing.allocator.print(".box {{ {s}; {s} transition: {s} 1s linear }} .page:hover {s}, .on{s}, .on {s} {{ display: none }} .page:hover .box, .off {{ {s} }} .go .box {{ {s} }}", .{
                moved.at(0), moved.reads(), moved.name(), hidden, hidden, hidden, moved.at(100), moved.at(50),
            });
            defer testing.allocator.free(sheet);
            try stage.open(sheet);
            defer stage.window.deinit();
            try stage.hide(change, true);
            try testing.expect(!stage.isMoving());
            stage.state.goes = true;
            try stage.run();
            try testing.expect(!stage.isMoving());
            stage.state.goes = false;
            try stage.run();
            try testing.expect(!stage.isMoving());
            try stepTo(&stage.window, 100);
            try stage.hide(change, false);
            try stage.expect(moved, 0);
            try testing.expect(!stage.isMoving());
        };
    }
}

test "an element that has a box again starts from its starting style, there and in the views inside it" {
    for (std.enums.values(Moved)) |moved| {
        for (hiding) |hides| for (std.enums.values(Change)) |change| {
            errdefer std.debug.print("{t}, {s}, by a {t}\n", .{ moved, hides, change });
            var stage: Stage = .{};
            const sheet = try testing.allocator.print(".box {{ {s}; {s} transition: {s} 1s linear }} @starting-style {{ .box {{ {s} }} }} {s}", .{ moved.at(100), moved.reads(), moved.name(), moved.at(0), hides });
            defer testing.allocator.free(sheet);
            try stage.open(sheet);
            defer stage.window.deinit();
            try stepTo(&stage.window, 500);
            try stage.expect(moved, 0.5);
            try stage.hide(change, true);
            try testing.expect(!stage.isMoving());
            try stepTo(&stage.window, 1200);
            try stage.hide(change, false);
            try stage.expect(moved, 0);
            try stepTo(&stage.window, 1700);
            try stage.expect(moved, 0.5);
            try stepTo(&stage.window, 2300);
            try stage.expect(moved, 1);
            // A frame that hides nothing starts nothing.
            try stage.run();
            try testing.expect(!stage.isMoving());
        };
    }
}

test "an element that has a box again starts from the starting style that its container gives it once that is measured" {
    for (std.enums.values(Moved)) |moved| for (std.enums.values(Change)) |change| {
        errdefer std.debug.print("{t}, by a {t}\n", .{ moved, change });
        var stage: Stage = .{};
        const sheet = try testing.allocator.print(".card {{ container-type: size }} .box {{ {s}; {s} transition: {s} 1s linear }} " ++
            "@container (min-width: 10px) {{ @starting-style {{ .box {{ {s} }} }} }} .page:hover .card, .on {{ display: none }}", .{ moved.at(100), moved.reads(), moved.name(), moved.at(0) });
        defer testing.allocator.free(sheet);
        try stage.open(sheet);
        defer stage.window.deinit();
        try stepTo(&stage.window, 500);
        try stage.expect(moved, 0.5);
        try stage.hide(change, true);
        try stepTo(&stage.window, 1200);
        try stage.hide(change, false);
        try stage.expect(moved, 0);
        try stepTo(&stage.window, 1700);
        try stage.expect(moved, 0.5);
    };
}

test "what a transition of display still shows moves until it has no box" {
    for (std.enums.values(Moved)) |moved| {
        for (hiding) |hides| {
            errdefer std.debug.print("{t}, {s}\n", .{ moved, hides });
            var stage: Stage = .{};
            const sheet = try testing.allocator.print("@keyframes k {{ from {{ {s} }} to {{ {s} }} }} .box {{ {s} animation: k 1s linear both }} .card, .box {{ transition: display .4s allow-discrete }} {s}", .{ moved.at(0), moved.at(100), moved.reads(), hides });
            defer testing.allocator.free(sheet);
            try stage.open(sheet);
            defer stage.window.deinit();
            try stepTo(&stage.window, 200);
            try stage.hide(.state, true);
            try stepTo(&stage.window, 500);
            try stage.expect(moved, 0.5);
            try stepTo(&stage.window, 700);
            try stepTo(&stage.window, 701);
            try testing.expect(!stage.isMoving());
            try stage.hide(.state, false);
            try stage.expect(moved, 0);
            try stepTo(&stage.window, 1201);
            try stage.expect(moved, 0.5);
        }
    }
}

test "a transition of display that comes with none shows the element until its end" {
    for (std.enums.values(Change)) |change| for ([_]bool{ false, true }) |runs_again| {
        errdefer std.debug.print("by a {t}, {}\n", .{ change, runs_again });
        var stage: Stage = .{};
        try stage.open(".page:hover .box, .off { display: none; transition: display 1s linear allow-discrete }");
        defer stage.window.deinit();
        try stage.hide(change, true);
        if (runs_again) try stage.run();
        for ([_]i96{ 0, 900, 1001 }) |ms| {
            try stepTo(&stage.window, ms);
            for (stage.window.core.views.items(.tape)) |*tape| {
                const text: u32 = @intCast(std.mem.findScalar(Tape.Kind, tape.nodes.items(.kind), .text).?);
                try testing.expectEqual(ms > 1000, animation.isHidden(tape, text));
            }
        }
        try testing.expect(!stage.isMoving());
    };
}

test "a sheet that hides what another moved ends it, and none keeps a view hidden" {
    const moves = "@keyframes k { from { opacity: 0; order: 0 } to { opacity: 1; order: 100 } } .box { animation: k 1s linear both } ";
    var stage: Stage = .{};
    try stage.open(moves);
    defer stage.window.deinit();
    try stepTo(&stage.window, 500);
    try stage.window.setSheet(Stage.rules ++ moves ++ ".card { display: none }", null);
    try stage.window.frame();
    try testing.expect(!stage.isMoving());
    try testing.expectEqual(2, stage.styles().boxless.views);
    try stage.window.setSheet(Stage.rules ++ moves ++ ".card { display: block }", null);
    try stage.window.frame();
    try testing.expectEqual(0, stage.styles().boxless.views);
    try stage.expect(.order, 0);
    try stage.expect(.opacity, 0);
    try stepTo(&stage.window, 1000);
    try stage.expect(.order, 0.5);
    try stage.expect(.opacity, 0.5);
    try stage.window.setSheet(Stage.rules ++ moves ++ ".card { display: none }", null);
    try stage.window.frame();
    try stage.window.setSheet(null, null);
    for (stage.window.core.views.items(.tape)) |*tape| try testing.expect(!tape.lasting.is_boxless);
}

test "a view that goes while it makes no box, or comes where there is none, is counted once" {
    var stage: Stage = .{ .state = .{ .hides = true, .has_views = false } };
    try stage.open("@keyframes k { from { opacity: 0 } } .box { animation: k 1s linear infinite } .on { display: none }");
    defer stage.window.deinit();
    const kept = &stage.styles().boxless;
    try testing.expectEqual(0, kept.views);
    for (0..2) |_| {
        stage.state.has_views = true;
        try stage.run();
        try testing.expectEqual(2, kept.views);
        try testing.expect(!stage.isMoving());
        stage.state.has_views = false;
        try stage.run();
        try testing.expectEqual(0, kept.views);
    }
    // Nothing that the cascade moves asks for the elements.
    try testing.expectEqual(0, kept.elements.capacity());
    stage.state = .{};
    try stage.run();
    try stepTo(&stage.window, 500);
    try stage.expect(.opacity, 0.5);
}

test "an animation that a body declares ends in a view inside an element that a sheet hides" {
    const forever: style.Animation = .{
        .keyframes = &.{ .frames = &.{ .{ .offset = 0, .opacity = 0 }, .{ .offset = 1, .opacity = 1 } } },
        .duration = .fromSeconds(1),
        .easing = .linear,
        .iterations = std.math.inf(f32),
    };
    var stage: Stage = .{ .state = .{ .runs = &forever } };
    try stage.open(".page:hover .card { display: none }");
    defer stage.window.deinit();
    try stepTo(&stage.window, 300);
    try stage.hide(.state, true);
    try testing.expect(!stage.isMoving());
    try stepTo(&stage.window, 900);
    try stage.hide(.state, false);
    try stage.expect(.opacity, 0);
    try stepTo(&stage.window, 1400);
    try stage.expect(.opacity, 0.5);
}
