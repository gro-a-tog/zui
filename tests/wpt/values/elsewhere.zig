//! What zui keeps of a declaration outside the style of an element: the
//! motions, the counters, the generated content, the timelines, the containment
//! and what goes with the custom properties. Each reads the sheet itself, and
//! names a declaration by its index. `describe` says in words what one of them
//! took, the same words for the same meaning. Modelled on std/zig/Zoir.zig,
//! whose lists name each other's items by index too.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const zui = @import("zui");
const css = zui.css;
const Styles = css.cascade.Styles;
const meaning = @import("meaning.zig");
const timelines = zui.animation.timelines;
const Registry = @FieldType(@FieldType(Styles, "generated"), "counter_styles");
const Counters = @FieldType(Styles, "counters");
const OwnMotions = @FieldType(Styles, "own_motions");

/// Whether one of them took declaration `at`.
pub fn isRead(styles: *const Styles, at: u32) bool {
    for (styles.motions.reads.items) |*read| if (read.declaration == at) return true;
    for (styles.motions.timelines.reads.items) |*read| if (read.declaration == at) return true;
    for (styles.counters.declarations) |*declaration| if (declaration.order == at) return true;
    for (styles.generated.declarations) |*declaration| if (declaration.order == at) return true;
    return false;
}

/// Which value of a declaration to describe: what it computes to, or what
/// `getComputedStyle` gives a page for that (CSSOM §resolved-values).
pub const Form = enum { computed, resolved };

/// What they took of declaration `at`, on the element at `node` of the page.
pub fn describe(arena: Allocator, core: anytype, node: u32, at: u32, form: Form) Allocator.Error![]const u8 {
    var out: Writer.Allocating = .init(arena);
    write(&out.writer, core, node, at, null, form) catch return error.OutOfMemory;
    return out.written();
}

/// `describe` of the longhand `name` alone, which declaration `at` may set
/// through its shorthand.
pub fn describeLonghand(arena: Allocator, core: anytype, node: u32, at: u32, name: []const u8) Allocator.Error![]const u8 {
    var out: Writer.Allocating = .init(arena);
    write(&out.writer, core, node, at, name, .computed) catch return error.OutOfMemory;
    return out.written();
}

