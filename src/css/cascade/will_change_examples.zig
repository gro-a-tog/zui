//! What `will-change` makes an element (css-will-change-1 §will-change), as
//! tests that lay out and paint a window styled by a sheet read at run time.

const std = @import("std");
const testing = std.testing;
const style = @import("../../style.zig");
const Core = @import("../../Window.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Element = examples.Element;
const classes = examples.classes;
const open = examples.open;
const rect = examples.rect;

/// A root with a box of each class of `names`, 100 pixels tall, which holds
/// a `fixed` and an `absolute` element named after it.
fn holders(comptime names: []const []const u8) Element {
    comptime var children: [names.len]Element = undefined;
    inline for (&children, names) |*child, name| child.* = .{
        .box = .{ .id = .named(name), .classes = classes(&.{ "holder", name }) },
        .children = &.{
            .{ .box = .{ .id = .named(name ++ " fixed"), .classes = classes(&.{"fixed"}) } },
            .{ .box = .{ .id = .named(name ++ " absolute"), .classes = classes(&.{"absolute"}) } },
        },
    };
    const all = children;
    return .{ .children = &all };
}

test "will-change makes the containing block that a value of the property would (css-will-change-1 §will-change)" {
    @setEvalBranchQuota(10_000);
    const root = comptime holders(&.{ "auto", "opacity", "transform", "filter", "position", "list", "inline" });
    var window = try open(&root,
        \\.holder { height: 100px; width: 100px }
        \\.fixed { position: fixed; top: 0; left: 0; width: 10px; height: 10px }
        \\.absolute { position: absolute; top: 0; left: 0; width: 10px; height: 10px }
        \\.auto { will-change: auto }
        \\.opacity { will-change: opacity }
        \\.transform { will-change: TRANSFORM }
        \\.filter { will-change: filter }
        \\.position { will-change: position }
        \\.list { will-change: scroll-position, contents, left, perspective }
    );
    defer window.deinit();
    const Expected = struct { []const u8, bool, bool };
    inline for ([_]Expected{
        .{ "auto", false, false },    .{ "opacity", false, false },
        .{ "transform", true, true }, .{ "filter", true, true },
        .{ "position", false, true }, .{ "list", true, true },
    }) |expected| {
        const name, const holds_fixed, const holds_absolute = expected;
        const own = rect(&window, .named(name)).y;
        try testing.expectEqual(if (holds_fixed) own else 0, rect(&window, .named(name ++ " fixed")).y);
        try testing.expectEqual(if (holds_absolute) own else 0, rect(&window, .named(name ++ " absolute")).y);
    }
}

/// Whether the last paint made the element named `id` a stacking context.
fn isContext(window: *const TestWindow, id: @import("../../Tape.zig").Id) bool {
    const tape = &window.core.views.items(.tape)[Core.root];
    const scratch = tape.positionScratch() orelse return false;
    const node = examples.find(window, id);
    for (scratch.stacked.items) |stacked| {
        if (stacked.node == node) return stacked.is_context;
    }
    return false;
}

test "will-change makes the stacking context that a value of the property would (css-will-change-1 §will-change)" {
    @setEvalBranchQuota(10_000);
    const root = comptime holders(&.{ "auto", "other", "opacity", "isolation", "contain", "position", "level", "relative", "named", "unnamed" });
    var window = try open(&root,
        \\.holder { height: 100px; width: 100px }
        \\.absolute { position: absolute }
        \\.auto { will-change: auto }
        \\.other { will-change: left, contents }
        \\.opacity { will-change: opacity }
        \\.isolation { will-change: isolation }
        \\.contain { will-change: contain }
        \\.position { will-change: position }
        \\.level { will-change: z-index }
        \\.relative { will-change: z-index; position: relative }
        \\.named { view-transition-name: card; will-change: left }
        \\.unnamed { view-transition-name: none }
    );
    defer window.deinit();
    // A name for a view transition makes one too
    // (css-view-transitions-1 §view-transition-name).
    inline for (.{ "auto", "other", "unnamed" }) |name| try testing.expect(!isContext(&window, .named(name)));
    inline for (.{ "opacity", "isolation", "contain", "position", "level", "relative", "named" }) |name| {
        errdefer std.debug.print("no stacking context: {s}\n", .{name});
        try testing.expect(isContext(&window, .named(name)));
    }
}

test "a value of will-change that CSS drops leaves the rule below it (css-will-change-1 §will-change)" {
    @setEvalBranchQuota(10_000);
    const root = comptime holders(&.{ "none", "wide", "itself", "all", "empty", "kept" });
    var window = try open(&root,
        \\.holder { will-change: transform; height: 100px }
        \\.fixed, .absolute { position: absolute; top: 0; left: 0 }
        \\.none { will-change: none }
        \\.wide { will-change: opacity, inherit }
        \\.itself { will-change: will-change }
        \\.all { will-change: all }
        \\.empty { will-change: opacity, }
        \\.kept { will-change: initial }
    );
    defer window.deinit();
    inline for (.{ "none", "wide", "itself", "all", "empty" }) |name| {
        errdefer std.debug.print("dropped nothing: {s}\n", .{name});
        try testing.expect(examples.computed(&window, .named(name)).rare(.transforms).will_change == style.WillChange.of("transform"));
    }
    try testing.expect(examples.computed(&window, .named("kept")).rare(.transforms).will_change == style.WillChange.none);
}

test "a table that a transform moves, or will, keeps its collapsed borders" {
    const cell: Element = .{ .box = .{ .classes = classes(&.{"cell"}) } };
    const row: Element = .{ .box = .{ .classes = classes(&.{"row"}) }, .children = &.{ cell, cell } };
    var drawn: [3]usize = @splat(0);
    inline for (.{ "still", "moved", "will" }, &drawn) |name, *count| {
        const root: Element = .{ .children = &.{
            .{ .box = .{ .classes = classes(&.{ "table", name }) }, .children = &.{ row, row } },
        } };
        var window = try open(&root,
            \\.table { display: table; border-collapse: collapse }
            \\.row { display: table-row }
            \\.cell { display: table-cell; width: 20px; height: 20px; border: 4px solid #112233 }
            \\.moved { transform: translateZ(1px) }
            \\.will { will-change: transform }
        );
        defer window.deinit();
        for (window.core.scene.segments.items) |segment| {
            for (segment.records.items) |record| count.* += @intFromBool(record.kind == .quad and record.rect.w > 0 and record.rect.w < 40);
        }
    }
    // A cell that drew its own border would draw one quad, and the lines of
    // the two rows and columns draw more.
    try testing.expect(drawn[0] > 4);
    try testing.expectEqual(drawn[0], drawn[1]);
    try testing.expectEqual(drawn[0], drawn[2]);
}
