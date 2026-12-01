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
//! `display: grid`, is kept in the sheet and listed in `Compiled.unmapped`,
//! so a test can see what a sheet asks for that zui does not draw. Later
//! declarations win over earlier ones, as they do in the cascade for rules
//! of one specificity.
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
//! custom property that another rule declares depends on where the element
//! sits, so its `var()` waits for the cascade. A `var()` whose value is the
//! guaranteed-invalid value makes its property invalid at computed-value
//! time, which CSS treats as `unset`: the class then leaves the property's
//! fields to what lies under it, having no initial values of its own.
//!
//! The merge over the partial follows `style.merge`, and the comptime
//! entry point follows how `std.fmt.comptimePrint` turns a value known in
//! the compiler into a constant.

const std = @import("std");
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const text = @import("../text.zig");
const properties = @import("properties.zig");
const colors = @import("color.zig");
const css_values = @import("values.zig");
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
    /// The side table of math functions that wait for context, each listed
    /// with the reason `context` too, simplified as far as the compiler
    /// could. Their nodes are in `calc_nodes`.
    calcs: []const Calc = &.{},
    calc_nodes: []const css_values.Node = &.{},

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
};

/// Parses `source` and compiles its classes, in the compiler. Text that is
/// not valid CSS is a compile error that names the line and the column.
pub fn sheet(comptime source: [:0]const u8) Compiled {
    comptime {
        const parsed = Sheet.parseComptime(source);
        @setEvalBranchQuota(200_000 + 100_000 * parsed.declarations.len);
        var builder: Builder = .{ .sheet = &parsed };
        builder.collectCustom();
        var top = parsed.topLevel();
        while (top.next()) |index| builder.rule(index);
        builder.finish();
        const classes = builder.classes[0..builder.len].*;
        const unmapped = builder.unmapped[0..builder.unmapped_len].*;
        const calcs = builder.calcs[0..builder.calcs_len].*;
        const calc_nodes = builder.calc_nodes[0..builder.table.len].*;
        return .{ .sheet = parsed, .classes = &classes, .unmapped = &unmapped, .calcs = &calcs, .calc_nodes = &calc_nodes };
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
    /// The declarations of the classes' rules in the sheet's order, which
    /// `finish` applies once every rule is read.
    entries: [max_entries]Entry = undefined,
    entries_len: usize = 0,
    /// Every custom property the sheet declares, and whose it is.
    customs: [max_customs]Custom = undefined,
    customs_len: usize = 0,
    /// The side table of math functions that wait for context.
    calc_nodes: [max_calc_nodes]css_values.Node = undefined,
    table: css_values.Table = .{ .nodes = &.{} },
    calcs: [max_calcs]Compiled.Calc = undefined,
    calcs_len: usize = 0,
    /// Where `var()` writes a value it substitutes.
    substituted: [max_tokens]Token = undefined,

    const max_classes = 512;
    const max_unmapped = 1024;
    const max_entries = 4096;
    const max_customs = 4096;
    const max_calc_nodes = 4096;
    const max_calcs = 1024;
    const max_tokens = 4096;

    const Entry = struct { class: u16, state: ?State, declaration: u32 };

    const Custom = struct { owner: Owner, declaration: u32 };

    /// Whose a custom property is: the root's, a class's in a state, or
    /// another rule's, which depends on where an element sits.
    const Owner = union(enum) {
        root,
        other,
        class: struct { index: u16, state: ?State },
    };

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
        const state = b.classSelectorParts(parts) orelse return null;
        return .{ .class = b.find(parts[0].class), .state = state };
    }

    /// The state of a selector that is a class alone, null inside, or a
    /// class and a state, or null when it is neither.
    fn classSelectorParts(b: *Builder, parts: []const selector.Part) ??State {
        _ = b;
        if (parts.len == 0 or parts.len > 2 or parts[0] != .class) return null;
        if (parts.len == 1) return @as(?State, null);
        if (parts[1] != .pseudo_class) return null;
        return stateOf(parts[1].pseudo_class.kind) orelse return null;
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

    /// Records the declarations of a class's rule: its custom properties
    /// for `var()`, and the rest for `finish` to apply.
    fn declarations(b: *Builder, class: usize, state: ?State, range: Sheet.Range) void {
        for (range.start..range.end) |i| {
            if (b.sheet.declarations[i].property == .custom) {
                b.addCustom(.{ .class = .{ .index = @intCast(class), .state = state } }, @intCast(i));
                continue;
            }
            if (b.entries_len == max_entries) @compileError("a sheet's classes hold at most 4096 declarations");
            b.entries[b.entries_len] = .{ .class = @intCast(class), .state = state, .declaration = @intCast(i) };
            b.entries_len += 1;
        }
    }

    fn addCustom(b: *Builder, owner: Owner, declaration_index: u32) void {
        if (b.customs_len == max_customs) @compileError("a sheet declares at most 4096 custom properties");
        b.customs[b.customs_len] = .{ .owner = owner, .declaration = declaration_index };
        b.customs_len += 1;
    }

    fn addCalc(b: *Builder, declaration_index: u32, calc: css_values.Calc) void {
        if (b.calcs_len == max_calcs) @compileError("a sheet keeps at most 1024 math functions that wait for context");
        b.calcs[b.calcs_len] = .{ .declaration = declaration_index, .value = calc };
        b.calcs_len += 1;
    }

    /// Records the custom properties of the rules that make no class: those
    /// of a rule at the top whose selectors name `:root` alone, and those of
    /// every other rule, which a class cannot know.
    fn collectCustom(b: *Builder) void {
        b.table = .{ .nodes = &b.calc_nodes };
        var top = b.sheet.topLevel();
        var next_top = top.next();
        for (b.sheet.rules, 0..) |r, i| {
            const index: u32 = @intCast(i);
            const at_top = next_top == index;
            if (at_top) next_top = top.next();
            if (r.kind != .style and r.kind != .nested_declarations) continue;
            var owner: Owner = .other;
            if (at_top and r.kind == .style) {
                if (b.selectorsMatch(r, .class)) continue;
                if (b.selectorsMatch(r, .root)) owner = .root;
            } else if (b.isStateRuleOfClass(index)) continue;
            for (r.declarations.start..r.declarations.end) |d| {
                if (b.sheet.declarations[d].property == .custom) b.addCustom(owner, @intCast(d));
            }
        }
    }

    /// Whether every selector of a rule's list makes a class, or whether
    /// one of them is `:root` alone.
    fn selectorsMatch(b: *Builder, r: Sheet.Rule, which: enum { class, root }) bool {
        var parts = r.selectors.start;
        while (parts < r.selectors.end) {
            const complex = b.sheet.selectors[parts].complex;
            defer parts = complex.end;
            const body = b.sheet.selectors[parts + 1 .. complex.end];
            switch (which) {
                .class => if (b.classSelectorParts(body) == null) return false,
                .root => if (body.len == 1 and body[0] == .pseudo_class and body[0].pseudo_class.kind == .root) return true,
            }
        }
        return which == .class;
    }

    /// Whether the rule at `index` is a state's rule, as `&:hover`, right
    /// inside a rule at the top that makes a class.
    fn isStateRuleOfClass(b: *Builder, index: u32) bool {
        const r = b.sheet.rules[index];
        if (r.kind != .style) return false;
        var top = b.sheet.topLevel();
        while (top.next()) |parent| {
            if (parent >= index) return false;
            if (b.sheet.rules[parent].end <= index) continue;
            const p = b.sheet.rules[parent];
            if (p.kind != .style or !b.makesClass(p)) return false;
            var inside = b.sheet.children(parent);
            while (inside.next()) |child| {
                if (child != index) continue;
                var parts = r.selectors.start;
                while (parts < r.selectors.end) {
                    const complex = b.sheet.selectors[parts].complex;
                    defer parts = complex.end;
                    const body = b.sheet.selectors[parts + 1 .. complex.end];
                    if (body.len == 2 and body[0] == .nesting and body[1] == .pseudo_class and stateOf(body[1].pseudo_class.kind) != null) return true;
                }
                return false;
            }
            return false;
        }
        return false;
    }

    fn makesClass(b: *Builder, r: Sheet.Rule) bool {
        var parts = r.selectors.start;
        while (parts < r.selectors.end) {
            const complex = b.sheet.selectors[parts].complex;
            defer parts = complex.end;
            if (b.classSelectorParts(b.sheet.selectors[parts + 1 .. complex.end]) != null) return true;
        }
        return false;
    }

    /// Substitutes each `var()` in a value of the class: with the custom
    /// properties of the sheet's `:root`, those other rules declare, which
    /// make the value wait, and the class's own, of its state last, so that
    /// the later of a name wins.
    fn substitute(b: *Builder, class: usize, state: ?State, range: Sheet.Range) css_values.Substitution.Result {
        var list: [max_customs]css_values.Custom = undefined;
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
                list[len] = .{ .name = b.sheet.tokenText(d.name), .value = if (elsewhere) null else b.sheet.tokens[d.value.start..d.value.end] };
                len += 1;
            }
        }
        var memo: [max_customs]css_values.Substitution.Memo = @splat(.{});
        var substitution: css_values.Substitution = .{ .source = b.sheet.source, .properties = list[0..len], .memo = memo[0..len], .buffer = &b.substituted };
        return substitution.substitute(b.sheet.tokens[range.start..range.end]);
    }

    /// What a declaration that is invalid at computed-value time does. CSS
    /// makes it `unset`, and a class leaves the fields it maps to what lies
    /// under the class.
    fn unset(b: *Builder, class: usize, state: ?State, mapping: *const properties.Mapping) void {
        const eql = std.mem.eql;
        const target = &b.classes[class].class;
        if (state) |s| {
            const field = @tagName(s);
            if (!@hasField(style.Box, field)) return;
            if (@field(target.box, field)) |set| {
                var look = set;
                if (eql(u8, mapping.fields[0], "background")) look.background = null else look.border_color = null;
                @field(target.box, field) = look;
            }
            return;
        }
        if (eql(u8, mapping.property, "flex-grow")) {
            b.grow[class] = null;
            return;
        }
        for (mapping.fields) |name| switch (mapping.target) {
            .box => inline for (@typeInfo(style.Box).@"struct".field_names) |field| {
                if (eql(u8, name, field)) @field(target.box, field) = null;
            },
            .inherited => inline for (@typeInfo(style.Inherited).@"struct".field_names) |field| {
                if (eql(u8, name, field)) @field(target.text, field) = null;
            },
        };
        if (eql(u8, mapping.property, "width")) b.sizes_set[class][0] = false;
        if (eql(u8, mapping.property, "height")) b.sizes_set[class][1] = false;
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
        b.prepare(&values, class, mapping.property, index);
        const target = &b.classes[class].class;
        if (state) |s| {
            if (!mapping.in_look) return b.skip(index, .look);
            if (!@hasField(style.Box, @tagName(s))) return b.skip(index, .state);
        }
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
        if (state) |s| {
            const field = @tagName(s);
            const color = values.color() orelse return b.skip(index, values.reason());
            if (!values.isEnd()) return b.skip(index, .value);
            var look: style.Look = @field(target.box, field) orelse .{};
            if (std.mem.eql(u8, mapping.fields[0], "background")) look.background = color else look.border_color = color;
            @field(target.box, field) = look;
            return;
        }
        if (!b.apply(class, mapping.property, &values) or !values.isEnd()) b.skip(index, values.reason());
    }

    /// Gives a value's reader what the class knows: its own font size and
    /// line height for `em` and `lh`, and its color for `currentcolor`, as
    /// far as the property's value may take them (§font-relative-lengths,
    /// css-color-4 §resolving-other-colors).
    fn prepare(b: *Builder, values: *Values, class: usize, property: []const u8, index: u32) void {
        const eql = std.mem.eql;
        const own = b.classes[class].class.text;
        values.builder = b;
        values.declaration = index;
        if (!eql(u8, property, "font-size")) if (own.size) |size| {
            const line_height: ?f64 = if (own.line_height) |lh| (if (lh > 0) lh else null) else null;
            values.font = .{ .size = size, .line_height = if (eql(u8, property, "line-height")) null else line_height };
        };
        if (!eql(u8, property, "color")) values.current = own.color;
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

    /// Gives `flex-grow` to each class that asked for it: a share of the
    /// free space along its parent's direction is zui's `grow`, and across
    /// it `grow` fills the parent as CSS's default `align-items: stretch`
    /// does. A width or a height the class sets itself wins.
    fn finish(b: *Builder) void {
        // A class's font size first, then its line height, then its color,
        // then the rest, each in the sheet's order, as the cascade computes
        // values, so that `em`, `lh` and `currentcolor` see its own.
        for ([_]?[]const u8{ "font-size", "line-height", "color", null }) |phase| {
            for (b.entries[0..b.entries_len]) |entry| {
                const name = b.sheet.declarations[entry.declaration].property.text() orelse "";
                const in_phase = if (phase) |p| std.mem.eql(u8, name, p) else for ([_][]const u8{ "font-size", "line-height", "color" }) |early| {
                    if (std.mem.eql(u8, name, early)) break false;
                } else true;
                if (in_phase) b.declaration(entry.class, entry.state, entry.declaration);
            }
        }
        for (b.classes[0..b.len], b.grow[0..b.len], b.sizes_set[0..b.len]) |*named, grow, set| {
            const weight = grow orelse continue;
            if (!set[0]) named.class.box.width = .{ .grow = weight };
            if (!set[1]) named.class.box.height = .{ .grow = weight };
        }
        std.mem.sort(Unmapped, b.unmapped[0..b.unmapped_len], {}, unmappedBefore);
    }

    fn unmappedBefore(_: void, a: Unmapped, c: Unmapped) bool {
        return a.declaration < c.declaration;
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
    /// The tokens it reads: the sheet's, or a value whose `var()` were
    /// substituted, whose tokens still point into the sheet's source.
    tokens: ?[]const Token = null,
    /// Set when a value read needed context that the class does not have.
    context: bool = false,
    /// What the class knows that a value may need: its font size and line
    /// height, and its color.
    font: ?css_values.Font = null,
    current: ?Color = null,
    /// The builder whose side table keeps a math function that waits, and
    /// the declaration the value is of.
    builder: ?*Builder = null,
    declaration: u32 = 0,

    fn all(v: *const Values) []const Token {
        return v.tokens orelse v.sheet.tokens;
    }

    fn peek(v: *Values) ?Token {
        const tokens = v.all();
        while (v.index < v.end and tokens[v.index].tag == .whitespace) v.index += 1;
        return if (v.index < v.end) tokens[v.index] else null;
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
        const builder = v.builder;
        var spare: css_values.Table = .{ .nodes = &.{} };
        const table = if (builder) |b| &b.table else &spare;
        const before = table.len;
        const value = css_values.parse(&reader, accepts, table) orelse return null;
        if (table.len > table.nodes.len) @compileError("a sheet keeps at most 4096 nodes of math functions that wait for context");
        if (value == .numeric and value.numeric.unit == .percent and basis == null) {
            v.index = @intCast(reader.index);
            return value.numeric;
        }
        const resolved = value.resolve(table.nodes[0..table.len], .{ .font = v.font, .percent_basis = basis }, accepts) orelse {
            v.context = true;
            if (value == .calc) if (builder) |b| b.addCalc(v.declaration, value.calc);
            return null;
        };
        // A math function the class resolved needs no place in the side table.
        table.len = before;
        v.index = @intCast(reader.index);
        return resolved;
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

    /// A length that is not negative, in pixels: in any unit, a bare 0, or
    /// a math function. `token` is the one just read.
    fn lengthOf(v: *Values, token: Token) ?f32 {
        _ = token;
        const numeric = v.numericOf(css_values.Accepts.length.nonNegative(), null) orelse return null;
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

test "em, lh and currentcolor see the class's own font size, line height and color" {
    const app = comptime sheet(
        \\.a { padding: 1em 0.5em; border: 0.1em solid currentcolor; color: red; font-size: 20px; line-height: 150%; gap: 1lh }
        \\.b { padding: 1em; background: currentColor; color: currentcolor; font-size: 2em; width: 50vw }
    );
    const a = app.class("a");
    try expectSome(geometry.Edges, .symmetric(10, 20), a.box.padding);
    try expectSome(style.Border, .{ .widths = .all(2), .color = .rgb(0xff0000) }, a.box.border);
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
    try expectSome(Color, .rgb(0x800080), if (a.box.border) |border| border.color else null);
    try expectSome(Color, .rgb(0x7d2329), if (a.box.hover) |look| look.background else null);
    try expectSome(Color, .rgb(0xffffff), if (a.box.focus) |look| look.border_color else null);
    // A system color depends on the color scheme.
    try expectReasons(app, &.{.context});
}

test "var() reads the class's custom properties, then :root's" {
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
    try expectSome(Color, .rgb(0xff0000), if (card.box.hover) |look| look.background else null);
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
    );
    const a = app.class("a");
    try std.testing.expectEqual(null, a.box.padding);
    try std.testing.expectEqual(null, a.box.gap);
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
