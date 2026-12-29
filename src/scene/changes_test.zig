//! Tests that a paint damages every pixel that it changed, by the picture of a
//! renderer that draws only the damage, and no more than the elements that
//! came, went or changed.

const std = @import("std");
const testing = std.testing;
const classesOf = @import("../css/cascade/examples.zig").classes;
const PixelRect = @import("../scene.zig").PixelRect;
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");

const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("../software/root.zig").Renderer;
    pub const Text = @import("../testing/Text.zig");
};
const Window = @import("../Window.zig").Window(Software);
/// Keeps the damage of a frame, which `Window` draws and clears.
const Kept = @import("../testing.zig").Window;

/// What an element of a `Board` is.
const Kind = enum {
    plain,
    /// Two boxes in a round clip.
    rounded,
    /// A tall box in a scroll container.
    scrolled,
    /// A view, in the flow or out of it, and one whose box its slot hands on.
    mounted,
    placed_view,
    lifted_view,
    /// A view in a round clip.
    cut_view,
    raised,
    lowered,
    shadowed,
    text,
    turned,
    faded,
    faded_view,
    blurred,
    glass,

    const len = @typeInfo(Kind).@"enum".field_names.len;

    /// Whether it draws in an effect group, whose records say how many groups come
    /// before it.
    fn isGroup(kind: Kind) bool {
        return switch (kind) {
            .faded, .faded_view, .blurred, .glass => true,
            else => false,
        };
    }

    /// The part of the window that holds it, and nothing else, where a sheet sets
    /// the elements `apart`.
    fn cellOf(kind: Kind) PixelRect {
        const at: u16 = @backingInt(kind);
        return .{ .x = (at % across) * cell, .y = (at / across) * cell, .w = cell, .h = cell };
    }
};

const State = enum { gone, plain, changed };

/// A row of elements in one view, each in the state that the frames give.
const Board = struct {
    pub const Props = struct { states: *const [Kind.len]State };

    pub fn render(_: *Board, ui: *Ui, props: Props) !void {
        const board = ui.open(.{ .width = .fill, .height = .fill, .classes = classesOf(&.{"board"}) });
        defer ui.close(board);
        inline for (comptime std.enums.values(Kind)) |kind| {
            const state = props.states[@backingInt(kind)];
            if (state != .gone) item(ui, kind, if (state == .changed) classesOf(&.{ "item", @tagName(kind), "changed" }) else classesOf(&.{ "item", @tagName(kind) }), state == .changed);
        }
    }

    fn item(ui: *Ui, comptime kind: Kind, classes: []const Tape.Class, is_changed: bool) void {
        const id: Tape.Id = .index(@backingInt(kind));
        switch (kind) {
            .mounted, .placed_view, .faded_view, .lifted_view => {
                _ = ui.mount(Inner, .{ .is_changed = is_changed, .is_lifted = kind == .lifted_view }, .{ .id = id, .classes = classes });
            },
            .rounded, .scrolled, .cut_view, .faded => {
                const box = ui.open(.{ .id = id, .classes = classes });
                defer ui.close(box);
                if (kind == .cut_view) {
                    _ = ui.mount(Inner, .{ .is_changed = is_changed, .is_lifted = false }, .{ .classes = classesOf(&.{"inside"}) });
                } else {
                    ui.close(ui.open(.{ .classes = classesOf(&.{"inside"}) }));
                    ui.close(ui.open(.{ .classes = classesOf(&.{ "inside", "second" }) }));
                }
            },
            .text => {
                const line = ui.openParagraph(.{ .id = id, .classes = classes }, .{});
                defer ui.closeParagraph(line);
                ui.write(if (is_changed) "abcd" else "ab", .{});
            },
            else => ui.close(ui.open(.{ .id = id, .classes = classes })),
        }
    }

    const Inner = struct {
        pub const Props = struct { is_changed: bool, is_lifted: bool };

        pub fn render(_: *Inner, ui: *Ui, props: Inner.Props) !void {
            const box = ui.open(.{ .classes = if (props.is_changed) classesOf(&.{ "inside", "changed" }) else classesOf(&.{"inside"}) });
            defer ui.close(box);
            if (props.is_lifted) ui.close(ui.open(.{ .classes = classesOf(&.{ "inside", "hung" }) }));
        }
    };
};

