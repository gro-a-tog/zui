//! The part of JavaScript that a test page may use to change itself, read
//! into statements: variables, functions, conditions, loops, calls,
//! assignments, sums, errors and the patterns that take a value apart. A script
//! that holds any other form is unread whole.
//! `Script.zig` runs the statements. Modelled on std/zig/Parse.zig.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Syntax = @This();

statements: []const Statement,
/// Each name that the script reads or writes, that it declares, and that it
/// takes from an object or gives to one it writes out, for the check that
/// every one of them is known.
names: []const []const u8,
declared: []const []const u8,
members: []const []const u8,
fields: []const []const u8,

pub const Expression = union(enum) {
    undefined,
    null,
    boolean: bool,
    number: f64,
    string: []const u8,
    /// A template, whose parts join into one text.
    template: []const Expression,
    name: []const u8,
    member: *const Member,
    index: *const Index,
    call: *const Call,
    new: *const Call,
    assign: *const Assign,
    binary: *const Binary,
    not: *const Expression,
    minus: *const Expression,
    /// A `void`, which gives `undefined` whatever it holds.
    void: *const Expression,
    /// A `typeof`, which names the kind of what it holds.
    type_of: *const Expression,
    /// Each item of a list, in the list or the call that holds this.
    spread: *const Expression,
    await: *const Expression,
    step: *const Step,
    condition: *const Condition,
    array: []const Expression,
    object: []const Field,
    function: *const Function,

    pub const Member = struct { object: Expression, name: []const u8 };
    pub const Index = struct { object: Expression, at: Expression };
    pub const Call = struct { callee: Expression, arguments: []const Expression };
    /// `operator` is null for a plain `=`.
    pub const Assign = struct { target: Expression, operator: ?Operator, value: Expression };
    pub const Binary = struct { operator: Operator, left: Expression, right: Expression };
    pub const Step = struct { target: Expression, by: f64, is_prefix: bool };
    pub const Condition = struct { condition: Expression, then: Expression, otherwise: Expression };
    pub const Field = union(enum) {
        named: struct { key: Key, value: Expression },
        /// Every field of another object.
        spread: Expression,
    };
};

/// The name of a field, written out or what an expression gives.
pub const Key = union(enum) { name: []const u8, computed: Expression };

/// What takes a value: a name, or patterns for the parts of a list or of an
/// object (ECMAScript §14.3.3).
pub const Pattern = union(enum) {
    name: []const u8,
    /// One for each item of a list, or null for one that is skipped.
    items: []const ?Part,
    fields: []const Field,

    pub const Part = struct {
        pattern: Pattern,
        /// What it takes in place of `undefined`.
        default: ?Expression = null,
        /// Whether it takes all that is left, in a list or an object of its own.
        is_rest: bool = false,
    };
    pub const Field = struct { key: Key, part: Part };
};

/// `equal` is `===`, and `like` is `==`, which may turn one side into the kind
/// of the other.
pub const Operator = enum { add, subtract, multiply, divide, remainder, equal, unequal, like, unlike, less, greater, at_most, at_least, in, @"and", @"or" };

pub const Function = struct {
    name: ?[]const u8,
    parameters: []const Pattern.Part,
    body: []const Statement,
    is_async: bool,
};

pub const Statement = union(enum) {
    expression: Expression,
    declare: Declare,
    function: *const Function,
    @"return": ?Expression,
    @"if": *const If,
    @"for": *const For,
    each: *const Each,
    block: []const Statement,
    @"break",
    @"continue",
    throw: Expression,
    @"try": *const Try,

    pub const Declare = struct {
        /// Whether it is a `var`, which its whole function sees.
        is_var: bool,
        variables: []const Variable,

        pub const Variable = struct { pattern: Pattern, value: ?Expression };
    };
    /// `handler` takes what the statements throw, by `caught` if it names it, and
    /// `last` runs however the others end.
    pub const Try = struct { statements: []const Statement, caught: ?Pattern, handler: ?[]const Statement, last: ?[]const Statement };
    pub const If = struct { condition: Expression, then: Statement, otherwise: ?Statement };
    /// A `for` of three parts, or a `while`, which has the second alone.
    pub const For = struct { start: ?Statement, condition: ?Expression, step: ?Expression, body: Statement };
    /// A loop over what a list holds, or over the names in an object.
    pub const Each = struct { pattern: Pattern, holder: Holder, is_names: bool, list: Expression, body: Statement };
    /// What holds the variables of an `Each`: one round of it, its function, or
    /// what holds the name already.
    pub const Holder = enum { round, function, outside };
};

pub const Result = union(enum) {
    syntax: Syntax,
    /// The line of the script that holds what the reader does not know.
    unread: []const u8,
};

/// Reads `source`. What it returns lives in `arena` and in `source`.
pub fn parse(arena: Allocator, source: []const u8) Allocator.Error!Result {
    var parser: Parser = .{ .arena = arena, .source = source };
    const statements = parser.statementsUntil(null) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Unread => return .{ .unread = lineAt(source, parser.token_start) },
    };
    return .{ .syntax = .{
        .statements = statements,
        .names = parser.names.items,
        .declared = parser.declared.items,
        .members = parser.members.items,
        .fields = parser.fields.items,
    } };
}

/// The line of `source` that holds the byte `at`, without the space around
/// it.
fn lineAt(source: []const u8, at: usize) []const u8 {
    const start = if (std.mem.findLastAny(u8, source[0..at], "\r\n")) |newline| newline + 1 else 0;
    const end = std.mem.findAnyPos(u8, source, at, "\r\n") orelse source.len;
    return std.mem.trim(u8, source[start..end], &std.ascii.whitespace);
}

