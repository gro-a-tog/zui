//! Reads the rules of a style sheet one at a time, and each rule's
//! declarations one at a time, as typed values of zui's styles. It
//! allocates nothing, so it runs at compile time as well as at run time.
//!
//! Modelled on `std/zon/parse.zig` for the typed values and the
//! `Diagnostics` a failure fills in, and on `std/zig/Ast.zig` for an error
//! that is a tag and a token, which `Diagnostics.format` turns into a
//! message only when someone reads it.
//!
//! The subset is a class and at most one state: `.card`, `.card:hover`,
//! `.card:active`, `.card:focus` and `.card:disabled`, in lists separated by
//! commas. A selector that matches against the tree, such as `.list .item`,
//! `.a > .b`, `.a + .b` or `:nth-child(2)`, is refused: whether it matches
//! depends on an element's neighbors, so zui would have to match it again
//! every frame for every element, and a class costs nothing after the
//! compiler has merged it.

const std = @import("std");
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const text = @import("../text.zig");
const tokenizer = @import("tokenizer.zig");
const Color = geometry.Color;
const Token = tokenizer.Token;
const Tokenizer = tokenizer.Tokenizer;

pub const Error = error{ParseCss};

/// The state a rule's looks apply in. `none` is the element itself.
pub const State = enum {
    none,
    hover,
    active,
    focus,
    disabled,
};

/// One selector of the subset: a class, and the state its rule styles.
pub const Selector = struct {
    class: []const u8,
    state: State,
};

/// The selectors of one rule.
pub const Rule = struct {
    buffer: [max_selectors]Selector,
    len: usize,

    /// The most selectors one rule may list.
    pub const max_selectors = 16;

    pub fn selectors(rule: *const Rule) []const Selector {
        return rule.buffer[0..rule.len];
    }
};

/// A property zui has a field for. Each is the CSS name with `_` for `-`.
pub const Property = enum {
    padding,
    gap,
    width,
    height,
    flex_grow,
    flex_direction,
    align_items,
    justify_content,
    background_color,
    background,
    border,
    border_width,
    border_color,
    border_radius,
    color,
    font_size,
    font_weight,
    line_height,

    /// The name as it is written in a sheet.
    pub fn cssName(property: Property) []const u8 {
        return switch (property) {
            inline else => |tag| comptime name: {
                var buffer: [@tagName(tag).len]u8 = @tagName(tag)[0..].*;
                std.mem.replaceScalar(u8, &buffer, '_', '-');
                const final = buffer;
                break :name &final;
            },
        };
    }

    fn fromCssName(name: []const u8) ?Property {
        inline for (@typeInfo(Property).@"enum".field_names) |field_name| {
            const property = @field(Property, field_name);
            if (std.mem.eql(u8, name, comptime property.cssName())) return property;
        }
        return null;
    }

    /// The field of `style.Look` that it sets in a state, or null when a
    /// look cannot set it, since a look runs no layout.
    pub fn lookField(property: Property) ?[]const u8 {
        return switch (property) {
            .background_color, .background => "background",
            .border_color => "border_color",
            else => null,
        };
    }

    /// What it takes, for an error that names a value it cannot read.
    fn expected(property: Property) []const u8 {
        return switch (property) {
            .padding => "1 to 4 lengths in px",
            .border_width => "1 to 4 lengths in px",
            .border_radius => "1 to 4 radii in px",
            .gap => "a length in px",
            .width, .height => "a length in px, a percentage, auto or fit-content",
            .flex_grow => "a number",
            .flex_direction => "row or column",
            .align_items => "flex-start, start, center, flex-end, end or stretch",
            .justify_content => "flex-start, start, center, flex-end, end or space-between",
            .background_color, .background, .border_color, .color => "a color: #rgb, #rrggbb, rgb(), rgba() or a basic name",
            .border => "a width in px, solid or none, and a color",
            .font_size => "a size in px",
            .font_weight => "normal, bold, 400, 500, 600 or 700",
            .line_height => "a length in px or normal",
        };
    }
};

/// A border's shorthand: the parts it names. `none` names a width of 0.
pub const BorderShorthand = struct {
    width: ?f32 = null,
    color: ?Color = null,
};

/// The value of one declaration, typed as the field of `style.Box` or of
/// the text style that it sets.
pub const Value = union(Property) {
    padding: geometry.Edges,
    gap: f32,
    width: style.Sizing,
    height: style.Sizing,
    flex_grow: f32,
    flex_direction: style.Direction,
    align_items: style.AlignCross,
    justify_content: style.AlignMain,
    background_color: Color,
    background: Color,
    border: BorderShorthand,
    border_width: geometry.Edges,
    border_color: Color,
    border_radius: geometry.Corners,
    color: Color,
    font_size: f32,
    font_weight: text.Font.Weight,
    line_height: ?f32,
};

