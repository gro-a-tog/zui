//! The element tree that selectors read, across every view of a window. A
//! slot is the parent of the first element of the view it mounts, so the
//! views' tapes join into one tree. A text is no element to selectors, nor
//! is a box that `::before` or `::after` generates (css-pseudo-4), and the
//! walks and sibling counts pass over both.

const std = @import("std");
const builtin = @import("builtin");
const assert = std.safety.assert;
const options = @import("debug_options");
const Tape = @import("../Tape.zig");
const view = @import("../view.zig");
const Generated = @import("cascade/Generated.zig");
const Core = @import("../Window.zig");
const Rows = std.MultiArrayList(view.Record);

/// An element of a window: an element of the tape of one of its views.
pub const Element = struct {
    /// The view, as an index into the window's views.
    view: u32,
    /// The element, as an index into that view's tape.
    node: u32,
};

/// Whether the build sees through a box whose tag is `anonymous`, whose
/// children stand in its place to selectors. The runner of
/// web-platform-tests is built with it, and declares such a box around the
/// inline content between two blocks, where a browser has an anonymous
/// block (CSS 2.2 §9.2.1.1), and around a page's root that does not fill the
/// window. No program pays for it.
pub const has_anonymous = options.anonymous_boxes or builtin.is_test;

pub const anonymous: Tape.Tag = .named("zui-anonymous");

/// Whether no selector sees the box at `node` of `tape`.
pub inline fn isAnonymous(tape: *const Tape, node: u32) bool {
    return has_anonymous and tape.nodes.items(.kind)[node] == .box and tape.declaredBy(node).tag == anonymous;
}

/// The element around the one at `node` of `tape` to selectors, or `node`
/// for one that no element of the tape is around.
pub inline fn parentNode(tape: *const Tape, parents: []const u32, node: u32) u32 {
    var up = parents[node];
    if (has_anonymous) while (isAnonymous(tape, up)) {
        if (parents[up] == up) return node;
        up = parents[up];
    };
    return up;
}

/// The element that a walk over siblings meets after the one at `node`.
pub inline fn nodeAfter(tape: *const Tape, ends: []const u32, node: u32) u32 {
    return if (isAnonymous(tape, node)) node + 1 else ends[node];
}

/// What `element` declares for selectors. The slices are good until its
/// view renders again.
pub fn declaredBy(core: *const Core, element: Element) Tape.Declared {
    return core.views.items(.tape)[element.view].declaredBy(element.node);
}

/// The element that `element` is declared inside, or, for the first element
/// of a view, the slot that mounts the view. Null for the first element of
/// the window's root view, which is the root of the tree.
pub fn parent(core: *const Core, element: Element) ?Element {
    return parentIn(core.views.slice(), element);
}

fn parentIn(views: Rows.Slice, element: Element) ?Element {
    const tape = &views.items(.tape)[element.view];
    const up = parentNode(tape, tape.nodes.items(.parent), element.node);
    if (up != element.node) return .{ .view = element.view, .node = up };
    if (element.view == Core.root) return null;
    return .{ .view = views.items(.parent)[element.view], .node = views.items(.slot)[element.view] };
}

/// Walks out from an element to the root of the tree: through the elements
/// it is declared inside, the slot that mounts its view, and on through the
/// views above. The element itself is not among them.
pub const Ancestors = struct {
    views: Rows.Slice,
    /// The element whose parent comes next, or null once the walk is over.
    at: ?Element,

    pub fn init(core: *const Core, element: Element) Ancestors {
        return .{ .views = core.views.slice(), .at = element };
    }

    /// Returns the next element out, or null past the root.
    pub fn next(ancestors: *Ancestors) ?Element {
        const at = ancestors.at orelse return null;
        ancestors.at = parentIn(ancestors.views, at);
        return ancestors.at;
    }
};

