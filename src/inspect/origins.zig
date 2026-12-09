//! Why an element looks as it does: each property of its computed style
//! that something other than zui's defaults set, with what set it, and
//! what that overrode.
//!
//! A property comes from one of four places, in the order the cascade
//! weighs them (css-cascade-5 §cascade-sort): a declaration of the sheet
//! read at run time, which `css/cascade/origin.zig` places by line and
//! selector; a field the element declared in Zig, which a class of a sheet
//! compiled at build time may have put there, and which beats every
//! normal declaration of the sheet (§style-attr); or, for an inherited
//! property that the element leaves, the ancestor it inherits from. A
//! declaration that ranks below the winner is one the winner overrode.
//!
//! A class compiled at build time folds into the element's box in the
//! compiler and leaves no name behind, so the class is found from the
//! compiled sheets the caller hands over: one that sets the property to
//! what the element has, among the classes the element declares for
//! selectors first.
//!
//! Nothing here runs in a frame. An inspector asks for one element when it
//! shows it, into an arena it resets, as std/heap/ArenaAllocator.zig lets
//! a caller throw a batch away at once.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const css_classes = @import("../css/classes.zig");
const origin = @import("../css/cascade/origin.zig");
const Style = @import("../css/cascade/Style.zig");
const Rules = @import("../css/cascade/Rules.zig");
const tree = @import("../css/tree.zig");
const Core = @import("../Window.zig");

/// What set a property.
pub const Origin = union(enum) {
    /// A declaration of the window's sheet.
    sheet: origin.Applied,
    /// A class of a sheet compiled at build time, by its name, which the
    /// element put over its box.
    class: []const u8,
    /// A field the element declared in Zig.
    element,
    /// The ancestor whose value the element inherits, which `explain`
    /// explains in turn.
    inherited: tree.Element,
};

/// One property of an element's computed style, and where it came from.
pub const Explained = struct {
    property: Style.Property,
    origin: Origin,
    /// The declarations of the sheet for the property that rank below the
    /// winner, best first.
    overridden: []const origin.Applied = &.{},
    /// Whether the winner, a declaration of the sheet marked important,
    /// overrode a field the element declared.
    overrides_element: bool = false,
};

pub const Options = struct {
    /// The sheets compiled at build time whose classes the app puts over
    /// its elements' boxes, which name the class a field came from.
    classes: []const *const css_classes.Compiled = &.{},
};

/// Each property of `element`'s computed style that something other than
/// zui's defaults set, in the order of `Style.Property`, with what set it.
/// Everything it returns lives in `arena`.
pub fn explain(arena: Allocator, core: *const Core, element: tree.Element, options: Options) Allocator.Error![]Explained {
    var result: std.ArrayList(Explained) = .empty;
    const own: Own = try .of(arena, core, element);
    var ancestors: std.ArrayList(Own) = .empty;
    for (std.enums.values(Style.Property)) |property| {
        if (try explainOwn(arena, core, &own, property, options)) |found| {
            try result.append(arena, found);
            continue;
        }
        if (!property.isInherited()) continue;
        var at = element;
        var depth: usize = 0;
        while (tree.parent(core, at)) |up| : (depth += 1) {
            at = up;
            if (depth == ancestors.items.len) try ancestors.append(arena, try .of(arena, core, up));
            if (try explainOwn(arena, core, &ancestors.items[depth], property, options) == null) continue;
            try result.append(arena, .{ .property = property, .origin = .{ .inherited = up } });
            break;
        }
    }
    return result.items;
}

/// What set `property` of `element` itself, with no inheritance: what
/// `explain` gives for it when that is no inheritance, or null.
pub fn explainProperty(arena: Allocator, core: *const Core, element: tree.Element, property: Style.Property, options: Options) Allocator.Error!?Explained {
    const own: Own = try .of(arena, core, element);
    return explainOwn(arena, core, &own, property, options);
}

/// What one element declares and what of the sheet applies to it.
const Own = struct {
    element: tree.Element,
    declared: Style,
    applied: []const origin.Applied,

    fn of(arena: Allocator, core: *const Core, element: tree.Element) Allocator.Error!Own {
        var applied: std.ArrayList(origin.Applied) = .empty;
        var declared: Style = undefined;
        if (core.styles) |styles| {
            try origin.appliedTo(arena, &applied, styles, core, element);
            declared = try styles.bodyDeclared(core, arena, element);
        } else {
            declared = try Style.declared(arena, &core.views.items(.tape)[element.view], element.node);
        }
        return .{ .element = element, .declared = declared, .applied = applied.items };
    }

    /// The declarations of the sheet for `property`, best first.
    fn appliedOf(own: *const Own, property: Style.Property) []const origin.Applied {
        var start: usize = 0;
        while (start < own.applied.len and own.applied[start].property != property) start += 1;
        var end = start;
        while (end < own.applied.len and own.applied[end].property == property) end += 1;
        return own.applied[start..end];
    }
};

