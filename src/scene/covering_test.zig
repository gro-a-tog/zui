//! Tests that an element with a transform goes over all that is in flow around
//! it, as the stacking context it is does (CSS 2.2 Appendix E,
//! css-transforms-1 §transform-rendering), and so does one with an effect, by the
//! picture of the same element with a position.

const std = @import("std");
const testing = std.testing;
const covering = @import("covering.zig");
const geometry = @import("../geometry.zig");
const Harness = @import("../testing.zig").Harness;
const PixelRect = @import("../scene.zig").PixelRect;
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");

const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("../software/Renderer.zig");
    pub const Text = @import("../testing/Text.zig");
};
const Window = @import("../Window.zig").Window(Software);
/// Keeps the damage of a frame, which `Window` draws and clears.
const Kept = @import("../testing.zig").Window;

fn named(comptime name: []const u8) []const Tape.Class {
    return comptime &.{.named(name)};
}

/// Three boxes 20 pixels square in a row that is 30 from the top left of the
/// window, of the classes `before`, `box` and `after`. Each holds an element of
/// the class `inner` and a text in one of the class `words`, which is a row or a
/// paragraph, or both in a view or in a view inside one. An element of the class
/// `foot` is under the row.
const Page = struct {
    pub const Props = struct { words: Words = .row };

    const Words = enum { row, paragraph, view, nested };

    pub fn render(_: *Page, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .direction = .column, .padding = .all(30), .classes = named("root") });
        defer ui.close(root);
        {
            const around = ui.open(.{ .classes = named("around") });
            defer ui.close(around);
            inline for (.{ "before", "box", "after" }) |name| {
                const box = ui.open(.{ .direction = .column, .classes = named(name) });
                defer ui.close(box);
                switch (props.words) {
                    .row, .paragraph => fill(ui, props.words),
                    .view, .nested => _ = ui.mount(Inside, .{ .is_nested = props.words == .nested }, .{ .classes = named("slot") }),
                }
            }
        }
        ui.close(ui.open(.{ .classes = named("foot") }));
    }

    fn fill(ui: *Ui, words: Words) void {
        ui.close(ui.open(.{ .classes = named("inner") }));
        const box: style.Box = .{ .classes = named("words") };
        const node = if (words == .paragraph) ui.openParagraph(box, .{}) else ui.open(box);
        defer if (words == .paragraph) ui.closeParagraph(node) else ui.close(node);
        ui.write("a wide text", .{});
    }

    const Inside = struct {
        pub const Props = struct { is_nested: bool };

        pub fn render(_: *Inside, ui: *Ui, props: Inside.Props) !void {
            const root = ui.open(.{ .direction = .column });
            defer ui.close(root);
            if (props.is_nested) _ = ui.mount(Inside, .{ .is_nested = false }, .{}) else fill(ui, .row);
        }
    };
};

const base =
    \\.root { background: white } .around { flex-direction: row } .before, .box, .after { width: 20px; height: 20px }
    \\.inner { width: 20px; height: 5px; background: yellow } .words { width: 20px; height: 5px; overflow: hidden; font-size: 8px; line-height: 8px; white-space: nowrap; color: transparent }
    \\.box { background: red } .after { background: blue }
    \\
;

fn open(sheet: []const u8) !Window {
    return openWith(.{}, sheet);
}

fn openWith(props: Page.Props, sheet: []const u8) !Window {
    var window: Window = try .init(testing.allocator, testing.io, Page, props, .{ .size = .{ .w = 120, .h = 80 }, .sheet = sheet });
    errdefer window.deinit();
    try window.frame();
    return window;
}

fn hasPicture(window: *const Window, comptime sheet: []const u8) !bool {
    return hasPictureOf(window, .{}, sheet);
}

fn hasPictureOf(window: *const Window, props: Page.Props, sheet: []const u8) !bool {
    var other = try openWith(props, sheet);
    defer other.deinit();
    return std.mem.eql(u8, other.renderer.pixels(), window.renderer.pixels());
}

/// Sheets by which the element of class X draws past its box, into the ones
/// beside it.
const reaching = [_][]const u8{
    ".X { box-shadow: 0 0 0 6px green }",
    ".X { box-shadow: 0 0 12px black }",
    ".X { box-shadow: 0 0 0 1px yellow, 0 0 0 6px green }",
    ".X { outline: 6px solid green }",
    ".X { margin: 0 -6px }",
    ".X .inner { box-shadow: 0 0 0 6px green }",
    ".X .inner { width: 32px; margin-left: -6px; background: green }",
    ".X .words { overflow: visible; color: black; margin-left: -8px }",
    ".X .words { overflow: visible; font-size: 3px; line-height: 5px; color: black; text-shadow: -9px 0 2px green, 9px 0 2px green }",
    // A word longer than its line, and a line longer than its box.
    ".X .words { overflow: visible; font-size: 16px; line-height: 5px; color: black; white-space: normal; direction: DIRECTION }",
    ".X .words { overflow: visible; color: black; direction: DIRECTION }",
};

fn of(comptime sheet: []const u8, comptime name: []const u8) []const u8 {
    comptime {
        var result: []const u8 = sheet;
        while (std.mem.findScalar(u8, result, 'X')) |at| result = result[0..at] ++ name ++ result[at + 1 ..];
        // Toward the one of the box and what is after it that is not `name`.
        if (std.mem.find(u8, result, "DIRECTION")) |at| result = result[0..at] ++ (if (std.mem.endsWith(u8, name, "box")) "ltr" else "rtl") ++ result[at + "DIRECTION".len ..];
        return base ++ result;
    }
}

test "an element with a transform at rest goes over what a later one draws past its box" {
    @setEvalBranchQuota(100_000);
    inline for (reaching) |sheet| {
        const page = comptime of(sheet, "after");
        errdefer std.log.err("{s}", .{page});
        inline for (.{ "perspective(180px) translateZ(0)", "translateX(0)", "rotate(0deg)" }) |list| {
            var window = try open(page ++ ".box { transform: " ++ list ++ " }");
            defer window.deinit();
            try testing.expect(try hasPicture(&window, page ++ ".box { position: relative; z-index: 0 }"));
            try testing.expect(!try hasPicture(&window, page));
        }
        var turned = try open(page ++ ".box { rotate: 0deg }");
        defer turned.deinit();
        try testing.expect(try hasPicture(&turned, page ++ ".box { position: relative; z-index: 0 }"));
    }
}

