//! What a window keeps to style itself from a sheet read at run time: the
//! sheet's `Rules`, the rules that match each element, and what each
//! element the sheet restyled declared itself, so that another sheet
//! restyles it with no body.
//!
//! `restyle` runs in each frame that runs bodies, after them and before
//! layout, so a frame that runs none, such as a scroll, does no work for a
//! sheet. It finds again the rules of the views whose bodies ran, through
//! `match.Matched`, and restyles their elements in declaration order, each
//! after its parent. A view whose body did not run keeps its styles, as it
//! keeps its tape. A new sheet restyles every view at once, between frames,
//! and a view that the new sheet styles as the old one did is not laid out
//! again.
//!
//! Restyling an element applies the declarations of its rules over what
//! it declared, each property taken from the declaration of the largest
//! `Rules.Rank`, which sorts nothing (css-cascade-5 §cascade-sort). Before
//! it writes the element's columns it keeps what they held, which is what
//! the body declared, and puts it back before the next sheet applies. The
//! fields an element declares in Zig are its element-attached declarations
//! (§style-attr): a field that differs from zui's default is one the
//! element set, and a field equal to its default is one it left, so an
//! element cannot set a field to its default over a sheet's rule.
//!
//! Inherited properties reach descendants through the text scopes of
//! `Ui.styleText` until lane css-inherit replaces them. Until then:
//!
//!   - `color` reaches the texts declared inside the element, in its own
//!     view, that take their color from around them and have no element
//!     nearer to them that sets one, by a sheet or by `Ui.styleText`. A
//!     text or an icon that sets its color itself keeps it. A view mounted
//!     inside the element keeps what its slot handed it.
//!   - `font-size`, `font-weight` and `line-height` are computed for the
//!     element alone: the tape does not keep which texts set them
//!     themselves, so no text takes them from a sheet yet.
//!   - `inherit`, `revert` and `unset` of an inherited property leave what
//!     the text scopes hand down, which is what an element that no rule
//!     names inherits.
//!
//! A view whose body did not run keeps its rules when an element in a view
//! above it changed what it declares. Which views such a change reaches is
//! what lane css-invalidate decides.
//!
//! Modelled on `match.Matched`, whose lists keep their capacity between
//! frames as `std.ArrayList.clearRetainingCapacity` lets them, so that a
//! steady frame allocates nothing here.

const std = @import("std");
const Allocator = std.mem.Allocator;
const animation = @import("../../animation.zig");
const Diagnostics = @import("../Diagnostics.zig");
const Matched = @import("../match/Matched.zig");
const Motions = @import("../Motions.zig");
const tree = @import("../tree.zig");
const Sheet = @import("../Sheet.zig");
const Rules = @import("Rules.zig");
const Style = @import("Style.zig");
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const Color = geometry.Color;
const Styles = @This();

rules: Rules,
/// What the sheet says of transitions and animations.
motions: Motions,
matched: Matched = .{},
/// By view, as an index into the window's views.
views: std.ArrayList(View) = .empty,
/// For each element of the view being restyled, the nearest element at or
/// around it, in that view, whose color a sheet sets.
colors: std.ArrayList(Inherited) = .empty,
/// What restyling did since `stats` was last set to zero.
stats: Stats = .{},

