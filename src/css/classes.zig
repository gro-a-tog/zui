//! A sheet compiled into zui's styles: each class a rule names becomes a
//! `style.Partial(style.Box)` and a `style.Inherited`, folded into one
//! constant in the compiler.
//!
//! A rule makes a class when its selector is a class alone, `.card`, or a
//! class and one state, `.card:hover`, `:active`, `:focus` or `:disabled`,
//! or when it is nested in such a rule as `&:hover`. A state's rule sets the
//! element's look for that state, which zui applies by rewriting the
//! element's records, so it runs no layout and sets only what `style.Look`
//! has. Every other rule, such as `.list > .item` or one inside `@media`,
//! stays in `Compiled.sheet` for the cascade to come, since it matches
//! against the tree and so would cost work every frame.
//!
//! A declaration whose property or value zui does not map yet, such as
//! `display: grid` or `padding: 1em`, is kept in the sheet and listed in
//! `Compiled.unmapped`, so a test can see what a sheet asks for that zui
//! does not draw. Later declarations win over earlier ones, as they do in
//! the cascade for rules of one specificity.
//!
//! The merge over the partial follows `style.merge`, and the comptime
//! entry point follows how `std.fmt.comptimePrint` turns a value known in
//! the compiler into a constant.

const std = @import("std");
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
        /// A state's look cannot set the property, since a look runs no
        /// layout.
        look,
        /// zui has no look for the state, such as `:disabled` before `Box`
        /// has a field for it.
        state,
    };
};

pub const Compiled = struct {
    sheet: Sheet,
    classes: []const Named,
    unmapped: []const Unmapped,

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
};

/// Parses `source` and compiles its classes, in the compiler. Text that is
/// not valid CSS is a compile error that names the line and the column.
pub fn sheet(comptime source: [:0]const u8) Compiled {
    comptime {
        const parsed = Sheet.parseComptime(source);
        @setEvalBranchQuota(200_000 + 5_000 * parsed.declarations.len);
        var builder: Builder = .{ .sheet = &parsed };
        var top = parsed.topLevel();
        while (top.next()) |index| builder.rule(index);
        builder.finish();
        const classes = builder.classes[0..builder.len].*;
        const unmapped = builder.unmapped[0..builder.unmapped_len].*;
        return .{ .sheet = parsed, .classes = &classes, .unmapped = &unmapped };
    }
}