test "an element that something else makes a stacking context goes over what a later one draws past its box" {
    @setEvalBranchQuota(100_000);
    inline for (reaching) |sheet| {
        const page = comptime of(sheet, "after");
        inline for (.{ "will-change: transform", "will-change: opacity", "perspective: 100px", "contain: layout", "view-transition-name: card" }) |declared| {
            errdefer std.log.err("{s} {s}", .{ page, declared });
            var window = try open(page ++ ".box { " ++ declared ++ " }");
            defer window.deinit();
            try testing.expect(try hasPicture(&window, page ++ ".box { position: relative; z-index: 0 }"));
        }
    }
}

/// What makes an element a stacking context, each by another walk of paint.
const makers = [_][]const u8{ "transform: translateX(0)", "will-change: transform", "opacity: 0.6", "filter: brightness(0.5)" };

test "an element goes over what the lines of a paragraph or the view in a later box draw past that, and so do its own" {
    @setEvalBranchQuota(1_000_000);
    inline for (reaching) |sheet| inline for (.{ "after", "box" }) |name| {
        const page = comptime of(sheet, name);
        inline for (makers) |declared| for ([_]Page.Props{ .{ .words = .paragraph }, .{ .words = .view }, .{ .words = .nested } }) |props| {
            errdefer std.log.err("{t} {s}.box {{ {s} }}", .{ props.words, page, declared });
            var window = try openWith(props, page ++ ".box { " ++ declared ++ " }");
            defer window.deinit();
            try testing.expect(try hasPictureOf(&window, props, page ++ ".box { " ++ declared ++ "; position: relative; z-index: 0 }"));
        };
    };
}

test "an element goes over what a mounted view starts to draw past its slot" {
    @setEvalBranchQuota(1_000_000);
    inline for (reaching) |sheet| inline for (.{ "after", "box" }) |name| {
        const page = comptime of(sheet, "root:hover ." ++ name);
        const shown = comptime of(sheet, name);
        inline for (makers) |declared| for ([_]Page.Props{ .{ .words = .view }, .{ .words = .nested } }) |props| {
            errdefer std.log.err("{t} {s}.box {{ {s} }}", .{ props.words, page, declared });
            var window = try openWith(props, page ++ ".box { " ++ declared ++ " }");
            defer window.deinit();
            for (0..2) |_| {
                try point(&window, true);
                try testing.expect(try hasPictureOf(&window, props, shown ++ ".box { " ++ declared ++ "; position: relative; z-index: 0 }"));
                try point(&window, false);
                try testing.expect(try hasPictureOf(&window, props, base ++ ".box { " ++ declared ++ " }"));
            }
        };
    };
}

test "an element goes over what a mounted view draws past its slot from the first step of its opacity on" {
    @setEvalBranchQuota(1_000_000);
    const props: Page.Props = .{ .words = .view };
    inline for (reaching) |sheet| inline for (.{ "after", "box" }) |name| {
        const page = comptime of(sheet, name);
        errdefer std.log.err("{s}", .{page});
        var window = try openWith(props, page ++ ".box { transition: opacity 1s linear } .root:hover .box { opacity: 0.5 }");
        defer window.deinit();
        try stepTo(&window, 0);
        try point(&window, true);
        try stepTo(&window, 500);
        try testing.expect(try hasPictureOf(&window, props, page ++ ".box { opacity: 0.75; position: relative; z-index: 0 }"));
        try point(&window, false);
        try stepTo(&window, 1500);
        try testing.expect(try hasPictureOf(&window, props, page));
    };
}

test "an element goes over a shadow that grows past the slot of a mounted view" {
    const props: Page.Props = .{ .words = .view };
    // One that draws nothing at rest, and one that draws inside of the slot.
    inline for (.{ ".inner { box-shadow: 0 0 0 0 green }", ".slot { padding: 3px } .inner { box-shadow: 0 0 0 1px green }" }, .{ .{ "2px", "4px", "8px" }, .{ "3px", "5px", "9px" } }) |rest, spreads| inline for (.{ "after", "box" }) |name| inline for (makers) |declared| {
        errdefer std.log.err("{s} {s} {s}", .{ name, declared, rest });
        const place = rest ++ ".box { " ++ declared ++ "; position: relative; z-index: 0 } ." ++ name;
        var window = try openWith(props, base ++ rest ++ ".box { " ++ declared ++ " } .inner { transition: box-shadow 1s linear } .root:hover ." ++ name ++ " .inner { box-shadow: 0 0 0 " ++ spreads[2] ++ " green }");
        defer window.deinit();
        try stepTo(&window, 0);
        try point(&window, true);
        inline for (spreads, .{ 250, 500, 1000 }) |spread, ms| {
            try stepTo(&window, ms);
            try testing.expect(try hasPictureOf(&window, props, base ++ place ++ " .inner { box-shadow: 0 0 0 " ++ spread ++ " green }"));
        }
        try point(&window, false);
        try stepTo(&window, 2000);
        try testing.expect(try hasPictureOf(&window, props, base ++ rest ++ ".box { " ++ declared ++ " }"));
    };
}

test "a view paints once more only in the frame in which one inside it starts to reach an element" {
    const props: Page.Props = .{ .words = .view };
    inline for (makers) |declared| {
        errdefer std.log.err("{s}", .{declared});
        var window = try openWith(props, base ++ ".box { " ++ declared ++ " } .root:hover .after .inner { box-shadow: 0 0 0 6px green } .root:hover .before .inner { box-shadow: 0 0 0 1px green }");
        defer window.deinit();
        // The two views with a shadow, and the root over the second.
        for ([_]u32{ 3, 2, 2, 2 }, 0..) |painted, turn| {
            try window.dispatch(if (turn % 2 == 0) .{ .pointer_move = .{ .x = 110, .y = 70 } } else .pointer_leave);
            try window.frame();
            try testing.expectEqual(painted, window.core.stats.segments_painted);
        }
    }
}

test "an element with a transform goes over what stands past a later box inside the clip around both" {
    const page = base ++ ".after .inner { margin-left: -8px; width: 28px; background: green } ";
    inline for (.{ ".around { overflow: hidden } ", ".root { overflow: hidden } " }) |clip| for ([_]Page.Props{ .{ .words = .row }, .{ .words = .view }, .{ .words = .nested } }) |props| {
        errdefer std.log.err("{t} {s}", .{ props.words, clip });
        var window = try openWith(props, page ++ clip ++ ".box { transform: translateZ(0) }");
        defer window.deinit();
        try testing.expect(try hasPictureOf(&window, props, page ++ clip ++ ".box { position: relative; z-index: 0 }"));
        try testing.expect(!try hasPictureOf(&window, props, page ++ clip));
    };
}