pub const View = struct {
    /// The view's `renders` when its elements were last restyled, or null
    /// for a row never restyled or whose view was destroyed since.
    renders: ?u32 = null,
    /// What the elements the sheet restyled declared, in declaration order.
    saved: std.ArrayList(Saved) = .empty,
    /// What the texts and icons that took a sheet's color declared, in
    /// declaration order.
    saved_colors: std.ArrayList(SavedColor) = .empty,
    /// The lists of the restyle before, which a restyle with no body reads
    /// what the elements declared from, as a tape keeps `last_texts`.
    last_saved: std.ArrayList(Saved) = .empty,
    last_colors: std.ArrayList(SavedColor) = .empty,
    /// The transitions and animations the sheet gives the view's elements,
    /// which `animation` reads beside what their bodies declare.
    motions: std.ArrayList(animation.Declared) = .empty,

    fn deinit(view: *View, gpa: Allocator) void {
        view.motions.deinit(gpa);
        view.saved.deinit(gpa);
        view.saved_colors.deinit(gpa);
        view.last_saved.deinit(gpa);
        view.last_colors.deinit(gpa);
    }

    /// Makes the lists of this restyle those of the restyle before, and
    /// empties them. Empties both when the view's body ran, since its tape
    /// holds what it declared.
    fn turn(view: *View, has_run: bool) void {
        std.mem.swap(std.ArrayList(Saved), &view.saved, &view.last_saved);
        std.mem.swap(std.ArrayList(SavedColor), &view.saved_colors, &view.last_colors);
        view.saved.clearRetainingCapacity();
        view.saved_colors.clearRetainingCapacity();
        if (has_run) {
            view.last_saved.clearRetainingCapacity();
            view.last_colors.clearRetainingCapacity();
        }
    }
};

/// What an element's columns and decor held before a sheet restyled it,
/// which is what its body declared.
pub const Saved = struct {
    node: u32,
    layout: Tape.Layout,
    paint: Tape.Paint,
    /// Its decor, or null when it declared none.
    decor: ?Tape.Decor,

    fn style(saved: *const Saved) Style {
        return .fromColumns(saved.layout, saved.paint, saved.decor);
    }
};

/// What a text or an icon declared of its color before a sheet colored it.
pub const SavedColor = struct {
    /// The element, as an index into the tape's `nodes`.
    node: u32,
    color: Color,
    color_source: u32,
};

/// The nearest element whose color a sheet sets, as an index into the
/// view's tape, or `none`.
pub const Inherited = struct {
    node: u32 = none,
    color: Color = .transparent,
    /// Whether the declaration that set it is important, which wins over
    /// what the element sets with `Ui.styleText`.
    is_important: bool = false,

    pub const none = std.math.maxInt(u32);
};

pub const Error = Allocator.Error || Sheet.Error;

/// What restyling did.
pub const Stats = struct {
    /// Views whose elements were restyled.
    views: u32 = 0,
    /// Elements whose rules were applied.
    elements: u64 = 0,
    /// Elements whose columns a sheet changed.
    changed: u64 = 0,
};

/// Creates the styles of a window from `source`. On `error.ParseCss`,
/// `diagnostics` says why.
pub fn create(gpa: Allocator, source: []const u8, diagnostics: ?*Diagnostics) Error!*Styles {
    const styles = try gpa.create(Styles);
    errdefer gpa.destroy(styles);
    styles.* = .{ .rules = undefined, .motions = undefined };
    try styles.rules.init(gpa, source, diagnostics);
    errdefer styles.rules.deinit(gpa);
    styles.motions = try .init(gpa, &styles.rules);
    return styles;
}

pub fn destroy(styles: *Styles, gpa: Allocator) void {
    for (styles.views.items) |*view| view.deinit(gpa);
    styles.views.deinit(gpa);
    styles.colors.deinit(gpa);
    styles.matched.deinit(gpa);
    styles.motions.deinit(gpa);
    styles.rules.deinit(gpa);
    gpa.destroy(styles);
}

/// Styles `core` from `source`, or from no sheet when it is null, and marks
/// what changed for the next frame to lay out. A sheet that does not parse
/// changes nothing, and `diagnostics` says why. A new sheet restyles every
/// view and runs no body. What its elements show of a transition or an
/// animation is put back to what they declared before it restyles them,
/// and taken in after, so that a value the new sheet changes starts its
/// transition.
pub fn setSheet(core: *Core, source: ?[]const u8, diagnostics: ?*Diagnostics) Error!void {
    animation.restoreDeclared(core);
    try replaceSheet(core, source, diagnostics);
    try animation.takeDeclared(core, true);
}

