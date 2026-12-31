//! Decides what the checks of a page come to. zui writes no value back as
//! text, so a check compares two meanings: two texts mean the same when the
//! cascade computes the same style from them. A value that computes what saying
//! nothing computes proves nothing by that alone, and passes only where the
//! page's other values show that zui tells them apart. Modelled on
//! std/testing.zig, whose expectations each compare two values and say how they
//! differ.

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const css = zui.css;
const Style = css.cascade.Style;
const Document = @import("../Document.zig");
const Dom = @import("../Dom.zig");
const Checks = @import("Checks.zig");
const Check = Checks.Check;
const meaning = @import("meaning.zig");
const rules = @import("rules.zig");
const stages = @import("stage.zig");
const texts = @import("texts.zig");
const Copy = stages.Copy;
const Tolerance = meaning.Tolerance;
const View = stages.View;

pub const Source = stages.Source;

/// What a check comes to.
pub const Verdict = enum {
    /// zui does what the page expects.
    pass,
    /// zui knows no property of the name, or moves none in a check of a motion.
    unknown,
    /// zui knows the property and takes no such value.
    refused,
    /// zui takes the value, and what it computes tells it from no other.
    untold,
    /// zui takes what is no value.
    taken,
    /// zui takes the value for something else.
    wrong,
    /// Nothing here decides it.
    unread,
};

pub const Result = struct {
    verdict: Verdict,
    /// What the verdict rests on, for a person.
    why: []const u8 = "",
};

const shows_nothing: Result = .{ .verdict = .unread, .why = "an element that shows nothing" };

/// Where the transition of a check starts: at what its element showed before, as the
/// page has it, or at a starting style of one that had no style before
/// (css-transitions-2 §defining-before-change-style). Any other check is then
/// left unread.
pub const Start = enum { before_change, starting_style };

/// Decides `checks`, in their order. The results live in `arena`.
pub fn judge(comptime Backend: type, arena: Allocator, source: Source, text_options: zui.text.System(Backend.Text).Options, checks: *const Checks, start: Start) ![]Result {
    const results = try arena.alloc(Result, checks.list.items.len);
    @memset(results, .{ .verdict = .unread, .why = "not decided" });
    for (checks.states.items, 0..) |*state, i| {
        var quiet: Quiet = .{};
        var next: usize = 0;
        while (next < checks.list.items.len) {
            var judged: Judged(Backend) = .{ .arena = arena, .stage = try .init(arena, source, text_options, state), .checks = checks, .results = results, .quiet = &quiet, .start = start };
            next = try judged.take(state, @intCast(i), next);
            if (judged.stage.copies.items.len == 0) continue;
            try judged.stage.show();
            defer judged.stage.deinit();
            for (judged.asks.items) |*ask| results[ask.check] = try judged.decide(ask);
        }
        for (quiet.checks.items) |one| {
            if (quiet.alive.contains(try keyOf(arena, one.view, &checks.list.items[one.check]))) results[one.check] = .{ .verdict = .pass };
        }
    }
    return results;
}

/// The most copies that one window holds, since the time to match a rule for
/// each with every element grows with their square.
const max_copies = 250;

/// What the windows of one state of the page leave to the end: the checks whose
/// value means what saying nothing does, and the properties of which another
/// check tells that some value means something, each as one view has it.
const Quiet = struct {
    checks: std.ArrayList(struct { check: u32, view: View }) = .empty,
    alive: std.array_hash_map.String(void) = .empty,
};

/// The name of what `check` asks about, on its element, as `view` has it.
fn keyOf(arena: Allocator, view: View, check: *const Check) Allocator.Error![]const u8 {
    return arena.print("{t} {?d} {s} {s} {s}", .{ view, check.target, check.property, check.longhand, check.before });
}