test "paint asks what a view draws past its slot only where an element with a transform may meet that" {
    const Case = struct { sheet: []const u8, asked: usize };
    for ([_]Case{
        .{ .sheet = "", .asked = 0 },
        // Nothing comes after it.
        .{ .sheet = ".root { transform: translateX(0) }", .asked = 0 },
        // The view in it and the one after it.
        .{ .sheet = ".box { transform: translateX(0) }", .asked = 2 },
        .{ .sheet = ".around { overflow: hidden } .box { transform: translateX(0) }", .asked = 2 },
        // A clip between the two leaves nothing to meet.
        .{ .sheet = ".after { overflow: hidden } .box { transform: translateX(0) }", .asked = 1 },
        .{ .sheet = ".box { overflow: hidden; transform: translateX(0) }", .asked = 1 },
        .{ .sheet = ".before, .box, .after { overflow: hidden } .box { transform: translateX(0) }", .asked = 0 },
    }) |case| for ([_]Page.Words{ .view, .nested }) |words| {
        errdefer std.log.err("{t} {s}", .{ words, case.sheet });
        const sheet = try testing.allocator.print("{s}{s}", .{ base, case.sheet });
        defer testing.allocator.free(sheet);
        var window = try openWith(.{ .words = words }, sheet);
        defer window.deinit();
        var asked: usize = 0;
        for (window.core.scene.mounted.views.items) |view| asked += @intFromBool(view.reach != .unknown);
        // Each of the outer ones takes in the one inside it.
        try testing.expectEqual(if (words == .nested) 2 * case.asked else case.asked, asked);
    };
}

test "what an element with a transform draws past its box goes over a later one" {
    @setEvalBranchQuota(100_000);
    inline for (reaching) |sheet| {
        const page = comptime of(sheet, "box");
        errdefer std.log.err("{s}", .{page});
        var window = try open(page ++ ".box { transform: perspective(180px) translateZ(0) }");
        defer window.deinit();
        try testing.expect(try hasPicture(&window, page ++ ".box { position: relative; z-index: 0 }"));
        try testing.expect(!try hasPicture(&window, page));
        var moved = try open(page ++ ".box { transform: translateY(2px) }");
        defer moved.deinit();
        try testing.expect(try hasPicture(&moved, page ++ ".box { position: relative; z-index: 0; top: 2px }"));
    }
}

/// What makes an element a stacking context without a transform or a position.
const effects = [_][]const u8{
    "opacity: 0.6",
    "filter: brightness(0.5)",
    "backdrop-filter: brightness(0.5)",
    "mask-image: linear-gradient(black, black)",
    "clip-path: inset(0)",
    "mix-blend-mode: multiply",
    "isolation: isolate",
};

test "an element with an effect goes over what a later one draws past its box, and so does what it draws past its own" {
    @setEvalBranchQuota(1_000_000);
    inline for (reaching) |sheet| inline for (.{ "after", "box" }) |name| {
        const page = comptime of(sheet, name);
        inline for (effects) |effect| {
            errdefer std.log.err("{s}.box {{ {s} }}", .{ page, effect });
            var window = try open(page ++ ".box { " ++ effect ++ " }");
            defer window.deinit();
            try testing.expect(try hasPicture(&window, page ++ ".box { " ++ effect ++ "; position: relative; z-index: 0 }"));
        }
        var faded = try open(page ++ ".box { opacity: 0.6; position: relative; z-index: 0 }");
        defer faded.deinit();
        try testing.expect(!try hasPicture(&faded, page ++ ".box { opacity: 0.6 } .after { position: relative; z-index: 0 }"));
    };
}

/// Moves the pointer onto the root of `window`, beside all that is in it, or off
/// the window.
fn point(window: *Window, is_on: bool) !void {
    try window.dispatch(if (is_on) .{ .pointer_move = .{ .x = 110, .y = 70 } } else .pointer_leave);
    try window.frame();
}

/// Draws the frame of `window` `ms` milliseconds after it opened.
fn stepTo(window: *Window, ms: i96) !void {
    try window.runTimers(.fromNanoseconds(ms * std.time.ns_per_ms));
    try window.runFrameTimers();
    try window.frame();
}

test "an element goes over what comes after it while it fades, and under it once it is opaque" {
    @setEvalBranchQuota(1_000_000);
    const positioned = [_][]const u8{
        // A later element over one that is over the faded one while that is opaque.
        ".X { position: relative; z-index: 0; margin-right: -6px }",
        // One inside of it that is under an earlier element for as long.
        ".before { background: orange } .box .inner { position: relative; z-index: -1; left: -14px; height: 10px }",
    };
    // One whose parts lie over one another fades as one picture, which a paint
    // draws, and one with a background alone, or with one beside it, fades in
    // place.
    const single = ".box .words, .box .inner { display: none; background: none } .box:hover { color: black }";
    const beside = ".box .words { display: none } .box .inner { width: 12px } .box:hover, .inner:hover { color: black }";
    inline for (reaching ++ positioned, 0..) |sheet, i| inline for (.{ "", single, beside }) |parts| {
        const page = comptime of(sheet, if (i == reaching.len) "before" else "after") ++ parts;
        errdefer std.log.err("{s}", .{page});
        {
            var window = try open(page ++ ".root:hover .box { opacity: 0.5 }");
            defer window.deinit();
            for (0..2) |_| {
                try point(&window, true);
                try testing.expect(try hasPicture(&window, page ++ ".box { opacity: 0.5 }"));
                try point(&window, false);
                try testing.expect(try hasPicture(&window, page));
            }
        }
        var window = try open(page ++ ".box { transition: opacity 1s linear } .root:hover .box { opacity: 0.5 }");
        defer window.deinit();
        try testing.expect(try hasPicture(&window, page));
        for ([_]i96{ 0, 2000 }) |start| {
            try stepTo(&window, start);
            try point(&window, true);
            try stepTo(&window, start + 500);
            try testing.expect(try hasPicture(&window, page ++ ".box { opacity: 0.75 }"));
            try stepTo(&window, start + 1000);
            try testing.expect(try hasPicture(&window, page ++ ".box { opacity: 0.5 }"));
            try point(&window, false);
            try stepTo(&window, start + 1500);
            try testing.expect(try hasPicture(&window, page ++ ".box { opacity: 0.75 }"));
            try stepTo(&window, start + 2000);
            try testing.expect(try hasPicture(&window, page));
        }
    };
}

test "an element goes over what comes after it from the first step of its filter on" {
    @setEvalBranchQuota(1_000_000);
    inline for (reaching) |sheet| {
        const page = comptime of(sheet, "after");
        errdefer std.log.err("{s}", .{page});
        const rest = page ++ ".box { filter: brightness(1) }";
        var window = try open(rest ++ ".box { transition: filter 1s linear } .root:hover .box { filter: brightness(0) }");
        defer window.deinit();
        try testing.expect(try hasPicture(&window, rest));
        try stepTo(&window, 0);
        try point(&window, true);
        try testing.expect(try hasPicture(&window, rest));
        try stepTo(&window, 500);
        try testing.expect(try hasPicture(&window, page ++ ".box { filter: brightness(0.5) }"));
    }
}

