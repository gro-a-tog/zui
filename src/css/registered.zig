//! The custom properties a sheet registers with `@property`
//! (css-properties-values-api-1 §3), and the computed values their syntax
//! gives them.
//!
//! A registration gives a custom property a syntax, whether it inherits,
//! and an initial value. `read` takes the valid `@property` rules of a
//! sheet, the last of each name winning (§3). A rule is valid when its
//! name is a custom property's, it has `syntax` and `inherits`, and it has
//! an `initial-value` that its syntax takes and that needs nothing of an
//! element, which only the universal syntax may leave out (§3.1-3.3).
//!
//! The syntaxes are those of one type: `<length>`, `<number>`,
//! `<integer>`, `<percentage>`, `<length-percentage>`, `<color>`,
//! `<angle>`, `<time>`, and the universal `*`. A syntax string of more
//! than one component, or with a multiplier, is one zui does not read, and
//! its rule registers nothing.
//!
//! `compute` reads a value as a registered property's computed value
//! (§2.4): a length in pixels, an angle in degrees, a time in seconds, a
//! color in sRGB, and a calculation of lengths and percentages as one of
//! each. Such a value is `Typed`, which a transition interpolates through
//! `vector` and `fromVector`, and `format` writes back as CSS text. A value
//! the syntax takes whose units need what only the element knows, such as
//! `em`, is kept as written, and moves as a discrete value does.
//!
//! Modelled on std/SemanticVersion.zig: a value type that parses from text
//! and writes itself back with a `format` method, and on `Motions`, which
//! reads one kind of rule of a sheet into a list.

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

    /// The syntax the string token `raw`, quotes and all, defines, or null
    /// for one zui does not read (§5.4).
    pub fn parse(raw: []const u8) ?Syntax {
        if (raw.len < 2) return null;
        const inner = std.mem.trim(u8, raw[1 .. raw.len - 1], " \t\n\r\x0c");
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
    // The initial value needs nothing of an element (§3.3).
    if (initial) |range| {
        const tokens = sheet.tokens[range.start..range.end];
        if (values.hasVar(tokens, sheet.source)) return null;
        switch (compute(kind, tokens, sheet.source)) {
            .typed => {},
            .kept => if (kind != .universal) return null,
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

    pub const LengthPercentage = struct { px: f32, percent: f32 };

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
            .angle => |degrees| try w.print("{d}deg", .{degrees}),
            .time => |seconds| try w.print("{d}s", .{seconds}),
        }
    }

    /// The numbers a transition moves: a color as CSS interpolates a legacy
    /// one, in gamma-encoded sRGB with its alpha multiplied in (css-color-4
    /// §12), as `animation` moves every other color.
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
        }
        return v;
    }

    /// The value of syntax `syntax` that `v` holds, as `vector` writes it.
    /// An integer rounds to the nearest, as §interpolation of css-values-4
    /// has it.
    pub fn fromVector(syntax: Syntax, v: Vector) Typed {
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
        };
    }

    /// The syntax of the value.
    pub fn syntaxOf(typed: Typed) Syntax {
        return switch (typed) {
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
    if (syntax == .color) {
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
        .universal, .color => unreachable,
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
        .universal, .color => unreachable,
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
    ;
    var sheet = try Sheet.parse(testing.allocator, source, null);
    defer sheet.deinit(testing.allocator);
    const found = try read(testing.allocator, &sheet);
    defer testing.allocator.free(found);
    try testing.expectEqual(3, found.len);
    try testing.expectEqualStrings("--c", found[0].name);
    try testing.expectEqual(Syntax.color, found[0].syntax);
    try testing.expectEqualStrings("--r", found[1].name);
    try testing.expect(found[1].inherits);
    try testing.expectEqualStrings("2px", sheet.tokenText(found[1].initial.?.start));
    try testing.expectEqualStrings("--any", found[2].name);
    try testing.expectEqual(null, found[2].initial);
}
