//! The parser of CSS Syntax Level 3 §5 with nesting, and the grammar of each
//! at-rule over it, shaped as std/zig/Parse.zig. It writes a `Sheet` through
//! `Storage`, so the same code runs in the compiler and at run time. `parse`
//! fails where the specification recovers, and in `parseRecovering` an error
//! unwinds to the rule or declaration it is in, which is dropped.

const std = @import("std");
const Brackets = @import("Brackets.zig");
const Diagnostics = @import("Diagnostics.zig");
const properties = @import("properties.zig");
const selector = @import("selector.zig");
const Sheet = @import("Sheet.zig");
const timelines = @import("timelines.zig");
const tokenizer = @import("tokenizer.zig");
const AtRule = Sheet.AtRule;
const Range = Sheet.Range;
const Token = tokenizer.Token;
const values = @import("values.zig");
const Tokenizer = tokenizer.Tokenizer;

pub const Error = error{ParseCss};

/// Where a parse writes. Each list counts what it could not hold, so a
/// parse into empty lists says how long they must be.
pub const Storage = struct {
    tokens: selector.Buffer(Token) = .{ .items = &.{} },
    rules: selector.Buffer(Sheet.Rule) = .{ .items = &.{} },
    declarations: selector.Buffer(Sheet.Declaration) = .{ .items = &.{} },
    selectors: selector.Buffer(selector.Part) = .{ .items = &.{} },
    /// What `parseRecovering` dropped and why, in the sheet's order.
    errors: selector.Buffer(Diagnostics.Error) = .{ .items = &.{} },
};

/// Parses `source` strictly: the first error fails the parse, and
/// `diagnostics` says what and where it is.
pub fn parse(source: [:0]const u8, storage: *Storage, diagnostics: ?*Diagnostics) Error!void {
    if (diagnostics) |d| d.* = .{ .source = source };
    var p: Parser = .{ .tokenizer = .init(source), .storage = storage, .diagnostics = diagnostics };
    try p.stylesheet();
}

/// Parses `source` with the error recovery of CSS Syntax Level 3: each
/// error drops what the specification drops for it and is listed in
/// `storage.errors`, and the parse reads on to the end of the sheet.
pub fn parseRecovering(source: [:0]const u8, storage: *Storage) void {
    // Where `fail` leaves an error for the production that drops for it.
    var failure: Diagnostics = .{ .source = source };
    var p: Parser = .{ .tokenizer = .init(source), .storage = storage, .diagnostics = &failure, .is_recovering = true };
    p.stylesheet() catch unreachable;
    // A drop is listed when what it drops ends, after the errors of the
    // tokens inside it, so the list is nearly in the sheet's order, which
    // an insertion sort finishes in about one pass.
    const errors = &storage.errors;
    if (errors.len > 1 and errors.len <= errors.items.len) {
        std.sort.insertion(Diagnostics.Error, errors.items[0..errors.len], {}, Diagnostics.Error.isBefore);
    }
}

/// What a block may hold, which follows from the rule it belongs to.
const Context = enum {
    /// The top of the sheet.
    top,
    /// A conditional group rule at the top, such as `@media`: rules.
    rules,
    /// A style rule, or a group rule inside one: declarations, nested style
    /// rules and nested group rules.
    style,
    /// Declarations only, as in `@font-face`.
    declarations,
    /// `@page`: declarations and margin rules.
    page,
    /// `@keyframes`: keyframe rules.
    keyframes,
    /// `@font-feature-values`: declarations and its feature blocks.
    feature_values,
    /// `@-zui-sheet`: the rules of a sheet, as at the top, but for
    /// `@charset` and `@import`.
    sheet,

    fn allowsDeclarations(context: Context) bool {
        return switch (context) {
            .style, .declarations, .page, .feature_values => true,
            .top, .rules, .keyframes, .sheet => false,
        };
    }

    fn allowsQualifiedRules(context: Context) bool {
        return switch (context) {
            .top, .rules, .style, .keyframes, .sheet => true,
            .declarations, .page, .feature_values => false,
        };
    }
};

/// What an at-rule's prelude is followed by.
const Form = enum { statement, block, either };

const Info = struct {
    form: Form,
    /// What its block holds, given what holds the rule.
    inner: ?Context,
};

fn info(at: AtRule, outer: Context) Info {
    const group: Context = if (outer == .style) .style else .rules;
    return switch (at) {
        .charset, .import, .namespace, .custom_media => .{ .form = .statement, .inner = null },
        .layer => .{ .form = .either, .inner = group },
        .media, .supports, .container, .starting_style, .document => .{ .form = .block, .inner = group },
        // The rules inside `@scope` read as those nested in a style rule,
        // whose selectors may start with a combinator (css-cascade-6
        // §scope-syntax).
        .scope => .{ .form = .block, .inner = .style },
        .font_face, .font_palette_values, .counter_style, .property, .view_transition, .position_try => .{ .form = .block, .inner = .declarations },
        .font_feature_values => .{ .form = .block, .inner = .feature_values },
        .keyframes => .{ .form = .block, .inner = .keyframes },
        .page => .{ .form = .block, .inner = .page },
        .sheet => .{ .form = .block, .inner = .sheet },
        .stylistic, .historical_forms, .styleset, .character_variant, .swash, .ornaments, .annotation => .{ .form = .block, .inner = .declarations },
        .vendor => .{ .form = .either, .inner = null },
        else => .{ .form = .block, .inner = .declarations },
    };
}

fn isMarginRule(at: AtRule) bool {
    return @backingInt(at) >= @backingInt(AtRule.top_left_corner) and @backingInt(at) <= @backingInt(AtRule.right_bottom);
}

fn isFeatureBlock(at: AtRule) bool {
    return @backingInt(at) >= @backingInt(AtRule.stylistic) and @backingInt(at) <= @backingInt(AtRule.annotation);
}

fn isAllowed(at: AtRule, context: Context) bool {
    return switch (context) {
        .top => !isMarginRule(at) and !isFeatureBlock(at),
        .rules => switch (at) {
            .charset, .import, .namespace, .custom_media => false,
            else => !isMarginRule(at) and !isFeatureBlock(at),
        },
        .style => switch (at) {
            .media, .supports, .container, .layer, .scope, .starting_style, .vendor => true,
            else => false,
        },
        .sheet => switch (at) {
            .charset, .import => false,
            else => !isMarginRule(at) and !isFeatureBlock(at),
        },
        .page => isMarginRule(at),
        .feature_values => isFeatureBlock(at),
        .declarations, .keyframes => false,
    };
}

