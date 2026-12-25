//! Counters, quotes and list items: the declarations of `counter-*`,
//! `list-style-*` and `quotes`, read once, and the walk in document order
//! that gives each counter its value (css-lists-3 §4) and each quote its
//! depth (css-content-3 §quotes). The walk reads the `Step`s each view's
//! restyle writes, and runs only when some view's steps changed.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const lists = @import("../lists.zig");
const Input = @import("../match/Input.zig");
const properties = @import("../properties.zig");
const Sheet = @import("../Sheet.zig");
const tokenizer = @import("../tokenizer.zig");
const css_values = @import("../values.zig");
const tree = @import("../tree.zig");
const inherit = @import("../../inherit.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const Customs = @import("Customs.zig");
const Generated = @import("Generated.zig");
const Resolver = @import("Resolver.zig");
const Rules = @import("Rules.zig");
const Styles = @import("Styles.zig");
const Token = tokenizer.Token;
const Counters = @This();

/// For each rule of the sheet, its declarations of the properties above
/// that apply, in `declarations`.
runs: []const Sheet.Range = &.{},
declarations: []const Declaration = &.{},
/// The counters the declarations of the three counter properties name.
ops: std.ArrayList(lists.Op) = .empty,
/// The strings of `list-style-type` and `quotes`.
bytes: std.ArrayList(u8) = .empty,
/// The strings of each `quotes`, in `bytes`, an open and a close quote for
/// each pair.
quote_pairs: std.ArrayList(Sheet.Range) = .empty,
/// How many of the three the sheet's own values take, before those of
/// `substituted`.
own: struct { ops: u32 = 0, bytes: u32 = 0, quote_pairs: u32 = 0 } = .{},
/// What `resolve` read of each value with its `var()`s substituted, so that
/// a steady frame allocates nothing.
substituted: std.hash_map.Auto(Substituted, ?Declaration.Value) = .empty,
/// How many values `substituted` holds before `isFull`.
limit: usize = 4096,
/// The counter styles that `list-style-type` names.
counter_styles: *const lists.Registry = &.empty,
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
/// The elements with style containment around the walk, outermost first.
scopes: std.ArrayList(Scope) = .empty,
/// The starts that the last walk worked out for its reversed counters with
/// no integer, which the walk after it gives them.
starts: std.ArrayList(Start) = .empty,
/// Whether this walk met a reversed counter whose start it works out.
has_counted: bool = false,
/// How deep the quotes the walk has passed nest.
quote_depth: u32 = 0,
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
        image: lists.Image,
        quotes: lists.Quotes,
        /// A CSS-wide keyword that leaves the field what no declaration
        /// makes it: its parent's, or no counter.
        unset: Field,
        /// A value that holds a `var()`, which `resolve` reads for each
        /// element.
        pending: Pending,

        fn field(value: Value) Field {
            return switch (value) {
                .reset => .reset,
                .increment => .increment,
                .set => .set,
                .marker => .marker,
                .position => .position,
                .image => .image,
                .quotes => .quotes,
                .unset => |unset| unset,
                .pending => |pending| pending.field,
            };
        }
    };

    pub const Pending = struct {
        field: Field,
        property: Property,
        /// Its tokens in the sheet.
        value: Sheet.Range,
    };
};

/// What a declaration sets, as `Found` names it.
const Field = enum {
    reset,
    increment,
    set,
    marker,
    position,
    image,
    quotes,

    fn isInherited(field: Field) bool {
        return switch (field) {
            .reset, .increment, .set => false,
            .marker, .position, .image, .quotes => true,
        };
    }
};

/// A field of a value of a property with its `var()`s substituted, whose
/// tokens hash to `digest`.
const Substituted = struct { digest: u64, property: Property, field: Field };

