//! What an element shows in `currentcolor` while a motion moves the `color`
//! that it inherits. `currentcolor` computes to itself, so no transition of the
//! element's own moves what it draws (css-color-4 §resolving-other-colors).
//! `animation.text_color` finds the elements that a color reaches and has each
//! drawn again as it moves.

const std = @import("std");
const Allocator = std.mem.Allocator;
const animation = @import("../../animation.zig");
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Tape = @import("../../Tape.zig");
const Core = @import("../../Window.zig");
const state_looks = @import("../invalidate/looks.zig");
const tree = @import("../tree.zig");
const Rules = @import("Rules.zig");
const Style = @import("Style.zig");
const Styles = @import("Styles.zig");
const Color = geometry.Color;

/// What an element may draw in its `color`.
pub const Part = enum {
    background,
    border,
    shadow,
    /// The images of its background.
    layers,
    outline,
    /// Its mask and the image of its border.
    images,
    filter,
    /// The lines of its text decoration.
    lines,
    /// The lines in its gaps.
    gaps,

    fn of(property: Style.Property) ?Part {
        return switch (property) {
            .background => .background,
            .border_color, .border_top_color, .border_right_color, .border_bottom_color, .border_left_color => .border,
            .shadow, .more_shadows => .shadow,
            .gradient, .backgrounds, .background_image => .layers,
            .outline_color => .outline,
            .images, .mask_image, .border_image_source, .mask_border_source => .images,
            .filter, .backdrop_filter => .filter,
            .text_decoration_color => .lines,
            .gap_ink, .column_rule_color, .row_rule_color => .gaps,
            else => null,
        };
    }
};

pub const Parts = std.EnumSet(Part);

/// What drawing an element again changed.
pub const Change = enum {
    none,
    /// Colors of its own record.
    recolored,
    /// What only a paint of its view shows.
    reshaped,

    fn max(a: Change, b: Change) Change {
        return if (@backingInt(a) < @backingInt(b)) b else a;
    }
};

/// Readies `styles` to draw elements in a color that moved on.
pub fn begin(styles: *Styles, core: *const Core) void {
    styles.resolver.trim();
    if (styles.isCrowded()) styles.sweep(core);
}

/// Whether the rules that match an element inside element `node` of the view at
/// row `row` may draw it in its `color`.
pub fn hasReader(styles: *Styles, core: *const Core, row: u32, node: u32) bool {
    if (styles.rules.inkOf() == .none or !isStyled(styles, core, row)) return false;
    const nodes = core.views.items(.tape)[row].nodes.slice();
    for (nodes.items(.kind)[node + 1 .. nodes.items(.end)[node]], node + 1..) |kind, n| switch (kind) {
        .box => if (partsOf(styles, .{ .view = row, .node = @intCast(n) }).count() != 0) return true,
        // A view inside takes the color too.
        .slot => return true,
        .text, .icon => {},
    };
    return false;
}

/// `partsOf` for element `node` of the view at row `row`, and none where the
/// view waits for a restyle.
pub fn ownParts(styles: *Styles, core: *const Core, row: u32, node: u32) Parts {
    if (styles.rules.inkOf() == .none or !isStyled(styles, core, row)) return .empty;
    return switch (core.views.items(.tape)[row].nodes.items(.kind)[node]) {
        .box, .slot => partsOf(styles, .{ .view = row, .node = node }),
        .text, .icon => .empty,
    };
}

/// Whether the view at row `row` stands as it was last restyled, so that its
/// rules, its groups and its columns are of the elements it has.
fn isStyled(styles: *const Styles, core: *const Core, row: u32) bool {
    if (row >= styles.views.items.len) return false;
    const view = &styles.views.items[row];
    const views = core.views.slice();
    const len = views.items(.tape)[row].nodes.len;
    return view.renders == views.items(.renders)[row] and view.groups.items.len == len and view.customs.items.len == len;
}

/// What the rules that match `element` may draw in its `color`, whatever its
/// state.
pub fn partsOf(styles: *Styles, element: tree.Element) Parts {
    const rules = &styles.rules;
    var parts: Parts = .empty;
    for (styles.matched.rulesOf(element)) |entry| {
        const applications = rules.applicationsOf(entry);
        for (applications) |application| {
            if (application.value & Rules.contextual_value == 0) continue;
            const part = Part.of(application.property) orelse continue;
            const needs = rules.contextual[application.value & ~Rules.contextual_value].needs;
            if (needs.contains(.color) or (needs.contains(.customs) and rules.ink == .customs)) parts.insert(part);
        }
        const lines = rules.uncoloredIn(applications);
        if (lines.border) parts.insert(.border);
        if (lines.outline) parts.insert(.outline);
    }
    return parts;
}

/// The color that an element draws in.
pub const Source = union(enum) {
    /// What the cascade gives it.
    declared,
    /// One that it inherits.
    inherited: Color,
    /// One of its own.
    own: Color,
};

