//! The custom properties a sheet registers with `@property`
//! (css-properties-values-api-1 §3), the last of each name winning, and the
//! computed values their syntax gives them (§2.4). zui reads syntaxes of one
//! type, such as `<length>`, and the universal `*`, and a rule with any
//! other syntax registers nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const color = @import("color.zig");
const Sheet = @import("Sheet.zig");
const tokenizer = @import("tokenizer.zig");
const values = @import("values.zig");
const geometry = @import("../geometry.zig");
const motion = @import("../motion.zig");
const Color = geometry.Color;
const Token = tokenizer.Token;
const Vector = motion.css.Vector;

/// The syntax a registration gives its property: the type of one
/// component, or anything.
pub const Syntax = enum {
    universal,
    length,
    number,
    integer,
    percentage,
    length_percentage,
    color,
    angle,
    time,
    /// `auto` or a color, as `caret-color` and `accent-color` take, which no
    /// rule names (css-ui-4 §caret-color).
    control_color,

    /// The syntax the string token `raw`, quotes and all, defines, or null
    /// for one zui does not read (§5.4).
    pub fn parse(raw: []const u8) ?Syntax {
        return if (raw.len < 2) null else parseText(raw[1 .. raw.len - 1]);
    }

    /// The syntax that `text`, what a syntax string or `type()` holds,
    /// defines, or null for one zui does not read.
    pub fn parseText(text: []const u8) ?Syntax {
        const inner = std.mem.trim(u8, text, " \t\n\r\x0c");
        if (std.mem.eql(u8, inner, "*")) return .universal;
        if (inner.len < 3 or inner[0] != '<' or inner[inner.len - 1] != '>') return null;
        const names = [_]struct { []const u8, Syntax }{
            .{ "length", .length },
            .{ "number", .number },
            .{ "integer", .integer },
            .{ "percentage", .percentage },
            .{ "length-percentage", .length_percentage },
            .{ "color", .color },
            .{ "angle", .angle },
            .{ "time", .time },
        };
        for (names) |entry| {
            if (std.mem.eql(u8, inner[1 .. inner.len - 1], entry[0])) return entry[1];
        }
        return null;
    }
};

/// What one valid `@property` rule registers.
pub const Registration = struct {
    /// The property's name as the rule's prelude writes it.
    name: []const u8,
    syntax: Syntax,
    inherits: bool,
    /// The tokens of its `initial-value` in the sheet, or null for none,
    /// which leaves its initial value guaranteed-invalid.
    initial: ?Sheet.Range,
};

/// The valid `@property` rules of `sheet`, one for each name, the last in
/// the sheet's order, in the order of their last rules. The names point
/// into the sheet, which outlives the list.
pub fn read(gpa: Allocator, sheet: *const Sheet) Allocator.Error![]Registration {
    var found: std.ArrayList(Registration) = .empty;
    errdefer found.deinit(gpa);
    for (sheet.rules) |rule| {
        if (rule.kind != .at or rule.at != .property) continue;
        const registration = registrationOf(sheet, rule) orelse continue;
        for (found.items, 0..) |kept, i| {
            if (values.eqlCustomName(kept.name, registration.name)) {
                _ = found.orderedRemove(i);
                break;
            }
        }
        try found.append(gpa, registration);
    }
    return found.toOwnedSlice(gpa);
}