const looks =
    \\.board { position: relative; background: white }
    \\.item { width: 24px; height: 14px; background: rgba(0, 0, 200, 0.4) }
    \\.changed { background: rgba(200, 0, 0, 0.5) }
    \\.inside { width: 20px; height: 9px; background: rgba(0, 120, 0, 0.5) }
    \\.second { margin-top: -4px; margin-left: 6px; height: 12px }
    \\.rounded, .cut_view { overflow: hidden; border-radius: 6px }
    \\.rounded.changed { border-radius: 2px }
    \\.scrolled { overflow: auto }
    \\.scrolled .inside { height: 40px; flex-shrink: 0 }
    \\.hung { position: absolute; left: 8px; top: 4px; z-index: 1; width: 12px }
    \\.raised, .placed_view { position: relative; z-index: 1 }
    \\.raised.changed { z-index: 3 }
    \\.lowered { position: relative; z-index: -1 }
    \\.shadowed { box-shadow: 1px 1px 2px black }
    \\.text { font-size: 8px; line-height: 14px }
    \\.turned { transform: rotate(3deg) }
    \\.turned.changed { transform: translateX(2px) }
    \\.faded, .faded_view { opacity: 0.6 }
    \\.faded.changed, .faded_view.changed { opacity: 0.3 }
    \\.blurred { filter: blur(1px) }
    \\.blurred.changed { filter: blur(1px) brightness(0.5) }
    \\.glass { position: relative; background: none; backdrop-filter: invert(1) }
    \\.glass.changed { background: none; backdrop-filter: invert(0.7) }
    \\
;

/// Rows of elements that move those after them, with little between them.
const flowing = ".board { display: flex; flex-wrap: wrap; align-content: flex-start; gap: 1px } .item { flex-shrink: 0 } .glass { margin-left: -8px }\n";

const cell = 40;
const across = 4;

/// Each element in a cell of its own, far from the others.
const apart = sheet: {
    var written: []const u8 = ".item { position: absolute !important }\n";
    for (std.enums.values(Kind), 0..) |kind, at| written = written ++ std.fmt.comptimePrint(".{t} {{ left: {d}px; top: {d}px }}\n", .{ kind, (at % across) * cell + 8, (at / across) * cell + 13 });
    break :sheet written;
};

/// Each element over most of the others.
const piled = sheet: {
    var written: []const u8 = ".item { position: absolute !important }\n";
    for (std.enums.values(Kind), 0..) |kind, at| written = written ++ std.fmt.comptimePrint(".{t} {{ left: {d}px; top: {d}px }}\n", .{ kind, (at * 7) % 40, (at * 5) % 23 });
    break :sheet written;
};

/// What cuts all of the elements: nothing, a round clip, whose record they follow,
/// or a scroll container.
const cuts: []const []const u8 = &.{
    "",
    ".board { overflow: hidden; border-radius: 6px }\n",
    ".board { overflow: auto }\n",
};

fn open(states: *const [Kind.len]State, sheet: []const u8) !Window {
    var window: Window = try .init(testing.allocator, testing.io, Board, .{ .states = states }, .{ .size = .{ .w = across * cell, .h = across * cell }, .sheet = sheet });
    errdefer window.deinit();
    try window.frame();
    return window;
}

