//! The conditional group rules of a sheet read at run time. Each `@media`
//! and `@container` rule is a gate, and a rule inside gates applies only
//! while every gate around it is open (css-conditional-3 §processing).
//! `@supports` is decided once, as the sheet is read, since what zui
//! supports does not change while it runs, so it is no gate.
//!
//! A media gate opens and shuts with the window, which `evaluateMedia`
//! follows into a list of truths the window's styles keep. A container
//! gate is open for one element and shut for another, by the size of the
//! query container each finds, so `isOpen` evaluates it for the element.
//!
//! Each gate carries a chain, one bit for it and one for each gate around
//! it, the bit of a gate being its index modulo 64. A set of gates that
//! changed reaches a rule when the chain of the rule's gate shares a bit
//! with it, which can name a rule that did not change and never misses one
//! that did.
//!
//! Modelled on std/zig/Ast.zig: lists that index each other, built once
//! by `Builder` and freed by `deinit`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const evaluate = @import("evaluate.zig");
const Node = @import("Node.zig");
const parse = @import("parse.zig");
const Sheet = @import("../Sheet.zig");
const Gates = @This();

/// The nodes of every gate's condition.
nodes: []const Node = &.{},
gates: []const Gate = &.{},
/// For each rule of the sheet, the innermost gate its declarations sit
/// behind, or `none`: the one around it, or for a `@media` or `@container`
/// rule nested in a style rule, which applies the declarations directly
/// inside it, its own.
of_rule: []const u32 = &.{},
has_media: bool = false,
has_container: bool = false,
/// Whether a container gate reads a `scroll-state()` query, which a scroll
/// or a layout may change the truth of.
has_scroll_state: bool = false,

pub const none = Node.none;

pub const Gate = struct {
    kind: Kind,
    /// The root of its condition in `nodes`.
    condition: u32,
    /// The gate around it, or `none`.
    parent: u32,
    chain: u64,

    pub const Kind = enum(u1) { media, container };
};

/// The bit of gate `gate` in a chain.
pub fn bit(gate: u32) u64 {
    return @as(u64, 1) << @intCast(gate % 64);
}

pub fn deinit(gates: *Gates, gpa: Allocator) void {
    gpa.free(gates.nodes);
    gpa.free(gates.gates);
    gpa.free(gates.of_rule);
    gates.* = undefined;
}

/// The chain of the gate of rule `rule`, or 0 for a rule inside none.
pub fn chainOf(gates: *const Gates, rule: u32) u64 {
    if (gates.of_rule.len == 0) return 0;
    const gate = gates.of_rule[rule];
    return if (gate == none) 0 else gates.gates[gate].chain;
}

/// Whether gate `gate` and each gate around it are open: a media gate as
/// `media_open` says, and a container gate for the element whose query
/// containers `finder` finds, as `evaluate.container` asks it.
pub fn isOpen(gates: *const Gates, gate: u32, media_open: []const bool, finder: anytype) bool {
    var at = gate;
    while (at != none) : (at = gates.gates[at].parent) {
        const g = gates.gates[at];
        const is_open = switch (g.kind) {
            .media => media_open[at],
            .container => evaluate.container(gates.nodes, g.condition, finder),
        };
        if (!is_open) return false;
    }
    return true;
}

/// Evaluates each media gate for `environment` into `media_open`, which
/// has room for every gate, and returns the bits of those whose truth
/// changed.
pub fn evaluateMedia(gates: *const Gates, environment: evaluate.Environment, media_open: []bool) u64 {
    var changed: u64 = 0;
    for (gates.gates, media_open, 0..) |gate, *slot, i| {
        if (gate.kind != .media) continue;
        const is_open = evaluate.media(gates.nodes, gate.condition, environment);
        if (is_open != slot.*) changed |= bit(@intCast(i));
        slot.* = is_open;
    }
    return changed;
}