/// The at-rule `raw` names, with a vendor's prefix on `@keyframes` and
/// `@document` read through, or null when CSS defines none.
pub fn lookupAtRule(raw: []const u8) ?AtRule {
    // A slice, since in the compiler `raw[1..]` is an array of fixed length.
    var name: []const u8 = raw[1..];
    var vendor = false;
    if (name.len > 1 and name[0] == '-' and name[1] != '-') {
        vendor = true;
        const dash = std.mem.findScalarPos(u8, name, 1, '-') orelse return .vendor;
        name = name[dash + 1 ..];
    }
    var buffer: [32]u8 = undefined;
    var len: usize = 0;
    var it: tokenizer.CodePoints = .{ .raw = name };
    while (it.next()) |c| {
        if (len == buffer.len or c > 0x7f) return if (vendor) .vendor else null;
        buffer[len] = if (c == '-') '_' else std.ascii.toLower(@intCast(c));
        len += 1;
    }
    const at = std.meta.stringToEnum(AtRule, buffer[0..len]) orelse return if (vendor) .vendor else null;
    if (at == .vendor or (at == .sheet and !vendor)) return null;
    if (vendor) return switch (at) {
        .keyframes, .document => at,
        .sheet => if (std.mem.startsWith(u8, raw, "@-zui-")) at else .vendor,
        else => .vendor,
    };
    return at;
}

/// Where a run of tokens starts and ends, by index and by byte, with the
/// whitespace at either end left out.
const Span = struct {
    first: u32 = 0,
    end: u32 = 0,
    first_byte: u32 = 0,
    end_byte: u32 = 0,
    is_empty: bool = true,

    fn add(span: *Span, index: u32, token: Token) void {
        if (token.tag == .whitespace) return;
        if (span.is_empty) {
            span.first = index;
            span.first_byte = token.loc.start;
            span.is_empty = false;
        }
        span.end = index + 1;
        span.end_byte = token.loc.end;
    }

    fn range(span: Span) Range {
        return if (span.is_empty) .empty else .{ .start = span.first, .end = span.end };
    }

    fn bytes(span: Span) Token.Loc {
        return .{ .start = span.first_byte, .end = span.end_byte };
    }
};

