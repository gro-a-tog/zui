//! The elements that make no box, on which nothing moves: a `display` of `none`
//! ends the animations and the transitions of an element and of all inside it, and
//! what moves there starts anew once it has a box again (css-animations-1
//! §animations, css-transitions-1 §starting). `animation` finds them inside one view
//! by itself. This finds them for what the cascade moves, and for the views mounted
//! inside such an element.

const std = @import("std");
const Allocator = std.mem.Allocator;
const animation = @import("../../animation.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const Motions = @import("../Motions.zig");
const tree = @import("../tree.zig");
const Customs = @import("Customs.zig");
const Rules = @import("Rules.zig");
const starting = @import("starting.zig");
const Style = @import("Style.zig");
const Styles = @import("Styles.zig");

/// What `Styles` keeps from one restyle to the next.
pub const Kept = struct {
    /// The elements that the last restyle of their view left with a `display` of
    /// `none`, each with the key of the view, in a sheet that `moves_in_cascade`.
    elements: std.array_hash_map.Auto(Tape.Key, Tape.Key) = .empty,
    /// The views whose slot got a box again in the pass `came_at`.
    came: std.array_hash_map.Auto(Tape.Key, void) = .empty,
    /// The element whose `display` the restyle of it alone under way takes away or
    /// gives, or that is to start anew after it.
    turned: ?tree.Element = null,
    came_at: u32 = 0,
    /// How many views have a tape that `is_boxless`.
    views: u32 = 0,
    /// Whether the sheet may hide a view, or hide what the cascade moves.
    is_active: bool = false,
    /// Whether the cascade moves something, or has a starting style.
    moves_in_cascade: bool = false,
    /// Whether the sheet may give an element a `display` of `none`.
    hides: bool = false,

    pub fn deinit(kept: *Kept, gpa: Allocator) void {
        kept.elements.deinit(gpa);
        kept.came.deinit(gpa);
        kept.* = undefined;
    }

    /// Whether a restyle of the whole view that `tape` declares may find that an
    /// element has no box, or has one again.
    pub inline fn mayTurn(kept: *const Kept, tape: *const Tape) bool {
        return kept.hides or tape.mayHide() or kept.views != 0 or kept.elements.count() != 0;
    }

    /// Forgets the elements of the view whose key is `view`.
    fn forgetElements(kept: *Kept, view: Tape.Key) void {
        var i = kept.elements.count();
        while (i > 0) {
            i -= 1;
            if (kept.elements.values()[i] == view) kept.elements.swapRemoveAt(i);
        }
    }
};

/// Notes what the sheet of `styles` asks of it.
pub fn noteSheet(styles: *Styles) void {
    const kept = &styles.boxless;
    kept.moves_in_cascade = styles.moves_customs or styles.motions.custom_frames.len != 0 or styles.motions.stepping.len != 0 or
        styles.rules.features.contains(.starting_styles);
    kept.hides = hides(&styles.rules);
    kept.is_active = kept.moves_in_cascade or kept.hides;
    if (kept.is_active) styles.rules.hands_to_views = true;
}

/// Whether `rules` may give an element a `display` of `none`.
fn hides(rules: *const Rules) bool {
    if (!rules.sets.contains(.display)) return false;
    for (rules.values) |*value| {
        if (value.* == .display and value.display == .none) return true;
    }
    return for (rules.contextual) |*contextual| {
        if (contextual.property == .display) break true;
    } else false;
}

/// Finds what makes no box in the tapes as the sheet before left them, before a new
/// one restyles every view.
pub noinline fn begin(styles: *Styles, core: *Core) Allocator.Error!void {
    forget(styles, core);
    const kept = &styles.boxless;
    if (!kept.is_active) return;
    const views = core.views.slice();
    for (views.items(.tape), 0..) |*tape, row| {
        if (tape.nodes.len != 0 and kept.moves_in_cascade) try noteElements(styles, core, @intCast(row));
    }
    markInside(kept, core, Core.root);
}

fn markInside(kept: *Kept, core: *Core, row: u32) void {
    const views = core.views.slice();
    const tape = &views.items(.tape)[row];
    for (views.items(.children)[row].items) |child| {
        const slot = views.items(.slot)[child];
        const is_boxless = slot < tape.nodes.len and animation.isHidden(tape, slot);
        views.items(.tape)[child].lasting.is_boxless = is_boxless;
        kept.views += @intFromBool(is_boxless);
        markInside(kept, core, child);
    }
}

/// Forgets which elements and which views make no box.
pub fn forget(styles: *Styles, core: *Core) void {
    const kept = &styles.boxless;
    kept.elements.clearRetainingCapacity();
    kept.came.clearRetainingCapacity();
    kept.turned = null;
    if (kept.views == 0) return;
    for (core.views.items(.tape)) |*tape| tape.lasting.is_boxless = false;
    kept.views = 0;
}

/// Forgets the view at `row`, which was destroyed.
pub fn forgetView(styles: *Styles, core: *const Core, row: u32) void {
    const kept = &styles.boxless;
    if (kept.elements.count() != 0) kept.forgetElements(core.views.items(.key)[row]);
    const tape = &core.views.items(.tape)[row];
    kept.views -= @intFromBool(tape.lasting.is_boxless);
    tape.lasting.is_boxless = false;
}

fn noteElements(styles: *Styles, core: *const Core, row: u32) Allocator.Error!void {
    const tape = &core.views.items(.tape)[row];
    if (!tape.lasting.may_hide) return;
    const keys = tape.nodes.items(.key);
    for (tape.rare_layouts.items) |*record| {
        if (record.display == .none) try styles.boxless.elements.put(core.gpa, keys[record.node], core.views.items(.key)[row]);
    }
}

/// Whether an element around `element` makes no box now, where a restyle of the
/// whole view wrote those before it in the tape.
pub fn isInside(core: *const Core, element: tree.Element) bool {
    const tape = &core.views.items(.tape)[element.view];
    if (!tape.mayHide()) return false;
    if (tape.lasting.is_boxless) return true;
    const parents = tape.nodes.items(.parent);
    var at = element.node;
    while (parents[at] != at) {
        at = parents[at];
        if (tape.hasNoDisplay(at)) return true;
    }
    return false;
}

/// Whether `element`, whose declarations make `computed`, makes no box now.
pub fn makesNone(core: *const Core, element: tree.Element, computed: *const Style) bool {
    return computed.display == .none or isInside(core, element);
}

/// `makesNone` for an element that no transition of its `display` may show on.
pub fn staysNone(styles: *const Styles, core: *const Core, element: tree.Element, computed: *const Style) bool {
    if (!makesNone(core, element, computed)) return false;
    return !styles.motions.value_steps.contains(.display) or isInside(core, element) or wasIn(styles, core, element);
}

/// Whether `element`, or one around it, made no box before the restyle under way, in
/// a sheet that `Kept.moves_in_cascade`.
pub fn wasIn(styles: *const Styles, core: *const Core, element: tree.Element) bool {
    const kept = &styles.boxless;
    const tape = &core.views.items(.tape)[element.view];
    if (tape.lasting.is_boxless) return true;
    if (kept.came.count() != 0 and kept.came_at == styles.pass and kept.came.contains(core.views.items(.key)[element.view])) return true;
    if (kept.elements.count() == 0) return false;
    const keys = tape.nodes.items(.key);
    const parents = tape.nodes.items(.parent);
    var at = element.node;
    while (!kept.elements.contains(keys[at])) : (at = parents[at]) if (parents[at] == at) return false;
    return true;
}

/// Whether `element`, whose declarations `built` move something, makes no box, before
/// the cascade computed its style of `entries` and of its custom properties `customs`.
pub noinline fn isHiding(styles: *Styles, core: *const Core, element: tree.Element, entries: []const u32, customs: Customs.Map, built: *const Motions.Built) Allocator.Error!bool {
    if (!styles.boxless.hides and !core.views.items(.tape)[element.view].mayHide()) return false;
    if (isInside(core, element)) return true;
    var up: Styles.Parent = .init(styles, core, element, .{}, customs);
    const has_none = try starting.takesDisplay(&styles.rules, entries, &up) orelse
        (core.views.items(.tape)[element.view].lasting.may_hide and styles.declaresNoDisplay(core, element));
    if (!has_none or isLeaving(styles, core, element, built)) return false;
    try noteGone(styles, core, element);
    return true;
}

/// Notes that `element` has no box from this restyle on, so that no other in the
/// same pass, whose tape still has one, finds one to leave.
pub fn noteGone(styles: *Styles, core: *const Core, element: tree.Element) Allocator.Error!void {
    const views = core.views.slice();
    try styles.boxless.elements.put(core.gpa, views.items(.tape)[element.view].nodes.items(.key)[element.node], views.items(.key)[element.view]);
}

/// Whether `element`, which computes to a `display` of `none`, keeps its box while a
/// transition takes it there (css-display-4 §display-animation).
pub fn isLeaving(styles: *const Styles, core: *const Core, element: tree.Element, built: *const Motions.Built) bool {
    const key = core.views.items(.tape)[element.view].nodes.items(.key)[element.node];
    if (styles.custom_motions.values.getPtr(key)) |moving| if (moving.runOf(.display)) |at| {
        return !moving.runs.items[at].transition.isDone(core.scene.animations.now);
    };
    return styles.motions.stepTransitionsOf(built).get(.display) != null and !wasIn(styles, core, element);
}

/// Follows a restyle of the whole view at `row`: keeps which of its elements make no
/// box, and turns the views mounted in it.
pub noinline fn endView(styles: *Styles, core: *Core, row: u32) Allocator.Error!void {
    const kept = &styles.boxless;
    if (kept.moves_in_cascade) {
        if (kept.elements.count() != 0) kept.forgetElements(core.views.items(.key)[row]);
        try noteElements(styles, core, row);
    }
    try turnViews(styles, core, row);
}

/// Notes that the restyle of `element` alone under way takes its `display` away or
/// gives it one, or that it starts anew, for `follow`.
pub fn turn(styles: *Styles, element: tree.Element) void {
    styles.boxless.turned = element;
    styles.rules.reaches_inside = true;
}

/// Follows a restyle of `element` alone after `turn`: ends what moves inside one that
/// lost its box, and starts anew what moves inside one that has one again.
pub noinline fn follow(styles: *Styles, core: *Core, element: tree.Element) Allocator.Error!void {
    const gpa = core.gpa;
    const kept = &styles.boxless;
    const tape = &core.views.items(.tape)[element.view];
    if (element.node >= tape.nodes.len or styles.isRestyled(element.view)) return;
    if (!kept.moves_in_cascade) return turnViews(styles, core, element.view);
    const keys = tape.nodes.items(.key);
    const end = tape.nodes.items(.end)[element.node];
    if (tape.hasNoDisplay(element.node)) {
        for (keys[element.node + 1 .. end]) |key| styles.custom_motions.dropElement(gpa, &styles.customs, key);
        try kept.elements.put(gpa, keys[element.node], core.views.items(.key)[element.view]);
        return turnViews(styles, core, element.view);
    }
    const starts = styles.rules.features.contains(.starting_styles);
    if (starts) try starting.noteCame(styles, core, element);
    for (element.node + 1..end) |node| {
        const inside: tree.Element = .{ .view = element.view, .node = @intCast(node) };
        switch (tape.nodes.items(.kind)[node]) {
            .text, .icon => continue,
            .box, .slot => {
                if (starts) try starting.noteCame(styles, core, inside);
                if (mayMove(styles, inside)) try styles.restyleElement(core, inside);
            },
        }
        // `endView` kept what makes no box now.
        if (styles.isRestyled(element.view)) return;
    }
    _ = kept.elements.swapRemove(keys[element.node]);
    try turnViews(styles, core, element.view);
}

/// Whether the cascade may move something of `element`, or start it from a style.
fn mayMove(styles: *const Styles, element: tree.Element) bool {
    const entries = styles.matched.rulesOf(element);
    return entries.len != 0 and (styles.moves_customs or styles.motions.movesStepped(&styles.rules, entries) or starting.isMatched(styles, element));
}

/// Has each view mounted in the one at `row` whose slot lost its box, or has one
/// again, end what moves in it or start it anew.
fn turnViews(styles: *Styles, core: *Core, row: u32) Allocator.Error!void {
    const views = core.views.slice();
    const tape = &views.items(.tape)[row];
    if (styles.boxless.views == 0 and !tape.mayHide()) return;
    for (views.items(.children)[row].items) |child| {
        const is_boxless = animation.isHidden(tape, views.items(.slot)[child]);
        if (is_boxless == views.items(.tape)[child].lasting.is_boxless) continue;
        if (is_boxless) try hide(styles, core, child) else try show(styles, core, child);
    }
}

/// Ends what moves in the view at `row` and in those mounted in it.
fn hide(styles: *Styles, core: *Core, row: u32) Allocator.Error!void {
    const views = core.views.slice();
    const tape = &views.items(.tape)[row];
    if (tape.lasting.is_boxless) return;
    tape.lasting.is_boxless = true;
    styles.boxless.views += 1;
    // The restyle that follows a body restores nothing, as the body declared anew.
    if (!styles.hasRun(core, row)) try styles.restoreMotions(core, row, null);
    try animation.note(&core.scene.animations, core.gpa, row);
    const key = views.items(.key)[row];
    styles.custom_motions.dropView(core.gpa, &styles.customs, key);
    styles.live_readers.dropView(key);
    for (views.items(.children)[row].items) |child| try hide(styles, core, child);
}

/// Restyles the view at `row`, whose slot has a box again, so that what moves in it
/// starts as in a new one.
fn show(styles: *Styles, core: *Core, row: u32) Allocator.Error!void {
    const kept = &styles.boxless;
    const views = core.views.slice();
    views.items(.tape)[row].lasting.is_boxless = false;
    kept.views -= 1;
    if (kept.came_at != styles.pass) kept.came.clearRetainingCapacity();
    kept.came_at = styles.pass;
    try kept.came.put(core.gpa, views.items(.key)[row], {});
    try animation.note(&core.scene.animations, core.gpa, row);
    // The restyle that follows a body reaches the views mounted in it.
    if (!styles.hasRun(core, row)) try styles.restyleView(core, row);
}