/// What `rule`, an `@property` rule, registers, or null when it is not
/// valid.
fn registrationOf(sheet: *const Sheet, rule: Sheet.Rule) ?Registration {
    if (rule.prelude.len() != 1) return null;
    const name_token = sheet.tokens[rule.prelude.start];
    const name = name_token.loc.slice(sheet.source);
    if (name_token.tag != .ident or name.len < 3 or name[0] != '-' or name[1] != '-') return null;
    var syntax: ?Syntax = null;
    var inherits: ?bool = null;
    var initial: ?Sheet.Range = null;
    for (sheet.declarations[rule.declarations.start..rule.declarations.end]) |declaration| {
        const descriptor = sheet.tokenText(declaration.name);
        const tokens = sheet.tokens[declaration.value.start..declaration.value.end];
        if (std.ascii.eqlIgnoreCase(descriptor, "syntax")) {
            if (tokens.len != 1 or tokens[0].tag != .string) return null;
            syntax = Syntax.parse(tokens[0].loc.slice(sheet.source)) orelse return null;
        } else if (std.ascii.eqlIgnoreCase(descriptor, "inherits")) {
            if (tokens.len != 1 or tokens[0].tag != .ident) return null;
            const word = tokens[0].loc.slice(sheet.source);
            inherits = if (tokenizer.eqlKeyword(word, "true")) true else if (tokenizer.eqlKeyword(word, "false")) false else return null;
        } else if (std.ascii.eqlIgnoreCase(descriptor, "initial-value")) {
            initial = declaration.value;
        }
    }
    const kind = syntax orelse return null;
    // The initial value needs nothing of an element (§3.3), and
    // `currentcolor` computes to itself.
    if (initial) |range| {
        const tokens = sheet.tokens[range.start..range.end];
        if (values.hasVar(tokens, sheet.source)) return null;
        switch (compute(kind, tokens, sheet.source)) {
            .typed => {},
            .kept => if (kind != .universal and !(kind == .color and tokens.len == 1 and tokenizer.eqlKeyword(tokens[0].loc.slice(sheet.source), "currentcolor"))) return null,
            .invalid => return null,
        }
    } else if (kind != .universal) return null;
    return .{ .name = name, .syntax = kind, .inherits = inherits orelse return null, .initial = initial };
}

