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

/// What surrounds the letter of a `Line` in each state.
const surrounds = [_][]const u8{
    "",
    "clip-path: inset(1px)",
    "clip-path: inset(4px 1px)",
    "clip-path: circle(2px)",
    "mask-image: linear-gradient(black, rgb(0 0 0 / 0.5))",
    "mask-image: linear-gradient(black, black); mask-size: 100% 50%; mask-repeat: no-repeat",
    "opacity: 0.5",
    "opacity: 0.5; clip-path: inset(1px)",
    "filter: blur(1px)",
    "filter: grayscale(1)",
    "mix-blend-mode: multiply",
    "overflow: hidden; border-radius: 3px",
    "overflow: hidden",
};

/// A line whose middle letter reaches past the box of its element. What gives the
/// element a stacking context has the letter paint after those that follow it.
const Line = struct {
    pub const Props = struct { state: *const usize, after: []const u8 };

    pub fn render(_: *Line, ui: *Ui, props: Props) !void {
        const line = ui.openParagraph(.{ .width = .fill, .height = .fill, .classes = classesOf(&.{"line"}) }, .{});
        defer ui.closeParagraph(line);
        ui.write("a", .{});
        const part = ui.open(.{ .classes = switch (props.state.*) {
            inline 0...surrounds.len - 1 => |state| classesOf(&.{ "part", std.fmt.comptimePrint("in{d}", .{state}) }),
            else => unreachable,
        } });
        ui.write("c", .{});
        ui.close(part);
        ui.write(props.after, .{});
    }

    const sheet = written: {
        var rules: []const u8 = ".line { background: white; padding: 6px; font-size: 20px; line-height: 20px } .part { color: #c00000; letter-spacing: -6px; margin-right: 20px }\n";
        for (surrounds, 0..) |surround, state| rules = rules ++ std.fmt.comptimePrint(".in{d} {{ {s} }}\n", .{ state, surround });
        break :written rules;
    };

    fn open(props: Props, display: []const u8) !Window {
        const rules = try std.mem.concat(testing.allocator, u8, &.{ sheet, ".part { display: ", display, " }" });
        defer testing.allocator.free(rules);
        var window: Window = try .init(testing.allocator, testing.io, Line, props, .{ .size = .{ .w = 100, .h = 32 }, .sheet = rules });
        errdefer window.deinit();
        try window.frame();
        return window;
    }
};

test "a letter past its box shows as in a new window, whatever comes, goes or changes around it" {
    // Which record stands where a mark does depends on how many letters follow.
    for ([_][]const u8{ "e", "eg", "egh", "eghi" }) |after| for ([_][]const u8{ "inline", "inline-block" }) |display| {
        var pictures: [surrounds.len][]u8 = undefined;
        var drawn: usize = 0;
        defer for (pictures[0..drawn]) |picture| testing.allocator.free(picture);
        while (drawn < pictures.len) : (drawn += 1) {
            var renewed = try Line.open(.{ .state = &drawn, .after = after }, display);
            defer renewed.deinit();
            pictures[drawn] = try testing.allocator.dupe(u8, renewed.renderer.pixels());
        }
        var state: usize = 0;
        var window = try Line.open(.{ .state = &state, .after = after }, display);
        defer window.deinit();
        for (0..surrounds.len) |from| for (0..surrounds.len) |to| for ([_]usize{ from, to }) |next| {
            errdefer std.debug.print("{s} before {s}: from \"{s}\" to \"{s}\"\n", .{ display, after, surrounds[state], surrounds[next] });
            const was = state;
            errdefer state = was;
            state = next;
            window.invalidate();
            try window.frame();
            try testing.expectEqualSlices(u8, pictures[next], window.renderer.pixels());
        };
    };
}

/// Three boxes in a list that a class changes.
const Boxes = struct {
    pub const Props = struct { is_changed: *const bool };

    pub fn render(_: *Boxes, ui: *Ui, props: Props) !void {
        const list = ui.open(.{ .width = .fill, .height = .fill, .classes = if (props.is_changed.*) classesOf(&.{ "list", "changed" }) else classesOf(&.{"list"}) });
        defer ui.close(list);
        inline for (.{ "first", "second", "third" }) |name| ui.close(ui.open(.{ .classes = classesOf(&.{ "box", name }) }));
    }
};

