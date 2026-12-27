//! Random trees of views, their styles, a sheet and edits, which a window
//! applies frame by frame and a fresh window builds in one frame: what the
//! two show must be the same, or a cache missed an edit. On a difference,
//! `shrink` reduces the case as delta debugging does, and `Case.format`
//! prints it as Zig for `checkCase`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const geometry = @import("../geometry.zig");
const input = @import("../input.zig");
const schedule = @import("schedule.zig");
const style = @import("../style.zig");
const Record = @import("../scene.zig").Record;
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");
const Window = @import("../testing.zig").Window;

pub const max_nodes = 24;
pub const max_rules = 6;
pub const max_edits = 12;

/// The size of the windows.
pub const size: geometry.Size = .{ .w = 320, .h = 480 };

/// The most frames a window may take to settle.
pub const max_frames = 64;

/// A node of a tree: an element that a view declares, or a slot that mounts
/// a view, which declares the node's children. Each small number picks one
/// of a few values from a table.
pub const Node = struct {
    /// The node it is inside. The first node is the root view's element,
    /// and its own parent.
    parent: u8 = 0,
    kind: Kind = .box,
    /// Whether it declares nothing, nor anything inside it.
    is_gone: bool = false,
    /// Whether it has an id, which keys it by its index, or is keyed by its
    /// place among its siblings.
    has_id: bool = false,
    /// Whether a box lays its children out in a row.
    is_row: bool = false,
    width: u8 = 0,
    padding: u8 = 0,
    gap: u8 = 0,
    background: u8 = 0,
    /// The classes of a box, a bit for each of `a`, `b` and `c`.
    classes: u8 = 0,
    /// The text of a text.
    word: u8 = 0,
    /// The size of a text, where 0 takes the one it inherits.
    text_size: u8 = 0,

    pub const Kind = enum(u8) { box, text, slot };

    pub const widths = [_]style.Sizing{ .auto, .fill, .{ .fixed = 40 }, .{ .fixed = 130 }, .{ .percent = 0.5 } };
    pub const paddings = [_]f32{ 0, 2, 6, 13 };
    pub const gaps = [_]f32{ 0, 3, 8 };
    pub const backgrounds = [_]geometry.Color{ .transparent, .rgb(0x336699), .rgb(0xaa2200), .rgb(0x22aa44), .rgb(0xeeeeee) };
    pub const words = [_][]const u8{ "a", "word", "two words", "a longer line of text", "", "\u{5d0}\u{5d1} ab", "\u{65e5}\u{672c} 12" };
    pub const text_sizes = [_]?f32{ null, 10, 16, 24 };
    pub const class_sets = [8][]const Tape.Class{
        &.{},
        &.{.named("a")},
        &.{.named("b")},
        &.{ .named("a"), .named("b") },
        &.{.named("c")},
        &.{ .named("a"), .named("c") },
        &.{ .named("b"), .named("c") },
        &.{ .named("a"), .named("b"), .named("c") },
    };

    /// What a box or a slot declares, as node `index`.
    fn box(node: Node, index: u8) style.Box {
        return .{
            .id = if (node.has_id) .index(index) else .none,
            .direction = if (node.is_row) .row else .column,
            .width = widths[node.width],
            .padding = .all(paddings[node.padding]),
            .gap = gaps[node.gap],
            .background = backgrounds[node.background],
            .classes = class_sets[node.classes],
        };
    }

    /// How many values each field that an edit sets has.
    fn choices(field: Field) u8 {
        return switch (field) {
            .is_gone, .has_id, .is_row => 2,
            .width => widths.len,
            .padding => paddings.len,
            .gap => gaps.len,
            .background => backgrounds.len,
            .classes => class_sets.len,
            .word => words.len,
            .text_size => text_sizes.len,
        };
    }

    fn set(node: *Node, field: Field, value: u8) void {
        switch (field) {
            inline else => |tag| {
                const name = @tagName(tag);
                @field(node, name) = if (@FieldType(Node, name) == bool) value != 0 else value;
            },
        }
    }
};

/// A field of a node that an edit sets.
pub const Field = enum(u8) { is_gone, has_id, is_row, width, padding, gap, background, classes, word, text_size };

