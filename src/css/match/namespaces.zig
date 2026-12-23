//! The namespaces that the selectors of a sheet name (css-namespaces-3). An
//! element declares the namespace it is in among its classes, as it declares
//! a custom state, with `declared` beside it. One that declares none, as
//! every element of a program, is in the default namespace of each sheet.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Sheet = @import("../Sheet.zig");
const Token = @import("../tokenizer.zig").Token;
const selector = @import("../selector.zig");
const Index = @import("Index.zig");
const Tape = @import("../../Tape.zig");

/// The class of every element that declares the namespace it is in.
pub const declared: Tape.Class = @fromBackingInt(std.hash.Wyhash.hash(6, "") | 1);

/// The class of an element in the namespace `name`, or in none when `name`
/// is empty.
pub fn classOf(name: []const u8) Tape.Class {
    return @fromBackingInt(std.hash.Wyhash.hash(7, name) | 1);
}

/// The name under which an element declares its attribute `local` of the
/// namespace `name`.
pub fn attributeName(name: []const u8, local: []const u8) Tape.Attribute.Name {
    var hasher: std.hash.Wyhash = .init(8);
    hasher.update(name);
    hasher.update(&.{0});
    hasher.update(local);
    return @fromBackingInt(hasher.final() | 1);
}

/// The name under which an element declares its attribute `local` of any
/// namespace once more, for `[*|local]`.
pub fn anyAttributeName(local: []const u8) Tape.Attribute.Name {
    return @fromBackingInt(std.hash.Wyhash.hash(9, local) | 1);
}

/// What a selector's part asks beside what it names, for `Index.Prepared`
/// of the kind `namespaced`.
pub const Test = struct {
    /// The part, an index into the sheet's `selectors`.
    part: u32,
    /// The namespace the element is in, or `none` for any.
    class: Tape.Class = .none,
    /// Whether an element that declares no namespace is in that one.
    is_default: bool = true,
    /// For `[*|name]`, the name of an attribute in a namespace that will do
    /// in place of the one in none, or else `none`.
    attribute: Tape.Attribute.Name = .none,

    pub fn order(part: u32, item: Test) std.math.Order {
        return std.math.order(part, item.part);
    }
};

/// The prefixes that one sheet's `@namespace` rules declare: those of the
/// text a window took, or of a sheet inside it that `@-zui-sheet` holds.
const Scope = struct {
    /// Its tokens.
    tokens: Sheet.Range,
    default: ?[]const u8 = null,
    prefixes: std.array_hash_map.String([]const u8) = .empty,
};

/// Finds the namespaces that the parts of `sheet` name, for those of the
/// style rules and of the lists in `scopes`, marks each part that asks for
/// one in `prepared`, and returns what they ask, by part. `complexes` and
/// `compounds` are those of the index. The caller owns the list.
pub fn resolve(
    gpa: Allocator,
    sheet: *const Sheet,
    lists: []const Sheet.Range,
    prepared: []Index.Prepared,
    complexes: []const Index.Complex,
    compounds: []const Index.Compound,
) Allocator.Error![]Test {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var resolver: Resolver = .{ .gpa = gpa, .arena = arena.allocator(), .sheet = sheet, .prepared = prepared, .complexes = complexes, .compounds = compounds };
    errdefer resolver.tests.deinit(gpa);
    try resolver.findScopes();
    for (sheet.rules) |rule| {
        if (rule.kind == .style) try resolver.visitList(rule.selectors, resolver.scopeAt(rule.prelude.start), false);
    }
    for (lists) |list| try resolver.visitList(list, &resolver.scopes.items[0], false);
    std.mem.sort(Test, resolver.tests.items, {}, lessThan);
    return resolver.tests.toOwnedSlice(gpa);
}

fn lessThan(_: void, a: Test, b: Test) bool {
    return a.part < b.part;
}

