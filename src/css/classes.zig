//! A sheet compiled into zui's styles: each class a rule names becomes a
//! `style.Partial(style.Box)` and a `style.Inherited`, folded into one
//! constant in the compiler.
//!
//! A rule makes a class when its selector is a class alone, `.card`, or a
//! class and one state, `.card:hover`, `:active`, `:focus` or `:disabled`,
//! or when it is nested in such a rule as `&:hover`. A state's rule sets the
//! element's look for that state, which zui applies by rewriting the
//! element's records, so it runs no layout and sets only what `style.Look`
//! has: a background, a gradient, a text color, and the color of a border
//! or a shadow that keeps the size the class gives it. The declarations
//! that follow a rule nested in a class's rule belong to the class too.
//! Every other rule, such as `.list > .item` or one inside `@media`,
//! stays in `Compiled.sheet` for the cascade to come, since it matches
//! against the tree and so would cost work every frame.
//!
//! A declaration whose property or value zui does not map yet, such as
//! `display: grid` or `padding: 1em`, is kept in the sheet and listed in
//! `Compiled.unmapped`, so a test can see what a sheet asks for that zui
//! does not draw. Later declarations win over earlier ones, as they do in
//! the cascade for rules of one specificity.
//!
//! `compile` does at run time what `sheet` does in the compiler, for a
//! sheet that `Sheet.parse` read, so that a tool can count what real
//! sheets ask for. Both size their room by a first walk over the sheet, as
//! `Sheet.parse` and `Sheet.parseComptime` count before they write.
//!
//! The merge over the partial follows `style.merge`, and the comptime
//! entry point follows how `std.fmt.comptimePrint` turns a value known in
//! the compiler into a constant.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const text = @import("../text.zig");
const properties = @import("properties.zig");
const selector = @import("selector.zig");
const Sheet = @import("Sheet.zig");
const tokenizer = @import("tokenizer.zig");
const Color = geometry.Color;
const Token = tokenizer.Token;

/// What one class sets: the fields of an element's box, and the text
/// properties the texts inside it inherit.
pub const Class = struct {
    box: style.Partial(style.Box) = .{},
    text: style.Inherited = .{},

    /// The class with `over` put over it, field by field, as `style.merge`
    /// puts one partial over another.
    pub inline fn with(class: Class, over: Class) Class {
        var result: Class = .{ .box = style.merge(style.Box, class.box, over.box), .text = class.text };
        inline for (@typeInfo(style.Inherited).@"struct".field_names) |name| {
            if (@field(over.text, name)) |value| @field(result.text, name) = value;
        }
        return result;
    }
};

/// The states a rule may style, each the field of `style.Box` that holds
/// its look.
pub const State = enum { hover, active, focus, disabled };

/// A declaration of a class's rule that zui does not map yet.
pub const Unmapped = struct {
    /// Its index in `Sheet.declarations`.
    declaration: u32,
    reason: Reason,

    pub const Reason = enum {
        /// zui maps no field from the property yet.
        property,
        /// zui maps the property, but not this value of it, such as a
        /// length in `em` or a `var()`.
        value,
        /// A state's look cannot set the property or this value of it,
        /// since a look runs no layout and keeps what it does not set: a
        /// padding, an opacity, a shadow or a border of another size than
        /// the class's own, or an image taken away.
        look,
    };
};

pub const Compiled = struct {
    sheet: Sheet,
    classes: []const Named,
    unmapped: []const Unmapped,
    /// The name of every class, end to end, which `classes` slices.
    names: []const u8,

    pub const Named = struct {
        name: []const u8,
        class: Class,
    };

    /// The class `name`. A name the sheet does not define is a compile
    /// error.
    pub fn class(comptime compiled: Compiled, comptime name: []const u8) Class {
        const found = comptime for (compiled.classes) |named| {
            if (std.mem.eql(u8, named.name, name)) break named.class;
        } else @compileError("the sheet has no class '." ++ name ++ "'");
        return found;
    }

    /// Frees what `compile` allocated. The sheet stays its owner's.
    pub fn deinit(compiled: *Compiled, gpa: Allocator) void {
        gpa.free(compiled.classes);
        gpa.free(compiled.unmapped);
        gpa.free(compiled.names);
        compiled.* = undefined;
    }
};

/// Parses `source` and compiles its classes, in the compiler. Text that is
/// not valid CSS is a compile error that names the line and the column.
pub fn sheet(comptime source: [:0]const u8) Compiled {
    comptime {
        const parsed = Sheet.parseComptime(source);
        @setEvalBranchQuota(200_000 + 5_000 * parsed.declarations.len);
        const bounds: Bounds = .of(&parsed);
        var entries: [bounds.classes]Entry = undefined;
        var names: [bounds.name_bytes]u8 = undefined;
        var unmapped: [bounds.unmapped]Unmapped = undefined;
        var builder: Builder = .{ .sheet = &parsed, .entries = &entries, .names = &names, .unmapped = &unmapped };
        builder.run();
        const final_names = names[0..builder.names_len].*;
        var classes: [builder.len]Compiled.Named = undefined;
        for (&classes, entries[0..builder.len]) |*named, entry| {
            named.* = .{ .name = final_names[entry.name_start..][0..entry.name_len], .class = entry.class };
        }
        const final_classes = classes;
        const final_unmapped = unmapped[0..builder.unmapped_len].*;
        return .{ .sheet = parsed, .classes = &final_classes, .unmapped = &final_unmapped, .names = &final_names };
    }
}

/// Compiles the classes of `parsed`, a sheet that `Sheet.parse` read at
/// run time, into what `sheet` makes of the same text in the compiler, so
/// that a tool or a test can read what a sheet asks for that zui does not
/// draw. The result holds slices of `parsed`, which must outlive it, and
/// `Compiled.deinit` frees it.
pub fn compile(gpa: Allocator, parsed: *const Sheet) Allocator.Error!Compiled {
    const bounds: Bounds = .of(parsed);
    const entries = try gpa.alloc(Entry, bounds.classes);
    defer gpa.free(entries);
    const names = try gpa.alloc(u8, bounds.name_bytes);
    defer gpa.free(names);
    const unmapped = try gpa.alloc(Unmapped, bounds.unmapped);
    defer gpa.free(unmapped);
    var builder: Builder = .{ .sheet = parsed, .entries = entries, .names = names, .unmapped = unmapped };
    builder.run();

    const final_names = try gpa.dupe(u8, names[0..builder.names_len]);
    errdefer gpa.free(final_names);
    const final_unmapped = try gpa.dupe(Unmapped, unmapped[0..builder.unmapped_len]);
    errdefer gpa.free(final_unmapped);
    const classes = try gpa.alloc(Compiled.Named, builder.len);
    for (classes, entries[0..builder.len]) |*named, entry| {
        named.* = .{ .name = final_names[entry.name_start..][0..entry.name_len], .class = entry.class };
    }
    return .{ .sheet = parsed.*, .classes = classes, .unmapped = final_unmapped, .names = final_names };
}

