//! `zoom` (css-viewport-1 §zoom-property), as tests that cascade a sheet
//! read at run time over a window's tree.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Core = @import("../../Window.zig");
const Style = @import("Style.zig");
const examples = @import("examples.zig");
const Element = examples.Element;
const classes = examples.classes;
const computed = examples.computed;
const open = examples.open;
const rect = examples.rect;

/// A box of class `name`, named after it, around `children`.
fn box(comptime name: []const u8, comptime children: []const Element) Element {
    return .{ .box = .{ .id = .named(name), .classes = classes(&.{name}) }, .children = children };
}

test "zoom multiplies the lengths of its element and of what is inside, and no percentage" {
    var window = try open(&.{ .children = &.{
        box("twice", &.{ box("inner", &.{}), box("half", &.{}), box("share", &.{}) }),
        box("percent", &.{}),
        box("none", &.{}),
    } },
        \\.twice { zoom: 2; width: 100px; height: 60px; padding: 5px; border: 3px solid red }
        \\.inner { width: 10px; height: 4px; margin-left: 7px }
        \\.half { zoom: 0.5; width: 10px; height: 4px }
        \\.share { width: 50%; height: 4px }
        \\.percent { zoom: 150%; width: 10px; height: 10px }
        \\.none { zoom: 0; width: 10px; height: 10px }
    );
    defer window.deinit();
    try testing.expectEqual(geometry.Edges.all(6), computed(&window, .named("twice")).border_widths);
    const twice = rect(&window, .named("twice"));
    try testing.expectEqual(.{ 200, 120 }, .{ twice.w, twice.h });
    const inner = rect(&window, .named("inner"));
    try testing.expectEqual(.{ twice.x + 16 + 14, 20, 8 }, .{ inner.x, inner.w, inner.h });
    const half = rect(&window, .named("half"));
    try testing.expectEqual(.{ 10, 4 }, .{ half.w, half.h });
    try testing.expectEqual(84, rect(&window, .named("share")).w);
    try testing.expectEqual(15, rect(&window, .named("percent")).w);
    try testing.expectEqual(10, rect(&window, .named("none")).w);
}

test "zoom reaches the lengths inside a calculation, a track and a list, and leaves what counts something else" {
    var window = try open(&box("grid", &.{ box("first", &.{}), box("second", &.{}) }),
        \\.grid { zoom: 2; display: grid; width: 100px; height: 40px; grid-template-columns: calc(50% + 10px) 1fr; opacity: 0.5; line-height: 1.5 }
        \\.first { margin-left: calc(10% + 1px); transform: translate(4px) perspective(100px); border-image: linear-gradient(red, blue) 3; background-image: linear-gradient(red 5px, blue), conic-gradient(red 90deg, blue), url(a.png), image-set(url(a.png) 1x, url(b.png) 3x); background-size: min(100%, 30px) 7px; background-position: max(10%, 5px) 3px, 0 0, 0 0, 0 0; text-decoration-thickness: calc(10% + 2px); text-autospace-size: 0.25 }
    );
    defer window.deinit();
    const grid = computed(&window, .named("grid"));
    try testing.expectEqual(0.5, grid.opacity);
    try testing.expectEqual(-1.5, examples.inherited(&window, .named("grid")).line_height);
    const start = rect(&window, .named("grid")).x;
    try testing.expectEqual(start + 120, rect(&window, .named("second")).x);
    try testing.expectEqual(start + 14, rect(&window, .named("first")).x);
    const first = computed(&window, .named("first"));
    try testing.expectEqual(3, first.rare(.layers).images.?.border.?.slice[0].px);
    const matrix = first.rare(.transforms).transform.?;
    try testing.expectEqual(.{ 8, -1.0 / 200.0 }, .{ matrix.r0.w, matrix.r3.z });
    const layers = first.rare(.layers).backgrounds;
    try testing.expectEqual(10, layers[0].image.composed.placed.image.linear.stops[0].at.?.px);
    try testing.expectEqual(90, layers[1].image.conic.stops[0].at.?.px);
    for (layers[2..4], [_][]const u8{ "a.png", "b.png" }, [_]f32{ 0.5, 1.5 }) |layer, name, resolution| {
        const shown = layer.image.resolved(1);
        try testing.expectEqualStrings(name, shown.image.url);
        try testing.expectEqual(resolution, shown.resolution);
    }
    const size = layers[0].size.size;
    try testing.expectEqual(.{ 20, 60, 14 }, .{ size.width.resolve(20).?, size.width.resolve(100).?, size.height.resolve(100).? });
    const place = layers[0].image.composed.placed.position;
    try testing.expectEqual(.{ 10, 20, 6 }, .{ place.x.resolve(20), place.x.resolve(200), place.y.resolve(20) });
    try testing.expectEqual(0.25, window.core.groups.spacingOf(examples.inherited(&window, .named("first")).spacing).autospace_size);
    const decorations = window.core.views.items(.tape)[Core.root].decorations.?.entries.items;
    try testing.expectEqual(style.Distance{ .px = 4, .percent = 0.1 }, decorations[0].declared.thickness.sum);
}

