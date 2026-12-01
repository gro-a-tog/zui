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
//! `display: grid` or `width: max-content`, is kept in the sheet and listed
//! in `Compiled.unmapped`, so a test can see what a sheet asks for that zui
//! does not draw. Later declarations win over earlier ones, as they do in
//! the cascade for rules of one specificity.
//!
//! Values are read by `values.zig` and `color.zig`: every unit, the math
//! functions and every color. A value that needs no context folds to a
//! constant, such as `calc(1in - 2px)` or `oklch(60% 0.15 250)`. A value
//! that needs what only the cascade knows waits, listed with the reason
//! `context`: `rem` and the viewport units, `currentcolor` and `em` when the
//! class sets no `color` or `font-size` of its own, and a percentage where
//! zui's field has no room for one. A math function among them keeps its
//! simplified tree in `Compiled.calcs`. A class computes its font size,
//! line height and color before its other properties, as the cascade
//! computes values, so that `em` and `currentcolor` see its own.
//!
//! A class's `var()` takes the custom properties its own rules declare,
//! then those of the sheet's `:root` rules, as if the element sat right
//! under the root: a sheet compiles alone, so nothing else can set one. A
//! custom property that another rule declares, another class's included,
//! depends on where the element sits, so its `var()` waits for the cascade.
//! A `var()` whose value is the guaranteed-invalid value makes its property
//! invalid at computed-value time, which CSS treats as `unset`: the class
//! then leaves the property's fields to what lies under it, having no
//! initial values of its own.
//!
//! `compile` does at run time what `sheet` does in the compiler, for a
//! sheet that `Sheet.parse` read, so that a tool can count what real
//! sheets ask for. Both size their room by a first walk over the sheet, as
//! `Sheet.parse` and `Sheet.parseComptime` count before they write. The walk
//! can only guess the room of the math functions that wait, so a sheet
//! whose side table outgrows the guess compiles again with the room it
//! counted.
//!
//! The merge over the partial follows `style.merge`, and the comptime
//! entry point follows how `std.fmt.comptimePrint` turns a value known in
//! the compiler into a constant.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const text = @import("../text.zig");
const colors = @import("color.zig");
const properties = @import("properties.zig");
const selector = @import("selector.zig");
const Sheet = @import("Sheet.zig");
const tokenizer = @import("tokenizer.zig");
const css_values = @import("values.zig");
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
        /// zui maps the property, but not this value of it, such as
        /// `max-content` or a second shadow.
        value,
        /// A state's look cannot set the property or this value of it,
        /// since a look runs no layout and keeps what it does not set: a
        /// padding, an opacity, a shadow or a border of another size than
        /// the class's own, or an image taken away.
        look,
        /// zui reads the value, but it needs what only the cascade knows,
        /// such as the root's font size for `rem`, the window for `vw`, or
        /// a custom property another rule sets.
        context,
    };
};

pub const Compiled = struct {
    sheet: Sheet,
    classes: []const Named,
    unmapped: []const Unmapped,
    /// The name of every class, end to end, which `classes` slices.
    names: []const u8,
    /// The side table of math functions that wait for context, each listed
    /// with the reason `context` too, simplified as far as the compiler
    /// could. Their nodes are in `calc_nodes`.
    calcs: []const Calc,
    calc_nodes: []const css_values.Node,

    pub const Named = struct {
        name: []const u8,
        class: Class,
    };

    /// A math function of a class's declaration.
    pub const Calc = struct {
        /// Its declaration's index in `Sheet.declarations`.
        declaration: u32,
        value: css_values.Calc,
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
        gpa.free(compiled.calcs);
        gpa.free(compiled.calc_nodes);
        compiled.* = undefined;
    }
};

/// Parses `source` and compiles its classes, in the compiler. Text that is
/// not valid CSS is a compile error that names the line and the column.
pub fn sheet(comptime source: [:0]const u8) Compiled {
    comptime {
        const parsed = Sheet.parseComptime(source);
        @setEvalBranchQuota(200_000 + 100_000 * parsed.declarations.len);
        const bounds: Bounds = .of(&parsed);
        var calc_room = bounds.calc_nodes;
        while (true) {
            var entries: [bounds.classes]Entry = undefined;
            var names: [bounds.name_bytes]u8 = undefined;
            var unmapped: [bounds.unmapped]Unmapped = undefined;
            var pending: [bounds.unmapped]Pending = undefined;
            var customs: [bounds.customs]Custom = undefined;
            var seen: [bounds.customs]css_values.Custom = undefined;
            var memo: [bounds.customs]css_values.Substitution.Memo = undefined;
            var substituted: [max_substituted]Token = undefined;
            var calcs: [bounds.unmapped]Compiled.Calc = undefined;
            var calc_nodes: [calc_room]css_values.Node = undefined;
            var builder: Builder = .{
                .sheet = &parsed,
                .entries = &entries,
                .names = &names,
                .unmapped = &unmapped,
                .pending = &pending,
                .customs = &customs,
                .seen = &seen,
                .memo = &memo,
                .substituted = &substituted,
                .calcs = &calcs,
                .calc_nodes = &calc_nodes,
            };
            builder.run();
            if (builder.calc_nodes_len > calc_room) {
                calc_room = builder.calc_nodes_len;
                continue;
            }
            const final_names = names[0..builder.names_len].*;
            var classes: [builder.len]Compiled.Named = undefined;
            for (&classes, entries[0..builder.len]) |*named, entry| {
                named.* = .{ .name = final_names[entry.name_start..][0..entry.name_len], .class = entry.class };
            }
            const final_classes = classes;
            const final_unmapped = unmapped[0..builder.unmapped_len].*;
            const final_calcs = calcs[0..builder.calcs_len].*;
            const final_nodes = calc_nodes[0..builder.calc_nodes_len].*;
            return .{
                .sheet = parsed,
                .classes = &final_classes,
                .unmapped = &final_unmapped,
                .names = &final_names,
                .calcs = &final_calcs,
                .calc_nodes = &final_nodes,
            };
        }
    }
}