/// The checks of one state of the page.
fn Judged(comptime Backend: type) type {
    return struct {
        const Self = @This();

        arena: Allocator,
        stage: stages.Stage(Backend),
        checks: *const Checks,
        results: []Result,
        quiet: *Quiet,
        start: Start,
        asks: std.ArrayList(Ask) = .empty,
        /// The names of the rules that `addKeyframes` added.
        keyframes: std.array_hash_map.String(void) = .empty,
        /// The declarations of `surroundings` that the sheet has.
        surrounded: std.array_hash_map.String(void) = .empty,
        /// What `isAlive` found, by the view and the name of `keyOf`.
        alive: std.array_hash_map.String(bool) = .empty,

        /// A check with the copies that decide it.
        const Ask = struct {
            check: u32,
            /// The value's own, which of an inheritance is the one that leaves
            /// the property alone.
            own: u32,
            /// Those that show the right answers.
            right: []const u32,
            /// The one that says nothing of the property.
            none: u32,
            /// Of an inheritance those that say `initial` and `inherit`, and of
            /// a longhand those that give it other values.
            more: []const u32 = &.{},
            /// What the expected text says, for a check of keywords alone.
            words: ?[]const u8 = null,
        };

        /// Reads the checks of state `index` from `first` on, and makes the
        /// copies they need. Returns the first check that it left.
        fn take(judged: *Self, state: *const Document, index: u32, first: usize) Allocator.Error!usize {
            const list = judged.checks.list.items;
            for (list[first..], first..) |*check, i| {
                if (check.state != index) continue;
                if (judged.stage.copies.items.len >= max_copies) return i;
                judged.results[i] = if (check.unread) |why| .{ .verdict = .unread, .why = why } else judged.ask(state, check, @intCast(i)) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    error.NoCopy => .{ .verdict = .unread, .why = "a target that is no part of the body" },
                    error.NoContainer => .{ .verdict = .unread, .why = "a #container that is not around the target" },
                };
                try judged.addKeyframes(check);
            }
            return list.len;
        }

        fn ask(judged: *Self, state: *const Document, check: *const Check, index: u32) stages.CopyError!Result {
            const arena = judged.arena;
            const stage = &judged.stage;
            if (judged.start == .starting_style) if (whyNoStart(check)) |why| return .{ .verdict = .unread, .why = why };
            switch (check.kind) {
                .alias => return .{ .verdict = if (!try stage.isKnown(check.property)) .unknown else if (isAlias(check.property, check.longhand)) .pass else .wrong },
                .valid_selector, .invalid_selector => return decideSelector(arena, check),
                .valid_rule, .invalid_rule => return decideRule(arena, check),
                .interpolation, .composition => return judged.askMotion(check, index),
                else => {},
            }
            const target = if (check.target) |node| try nodeOf(state, node) else try stage.looseOf();
            const before = switch (check.kind) {
                .valid, .longhand, .unrelated => if (hasLines(check.property)) try arena.print("{s}; {s}", .{ check.before, lines }) else check.before,
                else => check.before,
            };
            const own = try declarationOf(arena, before, check.property, check.value);
            const none = try stage.copyOf(target, before, null);
            switch (check.kind) {
                .valid, .computed, .used, .initial => {
                    const right = try arena.alloc(u32, check.expected.len);
                    for (right, check.expected) |*copy, text| copy.* = try stage.copyOf(target, try declarationOf(arena, before, check.property, text), null);
                    try judged.asks.append(arena, .{ .check = index, .own = try stage.copyOf(target, own, null), .right = right, .none = none, .words = try wordsOf(arena, check) });
                },
                .invalid, .unrelated => try judged.asks.append(arena, .{ .check = index, .own = try stage.copyOf(target, own, null), .right = &.{}, .none = none }),
                .longhand => {
                    // The longhand has another value before the shorthand, which
                    // must set it again. After the shorthand, the right value
                    // must then change nothing, and another one something.
                    const samples = texts.samplesOf(check.longhand);
                    const first = try declarationOf(arena, before, check.longhand, if (samples) |of| of[0] else "initial");
                    const said = try declarationOf(arena, first, check.property, check.value);
                    const right = try arena.alloc(u32, check.expected.len);
                    for (right, check.expected) |*copy, text| copy.* = try stage.copyOf(target, try declarationOf(arena, said, check.longhand, text), null);
                    const more = try arena.alloc(u32, if (samples == null) 0 else 2);
                    for (more, 0..) |*copy, i| copy.* = try stage.copyOf(target, try declarationOf(arena, said, check.longhand, samples.?[i]), null);
                    try judged.asks.append(arena, .{ .check = index, .own = try stage.copyOf(target, said, null), .right = right, .none = none, .more = more });
                },
                .inherits, .not_inherits => {
                    const around = try declarationOf(arena, "", check.property, check.value);
                    var under: [3]u32 = undefined;
                    for (&under, [_][]const u8{ "unset", "initial", "inherit" }) |*copy, word| copy.* = try stage.copyOf(target, try declarationOf(arena, before, check.property, word), around);
                    try judged.asks.append(arena, .{
                        .check = index,
                        .own = under[0],
                        .right = try arena.dupe(u32, &.{try stage.copyOf(target, own, null)}),
                        .none = none,
                        .more = try arena.dupe(u32, under[1..]),
                    });
                },
                else => unreachable,
            }
            return .{ .verdict = .unread, .why = "not shown" };
        }

        /// Why `check` tells nothing of a starting style, or null where it does.
        fn whyNoStart(check: *const Check) ?[]const u8 {
            const motion = check.motion orelse return "no transition";
            if (motion.method == .animations) return "no transition";
            if (motion.from == null or motion.from.?.len == 0) return "no start of its own";
            // It is not rendered, so its next style has no style before either.
            if (std.mem.eql(u8, check.property, "display") and std.mem.eql(u8, motion.to orelse "", "none")) return "an end that is not displayed";
            return null;
        }

        /// The node of the page's tree that the script knew as `node`.
        fn nodeOf(state: *const Document, node: Dom.Index) error{NoCopy}!Dom.Index {
            for (0..state.len()) |i| if (state.origin(@intCast(i)) == node) return @intCast(i);
            return error.NoCopy;
        }

        /// A rule for each name that `check` may name keyframes by, since zui
        /// takes the name of no rule for none.
        fn addKeyframes(judged: *Self, check: *const Check) Allocator.Error!void {
            const arena = judged.arena;
            if (check.motion != null) return;
            if (!std.mem.startsWith(u8, check.property, "animation") and !std.mem.startsWith(u8, check.property, "-webkit-animation")) return;
            var names: std.array_hash_map.String(void) = .empty;
            try texts.names(arena, check.value, &names);
            for (check.expected) |text| try texts.names(arena, text, &names);
            for (texts.samplesOf("animation-name").?) |name| try names.put(arena, name, {});
            for (names.keys()) |name| {
                if (try judged.keyframes.fetchPut(arena, name, {}) != null) continue;
                try judged.stage.rules_added.print(arena, "@keyframes {s} {{ from {{ opacity: 0 }} }}\n", .{name});
            }
        }

        /// The copies of a check of a motion: one that moves as the page has it,
        /// and one that holds the expected value.
        fn askMotion(judged: *Self, check: *const Check, index: u32) stages.CopyError!Result {
            const arena = judged.arena;
            const stage = &judged.stage;
            const motion = check.motion.?;
            const name = check.property;
            if (!try stage.isKnown(name)) return .{ .verdict = .unknown };
            const measured = check.longhand;
            if (Style.propertiesOf(measured).len == 0 and !stages.Stage(Backend).moves(measured)) return .{ .verdict = .unknown, .why = "a property that no motion moves" };
            for ([_]?[]const u8{ motion.from, motion.to, motion.underlying }) |given| if (given) |text| {
                if (text.len != 0 and !try stage.supports(name, text)) return .{ .verdict = .refused, .why = text };
            };
            const before = if (hasLines(name) and std.mem.find(u8, name, "style") == null) lines else "";
            if (surroundings.get(measured)) |declarations| if (try judged.surrounded.fetchPut(arena, declarations, {}) == null) {
                try stage.rules_added.print(arena, ":where(.target) {{ {s} }}\n", .{declarations});
            };
            const element = if (std.mem.startsWith(u8, measured, "object-") or std.mem.startsWith(u8, measured, "image-")) "canvas" else "div";
            const needs_text = std.mem.eql(u8, measured, "color");
            const none = try stage.movingOf(element, needs_text, before, null);
            const right = try stage.movingOf(element, needs_text, try declarationOf(arena, before, measured, check.expected[0]), null);
            const timing = try easingOf(arena, motion.at);
            const first = try declarationOf(arena, before, name, motion.underlying orelse "");
            const own = if (motion.method == .animations) moved: {
                const number = stage.copies.items.len;
                try stage.rules_added.print(arena, "@keyframes wpt-{d} {{", .{number});
                if (motion.from) |text| try stage.rules_added.print(arena, " from {{ {s}: {s}; animation-composition: {t} }}", .{ name, text, motion.from_composition });
                if (motion.to) |text| try stage.rules_added.print(arena, " to {{ {s}: {s}; animation-composition: {t} }}", .{ name, text, motion.to_composition });
                try stage.rules_added.appendSlice(arena, " }\n");
                break :moved try stage.movingOf(element, needs_text, first, try arena.print("{s}; animation: wpt-{d} 100s -50s {s}", .{ first, number, timing }));
            } else moved: {
                const is_of_all = motion.method == .transitions_of_all or motion.method == .discrete_transitions_of_all;
                const behavior = if (motion.method == .discrete_transitions or motion.method == .discrete_transitions_of_all) "allow-discrete" else motion.behavior orelse "normal";
                const to = try arena.print("{s}; transition: {s} 100s -50s {s} {s}", .{ first, if (is_of_all) "all" else name, timing, behavior });
                const end = try declarationOf(arena, to, name, motion.to orelse "");
                if (judged.start == .starting_style) {
                    const start = try arena.print("{s}: {s} !important", .{ name, motion.from.? });
                    // One is new and another leaves `display: none`, so that the
                    // two ways of a page ask for both.
                    if (!is_of_all) break :moved try stage.comingOf(element, needs_text, end, null, start);
                    break :moved try stage.comingOf(element, needs_text, try arena.print("{s}; display: none !important", .{end}), end, start);
                }
                break :moved try stage.movingOf(element, needs_text, try declarationOf(arena, first, name, motion.from orelse ""), end);
            };
            try judged.asks.append(arena, .{ .check = index, .own = own, .right = try arena.dupe(u32, &.{right}), .none = none });
            return .{ .verdict = .unread, .why = "not shown" };
        }

        // What the checks come to.

        fn decide(judged: *Self, asked: *const Ask) Allocator.Error!Result {
            const check = &judged.checks.list.items[asked.check];
            const tolerance: Tolerance = if (check.tolerance) |number| .of(number) else .{};
            const stage = &judged.stage;
            const own = &stage.copies.items[asked.own];
            const none = &stage.copies.items[asked.none];
            switch (check.kind) {
                .inherits, .not_inherits => return judged.decideInheritance(check, asked, tolerance),
                .interpolation, .composition => return judged.decideMotion(check, asked, tolerance),
                else => {},
            }
            switch (try stage.takes(own, check.property)) {
                .taken => if (check.kind == .invalid) return .{ .verdict = .taken, .why = try stage.difference(.cascade, own, none, check.property) },
                .unknown => return .{ .verdict = .unknown },
                .refused => return .{ .verdict = if (check.kind == .invalid) .pass else .refused },
                .absent => return shows_nothing,
            }
            if (check.kind == .unrelated) return judged.decideUnrelated(check, own, none);
            if (check.kind == .longhand) return judged.decideLonghand(check, asked);
            const views: []const View = switch (check.kind) {
                .valid => &.{.cascade},
                .used => &.{ .cascade, .shown, .used, .layout },
                else => if (isUsedValue(check.property)) &.{ .cascade, .shown, .used, .layout } else if (isResolvedApart(check)) &.{ .cascade, .shown, .used } else if (std.ascii.eqlIgnoreCase(check.value, "inherit")) &.{ .cascade, .shown, .handed } else &.{ .cascade, .shown },
            };
            var sames: std.EnumSet(View) = .empty;
            var first: ?*const Copy = null;
            for (asked.right) |index| {
                const right = &stage.copies.items[index];
                if (try stage.takes(right, check.property) != .taken) continue;
                if (first == null) first = right;
                for (views) |view| {
                    if (!try stage.isSame(view, own, right, check.property, tolerance)) continue;
                    sames.insert(view);
                    if (try stage.isSame(view, right, none, check.property, tolerance)) continue;
                    try judged.quiet.alive.put(judged.arena, try keyOf(judged.arena, view, check), {});
                    return judged.told(view, check, asked, tolerance);
                }
            }
            const right = first orelse return .{ .verdict = .refused, .why = "the expected text" };
            // It says what saying nothing says, as an initial value does.
            for (views) |view| if (sames.contains(view) and try judged.isAlive(view, check, asked, tolerance)) return judged.told(view, check, asked, tolerance);
            try judged.leave(asked, sames);
            if (sames.contains(.cascade) or sames.contains(.used) or sames.contains(.handed)) return .{ .verdict = .untold, .why = "means nothing" };
            if (check.kind != .valid and std.mem.startsWith(u8, check.property, "grid-template-") and !std.mem.endsWith(u8, check.property, "areas")) return .{ .verdict = .unread, .why = "the used sizes of tracks" };
            return .{ .verdict = .wrong, .why = try stage.difference(.cascade, own, right, check.property) };
        }

        /// Leaves a check that comes out right in `views`, where nothing in this
        /// window tells its property from none, to what other windows tell.
        fn leave(judged: *Self, asked: *const Ask, views: std.EnumSet(View)) Allocator.Error!void {
            var it = views.iterator();
            while (it.next()) |view| try judged.quiet.checks.append(judged.arena, .{ .check = asked.check, .view = view });
        }

        /// A pass, unless zui gives another text of the page the same meaning.
        fn told(judged: *Self, view: View, check: *const Check, asked: *const Ask, tolerance: Tolerance) Allocator.Error!Result {
            const twin = try judged.twinOf(view, check, asked, tolerance) orelse return .{ .verdict = .pass };
            return .{ .verdict = .untold, .why = try judged.arena.print("means what {s} does", .{twin}) };
        }

        /// Whether another check of the page gives the property a value that
        /// zui tells from none.
        fn isAlive(judged: *Self, view: View, check: *const Check, asked: *const Ask, tolerance: Tolerance) Allocator.Error!bool {
            const arena = judged.arena;
            const key = try keyOf(arena, view, check);
            const entry = try judged.alive.getOrPut(arena, key);
            if (entry.found_existing) return entry.value_ptr.*;
            errdefer _ = judged.alive.pop();
            entry.value_ptr.* = try judged.hasOther(view, check, asked, tolerance);
            if (entry.value_ptr.*) try judged.quiet.alive.put(arena, key, {});
            return entry.value_ptr.*;
        }

        fn hasOther(judged: *Self, view: View, check: *const Check, asked: *const Ask, tolerance: Tolerance) Allocator.Error!bool {
            const stage = &judged.stage;
            for (judged.asks.items) |*other| {
                const beside = &judged.checks.list.items[other.check];
                if (other.none != asked.none or !std.mem.eql(u8, beside.property, check.property) or !std.mem.eql(u8, beside.longhand, check.longhand)) continue;
                for (other.right) |index| {
                    const copy = &stage.copies.items[index];
                    if (check.motion == null and try stage.takes(copy, check.property) != .taken) continue;
                    if (!try stage.isSame(view, copy, &stage.copies.items[other.none], if (check.motion == null) check.property else check.longhand, tolerance)) return true;
                }
            }
            return false;
        }

        /// What the text that `check` expects says, where it and the value are
        /// no more than keywords.
        fn wordsOf(arena: Allocator, check: *const Check) Allocator.Error!?[]const u8 {
            if (check.expected.len == 0 or !texts.isWords(check.expected[0]) or !texts.isWords(check.value) or Style.Value.keyword(check.value) != null) return null;
            return try texts.meaningOf(arena, check.property, check.expected[0]);
        }

        /// The text of another check of which the page expects something else,
        /// and to which zui gives the same meaning, where each is no more than
        /// keywords.
        fn twinOf(judged: *Self, view: View, check: *const Check, asked: *const Ask, tolerance: Tolerance) Allocator.Error!?[]const u8 {
            const stage = &judged.stage;
            const words = asked.words orelse return null;
            const own = &stage.copies.items[asked.own];
            for (judged.asks.items) |*other| {
                if (other.none != asked.none or std.mem.eql(u8, other.words orelse continue, words)) continue;
                const beside = &judged.checks.list.items[other.check];
                if (beside.kind != check.kind or !std.mem.eql(u8, beside.property, check.property)) continue;
                const copy = &stage.copies.items[other.own];
                if (!try stage.isSame(view, own, copy, check.property, tolerance)) continue;
                if (try stage.takes(copy, check.property) == .taken) return beside.expected[0];
            }
            return null;
        }

        fn decideLonghand(judged: *Self, check: *const Check, asked: *const Ask) Allocator.Error!Result {
            const stage = &judged.stage;
            if (!try stage.isKnown(check.longhand)) return .{ .verdict = .unknown, .why = check.longhand };
            const own = &stage.copies.items[asked.own];
            for (asked.right) |index| {
                const right = &stage.copies.items[index];
                if (!try judged.isSameIn(check, own, right)) continue;
                for (asked.more) |other| if (!try judged.isSameIn(check, &stage.copies.items[other], right)) return .{ .verdict = .pass };
                return .{ .verdict = .untold, .why = "means nothing" };
            }
            return .{ .verdict = .wrong, .why = try stage.difference(.cascade, own, &stage.copies.items[asked.right[0]], check.longhand) };
        }

        fn isSameIn(judged: *Self, check: *const Check, a: *const Copy, b: *const Copy) Allocator.Error!bool {
            const stage = &judged.stage;
            const parts = Style.propertiesOf(check.longhand);
            for (parts) |part| if (!try stage.isSameProperty(&a.computed, &b.computed, part, .{})) return false;
            if (parts.len != 0) return true;
            return std.mem.eql(u8, try stage.apartIn(a, check.property, check.longhand), try stage.apartIn(b, check.property, check.longhand));
        }

        fn decideUnrelated(judged: *Self, check: *const Check, own: *const Copy, none: *const Copy) Allocator.Error!Result {
            var related: std.EnumSet(Style.Property) = .empty;
            var names = std.mem.splitSequence(u8, check.longhand, ", ");
            while (names.next()) |name| for (Style.propertiesOf(name)) |property| related.insert(property);
            for (Style.propertiesOf(check.property)) |property| related.insert(property);
            // It holds the four sides that stand beside it too.
            if (related.contains(.padding_top) or related.contains(.padding_left)) related.insert(.padding);
            // They hold a corner that stands beside them too.
            if (related.contains(.radius_top_left)) related.insert(.radius);
            const is_line = hasLines(check.property);
            for (std.enums.values(Style.Property)) |property| {
                // A line with no style has no width and no color.
                if (is_line and std.mem.startsWith(u8, @tagName(property), "border_")) continue;
                if (related.contains(property) or try judged.stage.isSameProperty(&own.computed, &none.computed, property, .{})) continue;
                return .{ .verdict = .wrong, .why = try judged.arena.print("changes {t}", .{property}) };
            }
            return .{ .verdict = .pass };
        }

        fn decideInheritance(judged: *Self, check: *const Check, asked: *const Ask, tolerance: Tolerance) Allocator.Error!Result {
            const stage = &judged.stage;
            const right = &stage.copies.items[asked.right[0]];
            switch (try stage.takes(right, check.property)) {
                .taken => {},
                .unknown => return .{ .verdict = .unknown },
                .refused => return .{ .verdict = .refused },
                .absent => return shows_nothing,
            }
            const unset = &stage.copies.items[asked.own];
            const initial = &stage.copies.items[asked.more[0]];
            const inherit = &stage.copies.items[asked.more[1]];
            if (unset.tape == null or initial.tape == null or inherit.tape == null) return shows_nothing;
            const inherits = check.kind == .inherits;
            if (Style.propertiesOf(check.property).len == 0) {
                const by_unset = try stage.apartOf(unset, check.property);
                const by_initial = try stage.apartOf(initial, check.property);
                const by_inherit = try stage.apartOf(inherit, check.property);
                if (std.mem.eql(u8, by_initial, by_inherit)) return .{ .verdict = .untold, .why = "initial means what inherit does" };
                if (std.mem.eql(u8, by_unset, if (inherits) by_inherit else by_initial)) return .{ .verdict = .pass };
                return .{ .verdict = .wrong, .why = try judged.arena.print("unset is {s}", .{by_unset}) };
            }
            if (try stage.isSame(.inherited, right, initial, check.property, tolerance)) return .{ .verdict = .untold, .why = "means what initial does" };
            const answer = if (inherits) inherit else initial;
            if (!try stage.isSame(.inherited, unset, answer, check.property, tolerance)) return .{ .verdict = .wrong, .why = try stage.difference(.cascade, unset, answer, check.property) };
            if (!try stage.isSame(.inherited, inherit, right, check.property, tolerance)) return .{ .verdict = .wrong, .why = try stage.difference(.cascade, inherit, right, check.property) };
            return .{ .verdict = .pass };
        }

        fn decideMotion(judged: *Self, check: *const Check, asked: *const Ask, tolerance: Tolerance) Allocator.Error!Result {
            const stage = &judged.stage;
            const measured = check.longhand;
            // A page rounds each number to two decimals.
            const rounded: Tolerance = .{ .absolute = @max(tolerance.absolute, 0.01), .relative = @max(tolerance.relative, 1e-4), .channel = @max(tolerance.channel, 1) };
            const own = &stage.copies.items[asked.own];
            const right = &stage.copies.items[asked.right[0]];
            const none = &stage.copies.items[asked.none];
            if (own.tape == null or right.tape == null or none.tape == null) return shows_nothing;
            switch (try stage.takes(right, measured)) {
                .taken => {},
                .unknown => return .{ .verdict = .unknown, .why = measured },
                else => return .{ .verdict = .refused, .why = check.expected[0] },
            }
            var sames: std.EnumSet(View) = .empty;
            const views: []const View = if (isUsedValue(measured)) &.{ .moved, .layout } else &.{.moved};
            for (views) |view| {
                if (!try stage.isSame(view, own, right, measured, rounded)) continue;
                sames.insert(view);
                const is_told = !try stage.isSame(view, right, none, measured, rounded);
                if (is_told) try judged.quiet.alive.put(judged.arena, try keyOf(judged.arena, view, check), {});
                if (is_told or try judged.isAlive(view, check, asked, rounded)) return .{ .verdict = .pass };
            }
            if (!stages.Stage(Backend).moves(measured)) return .{ .verdict = .unknown, .why = "a property that no motion moves" };
            try judged.leave(asked, sames);
            if (sames.contains(.moved)) return .{ .verdict = .untold, .why = "means nothing" };
            return .{ .verdict = .wrong, .why = try stage.difference(.moved, own, right, measured) };
        }
    };
}