/// The nearest sibling declared after `element` that is no text, or null
/// when none is.
pub fn nextSibling(core: *const Core, element: Element) ?Element {
    const tape = &core.views.items(.tape)[element.view];
    const nodes = tape.nodes.slice();
    const parents = nodes.items(.parent);
    const ends = nodes.items(.end);
    const kinds = nodes.items(.kind);
    const up = parentNode(tape, parents, element.node);
    // The first element of a view is the only child of its slot.
    if (up == element.node) return null;
    var at = ends[element.node];
    while (at < ends[up]) : (at = nodeAfter(tape, ends, at)) {
        if (kinds[at] == .text or isAnonymous(tape, at)) continue;
        if (ends[at] == ends[up] and generates(core) and isGenerated(nodes, at)) return null;
        return .{ .view = element.view, .node = at };
    }
    return null;
}

/// Whether the element at `node` of `nodes` is a box that `::before`,
/// `::after` or `::marker` generates.
pub fn isGenerated(nodes: std.MultiArrayList(Tape.Element).Slice, node: u32) bool {
    return Tape.generatedOf(nodes, node) != null;
}

/// Whether the element at `node` of `nodes` is a box inside a generated box:
/// that of the line that holds its pictures, or one of the pictures.
pub fn isInGenerated(nodes: std.MultiArrayList(Tape.Element).Slice, node: u32) bool {
    const up = nodes.items(.parent)[node];
    if (nodes.items(.kind)[node] != .box or up == node) return false;
    return isGenerated(nodes, up) or isGenerated(nodes, nodes.items(.parent)[up]);
}

/// The element that `element` is generated for, where `::before`,
/// `::after` or `::marker` generates it, or else `element`
/// (css-pseudo-4 §generated-content).
pub fn originating(core: *const Core, element: Element) Element {
    const nodes = core.views.items(.tape)[element.view].nodes.slice();
    return if (isGenerated(nodes, element.node)) .{ .view = element.view, .node = nodes.items(.parent)[element.node] } else element;
}

/// Whether the window's sheet makes boxes for `::before` or `::after`, so
/// that its tapes may hold one. A window whose sheet makes none pays only
/// this test.
fn generates(core: *const Core) bool {
    const styles = core.styles orelse return false;
    return !styles.rules.index.generated.isEmpty();
}

/// Whether the child at `node` of the element at `up` is a box that
/// `::marker` or `::before` makes: they come first, or after the anchor
/// text that a paragraph declares first, the marker and its text before
/// the box of `::before`.
fn isGeneratedFirst(core: *const Core, nodes: std.MultiArrayList(Tape.Element).Slice, up: u32, node: u32) bool {
    return node <= up + Generated.Plan.first_reach and generates(core) and isGenerated(nodes, node);
}

/// The nearest sibling declared before `element` that is no text, or null
/// when none is.
pub fn previousSibling(core: *const Core, element: Element) ?Element {
    const tape = &core.views.items(.tape)[element.view];
    const nodes = tape.nodes.slice();
    const parents = nodes.items(.parent);
    const kinds = nodes.items(.kind);
    const up = parentNode(tape, parents, element.node);
    if (up == element.node) return null;
    var at = element.node;
    while (at - 1 != up) {
        // What was declared just before `at` is its previous sibling or the
        // last element inside that sibling.
        var before = at - 1;
        while (parentNode(tape, parents, before) != up) before = parents[before];
        if (kinds[before] != .text and !isAnonymous(tape, before)) {
            if (isGeneratedFirst(core, nodes, up, before)) return null;
            return .{ .view = element.view, .node = before };
        }
        at = before;
    }
    return null;
}

/// Where an element stands among its siblings that are no text, as
/// `:nth-child()` and `:nth-last-child()` count.
pub const Position = struct {
    /// Counted from 1 at the first sibling.
    index: u32,
    /// How many siblings there are, the element among them.
    count: u32,

    /// Counted from 1 at the last sibling.
    pub fn fromEnd(position: Position) u32 {
        return position.count - position.index + 1;
    }
};

/// The place of `element`, which is no text, among its siblings, counted
/// afresh. A walk that asks about several siblings keeps a `Siblings`.
pub fn positionOf(core: *const Core, element: Element) Position {
    var siblings: Siblings = .init(core, element);
    return siblings.positionOf(core, element);
}

