//! What a sheet gives the boxes that `::before` and `::after` make: each
//! declaration of `content` (css-content-3 §content-property), read once,
//! so that restyling a box ranks the `content` of its rules as the cascade
//! ranks any declaration, and the text the winner gives.
//!
//! A box is made when its `content` computes to a string, and `""` makes a
//! box with no text. `normal`, which on `::before` and `::after` computes
//! to `none`, and `none` make none: the box stays in the tape with `display:
//! none`, which lays out and paints nothing. A value of strings, one or
//! several end to end, gives their text, and alternative text after a `/`
//! is left out. The CSS-wide keywords make no box, since the element the
//! box belongs to makes none of its own. `attr()`, counters, quotes and
//! images are read as no value, so the declaration applies nothing.
//!
//! `Ui` declares a box for an element that the sheet may give one, as
//! `plan` decides from the element's keys, and with it a text child as long
//! as the longest text a rule that may match gives. Restyling writes the
//! winner's text into that room, which `Rooms` keeps for each view between
//! the runs of its body, so that a text that a hover changes allocates
//! nothing.
//!
//! Modelled on `Rules`, and so on std/zig/Ast.zig: lists that index each
//! other, built once by `init` and freed by `deinit`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Index = @import("../match/Index.zig");
const properties = @import("../properties.zig");
const Sheet = @import("../Sheet.zig");
const tokenizer = @import("../tokenizer.zig");
const Tape = @import("../../Tape.zig");
const Rules = @import("Rules.zig");
const Generated = @This();

/// For each rule of the sheet, its declarations of `content` that apply,
/// in `declarations`.
runs: []const Sheet.Range = &.{},
declarations: []const Declaration = &.{},
/// The texts the declarations give, end to end.
bytes: []const u8 = "",

pub const empty: Generated = .{};

/// What `content` computes to on `::before` and `::after`.
pub const Content = union(enum) {
    /// No box: `normal` and `none`.
    none,
    /// A box with the text in `bytes`, which may be empty.
    text: Sheet.Range,
};

/// A declaration of `content` that applies.
pub const Declaration = struct {
    /// Its index in `Sheet.declarations`, which ranks it within its layer.
    order: u22,
    is_important: bool,
    content: Content,
};

/// What `Ui` declares for an element: each box the sheet may give it, and
/// the room its text needs.
pub const Plan = struct {
    before: ?Box = null,
    after: ?Box = null,

    pub const Box = struct {
        /// The longest text a rule that may make the box gives, which its
        /// text child holds until the cascade writes the winner's. Null
        /// when no rule gives a text, and the box has no text child.
        text: ?[]const u8 = null,
    };

    /// Whether the sheet may give the element no box.
    pub fn isEmpty(planned: Plan) bool {
        return planned.before == null and planned.after == null;
    }
};

/// Reads the declarations of `content` of `rules`, those of its style rules
/// and of the group rules nested in them that hold declarations.
pub fn init(gpa: Allocator, rules: *const Rules) Allocator.Error!Generated {
    // A sheet that makes no box reads no `content`.
    if (rules.index.generated.isEmpty()) return .empty;
    const sheet = &rules.sheet;
    const name = properties.lookup("content").?;
    const runs = try gpa.alloc(Sheet.Range, sheet.rules.len);
    errdefer gpa.free(runs);
    @memset(runs, .empty);
    var declarations: std.ArrayList(Declaration) = .empty;
    defer declarations.deinit(gpa);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    for (sheet.rules, 0..) |rule, r| {
        if (!rules.index.hasDeclarations(@intCast(r))) continue;
        const start: u32 = @intCast(declarations.items.len);
        try readRun(gpa, rules, name, rule.declarations, &declarations, &bytes);
        // The declarations after a rule nested in it are its own too.
        var inside = sheet.children(@intCast(r));
        while (inside.next()) |child| {
            if (sheet.rules[child].kind == .nested_declarations) try readRun(gpa, rules, name, sheet.rules[child].declarations, &declarations, &bytes);
        }
        runs[r] = .{ .start = start, .end = @intCast(declarations.items.len) };
    }
    const owned_declarations = try declarations.toOwnedSlice(gpa);
    errdefer gpa.free(owned_declarations);
    return .{ .runs = runs, .declarations = owned_declarations, .bytes = try bytes.toOwnedSlice(gpa) };
}