pub const Declaration = struct {
    value: Value,
    /// Where the property's name is.
    loc: Token.Loc,
};

/// Why a sheet failed to parse, and where. Modelled on `std.zon.parse.Diagnostics`.
pub const Diagnostics = struct {
    source: [:0]const u8 = "",
    tag: Tag = .expected_selector,
    loc: Token.Loc = .{ .start = 0, .end = 0 },
    property: ?Property = null,
    state: State = .none,

    pub const Tag = enum {
        expected_selector,
        element_selector,
        id_selector,
        universal_selector,
        tree_selector,
        compound_selector,
        unknown_state,
        pseudo_element,
        at_rule,
        too_many_selectors,
        expected_l_brace,
        expected_property,
        unknown_property,
        expected_colon,
        missing_value,
        invalid_value,
        negative_value,
        unsupported_unit,
        extra_value,
        important,
        not_in_look,
        unterminated_block,
        invalid_byte,
    };

    /// Where the error is, counting lines and columns from 1.
    pub fn location(diagnostics: *const Diagnostics) struct { line: usize, column: usize } {
        const loc = std.zig.findLineColumn(diagnostics.source, diagnostics.loc.start);
        return .{ .line = loc.line + 1, .column = loc.column + 1 };
    }

    /// The text of the token the error is at.
    pub fn lexeme(diagnostics: *const Diagnostics) []const u8 {
        return diagnostics.source[diagnostics.loc.start..diagnostics.loc.end];
    }

    /// Writes `line:column: message`.
    pub fn format(diagnostics: *const Diagnostics, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const where = diagnostics.location();
        try w.print("{d}:{d}: ", .{ where.line, where.column });
        const found = diagnostics.lexeme();
        switch (diagnostics.tag) {
            .expected_selector => try w.print("expected a class selector such as .card, found '{s}'", .{found}),
            .element_selector => try w.print("'{s}' selects an element type, and zui has none; select a class such as .{s}", .{ found, found }),
            .id_selector => try w.print("'{s}' selects an id, and zui selects only classes", .{found}),
            .universal_selector => try w.writeAll("'*' selects every element, and zui selects only classes"),
            .tree_selector => try w.print("'{s}' matches against the tree, which would cost work every frame; give the element a class of its own", .{found}),
            .compound_selector => try w.writeAll("a selector names one class; merge classes in Zig with with()"),
            .unknown_state => try w.print("':{s}' is not a state zui has; it has :hover, :active, :focus and :disabled", .{found}),
            .pseudo_element => try w.print("'::{s}' is a pseudo-element, and zui has none", .{found}),
            .at_rule => try w.writeAll("an at-rule such as @media is outside the subset zui reads"),
            .too_many_selectors => try w.print("a rule lists at most {d} selectors", .{Rule.max_selectors}),
            .expected_l_brace => try w.print("expected '{{' or ',' after the selector, found '{s}'", .{found}),
            .expected_property => try w.print("expected a property name, found '{s}'", .{found}),
            .unknown_property => try w.print("zui has no field for the property '{s}'", .{found}),
            .expected_colon => try w.print("expected ':' after the property, found '{s}'", .{found}),
            .missing_value => try w.print("'{s}' needs a value: {s}", .{ diagnostics.property.?.cssName(), diagnostics.property.?.expected() }),
            .invalid_value => try w.print("'{s}' takes {s}, not '{s}'", .{ diagnostics.property.?.cssName(), diagnostics.property.?.expected(), found }),
            .negative_value => try w.print("'{s}' cannot be negative", .{diagnostics.property.?.cssName()}),
            .unsupported_unit => try w.print("'{s}' takes lengths in px, not '{s}'", .{ diagnostics.property.?.cssName(), found }),
            .extra_value => try w.print("'{s}' takes {s}; '{s}' is one value too many", .{ diagnostics.property.?.cssName(), diagnostics.property.?.expected(), found }),
            .important => try w.writeAll("!important is outside the subset; a later rule or with() overrides"),
            .not_in_look => try w.print("a :{t} look cannot set '{s}', since a look runs no layout; it sets background-color and border-color", .{ diagnostics.state, diagnostics.property.?.cssName() }),
            .unterminated_block => try w.writeAll("the rule's '{' has no '}'"),
            .invalid_byte => try w.writeAll("a comment that never ends, or a byte outside ASCII"),
        }
    }
};