fn replaceSheet(core: *Core, source: ?[]const u8, diagnostics: ?*Diagnostics) Error!void {
    const gpa = core.gpa;
    const text = source orelse {
        const styles = core.styles orelse return;
        styles.restoreAll(core);
        styles.destroy(gpa);
        core.styles = null;
        return;
    };
    const styles = core.styles orelse {
        const made = try create(gpa, text, diagnostics);
        core.styles = made;
        // Even a sheet that matches nothing takes a frame, so that the
        // caller sees one.
        markLayout(core, Core.root);
        return made.restyle(core);
    };
    var next: Rules = undefined;
    try next.init(gpa, text, diagnostics);
    const next_motions = Motions.init(gpa, &next) catch |err| {
        next.deinit(gpa);
        return err;
    };
    styles.motions.deinit(gpa);
    styles.motions = next_motions;
    styles.rules.deinit(gpa);
    styles.rules = next;
    // The index points at the sheet, which moved with the rest.
    styles.rules.index.sheet = &styles.rules.sheet;
    styles.matched.reset();
    markLayout(core, Core.root);
    try styles.restyle(core);
}

/// What the sheet gives the elements of view `row` that a transition or an
/// animation names, in the order of their elements.
pub fn motionsOf(styles: *const Styles, row: u32) []const animation.Declared {
    if (row >= styles.views.items.len) return &.{};
    return styles.views.items[row].motions.items;
}

/// Forgets what was kept of view `row`, whose view was destroyed. Its tape
/// is empty, and the next view in its row starts from its own body.
pub fn forget(styles: *Styles, row: u32) void {
    styles.matched.forget(row);
    if (row >= styles.views.items.len) return;
    const view = &styles.views.items[row];
    view.renders = null;
    view.turn(true);
    view.motions.clearRetainingCapacity();
}

/// Finds the rules of the views whose bodies ran, or of every view after a
/// new sheet, and restyles their elements. Marks for layout each view a
/// sheet restyled differently than before, and the views around it.
pub fn restyle(styles: *Styles, core: *Core) Allocator.Error!void {
    try styles.matched.refresh(core.gpa, core, &styles.rules.index);
    for (styles.matched.rematched.items) |row| try styles.restyleView(core, row);
}

/// Restyles every element of view `row` from the rules `matched` keeps.
fn restyleView(styles: *Styles, core: *Core, row: u32) Allocator.Error!void {
    const gpa = core.gpa;
    if (styles.views.items.len <= row) try styles.views.appendNTimes(gpa, .{}, row + 1 - styles.views.items.len);
    const view = &styles.views.items[row];
    const views = core.views.slice();
    const tape = &views.items(.tape)[row];
    const renders = views.items(.renders)[row];
    // A body that ran declared the tape anew. Otherwise the tape holds what
    // the last sheet computed, and the last lists hold what was declared
    // under it.
    view.turn(view.renders != renders);
    view.motions.clearRetainingCapacity();
    view.renders = renders;
    styles.stats.views += 1;

    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const parents = nodes.items(.parent);
    const payloads = nodes.items(.payload);
    try styles.colors.resize(gpa, nodes.len);
    const colors = styles.colors.items;
    var last: usize = 0;
    var last_color: usize = 0;
    var is_changed = false;
    for (0..nodes.len) |i| {
        const node: u32 = @intCast(i);
        const parent = parents[node];
        const around: Inherited = if (parent != node) colors[parent] else .{};
        colors[node] = around;
        switch (kinds[node]) {
            inline .text, .icon => |kind| {
                const run = if (kind == .text) &tape.texts.items[payloads[node]] else &tape.icons.items[payloads[node]];
                var declared: SavedColor = .{ .node = node, .color = run.color, .color_source = run.color_source };
                if (last_color < view.last_colors.items.len and view.last_colors.items[last_color].node == node) {
                    declared = view.last_colors.items[last_color];
                    last_color += 1;
                }
                if (try colorRun(gpa, view, declared, around, &run.color, &run.color_source)) is_changed = true;
                continue;
            },
            .box, .slot => {},
        }
        var declared: Saved = undefined;
        const was_saved = last < view.last_saved.items.len and view.last_saved.items[last].node == node;
        if (was_saved) {
            declared = view.last_saved.items[last];
            last += 1;
        }
        const element: tree.Element = .{ .view = row, .node = node };
        const entries = styles.matched.rulesOf(element);
        if (entries.len == 0 and !was_saved) continue;
        // The decor the element has now: what the last sheet gave it, or
        // what it declared.
        const found = tape.decorOf(node);
        if (!was_saved) declared = .{
            .node = node,
            .layout = nodes.items(.layout)[node],
            .paint = nodes.items(.paint)[node],
            .decor = if (found) |index| tape.decors.items[index] else null,
        };
        const declared_style = declared.style();
        var computed: Computed = .{ .style = declared_style };
        if (entries.len != 0) {
            styles.stats.elements += 1;
            var outer: Parent = .{ .core = core, .element = element };
            computed = cascade(&styles.rules, entries, declared_style, &outer);
            const moves = try styles.motions.resolve(gpa, &styles.rules, entries);
            if (moves.transition != null or moves.animation != null) try view.motions.append(gpa, .{ .node = node, .transition = moves.transition, .animation = moves.animation });
        }
        if (computed.color) |color| colors[node] = .{ .node = node, .color = color, .is_important = computed.is_color_important };
        if (try put(gpa, tape, view, &declared, &declared_style, found, &computed.style)) {
            styles.stats.changed += 1;
            is_changed = true;
        }
    }
    if (is_changed) markLayout(core, row);
    if (view.motions.items.len != 0) try animation.note(&core.scene.animations, gpa, row);
}