/// A rule of the sheet: a selector and a declaration from tables.
pub const Rule = struct {
    selector: u8 = 0,
    declaration: u8 = 0,
    is_on: bool = true,

    pub const selectors = [_][]const u8{ ".a", ".b", ".c", ".a .b", ".a > .c", ".b.c", ".c:first-child", ".a:last-child" };
    pub const declarations = [_][]const u8{
        "padding: 5px",
        "background: #884400",
        "gap: 4px",
        "width: 60px",
        "flex-direction: row",
        "color: #112233",
        "font-size: 20px",
        "display: none",
        "margin: 3px",
        "direction: rtl",
        "display: block",
        "writing-mode: vertical-rl",
        "writing-mode: vertical-lr",
        "writing-mode: sideways-lr",
        "writing-mode: horizontal-tb",
        "text-orientation: upright",
        "text-orientation: sideways",
        "text-combine-upright: all",
        "display: inline-block",
        "float: left",
    };

    /// The most bytes one takes in the source of a sheet.
    const max_len = longest(&selectors) + longest(&declarations) + " { ; }\n".len;

    fn longest(strings: []const []const u8) usize {
        var max: usize = 0;
        for (strings) |string| max = @max(max, string.len);
        return max;
    }
};

/// An edit of a case.
pub const Edit = union(enum) {
    /// Sets a field of a node, and then renders from the root, or wakes the
    /// view that declares the node.
    set: struct { node: u8, field: Field, value: u8, is_woken: bool = false },
    /// Turns a rule of the sheet on or off.
    toggle: u8,
};

/// A tree, its sheet and the edits to apply to them.
pub const Case = struct {
    nodes: []const Node,
    rules: []const Rule = &.{},
    edits: []const Edit = &.{},

    /// Prints the case as a Zig literal of a `Case`, laid out as `zig fmt`
    /// lays it out, with only the fields that differ from their defaults.
    pub fn format(case: Case, writer: *Io.Writer) Io.Writer.Error!void {
        try writer.writeAll(".{\n    .nodes = &.{\n");
        for (case.nodes) |node| {
            try writer.writeAll("        ");
            try writeFields(writer, node);
            try writer.writeAll(",\n");
        }
        try writer.writeAll("    },\n");
        if (case.rules.len != 0) {
            try writer.writeAll("    .rules = &.{\n");
            for (case.rules) |rule| {
                try writer.writeAll("        ");
                try writeFields(writer, rule);
                try writer.writeAll(",\n");
            }
            try writer.writeAll("    },\n");
        }
        if (case.edits.len != 0) {
            try writer.writeAll("    .edits = &.{\n");
            for (case.edits) |edit| switch (edit) {
                .set => |set| try writer.print("        .{{ .set = .{{ .node = {d}, .field = .{t}, .value = {d}{s} }} }},\n", .{
                    set.node,
                    set.field,
                    set.value,
                    if (set.is_woken) ", .is_woken = true" else "",
                }),
                .toggle => |rule| try writer.print("        .{{ .toggle = {d} }},\n", .{rule}),
            };
            try writer.writeAll("    },\n");
        }
        try writer.writeAll("}");
    }
};

/// Writes `value`, a struct, as `.{ .name = value, ... }` with only the
/// fields that differ from their defaults.
fn writeFields(writer: *Io.Writer, value: anytype) Io.Writer.Error!void {
    const T = @TypeOf(value);
    const default: T = .{};
    try writer.writeAll(".{");
    var count: u32 = 0;
    inline for (@typeInfo(T).@"struct".field_names) |name| {
        const field = @field(value, name);
        if (!std.meta.eql(field, @field(default, name))) {
            try writer.writeAll(if (count == 0) " ." else ", .");
            switch (@typeInfo(@TypeOf(field))) {
                .@"enum" => try writer.print("{s} = .{t}", .{ name, field }),
                else => try writer.print("{s} = {any}", .{ name, field }),
            }
            count += 1;
        }
    }
    try writer.writeAll(if (count == 0) "}" else " }");
}