/// A registered property's computed value, of a syntax other than the
/// universal one.
pub const Typed = union(enum) {
    /// In pixels.
    length: f32,
    number: f32,
    integer: f32,
    /// In percent, so that 50% is 50.
    percentage: f32,
    /// A length in pixels plus a percentage of what it is used against.
    length_percentage: LengthPercentage,
    color: Color,
    /// In degrees.
    angle: f32,
    /// In seconds.
    time: f32,
    /// A color of the syntax `control_color` that holds some of `currentcolor`.
    tinted: Tint,

    pub const LengthPercentage = struct { px: f32, percent: f32 };

    /// `current` times the color of the element's text plus `alpha` times `rest`,
    /// whose own alpha stands for nothing, in sRGB with the alpha multiplied in.
    /// An easing may take either past 0 and 1. No larger than a
    /// `LengthPercentage`, so that the other values are copied as without it.
    pub const Tint = struct {
        current: f16,
        alpha: f16,
        rest: Color,

        fn of(v: Vector) Tint {
            const alpha = if (v[3] == 0) 1 else v[3];
            return .{ .current = @floatCast(v[4]), .alpha = @floatCast(v[3]), .rest = .{ .r = level(v[0] / alpha), .g = level(v[1] / alpha), .b = level(v[2] / alpha), .a = 255 } };
        }

        fn vector(tint: Tint) Vector {
            var v = (Typed{ .color = tint.rest }).vector() * @as(Vector, @splat(tint.alpha));
            v[4] = tint.current;
            return v;
        }

        /// The color where the text of the element is `current`.
        pub fn over(tint: Tint, current: Color) Color {
            return colorOf(tint.vector() + @as(Vector, @splat(tint.current)) * (Typed{ .color = current }).vector());
        }
    };

    /// The vector of `currentcolor` alone, of the syntax `control_color`.
    pub const current_color: Vector = .{ 0, 0, 0, 0, 1, 0, 0, 0 };

    /// Writes the value as CSS text that reads back as it.
    pub fn format(typed: Typed, w: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (typed) {
            .length => |px| try w.print("{d}px", .{px}),
            .number, .integer => |number| try w.print("{d}", .{number}),
            .percentage => |percent| try w.print("{d}%", .{percent}),
            .length_percentage => |mixed| {
                if (mixed.percent == 0) return w.print("{d}px", .{mixed.px});
                if (mixed.px == 0) return w.print("{d}%", .{mixed.percent});
                try w.print("calc({d}px + {d}%)", .{ mixed.px, mixed.percent });
            },
            .color => |c| try w.print("#{x:0>2}{x:0>2}{x:0>2}{x:0>2}", .{ c.r, c.g, c.b, c.a }),
            .tinted => |tint| {
                try w.writeAll("color(from currentcolor srgb");
                const v: [8]f32 = tint.vector();
                for ("rgb", v[0..3]) |channel, rest| try w.print(" calc(({c} * alpha * {d} + {d}) / (alpha * {d} + {d}))", .{ channel, v[4], rest, v[4], v[3] });
                try w.print(" / calc(alpha * {d} + {d}))", .{ v[4], v[3] });
            },
            .angle => |degrees| try w.print("{d}deg", .{degrees}),
            .time => |seconds| try w.print("{d}s", .{seconds}),
        }
    }

    /// The numbers a transition moves. A color is interpolated as CSS
    /// interpolates a legacy one, in gamma-encoded sRGB with its alpha
    /// multiplied in (css-color-4 §12).
    pub fn vector(typed: Typed) Vector {
        var v: Vector = @splat(0);
        switch (typed) {
            .length, .number, .integer, .percentage, .angle, .time => |number| v[0] = number,
            .length_percentage => |mixed| {
                v[0] = mixed.px;
                v[1] = mixed.percent;
            },
            .color => |c| {
                const alpha = @as(f32, @floatFromInt(c.a)) / 255;
                v[0] = @as(f32, @floatFromInt(c.r)) / 255 * alpha;
                v[1] = @as(f32, @floatFromInt(c.g)) / 255 * alpha;
                v[2] = @as(f32, @floatFromInt(c.b)) / 255 * alpha;
                v[3] = alpha;
            },
            .tinted => |tint| v = tint.vector(),
        }
        return v;
    }

    /// The value of syntax `syntax` that `v` holds, as `vector` writes it. An
    /// integer rounds to the nearest (css-values-4 §interpolation). Inline, since
    /// each value on its way takes this path in each frame.
    pub inline fn fromVector(syntax: Syntax, v: Vector) Typed {
        return switch (syntax) {
            .universal => unreachable,
            .length => .{ .length = v[0] },
            .number => .{ .number = v[0] },
            .integer => .{ .integer = @round(v[0]) },
            .percentage => .{ .percentage = v[0] },
            .length_percentage => .{ .length_percentage = .{ .px = v[0], .percent = v[1] } },
            .angle => .{ .angle = v[0] },
            .time => .{ .time = v[0] },
            .color => .{ .color = colorOf(v) },
            .control_color => controlColorOf(v),
        };
    }

    /// Out of line, since few sheets move a color of a control.
    noinline fn controlColorOf(v: Vector) Typed {
        return if (v[4] == 0) .{ .color = colorOf(v) } else .{ .tinted = .of(v) };
    }

    /// The syntax of the value.
    pub fn syntaxOf(typed: Typed) Syntax {
        return switch (typed) {
            .tinted => .control_color,
            inline else => |_, tag| @field(Syntax, @tagName(tag)),
        };
    }
};

fn colorOf(v: Vector) Color {
    const alpha = std.math.clamp(v[3], 0, 1);
    const a: u8 = @intFromFloat(@round(alpha * 255));
    if (a == 0) return .transparent;
    return .{ .r = level(v[0] / alpha), .g = level(v[1] / alpha), .b = level(v[2] / alpha), .a = a };
}

fn level(channel: f32) u8 {
    return @intFromFloat(@round(std.math.clamp(channel, 0, 1) * 255));
}