fn declarationOf(arena: Allocator, before: []const u8, property: []const u8, value: []const u8) Allocator.Error![]const u8 {
    // What is no value of any declaration would end this one.
    if (!try texts.isValue(arena, value)) return before;
    return arena.print("{s}; {s}: {s}", .{ before, property, value });
}

/// The easing that is at `at` halfway through, as `createEasing` of
/// `interpolation-testcommon.js` makes it.
fn easingOf(arena: Allocator, at: f64) Allocator.Error![]const u8 {
    if (at == 0) return "steps(1, end)";
    if (at == 1) return "steps(1, start)";
    if (at == 0.5) return "linear";
    const b = (8 * at - 1) / 6;
    return arena.print("cubic-bezier(0, {d}, 1, {d})", .{ b, b });
}

fn decideSelector(arena: Allocator, check: *const Check) Allocator.Error!Result {
    const found = try rules.takes(arena, check.value);
    if (check.kind == .invalid_selector) return .{ .verdict = if (found == .refused) .pass else .taken };
    if (found == .refused) return .{ .verdict = .refused };
    for (check.expected) |text| {
        if (!try rules.isSameSelector(arena, check.value, text)) continue;
        return switch (found) {
            .unanswered => |name| .{ .verdict = .untold, .why = try arena.print("nothing is {s}", .{name}) },
            else => .{ .verdict = .pass },
        };
    }
    return .{ .verdict = .wrong, .why = check.expected[0] };
}