test "the pointer is on what an element with an effect draws over a later one" {
    @setEvalBranchQuota(1_000_000);
    const page = base ++ ".box .inner { width: 32px } .inner:hover { background: black } .after:hover { background: orange } ";
    inline for (effects) |effect| {
        if (comptime std.mem.startsWith(u8, effect, "clip-path")) continue;
        errdefer std.log.err("{s}", .{effect});
        var window = try open(page ++ ".box { " ++ effect ++ " }");
        defer window.deinit();
        try window.dispatch(.{ .pointer_move = .{ .x = 74, .y = 32 } });
        try window.frame();
        try testing.expect(try hasPicture(&window, page ++ ".box { " ++ effect ++ " } .box .inner { background: black }"));
    }
}

test "a view walks its elements in tree order while nothing after a transform reaches what it draws" {
    const placed = ".box { transform: translateX(0) }";
    for ([_][]const u8{
        placed,
        placed ++ ".after { box-shadow: 0 0 0 6px green; margin-left: 6px }",
        placed ++ ".after { box-shadow: inset 0 0 0 6px green }",
        placed ++ ".after { overflow: hidden } .after .inner { margin-left: -6px }",
        placed ++ ".before { box-shadow: 0 0 0 6px green }",
        // One that makes a stacking context of its own goes over it in any order.
        placed ++ ".after { transform: rotate(0deg); box-shadow: 0 0 0 6px green }",
        // What a scroll container holds shows inside of it alone.
        placed ++ ".around { flex-direction: column; height: 20px; overflow: auto } .box { flex-shrink: 0 } .foot { width: 20px; height: 20px; box-shadow: 0 4px 0 green }",
    }) |sheet| for ([_]Page.Props{ .{}, .{ .words = .view } }) |props| {
        const page = try std.mem.concat(testing.allocator, u8, &.{ base, sheet });
        defer testing.allocator.free(page);
        errdefer std.log.err("{t} {s}", .{ props.words, sheet });
        var window = try openWith(props, page);
        defer window.deinit();
        try testing.expect(!window.core.scene.spatial.items[0].is_covering);
    };
    var window = try open(base ++ placed ++ ".around { flex-direction: column; height: 20px; overflow: visible } .box { flex-shrink: 0 } .foot { width: 20px; height: 20px }");
    defer window.deinit();
    try testing.expect(window.core.scene.spatial.items[0].is_covering);
}

/// Whether the last paint of the root of `window` followed its stacking contexts.
fn isPlanned(window: *const Window) bool {
    const positions = window.core.views.items(.tape)[0].positionScratch() orelse return false;
    return positions.is_planned;
}

test "a view walks its elements in tree order while nothing after an effect reaches what it draws" {
    const faded = ".box { opacity: 0.6 }";
    for ([_][]const u8{
        faded,
        ".box { filter: brightness(0.5) }",
        ".box { mask-image: linear-gradient(black, black) }",
        faded ++ ".after { box-shadow: 0 0 0 6px green; margin-left: 6px }",
        faded ++ ".after { overflow: hidden } .after .inner { margin-left: -6px }",
        faded ++ ".before { box-shadow: 0 0 0 6px green }",
        faded ++ ".after { opacity: 0.5; box-shadow: 0 0 0 6px green }",
        faded ++ ".around { flex-direction: row-reverse }",
        ".box { opacity: 0 } .after { box-shadow: 0 0 0 6px green }",
    }) |sheet| for ([_]Page.Props{ .{}, .{ .words = .view } }) |props| {
        const page = try std.mem.concat(testing.allocator, u8, &.{ base, sheet });
        defer testing.allocator.free(page);
        errdefer std.log.err("{t} {s}", .{ props.words, sheet });
        var window = try openWith(props, page);
        defer window.deinit();
        try testing.expect(!isPlanned(&window));
    };
    // One that a `display` hides says nothing of the one after it.
    var window = try open(base ++ ".before { display: none; opacity: 0.5 } .box { opacity: 0.6 } .after { box-shadow: 0 0 0 6px green }");
    defer window.deinit();
    try testing.expect(isPlanned(&window));
}

/// A column of `len` boxes and five after them.
const Column = struct {
    pub const Props = struct { len: usize };

    pub fn render(_: *Column, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .direction = .column, .classes = named("root") });
        defer ui.close(root);
        for (0..props.len) |_| ui.close(ui.open(.{ .classes = named("box") }));
        for (0..5) |_| ui.close(ui.open(.{ .classes = named("after") }));
    }
};

test "a long view looks once at each element where nothing draws over a transform, and else no more than its length says" {
    const sheet = ".box, .after { width: 20px; height: 2px; flex-shrink: 0 } .box { transform: translateX(0) } .after { margin-top: 20px }";
    // Their shadows are right of every box but the first, in the rectangle around all.
    const beside = ".box, .after { width: 4px } .box:first-child { width: 20px } .after { margin: 0 0 0 10px } ";
    const Case = struct { usize, []const u8, bool };
    for ([_]Case{
        .{ 20, sheet, false },
        .{ 400, sheet, false },
        .{ 400, sheet ++ ".after { box-shadow: 0 0 2px black }", false },
        .{ 400, sheet ++ ".box { outline: 1px solid black; margin-top: 2px }", false },
        .{ 400, sheet ++ ".box { transform: translateX(3px) }", false },
        .{ 12, sheet ++ beside ++ ".after { box-shadow: 0 -4px 0 black }", false },
        .{ 400, sheet ++ beside ++ ".after { box-shadow: 0 -4px 0 black }", true },
        .{ 400, sheet ++ beside ++ ".after:last-child { box-shadow: 0 -10px 0 black }", false },
    }) |case| {
        var window: Window = try .init(testing.allocator, testing.io, Column, .{ .len = case[0] }, .{ .size = .{ .w = 40, .h = 40 }, .sheet = case[1] });
        defer window.deinit();
        try window.frame();
        errdefer std.log.err("{d} boxes, {s}", .{ case[0], case[1] });
        try testing.expectEqual(case[2], isPlanned(&window));
    }
    // Past the first element they lie over nothing, clipped or not.
    for ([_][]const u8{ "visible", "hidden" }) |overflow| {
        const short = try std.mem.concat(testing.allocator, u8, &.{ sheet, ".root { height: 20px; overflow: ", overflow, " }" });
        defer testing.allocator.free(short);
        var window: Window = try .init(testing.allocator, testing.io, Column, .{ .len = 400 }, .{ .size = .{ .w = 40, .h = 40 }, .sheet = short });
        defer window.deinit();
        try window.frame();
        try testing.expectEqual(.none, window.core.views.items(.tape)[0].layout_scratch.?.overlaps);
    }
}