pub fn deinit(generated: *Generated, gpa: Allocator) void {
    gpa.free(generated.runs);
    gpa.free(generated.declarations);
    gpa.free(generated.bytes);
    generated.* = undefined;
}

/// Reads the declarations of `content` among the declarations in `range`
/// that apply, which `Rules` lists as skipped for their property alone.
fn readRun(
    gpa: Allocator,
    rules: *const Rules,
    name: properties.Name,
    range: Sheet.Range,
    declarations: *std.ArrayList(Declaration),
    bytes: *std.ArrayList(u8),
) Allocator.Error!void {
    const sheet = &rules.sheet;
    for (range.start..range.end) |d| {
        const declaration = sheet.declarations[d];
        if (declaration.property != name or !isLive(rules, @intCast(d))) continue;
        const content = try read(gpa, sheet, declaration.value, bytes) orelse continue;
        try declarations.append(gpa, .{ .order = @intCast(d), .is_important = declaration.important, .content = content });
    }
}

/// Whether declaration `d` of the sheet applies where its rule matches:
/// `Rules` lists every declaration of a property it maps no field from as
/// skipped, for its property where its rule applies and for its condition
/// where the rule sits in `@starting-style` or behind a condition that is
/// false.
fn isLive(rules: *const Rules, d: u32) bool {
    const at = std.sort.binarySearch(Rules.Skipped, rules.skipped, d, orderSkipped) orelse return false;
    return rules.skipped[at].reason == .property;
}

fn orderSkipped(d: u32, skipped: Rules.Skipped) std.math.Order {
    return std.math.order(d, skipped.declaration);
}

/// What the value in `range` of the sheet's tokens gives, with the texts
/// of its strings appended to `bytes`, or null for a value zui does not
/// read.
fn read(gpa: Allocator, sheet: *const Sheet, range: Sheet.Range, bytes: *std.ArrayList(u8)) Allocator.Error!?Content {
    const tokens = sheet.tokens[range.start..range.end];
    const source = sheet.source;
    if (tokens.len == 1 and tokens[0].tag == .ident) {
        const word = tokens[0].loc.slice(source);
        for ([_][]const u8{ "none", "normal", "initial", "inherit", "unset", "revert", "revert-layer" }) |keyword| {
            if (tokenizer.eqlKeyword(word, keyword)) return .none;
        }
        return null;
    }
    const start: u32 = @intCast(bytes.items.len);
    var strings: u32 = 0;
    for (tokens) |token| {
        switch (token.tag) {
            .whitespace => {},
            .string => {
                try Index.decodeValue(gpa, bytes, token.loc.slice(source));
                strings += 1;
            },
            // What follows the slash is the alternative text, which a tool
            // that reads the window would take.
            .delim => if (source[token.loc.start] == '/' and strings != 0) break else return unread(bytes, start),
            else => return unread(bytes, start),
        }
    }
    if (strings == 0) return unread(bytes, start);
    return .{ .text = .{ .start = start, .end = @intCast(bytes.items.len) } };
}

/// Takes back the bytes a value zui does not read appended from `start`.
fn unread(bytes: *std.ArrayList(u8), start: u32) ?Content {
    bytes.shrinkRetainingCapacity(start);
    return null;
}

