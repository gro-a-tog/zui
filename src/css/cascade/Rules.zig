//! A sheet read at run time, made ready for the cascade: parsed, its style
//! rules filed for matching by `match.Index`, each entry of the index given
//! its cascade rank, and each declaration read once into the values the
//! cascade puts in place. Applying the rules that match an element then
//! sorts nothing and reads no token.
//!
//! **The rank** follows css-cascade-5 §cascade-sort. A declaration's rank
//! is one integer whose bits, from the top, hold its origin and importance,
//! its layer, the specificity of the selector that matched, and its order
//! of appearance, so that the declaration with the larger rank wins. Every
//! rule of the sheet is of the author origin. An element's own fields, the
//! Zig form of a style attribute, rank between the normal and the important
//! declarations of the author origin (§style-attr), and zui's defaults are
//! the user agent origin under all of them (§cascading-origins). Layers
//! sort by their first appearance, a layer's sublayers before the layer's
//! own declarations, which come before the next layer, and declarations in
//! no layer last (§layer-ordering). An important declaration takes the
//! inverse of its layer's place, which reverses the layers as §importance
//! says. The specificity of a nested rule counts its `&`, written or
//! implied, as the largest specificity of the rule around it, as CSS
//! Nesting §nest-selector has it, and an `&` inside the argument of a
//! pseudo-class counts as nothing.
//!
//! **What applies.** Style rules at the top, nested in other style rules,
//! and inside `@layer` blocks apply. A rule inside `@media` or
//! `@container` applies while the condition of each holds, as `gates`
//! keeps them for the cascade to decide (css-conditional-3 §processing).
//! A rule inside `@supports` applies when zui supports what its condition
//! tests, which is decided here, once: a declaration is supported when zui
//! maps its property and reads its value, and a selector when it parses.
//! Rules inside `@scope`, `@starting-style` and every other group rule wait
//! for the lanes that decide them, and are listed in `skipped` with the
//! reason `condition`. A layer first named inside `@media` or `@container`
//! takes its place in the layer order whether or not the condition holds,
//! where css-cascade-5 §layer-ordering leaves it out while the condition
//! is false, so that the ranks stay fixed while the window changes.
//!
//! **Containers.** `container-type`, `container-name` and `container` make
//! an element a query container. zui keeps no field for them, so their
//! declarations go to `container_applications`, which the cascade ranks
//! as it ranks the others.
//!
//! **Values.** Each declaration's value is read by `css.compile`, which
//! reads every value a class of a sheet may hold, from a sheet of one class
//! for each declaration, so that a value reads the same at run time as in
//! the compiler. A `var()` takes the custom properties of the sheet's
//! `:root` rules, as a class's does. A value that `css.compile` leaves
//! unmapped is listed in `skipped` with its reason, and applies nothing.
//! A longhand that a class alone cannot compose, such as `row-gap` with no
//! direction, applies, since the cascade composes it. The sheet of one
//! class for each declaration and what `css.compile` made of it stay while
//! the rules do, since the grid's lists of a value point into them, and so
//! do the templates that restyles compose, which `internTemplate` keeps.
//!
//! Modelled on std/zig/Ast.zig, as `Sheet` and `Index` are: lists that
//! index each other, built once and freed by `deinit`. `init` fills a
//! `Rules` in place, as `init` of std/Io/Kqueue.zig fills its struct,
//! because the index points at the sheet beside it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const classes = @import("../classes.zig");
const Diagnostics = @import("../Diagnostics.zig");
const grid = @import("../../layout/grid.zig");
const Index = @import("../match/Index.zig");
const properties = @import("../properties.zig");
const query = @import("../query.zig");
const selector = @import("../selector.zig");
const Sheet = @import("../Sheet.zig");
const Style = @import("Style.zig");
const Rules = @This();

/// The sheet's text, which the window keeps a copy of.
source: [:0]const u8,
sheet: Sheet,
index: Index,
/// For each entry of `index`, the ranks its declarations take, with their
/// order still to add.
ranks: []const Ranks,
/// For each rule of the sheet, its applications: those of its own
/// declarations and of the `nested_declarations` rules inside it. Empty for
/// every rule that is no style rule.
runs: []const Sheet.Range,
applications: []const Application,
values: []const Style.Value,
/// The declarations that apply nothing, in the sheet's order.
skipped: []const Skipped,
/// For each rule of the sheet, the place of its layer in the layer order:
/// the larger, the later. Declarations in no layer take the largest.
layers: []const u16,
/// The sheet of one class for each declaration, and its classes, which the
/// grid's lists and names in `values` point into.
one_class: ?OneClass = null,
/// The grid templates that restyles composed, each once.
templates: std.ArrayList(*const grid.Template) = .empty,
/// The `@media` and `@container` rules, and the innermost of them around
/// each rule.
gates: query.Gates = .{},
/// What the declarations of `container-type`, `container-name` and
/// `container` in rules that apply say, and for each rule of the sheet,
/// its own, as `runs` holds its applications.
container_applications: []const ContainerApplication = &.{},
container_runs: []const Sheet.Range = &.{},

/// What one declaration of `container-type`, `container-name` or
/// `container` says.
pub const ContainerApplication = struct {
    is_important: bool,
    /// Its declaration's index in the sheet.
    order: u22,
    /// Whether it sets the type, the names, or both, as the shorthand does.
    sets_kind: bool,
    sets_names: bool,
    value: query.Container,
};

/// The sheet that `css.compile` read the values from, its text, and what
/// it compiled.
pub const OneClass = struct {
    source: [:0]const u8,
    sheet: Sheet,
    compiled: classes.Compiled,

    fn deinit(one: *OneClass, gpa: Allocator) void {
        one.compiled.deinit(gpa);
        one.sheet.deinit(gpa);
        gpa.free(one.source);
    }
};