/// What the rules of an element give it, the winner of each property, null
/// where none sets it.
pub const Found = struct {
    reset: ?Sheet.Range = null,
    increment: ?Sheet.Range = null,
    set: ?Sheet.Range = null,
    marker: ?lists.Marker = null,
    position: ?lists.Position = null,
    image: ?lists.Image = null,
    quotes: ?lists.Quotes = null,

    fn put(found: *Found, value: Declaration.Value) void {
        switch (value) {
            .reset => |ops| found.reset = ops,
            .increment => |ops| found.increment = ops,
            .set => |ops| found.set = ops,
            .marker => |marker| found.marker = marker,
            .position => |position| found.position = position,
            .image => |image| found.image = image,
            .quotes => |quotes| found.quotes = quotes,
            .unset, .pending => {},
        }
    }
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
    /// It has style containment, which scopes the counters and the quotes of
    /// what is inside it.
    is_scope: bool = false,
    use: Use = .none,

    fn isEmpty(step: Step) bool {
        return step.reset.len() == 0 and step.increment.len() == 0 and step.set.len() == 0 and !step.is_item and !step.is_scope and step.use == .none;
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
    /// The steps of the elements inside one that a restyle of it alone
    /// gave no box, in order, which it takes back when it makes a box
    /// again, until the view restyles.
    hidden: std.ArrayList(Step) = .empty,

    fn deinit(view: *View, gpa: Allocator) void {
        view.items.deinit(gpa);
        view.steps.deinit(gpa);
        view.last.deinit(gpa);
        view.shown.deinit(gpa);
        view.bytes.deinit(gpa);
        view.hidden.deinit(gpa);
    }

    fn clear(view: *View) void {
        view.steps.clearRetainingCapacity();
        view.last.clearRetainingCapacity();
        view.items.clearRetainingCapacity();
        view.shown.clearRetainingCapacity();
        view.bytes.clearRetainingCapacity();
        view.hidden.clearRetainingCapacity();
    }

    /// The steps of `steps` of the elements inside element `node`, whose
    /// last element inside is before `end`, as a range of indices.
    fn inside(steps: []const Step, node: u32, end: u32) struct { usize, usize } {
        const first = std.sort.upperBound(Step, steps, node, orderStep);
        const last = std.sort.lowerBound(Step, steps, end, orderStep);
        return .{ first, @max(first, last) };
    }

    /// Moves the steps of the elements inside element `node` from `steps`
    /// to `hidden`, and returns whether there were any.
    fn hideInside(view: *View, gpa: Allocator, node: u32, end: u32) Allocator.Error!bool {
        const first, const last = inside(view.steps.items, node, end);
        if (first == last) return false;
        try view.hidden.appendSlice(gpa, view.steps.items[first..last]);
        try view.steps.replaceRange(gpa, first, last - first, &.{});
        return true;
    }

    /// Moves the steps of the elements inside element `node` from `hidden`
    /// back to `steps`, and returns whether there were any.
    fn showInside(view: *View, gpa: Allocator, node: u32, end: u32) Allocator.Error!bool {
        const first, const last = inside(view.hidden.items, node, end);
        if (first == last) return false;
        const at = std.sort.upperBound(Step, view.steps.items, node, orderStep);
        try view.steps.insertSlice(gpa, at, view.hidden.items[first..last]);
        try view.hidden.replaceRange(gpa, first, last - first, &.{});
        return true;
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
    /// elements that count it, the last increment other than 0, negated, and
    /// whether a set ended the count.
    is_counted: bool = false,
    num: i32 = 0,
    last: i32 = 0,
    is_set: bool = false,

    const whole = std.math.maxInt(u32);
};

/// An element with style containment around the walk. An increment or a set
/// inside it reaches none of the counters outside it, and the quotes inside
/// it change no depth outside it (css-contain-2 §containment-style).
const Scope = struct {
    view: u32,
    node: u32,
    /// Its parent, as `Instance.parent` has it.
    parent: u32,
    /// One past the last element inside it.
    end: u32,
    /// How many counters were in scope around what is inside it.
    outside: u32,
    /// How deep the quotes before it nest.
    quote_depth: u32,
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
        .counter_styles = &generated.counter_styles,
    };
    defer reader.deinit();
    const runs = try gpa.alloc(Sheet.Range, sheet.rules.len);
    errdefer gpa.free(runs);
    @memset(runs, .empty);
    for (sheet.rules, 0..) |rule, r| {
        if (!rules.index.hasDeclarations(@intCast(r))) continue;
        const start: u32 = @intCast(reader.declarations.items.len);
        try reader.readRun(rules, rule.declarations);
        var inside = sheet.children(@intCast(r));
        while (inside.next()) |child| {
            if (sheet.rules[child].kind == .nested_declarations) try reader.readRun(rules, sheet.rules[child].declarations);
        }
        runs[r] = .{ .start = start, .end = @intCast(reader.declarations.items.len) };
    }
    // A value that holds a `var()` may show a counter too.
    var shows = generated.hasPending();
    for (generated.parts.items) |part| {
        if (part == .counter or part == .counters or part == .quote) shows = true;
    }
    const is_active = reader.declarations.items.len != 0 or rules.index.generated.items.len != 0 or shows;
    if (!is_active) {
        gpa.free(runs);
        return .empty;
    }
    const declarations = try reader.declarations.toOwnedSlice(gpa);
    defer {
        reader.ops = .empty;
        reader.bytes = .empty;
        reader.quote_pairs = .empty;
    }
    return .{
        .runs = runs,
        .declarations = declarations,
        .ops = reader.ops,
        .bytes = reader.bytes,
        .quote_pairs = reader.quote_pairs,
        .own = .{
            .ops = @intCast(reader.ops.items.len),
            .bytes = @intCast(reader.bytes.items.len),
            .quote_pairs = @intCast(reader.quote_pairs.items.len),
        },
        .counter_styles = &generated.counter_styles,
        .is_active = true,
    };
}

pub fn deinit(counters: *Counters, gpa: Allocator) void {
    gpa.free(counters.runs);
    gpa.free(counters.declarations);
    counters.ops.deinit(gpa);
    counters.bytes.deinit(gpa);
    counters.quote_pairs.deinit(gpa);
    counters.substituted.deinit(gpa);
    for (counters.views.items) |*view| view.deinit(gpa);
    counters.views.deinit(gpa);
    counters.stack.deinit(gpa);
    counters.scopes.deinit(gpa);
    counters.starts.deinit(gpa);
    counters.* = undefined;
}

/// The properties `init` reads, looked up while compiling, each in a
/// declaration of its own, which has a branch quota of its own.
const names = struct {
    const counter_reset = properties.lookup("counter-reset").?;
    const counter_increment = properties.lookup("counter-increment").?;
    const counter_set = properties.lookup("counter-set").?;
    const list_style_type = properties.lookup("list-style-type").?;
    const list_style_position = properties.lookup("list-style-position").?;
    const list_style = properties.lookup("list-style").?;
    const list_style_image = properties.lookup("list-style-image").?;
    const quotes = properties.lookup("quotes").?;
};

/// A property that numbers or marks.
const Property = enum {
    counter_reset,
    counter_increment,
    counter_set,
    list_style_type,
    list_style_position,
    list_style_image,
    list_style,
    quotes,

    fn of(property: properties.Name) ?Property {
        inline for (comptime std.enums.values(Property)) |one| {
            if (property == @field(names, @tagName(one))) return one;
        }
        return null;
    }

    /// What it sets, each longhand of a shorthand by itself.
    fn fields(property: Property) []const Field {
        return switch (property) {
            .counter_reset => &.{.reset},
            .counter_increment => &.{.increment},
            .counter_set => &.{.set},
            .list_style_type => &.{.marker},
            .list_style_position => &.{.position},
            .list_style_image => &.{.image},
            .list_style => &.{ .marker, .position, .image },
            .quotes => &.{.quotes},
        };
    }
};

/// What `init` reads the sheet into, and `resolve` a value of it.
const Reader = struct {
    gpa: Allocator,
    counter_styles: *const lists.Registry,
    declarations: std.ArrayList(Declaration) = .empty,
    ops: std.ArrayList(lists.Op) = .empty,
    bytes: std.ArrayList(u8) = .empty,
    quote_pairs: std.ArrayList(Sheet.Range) = .empty,

    /// The values a declaration gives what its property sets, or null for
    /// one that zui does not read.
    const Given = [3]?Declaration.Value;

    fn deinit(reader: *Reader) void {
        reader.declarations.deinit(reader.gpa);
        reader.ops.deinit(reader.gpa);
        reader.bytes.deinit(reader.gpa);
        reader.quote_pairs.deinit(reader.gpa);
    }

    /// Reads the declarations of the properties among those in `range`
    /// that apply, which `Rules` lists as skipped for their property alone.
    fn readRun(reader: *Reader, rules: *const Rules, range: Sheet.Range) Allocator.Error!void {
        const sheet = &rules.sheet;
        for (range.start..range.end) |d| {
            const declaration = sheet.declarations[d];
            const property = Property.of(declaration.property) orelse continue;
            if (!Generated.isLive(rules, @intCast(d))) continue;
            const tokens = sheet.tokens[declaration.value.start..declaration.value.end];
            var values: Given = @splat(null);
            if (css_values.hasVar(tokens, sheet.source)) {
                for (property.fields(), values[0..property.fields().len]) |field, *value| value.* = .{ .pending = .{ .field = field, .property = property, .value = declaration.value } };
            } else {
                values = try reader.read(property, sheet.source, tokens, declaration.value.start) orelse continue;
            }
            for (values) |held| try reader.declarations.append(reader.gpa, .{
                .order = @intCast(d),
                .is_important = declaration.important,
                .value = held orelse continue,
            });
        }
    }

    /// What the value `tokens` of `property`, which point into `source`,
    /// sets, or null for one zui does not read. `first` is the sheet's token
    /// it starts with, or null where no run of the sheet's holds it, which
    /// leaves out an image.
    fn read(reader: *Reader, property: Property, source: []const u8, tokens: []const Token, first: ?u32) Allocator.Error!?Given {
        const gpa = reader.gpa;
        const keyword: ?Keyword = if (tokens.len == 1 and tokens[0].tag == .ident) .of(tokens[0].loc.slice(source)) else null;
        var values: Given = @splat(null);
        if (keyword != null and keyword != .initial) {
            for (property.fields(), values[0..property.fields().len]) |field, *value| value.* = .{ .unset = field };
            return values;
        }
        const is_initial = keyword == .initial;
        values[0] = switch (property) {
            .counter_reset, .counter_increment, .counter_set => value: {
                const start: u32 = @intCast(reader.ops.items.len);
                const which: lists.Property = switch (property) {
                    .counter_reset => .counter_reset,
                    .counter_increment => .counter_increment,
                    else => .counter_set,
                };
                if (!is_initial) _ = try lists.readOps(gpa, which, source, tokens, &reader.ops) orelse return null;
                const ops: Sheet.Range = .{ .start = start, .end = @intCast(reader.ops.items.len) };
                break :value switch (which) {
                    .counter_reset => .{ .reset = ops },
                    .counter_increment => .{ .increment = ops },
                    .counter_set => .{ .set = ops },
                };
            },
            .list_style => {
                const all: lists.ListStyle = if (is_initial) .{} else try lists.ListStyle.read(gpa, reader.counter_styles, source, tokens, first orelse 0, &reader.bytes) orelse return null;
                return .{ .{ .marker = all.marker }, .{ .position = all.position }, if (first != null) .{ .image = all.image } else null };
            },
            .list_style_type => .{ .marker = if (is_initial) .initial else try lists.readMarker(gpa, reader.counter_styles, source, tokens, &reader.bytes) orelse return null },
            .list_style_position => .{ .position = if (is_initial) .outside else lists.Position.read(source, tokens) orelse return null },
            .list_style_image => .{ .image = if (is_initial) .none else lists.Image.read(source, tokens, first orelse return null) orelse return null },
            .quotes => .{ .quotes = if (is_initial) .initial else try lists.Quotes.read(gpa, source, tokens, &reader.bytes, &reader.quote_pairs) orelse return null },
        };
        return values;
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
/// `entries`, ranked as `Rules` ranks the declarations of an entry, with
/// the proximity of an entry's scoping root to `subject`, the element the
/// entries matched, as `Rules.ranksAt` gives it. Where `now` is given, only
/// the entries whose user action states hold in it count.
fn winnersIn(counters: *Counters, rules: *const Rules, entries: []const u32, now: ?Input.States, subject: ?*const Rules.Subject, reading: Resolver.Reading) Allocator.Error!Found {
    var best: std.EnumArray(Field, ?Declaration.Value) = .initFill(null);
    var ranks: std.EnumArray(Field, u64) = .initFill(0);
    for (entries) |entry| {
        if (now) |states| if (!rules.index.entries[entry].requires.subsetOf(states)) continue;
        const run = counters.runs[rules.index.entries[entry].rule];
        if (run.len() == 0) continue;
        const entry_ranks = rules.ranksAt(entry, subject);
        for (counters.declarations[run.start..run.end]) |declaration| {
            var rank = if (declaration.is_important) entry_ranks.important else entry_ranks.normal;
            rank.order = declaration.order;
            const field = declaration.value.field();
            if (best.get(field) != null and @backingInt(rank) <= ranks.get(field)) continue;
            best.set(field, declaration.value);
            ranks.set(field, @backingInt(rank));
        }
    }
    var found: Found = .{};
    for (best.values) |held| {
        const value = held orelse continue;
        found.put(if (value == .pending) try counters.resolve(rules, reading, value.pending) orelse continue else value);
    }
    return found;
}

/// What `pending` gives with the custom properties of `reading`, or null
/// where they make it invalid at computed-value time, which leaves the
/// property unset (css-variables-1 §invalid-variables).
noinline fn resolve(counters: *Counters, rules: *const Rules, reading: Resolver.Reading, pending: Declaration.Pending) Allocator.Error!?Declaration.Value {
    const gpa = reading.gpa;
    const tokens = try reading.substitute(&rules.sheet, pending.value) orelse return null;
    const source = reading.customs.sourceOf(rules.sheet.source);
    const key: Substituted = .{ .digest = Customs.digestOf(source, tokens), .property = pending.property, .field = pending.field };
    if (counters.substituted.get(key)) |found| return found;
    try counters.substituted.ensureUnusedCapacity(gpa, 1);
    var reader: Reader = .{
        .gpa = gpa,
        .counter_styles = counters.counter_styles,
        .ops = counters.ops,
        .bytes = counters.bytes,
        .quote_pairs = counters.quote_pairs,
    };
    defer {
        counters.ops = reader.ops;
        counters.bytes = reader.bytes;
        counters.quote_pairs = reader.quote_pairs;
    }
    const values = try reader.read(pending.property, source, tokens, null) orelse @as(Reader.Given, @splat(null));
    const value = for (values) |held| {
        if (held != null and held.?.field() == pending.field) break held;
    } else null;
    counters.substituted.putAssumeCapacity(key, value);
    return value;
}

/// Whether `substituted` holds all it may, after which `Styles` forgets it.
pub fn isFull(counters: *const Counters) bool {
    return counters.substituted.count() >= counters.limit;
}

/// Forgets what `resolve` read. Every view is restyled after it, and the
/// counters walk.
pub fn forgetSubstituted(counters: *Counters) void {
    if (counters.substituted.count() == 0) return;
    counters.substituted.clearRetainingCapacity();
    counters.ops.shrinkRetainingCapacity(counters.own.ops);
    counters.bytes.shrinkRetainingCapacity(counters.own.bytes);
    counters.quote_pairs.shrinkRetainingCapacity(counters.own.quote_pairs);
    counters.is_stale = true;
}

/// Whether a declaration of the rules of `entries` holds a `var()`.
pub fn hasPending(counters: *const Counters, rules: *const Rules, entries: []const u32) bool {
    if (!counters.is_active) return false;
    for (entries) |entry| {
        const run = counters.runs[rules.index.entries[entry].rule];
        for (counters.declarations[run.start..run.end]) |declaration| {
            if (declaration.value == .pending) return true;
        }
    }
    return false;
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
            if (declaration.value.field().isInherited()) return true;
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
    view.hidden.clearRetainingCapacity();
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
    /// Whether it has style containment.
    is_scope: bool,
    use: Use,
};

/// Writes down what the restyle of view `row` gives element `noted.node`,
/// whose rules are `entries` and which is `subject`: whether it is a list
/// item, and what its box shows that the walk writes. Its values read the
/// custom properties of `reading`.
pub fn noteElement(counters: *Counters, rules: *const Rules, row: u32, entries: []const u32, noted: Noted, subject: *const Rules.Subject, reading: Resolver.Reading) Allocator.Error!void {
    const gpa = reading.gpa;
    const view = &counters.views.items[row];
    if (noted.node < counters.hidden_end) return;
    if (!noted.has_box) {
        counters.hidden_end = noted.end;
        return;
    }
    if (noted.is_item) try view.items.append(gpa, noted.node);
    const step = try counters.stepOf(rules, entries, noted, subject, reading);
    if (!step.isEmpty()) try view.steps.append(gpa, step);
}

fn stepOf(counters: *Counters, rules: *const Rules, entries: []const u32, noted: Noted, subject: *const Rules.Subject, reading: Resolver.Reading) Allocator.Error!Step {
    if (!noted.has_box) return .{ .node = noted.node };
    const found = if (rules.index.scopes.len == 0) try counters.winnersIn(rules, entries, null, null, reading) else try counters.winnersIn(rules, entries, null, &ownerOf(subject), reading);
    return .{
        .node = noted.node,
        .reset = found.reset orelse .empty,
        .increment = found.increment orelse .empty,
        .set = found.set orelse .empty,
        .is_item = noted.is_item,
        .is_scope = noted.is_scope,
        .use = noted.use,
    };
}

/// Ends the restyle of view `row`, whose tape is `tape` and whose texts'
/// rooms are `rooms`. Its counters need a walk when its steps changed. When
/// a body that ran declared the same steps, each text takes back what the
/// last walk wrote, unless it shows an attribute the body may have changed.
pub fn endView(counters: *Counters, gpa: Allocator, generated: *const Generated, tape: *Tape, rooms: *Generated.Rooms, row: u32, has_run: bool) Allocator.Error!void {
    const view = &counters.views.items[row];
    if (!haveSameSteps(view.steps.items, view.last.items)) {
        counters.is_stale = true;
        return;
    }
    if (!has_run or !view.hasUses()) return;
    if (!try restore(gpa, view, generated, tape, rooms)) counters.is_stale = true;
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
fn restore(gpa: Allocator, view: *const View, generated: *const Generated, tape: *Tape, rooms: *Generated.Rooms) Allocator.Error!bool {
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
        _ = try Generated.writeText(gpa, tape, rooms, shown.node, text);
    }
    return true;
}

/// Writes down what a restyle of element `node` of view `row` alone gives
/// it, in the place of what the view's restyle found, as `noteElement`
/// writes it, and has the counters walk when it changed.
pub fn noteAlone(counters: *Counters, rules: *const Rules, row: u32, entries: []const u32, noted: Noted, subject: *const Rules.Subject, reading: Resolver.Reading) Allocator.Error!void {
    const gpa = reading.gpa;
    const view = try counters.viewOf(gpa, row);
    const node = noted.node;
    // The elements inside one that makes no box change no counter either
    // (css-lists-3 §4.5), and count again once it makes one.
    const has_moved = if (noted.has_box) try view.showInside(gpa, node, noted.end) else try view.hideInside(gpa, node, noted.end);
    if (has_moved) counters.is_stale = true;
    const step = try counters.stepOf(rules, entries, noted, subject, reading);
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

/// The element whose rules `subject`'s are, from which an entry inside
/// `@scope` ranks by proximity: `subject` itself, or the element a box of
/// `::before`, `::after` or `::marker` belongs to, which its rules matched.
fn ownerOf(subject: *const Rules.Subject) Rules.Subject {
    const element = subject.element;
    const nodes = subject.core.views.items(.tape)[element.view].nodes.slice();
    if (Tape.generatedOf(nodes, element.node) == null) return subject.*;
    return .{ .core = subject.core, .element = .{ .view = element.view, .node = nodes.items(.parent)[element.node] } };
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

/// What a list item's marker takes of `list-style-type`,
/// `list-style-position` and `list-style-image`.
pub const MarkerStyle = struct {
    marker: lists.Marker = .initial,
    position: lists.Position = .outside,
    image: lists.Image = .none,
};

/// The `list-style-type`, `list-style-position` and `list-style-image` of
/// the list item `item`: those of its rules, or of the rules of the nearest
/// element around it that sets them, since each inherits.
pub fn markerOf(counters: *Counters, styles: *Styles, core: *const Core, item: tree.Element) Allocator.Error!MarkerStyle {
    var style: MarkerStyle = .{};
    const rules = &styles.rules;
    var marker: ?lists.Marker = null;
    var position: ?lists.Position = null;
    var image: ?lists.Image = null;
    var at: ?tree.Element = item;
    while (at) |element| : (at = tree.parent(core, element)) {
        if (marker != null and position != null and image != null) break;
        const entries = styles.matched.rulesOf(element);
        if (entries.len == 0) continue;
        const found = try counters.winnersIn(rules, entries, styles.matched.input.of(element), &.{ .core = core, .element = element }, styles.readingOf(core, element));
        if (marker == null) marker = found.marker;
        if (position == null) position = found.position;
        if (image == null) image = found.image;
    }
    if (marker) |value| style.marker = value;
    if (position) |value| style.position = value;
    if (image) |value| style.image = value;
    return style;
}

/// What the quotes of a box take: its `quotes`, and the language that
/// `auto` reads.
const Quoting = struct {
    quotes: lists.Quotes = .initial,
    language: []const u8 = "",
};

/// The attribute that names an element's language, which `quotes: auto`
/// reads.
const lang: Tape.Attribute.Name = .fromName("lang");

/// The `quotes` of the generated box `box`, from its own rules or those of
/// the nearest element around it that sets it, and the language of the
/// nearest element that declares one. The box's rules apply in the user
/// action states of its element, as `Styles` cascades them.
fn quotingOf(counters: *Counters, styles: *Styles, core: *const Core, box: tree.Element) Allocator.Error!Quoting {
    var quoting: Quoting = .{};
    const rules = &styles.rules;
    var quotes: ?lists.Quotes = null;
    var has_language = false;
    var at: ?tree.Element = box;
    while (at) |element| : (at = tree.parent(core, element)) {
        if (quotes != null and has_language) break;
        const tape = &core.views.items(.tape)[element.view];
        if (!has_language and element.node != box.node) {
            if (tape.declaredBy(element.node).attribute(lang)) |language| {
                quoting.language = language;
                has_language = true;
            }
        }
        if (quotes != null) continue;
        const entries = styles.matched.rulesOf(element);
        if (entries.len == 0) continue;
        const stated = if (element.node == box.node) tree.parent(core, box) orelse box else element;
        const found = try counters.winnersIn(rules, entries, styles.matched.input.of(stated), &.{ .core = core, .element = stated }, styles.readingOf(core, element));
        quotes = found.quotes;
    }
    if (quotes) |value| quoting.quotes = value;
    return quoting;
}

/// Gives every counter its value in document order, across the views from
/// the root, and writes each text that shows one where it changed, which
/// lays its view out again. Does nothing unless some view's steps changed.
pub fn walk(counters: *Counters, styles: *Styles, core: *Core) Allocator.Error!void {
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

fn walkTree(counters: *Counters, styles: *Styles, core: *Core) Allocator.Error!void {
    counters.stack.clearRetainingCapacity();
    counters.scopes.clearRetainingCapacity();
    counters.quote_depth = 0;
    try counters.walkView(styles, core, Core.root);
    while (counters.stack.pop()) |instance| try counters.finish(core.gpa, instance);
}

/// Walks view `row`: its steps in order, and the views it mounts where
/// their slots stand.
fn walkView(counters: *Counters, styles: *Styles, core: *Core, row: u32) Allocator.Error!void {
    const views = core.views.slice();
    var steps: []const Step = &.{};
    if (row < counters.views.items.len) {
        const view = &counters.views.items[row];
        steps = view.steps.items;
        view.shown.clearRetainingCapacity();
        view.bytes.clearRetainingCapacity();
    }
    if (views.items(.tape)[row].bullets) |bullets| bullets.clearRetainingCapacity();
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
/// or after `node`, and leaves each element with style containment that ends
/// before it.
fn leaveInside(counters: *Counters, gpa: Allocator, row: u32, node: u32) Allocator.Error!void {
    while (counters.scopes.getLastOrNull()) |top| {
        if (top.view != row or top.end > node) break;
        counters.leaveScope();
    }
    while (counters.stack.getLastOrNull()) |top| {
        if (top.view != row or top.end > node or top.end == Instance.whole) return;
        try counters.finish(gpa, counters.stack.pop().?);
    }
}

/// Ends the scope of each counter that view `row` made, as the walk leaves
/// it: none reaches past the view's slot, which holds the view alone.
fn leaveView(counters: *Counters, gpa: Allocator, row: u32) Allocator.Error!void {
    while (counters.scopes.getLastOrNull()) |top| {
        if (top.view != row) break;
        counters.leaveScope();
    }
    while (counters.stack.getLastOrNull()) |top| {
        if (top.view != row) return;
        try counters.finish(gpa, counters.stack.pop().?);
    }
}

fn leaveScope(counters: *Counters) void {
    counters.quote_depth = counters.scopes.pop().?.quote_depth;
}

/// Keeps the start a reversed counter with no integer works out from the
/// elements that counted it (css-lists-3 §4.4.2), for the walk after.
fn finish(counters: *Counters, gpa: Allocator, instance: Instance) Allocator.Error!void {
    if (!instance.is_counted) return;
    for (counters.starts.items) |*start| {
        if (start.view == instance.view and start.origin == instance.origin and start.name == instance.name) {
            start.value = instance.num +% instance.last;
            return;
        }
    }
    try counters.starts.append(gpa, .{ .view = instance.view, .origin = instance.origin, .name = instance.name, .value = instance.num +% instance.last });
}

fn startOf(counters: *const Counters, row: u32, origin: u32, name: lists.Name) ?i32 {
    for (counters.starts.items) |start| {
        if (start.view == row and start.origin == origin and start.name == name) return start.value;
    }
    return null;
}

/// The innermost counter named `name` in scope, as an index into `stack`.
fn innermost(counters: *const Counters, name: lists.Name) ?usize {
    return counters.innermostPast(0, name);
}

/// The innermost counter named `name` that an element may change: one inside
/// the innermost style containment around the walk.
fn changeable(counters: *const Counters, name: lists.Name) ?usize {
    const scope = counters.scopes.getLastOrNull() orelse return counters.innermost(name);
    return counters.innermostPast(scope.outside, name);
}

fn innermostPast(counters: *const Counters, outside: usize, name: lists.Name) ?usize {
    var i = counters.stack.items.len;
    while (i > outside) {
        i -= 1;
        if (counters.stack.items[i].name == name) return i;
    }
    return null;
}

/// Applies the steps of element `step.node` of view `row`, and writes the
/// text it shows. Returns whether that text changed.
fn apply(counters: *Counters, styles: *Styles, core: *Core, row: u32, step: Step) Allocator.Error!bool {
    const gpa = core.gpa;
    const tape = &core.views.items(.tape)[row];
    const nodes = tape.nodes.slice();
    const node = step.node;
    if (node >= nodes.len) return false;
    const up = nodes.items(.parent)[node];
    const is_first = up == node;
    const parent = if (is_first) Instance.whole else up;
    const end = if (is_first) Instance.whole else nodes.items(.end)[up];
    for (counters.ops.items[step.reset.start..step.reset.end]) |op| try counters.reset(gpa, row, node, parent, end, op);
    var names_item = false;
    for (counters.ops.items[step.increment.start..step.increment.end]) |op| {
        names_item = names_item or op.name == lists.Name.list_item;
        try counters.increment(gpa, row, node, parent, end, op, counters.setsCounter(step, op.name));
    }
    if (step.is_item and !names_item) {
        // In a reversed list, a list item counts down (css-lists-3 §4.6).
        const is_reversed = if (counters.changeable(.list_item)) |at| counters.stack.items[at].is_reversed else false;
        const op: lists.Op = .{ .name = .list_item, .value = if (is_reversed) -1 else 1 };
        try counters.increment(gpa, row, node, parent, end, op, counters.setsCounter(step, .list_item));
    }
    for (counters.ops.items[step.set.start..step.set.end]) |op| try counters.set(gpa, row, node, parent, end, op);
    if (step.is_scope) try counters.scopes.append(gpa, .{
        .view = row,
        .node = node,
        .parent = parent,
        .end = nodes.items(.end)[node],
        .outside = @intCast(counters.stack.items.len),
        .quote_depth = counters.quote_depth,
    });
    if (step.use == .none) return false;
    return counters.write(gpa, styles, core, tape, row, step);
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
    if (counters.changeable(op.name)) |at| {
        const before = &counters.stack.items[at];
        if (before.view == row and before.parent == parent) {
            try counters.finish(gpa, before.*);
            before.* = instance;
            return;
        }
    }
    try counters.stack.append(gpa, instance);
}

/// The innermost counter named `name` that an element may change, which it
/// makes with the value 0 where there is none.
fn instanceOf(counters: *Counters, gpa: Allocator, row: u32, node: u32, parent: u32, end: u32, name: lists.Name) Allocator.Error!*Instance {
    if (counters.changeable(name)) |at| return &counters.stack.items[at];
    if (counters.scopes.getLastOrNull()) |scope| {
        // Inside style containment it is as though the contained element had
        // set the counter to 0 (css-contain-2 §containment-style).
        try counters.stack.insert(gpa, scope.outside, .{ .name = name, .value = 0, .view = scope.view, .origin = scope.node, .parent = scope.parent, .end = scope.end });
        return &counters.stack.items[scope.outside];
    }
    try counters.stack.append(gpa, .{ .name = name, .value = 0, .view = row, .origin = node, .parent = parent, .end = end });
    return &counters.stack.items[counters.stack.items.len - 1];
}

/// Whether the element of `step` sets the counter named `name`.
fn setsCounter(counters: *const Counters, step: Step, name: lists.Name) bool {
    for (counters.ops.items[step.set.start..step.set.end]) |op| if (op.name == name) return true;
    return false;
}

/// Adds the value of `op` to its counter. `sets` says whether the element
/// sets the counter after it.
fn increment(counters: *Counters, gpa: Allocator, row: u32, node: u32, parent: u32, end: u32, op: lists.Op, sets: bool) Allocator.Error!void {
    const instance = try counters.instanceOf(gpa, row, node, parent, end, op.name);
    instance.value +%= op.value;
    if (instance.is_counted and !instance.is_set) {
        if (op.value != 0) instance.last = -%op.value;
        // §4.4.2 counts the value that an element sets in place of what it
        // adds.
        if (!sets) instance.num -%= op.value;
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

/// What `Generated.writeParts` reads of the counters in scope, and of the
/// quotes of the box it writes.
const Values = struct {
    walk: *Counters,
    quoting: Quoting = .{},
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

    pub fn quote(values: *Values, which: Generated.Part.Quote) []const u8 {
        const depth = &values.walk.quote_depth;
        switch (which) {
            .open => {
                const text = values.quoteAt(depth.*, 0);
                depth.* +|= 1;
                return text;
            },
            .close => {
                if (depth.* == 0) return "";
                depth.* -= 1;
                return values.quoteAt(depth.*, 1);
            },
            .no_open => depth.* +|= 1,
            .no_close => depth.* -|= 1,
        }
        return "";
    }

    /// The open quote, at `side` 0, or the close quote, at 1, of the pair
    /// at `depth`, or of the last pair where there are fewer.
    fn quoteAt(values: *const Values, depth: u32, side: u1) []const u8 {
        switch (values.quoting.quotes) {
            .none => return "",
            .auto => {
                const pairs = lists.quotesOf(values.quoting.language);
                return pairs[@min(depth, pairs.len - 1)][side];
            },
            .pairs => |range| {
                const pair = @min(depth, range.len() / 2 - 1);
                const string = values.walk.quote_pairs.items[range.start + (2 * pair) + side];
                return values.walk.bytes.items[string.start..string.end];
            },
        }
    }
};

/// Writes the text that the box at `step.node` of view `row` shows, within
/// the room its body declared, keeps it for a run of the body that declares
/// the same steps, and returns whether it changed.
fn write(counters: *Counters, gpa: Allocator, styles: *Styles, core: *const Core, tape: *Tape, row: u32, step: Step) Allocator.Error!bool {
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
                counters.counter_styles.writeMarker(style, values.counter(.list_item), &w) catch {};
                if (bulletOf(style)) |shape| try (try tape.bulletsOf(gpa)).append(gpa, .{ .node = child, .shape = shape });
            },
            .string => |string| w.writeAll(counters.bytes.items[string.start..string.end]) catch {},
        },
        .parts => |range| {
            const element = nodes.items(.parent)[step.node];
            if (styles.generated.hasQuotes(range)) values.quoting = try counters.quotingOf(styles, core, .{ .view = row, .node = step.node });
            styles.generated.writeParts(range, tape.declaredBy(element), &values, &w) catch {};
        },
    }
    if (row >= styles.views.items.len) return false;
    const view = &counters.views.items[row];
    const start: u32 = @intCast(view.bytes.items.len);
    try view.bytes.appendSlice(gpa, w.buffered());
    try view.shown.append(gpa, .{ .node = step.node, .start = start, .len = @intCast(w.buffered().len) });
    return Generated.writeText(gpa, tape, &styles.views.items[row].rooms, step.node, w.buffered());
}

/// The shape paint draws for the marker of `style`, a bullet or a
/// disclosure triangle of css-counter-styles-3 §6.1, which no
/// `@counter-style` rule redefines.
fn bulletOf(style: lists.Style) ?Tape.Bullet.Shape {
    return switch (style) {
        .disc => .disc,
        .circle => .circle,
        .square => .square,
        .disclosure_open => .disclosure_open,
        .disclosure_closed => .disclosure_closed,
        else => null,
    };
}

const testing = std.testing;
const examples = @import("examples.zig");
const TestWindow = @import("../../testing.zig").Window;
const Harness = @import("../../testing/Harness.zig");
const Ui = @import("../../Ui.zig");

/// The text the box `which` of the element named `id` of the root view
/// shows.
fn shownBy(window: *const TestWindow, id: Tape.Id, which: Tape.Generated) []const u8 {
    const core = &window.core;
    const tape = &core.views.items(.tape)[Core.root];
    const nodes = tape.nodes.slice();
    const box = Tape.generatedBoxes(nodes, examples.find(window, id))[@backingInt(which)].?;
    std.safety.assert(nodes.items(.kind)[box + 1] == .text);
    return tape.textBytes(tape.texts.items[nodes.items(.payload)[box + 1]]);
}

fn listItem(comptime name: []const u8, comptime class: []const []const u8) examples.Element {
    return .{ .box = .{ .id = .named(name), .classes = examples.classes(class) }, .text = name };
}

test "a marker and counter() write a @counter-style with its prefix and suffix, and its fallback past its range (css-counter-styles-3 §1, §3)" {
    const root: examples.Element = .{ .children = &.{
        .{ .box = .{ .classes = examples.classes(&.{ "list", "paren" }) }, .children = &.{
            listItem("p1", &.{"li"}), listItem("p2", &.{"li"}), listItem("p3", &.{"li"}),
        } },
        .{ .box = .{ .classes = examples.classes(&.{ "list", "few" }) }, .children = &.{
            listItem("f1", &.{"li"}), listItem("f2", &.{"li"}), listItem("f3", &.{"li"}), listItem("f4", &.{"li"}),
        } },
        .{ .box = .{ .classes = examples.classes(&.{ "list", "stars" }) }, .children = &.{
            listItem("s1", &.{"li"}), listItem("s2", &.{"li"}), listItem("s3", &.{"li"}),
        } },
        .{ .box = .{ .classes = examples.classes(&.{"chapters"}) }, .children = &.{
            listItem("c1", &.{"chapter"}), listItem("c2", &.{"chapter"}),
        } },
    } };
    var window = try examples.open(&root,
        \\@counter-style paren { system: extends lower-roman; prefix: "("; suffix: ") "; }
        \\@counter-style few { system: fixed; symbols: one two; suffix: ": "; fallback: upper-alpha; }
        \\.list { counter-reset: list-item }
        \\.li { display: list-item }
        \\.paren { list-style-type: paren }
        \\.few { list-style-type: few }
        \\.stars { list-style: symbols(cyclic "*" "+") inside }
        \\.chapters { counter-reset: chapter }
        \\.chapter { counter-increment: chapter }
        \\.chapter::before { content: "Part " counter(chapter, japanese-informal) " / " counter(chapter, paren) }
    );
    defer window.deinit();
    try testing.expectEqualStrings("(i) ", shownBy(&window, .named("p1"), .marker));
    try testing.expectEqualStrings("(iii) ", shownBy(&window, .named("p3"), .marker));
    try testing.expectEqualStrings("one: ", shownBy(&window, .named("f1"), .marker));
    try testing.expectEqualStrings("two: ", shownBy(&window, .named("f2"), .marker));
    // Past its two symbols, the fixed style takes its fallback, whose
    // representation stands between the fixed style's prefix and suffix.
    try testing.expectEqualStrings("C: ", shownBy(&window, .named("f3"), .marker));
    try testing.expectEqualStrings("D: ", shownBy(&window, .named("f4"), .marker));
    try testing.expectEqualStrings("* ", shownBy(&window, .named("s1"), .marker));
    try testing.expectEqualStrings("+ ", shownBy(&window, .named("s2"), .marker));
    try testing.expectEqualStrings("* ", shownBy(&window, .named("s3"), .marker));
    // `counter()` writes no prefix and no suffix.
    try testing.expectEqualStrings("Part \u{4E00} / i", shownBy(&window, .named("c1"), .before));
    try testing.expectEqualStrings("Part \u{4E8C} / ii", shownBy(&window, .named("c2"), .before));
}

test "open-quote and close-quote nest, each depth taking its pair of quotes, and the no- forms move the depth (css-content-3 §quotes)" {
    const root: examples.Element = .{ .children = &.{
        .{ .box = .{ .id = .named("outer"), .classes = examples.classes(&.{"q"}) }, .children = &.{
            .{ .box = .{ .id = .named("inner"), .classes = examples.classes(&.{"q"}) }, .children = &.{
                .{ .box = .{ .id = .named("deepest"), .classes = examples.classes(&.{"q"}) }, .text = "c" },
            }, .text = "b" },
        }, .text = "a" },
        .{ .box = .{ .id = .named("after"), .classes = examples.classes(&.{"q"}) }, .text = "d" },
        .{ .box = .{ .id = .named("skip"), .classes = examples.classes(&.{"skip"}) } },
        .{ .box = .{ .id = .named("skipped"), .classes = examples.classes(&.{"q"}) }, .text = "e" },
        .{ .box = .{ .id = .named("closing"), .classes = examples.classes(&.{"closing"}) } },
        .{ .box = .{ .id = .named("bare"), .classes = examples.classes(&.{ "q", "bare" }) }, .text = "f" },
        .{ .box = .{ .id = .named("german"), .attributes = &.{.{ .name = .named("lang"), .value = "de" }} }, .children = &.{
            .{ .box = .{ .id = .named("deutsch"), .classes = examples.classes(&.{ "q", "auto" }) }, .text = "g" },
        } },
    } };
    var window = try examples.open(&root,
        \\:root { quotes: "\AB" "\BB" "\2039" "\203A" }
        \\.q::before { content: open-quote }
        \\.q::after { content: close-quote }
        \\.skip::before { content: no-open-quote }
        \\.closing::before { content: no-close-quote close-quote "!" }
        \\.bare { quotes: none }
        \\.auto { quotes: auto }
    );
    defer window.deinit();
    try testing.expectEqualStrings("\u{AB}", shownBy(&window, .named("outer"), .before));
    try testing.expectEqualStrings("\u{2039}", shownBy(&window, .named("inner"), .before));
    // Past the last pair, the last pair repeats.
    try testing.expectEqualStrings("\u{2039}", shownBy(&window, .named("deepest"), .before));
    try testing.expectEqualStrings("\u{203A}", shownBy(&window, .named("deepest"), .after));
    try testing.expectEqualStrings("\u{203A}", shownBy(&window, .named("inner"), .after));
    try testing.expectEqualStrings("\u{BB}", shownBy(&window, .named("outer"), .after));
    try testing.expectEqualStrings("\u{AB}", shownBy(&window, .named("after"), .before));
    // A no-open-quote goes one deeper and shows nothing, so the element
    // after it quotes at the second depth.
    try testing.expectEqualStrings("", shownBy(&window, .named("skip"), .before));
    try testing.expectEqualStrings("\u{2039}", shownBy(&window, .named("skipped"), .before));
    try testing.expectEqualStrings("\u{203A}", shownBy(&window, .named("skipped"), .after));
    // The no-close-quote takes back the no-open-quote's depth, and the
    // close-quote after it at depth 0 shows nothing.
    try testing.expectEqualStrings("!", shownBy(&window, .named("closing"), .before));
    try testing.expectEqualStrings("", shownBy(&window, .named("bare"), .before));
    try testing.expectEqualStrings("\u{201E}", shownBy(&window, .named("deutsch"), .before));
    try testing.expectEqualStrings("\u{201C}", shownBy(&window, .named("deutsch"), .after));
}

test "the nearer @scope root decides a counter's increment and a marker's list style, though its rule comes first (css-cascade-6 §cascade-proximity)" {
    const root: examples.Element = .{ .children = &.{
        .{ .box = .{ .classes = examples.classes(&.{"light"}) }, .children = &.{
            .{ .box = .{ .classes = examples.classes(&.{"dark"}) }, .children = &.{listItem("in-dark", &.{"item"})} },
        } },
        .{ .box = .{ .classes = examples.classes(&.{"dark"}) }, .children = &.{
            .{ .box = .{ .classes = examples.classes(&.{"light"}) }, .children = &.{listItem("in-light", &.{"item"})} },
        } },
    } };
    var window = try examples.open(&root,
        \\:root { counter-reset: n }
        \\.item { display: list-item }
        \\.light, .dark { counter-reset: list-item }
        \\.item::before { content: counter(n) }
        \\@scope (.dark) { .item { counter-increment: n 10; list-style-type: upper-roman } }
        \\@scope (.light) { .item { counter-increment: n 1; list-style-type: lower-alpha } }
    );
    defer window.deinit();
    try testing.expectEqualStrings("10", shownBy(&window, .named("in-dark"), .before));
    try testing.expectEqualStrings("11", shownBy(&window, .named("in-light"), .before));
    try testing.expectEqualStrings("I. ", shownBy(&window, .named("in-dark"), .marker));
    try testing.expectEqualStrings("a. ", shownBy(&window, .named("in-light"), .marker));
}

/// The texts of the markers of view `row`, in order, into `out`.
fn markersIn(core: *const Core, row: u32, out: [][]const u8) [][]const u8 {
    const tape = &core.views.items(.tape)[row];
    const nodes = tape.nodes.slice();
    var len: usize = 0;
    for (0..nodes.len) |n| {
        if (Tape.generatedOf(nodes, @intCast(n)) != .marker) continue;
        out[len] = tape.textBytes(tape.texts.items[nodes.items(.payload)[n + 1]]);
        len += 1;
    }
    return out[0..len];
}

/// A page that the pointer hovers, with a list item, a section of two
/// list items, a view of two list items mounted in it, and a last list
/// item.
const Hovered = struct {
    pub const Props = struct {};

    pub fn render(_: *Hovered, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .classes = &.{.named("page")}, .width = .{ .fixed = 200 }, .height = .{ .fixed = 300 }, .clickable = true });
        defer ui.close(page);
        item(ui);
        {
            const section = ui.open(.{ .classes = &.{.named("section")} });
            defer ui.close(section);
            item(ui);
            item(ui);
        }
        _ = ui.mount(Inner, .{}, .{ .id = .named("inner") });
        item(ui);
    }

    fn item(ui: *Ui) void {
        const li = ui.open(.{ .classes = &.{.named("li")} });
        defer ui.close(li);
        ui.write("item", .{});
    }

    const Inner = struct {
        pub const Props = struct {};

        pub fn render(_: *Inner, ui: *Ui, _: Inner.Props) !void {
            const list = ui.open(.{});
            defer ui.close(list);
            item(ui);
            item(ui);
        }
    };
};

test "a state rule's list style reaches the markers in the views mounted inside its element, and a hidden element's counters stop (css-lists-3 §4.5)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Hovered, .{}, .{ .size = .{ .w = 320, .h = 400 }, .sheet =
        \\.page { counter-reset: list-item; list-style-type: decimal }
        \\.li { display: list-item }
        \\.page:hover { list-style-type: upper-roman }
        \\.page:hover .section { display: none }
    });
    const core = &driver.window.core;
    const inner = core.views.items(.children)[Core.root].items[0];
    var texts: [8][]const u8 = undefined;
    var markers = markersIn(core, Core.root, &texts);
    try testing.expectEqualStrings("1. ", markers[0]);
    try testing.expectEqualStrings("6. ", markers[3]);
    try testing.expectEqualStrings("5. ", markersIn(core, inner, &texts)[1]);

    try driver.moveTo(.{ .x = 100, .y = 290 });
    try harness.advance(.zero);
    markers = markersIn(core, Core.root, &texts);
    try testing.expectEqualStrings("I. ", markers[0]);
    // The section and the items inside it count nothing, so the view
    // after it starts at 2.
    try testing.expectEqualStrings("IV. ", markers[3]);
    markers = markersIn(core, inner, &texts);
    try testing.expectEqualStrings("II. ", markers[0]);
    try testing.expectEqualStrings("III. ", markers[1]);

    try driver.moveTo(.{ .x = 300, .y = 380 });
    try harness.advance(.zero);
    try testing.expectEqualStrings("6. ", markersIn(core, Core.root, &texts)[3]);
    try testing.expectEqualStrings("5. ", markersIn(core, inner, &texts)[1]);
}

test {
    _ = lists;
}
