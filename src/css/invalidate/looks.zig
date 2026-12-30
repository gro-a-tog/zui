//! The looks a sheet's user action rules give an element, so that a change of
//! hover, press or focus rewrites its record and restyles nothing, when each
//! such rule sets only what a look can rewrite and the stacked looks give
//! what the cascade gives in every combination of states. Otherwise
//! `follows` names the states that restyle the element, with no body.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Input = @import("../match/Input.zig");
const Rules = @import("../cascade/Rules.zig");
const Style = @import("../cascade/Style.zig");
const Styles = @import("../cascade/Styles.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");

/// The looks of the two states a look can stand for.
pub const Looks = struct {
    focus: style.Look = .{},
    hover: style.Look = .{},

    /// Whether any look sets a color for the texts inside.
    pub fn tints(looks: Looks) bool {
        return looks.focus.color != null or looks.hover.color != null;
    }
};

/// The states a look can stand for, in the order `zui.looks.resolve` puts
/// them over each other: a later one wins.
const looked = [_]Input.State{ .focus, .hover };

/// What a sheet gives an element whose rules hold some that apply only in
/// a user action state.
pub const Styled = struct {
    /// What its columns hold.
    computed: Style,
    /// Its looks, or null when its columns follow its state.
    looks: ?Looks = null,
    /// The states its columns follow.
    follows: Input.States = .empty,
};

/// What the entries `entries` of `rules`, which match an element that
/// declared `declared`, give it, now that it is in `now`. `conditional` is
/// every state an entry requires. `is_short` holds for an element with
/// something inside it that a look's color does not reach: a view, or a box
/// that may draw in the color. `scratch` holds the entries of each state.
pub fn resolve(
    gpa: Allocator,
    rules: *const Rules,
    entries: []const u32,
    conditional: Input.States,
    now: Input.States,
    declared: *const Style,
    parent: *Styles.Parent,
    is_short: bool,
    scratch: *std.ArrayList(u32),
    styled: *Styled,
) Allocator.Error!void {
    if (try resolveLooks(gpa, rules, entries, conditional, declared, parent, is_short, scratch, styled)) return;
    try follow(gpa, rules, entries, conditional, now, declared, parent, scratch, styled);
}

/// `resolve` for an element whose columns follow its state.
pub fn follow(
    gpa: Allocator,
    rules: *const Rules,
    entries: []const u32,
    conditional: Input.States,
    now: Input.States,
    declared: *const Style,
    parent: *Styles.Parent,
    scratch: *std.ArrayList(u32),
    styled: *Styled,
) Allocator.Error!void {
    styled.looks = null;
    styled.follows = conditional;
    try cascadeIn(gpa, rules, entries, now, declared, parent, scratch, &styled.computed);
}

/// Writes to `styled` the rest style and the looks of an element, and
/// returns whether looks could stand for its states.
fn resolveLooks(
    gpa: Allocator,
    rules: *const Rules,
    entries: []const u32,
    conditional: Input.States,
    declared: *const Style,
    parent: *Styles.Parent,
    is_short: bool,
    scratch: *std.ArrayList(u32),
    styled: *Styled,
) Allocator.Error!bool {
    for (std.enums.values(Input.State)) |state| {
        if (conditional.contains(state) and std.mem.findScalar(Input.State, &looked, state) == null) return false;
    }
    const base = &styled.computed;
    try cascadeIn(gpa, rules, entries, .empty, declared, parent, scratch, base);
    var looks: Looks = .{};
    var full: Style = undefined;
    for (looked) |state| {
        if (!conditional.contains(state)) continue;
        try cascadeIn(gpa, rules, entries, .initOne(state), declared, parent, scratch, &full);
        const reach = reachOf(rules, entries, state);
        // An element inside that inherits one of these by name takes it from
        // the style and not from a look.
        if (rules.hands_down and reach.intersectWith(rules.handed_colors).count() != 0) return false;
        lookPtr(&looks, state).* = lookAmong(base, &full, is_short, reach) orelse return false;
    }
    // Both states at once: the looks over each other must give what the
    // cascade gives, which a later rule of the earlier state can break.
    for (1..1 << looked.len) |mask| {
        var states: Input.States = .empty;
        for (looked, 0..) |state, bit| {
            if (mask & (@as(usize, 1) << @intCast(bit)) != 0) states.insert(state);
        }
        if (states.count() < 2 or !states.subsetOf(conditional)) continue;
        try cascadeIn(gpa, rules, entries, states, declared, parent, scratch, &full);
        const shown = overlay(base.*, looks, states);
        if (!isSame(&shown, &full)) return false;
    }
    styled.looks = looks;
    styled.follows = .empty;
    return true;
}

/// Writes to `computed` the cascade of those of `entries` whose states are
/// all in `states`.
fn cascadeIn(
    gpa: Allocator,
    rules: *const Rules,
    entries: []const u32,
    states: Input.States,
    declared: *const Style,
    parent: *Styles.Parent,
    scratch: *std.ArrayList(u32),
    computed: *Style,
) Allocator.Error!void {
    scratch.clearRetainingCapacity();
    for (entries) |entry| {
        if (rules.index.entries[entry].requires.subsetOf(states)) try scratch.append(gpa, entry);
    }
    try Styles.cascade(rules, scratch.items, declared, parent, computed);
}

fn lookPtr(looks: *Looks, state: Input.State) *style.Look {
    return switch (state) {
        .focus => &looks.focus,
        .hover => &looks.hover,
        else => unreachable,
    };
}