/// Where a declaration enters the cascade. The larger wins.
pub const Rank = bitpack struct(u64) {
    /// Its declaration's index in the sheet.
    order: u22 = 0,
    /// The specificity of the selector that matched, eight bits for each
    /// of its three parts, each held at 255 at most.
    specificity: u24 = 0,
    /// For a normal declaration, its layer's place in the layer order. For
    /// an important one, the inverse of that place.
    layer: u16 = 0,
    band: Band = .agent,

    /// The origin and importance, and the element-attached declarations
    /// between them, as §cascade-sort orders them.
    pub const Band = enum(u2) {
        /// zui's defaults.
        agent,
        /// Normal declarations of the sheet.
        author,
        /// The fields an element sets itself.
        attached,
        /// Important declarations of the sheet.
        important,
    };

    /// The rank of the fields an element sets itself.
    pub const attached: Rank = .{ .band = .attached };

    /// The lowest rank of a normal declaration in the layer at `layer`.
    /// `revert-layer` rolls back to what ranks below it.
    pub fn layerStart(layer: u16) Rank {
        return .{ .band = .author, .layer = layer };
    }

    pub fn isBelow(rank: Rank, other: Rank) bool {
        return @backingInt(rank) < @backingInt(other);
    }

    /// The normal declaration's layer, for a rank of either importance.
    pub fn normalLayer(rank: Rank) u16 {
        return switch (rank.band) {
            .important => std.math.maxInt(u16) - rank.layer,
            else => rank.layer,
        };
    }
};

/// The ranks of the declarations of one entry, by importance.
pub const Ranks = struct {
    normal: Rank,
    important: Rank,

    /// The rank of `application` when this entry matches.
    pub fn of(ranks: Ranks, application: Application) Rank {
        var rank = if (application.is_important) ranks.important else ranks.normal;
        rank.order = application.order;
        return rank;
    }
};

/// What one declaration says of one property.
pub const Application = struct {
    property: Style.Property,
    is_important: bool,
    /// Its declaration's index in the sheet, held below 2^22.
    order: u22,
    /// Its value in `values`.
    value: u32,
};

/// A declaration that applies nothing.
pub const Skipped = struct {
    /// Its index in `Sheet.declarations`.
    declaration: u32,
    reason: Reason,

    pub const Reason = enum {
        /// zui maps no field from the property.
        property,
        /// zui maps the property, but not this value of it.
        value,
        /// The value needs what only an element knows, such as its font
        /// size for `em`, or a custom property that another rule sets.
        context,
        /// The property sets what input reaches, such as `cursor`, which a
        /// restyle leaves as the body declared it.
        input,
        /// A custom property, which only a `var()` of a `:root` rule's
        /// reads.
        custom,
        /// Its rule is inside a group rule whose condition no lane decides
        /// yet, such as `@media`, or inside `@scope`.
        condition,
    };
};

/// Parses `source`, files its rules and reads its declarations into
/// `rules`, which must stay where it is until `deinit`. Keeps a copy of
/// `source`. On `error.ParseCss`, `diagnostics` says why.
pub fn init(rules: *Rules, gpa: Allocator, source: []const u8, diagnostics: ?*Diagnostics) (Allocator.Error || Sheet.Error)!void {
    const copy = try gpa.dupeSentinel(u8, source, 0);
    errdefer gpa.free(copy);
    var sheet = try Sheet.parse(gpa, copy, diagnostics);
    errdefer sheet.deinit(gpa);
    rules.* = .{
        .source = copy,
        .sheet = sheet,
        .index = undefined,
        .ranks = &.{},
        .runs = &.{},
        .applications = &.{},
        .values = &.{},
        .skipped = &.{},
        .layers = &.{},
    };
    rules.index = try .init(gpa, &rules.sheet);
    errdefer rules.index.deinit(gpa);

    var builder: Builder = .{ .gpa = gpa, .sheet = &rules.sheet, .index = &rules.index, .gates = .{ .gpa = gpa } };
    defer builder.deinitScratch();
    errdefer builder.deinitOutput();
    try builder.findContexts();
    try builder.rankEntries();
    try builder.readValues();
    rules.gates = try builder.gates.finish(builder.of_rule);
    builder.of_rule = &.{};
    errdefer rules.gates.deinit(gpa);
    rules.one_class = builder.one_class;
    rules.ranks = builder.ranks;
    rules.layers = builder.layers;
    rules.runs = builder.runs;
    rules.container_runs = builder.container_runs;
    rules.applications = try builder.applications.toOwnedSlice(gpa);
    errdefer gpa.free(rules.applications);
    rules.values = try builder.values.toOwnedSlice(gpa);
    errdefer gpa.free(rules.values);
    rules.container_applications = try builder.containers.toOwnedSlice(gpa);
    errdefer gpa.free(rules.container_applications);
    rules.skipped = try builder.skipped.toOwnedSlice(gpa);
}

pub fn deinit(rules: *Rules, gpa: Allocator) void {
    for (rules.templates.items) |template| gpa.destroy(template);
    rules.templates.deinit(gpa);
    if (rules.one_class) |*one| one.deinit(gpa);
    gpa.free(rules.ranks);
    gpa.free(rules.runs);
    gpa.free(rules.applications);
    gpa.free(rules.values);
    gpa.free(rules.skipped);
    gpa.free(rules.layers);
    gpa.free(rules.container_applications);
    gpa.free(rules.container_runs);
    rules.gates.deinit(gpa);
    rules.index.deinit(gpa);
    rules.sheet.deinit(gpa);
    gpa.free(rules.source);
    rules.* = undefined;
}

/// The template `template`, kept while the rules stand: the one kept
/// before when it is the same, so that a restyle that composes the same
/// template keeps the element's layout, and else a copy. Its lists are
/// those of the sheet or of an element's own template, which outlive it.
pub fn internTemplate(rules: *Rules, gpa: Allocator, template: grid.Template) Allocator.Error!*const grid.Template {
    for (rules.templates.items) |kept| {
        if (std.meta.eql(kept.*, template)) return kept;
    }
    try rules.templates.ensureUnusedCapacity(gpa, 1);
    const made = try gpa.create(grid.Template);
    made.* = template;
    rules.templates.appendAssumeCapacity(made);
    return made;
}

