//! The flow-relative properties of css-logical-1 as computed-style tests,
//! through a window styled by a sheet read at run time: each inline side and
//! corner is the left one under `ltr` and the right one under `rtl`, and a
//! flow-relative property and its physical one share a value, so the later
//! declaration of the two wins.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;
const examples = @import("examples.zig");
const Style = @import("Style.zig");
const Tape = @import("../../Tape.zig");
const Element = examples.Element;
const classes = examples.classes;
const computed = examples.computed;
const open = examples.open;

fn px(value: f32) style.Length {
    return .{ .fixed = value };
}

/// The value of `property`, which a rare group of the style may hold.
fn valueOf(window: *const TestWindow, id: Tape.Id, property: Style.Property) Style.Value {
    return computed(window, id).get(property);
}

test "an inline side is the left under ltr and the right under rtl (css-logical-1 §box)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("ltr"), .classes = classes(&.{"sides"}) } },
        .{ .box = .{ .classes = classes(&.{"rtl"}) }, .children = &.{
            .{ .box = .{ .id = .named("rtl"), .classes = classes(&.{"sides"}) } },
        } },
        .{ .box = .{ .id = .named("own"), .classes = classes(&.{ "rtl", "sides" }) } },
    } };
    var window = try open(&root,
        \\.rtl { direction: rtl }
        \\.sides { margin-inline-start: 10px; margin-inline-end: 3px; padding-inline: 4px 7px; inset-inline-start: 2px; margin-block-start: 5px; position: relative }
    );
    defer window.deinit();
    const ltr = computed(&window, .named("ltr"));
    try testing.expectEqual(px(10), ltr.margin_left);
    try testing.expectEqual(px(3), ltr.margin_right);
    try testing.expectEqual(4, ltr.padding.left);
    try testing.expectEqual(7, ltr.padding.right);
    try testing.expectEqual(Style.Value.of(style.Mixed(style.Length), .{ .length = px(2) }), valueOf(&window, .named("ltr"), .inset_left));
    // An element inside one that reads right to left inherits its
    // direction, and its inline start is its right.
    const rtl = computed(&window, .named("rtl"));
    try testing.expectEqual(px(10), rtl.margin_right);
    try testing.expectEqual(px(3), rtl.margin_left);
    try testing.expectEqual(4, rtl.padding.right);
    try testing.expectEqual(7, rtl.padding.left);
    try testing.expectEqual(Style.Value.of(style.Mixed(style.Length), .{ .length = px(2) }), valueOf(&window, .named("rtl"), .inset_right));
    try testing.expectEqual(Style.Value.of(style.Mixed(style.Length), .{ .length = .auto }), valueOf(&window, .named("rtl"), .inset_left));
    try testing.expectEqual(px(5), rtl.margin_top);
    // So is that of an element that sets the direction itself.
    const own = computed(&window, .named("own"));
    try testing.expectEqual(px(10), own.margin_right);
    try testing.expectEqual(px(3), own.margin_left);
}

test "a flow-relative property and the physical one it names share a value, and the later wins (css-logical-1 §box)" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"rtl"}) }, .children = &.{
        .{ .box = .{ .id = .named("logical-last"), .classes = classes(&.{"logical-last"}) } },
        .{ .box = .{ .id = .named("physical-last"), .classes = classes(&.{"physical-last"}) } },
    } };
    var window = try open(&root,
        \\.rtl { direction: rtl }
        \\.logical-last { margin-left: 5px; margin-right: 6px; margin-inline-start: 10px }
        \\.physical-last { margin-inline-start: 10px; margin-right: 2px }
    );
    defer window.deinit();
    const logical_last = computed(&window, .named("logical-last"));
    try testing.expectEqual(px(5), logical_last.margin_left);
    try testing.expectEqual(px(10), logical_last.margin_right);
    const physical_last = computed(&window, .named("physical-last"));
    try testing.expectEqual(px(2), physical_last.margin_right);
    try testing.expectEqual(style.Length.zero, physical_last.margin_left);
}

test "a logical border and a corner follow the direction (css-logical-1 §border, §border-radius-properties)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("ltr"), .classes = classes(&.{"edge"}) } },
        .{ .box = .{ .id = .named("rtl"), .classes = classes(&.{ "rtl", "edge" }) } },
    } };
    var window = try open(&root,
        \\.rtl { direction: rtl }
        \\.edge { border-inline-start: 3px dashed #ff0000; border-block-end-width: 2px; border-start-start-radius: 6px; border-end-start-radius: 4px; border-top-right-radius: 1px }
    );
    defer window.deinit();
    const ltr = computed(&window, .named("ltr"));
    try testing.expectEqual(3, ltr.border_widths.left);
    try testing.expectEqual(0, ltr.border_widths.right);
    try testing.expectEqual(2, ltr.border_widths.bottom);
    try testing.expectEqual(style.BorderStyle.dashed, ltr.border_left_style);
    try testing.expectEqual(geometry.Corners{ .top_left = 6, .top_right = 1, .bottom_left = 4 }, ltr.radius);
    const rtl = computed(&window, .named("rtl"));
    try testing.expectEqual(3, rtl.border_widths.right);
    try testing.expectEqual(0, rtl.border_widths.left);
    try testing.expectEqual(style.BorderStyle.dashed, rtl.border_right_style);
    // The physical corner a later declaration names goes over the start of
    // the line's top corner, which is the top right here.
    try testing.expectEqual(geometry.Corners{ .top_right = 1, .bottom_right = 4 }, rtl.radius);
}