/// A case that owns its parts, with room to generate and shrink in.
pub const Kept = struct {
    nodes: [max_nodes]Node = undefined,
    node_len: u8 = 0,
    rules: [max_rules]Rule = undefined,
    rule_len: u8 = 0,
    edits: [max_edits]Edit = undefined,
    edit_len: u8 = 0,

    pub fn init(parts: Case) Kept {
        var kept: Kept = .{};
        kept.node_len = @intCast(parts.nodes.len);
        @memcpy(kept.nodes[0..parts.nodes.len], parts.nodes);
        kept.rule_len = @intCast(parts.rules.len);
        @memcpy(kept.rules[0..parts.rules.len], parts.rules);
        kept.edit_len = @intCast(parts.edits.len);
        @memcpy(kept.edits[0..parts.edits.len], parts.edits);
        return kept;
    }

    pub fn case(kept: *const Kept) Case {
        return .{ .nodes = kept.nodes[0..kept.node_len], .rules = kept.rules[0..kept.rule_len], .edits = kept.edits[0..kept.edit_len] };
    }

    /// A random case. The first node is a box, and each node after it is
    /// inside a box or a slot before it.
    pub fn random(r: std.Random) Kept {
        var kept: Kept = .{};
        kept.nodes[0] = .{ .kind = .box, .is_row = r.boolean(), .padding = r.uintLessThan(u8, Node.paddings.len) };
        kept.node_len = 2 + r.uintLessThan(u8, max_nodes - 1);
        for (kept.nodes[1..kept.node_len], 1..) |*node, i| {
            var parent = r.uintLessThan(u8, @intCast(i));
            while (kept.nodes[parent].kind == .text) parent = kept.nodes[parent].parent;
            const roll = r.uintLessThan(u8, 10);
            node.* = .{ .parent = parent, .kind = if (roll < 4) .text else if (roll < 8) .box else .slot };
            inline for (comptime std.enums.values(Field)) |field| {
                const odds: u8 = if (field == .is_gone) 6 else 2;
                if (r.uintLessThan(u8, odds) == 0) node.set(field, r.uintLessThan(u8, Node.choices(field)));
            }
        }
        kept.rule_len = r.uintLessThan(u8, max_rules + 1);
        for (kept.rules[0..kept.rule_len]) |*rule| rule.* = .{
            .selector = r.uintLessThan(u8, Rule.selectors.len),
            .declaration = r.uintLessThan(u8, Rule.declarations.len),
            .is_on = r.uintLessThan(u8, 3) != 0,
        };
        kept.edit_len = 1 + r.uintLessThan(u8, max_edits);
        for (kept.edits[0..kept.edit_len]) |*edit| {
            if (kept.rule_len != 0 and r.uintLessThan(u8, 5) == 0) {
                edit.* = .{ .toggle = r.uintLessThan(u8, kept.rule_len) };
            } else {
                const field = r.enumValue(Field);
                edit.* = .{ .set = .{
                    .node = 1 + r.uintLessThan(u8, kept.node_len - 1),
                    .field = field,
                    .value = r.uintLessThan(u8, Node.choices(field)),
                    .is_woken = r.boolean(),
                } };
            }
        }
        return kept;
    }

    /// The case without node `index`, the nodes inside it, and the edits
    /// of them.
    fn withoutNode(kept: *const Kept, index: u8) Kept {
        var smaller: Kept = .{};
        // Where each node goes, or null for one that goes.
        var moved: [max_nodes]?u8 = @splat(null);
        for (kept.nodes[0..kept.node_len], 0..) |node, i| {
            const is_inside = i == index or (i != 0 and moved[node.parent] == null);
            if (is_inside) continue;
            moved[i] = smaller.node_len;
            smaller.nodes[smaller.node_len] = node;
            smaller.nodes[smaller.node_len].parent = moved[node.parent].?;
            smaller.node_len += 1;
        }
        smaller.rule_len = kept.rule_len;
        smaller.rules = kept.rules;
        for (kept.edits[0..kept.edit_len]) |edit| {
            var kept_edit = edit;
            switch (kept_edit) {
                .set => |*set| set.node = moved[set.node] orelse continue,
                .toggle => {},
            }
            smaller.edits[smaller.edit_len] = kept_edit;
            smaller.edit_len += 1;
        }
        return smaller;
    }

    /// The case without rule `index` and the edits that turn it.
    fn withoutRule(kept: *const Kept, index: u8) Kept {
        var smaller = kept.*;
        smaller.rule_len = 0;
        for (kept.rules[0..kept.rule_len], 0..) |rule, i| {
            if (i == index) continue;
            smaller.rules[smaller.rule_len] = rule;
            smaller.rule_len += 1;
        }
        smaller.edit_len = 0;
        for (kept.edits[0..kept.edit_len]) |edit| {
            var kept_edit = edit;
            switch (kept_edit) {
                .set => {},
                .toggle => |*rule| {
                    if (rule.* == index) continue;
                    if (rule.* > index) rule.* -= 1;
                },
            }
            smaller.edits[smaller.edit_len] = kept_edit;
            smaller.edit_len += 1;
        }
        return smaller;
    }

    fn withoutEdit(kept: *const Kept, index: u8) Kept {
        var smaller = kept.*;
        std.mem.copyForwards(Edit, smaller.edits[index .. kept.edit_len - 1], kept.edits[index + 1 .. kept.edit_len]);
        smaller.edit_len -= 1;
        return smaller;
    }
};

