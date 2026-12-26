//! A sheet's declarations of timelines of progress, read once, and their
//! cascade for one element: what an animation follows in place of the clock
//! (css-animations-2 §animation-timeline), and the timelines that an element
//! gives a name (pointer-animations-1 §2.3.2). `Motions` keeps them beside
//! the longhands of `animation`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Motions = @import("Motions.zig");
const OwnMotions = @import("cascade/OwnMotions.zig");
const Rules = @import("cascade/Rules.zig");
const Sheet = @import("Sheet.zig");
const properties = @import("properties.zig");
const tokenizer = @import("tokenizer.zig");
const tree = @import("tree.zig");
const values = @import("values.zig");
const Core = @import("../Window.zig");
const timelines = @import("../animation/timelines.zig");
const Axis = timelines.Axis;
const Definition = timelines.Definition;
const Name = timelines.Name;
const Pointer = timelines.Pointer;
const Source = timelines.Source;
const Timeline = timelines.Timeline;

/// A property that the cascade keeps a winner of.
const Longhand = enum { animation_timeline, pointer_timeline_name, pointer_timeline_axis };

/// A property that a sheet declares: a longhand, or a shorthand of some.
const Property = enum {
    animation_timeline,
    pointer_timeline,
    pointer_timeline_name,
    pointer_timeline_axis,

    /// The property a declaration sets, or null for one of another part of
    /// CSS.
    fn of(name: properties.Name) ?Property {
        inline for (comptime std.enums.values(Property)) |property| {
            if (name == comptime properties.lookup(dashed(@tagName(property))).?) return property;
        }
        return null;
    }

    fn longhands(property: Property) []const Longhand {
        return switch (property) {
            .animation_timeline => &.{.animation_timeline},
            .pointer_timeline => &.{ .pointer_timeline_name, .pointer_timeline_axis },
            .pointer_timeline_name => &.{.pointer_timeline_name},
            .pointer_timeline_axis => &.{.pointer_timeline_axis},
        };
    }
};

fn dashed(comptime name: []const u8) []const u8 {
    comptime {
        var buffer: [name.len]u8 = undefined;
        _ = std.mem.replace(u8, name, "_", "-", &buffer);
        const final = buffer;
        return &final;
    }
}

/// One item of a longhand's list.
pub const Item = union(enum) {
    /// What an animation follows, or null for `auto`, the clock.
    timeline: ?Timeline,
    /// The name of a timeline, or null for `none`.
    name: ?Name,
    axis: Axis,
};

/// The initial value of `longhand`.
fn initialOf(longhand: Longhand) Item {
    return switch (longhand) {
        .animation_timeline => .{ .timeline = null },
        .pointer_timeline_name => .{ .name = null },
        .pointer_timeline_axis => .{ .axis = .block },
    };
}

/// What one declaration sets.
const Read = struct {
    /// Its index in `Sheet.declarations`.
    declaration: u32,
    important: bool,
    sets: std.EnumSet(Longhand),
    /// Whether it is `inherit`.
    inherits: bool = false,
    /// What its value needs of the element, for which `readOwn` reads it.
    needs: Rules.Needs = .empty,
    /// The range in `items` of each longhand it sets.
    lists: std.EnumArray(Longhand, Sheet.Range) = .initFill(.empty),
};

pub const none = std.math.maxInt(u32);