/// Reads a sheet. Call `nextRule`, then `nextDeclaration` until it returns
/// null, and again. After an error, `diagnostics` says why.
pub const Parser = struct {
    tokenizer: Tokenizer,
    diagnostics: ?*Diagnostics,
    /// The state of the rule being read, which limits what it may set.
    state: State = .none,
    in_block: bool = false,

    pub fn init(source: [:0]const u8, diagnostics: ?*Diagnostics) Parser {
        if (diagnostics) |d| d.* = .{ .source = source };
        return .{ .tokenizer = .init(source), .diagnostics = diagnostics };
    }

    /// Returns the selectors of the next rule, or null at the end of the
    /// sheet. Declarations left unread in the rule before are skipped.
    pub fn nextRule(p: *Parser) Error!?Rule {
        while (p.in_block) _ = try p.nextDeclaration();
        var rule: Rule = .{ .buffer = undefined, .len = 0 };
        var token = p.tokenizer.next();
        if (token.tag == .eof) return null;
        while (true) {
            if (rule.len == Rule.max_selectors) return p.fail(.too_many_selectors, token, .{});
            rule.buffer[rule.len], token = try p.selector(token);
            rule.len += 1;
            switch (token.tag) {
                .comma => token = p.tokenizer.next(),
                .l_brace => break,
                .period => return p.fail(.tree_selector, token, .{}),
                else => return p.fail(.expected_l_brace, token, .{}),
            }
        }
        // A rule that styles a state limits what all of it may set.
        p.state = .none;
        for (rule.selectors()) |listed| {
            if (listed.state != .none) {
                p.state = listed.state;
                break;
            }
        }
        p.in_block = true;
        return rule;
    }

    /// Reads one selector starting at `token`, and returns it with the token
    /// after it.
    fn selector(p: *Parser, token: Token) Error!struct { Selector, Token } {
        switch (token.tag) {
            .period => {},
            .ident => return p.fail(.element_selector, token, .{}),
            .hash => return p.fail(.id_selector, token, .{}),
            .colon => return p.fail(.tree_selector, token, .{}),
            .delim => return switch (p.byte(token)) {
                '*' => p.fail(.universal_selector, token, .{}),
                '@' => p.fail(.at_rule, token, .{}),
                '>', '+', '~' => p.fail(.tree_selector, token, .{}),
                else => p.fail(.expected_selector, token, .{}),
            },
            .invalid => return p.fail(.invalid_byte, token, .{}),
            else => return p.fail(.expected_selector, token, .{}),
        }
        const name = p.tokenizer.next();
        if (name.tag != .ident) return p.fail(.expected_selector, name, .{});
        // A selector ends at whitespace, so `.a .b` and `.a.b` differ only
        // in the byte after the name.
        var after = p.tokenizer.next();
        if (after.tag == .period and after.loc.start == name.loc.end) return p.fail(.compound_selector, after, .{});
        if (after.tag == .delim) switch (p.byte(after)) {
            '>', '+', '~' => return p.fail(.tree_selector, after, .{}),
            else => {},
        };
        var state: State = .none;
        if (after.tag == .colon) {
            const pseudo = p.tokenizer.next();
            switch (pseudo.tag) {
                .ident => state = std.meta.stringToEnum(State, p.lexeme(pseudo)) orelse
                    if (isTreeState(p.lexeme(pseudo))) return p.fail(.tree_selector, pseudo, .{}) else return p.fail(.unknown_state, pseudo, .{}),
                .function => return p.fail(.tree_selector, pseudo, .{}),
                .colon => {
                    const element = p.tokenizer.next();
                    return p.fail(.pseudo_element, element, .{});
                },
                else => return p.fail(.expected_selector, pseudo, .{}),
            }
            if (state == .none) return p.fail(.unknown_state, pseudo, .{});
            after = p.tokenizer.next();
        }
        return .{ .{ .class = p.lexeme(name), .state = state }, after };
    }

    /// Returns the next declaration of the rule, or null at its `}`.
    pub fn nextDeclaration(p: *Parser) Error!?Declaration {
        std.debug.assert(p.in_block);
        var token = p.tokenizer.next();
        while (token.tag == .semicolon) token = p.tokenizer.next();
        switch (token.tag) {
            .r_brace => {
                p.in_block = false;
                return null;
            },
            .ident => {},
            .eof => return p.fail(.unterminated_block, token, .{}),
            .invalid => return p.fail(.invalid_byte, token, .{}),
            else => return p.fail(.expected_property, token, .{}),
        }
        const property = Property.fromCssName(p.lexeme(token)) orelse return p.fail(.unknown_property, token, .{});
        if (p.state != .none and property.lookField() == null) return p.fail(.not_in_look, token, .{ .property = property });
        const colon = p.tokenizer.next();
        if (colon.tag != .colon) return p.fail(.expected_colon, colon, .{});

        var values: Values = .{ .parser = p, .property = property };
        const value: Value = switch (property) {
            .padding => .{ .padding = try values.edges() },
            .border_width => .{ .border_width = try values.edges() },
            .border_radius => .{ .border_radius = try values.corners() },
            .gap => .{ .gap = try values.length(.positive) },
            .font_size => .{ .font_size = try values.length(.positive) },
            .width => .{ .width = try values.sizing() },
            .height => .{ .height = try values.sizing() },
            .flex_grow => .{ .flex_grow = try values.number(.positive) },
            .flex_direction => .{ .flex_direction = try values.keyword(style.Direction, &.{
                .{ "row", .row },
                .{ "column", .column },
            }) },
            .align_items => .{ .align_items = try values.keyword(style.AlignCross, &.{
                .{ "flex-start", .start }, .{ "start", .start },
                .{ "center", .center },    .{ "flex-end", .end },
                .{ "end", .end },          .{ "stretch", .stretch },
            }) },
            .justify_content => .{ .justify_content = try values.keyword(style.AlignMain, &.{
                .{ "flex-start", .start }, .{ "start", .start },
                .{ "center", .center },    .{ "flex-end", .end },
                .{ "end", .end },          .{ "space-between", .space_between },
            }) },
            .font_weight => .{ .font_weight = try values.keyword(text.Font.Weight, &.{
                .{ "normal", .regular }, .{ "400", .regular },
                .{ "500", .medium },     .{ "600", .semibold },
                .{ "bold", .bold },      .{ "700", .bold },
            }) },
            .line_height => .{ .line_height = try values.lineHeight() },
            .background_color => .{ .background_color = try values.color() },
            .background => .{ .background = try values.color() },
            .border_color => .{ .border_color = try values.color() },
            .color => .{ .color = try values.color() },
            .border => .{ .border = try values.border() },
        };
        try values.end();
        return .{ .value = value, .loc = token.loc };
    }

    fn lexeme(p: *const Parser, token: Token) []const u8 {
        return p.tokenizer.buffer[token.loc.start..token.loc.end];
    }

    fn byte(p: *const Parser, token: Token) u8 {
        return p.tokenizer.buffer[token.loc.start];
    }

    fn fail(p: *Parser, tag: Diagnostics.Tag, token: Token, extra: struct { property: ?Property = null }) Error {
        if (p.diagnostics) |d| {
            d.tag = tag;
            d.loc = token.loc;
            d.property = extra.property;
            d.state = p.state;
        }
        return error.ParseCss;
    }
};