test "zoom multiplies the lengths of a corner, a border shape, a transform and its origin, and no share of the box" {
    var window = try open(&.{ .children = &.{ box("twice", &.{box("asks", &.{})}), box("plain", &.{}) } },
        \\.twice { zoom: 2; border-radius: 4px calc(50% + 3px); border-shape: circle(10px at 2px 50%); transform: translate(50%, 4px) translateX(3px); transform-origin: 10px 25% 3px }
        \\.asks { border-radius: inherit }
        \\.plain { border-radius: 8px calc(50% + 6px); border-shape: circle(20px at 4px 50%); transform: translate(50%, 8px) translateX(6px); transform-origin: 20px 25% 6px }
    );
    defer window.deinit();
    const tape = &window.core.views.items(.tape)[0];
    const twice = tape.contourOf(1).?;
    const plain = tape.contourOf(3).?;
    try testing.expectEqual(plain.radii, twice.radii);
    try testing.expectEqual(plain.radii, tape.contourOf(2).?.radii);
    try testing.expectEqual(plain.shapes, twice.shapes);
    try testing.expectEqual(8, computed(&window, .named("twice")).radius.top_left);
    try testing.expect(Style.eqlDeep(plain.border_shape.?.*, twice.border_shape.?.*));
    const turned = computed(&window, .named("twice")).rare(.transforms);
    const other = computed(&window, .named("plain")).rare(.transforms);
    try testing.expectEqual(other.transform_origin, turned.transform_origin);
    try testing.expect(Style.eqlDeep(other.sized_transform.?.*, turned.sized_transform.?.*));
}

test "zoom multiplies the lengths of columns, and gives none to an element that has none" {
    var window = try open(&.{ .children = &.{ box("columns", &.{}), box("plain", &.{}) } },
        \\.columns { zoom: 2; font-size: 10px; column-width: 50px; column-height: 30px; column-rule: medium solid red }
        \\.plain { zoom: 2; width: 10px; height: 10px }
    );
    defer window.deinit();
    const tape = &window.core.views.items(.tape)[Core.root];
    try testing.expectEqual(1, tape.rare_layouts.items.len);
    const lengths = tape.lengthsOf(&tape.rare_layouts.items[0]).?;
    const columns = lengths.columns;
    try testing.expectEqual(.{ 100, 60, 6, 20 }, .{ columns.column_width.?, columns.column_height.?, lengths.gap_rules.?.column.widths.at(0, 1), columns.gap.px });
}

test "the lists of a zoomed element outlast the restyle that made them, each kept once" {
    var window = try open(&.{ .children = &.{ box("one", &.{}), box("two", &.{}), box("late", &.{}) } },
        \\.one, .two, .late { zoom: 2; width: 9px; height: 9px; filter: blur(3px); clip-path: polygon(0 0, 8px 0, 0 8px) }
        \\.late:hover { filter: blur(4px) }
    );
    defer window.deinit();
    const kept = &window.core.styles.?.resolver.zoomed.values;
    // The two filters and the shape.
    try testing.expectEqual(3, kept.items.len);
    window.invalidate();
    try window.frame();
    try testing.expectEqual(3, kept.items.len);
    try window.setSheet(".one { zoom: 3; width: 9px; filter: blur(3px) }", null);
    try window.frame();
    try testing.expectEqual(1, kept.items.len);
    try testing.expectEqual(9, computed(&window, .named("one")).rare(.layers).filter[0].blur);
}