/// Every declaration of a timeline in the rules of a sheet that apply.
pub const Declarations = struct {
    /// The sheet's declarations, then what `readOwn` read of them for single
    /// elements.
    reads: std.ArrayList(Read) = .empty,
    items: std.ArrayList(Item) = .empty,
    /// For each rule of the sheet, its own in `reads`. Empty for a sheet that
    /// declares no timeline.
    runs: []const Sheet.Range = &.{},
    /// The read of each declaration for each value that `readOwn` found it to
    /// have. They stay as long as the sheet, as a program names few timelines.
    own: std.hash_map.Auto(OwnKey, u32) = .empty,
    /// The timelines that each pair of winners names.
    named: std.hash_map.Auto(NamedKey, []const Definition) = .empty,
    /// What `named` holds.
    arena: std.heap.ArenaAllocator.State = .init,

    const OwnKey = struct { read: u32, digest: u64 };
    const NamedKey = struct { names: u32, axes: u32 };

    pub const empty: Declarations = .{};

    /// Reads the declarations of `rules`, whose declarations of `animation`
    /// `runs` finds in `motions`, by rule.
    pub fn init(gpa: Allocator, rules: *const Rules, motions: []const Motions.Read, runs: []const Sheet.Range) Allocator.Error!Declarations {
        const sheet = &rules.sheet;
        const is_any = for (sheet.declarations) |declaration| {
            if (Property.of(declaration.property) != null) break true;
        } else false;
        if (!is_any) return .empty;
        var declarations: Declarations = .empty;
        errdefer declarations.deinit(gpa);
        const own_runs = try gpa.alloc(Sheet.Range, sheet.rules.len);
        declarations.runs = own_runs;
        for (own_runs, runs, 0..) |*run, motion_run, r| {
            const start: u32 = @intCast(declarations.reads.items.len);
            if (rules.index.hasDeclarations(@intCast(r)) and !rules.starting_rules.isSet(r)) {
                try declarations.readRun(gpa, rules, sheet.rules[r].declarations);
                var inside = sheet.children(@intCast(r));
                while (inside.next()) |child| {
                    if (sheet.rules[child].kind == .nested_declarations) try declarations.readRun(gpa, rules, sheet.rules[child].declarations);
                }
            }
            // The shorthand `animation` sets the timeline back to the clock
            // (css-animations-2 §animation-shorthand).
            for (motions[motion_run.start..motion_run.end]) |read| {
                if (!read.sets.contains(.animation_name) or !read.sets.contains(.animation_duration)) continue;
                var reset: Read = .{ .declaration = read.declaration, .important = read.important, .sets = .empty, .inherits = read.inherits.contains(.animation_name) };
                try declarations.setInitial(gpa, &reset, .animation_timeline);
                try declarations.reads.append(gpa, reset);
            }
            run.* = .{ .start = start, .end = @intCast(declarations.reads.items.len) };
        }
        return declarations;
    }

    pub fn deinit(declarations: *Declarations, gpa: Allocator) void {
        declarations.reads.deinit(gpa);
        declarations.items.deinit(gpa);
        gpa.free(declarations.runs);
        declarations.own.deinit(gpa);
        declarations.named.deinit(gpa);
        declarations.arena.promote(gpa).deinit();
        declarations.* = undefined;
    }

    /// Whether one waits for the element or inherits.
    pub fn asksElement(declarations: *const Declarations) bool {
        return for (declarations.reads.items) |read| {
            if (read.inherits or read.needs.count() != 0) break true;
        } else false;
    }

    fn readRun(declarations: *Declarations, gpa: Allocator, rules: *const Rules, range: Sheet.Range) Allocator.Error!void {
        const sheet = &rules.sheet;
        for (range.start..range.end) |d| {
            const declaration = sheet.declarations[d];
            const property = Property.of(declaration.property) orelse continue;
            // One of a rule inside a condition that is false.
            const skipped = std.sort.binarySearch(Rules.Skipped, rules.skipped, @as(u32, @intCast(d)), orderSkipped);
            if (skipped) |at| if (rules.skipped[at].reason == .condition) continue;
            var read: Read = .{ .declaration = @intCast(d), .important = declaration.important, .sets = .empty };
            const tokens = sheet.tokens[declaration.value.start..declaration.value.end];
            // A value that waits for the element is valid whatever it is
            // (css-values-5 §resolve-property).
            read.needs = Rules.needsOf(tokens, sheet.source, .opacity).intersectWith(.initMany(&.{ .customs, .attributes, .siblings }));
            if (read.needs.count() != 0) {
                read.sets = .initMany(property.longhands());
            } else if (!try declarations.readValue(gpa, property, .{ .tokens = tokens, .source = sheet.source }, &read)) continue;
            try declarations.reads.append(gpa, read);
        }
    }

    fn orderSkipped(d: u32, skipped: Rules.Skipped) std.math.Order {
        return std.math.order(d, skipped.declaration);
    }

    /// Reads the value of a declaration of `property` into `read`. Returns
    /// whether it is valid.
    fn readValue(declarations: *Declarations, gpa: Allocator, property: Property, value: values.Reader, read: *Read) Allocator.Error!bool {
        const longhands = property.longhands();
        if (isWideKeyword(value)) {
            var reader = value;
            read.inherits = reader.isKeyword("inherit");
            for (longhands) |longhand| try declarations.setInitial(gpa, read, longhand);
            return true;
        }
        const mark = declarations.items.items.len;
        for (longhands) |longhand| {
            const start: u32 = @intCast(declarations.items.items.len);
            var reader = value;
            while (true) {
                const item = itemOf(&reader, property, longhand) orelse {
                    declarations.items.shrinkRetainingCapacity(mark);
                    return false;
                };
                try declarations.items.append(gpa, item);
                if (!reader.isComma()) break;
            }
            if (!reader.isEnd()) {
                declarations.items.shrinkRetainingCapacity(mark);
                return false;
            }
            read.sets.insert(longhand);
            read.lists.set(longhand, .{ .start = start, .end = @intCast(declarations.items.items.len) });
        }
        return true;
    }

    fn setInitial(declarations: *Declarations, gpa: Allocator, read: *Read, longhand: Longhand) Allocator.Error!void {
        const start: u32 = @intCast(declarations.items.items.len);
        try declarations.items.append(gpa, initialOf(longhand));
        read.sets.insert(longhand);
        read.lists.set(longhand, .{ .start = start, .end = start + 1 });
    }

    /// The read, for `listOf`, of what the animations of the element
    /// `subject` follow, which the rules whose index entries are `entries`
    /// match, or `none` where they give no `animation-timeline`.
    pub fn timelineOf(declarations: *Declarations, gpa: Allocator, rules: *const Rules, entries: []const u32, subject: ?*const Rules.Subject) Allocator.Error!u32 {
        if (declarations.runs.len == 0) return none;
        return declarations.settle(gpa, rules, .animation_timeline, declarations.winnerAmong(rules, .animation_timeline, entries, subject), subject);
    }

    /// The timelines an element's animations follow, one for each name of
    /// `animation-name` and then again from the first, by what `timelineOf`
    /// returned.
    pub fn listOf(declarations: *const Declarations, read: u32) []const Item {
        return declarations.itemsOf(read, .animation_timeline);
    }

    fn itemsOf(declarations: *const Declarations, read: u32, longhand: Longhand) []const Item {
        const range = declarations.reads.items[read].lists.get(longhand);
        return declarations.items.items[range.start..range.end];
    }

    /// Whether the sheet's rule at index `rule` declares a longhand of a
    /// timeline.
    pub fn declares(declarations: *const Declarations, rule: usize) bool {
        return declarations.runs.len != 0 and declarations.runs[rule].len() != 0;
    }

    /// The timelines that the rules whose index entries are `entries` have
    /// the element `subject`, which they match, name. They live as long as
    /// the sheet.
    pub fn definitionsOf(declarations: *Declarations, gpa: Allocator, rules: *const Rules, entries: []const u32, subject: *const Rules.Subject) Allocator.Error![]const Definition {
        if (declarations.runs.len == 0) return &.{};
        const names = try declarations.settle(gpa, rules, .pointer_timeline_name, declarations.winnerAmong(rules, .pointer_timeline_name, entries, subject), subject);
        if (names == none) return &.{};
        const axes = try declarations.settle(gpa, rules, .pointer_timeline_axis, declarations.winnerAmong(rules, .pointer_timeline_axis, entries, subject), subject);
        const found = try declarations.named.getOrPut(gpa, .{ .names = names, .axes = axes });
        if (!found.found_existing) {
            errdefer declarations.named.removeByPtr(found.key_ptr);
            found.value_ptr.* = try declarations.define(gpa, names, axes);
        }
        return found.value_ptr.*;
    }

    /// The timelines that the names of read `names` and the axes of read
    /// `axes` define. The last of a name comes first, since it wins
    /// (scroll-animations-1 §4.2).
    fn define(declarations: *Declarations, gpa: Allocator, names: u32, axes: u32) Allocator.Error![]const Definition {
        var arena = declarations.arena.promote(gpa);
        defer declarations.arena = arena.state;
        const name_list = declarations.itemsOf(names, .pointer_timeline_name);
        const axis_list: []const Item = if (axes == none) &.{initialOf(.pointer_timeline_axis)} else declarations.itemsOf(axes, .pointer_timeline_axis);
        var definitions: std.ArrayList(Definition) = try .initCapacity(arena.allocator(), name_list.len);
        var i = name_list.len;
        while (i > 0) {
            i -= 1;
            const name = name_list[i].name orelse continue;
            definitions.appendAssumeCapacity(.{ .name = name, .axis = axis_list[i % axis_list.len].axis });
        }
        return definitions.items;
    }

    /// The read among those of `entries` that gives `longhand` to the
    /// element they match, or `none`.
    fn winnerAmong(declarations: *const Declarations, rules: *const Rules, longhand: Longhand, entries: []const u32, subject: ?*const Rules.Subject) u32 {
        var winner: Winner = .{};
        for (entries) |entry| winner.weigh(declarations, rules, longhand, entry, subject);
        return winner.read;
    }

    const Winner = struct {
        read: u32 = none,
        rank: Rules.Rank = undefined,

        fn weigh(winner: *Winner, declarations: *const Declarations, rules: *const Rules, longhand: Longhand, entry: u32, subject: ?*const Rules.Subject) void {
            const run = declarations.runs[rules.index.entries[entry].rule];
            if (run.len() == 0) return;
            const ranks = rules.ranksAt(entry, subject);
            for (declarations.reads.items[run.start..run.end], run.start..) |read, r| {
                if (!read.sets.contains(longhand)) continue;
                var rank = if (read.important) ranks.important else ranks.normal;
                rank.order = @intCast(@min(read.declaration, std.math.maxInt(u22)));
                if (winner.read != none and rank.isBelow(winner.rank)) continue;
                winner.* = .{ .read = @intCast(r), .rank = rank };
            }
        }
    };

    /// What `winner` of `longhand` computes to for the element `subject`: its
    /// value there where it waits for the element, and where it says
    /// `inherit` what the parent has.
    fn settle(declarations: *Declarations, gpa: Allocator, rules: *const Rules, longhand: Longhand, winner: u32, subject: ?*const Rules.Subject) Allocator.Error!u32 {
        if (winner == none) return none;
        const known = subject orelse {
            const read = declarations.reads.items[winner];
            return if (read.inherits or read.needs.count() != 0) none else winner;
        };
        var element = known.element;
        var at = winner;
        while (at != none) {
            if (declarations.reads.items[at].needs.count() != 0) at = try declarations.readOwn(gpa, rules, known.core, element, at);
            if (!declarations.reads.items[at].inherits) break;
            element = tree.parent(known.core, element) orelse return none;
            at = declarations.winnerOf(rules, longhand, &.{ .core = known.core, .element = element });
        }
        return at;
    }

    /// The read that gives `longhand` to the element `subject`, by the rules
    /// that matched it last, or `none`.
    fn winnerOf(declarations: *const Declarations, rules: *const Rules, longhand: Longhand, subject: *const Rules.Subject) u32 {
        const styles = subject.core.styles orelse return none;
        var winner: Winner = .{};
        for (styles.matched.rulesOf(subject.element)) |entry| {
            if (styles.isApplying(subject.core, subject.element, entry)) winner.weigh(declarations, rules, longhand, entry, subject);
        }
        return winner.read;
    }

    /// Reads declaration `read`, which waits for the element, as what it
    /// computes to for `element`: `unset` where it is invalid at
    /// computed-value time (css-variables-1 §invalid-at-computed-value-time).
    fn readOwn(declarations: *Declarations, gpa: Allocator, rules: *const Rules, core: *const Core, element: tree.Element, read: u32) Allocator.Error!u32 {
        const waiting = declarations.reads.items[read];
        var counts_siblings = false;
        const source = try OwnMotions.writtenFor(gpa, core, element, waiting.declaration, waiting.needs, &counts_siblings);
        const key: OwnKey = .{ .read = read, .digest = std.hash.Wyhash.hash(0, source orelse "") };
        if (declarations.own.get(key)) |found| return found;
        try declarations.own.ensureUnusedCapacity(gpa, 1);
        var sheet = try Sheet.parseRecovering(gpa, source orelse "");
        defer sheet.deinit(gpa);
        const property = Property.of(rules.sheet.declarations[waiting.declaration].property).?;
        var own: Read = .{ .declaration = waiting.declaration, .important = waiting.important, .sets = .empty };
        const is_read = sheet.declarations.len == 1 and is_read: {
            const value = sheet.declarations[0].value;
            break :is_read try declarations.readValue(gpa, property, .{ .tokens = sheet.tokens[value.start..value.end], .source = sheet.source }, &own);
        };
        if (!is_read) for (property.longhands()) |longhand| try declarations.setInitial(gpa, &own, longhand);
        const index: u32 = @intCast(declarations.reads.items.len);
        try declarations.reads.append(gpa, own);
        declarations.own.putAssumeCapacity(key, index);
        return index;
    }
};

