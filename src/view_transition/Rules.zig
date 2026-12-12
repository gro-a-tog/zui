//! The rules of the sheet that select a pseudo-element of a view
//! transition, `::view-transition-group()` and the three inside it
//! (css-view-transitions-1 §pseudo), and what they give one of them.
//!
//! The cascade matches no element to such a rule, so it costs a restyle
//! nothing. A transition finds them when it starts: each is an entry of
//! the cascade's index, whose rank orders its declarations among the
//! others, and `css/Motions.zig` has read its declarations of `animation`
//! as it reads those of every rule.
//!
//! Modelled on `names.zig` beside it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Core = @import("../Window.zig");
const Motions = @import("../css/Motions.zig");
const CascadeRules = @import("../css/cascade/Rules.zig");
const selector = @import("../css/selector.zig");
const Sheet = @import("../css/Sheet.zig");
const tokenizer = @import("../css/tokenizer.zig");
const names = @import("names.zig");
const Picture = @import("../scene.zig").Picture;
const Rules = @This();

entries: []const Entry = &.{},
/// Whether one of them stands inside a media query that asks for
/// `prefers-reduced-motion`, which is how a sheet says what a transition
/// does for a user who wants less motion.
has_reduced_motion: bool = false,

/// A pseudo-element of the tree under `::view-transition`.
pub const Which = enum { group, image_pair, old, new };

pub const Entry = struct {
    which: Which,
    argument: selector.TransitionArgument,
    /// Whether `:only-child` follows the pseudo-element.
    is_only: bool = false,
    found: Motions.PseudoRule,
};

/// What the rules give one pseudo-element: the winners of its
/// declarations of motion, and the three properties a picture reads.
pub const Styled = struct {
    winners: Motions.Winners = @splat(Motions.none),
    opacity: f32 = 1,
    /// `display: none`.
    is_hidden: bool = false,
    /// `mix-blend-mode`: `normal`, or `plus-lighter`, or null where no
    /// rule sets either.
    blend: ?Picture.Blend = null,
};

/// The rules of the window's sheet that apply now, written into `arena`.
pub fn collect(arena: Allocator, core: *const Core) Allocator.Error!Rules {
    const styles = core.styles orelse return .{};
    const rules = &styles.rules;
    const sheet = &rules.sheet;
    var entries: std.ArrayList(Entry) = .empty;
    var has_reduced_motion = false;
    for (rules.index.entries, 0..) |entry, e| {
        const complex = switch (sheet.selectors[entry.selector]) {
            .complex => |complex| complex,
            else => continue,
        };
        // The pseudo-element, and after it `:only-child`, which selects a
        // picture that has no other beside it (§pseudo): the old one of an
        // element that leaves, the new one of an element that enters.
        var element: ?selector.Pseudo(selector.PseudoElement) = null;
        var is_only = false;
        var is_matchable = true;
        for (sheet.selectors[entry.selector + 1 .. complex.end]) |part| switch (part) {
            .pseudo_element => |found| element = found,
            .pseudo_class => |class| if (element != null) {
                if (class.kind == .only_child) is_only = true else is_matchable = false;
            },
            else => {},
        };
        const pseudo = element orelse continue;
        if (!is_matchable) continue;
        const which: Which = switch (pseudo.kind) {
            .view_transition_group => .group,
            .view_transition_image_pair => .image_pair,
            .view_transition_old => .old,
            .view_transition_new => .new,
            else => continue,
        };
        const argument = selector.TransitionArgument.parse(pseudo.argument.slice(sheet.source)) orelse continue;
        // The rule's media and container queries are asked of the root
        // element, which the pseudo-elements start from.
        if (!styles.isApplying(core, .{ .view = Core.root, .node = 0 }, @intCast(e))) continue;
        var ranks = rules.ranks[e];
        ranks.normal.specificity = specificityOf(ranks.normal.specificity, argument);
        ranks.important.specificity = specificityOf(ranks.important.specificity, argument);
        try entries.append(arena, .{ .which = which, .argument = argument, .is_only = is_only, .found = .{ .rule = entry.rule, .ranks = ranks } });
        if (isInsideReducedMotion(sheet, entry.rule)) has_reduced_motion = true;
    }
    return .{ .entries = entries.items, .has_reduced_motion = has_reduced_motion };
}