/// The applications of the rule that entry `entry` of the index belongs to.
pub fn applicationsOf(rules: *const Rules, entry: u32) []const Application {
    const run = rules.runs[rules.index.entries[entry].rule];
    return rules.applications[run.start..run.end];
}

/// The container applications of the rule that entry `entry` belongs to.
pub fn containersOf(rules: *const Rules, entry: u32) []const ContainerApplication {
    const run = rules.container_runs[rules.index.entries[entry].rule];
    return rules.container_applications[run.start..run.end];
}

/// The innermost gate around the rule of entry `entry`, or `Gates.none`.
pub fn gateOf(rules: *const Rules, entry: u32) u32 {
    if (rules.gates.of_rule.len == 0) return query.Gates.none;
    return rules.gates.of_rule[rules.index.entries[entry].rule];
}

/// The specificity of a selector as `Rank` holds it.
pub fn packSpecificity(specificity: selector.Specificity) u24 {
    const a: u24 = @min(specificity.a, 255);
    const b: u24 = @min(specificity.b, 255);
    const c: u24 = @min(specificity.c, 255);
    return (a << 16) | (b << 8) | c;
}

/// A layer while the layers are found: its name within its parent and its
/// sublayers, in the order of their first appearance.
const Layer = struct {
    /// Empty for an anonymous layer, which no other block names.
    name: []const u8,
    first_child: u32 = none,
    last_child: u32 = none,
    next_sibling: u32 = none,
    /// Its place in the layer order.
    place: u16 = 0,

    const none = std.math.maxInt(u32);
};