const Parser = struct {
    tokenizer: Tokenizer,
    peeked: ?Token = null,
    storage: *Storage,
    diagnostics: ?*Diagnostics,
    /// How far the rules at the top have come, since `@import` must come
    /// before `@namespace`, and both before every other rule but `@charset`
    /// and a `@layer` statement.
    phase: Phase = .imports,
    /// Where the innermost sheet around what is being read starts: the
    /// text's start, or that of an `@-zui-sheet`'s block.
    sheet_start: u32 = 0,
    /// The first `!` the current declaration's value holds.
    bang: ?Token = null,
    /// Whether the current declaration's value holds a `var()`, an `attr()`
    /// or an `env()`, and the first token that the arguments of one may not
    /// hold.
    has_substitution: bool = false,
    bad_argument: ?Token = null,
    /// Whether an error drops what the specification drops for it, where a
    /// strict parse fails. `diagnostics` is then the parser's own, and
    /// holds the error on its way to the production that drops for it.
    is_recovering: bool = false,
    /// Whether a `)`, a `]`, a bad string and a bad url are kept as tokens: in
    /// the prelude of an at-rule read with recovery, whose own grammar decides
    /// what an odd token costs (CSS Syntax Level 3 §5, preserved tokens).
    keeps_stray: bool = false,
    /// One past the place of the last parse error of section 4 that
    /// `takeProblem` listed, since a block's item read again as a rule
    /// meets the same error again.
    noted: u32 = 0,
    /// Whether the end of the sheet inside a block is listed.
    is_end_noted: bool = false,
    /// How many blocks and functions are open around what is being read.
    depth: u32 = 0,

    const Phase = enum { imports, namespaces, body };

    const Mark = struct {
        tokenizer: Tokenizer,
        peeked: ?Token,
        tokens: u32,
        declarations: u32,
    };

    /// Where a rule starts, which `dropAtRule` and `dropQualifiedRule` go
    /// back to.
    const Start = struct {
        byte: u32,
        tokens: u32,
        rules: u32,
        declarations: u32,
        selectors: u32,
        phase: Phase,
    };

    fn fail(p: *Parser, tag: Diagnostics.Tag, loc: Token.Loc) Error {
        if (p.diagnostics) |d| d.set(tag, loc);
        return error.ParseCss;
    }

    fn peek(p: *Parser) Error!Token {
        if (p.peeked == null) {
            p.peeked = p.tokenizer.next();
            if (p.tokenizer.problem) |problem| try p.takeProblem(problem);
        }
        return p.peeked.?;
    }

    /// A parse error of §4 at the token just read. A strict parse fails. With
    /// recovery the token stands as the specification makes it, and every
    /// error but a bad string or a bad url, which fails what holds it, is
    /// listed with nothing dropped (§4.3.1, §4.3.2, §4.3.5 to §4.3.7).
    fn takeProblem(p: *Parser, problem: tokenizer.Problem) Error!void {
        @branchHint(.cold);
        const tag: Diagnostics.Tag = switch (problem.tag) {
            inline else => |t| @field(Diagnostics.Tag, @tagName(t)),
        };
        const end: u32 = @intCast(@min(@as(usize, problem.offset) + 1, p.tokenizer.buffer.len));
        const loc: Token.Loc = .{ .start = @min(problem.offset, end), .end = end };
        if (!p.is_recovering) return p.fail(tag, loc);
        p.tokenizer.problem = null;
        const token = p.peeked.?;
        if (token.tag == .bad_string or token.tag == .bad_url) return;
        if (problem.tag == .invalid_escape and token.tag == .delim) {
            // The delimiter takes the newline after it, so bytes that end with it
            // tokenize again to the same delimiter and not to an escape the end closes.
            p.peeked.?.loc.end += 1;
            p.tokenizer.index += 1;
        }
        if (problem.offset < p.noted) return;
        p.noted = problem.offset + 1;
        _ = p.storage.errors.append(.{ .tag = tag, .dropped = .nothing, .loc = loc, .extent = loc });
    }

    /// Lists, once, that the sheet ends inside a block or a function,
    /// which closes there and keeps what it holds (sections 5.5.4, 5.5.9
    /// and 5.5.10).
    fn noteEnd(p: *Parser, loc: Token.Loc) void {
        @branchHint(.cold);
        if (p.is_end_noted) return;
        p.is_end_noted = true;
        _ = p.storage.errors.append(.{ .tag = .eof_in_block, .dropped = .nothing, .loc = loc, .extent = loc });
    }

    /// Consumes the next token into the sheet's tokens, and returns its index.
    fn consume(p: *Parser) Error!struct { Token, u32 } {
        const token = try p.peek();
        std.safety.assert(token.tag != .eof);
        p.peeked = null;
        return .{ token, p.storage.tokens.append(token) };
    }

    fn skipWhitespace(p: *Parser) Error!void {
        while ((try p.peek()).tag == .whitespace) _ = try p.consume();
    }

    fn mark(p: *const Parser) Mark {
        return .{ .tokenizer = p.tokenizer, .peeked = p.peeked, .tokens = p.storage.tokens.len, .declarations = p.storage.declarations.len };
    }

    fn restore(p: *Parser, m: Mark) void {
        p.tokenizer = m.tokenizer;
        p.peeked = m.peeked;
        p.storage.tokens.len = m.tokens;
        p.storage.declarations.len = m.declarations;
    }

    fn text(p: *const Parser, token: Token) []const u8 {
        return token.loc.slice(p.tokenizer.buffer);
    }

    /// Where the rule that starts at `token`, the next one, starts.
    fn startAt(p: *const Parser, token: Token) Start {
        return .{
            .byte = token.loc.start,
            .tokens = p.storage.tokens.len,
            .rules = p.storage.rules.len,
            .declarations = p.storage.declarations.len,
            .selectors = p.storage.selectors.len,
            .phase = p.phase,
        };
    }

    /// Goes back to `start`, with nothing kept of what was read since.
    fn rewind(p: *Parser, start: Start) void {
        p.tokenizer.index = start.byte;
        p.tokenizer.has_unicode_ranges = false;
        p.peeked = null;
        p.keeps_stray = false;
        p.storage.tokens.len = start.tokens;
        p.storage.rules.len = start.rules;
        p.storage.declarations.len = start.declarations;
        p.storage.selectors.len = start.selectors;
        p.phase = start.phase;
    }

    /// Where the next token starts, which is where what was read ends.
    fn position(p: *Parser) u32 {
        return (p.peek() catch unreachable).loc.start;
    }

    /// Lists the error that `fail` left, which dropped `dropped` from
    /// `byte` to the next token.
    fn listDrop(p: *Parser, dropped: Diagnostics.Error.Dropped, byte: u32) void {
        const failure = p.diagnostics.?;
        const end = @max(p.position(), byte);
        _ = p.storage.errors.append(.{ .tag = failure.tag, .dropped = dropped, .loc = failure.loc, .extent = .{ .start = byte, .end = end } });
    }

    /// Consume a stylesheet's contents, section 5.5.1.
    fn stylesheet(p: *Parser) Error!void {
        while (true) {
            const token = try p.peek();
            switch (token.tag) {
                .whitespace, .cdo, .cdc => _ = try p.consume(),
                .eof => return,
                .at_keyword => {
                    const start = p.startAt(token);
                    p.atRule(.top) catch try p.dropAtRule(start, false);
                },
                else => {
                    const start = p.startAt(token);
                    p.phase = .body;
                    p.qualifiedRule(.top) catch {
                        _ = try p.dropQualifiedRule(start, false, false);
                    };
                },
            }
        }
    }

    /// Counts the block or function that `opener` opened, which `depth` keeps
    /// until its reader takes it off again. One that nests too deep is an error,
    /// so that no reader of the sheet runs out of stack.
    inline fn enter(p: *Parser, opener: Token) Error!void {
        if (p.depth == Brackets.max_depth) return p.fail(.nested_too_deep, opener.loc);
        p.depth += 1;
    }

    /// Consume a component value, section 5.5.8, with the block or function
    /// it opens consumed whole. A `)` or `]` that closes nothing, a bad
    /// string and a bad url are errors, since no selector and no value
    /// holds one (section 7.2).
    fn componentValue(p: *Parser, span: *Span) Error!void {
        const token, const index = try p.consume();
        span.add(index, token);
        if (token.tag == .delim and p.text(token)[0] == '!' and p.bang == null) p.bang = token;
        const close: Token.Tag = switch (token.tag) {
            .l_brace => .r_brace,
            .l_bracket => .r_bracket,
            .l_paren, .function => .r_paren,
            .r_paren, .r_bracket => return if (p.keeps_stray) {} else p.fail(.unmatched_bracket, token.loc),
            .bad_string => return if (p.keeps_stray) {} else p.fail(.newline_in_string, token.loc),
            .bad_url => return if (p.keeps_stray) {} else p.fail(.bad_url, token.loc),
            else => return,
        };
        try p.enter(token);
        defer p.depth -= 1;
        if (token.tag == .function and values.takesFallback(p.text(token))) return p.substitutionArguments(span);
        try p.blockUntil(close, span);
    }

    /// The rest of a `var()`, an `attr()` or an `env()`, whose arguments hold
    /// no `;` and no `!` outside a block (css-syntax-3 §any-value).
    fn substitutionArguments(p: *Parser, span: *Span) Error!void {
        p.has_substitution = true;
        while (true) {
            const token = try p.peek();
            switch (token.tag) {
                .semicolon => p.bad_argument = p.bad_argument orelse token,
                .delim => if (p.text(token)[0] == '!') {
                    p.bad_argument = p.bad_argument orelse token;
                },
                .r_paren, .eof, .r_brace => return p.blockUntil(.r_paren, span),
                else => {},
            }
            try p.componentValue(span);
        }
    }

    /// The rest of a simple block or a function, up to `close`, sections
    /// 5.5.9 and 5.5.10. With recovery the end of the sheet closes it.
    fn blockUntil(p: *Parser, close: Token.Tag, span: *Span) Error!void {
        while (true) {
            const token = try p.peek();
            if (token.tag == close) {
                _, const index = try p.consume();
                span.add(index, token);
                return;
            }
            switch (token.tag) {
                .eof => {
                    if (!p.is_recovering) return p.fail(.eof_in_block, token.loc);
                    return p.noteEnd(token.loc);
                },
                .r_brace => {
                    if (!p.keeps_stray) return p.fail(.unmatched_bracket, token.loc);
                    _, const index = try p.consume();
                    span.add(index, token);
                },
                else => try p.componentValue(span),
            }
        }
    }

    /// Reads past a component value with nothing kept but its tokens:
    /// section 5.5.8 with every token allowed, as the specification
    /// consumes what it then drops. Only its own closing token or the end
    /// of the sheet ends a block or a function.
    fn skipComponentValue(p: *Parser) void {
        var brackets: Brackets = .{};
        while (true) {
            const token, _ = p.consume() catch unreachable;
            brackets.next(token.tag);
            if (brackets.len == 0) return;
            if ((p.peek() catch unreachable).tag == .eof) return;
        }
    }

    /// Drops the at-rule that started at `start` and failed, when the
    /// parse recovers: reads it again by section 5.5.2 with nothing kept,
    /// to the `;` or the end of the sheet that ends it, the `}` around a
    /// nested one, or through its block. A strict parse fails.
    fn dropAtRule(p: *Parser, start: Start, nested: bool) Error!void {
        @branchHint(.cold);
        if (!p.is_recovering) return error.ParseCss;
        p.rewind(start);
        _ = p.consume() catch unreachable;
        while (true) {
            const token = p.peek() catch unreachable;
            switch (token.tag) {
                .eof => break,
                .semicolon => {
                    _ = p.consume() catch unreachable;
                    break;
                },
                .r_brace => if (nested) break else p.skipComponentValue(),
                .l_brace => {
                    p.skipComponentValue();
                    break;
                },
                else => p.skipComponentValue(),
            }
        }
        p.listDrop(.at_rule, start.byte);
    }

    /// Drops the qualified rule that started at `start` and failed, when the
    /// parse recovers, by reading it again by §5.5.3 with nothing kept. A nested
    /// one stops before a `;` or `}`. Returns whether it had a block, the
    /// specification's "invalid rule error", after which a block's
    /// declarations start a new run. One with no block where declarations may
    /// stand is listed as a declaration (§5.5.5). A strict parse fails.
    fn dropQualifiedRule(p: *Parser, start: Start, nested: bool, in_declarations: bool) Error!bool {
        @branchHint(.cold);
        if (!p.is_recovering) return error.ParseCss;
        p.rewind(start);
        var solids: [2]?Token = .{ null, null };
        const has_block = while (true) {
            const token = p.peek() catch unreachable;
            switch (token.tag) {
                .eof => break false,
                .semicolon => if (nested) break false,
                .r_brace => if (nested) break false,
                .l_brace => {
                    const is_custom = if (solids[0]) |first| if (solids[1]) |second|
                        first.tag == .ident and std.mem.startsWith(u8, p.text(first), "--") and second.tag == .colon
                    else
                        false else false;
                    if (is_custom and nested) {
                        p.skipDeclaration();
                        break false;
                    }
                    p.skipComponentValue();
                    break !is_custom;
                },
                else => {},
            }
            if (token.tag != .whitespace) {
                if (solids[0] == null) {
                    solids[0] = token;
                } else if (solids[1] == null) solids[1] = token;
            }
            p.skipComponentValue();
        };
        p.listDrop(if (in_declarations and !has_block) .declaration else .rule, start.byte);
        return has_block;
    }

    /// Consume the remnants of a bad declaration nested in a block,
    /// section 5.5.6: to the `;`, which it takes, or to the `}` or the end
    /// of the sheet that ends the block.
    fn skipDeclaration(p: *Parser) void {
        while (true) {
            const token = p.peek() catch unreachable;
            switch (token.tag) {
                .eof, .r_brace => return,
                .semicolon => {
                    _ = p.consume() catch unreachable;
                    return;
                },
                else => p.skipComponentValue(),
            }
        }
    }

    /// Consume an at-rule, section 5.5.2, and check it against its grammar.
    fn atRule(p: *Parser, context: Context) Error!void {
        const name_token, const name_index = try p.consume();
        const at = lookupAtRule(p.text(name_token)) orelse return p.fail(.unknown_at_rule, name_token.loc);
        if (!isAllowed(at, context)) return p.fail(.not_allowed_here, name_token.loc);
        if (context == .top or context == .sheet) switch (at) {
            .charset => try p.checkCharsetPlace(name_token),
            .import => if (p.phase != .imports) return p.fail(.misplaced_at_rule, name_token.loc),
            .namespace => {
                if (p.phase == .body) return p.fail(.misplaced_at_rule, name_token.loc);
                p.phase = .namespaces;
            },
            .layer => {},
            else => p.phase = .body,
        };
        const rule_index = p.storage.rules.append(.{ .kind = .at, .end = 0, .prelude = .empty, .at = at, .name = name_index });
        var prelude: Span = .{};
        const nested = context != .top;
        // Media Queries Level 4, section 3.2, reads a query it cannot read
        // as `not all` and keeps the others of its list.
        p.keeps_stray = p.is_recovering and at == .media;
        const has_block = while (true) {
            const token = try p.peek();
            switch (token.tag) {
                .semicolon => {
                    _ = try p.consume();
                    break false;
                },
                // With recovery the end of the sheet ends the rule as a
                // `;` does.
                .eof => if (p.is_recovering) break false else return p.fail(.eof_in_prelude, token.loc),
                .r_brace => if (nested) break false else return p.fail(.unexpected_r_brace, token.loc),
                .l_brace => break true,
                else => try p.componentValue(&prelude),
            }
        };
        p.keeps_stray = false;
        const rule_info = info(at, context);
        if (has_block and rule_info.form == .statement) return p.fail(.unexpected_block, name_token.loc);
        if (!has_block and rule_info.form == .block) return p.fail(.missing_block, name_token.loc);
        // A `@layer` statement may come before `@import`. A block may not.
        if (context == .top and at == .layer and has_block) p.phase = .body;
        try p.checkPrelude(at, prelude, has_block, name_token);

        var block: ?Range = null;
        var declarations: Range = .empty;
        if (has_block) {
            const open, _ = try p.consume();
            try p.enter(open);
            defer p.depth -= 1;
            const block_start = p.storage.tokens.len;
            const outer_start = p.sheet_start;
            defer p.sheet_start = outer_start;
            if (at == .sheet) {
                p.phase = .namespaces;
                p.sheet_start = open.loc.end;
            }
            if (rule_info.inner) |inner| {
                declarations = try p.blockContents(inner, at);
            } else {
                var ignored: Span = .{};
                while (true) {
                    const token = try p.peek();
                    if (token.tag == .r_brace or token.tag == .eof) break;
                    if (p.is_recovering) p.skipComponentValue() else try p.componentValue(&ignored);
                }
            }
            block = .{ .start = block_start, .end = p.storage.tokens.len };
            if (at == .sheet) p.phase = .body;
            try p.closeBlock();
        }
        if (p.storage.rules.at(rule_index)) |rule| {
            // The rules of a sheet inside this one stand beside it.
            rule.end = if (at == .sheet) rule_index + 1 else p.storage.rules.len;
            rule.prelude = prelude.range();
            rule.block = block;
            rule.declarations = declarations;
        }
    }

    /// `@charset` is not a rule but the bytes that section 3.2 reads for
    /// the encoding, which must start the sheet, after a byte order mark if
    /// there is one.
    fn checkCharsetPlace(p: *Parser, name: Token) Error!void {
        const has_bom = std.mem.startsWith(u8, p.tokenizer.buffer, "\xEF\xBB\xBF");
        if (name.loc.start != @as(u32, if (has_bom) 3 else 0)) return p.fail(.misplaced_at_rule, name.loc);
    }

    /// The bytes of `@charset "label";` as section 3.2 reads them: one
    /// space, a label of ASCII other than `"`, and `";` after it, in the
    /// first 1024 bytes. Since zui reads only UTF-8, the label must name
    /// UTF-8, or UTF-16, which the section reads as UTF-8. After a byte
    /// order mark the mark decides, and the label is not read.
    fn checkCharsetBytes(p: *Parser, name: Token, label_token: Token) Error!void {
        const head = "@charset \"";
        const after = p.tokenizer.buffer[name.loc.start..];
        if (!std.mem.startsWith(u8, after, head)) return p.fail(.invalid_prelude, label_token.loc);
        const label_len = std.mem.findScalar(u8, after[head.len..], '"') orelse after.len;
        const label = after[head.len..][0..@min(label_len, after.len - head.len)];
        if (!std.mem.startsWith(u8, after[head.len + label.len ..], "\";") or head.len + label.len + 2 > 1024) {
            return p.fail(.invalid_prelude, label_token.loc);
        }
        for (label) |c| if (c > 0x7f) return p.fail(.invalid_prelude, label_token.loc);
        if (name.loc.start == 0 and !isUtf8Label(label)) return p.fail(.invalid_prelude, label_token.loc);
    }

    /// The `}` of a block. With recovery the end of the sheet closes the block
    /// (§5.5.4). Inline: a call cost a parse of the benchmark's sheet about 570
    /// instructions.
    inline fn closeBlock(p: *Parser) Error!void {
        const token = try p.peek();
        if (token.tag != .r_brace) return p.endBlock(token);
        _ = try p.consume();
    }

    /// The end of the sheet where a block's `}` would stand.
    fn endBlock(p: *Parser, token: Token) Error!void {
        @branchHint(.cold);
        if (!p.is_recovering) return p.fail(.eof_in_block, token.loc);
        p.noteEnd(token.loc);
    }

    /// Checks the preludes whose grammar is short. Those of `@media`,
    /// `@supports`, `@container`, `@scope` and `@page` are kept as tokens and
    /// read later.
    fn checkPrelude(p: *Parser, at: AtRule, prelude: Span, has_block: bool, name: Token) Error!void {
        // An empty prelude stands where the name ends, which is where an
        // error says something is missing.
        const bytes: Token.Loc = if (prelude.is_empty) .{ .start = name.loc.end, .end = name.loc.end } else prelude.bytes();
        var t: Tokenizer = .initRange(p.tokenizer.buffer, bytes);
        const first = nextSolid(&t);
        switch (at) {
            .charset => {
                if (first.tag != .string or nextSolid(&t).tag != .eof) return p.fail(.invalid_prelude, first.loc);
                try p.checkCharsetBytes(name, first);
            },
            .import => if (first.tag != .string and first.tag != .url and !isUrlFunction(p, first)) return p.fail(.invalid_prelude, first.loc),
            .namespace => {
                var target = first;
                if (first.tag == .ident) target = nextSolid(&t);
                if (target.tag != .string and target.tag != .url and !isUrlFunction(p, target)) return p.fail(.invalid_prelude, target.loc);
                // `url("x")` holds its string before the `)` that ends it.
                if (target.tag == .function) {
                    const inner = nextSolid(&t);
                    if (inner.tag != .string or nextSolid(&t).tag != .r_paren) return p.fail(.invalid_prelude, inner.loc);
                }
                const after = nextSolid(&t);
                if (after.tag != .eof) return p.fail(.invalid_prelude, after.loc);
            },
            .layer => {
                if (first.tag == .eof) {
                    if (!has_block) return p.fail(.invalid_prelude, name.loc);
                    return;
                }
                var token = first;
                while (true) {
                    // A layer's name is idents joined by `.`, with no
                    // whitespace token between them.
                    if (token.tag != .ident) return p.fail(.invalid_prelude, token.loc);
                    var after = t.next();
                    while (after.tag == .delim and p.text(after)[0] == '.') {
                        const part = t.next();
                        if (part.tag != .ident) return p.fail(.invalid_prelude, part.loc);
                        after = t.next();
                    }
                    if (after.tag == .whitespace) after = nextSolid(&t);
                    if (after.tag == .eof) return;
                    if (after.tag != .comma or has_block) return p.fail(.invalid_prelude, after.loc);
                    token = nextSolid(&t);
                }
            },
            .custom_media => {
                const custom = first.tag == .ident and std.mem.startsWith(u8, p.text(first), "--") and p.text(first).len > 2;
                if (!custom) return p.fail(.invalid_prelude, first.loc);
                if (nextSolid(&t).tag == .eof) return p.fail(.invalid_prelude, name.loc);
            },
            .keyframes, .counter_style, .font_palette_values, .position_try, .property => {
                const is_named = switch (first.tag) {
                    .ident => at != .keyframes or !(tokenizer.isReserved(p.text(first)) or tokenizer.eqlKeyword(p.text(first), "none")),
                    .string => at == .keyframes and p.text(first).len > 2,
                    else => false,
                };
                if (!is_named) return p.fail(.invalid_prelude, first.loc);
                const custom = p.text(first).len > 2 and std.mem.startsWith(u8, p.text(first), "--");
                const needs_custom = at == .font_palette_values or at == .position_try or at == .property;
                if (needs_custom and !custom) return p.fail(.invalid_prelude, first.loc);
                const after = nextSolid(&t);
                if (after.tag != .eof) return p.fail(.invalid_prelude, after.loc);
            },
            .font_face, .view_transition, .starting_style => if (first.tag != .eof) return p.fail(.invalid_prelude, first.loc),
            .supports => if (first.tag == .eof) return p.fail(.invalid_prelude, name.loc),
            else => if (isMarginRule(at) and first.tag != .eof) return p.fail(.invalid_prelude, first.loc),
        }
    }

    fn isUrlFunction(p: *const Parser, token: Token) bool {
        const name = p.text(token);
        return token.tag == .function and tokenizer.eqlKeyword(name[0 .. name.len - 1], "url");
    }

    /// Consume a qualified rule, section 5.5.3: a style rule, or a keyframe
    /// rule inside `@keyframes`.
    fn qualifiedRule(p: *Parser, context: Context) Error!void {
        const rule_index = p.storage.rules.append(.{ .kind = .style, .end = 0, .prelude = .empty });
        var prelude: Span = .{};
        var first_solid: ?Token = null;
        var second_solid: ?Token = null;
        while (true) {
            const token = try p.peek();
            switch (token.tag) {
                .eof => return p.fail(.eof_in_prelude, token.loc),
                .semicolon => if (context != .top and context != .sheet) return p.fail(.invalid_block_item, if (prelude.is_empty) token.loc else prelude.bytes()),
                .r_brace => if (context == .top) {
                    return p.fail(.unexpected_r_brace, token.loc);
                } else return p.fail(.invalid_block_item, if (prelude.is_empty) token.loc else prelude.bytes()),
                .l_brace => break,
                else => {},
            }
            if (token.tag != .whitespace) {
                if (first_solid == null) {
                    first_solid = token;
                } else if (second_solid == null) second_solid = token;
            }
            try p.componentValue(&prelude);
        }
        if (first_solid) |first| if (second_solid) |second| {
            if (first.tag == .ident and std.mem.startsWith(u8, p.text(first), "--") and second.tag == .colon) {
                return p.fail(.custom_property_prelude, first.loc);
            }
        };
        if (prelude.is_empty) return p.fail(.expected_selector, (try p.peek()).loc);

        var kind: Sheet.Rule.Kind = .style;
        var parts: Range = .empty;
        var inner: Context = .style;
        if (context == .keyframes) {
            kind = .keyframe;
            inner = .declarations;
            try p.checkKeyframeSelectors(prelude);
        } else {
            const start = p.storage.selectors.len;
            _ = try selector.parseListIn(p.tokenizer.buffer, p.sheet_start, prelude.bytes(), if (context == .style) .relative else .complex, &p.storage.selectors, p.diagnostics);
            parts = .{ .start = start, .end = p.storage.selectors.len };
        }
        const open, _ = try p.consume();
        try p.enter(open);
        defer p.depth -= 1;
        const block_start = p.storage.tokens.len;
        const declarations = try p.blockContents(inner, null);
        const block: Range = .{ .start = block_start, .end = p.storage.tokens.len };
        try p.closeBlock();
        if (p.storage.rules.at(rule_index)) |rule| rule.* = .{
            .kind = kind,
            .end = p.storage.rules.len,
            .prelude = prelude.range(),
            .selectors = parts,
            .declarations = declarations,
            .block = block,
        };
    }

    /// `<keyframe-selector>#`: `from`, `to` and percentages, those of a named
    /// range of a timeline too (scroll-animations-1, appendix A).
    fn checkKeyframeSelectors(p: *Parser, prelude: Span) Error!void {
        var t: Tokenizer = .initRange(p.tokenizer.buffer, prelude.bytes());
        while (true) {
            var token = nextSolid(&t);
            const is_in_range = token.tag == .ident and timelines.isRangeName(p.text(token));
            if (is_in_range) token = nextSolid(&t);
            const is_offset = token.tag == .percentage or (token.tag == .ident and !is_in_range and
                (tokenizer.eqlKeyword(p.text(token), "from") or tokenizer.eqlKeyword(p.text(token), "to")));
            if (!is_offset) return p.fail(.invalid_prelude, token.loc);
            const after = nextSolid(&t);
            if (after.tag == .eof) return;
            if (after.tag != .comma) return p.fail(.invalid_prelude, after.loc);
        }
    }

    /// Consume a block's contents, section 5.5.5, up to the `}`. Returns
    /// the declarations before the first rule inside it. A later run of
    /// declarations becomes a `nested_declarations` rule.
    fn blockContents(p: *Parser, context: Context, owner: ?AtRule) Error!Range {
        var run_start = p.storage.declarations.len;
        var own: ?Range = null;
        while (true) {
            const token = try p.peek();
            switch (token.tag) {
                .whitespace, .semicolon => {
                    _ = try p.consume();
                    continue;
                },
                .cdo, .cdc => if (context == .sheet) {
                    _ = try p.consume();
                    continue;
                },
                .eof, .r_brace => break,
                .at_keyword => {
                    const own_before = own;
                    const is_empty = p.storage.declarations.len == run_start;
                    p.closeRun(&own, run_start);
                    const start = p.startAt(token);
                    p.atRule(context) catch {
                        try p.dropAtRule(start, true);
                        // A run with no declaration does not end at a
                        // rule that leaves nothing behind.
                        if (is_empty) own = own_before;
                    };
                    run_start = p.storage.declarations.len;
                    continue;
                },
                else => {},
            }
            const in_declarations = context.allowsDeclarations();
            if (in_declarations) {
                const m = p.mark();
                const is_declaration = p.declaration(owner) catch {
                    // Section 5.5.5 reads what is no valid declaration
                    // again as a qualified rule that stops at a `;`, so
                    // a declaration CSS refuses costs its own tokens and
                    // nothing else of its block.
                    p.restore(m);
                    try p.dropItem(p.startAt(token), context, true, &own, &run_start);
                    continue;
                };
                if (is_declaration) continue;
                p.restore(m);
            }
            const start = p.startAt(token);
            if (!context.allowsQualifiedRules()) {
                // A rule where the block's grammar allows none, which
                // section 7.1 makes invalid. With recovery it is read as
                // a rule and dropped.
                if (!p.is_recovering) return p.fail(.invalid_block_item, token.loc);
                p.diagnostics.?.set(.invalid_block_item, token.loc);
                try p.dropItem(start, .declarations, true, &own, &run_start);
                continue;
            }
            if (context == .sheet) p.phase = .body;
            const own_before = own;
            p.closeRun(&own, run_start);
            p.qualifiedRule(context) catch {
                // Going back to `start` undoes the run that was closed for
                // the rule. Only a rule that had a block ends the run.
                own = own_before;
                try p.dropItem(start, context, in_declarations, &own, &run_start);
                continue;
            };
            run_start = p.storage.declarations.len;
        }
        p.closeRun(&own, run_start);
        return own.?;
    }

    /// Drops the item of a block that started at `start` and failed, as
    /// `dropQualifiedRule` does, and ends the run of declarations before
    /// it when it was a rule with a block in a style rule.
    fn dropItem(p: *Parser, start: Start, context: Context, in_declarations: bool, own: *?Range, run_start: *u32) Error!void {
        @branchHint(.cold);
        const had_block = try p.dropQualifiedRule(start, true, in_declarations);
        if (had_block and context == .style) p.endRun(own, run_start);
    }

    /// Ends a run of declarations at a rule that was dropped with its
    /// block, the "invalid rule error" of section 5.5.5, which ends a run
    /// only when the run holds a declaration.
    fn endRun(p: *Parser, own: *?Range, run_start: *u32) void {
        if (p.storage.declarations.len == run_start.*) return;
        p.closeRun(own, run_start.*);
        run_start.* = p.storage.declarations.len;
    }

    /// Ends a run of declarations at a rule inside the block, or at its end.
    fn closeRun(p: *Parser, own: *?Range, run_start: u32) void {
        const run: Range = .{ .start = run_start, .end = p.storage.declarations.len };
        if (own.* == null) {
            own.* = run;
            return;
        }
        if (run.len() == 0) return;
        const index = p.storage.rules.append(.{ .kind = .nested_declarations, .end = 0, .prelude = .empty, .declarations = run });
        if (p.storage.rules.at(index)) |rule| rule.end = index + 1;
    }

    /// Consume a declaration, section 5.5.6. Returns false, having written
    /// nothing worth keeping, when the item is not a declaration, so that
    /// the caller reads it as a rule.
    fn declaration(p: *Parser, owner: ?AtRule) Error!bool {
        const name_token = try p.peek();
        if (name_token.tag != .ident) return false;
        _, const name_index = try p.consume();
        try p.skipWhitespace();
        if ((try p.peek()).tag != .colon) return false;
        _ = try p.consume();
        // Section 5.5.6 reads the value of `unicode-range` with unicode
        // ranges allowed, and the colon has been consumed, so no token of
        // the value is read yet.
        p.tokenizer.has_unicode_ranges = tokenizer.eqlKeyword(p.text(name_token), "unicode-range");
        defer p.tokenizer.has_unicode_ranges = false;

        var value: Span = .{};
        // The last two component values that are not whitespace: each one's
        // token, and where the value ended before it.
        var last: ?Solid = null;
        var before_last: ?Solid = null;
        var has_block = false;
        var has_other = false;
        // The first `!` at the top of the value, which a custom property's
        // value may not hold either (CSS Syntax Level 3, section 7.2).
        var top_bang: ?Token = null;
        p.bang = null;
        p.has_substitution = false;
        p.bad_argument = null;
        while (true) {
            const token = try p.peek();
            switch (token.tag) {
                .eof, .semicolon, .r_brace => break,
                else => {},
            }
            const end_before = value.end;
            try p.componentValue(&value);
            if (token.tag == .whitespace) continue;
            if (token.tag == .delim and p.text(token)[0] == '!' and top_bang == null) top_bang = token;
            if (token.tag == .l_brace) has_block = true else has_other = true;
            before_last = last;
            last = .{ .token = token, .end_before = end_before };
        }

        const property = nameOf(p.text(name_token), owner);
        const is_custom = if (property) |name| name == .custom else false;
        var important = false;
        var range = value.range();
        if (last) |l| if (before_last) |b| {
            if (b.token.tag == .delim and p.text(b.token)[0] == '!' and l.token.tag == .ident and tokenizer.eqlKeyword(p.text(l.token), "important")) {
                important = true;
                range.end = @max(range.start, b.end_before);
                if (p.bang) |bang| if (bang.loc.start == b.token.loc.start) {
                    p.bang = null;
                };
                if (top_bang) |bang| if (bang.loc.start == b.token.loc.start) {
                    top_bang = null;
                };
            }
        };
        if (!is_custom and has_block and has_other) return false;
        const known = property orelse return p.fail(.unknown_property, name_token.loc);
        if (p.bad_argument) |argument| return p.fail(.invalid_substitution, argument.loc);
        if (!is_custom and range.len() == 0) return p.fail(.empty_value, name_token.loc);
        // One of them leaves the rest of the value to the element, which may
        // hold a `!` inside a block, as a custom property's may.
        if (if (is_custom or p.has_substitution) top_bang else p.bang) |bang| return p.fail(.invalid_important, bang.loc);
        _ = p.storage.declarations.append(.{ .property = known, .name = name_index, .value = range, .important = important });
        return true;
    }

    const Solid = struct { token: Token, end_before: u32 };
};