/// Calls `visitor.visit(name, state, declarations)` for each run of
/// declarations of a rule that makes a class: a rule whose selector is a
/// class alone or a class and a state, with `name` the class's name token
/// and `state` null or that state, the declarations that follow a rule
/// nested in it, and a state's rule nested in a class's own as `&:hover`
/// is.
fn walk(parsed: *const Sheet, visitor: anytype) void {
    var top = parsed.topLevel();
    while (top.next()) |index| {
        const r = parsed.rules[index];
        if (r.kind != .style) continue;
        var parts = r.selectors.start;
        while (parts < r.selectors.end) {
            const complex = parsed.selectors[parts].complex;
            if (classSelector(parsed, parts + 1, complex.end)) |target| visitRule(parsed, index, target, visitor);
            parts = complex.end;
        }
    }
}

/// Visits the declarations of the rule at `index`, which styles `target`,
/// and those of the rules inside it that style it too.
fn visitRule(parsed: *const Sheet, index: u32, target: Target, visitor: anytype) void {
    visitor.visit(target.name, target.state, parsed.rules[index].declarations);
    var inside = parsed.children(index);
    while (inside.next()) |child| {
        const r = parsed.rules[child];
        switch (r.kind) {
            .nested_declarations => visitor.visit(target.name, target.state, r.declarations),
            // `&:active` inside `.a:hover` styles both states at once, which
            // no look of zui does.
            .style => if (target.state == null) {
                var parts = r.selectors.start;
                while (parts < r.selectors.end) {
                    const complex = parsed.selectors[parts].complex;
                    if (nestedState(parsed, parts + 1, complex.end)) |state| {
                        visitRule(parsed, child, .{ .name = target.name, .state = state }, visitor);
                    }
                    parts = complex.end;
                }
            },
            .at, .keyframe => {},
        }
    }
}

/// The state that the parts `start..end` of a nested rule's complex
/// selector style, if they are `&` and a state.
fn nestedState(parsed: *const Sheet, start: u32, end: u32) ?State {
    const parts = parsed.selectors[start..end];
    if (parts.len != 2 or parts[0] != .nesting or parts[1] != .pseudo_class) return null;
    return stateOf(parts[1].pseudo_class.kind);
}

/// A class a selector names, and the state it styles.
const Target = struct { name: Token.Loc, state: ?State };

/// The class that the parts `start..end` of one complex selector name,
/// if they are a class alone or a class and a state.
fn classSelector(parsed: *const Sheet, start: u32, end: u32) ?Target {
    const parts = parsed.selectors[start..end];
    if (parts.len == 0 or parts.len > 2 or parts[0] != .class) return null;
    var state: ?State = null;
    if (parts.len == 2) {
        if (parts[1] != .pseudo_class) return null;
        state = stateOf(parts[1].pseudo_class.kind) orelse return null;
    }
    return .{ .name = parts[0].class, .state = state };
}

/// The most room compiling a sheet's classes takes: a class for each run
/// of declarations, with room for its name as long as four bytes for each
/// byte the sheet spells it with, and an unmapped declaration for each
/// declaration of a run. `walk` counts them, as the parser counts what a
/// sheet holds before `Sheet.parse` allocates.
const Bounds = struct {
    classes: usize = 0,
    name_bytes: usize = 0,
    unmapped: usize = 0,

    fn of(parsed: *const Sheet) Bounds {
        var bounds: Bounds = .{};
        walk(parsed, &bounds);
        return bounds;
    }

    fn visit(bounds: *Bounds, name: Token.Loc, _: ?State, declarations: Sheet.Range) void {
        bounds.classes += 1;
        bounds.name_bytes += 4 * (name.end - name.start);
        bounds.unmapped += declarations.len();
    }
};

/// A class while the sheet compiles.
const Entry = struct {
    class: Class = .{},
    /// Where its name is in `Builder.names`.
    name_start: u32,
    name_len: u32,
    /// The weight of `flex-grow`, and whether the class sets its width and
    /// its height itself, which `flex-grow` leaves alone.
    grow: ?f32 = null,
    sizes_set: [2]bool = .{ false, false },
};