/// What the parent of an element computed, which `inherit` takes: the
/// element it is declared inside, or the slot that mounts its view, whose
/// columns the cascade has written already. The root of the window has
/// none, and inherits the initial values, as CSS's root element does. It is
/// read only for an element whose rules ask for it.
pub const Parent = struct {
    core: *const Core,
    element: tree.Element,
    style: ?Style = null,

    fn get(parent: *Parent) *const Style {
        if (parent.style == null) {
            const up = tree.parent(parent.core, parent.element);
            parent.style = if (up) |at| Style.declared(&parent.core.views.items(.tape)[at.view], at.node) else Style.initial;
        }
        return &parent.style.?;
    }
};

/// Gives a text or an icon that declared `declared` the color of the
/// element `around` names, unless it sets its color itself or an element
/// nearer to it sets one with `Ui.styleText`, and writes it to `color` and
/// `color_source`. Returns whether they changed.
fn colorRun(gpa: Allocator, view: *View, declared: SavedColor, around: Inherited, color: *Color, color_source: *u32) Allocator.Error!bool {
    var next: SavedColor = declared;
    const source = declared.color_source;
    // The root stands for both an element and the slot of the view, so a
    // source at the root reads as one the sheet's element is inside.
    const takes = around.node != Inherited.none and source != Tape.own_color and around.node >= source and
        (around.node != source or around.node == 0 or around.is_important);
    if (takes) {
        next.color = around.color;
        next.color_source = around.node;
    }
    if (!std.meta.eql(next, declared)) try view.saved_colors.append(gpa, declared);
    const is_changed = !std.meta.eql(next.color, color.*) or next.color_source != color_source.*;
    color.* = next.color;
    color_source.* = next.color_source;
    return is_changed;
}