fn explainOwn(arena: Allocator, core: *const Core, own: *const Own, property: Style.Property, options: Options) Allocator.Error!?Explained {
    const applied = own.appliedOf(property);
    const is_set = !own.declared.eqlProperty(&Style.agent, property);
    if (applied.len != 0) {
        const winner = applied[0];
        // An element's own field holds over every normal declaration.
        if (!is_set or !winner.rank.isBelow(Rules.Rank.attached)) {
            return .{ .property = property, .origin = .{ .sheet = winner }, .overridden = applied[1..], .overrides_element = is_set };
        }
    }
    if (!is_set) return null;
    const by: Origin = if (try classOf(arena, core, own, property, options)) |name| .{ .class = name } else .element;
    return .{ .property = property, .origin = by, .overridden = applied };
}

/// The class of a compiled sheet that sets `property` to what the element
/// declared, among the classes it declares for selectors first, or null.
fn classOf(arena: Allocator, core: *const Core, own: *const Own, property: Style.Property, options: Options) Allocator.Error!?[]const u8 {
    if (options.classes.len == 0) return null;
    const tape = &core.views.items(.tape)[own.element.view];
    const named = tape.declaredBy(own.element.node).classes;
    var fallback: ?[]const u8 = null;
    for (options.classes) |compiled| for (compiled.classes) |class| {
        const set = try styleOf(arena, class.class);
        if (set.eqlProperty(&Style.agent, property) or !set.eqlProperty(&own.declared, property)) continue;
        if (std.mem.findScalar(Tape.Class, named, .fromName(class.name)) != null) return class.name;
        if (fallback == null) fallback = class.name;
    };
    return fallback;
}

/// The style a box with `class` over zui's defaults declares in its
/// columns and decor, as `Ui.append` writes them.
fn styleOf(arena: Allocator, class: css_classes.Class) Allocator.Error!Style {
    const box = (style.Box{}).with(class.box);
    const layout: Tape.Layout = .{
        .direction = box.direction,
        .align_main = box.align_main,
        .align_cross = box.align_cross,
        .width = box.width,
        .height = box.height,
        .padding = box.insets(),
        .gap = box.gap,
        .scroll = box.scroll,
    };
    const paint: Tape.Paint = .{
        .background = box.background,
        .border_color = box.border.color,
        .border_widths = box.border.widths,
        .radius = box.radius,
    };
    const decor: ?Tape.Decor = if (box.hasDecor()) .init(0, box) else null;
    return Style.fromColumns(arena, layout, paint, decor);
}

/// The computed style of `element`, as an inspector shows it: what its
/// columns, decor and records hold, as `Style.declared` reads them, with
/// the inherited properties that they keep no value of, its color, the
/// size and the weight of its font and its line height, as the group that
/// the elements around hand it resolves them. Its rare groups live in
/// `arena`.
pub fn computedOf(arena: Allocator, core: *const Core, element: tree.Element) Allocator.Error!Style {
    const tape = &core.views.items(.tape)[element.view];
    var result = try Style.declared(arena, tape, element.node);
    const resolved = inheritedOf(core, element) orelse return result;
    result.color = resolved.color;
    result.font_size = resolved.size;
    result.font_weight = resolved.font.weight;
    result.line_height = resolved.line_height;
    return result;
}

/// The inherited values that `element` holds: those of the group the
/// window's sheet computed for it, or, with no sheet, what its view was
/// handed with the text properties of each element from its view's root
/// to it put over it, as `inherit.Groups.step` puts them. Null for an
/// element of a view that was handed none yet.
fn inheritedOf(core: *const Core, element: tree.Element) ?style.Inherited.Resolved {
    if (core.styles) |styles| if (styles.groupAt(element.view, element.node)) |group| return core.groups.get(group);
    if (element.view >= core.handed.items.len) return null;
    const tape = &core.views.items(.tape)[element.view];
    return declaredAt(tape, element.node, core.groups.get(core.handed.items[element.view].group));
}

/// `handed` with the text properties of each element of `tape` from its
/// root to `node` put over it.
fn declaredAt(tape: *const Tape, node: u32, handed: style.Inherited.Resolved) style.Inherited.Resolved {
    const parent = tape.nodes.items(.parent)[node];
    const outer = if (parent == node) handed else declaredAt(tape, parent, handed);
    const found = std.sort.binarySearch(Tape.Inherited, tape.inherited.items, node, orderInherited) orelse return outer;
    return outer.with(tape.inherited.items[found].declared);
}

fn orderInherited(node: u32, record: Tape.Inherited) std.math.Order {
    return std.math.order(node, record.node);
}

/// The name CSS gives `property`, as `Style.Property.cssName` writes it.
/// The names come from a table made at build time, since `cssName` with a
/// value known only at run time makes the compiler write every name at
/// once, which takes more branches than its quota allows.
pub fn nameOf(property: Style.Property) []const u8 {
    const names = comptime table: {
        @setEvalBranchQuota(100_000);
        var table: std.enums.EnumArray(Style.Property, []const u8) = .initUndefined();
        for (std.enums.values(Style.Property)) |each| table.set(each, each.cssName());
        break :table table;
    };
    return names.get(property);
}