/// Writes what they took of declaration `at`, of the longhand `only` alone
/// where one is given.
fn write(out: *Writer, core: anytype, node: u32, at: u32, only: ?[]const u8, form: Form) (Writer.Error || Allocator.Error)!void {
    const styles: *Styles = core.styles.?;
    const sheet = &styles.rules.sheet;
    const declaration = sheet.declarations[at];
    const element: css.tree.Element = .{ .view = 0, .node = node };
    for (0..styles.motions.reads.items.len) |index| {
        if (styles.motions.reads.items[index].declaration != at) continue;
        // The read of one that waits for its element comes before those for each.
        const waits = styles.motions.reads.items[index].needs.count() != 0;
        const read = styles.motions.reads.items[if (waits) try OwnMotions.read(core.gpa, core, element, @intCast(index)) else index];
        var it = read.sets.iterator();
        while (it.next()) |longhand| {
            // `transform` is in the style too.
            if (longhand == .transform or !isNamed(only, @tagName(longhand))) continue;
            try out.print("{t}=", .{longhand});
            if (read.inherits.contains(longhand)) try out.writeAll("inherit");
            const range = read.lists.get(longhand);
            for (styles.motions.items.items[range.start..range.end]) |item| {
                try out.writeAll(" ");
                // `auto`, of an animation that follows the clock
                // (css-animations-2 §animation-duration).
                const is_clocked = longhand == .animation_duration and item == .auto and form == .resolved;
                try meaning.write(out, if (is_clocked) @TypeOf(item){ .time = .zero } else item);
            }
            try out.writeAll("; ");
        }
        if (waits) break;
    }
    for (styles.motions.timelines.reads.items) |*read| {
        if (read.declaration != at) continue;
        var it = read.sets.iterator();
        while (it.next()) |longhand| {
            if (!isNamed(only, @tagName(longhand))) continue;
            try out.print("{t}=", .{longhand});
            if (read.inherits) try out.writeAll("inherit");
            const range = read.lists.get(longhand);
            const units: timelines.Units = .{ .core = core, .element = element };
            for (styles.motions.timelines.items.items[range.start..range.end]) |item| {
                try out.writeAll(" ");
                switch (item) {
                    .point => |point| {
                        try meaning.write(out, point.range);
                        try writeLength(out, point.at, units);
                    },
                    .inset => |inset| for ([_]?timelines.Length{ inset.start, inset.end }) |edge| if (edge) |length| try writeLength(out, length, units) else try out.writeAll(" auto"),
                    else => try meaning.write(out, item),
                }
            }
            try out.writeAll("; ");
        }
    }
    const generated = &styles.generated;
    const counters = &styles.counters;
    for (counters.declarations) |*read| {
        if (read.order != at) continue;
        const name = switch (read.value) {
            .reset => "counter_reset",
            .increment => "counter_increment",
            .set => "counter_set",
            .marker => "list_style_type",
            .position => "list_style_position",
            .image => "list_style_image",
            .quotes => "quotes",
        };
        if (!isNamed(only, name)) continue;
        try out.print("{s}=", .{name});
        if (read.is_inherited) try out.writeAll("inherit ") else switch (read.value) {
            .reset, .increment, .set => |own| {
                const range = if (read.is_substituted) stepOf(counters, node, read.value) else own;
                try meaning.write(out, counters.ops.items[range.start..range.end]);
            },
            .marker => |marker| switch (marker) {
                .style => |style| try writeCounterStyle(out, &generated.counter_styles, style),
                .string => |range| try meaning.write(out, counters.bytes.items[range.start..range.end]),
            },
            .position => |position| try meaning.write(out, position),
            .image => |image| switch (image) {
                .none => try out.writeAll("none"),
                .tokens => |range| try writeTokens(out, sheet, range),
            },
            .quotes => |quotes| switch (quotes) {
                .auto, .none => try out.print("{t}", .{quotes}),
                .pairs => |range| for (counters.quote_pairs.items[range.start..range.end]) |pair| try meaning.write(out, counters.bytes.items[pair.start..pair.end]),
            },
        }
        try out.writeAll("; ");
    }
    for (generated.declarations) |*read| {
        if (read.order != at) continue;
        const content = switch (read.content) {
            .substituted => |range| content: {
                const tokens = try styles.computeFor(core, element, styles.customsOf(element), sheet.tokens[range.start..range.end]);
                break :content try generated.compute(core.gpa, sheet, styles.customs.sourceOf(sheet.source), tokens);
            },
            else => |own| own,
        };
        try out.print("content={t} ", .{content});
        switch (content) {
            .none, .normal, .inherited => {},
            .text => |range| try meaning.write(out, generated.bytes.items[range.start..range.end]),
            .parts => |range| for (generated.parts.items[range.start..range.end]) |part| switch (part) {
                .text => |text| try meaning.write(out, generated.bytes.items[text.start..text.end]),
                .counter, .counters => |counter| {
                    try meaning.write(out, counter.name);
                    try writeCounterStyle(out, &generated.counter_styles, counter.style);
                    try meaning.write(out, generated.bytes.items[counter.separator.start..counter.separator.end]);
                },
                .attr => |attribute| {
                    try meaning.write(out, attribute.name);
                    try meaning.write(out, generated.bytes.items[attribute.fallback.start..attribute.fallback.end]);
                },
                .quote => |quote| try meaning.write(out, quote),
                .picture => |picture| try meaning.write(out, generated.pictures.values()[picture].image),
            },
            .substituted => unreachable,
        }
        try out.writeAll("; ");
    }
    for (styles.rules.container_applications) |*read| {
        if (read.order != at) continue;
        if (read.sets_kind and isNamed(only, "container_type")) try out.print("container_type={t} {} ", .{ read.value.kind, read.value.is_scroll_state });
        if (read.sets_names and isNamed(only, "container_name")) try out.print("container_name={any} ", .{read.value.names[0..read.value.names_len]});
        if (read.sets_contain or read.sets_visibility or read.sets_trim) {
            try out.writeAll("contain=");
            try meaning.write(out, read.contain);
        }
        try out.writeAll("; ");
    }
    const name = declaration.property.text() orelse return;
    if (std.mem.eql(u8, name, "caret-color") or std.mem.eql(u8, name, "accent-color")) {
        const colors = styles.controlColorsOf(core, 0, node, core.groups.get(styles.groupAt(0, node).?).color);
        const color = if (name[0] == 'c') colors.caret else colors.accent;
        const is_resolved = form == .resolved and name[0] == 'c';
        try meaning.write(out, if (is_resolved) color orelse core.groups.get(styles.groupAt(0, node).?).color else color);
    } else if (std.mem.eql(u8, name, "user-select")) {
        const tokens = sheet.tokens[declaration.value.start..declaration.value.end];
        try meaning.write(out, zui.selection.user_select.valueOf(tokens, sheet.source));
    } else if (std.mem.eql(u8, name, "color-scheme")) {
        // The scheme that a user of each preference is shown.
        const preferred = core.preferences.color_scheme;
        defer core.preferences.color_scheme = preferred;
        for (std.enums.values(@TypeOf(preferred))) |scheme| {
            core.preferences.color_scheme = scheme;
            try out.print("{t} ", .{styles.schemeOf(core, 0, node)});
        }
    } else if (std.mem.startsWith(u8, name, "hyphenate-")) {
        const spacing = core.groups.spacingOf(core.groups.get(styles.groupAt(0, node).?).spacing);
        if (std.mem.eql(u8, name, "hyphenate-character")) try out.writeAll(spacing.hyphenation.character.slice() orelse "auto") else try meaning.write(out, spacing.hyphenation.limits);
    } else if (std.mem.startsWith(u8, name, "view-transition-")) try writeTokens(out, sheet, declaration.value);
}

