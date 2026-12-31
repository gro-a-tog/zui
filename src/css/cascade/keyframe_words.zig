//! The CSS-wide keywords in a keyframe and in `@starting-style`, which take them
//! as any declaration does (css-cascade-5 §defaulting-keywords). A keyframe is of
//! the animation origin, so `revert-layer` there leaves the element what its rules
//! give it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Color = @import("../../geometry.zig").Color;
const style = @import("../../style.zig");
const classes = @import("../classes.zig");
const logical = @import("../logical.zig");
const Motions = @import("../Motions.zig");
const Rules = @import("Rules.zig");
const Style = @import("Style.zig");
const Styles = @import("Styles.zig");
const zooming = @import("zoom.zig");
const Property = Style.Property;
const Value = Style.Value;

/// A declaration whose value is a CSS-wide keyword.
pub const Word = struct {
    name: []const u8,
    value: Value,
    /// The place of the layer of a starting style, or null for a keyframe.
    layer: ?u32,

    /// Whether it leaves the element what its rules give it.
    fn isOwn(word: Word) bool {
        return word.layer == null and (word.value == .revert_rule or word.value == .revert_layer);
    }

    fn initialOf(word: Word, property: Property, ink: Color) Value {
        // A width is `medium`, which computes to nothing only beside a style
        // that the keyword takes away too.
        if (std.mem.endsWith(u8, word.name, "width")) switch (property) {
            .border_widths => return .{ .edges = .all(3) },
            .border_top_width, .border_right_width, .border_bottom_width, .border_left_width => return .{ .length = 3 },
            else => {},
        };
        return Styles.initialOf(property, ink);
    }
};

/// What a declaration gives the properties of a keyframe, as a class of a
/// compiled sheet holds it.
pub const Given = struct {
    box: style.Partial(style.Box) = .{},
    color: ?Color = null,
    longhands: classes.Longhands = .{},
    /// The `transform`, which no class holds as a keyframe does.
    functions: ?[]const style.TransformFunction = null,
    /// The origins that a keyword gives.
    transform_origin: ?style.Pivot = null,
    perspective_origin: ?style.Pivot = null,

    /// What stands for a keyword until an element is known, with its lists in
    /// `arena`.
    pub fn standIn(arena: Allocator) Allocator.Error!Given {
        return .of(arena, null, &Style.initial, .transparent);
    }

    /// What `s` holds, with its lists in `arena`. `ink` is the color of what
    /// names none, and `rules` are those that number its radii.
    fn of(arena: Allocator, rules: ?*const Rules, s: *const Style, ink: Color) Allocator.Error!Given {
        const layers = s.rare(.layers);
        const more_layers = s.rare(.more_layers);
        const transforms = s.rare(.transforms);
        const placement = s.rare(.placement);
        const inset = try arena.create(style.Inset);
        inset.* = .{ .top = placement.inset_top.length, .right = placement.inset_right.length, .bottom = placement.inset_bottom.length, .left = placement.inset_left.length };
        const shadows = try arena.create(style.Shadows);
        shadows.* = .{ .list = layers.more_shadows };
        var radii: [4]style.paint.Contour.AnyRadius = @splat(.box);
        var corners = s.radius;
        inline for (&radii, .{ "top_left", "top_right", "bottom_right", "bottom_left" }) |*radius, corner| if (@field(corners, corner) < 0) {
            radius.* = rules.?.corner_radii.radiusOf(@field(corners, corner));
            @field(corners, corner) = 0;
        };
        return .{
            .box = .{
                .background = s.background,
                .border = .{ .color = s.border_color, .widths = s.border_widths },
                .radius = corners,
                .shadow = s.shadow,
                .more_shadows = shadows,
                .opacity = s.opacity,
                .width = s.width,
                .height = s.height,
                .min_width = s.min_width,
                .max_width = s.max_width,
                .min_height = s.min_height,
                .max_height = s.max_height,
                .padding = s.padding,
                .margin = .{ .top = s.margin_top, .right = s.margin_right, .bottom = s.margin_bottom, .left = s.margin_left },
                .inset = inset,
                .filter = layers.filter,
                .backdrop_filter = layers.backdrop_filter,
                .clip_path = layers.clip_path,
                .lengths = try s.recordLengths(arena, placement),
            },
            .color = s.color,
            .longhands = .{
                .corner_radii = radii,
                .border_top_color = s.border_top_color,
                .border_right_color = s.border_right_color,
                .border_bottom_color = s.border_bottom_color,
                .border_left_color = s.border_left_color,
                .row_gap = s.gapOf(.row_gap),
                .column_gap = s.gapOf(.column_gap),
                .border_shape = more_layers.border_shape,
                .background_position = layers.background_position,
                .background_position_x = more_layers.background_position_x,
                .background_position_y = more_layers.background_position_y,
                .background_size = layers.background_size,
                .object_position = more_layers.object_position orelse .center,
                .flex_basis = s.get(.flex_basis).mixed_basis,
                .text_decoration_color = layers.text_decoration_color orelse ink,
                .text_shadow = layers.text_shadow,
                .translate = transforms.translate,
                .rotate = transforms.rotate,
                .scale = transforms.scale,
                .offset_distance = transforms.offset_distance,
                .offset_rotate = transforms.offset_rotate,
                .outline_color = layers.outline_color orelse ink,
                .outline_width = layers.outline_width,
                .outline_offset = layers.outline_offset orelse -layers.outline_width,
                .outline_style = layers.outline_style,
                .visibility = layers.visibility,
                .pointer_events = layers.pointer_events,
            },
            .functions = try functionsOf(arena, transforms),
            .transform_origin = transforms.transform_origin,
            .perspective_origin = transforms.perspective_origin,
        };
    }

    /// The functions that give the matrix of `transforms`.
    fn functionsOf(arena: Allocator, transforms: *const Style.Transforms) Allocator.Error![]const style.TransformFunction {
        const first = transforms.transform orelse return &.{};
        const steps = if (transforms.sized_transform) |sized| sized.steps else &.{};
        const functions = try arena.alloc(style.TransformFunction, 1 + 2 * steps.len);
        functions[0] = .{ .matrix = first };
        for (steps, 0..) |*step, i| {
            functions[1 + 2 * i] = .{ .translate = .init(&step.by, 0) };
            functions[2 + 2 * i] = .{ .matrix = step.next };
        }
        return functions;
    }
};