/// The `content` of the declaration that wins among those of the rules of
/// `entries`, ranked as `Rules` ranks the declarations of an entry, or
/// `none` where no rule sets it.
pub fn contentOf(generated: *const Generated, rules: *const Rules, entries: []const u32) Content {
    var best: ?Content = null;
    var best_rank: u64 = 0;
    for (entries) |entry| {
        const run = generated.runs[rules.index.entries[entry].rule];
        const ranks = rules.ranks[entry];
        for (generated.declarations[run.start..run.end]) |declaration| {
            var rank = if (declaration.is_important) ranks.important else ranks.normal;
            rank.order = declaration.order;
            if (best == null or @backingInt(rank) > best_rank) {
                best = declaration.content;
                best_rank = @backingInt(rank);
            }
        }
    }
    return best orelse .none;
}

/// The text `content` gives, or null for no box.
pub fn textOf(generated: *const Generated, content: Content) ?[]const u8 {
    return switch (content) {
        .none => null,
        .text => |range| generated.bytes[range.start..range.end],
    };
}

/// The boxes that the entries of `index` filed under the keys of an element
/// that declares `declared` may give it, as `Ui` declares them.
pub fn plan(generated: *const Generated, index: *const Index, declared: Tape.Declared) Plan {
    var planner: Planner = .{ .generated = generated, .index = index };
    index.generated.reach(declared, &planner) catch |err| switch (err) {};
    return planner.plan;
}

const Planner = struct {
    generated: *const Generated,
    index: *const Index,
    plan: Plan = .{},

    pub fn visit(planner: *Planner, filing: @import("../match/Generated.zig").Filing) error{}!void {
        const box = switch (filing.generated) {
            .before => &planner.plan.before,
            .after => &planner.plan.after,
        };
        if (box.* == null) box.* = .{};
        const run = planner.generated.runs[planner.index.entries[filing.entry].rule];
        for (planner.generated.declarations[run.start..run.end]) |declaration| {
            const text = planner.generated.textOf(declaration.content) orelse continue;
            const longest: usize = if (box.*.?.text) |held| held.len else 0;
            if (text.len > longest) box.*.?.text = text;
        }
    }
};

/// The room of each generated box's text in one view's tape: how many bytes
/// its text child holds where the body declared it, which the cascade
/// writes the winner's text into. Kept from the restyle after a run of the
/// body for the restyles with no body after it, in declaration order.
pub const Rooms = struct {
    list: std.ArrayList(Room) = .empty,

    pub const Room = struct {
        /// The text child, as an index into the tape's `nodes`.
        node: u32,
        len: u32,
    };

    pub fn deinit(rooms: *Rooms, gpa: Allocator) void {
        rooms.list.deinit(gpa);
    }

    /// The room of the text at `node`, or 0 for a text whose room is not
    /// kept.
    pub fn of(rooms: *const Rooms, node: u32) u32 {
        const at = std.sort.binarySearch(Room, rooms.list.items, node, orderRoom) orelse return 0;
        return rooms.list.items[at].len;
    }

    fn orderRoom(node: u32, room: Room) std.math.Order {
        return std.math.order(node, room.node);
    }
};

/// Writes the text `content` gives into the text child of the generated box
/// at `node` of `tape`, within the room `room` that its body declared, and
/// returns whether the text changed. A box with no text child shows none.
pub fn writeText(generated: *const Generated, tape: *Tape, node: u32, content: Content, room: u32) bool {
    const nodes = tape.nodes.slice();
    const child = node + 1;
    if (nodes.items(.end)[node] <= child or nodes.items(.kind)[child] != .text) return false;
    const run = &tape.texts.items[nodes.items(.payload)[child]];
    const text = generated.textOf(content) orelse "";
    const len: u32 = @intCast(@min(text.len, room));
    const shown = tape.bytes.items[run.start..][0..len];
    if (run.len == len and std.mem.eql(u8, shown, text[0..len])) return false;
    @memcpy(shown, text[0..len]);
    run.len = len;
    // The line the text was shaped into and its size are of other bytes.
    run.line = .none;
    run.has_content = false;
    return true;
}

test {
    _ = @import("generated_examples.zig");
}