/// What a value of a registered property computes to.
pub const Computed = union(enum) {
    typed: Typed,
    /// A value the syntax takes that stays as written: any value of the
    /// universal syntax, or one whose units or colors need what only the
    /// element knows.
    kept,
    /// A value the syntax does not take, which makes the property invalid
    /// at computed-value time (§2.4).
    invalid,
};

/// The computed value of `tokens`, with every `var()` substituted, of a
/// property of syntax `syntax`. `source` is the text the tokens point
/// into.
pub fn compute(syntax: Syntax, tokens: []const Token, source: []const u8) Computed {
    if (syntax == .universal) return .kept;
    var reader: values.Reader = .{ .tokens = tokens, .source = source };
    if (reader.isEnd()) return .invalid;
    if (syntax == .color or syntax == .control_color) {
        if (syntax == .control_color and reader.isKeyword("auto")) return if (reader.isEnd()) .kept else .invalid;
        const parsed = color.parse(&reader, .{}) orelse return .invalid;
        if (!reader.isEnd()) return .invalid;
        return switch (parsed) {
            .absolute => |absolute| .{ .typed = .{ .color = absolute.toColor() } },
            .current, .context => .kept,
        };
    }
    var nodes: [32]values.Node = undefined;
    var table: values.Table = .{ .nodes = &nodes };
    const accepts: values.Accepts = switch (syntax) {
        .universal, .color, .control_color => unreachable,
        .length => .length,
        .number => .number,
        .integer => .{ .numbers = true, .integer = true },
        .percentage => .{ .percentages = .raw },
        .length_percentage => .length_percentage,
        .angle => .angle,
        .time => .time,
    };
    const value = values.parse(&reader, accepts, &table) orelse return .invalid;
    if (!reader.isEnd()) return .invalid;
    const resolved = value.resolve(table.nodes[0..table.len], .{}, accepts) orelse {
        if (syntax == .length_percentage) {
            // A percentage alone computes to itself, which needs no basis.
            switch (value) {
                .numeric => |numeric| if (numeric.unit == .percent) return .{ .typed = .{ .length_percentage = .{ .px = 0, .percent = @floatCast(numeric.value) } } },
                .calc => {},
            }
            if (value.lengthPercentage(table.nodes[0..table.len], .{})) |mixed| {
                return .{ .typed = .{ .length_percentage = .{ .px = @floatCast(mixed.length), .percent = @floatCast(mixed.fraction * 100) } } };
            }
        }
        return .kept;
    };
    const number: f32 = @floatCast(resolved.value);
    return .{ .typed = switch (syntax) {
        .universal, .color, .control_color => unreachable,
        .length => .{ .length = number },
        .number => .{ .number = number },
        .integer => .{ .integer = @round(number) },
        .percentage => .{ .percentage = number },
        .length_percentage => .{ .length_percentage = if (resolved.unit == .percent) .{ .px = 0, .percent = number } else .{ .px = number, .percent = 0 } },
        .angle => .{ .angle = number },
        .time => .{ .time = number },
    } };
}

const testing = std.testing;

/// The tokens of `text`, which must outlive them.
fn tokenize(text: [:0]const u8, buffer: []Token) []const Token {
    var t: tokenizer.Tokenizer = .init(text);
    var len: usize = 0;
    while (true) {
        const token = t.next();
        if (token.tag == .eof) break;
        buffer[len] = token;
        len += 1;
    }
    return buffer[0..len];
}

fn expectComputed(syntax: Syntax, text: [:0]const u8, expected: ?[]const u8) !void {
    var buffer: [32]Token = undefined;
    const tokens = tokenize(text, &buffer);
    const computed = compute(syntax, tokens, text);
    const typed = switch (computed) {
        .typed => |typed| typed,
        .kept => return testing.expectEqualStrings(expected orelse return error.TestUnexpectedResult, text),
        .invalid => return testing.expectEqual(null, expected),
    };
    var out: [64]u8 = undefined;
    var w: std.Io.Writer = .fixed(&out);
    try typed.format(&w);
    try testing.expectEqualStrings(expected orelse return error.TestUnexpectedResult, w.buffered());
}