/// The siblings of an element, counted once, and a cursor that finds the
/// place of each. Asked in declaration order, the cursor steps once per
/// sibling. Asked about an earlier one, it starts again from the first.
pub const Siblings = struct {
    view: u32,
    /// The first of them, which may be a text. For the first element of a
    /// view, the element itself, which is an only child.
    first: u32,
    /// How many of them are no text.
    count: u32,
    /// The sibling the cursor is at, and how many before it are no text,
    /// less one where the first of them is the box that `::before`
    /// generates, which is no element. The count wraps there, and `start`
    /// is where it starts.
    cursor: u32,
    before: u32,
    start: u32 = 0,

    /// Counts the siblings of `element`, itself among them. Inline, as the
    /// matching of `:nth-child()` counts them for each parent.
    pub inline fn init(core: *const Core, element: Element) Siblings {
        const tape = &core.views.items(.tape)[element.view];
        const nodes = tape.nodes.slice();
        const parents = nodes.items(.parent);
        const ends = nodes.items(.end);
        const kinds = nodes.items(.kind);
        const up = parentNode(tape, parents, element.node);
        const first = if (up == element.node) up else up + 1;
        // The first element of a view is its own parent, so this is its end.
        const end = ends[up];
        var count: u32 = 0;
        var at = first;
        while (at < end) : (at = nodeAfter(tape, ends, at)) {
            if (kinds[at] != .text and !isAnonymous(tape, at)) count += 1;
        }
        var siblings: Siblings = .{ .view = element.view, .first = first, .count = count, .cursor = first, .before = 0 };
        if (generates(core)) siblings.leaveOutGenerated(nodes, element.node, up);
        return siblings;
    }

    /// Leaves out of the count the boxes that `::marker`, `::before` and
    /// `::after` generate among the siblings of the element at `node`, all
    /// inside the one at `up`: the first two that are no text, and the last.
    /// Out of line, as few sheets make one.
    noinline fn leaveOutGenerated(siblings: *Siblings, nodes: std.MultiArrayList(Tape.Element).Slice, node: u32, up: u32) void {
        if (up == node) return;
        const boxes = Tape.generatedBoxes(nodes, up);
        for ([_]Tape.Generated{ .marker, .before }) |leading| {
            if (boxes[@backingInt(leading)]) |box| if (box != node) {
                siblings.count -= 1;
                siblings.start -%= 1;
                siblings.before = siblings.start;
            };
        }
        if (boxes[@backingInt(Tape.Generated.after)]) |after| if (after != node) {
            siblings.count -= 1;
        };
    }

    /// Whether `element` is one of these siblings.
    pub fn has(siblings: Siblings, core: *const Core, element: Element) bool {
        if (element.view != siblings.view) return false;
        const tape = &core.views.items(.tape)[element.view];
        const up = parentNode(tape, tape.nodes.items(.parent), element.node);
        return (if (up == element.node) up else up + 1) == siblings.first;
    }

    /// The place of `element`, which is one of these siblings and no text.
    pub fn positionOf(siblings: *Siblings, core: *const Core, element: Element) Position {
        assert(siblings.has(core, element));
        const tape = &core.views.items(.tape)[element.view];
        const nodes = tape.nodes.slice();
        const ends = nodes.items(.end);
        const kinds = nodes.items(.kind);
        assert(kinds[element.node] != .text);
        if (element.node < siblings.cursor) {
            siblings.cursor = siblings.first;
            siblings.before = siblings.start;
        }
        while (siblings.cursor < element.node) : (siblings.cursor = nodeAfter(tape, ends, siblings.cursor)) {
            if (kinds[siblings.cursor] != .text and !isAnonymous(tape, siblings.cursor)) siblings.before +%= 1;
        }
        assert(siblings.cursor == element.node);
        return .{ .index = siblings.before +% 1, .count = siblings.count };
    }
};

const testing = std.testing;
const Ui = @import("../Ui.zig");
const TestWindow = @import("../testing.zig").Window;

/// The element at `node` of the root view's tape.
fn rootElement(node: u32) Element {
    return .{ .view = Core.root, .node = node };
}

/// The view that the slot at `node` of view `index` mounts.
fn mountedAt(core: *const Core, index: u32, node: u32) u32 {
    const nodes = core.views.items(.tape)[index].nodes.slice();
    assert(nodes.items(.kind)[node] == .slot);
    return nodes.items(.payload)[node];
}