/// What a declaration's name is in a block of `owner`: a property, or a
/// descriptor of the at-rule. Null when CSS defines neither there.
fn nameOf(raw: []const u8, owner: ?AtRule) ?properties.Name {
    // CSS Variables reserves `--` alone for itself.
    if (std.mem.eql(u8, raw, "--")) return null;
    const lists = properties.descriptors;
    const list: []const []const u8 = switch (owner orelse return properties.lookup(raw)) {
        .font_face => &lists.font_face,
        .counter_style => &lists.counter_style,
        .property => &lists.property,
        .font_palette_values => &lists.font_palette_values,
        .font_feature_values => &lists.font_feature_values,
        .view_transition => &lists.view_transition,
        .page => if (properties.isDescriptor(&lists.page, raw)) return .descriptor else return properties.lookup(raw),
        // A feature block names its features as the author likes.
        .stylistic, .historical_forms, .styleset, .character_variant, .swash, .ornaments, .annotation => return .descriptor,
        else => return properties.lookup(raw),
    };
    if (raw.len >= 2 and raw[0] == '-' and raw[1] != '-') return .vendor;
    return if (properties.isDescriptor(list, raw)) .descriptor else null;
}

/// Whether an encoding label names UTF-8 or UTF-16 in the Encoding
/// Standard, which section 3.2 of CSS Syntax Level 3 reads as UTF-8.
fn isUtf8Label(raw: []const u8) bool {
    const labels = [_][]const u8{
        "unicode-1-1-utf-8", "unicode11utf8", "unicode20utf8", "utf-8",           "utf8",  "x-unicode20utf8",
        "unicodefffe",       "utf-16be",      "csunicode",     "iso-10646-ucs-2", "ucs-2", "unicode",
        "unicodefeff",       "utf-16",        "utf-16le",
    };
    const label = std.mem.trim(u8, raw, "\t\n\x0c\r ");
    for (labels) |name| if (std.ascii.eqlIgnoreCase(label, name)) return true;
    return false;
}

