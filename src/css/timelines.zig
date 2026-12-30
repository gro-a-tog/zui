//! A sheet's declarations of timelines of progress, read once, and their
//! cascade for one element: what an animation follows in place of the clock
//! (css-animations-2 §animation-timeline) and over which part of it
//! (scroll-animations-1 §timeline-ranges), and the timelines that an element
//! gives a name (§scroll-timelines-named, §view-timelines-named, and
//! pointer-animations-1 §2.3.2). `Motions` keeps them beside the longhands of
//! `animation`.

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
const Attachment = timelines.Attachment;
const Axis = timelines.Axis;
const Definition = timelines.Definition;
const Inset = timelines.Inset;
const Length = timelines.Length;
const Name = timelines.Name;
const Names = timelines.Names;
const Pointer = timelines.Pointer;
const Range = timelines.Range;
const RangeName = timelines.RangeName;
const RangePoint = timelines.RangePoint;
const Scope = timelines.Scope;
const Scroll = timelines.Scroll;
const Source = timelines.Source;
const Timeline = timelines.Timeline;
const View = timelines.View;

/// A property that the cascade keeps a winner of.
const Longhand = enum {
    animation_timeline,
    animation_range_start,
    animation_range_end,
    scroll_timeline_name,
    scroll_timeline_axis,
    view_timeline_name,
    view_timeline_axis,
    view_timeline_inset,
    pointer_timeline_name,
    pointer_timeline_axis,
    timeline_scope,
};

/// A property that a sheet declares: a longhand, or a shorthand of some.
const Property = enum {
    animation_timeline,
    animation_range,
    animation_range_start,
    animation_range_end,
    scroll_timeline,
    scroll_timeline_name,
    scroll_timeline_axis,
    view_timeline,
    view_timeline_name,
    view_timeline_axis,
    view_timeline_inset,
    pointer_timeline,
    pointer_timeline_name,
    pointer_timeline_axis,
    timeline_scope,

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
            .animation_range => &.{ .animation_range_start, .animation_range_end },
            .scroll_timeline => &.{ .scroll_timeline_name, .scroll_timeline_axis },
            .view_timeline => &.{ .view_timeline_name, .view_timeline_axis, .view_timeline_inset },
            .pointer_timeline => &.{ .pointer_timeline_name, .pointer_timeline_axis },
            inline else => |longhand| &.{@field(Longhand, @tagName(longhand))},
        };
    }

    /// Whether its value is a list of items.
    fn isList(property: Property) bool {
        return property != .timeline_scope;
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
    /// Where the range of an animation starts or ends.
    point: RangePoint,
    /// The name of a timeline, or null for `none`.
    name: ?Name,
    axis: Axis,
    inset: Inset,
    /// The whole of a `timeline-scope`.
    scope: Scope,
};