/// The specificity of a selector that the parser counted with a type
/// selector's for its pseudo-element, with what `argument` has instead.
fn specificityOf(counted: u24, argument: selector.TransitionArgument) u24 {
    const own = argument.specificity();
    const without = counted -| @intFromBool(own.c == 0);
    return without +| (@as(u24, @min(own.b, 255)) << 8);
}

/// Whether rule `rule` stands inside a media query that names
/// `prefers-reduced-motion`.
fn isInsideReducedMotion(sheet: *const Sheet, rule: u32) bool {
    for (sheet.rules[0..rule]) |around| {
        if (around.end <= rule or around.kind != .at or around.at != .media) continue;
        for (sheet.tokens[around.prelude.start..around.prelude.end]) |token| {
            if (token.tag == .ident and tokenizer.eqlKeyword(token.loc.slice(sheet.source), "prefers-reduced-motion")) return true;
        }
    }
    return false;
}

/// What the rules give the pseudo-element `which` of the group named
/// `name`, whose element has `classes`. `is_only` says that the group has
/// one picture and not two.
pub fn styleOf(rules: *const Rules, arena: Allocator, core: *const Core, which: Which, name: []const u8, classes: []const []const u8, is_only: bool) Allocator.Error!Styled {
    var styled: Styled = .{};
    if (rules.entries.len == 0) return styled;
    const styles = core.styles.?;
    const sheet = &styles.rules.sheet;
    var applying: std.ArrayList(Motions.PseudoRule) = .empty;
    var ranks: struct { opacity: ?CascadeRules.Rank = null, display: ?CascadeRules.Rank = null, blend: ?CascadeRules.Rank = null } = .{};
    for (rules.entries) |entry| {
        if (entry.which != which or (entry.is_only and !is_only) or !selects(entry.argument, name, classes)) continue;
        try applying.append(arena, entry.found);
        var declarations: names.Declarations = .init(sheet, entry.found.rule);
        while (declarations.next()) |d| {
            const declaration = sheet.declarations[d];
            const property = declaration.property.text() orelse continue;
            var rank = if (declaration.important) entry.found.ranks.important else entry.found.ranks.normal;
            rank.order = @intCast(@min(d, std.math.maxInt(u22)));
            const word = oneToken(sheet.tokens[declaration.value.start..declaration.value.end]) orelse continue;
            const raw = word.loc.slice(sheet.source);
            if (std.mem.eql(u8, property, "opacity")) {
                if (word.tag != .number and word.tag != .percentage) continue;
                if (ranks.opacity != null and rank.isBelow(ranks.opacity.?)) continue;
                const digits = if (word.tag == .percentage) raw[0 .. raw.len - 1] else raw;
                const number = std.fmt.parseFloat(f32, digits) catch continue;
                styled.opacity = std.math.clamp(if (word.tag == .percentage) number / 100 else number, 0, 1);
                ranks.opacity = rank;
            } else if (std.mem.eql(u8, property, "display")) {
                if (word.tag != .ident) continue;
                if (ranks.display != null and rank.isBelow(ranks.display.?)) continue;
                styled.is_hidden = tokenizer.eqlKeyword(raw, "none");
                ranks.display = rank;
            } else if (std.mem.eql(u8, property, "mix-blend-mode")) {
                if (word.tag != .ident) continue;
                const blend: Picture.Blend = if (tokenizer.eqlKeyword(raw, "normal")) .over else if (tokenizer.eqlKeyword(raw, "plus-lighter")) .add else continue;
                if (ranks.blend != null and rank.isBelow(ranks.blend.?)) continue;
                styled.blend = blend;
                ranks.blend = rank;
            }
        }
    }
    styled.winners = styles.motions.pseudoWinners(applying.items);
    return styled;
}

/// Whether `argument` selects the group named `name` with `classes`.
fn selects(argument: selector.TransitionArgument, name: []const u8, classes: []const []const u8) bool {
    if (argument.name.len != 0 and !std.mem.eql(u8, argument.name, name)) return false;
    var wanted = argument.classIterator();
    while (wanted.next()) |class| {
        for (classes) |held| {
            if (std.mem.eql(u8, held, class)) break;
        } else return false;
    }
    return true;
}

/// The one token of `value` that is no whitespace, or null when it holds
/// more or none.
fn oneToken(value: []const tokenizer.Token) ?tokenizer.Token {
    var found: ?tokenizer.Token = null;
    for (value) |token| {
        if (token.tag == .whitespace) continue;
        if (found != null) return null;
        found = token;
    }
    return found;
}