const Builder = struct {
    gpa: Allocator,
    sheet: *const Sheet,
    index: *const Index,
    /// For each rule, whether it applies, and the layer it is in, as an
    /// index into `tree` until `placeLayers` makes it a place.
    is_live: []bool = &.{},
    layers: []u16 = &.{},
    layer_nodes: []u32 = &.{},
    /// The layers, the implicit outermost one first.
    tree: std.ArrayList(Layer) = .empty,
    ranks: []Ranks = &.{},
    /// For each rule, the largest specificity among its selectors, as `&`
    /// in the rules inside it counts it.
    rule_specificity: []selector.Specificity = &.{},
    runs: []Sheet.Range = &.{},
    applications: std.ArrayList(Application) = .empty,
    values: std.ArrayList(Style.Value) = .empty,
    skipped: std.ArrayList(Skipped) = .empty,
    one_class: ?OneClass = null,
    gates: query.Gates.Builder,
    /// For each rule, the innermost gate around it.
    of_rule: []u32 = &.{},
    containers: std.ArrayList(ContainerApplication) = .empty,
    container_runs: []Sheet.Range = &.{},

    fn deinitScratch(b: *Builder) void {
        b.gpa.free(b.is_live);
        b.gpa.free(b.layer_nodes);
        b.gpa.free(b.rule_specificity);
        b.tree.deinit(b.gpa);
        b.gates.deinit();
    }

    fn deinitOutput(b: *Builder) void {
        b.gpa.free(b.layers);
        b.gpa.free(b.ranks);
        b.gpa.free(b.runs);
        b.gpa.free(b.of_rule);
        b.gpa.free(b.container_runs);
        b.applications.deinit(b.gpa);
        b.values.deinit(b.gpa);
        b.skipped.deinit(b.gpa);
        b.containers.deinit(b.gpa);
        if (b.one_class) |*one| one.deinit(b.gpa);
    }

    /// An at-rule or style rule whose block is open, and what held outside
    /// it.
    const Open = struct { end: u32, layer: u32, is_live: bool, gate: u32 };

    /// Finds the layer of each rule, whether it can apply, and the gate
    /// around it, as `Index.Builder.findParents` finds the rule around each.
    fn findContexts(b: *Builder) Allocator.Error!void {
        const rules = b.sheet.rules;
        b.is_live = try b.gpa.alloc(bool, rules.len);
        b.layer_nodes = try b.gpa.alloc(u32, rules.len);
        b.layers = try b.gpa.alloc(u16, rules.len);
        b.of_rule = try b.gpa.alloc(u32, rules.len);
        try b.tree.append(b.gpa, .{ .name = "" });
        var open: std.ArrayList(Open) = .empty;
        defer open.deinit(b.gpa);
        var decider: SupportsDecider = .{ .gpa = b.gpa };
        var layer: u32 = 0;
        var is_live = true;
        var gate: u32 = query.Gates.none;
        for (rules, 0..) |rule, i| {
            while (open.items.len > 0 and open.items[open.items.len - 1].end <= i) {
                const closed = open.pop().?;
                layer = closed.layer;
                is_live = closed.is_live;
                gate = closed.gate;
            }
            b.layer_nodes[i] = layer;
            b.is_live[i] = is_live;
            b.of_rule[i] = gate;
            var inner_layer = layer;
            var inner_live = is_live;
            var inner_gate = gate;
            if (rule.kind == .at) switch (rule.at) {
                // A layer inside a group rule whose condition is false takes
                // no place in the layer order (§layer-ordering).
                .layer => if (!is_live) {} else if (rule.block == null) {
                    try b.declareLayers(layer, rule.prelude);
                } else {
                    inner_layer = try b.enterLayer(layer, rule.prelude);
                },
                .media => if (is_live) {
                    inner_gate = try b.gates.addMedia(b.sheet, rule.prelude, gate);
                },
                .container => if (is_live) {
                    inner_gate = try b.gates.addContainer(b.sheet, rule.prelude, gate);
                },
                .supports => if (is_live) {
                    inner_live = query.Gates.decideSupports(b.sheet, rule.prelude, &decider);
                    if (decider.failure) |failure| return failure;
                },
                else => inner_live = false,
            };
            if (rule.end > i + 1) {
                try open.append(b.gpa, .{ .end = rule.end, .layer = layer, .is_live = is_live, .gate = gate });
                layer = inner_layer;
                is_live = inner_live;
                gate = inner_gate;
            }
        }
        var place: u16 = 0;
        b.placeLayer(0, &place);
        for (b.layer_nodes, b.layers) |node, *slot| slot.* = b.tree.items[node].place;
    }

    /// Gives each layer under `node`, and then `node`, its place in the
    /// layer order: sublayers first, in the order they first appeared.
    fn placeLayer(b: *Builder, node: u32, place: *u16) void {
        var child = b.tree.items[node].first_child;
        while (child != Layer.none) : (child = b.tree.items[child].next_sibling) b.placeLayer(child, place);
        b.tree.items[node].place = place.*;
        place.* +|= 1;
    }

    /// The layer named `name` inside `parent`, added after its siblings when
    /// it is new. An empty name is an anonymous layer, always new.
    fn layerIn(b: *Builder, parent: u32, name: []const u8) Allocator.Error!u32 {
        if (name.len != 0) {
            var child = b.tree.items[parent].first_child;
            while (child != Layer.none) : (child = b.tree.items[child].next_sibling) {
                if (std.mem.eql(u8, b.tree.items[child].name, name)) return child;
            }
        }
        const added: u32 = @intCast(b.tree.items.len);
        try b.tree.append(b.gpa, .{ .name = name });
        const last = b.tree.items[parent].last_child;
        if (last == Layer.none) b.tree.items[parent].first_child = added else b.tree.items[last].next_sibling = added;
        b.tree.items[parent].last_child = added;
        return added;
    }

    /// The layer a `@layer` block's prelude names inside `parent`: a name
    /// of segments joined by `.`, or none for an anonymous layer.
    fn enterLayer(b: *Builder, parent: u32, prelude: Sheet.Range) Allocator.Error!u32 {
        var names: LayerNames = .{ .sheet = b.sheet, .at = prelude.start, .end = prelude.end };
        var layer = parent;
        var segments: u32 = 0;
        while (names.next()) |segment| : (segments += 1) {
            if (segment.starts_name and segments > 0) break;
            layer = try b.layerIn(layer, segment.text);
        }
        if (segments == 0) layer = try b.layerIn(parent, "");
        return layer;
    }

    /// Adds the layers a `@layer` statement names, `@layer a, b.c;`,
    /// inside `parent`, in order, so that they take their places before any
    /// block names them.
    fn declareLayers(b: *Builder, parent: u32, prelude: Sheet.Range) Allocator.Error!void {
        var names: LayerNames = .{ .sheet = b.sheet, .at = prelude.start, .end = prelude.end };
        var layer = parent;
        while (names.next()) |segment| {
            if (segment.starts_name) layer = parent;
            layer = try b.layerIn(layer, segment.text);
        }
    }

    /// Gives each entry of the index its ranks.
    fn rankEntries(b: *Builder) Allocator.Error!void {
        const rules = b.sheet.rules;
        b.rule_specificity = try b.gpa.alloc(selector.Specificity, rules.len);
        @memset(b.rule_specificity, .{});
        // A rule comes after the rule it is nested in, so its `&` finds the
        // specificity of that rule worked out.
        const parts = b.sheet.selectors;
        for (rules, 0..) |rule, r| {
            if (rule.kind != .style) continue;
            var at = rule.selectors.start;
            while (at < rule.selectors.end) : (at = parts[at].complex.end) {
                b.rule_specificity[r] = b.rule_specificity[r].max(b.specificityOf(@intCast(r), at));
            }
        }
        b.ranks = try b.gpa.alloc(Ranks, b.index.entries.len);
        for (b.index.entries, b.ranks) |entry, *ranks| {
            const specificity = packSpecificity(b.specificityOf(entry.rule, entry.selector));
            const layer = b.layers[entry.rule];
            ranks.* = .{
                .normal = .{ .band = .author, .layer = layer, .specificity = specificity },
                .important = .{ .band = .important, .layer = std.math.maxInt(u16) - layer, .specificity = specificity },
            };
        }
    }

    /// The specificity of the complex selector at `part` of rule `rule`,
    /// with each `&` at its top, and the one a relative selector implies,
    /// counted as the rule around it.
    fn specificityOf(b: *const Builder, rule: u32, part: u32) selector.Specificity {
        const parts = b.sheet.selectors;
        const own = parts[part].complex.specificity;
        const parent = b.index.parents[rule];
        if (parent == Index.none) return own;
        var nests: u32 = @intFromBool(b.index.complexes[part].lead == .parent);
        var i = part + 1;
        while (i < parts[part].complex.end) : (i = Index.partEnd(parts, i)) {
            if (parts[i] == .nesting) nests += 1;
        }
        var total = own;
        for (0..nests) |_| total = total.add(b.rule_specificity[parent]);
        return total;
    }

    /// What each declaration of a rule that applies does, in the order of
    /// each style rule's applications.
    const Plan = union(enum) {
        skip: Skipped.Reason,
        keyword: Style.Value,
        /// Read by the class at this index of the sheet of one class for
        /// each declaration.
        class: u32,
        /// A declaration that makes an element a query container.
        container: ContainerApplication,
    };

    /// Reads every declaration of a rule that applies into applications,
    /// rule by rule.
    fn readValues(b: *Builder) Allocator.Error!void {
        const sheet = b.sheet;
        const plans = try b.gpa.alloc(Plan, sheet.declarations.len);
        defer b.gpa.free(plans);
        var text: std.Io.Writer.Allocating = .init(b.gpa);
        defer text.deinit();
        var classes_len: u32 = 0;
        for (sheet.rules, 0..) |rule, r| {
            if (rule.kind != .style and rule.kind != .nested_declarations) continue;
            for (rule.declarations.start..rule.declarations.end) |d| {
                plans[d] = try b.plan(@intCast(r), sheet.declarations[d], &text.writer, &classes_len);
            }
        }
        // The custom properties of the `:root` rules at the top, for `var()`.
        try writeRootCustoms(sheet, &text.writer);
        const one_class_source = text.toOwnedSliceSentinel(0) catch return error.OutOfMemory;
        var one_class_kept = false;
        defer if (!one_class_kept) b.gpa.free(one_class_source);

        var one_class: ?Sheet = Sheet.parse(b.gpa, one_class_source, null) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // Values copied whole from a sheet that parsed parse again, so
            // this would be a fault of the copy. Every value it holds then
            // reads as unmapped.
            error.ParseCss => null,
        };
        errdefer if (one_class) |*parsed| parsed.deinit(b.gpa);
        var compiled: ?classes.Compiled = if (one_class) |*parsed| try classes.compile(b.gpa, parsed) else null;
        if (one_class) |parsed| {
            b.one_class = .{ .source = one_class_source, .sheet = parsed, .compiled = compiled.? };
            one_class_kept = true;
            compiled = b.one_class.?.compiled;
        }
        const reasons = try b.gpa.alloc(?Skipped.Reason, classes_len);
        defer b.gpa.free(reasons);
        @memset(reasons, if (compiled == null) .value else null);
        if (compiled) |c| {
            for (c.unmapped) |unmapped| {
                if (unmapped.declaration >= classes_len) continue;
                reasons[unmapped.declaration] = switch (unmapped.reason) {
                    .property, .look => .property,
                    .value => .value,
                    .context => .context,
                };
            }
        }

        b.runs = try b.gpa.alloc(Sheet.Range, sheet.rules.len);
        @memset(b.runs, .empty);
        b.container_runs = try b.gpa.alloc(Sheet.Range, sheet.rules.len);
        @memset(b.container_runs, .empty);
        for (sheet.rules, 0..) |rule, r| {
            if (rule.kind == .style) {
                const start: u32 = @intCast(b.applications.items.len);
                const containers_start: u32 = @intCast(b.containers.items.len);
                try b.apply(plans, reasons, compiled, rule.declarations);
                var inside = sheet.children(@intCast(r));
                while (inside.next()) |child| {
                    if (sheet.rules[child].kind == .nested_declarations) try b.apply(plans, reasons, compiled, sheet.rules[child].declarations);
                }
                b.runs[r] = .{ .start = start, .end = @intCast(b.applications.items.len) };
                b.container_runs[r] = .{ .start = containers_start, .end = @intCast(b.containers.items.len) };
            } else if (rule.kind == .at and rule.at == .page) {
                // `@page` holds declarations of the page, which zui has not.
                for (rule.declarations.start..rule.declarations.end) |d| try b.skipped.append(b.gpa, .{ .declaration = @intCast(d), .reason = .condition });
            }
        }
        std.mem.sort(Skipped, b.skipped.items, {}, skippedBefore);
    }

    /// What the declaration `d` of rule `r` does, writing it to `text` as
    /// a class of its own when `css.compile` reads its value.
    fn plan(b: *Builder, r: u32, d: Sheet.Declaration, text: *std.Io.Writer, classes_len: *u32) Allocator.Error!Plan {
        // A nested_declarations rule applies where the style rule around it
        // does.
        if (!b.is_live[r]) return .{ .skip = .condition };
        if (d.property == .custom) return .{ .skip = .custom };
        if (containerOf(b.sheet, d)) |found| return found;
        const mapping = properties.mapping(d.property) orelse return .{ .skip = .property };
        if (Style.propertiesOf(mapping.property).len == 0) return .{ .skip = .input };
        const value = b.sheet.tokens[d.value.start..d.value.end];
        if (value.len == 1 and value[0].tag == .ident) {
            if (Style.Value.keyword(value[0].loc.slice(b.sheet.source))) |keyword| return .{ .keyword = keyword };
        }
        const class = classes_len.*;
        classes_len.* += 1;
        text.print(".d{d} {{ {s}: {s} }}\n", .{ class, b.sheet.propertyName(d), b.sheet.rangeText(d.value) }) catch return error.OutOfMemory;
        return .{ .class = class };
    }

    /// Appends the applications of the declarations in `range`, as their
    /// plans say.
    fn apply(b: *Builder, plans: []const Plan, reasons: []const ?Skipped.Reason, compiled: ?classes.Compiled, range: Sheet.Range) Allocator.Error!void {
        for (range.start..range.end) |d| {
            const declaration = b.sheet.declarations[d];
            const order: u22 = @intCast(@min(d, std.math.maxInt(u22)));
            switch (plans[d]) {
                .skip => |reason| try b.skipped.append(b.gpa, .{ .declaration = @intCast(d), .reason = reason }),
                .container => |container| {
                    var application = container;
                    application.order = order;
                    try b.containers.append(b.gpa, application);
                },
                .keyword => |keyword| {
                    const name = properties.mapping(declaration.property).?.property;
                    for (Style.propertiesOf(name)) |property| try b.add(property, declaration.important, order, keyword);
                },
                .class => |class| {
                    // A class lists a longhand it cannot compose, which
                    // the cascade composes, and reads its value all the
                    // same.
                    const name = properties.mapping(declaration.property).?.property;
                    const read = if (compiled) |c| c.classes[class] else null;
                    var applied = false;
                    if (read) |named| for (Style.propertiesOf(name)) |property| {
                        const value = valueOf(property, named) orelse continue;
                        if (reasons[class] != null and !isLonghand(property)) continue;
                        try b.add(property, declaration.important, order, value);
                        applied = true;
                    };
                    if (!applied) try b.skipped.append(b.gpa, .{ .declaration = @intCast(d), .reason = reasons[class] orelse .value });
                },
            }
        }
    }

    fn add(b: *Builder, property: Style.Property, is_important: bool, order: u22, value: Style.Value) Allocator.Error!void {
        try b.values.append(b.gpa, value);
        try b.applications.append(b.gpa, .{
            .property = property,
            .is_important = is_important,
            .order = order,
            .value = @intCast(b.values.items.len - 1),
        });
    }

    fn skippedBefore(_: void, x: Skipped, y: Skipped) bool {
        return x.declaration < y.declaration;
    }
};