const Token = struct {
    tag: Tag,
    /// The text of a word, a number or a symbol, and of a string what stands
    /// between its quotes.
    text: []const u8,
    /// Whether a line ends before it.
    is_after_newline: bool,

    const Tag = enum { word, number, string, template, symbol, end };

    fn is(token: Token, text: []const u8) bool {
        return switch (token.tag) {
            .word, .symbol => std.mem.eql(u8, token.text, text),
            .number, .string, .template, .end => false,
        };
    }
};

/// The symbols of more than one byte, the longer before those they start
/// with. The parser refuses the ones it gives no meaning.
const long_symbols = [_][]const u8{ "...", "===", "!==", "**=", "&&=", "||=", "??=", ">>>", "=>", "==", "!=", "<=", ">=", "&&", "||", "??", "?.", "++", "--", "+=", "-=", "*=", "/=", "%=", "**", "<<", ">>" };

const Operation = struct { precedence: u8, operator: Operator };

const operations = std.StaticStringMap(Operation).initComptime(.{
    .{ "||", Operation{ .precedence = 1, .operator = .@"or" } },
    .{ "&&", Operation{ .precedence = 2, .operator = .@"and" } },
    .{ "==", Operation{ .precedence = 3, .operator = .like } },
    .{ "===", Operation{ .precedence = 3, .operator = .equal } },
    .{ "!=", Operation{ .precedence = 3, .operator = .unlike } },
    .{ "!==", Operation{ .precedence = 3, .operator = .unequal } },
    .{ "<", Operation{ .precedence = 4, .operator = .less } },
    .{ ">", Operation{ .precedence = 4, .operator = .greater } },
    .{ "<=", Operation{ .precedence = 4, .operator = .at_most } },
    .{ ">=", Operation{ .precedence = 4, .operator = .at_least } },
    .{ "in", Operation{ .precedence = 4, .operator = .in } },
    .{ "+", Operation{ .precedence = 5, .operator = .add } },
    .{ "-", Operation{ .precedence = 5, .operator = .subtract } },
    .{ "*", Operation{ .precedence = 6, .operator = .multiply } },
    .{ "/", Operation{ .precedence = 6, .operator = .divide } },
    .{ "%", Operation{ .precedence = 6, .operator = .remainder } },
});

const assignments = std.StaticStringMap(?Operator).initComptime(.{
    .{ "=", null }, .{ "+=", .add }, .{ "-=", .subtract }, .{ "*=", .multiply }, .{ "/=", .divide },
});

/// The words that start or join forms which the reader does not know, or that
/// stand where a value would.
const reserved = std.StaticStringMap(void).initComptime(.{
    .{"break"},     .{"case"},  .{"catch"},      .{"class"},  .{"const"},   .{"continue"}, .{"debugger"}, .{"default"},
    .{"delete"},    .{"do"},    .{"else"},       .{"export"}, .{"extends"}, .{"finally"},  .{"for"},      .{"if"},
    .{"import"},    .{"in"},    .{"instanceof"}, .{"let"},    .{"of"},      .{"return"},   .{"super"},    .{"switch"},
    .{"this"},      .{"throw"}, .{"try"},        .{"typeof"}, .{"var"},     .{"void"},     .{"while"},    .{"with"},
    .{"arguments"}, .{"yield"}, .{"eval"},       .{"await"},
});