/// Whether a sheet that declares `property` may give an element a timeline
/// with a name.
pub fn isNaming(property: properties.Name) bool {
    return switch (Property.of(property) orelse return false) {
        .animation_timeline => false,
        .pointer_timeline, .pointer_timeline_name, .pointer_timeline_axis => true,
    };
}

/// Whether `property` is one that this file reads from the sheet.
pub fn isRead(property: properties.Name) bool {
    return Property.of(property) != null;
}

/// Whether zui supports `value` for `property`, which `isRead` names.
pub fn isSupported(property: properties.Name, value: values.Reader) bool {
    const found = Property.of(property) orelse return false;
    if (isWideKeyword(value) or Rules.needsOf(value.tokens, value.source, .opacity).contains(.customs)) return true;
    var reader = value;
    while (true) {
        _ = itemOf(&reader, found, found.longhands()[0]) orelse return false;
        if (!reader.isComma()) return reader.isEnd();
    }
}

/// Whether `value` is one CSS-wide keyword.
fn isWideKeyword(value: values.Reader) bool {
    var reader = value;
    return for ([_][]const u8{ "initial", "inherit", "unset", "revert", "revert-layer", "revert-rule" }) |keyword| {
        if (reader.isKeyword(keyword)) break reader.isEnd();
    } else false;
}