/// The counters that the property of `value`, which waits for its element, names
/// on the element at `node`, as its last restyle left them.
fn stepOf(counters: *const Counters, node: u32, value: @FieldType(Counters.Declaration, "value")) css.Sheet.Range {
    for (counters.views.items[0].steps.items) |step| if (step.node == node) return switch (value) {
        .reset => step.reset,
        .increment => step.increment,
        .set => step.set,
        else => unreachable,
    };
    return .empty;
}

/// Writes what `length` comes to where a percentage of it is of nothing, and of
/// two lengths, which tells every one from every other.
fn writeLength(out: *Writer, length: timelines.Length, units: timelines.Units) Writer.Error!void {
    for ([_]f64{ 0, 100, 1000 }) |basis| {
        try out.writeAll(" ");
        try meaning.write(out, units.resolve(length, basis));
    }
}

/// Writes the name of `counter_style`, or what the `symbols()` that makes it
/// says.
fn writeCounterStyle(out: *Writer, styles: *const Registry, counter_style: @FieldType(Registry.Named, "style")) Writer.Error!void {
    for (styles.anonymous) |one| if (one.style == counter_style) return meaning.write(out, styles.definitions[@backingInt(counter_style)]);
    try meaning.write(out, counter_style);
}

/// Whether `only`, the name of a property or null for every one, is the longhand
/// `field`, a name with `_` for `-`.
fn isNamed(only: ?[]const u8, field: []const u8) bool {
    const name = only orelse return true;
    if (name.len != field.len) return false;
    return for (name, field) |x, y| {
        if (x != y and !(x == '-' and y == '_')) break false;
    } else true;
}

/// Writes the tokens of `range` as they stand, with no space beside a comma or
/// inside a bracket.
fn writeTokens(out: *Writer, sheet: *const css.Sheet, range: css.Sheet.Range) Writer.Error!void {
    const tokens = sheet.tokens[range.start..range.end];
    for (tokens, 0..) |token, i| {
        if (token.tag == .whitespace) {
            const opens = i == 0 or tokens[i - 1].tag == .comma or tokens[i - 1].tag == .function or tokens[i - 1].tag == .l_paren;
            const closes = i + 1 == tokens.len or tokens[i + 1].tag == .comma or tokens[i + 1].tag == .r_paren;
            if (!opens and !closes) try out.writeAll(" ");
        } else for (token.loc.slice(sheet.source)) |c| try out.writeByte(std.ascii.toLower(c));
    }
}