/// Compiles the classes of a sheet into room that `Bounds` sized, in the
/// compiler or at run time.
const Builder = struct {
    sheet: *const Sheet,
    entries: []Entry,
    len: usize = 0,
    /// The decoded name of every class, end to end.
    names: []u8,
    names_len: usize = 0,
    unmapped: []Unmapped,
    unmapped_len: usize = 0,

    fn run(b: *Builder) void {
        walk(b.sheet, b);
        b.finish();
    }

    fn visit(b: *Builder, name: Token.Loc, state: ?State, declarations: Sheet.Range) void {
        const class = b.find(name);
        for (declarations.start..declarations.end) |i| b.declaration(class, state, @intCast(i));
    }

    /// The index of the class named at `loc`, added if it is new.
    fn find(b: *Builder, loc: Token.Loc) usize {
        const start = b.names_len;
        const len = decode(loc.slice(b.sheet.source), b.names[start..]);
        const name = b.names[start..][0..len];
        for (b.entries[0..b.len], 0..) |entry, i| {
            if (std.mem.eql(u8, b.names[entry.name_start..][0..entry.name_len], name)) return i;
        }
        b.names_len += len;
        b.entries[b.len] = .{ .name_start = @intCast(start), .name_len = @intCast(len) };
        b.len += 1;
        return b.len - 1;
    }

    fn skip(b: *Builder, index: u32, reason: Unmapped.Reason) void {
        b.unmapped[b.unmapped_len] = .{ .declaration = index, .reason = reason };
        b.unmapped_len += 1;
    }

    fn declaration(b: *Builder, class: usize, state: ?State, index: u32) void {
        const d = b.sheet.declarations[index];
        const mapping = properties.mapping(d.property) orelse return b.skip(index, .property);
        var values: Values = .{ .sheet = b.sheet, .index = d.value.start, .end = d.value.end };
        if (state) |s| {
            if (!mapping.in_look) return b.skip(index, .look);
            const box = &b.entries[class].class.box;
            const look = switch (s) {
                inline else => |tag| &@field(box, @tagName(tag)),
            };
            if (applyLook(box, look, mapping.property, &values)) |reason| b.skip(index, reason);
            return;
        }
        if (!b.apply(class, mapping.property, &values) or !values.isEnd()) b.skip(index, .value);
    }

    /// Reads the value of `property` in a state's rule and sets what it maps
    /// to in `look`, a look of the class whose box is `box`. Returns why zui
    /// cannot, having set nothing, or null when it did.
    ///
    /// A look changes colors and a gradient and runs no layout, so a state
    /// colors a shadow or a border only when it is the size of the class's
    /// own, as the sheet has declared it so far.
    fn applyLook(box: *const style.Partial(style.Box), look: *style.Partial(style.Look), property: []const u8, values: *Values) ?Unmapped.Reason {
        const eql = std.mem.eql;
        if (eql(u8, property, "background-color") or eql(u8, property, "border-color") or eql(u8, property, "color")) {
            const color = values.color() orelse return .value;
            if (!values.isEnd()) return .value;
            if (eql(u8, property, "background-color")) {
                look.background = color;
            } else if (eql(u8, property, "border-color")) {
                look.border_color = color;
            } else look.color = color;
        } else if (eql(u8, property, "background") or eql(u8, property, "background-image")) {
            switch (values.background() orelse return .value) {
                .color => |color| {
                    if (eql(u8, property, "background-image")) return .value;
                    look.background = color;
                },
                .gradient => |gradient| look.gradient = gradient,
                // A look keeps what it does not set, so it cannot take an
                // image away.
                .none => return .look,
            }
        } else if (eql(u8, property, "box-shadow")) {
            const shadow = switch (values.shadow() orelse return .value) {
                .one => |one| one,
                .none => return .look,
            };
            const own = (box.shadow orelse return .look) orelse return .look;
            if (!std.meta.eql(own.offset, shadow.offset) or own.blur != shadow.blur or own.spread != shadow.spread) return .look;
            look.shadow_color = shadow.color;
        } else if (eql(u8, property, "border")) {
            const parts = values.border() orelse return .value;
            const widths = box.border.widths orelse return .look;
            if (parts.width) |width| {
                if (!std.meta.eql(widths, geometry.Edges.all(width))) return .look;
            }
            look.border_color = parts.color orelse return .look;
        } else unreachable;
        return null;
    }

    /// Reads the value of `property` and sets what it maps to. Returns
    /// false when zui cannot read the value, having set nothing.
    fn apply(b: *Builder, class: usize, property: []const u8, values: *Values) bool {
        const entry = &b.entries[class];
        const box = &entry.class.box;
        const inherited = &entry.class.text;
        const eql = std.mem.eql;
        if (eql(u8, property, "padding")) {
            box.padding = values.edges() orelse return false;
        } else if (eql(u8, property, "gap")) {
            box.gap = values.length() orelse return false;
        } else if (eql(u8, property, "width") or eql(u8, property, "height")) {
            const sizing = values.sizing() orelse return false;
            const axis: usize = if (eql(u8, property, "width")) 0 else 1;
            if (axis == 0) box.width = sizing else box.height = sizing;
            entry.sizes_set[axis] = true;
        } else if (eql(u8, property, "flex-grow")) {
            entry.grow = values.number() orelse return false;
        } else if (eql(u8, property, "flex-direction")) {
            box.direction = values.keyword(style.Direction, &.{ .{ "row", .row }, .{ "column", .column } }) orelse return false;
        } else if (eql(u8, property, "align-items")) {
            box.align_cross = values.keyword(style.AlignCross, &.{
                .{ "flex-start", .start }, .{ "start", .start }, .{ "center", .center },
                .{ "flex-end", .end },     .{ "end", .end },     .{ "stretch", .stretch },
            }) orelse return false;
        } else if (eql(u8, property, "justify-content")) {
            box.align_main = values.keyword(style.AlignMain, &.{
                .{ "flex-start", .start }, .{ "start", .start }, .{ "center", .center },
                .{ "flex-end", .end },     .{ "end", .end },     .{ "space-between", .space_between },
            }) orelse return false;
        } else if (eql(u8, property, "background-color")) {
            box.background = values.color() orelse return false;
        } else if (eql(u8, property, "background")) {
            // The shorthand sets the color and the image both, and resets
            // whichever it does not name, as CSS's shorthands do.
            switch (values.background() orelse return false) {
                .color => |color| {
                    box.background = color;
                    box.gradient = @as(?style.Gradient, null);
                },
                .gradient => |gradient| {
                    box.background = .transparent;
                    box.gradient = gradient;
                },
                .none => {
                    box.background = .transparent;
                    box.gradient = @as(?style.Gradient, null);
                },
            }
        } else if (eql(u8, property, "background-image")) {
            box.gradient = switch (values.background() orelse return false) {
                .color => return false,
                .gradient => |gradient| gradient,
                .none => @as(?style.Gradient, null),
            };
        } else if (eql(u8, property, "box-shadow")) {
            box.shadow = switch (values.shadow() orelse return false) {
                .one => |shadow| shadow,
                .none => @as(?style.Shadow, null),
            };
        } else if (eql(u8, property, "opacity")) {
            box.opacity = values.fraction() orelse return false;
        } else if (eql(u8, property, "border")) {
            const parts = values.border() orelse return false;
            box.border.widths = .all(parts.width orelse 0);
            if (parts.color) |color| box.border.color = color;
        } else if (eql(u8, property, "border-width")) {
            box.border.widths = values.edges() orelse return false;
        } else if (eql(u8, property, "border-color")) {
            box.border.color = values.color() orelse return false;
        } else if (eql(u8, property, "border-radius")) {
            const l = values.lengths() orelse return false;
            box.radius = .{ .top_left = l[0], .top_right = l[1], .bottom_right = l[2], .bottom_left = l[3] };
        } else if (eql(u8, property, "cursor")) {
            box.cursor = values.cursor() orelse return false;
        } else if (eql(u8, property, "color")) {
            inherited.color = values.color() orelse return false;
        } else if (eql(u8, property, "font-size")) {
            inherited.size = values.length() orelse return false;
        } else if (eql(u8, property, "font-weight")) {
            inherited.weight = values.keyword(text.Font.Weight, &.{
                .{ "normal", .regular }, .{ "400", .regular }, .{ "500", .medium },
                .{ "600", .semibold },   .{ "bold", .bold },   .{ "700", .bold },
            }) orelse return false;
        } else if (eql(u8, property, "line-height")) {
            inherited.line_height = if (values.isKeyword("normal")) 0 else values.length() orelse return false;
        } else unreachable;
        return true;
    }

    /// Gives `flex-grow` to each class that asked for it: a share of the
    /// free space along its parent's direction is zui's `grow`, and across
    /// it `grow` fills the parent as CSS's default `align-items: stretch`
    /// does. A width or a height the class sets itself wins.
    fn finish(b: *Builder) void {
        for (b.entries[0..b.len]) |*entry| {
            const weight = entry.grow orelse continue;
            if (!entry.sizes_set[0]) entry.class.box.width = .{ .grow = weight };
            if (!entry.sizes_set[1]) entry.class.box.height = .{ .grow = weight };
        }
    }
};

