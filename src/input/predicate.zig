//! When a binding applies: a predicate on the key contexts of the focus
//! path, in gpui's language. A name holds where a context sets it, and
//! `key == value` and `key != value` where a context sets that value for
//! that key, or does not. `!`, `&&` and `||` combine, and parentheses
//! group. `a b` holds where `b` holds inside an element where `a` holds, and
//! `a > b` where `b` holds on a child of one: one key context out, as CSS's
//! child combinator is one element out.
//!
//! The combinators bind loosest, then `||`, then `&&`, then `!`, as gpui's
//! `>` binds looser than its `||`: `pane > editor && mode == full` is a
//! child of a pane that is a full editor.
//!
//! A predicate holds at a level of the path: level 0 is the window, outside
//! every context, and level `n` the `n`th context from the window in. A
//! binding's predicate takes the deepest level where it holds, and the
//! deepest wins. `!a` holds where `a` holds at no level, as gpui's `!`
//! does, so it holds at the deepest level. gpui's `!` holds nowhere on a
//! path with no context, and this one holds at the window there, so that
//! `!menu` works in a window that declares none.
//!
//! Modelled on std/zig/number_literal.zig, as keystroke.zig is: `parse`
//! returns a `Result` whose failure says what is wrong, and runs at compile
//! time for `input.keymap` and equally at run time for `input.Keymap`. The
//! parsed predicate is a flat list of operations, each after its operands,
//! which an evaluation walks with no allocation.

const std = @import("std");
const Tape = @import("../Tape.zig");
const Context = @import("Context.zig");

/// One operation, after its operands. The last one of a predicate is its
/// root.
pub const Op = struct {
    tag: Tag,
    /// The index of the left operand, or of the only one.
    left: u8 = 0,
    /// The index of the right operand.
    right: u8 = 0,
    /// For a name and a test, the id of the name or of `key=value`.
    id: Tape.Id = .none,

    pub const Tag = enum(u8) {
        name,
        equal,
        not_equal,
        not,
        @"and",
        @"or",
        child,
        descendant,
    };
};

/// The most operations one predicate holds.
pub const capacity = 32;

pub const Result = union(enum) {
    /// The operations, which are the first part of the caller's buffer.
    ops: []Op,
    failure: Error,
};

/// Each payload is the byte of the text where the problem is.
pub const Error = union(enum) {
    /// Something that cannot stand there, such as an operator with no
    /// operand.
    unexpected: usize,
    /// A `(` that no `)` closes.
    unclosed: usize,
    /// More operations than the buffer holds.
    too_long: usize,
};

/// Parses `text` into `buffer`, at compile time or at run time.
pub fn parse(text: []const u8, buffer: []Op) Result {
    var parser: Parser = .{ .text = text, .ops = buffer };
    const root = parser.combined() catch return .{ .failure = parser.failure.? };
    parser.skipSpaces();
    if (parser.at != text.len) return .{ .failure = .{ .unexpected = parser.at } };
    std.debug.assert(root == parser.len - 1);
    return .{ .ops = buffer[0..parser.len] };
}

/// Parses a literal at compile time into an array of its own size, and
/// fails to compile with the problem.
pub fn literal(comptime text: []const u8) []const Op {
    return comptime ops: {
        @setEvalBranchQuota(20000);
        var buffer: [capacity]Op = undefined;
        switch (parse(text, &buffer)) {
            .ops => |parsed| {
                const kept: [parsed.len]Op = parsed[0..parsed.len].*;
                break :ops &kept;
            },
            .failure => |failure| {
                const at, const what = switch (failure) {
                    .unexpected => |at| .{ at, "unexpected text" },
                    .unclosed => |at| .{ at, "unclosed parenthesis" },
                    .too_long => |at| .{ at, "too many operations" },
                };
                @compileError(std.fmt.comptimePrint("{s} at byte {d} of predicate '{s}'", .{ what, at, text }));
            },
        }
    };
}