test "a box that loses its clip path shows whole, though its record stands where it did" {
    // The shadow and the background of the second box are the third record and the
    // fourth in both: after the mark of its own group, and then after the first box.
    const sheet =
        \\.list { position: relative; z-index: 0; background: white; padding: 4px; gap: 8px }
        \\.box { width: 20px; height: 12px; background: teal }
        \\.second { position: relative; z-index: -1; box-shadow: 0 0 0 3px red; clip-path: inset(3px) }
        \\.changed .first { position: relative; z-index: -1 }
        \\.changed .second { clip-path: none }
        \\.changed .third { clip-path: inset(3px) }
    ;
    var is_changed = false;
    var window: Window = try .init(testing.allocator, testing.io, Boxes, .{ .is_changed = &is_changed }, .{ .size = .{ .w = 60, .h = 70 }, .sheet = sheet });
    defer window.deinit();
    try window.frame();
    for ([_]bool{ true, false }) |change| {
        is_changed = change;
        const was = window.core.scene.segments.items[0].records.items.len;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(was, window.core.scene.segments.items[0].records.items.len);
        var renewed: Window = try .init(testing.allocator, testing.io, Boxes, .{ .is_changed = &is_changed }, .{ .size = .{ .w = 60, .h = 70 }, .sheet = sheet });
        defer renewed.deinit();
        try renewed.frame();
        try testing.expectEqualSlices(u8, renewed.renderer.pixels(), window.renderer.pixels());
    }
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

/// A view of a list that scrolls, each of whose rows is a view, in an element that a
/// sheet gives an effect.
const Listed = struct {
    pub const Props = struct { len: *const u32 };

    pub fn render(_: *Listed, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0xffffff) });
        defer ui.close(page);
        const around = ui.open(.{ .width = .fill, .height = .fill, .min_height = .zero, .classes = classesOf(&.{"around"}) });
        defer ui.close(around);
        _ = ui.mount(List, .{ .len = props.len.* }, .{ .width = .fill, .height = .fill, .min_height = .zero });
    }

    const List = struct {
        pub const Props = struct { len: u32 };

        pub fn render(_: *List, ui: *Ui, props: List.Props) !void {
            const list = ui.open(.{ .width = .fill, .height = .fill, .classes = classesOf(&.{"list"}) });
            defer ui.close(list);
            for (0..props.len) |i| _ = ui.mount(Row, .{}, .{ .id = .index(i), .width = .fill, .height = .{ .fixed = 10 } });
        }
    };

    const Row = struct {
        pub const Props = struct {};

        pub fn render(_: *Row, ui: *Ui, _: Row.Props) !void {
            ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x336699), .classes = classesOf(&.{"row"}) }));
        }
    };
};

test "a row that comes out of sight in a list inside an effect damages nothing" {
    for ([_][]const u8{ "opacity: 0.5", "backdrop-filter: blur(4px)" }) |effect| for ([_][]const u8{ "", "transform: translateX(0)", "position: relative; z-index: 1" }) |row| {
        errdefer std.debug.print("{s} around {s}\n", .{ effect, row });
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ ".around { ", effect, " } .list { overflow: hidden } .row { ", row, " }" });
        defer testing.allocator.free(sheet);
        var len: u32 = 20;
        var window: Kept = try .init(testing.allocator, testing.io, Listed, .{ .len = &len }, .{ .size = .{ .w = 100, .h = 100 }, .has_damage = true, .sheet = sheet });
        defer window.deinit();
        try window.frame();
        for ([_]u32{ 30, 15 }) |next| {
            len = next;
            window.core.scene.damage.clear();
            window.invalidate();
            try window.frame();
            try testing.expectEqualSlices(PixelRect, &.{}, window.core.scene.damage.rects());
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

/// A bar over a box, and over a view that something may cut, which stand lower
/// by `down`.
const Lowered = struct {
    pub const Props = struct { down: *const f32 };

    const bar: PixelRect = .{ .w = 60, .h = 10 };

    pub fn render(_: *Lowered, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        ui.close(ui.open(.{ .width = .{ .fixed = bar.w }, .height = .{ .fixed = bar.h }, .background = .rgb(0x0000ff) }));
        ui.close(ui.open(.{ .height = .{ .fixed = 15 + props.down.* } }));
        ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 8 }, .background = .rgb(0xff0000), .classes = classesOf(&.{"box"}) }));
        const cut = ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 8 }, .classes = classesOf(&.{"cut"}) });
        defer ui.close(cut);
        _ = ui.mount(Held, .{}, .{ .width = .fill, .height = .fill });
    }

    const Held = struct {
        pub const Props = struct {};

        pub fn render(_: *Held, ui: *Ui, _: Held.Props) !void {
            ui.close(ui.open(.{ .width = .{ .fixed = 30 }, .height = .fill, .background = .rgb(0x00ff00) }));
        }
    };
};