/// The state of a case after some of its edits: what the views declare,
/// with a revision for each slot that each edit inside it moves on.
pub const Model = struct {
    kept: Kept,
    revisions: [max_nodes]u32 = @splat(0),
    sheet: [max_rules * Rule.max_len]u8 = undefined,

    pub fn init(case: Case) Model {
        return .{ .kept = .init(case) };
    }

    fn nodes(model: *const Model) []const Node {
        return model.kept.nodes[0..model.kept.node_len];
    }

    /// The node whose view declares node `index`: the slot it is inside, or
    /// the first node for the root view.
    fn declarer(model: *const Model, index: u8) u8 {
        const all = model.nodes();
        var at = all[index].parent;
        while (at != 0 and all[at].kind != .slot) at = all[at].parent;
        return at;
    }

    /// Applies `edit`, and moves on the revision of each slot around the
    /// node it sets.
    fn apply(model: *Model, edit: Edit) void {
        switch (edit) {
            .set => |set| {
                const all = model.kept.nodes[0..model.kept.node_len];
                all[set.node].set(set.field, set.value);
                var at = set.node;
                while (at != 0) : (at = all[at].parent) {
                    if (all[at].kind == .slot) model.revisions[at] += 1;
                }
            },
            .toggle => |rule| model.kept.rules[rule].is_on = !model.kept.rules[rule].is_on,
        }
    }

    /// The source of the sheet, or null when no rule is on.
    fn sheetSource(model: *Model) ?[]const u8 {
        var writer: Io.Writer = .fixed(&model.sheet);
        for (model.kept.rules[0..model.kept.rule_len]) |rule| {
            if (!rule.is_on) continue;
            writer.print("{s} {{ {s}; }}\n", .{ Rule.selectors[rule.selector], Rule.declarations[rule.declaration] }) catch unreachable;
        }
        const source = writer.buffered();
        return if (source.len == 0) null else source;
    }
};

/// The view of the root and of every slot: it declares the children of
/// node `root`, and a slot among them mounts another.
pub const View = struct {
    pub const Props = struct {
        model: *const Model,
        root: u8,
        revision: u32,
        /// Where each view puts its token, by its node, for the wakes.
        tokens: *[max_nodes]input.Wake.Token,
    };

    /// A body declares one element first, which holds the rest: the first
    /// node's box in the root view, and in a slot's view a box that lays
    /// the slot's children out as the slot says.
    pub fn render(_: *View, ui: *Ui, props: Props) !void {
        props.tokens[props.root] = ui.invalidator().token;
        const node = props.model.nodes()[props.root];
        const first: style.Box = if (props.root == 0) node.box(0) else .{
            .direction = if (node.is_row) .row else .column,
            .gap = Node.gaps[node.gap],
        };
        const element = ui.open(first);
        defer ui.close(element);
        declareChildren(ui, props, props.root);
    }

    fn declareChildren(ui: *Ui, props: Props, parent: u8) void {
        const model = props.model;
        const all = model.nodes();
        for (all[parent + 1 ..], parent + 1..) |node, i| {
            if (node.parent != parent or node.is_gone) continue;
            const index: u8 = @intCast(i);
            switch (node.kind) {
                .text => ui.write(Node.words[node.word], .{
                    .id = if (node.has_id) .index(index) else .none,
                    .size = Node.text_sizes[node.text_size],
                }),
                .box => {
                    const element = ui.open(node.box(index));
                    defer ui.close(element);
                    declareChildren(ui, props, index);
                },
                .slot => _ = ui.mount(View, .{
                    .model = model,
                    .root = index,
                    .revision = model.revisions[index],
                    .tokens = props.tokens,
                }, node.box(index)),
            }
        }
    }
};