/// A box and one after it. The first holds one that goes over the second while
/// `is_wide`.
const Beside = struct {
    pub const Props = struct { is_wide: *const bool, box: style.Box };

    pub fn render(_: *Beside, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .direction = .row, .padding = .all(10), .background = .rgb(0xffffff) });
        defer ui.close(root);
        {
            const box = ui.open(props.box);
            defer ui.close(box);
            ui.close(ui.open(.{ .width = .{ .fixed = if (props.is_wide.*) 40 else 10 }, .height = .{ .fixed = 10 }, .background = .rgb(0xff0000) }));
        }
        ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = .rgb(0x0000ff) }));
    }
};

test "a view asks again what lies over what once a layout has moved it, in a tape that layout has no records of" {
    const options: Window.Options = .{ .size = .{ .w = 80, .h = 40 } };
    const box: style.Box = .{ .direction = .column, .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 } };
    var is_wide = false;
    var moved = box;
    moved.transform = .identity;
    var window: Window = try .init(testing.allocator, testing.io, Beside, .{ .is_wide = &is_wide, .box = moved }, options);
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(0, window.core.views.items(.tape)[0].rare_layouts.items.len);
    try testing.expect(!isPlanned(&window));
    is_wide = true;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(0, window.core.views.items(.tape)[0].rare_layouts.items.len);
    try testing.expect(isPlanned(&window));
    var placed = box;
    placed.position = .relative;
    placed.z_index = 0;
    var other: Window = try .init(testing.allocator, testing.io, Beside, .{ .is_wide = &is_wide, .box = placed }, options);
    defer other.deinit();
    try other.frame();
    try testing.expectEqualSlices(u8, other.renderer.pixels(), window.renderer.pixels());
}

/// Boxes in boxes, whose places, sizes and looks `seed` picks.
const Forest = struct {
    pub const Props = struct { seed: u64 };

    /// Those of the pages with an odd seed, whose boxes stand beside each other.
    const calm = named("lift") ++ named("lift") ++ named("cast") ++ named("plain") ++ named("plain") ++ named("plain");
    const kinds = named("lift") ++ named("lift") ++ named("cast") ++ named("line") ++ named("far") ++ named("clip") ++ named("wide") ++ named("plain");
    const colors = named("red") ++ named("green") ++ named("blue") ++ named("gray");

    pub fn render(_: *Forest, ui: *Ui, props: Props) !void {
        var prng: std.Random.DefaultPrng = .init(props.seed);
        var left: usize = 24;
        const root = ui.open(.{ .width = .fill, .height = .fill, .direction = .column, .padding = .all(20), .classes = named("root") });
        defer ui.close(root);
        if (props.seed % 2 == 0) grow(ui, prng.random(), 3, &left, kinds) else grow(ui, prng.random(), 2, &left, calm);
    }

    fn grow(ui: *Ui, random: std.Random, depth: usize, left: *usize, comptime among: []const Tape.Class) void {
        for (0..random.intRangeAtMost(usize, 1, 4)) |_| {
            if (left.* == 0) return;
            left.* -= 1;
            var classes: [3]Tape.Class = .{ .named("box"), among[random.uintLessThan(usize, among.len)], colors[random.uintLessThan(usize, colors.len)] };
            const box = ui.open(.{ .direction = if (random.boolean()) .row else .column, .classes = &classes });
            defer ui.close(box);
            if (depth != 0) grow(ui, random, depth - 1, left, among);
        }
    }
};

test "boxes in boxes go over each other as those with a position in place of each transform do" {
    const sheet =
        \\.root { background: white } .box { padding: 1px; min-width: 7px; min-height: 5px; flex-shrink: 0 }
        \\.red { background: red } .green { background: green } .blue { background: blue } .gray { background: gray }
        \\.cast { box-shadow: 2px 3px 0 1px black } .line { outline: 2px solid yellow } .far { margin: -3px 0 0 -4px } .clip { overflow: hidden; max-width: 14px } .wide { width: 26px; max-width: 26px }
        \\
    ;
    var planned: [2]usize = .{ 0, 0 };
    var beside: [2]usize = .{ 0, 0 };
    inline for (.{
        .{ "translateX(0)", "" },
        .{ "translate(3px, -2px)", "; left: 3px; top: -2px" },
    }) |lift| for (0..60) |seed| {
        errdefer std.log.err("{s}, seed {d}", .{ lift[0], seed });
        const options: Window.Options = .{ .size = .{ .w = 90, .h = 70 } };
        var moved_options = options;
        moved_options.sheet = sheet ++ ".lift { transform: " ++ lift[0] ++ " }";
        var moved: Window = try .init(testing.allocator, testing.io, Forest, .{ .seed = seed }, moved_options);
        defer moved.deinit();
        try moved.frame();
        var placed_options = options;
        placed_options.sheet = sheet ++ ".lift { position: relative; z-index: 0" ++ lift[1] ++ " }";
        var placed: Window = try .init(testing.allocator, testing.io, Forest, .{ .seed = seed }, placed_options);
        defer placed.deinit();
        try placed.frame();
        try testing.expectEqualSlices(u8, placed.renderer.pixels(), moved.renderer.pixels());
        planned[@intFromBool(isPlanned(&moved))] += 1;
        if (moved.core.views.items(.tape)[0].layout_scratch.?.overlaps == .none) beside[@intFromBool(isPlanned(&moved))] += 1;
    };
    // The pages hold views that keep the order of the tree and views that leave it,
    // and of each some whose boxes do not meet.
    for (planned ++ beside) |count| try testing.expect(count > 10);
}

test "the element that a slot comes after is found for each slot and each clip, whichever was asked before" {
    const sheet = ".box { padding: 1px } .lift { transform: translateX(0) } .cast { opacity: 0.5 } .clip { overflow: hidden }";
    var asked: [2]usize = .{ 0, 0 };
    for (0..20) |seed| {
        var window: Window = try .init(testing.allocator, testing.io, Forest, .{ .seed = seed }, .{ .size = .{ .w = 90, .h = 70 }, .sheet = sheet });
        defer window.deinit();
        try window.frame();
        const tape = &window.core.views.items(.tape)[0];
        try tape.ensureLayoutScratch(testing.allocator);
        const ends = tape.nodes.items(.end);
        var prng: std.Random.DefaultPrng = .init(seed);
        for (0..200) |_| {
            const slot = prng.random().uintLessThan(u32, @intCast(ends.len));
            const clip = prng.random().uintAtMost(u32, slot);
            const is_after = for (clip + 1..slot + 1) |n| {
                const at: u32 = @intCast(n);
                const fades = if (tape.decorOf(at)) |found| tape.decors.items[found].isShownInGroup() else false;
                if (ends[at] != ends.len and (fades or tape.transformOf(at) != null)) break true;
            } else false;
            errdefer std.log.err("seed {d}, clip {d}, slot {d}", .{ seed, clip, slot });
            try testing.expectEqual(is_after, covering.isAfterContext(tape, clip, slot, null));
            asked[@intFromBool(is_after)] += 1;
        }
    }
    for (asked) |count| try testing.expect(count > 200);
}