const Parser = struct {
    arena: Allocator,
    source: []const u8,
    at: usize = 0,
    /// Where the token read last starts.
    token_start: usize = 0,
    depth: u32 = 0,
    /// Whether the function being read is one that `await` may stand in.
    is_async: bool = false,
    names: std.ArrayList([]const u8) = .empty,
    declared: std.ArrayList([]const u8) = .empty,
    members: std.ArrayList([]const u8) = .empty,
    fields: std.ArrayList([]const u8) = .empty,

    const Error = Allocator.Error || error{Unread};

    /// How deep statements and expressions may nest.
    const max_depth = 200;

    fn enter(parser: *Parser) Error!void {
        if (parser.depth == max_depth) return error.Unread;
        parser.depth += 1;
    }

    fn make(parser: *Parser, value: anytype) Allocator.Error!*const @TypeOf(value) {
        const made = try parser.arena.create(@TypeOf(value));
        made.* = value;
        return made;
    }

    /// Reads statements up to `closing`, which it takes, or to the end of the
    /// script for null.
    fn statementsUntil(parser: *Parser, closing: ?[]const u8) Error![]const Statement {
        var statements: std.ArrayList(Statement) = .empty;
        while (true) {
            const token = parser.peek();
            if (closing) |text| {
                if (token.is(text)) {
                    _ = parser.next();
                    return statements.items;
                }
            } else if (token.tag == .end) return statements.items;
            if (parser.take(";")) continue;
            try statements.append(parser.arena, try parser.statement());
        }
    }

    fn statement(parser: *Parser) Error!Statement {
        try parser.enter();
        defer parser.depth -= 1;
        const token = parser.peek();
        if (token.tag == .symbol) {
            if (parser.take("{")) return .{ .block = try parser.statementsUntil("}") };
            if (parser.take(";")) return .{ .block = &.{} };
        }
        if (token.tag == .word) {
            if (token.is("let") or token.is("const") or token.is("var")) {
                const declared = try parser.declaration();
                try parser.endStatement();
                return declared;
            }
            if (parser.isFunction()) return .{ .function = try parser.function() };
            if (parser.take("if")) {
                try parser.expect("(");
                const condition = try parser.expression();
                try parser.expect(")");
                const then = try parser.statement();
                return .{ .@"if" = try parser.make(Statement.If{
                    .condition = condition,
                    .then = then,
                    .otherwise = if (parser.take("else")) try parser.statement() else null,
                }) };
            }
            if (parser.take("while")) {
                try parser.expect("(");
                const condition = try parser.expression();
                try parser.expect(")");
                return .{ .@"for" = try parser.make(Statement.For{ .start = null, .condition = condition, .step = null, .body = try parser.statement() }) };
            }
            if (parser.take("for")) return parser.loop();
            if (parser.take("return")) {
                const value = if (parser.endsStatement()) null else try parser.expression();
                try parser.endStatement();
                return .{ .@"return" = value };
            }
            if (parser.take("throw")) {
                if (parser.endsStatement()) return error.Unread;
                const value = try parser.expression();
                try parser.endStatement();
                return .{ .throw = value };
            }
            if (parser.take("try")) return parser.attempt();
            inline for (.{ Statement.@"break", Statement.@"continue" }) |jump| if (parser.take(@tagName(jump))) {
                try parser.endStatement();
                return jump;
            };
        }
        const value = try parser.expression();
        try parser.endStatement();
        return .{ .expression = value };
    }

    fn attempt(parser: *Parser) Error!Statement {
        try parser.expect("{");
        const statements = try parser.statementsUntil("}");
        var caught: ?Pattern = null;
        var handler: ?[]const Statement = null;
        if (parser.take("catch")) {
            if (parser.take("(")) {
                caught = try parser.pattern();
                try parser.expect(")");
            }
            try parser.expect("{");
            handler = try parser.statementsUntil("}");
        }
        const last = if (parser.take("finally")) last: {
            try parser.expect("{");
            break :last try parser.statementsUntil("}");
        } else null;
        if (handler == null and last == null) return error.Unread;
        return .{ .@"try" = try parser.make(Statement.Try{ .statements = statements, .caught = caught, .handler = handler, .last = last }) };
    }

    fn loop(parser: *Parser) Error!Statement {
        try parser.expect("(");
        const token = parser.peek();
        var start: ?Statement = null;
        const is_declared = token.is("let") or token.is("const") or token.is("var");
        const before = parser.mark();
        if (is_declared) _ = parser.next();
        // A name that nothing declares becomes the window's.
        const maybe_pattern: ?Pattern = parser.pattern() catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Unread => null,
        };
        if (maybe_pattern) |pattern_read| {
            const is_names = parser.take("in");
            if (is_names or parser.take("of")) {
                // An assignment to the parts of a value is not read.
                if (!is_declared and pattern_read != .name) return error.Unread;
                const over = try parser.expression();
                try parser.expect(")");
                const holder: Statement.Holder = if (token.is("var")) .function else if (is_declared) .round else .outside;
                return .{ .each = try parser.make(Statement.Each{ .pattern = pattern_read, .holder = holder, .is_names = is_names, .list = over, .body = try parser.statement() }) };
            }
        }
        parser.goBack(before);
        if (is_declared) {
            start = try parser.declaration();
        } else if (!token.is(";")) start = .{ .expression = try parser.expression() };
        try parser.expect(";");
        const condition = if (parser.peek().is(";")) null else try parser.expression();
        try parser.expect(";");
        const step = if (parser.peek().is(")")) null else try parser.expression();
        try parser.expect(")");
        return .{ .@"for" = try parser.make(Statement.For{ .start = start, .condition = condition, .step = step, .body = try parser.statement() }) };
    }

    fn declaration(parser: *Parser) Error!Statement {
        const is_var = parser.next().is("var");
        var variables: std.ArrayList(Statement.Declare.Variable) = .empty;
        while (true) {
            const taker = try parser.pattern();
            const value = if (parser.take("=")) try parser.expression() else null;
            if (taker != .name and value == null) return error.Unread;
            try variables.append(parser.arena, .{ .pattern = taker, .value = value });
            if (!parser.take(",")) break;
        }
        return .{ .declare = .{ .is_var = is_var, .variables = variables.items } };
    }

    /// Reads what takes a value, and notes each name it declares.
    fn pattern(parser: *Parser) Error!Pattern {
        try parser.enter();
        defer parser.depth -= 1;
        if (parser.take("[")) {
            var items: std.ArrayList(?Pattern.Part) = .empty;
            while (!parser.take("]")) {
                if (parser.take(",")) {
                    try items.append(parser.arena, null);
                    continue;
                }
                try items.append(parser.arena, try parser.part());
                if (!parser.peek().is("]")) try parser.expect(",");
            }
            return .{ .items = items.items };
        }
        if (!parser.take("{")) return .{ .name = try parser.newName() };
        var fields: std.ArrayList(Pattern.Field) = .empty;
        while (!parser.take("}")) {
            if (parser.peek().is("...")) {
                const rest = try parser.part();
                if (rest.pattern != .name) return error.Unread;
                try fields.append(parser.arena, .{ .key = .{ .name = "" }, .part = rest });
            } else {
                const token = parser.peek();
                const field_key = try parser.key();
                if (parser.take(":")) {
                    try fields.append(parser.arena, .{ .key = field_key, .part = try parser.part() });
                } else {
                    if (token.tag != .word or reserved.has(token.text)) return error.Unread;
                    try parser.declared.append(parser.arena, token.text);
                    const default = if (parser.take("=")) try parser.expression() else null;
                    try fields.append(parser.arena, .{ .key = field_key, .part = .{ .pattern = .{ .name = token.text }, .default = default } });
                }
            }
            if (!parser.peek().is("}")) try parser.expect(",");
        }
        return .{ .fields = fields.items };
    }

    /// Reads one part of a pattern or a parameter, which with `...` is the last.
    fn part(parser: *Parser) Error!Pattern.Part {
        const is_rest = parser.take("...");
        const taker = try parser.pattern();
        if (!is_rest) return .{ .pattern = taker, .default = if (parser.take("=")) try parser.expression() else null };
        const token = parser.peek();
        if (!token.is("]") and !token.is("}") and !token.is(")")) return error.Unread;
        return .{ .pattern = taker, .is_rest = true };
    }

    /// Reads the name of a field, in an object or in a pattern.
    fn key(parser: *Parser) Error!Key {
        const token = parser.next();
        if (token.is("[")) {
            const computed = try parser.expression();
            try parser.expect("]");
            return .{ .computed = computed };
        }
        const name = switch (token.tag) {
            .word => token.text,
            .string => try parser.unescaped(token.text),
            // One written as JavaScript writes the number is that text.
            .number => for (token.text, 0..) |c, i| {
                if (!std.ascii.isDigit(c) or (c == '0' and i == 0 and token.text.len != 1)) return error.Unread;
            } else token.text,
            .template, .symbol, .end => return error.Unread,
        };
        try parser.fields.append(parser.arena, name);
        return .{ .name = name };
    }

    /// Reads parameters after their opening parenthesis.
    fn parameterList(parser: *Parser) Error![]const Pattern.Part {
        var parameters: std.ArrayList(Pattern.Part) = .empty;
        while (!parser.take(")")) {
            try parameters.append(parser.arena, try parser.part());
            if (!parser.peek().is(")")) try parser.expect(",");
        }
        return parameters.items;
    }

    /// Where the parser stands and what it has noted.
    const Mark = struct { at: usize, names: usize, declared: usize, members: usize, fields: usize };

    fn mark(parser: *const Parser) Mark {
        return .{ .at = parser.at, .names = parser.names.items.len, .declared = parser.declared.items.len, .members = parser.members.items.len, .fields = parser.fields.items.len };
    }

    /// Forgets all that was read since `to`.
    fn goBack(parser: *Parser, to: Mark) void {
        parser.at = to.at;
        parser.names.shrinkRetainingCapacity(to.names);
        parser.declared.shrinkRetainingCapacity(to.declared);
        parser.members.shrinkRetainingCapacity(to.members);
        parser.fields.shrinkRetainingCapacity(to.fields);
    }

    /// Whether a statement ends before the next token, by a semicolon, a
    /// closing brace, a line's end or the script's.
    fn endsStatement(parser: *Parser) bool {
        const token = parser.peek();
        return token.tag == .end or token.is(";") or token.is("}") or token.is_after_newline;
    }

    fn endStatement(parser: *Parser) Error!void {
        if (!parser.endsStatement()) {
            _ = parser.next();
            return error.Unread;
        }
        _ = parser.take(";");
    }

    fn expression(parser: *Parser) Error!Expression {
        try parser.enter();
        defer parser.depth -= 1;
        if (try parser.arrow()) |function_read| return .{ .function = function_read };
        const target = try parser.binary(0);
        if (parser.take("?")) {
            const then = try parser.expression();
            try parser.expect(":");
            return .{ .condition = try parser.make(Expression.Condition{ .condition = target, .then = then, .otherwise = try parser.expression() }) };
        }
        const token = parser.peek();
        if (token.tag != .symbol) return target;
        const operator = assignments.get(token.text) orelse return target;
        _ = parser.next();
        switch (target) {
            // A name that nothing declares becomes the window's.
            .name => |name| try parser.declared.append(parser.arena, name),
            // So does what a script gives the window.
            .member => |member| if (member.object == .name and std.mem.eql(u8, member.object.name, "window")) {
                try parser.declared.append(parser.arena, member.name);
                try parser.fields.append(parser.arena, member.name);
            },
            .index => {},
            else => return error.Unread,
        }
        return .{ .assign = try parser.make(Expression.Assign{ .target = target, .operator = operator, .value = try parser.expression() }) };
    }

    /// Reads an arrow function, or returns null where none starts.
    fn arrow(parser: *Parser) Error!?*const Function {
        const before = parser.mark();
        const is_async = parser.peek().is("async");
        if (is_async) _ = parser.next();
        const maybe_parameters: ?[]const Pattern.Part = parameters: {
            const first = parser.next();
            if (first.is("(")) break :parameters parser.parameterList() catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Unread => null,
            };
            if (first.tag != .word or reserved.has(first.text)) break :parameters null;
            try parser.declared.append(parser.arena, first.text);
            break :parameters (try parser.make([1]Pattern.Part{.{ .pattern = .{ .name = first.text } }}));
        };
        if (maybe_parameters == null or !parser.take("=>")) {
            parser.goBack(before);
            return null;
        }
        const is_outer_async = parser.is_async;
        parser.is_async = is_async;
        defer parser.is_async = is_outer_async;
        const body: []const Statement = if (parser.take("{")) try parser.statementsUntil("}") else body: {
            const value: Statement = .{ .@"return" = try parser.expression() };
            break :body (try parser.make([1]Statement{value}));
        };
        return try parser.make(Function{ .name = null, .parameters = maybe_parameters.?, .body = body, .is_async = is_async });
    }

    fn isFunction(parser: *Parser) bool {
        const start = parser.at;
        defer parser.at = start;
        const token = parser.next();
        return token.is("function") or (token.is("async") and parser.next().is("function"));
    }

    fn function(parser: *Parser) Error!*const Function {
        const is_async = parser.take("async");
        try parser.expect("function");
        const name = if (parser.peek().tag == .word) try parser.newName() else null;
        try parser.expect("(");
        const parameters = try parser.parameterList();
        try parser.expect("{");
        const is_outer_async = parser.is_async;
        parser.is_async = is_async;
        defer parser.is_async = is_outer_async;
        return parser.make(Function{ .name = name, .parameters = parameters, .body = try parser.statementsUntil("}"), .is_async = is_async });
    }

    fn binary(parser: *Parser, least: u8) Error!Expression {
        var left = try parser.unary();
        while (true) {
            const token = parser.peek();
            if (token.tag != .symbol and token.tag != .word) return left;
            const operation = operations.get(token.text) orelse return left;
            if (operation.precedence <= least) return left;
            _ = parser.next();
            const right = try parser.binary(operation.precedence);
            // What is assigned must not be read while it is written.
            const joined = try parser.make(Expression.Binary{ .operator = operation.operator, .left = left, .right = right });
            left = .{ .binary = joined };
        }
    }

    fn unary(parser: *Parser) Error!Expression {
        try parser.enter();
        defer parser.depth -= 1;
        if (parser.take("!")) return .{ .not = try parser.make(try parser.unary()) };
        if (parser.take("-")) return .{ .minus = try parser.make(try parser.unary()) };
        if (parser.take("void")) return .{ .void = try parser.make(try parser.unary()) };
        if (parser.take("typeof")) return .{ .type_of = try parser.make(try parser.unary()) };
        if (parser.is_async and parser.take("await")) return .{ .await = try parser.make(try parser.unary()) };
        for ([_]struct { []const u8, f64 }{ .{ "++", 1 }, .{ "--", -1 } }) |prefix| {
            const symbol, const by = prefix;
            if (parser.take(symbol)) return .{ .step = try parser.make(Expression.Step{ .target = try parser.unary(), .by = by, .is_prefix = true }) };
        }
        const value = try parser.postfix();
        const token = parser.peek();
        if (token.is_after_newline or !(token.is("++") or token.is("--"))) return value;
        _ = parser.next();
        return .{ .step = try parser.make(Expression.Step{ .target = value, .by = if (token.is("++")) 1 else -1, .is_prefix = false }) };
    }

    fn postfix(parser: *Parser) Error!Expression {
        var is_new = parser.take("new");
        var value = try parser.primary();
        while (true) {
            if (parser.take(".")) {
                const name = parser.next();
                if (name.tag != .word) return error.Unread;
                // What a style is asked for is a property of CSS.
                const is_style = switch (value) {
                    .member => |object| std.mem.eql(u8, object.name, "style"),
                    .call => |call| switch (call.callee) {
                        .name => |callee| std.mem.eql(u8, callee, "getComputedStyle"),
                        .member => |callee| std.mem.eql(u8, callee.name, "getComputedStyle"),
                        else => false,
                    },
                    else => false,
                };
                if (!is_style) try parser.members.append(parser.arena, name.text);
                const member = try parser.make(Expression.Member{ .object = value, .name = name.text });
                value = .{ .member = member };
            } else if (parser.take("[")) {
                const at = try parser.expression();
                try parser.expect("]");
                const index = try parser.make(Expression.Index{ .object = value, .at = at });
                value = .{ .index = index };
            } else if (parser.take("(")) {
                const arguments = try parser.list(")");
                const call = try parser.make(Expression.Call{ .callee = value, .arguments = arguments });
                if (is_new and value != .name) return error.Unread;
                value = if (is_new) .{ .new = call } else .{ .call = call };
                is_new = false;
            } else if (is_new) {
                if (value != .name) return error.Unread;
                const call = try parser.make(Expression.Call{ .callee = value, .arguments = &.{} });
                return .{ .new = call };
            } else return value;
        }
    }

    fn list(parser: *Parser, closing: []const u8) Error![]const Expression {
        var items: std.ArrayList(Expression) = .empty;
        while (!parser.take(closing)) {
            const is_spread = parser.take("...");
            const item = try parser.expression();
            try items.append(parser.arena, if (is_spread) .{ .spread = try parser.make(item) } else item);
            if (!parser.peek().is(closing)) try parser.expect(",");
        }
        return items.items;
    }

    fn primary(parser: *Parser) Error!Expression {
        if (parser.isFunction()) return .{ .function = try parser.function() };
        const token = parser.next();
        switch (token.tag) {
            .end => return error.Unread,
            .number => return .{ .number = std.fmt.parseFloat(f64, token.text) catch return error.Unread },
            .string => return .{ .string = try parser.unescaped(token.text) },
            .template => return parser.template(),
            .word => {
                if (token.is("true")) return .{ .boolean = true };
                if (token.is("false")) return .{ .boolean = false };
                if (token.is("null")) return .null;
                if (token.is("undefined")) return .undefined;
                if (reserved.has(token.text)) return error.Unread;
                try parser.names.append(parser.arena, token.text);
                return .{ .name = token.text };
            },
            .symbol => {
                if (token.is("(")) {
                    const value = try parser.expression();
                    try parser.expect(")");
                    return value;
                }
                if (token.is("[")) return .{ .array = try parser.list("]") };
                if (!token.is("{")) return error.Unread;
                var fields: std.ArrayList(Expression.Field) = .empty;
                while (!parser.take("}")) {
                    try fields.append(parser.arena, try parser.field());
                    if (!parser.peek().is("}")) try parser.expect(",");
                }
                return .{ .object = fields.items };
            },
        }
    }

    /// Reads a field of an object that a script writes out.
    fn field(parser: *Parser) Error!Expression.Field {
        if (parser.take("...")) return .{ .spread = try parser.expression() };
        const token = parser.peek();
        const field_key = try parser.key();
        if (parser.take(":")) return .{ .named = .{ .key = field_key, .value = try parser.expression() } };
        if (parser.take("(")) {
            const is_outer_async = parser.is_async;
            parser.is_async = false;
            defer parser.is_async = is_outer_async;
            const parameters = try parser.parameterList();
            try parser.expect("{");
            const method = try parser.make(Function{ .name = null, .parameters = parameters, .body = try parser.statementsUntil("}"), .is_async = false });
            return .{ .named = .{ .key = field_key, .value = .{ .function = method } } };
        }
        // A name alone is a field and what it holds.
        if (token.tag != .word or reserved.has(token.text)) return error.Unread;
        try parser.names.append(parser.arena, token.text);
        return .{ .named = .{ .key = field_key, .value = .{ .name = token.text } } };
    }

    /// Reads a template after its opening quote.
    fn template(parser: *Parser) Error!Expression {
        var parts: std.ArrayList(Expression) = .empty;
        var start = parser.at;
        while (parser.at < parser.source.len) switch (parser.source[parser.at]) {
            '\\' => parser.at += 2,
            '`' => {
                try parts.append(parser.arena, .{ .string = try parser.unescaped(parser.source[start..parser.at]) });
                parser.at += 1;
                return .{ .template = parts.items };
            },
            '$' => {
                if (!std.mem.startsWith(u8, parser.source[parser.at..], "${")) {
                    parser.at += 1;
                    continue;
                }
                try parts.append(parser.arena, .{ .string = try parser.unescaped(parser.source[start..parser.at]) });
                parser.at += 2;
                try parts.append(parser.arena, try parser.expression());
                try parser.expect("}");
                start = parser.at;
            },
            else => parser.at += 1,
        };
        return error.Unread;
    }

    /// `text` with its escapes read (ECMAScript §12.9.4).
    fn unescaped(parser: *Parser, text: []const u8) Error![]const u8 {
        if (std.mem.findScalar(u8, text, '\\') == null) return text;
        var out: std.ArrayList(u8) = .empty;
        var i: usize = 0;
        while (i < text.len) : (i += 1) {
            if (text[i] != '\\') {
                try out.append(parser.arena, text[i]);
                continue;
            }
            i += 1;
            if (i == text.len) return error.Unread;
            switch (text[i]) {
                'n' => try out.append(parser.arena, '\n'),
                't' => try out.append(parser.arena, '\t'),
                'r' => try out.append(parser.arena, '\r'),
                '\n' => {},
                '\\', '\'', '"', '`', '$', '/' => |c| try out.append(parser.arena, c),
                'x', 'u' => |kind| {
                    const is_braced = kind == 'u' and i + 1 < text.len and text[i + 1] == '{';
                    const first = i + 1 + @intFromBool(is_braced);
                    const end = if (is_braced)
                        std.mem.findScalarPos(u8, text, first, '}') orelse return error.Unread
                    else
                        first + @as(usize, if (kind == 'x') 2 else 4);
                    if (end > text.len) return error.Unread;
                    const code_point = std.fmt.parseInt(u21, text[first..end], 16) catch return error.Unread;
                    var bytes: [4]u8 = undefined;
                    // Half of a surrogate pair is no code point of its own.
                    const len = std.unicode.utf8Encode(code_point, &bytes) catch return error.Unread;
                    try out.appendSlice(parser.arena, bytes[0..len]);
                    i = if (is_braced) end else end - 1;
                },
                else => return error.Unread,
            }
        }
        return out.items;
    }

    fn newName(parser: *Parser) Error![]const u8 {
        const token = parser.next();
        if (token.tag != .word or reserved.has(token.text)) return error.Unread;
        try parser.declared.append(parser.arena, token.text);
        return token.text;
    }

    /// Takes the next token where it is `text`, a word or a symbol.
    fn take(parser: *Parser, text: []const u8) bool {
        const start = parser.at;
        if (parser.next().is(text)) return true;
        parser.at = start;
        return false;
    }

    fn expect(parser: *Parser, text: []const u8) error{Unread}!void {
        if (!parser.next().is(text)) return error.Unread;
    }

    fn peek(parser: *Parser) Token {
        const start = parser.at;
        defer parser.at = start;
        return parser.next();
    }

    fn next(parser: *Parser) Token {
        const is_after_newline = parser.skipSpace();
        const source = parser.source;
        const start = parser.at;
        parser.token_start = start;
        const end: usize, const tag: Token.Tag = if (start == source.len)
            .{ start, .end }
        else switch (source[start]) {
            'a'...'z', 'A'...'Z', '_', '$' => .{ endOf(source, start, isWordByte), .word },
            '0'...'9' => .{ endOf(source, start, isNumberByte), .number },
            '\'', '"' => |quote| {
                var at = start + 1;
                while (at < source.len and source[at] != quote and source[at] != '\n') at += if (source[at] == '\\') @as(usize, 2) else 1;
                // A string that its line cuts off is no token.
                if (at >= source.len or source[at] != quote) {
                    parser.at = source.len;
                    return .{ .tag = .symbol, .text = source[start..][0..1], .is_after_newline = is_after_newline };
                }
                parser.at = at + 1;
                return .{ .tag = .string, .text = source[start + 1 .. at], .is_after_newline = is_after_newline };
            },
            '`' => .{ start + 1, .template },
            '.' => if (start + 1 < source.len and std.ascii.isDigit(source[start + 1])) .{ endOf(source, start, isNumberByte), .number } else .{ start + symbolLen(source[start..]), .symbol },
            else => .{ start + symbolLen(source[start..]), .symbol },
        };
        parser.at = end;
        return .{ .tag = tag, .text = source[start..end], .is_after_newline = is_after_newline };
    }

    fn symbolLen(text: []const u8) usize {
        return for (long_symbols) |symbol| {
            if (std.mem.startsWith(u8, text, symbol)) break symbol.len;
        } else 1;
    }

    fn endOf(source: []const u8, start: usize, comptime holds: fn (u8) bool) usize {
        return for (source[start..], start..) |c, i| {
            if (!holds(c)) break i;
        } else source.len;
    }

    fn isWordByte(c: u8) bool {
        return std.ascii.isAlphanumeric(c) or c == '_' or c == '$';
    }

    fn isNumberByte(c: u8) bool {
        return std.ascii.isAlphanumeric(c) or c == '.';
    }

    /// Skips white space and comments, those of HTML among them (ECMAScript
    /// §B.1.1), and returns whether a line ended there.
    fn skipSpace(parser: *Parser) bool {
        const source = parser.source;
        var has_newline = false;
        while (parser.at < source.len) {
            const rest = source[parser.at..];
            if (std.ascii.isWhitespace(rest[0])) {
                has_newline = has_newline or rest[0] == '\n' or rest[0] == '\r';
                parser.at += 1;
            } else if (std.mem.startsWith(u8, rest, "/*")) {
                const end = if (std.mem.findPos(u8, source, parser.at + 2, "*/")) |found| found + 2 else source.len;
                has_newline = has_newline or std.mem.findScalar(u8, source[parser.at..end], '\n') != null;
                parser.at = end;
            } else if (std.mem.startsWith(u8, rest, "//") or std.mem.startsWith(u8, rest, "<!--") or (std.mem.startsWith(u8, rest, "-->") and (has_newline or parser.at == 0))) {
                parser.at = std.mem.findScalarPos(u8, source, parser.at, '\n') orelse source.len;
            } else break;
        }
        return has_newline;
    }
};