/// When an element is drawn. Only a take-in ends a transition, for a step walks
/// those that run.
pub const When = enum { take_in, step };

/// Draws `parts` of `element` in the color of `source`. Leaves alone what its
/// own motions show, and the rest of its style.
pub noinline fn draw(styles: *Styles, core: *Core, element: tree.Element, parts: Parts, source: Source, when: When) Allocator.Error!Change {
    const gpa = core.gpa;
    const row = element.view;
    const node = element.node;
    if (!isStyled(styles, core, row)) return .none;
    const view = &styles.views.items[row];
    const tape = &core.views.items(.tape)[row];
    const nodes = tape.nodes.slice();
    const rules = &styles.rules;
    // A picture's box takes its style from the generated box around it.
    if (rules.index.generated.holds_pictures and tree.isInGenerated(nodes, node)) return .none;
    _ = styles.rare.reset(.retain_capacity);
    const arena = styles.rare.allocator();

    var declared: Styles.Saved = undefined;
    if (std.sort.binarySearch(Styles.Kept, view.saved.items, node, Styles.orderSaved)) |at| {
        view.saved.items[at].read(view.extras.items, &declared);
    } else {
        // Its rules give it what it declared, which its columns hold until now.
        animation.restoreOwn(core, row, node);
        declared = .{
            .node = node,
            .layout = nodes.items(.layout)[node],
            .paint = nodes.items(.paint)[node],
            .decor = if (tape.decorOf(node)) |at| tape.decors.items[at] else null,
            .records = try Style.Records.of(tape, node).kept(arena),
        };
        try view.ensureUnusedSaved(gpa, &declared);
        view.insertSavedAssumeCapacity(std.sort.lowerBound(Styles.Kept, view.saved.items, node, Styles.orderSaved), &declared);
    }
    var declared_style = try declared.style(arena);
    const record: ?Tape.Inherited = if (std.sort.binarySearch(Tape.Inherited, tape.inherited.items, node, Styles.orderInherited)) |at| tape.inherited.items[at] else null;
    try Styles.attach(&declared_style, arena, if (record) |own| own.declared else .{});

    const parent = nodes.items(.parent)[node];
    const outer = if (parent == node) core.handed.items[row].group else view.groups.items[parent];
    var up: Styles.Parent = .init(styles, core, element, core.groups.get(outer), view.customs.items[node]);
    var own: Styles.Own = .init(if (record) |given| given.attached else .empty, view.alignAround(tape, node));
    switch (source) {
        .declared => {},
        .inherited => |color| {
            up.color = color;
            up.around.color = color;
        },
        // It holds over a rule, as a color that the body put there does.
        .own => |color| {
            declared_style.color = color;
            own.attached.insert(.color);
        },
    }
    if (view.flowAround(tape, node)) |flow| own.flow = flow;
    up.own = &own;

    const opened = try styles.openOf(core, element, styles.matched.rulesOf(element));
    const now = styles.matched.input.of(.{ .view = row, .node = if (Tape.generatedOf(nodes, node) == null) node else Tape.originOf(nodes, node) });
    var applicable: std.ArrayList(u32) = try .initCapacity(arena, opened.entries.len);
    for (opened.entries) |entry| {
        if (rules.index.entries[entry].requires.subsetOf(now)) applicable.appendAssumeCapacity(entry);
    }
    // A color that moves gives each frame values of its own.
    styles.resolver.beginPassing(gpa);
    defer styles.resolver.endPassing();
    var styled: state_looks.Styled = .{ .computed = undefined };
    try Styles.cascade(rules, applicable.items, &declared_style, &up, &styled.computed);
    if (Styles.endsCascade(rules.features)) {
        styles.steps_customs = styles.stepsCustoms(tape);
        try styles.endCascade(core, applicable.items, &declared_style, &up, &styled, .element);
    }
    if (up.failure) |err| return err;
    const change = try write(styles, core, element, parts, &styled.computed, &declared_style, declared.decor, Styles.currentOf(rules, &styled.computed, &up));
    return if (try animation.showInked(core, row, node, parts, when)) .reshaped else change;
}