const Builder = struct {
    sheet: *const Sheet,
    classes: [max_classes]Compiled.Named = undefined,
    /// Per class: the weight of `flex-grow`, and whether the class sets its
    /// width and height itself, which `flex-grow` leaves alone.
    grow: [max_classes]?f32 = @splat(null),
    sizes_set: [max_classes][2]bool = @splat(.{ false, false }),
    len: usize = 0,
    unmapped: [max_unmapped]Unmapped = undefined,
    unmapped_len: usize = 0,

    const max_classes = 512;
    const max_unmapped = 1024;

    /// Compiles the style rule at `index` if it makes classes, and the
    /// rules nested in it that style a state.
    fn rule(b: *Builder, index: u32) void {
        const r = b.sheet.rules[index];
        if (r.kind != .style) return;
        var parts = r.selectors.start;
        while (parts < r.selectors.end) {
            const complex = b.sheet.selectors[parts].complex;
            if (b.classSelector(parts + 1, complex.end)) |target| {
                b.declarations(target.class, target.state, r.declarations);
                var inside = b.sheet.children(index);
                while (inside.next()) |child| b.nested(target.class, child);
            }
            parts = complex.end;
        }
    }

    /// A rule nested in a class's rule: `&:hover` and its kin.
    fn nested(b: *Builder, class: usize, index: u32) void {
        const r = b.sheet.rules[index];
        if (r.kind != .style) return;
        var parts = r.selectors.start;
        while (parts < r.selectors.end) {
            const complex = b.sheet.selectors[parts].complex;
            const body = b.sheet.selectors[parts + 1 .. complex.end];
            if (body.len == 2 and body[0] == .nesting and body[1] == .pseudo_class) {
                if (stateOf(body[1].pseudo_class.kind)) |state| b.declarations(class, state, r.declarations);
            }
            parts = complex.end;
        }
    }

    const Target = struct { class: usize, state: ?State };

    /// The class that the parts `start..end` of one complex selector name,
    /// if they are a class alone or a class and a state.
    fn classSelector(b: *Builder, start: u32, end: u32) ?Target {
        const parts = b.sheet.selectors[start..end];
        if (parts.len == 0 or parts.len > 2 or parts[0] != .class) return null;
        var state: ?State = null;
        if (parts.len == 2) {
            if (parts[1] != .pseudo_class) return null;
            state = stateOf(parts[1].pseudo_class.kind) orelse return null;
        }
        return .{ .class = b.find(parts[0].class), .state = state };
    }

    /// The index of the class named at `loc`, added if it is new.
    fn find(b: *Builder, loc: Token.Loc) usize {
        const name = decode(loc.slice(b.sheet.source));
        for (b.classes[0..b.len], 0..) |named, i| {
            if (std.mem.eql(u8, named.name, name)) return i;
        }
        if (b.len == max_classes) @compileError("a sheet compiles at most 512 classes");
        b.classes[b.len] = .{ .name = name, .class = .{} };
        b.len += 1;
        return b.len - 1;
    }

    fn declarations(b: *Builder, class: usize, state: ?State, range: Sheet.Range) void {
        for (range.start..range.end) |i| b.declaration(class, state, @intCast(i));
    }

    fn skip(b: *Builder, index: u32, reason: Unmapped.Reason) void {
        if (b.unmapped_len == max_unmapped) @compileError("a sheet lists at most 1024 declarations zui does not map");
        b.unmapped[b.unmapped_len] = .{ .declaration = index, .reason = reason };
        b.unmapped_len += 1;
    }

    fn declaration(b: *Builder, class: usize, state: ?State, index: u32) void {
        const d = b.sheet.declarations[index];
        const mapping = properties.mapping(d.property) orelse return b.skip(index, .property);
        var values: Values = .{ .sheet = b.sheet, .index = d.value.start, .end = d.value.end };
        const target = &b.classes[class].class;
        if (state) |s| {
            if (!mapping.in_look) return b.skip(index, .look);
            const field = @tagName(s);
            if (!@hasField(style.Box, field)) return b.skip(index, .state);
            const color = values.color() orelse return b.skip(index, .value);
            if (!values.isEnd()) return b.skip(index, .value);
            var look: style.Look = @field(target.box, field) orelse .{};
            if (std.mem.eql(u8, mapping.fields[0], "background")) look.background = color else look.border_color = color;
            @field(target.box, field) = look;
            return;
        }
        if (!b.apply(class, mapping.property, &values) or !values.isEnd()) b.skip(index, .value);
    }

    /// Reads the value of `property` and sets what it maps to. Returns
    /// false when zui cannot read the value, having set nothing.
    fn apply(b: *Builder, class: usize, property: []const u8, values: *Values) bool {
        const box = &b.classes[class].class.box;
        const inherited = &b.classes[class].class.text;
        const eql = std.mem.eql;
        if (eql(u8, property, "padding")) {
            box.padding = values.edges() orelse return false;
        } else if (eql(u8, property, "gap")) {
            box.gap = values.length() orelse return false;
        } else if (eql(u8, property, "width") or eql(u8, property, "height")) {
            const sizing = values.sizing() orelse return false;
            const axis: usize = if (eql(u8, property, "width")) 0 else 1;
            if (axis == 0) box.width = sizing else box.height = sizing;
            b.sizes_set[class][axis] = true;
        } else if (eql(u8, property, "flex-grow")) {
            b.grow[class] = values.number() orelse return false;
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
        } else if (eql(u8, property, "background-color") or eql(u8, property, "background")) {
            box.background = values.color() orelse return false;
        } else if (eql(u8, property, "border")) {
            const parts = values.border() orelse return false;
            var border = box.border orelse style.Border{};
            border.widths = .all(parts.width orelse 0);
            border.color = parts.color orelse border.color;
            box.border = border;
        } else if (eql(u8, property, "border-width")) {
            var border = box.border orelse style.Border{};
            border.widths = values.edges() orelse return false;
            box.border = border;
        } else if (eql(u8, property, "border-color")) {
            var border = box.border orelse style.Border{};
            border.color = values.color() orelse return false;
            box.border = border;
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
        for (b.classes[0..b.len], b.grow[0..b.len], b.sizes_set[0..b.len]) |*named, grow, set| {
            const weight = grow orelse continue;
            if (!set[0]) named.class.box.width = .{ .grow = weight };
            if (!set[1]) named.class.box.height = .{ .grow = weight };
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

/// A class's name with its escapes decoded, in the compiler.
fn decode(comptime raw: []const u8) []const u8 {
    comptime {
        var buffer: [raw.len * 4]u8 = undefined;
        var len: usize = 0;
        var it: tokenizer.CodePoints = .{ .raw = raw };
        while (it.next()) |c| len += std.unicode.utf8Encode(c, buffer[len..]) catch unreachable;
        const name = buffer[0..len].*;
        return &name;
    }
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
        const source = v.textOf(token);
        const value: f32 = switch (token.tag) {
            .dimension => if (tokenizer.eqlKeyword(tokenizer.unit(source), "px")) @floatCast(tokenizer.numberValue(source)) else return null,
            .number => if (tokenizer.numberValue(source) == 0) 0 else return null,
            else => return null,
        };
        return if (value < 0) null else value;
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