const testing = std.testing;

fn expectUnread(source: []const u8, line: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const result = try parse(arena.allocator(), source);
    try testing.expectEqualStrings(line, result.unread);
}

test "a statement ends at its line where the next one cannot join it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const result = try parse(arena.allocator(),
        \\let a = b
        \\a.c(1,
        \\  2)
        \\return
        \\-1 // a comment
        \\i
        \\++j
    );
    const statements = result.syntax.statements;
    try testing.expectEqual(6, statements.len);
    try testing.expectEqualStrings("a", statements[0].declare.variables[0].pattern.name);
    try testing.expectEqual(2, statements[1].expression.call.arguments.len);
    try testing.expectEqual(null, statements[2].@"return");
    try testing.expectEqual(1, statements[3].expression.minus.number);
    try testing.expectEqualStrings("i", statements[4].expression.name);
    try testing.expect(statements[5].expression.step.is_prefix);
}

test "a product binds before a sum, and a sum before a comparison" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const result = try parse(arena.allocator(), "x = 1 + 2 * 3 - 4 < 5 && y");
    const both = result.syntax.statements[0].expression.assign.value.binary;
    try testing.expectEqual(.@"and", both.operator);
    const comparison = both.left.binary;
    try testing.expectEqual(.less, comparison.operator);
    const difference = comparison.left.binary;
    try testing.expectEqual(.subtract, difference.operator);
    try testing.expectEqual(.add, difference.left.binary.operator);
    try testing.expectEqual(.multiply, difference.left.binary.right.binary.operator);
}

