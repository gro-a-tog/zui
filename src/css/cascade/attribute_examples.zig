//! `attr()` in the value of any property (css-values-5 §attr-notation), as
//! tests that cascade a sheet read at run time over a window's tree.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const namespaces = @import("../match/namespaces.zig");
const examples = @import("examples.zig");
const Element = examples.Element;
const classes = examples.classes;
const computed = examples.computed;
const open = examples.open;

/// A box named `id` of the class `a` with one attribute, `name`.
fn having(comptime id: []const u8, comptime name: []const u8, comptime value: []const u8) Element {
    return comptime .{ .box = .{ .id = .named(id), .classes = classes(&.{"a"}), .attributes = &.{.{ .name = .named(name), .value = value }} } };
}

fn widthOf(window: anytype, comptime id: []const u8) style.Sizing {
    return computed(window, .named(id)).width;
}

fn fixed(value: f32) style.Sizing {
    return .{ .fixed = value };
}

fn px(value: f32) style.Length {
    return .{ .fixed = value };
}

test "attr() reads an attribute as the type it names, and its fallback where that fails" {
    var window = try open(&.{ .children = &.{
        having("length", "data-w", "20px"),
        having("sum", "data-w", " calc(1px + 2px) "),
        having("color", "data-w", "red"),
        having("open", "data-w", "calc(1px"),
        having("number", "data-n", "30"),
        having("percent", "data-n", "30%"),
        .{ .box = .{ .id = .named("without"), .classes = classes(&.{"a"}) } },
    } },
        \\.a { width: attr(data-w type(<length>), 5px); height: attr(data-n px, 6px); min-width: attr(data-w type(<length>)); max-width: max(attr(data-n px, attr(data-w type(<length>), 7px)), 1px) }
    );
    defer window.deinit();
    try testing.expectEqual(fixed(20), widthOf(&window, "length"));
    try testing.expectEqual(fixed(3), widthOf(&window, "sum"));
    try testing.expectEqual(fixed(5), widthOf(&window, "color"));
    try testing.expectEqual(fixed(5), widthOf(&window, "open"));
    try testing.expectEqual(fixed(5), widthOf(&window, "without"));
    try testing.expectEqual(fixed(30), computed(&window, .named("number")).height);
    try testing.expectEqual(fixed(6), computed(&window, .named("percent")).height);
    // With no fallback the property is invalid at computed-value time.
    try testing.expectEqual(computed(&window, .named("without")).min_width, computed(&window, .named("color")).min_width);
    try testing.expectEqual(px(20), computed(&window, .named("length")).max_width);
    try testing.expectEqual(px(30), computed(&window, .named("number")).max_width);
    try testing.expectEqual(px(7), computed(&window, .named("without")).max_width);
}

test "attr() in a custom property reads the element that declares it" {
    const inner: Element = .{ .box = .{ .id = .named("inner"), .classes = classes(&.{"inner"}), .attributes = &.{.{ .name = .named("data-w"), .value = "9px" }} } };
    var window = try open(&.{ .children = &.{
        .{ .box = .{ .classes = classes(&.{"outer"}), .attributes = &.{.{ .name = .named("data-w"), .value = "20px" }} }, .children = &.{inner} },
    } },
        \\.outer { --w: attr(data-w type(<length>)); --lost: attr(data-x type(*)) }
        \\.inner { width: var(--w); height: var(--lost, 4px) }
    );
    defer window.deinit();
    try testing.expectEqual(fixed(20), widthOf(&window, "inner"));
    try testing.expectEqual(fixed(4), computed(&window, .named("inner")).height);
}

test "attr() finds an attribute of the namespace its prefix names" {
    const name = namespaces.attributeName("urn:x", "w");
    var window = try open(&.{ .children = &.{
        .{ .box = .{ .id = .named("in"), .classes = classes(&.{"a"}), .attributes = &.{.{ .name = name, .value = "20px" }} } },
        having("out", "w", "30px"),
    } },
        \\@namespace x "urn:x";
        \\.a { width: attr(x|w type(*), 5px); height: attr(y|w type(*), 6px); min-width: attr(|w type(<length>), 7px) }
    );
    defer window.deinit();
    try testing.expectEqual(fixed(20), widthOf(&window, "in"));
    try testing.expectEqual(fixed(5), widthOf(&window, "out"));
    try testing.expectEqual(fixed(6), computed(&window, .named("out")).height);
    try testing.expectEqual(px(7), computed(&window, .named("in")).min_width);
    try testing.expectEqual(px(30), computed(&window, .named("out")).min_width);
}