/// A form around a box that declares nothing, a text, then a box for each
/// of attributes, states and a tag alone, and a slot with a class.
const Form = struct {
    pub const Props = struct { label: []const u8 };

    pub fn render(_: *Form, ui: *Ui, props: Props) !void {
        const form = ui.open(.{ .tag = .named("form"), .classes = &.{ .named("card"), .named("raised") } });
        defer ui.close(form);
        ui.close(ui.open(.{ .width = .fill }));
        ui.write("Name", .{});
        ui.close(ui.open(.{ .attributes = &.{ .{ .name = .named("type"), .value = "text" }, .{ .name = .named("aria-label"), .value = props.label } } }));
        ui.close(ui.open(.{ .states = .init(.{ .disabled = true, .placeholder_shown = true }) }));
        ui.close(ui.open(.{ .tag = .named("input") }));
        _ = ui.mount(Leaf, .{}, .{ .classes = &.{.named("slot")} });
    }
};

/// The nodes of `Form` that declare something, in declaration order.
const form_records = [_]u32{ 0, 3, 4, 5, 6 };

/// A view of one element with the tag `leaf`.
const Leaf = struct {
    pub const Props = struct {};

    pub fn render(_: *Leaf, ui: *Ui, _: Props) !void {
        ui.close(ui.open(.{ .tag = .named("leaf") }));
    }
};

test "an element keeps what it declares for selectors, and one that declares nothing has no record" {
    var label: [5]u8 = "first".*;
    var window: TestWindow = try .init(testing.allocator, testing.io, Form, .{ .label = &label }, .{});
    defer window.deinit();
    try window.frame();
    // The tape holds a copy of each value, so the app may change its own.
    label = "other".*;

    const core = &window.core;
    const tape = core.tapeOf(Core.root);
    try testing.expectEqual(form_records.len, tape.selectables.items.len);
    for (form_records, tape.selectables.items) |node, record| try testing.expectEqual(node, record.node);

    const form = declaredBy(core, rootElement(0));
    try testing.expectEqual(Tape.Tag.named("form"), form.tag);
    try testing.expectEqualSlices(Tape.Class, &.{ .named("card"), .named("raised") }, form.classes);
    try testing.expect(form.hasClass(.named("raised")));
    try testing.expect(!form.hasClass(.named("slot")));
    try testing.expectEqual(0, form.attributes.len);
    try testing.expect(form.states.eql(.empty));

    try testing.expectEqual(null, tape.selectableOf(1));
    try testing.expectEqual(null, tape.selectableOf(2));
    try testing.expectEqual(Tape.Declared{}, declaredBy(core, rootElement(1)));

    const field = declaredBy(core, rootElement(3));
    try testing.expectEqual(Tape.Tag.none, field.tag);
    try testing.expectEqual(0, field.classes.len);
    try testing.expectEqualStrings("text", field.attribute(.named("type")).?);
    try testing.expectEqualStrings("first", field.attribute(.named("aria-label")).?);
    try testing.expectEqual(null, field.attribute(.named("value")));

    const states = declaredBy(core, rootElement(4)).states;
    try testing.expect(states.eql(.init(.{ .disabled = true, .placeholder_shown = true })));
    try testing.expect(!states.contains(.checked));
    try testing.expectEqual(Tape.Tag.named("input"), declaredBy(core, rootElement(5)).tag);

    try testing.expect(declaredBy(core, rootElement(6)).hasClass(.named("slot")));
    const leaf: Element = .{ .view = mountedAt(core, Core.root, 6), .node = 0 };
    try testing.expectEqual(Tape.Tag.named("leaf"), declaredBy(core, leaf).tag);
}

test "a body that runs again declares its records afresh" {
    var label: [5]u8 = "first".*;
    var window: TestWindow = try .init(testing.allocator, testing.io, Form, .{ .label = &label }, .{});
    defer window.deinit();
    try window.frame();
    label = "other".*;
    window.invalidate();
    try window.frame();

    const tape = window.core.tapeOf(Core.root);
    try testing.expectEqual(form_records.len, tape.selectables.items.len);
    try testing.expectEqual(3, tape.classes.items.len);
    try testing.expectEqual(2, tape.attributes.items.len);
    try testing.expectEqualStrings("other", declaredBy(&window.core, rootElement(3)).attribute(.named("aria-label")).?);
}