test "two values of a logical border's pair go to its start and its end (css-logical-1 §border-shorthands)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("ltr"), .classes = classes(&.{"pair"}) } },
        .{ .box = .{ .id = .named("rtl"), .classes = classes(&.{ "rtl", "pair" }) } },
    } };
    var window = try open(&root,
        \\.rtl { direction: rtl }
        \\.pair { border-inline-width: 1px 5px; border-inline-style: solid dotted; border-block: 2px solid }
    );
    defer window.deinit();
    const ltr = computed(&window, .named("ltr"));
    try testing.expectEqual(geometry.Edges{ .top = 2, .right = 5, .bottom = 2, .left = 1 }, ltr.border_widths);
    try testing.expectEqual(style.BorderStyle.dotted, ltr.border_right_style);
    const rtl = computed(&window, .named("rtl"));
    try testing.expectEqual(geometry.Edges{ .top = 2, .right = 1, .bottom = 2, .left = 5 }, rtl.border_widths);
    try testing.expectEqual(style.BorderStyle.dotted, rtl.border_left_style);
    try testing.expectEqual(style.BorderStyle.solid, rtl.border_right_style);
}

test "float and clear name a side of the containing block (css-logical-1 §float-clear)" {
    const root: Element = .{
        .children = &.{
            .{ .box = .{ .id = .named("ltr"), .classes = classes(&.{"start"}) } },
            .{ .box = .{ .classes = classes(&.{"rtl"}) }, .children = &.{
                .{ .box = .{ .id = .named("rtl"), .classes = classes(&.{"start"}) } },
            } },
            // An element's own direction is not its containing block's.
            .{ .box = .{ .id = .named("own"), .classes = classes(&.{ "rtl", "start" }) } },
        },
    };
    var window = try open(&root,
        \\.rtl { direction: rtl }
        \\.start { float: inline-start; clear: inline-end }
    );
    defer window.deinit();
    try testing.expectEqual(style.Float.left, computed(&window, .named("ltr")).float);
    try testing.expectEqual(style.Clear.right, computed(&window, .named("ltr")).clear);
    try testing.expectEqual(style.Float.right, computed(&window, .named("rtl")).float);
    try testing.expectEqual(style.Clear.left, computed(&window, .named("rtl")).clear);
    try testing.expectEqual(style.Float.left, computed(&window, .named("own")).float);
}

test "a logical size names the same axis in either direction" {
    const root: Element = .{ .box = .{ .classes = classes(&.{"rtl"}) }, .children = &.{
        .{ .box = .{ .id = .named("sized"), .classes = classes(&.{"sized"}) } },
    } };
    var window = try open(&root,
        \\.rtl { direction: rtl }
        \\.sized { inline-size: 40px; block-size: 20px; min-inline-size: 10px; max-block-size: 30px }
    );
    defer window.deinit();
    const sized = computed(&window, .named("sized"));
    try testing.expectEqual(style.Sizing{ .fixed = 40 }, sized.width);
    try testing.expectEqual(style.Sizing{ .fixed = 20 }, sized.height);
    try testing.expectEqual(px(10), sized.min_width);
    try testing.expectEqual(px(30), sized.max_height);
}

/// A row whose first element declares its direction in Zig, with
/// `Ui.styleDirection`, as an app that lays out Hebrew does.
const Declared = struct {
    pub const Props = struct {};

    pub fn render(_: *Declared, ui: *Ui, _: Props) !void {
        const row = ui.open(.{});
        defer ui.close(row);
        const declared = ui.open(.{ .id = .named("declared"), .classes = &.{.named("start")} });
        ui.styleDirection(.right_to_left);
        ui.close(declared);
    }
};

test "an inline side follows a direction declared in Zig" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Declared, .{}, .{ .sheet = ".start { margin-inline-start: 8px }" });
    defer window.deinit();
    try window.frame();
    const declared = computed(&window, .named("declared"));
    try testing.expectEqual(px(8), declared.margin_right);
    try testing.expectEqual(style.Length.zero, declared.margin_left);
}

test "a sheet with no flow-relative property tracks no direction" {
    const root: Element = .{ .children = &.{.{ .box = .{ .classes = classes(&.{"plain"}) } }} };
    var window = try open(&root, ".plain { margin-left: 4px }");
    defer window.deinit();
    try testing.expect(!window.core.styles.?.rules.has_flow_relative);
}

test "contain-intrinsic-size gives a contained box the size of its content, by the axes of its logical names (css-sizing-4 §5)" {
    const root: Element = .{ .children = &.{
        .{ .box = .{ .id = .named("both"), .classes = classes(&.{"both"}) }, .text = "a" },
        .{ .box = .{ .id = .named("logical"), .classes = classes(&.{"logical"}) }, .text = "a" },
        .{ .box = .{ .id = .named("none"), .classes = classes(&.{ "both", "none" }) }, .text = "a" },
        .{ .box = .{ .id = .named("plain"), .classes = classes(&.{"plain"}) } },
    } };
    var window = try open(&root,
        \\.both { contain: size; contain-intrinsic-size: auto 50px 30px }
        \\.logical { font-size: 10px; contain: size; contain-intrinsic-inline-size: 2em; contain-intrinsic-block-size: calc(3em + 1px) }
        \\.none { contain-intrinsic-width: none; contain-intrinsic-height: -4px }
        \\.plain { contain-intrinsic-size: 50px }
    );
    defer window.deinit();
    const sizes = [_]struct { Tape.Id, f32, f32 }{
        .{ .named("both"), 50, 30 }, .{ .named("logical"), 20, 31 }, .{ .named("none"), 0, 30 }, .{ .named("plain"), 0, 0 },
    };
    for (sizes) |size| {
        const rect = examples.rect(&window, size[0]);
        try testing.expectEqual(geometry.Size{ .w = size[1], .h = size[2] }, geometry.Size{ .w = rect.w, .h = rect.h });
    }
}