/// The pseudo-classes that match against an element's place in the tree.
fn isTreeState(name: []const u8) bool {
    const names = [_][]const u8{ "first-child", "last-child", "only-child", "first-of-type", "last-of-type", "only-of-type", "empty", "root", "has", "not", "is", "where" };
    for (names) |tree_name| {
        if (std.mem.eql(u8, name, tree_name)) return true;
    }
    return false;
}

const Sign = enum { positive, any };

/// The tokens of one declaration's value, read up to its `;` or `}`.
const Values = struct {
    parser: *Parser,
    property: Property,
    /// A token read ahead of where the reader is.
    peeked: ?Token = null,

    fn next(v: *Values) Token {
        if (v.peeked) |token| {
            v.peeked = null;
            return token;
        }
        return v.parser.tokenizer.next();
    }

    fn peek(v: *Values) Token {
        if (v.peeked == null) v.peeked = v.parser.tokenizer.next();
        return v.peeked.?;
    }

    fn isEnd(token: Token) bool {
        return switch (token.tag) {
            .semicolon, .r_brace, .eof => true,
            else => false,
        };
    }

    fn fail(v: *Values, tag: Diagnostics.Tag, token: Token) Error {
        return v.parser.fail(tag, token, .{ .property = v.property });
    }

    /// The first token of the value, which must be there.
    fn first(v: *Values) Error!Token {
        const token = v.next();
        if (isEnd(token)) return v.fail(.missing_value, token);
        return token;
    }

    /// Checks that the value has ended, and leaves a `}` for the parser.
    fn end(v: *Values) Error!void {
        const token = v.next();
        switch (token.tag) {
            .semicolon, .eof => {},
            .r_brace => v.parser.tokenizer.index = token.loc.start,
            .delim => if (v.parser.byte(token) == '!') return v.fail(.important, token) else return v.fail(.extra_value, token),
            else => return v.fail(.extra_value, token),
        }
    }

    fn float(v: *Values, digits: []const u8, token: Token) Error!f32 {
        return std.fmt.parseFloat(f32, digits) catch v.fail(.invalid_value, token);
    }

    fn checkSign(v: *Values, value: f32, sign: Sign, token: Token) Error!f32 {
        if (sign == .positive and value < 0) return v.fail(.negative_value, token);
        return value;
    }

    /// A length from a token already read: a number of px, or a bare 0.
    fn lengthOf(v: *Values, token: Token, sign: Sign) Error!f32 {
        const source = v.parser.lexeme(token);
        switch (token.tag) {
            .dimension => {
                const unit_start = std.mem.findLastAny(u8, source, "0123456789.").? + 1;
                if (!std.ascii.eqlIgnoreCase(source[unit_start..], "px")) return v.fail(.unsupported_unit, token);
                return v.checkSign(try v.float(source[0..unit_start], token), sign, token);
            },
            .number => {
                const value = try v.float(source, token);
                if (value != 0) return v.fail(.unsupported_unit, token);
                return value;
            },
            else => return v.fail(.invalid_value, token),
        }
    }

    fn length(v: *Values, sign: Sign) Error!f32 {
        return v.lengthOf(try v.first(), sign);
    }

    fn number(v: *Values, sign: Sign) Error!f32 {
        const token = try v.first();
        if (token.tag != .number) return v.fail(.invalid_value, token);
        return v.checkSign(try v.float(v.parser.lexeme(token), token), sign, token);
    }

    /// Reads 1 to 4 lengths, in CSS's order: top, right, bottom, left.
    fn lengths(v: *Values) Error![4]f32 {
        var found: [4]f32 = undefined;
        found[0] = try v.length(.positive);
        var len: usize = 1;
        while (len < 4 and !isEnd(v.peek())) : (len += 1) {
            found[len] = try v.lengthOf(v.next(), .positive);
        }
        return switch (len) {
            1 => @splat(found[0]),
            2 => .{ found[0], found[1], found[0], found[1] },
            3 => .{ found[0], found[1], found[2], found[1] },
            else => found,
        };
    }

    fn edges(v: *Values) Error!geometry.Edges {
        const l = try v.lengths();
        return .{ .top = l[0], .right = l[1], .bottom = l[2], .left = l[3] };
    }

    /// Radii in CSS's order: top left, top right, bottom right, bottom left,
    /// which `lengths` fills in the same pattern as the sides.
    fn corners(v: *Values) Error!geometry.Corners {
        const l = try v.lengths();
        return .{ .top_left = l[0], .top_right = l[1], .bottom_right = l[2], .bottom_left = l[3] };
    }

    fn sizing(v: *Values) Error!style.Sizing {
        const token = try v.first();
        switch (token.tag) {
            .percentage => {
                const source = v.parser.lexeme(token);
                const value = try v.checkSign(try v.float(source[0 .. source.len - 1], token), .positive, token);
                return .{ .percent = value / 100 };
            },
            .ident => {
                const name = v.parser.lexeme(token);
                if (std.mem.eql(u8, name, "auto") or std.mem.eql(u8, name, "fit-content")) return .auto;
                return v.fail(.invalid_value, token);
            },
            else => return .{ .fixed = try v.lengthOf(token, .positive) },
        }
    }

    fn keyword(v: *Values, T: type, comptime names: []const struct { []const u8, T }) Error!T {
        const token = try v.first();
        switch (token.tag) {
            .ident, .number => {},
            else => return v.fail(.invalid_value, token),
        }
        for (names) |entry| {
            if (std.mem.eql(u8, v.parser.lexeme(token), entry[0])) return entry[1];
        }
        return v.fail(.invalid_value, token);
    }

    fn lineHeight(v: *Values) Error!?f32 {
        const token = try v.first();
        if (token.tag == .ident and std.mem.eql(u8, v.parser.lexeme(token), "normal")) return null;
        return try v.lengthOf(token, .positive);
    }

    fn color(v: *Values) Error!Color {
        return v.colorOf(try v.first());
    }

    fn colorOf(v: *Values, token: Token) Error!Color {
        const source = v.parser.lexeme(token);
        switch (token.tag) {
            .hash => return parseHex(source[1..]) orelse v.fail(.invalid_value, token),
            .ident => return namedColor(source) orelse v.fail(.invalid_value, token),
            .function => {
                const name = source[0 .. source.len - 1];
                if (!std.mem.eql(u8, name, "rgb") and !std.mem.eql(u8, name, "rgba")) return v.fail(.invalid_value, token);
                return v.rgbFunction();
            },
            else => return v.fail(.invalid_value, token),
        }
    }

    /// The arguments of `rgb()` or `rgba()`, which take the same forms:
    /// three channels and an optional alpha, separated by commas, or by
    /// spaces with a `/` before the alpha.
    fn rgbFunction(v: *Values) Error!Color {
        var channels: [3]u8 = undefined;
        var token = v.next();
        var commas = false;
        for (&channels, 0..) |*slot, i| {
            if (i > 0) {
                if (i == 1) commas = token.tag == .comma;
                if (commas) {
                    if (token.tag != .comma) return v.fail(.invalid_value, token);
                    token = v.next();
                }
            }
            slot.* = try v.channel(token);
            token = v.next();
        }
        var opacity: u8 = 255;
        if ((commas and token.tag == .comma) or (!commas and token.tag == .slash)) {
            opacity = try v.alpha(v.next());
            token = v.next();
        }
        if (token.tag != .r_paren) return v.fail(.invalid_value, token);
        return .{ .r = channels[0], .g = channels[1], .b = channels[2], .a = opacity };
    }

    fn channel(v: *Values, token: Token) Error!u8 {
        const source = v.parser.lexeme(token);
        const value: f32 = switch (token.tag) {
            .number => try v.float(source, token),
            .percentage => try v.float(source[0 .. source.len - 1], token) * 2.55,
            else => return v.fail(.invalid_value, token),
        };
        if (value < 0 or value > 255) return v.fail(.invalid_value, token);
        return @intFromFloat(@round(value));
    }

    fn alpha(v: *Values, token: Token) Error!u8 {
        const source = v.parser.lexeme(token);
        const value: f32 = switch (token.tag) {
            .number => try v.float(source, token),
            .percentage => try v.float(source[0 .. source.len - 1], token) / 100,
            else => return v.fail(.invalid_value, token),
        };
        if (value < 0 or value > 1) return v.fail(.invalid_value, token);
        return @intFromFloat(@round(value * 255));
    }

    /// The parts of `border` in any order: a width, a style, and a color.
    /// zui draws only solid borders, so the style is `solid` or `none`.
    fn border(v: *Values) Error!BorderShorthand {
        var shorthand: BorderShorthand = .{};
        var token = try v.first();
        while (true) {
            const source = v.parser.lexeme(token);
            if (token.tag == .ident and std.mem.eql(u8, source, "solid")) {
                // The width and color carry it.
            } else if (token.tag == .ident and std.mem.eql(u8, source, "none")) {
                shorthand.width = 0;
            } else if ((token.tag == .dimension or token.tag == .number) and shorthand.width == null) {
                shorthand.width = try v.lengthOf(token, .positive);
            } else if (shorthand.color == null) {
                shorthand.color = try v.colorOf(token);
            } else return v.fail(.extra_value, token);
            if (isEnd(v.peek())) return shorthand;
            token = v.next();
        }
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

/// The basic colors of CSS 2.1, and `transparent`.
const named_colors = std.StaticStringMap(Color).initComptime(.{
    .{ "transparent", Color.transparent },
    .{ "black", Color.rgb(0x000000) },
    .{ "silver", Color.rgb(0xc0c0c0) },
    .{ "gray", Color.rgb(0x808080) },
    .{ "grey", Color.rgb(0x808080) },
    .{ "white", Color.rgb(0xffffff) },
    .{ "maroon", Color.rgb(0x800000) },
    .{ "red", Color.rgb(0xff0000) },
    .{ "purple", Color.rgb(0x800080) },
    .{ "fuchsia", Color.rgb(0xff00ff) },
    .{ "green", Color.rgb(0x008000) },
    .{ "lime", Color.rgb(0x00ff00) },
    .{ "olive", Color.rgb(0x808000) },
    .{ "yellow", Color.rgb(0xffff00) },
    .{ "navy", Color.rgb(0x000080) },
    .{ "blue", Color.rgb(0x0000ff) },
    .{ "teal", Color.rgb(0x008080) },
    .{ "aqua", Color.rgb(0x00ffff) },
    .{ "orange", Color.rgb(0xffa500) },
});

fn namedColor(name: []const u8) ?Color {
    return named_colors.get(name);
}

/// Parses `source` whole and returns its only declaration, for the tests.
fn parseOne(source: [:0]const u8, diagnostics: *Diagnostics) Error!Value {
    var parser: Parser = .init(source, diagnostics);
    _ = (try parser.nextRule()).?;
    const declaration = (try parser.nextDeclaration()).?;
    std.debug.assert(try parser.nextDeclaration() == null);
    return declaration.value;
}

fn expectValue(expected: Value, comptime declaration: []const u8) !void {
    var diagnostics: Diagnostics = .{};
    const value = parseOne(".a { " ++ declaration ++ " }", &diagnostics) catch |err| {
        std.debug.print("{f}\n", .{diagnostics});
        return err;
    };
    try std.testing.expectEqual(expected, value);
}

fn readAll(parser: *Parser) Error!void {
    while (try parser.nextRule()) |_| {
        while (try parser.nextDeclaration()) |_| {}
    }
}

fn expectFailure(tag: Diagnostics.Tag, line: usize, column: usize, source: [:0]const u8) !void {
    var diagnostics: Diagnostics = .{};
    var parser: Parser = .init(source, &diagnostics);
    try std.testing.expectError(error.ParseCss, readAll(&parser));
    try std.testing.expectEqual(tag, diagnostics.tag);
    const where = diagnostics.location();
    try std.testing.expectEqual(line, where.line);
    try std.testing.expectEqual(column, where.column);
}

test "rules and states" {
    var parser: Parser = .init(
        \\/* buttons */
        \\.button, .link { padding: 4px }
        \\.button:hover { background-color: red; }
        \\.empty {}
    , null);
    const first = (try parser.nextRule()).?;
    try std.testing.expectEqual(2, first.len);
    try std.testing.expectEqualStrings("button", first.selectors()[0].class);
    try std.testing.expectEqualStrings("link", first.selectors()[1].class);
    // A rule's declarations are skipped when nobody reads them.
    const hover = (try parser.nextRule()).?;
    try std.testing.expectEqual(State.hover, hover.selectors()[0].state);
    try std.testing.expectEqual(Color.rgb(0xff0000), (try parser.nextDeclaration()).?.value.background_color);
    try std.testing.expectEqual(null, try parser.nextDeclaration());
    const empty = (try parser.nextRule()).?;
    try std.testing.expectEqualStrings("empty", empty.selectors()[0].class);
    try std.testing.expectEqual(null, try parser.nextDeclaration());
    try std.testing.expectEqual(null, try parser.nextRule());
}

test "lengths" {
    try expectValue(.{ .padding = .all(8) }, "padding: 8px;");
    try expectValue(.{ .padding = .symmetric(12, 6) }, "padding: 6px 12px");
    try expectValue(.{ .padding = .{ .top = 1, .right = 2, .bottom = 3, .left = 2 } }, "padding: 1px 2px 3px;");
    try expectValue(.{ .padding = .{ .top = 1, .right = 2, .bottom = 3, .left = 4 } }, "padding: 1px 2px 3px 4px;");
    try expectValue(.{ .gap = 0 }, "gap: 0;");
    try expectValue(.{ .gap = 2.5 }, "gap: 2.5PX;");
    try expectValue(.{ .border_radius = .{ .top_left = 1, .top_right = 2, .bottom_right = 1, .bottom_left = 2 } }, "border-radius: 1px 2px;");
    try expectValue(.{ .font_size = 18 }, "font-size: 18px;");
    try expectValue(.{ .line_height = 20 }, "line-height: 20px;");
    try expectValue(.{ .line_height = null }, "line-height: normal;");
}

test "sizes" {
    try expectValue(.{ .width = .{ .fixed = 120 } }, "width: 120px;");
    try expectValue(.{ .width = .{ .percent = 0.5 } }, "width: 50%;");
    try expectValue(.{ .height = .auto }, "height: auto;");
    try expectValue(.{ .height = .auto }, "height: fit-content;");
    try expectValue(.{ .flex_grow = 2 }, "flex-grow: 2;");
}

test "keywords" {
    try expectValue(.{ .flex_direction = .row }, "flex-direction: row;");
    try expectValue(.{ .align_items = .center }, "align-items: center;");
    try expectValue(.{ .align_items = .end }, "align-items: flex-end;");
    try expectValue(.{ .justify_content = .space_between }, "justify-content: space-between;");
    try expectValue(.{ .font_weight = .semibold }, "font-weight: 600;");
    try expectValue(.{ .font_weight = .bold }, "font-weight: bold;");
}

test "colors" {
    try expectValue(.{ .color = .rgb(0x112233) }, "color: #112233;");
    try expectValue(.{ .color = .rgb(0x112233) }, "color: #123;");
    try expectValue(.{ .color = .rgba(0x11223344) }, "color: #1234;");
    try expectValue(.{ .color = .rgba(0x11223344) }, "color: #11223344;");
    try expectValue(.{ .color = .rgb(0x0a141e) }, "color: rgb(10, 20, 30);");
    try expectValue(.{ .color = .rgba(0x0a141e80) }, "color: rgba(10, 20, 30, 0.5);");
    try expectValue(.{ .color = .rgba(0x0a141e80) }, "color: rgb(10 20 30 / 50%);");
    try expectValue(.{ .color = .rgb(0xff0000) }, "color: rgb(100% 0% 0%);");
    try expectValue(.{ .color = .rgb(0x008080) }, "color: teal;");
    try expectValue(.{ .background_color = .transparent }, "background-color: transparent;");
    try expectValue(.{ .border = .{ .width = 1, .color = .rgb(0x000000) } }, "border: 1px solid black;");
    try expectValue(.{ .border = .{ .width = 2, .color = .rgb(0x00ff00) } }, "border: #0f0 2px;");
    try expectValue(.{ .border = .{ .width = 0 } }, "border: none;");
}

test "selectors outside the subset" {
    try expectFailure(.element_selector, 1, 1, "div { }");
    try expectFailure(.id_selector, 1, 1, "#main { }");
    try expectFailure(.universal_selector, 1, 1, "* { }");
    try expectFailure(.at_rule, 2, 1, ".a {}\n@media screen { }");
    try expectFailure(.tree_selector, 1, 4, ".a .b { }");
    try expectFailure(.tree_selector, 1, 4, ".a > .b { }");
    try expectFailure(.tree_selector, 1, 3, ".a+.b { }");
    try expectFailure(.tree_selector, 1, 4, ".a:nth-child(2) { }");
    try expectFailure(.tree_selector, 1, 4, ".a:first-child { }");
    try expectFailure(.compound_selector, 1, 3, ".a.b { }");
    try expectFailure(.unknown_state, 1, 4, ".a:visited { }");
    try expectFailure(.pseudo_element, 1, 5, ".a::before { }");
    try expectFailure(.expected_l_brace, 1, 4, ".a ; { }");
}

test "declarations it cannot read" {
    try expectFailure(.unknown_property, 2, 3, ".a {\n  colour: red;\n}");
    try expectFailure(.expected_colon, 1, 14, ".a { padding 4px; }");
    try expectFailure(.missing_value, 1, 14, ".a { padding:; }");
    try expectFailure(.invalid_value, 1, 15, ".a { padding: auto; }");
    try expectFailure(.unsupported_unit, 1, 15, ".a { padding: 1em; }");
    try expectFailure(.unsupported_unit, 1, 11, ".a { gap: 4; }");
    try expectFailure(.negative_value, 1, 13, ".a { width: -4px; }");
    try expectFailure(.extra_value, 1, 31, ".a { padding: 1px 2px 3px 4px 5px; }");
    try expectFailure(.invalid_value, 1, 22, ".a { flex-direction: row-reverse; }");
    try expectFailure(.invalid_value, 1, 13, ".a { color: #12345; }");
    try expectFailure(.invalid_value, 1, 13, ".a { color: rebeccapurple; }");
    try expectFailure(.invalid_value, 1, 25, ".a { color: rgb(1, 2, 3 4); }");
    try expectFailure(.important, 1, 17, ".a { color: red !important; }");
    try expectFailure(.not_in_look, 1, 12, ".a:hover { padding: 2px; }");
    try expectFailure(.unterminated_block, 1, 18, ".a { color: red; ");
    try expectFailure(.invalid_byte, 1, 6, ".a { /* never");
}

test "a message names the line and the column" {
    var diagnostics: Diagnostics = .{};
    var parser: Parser = .init(".a {\n  colour: red;\n}", &diagnostics);
    _ = try parser.nextRule();
    try std.testing.expectError(error.ParseCss, parser.nextDeclaration());
    var buffer: [128]u8 = undefined;
    const message = try std.mem.print(&buffer, "{f}", .{diagnostics});
    try std.testing.expectEqualStrings("2:3: zui has no field for the property 'colour'", message);
}

test "it runs at compile time" {
    const padding = comptime padding: {
        var parser: Parser = .init(".a { padding: 2px 4px; }", null);
        _ = parser.nextRule() catch unreachable;
        break :padding (parser.nextDeclaration() catch unreachable).?.value.padding;
    };
    try std.testing.expectEqual(geometry.Edges.symmetric(4, 2), padding);
}