fn decideRule(arena: Allocator, check: *const Check) Allocator.Error!Result {
    const is_taken = try rules.isRule(arena, check.value);
    if (check.kind == .invalid_rule) return .{ .verdict = if (is_taken) .taken else .pass };
    if (!is_taken) return .{ .verdict = .refused };
    for (check.expected) |text| if (try rules.isSameRule(arena, check.value, text)) return .{ .verdict = .pass };
    return .{ .verdict = .unread, .why = "another text of the rule" };
}

/// What an element must declare for a motion of each property to show: a layer
/// to stand somewhere, one of a mask for each place of a list, a path to go along,
/// a shape for lines to wrap around, and a place to be moved from. The path starts
/// aslant, which tells `auto` from an angle, and is closed, which tells a distance
/// below zero from zero. A share moves an element with an absolute position
/// whatever the height around it.
const surroundings = std.StaticStringMap([]const u8).initComptime(.{
    .{ "background-position", a_layer },
    .{ "background-position-x", a_layer },
    .{ "background-position-y", a_layer },
    .{ "background-repeat", a_layer },
    .{ "background-clip", a_layer },
    .{ "background-origin", a_layer },
    .{ "background-attachment", a_layer },
    .{ "background-blend-mode", a_layer },
    .{ "text-decoration-style", "text-decoration-line: underline" },
    .{ "justify-items", "display: grid" },
    .{ "offset-distance", a_path },
    .{ "offset-rotate", a_path },
    .{ "offset-anchor", a_path },
    .{ "offset-position", "offset-path: ray(0deg)" },
    .{ "shape-margin", "float: left; shape-outside: circle(10px)" },
    .{ "shape-image-threshold", "float: left; shape-outside: linear-gradient(red, transparent)" },
    .{ "top", a_place },
    .{ "right", a_place },
    .{ "bottom", a_place },
    .{ "left", a_place },
    .{ "border-image-slice", a_border },
    .{ "border-image-width", a_border },
    .{ "border-image-outset", a_border },
    .{ "border-image-repeat", a_border },
    .{ "mask-border-slice", a_border },
    .{ "mask-border-width", a_border },
    .{ "mask-border-outset", a_border },
    .{ "mask-border-repeat", a_border },
    .{ "mask-border-mode", a_border },
    .{ "grid-template-columns", "display: grid" },
    .{ "grid-template-rows", "display: grid" },
    .{ "grid-template-areas", "display: grid" },
    .{ "grid-auto-columns", "display: grid" },
    .{ "grid-auto-rows", "display: grid" },
    .{ "grid-auto-flow", "display: grid" },
    .{ "fit-tolerance", "display: grid-lanes" },
    .{ "mask-position", "mask-image: " ++ a_gradient ++ (", " ++ a_gradient) ++ (", " ++ a_gradient) ++ (", " ++ a_gradient) ++ (", " ++ a_gradient) ++ (", " ++ a_gradient) },
    .{ "clip", "position: absolute" },
});
const a_border = "border-image-source: linear-gradient(red, red); mask-border-source: linear-gradient(red, red)";
const a_gradient = "linear-gradient(red, blue)";
const a_layer = "background-image: linear-gradient(red, red)";
const a_path = "offset-path: path('M 0 0 L 300 400 L 600 0 Z')";
const a_place = "position: absolute";