/// A box that declares a class and an attribute while `declares` says so.
const Toggle = struct {
    pub const Props = struct { declares: *const bool };

    pub fn render(_: *Toggle, ui: *Ui, props: Props) !void {
        if (props.declares.*) {
            ui.close(ui.open(.{ .classes = &.{.named("on")}, .attributes = &.{.{ .name = .named("data-state"), .value = "on" }} }));
        } else {
            ui.close(ui.open(.{}));
        }
    }
};

test "a body that stops declaring leaves no record, and one that starts again declares afresh" {
    var declares = true;
    var window: TestWindow = try .init(testing.allocator, testing.io, Toggle, .{ .declares = &declares }, .{});
    defer window.deinit();
    try window.frame();
    const core = &window.core;
    try testing.expect(declaredBy(core, rootElement(0)).hasClass(.named("on")));

    declares = false;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(0, core.tapeOf(Core.root).selectables.items.len);
    try testing.expectEqual(Tape.Declared{}, declaredBy(core, rootElement(0)));

    declares = true;
    window.invalidate();
    try window.frame();
    const tape = core.tapeOf(Core.root);
    try testing.expectEqual(1, tape.classes.items.len);
    try testing.expectEqual(1, tape.attributes.items.len);
    try testing.expectEqualStrings("on", declaredBy(core, rootElement(0)).attribute(.named("data-state")).?);
}

/// A view that mounts itself until `depth` reaches 3. Each has an outer
/// element with the class of its depth, an inner element, and inside that
/// the slot of the next view, or, three deep, an element with the tag
/// `leaf`.
const Nest = struct {
    pub const Props = struct { depth: u32 };

    const levels = [_]Tape.Class{ .named("level0"), .named("level1"), .named("level2"), .named("level3") };

    pub fn render(_: *Nest, ui: *Ui, props: Props) !void {
        const outer = ui.open(.{ .classes = levels[props.depth..][0..1] });
        defer ui.close(outer);
        const inner = ui.open(.{});
        defer ui.close(inner);
        if (props.depth < 3) {
            _ = ui.mount(Nest, .{ .depth = props.depth + 1 }, .{ .id = .named("next"), .tag = .named("slot") });
        } else {
            ui.close(ui.open(.{ .tag = .named("leaf") }));
        }
    }
};

test "the ancestors of an element three views deep reach through each slot to the root" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Nest, .{ .depth = 0 }, .{});
    defer window.deinit();
    try window.frame();
    const core = &window.core;

    var views: [4]u32 = undefined;
    views[0] = Core.root;
    for (views[1..], views[0..3]) |*index, outer| index.* = mountedAt(core, outer, 2);
    const leaf: Element = .{ .view = views[3], .node = 2 };
    try testing.expectEqual(Tape.Tag.named("leaf"), declaredBy(core, leaf).tag);

    // In each view from the leaf's out: the slot of the view below, the
    // inner element and the outer one.
    var expected: [11]Element = undefined;
    var len: usize = 0;
    var depth: usize = views.len;
    while (depth > 0) {
        depth -= 1;
        for ([_]u32{ 2, 1, 0 }) |node| {
            if (depth == 3 and node == 2) continue;
            expected[len] = .{ .view = views[depth], .node = node };
            len += 1;
        }
    }
    var walked: [16]Element = undefined;
    var ancestors: Ancestors = .init(core, leaf);
    var count: usize = 0;
    while (ancestors.next()) |ancestor| : (count += 1) walked[count] = ancestor;
    try testing.expectEqualSlices(Element, &expected, walked[0..count]);
    try testing.expectEqual(null, ancestors.next());

    for (views[1..], views[0..3], 1..) |index, outer, d| {
        try testing.expectEqual(Element{ .view = outer, .node = 2 }, parent(core, .{ .view = index, .node = 0 }).?);
        try testing.expectEqual(Tape.Tag.named("slot"), declaredBy(core, .{ .view = outer, .node = 2 }).tag);
        try testing.expect(declaredBy(core, .{ .view = index, .node = 0 }).hasClass(Nest.levels[d]));
    }
    try testing.expectEqual(null, parent(core, rootElement(0)));
}