test "a view that has as many records and covers another part of the window damages what moved in it" {
    for ([_][]const u8{
        ".cut { display: none }",
        "",
        ".cut { overflow: hidden }",
        ".box { display: none } .cut { overflow: hidden }",
        ".box { box-shadow: 0 0 2px black } .cut { overflow: auto }",
    }) |sheet| {
        errdefer std.debug.print("{s}\n", .{sheet});
        var down: f32 = 0;
        var window: Kept = try .init(testing.allocator, testing.io, Lowered, .{ .down = &down }, .{ .size = .{ .w = 80, .h = 60 }, .has_damage = true, .sheet = sheet });
        defer window.deinit();
        try window.frame();
        var drawn: Window = try .init(testing.allocator, testing.io, Lowered, .{ .down = &down }, .{ .size = .{ .w = 80, .h = 60 }, .sheet = sheet });
        defer drawn.deinit();
        try drawn.frame();
        for ([_]f32{ 1, 0, 5, 4 }) |next| {
            down = next;
            window.core.scene.damage.clear();
            window.invalidate();
            try window.frame();
            try testing.expect(!window.core.scene.damage.isEmpty());
            for (window.core.scene.damage.rects()) |rect| try testing.expect(rect.y > Lowered.bar.h);
            drawn.invalidate();
            try drawn.frame();
            var renewed: Window = try .init(testing.allocator, testing.io, Lowered, .{ .down = &down }, .{ .size = .{ .w = 80, .h = 60 }, .sheet = sheet });
            defer renewed.deinit();
            try renewed.frame();
            try testing.expectEqualSlices(u8, renewed.renderer.pixels(), drawn.renderer.pixels());
        }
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

/// A button far below a box, and, while `is_open`, a clip under it whose rows
/// draw after it. It has another color then.
const Button = struct {
    pub const Props = struct { is_open: *const bool };

    const seen: PixelRect = .{ .y = 40, .w = 20, .h = 25 };

    pub fn render(_: *Button, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 10 }, .background = .rgb(0xff0000) }));
        ui.close(ui.open(.{ .height = .{ .fixed = 30 } }));
        ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 }, .background = .rgb(if (props.is_open.*) 0x0000ff else 0x000080) }));
        if (!props.is_open.*) return;
        const clip = ui.open(.{ .classes = classesOf(&.{"clip"}) });
        defer ui.close(clip);
        for (0..3) |i| ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 5 }, .background = .rgb(@intCast(i)) }));
    }
};

test "a clip that comes or goes as the box before it changes damages both alone" {
    var is_open = true;
    var window: Kept = try .init(testing.allocator, testing.io, Button, .{ .is_open = &is_open }, .{ .size = .{ .w = 100, .h = 80 }, .has_damage = true, .sheet = ".clip { overflow: hidden }" });
    defer window.deinit();
    try window.frame();
    for (0..4) |_| {
        is_open = !is_open;
        window.core.scene.damage.clear();
        window.invalidate();
        try window.frame();
        errdefer std.debug.print("{any}: {any}\n", .{ is_open, window.core.scene.damage.rects() });
        try testing.expect(window.core.scene.damage.holds(Button.seen));
        for (window.core.scene.damage.rects()) |rect| try testing.expect(Button.seen.contains(rect));
    }
}

/// Two views that lie over each other, each in a view whose slot around it is lifted
/// by a class.
const Lifting = struct {
    pub const Props = struct { lifted: *const u2 };

    pub fn render(_: *Lifting, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .direction = .column, .classes = &.{.named("root")} });
        defer ui.close(root);
        for (0..2) |index| _ = ui.mount(Middle, .{ .index = index, .is_lifted = props.lifted.* & (@as(u2, 1) << @intCast(index)) != 0 }, .{ .id = .index(index) });
    }

    const Middle = struct {
        pub const Props = struct { index: usize, is_lifted: bool };

        pub fn render(_: *Middle, ui: *Ui, props: Middle.Props) !void {
            const root = ui.open(.{ .direction = .column });
            defer ui.close(root);
            _ = ui.mount(Inner, .{ .index = props.index }, .{ .classes = if (props.is_lifted) &.{.named("lifted")} else &.{} });
        }
    };

    const Inner = struct {
        pub const Props = struct { index: usize };

        pub fn render(_: *Inner, ui: *Ui, props: Inner.Props) !void {
            ui.close(ui.open(.{ .classes = &.{if (props.index == 0) .named("a") else .named("b")} }));
        }
    };
};

test "a view that is positioned in another view and stops being so goes back under what comes after it" {
    const sheet = ".root { background: white } .a, .b { width: 30px; height: 20px; background: red } .b { background: blue; margin-top: -10px } .lifted { position: relative; z-index: 1 }";
    var lifted: u2 = 0;
    var window: Window = try .init(testing.allocator, testing.io, Lifting, .{ .lifted = &lifted }, .{ .size = .{ .w = 60, .h = 50 }, .sheet = sheet });
    defer window.deinit();
    try window.frame();
    for ([_]u2{ 1, 0, 2, 0, 3, 1, 2, 0 }) |next| {
        lifted = next;
        window.invalidate();
        try window.frame();
        var fresh: Window = try .init(testing.allocator, testing.io, Lifting, .{ .lifted = &lifted }, .{ .size = .{ .w = 60, .h = 50 }, .sheet = sheet });
        defer fresh.deinit();
        try fresh.frame();
        errdefer std.log.err("lifted {b}", .{next});
        try testing.expectEqualSlices(u8, fresh.renderer.pixels(), window.renderer.pixels());
    }
}
