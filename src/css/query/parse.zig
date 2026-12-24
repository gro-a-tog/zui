//! Parses the preludes of `@media` (mediaqueries-5 §mq-syntax), `@container`
//! (css-conditional-5 §container-rule) and `@supports` (css-conditional-3
//! §at-supports) into the nodes of `Node.zig`. A media query that does not
//! parse is `not all`, and a `<general-enclosed>` is unknown in a query and
//! false in `@supports`.

const std = @import("std");
const Node = @import("Node.zig");
const selector = @import("../selector.zig");
const Sheet = @import("../Sheet.zig");
const tokenizer = @import("../tokenizer.zig");
const values = @import("../values.zig");
const Token = tokenizer.Token;

pub const Buffer = selector.Buffer(Node);

/// The atom of a container's name, which `container-name` and `@container`
/// compare by. A name is a `<custom-ident>`, compared as written.
pub fn atom(name: []const u8) u64 {
    return std.hash.Wyhash.hash(0, name) | 1;
}

/// Parses the prelude of a `@media` rule. Returns the index of its `list`.
pub fn media(sheet: *const Sheet, prelude: Sheet.Range, nodes: *Buffer) u32 {
    var p: Parser(NoDecider) = .{ .sheet = sheet, .nodes = nodes, .at = prelude.start, .end = prelude.end, .kind = .media, .decider = .{} };
    return p.list(Parser(NoDecider).mediaQuery);
}

/// Parses the prelude of a `@container` rule. Returns the index of its
/// `list`. A prelude that does not parse makes a list that is never true,
/// since the rule is then invalid.
pub fn container(sheet: *const Sheet, prelude: Sheet.Range, nodes: *Buffer) u32 {
    var p: Parser(NoDecider) = .{ .sheet = sheet, .nodes = nodes, .at = prelude.start, .end = prelude.end, .kind = .container, .decider = .{} };
    return p.list(Parser(NoDecider).containerCondition);
}

/// Parses the prelude of a `@supports` rule, asking `decider` about each
/// thing it tests: `decider.declaration(sheet, name, value)` with the token
/// of the property's name and the tokens of its value, and
/// `decider.selector(sheet, tokens)`, `atRule`, `fontFormat` and `fontTech`
/// with the tokens in the parentheses, each returning whether zui supports
/// it. Returns the index of the root, which is `known` false for a
/// prelude that does not parse.
pub fn supports(sheet: *const Sheet, prelude: Sheet.Range, nodes: *Buffer, decider: anytype) u32 {
    var p: Parser(@TypeOf(decider)) = .{ .sheet = sheet, .nodes = nodes, .at = prelude.start, .end = prelude.end, .kind = .supports, .decider = decider };
    const mark = nodes.len;
    if (p.condition(true)) |root| {
        if (p.isAtEnd()) return root;
    }
    nodes.len = mark;
    return nodes.append(.{ .tag = .known, .data = .{ .known = false } });
}

const NoDecider = struct {
    fn declaration(_: NoDecider, _: *const Sheet, _: u32, _: Sheet.Range) bool {
        return false;
    }

    fn selector(_: NoDecider, _: *const Sheet, _: Sheet.Range) bool {
        return false;
    }

    const atRule = NoDecider.selector;
    const fontFormat = NoDecider.selector;
    const fontTech = NoDecider.selector;
};

const Kind = enum { media, container, supports };

/// The functions that a `@supports` condition tests (css-conditional-5
/// §at-supports-ext).
const SupportTest = enum { selector, @"at-rule", @"font-format", @"font-tech" };

const support_tests = std.StaticStringMapWithEql(SupportTest, std.static_string_map.eqlAsciiIgnoreCase).initEnum();

/// How deep custom media queries may refer to one another.
const max_custom_depth = 16;

const Op = enum { lt, le, gt, ge, eq };