/// Writes `computed` into the columns and decor of the element that
/// declared `declared`, and keeps what it declared when the two differ.
/// Returns whether the columns or the decor changed.
fn put(
    gpa: Allocator,
    tape: *Tape,
    view: *View,
    declared: *const Saved,
    declared_style: *const Style,
    found: ?u32,
    computed: *const Style,
) Allocator.Error!bool {
    const node = declared.node;
    const nodes = tape.nodes.slice();
    const layout = &nodes.items(.layout)[node];
    const paint = &nodes.items(.paint)[node];
    const next_layout = computed.layoutColumn(declared.layout);
    const next_paint = computed.paintColumn();
    const is_decor_kept = std.meta.eql(declared_style.shadow, computed.shadow) and
        std.meta.eql(declared_style.gradient, computed.gradient) and declared_style.opacity == computed.opacity;
    const next_decor: ?Tape.Decor = if (is_decor_kept) declared.decor else .{ .node = node, .shadow = computed.shadow, .gradient = computed.gradient, .opacity = computed.opacity };

    const decor: ?Tape.Decor = if (found) |index| tape.decors.items[index] else null;
    const is_changed = !std.meta.eql(next_layout, layout.*) or !std.meta.eql(next_paint, paint.*) or !eqlDecor(decor, next_decor);
    const is_restyled = !std.meta.eql(next_layout, declared.layout) or !std.meta.eql(next_paint, declared.paint) or !eqlDecor(declared.decor, next_decor);
    if (is_restyled) try view.saved.ensureUnusedCapacity(gpa, 1);
    if (found == null and next_decor != null) try tape.decors.ensureUnusedCapacity(gpa, 1);
    if (is_restyled) view.saved.appendAssumeCapacity(declared.*);
    if (!is_changed) return false;
    layout.* = next_layout;
    paint.* = next_paint;
    if (next_decor) |record| {
        if (found) |index| {
            tape.decors.items[index] = record;
        } else {
            // The decors stay in declaration order, which paint walks them in.
            const at = std.sort.lowerBound(Tape.Decor, tape.decors.items, node, orderDecor);
            tape.decors.insertAssumeCapacity(at, record);
        }
    } else if (found) |index| {
        _ = tape.decors.orderedRemove(index);
    }
    return true;
}

/// Whether two decors, or none, paint the same.
fn eqlDecor(a: ?Tape.Decor, b: ?Tape.Decor) bool {
    const x = a orelse return b == null;
    const y = b orelse return false;
    return std.meta.eql(x.shadow, y.shadow) and std.meta.eql(x.gradient, y.gradient) and x.opacity == y.opacity;
}

fn orderDecor(node: u32, decor: Tape.Decor) std.math.Order {
    return std.math.order(node, decor.node);
}

/// Puts back what the elements, texts and icons of `view` declared, and
/// returns whether there was any.
fn restore(tape: *Tape, view: *View) bool {
    const nodes = tape.nodes.slice();
    for (view.saved.items) |saved| {
        nodes.items(.layout)[saved.node] = saved.layout;
        nodes.items(.paint)[saved.node] = saved.paint;
        const found = tape.decorOf(saved.node);
        if (saved.decor) |decor| {
            // The sheet never removes a decor the element declared.
            tape.decors.items[found.?] = decor;
        } else if (found) |index| {
            _ = tape.decors.orderedRemove(index);
        }
    }
    for (view.saved_colors.items) |saved| {
        const payload = nodes.items(.payload)[saved.node];
        switch (nodes.items(.kind)[saved.node]) {
            .text => {
                tape.texts.items[payload].color = saved.color;
                tape.texts.items[payload].color_source = saved.color_source;
            },
            .icon => {
                tape.icons.items[payload].color = saved.color;
                tape.icons.items[payload].color_source = saved.color_source;
            },
            .box, .slot => unreachable,
        }
    }
    const had_any = view.saved.items.len + view.saved_colors.items.len != 0;
    view.saved.clearRetainingCapacity();
    view.saved_colors.clearRetainingCapacity();
    return had_any;
}

/// Puts back what every view the sheet restyled declared, for a window that
/// drops its sheet, and marks them for layout.
fn restoreAll(styles: *Styles, core: *Core) void {
    const views = core.views.slice();
    for (styles.views.items, 0..) |*view, row| {
        if (view.renders == null or row >= views.len) continue;
        // A view whose body ran since was declared anew and holds no style.
        if (view.renders != views.items(.renders)[row]) continue;
        if (restore(&views.items(.tape)[row], view)) markLayout(core, @intCast(row));
    }
}