/// What differs between the window that applied the edits and a fresh one.
pub const Difference = struct {
    /// How many edits the window had applied.
    edits: u32,
    message: [200]u8 = undefined,
    len: u8 = 0,

    fn init(edits: u32, comptime fmt: []const u8, args: anytype) Difference {
        var difference: Difference = .{ .edits = edits };
        const text = std.mem.print(&difference.message, fmt, args) catch |err| switch (err) {
            error.NoSpaceLeft => difference.message[0..],
        };
        difference.len = @intCast(text.len);
        return difference;
    }

    pub fn format(difference: Difference, writer: *Io.Writer) Io.Writer.Error!void {
        try writer.print("after {d} edits, {s}", .{ difference.edits, difference.message[0..difference.len] });
    }
};

/// Applies the edits of `case` to a window a frame at a time, and after
/// each compares it with a fresh window of the tree as edited. Returns the
/// first difference, or null when there is none.
pub fn check(gpa: Allocator, io: Io, case: Case) !?Difference {
    var model: Model = .init(case);
    var queue: input.Wake = .init(ignorePost);
    // A node whose view never ran keeps a token of no view.
    var tokens: [max_nodes]input.Wake.Token = @splat(@fromBackingInt(std.math.maxInt(u64)));
    var window: Window = try .init(gpa, io, View, .{ .model = &model, .root = 0, .revision = 0, .tokens = &tokens }, .{
        .size = size,
        .sheet = model.sheetSource(),
        .wake = &queue,
    });
    defer window.deinit();
    try settle(&window);
    for (case.edits, 1..) |edit, done| {
        model.apply(edit);
        switch (edit) {
            .set => |set| if (set.is_woken) {
                try window.wake(.{ .tokens = &.{tokens[model.declarer(set.node)]} });
            } else {
                window.invalidate();
            },
            .toggle => try window.setSheet(model.sheetSource(), null),
        }
        try settle(&window);

        var fresh_model: Model = .{ .kept = model.kept, .revisions = model.revisions };
        var fresh_queue: input.Wake = .init(ignorePost);
        var fresh_tokens: [max_nodes]input.Wake.Token = undefined;
        var fresh: Window = try .init(gpa, io, View, .{ .model = &fresh_model, .root = 0, .revision = 0, .tokens = &fresh_tokens }, .{
            .size = size,
            .sheet = fresh_model.sheetSource(),
            .wake = &fresh_queue,
        });
        defer fresh.deinit();
        try settle(&fresh);
        if (try compare(gpa, @intCast(done), &window, &fresh)) |difference| return difference;
    }
    return null;
}

/// The windows' queues hold no posts: `check` hands a window its wakes.
fn ignorePost(_: *input.Wake, _: Io) void {}

/// Fails with `error.TestUnexpectedDifference` when the window that applies
/// the edits of `case` shows other than a fresh one, after printing the
/// difference. A test keeps a case that `shrink` printed with this.
pub fn checkCase(gpa: Allocator, io: Io, case: Case) !void {
    const difference = try check(gpa, io, case) orelse return;
    std.testing.failPrint("\n{f}\n", .{difference});
    return error.TestUnexpectedDifference;
}