/// A box with a transform under the shadow of the box after it, and a view that
/// hands on what is in it while `is_hung`.
const Hanging = struct {
    pub const Props = struct { is_hung: *const bool };

    pub fn render(_: *Hanging, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .direction = .row });
        defer ui.close(root);
        ui.close(ui.open(.{ .classes = named("box") }));
        ui.close(ui.open(.{ .classes = named("after") }));
        _ = ui.mount(Inner, .{ .is_hung = props.is_hung.* }, .{});
    }

    const Inner = struct {
        pub const Props = struct { is_hung: bool };

        pub fn render(_: *Inner, ui: *Ui, props: Inner.Props) !void {
            const inner = ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 } });
            defer ui.close(inner);
            ui.close(ui.open(.{ .width = .fill, .height = .fill, .background = .rgb(0x00ff00), .position = if (props.is_hung) .relative else .static }));
        }
    };
};

test "a view that starts or stops to hand something on moves nothing beside it" {
    const sheet =
        \\.box, .after { width: 20px; height: 20px; background: red } .box { transform: perspective(180px) translateZ(0) }
        \\.after { background: blue; box-shadow: 0 0 6px black; margin-right: 10px }
    ;
    var is_hung = false;
    var window: Kept = try .init(testing.allocator, testing.io, Hanging, .{ .is_hung = &is_hung }, .{ .size = .{ .w = 100, .h = 40 }, .has_damage = true, .sheet = sheet });
    defer window.deinit();
    try window.frame();
    const inner: PixelRect = .{ .x = 50, .w = 20, .h = 20 };
    for ([_]bool{ true, false, true }) |next| {
        is_hung = next;
        window.core.scene.damage.clear();
        window.invalidate();
        try window.frame();
        errdefer std.log.err("{any}", .{window.core.scene.damage.rects()});
        for (window.core.scene.damage.rects()) |rect| try testing.expect(inner.contains(rect));
    }
}

/// A view around one that draws inside of its slot or past it, after an element that
/// turns, or no view.
const Following = struct {
    pub const Props = struct { is_wide: *const ?bool };

    pub fn render(_: *Following, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .direction = .column, .padding = .all(10), .classes = named("root") });
        defer ui.close(root);
        if (props.is_wide.*) |is_wide| _ = ui.mount(Outer, .{ .is_wide = is_wide }, .{});
    }

    const Outer = struct {
        pub const Props = struct { is_wide: bool };

        pub fn render(_: *Outer, ui: *Ui, props: Outer.Props) !void {
            const root = ui.open(.{ .direction = .column });
            defer ui.close(root);
            ui.close(ui.open(.{ .classes = named("turned") }));
            _ = ui.mount(Inner, .{ .is_wide = props.is_wide }, .{});
        }
    };

    const Inner = struct {
        pub const Props = struct { is_wide: bool };

        pub fn render(_: *Inner, ui: *Ui, props: Inner.Props) !void {
            ui.close(ui.open(.{ .classes = if (props.is_wide) named("wide") else named("plain") }));
        }
    };
};

test "a view that takes the place of a closed one looks at what the views in it draw, though those of the closed one drew inside of their slots" {
    const sheet = ".root { background: white } .turned, .plain, .wide { width: 30px; height: 12px; background: red } .turned { transform: translateX(0) } .plain, .wide { background: blue } .wide { box-shadow: 0 0 0 5px green }";
    var is_wide: ?bool = false;
    var window: Window = try .init(testing.allocator, testing.io, Following, .{ .is_wide = &is_wide }, .{ .size = .{ .w = 60, .h = 50 }, .sheet = sheet });
    defer window.deinit();
    try window.frame();
    for ([_]?bool{ null, true, null, false, null, true }) |next| {
        // The note of the view that closes, whose place the next one takes.
        const was_tight = window.core.scene.mounted.views.items[window.core.views.items(.segment)[1]].is_tight;
        if (is_wide) |wide| try testing.expectEqual(!wide, was_tight);
        is_wide = next;
        window.invalidate();
        try window.frame();
        var fresh: Window = try .init(testing.allocator, testing.io, Following, .{ .is_wide = &is_wide }, .{ .size = .{ .w = 60, .h = 50 }, .sheet = sheet });
        defer fresh.deinit();
        try fresh.frame();
        try testing.expectEqualSlices(u8, fresh.renderer.pixels(), window.renderer.pixels());
    }
    try testing.expectEqual(3, window.core.views.len);
}