/// Marks view `row` and every view around it to lay out again, with no
/// size kept, as a body that ran marks its view.
fn markLayout(core: *Core, row: u32) void {
    const views = core.views.slice();
    const dirty = views.items(.dirty);
    const parents = views.items(.parent);
    const nodes = &views.items(.tape)[row].nodes;
    if (nodes.len > 0) {
        const first = nodes.items(.layout)[0];
        dirty[row].takes_width = first.width == .grow or first.width == .percent;
        dirty[row].takes_height = first.height == .grow or first.height == .percent;
    }
    var at = row;
    while (true) {
        dirty[at].layout = true;
        dirty[at].has_content = false;
        dirty[at].has_measured = false;
        if (parents[at] == at) break;
        at = parents[at];
    }
}

/// The style of one element, and the color its texts take.
pub const Computed = struct {
    style: Style,
    /// The color the sheet gives the element, or null when it gives none
    /// or the element's own fields win.
    color: ?Color = null,
    is_color_important: bool = false,
};

/// The declarations of `rules` that match one element, applied over
/// `declared`, what it declared itself, with `parent` as what its parent
/// computed. `entries` are the entries of `rules.index` that match it, in
/// any order.
pub fn cascade(rules: *const Rules, entries: []const u32, declared: Style, parent: *Parent) Computed {
    var winners: Winners = .{};
    for (entries) |entry| {
        const ranks = rules.ranks[entry];
        for (rules.applicationsOf(entry)) |application| winners.offer(application.property, ranks.of(application), application.value);
    }
    var result: Computed = .{ .style = declared };
    const computed = &result.style;
    var from_sheet: std.EnumSet(Style.Property) = .empty;
    // `color` first, since the initial `currentcolor` of `border-color`
    // reads it.
    var order = winners.set;
    if (order.contains(.color)) {
        order.remove(.color);
        if (resolve(rules, entries, &winners, .color, declared, parent, null)) |value| {
            computed.set(.color, value);
            from_sheet.insert(.color);
            result.color = computed.color;
            result.is_color_important = winners.ranks[@backingInt(Style.Property.color)].band == .important;
        }
    }
    var properties = order.iterator();
    while (properties.next()) |property| {
        const value = resolve(rules, entries, &winners, property, declared, parent, computed.color) orelse continue;
        computed.set(property, value);
        from_sheet.insert(property);
    }
    // `flex-grow` grows each axis that no declaration sizes, as
    // `css.compile` gives it to a class.
    if (from_sheet.contains(.grow) and computed.grow > 0) {
        if (!from_sheet.contains(.width) and isLeft(declared, .width)) computed.width = .{ .grow = computed.grow };
        if (!from_sheet.contains(.height) and isLeft(declared, .height)) computed.height = .{ .grow = computed.grow };
    }
    return result;
}

/// Whether the element left `property` at zui's default, which is how a
/// field it did not set reads.
fn isLeft(declared: Style, property: Style.Property) bool {
    return declared.eqlProperty(&Style.agent, property);
}

/// The value the cascade gives `property`, with its keywords resolved, or
/// null when the element's own field wins. `color` is the element's
/// computed color, which `currentcolor` reads.
fn resolve(
    rules: *const Rules,
    entries: []const u32,
    winners: *const Winners,
    property: Style.Property,
    declared: Style,
    parent: *Parent,
    color: ?Color,
) ?Style.Value {
    const index = @backingInt(property);
    var rank = winners.ranks[index];
    // The element's own fields rank between the normal and the important
    // declarations of the sheet.
    if (rank.isBelow(Rules.Rank.attached) and !isLeft(declared, property)) return null;
    var value = rules.values[winners.values[index]];
    while (true) {
        switch (value) {
            .initial => return initialOf(property, color),
            .inherit => return parent.get().get(property),
            .unset => return if (property.isInherited()) parent.get().get(property) else initialOf(property, color),
            .revert => return Style.agent.get(property),
            .revert_layer => {
                // What the layers below the declaration's own say, or else
                // the user agent origin (css-cascade-5 §revert-layer).
                const floor = Rules.Rank.layerStart(rank.normalLayer());
                var below: Winners = .{};
                for (entries) |entry| {
                    const ranks = rules.ranks[entry];
                    for (rules.applicationsOf(entry)) |application| {
                        if (application.property != property) continue;
                        const candidate = ranks.of(application);
                        if (candidate.isBelow(floor)) below.offer(property, candidate, application.value);
                    }
                }
                if (!below.set.contains(property)) return Style.agent.get(property);
                rank = below.ranks[index];
                value = rules.values[below.values[index]];
            },
            else => return value,
        }
    }
}