/// The smallest case found that still fails as `kept` does: one with fewer
/// edits, nodes and rules, and fields at their defaults, where each step
/// keeps a smaller case only when it still shows a difference.
pub fn shrink(gpa: Allocator, io: Io, kept: Kept) !Kept {
    var smallest = kept;
    var is_smaller = true;
    while (is_smaller) {
        is_smaller = false;
        var i = smallest.edit_len;
        while (i != 0) {
            i -= 1;
            if (try fails(gpa, io, smallest.withoutEdit(i))) |smaller| {
                smallest = smaller;
                is_smaller = true;
            }
        }
        i = smallest.node_len;
        while (i > 1) {
            i -= 1;
            if (i >= smallest.node_len) continue;
            if (try fails(gpa, io, smallest.withoutNode(i))) |smaller| {
                smallest = smaller;
                is_smaller = true;
            }
        }
        i = smallest.rule_len;
        while (i != 0) {
            i -= 1;
            if (try fails(gpa, io, smallest.withoutRule(i))) |smaller| {
                smallest = smaller;
                is_smaller = true;
            }
        }
        for (0..smallest.edit_len) |e| {
            switch (smallest.edits[e]) {
                .set => |set| if (set.is_woken) {
                    var plainer = smallest;
                    plainer.edits[e].set.is_woken = false;
                    if (try fails(gpa, io, plainer)) |smaller| {
                        smallest = smaller;
                        is_smaller = true;
                    }
                },
                .toggle => {},
            }
        }
        for (0..smallest.node_len) |n| {
            inline for (comptime std.enums.values(Field)) |field| {
                const name = @tagName(field);
                const default = @field(Node{}, name);
                if (!std.meta.eql(@field(smallest.nodes[n], name), default)) {
                    var plainer = smallest;
                    @field(plainer.nodes[n], name) = default;
                    if (try fails(gpa, io, plainer)) |smaller| {
                        smallest = smaller;
                        is_smaller = true;
                    }
                }
            }
        }
    }
    return smallest;
}

fn fails(gpa: Allocator, io: Io, kept: Kept) !?Kept {
    return if (try check(gpa, io, kept.case()) != null) kept else null;
}

/// Runs frames until `window` has nothing left to draw.
fn settle(window: *Window) !void {
    var frames: u32 = 0;
    while (window.needsFrame()) : (frames += 1) {
        if (frames == max_frames) return error.FrameLoop;
        try window.frame();
    }
}

/// The first difference between `window` and `fresh`: the views by key,
/// the elements of each, and the records of the scene.
fn compare(gpa: Allocator, edits: u32, window: *Window, fresh: *Window) Allocator.Error!?Difference {
    const core = &window.core;
    const fresh_core = &fresh.core;
    if (core.by_key.count() != fresh_core.by_key.count()) {
        return .init(edits, "the window has {d} views and a fresh one {d}", .{ core.by_key.count(), fresh_core.by_key.count() });
    }
    var views = fresh_core.by_key.iterator();
    while (views.next()) |entry| {
        const key = entry.key_ptr.*;
        const row = core.by_key.get(key) orelse return .init(edits, "the window has no view of key 0x{x}", .{@backingInt(key)});
        const tape = &core.views.items(.tape)[row];
        const fresh_tape = &fresh_core.views.items(.tape)[entry.value_ptr.*];
        const what = compareTapes(tape, fresh_tape) orelse continue;
        return switch (what.what) {
            .x, .y, .w, .h => .init(edits, "view 0x{x} differs at element {d} in {s}, {d} here and {d} in a fresh window", .{ @backingInt(key), what.element, what.text(), what.now, what.fresh }),
            else => .init(edits, "view 0x{x} differs at element {d} in {s}", .{ @backingInt(key), what.element, what.text() }),
        };
    }
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    const fresh_records = try fresh.renderer.records(gpa);
    defer gpa.free(fresh_records);
    if (records.len != fresh_records.len) return .init(edits, "the scene has {d} records and a fresh one {d}", .{ records.len, fresh_records.len });
    for (records, fresh_records, 0..) |record, fresh_record, i| {
        const drawn = withoutPlace(record);
        const fresh_drawn = withoutPlace(fresh_record);
        if (!std.mem.eql(u8, std.mem.asBytes(&drawn), std.mem.asBytes(&fresh_drawn))) return .init(edits, "record {d} of the scene differs", .{i});
    }
    return null;
}

/// `record` without where the atlas keeps its glyph or its image, which
/// depends on what the window drew before and in what order.
fn withoutPlace(record: Record) Record {
    var drawn = record;
    switch (record.kind) {
        .glyph, .image => {
            drawn.a[0] = 0;
            drawn.a[1] = 0;
            drawn.page = 0;
        },
        .quad, .shadow, .gradient => {},
    }
    return drawn;
}

/// Where two tapes differ, and in what.
const TapeDifference = struct {
    element: u32,
    what: What,
    now: f32 = 0,
    fresh: f32 = 0,

    const What = enum { count, kind, parent, end, key, text, x, y, w, h };

    fn text(difference: TapeDifference) []const u8 {
        return switch (difference.what) {
            .count => "the number of elements",
            .kind => "its kind",
            .parent => "its parent",
            .end => "its last descendant",
            .key => "its key",
            .text => "its text",
            .x => "the left of its rectangle",
            .y => "the top of its rectangle",
            .w => "the width of its rectangle",
            .h => "the height of its rectangle",
        };
    }
};