/// Three cards that lie over each other and a positioned box over them. Each card is
/// in a slot, in a view of its own or in a view inside one that positions an element,
/// or in a plain box in place of each slot.
const Cards = struct {
    pub const Props = struct { depth: usize = 1, is_mounted: bool, lifted: *const u2 = &0, closed: *const u2 = &0 };

    const names = named("a") ++ named("b") ++ named("c");

    pub fn render(_: *Cards, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .direction = .column, .padding = .all(20), .classes = named("root") });
        defer ui.close(root);
        for (0..names.len) |index| {
            if (props.closed.* == index + 1) continue;
            hold(ui, .{ .index = index, .depth = props.depth, .is_mounted = props.is_mounted, .is_lifted = props.lifted.* == index + 1 });
        }
        ui.close(ui.open(.{ .classes = named("mark") }));
    }

    fn hold(ui: *Ui, card: Card.Props) void {
        if (card.is_mounted) {
            _ = ui.mount(Card, card, .{ .id = .index(card.index) });
        } else {
            const slot = ui.open(.{ .id = .index(card.index), .direction = .column });
            defer ui.close(slot);
            Card.fill(ui, card);
        }
    }

    const Card = struct {
        pub const Props = struct { index: usize, depth: usize, is_mounted: bool, is_lifted: bool };

        pub fn render(_: *Card, ui: *Ui, props: Card.Props) !void {
            fill(ui, props);
        }

        fn fill(ui: *Ui, props: Card.Props) void {
            if (props.depth > 1) {
                const root = ui.open(.{ .direction = .column });
                defer ui.close(root);
                ui.close(ui.open(.{ .classes = named("pin") }));
                var inner = props;
                inner.depth -= 1;
                return hold(ui, inner);
            }
            const classes: [3]Tape.Class = .{ .named("card"), names[props.index], .named("lifted") };
            const root = ui.open(.{ .direction = .column, .classes = classes[0..if (props.is_lifted) 3 else 2] });
            defer ui.close(root);
            ui.close(ui.open(.{ .classes = named("inner") }));
        }
    };

    const sheet =
        \\.root { background: white } .card { width: 40px; height: 24px } .a { background: red } .b { background: green } .c { background: blue }
        \\.b, .c { margin-top: -10px; margin-left: 8px } .inner { width: 60px; height: 6px; background: yellow } .b .inner { background: orange }
        \\.mark { position: absolute; left: 30px; top: 10px; width: 12px; height: 60px; background: purple; visibility: hidden }
        \\.pin { position: absolute } .card:hover { background: cyan } .inner:hover { background: magenta } .mark:hover { background: lime }
        \\
    ;

    fn start(props: Props, more: []const u8) !Window {
        const whole = try std.mem.concat(testing.allocator, u8, &.{ sheet, more });
        defer testing.allocator.free(whole);
        var window: Window = try .init(testing.allocator, testing.io, Cards, props, .{ .size = .{ .w = 120, .h = 90 }, .sheet = whole });
        errdefer window.deinit();
        try window.frame();
        return window;
    }

    /// Expects `mounted` to show what `plain` does, and the pointer to be on the same
    /// element of both wherever it is.
    fn expectSame(plain: *Window, mounted: *Window) !void {
        try testing.expectEqualSlices(u8, plain.renderer.pixels(), mounted.renderer.pixels());
        for (0..9) |y| for (0..12) |x| {
            const at: geometry.Point = .{ .x = @floatFromInt(10 * x + 3), .y = @floatFromInt(10 * y + 3) };
            errdefer std.log.err("the pointer at {d}, {d}", .{ at.x, at.y });
            for ([_]*Window{ plain, mounted }) |window| {
                try window.dispatch(.{ .pointer_move = at });
                try window.frame();
                // One that moves under the pointer finds it in the next frame.
                for (0..4) |_| if (window.needsFrame()) try window.frame();
                try testing.expect(!window.needsFrame());
            }
            try testing.expectEqualSlices(u8, plain.renderer.pixels(), mounted.renderer.pixels());
        };
    }
};

const levels = [_][]const u8{
    ".a { transform: translateX(0) }",
    ".a { transform: translate(4px, 3px) }",
    ".a { opacity: 0.9 }",
    ".a { filter: brightness(0.5) }",
    ".a { isolation: isolate }",
    ".a { will-change: transform }",
    ".a { position: relative; z-index: 0 }",
    ".a { position: relative; z-index: 2 }",
    ".b { position: relative; z-index: -1 }",
    ".b { opacity: 0.9 } .a { transform: translateX(0) }",
    ".b { position: relative; z-index: 1 } .a { opacity: 0.9 }",
    ".a { position: relative; z-index: 1 } .c { position: relative; z-index: 1 } .b { opacity: 0.5 }",
    ".a .inner { position: relative; z-index: 9 } .a { opacity: 0.9 } .b { position: relative; z-index: 1 }",
    ".a { animation: grow 10s linear -5s paused } @keyframes grow { to { transform: scale(1.2) } }",
    ".a { animation: fade 10s linear -5s paused } @keyframes fade { to { opacity: 0 } }",
    ".a { transform-origin: top } .a .inner { position: relative; z-index: 2; height: 20px } .b { position: relative; z-index: 1 }",
    ".card { transform-origin: top } .card:hover { transform: scale(1.5) }",
    ".card:hover { opacity: 0.9 }",
    ".card:hover { filter: brightness(0.5) }",
    ".card:hover { position: relative; z-index: 1 }",
    ".card { position: relative; z-index: 0 } .card:hover { z-index: 1 }",
};

test "a view whose first element makes a stacking context goes at its level among the elements around the slot, for the pointer too (css-position-3 4)" {
    for (levels) |level| for ([_][]const u8{ "", ".mark { visibility: visible }", ".mark { visibility: visible; z-index: 1 }", ".root { overflow: hidden }" }) |around| for ([_]usize{ 1, 2, 3 }) |depth| {
        errdefer std.log.err("{s} {s}, {d} deep", .{ level, around, depth });
        const more = try std.mem.concat(testing.allocator, u8, &.{ level, around });
        defer testing.allocator.free(more);
        var plain = try Cards.start(.{ .depth = depth, .is_mounted = false }, more);
        defer plain.deinit();
        var mounted = try Cards.start(.{ .depth = depth, .is_mounted = true }, more);
        defer mounted.deinit();
        try Cards.expectSame(&plain, &mounted);
    };
}

test "a view goes to the level that its first element gets, and back once it has none" {
    for ([_][]const u8{ "opacity: 0.9", "transform: translateX(0)", "position: relative; z-index: 1", "filter: brightness(0.5)" }) |declared| for ([_]usize{ 1, 2 }) |depth| {
        errdefer std.log.err("{s}, {d} deep", .{ declared, depth });
        const more = try std.mem.concat(testing.allocator, u8, &.{ ".lifted { ", declared, " }" });
        defer testing.allocator.free(more);
        var lifted: u2 = 0;
        var plain = try Cards.start(.{ .depth = depth, .is_mounted = false, .lifted = &lifted }, more);
        defer plain.deinit();
        var mounted = try Cards.start(.{ .depth = depth, .is_mounted = true, .lifted = &lifted }, more);
        defer mounted.deinit();
        for ([_]u2{ 1, 2, 0, 3, 1, 0 }) |next| {
            lifted = next;
            for ([_]*Window{ &plain, &mounted }) |window| {
                window.invalidate();
                try window.frame();
            }
            errdefer std.log.err("card {d}", .{next});
            try Cards.expectSame(&plain, &mounted);
        }
    };
}