/// Reads one item of the list of `property`, as what it gives `longhand`,
/// or null where it is invalid.
fn itemOf(reader: *values.Reader, property: Property, longhand: Longhand) ?Item {
    switch (property) {
        .animation_timeline => {
            if (reader.isKeyword("auto")) return .{ .timeline = null };
            if (reader.isKeyword("none")) return .{ .timeline = .none };
            if (nameOf(reader)) |name| return .{ .timeline = .{ .named = name } };
            return .{ .timeline = .{ .pointer = pointerOf(reader) orelse return null } };
        },
        .pointer_timeline_name => return .{ .name = if (reader.isKeyword("none")) null else nameOf(reader) orelse return null },
        .pointer_timeline_axis => return .{ .axis = keywordOf(Axis, reader) orelse return null },
        .pointer_timeline => {
            const name = itemOf(reader, .pointer_timeline_name, .pointer_timeline_name) orelse return null;
            const axis: Item = if (keywordOf(Axis, reader)) |found| .{ .axis = found } else initialOf(.pointer_timeline_axis);
            return if (longhand == .pointer_timeline_name) name else axis;
        },
    }
}

/// Reads `pointer( [ <source> || <axis> ]? )` (pointer-animations-1 §2.3.1).
fn pointerOf(reader: *values.Reader) ?Pointer {
    const function = reader.next() orelse return null;
    if (function.tag != .function or !tokenizer.eqlKeyword(reader.functionName(function), "pointer")) return null;
    var source: ?Source = null;
    var axis: ?Axis = null;
    while (!reader.isClose()) {
        if (source == null) {
            source = keywordOf(Source, reader);
            if (source != null) continue;
        }
        if (axis != null) return null;
        axis = keywordOf(Axis, reader) orelse return null;
    }
    const initial: Pointer = .{};
    return .{ .source = source orelse initial.source, .axis = axis orelse initial.axis };
}