/// An element that keyframes or a starting style are read for.
pub const Element = struct {
    styles: *Styles,
    up: *Styles.Parent,
    /// The rules that apply to it, and what they make of it, with lengths that
    /// `zoom` has multiplied.
    entries: []const u32,
    own: *const Style,
    zoom: f32,

    /// What `word` gives each property that it sets of the element, whose flow is
    /// `flow`, until the next restyle.
    pub fn read(element: *const Element, word: Word, flow: logical.Flow) Allocator.Error!Given {
        const up = element.up;
        const takes_own = word.isOwn();
        var given: Style = .{};
        const listing = if (std.mem.eql(u8, word.name, "all")) std.enums.values(Property) else Style.propertiesOf(word.name);
        // What the element inherits is of no zoom of its own.
        for ([_]bool{ true, false }) |is_own| {
            if (is_own and !takes_own) continue;
            for (listing) |listed| {
                const property = Style.flowed(listed, flow);
                if (!Motions.isMoved(property) and property != .text_decoration_color) continue;
                const held = element.own.get(property);
                if ((takes_own and held != .inherit) != is_own) continue;
                try given.set(up.arena, property, if (is_own) held else element.valueOf(property, if (takes_own) .inherit else word.value, word));
            }
            if (!is_own) continue;
            // A side with no color of its own has that of the whole border.
            inline for (.{ "border_top_color", "border_right_color", "border_bottom_color", "border_left_color" }) |name| {
                if (@field(given, name) == null) @field(given, name) = element.own.border_color;
            }
            if (element.zoom != 1) try zooming.scaleStyle(up, &given, 1 / element.zoom);
        }
        if (up.failure) |err| return err;
        return .of(up.arena, &element.styles.rules, &given, element.ink());
    }

    pub fn ink(element: *const Element) Color {
        return element.up.own_color orelse element.up.color;
    }

    /// The value of `property` that `keyword` stands for in the place of that of
    /// `word`, one that is not the element's own.
    fn valueOf(element: *const Element, property: Property, keyword: Value, word: Word) Value {
        const rules = &element.styles.rules;
        const up = element.up;
        return switch (keyword) {
            .initial => word.initialOf(property, element.ink()),
            .inherit => if (property == .color) .{ .color = up.around.color } else Styles.inheritedByName(rules, property, up),
            .unset => element.valueOf(property, if (property.isInherited()) .inherit else .initial, word),
            .revert, .revert_layer, .revert_rule => reverted: {
                const ceiling: Rules.Rank = switch (keyword) {
                    .revert => Styles.lowest_author,
                    .revert_layer => rules.layerStart(word.layer.?),
                    // The declaration that wins is the one with `word`.
                    else => .highest,
                };
                if (Styles.winnerBelow(rules, element.entries, property, ceiling, null, up)) |below| {
                    const found = Styles.resolveFrom(rules, element.entries, property, below.rank, below.value, &Style.agent, up, element.ink()) orelse .inherit;
                    break :reverted if (found == .inherit) element.valueOf(property, .inherit, word) else found;
                }
                break :reverted element.valueOf(property, .unset, word);
            },
            else => unreachable,
        };
    }
};