/// Writes what set a property, as a person reads it: a declaration of the
/// sheet as written with its line and selector, a class, the element's own
/// field, or the ancestor it inherits from.
pub fn writeOrigin(w: *Writer, core: *const Core, by: Origin) Writer.Error!void {
    switch (by) {
        .sheet => |applied| try writeApplied(w, core, applied),
        .class => |name| try w.print("class .{s} (compiled)", .{name}),
        .element => try w.writeAll("the element's own field (Zig)"),
        .inherited => |from| try w.print("inherited from view {d} element {d}", .{ from.view, from.node }),
    }
}

/// Writes a declaration of the window's sheet as `color: red  line 3  .card`.
pub fn writeApplied(w: *Writer, core: *const Core, applied: origin.Applied) Writer.Error!void {
    const styles = core.styles orelse return;
    const sheet = &styles.rules.sheet;
    try w.print("{s}  line {d}  {s}", .{ origin.textOf(sheet, applied.declaration), origin.lineOf(sheet, applied.declaration), origin.selectorOf(sheet, applied.rule) });
}

/// Writes a computed value: a color as `#rrggbb`, a number, a keyword, or
/// the fields of a group.
pub fn writeValue(w: *Writer, value: Style.Value) Writer.Error!void {
    switch (value) {
        inline else => |payload, tag| {
            if (@TypeOf(payload) == void) return w.writeAll(@tagName(tag));
            try writeAny(w, payload);
        },
    }
}

fn writeAny(w: *Writer, x: anytype) Writer.Error!void {
    const T = @TypeOf(x);
    if (T == geometry.Color) return writeColor(w, x);
    switch (@typeInfo(T)) {
        .float, .int => try w.print("{d}", .{x}),
        .bool => try w.writeAll(if (x) "true" else "false"),
        .@"enum" => if (std.enums.tagName(T, x)) |name| try w.writeAll(name) else try w.print("{d}", .{@backingInt(x)}),
        .optional => if (x) |inner| try writeAny(w, inner) else try w.writeAll("none"),
        .pointer => |pointer| if (pointer.size == .slice) try w.print("[{d}]", .{x.len}) else try w.writeAll("(group)"),
        else => try w.print("{any}", .{x}),
    }
}

/// Writes `#rrggbb`, and `#rrggbbaa` for a color that is not opaque.
pub fn writeColor(w: *Writer, color: geometry.Color) Writer.Error!void {
    try w.print("#{x:0>2}{x:0>2}{x:0>2}", .{ color.r, color.g, color.b });
    if (color.a != 255) try w.print("{x:0>2}", .{color.a});
}

const testing = std.testing;
const Harness = @import("../testing/Harness.zig");
const Ui = @import("../Ui.zig");

/// A page whose sheet sets a font size that its card inherits, and a text
/// scope in Zig that its note inherits a color from.
const Page = struct {
    pub const Props = struct {};

    pub fn render(_: *Page, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .id = .named("page"), .classes = &.{.named("page")}, .width = .fill, .height = .fill });
        defer ui.close(page);
        ui.close(ui.open(.{ .id = .named("card"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 10 } }));
    }
};

test "the computed style holds an inherited property's value, which the elements around hand down, beside what set it" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Page, .{}, .{ .size = .{ .w = 200, .h = 100 }, .sheet = ".page { font-size: 21px; color: #123456 }" });
    const core = &driver.window.core;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const found = try driver.find(.{ .id = .named("card") });
    const view = core.by_key.get(found.view).?;
    const keys = core.views.items(.tape)[view].nodes.items(.key);
    const card: tree.Element = .{ .view = view, .node = @intCast(std.mem.findScalar(Tape.Key, keys, found.key).?) };
    const computed = try computedOf(arena.allocator(), core, card);
    try testing.expectEqual(Style.Value{ .length = 21 }, computed.get(.font_size));
    try testing.expectEqual(Style.Value{ .color = .rgb(0x123456) }, computed.get(.color));
    // What `Style.declared` reads keeps no value of either.
    try testing.expectEqual(Style.Value.inherit, (try Style.declared(arena.allocator(), &core.views.items(.tape)[view], card.node)).get(.font_size));
    // The explanation names the element the card inherits it from.
    const explained = try explain(arena.allocator(), core, card, .{});
    var origin_of_size: ?Origin = null;
    for (explained) |one| if (one.property == .font_size) {
        origin_of_size = one.origin;
    };
    try testing.expect(origin_of_size.? == .inherited);

    // With no sheet, it takes what its view was handed, zui's default.
    try driver.window.setSheet(null, null);
    try driver.settle();
    const plain = try computedOf(arena.allocator(), core, card);
    try testing.expectEqual(Style.Value{ .length = 14 }, plain.get(.font_size));
}
