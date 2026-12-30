//! The values that the cascade does not compute and that measure their element:
//! `content`, the counters and the times of motions. One with `1em`, `2cqw` or
//! `sibling-index()` is written out for each element with the pixels and the
//! number that these are there, as `attributes.zig` writes what an attribute
//! gives, and read as one that holds none.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const css_values = @import("../values.zig");
const properties = @import("../properties.zig");
const Sheet = @import("../Sheet.zig");
const style = @import("../../style.zig");
const tokenizer = @import("../tokenizer.zig");
const tree = @import("../tree.zig");
const Core = @import("../../Window.zig");
const Resolver = @import("Resolver.zig");
const Rules = @import("Rules.zig");
const Styles = @import("Styles.zig");
const zooming = @import("zoom.zig");
const Token = tokenizer.Token;
const Variant = @import("../../text.zig").Variant;
const Measured = @This();

/// The element that a restyle is at, whose view has no group for it yet. Set
/// only for a sheet that `Rules.Feature.measures` its elements.
at: ?At = null,
/// Room for a value written out for one element.
text: std.ArrayList(u8) = .empty,

pub const At = struct {
    element: tree.Element,
    shown: Shown,
    extent: Extent,
};

/// What a restyle takes: an element by itself, or its whole view, whose groups
/// up to the element are in `Window.restyles`.
pub const Extent = enum { element, view };

/// What an element inherits, and what it sets of its font over that.
pub const Shown = struct {
    around: style.Inherited.Resolved,
    own: style.Inherited = .{},
    /// What of its font's variant chooses its face.
    variant: Variant,

    /// Of an element that sets `own`, whose spacing it reads and does not keep.
    pub fn init(core: *const Core, around: style.Inherited.Resolved, own: style.Inherited) Shown {
        const variant = if (own.spacing) |spacing| spacing.variant else core.groups.spacingOf(around.spacing).variant;
        var shown: Shown = .{ .around = around, .own = own, .variant = variant.faceOnly() };
        shown.own.spacing = null;
        return shown;
    }
};

/// The needs whose place a number or a length takes.
pub const needs: Rules.Needs = sizes.unionWith(.initOne(.siblings));

/// Those that a font, the window or a container decides.
pub const sizes: Rules.Needs = .initMany(&.{ .font, .root, .glyph_metrics, .viewport, .container });

pub fn deinit(measured: *Measured, gpa: Allocator) void {
    measured.text.deinit(gpa);
    measured.* = undefined;
}

/// Whether `property` is one whose values `Generated`, `Counters` or `Motions`
/// reads and which may hold a number.
pub fn isReading(property: properties.Name) bool {
    return switch (property) {
        names.content,
        names.counter_reset,
        names.counter_increment,
        names.counter_set,
        names.transition,
        names.transition_duration,
        names.transition_delay,
        names.transition_timing_function,
        names.animation,
        names.animation_duration,
        names.animation_delay,
        names.animation_timing_function,
        names.animation_iteration_count,
        => true,
        else => false,
    };
}

/// The properties above, each looked up while compiling in a declaration of its
/// own, which has a branch quota of its own.
const names = struct {
    const content = properties.lookup("content").?;
    const counter_reset = properties.lookup("counter-reset").?;
    const counter_increment = properties.lookup("counter-increment").?;
    const counter_set = properties.lookup("counter-set").?;
    const transition = properties.lookup("transition").?;
    const transition_duration = properties.lookup("transition-duration").?;
    const transition_delay = properties.lookup("transition-delay").?;
    const transition_timing_function = properties.lookup("transition-timing-function").?;
    const animation = properties.lookup("animation").?;
    const animation_duration = properties.lookup("animation-duration").?;
    const animation_delay = properties.lookup("animation-delay").?;
    const animation_timing_function = properties.lookup("animation-timing-function").?;
    const animation_iteration_count = properties.lookup("animation-iteration-count").?;
};

/// Finds what the values of a sheet measure, a rule at a time.
pub const Finder = struct {
    /// What a `var()` of each custom property may bring, by a hash of its name,
    /// or null until a value holds one.
    brought: ?Brought = null,

    const Brought = std.hash_map.Auto(u64, Rules.Needs);

    pub fn deinit(finder: *Finder, gpa: Allocator) void {
        if (finder.brought) |*brought| brought.deinit(gpa);
        finder.* = undefined;
    }

    /// What those of the declarations `range` of `sheet` measure that
    /// `isReading` names.
    pub fn find(finder: *Finder, gpa: Allocator, sheet: *const Sheet, range: Sheet.Range) Allocator.Error!Rules.Needs {
        var found: Rules.Needs = .empty;
        for (sheet.declarations[range.start..range.end]) |d| {
            if (!isReading(d.property)) continue;
            const tokens = sheet.tokens[d.value.start..d.value.end];
            if (finder.brought == null and css_values.hasVar(tokens, sheet.source)) finder.brought = try broughtBy(gpa, sheet);
            found.setUnion(measuredBy(tokens, sheet.source, if (finder.brought) |*brought| brought else null));
        }
        return found;
    }

    /// What each custom property of `sheet` may bring. A value may hold others,
    /// so it reads them until none brings more.
    fn broughtBy(gpa: Allocator, sheet: *const Sheet) Allocator.Error!Brought {
        var brought: Brought = .empty;
        errdefer brought.deinit(gpa);
        var has_more = true;
        while (has_more) {
            has_more = false;
            for (sheet.declarations) |d| {
                if (d.property != .custom) continue;
                const found = measuredBy(sheet.tokens[d.value.start..d.value.end], sheet.source, &brought);
                if (found.count() == 0) continue;
                const entry = try brought.getOrPutValue(gpa, hashName(sheet.propertyName(d)), .empty);
                if (found.subsetOf(entry.value_ptr.*)) continue;
                entry.value_ptr.setUnion(found);
                has_more = true;
            }
        }
        return brought;
    }

    fn measuredBy(tokens: []const Token, source: []const u8, brought: ?*const Brought) Rules.Needs {
        const all = Rules.needsOf(tokens, source, .opacity);
        var found = all.intersectWith(needs);
        const held = brought orelse return found;
        if (!all.contains(.customs)) return found;
        for (tokens) |token| {
            if (token.tag != .ident) continue;
            const name = token.loc.slice(source);
            if (properties.lookup(name) != .custom) continue;
            if (held.get(hashName(name))) |more| found.setUnion(more);
        }
        return found;
    }

    /// A hash of the name `raw` of a custom property, with its escapes decoded.
    fn hashName(raw: []const u8) u64 {
        var hasher: std.hash.Wyhash = .init(0);
        var points: tokenizer.CodePoints = .{ .raw = raw };
        while (points.next()) |point| hasher.update(std.mem.asBytes(&point));
        return hasher.final();
    }
};