/// Compiles the classes of `parsed`, a sheet that `Sheet.parse` read at
/// run time, into what `sheet` makes of the same text in the compiler, so
/// that a tool or a test can read what a sheet asks for that zui does not
/// draw. The result holds slices of `parsed`, which must outlive it, and
/// `Compiled.deinit` frees it.
pub fn compile(gpa: Allocator, parsed: *const Sheet) Allocator.Error!Compiled {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const bounds: Bounds = .of(parsed);
    var builder: Builder = try .init(arena, parsed, bounds, bounds.calc_nodes);
    builder.run();
    if (builder.calc_nodes_len > builder.calc_nodes.len) {
        builder = try .init(arena, parsed, bounds, builder.calc_nodes_len);
        builder.run();
    }

    const final_names = try gpa.dupe(u8, builder.names[0..builder.names_len]);
    errdefer gpa.free(final_names);
    const final_unmapped = try gpa.dupe(Unmapped, builder.unmapped[0..builder.unmapped_len]);
    errdefer gpa.free(final_unmapped);
    const final_calcs = try gpa.dupe(Compiled.Calc, builder.calcs[0..builder.calcs_len]);
    errdefer gpa.free(final_calcs);
    const final_nodes = try gpa.dupe(css_values.Node, builder.calc_nodes[0..builder.calc_nodes_len]);
    errdefer gpa.free(final_nodes);
    const classes = try gpa.alloc(Compiled.Named, builder.len);
    for (classes, builder.entries[0..builder.len]) |*named, entry| {
        named.* = .{ .name = final_names[entry.name_start..][0..entry.name_len], .class = entry.class };
    }
    return .{
        .sheet = parsed.*,
        .classes = classes,
        .unmapped = final_unmapped,
        .names = final_names,
        .calcs = final_calcs,
        .calc_nodes = final_nodes,
    };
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

/// Whether one of the selectors of the style rule `r` is `:root` alone.
fn namesRoot(parsed: *const Sheet, r: Sheet.Rule) bool {
    var parts = r.selectors.start;
    while (parts < r.selectors.end) {
        const complex = parsed.selectors[parts].complex;
        const body = parsed.selectors[parts + 1 .. complex.end];
        if (body.len == 1 and body[0] == .pseudo_class and body[0].pseudo_class.kind == .root) return true;
        parts = complex.end;
    }
    return false;
}

/// The most room compiling a sheet's classes takes: a class for each run
/// of declarations, with room for its name as long as four bytes for each
/// byte the sheet spells it with, and an unmapped declaration for each
/// declaration of a run. `walk` counts them, as the parser counts what a
/// sheet holds before `Sheet.parse` allocates.
const Bounds = struct {
    sheet: *const Sheet,
    classes: usize = 0,
    name_bytes: usize = 0,
    unmapped: usize = 0,
    /// Every custom property the sheet declares, and those of the runs
    /// once more, which a class records as its own.
    customs: usize = 0,
    /// A guess at the nodes of the math functions that wait for context:
    /// `calc_nodes_guess` for each declaration of a run that holds a
    /// function.
    calc_nodes: usize = 0,

    const calc_nodes_guess = 16;

    fn of(parsed: *const Sheet) Bounds {
        var bounds: Bounds = .{ .sheet = parsed };
        for (parsed.declarations) |d| {
            if (d.property == .custom) bounds.customs += 1;
        }
        walk(parsed, &bounds);
        return bounds;
    }

    fn visit(bounds: *Bounds, name: Token.Loc, _: ?State, declarations: Sheet.Range) void {
        bounds.classes += 1;
        bounds.name_bytes += 4 * (name.end - name.start);
        bounds.unmapped += declarations.len();
        for (bounds.sheet.declarations[declarations.start..declarations.end]) |d| {
            if (d.property == .custom) bounds.customs += 1;
            for (bounds.sheet.tokens[d.value.start..d.value.end]) |token| {
                if (token.tag != .function) continue;
                bounds.calc_nodes += calc_nodes_guess;
                break;
            }
        }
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

/// A declaration of a class's rule, which `Builder.finish` applies once
/// every rule is read.
const Pending = struct { class: u32, state: ?State, declaration: u32 };

/// A custom property the sheet declares, and whose it is.
const Custom = struct { owner: Owner, declaration: u32 };

/// Whose a custom property is: the root's, a class's in a state, or
/// another rule's, which depends on where an element sits.
const Owner = union(enum) {
    root,
    other,
    class: struct { index: u32, state: ?State },
};

/// The tokens a value may hold once its `var()` are substituted. A longer
/// one is invalid, as css-values-5 §long-substitution allows.
const max_substituted = 4096;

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
    /// The declarations of the classes' rules, in the order `walk` visits
    /// them.
    pending: []Pending,
    pending_len: usize = 0,
    customs: []Custom,
    customs_len: usize = 0,
    /// Where `substitute` lists the custom properties one class sees, and
    /// what their substitution finds.
    seen: []css_values.Custom,
    memo: []css_values.Substitution.Memo,
    /// Where `var()` writes a value it substitutes.
    substituted: []Token,
    /// The side table of math functions that wait for context. It writes
    /// nodes while it has room and counts them always, as
    /// `css_values.Table` does, so that a sheet that needs more compiles
    /// again with the room it counted.
    calcs: []Compiled.Calc,
    calcs_len: usize = 0,
    calc_nodes: []css_values.Node,
    calc_nodes_len: usize = 0,

    /// A builder whose room `bounds` sized, with room for `calc_room` nodes
    /// in the side table, allocated from `arena`, which frees it.
    fn init(arena: Allocator, parsed: *const Sheet, bounds: Bounds, calc_room: usize) Allocator.Error!Builder {
        return .{
            .sheet = parsed,
            .entries = try arena.alloc(Entry, bounds.classes),
            .names = try arena.alloc(u8, bounds.name_bytes),
            .unmapped = try arena.alloc(Unmapped, bounds.unmapped),
            .pending = try arena.alloc(Pending, bounds.unmapped),
            .customs = try arena.alloc(Custom, bounds.customs),
            .seen = try arena.alloc(css_values.Custom, bounds.customs),
            .memo = try arena.alloc(css_values.Substitution.Memo, bounds.customs),
            .substituted = try arena.alloc(Token, max_substituted),
            .calcs = try arena.alloc(Compiled.Calc, bounds.unmapped),
            .calc_nodes = try arena.alloc(css_values.Node, calc_room),
        };
    }

    fn run(b: *Builder) void {
        walk(b.sheet, b);
        b.collectCustom();
        b.finish();
    }

    /// Records the declarations of a class's rule: its custom properties
    /// for `var()`, and the rest for `finish` to apply.
    fn visit(b: *Builder, name: Token.Loc, state: ?State, declarations: Sheet.Range) void {
        const class: u32 = @intCast(b.find(name));
        for (declarations.start..declarations.end) |i| {
            const index: u32 = @intCast(i);
            if (b.sheet.declarations[i].property == .custom) {
                b.addCustom(.{ .class = .{ .index = class, .state = state } }, index);
                continue;
            }
            b.pending[b.pending_len] = .{ .class = class, .state = state, .declaration = index };
            b.pending_len += 1;
        }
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

    fn addCustom(b: *Builder, owner: Owner, index: u32) void {
        b.customs[b.customs_len] = .{ .owner = owner, .declaration = index };
        b.customs_len += 1;
    }

    /// Keeps a math function of the declaration at `index` that waits for
    /// context, whose tree is `nodes`, in the side table.
    fn keepCalc(b: *Builder, index: u32, calc: css_values.Calc, nodes: []const css_values.Node) void {
        const start = b.calc_nodes_len;
        if (start + nodes.len <= b.calc_nodes.len) @memcpy(b.calc_nodes[start..][0..nodes.len], nodes);
        b.calc_nodes_len += nodes.len;
        var kept = calc;
        kept.start = @intCast(start);
        b.calcs[b.calcs_len] = .{ .declaration = index, .value = kept };
        b.calcs_len += 1;
    }

    /// Records the custom properties of the rules that `walk` gave no
    /// class: those of a rule at the top whose selectors include `:root`
    /// alone as the root's, and the others as another rule's, which a
    /// class cannot know. The walk has recorded a class's own already.
    fn collectCustom(b: *Builder) void {
        const own = b.customs_len;
        var top = b.sheet.topLevel();
        var next_top = top.next();
        for (b.sheet.rules, 0..) |r, i| {
            const index: u32 = @intCast(i);
            const at_top = next_top == index;
            if (at_top) next_top = top.next();
            if (r.kind != .style and r.kind != .nested_declarations) continue;
            const first = for (r.declarations.start..r.declarations.end) |d| {
                if (b.sheet.declarations[d].property == .custom) break d;
            } else continue;
            // The walk gives a class all of a rule's declarations or none.
            const visited = for (b.customs[0..own]) |custom| {
                if (custom.declaration == first) break true;
            } else false;
            if (visited) continue;
            const owner: Owner = if (at_top and r.kind == .style and namesRoot(b.sheet, r)) .root else .other;
            for (first..r.declarations.end) |d| {
                if (b.sheet.declarations[d].property == .custom) b.addCustom(owner, @intCast(d));
            }
        }
    }

    /// Substitutes each `var()` in a value of the class: with the custom
    /// properties of the sheet's `:root`, those other rules declare, which
    /// make the value wait, and the class's own, of its state last, so that
    /// the later of a name wins.
    fn substitute(b: *Builder, class: usize, state: ?State, range: Sheet.Range) css_values.Substitution.Result {
        var len: usize = 0;
        for (0..4) |pass| {
            for (b.customs[0..b.customs_len]) |custom| {
                const included = switch (custom.owner) {
                    .root => pass == 0,
                    .other => pass == 1,
                    .class => |own| if (own.index != class) pass == 1 else if (own.state == null) pass == 2 else own.state == state and pass == 3,
                };
                if (!included) continue;
                const d = b.sheet.declarations[custom.declaration];
                const elsewhere = custom.owner == .other or (custom.owner == .class and custom.owner.class.index != class);
                b.seen[len] = .{ .name = b.sheet.tokenText(d.name), .value = if (elsewhere) null else b.sheet.tokens[d.value.start..d.value.end] };
                len += 1;
            }
        }
        @memset(b.memo[0..len], .{});
        var substitution: css_values.Substitution = .{ .source = b.sheet.source, .properties = b.seen[0..len], .memo = b.memo[0..len], .buffer = b.substituted };
        return substitution.substitute(b.sheet.tokens[range.start..range.end]);
    }

    /// What a declaration that is invalid at computed-value time does. CSS
    /// makes it `unset`, and a class leaves the fields it maps to what lies
    /// under the class.
    fn unset(b: *Builder, class: usize, state: ?State, mapping: *const properties.Mapping) void {
        const eql = std.mem.eql;
        const entry = &b.entries[class];
        const box = &entry.class.box;
        if (state) |s| {
            const look = lookOf(box, s);
            for (mapping.fields) |field| {
                if (eql(u8, field, "background")) look.background = null;
                if (eql(u8, field, "gradient")) look.gradient = null;
                if (eql(u8, field, "border")) look.border_color = null;
                if (eql(u8, field, "shadow")) look.shadow_color = null;
                if (eql(u8, field, "color")) look.color = null;
            }
            return;
        }
        if (eql(u8, mapping.property, "flex-grow")) {
            entry.grow = null;
            return;
        }
        // A border's longhand leaves the other half of the border alone.
        if (eql(u8, mapping.property, "border-width")) {
            box.border.widths = null;
            return;
        }
        if (eql(u8, mapping.property, "border-color")) {
            box.border.color = null;
            return;
        }
        for (mapping.fields) |name| switch (mapping.target) {
            .box => inline for (@typeInfo(style.Box).@"struct".field_names) |field| {
                if (eql(u8, name, field)) {
                    const slot = &@field(box, field);
                    if (comptime @typeInfo(@TypeOf(slot.*)) == .optional) {
                        slot.* = null;
                    } else {
                        slot.* = .{};
                    }
                }
            },
            .inherited => inline for (@typeInfo(style.Inherited).@"struct".field_names) |field| {
                if (eql(u8, name, field)) @field(entry.class.text, field) = null;
            },
        };
        if (eql(u8, mapping.property, "width")) entry.sizes_set[0] = false;
        if (eql(u8, mapping.property, "height")) entry.sizes_set[1] = false;
    }

    fn skip(b: *Builder, index: u32, reason: Unmapped.Reason) void {
        b.unmapped[b.unmapped_len] = .{ .declaration = index, .reason = reason };
        b.unmapped_len += 1;
    }

    fn declaration(b: *Builder, class: usize, state: ?State, index: u32) void {
        const d = b.sheet.declarations[index];
        const mapping = properties.mapping(d.property) orelse return b.skip(index, .property);
        if (state != null and !mapping.in_look) return b.skip(index, .look);
        var values: Values = .{ .sheet = b.sheet, .index = d.value.start, .end = d.value.end, .builder = b, .declaration = index };
        b.prepare(&values, class, state, mapping.property);
        if (css_values.hasVar(b.sheet.tokens[d.value.start..d.value.end], b.sheet.source)) {
            switch (b.substitute(class, state, d.value)) {
                .tokens => |tokens| {
                    values.tokens = tokens;
                    values.index = 0;
                    values.end = @intCast(tokens.len);
                },
                .invalid => return b.unset(class, state, mapping),
                .context => return b.skip(index, .context),
            }
        }
        const box = &b.entries[class].class.box;
        if (state) |s| {
            if (applyLook(box, lookOf(box, s), mapping.property, &values)) |reason| b.skip(index, reason);
            return;
        }
        if (!b.apply(class, mapping.property, &values) or !values.isEnd()) b.skip(index, values.reason());
    }

    /// Gives a value's reader what the class knows: its own font size and
    /// line height for `em` and `lh`, and its color for `currentcolor`, as
    /// far as the property's value may take them (§font-relative-lengths,
    /// css-color-4 §resolving-other-colors), and whether the property
    /// takes a percentage that zui's field has no room for.
    fn prepare(b: *Builder, values: *Values, class: usize, state: ?State, property: []const u8) void {
        const eql = std.mem.eql;
        const entry = &b.entries[class];
        const own = entry.class.text;
        if (!eql(u8, property, "font-size")) if (own.size) |size| {
            const line_height: ?f64 = if (own.line_height) |lh| (if (lh > 0) lh else null) else null;
            values.font = .{ .size = size, .line_height = if (eql(u8, property, "line-height")) null else line_height };
        };
        if (!eql(u8, property, "color")) {
            values.current = own.color;
            // A state's text color is its `currentcolor`.
            if (state) |s| {
                if (lookOf(&entry.class.box, s).color) |set| values.current = set orelse values.current;
            }
        }
        // A percentage of these is of a size that only layout knows.
        for ([_][]const u8{ "padding", "gap", "border-radius", "font-size" }) |name| {
            if (eql(u8, property, name)) values.percentages = true;
        }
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
            const color = values.color() orelse return values.reason();
            if (!values.isEnd()) return .value;
            if (eql(u8, property, "background-color")) {
                look.background = color;
            } else if (eql(u8, property, "border-color")) {
                look.border_color = color;
            } else look.color = color;
        } else if (eql(u8, property, "background") or eql(u8, property, "background-image")) {
            switch (values.background() orelse return values.reason()) {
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
            const shadow = switch (values.shadow() orelse return values.reason()) {
                .one => |one| one,
                .none => return .look,
            };
            const own = (box.shadow orelse return .look) orelse return .look;
            if (!std.meta.eql(own.offset, shadow.offset) or own.blur != shadow.blur or own.spread != shadow.spread) return .look;
            look.shadow_color = shadow.color;
        } else if (eql(u8, property, "border")) {
            const parts = values.border() orelse return values.reason();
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
            // `currentcolor` in `color` is the inherited color.
            inherited.color = if (values.isKeyword("currentcolor")) null else values.color() orelse return false;
        } else if (eql(u8, property, "font-size")) {
            inherited.size = values.length() orelse return false;
        } else if (eql(u8, property, "font-weight")) {
            inherited.weight = values.keyword(text.Font.Weight, &.{
                .{ "normal", .regular }, .{ "400", .regular }, .{ "500", .medium },
                .{ "600", .semibold },   .{ "bold", .bold },   .{ "700", .bold },
            }) orelse return false;
        } else if (eql(u8, property, "line-height")) {
            inherited.line_height = if (values.isKeyword("normal")) 0 else values.lineHeight() orelse return false;
        } else unreachable;
        return true;
    }

    /// Applies the declarations of the classes, then gives `flex-grow` to
    /// each class that asked for it: a share of the free space along its
    /// parent's direction is zui's `grow`, and across it `grow` fills the
    /// parent as CSS's default `align-items: stretch` does. A width or a
    /// height the class sets itself wins.
    fn finish(b: *Builder) void {
        // A class's font size first, then its line height, then its color,
        // then the rest, each in the sheet's order, as the cascade computes
        // values, so that `em`, `lh` and `currentcolor` see its own.
        for ([_]?[]const u8{ "font-size", "line-height", "color", null }) |phase| {
            for (b.pending[0..b.pending_len]) |p| {
                const name = b.sheet.declarations[p.declaration].property.text() orelse "";
                const in_phase = if (phase) |early| std.mem.eql(u8, name, early) else for ([_][]const u8{ "font-size", "line-height", "color" }) |early| {
                    if (std.mem.eql(u8, name, early)) break false;
                } else true;
                if (in_phase) b.declaration(p.class, p.state, p.declaration);
            }
        }
        for (b.entries[0..b.len]) |*entry| {
            const weight = entry.grow orelse continue;
            if (!entry.sizes_set[0]) entry.class.box.width = .{ .grow = weight };
            if (!entry.sizes_set[1]) entry.class.box.height = .{ .grow = weight };
        }
        std.mem.sort(Unmapped, b.unmapped[0..b.unmapped_len], {}, unmappedBefore);
    }

    fn unmappedBefore(_: void, a: Unmapped, c: Unmapped) bool {
        return a.declaration < c.declaration;
    }
};

/// The look of `box` for `state`.
fn lookOf(box: *style.Partial(style.Box), state: State) *style.Partial(style.Look) {
    return switch (state) {
        inline else => |tag| &@field(box, @tagName(tag)),
    };
}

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
    /// The builder whose side table keeps a math function that waits, and
    /// the declaration the value is of.
    builder: *Builder,
    declaration: u32,
    /// The tokens it reads: the sheet's, or a value whose `var()` were
    /// substituted, whose tokens still point into the sheet's source.
    tokens: ?[]const Token = null,
    /// Set when a value read needed context that the class does not have.
    context: bool = false,
    /// What the class knows that a value may need: its font size and line
    /// height, and its color.
    font: ?css_values.Font = null,
    current: ?Color = null,
    /// Whether the property takes percentages, which wait for layout where
    /// zui's field holds only pixels.
    percentages: bool = false,

    fn all(v: *const Values) []const Token {
        return v.tokens orelse v.sheet.tokens;
    }

    fn peek(v: *Values) ?Token {
        const tokens = v.all();
        while (v.index < v.end and tokens[v.index].tag == .whitespace) v.index += 1;
        return if (v.index < v.end) tokens[v.index] else null;
    }

    fn next(v: *Values) ?Token {
        const token = v.peek() orelse return null;
        v.index += 1;
        return token;
    }

    fn isEnd(v: *Values) bool {
        return v.peek() == null;
    }

    /// Why a value that did not read is unmapped.
    fn reason(v: *const Values) Unmapped.Reason {
        return if (v.context) .context else .value;
    }

    /// A reader of `values.zig` from the token at `index`.
    fn readerAt(v: *const Values, index: u32) css_values.Reader {
        return .{ .tokens = v.all()[0..v.end], .source = v.sheet.source, .index = index };
    }

    /// The numeric value that `accepts` takes from the token just read,
    /// resolved with what the class knows: in its canonical unit, or a
    /// percentage. Null when it is not one, or when it waits for context,
    /// which sets `context` and keeps a math function in the side table.
    /// A percentage resolves against `basis` when there is one.
    fn numericOf(v: *Values, accepts: css_values.Accepts, basis: ?f64) ?css_values.Numeric {
        var reader = v.readerAt(v.index - 1);
        var nodes: [css_values.max_nodes]css_values.Node = undefined;
        var table: css_values.Table = .{ .nodes = &nodes };
        const value = css_values.parse(&reader, accepts, &table) orelse return null;
        if (value == .numeric and value.numeric.unit == .percent and basis == null) {
            v.index = @intCast(reader.index);
            return value.numeric;
        }
        const resolved = value.resolve(nodes[0..table.len], .{ .font = v.font, .percent_basis = basis }, accepts) orelse {
            v.context = true;
            if (value == .calc) v.builder.keepCalc(v.declaration, value.calc, value.calc.nodes(&nodes));
            return null;
        };
        v.index = @intCast(reader.index);
        return resolved;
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

    /// A length that is not negative, in pixels: in any unit, a bare 0, or
    /// a math function. `token` is the one just read. A percentage, where
    /// the property takes one, waits for layout.
    fn lengthOf(v: *Values, token: Token) ?f32 {
        _ = token;
        const accepts: css_values.Accepts = if (v.percentages) .length_percentage else .length;
        const numeric = v.numericOf(accepts.nonNegative(), null) orelse return null;
        if (numeric.unit == .percent) {
            v.context = true;
            return null;
        }
        return @floatCast(numeric.value);
    }

    /// A length of either sign, in pixels, as `lengthOf` reads one.
    fn signedLengthOf(v: *Values, token: Token) ?f32 {
        _ = token;
        const numeric = v.numericOf(.length, null) orelse return null;
        return @floatCast(numeric.value);
    }

    fn length(v: *Values) ?f32 {
        const token = v.next() orelse return null;
        return v.lengthOf(token);
    }

    fn number(v: *Values) ?f32 {
        _ = v.next() orelse return null;
        const numeric = v.numericOf(css_values.Accepts.number.nonNegative(), null) orelse return null;
        return @floatCast(numeric.value);
    }

    /// A `line-height` that is a length or a percentage of the class's own
    /// font size, in pixels.
    fn lineHeight(v: *Values) ?f32 {
        _ = v.next() orelse return null;
        const basis: ?f64 = if (v.font) |font| font.size else null;
        const numeric = v.numericOf(css_values.Accepts.length_percentage.nonNegative(), basis) orelse return null;
        if (numeric.unit == .percent) {
            v.context = true;
            return null;
        }
        return @floatCast(numeric.value);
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
        _ = v.next() orelse return null;
        const numeric = v.numericOf(css_values.Accepts.length_percentage.nonNegative(), null) orelse return null;
        if (numeric.unit == .percent) return .{ .percent = @floatCast(numeric.value / 100) };
        return .{ .fixed = @floatCast(numeric.value) };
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

    /// Any color css-color-4 writes, and `color-mix()`, from `token`, the
    /// one just read, converted to sRGB. `currentcolor` takes the class's
    /// own color; a system color, or `currentcolor` when the class sets no
    /// color, waits for context.
    fn colorOf(v: *Values, token: Token) ?Color {
        _ = token;
        var reader = v.readerAt(v.index - 1);
        const current: ?colors.Absolute = if (v.current) |c| .fromColor(c) else null;
        switch (colors.parse(&reader, .{ .current = current }) orelse return null) {
            .absolute => |parsed| {
                v.index = @intCast(reader.index);
                return parsed.toColor();
            },
            .current, .context => {
                v.context = true;
                return null;
            },
        }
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

    /// An angle in degrees, in any unit of §angles, as a math function, or
    /// as a bare 0, which css-images-3 lets a gradient write. Reads nothing
    /// when the next token is none of these.
    fn angle(v: *Values) ?f32 {
        const token = v.peek() orelse return null;
        if (token.tag == .number and tokenizer.numberValue(v.textOf(token)) == 0) {
            v.index += 1;
            return 0;
        }
        const start = v.index;
        v.index += 1;
        const numeric = v.numericOf(.angle, null) orelse {
            v.index = start;
            return null;
        };
        return @floatCast(numeric.value);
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
    /// or after the color, and nothing after it. `inset` and a second
    /// shadow after a comma read as null. A shadow with no color takes
    /// `currentcolor` (css-backgrounds-3 §box-shadow), which is the class's
    /// own color, and waits for context when the class sets none.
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
        const shadow_color = found_color orelse (v.current orelse {
            v.context = true;
            return null;
        });
        return .{ .one = .{
            .offset = .{ .x = measures[0], .y = measures[1] },
            .blur = blur,
            .spread = if (count > 3) measures[3] else 0,
            .color = shadow_color,
        } };
    }

    /// A number or a percentage, or a math function of one, clamped to 0
    /// to 1 as CSS clamps an opacity.
    fn fraction(v: *Values) ?f32 {
        _ = v.next() orelse return null;
        const numeric = v.numericOf(.number_percentage, null) orelse return null;
        const value = if (numeric.unit == .percent) numeric.value / 100 else numeric.value;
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
        \\.a { display: grid; padding: 1em; width: max-content; gap: 4px; }
        \\.a:hover { padding: 2px }
        \\.list > .item { color: red }
        \\@media (width > 600px) { .a { gap: 8px } }
    );
    try std.testing.expectEqual(4, app.unmapped.len);
    // `1em` waits for the font size, which the class does not set.
    const reasons = [_]Unmapped.Reason{ .property, .context, .value, .look };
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
        \\:root { --gap: 3px }
        \\.card { padding: 8px; border: 1px solid red; display: grid; &:hover { background: #222 } }
        \\.card:focus { border-color: blue; padding: 2px }
        \\.sm\:p-4 { padding: 16px }
        \\.grow { flex-grow: 1 }
        \\.list > .item { color: red }
        \\.fluid { gap: var(--gap); width: calc(100% - 2em); color: oklch(70% 0.1 200); height: 2rem }
    ;
    const at_compile_time = comptime sheet(source);
    var parsed = try Sheet.parse(std.testing.allocator, source, null);
    defer parsed.deinit(std.testing.allocator);
    var at_run_time = try compile(std.testing.allocator, &parsed);
    defer at_run_time.deinit(std.testing.allocator);
    try std.testing.expectEqual(4, at_run_time.classes.len);
    try std.testing.expectEqual(at_compile_time.classes.len, at_run_time.classes.len);
    for (at_compile_time.classes, at_run_time.classes) |expected, actual| {
        try std.testing.expectEqualStrings(expected.name, actual.name);
        try std.testing.expectEqualDeep(expected.class, actual.class);
    }
    try std.testing.expectEqualStrings("sm:p-4", at_run_time.classes[1].name);
    try std.testing.expectEqualSlices(Unmapped, at_compile_time.unmapped, at_run_time.unmapped);
    try std.testing.expectEqual(4, at_run_time.unmapped.len);
    try std.testing.expectEqualDeep(at_compile_time.calcs, at_run_time.calcs);
    try std.testing.expectEqualDeep(at_compile_time.calc_nodes, at_run_time.calc_nodes);
    try std.testing.expectEqual(1, at_run_time.calcs.len);
}

test "a side table that outgrows its first guess compiles again with the room it counted" {
    // A sum of 17 units, no two of which add before the cascade, keeps
    // 18 nodes, more than the first walk guesses for one declaration.
    const source =
        \\.a { padding: calc(1rem + 1em + 1vw + 1vh + 1vmin + 1vmax + 1ex + 1ch + 1cap + 1ic + 1lh + 1rlh + 1rex + 1rch + 1rcap + 1ric + 1px) }
    ;
    const at_compile_time = comptime sheet(source);
    var parsed = try Sheet.parse(std.testing.allocator, source, null);
    defer parsed.deinit(std.testing.allocator);
    var at_run_time = try compile(std.testing.allocator, &parsed);
    defer at_run_time.deinit(std.testing.allocator);
    try std.testing.expectEqual(1, at_run_time.calcs.len);
    try std.testing.expectEqual(18, at_run_time.calc_nodes.len);
    try std.testing.expectEqualDeep(at_compile_time.calc_nodes, at_run_time.calc_nodes);
    const padding: css_values.Value = .{ .calc = at_run_time.calcs[0].value };
    const accepts = css_values.Accepts.length_percentage.nonNegative();
    const at_restyle: css_values.Context = .{
        .font = .fallback(10, 8, 12),
        .root = .fallback(20, 16, 24),
        .viewport = .init(.{ .width = 1000, .height = 500 }),
    };
    // 20 + 10 + 10 + 5 + 5 + 10 + 5 + 5 + 8 + 10 + 12 + 24 + 10 + 10 + 16 + 20 + 1.
    try std.testing.expectEqual(css_values.Numeric.init(181, .px), padding.resolve(at_run_time.calc_nodes, at_restyle, accepts));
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
        \\.inked { color: #654321; box-shadow: 0 1px 2px }
    );
    const raised: style.Shadow = .{ .offset = .{ .y = 4 }, .blur = 12, .spread = -2, .color = .rgba(0x00000040) };
    try std.testing.expectEqual(raised, app.class("raised").box.shadow.?.?);
    const left: style.Shadow = .{ .offset = .{ .x = -3, .y = 2 }, .color = .rgb(0x123456) };
    try std.testing.expectEqual(left, app.class("left").box.shadow.?.?);
    // `none` takes away a shadow that a class under it gives.
    try std.testing.expectEqual(@as(?style.Shadow, null), app.class("flat").box.shadow.?);
    try std.testing.expectEqual(null, (style.Box{}).with(app.class("raised").with(app.class("flat")).box).shadow);
    // A shadow with no color takes the class's own, and waits for the
    // cascade in a class that sets none.
    const inked: style.Shadow = .{ .offset = .{ .y = 1 }, .blur = 2, .color = .rgb(0x654321) };
    try std.testing.expectEqual(inked, app.class("inked").box.shadow.?.?);
    const reasons = [_]Unmapped.Reason{ .value, .value, .context, .value };
    try std.testing.expectEqual(reasons.len, app.unmapped.len);
    for (app.unmapped, reasons) |entry, reason| try std.testing.expectEqual(reason, entry.reason);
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

test {
    _ = colors;
    _ = css_values;
}

/// Expects the reasons `compiled` lists, in order. The compiled sheet is a
/// value here, so that a sheet that compiled otherwise fails the test.
fn expectReasons(compiled: Compiled, expected: []const Unmapped.Reason) !void {
    try std.testing.expectEqual(expected.len, compiled.unmapped.len);
    for (compiled.unmapped, expected) |entry, reason| try std.testing.expectEqual(reason, entry.reason);
}

fn expectSome(comptime T: type, expected: T, actual: ?T) !void {
    try std.testing.expectEqual(@as(?T, expected), actual);
}

test "units and math functions fold to constants" {
    const app = comptime sheet(
        \\.a {
        \\  padding: 0.25in 2.54cm 5mm 3pt;
        \\  gap: calc(2px * 3);
        \\  border-radius: max(2px, 1mm) 0 0 0;
        \\  width: calc(50%);
        \\  height: clamp(10px, 1in, 20px);
        \\  font-size: 12pt;
        \\  flex-grow: calc(1 / 2);
        \\}
    );
    try expectReasons(app, &.{});
    const box = app.class("a").box;
    try expectSome(geometry.Edges, .{ .top = 24, .right = 96, .bottom = 96.0 / 25.4 * 5.0, .left = 4 }, box.padding);
    try expectSome(f32, 6, box.gap);
    try expectSome(geometry.Corners, .{ .top_left = 96.0 / 25.4 }, box.radius);
    try expectSome(style.Sizing, .{ .percent = 0.5 }, box.width);
    try expectSome(style.Sizing, .{ .fixed = 20 }, box.height);
    try expectSome(f32, 16, app.class("a").text.size);
    // A negative math function clamps to the range, where a literal is invalid.
    const clamped = comptime sheet(".b { padding: calc(2px - 5px) } .c { padding: -3px }");
    try expectSome(geometry.Edges, .all(0), clamped.class("b").box.padding);
    try expectReasons(clamped, &.{.value});
}

test "em, lh and currentcolor see the font size, line height and color the class sets" {
    const app = comptime sheet(
        \\.a { padding: 1em 0.5em; border: 0.1em solid currentcolor; color: red; font-size: 20px; line-height: 150%; gap: 1lh }
        \\.b { padding: 1em; background: currentColor; color: currentcolor; font-size: 2em; width: 50vw }
    );
    const a = app.class("a");
    try expectSome(geometry.Edges, .symmetric(10, 20), a.box.padding);
    try std.testing.expectEqual(style.Partial(style.Border){ .widths = .all(2), .color = .rgb(0xff0000) }, a.box.border);
    try expectSome(f32, 30, a.text.line_height);
    try expectSome(f32, 30, a.box.gap);
    // `.b` sets no font size or color of its own, so these wait: `currentcolor`
    // in `color` is the inherited color, which the class leaves alone.
    try std.testing.expectEqual(null, app.class("b").text.color);
    try expectReasons(app, &.{ .context, .context, .context, .context });
}

test "every color of css-color-4 folds, in looks too" {
    const app = comptime sheet(
        \\.a {
        \\  background: oklch(62.8% 0.2577 29.23);
        \\  color: hsl(120 100% 25%);
        \\  border-color: color-mix(in srgb, red, blue);
        \\  &:hover { background: lab(29.2345% 39.3825 20.0664) }
        \\}
        \\.a:focus { border-color: color(display-p3 1 1 1) }
        \\.b { background: Canvas }
    );
    const a = app.class("a");
    try expectSome(Color, .rgb(0xff0000), a.box.background);
    try expectSome(Color, .rgb(0x008000), a.text.color);
    try expectSome(Color, .rgb(0x800080), a.box.border.color);
    try expectSome(?Color, .rgb(0x7d2329), a.box.hover.background);
    try expectSome(?Color, .rgb(0xffffff), a.box.focus.border_color);
    // A system color depends on the color scheme.
    try expectReasons(app, &.{.context});
}

test "var() reads the custom properties of the class, then those of :root" {
    const app = comptime sheet(
        \\:root { --gap: 4px; --accent: #2563eb; --shared: 1px }
        \\.dark .card { --shared: 9px }
        \\.card {
        \\  --pad: calc(var(--gap) * 2);
        \\  padding: var(--pad);
        \\  background: var(--accent);
        \\  gap: var(--missing, 3px);
        \\  border-width: var(--shared);
        \\  &:hover { --accent: red; background: var(--accent) }
        \\}
        \\.card { color: var(--ink) }
        \\.card { --ink: rgb(var(--channels)); --channels: 1 2 3 }
    );
    const card = app.class("card");
    try expectSome(geometry.Edges, .all(8), card.box.padding);
    try expectSome(Color, .rgb(0x2563eb), card.box.background);
    try expectSome(f32, 3, card.box.gap);
    try expectSome(?Color, .rgb(0xff0000), card.box.hover.background);
    // A custom property is the computed value of the class's last one,
    // whichever rule declares it.
    try expectSome(Color, .rgb(0x010203), card.text.color);
    // `.dark .card` may set `--shared` above any card.
    try expectReasons(app, &.{.context});
    try std.testing.expectEqualStrings("border-width", app.sheet.propertyName(app.sheet.declarations[app.unmapped[0].declaration]));
}

test "a cycle or a missing custom property unsets the property" {
    // css-variables-1 §using-variables and css-values-5 §substitution: every
    // custom property in a cycle is guaranteed-invalid, a fallback or not.
    const app = comptime sheet(
        \\.a {
        \\  padding: 2px; padding: var(--one);
        \\  --one: var(--two); --two: var(--three, baz); --three: var(--one);
        \\  gap: 4px; gap: var(--nowhere);
        \\  background: red; background: var(--empty, blue);
        \\  --empty:;
        \\}
        \\.b { border: 2px solid red; border-color: var(--nowhere); &:hover { background: blue; background: var(--nowhere) } }
    );
    const a = app.class("a");
    try std.testing.expectEqual(null, a.box.padding);
    try std.testing.expectEqual(null, a.box.gap);
    // A border's color goes back to what lies under the class and leaves
    // its widths, and a look's background goes back to the element's own.
    const b = app.class("b").box;
    try std.testing.expectEqual(style.Partial(style.Border){ .widths = .all(2) }, b.border);
    try std.testing.expectEqualDeep(style.Partial(style.Look){}, b.hover);
    // An empty custom property is a value: an empty one, which `background` does not take.
    try expectReasons(app, &.{.value});
}

test "a math function that waits keeps its tree in the side table" {
    const app = comptime sheet(".a { width: calc(100% - 2em); height: calc(10vh + 4px) }");
    try expectReasons(app, &.{ .context, .context });
    // The side table at run time, so that a table of another length fails
    // here and not in the compiler.
    var calcs: []const Compiled.Calc = app.calcs;
    _ = &calcs;
    try std.testing.expectEqual(2, calcs.len);
    const accepts = css_values.Accepts.length_percentage.nonNegative();
    const at_layout: css_values.Context = .{ .font = .{ .size = 16 }, .percent_basis = 200 };
    const width: css_values.Value = .{ .calc = calcs[0].value };
    try std.testing.expectEqual(css_values.Numeric.init(168, .px), width.resolve(app.calc_nodes, at_layout, accepts));
    try std.testing.expectEqual(null, width.resolve(app.calc_nodes, .{ .font = .{ .size = 16 } }, accepts));
    const height: css_values.Value = .{ .calc = calcs[1].value };
    try std.testing.expectEqual(css_values.Numeric.init(64, .px), height.resolve(app.calc_nodes, .{ .viewport = .init(.{ .width = 800, .height = 600 }) }, accepts));
}

test "a percentage waits for layout where zui's field holds pixels" {
    // A percentage of `padding`, `gap` and `border-radius` is of the box's
    // size, and of `font-size` of the parent's font size, which the class
    // does not know. `border-width` takes no percentage at all.
    const app = comptime sheet(".p { padding: 5%; gap: 10%; border-radius: 50%; font-size: 120%; border-width: 5%; width: 25% }");
    try expectReasons(app, &.{ .context, .context, .context, .context, .value });
    try expectSome(style.Sizing, .{ .percent = 0.25 }, app.class("p").box.width);
}