/// A row of every kind of element: a box, a box with children of its own,
/// a slot and another box, with texts before, between and after them.
const Row = struct {
    pub const Props = struct {};

    pub fn render(_: *Row, ui: *Ui, _: Props) !void {
        const row = ui.open(.{ .direction = .row });
        defer ui.close(row);
        ui.write("before", .{});
        ui.close(ui.open(.{ .id = .named("a") }));
        {
            const b = ui.open(.{ .id = .named("b") });
            defer ui.close(b);
            ui.close(ui.open(.{}));
            ui.write("inside", .{});
        }
        ui.write("between", .{});
        _ = ui.mount(Leaf, .{}, .{ .id = .named("c") });
        ui.close(ui.open(.{ .id = .named("d") }));
        ui.write("after", .{});
    }
};

/// The elements of `Row` that are children of its row and no text.
const row_children = [_]u32{ 2, 3, 7, 8 };

test "an element's place among its siblings counts from either end and passes over texts" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Row, .{}, .{});
    defer window.deinit();
    try window.frame();
    const core = &window.core;

    for (row_children, 1..) |node, index| {
        const position = positionOf(core, rootElement(node));
        try testing.expectEqual(Position{ .index = @intCast(index), .count = row_children.len }, position);
        try testing.expectEqual(row_children.len + 1 - index, position.fromEnd());
    }

    try testing.expectEqual(rootElement(3), nextSibling(core, rootElement(2)).?);
    try testing.expectEqual(rootElement(7), nextSibling(core, rootElement(3)).?);
    try testing.expectEqual(null, nextSibling(core, rootElement(8)));
    try testing.expectEqual(rootElement(3), previousSibling(core, rootElement(7)).?);
    try testing.expectEqual(null, previousSibling(core, rootElement(2)));
    try testing.expectEqual(null, nextSibling(core, rootElement(4)));
    try testing.expectEqual(null, previousSibling(core, rootElement(4)));
    try testing.expectEqual(Position{ .index = 1, .count = 1 }, positionOf(core, rootElement(4)));

    try testing.expectEqual(Position{ .index = 1, .count = 1 }, positionOf(core, rootElement(0)));
    const leaf: Element = .{ .view = mountedAt(core, Core.root, 7), .node = 0 };
    try testing.expectEqual(Position{ .index = 1, .count = 1 }, positionOf(core, leaf));
    try testing.expectEqual(null, nextSibling(core, leaf));
    try testing.expectEqual(null, previousSibling(core, leaf));
}

test "siblings counted once give the place of each, asked in order or not" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Row, .{}, .{});
    defer window.deinit();
    try window.frame();
    const core = &window.core;

    var siblings: Siblings = .init(core, rootElement(7));
    try testing.expectEqual(row_children.len, siblings.count);
    for (row_children) |node| try testing.expect(siblings.has(core, rootElement(node)));
    try testing.expect(!siblings.has(core, rootElement(0)));
    try testing.expect(!siblings.has(core, rootElement(4)));

    for (row_children, 1..) |node, index| {
        try testing.expectEqual(index, siblings.positionOf(core, rootElement(node)).index);
    }
    var index: usize = row_children.len;
    while (index > 0) : (index -= 1) {
        try testing.expectEqual(index, siblings.positionOf(core, rootElement(row_children[index - 1])).index);
    }
    try testing.expectEqual(3, siblings.positionOf(core, rootElement(7)).index);
    try testing.expectEqual(3, siblings.positionOf(core, rootElement(7)).index);
}

test "a warm frame whose elements declare classes, attributes and states allocates nothing" {
    var label: [5]u8 = "first".*;
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, Form, .{ .label = &label }, .{});
    defer window.deinit();
    try window.frame();
    window.invalidate();
    try window.frame();

    const allocated_bytes = failing.allocated_bytes;
    label = "other".*;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(allocated_bytes, failing.allocated_bytes);
    try testing.expectEqual(1, window.core.stats.views_rendered);
    try testing.expectEqualStrings("other", declaredBy(&window.core, rootElement(3)).attribute(.named("aria-label")).?);
}