/// Reads the name of a tag of `T` if one is next.
fn keywordOf(comptime T: type, reader: *values.Reader) ?T {
    inline for (@typeInfo(T).@"enum".field_names) |name| {
        if (reader.isKeyword(name)) return @field(T, name);
    }
    return null;
}

/// Reads a `<dashed-ident>` if one is next.
fn nameOf(reader: *values.Reader) ?Name {
    const token = reader.peek() orelse return null;
    if (token.tag != .ident) return null;
    // Two spellings of a name, one with an escape, are one name.
    var hasher: std.hash.Wyhash = .init(0);
    var points: tokenizer.CodePoints = .{ .raw = reader.text(token) };
    var count: usize = 0;
    while (points.next()) |point| : (count += 1) {
        if (count < 2 and point != '-') return null;
        var buffer: [4]u8 = undefined;
        hasher.update(buffer[0 .. std.unicode.utf8Encode(point, &buffer) catch unreachable]);
    }
    if (count < 2) return null;
    _ = reader.next();
    return @fromBackingInt(hasher.final());
}

const testing = std.testing;
const animation = @import("../animation.zig");
const examples = @import("cascade/examples.zig");
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const TestWindow = @import("../testing.zig").Window;

/// The first animation that the sheet gives the element named `id`.
fn declaredFor(window: *const TestWindow, id: Tape.Id) *const style.Animation {
    const node = examples.find(window, id);
    return for (window.core.styles.?.motionsOf(0)) |found| {
        if (found.node == node) break found.animation.?;
    } else @panic("the element has no animation");
}