fn compareTapes(tape: *const Tape, fresh: *const Tape) ?TapeDifference {
    if (tape.nodes.len != fresh.nodes.len) return .{ .element = 0, .what = .count };
    const nodes = tape.nodes.slice();
    const fresh_nodes = fresh.nodes.slice();
    for (0..tape.nodes.len) |i| {
        const element: u32 = @intCast(i);
        inline for (.{ "kind", "parent", "end", "key" }) |name| {
            const column = @field(std.MultiArrayList(Tape.Element).Field, name);
            if (!std.meta.eql(nodes.items(column)[i], fresh_nodes.items(column)[i])) return .{ .element = element, .what = @field(TapeDifference.What, name) };
        }
        if (nodes.items(.kind)[i] == .text) {
            const bytes = tape.textBytes(tape.texts.items[nodes.items(.payload)[i]]);
            const fresh_bytes = fresh.textBytes(fresh.texts.items[fresh_nodes.items(.payload)[i]]);
            if (!std.mem.eql(u8, bytes, fresh_bytes)) return .{ .element = element, .what = .text };
        }
        const rect = nodes.items(.rect)[i];
        const fresh_rect = fresh_nodes.items(.rect)[i];
        inline for (.{ "x", "y", "w", "h" }) |name| {
            const now = @field(rect, name);
            const then = @field(fresh_rect, name);
            if (now != then) return .{ .element = element, .what = @field(TapeDifference.What, name), .now = now, .fresh = then };
        }
    }
    return null;
}

const testing = std.testing;

/// How many random cases the test checks when `ZUI_SEED` names none.
const case_count = 150;

test "random trees, sheets and edits, applied frame by frame, show what a fresh window shows" {
    const named = try schedule.seedFrom(testing.environ);
    const first: u64, const end: u64 = if (named) |seed| .{ seed, seed + 1 } else .{ 0, case_count };
    var seed = first;
    while (seed < end) : (seed += 1) {
        var prng: std.Random.DefaultPrng = .init(seed);
        const kept: Kept = .random(prng.random());
        const difference = try check(testing.allocator, testing.io, kept.case()) orelse continue;
        const smallest = try shrink(testing.allocator, testing.io, kept);
        const still = (try check(testing.allocator, testing.io, smallest.case())).?;
        testing.failPrint(
            \\
            \\the case of seed {d} ({s}={d}) differs {f}.
            \\Shrunk, it differs {f}, and a test keeps it as
            \\
            \\try zui.testing.random_trees.checkCase(testing.allocator, testing.io, {f});
            \\
        , .{ seed, schedule.seed_variable, seed, difference, still, smallest.case() });
        return error.TestUnexpectedDifference;
    }
}

test "a shrunk case keeps its difference and prints as the Zig of a case" {
    const case: Case = .{
        .nodes = &.{
            .{ .is_row = true },
            .{ .kind = .text, .word = 1, .has_id = true },
            .{ .kind = .slot, .background = 2 },
            .{ .parent = 2, .kind = .text, .text_size = 3 },
        },
        .rules = &.{.{ .selector = 1, .declaration = 6, .is_on = false }},
        .edits = &.{
            .{ .set = .{ .node = 3, .field = .word, .value = 3 } },
            .{ .toggle = 0 },
        },
    };
    try checkCase(testing.allocator, testing.io, case);

    var buffer: [1024]u8 = undefined;
    const printed = try std.mem.print(&buffer, "{f}", .{case});
    try testing.expectEqualStrings(
        \\.{
        \\    .nodes = &.{
        \\        .{ .is_row = true },
        \\        .{ .kind = .text, .has_id = true, .word = 1 },
        \\        .{ .kind = .slot, .background = 2 },
        \\        .{ .parent = 2, .kind = .text, .text_size = 3 },
        \\    },
        \\    .rules = &.{
        \\        .{ .selector = 1, .declaration = 6, .is_on = false },
        \\    },
        \\    .edits = &.{
        \\        .{ .set = .{ .node = 3, .field = .word, .value = 3 } },
        \\        .{ .toggle = 0 },
        \\    },
        \\}
    , printed);

    const bare: Case = .{ .nodes = &.{.{}} };
    try testing.expectEqualStrings(
        \\.{
        \\    .nodes = &.{
        \\        .{},
        \\    },
        \\}
    , try std.mem.print(&buffer, "{f}", .{bare}));

    const smaller = Kept.init(case).withoutNode(2);
    try testing.expectEqual(2, smaller.node_len);
    try testing.expectEqual(1, smaller.edit_len);
    try testing.expectEqual(Edit{ .toggle = 0 }, smaller.edits[0]);
}