/// The properties in which the cascade of `entries` in `state` may differ
/// from their cascade in no state: those that the entries which require
/// `state` set, and `border-color`, whose initial `currentcolor` a border
/// width brings in. It is every property when one of those entries sets
/// what other values read: the color, the font size, the line height or a
/// custom property.
fn reachOf(rules: *const Rules, entries: []const u32, state: Input.State) std.EnumSet(Style.Property) {
    var reach: std.EnumSet(Style.Property) = .empty;
    for (entries) |entry| {
        if (!rules.index.entries[entry].requires.contains(state)) continue;
        if (rules.customsOf(entry).len != 0) return .full;
        for (rules.applicationsOf(entry)) |application| reach.insert(application.property);
    }
    if (reach.contains(.color) or reach.contains(.font_size) or reach.contains(.line_height)) return .full;
    if (reach.contains(.border_widths)) reach.insert(.border_color);
    return reach;
}

/// The look that turns `base` into `full`, or null when they differ in
/// something a look cannot rewrite.
pub fn lookOf(base: *const Style, full: *const Style, is_short: bool) ?style.Look {
    return lookAmong(base, full, is_short, .full);
}

/// `lookOf`, comparing only `properties`, which hold every property in
/// which `base` and `full` may differ.
fn lookAmong(base: *const Style, full: *const Style, is_short: bool, properties: std.EnumSet(Style.Property)) ?style.Look {
    var look: style.Look = .{};
    var each = properties.iterator();
    while (each.next()) |property| {
        if (base.eqlProperty(full, property)) continue;
        switch (property) {
            .background => look.background = full.background,
            // The table paints the borders that collapse.
            .border_color => look.border_color = if (full.display.box().mayCollapse()) return null else full.border_color,
            .color => look.color = if (is_short) return null else full.color orelse return null,
            .shadow => {
                const from = base.shadow orelse return null;
                const to = full.shadow orelse return null;
                var moved = from;
                moved.color = to.color;
                if (!std.meta.eql(moved, to)) return null;
                look.shadow_color = to.color;
            },
            .gradient => {
                if (base.gradient == null) return null;
                look.gradient = full.gradient orelse return null;
            },
            else => return null,
        }
    }
    const recolors = look.background != null or look.border_color != null or look.gradient != null;
    return if (recolors and base.recolorsMore(full)) null else look;
}

/// What an element that holds `base` shows with the looks of `states` over
/// it, as `zui.looks.resolve`, `resolveDecor` and `colorOf` put them.
fn overlay(base: Style, looks: Looks, states: Input.States) Style {
    var shown = base;
    for (looked) |state| {
        if (!states.contains(state)) continue;
        const look = switch (state) {
            .focus => looks.focus,
            .hover => looks.hover,
            else => unreachable,
        };
        shown.background = look.background orelse shown.background;
        shown.border_color = look.border_color orelse shown.border_color;
        if (shown.shadow) |*shadow| shadow.color = look.shadow_color orelse shadow.color;
        shown.gradient = look.gradient orelse shown.gradient;
        shown.color = look.color orelse shown.color;
    }
    return shown;
}

fn isSame(a: *const Style, b: *const Style) bool {
    for (std.enums.values(Style.Property)) |property| {
        if (!a.eqlProperty(b, property)) return false;
    }
    return true;
}

/// What a target keeps of a look: the body's own fields, and the sheet's
/// where the body set none, since what an element declares in Zig wins
/// over the sheet's rules (css-cascade-5 §style-attr).
pub fn merge(own: Tape.Target.Look, sheet: style.Look) Tape.Target.Look {
    var look: style.Look = .{};
    inline for (@typeInfo(style.Look).@"struct".field_names) |name| {
        @field(look, name) = own.get(name) orelse @field(sheet, name);
    }
    return .init(look);
}

test lookOf {
    const base: Style = .{ .background = .rgb(0x111111), .shadow = .{ .blur = 4, .color = .rgb(0x000000) } };
    var hovered = base;
    hovered.background = .rgb(0x222222);
    hovered.shadow.?.color = .rgb(0x333333);
    try std.testing.expectEqual(@as(?style.Look, .{ .background = .rgb(0x222222), .shadow_color = .rgb(0x333333) }), lookOf(&base, &hovered, false));

    // A look keeps the shadow's place and size, and the element's box.
    var moved = base;
    moved.shadow.?.blur = 8;
    try std.testing.expectEqual(null, lookOf(&base, &moved, false));
    var padded = base;
    padded.padding = .all(4);
    try std.testing.expectEqual(null, lookOf(&base, &padded, false));
    // A look's color does not reach the views mounted inside.
    var inked = base;
    inked.color = .rgb(0xff0000);
    try std.testing.expectEqual(@as(?style.Look, .{ .color = .rgb(0xff0000) }), lookOf(&base, &inked, false));
    try std.testing.expectEqual(null, lookOf(&base, &inked, true));
}

test merge {
    const own: Tape.Target.Look = .init(.{ .background = .rgb(0x0000ff) });
    const merged = merge(own, .{ .background = .rgb(0xff0000), .border_color = .rgb(0x00ff00) });
    try std.testing.expectEqual(@as(?@import("../../geometry.zig").Color, .rgb(0x0000ff)), merged.get("background"));
    try std.testing.expectEqual(@as(?@import("../../geometry.zig").Color, .rgb(0x00ff00)), merged.get("border_color"));
}