fn stateOf(kind: selector.PseudoClass) ?State {
    return switch (kind) {
        .hover => .hover,
        .active => .active,
        .focus => .focus,
        .disabled => .disabled,
        else => null,
    };
}

/// Writes a class's name with its escapes decoded to `out`, which has room
/// for four bytes for each byte of `raw`, and returns how many it wrote.
fn decode(raw: []const u8, out: []u8) usize {
    var len: usize = 0;
    var it: tokenizer.CodePoints = .{ .raw = raw };
    while (it.next()) |c| len += std.unicode.utf8Encode(c, out[len..]) catch unreachable;
    return len;
}

/// The tokens of one value, read with the whitespace between them skipped.
const Values = struct {
    sheet: *const Sheet,
    index: u32,
    end: u32,

    fn peek(v: *Values) ?Token {
        while (v.index < v.end and v.sheet.tokens[v.index].tag == .whitespace) v.index += 1;
        return if (v.index < v.end) v.sheet.tokens[v.index] else null;
    }

    fn next(v: *Values) ?Token {
        const token = v.peek() orelse return null;
        v.index += 1;
        return token;
    }

    fn isEnd(v: *Values) bool {
        return v.peek() == null;
    }

    fn textOf(v: *const Values, token: Token) []const u8 {
        return token.loc.slice(v.sheet.source);
    }

    fn isKeyword(v: *Values, word: []const u8) bool {
        const token = v.peek() orelse return false;
        if (token.tag != .ident or !tokenizer.eqlKeyword(v.textOf(token), word)) return false;
        v.index += 1;
        return true;
    }

    /// A length in px, or a bare 0, that is not negative.
    fn lengthOf(v: *Values, token: Token) ?f32 {
        const value = v.signedLengthOf(token) orelse return null;
        return if (value < 0) null else value;
    }

    /// A length in px, or a bare 0, of either sign.
    fn signedLengthOf(v: *Values, token: Token) ?f32 {
        const source = v.textOf(token);
        return switch (token.tag) {
            .dimension => if (tokenizer.eqlKeyword(tokenizer.unit(source), "px")) @floatCast(tokenizer.numberValue(source)) else null,
            .number => if (tokenizer.numberValue(source) == 0) 0 else null,
            else => null,
        };
    }

    fn length(v: *Values) ?f32 {
        const token = v.next() orelse return null;
        return v.lengthOf(token);
    }

    fn number(v: *Values) ?f32 {
        const token = v.next() orelse return null;
        if (token.tag != .number) return null;
        const value: f32 = @floatCast(tokenizer.numberValue(v.textOf(token)));
        return if (value < 0) null else value;
    }

    /// 1 to 4 lengths, spread over the four sides in CSS's order: top,
    /// right, bottom, left. Radii take the same pattern from the top left.
    fn lengths(v: *Values) ?[4]f32 {
        var found: [4]f32 = undefined;
        var len: usize = 0;
        while (len < 4 and !v.isEnd()) : (len += 1) found[len] = v.length() orelse return null;
        return switch (len) {
            0 => null,
            1 => @splat(found[0]),
            2 => .{ found[0], found[1], found[0], found[1] },
            3 => .{ found[0], found[1], found[2], found[1] },
            else => found,
        };
    }

    fn edges(v: *Values) ?geometry.Edges {
        const l = v.lengths() orelse return null;
        return .{ .top = l[0], .right = l[1], .bottom = l[2], .left = l[3] };
    }

    fn sizing(v: *Values) ?style.Sizing {
        if (v.isKeyword("auto") or v.isKeyword("fit-content")) return .auto;
        const token = v.next() orelse return null;
        if (token.tag == .percentage) {
            const value: f32 = @floatCast(tokenizer.numberValue(v.textOf(token)));
            return if (value < 0) null else .{ .percent = value / 100 };
        }
        return .{ .fixed = v.lengthOf(token) orelse return null };
    }

    fn keyword(v: *Values, T: type, comptime names: []const struct { []const u8, T }) ?T {
        const token = v.next() orelse return null;
        if (token.tag != .ident and token.tag != .number) return null;
        for (names) |entry| {
            if (tokenizer.eqlKeyword(v.textOf(token), entry[0])) return entry[1];
        }
        return null;
    }

    /// A keyword of CSS's `cursor`, which names a shape of `style.Cursor`
    /// with `_` for `-`.
    fn cursor(v: *Values) ?style.Cursor {
        const token = v.next() orelse return null;
        if (token.tag != .ident) return null;
        const raw = v.textOf(token);
        var buffer: [32]u8 = undefined;
        if (raw.len > buffer.len) return null;
        for (raw, buffer[0..raw.len]) |c, *slot| slot.* = if (c == '-') '_' else std.ascii.toLower(c);
        return std.meta.stringToEnum(style.Cursor, buffer[0..raw.len]);
    }

    fn color(v: *Values) ?Color {
        const token = v.next() orelse return null;
        return v.colorOf(token);
    }

    fn colorOf(v: *Values, token: Token) ?Color {
        const source = v.textOf(token);
        return switch (token.tag) {
            .hash => parseHex(source[1..]),
            .ident => namedColor(source),
            .function => if (tokenizer.eqlKeyword(source, "rgb(") or tokenizer.eqlKeyword(source, "rgba(")) v.rgbArguments() else null,
            else => null,
        };
    }

    /// The arguments of `rgb()` or `rgba()`: three channels and an optional
    /// alpha, separated by commas, or by spaces with a `/` before the alpha.
    fn rgbArguments(v: *Values) ?Color {
        var channels: [3]u8 = undefined;
        var commas = false;
        for (&channels, 0..) |*slot, i| {
            if (i == 1) commas = v.isDelim(',');
            if (i == 2 and commas and !v.isDelim(',')) return null;
            slot.* = v.channel() orelse return null;
        }
        var opacity: u8 = 255;
        if (if (commas) v.isDelim(',') else v.isDelim('/')) opacity = v.alpha() orelse return null;
        const close = v.next() orelse return null;
        if (close.tag != .r_paren) return null;
        return .{ .r = channels[0], .g = channels[1], .b = channels[2], .a = opacity };
    }

    fn isDelim(v: *Values, c: u8) bool {
        const token = v.peek() orelse return false;
        const matches = switch (token.tag) {
            .comma => c == ',',
            .delim => v.textOf(token)[0] == c,
            else => false,
        };
        if (matches) v.index += 1;
        return matches;
    }

    fn channel(v: *Values) ?u8 {
        const token = v.next() orelse return null;
        const value: f64 = switch (token.tag) {
            .number => tokenizer.numberValue(v.textOf(token)),
            .percentage => tokenizer.numberValue(v.textOf(token)) * 2.55,
            else => return null,
        };
        return @intFromFloat(@round(std.math.clamp(value, 0, 255)));
    }

    fn alpha(v: *Values) ?u8 {
        const token = v.next() orelse return null;
        const value: f64 = switch (token.tag) {
            .number => tokenizer.numberValue(v.textOf(token)),
            .percentage => tokenizer.numberValue(v.textOf(token)) / 100,
            else => return null,
        };
        return @intFromFloat(@round(std.math.clamp(value, 0, 1) * 255));
    }

    /// The parts of `border` in any order: a width, a style, and a color.
    /// zui draws only solid borders, so the style is `solid` or `none`.
    fn border(v: *Values) ?struct { width: ?f32, color: ?Color } {
        var width: ?f32 = null;
        var found_color: ?Color = null;
        while (v.peek()) |token| {
            if (v.isKeyword("solid")) continue;
            if (v.isKeyword("none")) {
                width = 0;
                continue;
            }
            v.index += 1;
            if (width == null) if (v.lengthOf(token)) |w| {
                width = w;
                continue;
            };
            if (found_color != null) return null;
            found_color = v.colorOf(token) orelse return null;
        }
        if (width == null and found_color == null) return null;
        return .{ .width = width, .color = found_color };
    }

    /// A value of `background` or `background-image` that zui draws:
    /// `none`, one color, or one `linear-gradient()`, and nothing after it.
    fn background(v: *Values) ?Layer {
        const token = v.next() orelse return null;
        const source = v.textOf(token);
        const layer: Layer = if (token.tag == .ident and tokenizer.eqlKeyword(source, "none"))
            .none
        else if (token.tag == .function and tokenizer.eqlKeyword(source, "linear-gradient("))
            .{ .gradient = v.linearGradient() orelse return null }
        else
            .{ .color = v.colorOf(token) orelse return null };
        return if (v.isEnd()) layer else null;
    }

    /// The arguments of `linear-gradient()` when zui draws them: an angle or
    /// a side to go to, then two colors, each placed at most at its own end
    /// of the line. A corner, a third stop, a hint between the stops, and a
    /// space to mix the colors in read as null.
    fn linearGradient(v: *Values) ?style.Gradient {
        var direction: f32 = 180;
        if (v.angle()) |degrees| {
            direction = degrees;
            if (!v.isDelim(',')) return null;
        } else if (v.isKeyword("to")) {
            direction = v.keyword(f32, &.{ .{ "top", 0 }, .{ "right", 90 }, .{ "bottom", 180 }, .{ "left", 270 } }) orelse return null;
            if (!v.isDelim(',')) return null;
        }
        const from = v.stop(0) orelse return null;
        if (!v.isDelim(',')) return null;
        const to = v.stop(100) orelse return null;
        const close = v.next() orelse return null;
        if (close.tag != .r_paren) return null;
        return .{ .angle = direction, .from = from, .to = to };
    }

    /// An angle in degrees, from a dimension in `deg`, `grad`, `rad` or
    /// `turn` or from a bare 0. Reads nothing when the next token is none of
    /// these.
    fn angle(v: *Values) ?f32 {
        const token = v.peek() orelse return null;
        const source = v.textOf(token);
        const degrees: f64 = switch (token.tag) {
            .number => if (tokenizer.numberValue(source) == 0) 0 else return null,
            .dimension => degrees: {
                const units = .{ .{ "deg", 1.0 }, .{ "grad", 0.9 }, .{ "rad", 180.0 / std.math.pi }, .{ "turn", 360.0 } };
                inline for (units) |entry| {
                    if (tokenizer.eqlKeyword(tokenizer.unit(source), entry[0])) break :degrees tokenizer.numberValue(source) * entry[1];
                }
                return null;
            },
            else => return null,
        };
        v.index += 1;
        return @floatCast(degrees);
    }

    /// A color stop at `end` percent along the line: a color, and at most
    /// that position.
    fn stop(v: *Values, end: f64) ?Color {
        const found = v.color() orelse return null;
        const token = v.peek() orelse return found;
        if (token.tag != .percentage) return found;
        if (tokenizer.numberValue(v.textOf(token)) != end) return null;
        v.index += 1;
        return found;
    }

    /// A value of `box-shadow` that zui draws: `none`, or one outer shadow
    /// of two to four lengths and a color, the lengths together and before
    /// or after the color, and nothing after it. `inset`, a second shadow
    /// after a comma, and a shadow with no color read as null: the color
    /// would be `currentcolor`, which zui does not know when it compiles a
    /// class.
    fn shadow(v: *Values) ?Shadowed {
        if (v.isKeyword("none")) return if (v.isEnd()) .none else null;
        var measures: [4]f32 = undefined;
        var count: usize = 0;
        var found_color: ?Color = null;
        // How many lengths came before the color.
        var before_color: usize = 0;
        while (v.peek()) |token| {
            if (token.tag == .comma) return null;
            v.index += 1;
            if (v.signedLengthOf(token)) |measure| {
                if (count == measures.len) return null;
                if (found_color != null and before_color != 0) return null;
                measures[count] = measure;
                count += 1;
            } else {
                if (found_color != null) return null;
                found_color = v.colorOf(token) orelse return null;
                before_color = count;
            }
        }
        if (count < 2) return null;
        const blur = if (count > 2) measures[2] else 0;
        if (blur < 0) return null;
        return .{ .one = .{
            .offset = .{ .x = measures[0], .y = measures[1] },
            .blur = blur,
            .spread = if (count > 3) measures[3] else 0,
            .color = found_color orelse return null,
        } };
    }

    /// A number or a percentage, clamped to 0 to 1 as CSS clamps an
    /// opacity.
    fn fraction(v: *Values) ?f32 {
        const token = v.next() orelse return null;
        const value: f64 = switch (token.tag) {
            .number => tokenizer.numberValue(v.textOf(token)),
            .percentage => tokenizer.numberValue(v.textOf(token)) / 100,
            else => return null,
        };
        return @floatCast(std.math.clamp(value, 0, 1));
    }
};

