//! Counters and list items for the cascade: what a sheet says of
//! `counter-reset`, `counter-increment`, `counter-set`, `list-style-type`
//! and `list-style-position`, read once, and the walk in document order
//! that gives each counter its value (css-lists-3 §4) and writes each text
//! that shows one into its box of `::before`, `::after` or `::marker`.
//!
//! A counter crosses views, and the cascade restyles one view at a time. So
//! each restyle of a view writes down its `Step`s: the elements that change
//! a counter, the list items, which increment `list-item` (§4.6), and the
//! boxes whose text shows a counter, in the order of the view's elements.
//! The walk reads those of every view, and enters each view where its slot
//! stands, so that a view whose body did not run takes the counters of the
//! views before it. It runs only in a frame where some view's steps
//! changed, or a body that ran declared again a text that shows a counter,
//! and it writes a text and lays out its view only where the text changed:
//! a frame where no counter changed walks none, and a view after one that
//! changed takes its new numbers with no run of its body.
//!
//! A counter's scope is its element, the element's later siblings and
//! their descendants (§4.4): an instance lasts until the walk leaves its
//! element's parent, so that the instances alive at any element are a
//! stack, innermost last. A sibling's `counter-reset` of the same name
//! takes the place of the instance a sibling before it made, and an
//! increment or a set with no counter of its name in scope makes one on its
//! element. The steps of one element apply in the order of §4.5: its resets,
//! then its increments, then its sets. A reversed counter with no integer
//! starts where the elements that count it in its scope make it end, as
//! §4.4.2 works it out, which takes the walk a second time.
//!
//! `list-style-type` and `list-style-position` inherit, and most elements
//! never read either, so they have no field in `Style`: a marker finds them
//! from its own rules, then those of its list item and of each element
//! around it, as `markerOf` walks out.
//!
//! Modelled on `Generated`, and so on std/zig/Ast.zig: lists that index
//! each other, built once by `init` and freed by `deinit`, and lists for
//! each view that keep their capacity, as std/array_list.zig's do, so that
//! a steady frame allocates nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const lists = @import("../lists.zig");
const Input = @import("../match/Input.zig");
const properties = @import("../properties.zig");
const Sheet = @import("../Sheet.zig");
const tokenizer = @import("../tokenizer.zig");
const tree = @import("../tree.zig");
const inherit = @import("../../inherit.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const Generated = @import("Generated.zig");
const Rules = @import("Rules.zig");
const Styles = @import("Styles.zig");
const Counters = @This();

/// For each rule of the sheet, its declarations of the properties above
/// that apply, in `declarations`.
runs: []const Sheet.Range = &.{},
declarations: []const Declaration = &.{},
/// The counters the declarations of the three counter properties name.
ops: []const lists.Op = &.{},
/// The strings of `list-style-type`.
bytes: []const u8 = "",
/// Whether the sheet numbers anything: it declares one of the properties,
/// may make a list item, or shows a counter in `content`. A sheet that
/// does neither keeps no step and walks nothing.
is_active: bool = false,
/// By view, as an index into the window's views.
views: std.ArrayList(View) = .empty,
/// Whether some view's steps changed since the last walk.
is_stale: bool = false,
/// The counters in scope during the walk, outermost first.
stack: std.ArrayList(Instance) = .empty,
/// The starts that the last walk worked out for its reversed counters with
/// no integer, which the walk after it gives them.
starts: std.ArrayList(Start) = .empty,
/// Whether this walk met a reversed counter whose start it works out.
has_counted: bool = false,
/// One past the last element inside the element that makes no box that
/// the restyle of a view met last, whose elements change no counter.
hidden_end: u32 = 0,
/// How many walks ran, which tests read.
walks: u32 = 0,

pub const empty: Counters = .{};

/// A declaration of one of the properties that apply.
pub const Declaration = struct {
    /// Its index in `Sheet.declarations`, which ranks it within its layer.
    order: u22,
    is_important: bool,
    value: Value,

    pub const Value = union(enum) {
        /// The counters it names, in `ops`: none for `none`.
        reset: Sheet.Range,
        increment: Sheet.Range,
        set: Sheet.Range,
        marker: lists.Marker,
        position: lists.Position,
    };
};

/// What the rules of an element give it, the winner of each property, null
/// where none sets it.
pub const Found = struct {
    reset: ?Sheet.Range = null,
    increment: ?Sheet.Range = null,
    set: ?Sheet.Range = null,
    marker: ?lists.Marker = null,
    position: ?lists.Position = null,
};

/// What a box of `::before`, `::after` or `::marker` shows that the walk
/// writes.
pub const Use = union(enum) {
    none,
    /// A `content` whose parts in `Generated.parts` hold a counter.
    parts: Sheet.Range,
    /// The marker that `list-style-type` gives a list item whose
    /// `::marker` has `content: normal` (css-lists-3 §3.3).
    marker: lists.Marker,
};

/// An element of a view that changes a counter or shows one, as its last
/// restyle found it.
pub const Step = struct {
    /// The element, as an index into its tape's `nodes`.
    node: u32,
    /// Its counters of `counter-reset`, `counter-increment` and
    /// `counter-set`, in `ops`.
    reset: Sheet.Range = .empty,
    increment: Sheet.Range = .empty,
    set: Sheet.Range = .empty,
    /// It is a list item, which increments `list-item` where its own
    /// increments name no such counter.
    is_item: bool = false,
    use: Use = .none,

    fn isEmpty(step: Step) bool {
        return step.reset.len() == 0 and step.increment.len() == 0 and step.set.len() == 0 and !step.is_item and step.use == .none;
    }
};

/// What the counters keep of one view.
pub const View = struct {
    /// Its list items, as its last restyle found them, in order.
    items: std.ArrayList(u32) = .empty,
    /// Its steps from its last restyle, and from the one before it, in
    /// order.
    steps: std.ArrayList(Step) = .empty,
    last: std.ArrayList(Step) = .empty,
    /// The texts the last walk wrote, one for each step that shows one,
    /// in order, in `bytes`, which a run of its body that declares the
    /// same steps gets back with no walk.
    shown: std.ArrayList(Shown) = .empty,
    bytes: std.ArrayList(u8) = .empty,

    fn deinit(view: *View, gpa: Allocator) void {
        view.items.deinit(gpa);
        view.steps.deinit(gpa);
        view.last.deinit(gpa);
        view.shown.deinit(gpa);
        view.bytes.deinit(gpa);
    }

    fn clear(view: *View) void {
        view.steps.clearRetainingCapacity();
        view.last.clearRetainingCapacity();
        view.items.clearRetainingCapacity();
        view.shown.clearRetainingCapacity();
        view.bytes.clearRetainingCapacity();
    }

    fn hasUses(view: *const View) bool {
        for (view.steps.items) |step| {
            if (step.use != .none) return true;
        }
        return false;
    }
};

/// A text that a walk wrote into the box at `node`, in `View.bytes`.
pub const Shown = struct {
    node: u32,
    start: u32,
    len: u32,
};

/// A counter in scope during the walk.
const Instance = struct {
    name: lists.Name,
    value: i32,
    /// The view and the element that made it.
    view: u32,
    origin: u32,
    /// The parent of `origin`, whose children after it and their
    /// descendants it reaches, and one past the last of them, or `whole`
    /// for one that the first element of a view made, which lasts as long
    /// as the view.
    parent: u32,
    end: u32,
    is_reversed: bool = false,
    /// For a reversed counter with no integer, what §4.4.2 adds up of the
    /// elements that count it, whether none has yet, and whether a set
    /// ended the count.
    is_counted: bool = false,
    num: i32 = 0,
    is_first: bool = true,
    is_set: bool = false,

    const whole = std.math.maxInt(u32);
};

/// The start that a walk worked out for a reversed counter with no
/// integer, by the element that made it.
const Start = struct {
    view: u32,
    origin: u32,
    name: lists.Name,
    value: i32,
};

/// Reads the declarations of `rules` of the properties that number, and
/// whether the sheet numbers anything at all with `generated`.
pub fn init(gpa: Allocator, rules: *const Rules, generated: *const Generated) Allocator.Error!Counters {
    const sheet = &rules.sheet;
    var reader: Reader = .{
        .gpa = gpa,
        .rules = rules,
        .counter_reset = properties.lookup("counter-reset").?,
        .counter_increment = properties.lookup("counter-increment").?,
        .counter_set = properties.lookup("counter-set").?,
        .list_style_type = properties.lookup("list-style-type").?,
        .list_style_position = properties.lookup("list-style-position").?,
        .list_style = properties.lookup("list-style").?,
    };
    defer reader.deinit();
    const runs = try gpa.alloc(Sheet.Range, sheet.rules.len);
    errdefer gpa.free(runs);
    @memset(runs, .empty);
    for (sheet.rules, 0..) |rule, r| {
        if (!rules.index.hasDeclarations(@intCast(r))) continue;
        const start: u32 = @intCast(reader.declarations.items.len);
        try reader.readRun(rule.declarations);
        var inside = sheet.children(@intCast(r));
        while (inside.next()) |child| {
            if (sheet.rules[child].kind == .nested_declarations) try reader.readRun(sheet.rules[child].declarations);
        }
        runs[r] = .{ .start = start, .end = @intCast(reader.declarations.items.len) };
    }
    var shows = false;
    for (generated.parts) |part| {
        if (part == .counter or part == .counters) shows = true;
    }
    const is_active = reader.declarations.items.len != 0 or rules.index.generated.items.len != 0 or shows;
    if (!is_active) {
        gpa.free(runs);
        return .empty;
    }
    const declarations = try reader.declarations.toOwnedSlice(gpa);
    errdefer gpa.free(declarations);
    const ops = try reader.ops.toOwnedSlice(gpa);
    errdefer gpa.free(ops);
    return .{
        .runs = runs,
        .declarations = declarations,
        .ops = ops,
        .bytes = try reader.bytes.toOwnedSlice(gpa),
        .is_active = true,
    };
}

pub fn deinit(counters: *Counters, gpa: Allocator) void {
    gpa.free(counters.runs);
    gpa.free(counters.declarations);
    gpa.free(counters.ops);
    gpa.free(counters.bytes);
    for (counters.views.items) |*view| view.deinit(gpa);
    counters.views.deinit(gpa);
    counters.stack.deinit(gpa);
    counters.starts.deinit(gpa);
    counters.* = undefined;
}

/// What `init` reads the sheet into.
const Reader = struct {
    gpa: Allocator,
    rules: *const Rules,
    counter_reset: properties.Name,
    counter_increment: properties.Name,
    counter_set: properties.Name,
    list_style_type: properties.Name,
    list_style_position: properties.Name,
    list_style: properties.Name,
    declarations: std.ArrayList(Declaration) = .empty,
    ops: std.ArrayList(lists.Op) = .empty,
    bytes: std.ArrayList(u8) = .empty,

    fn deinit(reader: *Reader) void {
        reader.declarations.deinit(reader.gpa);
        reader.ops.deinit(reader.gpa);
        reader.bytes.deinit(reader.gpa);
    }

    /// Reads the declarations of the properties among those in `range`
    /// that apply, which `Rules` lists as skipped for their property alone.
    fn readRun(reader: *Reader, range: Sheet.Range) Allocator.Error!void {
        const sheet = &reader.rules.sheet;
        for (range.start..range.end) |d| {
            const declaration = sheet.declarations[d];
            const property = declaration.property;
            if (property != reader.counter_reset and property != reader.counter_increment and property != reader.counter_set and
                property != reader.list_style_type and property != reader.list_style_position and property != reader.list_style) continue;
            if (!Generated.isLive(reader.rules, @intCast(d))) continue;
            const tokens = sheet.tokens[declaration.value.start..declaration.value.end];
            const source = sheet.source;
            const order: u22 = @intCast(d);
            const keyword: ?Keyword = if (tokens.len == 1 and tokens[0].tag == .ident) .of(tokens[0].loc.slice(source)) else null;
            if (property == reader.list_style_type or property == reader.list_style_position or property == reader.list_style) {
                // Both inherit, so `inherit`, `unset` and the rest leave
                // the value of the element around.
                if (keyword != null and keyword != .initial) continue;
                if (property == reader.list_style) {
                    const both: lists.ListStyle = if (keyword == .initial) .{} else try lists.ListStyle.read(reader.gpa, source, tokens, &reader.bytes) orelse continue;
                    try reader.add(declaration, order, .{ .marker = both.marker });
                    try reader.add(declaration, order, .{ .position = both.position });
                } else if (property == reader.list_style_type) {
                    const marker = if (keyword == .initial) lists.Marker.initial else try lists.readMarker(reader.gpa, source, tokens, &reader.bytes) orelse continue;
                    try reader.add(declaration, order, .{ .marker = marker });
                } else {
                    const position = if (keyword == .initial) lists.Position.outside else lists.Position.read(source, tokens) orelse continue;
                    try reader.add(declaration, order, .{ .position = position });
                }
                continue;
            }
            const which: lists.Property = if (property == reader.counter_reset) .counter_reset else if (property == reader.counter_increment) .counter_increment else .counter_set;
            const start: u32 = @intCast(reader.ops.items.len);
            // None of the three inherits, and each CSS-wide keyword gives
            // its initial value, `none`, but `revert`, which takes what a
            // user agent gives it, which is none here too.
            if (keyword == null) {
                _ = try lists.readOps(reader.gpa, which, source, tokens, &reader.ops) orelse continue;
            }
            const ops: Sheet.Range = .{ .start = start, .end = @intCast(reader.ops.items.len) };
            try reader.add(declaration, order, switch (which) {
                .counter_reset => .{ .reset = ops },
                .counter_increment => .{ .increment = ops },
                .counter_set => .{ .set = ops },
            });
        }
    }

    fn add(reader: *Reader, declaration: Sheet.Declaration, order: u22, value: Declaration.Value) Allocator.Error!void {
        try reader.declarations.append(reader.gpa, .{ .order = order, .is_important = declaration.important, .value = value });
    }
};

/// A CSS-wide keyword.
const Keyword = enum {
    initial,
    inherit,
    unset,
    revert,

    fn of(raw: []const u8) ?Keyword {
        if (tokenizer.eqlKeyword(raw, "initial")) return .initial;
        if (tokenizer.eqlKeyword(raw, "inherit")) return .inherit;
        if (tokenizer.eqlKeyword(raw, "unset")) return .unset;
        if (tokenizer.eqlKeyword(raw, "revert") or tokenizer.eqlKeyword(raw, "revert-layer")) return .revert;
        return null;
    }
};

/// The declaration of each property that wins among those of the rules of
/// `entries`, ranked as `Rules` ranks the declarations of an entry.
pub fn winnersOf(counters: *const Counters, rules: *const Rules, entries: []const u32) Found {
    return counters.winnersIn(rules, entries, null);
}

/// `winnersOf` for the entries whose user action states hold in `now`, or
/// for all of them where `now` is null.
fn winnersIn(counters: *const Counters, rules: *const Rules, entries: []const u32, now: ?Input.States) Found {
    var found: Found = .{};
    var ranks: [@typeInfo(Declaration.Value).@"union".field_names.len]u64 = @splat(0);
    var is_set: [ranks.len]bool = @splat(false);
    for (entries) |entry| {
        if (now) |states| if (!rules.index.entries[entry].requires.subsetOf(states)) continue;
        const run = counters.runs[rules.index.entries[entry].rule];
        const entry_ranks = rules.ranks[entry];
        for (counters.declarations[run.start..run.end]) |declaration| {
            var rank = if (declaration.is_important) entry_ranks.important else entry_ranks.normal;
            rank.order = declaration.order;
            const at = @backingInt(std.meta.activeTag(declaration.value));
            if (is_set[at] and @backingInt(rank) <= ranks[at]) continue;
            is_set[at] = true;
            ranks[at] = @backingInt(rank);
            switch (declaration.value) {
                .reset => |ops| found.reset = ops,
                .increment => |ops| found.increment = ops,
                .set => |ops| found.set = ops,
                .marker => |marker| found.marker = marker,
                .position => |position| found.position = position,
            }
        }
    }
    return found;
}

/// The user action states that the rules of `entries` read to number or
/// to mark: those that an entry requires whose rule declares one of the
/// properties above, which no look stands for, so that a change of one
/// restyles the element.
pub fn statesOf(counters: *const Counters, rules: *const Rules, entries: []const u32) Input.States {
    var states: Input.States = .empty;
    for (entries) |entry| {
        const filed = rules.index.entries[entry];
        if (filed.requires.count() != 0 and counters.runs[filed.rule].len() != 0) states = states.unionWith(filed.requires);
    }
    return states;
}

/// Whether an entry among `entries` that requires a user action state
/// sets `list-style-type` or `list-style-position`, which the markers of
/// the elements inside read, as they inherit.
pub fn hasStatedListStyle(counters: *const Counters, rules: *const Rules, entries: []const u32) bool {
    for (entries) |entry| {
        const filed = rules.index.entries[entry];
        if (filed.requires.count() == 0) continue;
        const run = counters.runs[filed.rule];
        for (counters.declarations[run.start..run.end]) |declaration| {
            if (declaration.value == .marker or declaration.value == .position) return true;
        }
    }
    return false;
}

fn viewOf(counters: *Counters, gpa: Allocator, row: u32) Allocator.Error!*View {
    if (counters.views.items.len <= row) try counters.views.appendNTimes(gpa, .{}, row + 1 - counters.views.items.len);
    return &counters.views.items[row];
}

/// Starts the restyle of view `row`, whose steps it writes down anew.
pub fn beginView(counters: *Counters, gpa: Allocator, row: u32) Allocator.Error!void {
    counters.hidden_end = 0;
    const view = try counters.viewOf(gpa, row);
    std.mem.swap(std.ArrayList(Step), &view.steps, &view.last);
    view.steps.clearRetainingCapacity();
    view.items.clearRetainingCapacity();
}

/// What a restyle found of an element that the counters read.
pub const Noted = struct {
    /// The element, and one past the last element inside it, as indices
    /// into its tape's `nodes`.
    node: u32,
    end: u32,
    is_item: bool,
    /// Whether it makes a box. One that makes none, and every element
    /// inside it, changes no counter (css-lists-3 §4.5).
    has_box: bool,
    use: Use,
};

/// Writes down what the restyle of view `row` gives element `noted.node`,
/// whose rules are `entries`: whether it is a list item, and what its box
/// shows that the walk writes.
pub fn noteElement(counters: *Counters, gpa: Allocator, rules: *const Rules, row: u32, entries: []const u32, noted: Noted) Allocator.Error!void {
    const view = &counters.views.items[row];
    if (noted.node < counters.hidden_end) return;
    if (!noted.has_box) {
        counters.hidden_end = noted.end;
        return;
    }
    if (noted.is_item) try view.items.append(gpa, noted.node);
    const step = counters.stepOf(rules, entries, noted);
    if (!step.isEmpty()) try view.steps.append(gpa, step);
}

fn stepOf(counters: *const Counters, rules: *const Rules, entries: []const u32, noted: Noted) Step {
    if (!noted.has_box) return .{ .node = noted.node };
    const found = counters.winnersOf(rules, entries);
    return .{
        .node = noted.node,
        .reset = found.reset orelse .empty,
        .increment = found.increment orelse .empty,
        .set = found.set orelse .empty,
        .is_item = noted.is_item,
        .use = noted.use,
    };
}

/// Ends the restyle of view `row`, whose tape is `tape` and the rooms of
/// whose texts are `rooms`. Its counters need a walk when its steps
/// changed. A body that ran declared each text that shows a counter again
/// with no text in it, and when it declared the same steps, each takes
/// back what the last walk wrote, which needs no walk, unless it shows an
/// attribute too, whose value the body may have changed.
pub fn endView(counters: *Counters, generated: *const Generated, tape: *Tape, rooms: *const Generated.Rooms, row: u32, has_run: bool) void {
    const view = &counters.views.items[row];
    if (!haveSameSteps(view.steps.items, view.last.items)) {
        counters.is_stale = true;
        return;
    }
    if (!has_run or !view.hasUses()) return;
    if (!restore(view, generated, tape, rooms)) counters.is_stale = true;
}

fn haveSameSteps(steps: []const Step, last: []const Step) bool {
    if (steps.len != last.len) return false;
    for (steps, last) |step, before| {
        if (!std.meta.eql(step, before)) return false;
    }
    return true;
}

/// Writes back into `tape` the texts the last walk wrote for the steps of
/// `view`, and returns whether it could.
fn restore(view: *const View, generated: *const Generated, tape: *Tape, rooms: *const Generated.Rooms) bool {
    var at: usize = 0;
    for (view.steps.items) |step| {
        switch (step.use) {
            .none => continue,
            .parts => |range| if (generated.hasAttr(range)) return false,
            .marker => {},
        }
        if (at == view.shown.items.len or view.shown.items[at].node != step.node) return false;
        at += 1;
    }
    if (at != view.shown.items.len) return false;
    for (view.shown.items) |shown| {
        const text = view.bytes.items[shown.start..][0..shown.len];
        _ = Generated.writeText(tape, shown.node, text, rooms.of(shown.node + 1));
    }
    return true;
}

/// Writes down what a restyle of element `node` of view `row` alone gives
/// it, in the place of what the view's restyle found, as `noteElement`
/// writes it, and has the counters walk when it changed.
pub fn noteAlone(counters: *Counters, gpa: Allocator, rules: *const Rules, row: u32, entries: []const u32, noted: Noted) Allocator.Error!void {
    const view = try counters.viewOf(gpa, row);
    const node = noted.node;
    const step = counters.stepOf(rules, entries, noted);
    const at = std.sort.lowerBound(Step, view.steps.items, node, orderStep);
    const is_kept = at < view.steps.items.len and view.steps.items[at].node == node;
    if (is_kept) {
        if (std.meta.eql(view.steps.items[at], step)) return;
        if (step.isEmpty()) _ = view.steps.orderedRemove(at) else view.steps.items[at] = step;
    } else {
        if (step.isEmpty()) return;
        try view.steps.insert(gpa, at, step);
    }
    counters.is_stale = true;
}

fn orderStep(node: u32, step: Step) std.math.Order {
    return std.math.order(node, step.node);
}

/// Forgets what was kept of view `row`, whose view was destroyed. The
/// counters after it need a walk where it changed any.
pub fn forget(counters: *Counters, row: u32) void {
    if (row >= counters.views.items.len) return;
    const view = &counters.views.items[row];
    if (view.steps.items.len != 0) counters.is_stale = true;
    view.clear();
}

/// Whether element `node` of view `row` was a list item at the last
/// restyle of the view, which has restyled it already when it restyles
/// the elements inside it.
pub fn isItem(counters: *const Counters, row: u32, node: u32) bool {
    if (row >= counters.views.items.len) return false;
    const items = counters.views.items[row].items.items;
    return std.sort.binarySearch(u32, items, node, orderNode) != null;
}

fn orderNode(node: u32, item: u32) std.math.Order {
    return std.math.order(node, item);
}

/// What a list item's marker takes of `list-style-type` and
/// `list-style-position`.
pub const MarkerStyle = struct {
    marker: lists.Marker = .initial,
    position: lists.Position = .outside,
};

/// The `list-style-type` and `list-style-position` of the marker of the
/// list item `item`, whose own rules that apply are `own`: those of its
/// own rules, or of the rules of the nearest element around it that sets
/// them, starting with its list item, since both inherit.
pub fn markerOf(counters: *const Counters, styles: *const Styles, core: *const Core, item: tree.Element, own: []const u32) MarkerStyle {
    var style: MarkerStyle = .{};
    const rules = &styles.rules;
    const first = counters.winnersOf(rules, own);
    var marker = first.marker;
    var position = first.position;
    var at: ?tree.Element = item;
    while (at) |element| : (at = tree.parent(core, element)) {
        if (marker != null and position != null) break;
        const entries = styles.matched.rulesOf(element);
        if (entries.len == 0) continue;
        const found = counters.winnersIn(rules, entries, styles.matched.input.of(element));
        if (marker == null) marker = found.marker;
        if (position == null) position = found.position;
    }
    if (marker) |value| style.marker = value;
    if (position) |value| style.position = value;
    return style;
}

/// Gives every counter its value in document order, across the views from
/// the root, and writes each text that shows one where it changed, which
/// lays its view out again. Does nothing unless some view's steps changed.
pub fn walk(counters: *Counters, styles: *const Styles, core: *Core) Allocator.Error!void {
    if (!counters.is_stale) return;
    counters.is_stale = false;
    // A walk that ran out of memory left some texts unwritten.
    errdefer counters.is_stale = true;
    counters.walks += 1;
    counters.has_counted = false;
    try counters.walkTree(styles, core);
    if (!counters.has_counted) {
        counters.starts.clearRetainingCapacity();
        return;
    }
    // The starts the first walk worked out are now known.
    try counters.walkTree(styles, core);
}

fn walkTree(counters: *Counters, styles: *const Styles, core: *Core) Allocator.Error!void {
    counters.stack.clearRetainingCapacity();
    try counters.walkView(styles, core, Core.root);
    while (counters.stack.pop()) |instance| try counters.finish(core.gpa, instance);
}

/// Walks view `row`: its steps in order, and the views it mounts where
/// their slots stand.
fn walkView(counters: *Counters, styles: *const Styles, core: *Core, row: u32) Allocator.Error!void {
    const views = core.views.slice();
    var steps: []const Step = &.{};
    if (row < counters.views.items.len) {
        const view = &counters.views.items[row];
        steps = view.steps.items;
        view.shown.clearRetainingCapacity();
        view.bytes.clearRetainingCapacity();
    }
    const children = views.items(.children)[row].items;
    const slots = views.items(.slot);
    var s: usize = 0;
    var c: usize = 0;
    var written = false;
    while (s < steps.len or c < children.len) {
        const step_node = if (s < steps.len) steps[s].node else Instance.whole;
        const slot = if (c < children.len) slots[children[c]] else Instance.whole;
        if (step_node <= slot) {
            try counters.leaveInside(core.gpa, row, step_node);
            if (try counters.apply(styles, core, row, steps[s])) written = true;
            s += 1;
        } else {
            try counters.leaveInside(core.gpa, row, slot);
            try counters.walkView(styles, core, children[c]);
            try counters.leaveView(core.gpa, children[c]);
            c += 1;
        }
    }
    if (written) try inherit.mark(core, row, .layout);
}

/// Ends the scope of each counter of view `row` that reaches no element at
/// or after `node`.
fn leaveInside(counters: *Counters, gpa: Allocator, row: u32, node: u32) Allocator.Error!void {
    while (counters.stack.getLastOrNull()) |top| {
        if (top.view != row or top.end > node or top.end == Instance.whole) return;
        try counters.finish(gpa, counters.stack.pop().?);
    }
}

/// Ends the scope of each counter that view `row` made, as the walk leaves
/// it: none reaches past the view's slot, which holds the view alone.
fn leaveView(counters: *Counters, gpa: Allocator, row: u32) Allocator.Error!void {
    while (counters.stack.getLastOrNull()) |top| {
        if (top.view != row) return;
        try counters.finish(gpa, counters.stack.pop().?);
    }
}

/// Keeps the start a reversed counter with no integer works out from the
/// elements that counted it (css-lists-3 §4.4.2), for the walk after.
fn finish(counters: *Counters, gpa: Allocator, instance: Instance) Allocator.Error!void {
    if (!instance.is_counted) return;
    for (counters.starts.items) |*start| {
        if (start.view == instance.view and start.origin == instance.origin and start.name == instance.name) {
            start.value = instance.num;
            return;
        }
    }
    try counters.starts.append(gpa, .{ .view = instance.view, .origin = instance.origin, .name = instance.name, .value = instance.num });
}

fn startOf(counters: *const Counters, row: u32, origin: u32, name: lists.Name) ?i32 {
    for (counters.starts.items) |start| {
        if (start.view == row and start.origin == origin and start.name == name) return start.value;
    }
    return null;
}

/// The innermost counter named `name` in scope, as an index into `stack`.
fn innermost(counters: *const Counters, name: lists.Name) ?usize {
    var i = counters.stack.items.len;
    while (i > 0) {
        i -= 1;
        if (counters.stack.items[i].name == name) return i;
    }
    return null;
}

/// Applies the steps of element `step.node` of view `row`, and writes the
/// text it shows. Returns whether that text changed.
fn apply(counters: *Counters, styles: *const Styles, core: *Core, row: u32, step: Step) Allocator.Error!bool {
    const gpa = core.gpa;
    const tape = &core.views.items(.tape)[row];
    const nodes = tape.nodes.slice();
    const node = step.node;
    if (node >= nodes.len) return false;
    const up = nodes.items(.parent)[node];
    const is_first = up == node;
    const parent = if (is_first) Instance.whole else up;
    const end = if (is_first) Instance.whole else nodes.items(.end)[up];
    for (counters.ops[step.reset.start..step.reset.end]) |op| try counters.reset(gpa, row, node, parent, end, op);
    var names_item = false;
    for (counters.ops[step.increment.start..step.increment.end]) |op| {
        names_item = names_item or op.name == lists.Name.list_item;
        try counters.increment(gpa, row, node, parent, end, op.name, op.value);
    }
    if (step.is_item and !names_item) {
        // In a reversed list, a list item counts down (css-lists-3 §4.6).
        const is_reversed = if (counters.innermost(.list_item)) |at| counters.stack.items[at].is_reversed else false;
        try counters.increment(gpa, row, node, parent, end, .list_item, if (is_reversed) -1 else 1);
    }
    for (counters.ops[step.set.start..step.set.end]) |op| try counters.set(gpa, row, node, parent, end, op);
    if (step.use == .none) return false;
    return counters.write(gpa, styles, tape, row, step);
}

fn reset(counters: *Counters, gpa: Allocator, row: u32, node: u32, parent: u32, end: u32, op: lists.Op) Allocator.Error!void {
    var instance: Instance = .{
        .name = op.name,
        .value = op.value,
        .view = row,
        .origin = node,
        .parent = parent,
        .end = end,
        .is_reversed = op.is_reversed,
        .is_counted = op.is_counted,
    };
    if (op.is_counted) {
        if (counters.startOf(row, node, op.name)) |start| instance.value = start else counters.has_counted = true;
    }
    // A sibling's counter of the same name gives way (css-lists-3 §4.4).
    if (counters.innermost(op.name)) |at| {
        const before = &counters.stack.items[at];
        if (before.view == row and before.parent == parent) {
            try counters.finish(gpa, before.*);
            before.* = instance;
            return;
        }
    }
    try counters.stack.append(gpa, instance);
}

/// The innermost counter named `name`, which an element that changes one
/// with none in scope makes with the value 0.
fn instanceOf(counters: *Counters, gpa: Allocator, row: u32, node: u32, parent: u32, end: u32, name: lists.Name) Allocator.Error!*Instance {
    if (counters.innermost(name)) |at| return &counters.stack.items[at];
    try counters.stack.append(gpa, .{ .name = name, .value = 0, .view = row, .origin = node, .parent = parent, .end = end });
    return &counters.stack.items[counters.stack.items.len - 1];
}

fn increment(counters: *Counters, gpa: Allocator, row: u32, node: u32, parent: u32, end: u32, name: lists.Name, by: i32) Allocator.Error!void {
    const instance = try counters.instanceOf(gpa, row, node, parent, end, name);
    instance.value +%= by;
    if (instance.is_counted and !instance.is_set) {
        // §4.4.2 counts the first element's increment twice.
        if (instance.is_first) instance.num -%= by;
        instance.is_first = false;
        instance.num -%= by;
    }
}

fn set(counters: *Counters, gpa: Allocator, row: u32, node: u32, parent: u32, end: u32, op: lists.Op) Allocator.Error!void {
    const instance = try counters.instanceOf(gpa, row, node, parent, end, op.name);
    instance.value = op.value;
    if (instance.is_counted and !instance.is_set) {
        instance.num +%= op.value;
        instance.is_set = true;
    }
}

/// What `Generated.writeParts` reads of the counters in scope.
const Values = struct {
    walk: *const Counters,
    buffer: [32]i32 = undefined,

    pub fn counter(values: *Values, name: lists.Name) i32 {
        const at = values.walk.innermost(name) orelse return 0;
        return values.walk.stack.items[at].value;
    }

    pub fn counters(values: *Values, name: lists.Name) []const i32 {
        var len: usize = 0;
        for (values.walk.stack.items) |instance| {
            if (instance.name != name or len == values.buffer.len) continue;
            values.buffer[len] = instance.value;
            len += 1;
        }
        if (len == 0) {
            values.buffer[0] = 0;
            len = 1;
        }
        return values.buffer[0..len];
    }
};

/// Writes the text that the box at `step.node` of view `row` shows, within
/// the room its body declared, keeps it for a run of the body that declares
/// the same steps, and returns whether it changed.
fn write(counters: *Counters, gpa: Allocator, styles: *const Styles, tape: *Tape, row: u32, step: Step) Allocator.Error!bool {
    const nodes = tape.nodes.slice();
    const child = step.node + 1;
    if (nodes.items(.end)[step.node] <= child or nodes.items(.kind)[child] != .text) return false;
    var buffer: [Generated.max_room]u8 = undefined;
    var w: Writer = .fixed(&buffer);
    var values: Values = .{ .walk = counters };
    // A text longer than its room is cut, so a full buffer is no failure.
    switch (step.use) {
        .none => return false,
        .marker => |marker| switch (marker) {
            .style => |style| {
                style.write(values.counter(.list_item), &w) catch {};
                w.writeAll(style.suffix()) catch {};
            },
            .string => |string| w.writeAll(counters.bytes[string.start..string.end]) catch {},
        },
        .parts => |range| {
            const element = nodes.items(.parent)[step.node];
            styles.generated.writeParts(range, tape.declaredBy(element), &values, &w) catch {};
        },
    }
    const room = if (row < styles.views.items.len) styles.views.items[row].rooms.of(child) else 0;
    const view = &counters.views.items[row];
    const start: u32 = @intCast(view.bytes.items.len);
    try view.bytes.appendSlice(gpa, w.buffered());
    try view.shown.append(gpa, .{ .node = step.node, .start = start, .len = @intCast(w.buffered().len) });
    return Generated.writeText(tape, step.node, w.buffered(), room);
}