/// What a declaration of `container-type`, `container-name` or
/// `container` says, or null for a declaration of another property. A
/// value that is not valid, or a CSS-wide keyword other than one that
/// gives the initial value, applies nothing.
fn containerOf(sheet: *const Sheet, d: Sheet.Declaration) ?Builder.Plan {
    const name = d.property.text() orelse return null;
    const Which = enum { kind, names, both };
    const which: Which = if (std.mem.eql(u8, name, "container-type")) .kind else if (std.mem.eql(u8, name, "container-name")) .names else if (std.mem.eql(u8, name, "container")) .both else return null;
    var application: ContainerApplication = .{ .is_important = d.important, .order = 0, .sets_kind = which != .names, .sets_names = which != .kind, .value = .{} };
    const value = sheet.tokens[d.value.start..d.value.end];
    if (value.len == 1 and value[0].tag == .ident) {
        const word = value[0].loc.slice(sheet.source);
        for ([_][]const u8{ "initial", "unset", "revert", "revert-layer" }) |keyword| {
            if (std.ascii.eqlIgnoreCase(word, keyword)) return .{ .container = application };
        }
        if (std.ascii.eqlIgnoreCase(word, "inherit")) return .{ .skip = .context };
    }
    switch (which) {
        .kind => application.value.kind = query.Container.parseKind(sheet, d.value) orelse return .{ .skip = .value },
        .names => application.value = query.Container.parseNames(sheet, d.value) orelse return .{ .skip = .value },
        .both => application.value = query.Container.parseShorthand(sheet, d.value) orelse return .{ .skip = .value },
    }
    return .{ .container = application };
}