const fade = "@keyframes fade { from { opacity: 0 } to { opacity: 0.8 } } ";

const card: examples.Element = .{ .box = .{ .id = .named("card"), .classes = examples.classes(&.{"card"}) } };

test "animation-timeline takes auto, none, a dashed name or pointer(), whose source and axis come in either order (pointer-animations-1 §2.3.1)" {
    const before: Timeline = .{ .pointer = .{ .source = .root, .axis = .y } };
    for ([_]struct { []const u8, ?Timeline }{
        .{ "auto", null },
        .{ "none", .none },
        .{ "NONE", .none },
        .{ "--card", .{ .named = .named("--card") } },
        .{ "--c\\61rd", .{ .named = .named("--card") } },
        .{ "pointer()", .{ .pointer = .{ .source = .self, .axis = .@"inline" } } },
        .{ "pointer( nearest )", .{ .pointer = .{ .source = .nearest, .axis = .@"inline" } } },
        .{ "pointer(block)", .{ .pointer = .{ .source = .self, .axis = .block } } },
        .{ "Pointer(x Root)", .{ .pointer = .{ .source = .root, .axis = .x } } },
        .{ "pointer(self y)", .{ .pointer = .{ .source = .self, .axis = .y } } },
        .{ "initial", null },
        .{ "unset", null },
        .{ "revert", null },
        .{ "inherit", null },
        .{ "var(--missing)", null },
        .{ "var(--missing, none)", .none },
        .{ "var(--set)", .{ .pointer = .{ .source = .nearest, .axis = .x } } },
        // An invalid one leaves the declaration before it.
        .{ "card", before },
        .{ "-card", before },
        .{ "\"--card\"", before },
        .{ "pointer(self root)", before },
        .{ "pointer(x y)", before },
        .{ "pointer(self, x)", before },
        .{ "pointer(--card)", before },
        .{ "pointer", before },
        .{ "none auto", before },
        .{ "none,", before },
        .{ "", before },
    }) |case| {
        errdefer std.debug.print("animation-timeline: {s}\n", .{case[0]});
        var buffer: [512]u8 = undefined;
        var window = try examples.open(&card, try std.mem.print(&buffer, "{s} .card {{ --set: pointer(nearest x); animation: fade; animation-timeline: pointer(root y); animation-timeline: {s} }}", .{ fade, case[0] }));
        defer window.deinit();
        const attachment = declaredFor(&window, .named("card")).timeline;
        try testing.expectEqualDeep(case[1], if (attachment) |found| found.timeline else null);
    }
}