fn Parser(comptime Decider: type) type {
    return struct {
        sheet: *const Sheet,
        nodes: *Buffer,
        at: u32,
        end: u32,
        kind: Kind,
        decider: Decider,
        /// The axes the size features of the container condition being
        /// read query, and whether it reads a `style()` or a
        /// `scroll-state()` query.
        axes: Node.Axes = .{},
        reads_style: bool = false,
        reads_scroll_state: bool = false,
        /// Whether the parser is inside `style()` or `scroll-state()`,
        /// each of which reads features of its own.
        inside: Inside = .query,
        /// The names of the custom media queries being read in place of
        /// their references, the outermost first, and the level of the
        /// outermost one that a reference led back to, which is then
        /// false.
        expanding: [max_custom_depth][]const u8 = undefined,
        expanding_len: u8 = 0,
        cycle_at: u8 = no_cycle,

        const no_cycle = std.math.maxInt(u8);

        const Inside = enum { query, style, scroll_state };

        const Self = @This();

        fn tag(p: *const Self, index: u32) Token.Tag {
            return p.sheet.tokens[index].tag;
        }

        fn text(p: *const Self, index: u32) []const u8 {
            return p.sheet.tokenText(index);
        }

        fn skip(p: *Self) void {
            while (p.at < p.end and p.tag(p.at) == .whitespace) p.at += 1;
        }

        fn isAtEnd(p: *Self) bool {
            p.skip();
            return p.at >= p.end;
        }

        /// Whether the next token is the ident `word`, in any case.
        fn isIdent(p: *Self, word: []const u8) bool {
            p.skip();
            return p.at < p.end and p.tag(p.at) == .ident and std.ascii.eqlIgnoreCase(p.text(p.at), word);
        }

        fn eatIdent(p: *Self, word: []const u8) bool {
            if (!p.isIdent(word)) return false;
            p.at += 1;
            return true;
        }

        /// The token after `index`, past whitespace, or `end`.
        fn after(p: *const Self, index: u32) u32 {
            var i = index + 1;
            while (i < p.end and p.tag(i) == .whitespace) i += 1;
            return i;
        }

        /// The `)` that closes the `(` or function token at `open`, or
        /// `end` when none does.
        fn closing(p: *const Self, open: u32) u32 {
            var depth: u32 = 0;
            var i = open;
            while (i < p.end) : (i += 1) {
                switch (p.tag(i)) {
                    .l_paren, .function => depth += 1,
                    .r_paren => {
                        depth -= 1;
                        if (depth == 0) return i;
                    },
                    else => {},
                }
            }
            return p.end;
        }

        fn add(p: *Self, node: Node) u32 {
            return p.nodes.append(node);
        }

        fn setNext(p: *Self, index: u32, next: u32) void {
            if (p.nodes.at(index)) |node| node.next = next;
        }

        fn unknown(p: *Self) u32 {
            return switch (p.kind) {
                .supports => p.add(.{ .tag = .known, .data = .{ .known = false } }),
                .media, .container => p.add(.{ .tag = .unknown }),
            };
        }

        /// A list split by commas at the top, each part read by `item`, or
        /// as a list item that is never true where `item` fails.
        fn list(p: *Self, comptime item: fn (*Self) ?u32) u32 {
            const end = p.end;
            var first: u32 = Node.none;
            var last: u32 = Node.none;
            var start = p.at;
            var i = p.at;
            var depth: u32 = 0;
            while (true) : (i += 1) {
                const is_end = i >= end;
                if (!is_end) switch (p.tag(i)) {
                    .l_paren, .function, .l_bracket => depth += 1,
                    .r_paren, .r_bracket => depth -|= 1,
                    else => {},
                };
                if (is_end or (depth == 0 and p.tag(i) == .comma)) {
                    // A media query list with no query is true; an empty
                    // part between commas is not.
                    if (is_end and first == Node.none and p.kind == .media) {
                        p.at = start;
                        if (p.isAtEnd()) break;
                    }
                    p.at = start;
                    p.end = i;
                    const mark = p.nodes.len;
                    var made: ?u32 = item(p);
                    if (made != null and !p.isAtEnd()) made = null;
                    if (made == null) p.nodes.len = mark;
                    const part = made orelse p.add(.{ .tag = .known, .data = .{ .known = false } });
                    if (last == Node.none) first = part else p.setNext(last, part);
                    last = part;
                    p.end = end;
                    start = i + 1;
                    if (is_end) break;
                }
            }
            p.at = end;
            return p.add(.{ .tag = .list, .first = first });
        }

        /// A `<media-query>`.
        fn mediaQuery(p: *Self) ?u32 {
            p.skip();
            if (p.at >= p.end) return null;
            switch (p.tag(p.at)) {
                .l_paren, .function => {
                    const inner = p.condition(true) orelse return null;
                    return p.add(.{ .tag = .media_query, .first = inner, .data = .{ .media_query = .{} } });
                },
                .ident => {},
                else => return null,
            }
            var query: Node.MediaQuery = .{};
            if (p.isIdent("not")) {
                const next = p.after(p.at);
                if (next < p.end and (p.tag(next) == .l_paren or p.tag(next) == .function)) {
                    const inner = p.condition(true) orelse return null;
                    return p.add(.{ .tag = .media_query, .first = inner, .data = .{ .media_query = .{} } });
                }
                p.at += 1;
                query.is_negated = true;
            } else if (p.eatIdent("only")) {}
            p.skip();
            if (p.at >= p.end or p.tag(p.at) != .ident) return null;
            const name = p.text(p.at);
            for ([_][]const u8{ "not", "and", "or", "only", "layer" }) |reserved| {
                if (std.ascii.eqlIgnoreCase(name, reserved)) return null;
            }
            query.media_type = mediaType(name);
            p.at += 1;
            var inner: u32 = Node.none;
            if (!p.isAtEnd()) {
                if (!p.eatIdent("and")) return null;
                inner = p.condition(false) orelse return null;
            }
            return p.add(.{ .tag = .media_query, .first = inner, .data = .{ .media_query = query } });
        }

        fn mediaType(name: []const u8) Node.MediaType {
            if (std.ascii.eqlIgnoreCase(name, "all")) return .all;
            if (std.ascii.eqlIgnoreCase(name, "screen")) return .screen;
            if (std.ascii.eqlIgnoreCase(name, "print")) return .print;
            return .other;
        }

        /// A `<container-condition>`: a name, a query, or both.
        fn containerCondition(p: *Self) ?u32 {
            p.skip();
            p.axes = .{};
            p.reads_style = false;
            p.reads_scroll_state = false;
            var name: u64 = 0;
            if (p.at < p.end and p.tag(p.at) == .ident and !p.isIdent("not")) {
                for ([_][]const u8{ "none", "and", "or" }) |reserved| {
                    if (p.isIdent(reserved)) return null;
                }
                name = atom(p.text(p.at));
                p.at += 1;
            }
            var query: u32 = Node.none;
            if (!p.isAtEnd()) {
                query = p.condition(true) orelse return null;
            } else if (name == 0) return null;
            return p.add(.{ .tag = .container, .first = query, .data = .{ .container = .{
                .name = name,
                .axes = p.axes,
                .reads_style = p.reads_style,
                .reads_scroll_state = p.reads_scroll_state,
            } } });
        }

        /// A condition: `not` and one in parentheses, or those joined by
        /// `and` alone or by `or` alone, as the three grammars share it.
        /// `can_or` is false for the condition after a media type.
        fn condition(p: *Self, can_or: bool) ?u32 {
            if (p.eatIdent("not")) {
                const inner = p.inParens() orelse return null;
                return p.add(.{ .tag = .not, .first = inner });
            }
            const first = p.inParens() orelse return null;
            const joiner: Node.Tag = if (p.isIdent("and")) .@"and" else if (can_or and p.isIdent("or")) .@"or" else return first;
            const word = if (joiner == .@"and") "and" else "or";
            var last = first;
            while (p.eatIdent(word)) {
                const next = p.inParens() orelse return null;
                p.setNext(last, next);
                last = next;
            }
            return p.add(.{ .tag = joiner, .first = first });
        }

        /// What is in parentheses, or a function.
        fn inParens(p: *Self) ?u32 {
            p.skip();
            if (p.at >= p.end) return null;
            const open = p.at;
            const is_function = switch (p.tag(open)) {
                .l_paren => false,
                .function => true,
                else => return null,
            };
            const close = p.closing(open);
            if (close >= p.end) return null;
            const inner: Sheet.Range = .{ .start = open + 1, .end = close };
            p.at = close + 1;
            if (is_function) {
                const name = p.text(open);
                return p.function(name[0 .. name.len - 1], inner);
            }
            return p.parenthesized(inner);
        }

        /// What `( ... )` holds: a condition, a feature or a declaration, or
        /// else a `<general-enclosed>`.
        fn parenthesized(p: *Self, inner: Sheet.Range) u32 {
            const at = p.at;
            const end = p.end;
            defer {
                p.at = at;
                p.end = end;
            }
            const mark = p.nodes.len;
            p.at = inner.start;
            p.end = inner.end;
            p.skip();
            if (p.kind == .media and p.inside == .query and p.at < p.end and p.tag(p.at) == .ident and std.mem.startsWith(u8, p.text(p.at), "--") and p.after(p.at) >= p.end) {
                return p.customMedia(p.text(p.at));
            }
            if (p.at < p.end and (p.tag(p.at) == .l_paren or (p.tag(p.at) == .function and !p.isMath(p.at)) or p.isIdent("not"))) {
                if (p.condition(true)) |node| {
                    if (p.isAtEnd()) return node;
                }
                p.nodes.len = mark;
                return p.unknown();
            }
            p.at = inner.start;
            const leaf = switch (p.kind) {
                .media, .container => if (p.inside == .style) p.styleFeature() else p.feature(),
                .supports => p.declaration(),
            };
            if (leaf) |node| {
                if (p.isAtEnd()) return node;
            }
            p.nodes.len = mark;
            return p.unknown();
        }

        /// A reference to the custom media query `name` (mediaqueries-5
        /// §custom-mq): the media query list that the last `@custom-media`
        /// rule of the sheet that defines it gives, or what its `true` or
        /// `false` says, or unknown where none defines it. A name whose
        /// definition leads back to it is false.
        fn customMedia(p: *Self, name: []const u8) u32 {
            const definition = p.customDefinition(name) orelse return p.unknown();
            for (p.expanding[0..p.expanding_len], 0..) |outer, level| {
                if (!std.mem.eql(u8, outer, name)) continue;
                p.cycle_at = @min(p.cycle_at, @as(u8, @intCast(level)));
                return p.add(.{ .tag = .known, .data = .{ .known = false } });
            }
            if (p.expanding_len == max_custom_depth) return p.add(.{ .tag = .known, .data = .{ .known = false } });
            if (p.after(definition.start) >= definition.end and p.tag(definition.start) == .ident) {
                const word = p.text(definition.start);
                if (std.ascii.eqlIgnoreCase(word, "true")) return p.add(.{ .tag = .known, .data = .{ .known = true } });
                if (std.ascii.eqlIgnoreCase(word, "false")) return p.add(.{ .tag = .known, .data = .{ .known = false } });
            }
            const level = p.expanding_len;
            p.expanding[level] = name;
            p.expanding_len += 1;
            defer p.expanding_len -= 1;
            const mark = p.nodes.len;
            p.at = definition.start;
            p.end = definition.end;
            const root = p.list(mediaQuery);
            if (p.cycle_at != level) return root;
            p.cycle_at = no_cycle;
            p.nodes.len = mark;
            return p.add(.{ .tag = .known, .data = .{ .known = false } });
        }

        /// The tokens after the name in the last top-level `@custom-media`
        /// rule that defines `name`, or null for none.
        fn customDefinition(p: *const Self, name: []const u8) ?Sheet.Range {
            var found: ?Sheet.Range = null;
            var at: u32 = 0;
            const rules = p.sheet.rules;
            while (at < rules.len) : (at = rules[at].end) {
                const rule = rules[at];
                if (rule.kind != .at or rule.at != .custom_media or rule.prelude.start >= rule.prelude.end) continue;
                if (p.tag(rule.prelude.start) != .ident or !std.mem.eql(u8, p.text(rule.prelude.start), name)) continue;
                const start = p.after(rule.prelude.start);
                if (start < rule.prelude.end) found = .{ .start = start, .end = rule.prelude.end };
            }
            return found;
        }

        /// A function where a condition may stand.
        fn function(p: *Self, name: []const u8, inner: Sheet.Range) u32 {
            if (p.kind == .supports) {
                const known = switch (support_tests.get(name) orelse return p.unknown()) {
                    .selector => p.decider.selector(p.sheet, inner),
                    .@"at-rule" => p.decider.atRule(p.sheet, inner),
                    .@"font-format" => p.decider.fontFormat(p.sheet, inner),
                    .@"font-tech" => p.decider.fontTech(p.sheet, inner),
                };
                return p.add(.{ .tag = .known, .data = .{ .known = known } });
            }
            if (p.kind == .container and p.inside == .query) {
                if (std.ascii.eqlIgnoreCase(name, "style")) return p.inQuery(.style, inner);
                if (std.ascii.eqlIgnoreCase(name, "scroll-state")) return p.inQuery(.scroll_state, inner);
            }
            return p.unknown();
        }

        /// What `style()` or `scroll-state()` holds: a condition of its
        /// features, or one feature with no parentheses around it, or
        /// else a `<general-enclosed>`.
        fn inQuery(p: *Self, inside: Inside, inner: Sheet.Range) u32 {
            const at = p.at;
            const end = p.end;
            defer {
                p.at = at;
                p.end = end;
                p.inside = .query;
            }
            switch (inside) {
                .style => p.reads_style = true,
                .scroll_state => p.reads_scroll_state = true,
                .query => unreachable,
            }
            p.inside = inside;
            const mark = p.nodes.len;
            p.at = inner.start;
            p.end = inner.end;
            p.skip();
            const is_condition = p.at < p.end and (p.tag(p.at) == .l_paren or p.isIdent("not"));
            const node = if (is_condition) p.condition(true) else if (inside == .style) p.styleFeature() else p.feature();
            if (node) |found| {
                if (p.isAtEnd()) return found;
            }
            p.nodes.len = mark;
            return p.unknown();
        }

        /// A `<style-feature>`: a custom property's name, alone or with a
        /// colon and a value. A property that is not custom is unknown,
        /// as browsers read it.
        fn styleFeature(p: *Self) ?u32 {
            p.skip();
            if (p.at >= p.end or p.tag(p.at) != .ident) return null;
            const name = p.at;
            p.at += 1;
            var feature_node: Node.StyleFeature = .{ .name = name, .has_value = false };
            if (!p.isAtEnd()) {
                if (p.tag(p.at) != .colon) return null;
                p.at += 1;
                p.skip();
                var last = p.end;
                while (last > p.at and p.tag(last - 1) == .whitespace) last -= 1;
                feature_node.value = .{ .start = p.at, .end = last };
                feature_node.has_value = true;
                p.at = p.end;
            }
            if (!std.mem.startsWith(u8, p.text(name), "--")) return p.unknown();
            return p.add(.{ .tag = .style_feature, .data = .{ .style_feature = feature_node } });
        }

        /// A `<supports-decl>`: a property's name, a colon, and a value.
        fn declaration(p: *Self) ?u32 {
            p.skip();
            if (p.at >= p.end or p.tag(p.at) != .ident) return null;
            const name = p.at;
            p.at += 1;
            p.skip();
            if (p.at >= p.end or p.tag(p.at) != .colon) return null;
            p.at += 1;
            p.skip();
            const start = p.at;
            var last = p.end;
            while (last > start and p.tag(last - 1) == .whitespace) last -= 1;
            // Only a custom property's value may be empty
            // (css-variables-1 §defining-variables).
            if (last == start and !std.mem.startsWith(u8, p.text(name), "--")) return null;
            p.at = p.end;
            return p.add(.{ .tag = .known, .data = .{ .known = p.decider.declaration(p.sheet, name, .{ .start = start, .end = last }) } });
        }

        /// A `<media-feature>` or a `<size-feature>`: `(name)`,
        /// `(name: value)`, or a range. A name zui does not know, or a value
        /// of the wrong type, is unknown.
        fn feature(p: *Self) ?u32 {
            p.skip();
            if (p.at >= p.end) return null;
            if (p.tag(p.at) == .ident) {
                const raw = p.text(p.at);
                p.at += 1;
                if (p.isAtEnd()) return p.featureNode(raw, .boolean);
                if (p.tag(p.at) == .colon) {
                    p.at += 1;
                    const value = p.readValue() orelse return null;
                    return p.plain(raw, value);
                }
                const op = p.readOp() orelse return null;
                const value = p.readValue() orelse return null;
                return p.ranged(raw, value, op, null, null);
            }
            const low = p.readValue() orelse return null;
            const low_op = p.readOp() orelse return null;
            p.skip();
            if (p.at >= p.end or p.tag(p.at) != .ident) return null;
            const raw = p.text(p.at);
            p.at += 1;
            if (p.isAtEnd()) return p.ranged(raw, low, flip(low_op), null, null);
            const high_op = p.readOp() orelse return null;
            const high = p.readValue() orelse return null;
            const is_ascending = (low_op == .lt or low_op == .le) and (high_op == .lt or high_op == .le);
            const is_descending = (low_op == .gt or low_op == .ge) and (high_op == .gt or high_op == .ge);
            if (!is_ascending and !is_descending) return null;
            return p.ranged(raw, low, flip(low_op), high, high_op);
        }

        /// The comparison `value op name` makes, written as `name op value`.
        fn flip(op: Op) Op {
            return switch (op) {
                .lt => .gt,
                .le => .ge,
                .gt => .lt,
                .ge => .le,
                .eq => .eq,
            };
        }

        /// A value of a feature: a number, a dimension, a ratio or an ident.
        const Value = union(enum) {
            numeric: values.Numeric,
            /// What a math function gives, in its canonical unit, or null
            /// for a length that needs the window.
            calc: ?values.Numeric,
            ident: []const u8,
        };

        fn readValue(p: *Self) ?Value {
            p.skip();
            if (p.at >= p.end) return null;
            const token = p.sheet.tokens[p.at];
            if (token.tag == .ident) {
                p.at += 1;
                return .{ .ident = token.loc.slice(p.sheet.source) };
            }
            const first = p.readNumeric() orelse return null;
            const numerator = numberOf(first) orelse return first;
            // A `<ratio>`: a number, a `/` and a number.
            const slash = p.after(p.at - 1);
            if (slash < p.end and p.tag(slash) == .delim and std.mem.eql(u8, p.text(slash), "/")) {
                p.at = p.after(slash);
                if (p.at >= p.end) return null;
                const denominator = numberOf(p.readNumeric() orelse return null) orelse return null;
                // 0/0 compares as 1/0 does.
                const quotient = if (denominator == 0) std.math.inf(f64) else numerator / denominator;
                return .{ .numeric = .init(quotient, .number) };
            }
            return first;
        }

        /// The number, the dimension or the math function at `p.at`, whose
        /// type the function's arguments decide (css-values-4
        /// §calc-type-checking). Lengths take the initial font size
        /// (mediaqueries-5 §units).
        fn readNumeric(p: *Self) ?Value {
            const token = p.sheet.tokens[p.at];
            if (token.tag != .function) {
                const numeric = values.Numeric.fromToken(token, p.sheet.source) orelse return null;
                p.at += 1;
                return .{ .numeric = numeric };
            }
            const font: values.Font = .{ .size = Node.initial_font_size };
            for ([_]values.Accepts{ .number, .length, .{ .dimension = .resolution } }) |accepts| {
                var r: values.Reader = .{ .tokens = p.sheet.tokens[0..p.end], .source = p.sheet.source, .index = p.at };
                var nodes: [values.max_nodes]values.Node = undefined;
                var table: values.Table = .{ .nodes = &nodes };
                const value = values.parse(&r, accepts, &table) orelse continue;
                p.at = @intCast(r.index);
                return .{ .calc = value.resolve(nodes[0..table.len], .{ .font = font, .root = font }, accepts) };
            }
            return null;
        }

        /// Whether the function token at `index` starts a value, and so a
        /// range, and not a condition.
        fn isMath(p: *const Self, index: u32) bool {
            const r: values.Reader = .{ .tokens = p.sheet.tokens, .source = p.sheet.source };
            return values.isMathFunction(&r, p.sheet.tokens[index]);
        }

        fn numberOf(v: Value) ?f64 {
            const numeric = switch (v) {
                .numeric => |numeric| numeric,
                .calc => |known| known orelse return null,
                .ident => return null,
            };
            return if (numeric.unit == .number) numeric.value else null;
        }

        fn readOp(p: *Self) ?Op {
            p.skip();
            if (p.at >= p.end or p.tag(p.at) != .delim) return null;
            const c = p.text(p.at)[0];
            p.at += 1;
            const has_equals = p.at < p.end and p.tag(p.at) == .delim and p.text(p.at)[0] == '=';
            return switch (c) {
                '=' => .eq,
                '<' => if (has_equals) le: {
                    p.at += 1;
                    break :le .le;
                } else .lt,
                '>' => if (has_equals) ge: {
                    p.at += 1;
                    break :ge .ge;
                } else .gt,
                else => null,
            };
        }

        /// The feature `raw` names, for this kind of query, or null.
        fn nameOf(p: *const Self, raw: []const u8) ?Node.Name {
            const name = Node.Name.lookup(raw) orelse return null;
            return switch (p.kind) {
                .container => if (p.inside == .scroll_state)
                    (if (name.isScrollStateFeature()) name else null)
                else if (name.isContainerFeature()) name else null,
                else => if (name.isMediaFeature()) name else null,
            };
        }

        fn featureNode(p: *Self, raw: []const u8, check: Node.Check) u32 {
            const name = p.nameOf(raw) orelse return p.unknown();
            if (p.kind == .container and p.inside == .query) p.axes = p.axes.with(name.axes());
            return p.add(.{ .tag = .feature, .data = .{ .feature = .{ .name = name, .check = check } } });
        }

        /// `(name: value)`, with the `min-` and `max-` prefixes.
        fn plain(p: *Self, raw: []const u8, v: Value) u32 {
            const Prefix = enum { none, min, max };
            var prefix: Prefix = .none;
            var bare = raw;
            if (raw.len > 4 and std.ascii.eqlIgnoreCase(raw[0..4], "min-")) {
                prefix = .min;
                bare = raw[4..];
            } else if (raw.len > 4 and std.ascii.eqlIgnoreCase(raw[0..4], "max-")) {
                prefix = .max;
                bare = raw[4..];
            }
            const name = p.nameOf(bare) orelse return p.unknown();
            if (name.kind() == .discrete) {
                if (prefix != .none) return p.unknown();
                const word = switch (v) {
                    .ident => |word| word,
                    .numeric, .calc => return p.unknown(),
                };
                for (name.keywords(), 0..) |keyword, i| {
                    if (std.ascii.eqlIgnoreCase(keyword, word)) return p.featureNode(bare, .{ .keyword = @intCast(i) });
                }
                return p.unknown();
            }
            const numeric = p.numericOf(name, v) orelse return p.unknown();
            const range: Node.Range = switch (prefix) {
                .none => .{ .low = .{ .value = numeric, .is_inclusive = true }, .high = .{ .value = numeric, .is_inclusive = true } },
                .min => .{ .low = .{ .value = numeric, .is_inclusive = true } },
                .max => .{ .high = .{ .value = numeric, .is_inclusive = true } },
            };
            return p.featureNode(bare, .{ .range = range });
        }

        /// `name op value`, and `op2 value2` after it for a range with two
        /// ends, where `op` compares the name with `value` as written left
        /// to right with the name first.
        fn ranged(p: *Self, raw: []const u8, v: Value, op_: Op, v2: ?Value, op2: ?Op) u32 {
            const name = p.nameOf(raw) orelse return p.unknown();
            if (name.kind() == .discrete) return p.unknown();
            var range: Node.Range = .{};
            const first = p.numericOf(name, v) orelse return p.unknown();
            bound(&range, op_, first);
            if (v2) |second_value| {
                const second = p.numericOf(name, second_value) orelse return p.unknown();
                bound(&range, op2.?, second);
            }
            return p.featureNode(raw, .{ .range = range });
        }

        fn bound(range: *Node.Range, op_: Op, numeric: values.Numeric) void {
            switch (op_) {
                .lt => range.high = .{ .value = numeric, .is_inclusive = false },
                .le => range.high = .{ .value = numeric, .is_inclusive = true },
                .gt => range.low = .{ .value = numeric, .is_inclusive = false },
                .ge => range.low = .{ .value = numeric, .is_inclusive = true },
                .eq => {
                    range.low = .{ .value = numeric, .is_inclusive = true };
                    range.high = .{ .value = numeric, .is_inclusive = true };
                },
            }
        }

        /// `v` as a value of feature `name`, or null when it is of another
        /// type. A length of zero may be written with no unit. A math
        /// function is clamped to the range of the feature and rounded to
        /// an integer (css-values-4 §calc-range).
        fn numericOf(_: *const Self, name: Node.Name, v: Value) ?values.Numeric {
            const numeric = switch (v) {
                .numeric => |numeric| numeric,
                .calc => |known| {
                    const numeric = known orelse return null;
                    return switch (name.kind()) {
                        .length => if (numeric.unit == .px) numeric else null,
                        .ratio => if (numeric.unit == .number) .init(@max(numeric.value, 0), .number) else null,
                        .resolution => if (numeric.unit == .dppx) .init(@max(numeric.value, 0), .dppx) else null,
                        .integer => if (numeric.unit == .number) .init(@floor(numeric.value + 0.5), .number) else null,
                        .discrete => null,
                    };
                },
                .ident => |word| {
                    if (name.kind() == .resolution and std.ascii.eqlIgnoreCase(word, "infinite")) return .init(std.math.inf(f64), .dppx);
                    return null;
                },
            };
            return switch (name.kind()) {
                .length => if (numeric.unit.baseType() == .length) numeric else if (numeric.unit == .number and numeric.value == 0) .init(0, .px) else null,
                .ratio => if (numeric.unit == .number and numeric.value >= 0) numeric else null,
                .resolution => if (numeric.unit.baseType() == .resolution) numeric.canonical() else null,
                .integer => if (numeric.unit == .number and @floor(numeric.value) == numeric.value) numeric else null,
                .discrete => null,
            };
        }
    };
}