const Resolver = struct {
    gpa: Allocator,
    arena: Allocator,
    sheet: *const Sheet,
    prepared: []Index.Prepared,
    complexes: []const Index.Complex,
    compounds: []const Index.Compound,
    /// The whole text first, and each sheet inside it where it starts.
    scopes: std.ArrayList(Scope) = .empty,
    tests: std.ArrayList(Test) = .empty,

    fn findScopes(r: *Resolver) Allocator.Error!void {
        const sheet = r.sheet;
        try r.scopes.append(r.arena, .{ .tokens = .{ .start = 0, .end = @intCast(sheet.tokens.len) } });
        for (sheet.rules) |rule| {
            if (rule.kind == .at and rule.at == .sheet) try r.scopes.append(r.arena, .{ .tokens = rule.block.? });
        }
        for (sheet.rules) |rule| {
            if (rule.kind != .at or rule.at != .namespace) continue;
            const scope = r.scopeAt(rule.name);
            const prefix, const name = try r.declarationOf(rule.prelude);
            if (prefix) |named| try scope.prefixes.put(r.arena, named, name) else scope.default = name;
        }
    }

    /// The innermost sheet around the token `token`.
    fn scopeAt(r: *const Resolver, token: u32) *Scope {
        var i = r.scopes.items.len;
        while (i > 1) {
            i -= 1;
            const scope = &r.scopes.items[i];
            if (token >= scope.tokens.start and token < scope.tokens.end) return scope;
        }
        return &r.scopes.items[0];
    }

    /// The prefix, or null for the default, and the name that the prelude
    /// `prelude` of a `@namespace` rule declares, decoded.
    fn declarationOf(r: *Resolver, prelude: Sheet.Range) Allocator.Error!struct { ?[]const u8, []const u8 } {
        const source = r.sheet.source;
        var prefix: ?[]const u8 = null;
        var name: std.ArrayList(u8) = .empty;
        for (r.sheet.tokens[prelude.start..prelude.end]) |token| {
            const raw = token.loc.slice(source);
            switch (token.tag) {
                .ident => {
                    var decoded: std.ArrayList(u8) = .empty;
                    try Index.decodeValue(r.arena, &decoded, raw);
                    prefix = decoded.items;
                },
                .string => try Index.decodeValue(r.arena, &name, raw),
                // `url(x)`, its bytes between the parentheses.
                .url => try Index.decodeValue(r.arena, &name, std.mem.trim(u8, raw[4 .. raw.len - 1], Index.whitespace)),
                else => {},
            }
        }
        return .{ prefix, name.items };
    }

    /// Visits the compounds of each complex selector of the list in
    /// `range`, which is an argument when `is_argument` says.
    fn visitList(r: *Resolver, range: Sheet.Range, scope: *const Scope, is_argument: bool) Allocator.Error!void {
        const parts = r.sheet.selectors;
        var at = range.start;
        while (at < range.end) : (at = parts[at].complex.end) {
            const held = r.complexes[at].compounds;
            for (held.start..held.end) |c| {
                try r.visitCompound(r.compounds[c], scope, is_argument and c + 1 == held.end);
            }
        }
    }

    /// Finds what `compound` asks of an element's namespace: what the prefix
    /// of its type selector names, or the default without one. The default
    /// leaves the subject of an argument alone where `is_exempt` says so and
    /// it has no type selector (selectors-4 §type-nmsp).
    fn visitCompound(r: *Resolver, compound: Index.Compound, scope: *const Scope, is_exempt: bool) Allocator.Error!void {
        const parts = r.sheet.selectors;
        var typed: ?u32 = null;
        var first: ?u32 = null;
        var has_nesting = false;
        var i = compound.start;
        while (i < compound.end) : (i = r.prepared[i].next) {
            switch (parts[i]) {
                .type => typed = i,
                .attribute => |attribute| try r.visitAttribute(i, attribute, scope),
                inline .pseudo_class, .pseudo_element => |pseudo| try r.visitList(.{ .start = i + 1, .end = pseudo.end }, scope, true),
                .nesting => has_nesting = true,
                else => {},
            }
            if (first == null and r.prepared[i].kind != .never and parts[i] != .nesting) first = i;
        }
        const asked: Test = asked: {
            if (typed) |at| switch (parts[at].type.namespace) {
                .any => return,
                .default => {},
                .none => break :asked .{ .part = at, .class = classOf(""), .is_default = scope.default == null },
                .prefix => |loc| {
                    var prefix: std.ArrayList(u8) = .empty;
                    try Index.decodeValue(r.arena, &prefix, loc.slice(r.sheet.source));
                    const name = scope.prefixes.get(prefix.items) orelse {
                        r.prepared[at].kind = .never;
                        return;
                    };
                    const is_default = if (scope.default) |default| std.mem.eql(u8, default, name) else false;
                    break :asked .{ .part = at, .class = classOf(name), .is_default = is_default };
                },
            };
            const default = scope.default orelse return;
            if (typed == null and (is_exempt or has_nesting)) return;
            break :asked .{ .part = typed orelse first orelse return, .class = classOf(default) };
        };
        try r.ask(asked);
    }

    /// Gives an attribute of a prefix the name its namespace gives it, and
    /// one of `*|` both names it may have.
    fn visitAttribute(r: *Resolver, i: u32, attribute: selector.Attribute, scope: *const Scope) Allocator.Error!void {
        if (r.prepared[i].kind == .never) return;
        var local: std.ArrayList(u8) = .empty;
        try Index.decodeValue(r.arena, &local, attribute.name.slice(r.sheet.source));
        switch (attribute.namespace) {
            .default, .none => {},
            .any => try r.ask(.{ .part = i, .attribute = anyAttributeName(local.items) }),
            .prefix => |loc| {
                var prefix: std.ArrayList(u8) = .empty;
                try Index.decodeValue(r.arena, &prefix, loc.slice(r.sheet.source));
                const name = scope.prefixes.get(prefix.items) orelse {
                    r.prepared[i].kind = .never;
                    return;
                };
                if (name.len != 0) r.prepared[i].atom = @backingInt(attributeName(name, local.items));
            },
        }
    }

    /// Marks the part of `asked`, with what it already asks.
    fn ask(r: *Resolver, asked: Test) Allocator.Error!void {
        const prepared = &r.prepared[asked.part];
        if (prepared.kind == .namespaced) {
            for (r.tests.items) |*item| if (item.part == asked.part) {
                item.class = asked.class;
                item.is_default = asked.is_default;
            };
            return;
        }
        prepared.inner = prepared.kind;
        prepared.kind = .namespaced;
        try r.tests.append(r.gpa, asked);
    }
};