test "a registered property's value computes to its canonical unit, and one its syntax does not take is invalid" {
    try expectComputed(.length, "1in", "96px");
    try expectComputed(.length, "0", "0px");
    try expectComputed(.length, "calc(10px + 1in)", "106px");
    try expectComputed(.length, "2em", "2em");
    try expectComputed(.length, "red", null);
    try expectComputed(.length, "10px 2px", null);
    try expectComputed(.number, "1.5", "1.5");
    try expectComputed(.integer, "1.5", null);
    try expectComputed(.percentage, "25%", "25%");
    try expectComputed(.length_percentage, "calc(50% - 4px)", "calc(-4px + 50%)");
    try expectComputed(.length_percentage, "4e1%", "40%");
    try expectComputed(.color, "#ff000080", "#ff000080");
    try expectComputed(.color, "rgb(0 0 255)", "#0000ffff");
    try expectComputed(.color, "currentcolor", "currentcolor");
    try expectComputed(.angle, "0.5turn", "180deg");
    try expectComputed(.time, "250ms", "0.25s");
    try expectComputed(.universal, "anything { at all }", "anything { at all }");
}

test "a color moves in sRGB with its alpha multiplied in, and an integer rounds" {
    const from: Typed = .{ .color = .rgba(0xff000000) };
    const to: Typed = .{ .color = .rgb(0x0000ff) };
    const half = Typed.fromVector(.color, motion.css.lerp(from.vector(), to.vector(), 0.5));
    // A transparent red takes on none of its red.
    try testing.expectEqual(Color.rgba(0x0000ff80), half.color);
    const counted = Typed.fromVector(.integer, motion.css.lerp((Typed{ .integer = 1 }).vector(), (Typed{ .integer = 2 }).vector(), 0.6));
    try testing.expectEqual(2, counted.integer);
}

test "the last valid @property rule of a name registers it, and an invalid one registers nothing" {
    const source =
        \\@property --r { syntax: '<length>'; inherits: false; initial-value: 0px }
        \\@property --c { syntax: "<color>"; inherits: true; initial-value: red }
        \\@property --r { syntax: '<length>'; inherits: true; initial-value: 2px }
        \\@property --no-initial { syntax: '<length>'; inherits: false }
        \\@property --relative { syntax: '<length>'; inherits: false; initial-value: 1em }
        \\@property --no-inherits { syntax: '<number>'; initial-value: 1 }
        \\@property --list { syntax: '<length>+'; inherits: false; initial-value: 1px }
        \\@property --any { syntax: '*'; inherits: false }
        \\@property --ink { syntax: '<color>'; inherits: false; initial-value: currentColor }
        \\@property --mixed { syntax: '<color>'; inherits: false; initial-value: rgb(1em 0 0) }
    ;
    var sheet = try Sheet.parse(testing.allocator, source, null);
    defer sheet.deinit(testing.allocator);
    const found = try read(testing.allocator, &sheet);
    defer testing.allocator.free(found);
    try testing.expectEqual(4, found.len);
    try testing.expectEqualStrings("--c", found[0].name);
    try testing.expectEqual(Syntax.color, found[0].syntax);
    try testing.expectEqualStrings("--r", found[1].name);
    try testing.expect(found[1].inherits);
    try testing.expectEqualStrings("2px", sheet.tokenText(found[1].initial.?.start));
    try testing.expectEqualStrings("--any", found[2].name);
    try testing.expectEqual(null, found[2].initial);
    try testing.expectEqualStrings("--ink", found[3].name);
}

comptime {
    std.safety.assert(@sizeOf(Typed.Tint) <= @sizeOf(Typed.LengthPercentage));
}
