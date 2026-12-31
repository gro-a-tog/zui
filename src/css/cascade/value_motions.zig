//! The transitions and the animations of `Motions.Stepped.valued`, the
//! properties that the layout and the paint read where the cascade puts them. A
//! motion runs between two values of the cascade (css-values-4 §combining), or
//! goes from one to the other half way (web-animations-1 §discrete). `apply`
//! gives the element what lies between them in each frame that
//! `CustomMotions.isMoving` asks for, as `float_shape_motions.zig` does the
//! shape of a float.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const animation = @import("../../animation.zig");
const geometry = @import("../../geometry.zig");
const motion = @import("../../motion.zig");
const css = motion.css;
const style = @import("../../style.zig");
const deep = @import("../../style/deep.zig");
const text = @import("../../text.zig");
const track_motion = @import("../../layout/track_motion.zig");
const text_decoration = @import("../../scene/text_decoration.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const state_looks = @import("../invalidate/looks.zig");
const classes = @import("../classes.zig");
const Motions = @import("../Motions.zig");
const tree = @import("../tree.zig");
const anchors = @import("anchors.zig");
const boxless = @import("boxless.zig");
const CustomMotions = @import("CustomMotions.zig");
const flips = @import("flips.zig");
const font_mixes = @import("font_mixes.zig");
const font_sizes = @import("font_sizes.zig");
const line_snap = @import("line_snap.zig");
const starting = @import("starting.zig");
const Style = @import("Style.zig");
const Styles = @import("Styles.zig");
const zooming = @import("zoom.zig");
const Color = geometry.Color;
const Property = Style.Property;
const Stepped = Motions.Stepped;
const Value = Style.Value;

/// The values of an element that a transition may move.
pub const Moving = struct {
    view: Tape.Key,
    /// The element's place in its view's tape, which a body that ran since
    /// may have moved.
    node: u32,
    /// The pass of the cascade that reached it last.
    stamp: u32,
    /// What the element's declarations made last of each of
    /// `Motions.value_steps`: the values of `held` in the order of the set, which
    /// point into `arena`, and the initial one of each other.
    last: []Value = &.{},
    held: Stepped.Set = .empty,
    /// How many `Motions.value_steps` were then.
    known: usize = 0,
    arena: std.heap.ArenaAllocator.State = .init,
    /// The transitions under way, one for each property that moves.
    runs: std.ArrayList(Run) = .empty,
    /// When a transition last moved a value that CSS inherits, or ended, if one
    /// did.
    moved: ?Io.Timestamp = null,

    pub fn deinit(moving: *Moving, gpa: Allocator) void {
        for (moving.runs.items) |*run| run.deinit(gpa);
        moving.runs.deinit(gpa);
        gpa.free(moving.last);
        moving.arena.promote(gpa).deinit();
        moving.* = undefined;
    }

    /// Whether a transition moves a property of it.
    pub fn isMoving(moving: *const Moving) bool {
        return moving.runs.items.len != 0;
    }

    /// Holds a copy of `values`, those of `properties`, none of which points into
    /// those it held.
    fn keep(moving: *Moving, gpa: Allocator, properties: Stepped.Set, values: []const Value) Allocator.Error!void {
        var held: Stepped.Set = .empty;
        var each = properties.iterator();
        for (values) |value| {
            const property = each.next().?;
            // Its initial value is that of the element around it.
            if (property.isInherited() or !eql(value, Style.initial.get(property))) held.insert(property);
        }
        // The next values take the room of the last, so that one that changes in
        // every frame soon allocates nothing.
        moving.known = 0;
        if (held.count() != moving.last.len) {
            gpa.free(moving.last);
            moving.last = &.{};
            moving.last = try gpa.alloc(Value, held.count());
        }
        var arena = moving.arena.promote(gpa);
        defer moving.arena = arena.state;
        _ = arena.reset(.retain_capacity);
        var i: usize = 0;
        each = properties.iterator();
        for (values) |value| if (held.contains(each.next().?)) {
            moving.last[i] = try dupe(arena.allocator(), value);
            i += 1;
        };
        moving.held = held;
        moving.known = values.len;
    }

    /// What the element's declarations made last of each of `properties`, which
    /// are `Motions.value_steps`, with the list in `arena`.
    fn all(moving: *const Moving, arena: Allocator, properties: Stepped.Set) Allocator.Error![]const Value {
        const list = try arena.alloc(Value, properties.count());
        var last: Last = .of(moving);
        var each = properties.iterator();
        for (list) |*value| value.* = last.next(each.next().?);
        return list;
    }

    /// Goes through `last`, in the order of `Motions.value_steps`.
    const Last = struct {
        values: []const Value,
        held: Stepped.Set,

        fn of(moving: *const Moving) Last {
            return .{ .values = moving.last, .held = moving.held };
        }

        /// The one of `property`, which follows that of the call before.
        fn next(last: *Last, property: Property) Value {
            if (!last.held.contains(property)) return Style.initial.get(property);
            defer last.values = last.values[1..];
            return last.values[0];
        }
    };

    /// Whether every transition of it shows at `now` what it showed last, as a
    /// flip does until it is half way.
    fn isResting(moving: *const Moving, now: Io.Timestamp) bool {
        return for (moving.runs.items) |*run| {
            if (run.flipped == null or run.flipped != run.isFlipped(now) or run.transition.isDone(now)) break false;
        } else true;
    }

    pub fn runOf(moving: *const Moving, property: Property) ?usize {
        return for (moving.runs.items, 0..) |*run, i| {
            if (run.property == property) break i;
        } else null;
    }

    /// What `property` shows at `now` on its way from `before` to `end`, which
    /// the element's declarations make of it now, or null where nothing moves
    /// it. A value goes to the arena of `mixer`, or stays in a run.
    fn step(moving: *Moving, mixer: *const Mixer, property: Property, before: Value, end: Value, change: Change, now: Io.Timestamp) Allocator.Error!?Value {
        const gpa = mixer.gpa;
        var at = moving.runOf(property);
        if (at) |i| if (change == .jumps or moving.runs.items[i].transition.isDone(now)) {
            moving.drop(gpa, i);
            at = null;
        };
        if (!eql(before, end)) switch (change) {
            .jumps => {},
            .follows => if (at) |i| {
                const run = &moving.runs.items[i];
                try run.ends[run.end].set(gpa, end);
            },
            .moves => |timed| if (at) |i| {
                const run = &moving.runs.items[i];
                if (!try run.turn(mixer, try run.shownAt(mixer, now), end, timed, now)) {
                    moving.drop(gpa, i);
                    at = null;
                }
            } else if (try Run.start(mixer, property, before, end, timed, now)) |started| {
                var run = started;
                errdefer run.deinit(gpa);
                try moving.runs.append(gpa, run);
                at = moving.runs.items.len - 1;
            },
        };
        return if (at) |i| try moving.runs.items[i].shownAt(mixer, now) else null;
    }

    fn drop(moving: *Moving, gpa: Allocator, i: usize) void {
        var run = moving.runs.swapRemove(i);
        run.deinit(gpa);
    }
};

/// A transition of one property.
const Run = struct {
    property: Property,
    /// The two values it runs between, and which of them it goes to.
    ends: [2]Held,
    end: u1 = 1,
    /// From 0, where the element shows the first of `ends`, to 1.
    transition: css.Transition,
    /// Of one that flips, whether it last showed the value it goes to.
    flipped: ?bool = null,

    /// A value with what it points at in `arena`.
    const Held = struct {
        value: Value,
        arena: std.heap.ArenaAllocator.State,

        fn init(gpa: Allocator, value: Value) Allocator.Error!Held {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            errdefer arena.deinit();
            const copy = try dupe(arena.allocator(), value);
            return .{ .value = copy, .arena = arena.state };
        }

        fn deinit(held: *Held, gpa: Allocator) void {
            held.arena.promote(gpa).deinit();
        }

        /// Holds a copy of `value`, which may point into the value it held.
        fn set(held: *Held, gpa: Allocator, value: Value) Allocator.Error!void {
            const next: Held = try .init(gpa, value);
            held.deinit(gpa);
            held.* = next;
        }
    };

    /// The transition of `property` from `from` to `to`, or null for a change
    /// that starts none (css-transitions-1 §3).
    fn start(mixer: *const Mixer, property: Property, from: Value, to: Value, timed: *const Motions.StepTransition, now: Io.Timestamp) Allocator.Error!?Run {
        if (eql(from, to) or !(timed.allows_discrete or try mixer.isMovable(property, from, to))) return null;
        const transition = css.Transition.init(vectorOf(0), vectorOf(1), now, timed.timing, timed.delay) orelse return null;
        var first: Held = try .init(mixer.gpa, from);
        errdefer first.deinit(mixer.gpa);
        return .{ .property = property, .ends = .{ first, try .init(mixer.gpa, to) }, .transition = transition };
    }

    fn deinit(run: *Run, gpa: Allocator) void {
        for (&run.ends) |*held| held.deinit(gpa);
    }

    /// Goes from `shown`, what it shows at `now`, to `end`, or back where it
    /// came from there (css-transitions-1 §3). Returns whether it still runs.
    fn turn(run: *Run, mixer: *const Mixer, shown: Value, end: Value, timed: *const Motions.StepTransition, now: Io.Timestamp) Allocator.Error!bool {
        const other = 1 - run.end;
        if (eql(shown, end) or !eql(run.ends[other].value, end)) {
            const next = try Run.start(mixer, run.property, shown, end, timed, now) orelse return false;
            run.deinit(mixer.gpa);
            run.* = next;
            return true;
        }
        run.transition = run.transition.change(vectorOf(other), now, timed.timing, timed.delay) orelse return false;
        // Half way to `end` is half of the way that is left.
        if (!try mixer.isMovable(run.property, shown, end)) run.transition.from = vectorOf(run.end);
        run.end = other;
        return true;
    }

    fn shownAt(run: *Run, mixer: *const Mixer, now: Io.Timestamp) Allocator.Error!Value {
        const from = run.ends[0].value;
        const to = run.ends[1].value;
        if (try mixer.isMovable(run.property, from, to)) {
            run.flipped = null;
            return mixer.between(run.property, from, to, run.transition.at(now)[0]);
        }
        const is_flipped = run.isFlipped(now);
        run.flipped = is_flipped;
        return run.ends[if (is_flipped) run.end else 1 - run.end].value;
    }

    /// Whether it shows the value it goes to at `now`, as one that flips.
    fn isFlipped(run: *const Run, now: Io.Timestamp) bool {
        return isFlippedAt(run.property, run.ends[1 - run.end].value, run.ends[run.end].value, run.transition.run.output(now));
    }

    fn vectorOf(end: u1) css.Vector {
        return @splat(@as(f32, end));
    }
};

/// What a change of a property does.
const Change = union(enum) {
    /// The element shows its new value at once, and what ran ends.
    jumps,
    /// It goes along what carries it, and what runs goes to the new value.
    follows,
    moves: *const Motions.StepTransition,
};

/// What an element takes from the one around it of the values that CSS
/// inherits, which stand for one that its style leaves unset.
const Around = struct {
    core: *const Core,
    /// The tape of the element, and its place there.
    tape: *const Tape,
    element: tree.Element,
    line_height: f32,
    font: text.Font,
    spacing: style.text_spacing.Id,
    /// What `spacing` names, once a value of it was asked for.
    found: ?style.TextSpacing = null,
    /// A style that sets each property of `spacing` and the family, once one was
    /// asked for.
    texts: ?*const Style = null,

    /// For `element`, whose parent hands down `group`.
    fn of(core: *const Core, element: tree.Element, group: *const style.Inherited.Resolved) Around {
        return .{ .core = core, .tape = &core.views.items(.tape)[element.view], .element = element, .line_height = group.line_height, .font = group.font, .spacing = group.spacing };
    }

    fn ofParent(up: *const Styles.Parent) Around {
        var around: Around = .of(up.core, up.element, &up.around);
        // `zooming.enter` took the zoom out of the length.
        if (up.zoom != null) around.line_height = up.outer_line_height;
        return around;
    }

    fn textSpacing(around: *Around) *const style.TextSpacing {
        if (around.found == null) around.found = around.core.groups.spacingOf(around.spacing);
        return &around.found.?;
    }

    /// What the font and the group of the text have of `property`.
    fn ofTexts(around: *Around, arena: Allocator, property: Property) Allocator.Error!Value {
        if (around.texts == null) {
            const texts = try arena.create(Style);
            texts.* = .{};
            try Styles.attachSpacing(texts, arena, around.textSpacing());
            try texts.set(arena, .font_family, .{ .font_family = around.font.family });
            around.texts = texts;
        }
        return around.texts.?.get(property);
    }

    /// What the nearest element that sets `property`, one of the lines of a text,
    /// hands down, which its tape keeps in its decor.
    fn ofLines(around: *const Around, property: Property) Value {
        var above: Above = .{ .core = around.core, .tape = around.tape, .at = around.element };
        while (above.next()) |node| {
            const decor = above.tape.decorOf(node) orelse continue;
            const entry = text_decoration.Declared.get(above.tape, decor) orelse continue;
            const value = lineOf(&entry.declared, property);
            if (!isLeft(value)) return value;
        }
        return Style.initial.get(property);
    }

    /// What the nearest element that sets `property` hands down, which its tape
    /// keeps in its record for the layout.
    fn ofLayout(around: *const Around, property: Property) Value {
        var above: Above = .{ .core = around.core, .tape = around.tape, .at = around.element };
        while (above.next()) |node| {
            const records: Style.Records = .of(above.tape, node);
            const flexbox = records.flexbox orelse continue;
            const table = &flexbox.table;
            switch (property) {
                .border_spacing => if (table.has_border_spacing) return .{ .spacing = flexbox.border_spacing },
                .border_collapse => if (table.has_border_collapse) return .{ .border_collapse = table.border_collapse },
                .caption_side => if (table.has_caption_side) return .{ .caption_side = table.caption_side },
                .empty_cells => if (table.has_empty_cells) return .{ .empty_cells = table.empty_cells },
                else => {
                    const lengths = records.lengths orelse continue;
                    return .{ .level = (if (property == .orphans) lengths.columns.orphans else lengths.columns.widows) orelse continue };
                },
            }
        }
        return Style.initial.get(property);
    }

    /// What the rules of the nearest element that sets `property`, one of how a
    /// picture looks, hand down. A tape keeps none of an element that shows none.
    fn ofPictures(around: *const Around, property: Property) Value {
        const styles = around.core.styles.?;
        var up: Styles.Parent = .init(styles, around.core, around.element, .{}, .empty);
        return Styles.inheritedFrom(&styles.rules, property, &up) orelse Style.initial.get(property);
    }
};

/// The elements around one, the nearest first.
const Above = struct {
    core: *const Core,
    tape: *const Tape,
    at: tree.Element,

    /// The next one, whose place is in `tape`.
    fn next(above: *Above) ?u32 {
        const up = tree.parentNode(above.tape, above.tape.nodes.items(.parent), above.at.node);
        if (up != above.at.node) above.at.node = up else {
            above.at = tree.parent(above.core, .{ .view = above.at.view, .node = 0 }) orelse return null;
            above.tape = &above.core.views.items(.tape)[above.at.view];
        }
        return above.at.node;
    }
};

/// The value that `computed`, the style of an element inside `around`, has of
/// `property`.
fn valueOf(arena: Allocator, computed: *const Style, around: *Around, property: Property) Allocator.Error!Value {
    const value = computed.get(property);
    if (!isLeft(value)) return flips.withoutInitials(property, value);
    return switch (property) {
        .line_height => .{ .length = around.line_height },
        .font_weight => .{ .weight = around.font.weight },
        .font_style => .{ .font_style = .{ .italic = around.font.italic, .oblique = around.textSpacing().variant.oblique } },
        .font_stretch => .{ .font_stretch = around.textSpacing().variant.stretch },
        .text_underline_offset, .text_underline_position, .text_decoration_skip_ink => around.ofLines(property),
        .font_size_adjust => .{ .font_size_adjust = around.textSpacing().variant.size_adjust },
        .letter_spacing => .{ .word_spacing = around.textSpacing().letterSpacing() },
        .word_spacing => .{ .word_spacing = around.textSpacing().word_spacing },
        .text_indent => .{ .text_indent = around.textSpacing().text_indent },
        .tab_size => .{ .tab_size = around.textSpacing().tab_size },
        .orphans, .widows, .border_spacing, .border_collapse, .caption_side, .empty_cells => around.ofLayout(property),
        .image_rendering, .image_orientation => around.ofPictures(property),
        else => around.ofTexts(arena, property),
    };
}

/// Whether `value` is that of a property that its style leaves to the element
/// around it. The lines of a text and the look of a picture stand in a group that
/// may be there for another property.
fn isLeft(value: Value) bool {
    return switch (value) {
        .inherit => true,
        inline .underline_offset, .underline_position, .skip_ink, .rendering, .turn => |held| held == null,
        else => false,
    };
}

/// What `declared` says of `property`, which may be nothing.
fn lineOf(declared: *const style.TextDecoration, property: Property) Value {
    return switch (property) {
        .text_underline_offset => .{ .underline_offset = declared.underline_offset },
        .text_underline_position => .{ .underline_position = declared.underline_position },
        .text_decoration_skip_ink => .{ .skip_ink = declared.skip_ink },
        else => unreachable,
    };
}

/// The value of each of `properties`, in the order of the set, in `arena`.
fn valuesOf(arena: Allocator, properties: Stepped.Set, computed: *const Style, around: *Around) Allocator.Error![]Value {
    const values = try arena.alloc(Value, properties.count());
    var each = properties.iterator();
    for (values) |*value| value.* = try valueOf(arena, computed, around, each.next().?);
    return values;
}

/// Whether `declared`, what a body declared of an element, sets one of
/// `properties`.
fn isDeclared(properties: Stepped.Set, declared: *const Style) bool {
    var each = properties.iterator();
    return while (each.next()) |property| {
        if (!declared.hasAgentValue(property)) break true;
    } else false;
}

/// What a transition may do to the values of an element that takes the style of a
/// sibling: move one that no restyle changes, move one that the next may change, or
/// nothing. The last two are the first two for an element that a rule inside
/// `@starting-style` matches.
pub const Changes = enum(u8) {
    resting,
    changing,
    none,
    starts_resting,
    starts_changing,

    fn of(changes: bool) Changes {
        return @fromBackingInt(@intFromBool(changes));
    }

    pub fn starting(changes: Changes) Changes {
        return if (changes == .changing) .starts_changing else .starts_resting;
    }
};

/// What the rules of an element do to its values.
pub const Need = struct {
    stepping: Motions.Stepping,
    /// Whether a change that a transition moves may come.
    changes: bool,
};

/// Whether something moves a property of `Motions.Stepped` of the element of `up`,
/// whose style `computed` the cascade just made of the entries `entries` over
/// `declared`. `comes` says that it had no style before. Sets `need`. Out of line,
/// as few sheets move a value.
pub noinline fn isMoved(styles: *Styles, entries: []const u32, declared: *const Style, up: *const Styles.Parent, computed: *const Style, comes: bool, need: *Need) Allocator.Error!bool {
    const motions = &styles.motions;
    const stepping = motions.steppingBy(&styles.rules, entries);
    need.* = .{ .stepping = stepping, .changes = stepping.changes_value or (stepping.values and isDeclared(motions.value_steps, declared)) };
    if (motions.asks_element) return true;
    if (!stepping.movesValuesAlone()) return stepping.moves();
    return comes or !try isStill(styles, up, computed, need.changes);
}

/// Whether nothing moves a value of the element of `up`, and its declarations
/// make of each in `computed` what they made last, so that it shows them as
/// they are. Keeps them for its next change where `changes` says that one may
/// come.
fn isStill(styles: *Styles, up: *const Styles.Parent, computed: *const Style, changes: bool) Allocator.Error!bool {
    var around: Around = .ofParent(up);
    return isStillIn(styles, up.core, up.element, &around, computed, .of(changes));
}

/// `isStill` for the element of a tape that takes the style `computed` of a
/// sibling, inside `group`.
pub noinline fn isStillBeside(styles: *Styles, core: *const Core, element: tree.Element, group: *const style.Inherited.Resolved, computed: *const Style, changes: Changes) Allocator.Error!bool {
    if (@backingInt(changes) > @backingInt(Changes.changing)) return isStartedBeside(styles, core, element, group, computed, changes);
    var around: Around = .of(core, element, group);
    return isStillIn(styles, core, element, &around, computed, changes);
}

/// `isStillBeside` for an element that a rule inside `@starting-style` matches. Out
/// of line, as few sheets have one.
noinline fn isStartedBeside(styles: *Styles, core: *const Core, element: tree.Element, group: *const style.Inherited.Resolved, computed: *const Style, changes: Changes) Allocator.Error!bool {
    if (try starting.comesBeside(styles, core, element, computed)) return false;
    var around: Around = .of(core, element, group);
    return isStillIn(styles, core, element, &around, computed, .of(changes == .starts_changing));
}

fn isStillIn(styles: *Styles, core: *const Core, element: tree.Element, around: *Around, computed: *const Style, changes: Changes) Allocator.Error!bool {
    const motions = &styles.custom_motions;
    var scratch = motions.takeScratch(core.gpa);
    defer motions.scratch = scratch.state;
    const arena = scratch.allocator();
    const place = styles.placeOf(core, element);
    const moving = motions.values.getPtr(place.element) orelse begun: {
        if (changes == .resting or boxless.staysNone(styles, core, element, computed)) return true;
        break :begun try begin(styles, arena, core, element, &place, around, computed);
    };
    const properties = styles.motions.value_steps;
    if (moving.isMoving() or moving.known != properties.count()) return false;
    var last: Moving.Last = .of(moving);
    var each = properties.iterator();
    while (each.next()) |property| if (!eql(last.next(property), try valueOf(arena, computed, around, property))) return false;
    // One that makes no box has nothing to start from.
    if (changes == .resting or boxless.makesNone(core, element, computed)) {
        motions.dropValues(core.gpa, place.element);
        return true;
    }
    moving.view = place.view;
    moving.node = place.node;
    moving.stamp = place.stamp;
    return true;
}

/// Keeps what the element at `place` had of the values before this restyle, or
/// of one that nothing kept, what `computed` gives it. Reads them into `arena`.
fn begin(styles: *Styles, arena: Allocator, core: *const Core, element: tree.Element, place: *const CustomMotions.Place, around: *Around, computed: *const Style) Allocator.Error!*Moving {
    const gpa = core.gpa;
    const motions = &styles.custom_motions;
    const properties = styles.motions.value_steps;
    const last = try valuesBefore(styles, arena, core, element, place.element, computed) orelse
        try valuesOf(arena, properties, computed, around);
    var started: Moving = .{ .view = place.view, .node = place.node, .stamp = place.stamp };
    errdefer started.deinit(gpa);
    try started.keep(gpa, properties, last);
    try motions.values.put(gpa, place.element, started);
    return motions.values.getPtr(place.element).?;
}

/// Has `moving`, which `begin` just made of the element of `step`, start where one
/// that comes does: from the values of its starting style where it has one, and else
/// from its own.
noinline fn keepStart(moving: *Moving, arena: Allocator, gpa: Allocator, properties: Stepped.Set, step: *const CustomMotions.Step, around: *Around, computed: *const Style) Allocator.Error!void {
    const start = step.start orelse return moving.keep(gpa, properties, try valuesOf(arena, properties, computed, around));
    var inside: Around = .ofParent(&start.up);
    try moving.keep(gpa, properties, try valuesOf(arena, properties, &start.computed, &inside));
}

/// The values that `element`, whose key is `key`, had before this restyle, in
/// `arena`, or null where it made no box or nothing kept them. A tape keeps only
/// lines that show. One that it does not keep is that of `computed`, what the
/// element's style is now.
fn valuesBefore(styles: *const Styles, arena: Allocator, core: *const Core, element: tree.Element, key: Tape.Key, computed: *const Style) Allocator.Error!?[]Value {
    const groups = styles.views.items[element.view].groups.items;
    const kept = core.keptTape(element.view);
    const tape = kept orelse &core.views.items(.tape)[element.view];
    if (groups.len != tape.nodes.len) return null;
    const node = if (kept != null) animation.nodeOf(tape, key) orelse return null else element.node;
    if (animation.isHidden(tape, node) or boxless.wasIn(styles, core, element)) return null;
    const group = core.groups.get(groups[node]);
    var before: Style = try .declared(arena, tape, node);
    if (before.lengths) |lengths| try before.setRare(arena, .columns, .of(&lengths.columns));
    // The clips of the render before stay in the tape of this one.
    if (kept != null) for (core.views.items(.tape)[element.view].last_clips.items) |*clip| {
        if (clip.key == key) before.putClip(clip);
    };
    if (styles.rules.has_anchors) try before.setRare(arena, .anchoring, anchors.before(&core.views.items(.tape)[element.view], node, key, computed));
    if (styles.motions.value_steps.intersectWith(Stepped.flips).count() != 0) try flips.setBefore(arena, &before, tape, node, computed);
    if (tape.decorOf(node)) |decor| {
        const effect = &tape.decors.items[decor].effect;
        if (effect.images) |images| {
            try before.setBorderImages(arena, images);
            try before.set(arena, .mask_position, .{ .positions = try placesOf(arena, images.mask) });
            try before.set(arena, .object_view_box, .{ .basic_shape = images.view_box });
        }
        if (effect.clip_path) |clip| if (clip.is_clip) try before.set(arena, .clip, .{ .clip_path = clip });
        if (text_decoration.Declared.get(tape, decor)) |entry| {
            try before.set(arena, .text_decoration_thickness, .{ .decoration_thickness = entry.declared.thickness });
            for ([_]Property{ .text_underline_offset, .text_underline_position, .text_decoration_skip_ink }) |property| {
                const line = lineOf(&entry.declared, property);
                if (!isLeft(line)) try before.set(arena, property, line);
            }
        }
    }
    var around: Around = .{ .core = core, .tape = tape, .element = .{ .view = element.view, .node = node }, .line_height = group.line_height, .font = group.font, .spacing = group.spacing };
    return try valuesOf(arena, styles.motions.value_steps, &before, &around);
}

/// Where each of `layers` lies, or where all do.
fn placesOf(arena: Allocator, layers: []const style.Background) Allocator.Error![]const style.paint.AnyPosition {
    const places = try arena.alloc(style.paint.AnyPosition, layers.len);
    for (places, layers) |*place, *layer| place.* = layer.place();
    const is_one = for (places) |place| {
        if (!deep.eql(place, places[0])) break false;
    } else true;
    return if (is_one) places[0..@min(places.len, 1)] else places;
}

/// Steps by `step` what moves the values of the element of `up`, whose style
/// `styled` the cascade just made of the entries `entries`, and gives the style
/// what it shows now, where `need` is what these do to the element. Out of line,
/// as few sheets move them.
pub noinline fn apply(styles: *Styles, core: *const Core, entries: []const u32, up: *Styles.Parent, styled: *state_looks.Styled, step: *const CustomMotions.Step, need: *const Need) Allocator.Error!void {
    // The font size may have failed to compute.
    if (up.failure != null) return;
    const computed = &styled.computed;
    // Most elements move another property here, and no value.
    if (!styles.motions.asks_element and !need.stepping.value_frames) {
        if (!need.stepping.values) return styles.custom_motions.dropValues(core.gpa, step.place.element);
        if (!step.comes and try isStill(styles, up, computed, need.changes)) return;
    }
    const properties = styles.motions.value_steps;
    var scratch = styles.custom_motions.takeScratch(core.gpa);
    defer styles.custom_motions.scratch = scratch.state;
    const arena = scratch.allocator();
    var around: Around = .ofParent(up);
    const own = try valuesOf(arena, properties, computed, &around);
    const shown = try arena.dupe(Value, own);
    const mixer: Mixer = .of(styles, up, computed);
    var held: Stepped.Set = .empty;
    if (step.animations.len != 0) {
        const framed = framedBy(step.animations);
        for (step.animations) |*item| if (flipsAlone(item)) {
            styles.custom_motions.animatedOf(step.place.element, item).?.still = .all;
        };
        var each = properties.iterator();
        for (own, shown) |value, *moved| {
            const property = each.next().?;
            if (framed.contains(property) and try animate(&mixer, core, entries, up, step, property, value, moved)) held.insert(property);
        }
    }
    if (step.transitions.moves.intersectWith(Stepped.valued).count() != 0) {
        try transit(styles, arena, core, entries, up, step, own, &around, computed, held, shown, need.changes);
    } else styles.custom_motions.dropValues(core.gpa, step.place.element);
    var moves_anchor = false;
    var each = properties.iterator();
    for (own, shown) |value, moved| {
        const property = each.next().?;
        if (eql(value, moved)) continue;
        if (Stepped.anchoring.contains(property)) moves_anchor = true;
        try computed.set(up.arena, property, switch (moved) {
            .rule_widths => |widths| .{ .rule_widths = try line_snap.snappedList(up.arena, widths, core.scene.scale) },
            .line => |line| .{ .line = try styles.rules.keepLine(core.gpa, line) },
            .clip_path => |clip| .{ .clip_path = if (clip) |shape| try styles.custom_motions.clips.internCopy(core.gpa, shape.*) else null },
            else => moved,
        });
        switch (moved) {
            .tracks, .track_sizes, .areas, .offset_path, .place, .offset_position => styles.rules.has_moved_lists = true,
            .decoration_thickness, .underline_offset => styles.rules.moving_lines = up.element.node,
            else => {},
        }
    }
    if (moves_anchor) try computed.setRare(up.arena, .anchoring, (try styles.custom_motions.anchorings.internCopy(core.gpa, computed.rare(.anchoring).*)).*);
    // A part of a table that floats is a block (css-display-3 §2.7).
    if (computed.float != .none and computed.display.box().isTablePart()) computed.display = .block;
}

/// Gives each of `shown` that the transitions of `step` move what it is now on
/// its way to that of `own`, but for those of `held`, which start none. Reads what
/// the element had into `arena`.
fn transit(styles: *Styles, arena: Allocator, core: *const Core, entries: []const u32, up: *Styles.Parent, step: *const CustomMotions.Step, own: []const Value, around: *Around, computed: *const Style, held: Stepped.Set, shown: []Value, changes: bool) Allocator.Error!void {
    const place = &step.place;
    const gpa = core.gpa;
    const motions = &styles.custom_motions;
    const properties = styles.motions.value_steps;
    // A `var()` in a transition may name a property that none did before.
    if (motions.values.getPtr(place.element)) |known| if (known.known != own.len) motions.dropValues(gpa, place.element);
    const moving = motions.values.getPtr(place.element) orelse begun: {
        if ((!changes and step.start == null) or styles.resolver.is_passing) return;
        const begun = try begin(styles, arena, core, up.element, place, around, computed);
        if (step.comes) try keepStart(begun, arena, gpa, properties, step, around, computed);
        break :begun begun;
    };
    moving.view = place.view;
    moving.node = place.node;
    moving.stamp = place.stamp;
    const was_moving = moving.isMoving();
    var steps: Steps = .{ .core = core, .up = up, .step = step, .moving = moving, .was_moving = was_moving, .mixer = .of(styles, up, computed), .entries = entries };
    const before = try moving.all(arena, properties);
    // An element that is not drawn, before the change or after it, starts no
    // transition (css-transitions-1 §3), and one that keeps its `display` on the
    // way to `none` is drawn.
    var is_drawn = computed.display != .none;
    var each = properties.iterator();
    if (properties.contains(.display)) for (before, own, shown) |last, end, *value| {
        if (each.next().? != .display) continue;
        const was_drawn = last.display != .none or (was_moving and moving.runOf(.display) != null);
        if (try steps.next(.display, last, end, !was_drawn or held.contains(.display))) |moved| value.* = moved;
        is_drawn = was_drawn and value.display != .none;
        break;
    };
    each = properties.iterator();
    for (before, own, shown) |last, end, *value| {
        const property = each.next().?;
        if (property == .display) continue;
        if (try steps.next(property, last, end, !is_drawn or held.contains(property))) |moved| value.* = moved;
    }
    const is_moving = moving.isMoving();
    motions.under_way += @intFromBool(is_moving);
    motions.under_way -= @intFromBool(was_moving);
    if (!is_moving) moving.runs.clearAndFree(gpa);
    if (!is_moving and !changes) return motions.dropValues(gpa, place.element);
    if (steps.has_changed) try moving.keep(gpa, properties, own);
}

/// The step of the transitions of one element.
const Steps = struct {
    core: *const Core,
    up: *Styles.Parent,
    step: *const CustomMotions.Step,
    moving: *Moving,
    was_moving: bool,
    mixer: Mixer,
    entries: []const u32,
    /// Whether the element's declarations make another value of one.
    has_changed: bool = false,

    /// What `property` shows on its way from `before` to `end`, or null where it
    /// shows `end`, as it does where `is_held` says that nothing moves it.
    fn next(steps: *Steps, property: Property, before: Value, end: Value, is_held: bool) Allocator.Error!?Value {
        const now = steps.step.now;
        const is_same = eql(before, end);
        const was_running = steps.was_moving and steps.moving.runOf(property) != null;
        if (is_same and !was_running) return null;
        // One in a color that moves computes to what it did, and starts none.
        const is_passing = steps.mixer.styles.resolver.is_passing;
        if (!is_same and !is_passing) steps.has_changed = true;
        if (was_running and property.isInherited()) steps.moving.moved = now;
        const change: Change = if (is_held)
            .jumps
        else if (steps.step.transitions.get(property)) |timed|
            if (is_passing or (!is_same and !steps.step.comes and steps.isCarried(property))) .follows else .{ .moves = timed }
        else
            .jumps;
        return steps.moving.step(&steps.mixer, property, before, end, change, now);
    }

    /// Whether the change of `property` comes from something that moves on the
    /// element or around it, as `font_sizes.isCarried` says. A declaration that
    /// reads none of that gives one value wherever they are.
    fn isCarried(steps: *const Steps, property: Property) bool {
        const styles = steps.mixer.styles;
        if (!font_sizes.isCarried(steps.core, &styles.custom_motions, steps.up.element, true, steps.step.now)) return false;
        if (property.isInherited()) return true;
        const winner = Styles.winnerBelow(&styles.rules, steps.entries, property, .highest, null, steps.up) orelse return false;
        return !styles.rules.isFixed(winner.value);
    }
};

/// The properties that keyframes of `animations` declare.
fn framedBy(animations: []const Motions.CustomAnimation) Stepped.Set {
    var framed: Stepped.Set = .empty;
    for (animations) |*item| for (item.steps) |frame| framed.insert(frame.property);
    return framed;
}

/// Gives `shown` the value of `property` that the animations of `step` show over
/// `own`, that of the element of `up`, each over what the one before it does.
/// Returns whether one applies.
fn animate(mixer: *const Mixer, core: *const Core, entries: []const u32, up: *Styles.Parent, step: *const CustomMotions.Step, property: Property, own: Value, shown: *Value) Allocator.Error!bool {
    const styles = mixer.styles;
    var applies = false;
    for (step.animations) |*item| {
        const at = styles.custom_motions.progressOf(step.place.element, item, step.now) orelse continue;
        // The first goes over the element's own, and each over those before it.
        var stops: CustomMotions.Stops(Value) = .{ .own = shown.*, .easing = item.easing };
        for (item.steps) |frame| {
            if (property != frame.property) continue;
            const value = try keyframeValue(styles, core, up, property, frame.value, own) orelse continue;
            // A keyframe gives the text's color, which the element may have
            // left out as it draws no line of its own.
            if (property == .gap_ink) stops.own = value;
            const is_over = (frame.composition orelse item.composition) == .replace;
            stops.add(&frame, if (is_over) value else try mixer.sum(property, shown.*, value));
        }
        const interval = stops.between(at) orelse continue;
        if (font_sizes.isImportant(&styles.rules, entries, property)) return false;
        applies = true;
        const from = interval.from;
        const to = interval.to;
        if (try mixer.isMovable(property, from, to)) {
            shown.* = try mixer.between(property, from, to, interval.fraction);
            continue;
        }
        const is_flipped = isFlippedAt(property, from, to, interval.fraction);
        shown.* = if (is_flipped) to else from;
        if (!Stepped.flips.contains(property)) continue;
        const first, const end = stops.around(at);
        const animated = styles.custom_motions.animatedOf(step.place.element, item).?;
        animated.still = animated.still.both(stillAt(property, from, to, is_flipped, first, end, at));
    }
    return applies;
}

/// Whether every property that the keyframes of `item` declare is one that flips.
fn flipsAlone(item: *const Motions.CustomAnimation) bool {
    if (item.frames.len != 0 or item.steps.len == 0) return false;
    return for (item.steps) |frame| {
        if (!Stepped.flips.contains(frame.property)) break false;
    } else true;
}

/// The progresses around `at` over which a flip of `property` from `from` at the
/// stop `first` to `to` at `end` stays as `is_flipped` says, or none where its
/// easing may turn back.
fn stillAt(property: Property, from: Value, to: Value, is_flipped: bool, first: css.Stop, end: f32, at: f32) CustomMotions.Animated.Still {
    const start = first.offset;
    if (at < start or at >= end) return .none;
    if (eql(from, to)) return .{ .from = start, .to = end };
    switch (first.easing) {
        .linear, .steps => {},
        .bezier => |curve| if (@min(curve.y1, curve.y2) < 0 or @max(curve.y1, curve.y2) > 1) return .none,
        .linear_points, .spring => return .none,
    }
    // Such an easing never falls, so the flip turns once.
    var before: f32 = if (is_flipped) start else at;
    var after: f32 = if (is_flipped) at else end;
    if (is_flipped and isFlippedAt(property, from, to, first.easing.at(0))) return .{ .from = start, .to = end };
    for (0..20) |_| {
        const middle = std.math.lerp(before, after, 0.5);
        const turned = isFlippedAt(property, from, to, first.easing.at((middle - start) / (end - start)));
        if (turned) after = middle else before = middle;
    }
    return if (is_flipped) .{ .from = after, .to = end } else .{ .from = start, .to = before };
}

/// What `value`, which a keyframe declares, gives `property` of the element of
/// `up`, whose own is `own`, or null where it is not valid.
fn keyframeValue(styles: *Styles, core: *const Core, up: *Styles.Parent, property: Property, value: u32, own: Value) Allocator.Error!?Value {
    const read = Styles.valueAt(&styles.rules, value, up) orelse return null;
    const inherits = switch (read) {
        .revert_layer, .revert_rule => return own,
        .inherit => true,
        .unset, .revert => property.isInherited(),
        else => false,
    };
    const passes = inherits and property.isInherited();
    var around: Around = .of(core, up.element, &up.around);
    var frame: Style = .{};
    try frame.set(up.arena, property, if (inherits)
        (if (passes) try valueOf(up.arena, &frame, &around, property) else Styles.inheritedByName(&styles.rules, property, up))
    else if (read == .match_parent and !up.isRoot())
        Styles.matchParent(property, up)
    else if (read.isKeyword())
        Style.initial.get(property)
    else
        read);
    if (styles.rules.has_zoom) {
        const inside = zooming.insideOf(styles, core, up.element);
        // `zooming.enter` took the parent's zoom out of the line height alone.
        try zooming.scaleStyle(up, &frame, if (passes and property != .line_height) inside / (up.zoom orelse 1) else inside);
    }
    return frame.get(property);
}

/// Whether a motion of `property` from `from` to `to`, which has no value between
/// them, shows `to` once it is `t` of the way. One from or to a `display` of
/// `none` shows the other one all the way (css-display-4 §display-animation).
fn isFlippedAt(property: Property, from: Value, to: Value, t: f32) bool {
    if (property == .display) {
        if (from.display == .none) return t > 0;
        if (to.display == .none) return t >= 1;
    }
    return t >= 0.5;
}

/// What it takes to mix two values of an element.
const Mixer = struct {
    styles: *Styles,
    gpa: Allocator,
    /// Where the list of a mix goes.
    arena: Allocator,
    /// The color of a line that names none.
    ink: Color,

    fn of(styles: *Styles, up: *const Styles.Parent, computed: *const Style) Mixer {
        return .{ .styles = styles, .gpa = up.core.gpa, .arena = up.arena, .ink = computed.rare(.gap_rules).gap_ink };
    }

    fn isMovable(mixer: *const Mixer, property: Property, a: Value, b: Value) Allocator.Error!bool {
        return switch (a) {
            .font_palette => true,
            .font_variation_settings => |from| font_mixes.areAlike(mixer.styles, mixer.gpa, from.?.list, b.font_variation_settings.?.list),
            else => isMovableAlone(property, a, b),
        };
    }

    fn between(mixer: *const Mixer, property: Property, a: Value, b: Value, t: f32) Allocator.Error!Value {
        return switch (a) {
            .font_palette => |from| .{ .font_palette = try font_mixes.paletteBetween(mixer.styles, mixer.gpa, from.?, b.font_palette.?, t) },
            .font_variation_settings => |from| .{ .font_variation_settings = .{ .list = try font_mixes.sumOfAxes(mixer.styles, mixer.gpa, from.?.list, 1 - @as(f64, t), b.font_variation_settings.?.list, t) } },
            else => betweenAlone(mixer.arena, property, mixer.ink, a, b, t),
        };
    }

    /// `value` added to the one `under` it, or `value` alone where the two have no
    /// sum (css-values-4 §combining-values).
    fn sum(mixer: *const Mixer, property: Property, under: Value, value: Value) Allocator.Error!Value {
        if (!try mixer.isMovable(property, under, value)) return value;
        return switch (value) {
            .font_variation_settings => |settings| .{ .font_variation_settings = .{ .list = try font_mixes.sumOfAxes(mixer.styles, mixer.gpa, under.font_variation_settings.?.list, 1, settings.?.list, 1) } },
            else => sumAlone(mixer.arena, property, under, value),
        };
    }
};

/// Whether a motion between `a` and `b`, two values of `property`, goes
/// through values of their kind, and not from one to the other half way.
fn isMovableAlone(property: Property, a: Value, b: Value) bool {
    return switch (a) {
        inline .rule_widths, .rule_colors => |from, tag| from.isMovable(&@field(b, @tagName(tag))),
        .rule_inset => |from| from == .distance and b.rule_inset == .distance,
        .color, .weight, .font_stretch, .spacing => true,
        // Zero stands for the `auto` of a count of columns.
        .integer => |from| property != .column_count or (from != 0 and b.integer != 0),
        .ratio => |from| from.is_auto == b.ratio.is_auto and std.math.isNormal(from.ratio) and std.math.isNormal(b.ratio.ratio),
        .distance => |from| from != null and b.distance != null,
        .contained_extent => |from| from.asLength() != null and std.meta.activeTag(from) == b.contained_extent,
        .vertical_align => |from| from.isMovable(b.vertical_align),
        .positions => |from| areAllMovable(from) and areAllMovable(b.positions),
        .clip_path => |from| from != null and b.clip_path != null and from.?.isMovable(b.clip_path.?),
        .basic_shape => |from| from != null and b.basic_shape != null and from.?.isMovable(b.basic_shape.?.*),
        .font_style => |from| !from.?.isItalic() and !b.font_style.?.isItalic(),
        .length => |from| property != .line_height or isHeightMovable(from, b.length),
        .level => |from| from != null and b.level != null,
        .word_spacing => |from| from.?.isMovable() and b.word_spacing.?.isMovable(),
        .text_indent => |from| from.?.isMovable(b.text_indent.?),
        .tab_size => |from| from.?.is_length == b.tab_size.?.is_length,
        .decoration_thickness => |from| areMovable(from.asDistance(), b.decoration_thickness.asDistance()),
        .underline_offset => |from| areMovable(from.?.asDistance(), b.underline_offset.?.asDistance()),
        .font_size_adjust => |from| !from.?.isNone() and from.?.metric == b.font_size_adjust.?.metric,
        .tracks => |from| !from.is_subgrid and !b.tracks.is_subgrid and track_motion.isMovable(from.parts, b.tracks.parts),
        .track_sizes => |from| track_motion.isListMovable(from, b.track_sizes),
        .fit_tolerance => |from| from == .distance and b.fit_tolerance == .distance,
        .offset_path => |from| from != null and b.offset_path != null and from.?.isMovable(b.offset_path.?),
        .place => |from| from != null and b.place != null and from.?.isMovable() and b.place.?.isMovable(),
        .offset_position => |from| from == .at and b.offset_position == .at and from.at.isMovable() and b.offset_position.at.isMovable(),
        .slice => |*from| from.isMovable(&b.slice),
        .image_widths => |from| for (from, b.image_widths) |x, y| {
            if (!x.isMovable(y)) break false;
        } else true,
        else => false,
    };
}

fn areAllMovable(positions: []const style.paint.AnyPosition) bool {
    return for (positions) |position| {
        if (!position.isMovable()) break false;
    } else true;
}

/// Whether `a` and `b`, null for a keyword, are lengths that move into each
/// other.
fn areMovable(a: ?style.paint.AnyDistance, b: ?style.paint.AnyDistance) bool {
    return (a orelse return false).isMovable() and (b orelse return false).isMovable();
}

/// A line height of no height, which the cascade holds as a number since 0 is
/// `normal`.
const no_height: f32 = style.line_height.times(std.math.floatTrueMin(f32));

/// Whether the line heights `a` and `b` are both lengths or both numbers
/// (CSS 2.2 §10.8.1), as one of no height is either.
fn isHeightMovable(a: f32, b: f32) bool {
    if (a == style.line_height.normal or b == style.line_height.normal) return false;
    return a == no_height or b == no_height or style.line_height.isNumber(a) == style.line_height.isNumber(b);
}

/// `height`, a line height that `a` and `b`, two of one kind, gave. None is
/// below zero (css-values-4 §combining-range).
fn heightIn(height: f32, a: f32, b: f32) f32 {
    const is_number = style.line_height.isNumber(if (a == no_height) b else a);
    if (is_number) return @min(height, no_height);
    return if (height > 0) height else no_height;
}

/// Mixes two colors, for `style.gap_rules.List.between`, of which a null one
/// is `ink`.
const Colors = struct {
    ink: Color,

    pub fn mix(colors: Colors, a: ?Color, b: ?Color, t: f32) ?Color {
        if (a == null and b == null) return null;
        return animation.mixColors(a orelse colors.ink, b orelse colors.ink, t);
    }
};

/// The value of `property` `t` of the way from `a` to `b`, which `isMovableAlone`
/// says move into each other, with its list or its function in `arena`. A line
/// of no color is drawn in `ink`. An easing may overshoot, and the value stays
/// in the range of its property (css-values-4 §combining-range).
fn betweenAlone(arena: Allocator, property: Property, ink: Color, a: Value, b: Value, t: f32) Allocator.Error!Value {
    return switch (a) {
        .rule_widths => |from| .{ .rule_widths = try .between(arena, &from, &b.rule_widths, t, style.gap_rules.Widths{}) },
        .rule_colors => |from| .{ .rule_colors = try .between(arena, &from, &b.rule_colors, t, Colors{ .ink = ink }) },
        .rule_inset => |from| .{ .rule_inset = .{ .distance = try style.Calculation.between(arena, from.distance, b.rule_inset.distance, t) } },
        .color => |from| .{ .color = animation.mixColors(from, b.color, t) },
        .length => |from| length: {
            const mixed = std.math.lerp(from, b.length, t);
            break :length .{ .length = if (property == .line_height) heightIn(mixed, from, b.length) else @max(mixed, 0) };
        },
        .integer => |from| .{ .integer = leastOf(property, integerBetween(from, b.integer, t)) },
        .level => |from| .{ .level = leastOf(property, integerBetween(from.?, b.level.?, t)) },
        // Their logarithms mix (css-values-4 §combine-ratio).
        .ratio => |from| .{ .ratio = .{ .ratio = @exp(std.math.lerp(@log(from.ratio), @log(b.ratio.ratio), t)), .is_auto = from.is_auto } },
        .distance => |from| .{ .distance = @max(std.math.lerp(from.?, b.distance.?, t), 0) },
        .contained_extent => |from| .{ .contained_extent = .of(@max(std.math.lerp(from.asLength().?, b.contained_extent.asLength().?, t), 0), from == .auto) },
        .spacing => |from| .{ .spacing = .{
            .horizontal = @max(std.math.lerp(from.horizontal, b.spacing.horizontal, t), 0),
            .vertical = @max(std.math.lerp(from.vertical, b.spacing.vertical, t), 0),
        } },
        .vertical_align => |from| .{ .vertical_align = from.sum(1 - t, b.vertical_align, t) },
        .positions => |from| .{ .positions = try sumOfPositions(arena, from, 1 - t, b.positions, t) },
        .clip_path => |from| .{ .clip_path = try sumOfClips(arena, from.?, 1 - t, b.clip_path.?, t) },
        .basic_shape => |from| .{ .basic_shape = try sumOfShapes(arena, from.?, 1 - t, b.basic_shape.?, t) },
        .weight => |from| .{ .weight = .of(std.math.lerp(from.number(), b.weight.number(), t)) },
        .font_style => |from| .{ .font_style = .ofAngle(std.math.lerp(from.?.angle(), b.font_style.?.angle(), t)) },
        .font_stretch => |from| .{ .font_stretch = .of(std.math.lerp(from.?.percent(), b.font_stretch.?.percent(), t)) },
        .word_spacing => |from| .{ .word_spacing = try style.Calculation.between(arena, from.?, b.word_spacing.?, t) },
        .text_indent => |from| .{ .text_indent = try .sum(arena, from.?, 1 - t, b.text_indent.?, t) },
        .tab_size => |from| .{ .tab_size = .{ .amount = @max(std.math.lerp(from.?.amount, b.tab_size.?.amount, t), 0), .is_length = from.?.is_length } },
        .decoration_thickness => |from| .{ .decoration_thickness = .ofDistance(try style.Calculation.between(arena, from.asDistance().?, b.decoration_thickness.asDistance().?, t)) },
        .underline_offset => |from| .{ .underline_offset = .ofDistance(try style.Calculation.between(arena, from.?.asDistance().?, b.underline_offset.?.asDistance().?, t)) },
        .font_size_adjust => |from| .{ .font_size_adjust = .of(from.?.metric, @max(std.math.lerp(from.?.aspect(), b.font_size_adjust.?.aspect(), t), 0)) },
        .tracks => |from| .{ .tracks = .{ .parts = try track_motion.sum(arena, from.parts, b.tracks.parts, .at(t)) } },
        .track_sizes => |from| .{ .track_sizes = try track_motion.sumOfList(arena, from, b.track_sizes, .at(t)) },
        .fit_tolerance => |from| .{ .fit_tolerance = sumOfTolerances(from.distance, 1 - t, b.fit_tolerance.distance, t) },
        .offset_path => |from| .{ .offset_path = try pathOf(arena, from.?, 1 - t, b.offset_path.?, t) },
        .place => |from| .{ .place = try .sum(arena, from.?, 1 - t, b.place.?, t) },
        .offset_position => |from| .{ .offset_position = .{ .at = try .sum(arena, from.at, 1 - t, b.offset_position.at, t) } },
        .slice => |*from| .{ .slice = from.sum(1 - t, &b.slice, t) },
        .image_widths => |from| .{ .image_widths = try sumOfWidths(arena, from, 1 - t, b.image_widths, t) },
        else => unreachable,
    };
}

fn sumOfTolerances(a: style.Distance, a_weight: f32, b: style.Distance, b_weight: f32) classes.FitTolerance {
    const length: style.Distance = .{ .px = a_weight * a.px + b_weight * b.px, .percent = a_weight * a.percent + b_weight * b.percent };
    // A sum of both is not below zero once it is laid out.
    return .{ .distance = if (length.percent == 0) .pixels(@max(length.px, 0)) else if (length.px == 0) .share(@max(length.percent, 0)) else length };
}

fn pathOf(arena: Allocator, a: *const style.Offset.Path, a_weight: f32, b: *const style.Offset.Path, b_weight: f32) Allocator.Error!*const style.Offset.Path {
    const path = try arena.create(style.Offset.Path);
    path.* = try .sum(arena, a, a_weight, b, b_weight);
    return path;
}

fn sumOfWidths(arena: Allocator, a: classes.ImageWidths, a_weight: f32, b: classes.ImageWidths, b_weight: f32) Allocator.Error!classes.ImageWidths {
    var widths: classes.ImageWidths = undefined;
    for (&widths, a, b) |*width, x, y| width.* = try .sum(arena, x, a_weight, y, b_weight);
    return widths;
}

/// `a` and `b`, two lists of positions, of which each repeats up to the least
/// length that both fill (css-values-4 §combine-repeatable-list).
fn sumOfPositions(arena: Allocator, a: []const style.paint.AnyPosition, a_weight: f32, b: []const style.paint.AnyPosition, b_weight: f32) Allocator.Error![]const style.paint.AnyPosition {
    const first: []const style.paint.AnyPosition = if (a.len != 0) a else &.{.top_left};
    const second: []const style.paint.AnyPosition = if (b.len != 0) b else &.{.top_left};
    const positions = try arena.alloc(style.paint.AnyPosition, std.math.lcm(first.len, second.len));
    for (positions, 0..) |*position, i| position.* = try .sum(arena, first[i % first.len], a_weight, second[i % second.len], b_weight);
    return positions;
}

fn sumOfClips(arena: Allocator, a: *const style.ClipPath, a_weight: f32, b: *const style.ClipPath, b_weight: f32) Allocator.Error!*const style.ClipPath {
    const clip = try arena.create(style.ClipPath);
    clip.* = a.*;
    clip.shape = try .sumIn(arena, &.{ .{ .shape = a.shape.?, .weight = a_weight }, .{ .shape = b.shape.?, .weight = b_weight } });
    // Both measure these from the far side of the box, which adds up only once.
    clip.shape.?.inset.right.percent = a.shape.?.inset.right.percent;
    clip.shape.?.inset.bottom.percent = a.shape.?.inset.bottom.percent;
    return clip;
}

fn sumOfShapes(arena: Allocator, a: *const style.Shape, a_weight: f32, b: *const style.Shape, b_weight: f32) Allocator.Error!*const style.Shape {
    const shape = try arena.create(style.Shape);
    shape.* = try .sumIn(arena, &.{ .{ .shape = a.*, .weight = a_weight }, .{ .shape = b.*, .weight = b_weight } });
    return shape;
}

/// `count`, or the least that `property` takes where that is more.
fn leastOf(property: Property, count: i32) i32 {
    return switch (property) {
        .column_count, .orphans, .widows => @max(count, 1),
        else => count,
    };
}

/// The integer nearest to what is `t` of the way from `a` to `b`, the higher of
/// two that are as near (css-values-4 §combine-integers).
fn integerBetween(a: i32, b: i32, t: f32) i32 {
    const mixed = std.math.lerp(@as(f64, @floatFromInt(a)), @as(f64, @floatFromInt(b)), @as(f64, t));
    return @intFromFloat(std.math.clamp(@floor(mixed + 0.5), std.math.minInt(i32), std.math.maxInt(i32)));
}

/// `value` of `property` added to the one `under` it, which `isMovableAlone`
/// says are of one kind, or `value` where that kind has no sum. What it adds
/// lies in `arena`.
fn sumAlone(arena: Allocator, property: Property, under: Value, value: Value) Allocator.Error!Value {
    return switch (value) {
        .length => |length| .{ .length = if (property == .line_height) heightIn(under.length + length, under.length, length) else under.length + length },
        .integer => |integer| .{ .integer = under.integer +| integer },
        .level => |integer| .{ .level = under.level.? +| integer.? },
        .distance => |length| .{ .distance = under.distance.? + length.? },
        .contained_extent => |extent| .{ .contained_extent = .of(under.contained_extent.asLength().? + extent.asLength().?, extent == .auto) },
        // css-values-4 §combine-ratio gives two no sum, and web-platform-tests
        // adds their logarithms.
        .ratio => |ratio| .{ .ratio = .{ .ratio = under.ratio.ratio * ratio.ratio, .is_auto = ratio.is_auto } },
        .spacing => |spacing| .{ .spacing = .{ .horizontal = under.spacing.horizontal + spacing.horizontal, .vertical = under.spacing.vertical + spacing.vertical } },
        .vertical_align => |raise| .{ .vertical_align = under.vertical_align.sum(1, raise, 1) },
        .positions => |positions| .{ .positions = try sumOfPositions(arena, under.positions, 1, positions, 1) },
        .clip_path => |clip| .{ .clip_path = try sumOfClips(arena, under.clip_path.?, 1, clip.?, 1) },
        .basic_shape => |shape| .{ .basic_shape = try sumOfShapes(arena, under.basic_shape.?, 1, shape.?, 1) },
        .weight => |weight| .{ .weight = .of(under.weight.number() + weight.number()) },
        .font_style => |slant| .{ .font_style = .ofAngle(under.font_style.?.angle() + slant.?.angle()) },
        .font_stretch => |stretch| .{ .font_stretch = .of(under.font_stretch.?.percent() + stretch.?.percent()) },
        .word_spacing => |length| .{ .word_spacing = try added(arena, under.word_spacing.?, length.?) },
        .text_indent => |indent| .{ .text_indent = try .sum(arena, under.text_indent.?, 1, indent.?, 1) },
        .tab_size => |size| .{ .tab_size = .{ .amount = under.tab_size.?.amount + size.?.amount, .is_length = size.?.is_length } },
        .decoration_thickness => |thickness| .{ .decoration_thickness = .ofDistance(try added(arena, under.decoration_thickness.asDistance().?, thickness.asDistance().?)) },
        .underline_offset => |offset| .{ .underline_offset = .ofDistance(try added(arena, under.underline_offset.?.asDistance().?, offset.?.asDistance().?)) },
        .font_size_adjust => |adjust| .{ .font_size_adjust = .of(adjust.?.metric, under.font_size_adjust.?.aspect() + adjust.?.aspect()) },
        .tracks => |tracks| .{ .tracks = .{ .parts = try track_motion.sum(arena, under.tracks.parts, tracks.parts, .added) } },
        .track_sizes => |sizes| .{ .track_sizes = try track_motion.sumOfList(arena, under.track_sizes, sizes, .added) },
        .fit_tolerance => |tolerance| .{ .fit_tolerance = sumOfTolerances(under.fit_tolerance.distance, 1, tolerance.distance, 1) },
        .offset_path => |path| .{ .offset_path = try pathOf(arena, under.offset_path.?, 1, path.?, 1) },
        .place => |place| .{ .place = try .sum(arena, under.place.?, 1, place.?, 1) },
        .offset_position => |start| .{ .offset_position = .{ .at = try .sum(arena, under.offset_position.at, 1, start.at, 1) } },
        .slice => |*slice| .{ .slice = under.slice.sum(1, slice, 1) },
        .image_widths => |widths| .{ .image_widths = try sumOfWidths(arena, under.image_widths, 1, widths, 1) },
        else => value,
    };
}

fn added(arena: Allocator, a: style.paint.AnyDistance, b: style.paint.AnyDistance) Allocator.Error!style.paint.AnyDistance {
    return style.Calculation.sum(arena, &.{ .{ .of = a }, .{ .of = b } });
}

/// The kinds of values that the properties of `Stepped.valued` take.
const kinds: std.EnumSet(std.meta.Tag(Value)) = found: {
    @setEvalBranchQuota(50_000);
    var set: std.EnumSet(std.meta.Tag(Value)) = .empty;
    var each = Stepped.valued.iterator();
    while (each.next()) |property| set.insert(Style.initial.get(property));
    break :found set;
};

/// `value` with what it points at copied into `arena`.
fn dupe(arena: Allocator, value: Value) Allocator.Error!Value {
    @setEvalBranchQuota(20_000);
    return switch (value) {
        inline else => |held, tag| if (comptime kinds.contains(tag)) @unionInit(Value, @tagName(tag), try deep.dupe(arena, held)) else unreachable,
    };
}

/// Whether `a` and `b`, two values of one property, hold the same.
fn eql(a: Value, b: Value) bool {
    @setEvalBranchQuota(20_000);
    return switch (a) {
        inline else => |held, tag| if (comptime kinds.contains(tag)) deep.eql(held, @field(b, @tagName(tag))) else unreachable,
    };
}

/// Adds to `styles.stated` each element whose transition moves a value, for
/// `Styles.settle` to compute again. An element that went ends its transitions.
pub noinline fn reach(styles: *Styles, core: *const Core) Allocator.Error!void {
    const motions = &styles.custom_motions;
    var i = motions.values.count();
    while (i > 0) {
        i -= 1;
        const moving = &motions.values.values()[i];
        if (!moving.isMoving() or moving.isResting(core.scene.animations.now)) continue;
        const key = motions.values.keys()[i];
        const element = Styles.movingElement(core, key, moving.view, moving.node) orelse {
            motions.dropValues(core.gpa, key);
            continue;
        };
        try font_sizes.state(styles, core, element);
    }
}

test "a line height moves among those of its kind, and shows none below zero as `normal`" {
    const number = style.line_height.times;
    for ([_]struct { f32, f32, f32, ?f32 }{
        .{ 10, 20, 0.5, 15 },
        .{ number(1), number(2), 0.5, number(1.5) },
        .{ no_height, 20, 0.5, 10 },
        .{ no_height, number(2), 0.5, number(1) },
        .{ 10, 20, -2, no_height },
        .{ number(1), number(2), -2, no_height },
        .{ 10, number(2), 0.5, null },
        .{ style.line_height.normal, 20, 0.5, null },
    }) |case| {
        const from, const to, const t, const expected = case;
        try std.testing.expectEqual(expected != null, isMovableAlone(.line_height, .{ .length = from }, .{ .length = to }));
        if (expected) |height| try std.testing.expectEqual(height, (try betweenAlone(std.testing.failing_allocator, .line_height, .rgb(0), .{ .length = from }, .{ .length = to }, t)).length);
    }
}

test integerBetween {
    try std.testing.expectEqual(2, integerBetween(1, 2, 0.5));
    try std.testing.expectEqual(-1, integerBetween(-2, -1, 0.5));
    try std.testing.expectEqual(1, integerBetween(1, 2, 0.49));
    try std.testing.expectEqual(std.math.maxInt(i32), integerBetween(0, std.math.maxInt(i32), 1.5));
}