test "what an element inherits is a length at the zoom of its parent" {
    var window = try open(&box("outer", &.{
        box("own", &.{box("taken", &.{})}),
        box("plain", &.{}),
    }),
        \\.outer { zoom: 2; font-size: 10px; line-height: 12px; letter-spacing: 1px; width: 100px }
        \\.own { zoom: 3; width: 5em; height: 1rem }
        \\.plain { width: 2em; height: 2lh }
        \\.taken { width: inherit; height: 1px }
    );
    defer window.deinit();
    const own = examples.inherited(&window, .named("own"));
    try testing.expectEqual(60, own.size);
    try testing.expectEqual(72, own.line_height);
    try testing.expectEqual(6, window.core.groups.spacingOf(own.spacing).letter_spacing);
    try testing.expectEqual(300, rect(&window, .named("own")).w);
    // `rem` measures the root's own size, which the zoom of the root is not in.
    try testing.expectEqual(60, rect(&window, .named("own")).h);
    try testing.expectEqual(300, rect(&window, .named("taken")).w);
    const plain = rect(&window, .named("plain"));
    try testing.expectEqual(.{ 40, 48 }, .{ plain.w, plain.h });
}

test "inherit takes what does nothing on the parent, at the zoom of the element" {
    var window = try open(&box("static", &.{box("placed", &.{})}),
        \\.static { left: 12px; outline-width: 5px; width: 50px; height: 50px }
        \\.placed { zoom: 2; position: absolute; left: inherit; top: 0; outline-style: solid; outline-width: inherit; width: 5px; height: 5px }
    );
    defer window.deinit();
    try testing.expectEqual(24, rect(&window, .named("placed")).x);
    try testing.expectEqual(10, computed(&window, .named("placed")).rare(.layers).outline_width);
}

test "zoom multiplies the length that raises a box in its line, and an inherited one" {
    const VerticalAlign = @import("../../layout/inline.zig").VerticalAlign;
    var window = try open(&box("outer", &.{ box("own", &.{}), box("taken", &.{}), box("share", &.{}) }),
        \\.outer { vertical-align: 5px; display: inline-block }
        \\.own { zoom: 2; vertical-align: -10px }
        \\.taken { zoom: 2; vertical-align: inherit }
        \\.share { zoom: 2; vertical-align: 50% }
    );
    defer window.deinit();
    try testing.expectEqual(VerticalAlign.length(-20), computed(&window, .named("own")).vertical_align);
    try testing.expectEqual(VerticalAlign.length(10), computed(&window, .named("taken")).vertical_align);
    try testing.expectEqual(VerticalAlign.percent(50), computed(&window, .named("share")).vertical_align);
}

test "a table inherits border-spacing and border-collapse through what is no table" {
    var window = try open(&box("spaced", &.{box("between", &.{ box("table", &.{}), box("own", &.{}), box("twice", &.{}) })}),
        \\.spaced { border-spacing: 7px 3px; border-collapse: collapse }
        \\.table, .own, .twice { display: table }
        \\.own { border-spacing: 1px; border-collapse: separate }
        \\.twice { zoom: 2 }
    );
    defer window.deinit();
    const taken = computed(&window, .named("table")).rare(.table);
    try testing.expectEqual(style.BorderSpacing{ .horizontal = 7, .vertical = 3 }, taken.border_spacing);
    try testing.expectEqual(.collapse, taken.border_collapse);
    const own = computed(&window, .named("own")).rare(.table);
    try testing.expectEqual(1, own.border_spacing.?.horizontal);
    try testing.expectEqual(.separate, own.border_collapse);
    try testing.expectEqual(14, computed(&window, .named("twice")).rare(.table).border_spacing.?.horizontal);
    try testing.expectEqual(null, computed(&window, .named("between")).rare(.table).border_spacing);
}

test "a container query and its units read a container in its own pixels, not the zoomed ones" {
    var window = try open(&.{ .children = &.{
        box("around", &.{box("container", &.{ box("wide", &.{}), box("tenth", &.{}) })}),
    } },
        \\.around { zoom: 2 }
        \\.container { zoom: 1.5; container-type: inline-size; width: 100px; height: 60px }
        \\.wide { width: 50px; height: 4px }
        \\@container (width > 120px) { .wide { width: 7px } }
        \\.tenth { width: 10cqw; height: 4px }
    );
    defer window.deinit();
    try testing.expectEqual(300, rect(&window, .named("container")).w);
    try testing.expectEqual(150, rect(&window, .named("wide")).w);
    try testing.expectEqual(30, rect(&window, .named("tenth")).w);
}