/// The initial value of `longhand`.
fn initialOf(longhand: Longhand) Item {
    const range: Range = .{};
    return switch (longhand) {
        .animation_timeline => .{ .timeline = null },
        .animation_range_start => .{ .point = range.start },
        .animation_range_end => .{ .point = range.end },
        .scroll_timeline_name, .view_timeline_name, .pointer_timeline_name => .{ .name = null },
        .scroll_timeline_axis, .view_timeline_axis, .pointer_timeline_axis => .{ .axis = .block },
        .view_timeline_inset => .{ .inset = .{} },
        .timeline_scope => .{ .scope = .none },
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
    /// What each set of winners has an element's animations follow, which an
    /// index into it stands for.
    followed: std.array_hash_map.Auto(Followed, void) = .empty,
    /// What each set of winners says of names, or null for nothing.
    named: std.hash_map.Auto(NamedKey, ?*const Names) = .empty,
    /// What `named` and the lengths of `items` hold.
    arena: std.heap.ArenaAllocator.State = .init,

    const OwnKey = struct { read: u32, digest: u64 };
    /// The reads of the longhands of `animation` that this file reads.
    const Followed = struct { timelines: u32, starts: u32, ends: u32 };
    /// The read of each property that names a timeline or says what one is.
    const NamedKey = std.enums.EnumFieldStruct(Naming, u32, none);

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
            // The shorthand `animation` sets the timeline back to the clock,
            // and the range to all of it (css-animations-2
            // §animation-shorthand).
            for (motions[motion_run.start..motion_run.end]) |read| {
                if (!read.sets.contains(.animation_name) or !read.sets.contains(.animation_duration)) continue;
                var reset: Read = .{ .declaration = read.declaration, .important = read.important, .sets = .empty, .inherits = read.inherits.contains(.animation_name) };
                for ([_]Longhand{ .animation_timeline, .animation_range_start, .animation_range_end }) |longhand| try declarations.setInitial(gpa, &reset, longhand);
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
        declarations.followed.deinit(gpa);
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
        var arena = declarations.arena.promote(gpa);
        defer declarations.arena = arena.state;
        for (longhands) |longhand| {
            const start: u32 = @intCast(declarations.items.items.len);
            var reader = value;
            while (true) {
                const item = try itemOf(arena.allocator(), &reader, property, longhand) orelse {
                    declarations.items.shrinkRetainingCapacity(mark);
                    return false;
                };
                try declarations.items.append(gpa, item);
                if (!property.isList() or !reader.isComma()) break;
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

    /// What the animations of the element `subject` follow, which the rules
    /// whose index entries are `entries` match, for `followedBy`, or `none`
    /// where they give no `animation-timeline`.
    pub fn followedOf(declarations: *Declarations, gpa: Allocator, rules: *const Rules, entries: []const u32, subject: ?*const Rules.Subject) Allocator.Error!u32 {
        if (declarations.runs.len == 0) return none;
        const followed: Followed = .{
            .timelines = try declarations.winnerFor(gpa, rules, .animation_timeline, entries, subject),
            .starts = try declarations.winnerFor(gpa, rules, .animation_range_start, entries, subject),
            .ends = try declarations.winnerFor(gpa, rules, .animation_range_end, entries, subject),
        };
        if (followed.timelines == none) return none;
        return @intCast((try declarations.followed.getOrPut(gpa, followed)).index);
    }

    /// The timeline that animation `i` of an element's list follows, by what
    /// `followedOf` returned, or null for the clock. A list that is shorter
    /// than that of the animations repeats.
    pub fn followedBy(declarations: *const Declarations, followed: u32, i: usize, is_duration_auto: bool) ?Attachment {
        const reads = declarations.followed.keys()[followed];
        const listed = declarations.itemsOf(reads.timelines, .animation_timeline);
        const starts = declarations.itemsOf(reads.starts, .animation_range_start);
        const ends = declarations.itemsOf(reads.ends, .animation_range_end);
        return .{
            .timeline = listed[i % listed.len].timeline orelse return null,
            .range = .{ .start = starts[i % starts.len].point, .end = ends[i % ends.len].point },
            .is_duration_auto = is_duration_auto,
        };
    }

    /// The list that `read` gives `longhand`, its initial value for `none`.
    fn itemsOf(declarations: *const Declarations, read: u32, comptime longhand: Longhand) []const Item {
        if (read == none) return &comptime [_]Item{initialOf(longhand)};
        const range = declarations.reads.items[read].lists.get(longhand);
        return declarations.items.items[range.start..range.end];
    }

    /// Whether the sheet's rule at index `rule` declares a longhand of a
    /// timeline.
    pub fn declares(declarations: *const Declarations, rule: usize) bool {
        return declarations.runs.len != 0 and declarations.runs[rule].len() != 0;
    }

    /// What the rules whose index entries are `entries` have the element
    /// `subject`, which they match, say of the names of timelines, or null for
    /// nothing. It lives as long as the sheet.
    pub fn namesOf(declarations: *Declarations, gpa: Allocator, rules: *const Rules, entries: []const u32, subject: *const Rules.Subject) Allocator.Error!?*const Names {
        if (declarations.runs.len == 0) return null;
        var key: NamedKey = .{};
        var is_any = false;
        inline for (@typeInfo(NamedKey).@"struct".field_names) |name| {
            @field(key, name) = try declarations.winnerFor(gpa, rules, @field(Longhand, name), entries, subject);
            is_any = is_any or @field(key, name) != none;
        }
        if (!is_any) return null;
        const found = try declarations.named.getOrPut(gpa, key);
        if (!found.found_existing) {
            errdefer declarations.named.removeByPtr(found.key_ptr);
            found.value_ptr.* = try declarations.define(gpa, &key);
        }
        return found.value_ptr.*;
    }

    /// What the lists of `key` say. A timeline that wins a name over another
    /// comes first: those of a scroll, of a view and then of the pointer, the
    /// last of a list before the others (scroll-animations-1 §4.2).
    fn define(declarations: *Declarations, gpa: Allocator, key: *const NamedKey) Allocator.Error!?*const Names {
        var arena = declarations.arena.promote(gpa);
        defer declarations.arena = arena.state;
        var definitions: std.ArrayList(Definition) = .empty;
        const insets = declarations.itemsOf(key.view_timeline_inset, .view_timeline_inset);
        inline for (.{ "scroll", "view", "pointer" }) |kind| {
            const name_field = kind ++ "_timeline_name";
            const axis_field = kind ++ "_timeline_axis";
            const names = declarations.itemsOf(@field(key, name_field), @field(Longhand, name_field));
            const axes = declarations.itemsOf(@field(key, axis_field), @field(Longhand, axis_field));
            var i = names.len;
            while (i > 0) {
                i -= 1;
                const name = names[i].name orelse continue;
                const axis = axes[i % axes.len].axis;
                try definitions.append(arena.allocator(), .{ .name = name, .timeline = if (comptime std.mem.eql(u8, kind, "scroll"))
                    .{ .scroll = .{ .scroller = .self, .axis = axis } }
                else if (comptime std.mem.eql(u8, kind, "view"))
                    .{ .view = .{ .axis = axis, .inset = insets[i % insets.len].inset } }
                else
                    .{ .pointer = .{ .source = .self, .axis = axis } } });
            }
        }
        const scope = declarations.itemsOf(key.timeline_scope, .timeline_scope)[0].scope;
        if (definitions.items.len == 0 and scope == .none) return null;
        const names = try arena.allocator().create(Names);
        names.* = .{ .definitions = definitions.items, .scope = scope };
        return names;
    }

    /// The read that gives `longhand` to the element `subject`, which the
    /// rules whose index entries are `entries` match, or `none`.
    fn winnerFor(declarations: *Declarations, gpa: Allocator, rules: *const Rules, longhand: Longhand, entries: []const u32, subject: ?*const Rules.Subject) Allocator.Error!u32 {
        return declarations.settle(gpa, rules, longhand, declarations.winnerAmong(rules, longhand, entries, subject), subject);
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
        // `readValue` keeps the lengths, which the scroller may measure anew.
        var reads_element = false;
        const source = try OwnMotions.writtenFor(gpa, core, element, try OwnMotions.readsOf(gpa, core.styles.?, core.styles.?.customsOf(element), waiting.needs), waiting.declaration, waiting.needs, .keeps, &reads_element);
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

/// A property that names a timeline of an element, says what one is, or says
/// where a name is found.
const Naming = enum {
    scroll_timeline_name,
    scroll_timeline_axis,
    view_timeline_name,
    view_timeline_axis,
    view_timeline_inset,
    pointer_timeline_name,
    pointer_timeline_axis,
    timeline_scope,
};

/// Whether a sheet that declares `property` may give an element a timeline
/// with a name, or scope one.
pub fn isNaming(property: properties.Name) bool {
    const found = Property.of(property) orelse return false;
    return std.meta.stringToEnum(Naming, @tagName(found.longhands()[0])) != null;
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
        _ = (itemOf(null, &reader, found, found.longhands()[0]) catch unreachable) orelse return false;
        if (!found.isList() or !reader.isComma()) return reader.isEnd();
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
/// or null where it is invalid. `arena` keeps a length that the element has a
/// part in, and without one the item is only good to say whether it is valid.
fn itemOf(arena: ?Allocator, reader: *values.Reader, property: Property, longhand: Longhand) Allocator.Error!?Item {
    switch (property) {
        .animation_timeline => {
            if (reader.isKeyword("auto")) return .{ .timeline = null };
            if (reader.isKeyword("none")) return .{ .timeline = .none };
            if (nameOf(reader)) |name| return .{ .timeline = .{ .named = name } };
            return .{ .timeline = try functionOf(arena, reader) orelse return null };
        },
        .animation_range_start => return .{ .point = try pointOf(arena, reader, .start) orelse return null },
        .animation_range_end => return .{ .point = try pointOf(arena, reader, .end) orelse return null },
        .animation_range => {
            const start = try pointOf(arena, reader, .start) orelse return null;
            const end = if (isItemEnd(reader)) endOf(start) else try pointOf(arena, reader, .end) orelse return null;
            return .{ .point = if (longhand == .animation_range_start) start else end };
        },
        .scroll_timeline_name, .view_timeline_name, .pointer_timeline_name => return .{ .name = if (reader.isKeyword("none")) null else nameOf(reader) orelse return null },
        .scroll_timeline_axis, .view_timeline_axis, .pointer_timeline_axis => return .{ .axis = keywordOf(Axis, reader) orelse return null },
        .view_timeline_inset => return .{ .inset = try insetOf(arena, reader) orelse return null },
        .timeline_scope => return .{ .scope = try scopeOf(arena, reader) orelse return null },
        .scroll_timeline, .pointer_timeline => {
            const name = try itemOf(arena, reader, .scroll_timeline_name, longhand) orelse return null;
            const axis: Axis = keywordOf(Axis, reader) orelse .block;
            return if (longhand == .scroll_timeline_name or longhand == .pointer_timeline_name) name else .{ .axis = axis };
        },
        .view_timeline => {
            const name = try itemOf(arena, reader, .view_timeline_name, longhand) orelse return null;
            const view = try viewOf(arena, reader) orelse return null;
            return switch (longhand) {
                .view_timeline_name => name,
                .view_timeline_axis => .{ .axis = view.axis },
                else => .{ .inset = view.inset },
            };
        },
    }
}

/// Whether nothing more of an item of a list, or of the arguments of a
/// function, is next.
fn isItemEnd(reader: *values.Reader) bool {
    const token = reader.peek() orelse return true;
    return token.tag == .comma or token.tag == .r_paren;
}

/// Reads `pointer()` (pointer-animations-1 §2.3.1), `scroll()` or `view()`
/// (scroll-animations-1 §2.2.1, §3.3.1).
fn functionOf(arena: ?Allocator, reader: *values.Reader) Allocator.Error!?Timeline {
    const function = reader.next() orelse return null;
    if (function.tag != .function) return null;
    const name = reader.functionName(function);
    const timeline: Timeline = if (tokenizer.eqlKeyword(name, "pointer"))
        .{ .pointer = argumentsOf(Pointer, "source", reader) orelse return null }
    else if (tokenizer.eqlKeyword(name, "scroll"))
        .{ .scroll = argumentsOf(Scroll, "scroller", reader) orelse return null }
    else if (tokenizer.eqlKeyword(name, "view"))
        .{ .view = try viewOf(arena, reader) orelse return null }
    else
        return null;
    return if (reader.isClose()) timeline else null;
}

/// Reads `[ <source> || <axis> ]?` into the fields `source` and `axis` of a
/// `T`.
fn argumentsOf(comptime T: type, comptime source: []const u8, reader: *values.Reader) ?T {
    var found_source: ?Source = null;
    var found_axis: ?Axis = null;
    while (!isItemEnd(reader)) {
        if (found_source == null) {
            found_source = keywordOf(Source, reader);
            if (found_source != null) continue;
        }
        if (found_axis != null) return null;
        found_axis = keywordOf(Axis, reader) orelse return null;
    }
    var arguments: T = .{};
    if (found_source) |found| @field(arguments, source) = found;
    if (found_axis) |found| arguments.axis = found;
    return arguments;
}

/// Reads `[ <axis> || <'view-timeline-inset'> ]?` to the end of the item.
fn viewOf(arena: ?Allocator, reader: *values.Reader) Allocator.Error!?View {
    var axis: ?Axis = null;
    var inset: ?Inset = null;
    while (!isItemEnd(reader)) {
        if (axis == null) {
            axis = keywordOf(Axis, reader);
            if (axis != null) continue;
        }
        if (inset != null) return null;
        inset = try insetOf(arena, reader) orelse return null;
    }
    const initial: View = .{};
    return .{ .axis = axis orelse initial.axis, .inset = inset orelse initial.inset };
}

/// Reads `[ auto | <length-percentage> ]{1,2}`.
fn insetOf(arena: ?Allocator, reader: *values.Reader) Allocator.Error!?Inset {
    var sides: [2]?Length = @splat(null);
    var count: usize = 0;
    while (count < 2) : (count += 1) {
        if (reader.isKeyword("auto")) continue;
        if (count == 1 and !isNumeric(reader)) break;
        sides[count] = try lengthOf(arena, reader) orelse return null;
    }
    if (count == 1) sides[1] = sides[0];
    return .{ .start = sides[0], .end = sides[1] };
}

/// Reads `normal | <length-percentage> | <timeline-range-name>
/// <length-percentage>?`, as where a range starts or ends.
fn pointOf(arena: ?Allocator, reader: *values.Reader, comptime side: enum { start, end }) Allocator.Error!?RangePoint {
    const initial: RangePoint = @field(@as(Range, .{}), @tagName(side));
    if (reader.isKeyword("normal")) return initial;
    const range = keywordOf(RangeName, reader);
    if (range != null and !isNumeric(reader)) return .{ .range = range, .at = initial.at };
    return .{ .range = range, .at = try lengthOf(arena, reader) orelse return null };
}

/// Where a range ends whose start `animation-range` gives alone.
fn endOf(start: RangePoint) RangePoint {
    const range: Range = .{};
    return .{ .range = start.range, .at = range.end.at };
}

/// Whether a number or a function is next.
fn isNumeric(reader: *values.Reader) bool {
    const token = reader.peek() orelse return false;
    return switch (token.tag) {
        .number, .percentage, .dimension, .function => true,
        else => false,
    };
}

/// Reads a `<length-percentage>`, whose tree `arena` keeps where it is no sum
/// of pixels and a percentage.
fn lengthOf(arena: ?Allocator, reader: *values.Reader) Allocator.Error!?Length {
    var nodes: [values.max_nodes]values.Node = undefined;
    var table: values.Table = .{ .nodes = &nodes };
    const value = values.parse(reader, .length_percentage, &table) orelse return null;
    if (table.len > nodes.len) return null;
    if (value == .numeric) {
        if (value.numeric.unit == .percent) return .percent(@floatCast(value.numeric.value));
        if (value.numeric.unit == .px) return .pixels(@floatCast(value.numeric.value));
    } else if (value.lengthPercentage(&nodes, .{})) |sum| {
        return .{ .sum = .{ .px = @floatCast(sum.length), .share = @floatCast(sum.fraction) } };
    }
    const allocator = arena orelse return .pixels(0);
    const calculation = try allocator.create(Length.Calculation);
    calculation.* = .{ .nodes = try allocator.dupe(values.Node, switch (value) {
        .numeric => |numeric| &.{.{ .tag = .value, .value = numeric }},
        .calc => |calc| calc.nodes(&nodes),
    }) };
    return .{ .calculation = calculation };
}

/// Reads the name of a tag of `T` if one is next.
pub fn keywordOf(comptime T: type, reader: *values.Reader) ?T {
    inline for (@typeInfo(T).@"enum".field_names) |name| {
        if (reader.isKeyword(comptime dashed(name))) return @field(T, name);
    }
    return null;
}

/// Whether the identifier `word` is a `<timeline-range-name>`.
pub fn isRangeName(word: []const u8) bool {
    inline for (@typeInfo(RangeName).@"enum".field_names) |name| {
        if (tokenizer.eqlKeyword(word, comptime dashed(name))) return true;
    }
    return false;
}

/// Reads the whole value of `timeline-scope`, or null where it is invalid.
fn scopeOf(arena: ?Allocator, reader: *values.Reader) Allocator.Error!?Scope {
    if (reader.isKeyword("none")) return .none;
    if (reader.isKeyword("all")) return .all;
    var names: std.ArrayList(Name) = .empty;
    while (true) {
        const name = nameOf(reader) orelse return null;
        if (arena) |gpa| try names.append(gpa, name);
        if (!reader.isComma()) return .{ .names = names.items };
    }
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

test "what the properties of a timeline take, as web-platform-tests has it" {
    const axes = [_][]const u8{ "block", "inline", "y", "x", "block, inline", "block, y, x, inline", "inline, inline, inline, inline", "INLINE" };
    const no_axes = [_][]const u8{ "abc", "10px", "auto", "none", "block inline", "block / inline", "block,", "" };
    const names = [_][]const u8{ "none", "--abc", "  --abc", "--aBc", "--foo, --bar", "none, none", "--a, none, --b" };
    const no_names = [_][]const u8{ "auto", "abc", "default", "10px", "foo bar", "--foo --bar", "\"foo\" \"bar\"", "rgb(1, 2, 3)", "#fefefe" };
    const pairs = [_][]const u8{ "none block", "none inline", "--abc x", "--inline inline", "--y block", "--a, --b, --c", "--a inline, --b block, --c y", "--auto" };
    const no_pairs = [_][]const u8{ "", "--abc --abc", "block none", "inline --abc", "default", ",", ",,block,,", "none none", "--abc x y" };
    const Case = struct { property: []const u8, valid: []const []const u8, invalid: []const []const u8 };
    // css/animation-timeline-parsing.html, css/animation-range-*parsing.html
    // and those of the properties that name a timeline
    for ([_]Case{
        .{ .property = "scroll-timeline-name", .valid = &names, .invalid = &no_names },
        .{ .property = "view-timeline-name", .valid = &names, .invalid = &no_names },
        .{ .property = "pointer-timeline-name", .valid = &names, .invalid = &no_names },
        .{ .property = "scroll-timeline-axis", .valid = &axes, .invalid = &no_axes },
        .{ .property = "view-timeline-axis", .valid = &axes, .invalid = &no_axes },
        .{ .property = "pointer-timeline-axis", .valid = &axes, .invalid = &no_axes },
        .{ .property = "scroll-timeline", .valid = &pairs, .invalid = &(no_pairs ++ .{ "--abc 1px", "--abc x auto" }) },
        .{ .property = "pointer-timeline", .valid = &pairs, .invalid = &(no_pairs ++ .{ "--abc 1px", "--abc x auto" }) },
        .{
            .property = "view-timeline",
            .valid = &(pairs ++ .{ "--a block auto", "--a block auto auto", "--a block 1px 2px", "--a 1px 2px inline", "--a auto auto block", "--a auto block", "--a 1px, none x 2em" }),
            .invalid = &(no_pairs ++ .{ "auto", "auto auto", "--abc 500kg", "--abc #ff0000", "--abc red red", "--abc 1px y 3px", "--abc 1px 2px 3px" }),
        },
        .{
            .property = "view-timeline-inset",
            .valid = &.{ "1px", "1px 2em", "calc(1em + 1px) 2px", "1px 2px, 3px 4px", "1px auto, auto 4px", "auto auto, auto auto", "10% -3vw", "0" },
            .invalid = &.{ "none", "foo bar", "\"foo\" \"bar\"", "#fefefe", "1px 2px 3px", "1px 2px auto", "auto 2px 3px", "auto auto auto", "1px / 2px", "1s", "3" },
        },
        .{
            .property = "timeline-scope",
            .valid = &.{ "none", "all", "--abc", "  --abc", "--aBc", "--foo, --bar", "--auto", "NONE" },
            .invalid = &.{ "none, abc", "all, abc", "none, --abc", "all, --abc", "--abc, none", "--abc, all", "--foo --bar", "--foo,", "10px", "foo bar", "\"foo\" \"bar\"", "rgb(1, 2, 3)", "#fefefe", "abc", "foo, bar", "auto" },
        },
        .{
            .property = "animation-timeline",
            .valid = &.{ "auto, none", "--test1, --test2, none, --test3, auto", "scroll()", " scroll() ", "scroll(inline)", "scroll(root)", "scroll(nearest inline)", "scroll(self block)", "scroll(y root)", "view()", "view(x)", "view(y 1px 2px)", "view(y auto)", "view(y auto 1px)", "view(1px 2px y)", "view(auto x)", "view(1px auto)", "view(2em calc(1% + 1em))", "view(auto auto)", "scroll(), view(), pointer()" },
            .invalid = &.{ "test1", "10px", "auto auto", "none none", "\"test\"", "scroll(abc root)", "scroll(abc)", "scroll(y abc)", "scroll(\"string\")", "scroll(x, root)", "scroll(1px)", "view(y 1px 2px 3px)", "view(1px y 3px)", "view(1px 2px 3px)", "view(abc block)", "view(y abc)", "view(\"string\")", "view(self)", "view(x, 1px)", "view() scroll()", "no-such()" },
        },
        .{
            .property = "animation-range-start",
            .valid = &.{ "normal", "cover", "cover 0%", "entry 1em", "exit-crossing -10%", "scroll 20%", "calc(10% + 1px)", "normal, entry-crossing 10%, 5px", "0" },
            .invalid = &.{ "none", "auto", "cover 0% entry 0%", "0% 100%", "50% cover", "cover normal", "peek 50%", "contain 1s", "cover, , 1%" },
        },
        .{
            .property = "animation-range",
            .valid = &.{ "normal", "normal normal", "cover", "cover cover", "cover 10% contain", "10% entry 20%", "entry 10% 20%", "10px", "0% normal, exit", "calc(1px + 2%) exit calc(3px)" },
            .invalid = &.{ "none", "cover 0% 0% 0%", "cover contain entry", "1% 2% 3%", "peek", "10% peek", "cover normal normal", "0% ,", "red 10%" },
        },
    }) |case| for ([_]struct { []const []const u8, bool }{ .{ case.valid, true }, .{ case.invalid, false }, .{ &.{ "initial", "inherit", "unset", "revert", "var(--a)" }, true }, .{ &.{ "initial initial", "inherit, none" }, false } }) |list| for (list[0]) |source| {
        errdefer std.debug.print("{s}: {s}\n", .{ case.property, source });
        var buffer: [256]u8 = undefined;
        var sheet = try Sheet.parseRecovering(testing.allocator, try std.mem.printSentinel(&buffer, "a {{ width: {s} }}", .{source}, 0));
        defer sheet.deinit(testing.allocator);
        // A declaration with no value is one that no parser keeps.
        const value: Sheet.Range = if (sheet.declarations.len == 1) sheet.declarations[0].value else .empty;
        try testing.expectEqual(list[1], isSupported(properties.lookup(case.property).?, .{ .tokens = sheet.tokens[value.start..value.end], .source = sheet.source }));
    };
}

test "an element names a timeline for each name of its lists, of a scroll before a view and a view before the pointer, the last before the others (scroll-animations-1 §4.2)" {
    const a: Name = .named("--a");
    const b: Name = .named("--b");
    const c: Name = .named("--c");
    const scrolls = struct {
        fn along(name: Name, axis: Axis) Definition {
            return .{ .name = name, .timeline = .{ .scroll = .{ .scroller = .self, .axis = axis } } };
        }
    };
    const views = struct {
        fn along(name: Name, axis: Axis, inset: Inset) Definition {
            return .{ .name = name, .timeline = .{ .view = .{ .axis = axis, .inset = inset } } };
        }
    };
    const one: Inset = .{ .start = .pixels(1), .end = .pixels(1) };
    const two: Inset = .{ .start = .pixels(1), .end = .pixels(2) };
    for ([_]struct { []const u8, []const Definition }{
        .{ "scroll-timeline: --a", &.{scrolls.along(a, .block)} },
        .{ "scroll-timeline: --a x", &.{scrolls.along(a, .x)} },
        .{ "scroll-timeline: --a y, --b", &.{ scrolls.along(b, .block), scrolls.along(a, .y) } },
        .{ "scroll-timeline: none inline, --b inline, none", &.{scrolls.along(b, .@"inline")} },
        // A list of axes repeats, and is cut to the names.
        .{ "scroll-timeline-name: --a, --b, --c; scroll-timeline-axis: inline, y", &.{ scrolls.along(c, .@"inline"), scrolls.along(b, .y), scrolls.along(a, .@"inline") } },
        .{ "scroll-timeline-name: --a; scroll-timeline-axis: y, x, inline", &.{scrolls.along(a, .y)} },
        .{ "scroll-timeline-axis: x; scroll-timeline: --a", &.{scrolls.along(a, .block)} },
        .{ "scroll-timeline: --a x; scroll-timeline: --b x 1px", &.{scrolls.along(a, .x)} },
        .{ "scroll-timeline-axis: x", &.{} },
        .{ "view-timeline: --a", &.{views.along(a, .block, .{})} },
        .{ "view-timeline: --a 1px 2px inline", &.{views.along(a, .@"inline", two)} },
        .{ "view-timeline: --a 1px, --b x", &.{ views.along(b, .x, .{}), views.along(a, .block, one) } },
        .{ "view-timeline: --a x 1px 2px; view-timeline-inset: auto 2px", &.{views.along(a, .x, .{ .end = .pixels(2) })} },
        .{ "view-timeline-inset: 1px 2px; view-timeline: --a", &.{views.along(a, .block, .{})} },
        .{ "view-timeline-name: --a, --b, --c; view-timeline-axis: x; view-timeline-inset: 1px, 1px 2px", &.{ views.along(c, .x, one), views.along(b, .x, two), views.along(a, .x, one) } },
        .{ "view-timeline: --a; scroll-timeline: --a x; pointer-timeline: --a y", &.{ scrolls.along(a, .x), views.along(a, .block, .{}), .{ .name = a, .timeline = .{ .pointer = .{ .axis = .y } } } } },
        .{ "view-timeline: --a; view-timeline: none", &.{} },
        .{ "--v: --a x 1px; view-timeline: var(--v)", &.{views.along(a, .x, one)} },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var buffer: [512]u8 = undefined;
        var window = try examples.open(&card, try std.mem.print(&buffer, ".card {{ {s} }}", .{case[0]}));
        defer window.deinit();
        const tape = &window.core.views.items(.tape)[Core.root];
        const found = window.core.scene.animations.timelines.named.get(tape.nodes.items(.key)[examples.find(&window, .named("card"))]);
        try testing.expectEqualDeep(case[1], if (found) |named| named.names.definitions else &.{});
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