const Parser = struct {
    text: []const u8,
    at: usize = 0,
    ops: []Op,
    len: usize = 0,
    failure: ?Error = null,

    const Failed = error{Failed};

    fn fail(parser: *Parser, failure: Error) Failed {
        parser.failure = failure;
        return error.Failed;
    }

    fn emit(parser: *Parser, op: Op) Failed!u8 {
        if (parser.len == parser.ops.len or parser.len > std.math.maxInt(u8)) return parser.fail(.{ .too_long = parser.at });
        parser.ops[parser.len] = op;
        parser.len += 1;
        return @intCast(parser.len - 1);
    }

    fn skipSpaces(parser: *Parser) void {
        while (parser.at < parser.text.len and parser.text[parser.at] == ' ') parser.at += 1;
    }

    /// Takes `token` when the text goes on with it, after spaces.
    fn take(parser: *Parser, token: []const u8) bool {
        parser.skipSpaces();
        if (!std.mem.startsWith(u8, parser.text[parser.at..], token)) return false;
        parser.at += token.len;
        return true;
    }

    /// Whether an operand starts next: a name, `!` that is no `!=`, or `(`.
    fn isOperandNext(parser: *Parser) bool {
        parser.skipSpaces();
        if (parser.at == parser.text.len) return false;
        const c = parser.text[parser.at];
        if (c == '(' or Context.isNameByte(c)) return true;
        return c == '!' and !std.mem.startsWith(u8, parser.text[parser.at..], "!=");
    }

    /// Operands joined by `>` or by nothing, which is the descendant
    /// combinator, from the left.
    fn combined(parser: *Parser) Failed!u8 {
        var left = try parser.disjunction();
        while (true) {
            const tag: Op.Tag = if (parser.take(">")) .child else if (parser.isOperandNext()) .descendant else return left;
            const right = try parser.disjunction();
            left = try parser.emit(.{ .tag = tag, .left = left, .right = right });
        }
    }

    fn disjunction(parser: *Parser) Failed!u8 {
        var left = try parser.conjunction();
        while (parser.take("||")) {
            const right = try parser.conjunction();
            left = try parser.emit(.{ .tag = .@"or", .left = left, .right = right });
        }
        return left;
    }

    fn conjunction(parser: *Parser) Failed!u8 {
        var left = try parser.negation();
        while (parser.take("&&")) {
            const right = try parser.negation();
            left = try parser.emit(.{ .tag = .@"and", .left = left, .right = right });
        }
        return left;
    }

    fn negation(parser: *Parser) Failed!u8 {
        parser.skipSpaces();
        if (parser.at < parser.text.len and parser.text[parser.at] == '!' and !std.mem.startsWith(u8, parser.text[parser.at..], "!=")) {
            parser.at += 1;
            const operand = try parser.negation();
            return parser.emit(.{ .tag = .not, .left = operand });
        }
        return parser.primary();
    }

    fn primary(parser: *Parser) Failed!u8 {
        parser.skipSpaces();
        const start = parser.at;
        if (parser.take("(")) {
            const inner = try parser.combined();
            if (!parser.take(")")) return parser.fail(.{ .unclosed = start });
            return inner;
        }
        const key = parser.name() orelse return parser.fail(.{ .unexpected = parser.at });
        const tag: Op.Tag = if (parser.take("==")) .equal else if (parser.take("!=")) .not_equal else {
            return parser.emit(.{ .tag = .name, .id = Context.nameId(key) });
        };
        parser.skipSpaces();
        const value = parser.name() orelse return parser.fail(.{ .unexpected = parser.at });
        return parser.emit(.{ .tag = tag, .id = Context.valueId(key, value) });
    }

    fn name(parser: *Parser) ?[]const u8 {
        const start = parser.at;
        while (parser.at < parser.text.len and Context.isNameByte(parser.text[parser.at])) parser.at += 1;
        return if (parser.at == start) null else parser.text[start..parser.at];
    }
};

/// The key contexts on the focus path, from the window in.
pub const Path = struct {
    /// The id of each context, outermost first.
    ids: []const Tape.Id = &.{},
    /// The contexts of more than one name or value, by id.
    sets: ?*const Context.Map = null,

    /// Whether the context at `index` sets the name or the value `id`.
    pub fn has(path: Path, index: usize, id: Tape.Id) bool {
        const context = path.ids[index];
        if (context == id) return true;
        const sets = path.sets orelse return false;
        const set = sets.getPtr(context) orelse return false;
        return set.has(id);
    }

    /// The deepest level at which a context sets `id`, or null.
    pub fn deepest(path: Path, id: Tape.Id) ?u32 {
        var index = path.ids.len;
        while (index != 0) {
            index -= 1;
            if (path.has(index, id)) return @intCast(index + 1);
        }
        return null;
    }
};

/// The deepest level of `path` at which the predicate `ops` holds, or null
/// when it holds at none.
pub fn level(ops: []const Op, path: Path) ?u32 {
    const root: u8 = @intCast(ops.len - 1);
    var at: u32 = @intCast(path.ids.len + 1);
    while (at != 0) {
        at -= 1;
        if (holds(ops, root, path, at)) return at;
    }
    return null;
}

fn holds(ops: []const Op, index: u8, path: Path, at: u32) bool {
    const op = ops[index];
    return switch (op.tag) {
        .name, .equal => at != 0 and path.has(at - 1, op.id),
        .not_equal => at != 0 and !path.has(at - 1, op.id),
        .not => for (1..path.ids.len + 1) |anywhere| {
            if (holds(ops, op.left, path, @intCast(anywhere))) break false;
        } else true,
        .@"and" => holds(ops, op.left, path, at) and holds(ops, op.right, path, at),
        .@"or" => holds(ops, op.left, path, at) or holds(ops, op.right, path, at),
        .child => at != 0 and holds(ops, op.right, path, at) and holds(ops, op.left, path, at - 1),
        .descendant => holds(ops, op.right, path, at) and for (0..at) |outside| {
            if (holds(ops, op.left, path, @intCast(outside))) break true;
        } else false,
    };
}