test "a chain of members, places and calls holds each one before it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const result = try parse(arena.allocator(), "a.b[0].c().d");
    const last = result.syntax.statements[0].expression.member;
    try testing.expectEqualStrings("d", last.name);
    const called = last.object.call.callee.member;
    try testing.expectEqualStrings("c", called.name);
    try testing.expectEqual(0, called.object.index.at.number);
    try testing.expectEqualStrings("b", called.object.index.object.member.name);
    try testing.expectEqualStrings("a", called.object.index.object.member.object.name);
}

test "a template, an escape, an object and a function are read" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const result = try parse(arena.allocator(),
        \\f(`a${b}\u{2014}`, 'it\'s', {behavior: "instant"}, async x => x, function named(a, b) { return a }, .5);
    );
    const arguments = result.syntax.statements[0].expression.call.arguments;
    try testing.expectEqualStrings("a", arguments[0].template[0].string);
    try testing.expectEqualStrings("b", arguments[0].template[1].name);
    try testing.expectEqualStrings("\u{2014}", arguments[0].template[2].string);
    try testing.expectEqualStrings("it's", arguments[1].string);
    try testing.expectEqualStrings("behavior", arguments[2].object[0].named.key.name);
    try testing.expect(arguments[3].function.is_async);
    try testing.expectEqual(2, arguments[4].function.parameters.len);
    try testing.expectEqual(0.5, arguments[5].number);
}