/// Writes `parts` of `computed`, the style of `element`, into its columns.
fn write(styles: *Styles, core: *Core, element: tree.Element, parts: Parts, computed: *const Style, declared_style: *const Style, declared_decor: ?Tape.Decor, current_color: Color) Allocator.Error!Change {
    const gpa = core.gpa;
    const node = element.node;
    const rules = &styles.rules;
    const tape = &core.views.items(.tape)[element.view];
    const paint = &tape.nodes.items(.paint)[node];
    const next = computed.paintColumn();
    var change: Change = .none;
    if (parts.contains(.background) and !std.meta.eql(paint.background, next.background)) {
        paint.background = next.background;
        change = .recolored;
    }
    if (parts.contains(.border) and !std.meta.eql(paint.border_color, next.border_color)) {
        // What the layers of the background show below a border depends on it,
        // and the table paints the borders that collapse.
        const is_apart = computed.display.box().mayCollapse() or (if (tape.decorOf(node)) |at| tape.decors.items[at].effect.backgrounds.len != 0 else false);
        paint.border_color = next.border_color;
        change = change.max(if (is_apart) .reshaped else .recolored);
    }
    if (parts.contains(.gaps)) change = change.max(try writeGaps(rules, gpa, tape, node, computed));
    if (parts.differenceWith(comptime .initMany(&.{ .background, .gaps })).count() == 0) return change;

    // The lines of its decoration are of its own while they change.
    const moving_lines = rules.moving_lines;
    rules.moving_lines = node;
    defer rules.moving_lines = moving_lines;
    const empty: Tape.Decor = .{ .node = node, .shadow = null, .gradient = null, .opacity = 1 };
    const made = try computed.nextDecor(computed.hasRadii(rules), gpa, rules, tape, declared_style, node, declared_decor, current_color) orelse declared_decor orelse empty;
    if (tape.decorOf(node) == null) {
        if (Style.eqlDecor(null, &made) or Style.eqlDecor(&empty, &made)) return change;
        try animation.ensureDecor(tape, gpa, node);
    }
    return change.max(writeDecor(core, element, parts, &made));
}

/// Writes `parts` of `made` into the decor that `element` has.
fn writeDecor(core: *Core, element: tree.Element, parts: Parts, made: *const Tape.Decor) Change {
    const tape = &core.views.items(.tape)[element.view];
    const decor = &tape.decors.items[tape.decorOf(element.node).?];
    const effect = &decor.effect;
    const next = &made.effect;
    var change: Change = .none;
    if (parts.contains(.border) and !std.meta.eql(effect.border_colors, next.border_colors)) {
        effect.border_colors = next.border_colors;
        change = .reshaped;
    }
    if (parts.contains(.shadow)) {
        if (!std.meta.eql(decor.shadow, made.shadow)) {
            const is_rewritten = decor.shadow != null and made.shadow != null;
            decor.shadow = made.shadow;
            change = change.max(if (is_rewritten) .recolored else .reshaped);
        }
        if (effect.more_shadows_len != next.more_shadows_len or (next.more_shadows_len != 0 and effect.more_shadows_ptr != next.more_shadows_ptr)) {
            effect.more_shadows_ptr = next.more_shadows_ptr;
            effect.more_shadows_len = next.more_shadows_len;
            change = .reshaped;
        }
    }
    const key = tape.nodes.items(.key)[element.node];
    // Layers that a motion places are its own.
    if (parts.contains(.layers) and !animation.holdsLayers(&core.scene.animations, key)) {
        if (!std.meta.eql(decor.gradient, made.gradient)) {
            const is_rewritten = decor.gradient != null and made.gradient != null;
            decor.gradient = made.gradient;
            change = change.max(if (is_rewritten) .recolored else .reshaped);
        }
        if (effect.backgrounds.len != next.backgrounds.len or (next.backgrounds.len != 0 and effect.backgrounds.ptr != next.backgrounds.ptr)) {
            effect.backgrounds = next.backgrounds;
            change = .reshaped;
        }
    }
    if (parts.contains(.outline)) if (next.outline) |outline| {
        const shown: style.Outline = if (effect.outline) |held| held else outline;
        if (effect.outline == null or !std.meta.eql(shown.color, outline.color)) {
            effect.outline = shown;
            effect.outline.?.color = outline.color;
            change = .reshaped;
        }
    };
    if (parts.contains(.images) and effect.images != next.images and !animation.holdsImages(&core.scene.animations, key)) {
        effect.images = next.images;
        change = .reshaped;
    }
    if (parts.contains(.filter)) inline for (.{ "filter", "backdrop_filter" }) |name| {
        const held = &@field(effect, name);
        const filters = @field(next, name);
        if (held.len != filters.len or (filters.len != 0 and held.ptr != filters.ptr)) {
            held.* = filters;
            change = .reshaped;
        }
    };
    if (parts.contains(.lines) and effect.text_decoration != next.text_decoration) {
        effect.text_decoration = next.text_decoration;
        change = .reshaped;
    }
    return change;
}

/// Writes the colors of the lines that `computed` draws in the gaps of element
/// `node` of `tape`.
fn writeGaps(rules: *Rules, gpa: Allocator, tape: *Tape, node: u32, computed: *const Style) Allocator.Error!Change {
    if (!computed.hasRare(.gap_rules)) return .none;
    const lines = computed.rare(.gap_rules).declared() orelse return .none;
    const record = for (tape.rare_layouts.items) |*record| {
        if (record.node == node) break record;
    } else return .none;
    if (record.lengths == Tape.RareLayout.none) return .none;
    const held = &tape.declaredLengths()[record.lengths].gap_rules;
    const shown = held.* orelse return .none;
    if (Style.eqlDeep(shown.*, lines)) return .none;
    held.* = try rules.gap_rules.internCopy(gpa, lines);
    return .reshaped;
}