/// Decides for `@supports` whether zui supports a declaration, by reading
/// it as a class of a sheet of its own, as the values of the rules are
/// read, and a selector, by parsing it as a rule's.
const SupportsDecider = struct {
    gpa: Allocator,
    /// The first allocation that failed, after which every test is false.
    failure: ?Allocator.Error = null,

    pub fn declaration(decider: *SupportsDecider, sheet: *const Sheet, name: u32, value: Sheet.Range) bool {
        const raw = sheet.tokenText(name);
        const property = properties.lookup(raw) orelse return false;
        switch (property) {
            .custom => return true,
            .vendor, .descriptor => return false,
            _ => {},
        }
        const declared: Sheet.Declaration = .{ .property = property, .name = name, .value = value, .important = false };
        if (containerOf(sheet, declared)) |plan| return plan == .container;
        if (properties.mapping(property) == null) return false;
        const tokens = sheet.tokens[value.start..value.end];
        if (tokens.len == 1 and tokens[0].tag == .ident and Style.Value.keyword(tokens[0].loc.slice(sheet.source)) != null) return true;
        return decider.compiles(raw, sheet.rangeText(value));
    }

    pub fn selector(decider: *SupportsDecider, sheet: *const Sheet, tokens: Sheet.Range) bool {
        const text = sheet.rangeText(tokens);
        if (text.len == 0) return false;
        var source: std.Io.Writer.Allocating = .init(decider.gpa);
        defer source.deinit();
        source.writer.print("{s} {{}}", .{text}) catch return decider.fail();
        const owned = source.toOwnedSliceSentinel(0) catch return decider.fail();
        defer decider.gpa.free(owned);
        var parsed = Sheet.parse(decider.gpa, owned, null) catch |err| return switch (err) {
            error.OutOfMemory => decider.fail(),
            error.ParseCss => false,
        };
        defer parsed.deinit(decider.gpa);
        return parsed.rules.len == 1 and parsed.rules[0].kind == .style;
    }

    /// Whether `name: value` reads as a class's declaration that zui maps.
    fn compiles(decider: *SupportsDecider, name: []const u8, value: []const u8) bool {
        if (decider.failure != null) return false;
        var source: std.Io.Writer.Allocating = .init(decider.gpa);
        defer source.deinit();
        source.writer.print(".s {{ {s}: {s} }}", .{ name, value }) catch return decider.fail();
        const owned = source.toOwnedSliceSentinel(0) catch return decider.fail();
        defer decider.gpa.free(owned);
        var parsed = Sheet.parse(decider.gpa, owned, null) catch |err| return switch (err) {
            error.OutOfMemory => decider.fail(),
            error.ParseCss => false,
        };
        defer parsed.deinit(decider.gpa);
        var compiled = classes.compile(decider.gpa, &parsed) catch return decider.fail();
        defer compiled.deinit(decider.gpa);
        if (compiled.classes.len != 1) return false;
        for (compiled.unmapped) |unmapped| switch (unmapped.reason) {
            .property, .value, .look => return false,
            .context => {},
        };
        return true;
    }

    fn fail(decider: *SupportsDecider) bool {
        decider.failure = error.OutOfMemory;
        return false;
    }
};

/// The value of `property` that a class of one declaration sets, or null
/// when it sets none, as `background-color` sets no gradient. A property
/// that is a longhand of `css.Longhands` takes the class's longhand, and
/// one that is a field of the box the class's field.
fn valueOf(property: Style.Property, named: classes.Compiled.Named) ?Style.Value {
    const box = named.class.box;
    const text = named.class.text;
    return switch (property) {
        .background => .{ .color = box.background orelse return null },
        .gradient => .{ .gradient = box.gradient orelse return null },
        .border_widths => .{ .edges = box.border.widths orelse return null },
        .border_color => .{ .color = box.border.color orelse return null },
        // `currentcolor` in `color` is the inherited color, which a class
        // leaves unset.
        .color => if (text.color) |color| .{ .color = color } else .inherit,
        .font_size => .{ .length = text.size orelse return null },
        .font_weight => .{ .weight = text.weight orelse return null },
        .line_height => .{ .length = text.line_height orelse return null },
        inline else => |tag| {
            const name = @tagName(tag);
            const T = @FieldType(Style, name);
            if (comptime @hasField(classes.Longhands, name)) return .of(T, @field(named.longhands, name) orelse return null);
            return .of(T, @field(box, name) orelse return null);
        },
    };
}