/// One layer of `background` or `background-image`, as zui draws it.
const Layer = union(enum) {
    none,
    color: Color,
    gradient: style.Gradient,
};

/// The value of `box-shadow`, as zui draws it.
const Shadowed = union(enum) {
    none,
    one: style.Shadow,
};

/// A color from 3, 4, 6 or 8 hexadecimal digits, as `#rgb`, `#rgba`,
/// `#rrggbb` and `#rrggbbaa` write it.
fn parseHex(digits: []const u8) ?Color {
    const value = std.fmt.parseInt(u32, digits, 16) catch return null;
    return switch (digits.len) {
        3, 4 => {
            const long: u32 = if (digits.len == 3) (value << 4) | 0xf else value;
            var expanded: u32 = 0;
            for (0..4) |i| {
                const nibble = (long >> @intCast(12 - 4 * i)) & 0xf;
                expanded = (expanded << 8) | (nibble * 0x11);
            }
            return .rgba(expanded);
        },
        6 => .rgb(@intCast(value)),
        8 => .rgba(value),
        else => null,
    };
}

/// The basic colors of CSS 2.1, `orange`, and `transparent`. A sheet that
/// names another of CSS's named colors keeps it unmapped for now.
fn namedColor(name: []const u8) ?Color {
    const colors = .{
        .{ "transparent", Color.transparent }, .{ "black", Color.rgb(0x000000) },
        .{ "silver", Color.rgb(0xc0c0c0) },    .{ "gray", Color.rgb(0x808080) },
        .{ "grey", Color.rgb(0x808080) },      .{ "white", Color.rgb(0xffffff) },
        .{ "maroon", Color.rgb(0x800000) },    .{ "red", Color.rgb(0xff0000) },
        .{ "purple", Color.rgb(0x800080) },    .{ "fuchsia", Color.rgb(0xff00ff) },
        .{ "green", Color.rgb(0x008000) },     .{ "lime", Color.rgb(0x00ff00) },
        .{ "olive", Color.rgb(0x808000) },     .{ "yellow", Color.rgb(0xffff00) },
        .{ "navy", Color.rgb(0x000080) },      .{ "blue", Color.rgb(0x0000ff) },
        .{ "teal", Color.rgb(0x008080) },      .{ "aqua", Color.rgb(0x00ffff) },
        .{ "orange", Color.rgb(0xffa500) },
    };
    inline for (colors) |entry| {
        if (tokenizer.eqlKeyword(name, entry[0])) return entry[1];
    }
    return null;
}