test "a list spreads in a list and in a call, and a loop takes a name of outside" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const result = try parse(arena.allocator(), "f(...a, [b, ...c]); for (d of e) void d; for (d in e) d; for (d = 0; ;) window.g = d");
    const statements = result.syntax.statements;
    const arguments = statements[0].expression.call.arguments;
    try testing.expectEqualStrings("a", arguments[0].spread.name);
    try testing.expectEqualStrings("c", arguments[1].array[1].spread.name);
    try testing.expectEqual(.outside, statements[1].each.holder);
    try testing.expectEqualStrings("d", statements[1].each.body.expression.void.name);
    try testing.expect(statements[2].each.is_names);
    try testing.expectEqualStrings("d", statements[3].@"for".start.?.expression.assign.target.name);
    try testing.expectEqualStrings("g", result.syntax.declared[result.syntax.declared.len - 1]);
}

test "a declaration, a loop and a parameter take a value apart" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const result = try parse(arena.allocator(),
        \\const [a, , b = 1, ...c] = d, {e, f: {g}, 'h': i = 2, [j]: k, ...l} = m;
        \\for (const [n, o] of p) n;
        \\function q({r, s = t}, [u], v = 3, ...w) {}
        \\({x}) => x;
    );
    const statements = result.syntax.statements;
    const items = statements[0].declare.variables[0].pattern.items;
    try testing.expectEqual(4, items.len);
    try testing.expectEqual(null, items[1]);
    try testing.expectEqual(1, items[2].?.default.?.number);
    try testing.expect(items[3].?.is_rest);
    const fields = statements[0].declare.variables[1].pattern.fields;
    try testing.expectEqualStrings("e", fields[0].part.pattern.name);
    try testing.expectEqualStrings("g", fields[1].part.pattern.fields[0].key.name);
    try testing.expectEqual(2, fields[2].part.default.?.number);
    try testing.expectEqualStrings("j", fields[3].key.computed.name);
    try testing.expect(fields[4].part.is_rest);
    try testing.expectEqualStrings("o", statements[1].each.pattern.items[1].?.pattern.name);
    const parameters = statements[2].function.parameters;
    try testing.expectEqualStrings("t", parameters[0].pattern.fields[1].part.default.?.name);
    try testing.expectEqualStrings("u", parameters[1].pattern.items[0].?.pattern.name);
    try testing.expectEqual(3, parameters[2].default.?.number);
    try testing.expect(parameters[3].is_rest);
    try testing.expectEqualStrings("x", statements[3].expression.function.parameters[0].pattern.fields[0].key.name);
    // Every name that a pattern gives a value to is declared, and a name of a
    // default is read.
    for ([_][]const u8{ "a", "b", "c", "e", "g", "i", "k", "l", "n", "o", "q", "r", "s", "u", "v", "w", "x" }, result.syntax.declared) |name, declared| try testing.expectEqualStrings(name, declared);
    for ([_][]const u8{ "d", "j", "m", "p", "n", "t", "x" }, result.syntax.names) |name, read| try testing.expectEqualStrings(name, read);
}