test "each animation takes its timeline from the list in turn, and the shorthand sets it back to the clock (css-animations-2 §animation-timeline)" {
    const x: Timeline = .{ .pointer = .{ .axis = .x } };
    const y: Timeline = .{ .pointer = .{ .axis = .y } };
    for ([_]struct { []const u8, [3]?Timeline }{
        .{ ".card { animation: fade, rise, turn; animation-timeline: pointer(x), pointer(y) }", .{ x, y, x } },
        .{ ".card { animation: fade, rise, turn; animation-timeline: auto, pointer(y), none }", .{ null, y, .none } },
        .{ ".card { animation-timeline: pointer(x); animation: fade, rise, turn }", .{ null, null, null } },
        .{ ".card.card { animation-timeline: pointer(x) } .card { animation: fade, rise, turn }", .{ x, x, x } },
        .{ ".card.card { animation: fade, rise, turn } .card { animation-timeline: pointer(x) }", .{ null, null, null } },
        .{ ".card { animation-timeline: pointer(x) !important; animation: fade, rise, turn }", .{ x, x, x } },
        // A shorthand that is invalid sets nothing back, and one with a
        // `var()` does.
        .{ ".card { animation: fade, rise, turn; animation-timeline: pointer(x); animation: 1s 2s 3s }", .{ x, x, x } },
        .{ ".card { --a: fade, rise, turn; animation-timeline: pointer(x); animation: var(--a) }", .{ null, null, null } },
        .{ "@media (width > 1px) { .card { animation: fade, rise, turn; animation-timeline: pointer(x) } }", .{ x, x, x } },
        .{ ".card { animation: fade, rise, turn; @media (width > 1px) { animation-timeline: pointer(x) } }", .{ x, x, x } },
        .{ ".card { animation: fade, rise, turn } @media (width < 1px) { .card { animation-timeline: pointer(x) } }", .{ null, null, null } },
        .{ ".card { animation: fade, rise, turn } @supports (display: none-such) { .card { animation-timeline: pointer(x) } }", .{ null, null, null } },
        .{ ".card { animation: fade, rise, turn } @supports (animation-timeline: pointer()) and (pointer-timeline: --a x) { .card { animation-timeline: pointer(x) } }", .{ x, x, x } },
        .{ ".card { animation: fade, rise, turn } @supports (animation-timeline: no-such()) or (pointer-timeline: a) { .card { animation-timeline: pointer(x) } }", .{ null, null, null } },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var buffer: [1024]u8 = undefined;
        var window = try examples.open(&card, try std.mem.print(&buffer, "{s} @keyframes rise {{ to {{ translate: 0 10px }} }} @keyframes turn {{ to {{ rotate: 10deg }} }} {s}", .{ fade, case[0] }));
        defer window.deinit();
        var item: ?*const style.Animation = declaredFor(&window, .named("card"));
        for (case[1]) |expected| {
            try testing.expectEqualDeep(expected, if (item.?.timeline) |found| found.timeline else null);
            item = item.?.next;
        }
        try testing.expectEqual(null, item);
    }
}

test "a timeline that inherits is the one the parent's rules give it (css-cascade-5 §inheriting)" {
    const root: examples.Element = .{ .box = .{ .id = .named("outer"), .classes = examples.classes(&.{"outer"}) }, .children = &.{card} };
    var window = try examples.open(&root, fade ++
        \\.outer { --t: pointer(root y); animation-timeline: var(--t) }
        \\.card { --t: none; animation: fade; animation-timeline: inherit }
    );
    defer window.deinit();
    try testing.expectEqualDeep(Timeline{ .pointer = .{ .source = .root, .axis = .y } }, declaredFor(&window, .named("card")).timeline.?.timeline);
}

/// How far along `fade` the element named `id` is, or null while the
/// animation gives no value.
fn progressOf(window: *const TestWindow, id: Tape.Id) ?f32 {
    const tape = &window.core.views.items(.tape)[Core.root];
    const opacity = if (tape.decorOf(examples.find(window, id))) |at| tape.decors.items[at].opacity else 1;
    return if (opacity == 1) null else opacity / 0.8;
}

fn expectProgress(expected: ?f32, window: *const TestWindow, id: Tape.Id) !void {
    const progress = progressOf(window, id);
    errdefer std.debug.print("expected {?d}, found {?d}\n", .{ expected, progress });
    if (expected == null or progress == null) return testing.expect(expected == null and progress == null);
    try testing.expectApproxEqAbs(expected.?, progress.?, 0.0001);
}

fn movePointer(window: *TestWindow, at: geometry.Point) !void {
    try window.dispatch(.{ .pointer_move = at });
    try window.runFrameTimers();
    try window.frame();
}

test "the longhands of an animation time it by the length of its timeline, as web-platform-tests has them (web-animations-2 §2.3)" {
    // scroll-animations/css/progress-based-animation-animation-longhand-properties.tentative.html
    for ([_]struct { []const u8, f32, ?f32 }{
        .{ "animation-duration: 10s", 0.25, 0.25 },
        .{ "animation-duration: 0s; animation-fill-mode: forwards", 0.25, 1 },
        .{ "animation-iteration-count: 2", 0.25, 0.5 },
        .{ "animation-iteration-count: 4", 0.25, 0 },
        .{ "animation-iteration-count: 0; animation-fill-mode: forwards", 0.25, 0 },
        .{ "animation-iteration-count: infinite; animation-fill-mode: forwards", 0.25, 1 },
        .{ "animation-direction: reverse", 0.25, 0.75 },
        .{ "animation-direction: alternate; animation-iteration-count: 2", 0.1, 0.2 },
        .{ "animation-direction: alternate; animation-iteration-count: 2", 0.6, 0.8 },
        .{ "animation-direction: alternate-reverse; animation-iteration-count: 2", 0.1, 0.8 },
        .{ "animation-direction: alternate-reverse; animation-iteration-count: 2", 0.6, 0.2 },
        .{ "animation-delay: 10s", 0.25, null },
        .{ "animation-delay: 10s", 0.5, 0 },
        .{ "animation-delay: 10s", 0.75, 0.5 },
        .{ "animation-delay: -5s", 0.2, 0.6 },
        .{ "animation-delay: 10s; animation-fill-mode: backwards", 0.25, 0 },
        .{ "animation-timing-function: steps(2)", 0.75, 0.5 },
        // A duration of `auto` leaves no room for a delay.
        .{ "animation-duration: auto; animation-delay: 10s", 0.25, 0.25 },
        .{ "animation-duration: auto; animation-iteration-count: 2", 0.25, 0.5 },
        .{ "animation-duration: auto", 1, 1 },
        .{ "animation-duration: auto; animation-timeline: none", 0.5, null },
        .{ "animation-duration: auto; animation-timeline: none; animation-fill-mode: both", 0.5, null },
        .{ "animation-duration: auto; animation-timeline: --missing; animation-fill-mode: both", 0.5, null },
        // On the clock an `auto` duration is over at once.
        .{ "animation-duration: auto; animation-timeline: auto; animation-fill-mode: forwards", 0.25, 1 },
    }) |case| {
        errdefer std.debug.print("{s} at {d}\n", .{ case[0], case[1] });
        var buffer: [512]u8 = undefined;
        var window = try examples.open(&card, try std.mem.print(&buffer, "{s} .card {{ width: 100px; height: 40px; animation: fade 10s linear; animation-timeline: pointer(x); {s} }}", .{ fade, case[0] }));
        defer window.deinit();
        try movePointer(&window, .{ .x = 100 * case[1], .y = 20 });
        try expectProgress(case[2], &window, .named("card"));
    }
}

test "a name is that of the nearest element around the animation that has it, or else of the last in tree order (scroll-animations-1 §4.2)" {
    const root: examples.Element = .{ .box = .{ .id = .named("root"), .classes = examples.classes(&.{"root"}) }, .children = &.{
        .{ .box = .{ .id = .named("first"), .classes = examples.classes(&.{"first"}) }, .children = &.{card} },
        .{ .box = .{ .id = .named("second"), .classes = examples.classes(&.{"second"}) } },
        .{ .box = .{ .id = .named("third"), .classes = examples.classes(&.{"third"}) } },
    } };
    const layout = fade ++ ".root { flex-direction: row; width: 1000px; height: 100px } .first, .second { width: 200px; height: 100px } .third { width: 400px; height: 100px } " ++
        ".card { width: 50px; height: 50px; animation: fade linear; animation-timeline: --t } ";
    // The pointer is at 100 of the window, 100 of first, -100 of second, and
    // half way down each.
    for ([_]struct { []const u8, ?f32 }{
        .{ ".root { pointer-timeline: --t x }", 0.1 },
        .{ ".root { pointer-timeline: --t x } .first { pointer-timeline: --t x }", 0.5 },
        .{ ".root { pointer-timeline: --t x } .first { pointer-timeline: --t x } .card { pointer-timeline: --t y }", 1 },
        .{ ".root { pointer-timeline: --t x } .first { pointer-timeline: --other x }", 0.1 },
        // The axis is `block` unless the sheet says otherwise.
        .{ ".root { pointer-timeline: --t }", 0.5 },
        .{ ".root { pointer-timeline-name: --t; pointer-timeline-axis: x }", 0.1 },
        .{ ".root { pointer-timeline: --other y, --t inline }", 0.1 },
        .{ ".root { pointer-timeline-name: --other, --t; pointer-timeline-axis: y, x }", 0.1 },
        .{ ".root { pointer-timeline-name: --other, --t; pointer-timeline-axis: x }", 0.1 },
        .{ ".root { pointer-timeline: --t y, --t x }", 0.1 },
        .{ ".root { pointer-timeline: none, --t x }", 0.1 },
        .{ ".root { pointer-timeline: --t x; pointer-timeline: --t z }", 0.1 },
        .{ ".root { --n: --t x; pointer-timeline: var(--n) }", 0.1 },
        .{ ".second { pointer-timeline: --t y }", 0.5 },
        .{ ".second { pointer-timeline: --t x } .third { pointer-timeline: --t y }", 0.5 },
        .{ ".second { pointer-timeline: --t y } .third { pointer-timeline: --t x }", null },
        .{ ".root { pointer-timeline: --t x; pointer-timeline: none }", null },
        .{ ".root { pointer-timeline: --t x } .root { pointer-timeline-name: initial }", null },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var buffer: [1024]u8 = undefined;
        var window = try examples.open(&root, try std.mem.print(&buffer, "{s}{s}", .{ layout, case[0] }));
        defer window.deinit();
        try movePointer(&window, .{ .x = 100, .y = 50 });
        try expectProgress(case[1], &window, .named("card"));
        try testing.expectEqual(0, window.core.stats.views_rendered);
    }
}