/// Builds `Gates` while a walk over a sheet's rules meets its group rules.
pub const Builder = struct {
    gpa: Allocator,
    nodes: std.ArrayList(Node) = .empty,
    gates: std.ArrayList(Gate) = .empty,

    pub fn deinit(b: *Builder) void {
        b.nodes.deinit(b.gpa);
        b.gates.deinit(b.gpa);
    }

    /// Adds the gate of a `@media` rule with the prelude `prelude`, inside
    /// gate `parent`.
    pub fn addMedia(b: *Builder, sheet: *const Sheet, prelude: Sheet.Range, parent: u32) Allocator.Error!u32 {
        const root = try b.parseInto(sheet, prelude, parse.media);
        return b.addGate(.media, root, parent);
    }

    /// Adds the gate of a `@container` rule.
    pub fn addContainer(b: *Builder, sheet: *const Sheet, prelude: Sheet.Range, parent: u32) Allocator.Error!u32 {
        const root = try b.parseInto(sheet, prelude, parse.container);
        return b.addGate(.container, root, parent);
    }

    fn addGate(b: *Builder, kind: Gate.Kind, root: u32, parent: u32) Allocator.Error!u32 {
        const index: u32 = @intCast(b.gates.items.len);
        const outer: u64 = if (parent == none) 0 else b.gates.items[parent].chain;
        try b.gates.append(b.gpa, .{ .kind = kind, .condition = root, .parent = parent, .chain = outer | bit(index) });
        return index;
    }

    /// Parses a condition into `nodes`: once to count its nodes, and once
    /// to write them, as `Sheet.parse` counts before it writes.
    fn parseInto(b: *Builder, sheet: *const Sheet, prelude: Sheet.Range, comptime parseFn: fn (*const Sheet, Sheet.Range, *parse.Buffer) u32) Allocator.Error!u32 {
        const start: u32 = @intCast(b.nodes.items.len);
        var counter: parse.Buffer = .{ .items = b.nodes.items, .len = start };
        _ = parseFn(sheet, prelude, &counter);
        const count = counter.len - start;
        try b.nodes.ensureUnusedCapacity(b.gpa, count);
        var writer: parse.Buffer = .{ .items = b.nodes.allocatedSlice()[0 .. start + count], .len = start };
        const root = parseFn(sheet, prelude, &writer);
        b.nodes.items.len = start + count;
        return root;
    }

    /// Takes the gates as `Gates`, with `of_rule`, which it then owns.
    pub fn finish(b: *Builder, of_rule: []const u32) Allocator.Error!Gates {
        var has_media = false;
        var has_container = false;
        for (b.gates.items) |gate| switch (gate.kind) {
            .media => has_media = true,
            .container => has_container = true,
        };
        var has_scroll_state = false;
        for (b.nodes.items) |node| {
            if (node.tag == .container and node.data.container.reads_scroll_state) has_scroll_state = true;
        }
        const nodes = try b.nodes.toOwnedSlice(b.gpa);
        errdefer b.gpa.free(nodes);
        const gates = try b.gates.toOwnedSlice(b.gpa);
        return .{ .nodes = nodes, .gates = gates, .of_rule = of_rule, .has_media = has_media, .has_container = has_container, .has_scroll_state = has_scroll_state };
    }
};

/// The most nodes a `@supports` condition may have. One with more is
/// false, which is what a browser makes of a condition it cannot read.
const max_supports_nodes = 256;

/// Whether the `@supports` condition of `prelude` holds, asking `decider`
/// as `parse.supports` does.
pub fn decideSupports(sheet: *const Sheet, prelude: Sheet.Range, decider: anytype) bool {
    var room: [max_supports_nodes]Node = undefined;
    var buffer: parse.Buffer = .{ .items = &room };
    const root = parse.supports(sheet, prelude, &buffer, decider);
    if (buffer.len > room.len) return false;
    return evaluate.supports(room[0..buffer.len], root);
}
