//! A window built from an outline, for the tests: its elements and texts in
//! declaration order, each line with its depth, what it declares, and a name
//! a test finds it by, and a slot's one line inside the first element of the
//! view it mounts. `expect` checks the names a sheet's last selector matches,
//! and that the index finds each as checking the selector whole does.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testing = std.testing;
const Index = @import("Index.zig");
const Input = @import("Input.zig");
const Matched = @import("Matched.zig");
const check = @import("check.zig");
const namespaces = @import("namespaces.zig");
const Sheet = @import("../Sheet.zig");
const tree = @import("../tree.zig");
const Tape = @import("../../Tape.zig");
const Ui = @import("../../Ui.zig");
const style = @import("../../style.zig");
const TestWindow = @import("../../testing.zig").Window;
const Outline = @This();

window: *TestWindow,
lines: []const Line,
/// The element or text of each line.
elements: []tree.Element,

pub const Line = struct {
    depth: u8,
    name: []const u8 = "",
    tag: []const u8 = "",
    id: []const u8 = "",
    classes: []const []const u8 = &.{},
    /// The custom states it declares, as `:state()` names them.
    custom_states: []const []const u8 = &.{},
    attributes: []const [2][]const u8 = &.{},
    /// The namespace it declares that it is in, which is none when empty.
    namespace: ?[]const u8 = null,
    /// Its attributes in a namespace: the namespace, the name and the value.
    namespaced_attributes: []const [3][]const u8 = &.{},
    states: Tape.Selectable.States = .empty,
    /// A text in place of an element.
    text: ?[]const u8 = null,
    /// Whether it is a slot, whose one line inside is the first element of
    /// the view it mounts.
    is_slot: bool = false,
};

pub fn init(gpa: Allocator, lines: []const Line) !Outline {
    const window = try gpa.create(TestWindow);
    errdefer gpa.destroy(window);
    window.* = try .init(gpa, testing.io, View, .{ .lines = lines, .root = 0 }, .{});
    errdefer window.deinit();
    try window.frame();
    const elements = try gpa.alloc(tree.Element, lines.len);
    var len: usize = 0;
    collect(&window.core, 0, elements, &len);
    try testing.expectEqual(lines.len, len);
    return .{ .window = window, .lines = lines, .elements = elements };
}

pub fn deinit(outline: *Outline, gpa: Allocator) void {
    gpa.free(outline.elements);
    outline.window.deinit();
    gpa.destroy(outline.window);
    outline.* = undefined;
}

/// The element of the line named `name`.
pub fn find(outline: *const Outline, name: []const u8) tree.Element {
    for (outline.lines, outline.elements) |line, element| {
        if (std.mem.eql(u8, line.name, name)) return element;
    }
    std.debug.panic("no line is named {s}", .{name});
}

/// Fails unless the last selector of `source` matches the elements named
/// `expected`, in the order of the lines, and no other, with nothing
/// hovered, active or focused. An element with no name is `?`.
pub fn expect(outline: *const Outline, source: [:0]const u8, expected: []const []const u8) !void {
    return outline.expectInput(source, &Input.none, expected);
}