/// The initial value of `property`, with `currentcolor` as `color`.
fn initialOf(property: Style.Property, color: ?Color) Style.Value {
    if (property == .border_color) return .{ .color = color orelse Style.initial.color.? };
    return Style.initial.get(property);
}

/// The declaration of the largest rank for each property.
const Winners = struct {
    ranks: [Style.Property.count]Rules.Rank = undefined,
    values: [Style.Property.count]u32 = undefined,
    set: std.EnumSet(Style.Property) = .empty,

    fn offer(winners: *Winners, property: Style.Property, rank: Rules.Rank, value: u32) void {
        const index = @backingInt(property);
        if (winners.set.contains(property) and !winners.ranks[index].isBelow(rank)) return;
        winners.set.insert(property);
        winners.ranks[index] = rank;
        winners.values[index] = value;
    }
};

const testing = std.testing;
const Ui = @import("../../Ui.zig");
const TestWindow = @import("../../testing.zig").Window;

/// A row of cards, each a view of its own, whose body counts its runs.
const Board = struct {
    pub const Props = struct { cards: u32, runs: *u32 };

    pub fn render(_: *Board, ui: *Ui, props: Props) !void {
        const row = ui.open(.{ .direction = .row, .classes = &.{.named("board")} });
        defer ui.close(row);
        for (0..props.cards) |i| _ = ui.mount(Card, .{ .runs = props.runs }, .{ .id = .index(i) });
    }

    const Card = struct {
        pub const Props = struct { runs: *u32 };

        pub fn render(_: *Card, ui: *Ui, props: Card.Props) !void {
            props.runs.* += 1;
            const card = ui.open(.{ .classes = &.{.named("card")} });
            defer ui.close(card);
            ui.write("card", .{});
        }
    };
};

/// The style the cascade computed for the first element of view `row`.
fn firstStyle(window: *const TestWindow, row: u32) Style {
    return Style.declared(&window.core.views.items(.tape)[row], 0);
}

test "a new sheet restyles every view and runs no body" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Board, .{ .cards = 3, .runs = &runs }, .{ .sheet = ".card { padding: 2px }" });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(3, runs);
    try testing.expectEqual(geometry.Edges.all(2), firstStyle(&window, 1).padding);
    const width = window.core.views.items(.size)[1].w;

    try window.setSheet(".card { padding: 10px; background-color: #ff0000 } .board { gap: 4px }", null);
    try window.frame();
    const stats = window.core.stats;
    try testing.expectEqual(0, stats.views_rendered);
    try testing.expectEqual(3, runs);
    try testing.expect(stats.layouts >= 4);
    try testing.expectEqual(geometry.Edges.all(10), firstStyle(&window, 1).padding);
    try testing.expectEqual(Color.rgb(0xff0000), firstStyle(&window, 3).background);
    try testing.expectEqual(4, firstStyle(&window, 0).gap);
    // The card's layout took its new padding.
    try testing.expectEqual(width + 16, window.core.views.items(.size)[1].w);

    // A sheet that styles each view as the last did lays nothing out again.
    try window.setSheet(".card { padding: 10px; background-color: #ff0000 } .board { gap: 4px }", null);
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(1, window.core.stats.layouts);

    // No sheet puts back what each element declared.
    try window.setSheet(null, null);
    try window.frame();
    try testing.expectEqual(0, window.core.stats.views_rendered);
    try testing.expectEqual(geometry.Edges.all(0), firstStyle(&window, 1).padding);
    try testing.expectEqual(Color.transparent, firstStyle(&window, 3).background);
    // The first sheet's padding of 2 is gone too.
    try testing.expectEqual(width - 4, window.core.views.items(.size)[1].w);
    try testing.expectEqual(null, window.core.styles);
}