const testing = std.testing;

fn levelOf(comptime text: []const u8, contexts: []const Tape.Id, sets: ?*const Context.Map) ?u32 {
    return level(literal(text), .{ .ids = contexts, .sets = sets });
}

const workspace: Tape.Id = .named("workspace");
const pane: Tape.Id = .named("pane");
const editor: Tape.Id = .named("editor");

test "a name holds at the deepest context that sets it" {
    const path = &.{ workspace, pane, editor };
    try testing.expectEqual(3, levelOf("editor", path, null));
    try testing.expectEqual(2, levelOf("pane", path, null));
    try testing.expectEqual(null, levelOf("menu", path, null));
    try testing.expectEqual(null, levelOf("editor", &.{}, null));
}

test "a test of a value reads what a context of several entries sets" {
    var sets: Context.Map = .empty;
    defer sets.deinit(testing.allocator);
    const full: Context = .init("editor mode=full");
    try sets.put(testing.allocator, full.id(), full);
    const path = &.{ workspace, full.id() };
    try testing.expectEqual(2, levelOf("editor", path, &sets));
    try testing.expectEqual(2, levelOf("mode == full", path, &sets));
    try testing.expectEqual(null, levelOf("mode == vim", path, &sets));
    try testing.expectEqual(2, levelOf("mode != vim", path, &sets));
    try testing.expectEqual(1, levelOf("mode != full", path, &sets));
    try testing.expectEqual(2, levelOf("editor && mode == full", path, &sets));
    try testing.expectEqual(null, levelOf("editor && mode == vim", path, &sets));
}

test "and, or and not combine at one level, and not looks at every level" {
    const path = &.{ workspace, pane, editor };
    try testing.expectEqual(3, levelOf("editor || menu", path, null));
    try testing.expectEqual(2, levelOf("pane || menu", path, null));
    try testing.expectEqual(null, levelOf("editor && pane", path, null));
    try testing.expectEqual(3, levelOf("editor && !menu", path, null));
    try testing.expectEqual(null, levelOf("editor && !pane", path, null));
    // Not holds at every level, the window's among them, when what it
    // negates holds at none.
    try testing.expectEqual(3, levelOf("!menu", path, null));
    try testing.expectEqual(0, levelOf("!menu", &.{}, null));
    try testing.expectEqual(null, levelOf("!editor", path, null));
    try testing.expectEqual(3, levelOf("!!editor", path, null));
}

test "a descendant holds at any depth inside, and a child one level in" {
    const path = &.{ workspace, pane, editor };
    try testing.expectEqual(3, levelOf("workspace editor", path, null));
    try testing.expectEqual(3, levelOf("pane editor", path, null));
    try testing.expectEqual(null, levelOf("editor pane", path, null));
    try testing.expectEqual(3, levelOf("workspace pane editor", path, null));
    try testing.expectEqual(3, levelOf("pane > editor", path, null));
    try testing.expectEqual(2, levelOf("workspace > pane", path, null));
    try testing.expectEqual(null, levelOf("workspace > editor", path, null));
    try testing.expectEqual(3, levelOf("workspace > pane > editor", path, null));
    try testing.expectEqual(3, levelOf("workspace > pane editor", path, null));
    try testing.expectEqual(null, levelOf("pane > workspace", path, null));
}

test "combinators bind looser than and, which binds looser than or" {
    const path = &.{ workspace, pane, editor };
    try testing.expectEqual(3, levelOf("pane > editor && !menu", path, null));
    try testing.expectEqual(3, levelOf("pane > menu || editor", path, null));
    try testing.expectEqual(null, levelOf("(pane > menu) || menu", path, null));
    try testing.expectEqual(3, levelOf("(pane > menu) || editor", path, null));
    try testing.expectEqual(3, levelOf("menu || editor && pane || editor", path, null));
}

test "a failure holds the byte where the predicate goes wrong" {
    var buffer: [capacity]Op = undefined;
    try testing.expectEqual(Error{ .unexpected = 0 }, parse("", &buffer).failure);
    try testing.expectEqual(Error{ .unexpected = 9 }, parse("editor &&", &buffer).failure);
    try testing.expectEqual(Error{ .unexpected = 0 }, parse("&& editor", &buffer).failure);
    try testing.expectEqual(Error{ .unclosed = 0 }, parse("(editor", &buffer).failure);
    try testing.expectEqual(Error{ .unexpected = 6 }, parse("editor)", &buffer).failure);
    try testing.expectEqual(Error{ .unexpected = 8 }, parse("mode == ", &buffer).failure);
    var small: [2]Op = undefined;
    try testing.expect(parse("a && b", &small).failure == .too_long);
}