/// The namespace that the byte `at` of the text of `sheet` knows as
/// `prefix`, decoded, or null where no rule declares it. A byte past the
/// text reads the rules of the window's own sheet.
pub fn find(arena: Allocator, sheet: *const Sheet, at: usize, prefix: []const u8) Allocator.Error!?[]const u8 {
    if (prefix.len == 0) return "";
    var resolver: Resolver = .{ .gpa = arena, .arena = arena, .sheet = sheet, .prepared = &.{}, .complexes = &.{}, .compounds = &.{} };
    try resolver.findScopes();
    const token = std.sort.lowerBound(Token, sheet.tokens, at, orderToken);
    return resolver.scopeAt(@intCast(token)).prefixes.get(prefix);
}

fn orderToken(at: usize, token: Token) std.math.Order {
    return std.math.order(at, token.loc.start);
}

/// Writes the `@namespace` rules of the sheet around the token `token` of
/// `sheet`, which a selector read apart from it needs before it.
pub fn write(sheet: *const Sheet, token: u32, w: *std.Io.Writer) std.Io.Writer.Error!void {
    const around = sheetAt(sheet, token);
    for (sheet.rules) |rule| {
        if (rule.kind != .at or rule.at != .namespace) continue;
        if (std.meta.eql(sheetAt(sheet, rule.name), around)) try w.print("@namespace {s};", .{sheet.rangeText(rule.prelude)});
    }
}

/// The tokens of the innermost `@-zui-sheet` around the token `token`, or
/// null for the text of the window alone.
fn sheetAt(sheet: *const Sheet, token: u32) ?Sheet.Range {
    var around: ?Sheet.Range = null;
    for (sheet.rules) |rule| {
        if (rule.kind != .at or rule.at != .sheet) continue;
        const block = rule.block.?;
        if (token >= block.start and token < block.end) around = block;
    }
    return around;
}