test "a sheet that is not CSS changes nothing" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Board, .{ .cards = 1, .runs = &runs }, .{ .sheet = ".card { padding: 2px }" });
    defer window.deinit();
    try window.frame();
    var diagnostics: Diagnostics = .{};
    try testing.expectError(error.ParseCss, window.setSheet(".card { padding: 2px", &diagnostics));
    try window.frame();
    try testing.expectEqual(geometry.Edges.all(2), firstStyle(&window, 1).padding);
}

test "a warm frame allocates nothing while a sheet styles the window" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var runs: u32 = 0;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Board, .{ .cards = 4, .runs = &runs }, .{
        .sheet = ".card { padding: 3px; opacity: 0.5; color: #ff0000 } .board > :nth-child(2n) .card { box-shadow: 0 1px 2px #000000 } .board { gap: 1px }",
    });
    defer window.deinit();
    try window.frame();
    // Every body runs, and every element is matched and restyled again. A
    // tape keeps the texts of its render before, so a view's second render
    // still grows a list.
    for (0..4) |round| {
        const before = failing;
        window.invalidate();
        for (window.core.views.items(.dirty)[1..]) |*marks| marks.render = true;
        try window.frame();
        try testing.expectEqual(5, window.core.stats.views_rendered);
        if (round < 2) continue;
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.deallocations, failing.deallocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
    try testing.expect(window.core.styles.?.stats.changed > 0);
    try testing.expectEqual(0.5, firstStyle(&window, 2).opacity);
    try testing.expect(firstStyle(&window, 2).shadow != null);
    try testing.expectEqual(null, firstStyle(&window, 1).shadow);
}

/// A view that mounts a view of one type or another under one id, so that
/// the second takes the row and the key of the first.
const Swap = struct {
    pub const Props = struct { is_second: *const bool };

    pub fn render(_: *Swap, ui: *Ui, props: Props) !void {
        const root = ui.open(.{});
        defer ui.close(root);
        if (props.is_second.*) {
            _ = ui.mount(Second, .{}, .{ .id = .named("place") });
        } else {
            _ = ui.mount(First, .{}, .{ .id = .named("place") });
        }
    }

    const First = struct {
        pub const Props = struct {};

        pub fn render(_: *First, ui: *Ui, _: First.Props) !void {
            ui.close(ui.open(.{ .classes = &.{.named("first")} }));
        }
    };

    const Second = struct {
        pub const Props = struct {};

        pub fn render(_: *Second, ui: *Ui, _: Second.Props) !void {
            ui.close(ui.open(.{ .classes = &.{.named("second")} }));
        }
    };
};

test "a view mounted in the row and under the key of one destroyed in the same frame is styled for itself" {
    var is_second = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Swap, .{ .is_second = &is_second }, .{ .sheet = ".first { padding: 1px } .second { padding: 2px }" });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(geometry.Edges.all(1), firstStyle(&window, 1).padding);
    is_second = true;
    window.invalidate();
    try window.frame();
    // The new view took the old one's row, key and count of runs.
    try testing.expectEqual(1, window.core.views.items(.renders)[1]);
    try testing.expectEqual(geometry.Edges.all(2), firstStyle(&window, 1).padding);
}

test "a window with no sheet keeps no styles" {
    var runs: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Board, .{ .cards = 2, .runs = &runs }, .{});
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(null, window.core.styles);
    try testing.expectEqual(geometry.Edges.all(0), firstStyle(&window, 1).padding);
}
