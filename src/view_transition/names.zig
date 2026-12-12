//! The elements that a view transition captures by name: each element
//! whose `view-transition-name` the sheet sets to something other than
//! `none` (css-view-transitions-1 §view-transition-name), with the classes
//! its `view-transition-class` gives it.
//!
//! No element keeps its name. A transition asks for the names when it
//! starts and when a body ran while it plays, and `collect` then reads them
//! from the rules that match each element, taking each declaration by its
//! rank as the cascade does. So a sheet that names nothing costs a window
//! nothing, and one that names elements costs a frame nothing.
//!
//! Modelled on `css/cascade/Counters.zig`, which reads from the matched
//! rules a property that `style.Box` has no field for.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Core = @import("../Window.zig");
const properties = @import("../css/properties.zig");
const CascadeRules = @import("../css/cascade/Rules.zig");
const Sheet = @import("../css/Sheet.zig");
const tree = @import("../css/tree.zig");

/// An element with a name.
pub const Named = struct {
    element: tree.Element,
    /// The name as the sheet writes it, or one made from the element's
    /// view and key for `match-element`, which no sheet can write.
    name: []const u8,
    /// The classes as the sheet writes them.
    classes: []const []const u8,
};

/// Every named element of the window, in the order of the views and of
/// each view's tape, written into `arena`.
pub fn collect(arena: Allocator, core: *const Core) Allocator.Error![]Named {
    const styles = core.styles orelse return &.{};
    const rules = &styles.rules;
    const sheet = &rules.sheet;
    const declaring = try arena.alloc(bool, sheet.rules.len);
    var is_named = false;
    for (sheet.rules, declaring, 0..) |rule, *declares, r| {
        declares.* = false;
        if (rule.kind != .style) continue;
        var declarations: Declarations = .init(sheet, @intCast(r));
        while (declarations.next()) |d| {
            const which = properties.Transition.of(sheet.declarations[d].property) orelse continue;
            if (which == .group) continue;
            declares.* = true;
            is_named = true;
        }
    }
    if (!is_named) return &.{};

    var found: std.ArrayList(Named) = .empty;
    var pending: std.ArrayList(u32) = .empty;
    try pending.append(arena, Core.root);
    const views = core.views.slice();
    while (pending.pop()) |view| {
        // Pushed last first, so that the views come off in their order.
        const children = views.items(.children)[view].items;
        var i = children.len;
        while (i > 0) {
            i -= 1;
            try pending.append(arena, children[i]);
        }
        if (view >= styles.matched.views.items.len) continue;
        const starts = styles.matched.views.items[view].starts.items;
        const tape = &views.items(.tape)[view];
        for (0..tape.nodes.len) |node| {
            if (node + 1 >= starts.len) break;
            const element: tree.Element = .{ .view = view, .node = @intCast(node) };
            var name: ?struct { CascadeRules.Rank, properties.TransitionName } = null;
            var classes: ?struct { CascadeRules.Rank, u32 } = null;
            for (styles.matched.rulesOf(element)) |entry| {
                const rule = rules.index.entries[entry].rule;
                if (!declaring[rule] or !styles.isApplying(core, element, entry)) continue;
                const ranks = rules.ranks[entry];
                var declarations: Declarations = .init(sheet, rule);
                while (declarations.next()) |d| {
                    const declaration = sheet.declarations[d];
                    const which = properties.Transition.of(declaration.property) orelse continue;
                    const value = sheet.tokens[declaration.value.start..declaration.value.end];
                    var rank = if (declaration.important) ranks.important else ranks.normal;
                    rank.order = @intCast(@min(d, std.math.maxInt(u22)));
                    switch (which) {
                        .name => {
                            const parsed = properties.TransitionName.parse(value, sheet.source) orelse continue;
                            if (name == null or name.?[0].isBelow(rank)) name = .{ rank, parsed };
                        },
                        .class => {
                            if (!which.isValid(value, sheet.source)) continue;
                            if (classes == null or classes.?[0].isBelow(rank)) classes = .{ rank, d };
                        },
                        .group => {},
                    }
                }
            }
            const written: []const u8 = switch ((name orelse continue)[1]) {
                .none => continue,
                .named => |raw| raw,
                .match_element => try arena.print("\x00{d}.{x}", .{ view, @backingInt(tape.nodes.items(.key)[node]) }),
            };
            var held: std.ArrayList([]const u8) = .empty;
            if (classes) |winner| {
                const declaration = sheet.declarations[winner[1]];
                var it: properties.TransitionClasses = .init(sheet.tokens[declaration.value.start..declaration.value.end], sheet.source);
                while (it.next()) |class| try held.append(arena, class);
            }
            try found.append(arena, .{ .element = element, .name = written, .classes = held.items });
        }
    }
    return found.items;
}

/// The declarations of a style rule: its own, and those of the
/// `nested_declarations` rules inside it, as indices into the sheet's
/// `declarations`. Shaped as `Sheet.Children` is, which gives the rules.
pub const Declarations = struct {
    sheet: *const Sheet,
    range: Sheet.Range,
    inside: Sheet.Children,

    pub fn init(sheet: *const Sheet, rule: u32) Declarations {
        return .{ .sheet = sheet, .range = sheet.rules[rule].declarations, .inside = sheet.children(rule) };
    }

    pub fn next(it: *Declarations) ?u32 {
        while (it.range.start == it.range.end) {
            const child = it.inside.next() orelse return null;
            if (it.sheet.rules[child].kind == .nested_declarations) it.range = it.sheet.rules[child].declarations;
        }
        defer it.range.start += 1;
        return it.range.start;
    }
};