test "an object holds names alone, functions, computed fields and those of another" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const result = try parse(arena.allocator(), "f({a, b() { return 1 }, [c + 'd']: 2, ...e, 3: g})");
    const fields = result.syntax.statements[0].expression.call.arguments[0].object;
    try testing.expectEqualStrings("a", fields[0].named.value.name);
    try testing.expectEqual(1, fields[1].named.value.function.body.len);
    try testing.expectEqual(.add, fields[2].named.key.computed.binary.operator);
    try testing.expectEqualStrings("e", fields[3].spread.name);
    try testing.expectEqualStrings("3", fields[4].named.key.name);
}

test "a try holds its statements, what it catches and what it does last" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const result = try parse(arena.allocator(), "try { a() } catch ({ b }) { throw b } finally { c in d; typeof new E }");
    const attempt = result.syntax.statements[0].@"try";
    try testing.expectEqual(1, attempt.statements.len);
    try testing.expectEqualStrings("b", attempt.caught.?.fields[0].key.name);
    try testing.expectEqualStrings("b", attempt.handler.?[0].throw.name);
    try testing.expectEqual(.in, attempt.last.?[0].expression.binary.operator);
    try testing.expectEqualStrings("E", attempt.last.?[1].expression.type_of.new.callee.name);
}

test "a form that is not known leaves the script unread and names its line" {
    try expectUnread("a();\n  class B {}\nc();", "class B {}");
    try expectUnread("try { a() }", "try { a() }");
    try expectUnread("throw\na", "a");
    try expectUnread("a = /x/;", "a = /x/;");
    try expectUnread("a?.b", "a?.b");
    try expectUnread("a, b", "a, b");
    try expectUnread("a b", "a b");
    try expectUnread("let {a}", "let {a}");
    try expectUnread("let {'a'} = b", "let {'a'} = b");
    try expectUnread("[a, b] = c", "[a, b] = c");
    try expectUnread("for ([a, b] of c) d", "for ([a, b] of c) d");
    try expectUnread("(...a, b) => c", "(...a, b) => c");
    try expectUnread("a = {get b() { return 1 }}", "a = {get b() { return 1 }}");
    try expectUnread("x = 'a\nb'", "x = 'a");
    try expectUnread("a instanceof b", "a instanceof b");
    try expectUnread("this.a = 1", "this.a = 1");
    try expectUnread("a ** 2", "a ** 2");
    try expectUnread("function a() { await b }", "function a() { await b }");
    try expectUnread("{ a()", "{ a()");
}