test "a paint that lets elements come, go and change shows the picture of a new window" {
    inline for (.{ flowing, apart, piled, flowing ++ cuts[1], piled ++ cuts[1], piled ++ cuts[2] }, 0..) |places, seed| {
        var prng: std.Random.DefaultPrng = .init(seed);
        const random = prng.random();
        var states: [Kind.len]State = undefined;
        for (&states) |*state| state.* = random.enumValue(State);
        var window = try open(&states, looks ++ places);
        defer window.deinit();
        for (0..30) |turn| {
            const before = states;
            for (0..random.intRangeAtMost(usize, 1, 3)) |_| states[random.uintLessThan(usize, states.len)] = random.enumValue(State);
            errdefer std.debug.print("page {d}, turn {d}\nfrom {any}\nto   {any}\n", .{ seed, turn, before, states });
            window.invalidate();
            try window.frame();
            var renewed = try open(&states, looks ++ places);
            defer renewed.deinit();
            try testing.expectEqualSlices(u8, renewed.renderer.pixels(), window.renderer.pixels());
        }
    }
}

/// Whether an element that `kind` comes, goes or changes among has `rect`.
fn isExpected(kind: Kind, rect: PixelRect) bool {
    if (kind.cellOf().contains(rect)) return true;
    return for (std.enums.values(Kind)) |other| {
        if (kind.isGroup() and other.isGroup() and other.cellOf().contains(rect)) break true;
    } else false;
}

test "an element that comes, goes or changes among others damages itself alone, or the groups after it" {
    inline for (cuts) |cut| for (std.enums.values(Kind)) |kind| {
        errdefer std.debug.print("{s}", .{cut});
        var states: [Kind.len]State = @splat(.plain);
        // A paint of a view that holds a plane damages all that the plane shows.
        states[@backingInt(Kind.turned)] = .gone;
        states[@backingInt(kind)] = .plain;
        var window: Kept = try .init(testing.allocator, testing.io, Board, .{ .states = &states }, .{ .has_damage = true, .size = .{ .w = across * cell, .h = across * cell }, .sheet = looks ++ apart ++ cut });
        defer window.deinit();
        try window.frame();
        for ([_]State{ .plain, .gone, .plain, .changed, .gone, .changed, .plain }) |state| {
            const was = states[@backingInt(kind)];
            states[@backingInt(kind)] = state;
            errdefer std.debug.print("{t} from {t} to {t}: {any}\n", .{ kind, was, state, window.core.scene.damage.rects() });
            window.core.scene.damage.clear();
            window.invalidate();
            try window.frame();
            // A renderer compares the looks of the groups itself.
            const is_seen = was != state and (kind != .glass or was == .gone or state == .gone);
            if (kind != .turned) try testing.expectEqual(is_seen, !window.core.scene.damage.isEmpty());
            for (window.core.scene.damage.rects()) |rect| try testing.expect(isExpected(kind, rect));
        }
    };
}

/// Boxes that a view hands on through what its sheet cuts, whose body runs with
/// a new turn.
const Panes = struct {
    pub const Props = struct { turn: *const u32, shown: *const [2]bool };

    const Given = struct { turn: u32, shown: [2]bool };

    pub fn render(_: *Panes, ui: *Ui, props: Props) !void {
        _ = ui.mount(Pane, .{ .turn = props.turn.*, .shown = props.shown.* }, .{ .width = .fill, .height = .fill });
    }

    const Pane = struct {
        pub const Props = Given;

        pub fn render(_: *Pane, ui: *Ui, props: Given) !void {
            const cut = ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0xffffff), .classes = classesOf(&.{"cut"}) });
            defer ui.close(cut);
            _ = ui.mount(Frame, props, .{ .width = .fill, .height = .fill });
        }
    };

    const Frame = struct {
        pub const Props = Given;

        pub fn render(_: *Frame, ui: *Ui, props: Given) !void {
            const frame = ui.open(.{ .position = .relative, .width = .fill, .height = .fill });
            defer ui.close(frame);
            for (props.shown, 0..) |is_shown, i| {
                if (!is_shown) continue;
                ui.close(ui.open(.{ .id = .index(i), .position = .absolute, .inset = &.{ .left = .{ .fixed = if (i == 0) 10 else 60 }, .top = .{ .fixed = 5 } }, .width = .{ .fixed = 30 }, .height = .{ .fixed = 20 }, .background = .rgba(0x80808080), .classes = classesOf(&.{"glass"}) }));
            }
        }
    };
};