test "a background that a wake changes in a view inside another is drawn" {
    try checkCase(testing.allocator, testing.io, .{
        .nodes = &.{
            .{},
            .{ .kind = .slot },
            .{ .parent = 1, .kind = .slot },
            .{ .parent = 2, .padding = 1 },
        },
        .edits = &.{
            .{ .set = .{ .node = 3, .field = .background, .value = 1, .is_woken = true } },
        },
    });
}

test "a text that turns back from right to left is shaped again" {
    try checkCase(testing.allocator, testing.io, .{
        .nodes = &.{ .{}, .{ .classes = 1 }, .{ .parent = 1, .kind = .text } },
        .rules = &.{.{ .declaration = 9 }},
        .edits = &.{.{ .set = .{ .node = 1, .field = .classes, .value = 0 } }},
    });
}

test "a view reads as its slot does once the sheet that turned the slot goes" {
    try checkCase(testing.allocator, testing.io, .{
        .nodes = &.{ .{}, .{ .kind = .slot, .width = 2, .classes = 1 }, .{ .parent = 1, .kind = .text, .word = 3 } },
        .rules = &.{.{ .declaration = 9 }},
        .edits = &.{.{ .toggle = 0 }},
    });
}

test "a view reads as its slot does where one that read from right to left went" {
    try checkCase(testing.allocator, testing.io, .{
        .nodes = &.{
            .{},
            .{ .kind = .slot, .classes = 1 },
            .{ .kind = .slot, .is_gone = true },
            .{ .parent = 2, .width = 3, .classes = 2 },
            .{ .parent = 3, .width = 2 },
        },
        .rules = &.{ .{ .declaration = 9 }, .{ .selector = 1, .declaration = 10 } },
        .edits = &.{
            .{ .set = .{ .node = 1, .field = .is_gone, .value = 1 } },
            .{ .set = .{ .node = 2, .field = .is_gone, .value = 0 } },
        },
    });
}

test "a view that declares the same again still follows the size of its slot" {
    try checkCase(testing.allocator, testing.io, .{
        .nodes = &.{ .{}, .{}, .{ .parent = 1, .kind = .slot, .classes = 1 }, .{ .parent = 2 } },
        .rules = &.{ .{ .declaration = 11 }, .{ .declaration = 3 } },
        .edits = &.{
            .{ .set = .{ .node = 3, .field = .word, .value = 1, .is_woken = true } },
            .{ .toggle = 1 },
        },
    });
}

test "a view reads as its slot does where a sheet turned the one that went" {
    try checkCase(testing.allocator, testing.io, .{
        .nodes = &.{
            .{},
            .{ .kind = .text },
            .{ .kind = .slot },
            .{ .parent = 2, .kind = .slot, .classes = 1 },
            .{ .parent = 3, .kind = .text },
            .{ .parent = 3, .kind = .slot, .width = 3 },
        },
        .rules = &.{.{ .selector = 7, .declaration = 13 }},
        .edits = &.{
            .{ .set = .{ .node = 4, .field = .is_gone, .value = 1 } },
            .{ .toggle = 0 },
            .{ .set = .{ .node = 1, .field = .is_gone, .value = 1 } },
        },
    });
}

test "a view inside boxes that take the place of a view with one inside is new" {
    try checkCase(testing.allocator, testing.io, .{
        .nodes = &.{
            .{},
            .{ .kind = .slot },
            .{ .parent = 1, .kind = .slot },
            .{},
            .{ .parent = 3 },
            .{ .parent = 4, .kind = .slot },
        },
        .edits = &.{
            .{ .set = .{ .node = 1, .field = .is_gone, .value = 1 } },
            .{ .set = .{ .node = 1, .field = .is_gone, .value = 0 } },
        },
    });
}
