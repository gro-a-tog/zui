//! The style that the transitions of an element start from where it had none
//! before: its after-change style with the rules inside `@starting-style` applied
//! as well, which inherits from the after-change style of the element around it
//! (css-transitions-2 §defining-before-change-style). `Styles` asks for it only
//! where such a rule matches the element.

const std = @import("std");
const Allocator = std.mem.Allocator;
const animation = @import("../../animation.zig");
const inherit = @import("../../inherit.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const tree = @import("../tree.zig");
const boxless = @import("boxless.zig");
const Customs = @import("Customs.zig");
const Rules = @import("Rules.zig");
const Style = @import("Style.zig");
const Styles = @import("Styles.zig");
const zooming = @import("zoom.zig");

/// The style that an element starts from.
pub const Start = struct {
    /// What the cascade knows of the element there.
    up: Styles.Parent,
    computed: Style,
};

/// What `Styles` keeps from one element of a restyle to the next, and from one
/// restyle to the next.
pub const Kept = struct {
    /// The elements that came since the layout `came_at` or in the one before, each
    /// with that layout, and that a rule inside `@starting-style` matches: for a
    /// restyle of the whole view before the next layout, and for a container whose
    /// size that layout changes.
    came: std.array_hash_map.Auto(Tape.Key, u32) = .empty,
    came_at: u32 = 0,
    /// The view that is restyled whole, whether its body ran since it was last,
    /// and whether `Styles.keys` holds the elements it declared then.
    whole: ?u32 = null,
    has_run: bool = false,
    has_keys: bool = false,
    /// What the element around the last one of `whole` that asked hands down.
    around: ?struct { element: tree.Element, settled: ?Settled } = null,
    /// How many styles that an element starts from the cascade computed.
    count: u32 = 0,
    /// The custom properties that an element starts from in a pass, as its
    /// animations show them.
    shown: ?struct { element: tree.Element, pass: u32, customs: Customs.Map } = null,

    pub fn deinit(kept: *Kept, gpa: Allocator) void {
        kept.came.deinit(gpa);
        kept.* = undefined;
    }
};

/// What an element hands down in its after-change style, which holds no
/// transition (css-transitions-1 §after-change-style).
pub const Settled = struct {
    group: inherit.Group,
    customs: Customs.Map,
    computed: ?*const Style = null,
};

/// Whether `element`, whose style `computed` the cascade just made of the entries
/// `entries`, is rendered and had no style before this restyle, and a rule inside
/// `@starting-style` matches it. Forgets what a motion kept of one that comes.
pub noinline fn comes(styles: *Styles, core: *const Core, element: tree.Element, entries: []const u32, computed: *const Style) Allocator.Error!bool {
    if (!styles.motions.steppingBy(&styles.rules, entries).starts) return false;
    return comesBeside(styles, core, element, computed);
}

/// `comes` for an element whose entries hold such a rule.
pub noinline fn comesBeside(styles: *Styles, core: *const Core, element: tree.Element, computed: *const Style) Allocator.Error!bool {
    const key = core.views.items(.tape)[element.view].nodes.items(.key)[element.node];
    const motions = &styles.custom_motions;
    // This pass restyled it before.
    if (motions.sizes.getPtr(key)) |size| if (size.stamp == styles.pass) return false;
    if (motions.shapes.getPtr(key)) |shape| if (shape.stamp == styles.pass) return false;
    if (motions.values.getPtr(key)) |moving| if (moving.stamp == styles.pass) return false;
    if (computed.display == .none or !try isNew(styles, core, element) or boxless.isInside(core, element)) return false;
    motions.dropSize(key);
    motions.dropShape(core.gpa, key);
    motions.dropValues(core.gpa, key);
    return true;
}

/// Whether `element` had no style before the restyle under way: it was not there,
/// or was not rendered.
fn isNew(styles: *Styles, core: *const Core, element: tree.Element) Allocator.Error!bool {
    const kept = &styles.starting;
    if (kept.whole == element.view and kept.has_run) {
        // `Declared.take` replaces them after the restyle.
        const last = styles.views.items[element.view].declared.elements.items;
        if (last.len == 0) return true;
        if (!kept.has_keys) {
            styles.keys.clearRetainingCapacity();
            try styles.keys.ensureTotalCapacity(core.gpa, @intCast(last.len));
            for (last, 0..) |*record, i| styles.keys.putAssumeCapacity(record.key, @intCast(i));
            kept.has_keys = true;
        }
        if (!styles.keys.contains(core.views.items(.tape)[element.view].nodes.items(.key)[element.node])) return true;
    }
    return boxless.wasIn(styles, core, element);
}

/// Notes that `element` came, if a rule inside `@starting-style` matches it.
pub fn noteCame(styles: *Styles, core: *const Core, element: tree.Element) Allocator.Error!void {
    if (!isMatched(styles, element)) return;
    const kept = &styles.starting;
    const layouts = core.scene.layouts;
    if (kept.came_at != layouts) {
        // A container that the last layout measured may still ask for those that
        // came before it.
        var i = kept.came.count();
        while (i > 0) {
            i -= 1;
            if (kept.came.values()[i] +% 1 != layouts) kept.came.swapRemoveAt(i);
        }
        kept.came_at = layouts;
    }
    try kept.came.put(core.gpa, core.views.items(.tape)[element.view].nodes.items(.key)[element.node], layouts);
}

/// Whether `noteCame` noted `element` since the last layout.
fn hasCome(styles: *const Styles, core: *const Core, element: tree.Element) bool {
    const came = styles.starting.came.get(core.views.items(.tape)[element.view].nodes.items(.key)[element.node]) orelse return false;
    return came == core.scene.layouts;
}

/// Readies `element` for a restyle that a container asks for. One that came in the
/// frame under way comes again, since the style before the frame is what counts
/// (css-transitions-1 §style-change-event).
pub noinline fn comeAgain(styles: *Styles, core: *Core, element: tree.Element) Allocator.Error!void {
    const views = core.views.slice();
    const key = views.items(.tape)[element.view].nodes.items(.key)[element.node];
    const came = styles.starting.came.get(key) orelse return;
    if (came +% 1 != core.scene.layouts) return;
    try styles.boxless.elements.put(core.gpa, key, views.items(.key)[element.view]);
    boxless.turn(styles, element);
    try animation.startAgain(core, element.view, element.node);
}

/// Computes in `start` the style that the element of `up` starts from, whose
/// entries are `entries` over `declared`, or returns false where it has no
/// `display`, from which nothing starts.
pub noinline fn startOf(styles: *Styles, core: *Core, entries: []const u32, declared: *const Style, up: *const Styles.Parent, start: *Start) Allocator.Error!bool {
    styles.starting.count +%= 1;
    start.up = up.*;
    const from = &start.up;
    from.font_size = null;
    from.line_height = null;
    from.own_color = null;
    from.font = null;
    from.upright = .none;
    from.scheme = null;
    const around = try settledAround(styles, core, up.element);
    if (around) |settled| try settle(styles, core, from, settled);
    if (around != null or startsCustoms(&styles.rules, entries)) from.customs = try customsOf(styles, core, up.element, entries);
    // A frame of a live value writes what the element shows.
    styles.live_readers.is_noting = false;
    const root_font = styles.root_font;
    const outside = styles.rules.enterStarting();
    defer {
        styles.rules.leaveStarting(outside);
        styles.root_font = root_font;
    }
    try Styles.cascade(&styles.rules, entries, declared, from, &start.computed);
    if (from.failure) |err| return err;
    Styles.settleFloat(&start.computed);
    return start.computed.display != .none;
}

/// Has the element of `up`, whose own values are not known, inherit from
/// `settled`.
pub fn settle(styles: *const Styles, core: *const Core, up: *Styles.Parent, settled: *const Settled) Allocator.Error!void {
    up.around = core.groups.get(settled.group);
    up.color = up.around.color;
    up.style = if (settled.computed) |computed| computed.* else null;
    if (!styles.rules.has_zoom) return;
    up.zoom = null;
    zooming.enter(up);
    if (up.style) |*around| if (up.zoom.? != 1) try zooming.scaleStyle(up, around, 1 / up.zoom.?);
}

/// What the element around `element` hands down in its after-change style, where a
/// transition moves something that it or one around it shows, and null otherwise.
/// It stands until the next call.
pub fn settledAround(styles: *Styles, core: *Core, element: tree.Element) Allocator.Error!?*const Settled {
    if (styles.custom_motions.under_way == 0) return null;
    const up = tree.parent(core, element) orelse return null;
    const kept = &styles.starting;
    // One that is restyled alone may change what the element around another is.
    if (kept.whole != element.view or kept.around == null or !std.meta.eql(kept.around.?.element, up)) {
        kept.around = null;
        kept.around = .{ .element = up, .settled = if (isMoving(styles, core, up)) try settledOf(styles, core, up) else null };
    }
    return if (kept.around.?.settled) |*settled| settled else null;
}

/// Whether a transition moves something of `element` or of one around it.
fn isMoving(styles: *const Styles, core: *const Core, element: tree.Element) bool {
    const motions = &styles.custom_motions;
    var at: ?tree.Element = element;
    while (at) |one| : (at = tree.parent(core, one)) {
        const key = core.views.items(.tape)[one.view].nodes.items(.key)[one.node];
        if (motions.sizes.getPtr(key)) |size| if (size.transition != null) return true;
        if (motions.shapes.getPtr(key)) |shape| if (shape.isMoving()) return true;
        if (motions.values.getPtr(key)) |moving| if (moving.isMoving()) return true;
        if (motions.transitionsOf(key).len != 0) return true;
    }
    return false;
}

/// What `element` hands down in its after-change style, which the cascade makes
/// again from the outermost element that a transition moves.
fn settledOf(styles: *Styles, core: *Core, element: tree.Element) Allocator.Error!Settled {
    const node = element.node;
    const view = &styles.views.items[element.view];
    if (!isMoving(styles, core, element)) {
        // A view keeps its groups once it is restyled whole.
        const groups = if (styles.starting.whole == element.view) core.restyles.groups.items else view.groups.items;
        return .{ .group = groups[node], .customs = view.customs.items[node] };
    }
    const tape = &core.views.items(.tape)[element.view];
    const arena = styles.rare.allocator();
    const outer: Settled = if (tree.parent(core, element)) |up| try settledOf(styles, core, up) else .{ .group = .defaults, .customs = .empty };
    var entries: std.ArrayList(u32) = .empty;
    for (styles.matched.rulesOf(element)) |entry| {
        if (styles.isApplying(core, element, entry)) try entries.append(arena, entry);
    }
    const found = std.sort.binarySearch(Tape.Inherited, tape.inherited.items, node, Styles.orderInherited);
    const attached: style.Inherited = if (found) |i| tape.inherited.items[i].declared else .{};
    var declared = try styles.bodyDeclared(core, arena, element);
    try Styles.attach(&declared, arena, attached);
    var own: Styles.Own = .init(if (found) |i| tape.inherited.items[i].attached else .empty, view.alignAround(tape, node));
    if (view.flowAround(tape, node)) |flow| own.flow = flow;
    const customs = if (styles.stepsCustoms(tape)) try styles.computeCustoms(core, element, entries.items, outer.customs) else outer.customs;
    var up: Styles.Parent = .init(styles, core, element, .{}, customs);
    up.own = &own;
    try settle(styles, core, &up, &outer);
    const computed = try arena.create(Style);
    const root_font = styles.root_font;
    defer styles.root_font = root_font;
    try Styles.cascade(&styles.rules, entries.items, &declared, &up, computed);
    if (up.failure) |err| return err;
    const handed = try Styles.ownOf(arena, core, element, outer.group, attached, computed);
    return .{
        .group = if (std.meta.eql(handed, style.Inherited{})) outer.group else try core.groups.step(core.gpa, outer.group, handed),
        .customs = customs,
        .computed = computed,
    };
}

/// Whether one of `entries` is of a rule inside `@starting-style` that declares a
/// custom property.
pub fn startsCustoms(rules: *const Rules, entries: []const u32) bool {
    return for (entries) |entry| {
        const rule = rules.index.entries[entry].rule;
        if (rules.starting_rules.isSet(rule) and rules.starting_custom_runs[rule].len() != 0) break true;
    } else false;
}

/// `comes` for the custom properties `customs` of `element`, whose open entries are
/// `entries`, before the cascade computed its style.
pub noinline fn comesWithCustoms(styles: *Styles, core: *const Core, element: tree.Element, entries: []const u32, customs: Customs.Map) Allocator.Error!bool {
    if (!startsCustoms(&styles.rules, entries)) return false;
    const tape = &core.views.items(.tape)[element.view];
    const key = tape.nodes.items(.key)[element.node];
    const motions = &styles.custom_motions;
    if (motions.showed.getPtr(key)) |showed| if (showed.stamp == styles.pass) return false;
    if (!try isNew(styles, core, element) or boxless.isInside(core, element)) return false;
    var up: Styles.Parent = .init(styles, core, element, .{}, customs);
    if (try takesDisplay(&styles.rules, entries, &up) orelse styles.declaresNoDisplay(core, element)) return false;
    motions.dropCustoms(core.gpa, &styles.customs, key);
    return true;
}

/// Whether the rules `entries` give the element of `up` a `display` of `none`, or
/// null where they give it none at all.
pub fn takesDisplay(rules: *const Rules, entries: []const u32, up: *Styles.Parent) Allocator.Error!?bool {
    const winner = Styles.winnerBelow(rules, entries, .display, .highest, null, up) orelse return null;
    const value = Styles.resolveFrom(rules, entries, .display, winner.rank, winner.value, &Style.agent, up, .transparent) orelse return null;
    if (up.failure) |err| return err;
    return value == .display and value.display == .none;
}

/// Whether the element of `up`, whose entries are `entries`, has no `display` in the
/// style it starts from, from which nothing starts.
pub noinline fn isHiding(rules: *Rules, entries: []const u32, up: *const Styles.Parent) Allocator.Error!bool {
    var from = up.*;
    const outside = rules.enterStarting();
    defer rules.leaveStarting(outside);
    return try takesDisplay(rules, entries, &from) orelse false;
}

/// Whether a rule of the sheet inside `@starting-style` declares `display`.
pub fn declaresDisplay(rules: *const Rules) bool {
    var starting = rules.starting_rules.iterator(.{});
    while (starting.next()) |rule| {
        const run = rules.starting_runs[rule];
        for (rules.applications[run.start..run.end]) |application| {
            if (application.property == .display) return true;
        }
    }
    return false;
}

/// The custom properties that `element` starts from, whose open entries are
/// `entries`, in the place of what `Styles.computeCustoms` left of the element.
pub fn customsOf(styles: *Styles, core: *Core, element: tree.Element, entries: []const u32) Allocator.Error!Customs.Map {
    if (styles.starting.shown) |*shown| if (shown.pass == styles.pass and std.meta.eql(shown.element, element)) return shown.customs;
    const outer = try customsAround(styles, core, element);
    const outside = styles.rules.enterStarting();
    defer styles.rules.leaveStarting(outside);
    return styles.computeCustoms(core, element, entries, outer);
}

/// `customsOf` for the transitions of custom properties of an element that inherits
/// `outer`, with one that it inherits as it is there, so that none starts for it, or
/// `target`, where it ends, if it starts with no `display`.
pub fn customsBefore(styles: *Styles, core: *Core, element: tree.Element, entries: []const u32, outer: Customs.Map, target: Customs.Map) Allocator.Error!Customs.Map {
    const around = try customsAround(styles, core, element);
    const outside = styles.rules.enterStarting();
    defer styles.rules.leaveStarting(outside);
    const map = try styles.computeCustoms(core, element, entries, around);
    var up: Styles.Parent = .init(styles, core, element, .{}, map);
    if (try takesDisplay(&styles.rules, entries, &up) orelse false) return target;
    if (around == outer) return map;
    if (!styles.has_own_customs) _ = try styles.gatherCustoms(core, element, around);
    for (styles.own_customs.items) |*own| own.value = for (styles.customs.get(map)) |property| {
        if (Customs.eqlName(property.name, own.name)) break property.value;
    } else null;
    return styles.customs.step(core.gpa, styles.rules.sheet.source, outer, styles.own_customs.items);
}

/// Has `customsOf` give for `element`, whose open entries are `entries`, what its
/// animations show beside what its rules declare.
pub noinline fn noteShown(styles: *Styles, core: *Core, element: tree.Element, entries: []const u32) Allocator.Error!void {
    if (!startsCustoms(&styles.rules, entries)) return;
    const shown = styles.custom_motions.shown.items;
    for (shown) |*one| {
        if (one.is_animated) break;
    } else return;
    const outer = try customsAround(styles, core, element);
    const outside = styles.rules.enterStarting();
    defer styles.rules.leaveStarting(outside);
    _ = try styles.computeCustoms(core, element, entries, outer);
    if (!styles.has_own_customs) _ = try styles.gatherCustoms(core, element, outer);
    for (shown) |*one| if (one.is_animated) try styles.showCustom(core.gpa, one);
    const map = try styles.customs.step(core.gpa, styles.rules.sheet.source, outer, styles.own_customs.items);
    styles.starting.shown = .{ .element = element, .pass = styles.pass, .customs = map };
}

/// The custom properties that `element` inherits from the after-change style of the
/// one around it.
fn customsAround(styles: *Styles, core: *Core, element: tree.Element) Allocator.Error!Customs.Map {
    if (try settledAround(styles, core, element)) |settled| return settled.customs;
    const view = &styles.views.items[element.view];
    const up = core.views.items(.tape)[element.view].nodes.items(.parent)[element.node];
    return if (up == element.node) view.handed_customs else view.customs.items[up];
}

/// Readies `styles` for a restyle of the whole view at `row`.
pub fn beginView(styles: *Styles, core: *const Core, row: u32) void {
    const kept = &styles.starting;
    kept.whole = row;
    kept.around = null;
    kept.has_run = styles.views.items[row].renders != core.views.items(.renders)[row];
    kept.has_keys = false;
}

/// Ends what `beginView` began, and leaves no element that had a style before to
/// start what `animation` moves from its starting style.
pub fn endView(styles: *Styles, core: *const Core, row: u32) Allocator.Error!void {
    const kept = &styles.starting;
    for (styles.views.items[row].motions.items) |*declared| {
        const element: tree.Element = .{ .view = row, .node = declared.node };
        if (declared.starting != null and !hasCome(styles, core, element) and !try isNew(styles, core, element)) declared.starting = null;
    }
    if (styles.rules.gates.has_container) for (styles.views.items[row].queried.items) |record| {
        const element: tree.Element = .{ .view = row, .node = record.node };
        if (try isNew(styles, core, element)) try noteCame(styles, core, element);
    };
    kept.whole = null;
    kept.around = null;
}

/// Whether a rule inside `@starting-style` matches `element`.
pub fn isMatched(styles: *const Styles, element: tree.Element) bool {
    const rules = &styles.rules;
    return for (styles.matched.rulesOf(element)) |entry| {
        if (rules.starting_rules.isSet(rules.index.entries[entry].rule)) break true;
    } else false;
}