test "a box that a view hands on through a cut damages nothing while it stays, and itself alone when it comes or goes" {
    for ([_][]const u8{
        ".glass { opacity: 0.5 }",
        ".glass { backdrop-filter: blur(4px) }",
        ".cut { overflow: hidden; border-radius: 4px } .glass { opacity: 0.5 }",
        ".cut { overflow: hidden; border-radius: 4px } .glass { backdrop-filter: blur(4px) }",
    }) |sheet| for ([_][2]bool{ .{ true, false }, .{ true, true }, .{ false, true } }) |shown_first| {
        errdefer std.debug.print("{s} from {any}\n", .{ sheet, shown_first });
        var turn: u32 = 0;
        var shown = shown_first;
        var window: Kept = try .init(testing.allocator, testing.io, Panes, .{ .turn = &turn, .shown = &shown }, .{ .size = .{ .w = 100, .h = 50 }, .has_damage = true, .sheet = sheet });
        defer window.deinit();
        try window.frame();
        window.core.scene.damage.clear();
        turn += 1;
        window.invalidate();
        try window.frame();
        try testing.expectEqualSlices(PixelRect, &.{}, window.core.scene.damage.rects());
        for (0..2) |_| {
            // The first box comes or goes, and what it blurs and shows around it.
            shown[0] = !shown[0];
            turn += 1;
            window.core.scene.damage.clear();
            window.invalidate();
            try window.frame();
            try testing.expect(window.core.scene.damage.holds(.{ .x = 10, .y = 5, .w = 30, .h = 20 }));
            const first: PixelRect = .{ .w = 56, .h = 41 };
            const second: PixelRect = .{ .x = 60, .y = 5, .w = 30, .h = 20 };
            for (window.core.scene.damage.rects()) |rect| try testing.expect(first.contains(rect) or (shown[1] and second.contains(rect)));
        }
    };
}

/// Rows of one pixel each, one over the other.
const Rows = struct {
    pub const Props = struct { len: *const u16 };

    pub fn render(_: *Rows, ui: *Ui, props: Props) !void {
        const list = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(list);
        for (0..props.len.*) |i| ui.close(ui.open(.{ .id = .index(i), .width = .{ .fixed = 20 }, .height = .{ .fixed = 1 }, .background = .rgb(@intCast(i)) }));
    }
};

test "rows that come or go together damage the rectangle around them" {
    var len: u16 = 30;
    var window: Kept = try .init(testing.allocator, testing.io, Rows, .{ .len = &len }, .{ .size = .{ .w = 40, .h = 200 }, .has_damage = true });
    defer window.deinit();
    try window.frame();
    for ([_]u16{ 90, 40, 41, 10, 180, 0, 25 }) |next| {
        const was = len;
        len = next;
        window.core.scene.damage.clear();
        window.invalidate();
        try window.frame();
        try testing.expectEqualSlices(PixelRect, &.{.{ .y = @min(was, len), .w = 20, .h = @max(was, len) - @min(was, len) }}, window.core.scene.damage.rects());
    }
}

test "a scroll container that goes in the frame that scrolls it damages what it showed before" {
    var states: [Kind.len]State = @splat(.gone);
    states[@backingInt(Kind.scrolled)] = .plain;
    // The scroll puts the gap between the two boxes where the upper one showed.
    const sheet = looks ++ apart ++ ".scrolled { background: none !important; flex-direction: column } .second { margin-top: 4px }";
    var window = try open(&states, sheet);
    defer window.deinit();
    try window.dispatch(.{ .scroll = .{ .position = .{ .x = 2 * cell + 10, .y = 20 }, .delta = .{ .y = 34 } } });
    states[@backingInt(Kind.scrolled)] = .gone;
    window.invalidate();
    try window.frame();
    var renewed = try open(&states, sheet);
    defer renewed.deinit();
    try testing.expectEqualSlices(u8, renewed.renderer.pixels(), window.renderer.pixels());
}