/// The styles that lines need, since the width of one with no style is 0.
const lines = "border-style: solid; outline-style: solid; column-rule-style: solid; row-rule-style: solid";

/// Whether the property `name` may set the width of a line that shows only with
/// a style.
fn hasLines(name: []const u8) bool {
    for ([_][]const u8{ "border", "outline", "column-rule", "row-rule", "rule" }) |prefix| {
        if (std.mem.startsWith(u8, name, prefix)) return std.mem.find(u8, name, "radius") == null and std.mem.find(u8, name, "image") == null;
    }
    return false;
}

/// Whether `getComputedStyle` gives the used value of the property `name`
/// (CSSOM §resolved-values).
fn isUsedValue(name: []const u8) bool {
    for ([_][]const u8{ "width", "height", "inline-size", "block-size", "top", "right", "bottom", "left", "line-height", "transform-origin", "-webkit-transform-origin", "perspective-origin", "-webkit-perspective-origin", "grid-template-columns", "grid-template-rows" }) |other| {
        if (std.mem.eql(u8, name, other)) return true;
    }
    for ([_][]const u8{ "margin", "padding", "inset" }) |prefix| {
        if (std.mem.startsWith(u8, name, prefix)) return true;
    }
    return false;
}

/// Whether the value of `check` is an `auto` in the place of which
/// `getComputedStyle` gives a length, a time or a color (css-sizing-3
/// §min-size-auto, css-animations-2 §animation-duration, CSSOM
/// §resolved-values).
fn isResolvedApart(check: *const Check) bool {
    const value = if (check.kind == .initial) "auto" else check.value;
    if (!std.ascii.startsWithIgnoreCase(value, "auto")) return false;
    for ([_][]const u8{ "min-width", "min-height", "min-inline-size", "min-block-size", "animation-duration", "caret-color" }) |name| {
        if (std.mem.eql(u8, check.property, name)) return true;
    }
    return false;
}

fn isAlias(old: []const u8, new: []const u8) bool {
    if ((css.properties.lookup(old) orelse return false) == (css.properties.lookup(new) orelse return false)) return true;
    const parts = Style.propertiesOf(old);
    return parts.len != 0 and std.mem.eql(Style.Property, parts, Style.propertiesOf(new));
}