/// The next token that is not whitespace.
fn nextSolid(t: *Tokenizer) Token {
    while (true) {
        const token = t.next();
        if (token.tag != .whitespace) return token;
    }
}

test {
    _ = @import("parser_test.zig");
}

fn expectValid(source: [:0]const u8) !void {
    var diagnostics: Diagnostics = .{};
    var storage: Storage = .{};
    parse(source, &storage, &diagnostics) catch |err| {
        std.debug.print("{f}\n", .{diagnostics});
        return err;
    };
}

fn expectFailure(tag: Diagnostics.Tag, line: usize, column: usize, source: [:0]const u8) !void {
    var diagnostics: Diagnostics = .{};
    var storage: Storage = .{};
    try std.testing.expectError(error.ParseCss, parse(source, &storage, &diagnostics));
    std.testing.expectEqual(tag, diagnostics.tag) catch |err| {
        std.debug.print("{f}\n", .{diagnostics});
        return err;
    };
    const where = diagnostics.location();
    try std.testing.expectEqual(line, where.line);
    try std.testing.expectEqual(column, where.column);
}

test "every at-rule CSS defines" {
    try expectValid(
        \\@charset "utf-8";
        \\@layer reset, base.colors;
        \\@import url(a.css);
        \\@import "b.css" layer(base) supports(display: grid) screen and (min-width: 600px);
        \\@import url("c.css") print;
        \\@namespace svg url(http://www.w3.org/2000/svg);
        \\@namespace "http://www.w3.org/1999/xhtml";
        \\@layer base { .a { color: red } }
        \\@layer { .b { color: blue } }
        \\@media screen and (min-width: 600px) { @media (hover) { .c { color: red } } }
        \\@supports (display: grid) and (not (display: inline-grid)) { .d { display: grid } }
        \\@container sidebar (min-width: 400px) { .e { width: 50% } }
        \\@scope (.card) to (.content) { img { border: 1px solid } }
        \\@starting-style { .f { opacity: 0 } }
        \\@font-face { font-family: "Inter"; src: url(inter.woff2) format("woff2"); unicode-range: U+0000-00FF, U+0131; }
        \\@font-feature-values Font One { font-display: swap; @styleset { nice-style: 12; } @swash { fancy: 1 } }
        \\@font-palette-values --identifier { font-family: Bixa; override-colors: 0 red; }
        \\@counter-style thumbs { system: cyclic; symbols: "👍"; suffix: " "; }
        \\@property --angle { syntax: '<angle>'; inherits: false; initial-value: 0deg; }
        \\@keyframes spin { from { transform: rotate(0) } 50%, 75% { opacity: .5 } to { transform: rotate(1turn) } }
        \\@keyframes "quoted name" { 0% { top: 0 } }
        \\@keyframes --dashed { 0% { top: 0 } }
        \\@-webkit-keyframes spin { from { opacity: 0 } }
        \\@page :first { margin: 1in; @top-left { content: "x" } @bottom-right-corner { content: counter(page) } }
        \\@view-transition { navigation: auto; }
        \\@position-try --custom-bottom { top: anchor(bottom); }
        \\@-moz-document url-prefix() { .g { color: red } }
        \\@-ms-viewport { width: device-width; }
        \\@custom-media --narrow (width < 600px);
    );
}

test "nesting" {
    try expectValid(
        \\.card {
        \\  color: red;
        \\  &:hover { color: blue; }
        \\  > .title { font-weight: bold }
        \\  .theme-dark & { color: white }
        \\  + .card, ~ p { margin: 0 }
        \\  div:hover & { padding: 0 }
        \\  @media (width > 600px) { padding: 8px; & .x { gap: 0 } }
        \\  gap: 4px;
        \\}
    );
    var tokens: [256]Token = undefined;
    var rules: [16]Sheet.Rule = undefined;
    var declarations: [16]Sheet.Declaration = undefined;
    var parts: [64]selector.Part = undefined;
    var storage: Storage = .{ .tokens = .{ .items = &tokens }, .rules = .{ .items = &rules }, .declarations = .{ .items = &declarations }, .selectors = .{ .items = &parts } };
    try parse(".a { color: red; &:hover { color: blue } b { gap: 0 } padding: 1px; }", &storage, null);
    try std.testing.expectEqual(4, storage.rules.len);
    try std.testing.expectEqual(4, rules[0].end);
    try std.testing.expectEqual(Range{ .start = 0, .end = 1 }, rules[0].declarations);
    try std.testing.expectEqual(Sheet.Rule.Kind.nested_declarations, rules[3].kind);
    try std.testing.expectEqual(Range{ .start = 3, .end = 4 }, rules[3].declarations);
}

test "declarations" {
    try expectValid(
        \\.a {
        \\  --empty:;
        \\  --block: { a: b; c: [d] };
        \\  color: red ! IMPORTANT;
        \\  background: url(x.png) no-repeat, linear-gradient(to right, #fff 0%, rgb(0 0 0 / .5) 100%);
        \\  -webkit-appearance: none;
        \\  grid-template-areas: "a b" "c d";
        \\  width: calc(100% - (2 * var(--gap, 4px)));
        \\  font: italic bold 12px/30px Georgia, serif;
        \\}
        \\<!-- .b { color: red } -->
    );
    var tokens: [64]Token = undefined;
    var declarations: [4]Sheet.Declaration = undefined;
    var rules: [1]Sheet.Rule = undefined;
    var parts: [4]selector.Part = undefined;
    var storage: Storage = .{ .tokens = .{ .items = &tokens }, .rules = .{ .items = &rules }, .declarations = .{ .items = &declarations }, .selectors = .{ .items = &parts } };
    const source = ".a { color : red !important ; --x: { y } ; margin:0 auto}";
    try parse(source, &storage, null);
    const sheet: Sheet = .{ .source = source, .tokens = &tokens, .rules = &rules, .declarations = &declarations, .selectors = &parts };
    try std.testing.expect(declarations[0].important);
    try std.testing.expectEqualStrings("red", sheet.rangeText(declarations[0].value));
    try std.testing.expectEqual(properties.Name.custom, declarations[1].property);
    try std.testing.expectEqualStrings("{ y }", sheet.rangeText(declarations[1].value));
    try std.testing.expectEqualStrings("0 auto", sheet.rangeText(declarations[2].value));
    try std.testing.expectEqualStrings("margin", declarations[2].property.text().?);
}

test "text that is not valid CSS" {
    try expectFailure(.unterminated_comment, 1, 6, ".a {}/* a");
    try expectFailure(.newline_in_string, 1, 20, ".a { content: \"line\nbreak\" }");
    try expectFailure(.bad_url, 1, 24, ".a { background: url(a b) }");
    try expectFailure(.unexpected_r_brace, 2, 1, ".a { }\n}");
    try expectFailure(.eof_in_prelude, 1, 3, ".a");
    try expectFailure(.eof_in_block, 1, 16, ".a { color: red");
    try expectFailure(.eof_in_block, 1, 22, ".a { color: rgb(1 2 3");
    try expectFailure(.unmatched_bracket, 1, 16, ".a { color: red) }");
    try expectFailure(.invalid_block_item, 1, 6, ".a { 4px; }");
    try expectFailure(.invalid_block_item, 1, 22, "@font-face { src: x; .b { } }");
    try expectFailure(.custom_property_prelude, 1, 1, "--x: y { }");
    try expectFailure(.unknown_at_rule, 1, 1, "@tailwind base;");
    try expectFailure(.unexpected_block, 1, 1, "@import url(a.css) { }");
    try expectFailure(.missing_block, 1, 1, "@media screen;");
    try expectFailure(.not_allowed_here, 1, 6, ".a { @font-face { } }");
    try expectFailure(.not_allowed_here, 1, 16, "@media print { @import url(a.css); }");
    try expectFailure(.misplaced_at_rule, 2, 1, ".a {}\n@import url(a.css);");
    try expectFailure(.invalid_prelude, 1, 10, "@charset utf-8;");
    try expectFailure(.invalid_prelude, 1, 19, "@keyframes spin { 50 { } }");
    try expectFailure(.invalid_prelude, 1, 15, "@layer a.b, c d;");
    try expectFailure(.invalid_prelude, 1, 11, "@property angle { }");
    try expectFailure(.unknown_property, 2, 3, ".a {\n  colour: red;\n}");
    try expectFailure(.unknown_property, 1, 14, "@font-face { color: red }");
    try expectFailure(.invalid_important, 1, 17, ".a { color: red !ie }");
    try expectFailure(.empty_value, 1, 6, ".a { color: ; }");
    try expectFailure(.invalid_substitution, 1, 21, ".a { color: var(--b,;) }");
    try expectFailure(.invalid_substitution, 1, 19, ".a { --c: var(--b,!important) }");
    try expectFailure(.invalid_substitution, 1, 20, ".a { width: attr(b,;) }");
    try expectFailure(.invalid_substitution, 1, 19, ".a { width: env(b,!important) }");
    try expectFailure(.expected_selector, 1, 1, "{ color: red }");
    try expectFailure(.unknown_pseudo_class, 1, 3, "a:hovr { }");
    try expectFailure(.unexpected_token, 1, 2, "a'b' { }");
}