/// Whether `property` is a longhand of `css.Longhands`, which the cascade
/// composes where a class alone cannot.
fn isLonghand(property: Style.Property) bool {
    return switch (property) {
        inline else => |tag| comptime @hasField(classes.Longhands, @tagName(tag)),
    };
}

/// Writes the custom properties of the sheet's `:root` rules at the top as
/// one `:root` rule, which `css.compile` reads for `var()`.
fn writeRootCustoms(sheet: *const Sheet, text: *std.Io.Writer) Allocator.Error!void {
    text.writeAll(":root {") catch return error.OutOfMemory;
    var top = sheet.topLevel();
    while (top.next()) |r| {
        const rule = sheet.rules[r];
        if (rule.kind != .style or !namesRoot(sheet, rule)) continue;
        for (sheet.declarations[rule.declarations.start..rule.declarations.end]) |d| {
            if (d.property != .custom) continue;
            text.print(" {s}: {s};", .{ sheet.propertyName(d), sheet.rangeText(d.value) }) catch return error.OutOfMemory;
        }
    }
    text.writeAll(" }\n") catch return error.OutOfMemory;
}

/// Whether one of the selectors of style rule `rule` is `:root` alone.
fn namesRoot(sheet: *const Sheet, rule: Sheet.Rule) bool {
    var parts = rule.selectors.start;
    while (parts < rule.selectors.end) {
        const complex = sheet.selectors[parts].complex;
        const body = sheet.selectors[parts + 1 .. complex.end];
        if (body.len == 1 and body[0] == .pseudo_class and body[0].pseudo_class.kind == .root) return true;
        parts = complex.end;
    }
    return false;
}

/// The segments of the layer names in a `@layer` prelude, `a.b, c`, each
/// with whether it starts a name.
const LayerNames = struct {
    sheet: *const Sheet,
    at: u32,
    end: u32,
    starts_name: bool = true,

    const Segment = struct { text: []const u8, starts_name: bool };

    fn next(names: *LayerNames) ?Segment {
        const tokens = names.sheet.tokens;
        while (names.at < names.end) {
            const token = tokens[names.at];
            names.at += 1;
            switch (token.tag) {
                .ident => {
                    const segment: Segment = .{ .text = token.loc.slice(names.sheet.source), .starts_name = names.starts_name };
                    names.starts_name = false;
                    return segment;
                },
                .comma => names.starts_name = true,
                else => {},
            }
        }
        return null;
    }
};

const testing = std.testing;

fn expectLayers(source: [:0]const u8, expected: []const u16) !void {
    var rules: Rules = undefined;
    try rules.init(testing.allocator, source, null);
    defer rules.deinit(testing.allocator);
    var found: std.ArrayList(u16) = .empty;
    defer found.deinit(testing.allocator);
    for (rules.sheet.rules, rules.layers) |rule, layer| {
        if (rule.kind == .style) try found.append(testing.allocator, layer);
    }
    try testing.expectEqualSlices(u16, expected, found.items);
}

test "the layer order of the example in css-cascade-5 §layer-ordering" {
    const source =
        \\h1 { color: darkslateblue; }
        \\@layer reset.type { strong { font-weight: bold; } }
        \\@layer framework {
        \\  .title { font-weight: 100; }
        \\  @layer theme { h1, h2 { color: maroon; } }
        \\}
        \\@layer reset { [hidden] { display: none; } }
    ;
    // reset.type, reset, framework.theme, framework, then the outer layer.
    try expectLayers(source, &.{ 4, 0, 3, 2, 1 });
    // A layer inside a condition that is not true takes no place, and one
    // inside `@media` takes its place whatever the window.
    try expectLayers("@supports (float: left) { @layer late { .a {} } } @layer first { .b {} } .c {}", &.{ 1, 0, 1 });
    try expectLayers("@media (width > 1px) { @layer late { .a {} } } @layer first { .b {} } .c {}", &.{ 0, 1, 2 });
}

test "layers take their places by first appearance, sublayers before their layer's own rules" {
    // Unlayered rules come last whatever their place in the sheet.
    try expectLayers(".a {} @layer one { .b {} } @layer two { .c {} } .d {}", &.{ 2, 0, 1, 2 });
    // A statement fixes the order before any block.
    try expectLayers("@layer two, one; @layer one { .a {} } @layer two { .b {} }", &.{ 1, 0 });
    // Sublayers sort inside their layer, before its own rules.
    try expectLayers("@layer outer { .a {} @layer inner { .b {} } } @layer outer.inner { .c {} } @layer last { .d {} }", &.{ 1, 0, 0, 2 });
    // Anonymous layers are each their own.
    try expectLayers("@layer { .a {} } @layer { .b {} } .c {}", &.{ 0, 1, 2 });
}

test "a nested rule's & counts as the specificity of the rule around it" {
    var rules: Rules = undefined;
    try rules.init(testing.allocator, "#a, .b { .c {} & .d {} &.e & {} }", null);
    defer rules.deinit(testing.allocator);
    // `#a`, `.b`, then `.c` read as `& .c`, `& .d`, `&.e &`.
    const id = packSpecificity(.{ .a = 1 });
    const class = packSpecificity(.{ .b = 1 });
    try testing.expectEqual(id, rules.ranks[0].normal.specificity);
    try testing.expectEqual(class, rules.ranks[1].normal.specificity);
    try testing.expectEqual(packSpecificity(.{ .a = 1, .b = 1 }), rules.ranks[2].normal.specificity);
    try testing.expectEqual(packSpecificity(.{ .a = 1, .b = 1 }), rules.ranks[3].normal.specificity);
    try testing.expectEqual(packSpecificity(.{ .a = 2, .b = 1 }), rules.ranks[4].normal.specificity);
}