test "a view keeps its level where views before it in the same view close and come back" {
    for ([_][]const u8{ "opacity: 0.9", "position: relative; z-index: 1", "position: relative; z-index: -1" }) |declared| for ([_]usize{ 1, 2 }) |depth| {
        errdefer std.log.err("{s}, {d} deep", .{ declared, depth });
        const more = try std.mem.concat(testing.allocator, u8, &.{ ".mark { visibility: visible } .c { ", declared, " }" });
        defer testing.allocator.free(more);
        var closed: u2 = 0;
        var plain = try Cards.start(.{ .depth = depth, .is_mounted = false, .closed = &closed }, more);
        defer plain.deinit();
        var mounted = try Cards.start(.{ .depth = depth, .is_mounted = true, .closed = &closed }, more);
        defer mounted.deinit();
        for ([_]u2{ 2, 0, 1, 2, 0 }) |next| {
            closed = next;
            for ([_]*Window{ &plain, &mounted }) |window| {
                window.invalidate();
                try window.frame();
            }
            errdefer std.log.err("without {d}", .{next});
            try testing.expectEqualSlices(u8, plain.renderer.pixels(), mounted.renderer.pixels());
        }
    };
}

const Clamped = struct {
    pub const Props = struct {};

    pub fn render(_: *Clamped, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .direction = .column, .classes = named("root") });
        defer ui.close(root);
        _ = ui.mount(Lines, .{}, .{});
    }

    const Lines = struct {
        pub const Props = struct {};

        pub fn render(_: *Lines, ui: *Ui, _: Lines.Props) !void {
            const clamp = ui.open(.{ .display = .block, .classes = named("clamp") });
            defer ui.close(clamp);
            const lines = ui.openParagraph(.{ .display = .block }, .{});
            ui.write("one\ntwo", .{});
            ui.closeParagraph(lines);
            const around = ui.open(.{ .display = .flow_root });
            defer ui.close(around);
            _ = ui.mount(Item, .{}, .{});
        }
    };

    const Item = struct {
        pub const Props = struct {};

        pub fn render(_: *Item, ui: *Ui, _: Item.Props) !void {
            ui.close(ui.open(.{ .classes = named("item") }));
        }
    };
};

/// Sheets where a view whose first element is positioned with no `z-index` stands beside
/// one with a level.
const level_free = [_][]const u8{
    ".a { opacity: 0.9 } .b { position: relative }",
    ".a { opacity: 0.9 } .b { position: relative } .b .inner { position: relative; z-index: 2 }",
    ".a { opacity: 0.9 } .b { position: relative } .b .inner { position: relative; z-index: -1; height: 20px }",
    ".a { transform: translateX(0) } .b, .c { position: relative; left: 2px }",
    ".a { position: relative } .b { filter: brightness(0.5) } .c { position: relative }",
    ".a, .b { position: relative } .c { position: relative; z-index: -1 }",
    ".card { position: relative } .card:hover { opacity: 0.9 }",
    ".card { position: relative; transform-origin: 0 0 } .a:hover { transform: scale(1.5) }",
    ".card { position: relative } .card:hover { z-index: 1 }",
    ".b, .c { position: relative } .a:hover { opacity: 0.9 }",
    ".b { position: relative; will-change: z-index } .b .inner { position: relative; z-index: -1; height: 20px }",
};

test "a view whose first element is only positioned goes in tree order among those at level 0 beside it (CSS 2.2 Appendix E)" {
    for (level_free) |sheet| for ([_][]const u8{ "", ".mark { visibility: visible }", ".mark { visibility: visible; z-index: 1 }", ".root { overflow: hidden }" }) |around| {
        errdefer std.log.err("{s} {s}", .{ sheet, around });
        const more = try std.mem.concat(testing.allocator, u8, &.{ sheet, around });
        defer testing.allocator.free(more);
        var plain = try Cards.start(.{ .is_mounted = false }, more);
        defer plain.deinit();
        var mounted = try Cards.start(.{ .is_mounted = true }, more);
        defer mounted.deinit();
        try Cards.expectSame(&plain, &mounted);
    };
}

test "a view with a level past the last line that a clamp shows is ordered nowhere, and a frame with one ends" {
    for ([_][]const u8{ "", ".clamp { overflow: hidden; border-radius: 4px }" }) |more| {
        errdefer std.log.err("{s}", .{more});
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ ".root { background: white } .clamp { line-clamp: 1; white-space: pre } .item { width: 90px; height: 50px; background: red; position: relative; z-index: 1 } ", more });
        defer testing.allocator.free(sheet);
        var window: Window = try .init(testing.allocator, testing.io, Clamped, .{}, .{ .size = .{ .w = 120, .h = 90 }, .sheet = sheet });
        defer window.deinit();
        try window.frame();
        try testing.expect(!window.needsFrame());
        try testing.expectEqual(null, std.mem.find(u8, window.renderer.pixels(), &.{ 255, 0, 0, 255 }));
    }
}

test "a view paints anew once as the level of a view in it comes and once as it goes, and not between" {
    const fades = ".card { transition: opacity 400ms linear } .card:hover { opacity: 0.5 } ";
    const in_flow = ".mark { position: static; display: none } ";
    const Case = struct {
        sheet: []const u8,
        /// The paints of the first frame, one for each card and one for what is
        /// around them.
        first: u32 = 4,
        /// The paints from the pointer that comes, or goes, to the end of the fade. Two
        /// are of the card, in the frame of the pointer and in the one where the
        /// level comes or goes.
        paints: u32 = 3,
    };
    for ([_]Case{
        .{ .sheet = fades },
        .{ .sheet = fades ++ in_flow },
        // Nothing lies over another, so the order is the same.
        .{ .sheet = fades ++ in_flow ++ ".b, .c { margin: 0 } .inner { width: 40px }", .paints = 2 },
        // The card always has a level, which only its first paint tells of, after that
        // of what is around it.
        .{ .sheet = fades ++ ".a { position: relative; z-index: 0 }", .first = 5, .paints = 2 },
        .{ .sheet = fades ++ ".a { transform: translateX(0) }", .first = 5, .paints = 2 },
    }) |case| {
        errdefer std.log.err("{s}", .{case.sheet});
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ Cards.sheet, case.sheet });
        defer testing.allocator.free(sheet);
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(Cards, .{ .is_mounted = true }, .{ .size = .{ .w = 120, .h = 90 }, .sheet = sheet });
        try testing.expectEqual(case.first, driver.lastFrame().stats.segments_painted);
        for (0..2) |_| for ([_]bool{ true, false }) |is_in| {
            try driver.act(&.{if (is_in) .{ .pointer_move = .{ .x = 26, .y = 24 } } else .pointer_leave});
            var paints = driver.lastFrame().stats.segments_painted;
            var most = paints;
            for (0..10) |_| {
                try harness.advance(.fromMilliseconds(50));
                paints += driver.lastFrame().stats.segments_painted;
                most = @max(most, driver.lastFrame().stats.segments_painted);
            }
            try testing.expectEqual(case.paints, paints);
            try testing.expectEqual(case.paints - 1, most);
        };
        driver.window.invalidate();
        try driver.settle();
        try testing.expectEqual(1, driver.lastFrame().stats.segments_painted);
    }
}