/// A value written out for no element in particular, which tells whether a
/// property takes it: the type of a value is the same for every element.
pub const Sample = struct {
    text: [:0]const u8,
    tokens: std.ArrayList(Token),

    /// The sample of `tokens` of `source`, whose text starts with `prefix`, or
    /// null where they measure nothing.
    pub fn init(gpa: Allocator, prefix: []const u8, source: []const u8, tokens: []const Token) Allocator.Error!?Sample {
        if (Rules.needsOf(tokens, source, .opacity).intersectWith(needs).count() == 0) return null;
        var out: Writer.Allocating = .init(gpa);
        defer out.deinit();
        out.writer.writeAll(prefix) catch return error.OutOfMemory;
        if (!(Resolver.writeSampleOf(&out.writer, source, .opacity, tokens) catch return error.OutOfMemory)) return null;
        const text = try out.toOwnedSliceSentinel(0);
        errdefer gpa.free(text);
        var sample: Sample = .{ .text = text, .tokens = .empty };
        errdefer sample.tokens.deinit(gpa);
        var t: tokenizer.Tokenizer = .initRange(text, .{ .start = @intCast(prefix.len), .end = @intCast(text.len) });
        while (true) {
            const token = t.next();
            if (token.tag == .eof) return sample;
            try sample.tokens.append(gpa, token);
        }
    }

    pub fn deinit(sample: *Sample, gpa: Allocator) void {
        sample.tokens.deinit(gpa);
        gpa.free(sample.text);
        sample.* = undefined;
    }
};

/// `tokens`, a value in `Customs.sourceOf` that applies to `element`, with what
/// it measures there, or null where the element cannot tell, which makes the
/// value invalid. It holds until the next substitution.
pub fn compute(styles: *Styles, core: *const Core, element: tree.Element, tokens: []const Token) Allocator.Error!?[]const Token {
    const gpa = core.gpa;
    const sheet_source = styles.rules.sheet.source;
    const text = &styles.measured.text;
    text.clearRetainingCapacity();
    var out: Writer.Allocating = .fromArrayList(gpa, text);
    const written = written: {
        defer text.* = out.toArrayList();
        if (!try write(&out.writer, styles, core, element, tokens, needs)) return null;
        break :written out.written();
    };
    // Few values measure their element, and the rest stay as they are.
    if (written.len == 0) return tokens;
    const run = try styles.customs.declare(gpa, sheet_source, written) orelse return null;
    return styles.customs.tokensOf(run);
}

/// Writes `tokens` as `compute` gives them, or nothing where they need none of
/// `asked`. Returns false where the element cannot tell what they measure.
pub fn write(writer: *Writer, styles: *Styles, core: *const Core, element: tree.Element, tokens: []const Token, asked: Rules.Needs) Allocator.Error!bool {
    const source = styles.customs.sourceOf(styles.rules.sheet.source);
    const found = Rules.needsOf(tokens, source, .opacity).intersectWith(needs);
    if (found.intersectWith(asked).count() == 0) return true;
    const zoom = if (styles.rules.has_zoom) zooming.insideOf(styles, core, element) else 1;
    var up = styles.parentWith(core, element, &shownBy(styles, core, element), .empty, zoom);
    const context = up.contextOf(styles, .{ .declaration = 0, .property = .opacity, .needs = found });
    if (up.failure) |err| return err;
    return Resolver.writeValue(writer, source, .opacity, tokens, context, &styles.resolver.place, .regular) catch error.OutOfMemory;
}

/// What `element` shows: the element that a restyle is at, one that it passed,
/// or another as its last restyle left it.
fn shownBy(styles: *const Styles, core: *const Core, element: tree.Element) Shown {
    if (styles.measured.at) |*at| if (at.element.view == element.view) {
        if (at.element.node == element.node) return at.shown;
        if (at.extent == .view and element.node < at.element.node) return .init(core, core.groups.get(core.restyles.groups.items[element.node]), .{});
    };
    if (styles.groupAt(element.view, element.node)) |group| return .init(core, core.groups.get(group), .{});
    return if (tree.parent(core, element)) |up| shownBy(styles, core, up) else .init(core, .{}, .{});
}