test "a sheet compiled in the compiler equals the same styles written in Zig" {
    const app = comptime sheet(
        \\.card {
        \\  padding: 8px 12px;
        \\  gap: 4px;
        \\  flex-direction: row;
        \\  align-items: center;
        \\  justify-content: space-between;
        \\  background-color: #1e2a3b;
        \\  border: 1px solid rgb(255 255 255 / 50%);
        \\  border-radius: 6px;
        \\  width: 50%;
        \\  height: auto;
        \\  color: white;
        \\  font-size: 18px;
        \\  font-weight: 600;
        \\  line-height: 24px;
        \\  &:active { background-color: rgba(0, 0, 0, 1); }
        \\}
        \\.card:hover { background-color: #234; border-color: red }
        \\.card:focus { border-color: #fff }
    );
    const written: Class = .{
        .box = .{
            .padding = .symmetric(12, 8),
            .gap = 4,
            .direction = .row,
            .align_cross = .center,
            .align_main = .space_between,
            .background = .rgb(0x1e2a3b),
            .border = .{ .widths = .all(1), .color = .rgba(0xffffff80) },
            .radius = .all(6),
            .width = .{ .percent = 0.5 },
            .height = .auto,
            .hover = .{ .background = .rgb(0x223344), .border_color = .rgb(0xff0000) },
            .active = .{ .background = .rgb(0x000000) },
            .focus = .{ .border_color = .rgb(0xffffff) },
        },
        .text = .{ .color = .rgb(0xffffff), .size = 18, .weight = .semibold, .line_height = 24 },
    };
    try std.testing.expectEqualDeep(written, app.class("card"));
    try std.testing.expectEqual(0, app.unmapped.len);
    // Known in the compiler, so a constant in the binary.
    const card = comptime app.class("card");
    comptime std.debug.assert(card.box.gap.? == 4);
}

test "a box built from a class equals the box written out" {
    const app = comptime sheet(".button { padding: 6px 12px; border-radius: 6px; background: #333 } .button:hover { background: #444 }");
    const from_css = (style.Box{ .clickable = true }).with(app.class("button").box);
    const written: style.Box = .{
        .clickable = true,
        .padding = .symmetric(12, 6),
        .radius = .all(6),
        .background = .rgb(0x333333),
        .hover = .{ .background = .rgb(0x444444) },
    };
    try std.testing.expectEqualDeep(written, from_css);
}

test "flex-grow grows the axes a class leaves unsized" {
    const app = comptime sheet(".fill { flex-grow: 1 } .row-item { flex-grow: 2; height: 30px }");
    try std.testing.expectEqual(style.Sizing{ .grow = 1 }, app.class("fill").box.width.?);
    try std.testing.expectEqual(style.Sizing{ .grow = 1 }, app.class("fill").box.height.?);
    try std.testing.expectEqual(style.Sizing{ .grow = 2 }, app.class("row-item").box.width.?);
    try std.testing.expectEqual(style.Sizing{ .fixed = 30 }, app.class("row-item").box.height.?);
}

test "what zui does not map stays in the sheet and is listed" {
    const app = comptime sheet(
        \\.a { display: grid; padding: 1em; color: rebeccapurple; gap: 4px; }
        \\.a:hover { padding: 2px }
        \\.list > .item { color: red }
        \\@media (width > 600px) { .a { gap: 8px } }
    );
    try std.testing.expectEqual(4, app.unmapped.len);
    const reasons = [_]Unmapped.Reason{ .property, .value, .value, .look };
    for (app.unmapped, reasons) |entry, reason| try std.testing.expectEqual(reason, entry.reason);
    try std.testing.expectEqualStrings("display", app.sheet.propertyName(app.sheet.declarations[app.unmapped[0].declaration]));
    try std.testing.expectEqual(4, app.class("a").box.gap.?);
    try std.testing.expectEqual(1, app.classes.len);
    try std.testing.expectEqual(5, app.sheet.rules.len);
}

test "cursor names a pointer shape" {
    const app = comptime sheet(".link { cursor: pointer } .split { cursor: col-resize } .odd { cursor: url(hand.png), auto }");
    try std.testing.expectEqual(style.Cursor.pointer, app.class("link").box.cursor.?);
    try std.testing.expectEqual(style.Cursor.col_resize, app.class("split").box.cursor.?);
    try std.testing.expectEqual(null, app.class("odd").box.cursor);
    try std.testing.expectEqual(Unmapped.Reason.value, app.unmapped[0].reason);
}

test "classes compose" {
    const app = comptime sheet(".button { padding: 4px; color: black } .danger { background: red; color: white }");
    const both = app.class("button").with(app.class("danger"));
    try std.testing.expectEqual(geometry.Edges.all(4), both.box.padding.?);
    try std.testing.expectEqual(Color.rgb(0xff0000), both.box.background.?);
    try std.testing.expectEqual(Color.rgb(0xffffff), both.text.color.?);
}

test "an escaped class name" {
    const app = comptime sheet(".sm\\:p-4 { padding: 16px }");
    try std.testing.expectEqual(geometry.Edges.all(16), app.class("sm:p-4").box.padding.?);
}

test "a sheet compiled at run time equals the same sheet compiled in the compiler" {
    const source =
        \\.card { padding: 8px; border: 1px solid red; display: grid; &:hover { background: #222 } }
        \\.card:focus { border-color: blue; padding: 2px }
        \\.sm\:p-4 { padding: 16px }
        \\.grow { flex-grow: 1 }
        \\.list > .item { color: red }
    ;
    const at_compile_time = comptime sheet(source);
    var parsed = try Sheet.parse(std.testing.allocator, source, null);
    defer parsed.deinit(std.testing.allocator);
    var at_run_time = try compile(std.testing.allocator, &parsed);
    defer at_run_time.deinit(std.testing.allocator);
    try std.testing.expectEqual(3, at_run_time.classes.len);
    try std.testing.expectEqual(at_compile_time.classes.len, at_run_time.classes.len);
    for (at_compile_time.classes, at_run_time.classes) |expected, actual| {
        try std.testing.expectEqualStrings(expected.name, actual.name);
        try std.testing.expectEqualDeep(expected.class, actual.class);
    }
    try std.testing.expectEqualStrings("sm:p-4", at_run_time.classes[1].name);
    try std.testing.expectEqualSlices(Unmapped, at_compile_time.unmapped, at_run_time.unmapped);
    try std.testing.expectEqual(2, at_run_time.unmapped.len);
}

test "a disabled rule sets the look of a disabled element" {
    const app = comptime sheet(".button { background: #333; &:disabled { border-color: #999 } } .button:disabled { background: #999 }");
    const look: style.Partial(style.Look) = .{ .background = .rgb(0x999999), .border_color = .rgb(0x999999) };
    try std.testing.expectEqualDeep(look, app.class("button").box.disabled);
    try std.testing.expectEqual(0, app.unmapped.len);
}

test "a class that sets only a border's color keeps the widths of the class under it" {
    const app = comptime sheet(".edged { border: 3px solid #111 } .red { border-color: red } .wide { border-width: 1px 2px }");
    const box = (style.Box{}).with(app.class("edged").with(app.class("red")).box);
    try std.testing.expectEqual(style.Border{ .widths = .all(3), .color = .rgb(0xff0000) }, box.border);
    try std.testing.expectEqual(box, (style.Box{}).with(app.class("edged").box).with(app.class("red").box));
    const wide = (style.Box{}).with(app.class("red").box).with(app.class("wide").box);
    try std.testing.expectEqual(style.Border{ .widths = .{ .top = 1, .right = 2, .bottom = 1, .left = 2 }, .color = .rgb(0xff0000) }, wide.border);
}

test "box-shadow maps one outer shadow with its color, and lists what zui cannot draw" {
    const app = comptime sheet(
        \\.raised { box-shadow: 0 4px 12px -2px rgba(0, 0, 0, 0.25) }
        \\.left { box-shadow: #123456 -3px 2px }
        \\.flat { box-shadow: none }
        \\.inset { box-shadow: inset 0 1px 2px black }
        \\.two { box-shadow: 0 1px 2px black, 0 2px 4px black }
        \\.plain { box-shadow: 0 1px 2px }
        \\.split { box-shadow: 1px red 2px }
    );
    const raised: style.Shadow = .{ .offset = .{ .y = 4 }, .blur = 12, .spread = -2, .color = .rgba(0x00000040) };
    try std.testing.expectEqual(raised, app.class("raised").box.shadow.?.?);
    const left: style.Shadow = .{ .offset = .{ .x = -3, .y = 2 }, .color = .rgb(0x123456) };
    try std.testing.expectEqual(left, app.class("left").box.shadow.?.?);
    // `none` takes away a shadow that a class under it gives.
    try std.testing.expectEqual(@as(?style.Shadow, null), app.class("flat").box.shadow.?);
    try std.testing.expectEqual(null, (style.Box{}).with(app.class("raised").with(app.class("flat")).box).shadow);
    try std.testing.expectEqual(4, app.unmapped.len);
    for (app.unmapped) |entry| try std.testing.expectEqual(Unmapped.Reason.value, entry.reason);
}

test "linear-gradient maps two stops at any angle or side as a background, and lists the rest" {
    const app = comptime sheet(
        \\.down { background: linear-gradient(#000, #fff) }
        \\.right { background-image: linear-gradient(to right, red 0%, blue 100%) }
        \\.turn { background: linear-gradient(0.25turn, red, blue) }
        \\.rad { background: linear-gradient(3.14159265rad, red, blue) }
        \\.grad { background: linear-gradient(100grad, red, blue) }
        \\.zero { background: linear-gradient(0, red, blue) }
        \\.three { background: linear-gradient(red, white, blue) }
        \\.corner { background: linear-gradient(to top right, red, blue) }
        \\.hint { background: linear-gradient(red, 30%, blue) }
        \\.placed { background: linear-gradient(red 10%, blue) }
        \\.oklab { background: linear-gradient(in oklab, red, blue) }
        \\.repeat { background: repeating-linear-gradient(red, blue 10px) }
    );
    const down = app.class("down").box;
    try std.testing.expectEqual(style.Gradient{ .angle = 180, .from = .rgb(0x000000), .to = .rgb(0xffffff) }, down.gradient.?.?);
    // The shorthand resets the color under the image.
    try std.testing.expectEqual(Color.transparent, down.background.?);
    try std.testing.expectEqual(style.Gradient{ .angle = 90, .from = .rgb(0xff0000), .to = .rgb(0x0000ff) }, app.class("right").box.gradient.?.?);
    try std.testing.expectEqual(null, app.class("right").box.background);
    try std.testing.expectEqual(90, app.class("turn").box.gradient.?.?.angle);
    try std.testing.expectApproxEqAbs(180, app.class("rad").box.gradient.?.?.angle, 0.001);
    try std.testing.expectEqual(90, app.class("grad").box.gradient.?.?.angle);
    try std.testing.expectEqual(0, app.class("zero").box.gradient.?.?.angle);
    try std.testing.expectEqual(6, app.unmapped.len);
    for (app.unmapped) |entry| try std.testing.expectEqual(Unmapped.Reason.value, entry.reason);
}

test "background takes a color or none, and resets a gradient under it" {
    const app = comptime sheet(
        \\.fade { background: linear-gradient(red, blue) }
        \\.red { background: red }
        \\.tint { background-color: green }
        \\.none { background: none }
        \\.bare { background-image: none }
    );
    const fade = app.class("fade");
    try std.testing.expectEqual(null, (style.Box{}).with(fade.with(app.class("red")).box).gradient);
    try std.testing.expectEqual(Color.rgb(0xff0000), (style.Box{}).with(fade.with(app.class("red")).box).background);
    // A color alone leaves the image, which paints over it.
    const tinted = (style.Box{}).with(fade.with(app.class("tint")).box);
    try std.testing.expect(tinted.gradient != null);
    try std.testing.expectEqual(Color.rgb(0x008000), tinted.background);
    const none = (style.Box{ .background = .rgb(0x111111) }).with(fade.with(app.class("none")).box);
    try std.testing.expectEqual(null, none.gradient);
    try std.testing.expectEqual(Color.transparent, none.background);
    try std.testing.expectEqual(null, (style.Box{}).with(fade.with(app.class("bare")).box).gradient);
    try std.testing.expectEqual(0, app.unmapped.len);
}

test "opacity takes a number or a percentage, clamped to 0 to 1" {
    const app = comptime sheet(".half { opacity: 0.5 } .most { opacity: 80% } .over { opacity: 2 } .under { opacity: -1 } .word { opacity: auto }");
    try std.testing.expectEqual(0.5, app.class("half").box.opacity.?);
    try std.testing.expectApproxEqAbs(0.8, app.class("most").box.opacity.?, 0.0001);
    try std.testing.expectEqual(1, app.class("over").box.opacity.?);
    try std.testing.expectEqual(0, app.class("under").box.opacity.?);
    try std.testing.expectEqual(1, app.unmapped.len);
    try std.testing.expectEqual(Unmapped.Reason.value, app.unmapped[0].reason);
}

test "a state's rule sets a gradient, a text color, and the color of a shadow or a border of the class's size" {
    const app = comptime sheet(
        \\.go {
        \\  border: 2px solid #111;
        \\  box-shadow: 0 2px 4px rgba(0, 0, 0, 0.5);
        \\  background: linear-gradient(to right, #222, #333);
        \\  &:hover {
        \\    background: linear-gradient(to right, #444, #555);
        \\    box-shadow: 0 2px 4px #666;
        \\    border: 2px solid #777;
        \\    color: #888;
        \\  }
        \\  &:active { box-shadow: 0 8px 16px black; border: 4px solid black; background: none }
        \\  &:focus { border-color: #999; padding: 2px }
        \\}
        \\.go:disabled { color: #aaa; background-color: #bbb }
        \\.bare:hover { box-shadow: 0 1px 2px black; border: 1px solid black }
    );
    const box = app.class("go").box;
    const hover: style.Partial(style.Look) = .{
        .gradient = style.Gradient{ .angle = 90, .from = .rgb(0x444444), .to = .rgb(0x555555) },
        .shadow_color = .rgb(0x666666),
        .border_color = .rgb(0x777777),
        .color = .rgb(0x888888),
    };
    try std.testing.expectEqualDeep(hover, box.hover);
    try std.testing.expectEqualDeep(style.Partial(style.Look){}, box.active);
    try std.testing.expectEqualDeep(style.Partial(style.Look){ .border_color = .rgb(0x999999) }, box.focus);
    try std.testing.expectEqualDeep(style.Partial(style.Look){ .color = .rgb(0xaaaaaa), .background = .rgb(0xbbbbbb) }, box.disabled);
    // A shadow or a border of another size, an image taken away, a padding,
    // and a shadow or a border over a class that declares none need layout
    // or a record that a look does not have.
    const reasons = [_]Unmapped.Reason{ .look, .look, .look, .look, .look, .look };
    try std.testing.expectEqual(reasons.len, app.unmapped.len);
    for (app.unmapped, reasons) |entry, reason| try std.testing.expectEqual(reason, entry.reason);
}

test "declarations after a nested rule belong to the class, and a state inside a state makes no look" {
    const app = comptime sheet(
        \\.card { padding: 4px; &:hover { background: red } gap: 2px; @media (width > 1px) { gap: 9px } border-radius: 3px }
        \\.card:focus { border-color: blue; &:hover { background: green } }
    );
    const box = app.class("card").box;
    try std.testing.expectEqual(@as(?f32, 2), box.gap);
    try std.testing.expectEqual(@as(?geometry.Corners, .all(3)), box.radius);
    try std.testing.expectEqual(@as(??Color, .rgb(0xff0000)), box.hover.background);
    try std.testing.expectEqual(@as(??Color, .rgb(0x0000ff)), box.focus.border_color);
    try std.testing.expectEqual(0, app.unmapped.len);
}