/// Fails unless the last selector of `source` matches the elements named
/// `expected` while the pointer and the keyboard do what `input` says.
pub fn expectInput(outline: *const Outline, source: [:0]const u8, input: *const Input, expected: []const []const u8) !void {
    const gpa = testing.allocator;
    var sheet = try Sheet.parse(gpa, source, null);
    defer sheet.deinit(gpa);
    var index: Index = try .init(gpa, &sheet);
    defer index.deinit(gpa);
    var matched: Matched = .{};
    defer matched.deinit(gpa);
    // The lists are `input`'s, which the matched gives back before it goes.
    matched.input = input.*;
    defer matched.input = .{};
    const core = &outline.window.core;
    try matched.refresh(gpa, core, &index);
    const entry: u32 = @intCast(index.entries.len - 1);

    var context: check.Context = .init(core, &index);
    context.input = input;
    var found: std.ArrayList([]const u8) = .empty;
    defer found.deinit(gpa);
    for (outline.lines, outline.elements) |line, element| {
        if (line.text != null) continue;
        const times = std.mem.countScalar(u32, matched.rulesOf(element), entry);
        if (times > 1) {
            std.debug.print("{s}: {s} has the entry {d} times\n", .{ source, line.name, times });
            return error.TestUnexpectedResult;
        }
        const is_kept = times == 1;
        if (is_kept != context.matchesEntry(entry, element)) {
            std.debug.print("{s}: the index and the check disagree on {s}\n", .{ source, line.name });
            return error.TestUnexpectedResult;
        }
        // The cascade applies a kept entry while its element matches the
        // user action pseudo-classes it leaves to it.
        const is_found = is_kept and index.entries[entry].requires.subsetOf(input.of(element));
        if (is_found != context.matchesEntryNow(entry, element)) {
            std.debug.print("{s}: the cascade and the check disagree on {s}\n", .{ source, line.name });
            return error.TestUnexpectedResult;
        }
        if (is_found) try found.append(gpa, if (line.name.len == 0) "?" else line.name);
    }
    const is_same = found.items.len == expected.len and for (found.items, expected) |name, wanted| {
        if (!std.mem.eql(u8, name, wanted)) break false;
    } else true;
    if (!is_same) {
        std.debug.print("{s}: matched", .{source});
        for (found.items) |name| std.debug.print(" {s}", .{name});
        std.debug.print(", expected", .{});
        for (expected) |name| std.debug.print(" {s}", .{name});
        std.debug.print("\n", .{});
        return error.TestUnexpectedResult;
    }
}

/// Puts the element or text of each line of view `index` into `out`, and
/// those of each view it mounts after its slot, which is the order of the
/// lines.
fn collect(core: *const @import("../../Window.zig"), index: u32, out: []tree.Element, len: *usize) void {
    const nodes = core.views.items(.tape)[index].nodes.slice();
    for (0..nodes.len) |i| {
        const node: u32 = @intCast(i);
        out[len.*] = .{ .view = index, .node = node };
        len.* += 1;
        if (nodes.items(.kind)[node] == .slot) collect(core, nodes.items(.payload)[node], out, len);
    }
}

/// A view that declares the line at `root` and those inside it.
const View = struct {
    pub const Props = struct {
        lines: []const Line,
        root: u32,
    };

    pub fn render(_: *View, ui: *Ui, props: Props) !void {
        declare(ui, props.lines, props.root);
    }

    fn declare(ui: *Ui, lines: []const Line, at: u32) void {
        const line = lines[at];
        if (line.text) |text| return ui.write(text, .{});
        var classes: [8]Tape.Class = undefined;
        for (line.classes, 0..) |class, i| classes[i] = .fromName(class);
        for (line.custom_states, line.classes.len..) |state, i| classes[i] = Tape.custom_state.fromName(state);
        var classes_len = line.classes.len + line.custom_states.len;
        if (line.namespace) |name| {
            classes[classes_len..][0..2].* = .{ namespaces.declared, namespaces.classOf(name) };
            classes_len += 2;
        }
        var attributes: [8]style.Attribute = undefined;
        for (line.attributes, 0..) |attribute, i| attributes[i] = .{ .name = .fromName(attribute[0]), .value = attribute[1] };
        var attributes_len = line.attributes.len;
        for (line.namespaced_attributes) |attribute| {
            attributes[attributes_len] = .{ .name = namespaces.attributeName(attribute[0], attribute[1]), .value = attribute[2] };
            attributes[attributes_len + 1] = .{ .name = namespaces.anyAttributeName(attribute[1]), .value = attribute[2] };
            attributes_len += 2;
        }
        const box: style.Box = .{
            .id = if (line.id.len == 0) .none else Index.idFromName(line.id),
            .tag = if (line.tag.len == 0) .none else .fromName(line.tag),
            .classes = classes[0..classes_len],
            .attributes = attributes[0..attributes_len],
            .states = line.states,
        };
        if (line.is_slot) {
            _ = ui.mount(View, .{ .lines = lines, .root = at + 1 }, box);
            return;
        }
        const node = ui.open(box);
        defer ui.close(node);
        var child = at + 1;
        while (child < lines.len and lines[child].depth > line.depth) : (child = past(lines, child)) declare(ui, lines, child);
    }

    /// The line after the last one inside line `at`.
    fn past(lines: []const Line, at: u32) u32 {
        var next = at + 1;
        while (next < lines.len and lines[next].depth > lines[at].depth) next += 1;
        return next;
    }
};