test "important declarations reverse the layers and rank over the element's own fields" {
    var rules: Rules = undefined;
    try rules.init(testing.allocator, "@layer one { .a { gap: 1px !important; padding: 1px } } .a { gap: 2px !important; padding: 2px }", null);
    defer rules.deinit(testing.allocator);
    const layered = rules.ranks[0];
    const unlayered = rules.ranks[1];
    const apps = rules.applicationsOf(0);
    const later = rules.applicationsOf(1);
    // `gap` applies its two longhands, then `padding` applies.
    try testing.expectEqual(Style.Property.padding, apps[2].property);
    // Normal: the unlayered rule wins. Important: the layered one does.
    try testing.expect(layered.of(apps[2]).isBelow(unlayered.of(later[2])));
    try testing.expect(unlayered.of(later[0]).isBelow(layered.of(apps[0])));
    // Every normal declaration ranks below the element's own fields, every
    // important one above them.
    try testing.expect(unlayered.of(later[2]).isBelow(Rank.attached));
    try testing.expect(Rank.attached.isBelow(unlayered.of(later[0])));
    try testing.expectEqual(layered.normal.layer, layered.important.normalLayer());
}

test "declarations read into values, keywords stay keywords, and what applies nothing is listed" {
    var rules: Rules = undefined;
    const source =
        \\:root { --gap: 6px }
        \\.a { padding: 2px 4px; gap: var(--gap); background: #102030; color: revert-layer; cursor: pointer; display: grid; margin: 1em }
        \\@media (width > 1px) { .b { padding: 1px } }
        \\.c { width: 2em; font-size: unset }
    ;
    try rules.init(testing.allocator, source, null);
    defer rules.deinit(testing.allocator);
    const apps = rules.applicationsOf(1);
    var found: [7]Style.Property = undefined;
    for (apps[0..7], &found) |app, *property| property.* = app.property;
    try testing.expectEqualSlices(Style.Property, &.{ .padding, .row_gap, .column_gap, .background, .gradient, .color, .display }, &found);
    try testing.expectEqual(Style.Value{ .edges = .symmetric(4, 2) }, rules.values[apps[0].value]);
    try testing.expectEqual(Style.Value{ .length = 6 }, rules.values[apps[1].value]);
    try testing.expectEqual(Style.Value{ .length = 6 }, rules.values[apps[2].value]);
    try testing.expectEqual(Style.Value{ .gradient = null }, rules.values[apps[4].value]);
    try testing.expectEqual(Style.Value.revert_layer, rules.values[apps[5].value]);
    try testing.expectEqual(Style.Value{ .display = .grid }, rules.values[apps[6].value]);
    var reasons: std.ArrayList(Skipped.Reason) = .empty;
    defer reasons.deinit(testing.allocator);
    for (rules.skipped) |skipped| try reasons.append(testing.allocator, skipped.reason);
    // `1em` in `margin` waits for the element's font size.
    try testing.expectEqualSlices(Skipped.Reason, &.{ .custom, .input, .context, .context }, reasons.items);
}

test "rules inside @media and @container apply behind gates, and @supports is decided as the sheet is read" {
    var rules: Rules = undefined;
    const source =
        \\.a { padding: 1px }
        \\@media (width > 600px) {
        \\  .b { padding: 2px }
        \\  @container card (width > 300px) { .c { padding: 3px } }
        \\}
        \\@supports (display: grid) and (not (float: left)) { .d { padding: 4px } }
        \\@supports (float: left) { .e { padding: 5px } }
        \\@supports selector(.x > .y) { .f { padding: 6px } }
        \\@scope (.x) { .g { padding: 7px } }
    ;
    try rules.init(testing.allocator, source, null);
    defer rules.deinit(testing.allocator);
    const gates = &rules.gates;
    try testing.expect(gates.has_media and gates.has_container);
    try testing.expectEqual(2, gates.gates.len);
    try testing.expectEqual(query.Gates.none, rules.gateOf(0));
    try testing.expectEqual(0, rules.gateOf(1));
    try testing.expectEqual(1, rules.gateOf(2));
    try testing.expectEqual(0, gates.gates[1].parent);
    try testing.expectEqual(query.Gates.bit(0) | query.Gates.bit(1), gates.gates[1].chain);
    // Every rule but the one inside the false `@supports` and the one
    // inside `@scope` applies its padding.
    for (0..rules.index.entries.len) |entry| {
        const apps = rules.applicationsOf(@intCast(entry));
        const letter = rules.sheet.rangeText(rules.sheet.rules[rules.index.entries[entry].rule].prelude)[1];
        try testing.expectEqual(letter != 'e' and letter != 'g', apps.len == 1);
    }
    var conditions: u32 = 0;
    for (rules.skipped) |skipped| conditions += @intFromBool(skipped.reason == .condition);
    // `.e` and `.g`, which the index does not file.
    try testing.expectEqual(2, conditions);
}

test "container-type, container-name and container are kept as container applications" {
    var rules: Rules = undefined;
    try rules.init(testing.allocator, ".a { container: card / inline-size; padding: 1px } .b { container-type: size !important; container-name: bogus 1 }", null);
    defer rules.deinit(testing.allocator);
    const a = rules.containersOf(0);
    try testing.expectEqual(1, a.len);
    try testing.expect(a[0].sets_kind and a[0].sets_names);
    try testing.expectEqual(query.Container.Kind.inline_size, a[0].value.kind);
    try testing.expect(a[0].value.hasName(query.parse.atom("card")));
    const b = rules.containersOf(1);
    try testing.expectEqual(1, b.len);
    try testing.expect(b[0].is_important and b[0].sets_kind and !b[0].sets_names);
    try testing.expectEqual(Skipped.Reason.value, rules.skipped[0].reason);
}
