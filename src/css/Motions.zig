//! A run-time sheet's `@keyframes` rules and `transition` and `animation`
//! declarations, read once into `style.Keyframes`, `style.Transition` and
//! `style.Animation`, and their cascade for one element (css-animations-1
//! §3 and §4, css-transitions-1 §2). What the winners make is built once and
//! kept, so a steady frame allocates nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const classes = @import("classes.zig");
const Core = @import("../Window.zig");
const Index = @import("match/Index.zig");
const Input = @import("match/Input.zig");
const LinearPoints = @import("LinearPoints.zig");
const css_color = @import("color.zig");
const logical = @import("logical.zig");
const properties = @import("properties.zig");
const Customs = @import("cascade/Customs.zig");
const keyframe_words = @import("cascade/keyframe_words.zig");
const Measured = @import("cascade/Measured.zig");
const OwnMotions = @import("cascade/OwnMotions.zig");
const Resolver = @import("cascade/Resolver.zig");
const Rules = @import("cascade/Rules.zig");
const Style = @import("cascade/Style.zig");
const zooming = @import("cascade/zoom.zig");
const Sheet = @import("Sheet.zig");
const tokenizer = @import("tokenizer.zig");
const css_timelines = @import("timelines.zig");
const values = @import("values.zig");
const animation = @import("../animation.zig");
const geometry = @import("../geometry.zig");
const motion = @import("../motion.zig");
const space = @import("../space.zig");
const style = @import("../style.zig");
const deep = @import("../style/deep.zig");
const Side = style.Animatable.Side;
const tree = @import("tree.zig");
const Token = tokenizer.Token;
const Attachment = animation.timelines.Attachment;
const RangeName = animation.timelines.RangeName;
const Motions = @This();

/// The keyframes of the sheet's `@keyframes` rules that apply.
keyframes: []style.Keyframes,
frames: []style.Keyframe,
/// Every declaration of a longhand or a shorthand of motion that applies,
/// in the sheet's order, and the items of their lists. What `addOwn` read for
/// single elements stands after the `sheet_reads` of the sheet.
reads: std.ArrayList(Read),
items: std.ArrayList(Item),
sheet_reads: u32,
sheet_items: u32,
/// For each rule of the sheet, its reads in `reads`: those of its own
/// declarations and of the `nested_declarations` rules inside it.
runs: []const Sheet.Range,
/// Every declaration inside `@starting-style` that applies there, and for
/// each rule of the sheet, its own in `startings`, as `runs` holds reads.
startings: []const StartingRead,
starting_runs: []const Sheet.Range,
/// What the winners of an element's longhands and of its starting style
/// built, by the winners.
built: BuiltMap = .empty,
/// Each `Rare` that an element had, in whose place its keys name it.
rares: std.array_hash_map.Auto(Rare, void) = .empty,
/// Where a `@keyframes` rule stands inside `@media`, for each of
/// `keyframes` its rule, the gate around it and its layer's place, and
/// whether it applies now. Empty in any other sheet.
gated: []Gated = &.{},
/// `built` for the other sets of `gated` that applied before, by a hash of
/// which did.
built_before: std.hash_map.Auto(u64, BuiltMap) = .empty,
/// What `built` holds.
arena: std.heap.ArenaAllocator,
/// Where the points of each `linear()` easing are kept.
points: *LinearPoints,
/// The same of what `addOwn` read, and what `forgetOwn` took from it, which
/// elements point into until the restyle that follows.
own_arena: std.heap.ArenaAllocator.State = .init,
forgotten: std.heap.ArenaAllocator.State = .init,
/// The rule of each of `keyframes`.
keyframe_rules: []u32 = &.{},
/// Whether the sheet declares a longhand of `transition` or the shorthand.
has_transitions: bool = false,
/// Whether an animation may show the functions of an element's own transform.
shows_transforms: bool = false,
/// Whether a transition may move `transform`, which starts from the functions
/// an element had before its transition came.
moves_transforms: bool = false,
/// Whether an item of `transition-property` names a custom property, or
/// one of `transition-behavior` allows discrete motion, which may move
/// custom properties where the sheet registers none, or a keyframe declares
/// a custom property.
moves_customs: bool = false,
/// Whether the sheet declares `interpolate-size`, which the cascade then
/// hands down.
sets_sizes: bool = false,
/// Whether a declaration of `reads` sets a longhand to `inherit`, or waits
/// for the element it applies to.
asks_element: bool = false,
/// Whether `statesOf` answers a state for some rule of the sheet.
has_stated: bool = false,
/// Whether a rule for a user action state gives a color in a sheet in which some
/// mix in Oklab, so that a look may not do, as `statesOklab` says.
has_stated_oklab: bool = false,
/// Whether what `addOwn` read moves a custom property or a property of
/// `Stepped` where nothing did before, which the cascade then follows for
/// every element.
has_widened: bool = false,
/// Every declaration of a custom property inside a keyframe, and for each
/// of `keyframes`, its own in `custom_frames`, in the order of their
/// offsets.
custom_frames: []const CustomFrame = &.{},
custom_runs: []const Sheet.Range = &.{},
/// Every value of a property of `Stepped` that a keyframe declares, and for
/// each of `keyframes`, its own in `step_frames`, in the order of their
/// offsets.
step_frames: []const StepFrame = &.{},
step_runs: []const Sheet.Range = &.{},
/// For each rule of the sheet, what it does to the properties of `Stepped`.
/// Empty where no transition and no keyframes may move one.
stepping: []Stepping = &.{},
/// The transitions of the properties of `Stepped` that `built` names.
step_transitions: std.ArrayList(*const StepTransitions) = .empty,
/// The properties of `Stepped` that a rule sets, which are those that `all`
/// moves. Those that flip are among them only where a transition moves one.
set_steps: Stepped.Set = .empty,
/// Those of `Stepped.valued` that a rule, a transition or keyframes name, which
/// are what `cascade/value_motions.zig` keeps of an element.
value_steps: Stepped.Set = .empty,
flipping: Flipping = .none,
/// Which parts of `Rare` an element may have in this sheet.
rare_parts: Parts = .{},
/// What animations follow in place of the clock, and the timelines that
/// elements name.
timelines: css_timelines.Declarations,
/// Whether keyframes, a starting style or `transition-property` names a
/// flow-relative property, which is that of the element's flow.
follows_flow: bool = false,
/// Whether one of `keyframes` is in `waiting_rules`, or a starting style holds a
/// CSS-wide keyword.
waits: bool = false,
/// For each of `keyframes`, its rule, where it needs the element that runs it
/// for a value (`Rules.needsOfKeyframe`), its zoom or its flow, or `none`. Empty
/// where the sheet has no such rule.
waiting_rules: []const u32 = &.{},
/// The items of the animations of `built` whose keyframes hold such a value,
/// which `OwnKeyframes` reads for each element.
waiting: std.hash_map.Auto(*const style.Animation, Waiting) = .empty,
/// The declaration of each `Built.transform` whose functions need the element,
/// by the list with no function that stands for them.
waiting_transforms: std.hash_map.Auto(*const style.TransformList, u32) = .empty,

/// A longhand of `transition` or `animation`.
pub const Longhand = enum(u4) {
    transition_property,
    transition_duration,
    transition_timing_function,
    transition_delay,
    transition_behavior,
    animation_name,
    animation_duration,
    animation_timing_function,
    animation_delay,
    animation_iteration_count,
    animation_direction,
    animation_fill_mode,
    animation_play_state,
    /// `transform` itself, whose functions as declared a transition of the
    /// transform moves one by one. Read only in a sheet that declares a
    /// transition.
    transform,
    animation_composition,
    /// `interpolate-size`, which inherits: `Built.sizes` holds what the
    /// element itself declares, and the cascade hands it down.
    interpolate_size,
};

const longhand_count = @typeInfo(Longhand).@"enum".field_names.len;

/// What the shorthands `transition` and `animation` set.
const transition_longhands = [_]Longhand{ .transition_property, .transition_duration, .transition_timing_function, .transition_delay, .transition_behavior };
const animation_longhands = [_]Longhand{ .animation_name, .animation_duration, .animation_timing_function, .animation_delay, .animation_iteration_count, .animation_direction, .animation_fill_mode, .animation_play_state };

/// What one declaration sets: a list for each longhand it sets.
pub const Read = struct {
    /// Its index in `Sheet.declarations`.
    declaration: u32,
    important: bool,
    sets: std.EnumSet(Longhand),
    /// Those of `sets` that it sets to `inherit`, whose list is the initial
    /// value for an element with no parent.
    inherits: std.EnumSet(Longhand) = .empty,
    /// What its value needs of the element. Its lists are then empty, and
    /// `addOwn` reads it again.
    needs: Rules.Needs = .empty,
    lists: std.EnumArray(Longhand, Sheet.Range),
};

/// One item of a longhand's list.
pub const Item = union(enum) {
    properties: style.Animatable.Set,
    /// A size along an axis of the flow, such as `block-size` of
    /// `transition-property`, as the initial flow has it.
    axis: Style.Property,
    /// A custom property that `transition-property` names, as the sheet
    /// writes it.
    custom: []const u8,
    /// The properties of `Stepped` that one of `transition-property` sets, and
    /// what else it does.
    stepped: struct { moves: Stepped.Set, properties: style.Animatable.Set },
    /// Whether a transition moves a property whose values interpolate only
    /// discretely: `allow-discrete` of `transition-behavior`.
    allows_discrete: bool,
    time: std.Io.Duration,
    /// The duration of an animation that is as long as its timeline: `auto`
    /// of `animation-duration`.
    auto,
    easing: motion.Easing,
    /// An index into `keyframes`, or null for `none` or a name no rule has.
    keyframes: ?u32,
    count: f32,
    direction: motion.css.Direction,
    fill: motion.css.Fill,
    play_state: style.Animation.PlayState,
    /// The functions of a `transform`, those of `waiting_transforms` for a value
    /// that needs the element, or null for a keyword.
    transform: ?*const style.TransformList,
    composition: style.Animation.Composition,
    sizes: style.InterpolateSize,
};

/// For each longhand, the index into `reads` of its winning declaration,
/// or `none`.
pub const Winners = [longhand_count]u32;

const animatable_count = @typeInfo(style.Animatable).@"enum".field_names.len;

/// For each property of `style.Animatable`, and after them for each `Side`, the
/// index into `startings` of the declaration that gives the element's starting
/// style its value, or `none`. A property that has sides has none itself.
pub const StartingWinners = [animatable_count + @typeInfo(Side).@"enum".field_names.len]u32;

/// What an important declaration of an element holds against its animations
/// (css-cascade-5 §cascade-sort).
pub const Fixed = struct {
    /// The properties that have no sides, every part of which one sets.
    properties: style.Animatable.Set = .empty,
    sides: Side.Set = .empty,

    fn isEmpty(fixed: Fixed) bool {
        return fixed.properties.count() == 0 and fixed.sides.count() == 0;
    }
};

/// What one element's motions are built from.
pub const Key = struct {
    winners: Winners,
    /// The place in `rares` of what few elements have beside their winners, or
    /// `none`.
    rare: u32 = none,

    pub const Context = struct {
        pub fn hash(_: Context, key: Key) u64 {
            return std.hash.Wyhash.hash(key.rare, std.mem.asBytes(&key.winners));
        }

        /// Compares the winners as one vector of their known length, with no
        /// length check and no loop.
        pub fn eql(_: Context, a: Key, b: Key) bool {
            const Lanes = @Vector(longhand_count, u32);
            return a.rare == b.rare and @reduce(.And, @as(Lanes, a.winners) == @as(Lanes, b.winners));
        }
    };
};

/// What an element has beside its winners where it has a starting style, an
/// important declaration beside an animation, a timeline, a transition of the
/// color that it draws in, or a color that mixes in Oklab.
pub const Rare = struct {
    starting: StartingWinners = @splat(none),
    fixed: Fixed = .{},
    /// The properties that the element draws in its `color`, and that a
    /// transition of the color moves.
    inked: style.Animatable.Set = .empty,
    /// The properties whose colors it declares in a syntax that mixes in Oklab,
    /// where something moves it.
    oklab: style.Animatable.Set = .empty,
    /// What the element's animations follow, as
    /// `css_timelines.Declarations.followedBy` reads it, or `none` for the clock.
    timeline: u32 = none,
    /// The flow that the flow-relative declarations of `starting` and each
    /// `Item.axis` follow.
    flow: logical.Flow = .initial,
};

/// One declaration inside `@starting-style`: what it gives the style an
/// element's transitions start from.
pub const StartingRead = struct {
    /// Its index in `Sheet.declarations`.
    declaration: u32,
    important: bool,
    /// What it sets, as a keyframe holds it, or a stand-in where it waits.
    values: style.Keyframe,
    /// The place of its layer.
    layer: u32,
    /// Whether its value needs the element.
    waits: bool,
    /// Whether its sides are those of the initial flow, which the element's own
    /// turns.
    is_flowed: bool = false,
};

pub const none = std.math.maxInt(u32);

const BuiltMap = std.hash_map.Custom(Key, Built, Key.Context, std.hash_map.default_max_load_percentage);

/// Keyframes of a sheet that has some inside `@media`.
const Gated = struct { rule: u32, gate: u32, layer: u32, applies: bool };

/// Keyframes whose values need the element that runs them.
pub const Waiting = struct {
    /// Their rule in the sheet.
    rule: u32,
    fixed: Fixed,
};

/// What one element's winners make.
pub const Built = struct {
    transition: ?*const style.Transition = null,
    animation: ?*const style.Animation = null,
    /// The functions of the element's `transform` as declared, when its
    /// transition moves the transform, or a list of `waiting_transforms`.
    transform: ?*const style.TransformList = null,
    /// What `@starting-style` gives the element, when it has a transition.
    starting: ?*const animation.Starting = null,
    /// The items of its transition that move custom properties, in the
    /// order of its lists.
    customs: []const CustomTransition = &.{},
    /// The items of its animation whose keyframes declare custom properties
    /// or a property of `Stepped`, in the order of its lists.
    custom_animations: []const CustomAnimation = &.{},
    /// Its transitions of the properties of `Stepped`, in `step_transitions`.
    steps: StepIndex = .none,
    /// The `interpolate-size` the element declares, or null where it
    /// inherits it.
    sizes: ?style.InterpolateSize = null,
};

/// A declaration of a custom property inside a keyframe. `!important` ones
/// are ignored there (css-animations-1 §3).
pub const CustomFrame = struct {
    /// Where its keyframe stands, from 0 to 1, and in which range, as
    /// `style.Keyframe` has both.
    offset: f32,
    range: ?RangeName = null,
    /// The easing of its keyframe, or null for the animation's own.
    easing: ?motion.Easing,
    name: []const u8,
    /// The tokens of its value, which point into the sheet's source.
    value: []const Token,
};

/// The properties that no value of `style.Animatable` moves: the cascade computes
/// the element again from the value that each shows in each frame.
pub const Stepped = struct {
    pub const Set = std.EnumSet(Style.Property);

    /// Those that `cascade/float_shape_motions.zig` steps.
    pub const float_shape: Set = .initMany(&.{ .shape_outside, .shape_margin, .shape_image_threshold });
    /// Those that `cascade/value_motions.zig` steps.
    pub const plain: Set = of_plain: {
        @setEvalBranchQuota(20_000);
        var set: Set = .initMany(&.{
            .line_height,         .font_size_adjust,        .flex_grow,                 .flex_shrink,         .order,                   .z_index,
            .border_image_source, .border_image_slice,      .border_image_width,        .border_image_outset, .border_image_repeat,     .mask_border_source,
            .mask_border_slice,   .mask_border_width,       .mask_border_outset,        .mask_border_repeat,  .mask_border_mode,        .grid_template_columns,
            .grid_template_rows,  .grid_template_areas,     .grid_auto_columns,         .grid_auto_rows,      .grid_auto_flow,          .grid_lanes_direction,
            .grid_lanes_pack,     .fit_tolerance,           .grid_column_start,         .grid_column_end,     .grid_row_start,          .grid_row_end,
            .offset_path,         .offset_anchor,           .offset_position,           .letter_spacing,      .word_spacing,            .text_indent,
            .tab_size,            .text_underline_offset,   .text_decoration_thickness, .font_weight,         .font_style,              .font_stretch,
            .aspect_ratio,        .contain_intrinsic_width, .contain_intrinsic_height,  .column_width,        .column_count,            .orphans,
            .widows,              .border_spacing,          .vertical_align,            .perspective,         .clip,                    .mask_position,
            .column_height,       .object_view_box,         .baseline_shift,            .font_palette,        .font_variation_settings,
        });
        for (@typeInfo(classes.GapLonghands).@"struct".field_names) |name| set.insert(@field(Style.Property, name));
        break :of_plain set;
    };
    /// Those of which a motion shows one value or the other, for no value is
    /// between two (web-animations-1 §discrete). A transition moves one only where
    /// it has `allow-discrete` (css-transitions-2 §transition-behavior-property).
    pub const flips: Set = Set.initMany(&.{
        .display,                   .gradient,              .background_image,      .mask_image,               .float,                      .clear,
        .position,                  .box_sizing,            .overflow_x,            .overflow_y,               .direction,                  .reverse,
        .wrap,                      .align_main,            .align_cross,           .align_content,            .align_self,                 .grid_align_items,
        .justify_self,              .grid_justify_content,  .grid_align_content,    .justify_items,            .table_layout,               .column_fill,
        .column_wrap,               .column_span,           .break_before,          .break_after,              .break_inside,               .border_top_style,
        .border_right_style,        .border_bottom_style,   .border_left_style,     .background_repeat,        .background_clip,            .background_origin,
        .background_attachment,     .background_blend_mode, .mask_repeat,           .mask_clip,                .mask_origin,                .mask_mode,
        .mask_composite,            .blend,                 .isolation,             .object_fit,               .backface_visibility,        .transform_style,
        .transform_box,             .text_decoration_line,  .text_decoration_style, .overflow_clip_margin_top, .overflow_clip_margin_right, .overflow_clip_margin_bottom,
        .overflow_clip_margin_left,
    }).unionWith(anchoring).unionWith(texts).unionWith(fonts).unionWith(others);
    /// Those of `flips` that say how the lines of a text break and what stands
    /// beside its letters, which CSS inherits.
    const texts: Set = .initMany(&.{
        .white_space_collapse,     .text_wrap_mode,    .text_wrap_style, .overflow_wrap,       .word_break,             .line_break,         .hyphens,
        .text_align_last,          .text_justify,      .text_transform,  .hanging_punctuation, .text_autospace,         .ruby_position,      .ruby_align,
        .ruby_overhang,            .dominant_baseline, .text_box_edge,   .text_emphasis_style, .text_emphasis_position, .text_emphasis_skip, .text_underline_position,
        .text_decoration_skip_ink,
    });
    /// Those of `flips` that choose the font of a text and the features of it.
    const fonts: Set = .initMany(&.{
        .font_family,           .font_feature_settings,     .font_variant_ligatures,  .font_variant_caps,    .font_variant_numeric,
        .font_kerning,          .font_variant_east_asian,   .font_variant_position,   .font_variant_emoji,   .font_variant_alternates,
        .font_synthesis_weight, .font_synthesis_small_caps, .font_synthesis_position, .font_synthesis_style, .font_language_override,
    });
    /// Those of `flips` that say how a table and a picture look, what the pointer
    /// over an element is, and what a line aligns.
    const others: Set = .initMany(&.{ .border_collapse, .caption_side, .empty_cells, .image_rendering, .image_orientation, .cursor, .alignment_baseline, .baseline_source });
    /// Those of `others` that say how a picture looks.
    pub const looks: Set = .initMany(&.{ .image_rendering, .image_orientation });
    /// Those of `flips` that say what an element takes from its anchors.
    pub const anchoring: Set = of_anchors: {
        var set: Set = .empty;
        for (@typeInfo(Style.Anchoring).@"struct".field_names) |name| set.insert(@field(Style.Property, name));
        break :of_anchors set;
    };
    /// Those that `cascade/value_motions.zig` moves.
    pub const valued: Set = plain.unionWith(flips);
    /// Those of `valued` that CSS inherits.
    const inherited: Set = of_inherited: {
        @setEvalBranchQuota(20_000);
        var set: Set = .empty;
        var each = valued.iterator();
        while (each.next()) |property| if (property.isInherited()) set.insert(property);
        break :of_inherited set;
    };
    pub const all: Set = valued.unionWith(float_shape).unionWith(.initOne(.font_size));

    /// Those that the property `name` of CSS sets.
    pub fn setBy(name: []const u8) Set {
        var set: Set = .empty;
        var buffer: [64]u8 = undefined;
        if (name.len > buffer.len) return set;
        const lower = buffer[0..name.len];
        std.ascii.lowerString(lower, name);
        for (Style.propertiesOf(lower)) |property| set.insert(property);
        for (classes.gapLonghandsOf(lower)) |longhand| switch (longhand) {
            inline else => |tag| set.insert(@field(Style.Property, @tagName(tag))),
        };
        return set.intersectWith(all);
    }
};

/// What a rule does to the properties of `Stepped` of the elements it matches.
pub const Stepping = bitpack struct(u8) {
    /// Whether a transition or keyframes that it declares may move the font size
    /// or the shape of a float.
    font_size: bool = false,
    float_shape: bool = false,
    /// Whether a transition that it declares may move one of `Stepped.valued`,
    /// and whether keyframes may.
    values: bool = false,
    value_frames: bool = false,
    /// Whether an element that it matches may change one of `Stepped.valued`
    /// that a transition moves: it declares one, its transition names one, or
    /// that moves one that CSS inherits.
    changes_value: bool = false,
    /// Whether it is inside `@starting-style` and declares what the values of
    /// `Stepped` of an element that it matches start from.
    starts: bool = false,
    unused: u2 = 0,

    /// Whether it may move a property.
    pub fn moves(stepping: Stepping) bool {
        var moving = stepping;
        moving.changes_value = false;
        moving.starts = false;
        return moving != Stepping{};
    }

    /// Whether all that it may move are values that a transition names.
    pub fn movesValuesAlone(stepping: Stepping) bool {
        return stepping.values and !stepping.font_size and !stepping.float_shape and !stepping.value_frames;
    }

    pub fn with(a: Stepping, b: Stepping) Stepping {
        return @bitCast(@as(u8, @bitCast(a)) | @as(u8, @bitCast(b)));
    }

    /// Of a rule whose transition moves `transitioned` and whose keyframes set
    /// `framed`.
    fn of(transitioned: Moves, framed: Stepped.Set) Stepping {
        const moved = transitioned.all.unionWith(framed);
        return .{
            .font_size = moved.contains(.font_size),
            .float_shape = has(moved, Stepped.float_shape),
            .values = has(transitioned.all, Stepped.valued),
            .value_frames = has(framed, Stepped.valued),
            .changes_value = has(transitioned.named, Stepped.valued) or has(transitioned.all, Stepped.inherited),
        };
    }

    fn has(set: Stepped.Set, some: Stepped.Set) bool {
        return set.intersectWith(some).count() != 0;
    }
};

/// The properties of `Stepped` that a transition moves, and those of them that
/// it names.
const Moves = struct {
    all: Stepped.Set = .empty,
    named: Stepped.Set = .empty,
};

/// Which transitions of a sheet move one of `Stepped.flips`.
const Flipping = enum(u2) {
    none,
    /// Those that say so in the `transition` that names what they move.
    own,
    /// Any, since a declaration of `transition-behavior` alone may apply to it.
    any,

    /// In a sheet of `reads`, whose lists are in `items`.
    fn of(reads: []const Read, items: []const Item) Flipping {
        var flipping: Flipping = .none;
        var is_apart = false;
        for (reads) |*read| {
            if (!read.sets.contains(.transition_behavior)) continue;
            if (!read.sets.contains(.transition_property) or read.inherits.contains(.transition_behavior)) is_apart = true;
            for (behaviorsOf(read, items)) |item| if (item.allows_discrete) {
                flipping = if (read.sets.contains(.transition_property)) flipping.with(.own) else .any;
            };
        }
        return if (is_apart and flipping != .none) .any else flipping;
    }

    fn with(a: Flipping, b: Flipping) Flipping {
        return @fromBackingInt(@max(@backingInt(a), @backingInt(b)));
    }
};

/// The `transition-behavior` that `read` declares, or none.
fn behaviorsOf(read: *const Read, items: []const Item) []const Item {
    if (!read.sets.contains(.transition_behavior)) return &.{};
    const range = read.lists.get(.transition_behavior);
    return items[range.start..range.end];
}

/// A declaration of a property of `Stepped` inside a keyframe.
pub const StepFrame = struct {
    /// Where its keyframe stands, from 0 to 1, and in which range, as
    /// `style.Keyframe` has both.
    offset: f32,
    range: ?RangeName = null,
    /// The easing of its keyframe, or null for the animation's own.
    easing: ?motion.Easing,
    /// How its value goes with the one under it, or null for the animation's
    /// own.
    composition: ?style.Animation.Composition,
    property: Style.Property,
    /// What it computes to for each element, as `Rules.contextual_value`
    /// names it.
    value: u32,
};

/// What times the transition of one property of `Stepped`.
pub const StepTransition = struct {
    timing: motion.Timing,
    delay: std.Io.Duration,
    allows_discrete: bool,
};

/// The transitions of the properties of `Stepped` of an element.
pub const StepTransitions = struct {
    /// In the order of its lists.
    items: []const Moved = &.{},
    /// Every property that one of `items` moves, but for one that flips, which
    /// only an item that allows discrete motion moves.
    moves: Stepped.Set = .empty,

    pub const Moved = struct { moves: Stepped.Set, transition: StepTransition };

    /// The transition of `property`, that of the last item that moves it, or null
    /// for one that the element does not move.
    pub fn get(transitions: *const StepTransitions, property: Style.Property) ?*const StepTransition {
        if (!transitions.moves.contains(property)) return null;
        var i = transitions.items.len;
        while (true) {
            i -= 1;
            if (transitions.items[i].moves.contains(property)) return &transitions.items[i].transition;
        }
    }
};

/// An index into `step_transitions`.
const StepIndex = enum(u32) { none = std.math.maxInt(u32), _ };

/// An item of an element's animation whose keyframes declare custom
/// properties or a property of `Stepped`.
pub const CustomAnimation = struct {
    /// Its place in the element's `animation` list, which, with the name,
    /// tells it from another item.
    place: u32,
    /// The name of its keyframes.
    name: []const u8,
    /// The declarations of custom properties of its keyframes, in the order
    /// of their offsets.
    frames: []const CustomFrame,
    /// The properties of `Stepped` that its keyframes declare, in the same
    /// order.
    steps: []const StepFrame,
    timing: motion.css.Iterations,
    /// The easing of each keyframe that names none.
    easing: motion.Easing,
    /// The composition of each step that names none.
    composition: style.Animation.Composition,
    play_state: style.Animation.PlayState,
    /// What it follows in place of the clock.
    timeline: ?*const Attachment = null,
    /// Which animation of the element it is for `animation.Table.progressOn`.
    index: u8,
};

/// An item of an element's transition that moves custom properties.
pub const CustomTransition = struct {
    /// The custom property it moves, as the sheet names it, or null for
    /// `all`, which moves every one whose values interpolate, and with
    /// `allows_discrete` every one.
    name: ?[]const u8,
    timing: motion.Timing,
    delay: std.Io.Duration,
    allows_discrete: bool,

    /// The item of `list` that moves the custom property `name`, whose
    /// values interpolate when `is_typed`: the last one that names it or
    /// is `all`, as a later item of a transition wins for a property, or
    /// null when that one moves no value that interpolates only
    /// discretely.
    pub fn of(list: []const CustomTransition, name: []const u8, is_typed: bool) ?*const CustomTransition {
        var i = list.len;
        while (i > 0) {
            i -= 1;
            const item = &list[i];
            if (item.name) |named| if (!values.eqlCustomName(named, name)) continue;
            return if (is_typed or item.allows_discrete) item else null;
        }
        return null;
    }
};

/// Reads the keyframes and the motion declarations of `rules`, whose sheet
/// it keeps pointers into, so `rules` outlives it. The points of each
/// `linear()` go in `points`, which outlives the transitions they time.
pub fn init(gpa: Allocator, rules: *const Rules, points: *LinearPoints) Allocator.Error!Motions {
    var builder: Builder = .{ .gpa = gpa, .points = points, .sheet = &rules.sheet, .index = &rules.index, .skipped = rules.skipped, .layers = rules.layers, .starting_rules = &rules.starting_rules, .arena = .init(gpa), .has_zoom = rules.has_zoom, .contextual = rules.contextual };
    errdefer builder.deinitOutput();
    defer builder.keyframe_rules.deinit(gpa);
    try builder.readKeyframes();
    try builder.readDeclarations();
    try builder.readStarting();
    const frames = try builder.frames.toOwnedSlice(gpa);
    errdefer gpa.free(frames);
    // Each keyframes slices the frames, which may have moved.
    var offset: usize = 0;
    for (builder.keyframes.items) |*keyframes| {
        keyframes.frames = frames[offset..][0..keyframes.frames.len];
        offset += keyframes.frames.len;
    }
    const keyframes = try builder.keyframes.toOwnedSlice(gpa);
    errdefer gpa.free(keyframes);
    const startings = try builder.startings.toOwnedSlice(gpa);
    errdefer gpa.free(startings);
    const custom_frames = try builder.custom_frames.toOwnedSlice(gpa);
    errdefer gpa.free(custom_frames);
    const custom_runs = try builder.custom_runs.toOwnedSlice(gpa);
    errdefer gpa.free(custom_runs);
    const step_frames = try builder.step_frames.toOwnedSlice(gpa);
    errdefer gpa.free(step_frames);
    const step_runs = try builder.step_runs.toOwnedSlice(gpa);
    errdefer gpa.free(step_runs);
    const gated = try gatedOf(gpa, rules, builder.keyframe_rules.items);
    errdefer gpa.free(gated);
    const waiting_rules = try builder.waiting_rules.toOwnedSlice(gpa);
    errdefer gpa.free(waiting_rules);
    const keyframe_rules = try builder.keyframe_rules.toOwnedSlice(gpa);
    errdefer gpa.free(keyframe_rules);
    const reads = builder.reads.items;
    var timeline_declarations: css_timelines.Declarations = try .init(gpa, rules, reads, builder.runs);
    errdefer timeline_declarations.deinit(gpa);
    const flipping: Flipping = .of(reads, builder.items.items);
    const set_steps = rules.sets.intersectWith(if (flipping == .none) Stepped.all.differenceWith(Stepped.flips) else Stepped.all);
    const stepping = try steppingOf(gpa, rules, builder.runs, reads, builder.items.items, step_frames, set_steps, flipping);
    var value_steps = set_steps;
    for (step_frames) |frame| value_steps.insert(frame.property);
    for (reads) |*read| value_steps.setUnion(stepsIn(read, builder.items.items, set_steps, flipping).named);
    var motions: Motions = .{
        .keyframes = keyframes,
        .frames = frames,
        .reads = builder.reads,
        .items = builder.items,
        .sheet_reads = @intCast(reads.len),
        .sheet_items = @intCast(builder.items.items.len),
        .keyframe_rules = keyframe_rules,
        .runs = builder.runs,
        .startings = startings,
        .starting_runs = builder.starting_runs,
        .arena = builder.arena,
        .points = points,
        .has_transitions = builder.has_transitions,
        .shows_transforms = builder.shows_transforms,
        .moves_customs = builder.moves_customs or custom_frames.len != 0,
        .sets_sizes = builder.sets_sizes,
        .asks_element = for (reads) |read| {
            if (read.inherits.count() != 0 or read.needs.count() != 0) break true;
        } else timeline_declarations.asksElement(),
        .custom_frames = custom_frames,
        .custom_runs = custom_runs,
        .step_frames = step_frames,
        .step_runs = step_runs,
        .stepping = stepping,
        .set_steps = set_steps,
        .value_steps = value_steps.intersectWith(Stepped.valued),
        .flipping = flipping,
        .follows_flow = builder.follows_flow,
        .waits = waiting_rules.len != 0 or for (startings) |read| {
            if (read.waits) break true;
        } else false,
        .waiting_rules = waiting_rules,
        .waiting_transforms = builder.waiting_transforms,
        .gated = gated,
        .rare_parts = .{
            .starting = startings.len != 0,
            .animation = keyframes.len != 0 and for (rules.applications) |application| {
                if (application.is_important and isMoved(application.property)) break true;
            } else timeline_declarations.runs.len != 0,
            .inked = movesColorAlone(reads, builder.items.items) and rules.drawsInColor(),
            .axes = builder.names_axes,
            .oklab = css_color.holdsModern(rules.sheet.tokens, rules.sheet.source),
        },
        .timelines = timeline_declarations,
    };
    motions.has_stated = for (rules.index.entries, 0..) |entry, i| {
        if (entry.requires.count() != 0 and motions.isMotion(rules, @intCast(i))) break true;
    } else false;
    motions.has_stated_oklab = motions.rare_parts.oklab and motions.has_transitions and for (rules.index.entries, 0..) |entry, i| {
        if (entry.requires.count() == 0) continue;
        if (for (rules.applicationsOf(@intCast(i))) |application| {
            if (Colors.colorOf(application.property) != null) break true;
        } else false) break true;
    } else false;
    // A delay alone moves every property too.
    motions.moves_transforms = motions.mayTransition(.initOne(.transform)) or for (reads) |read| {
        if (read.sets.contains(.transition_delay) and !read.sets.contains(.transition_property)) break true;
    } else false;
    if (motions.waiting_transforms.count() != 0 and (motions.moves_transforms or motions.shows_transforms)) motions.waits = true;
    return motions;
}

/// The user action states that those of `entries` require whose rules say
/// how their element moves, which no look stands for.
pub fn statesOf(motions: *const Motions, rules: *const Rules, entries: []const u32) Input.States {
    var states: Input.States = .empty;
    for (entries) |entry| {
        const requires = rules.index.entries[entry].requires;
        if (requires.count() != 0 and motions.isMotion(rules, entry)) states = states.unionWith(requires);
    }
    return states;
}

/// Whether the rule of `entry` declares a longhand of motion, or an
/// important value, which takes its property from an animation
/// (css-cascade-5 §cascade-sort).
fn isMotion(motions: *const Motions, rules: *const Rules, entry: u32) bool {
    const rule = rules.index.entries[entry].rule;
    const run = motions.runs[rule];
    if (run.start != run.end or motions.timelines.declares(rule)) return true;
    if (!motions.rare_parts.animation) return false;
    return for (rules.applicationsOf(entry)) |application| {
        if (application.is_important and isMoved(application.property)) break true;
    } else false;
}

pub fn deinit(motions: *Motions, gpa: Allocator) void {
    gpa.free(motions.keyframes);
    gpa.free(motions.frames);
    motions.reads.deinit(gpa);
    motions.items.deinit(gpa);
    gpa.free(motions.keyframe_rules);
    gpa.free(motions.runs);
    gpa.free(motions.startings);
    gpa.free(motions.starting_runs);
    gpa.free(motions.custom_frames);
    gpa.free(motions.custom_runs);
    gpa.free(motions.step_frames);
    gpa.free(motions.step_runs);
    gpa.free(motions.stepping);
    motions.step_transitions.deinit(gpa);
    gpa.free(motions.waiting_rules);
    motions.waiting.deinit(gpa);
    motions.waiting_transforms.deinit(gpa);
    motions.timelines.deinit(gpa);
    motions.built.deinit(gpa);
    var before = motions.built_before.valueIterator();
    while (before.next()) |built| built.deinit(gpa);
    motions.built_before.deinit(gpa);
    motions.rares.deinit(gpa);
    gpa.free(motions.gated);
    motions.own_arena.promote(gpa).deinit();
    motions.forgotten.promote(gpa).deinit();
    motions.arena.deinit();
    motions.* = undefined;
}

/// The transition and the animation that the rules of `rules` whose index
/// entries are `entries` give the element they match, `subject`, which
/// ranks the entries of rules inside `@scope`. Inline, so that in a sheet
/// that declares no motion an element pays the test alone.
pub inline fn resolve(motions: *Motions, gpa: Allocator, rules: *const Rules, entries: []const u32, subject: ?*const Rules.Subject) Allocator.Error!Built {
    if (motions.reads.items.len == 0) return .{};
    return motions.resolveReads(gpa, rules, entries, subject);
}

noinline fn resolveReads(motions: *Motions, gpa: Allocator, rules: *const Rules, entries: []const u32, subject: ?*const Rules.Subject) Allocator.Error!Built {
    var key: Key = .{ .winners = @splat(none) };
    const winners = &key.winners;
    var ranks: [longhand_count]Rules.Rank = undefined;
    for (entries) |entry| {
        const rule = rules.index.entries[entry].rule;
        const run = motions.runs[rule];
        const entry_ranks = rules.ranksAt(entry, subject);
        for (motions.reads.items[run.start..run.end], run.start..) |read, r| {
            var rank = if (read.important) entry_ranks.important else entry_ranks.normal;
            rank.order = @intCast(@min(read.declaration, std.math.maxInt(u22)));
            var longhands = read.sets.iterator();
            while (longhands.next()) |longhand| {
                const at = @backingInt(longhand);
                if (winners[at] != none and rank.isBelow(ranks[at])) continue;
                winners[at] = @intCast(r);
                ranks[at] = rank;
            }
        }
    }
    if (motions.asks_element) try motions.settleWinners(gpa, rules, winners, subject);
    // An animation of the element moves the functions of its transform, and so
    // may a transition that comes later. An element in a sheet with neither
    // builds what its other winners make.
    const transform = &winners[@backingInt(Longhand.transform)];
    if (transform.* != none and !motions.moves_transforms and !(motions.shows_transforms and winners[@backingInt(Longhand.animation_name)] != none)) transform.* = none;
    if (motions.rare_parts != Parts{}) key.rare = try motions.rareOf(gpa, rules, entries, subject, winners);
    const found = try motions.built.getOrPut(gpa, key);
    if (!found.found_existing) {
        errdefer _ = motions.built.remove(key);
        found.value_ptr.* = try motions.build(gpa, key);
    }
    return found.value_ptr.*;
}

/// The parts of `Rare`.
const Parts = bitpack struct(u5) {
    /// A starting style, which only a transition starts from.
    starting: bool = false,
    /// What `weighAnimation` reads: an important declaration of a property that
    /// keyframes may move, which holds against them, or an `animation-timeline`.
    animation: bool = false,
    /// What `inkedBy` finds: a transition of `color` and not of every property,
    /// in a sheet where an element may draw in its color.
    inked: bool = false,
    /// The flow of an item of `transition-property` that is an `Item.axis`.
    axes: bool = false,
    /// What `oklabBy` finds: a color in a syntax that mixes in Oklab.
    oklab: bool = false,
};

/// The place in `rares` of what `entries` give the element `subject`, whose
/// longhands are `winners`, or `none` where they give nothing.
noinline fn rareOf(motions: *Motions, gpa: Allocator, rules: *const Rules, entries: []const u32, subject: ?*const Rules.Subject, winners: *const Winners) Allocator.Error!u32 {
    const has_animation = winners[@backingInt(Longhand.animation_name)] != none;
    const has_property = winners[@backingInt(Longhand.transition_property)] != none;
    var parts = motions.rare_parts;
    parts.starting = parts.starting and hasTransition(winners.*);
    parts.animation = parts.animation and has_animation;
    parts.inked = parts.inked and has_property;
    parts.axes = parts.axes and has_property;
    parts.oklab = parts.oklab and (has_animation or hasTransition(winners.*));
    if (parts == Parts{}) return none;
    const flow: logical.Flow = if (subject) |element| element.flow else .initial;
    var rare: Rare = .{};
    var has_any = false;
    if (parts.starting and motions.startingWinners(rules, entries, subject, &rare.starting)) {
        rare.flow = flow;
        has_any = true;
    }
    if (parts.animation) {
        rare.fixed = fixedBy(rules, entries, flow);
        rare.timeline = try motions.timelines.followedOf(gpa, rules, entries, subject);
        if (!rare.fixed.isEmpty() or rare.timeline != none) has_any = true;
    }
    if (parts.inked) {
        rare.inked = inkedBy(rules, entries, subject);
        if (rare.inked.count() != 0) has_any = true;
    }
    if (parts.axes and flow.mode.isVertical()) {
        rare.flow = flow;
        has_any = true;
    }
    if (parts.oklab) {
        rare.oklab = try oklabBy(rules, entries, subject);
        if (rare.oklab.count() != 0) has_any = true;
    }
    return if (has_any) @intCast((try motions.rares.getOrPut(gpa, rare)).index) else none;
}

/// Puts in the place of each of `winners` that waits for the element
/// `subject` what it computes to there, and in the place of one that says
/// `inherit` the declaration that gives the longhand to the element's parent,
/// or `none` where none does, which leaves the initial value (css-cascade-5
/// §inheriting). Out of line, as few sheets have either.
noinline fn settleWinners(motions: *Motions, gpa: Allocator, rules: *const Rules, winners: *Winners, subject: ?*const Rules.Subject) Allocator.Error!void {
    for (winners, 0..) |*winner, at| {
        if (winner.* == none) continue;
        const known = subject orelse {
            if (motions.reads.items[winner.*].needs.count() != 0) winner.* = none;
            continue;
        };
        const longhand: Longhand = @fromBackingInt(@intCast(at));
        var element = known.element;
        while (true) {
            if (motions.reads.items[winner.*].needs.count() != 0) winner.* = try OwnMotions.read(gpa, known.core, element, winner.*);
            if (!motions.reads.items[winner.*].inherits.contains(longhand)) break;
            winner.* = none;
            element = tree.parent(known.core, element) orelse break;
            winner.* = motions.winnerOf(rules, longhand, &.{ .core = known.core, .element = element });
            if (winner.* == none) break;
        }
    }
}

/// Reads the one declaration of the sheet `source` as what declaration `read`
/// computes to for an element, or as `unset` where `source` is null, for one
/// that is invalid at computed-value time (css-variables-1
/// §invalid-at-computed-value-time). Returns its index in `reads`, which holds
/// until `forgetOwn`.
pub fn addOwn(motions: *Motions, gpa: Allocator, rules: *const Rules, read: u32, source: ?[:0]const u8) Allocator.Error!u32 {
    var sheet = try Sheet.parseRecovering(gpa, source orelse "");
    defer sheet.deinit(gpa);
    var builder: Builder = .{
        .gpa = gpa,
        .points = motions.points,
        .sheet = &sheet,
        .index = &rules.index,
        .skipped = &.{},
        .layers = rules.layers,
        .starting_rules = &rules.starting_rules,
        .arena = motions.own_arena.promote(gpa),
        .keyframes = .fromOwnedSlice(motions.keyframes),
        .keyframe_rules = .fromOwnedSlice(motions.keyframe_rules),
        .reads = motions.reads,
        .items = motions.items,
        .keeps_names = true,
    };
    defer {
        motions.own_arena = builder.arena.state;
        motions.reads = builder.reads;
        motions.items = builder.items;
    }
    const waiting = builder.reads.items[read];
    var own: Read = .{ .declaration = waiting.declaration, .important = waiting.important, .sets = .empty, .lists = .initFill(.empty) };
    const mark = builder.items.items.len;
    const kind = Builder.shorthandOf(rules.sheet.propertyName(rules.sheet.declarations[waiting.declaration])).?;
    if (sheet.declarations.len != 1 or !try builder.readValue(kind, sheet.declarations[0].value, &own)) {
        builder.items.shrinkRetainingCapacity(mark);
        var longhands = waiting.sets.iterator();
        while (longhands.next()) |longhand| try builder.setUnset(&own, longhand);
    }
    try builder.reads.append(gpa, own);
    const made = builder.reads.items[builder.reads.items.len - 1 ..];
    if (builder.moves_customs and !motions.moves_customs) {
        motions.moves_customs = true;
        motions.has_widened = true;
    }
    if (rules.drawsInColor() and movesColorAlone(made, builder.items.items)) motions.rare_parts.inked = true;
    if (builder.names_axes) motions.rare_parts.axes = true;
    const flipping = motions.flipping.with(.of(made, builder.items.items));
    if (flipping != motions.flipping) try motions.widenFlipping(gpa, rules, builder.items.items, flipping);
    const moves = stepsIn(&own, builder.items.items, motions.set_steps, flipping);
    const steps: Stepping = .of(moves, .empty);
    if (steps.moves()) try motions.widenStepping(gpa, rules, read, steps);
    const named_values = moves.named.intersectWith(Stepped.valued);
    if (!named_values.subsetOf(motions.value_steps)) {
        motions.value_steps.setUnion(named_values);
        motions.has_widened = true;
    }
    return @intCast(builder.reads.items.len - 1);
}

/// Has the transitions of the sheet, whose lists are in `items`, flip what
/// `flipping` says.
fn widenFlipping(motions: *Motions, gpa: Allocator, rules: *const Rules, items: []const Item, flipping: Flipping) Allocator.Error!void {
    motions.set_steps.setUnion(rules.sets.intersectWith(Stepped.flips));
    motions.value_steps.setUnion(motions.set_steps.intersectWith(Stepped.flips));
    const stepping = try steppingOf(gpa, rules, motions.runs, motions.reads.items[0..motions.sheet_reads], items, motions.step_frames, motions.set_steps, flipping);
    if (stepping.len != 0) for (stepping, motions.stepping) |*moved, before| {
        moved.* = moved.with(before);
    };
    if (motions.stepping.len == 0 or stepping.len != 0) {
        gpa.free(motions.stepping);
        motions.stepping = stepping;
    }
    motions.flipping = flipping;
    motions.has_widened = true;
}

/// Has `stepping` say of each rule that holds the declaration `read` that it
/// may move `steps`.
fn widenStepping(motions: *Motions, gpa: Allocator, rules: *const Rules, read: u32, steps: Stepping) Allocator.Error!void {
    if (motions.stepping.len == 0) {
        const stepping = try gpa.alloc(Stepping, motions.runs.len);
        for (stepping, 0..) |*moved, r| moved.* = stillOf(rules, r, motions.set_steps);
        motions.stepping = stepping;
    }
    for (motions.runs, motions.stepping) |run, *moved| {
        if (read < run.start or read >= run.end or moved.with(steps) == moved.*) continue;
        moved.* = moved.with(steps);
        motions.has_widened = true;
    }
}

/// Forgets what `addOwn` read and what was built from it. What the last call
/// forgot is freed.
pub fn forgetOwn(motions: *Motions, gpa: Allocator) void {
    motions.dropOwn(&motions.built);
    var before = motions.built_before.valueIterator();
    while (before.next()) |built| motions.dropOwn(built);
    motions.reads.shrinkRetainingCapacity(motions.sheet_reads);
    motions.items.shrinkRetainingCapacity(motions.sheet_items);
    motions.forgotten.promote(gpa).deinit();
    motions.forgotten = motions.own_arena;
    motions.own_arena = .init;
}

/// Takes out of `built` what was built from a declaration that `addOwn` read.
fn dropOwn(motions: *Motions, built: *BuiltMap) void {
    var entries = built.iterator();
    while (entries.next()) |entry| {
        if (!motions.isOwn(&entry.key_ptr.winners)) continue;
        var at = entry.value_ptr.animation;
        while (at) |item| : (at = item.next) _ = motions.waiting.remove(item);
        built.removeByPtr(entry.key_ptr);
    }
}

/// Whether one of `winners` was read for a single element.
fn isOwn(motions: *const Motions, winners: *const Winners) bool {
    return for (winners) |winner| {
        if (winner != none and winner >= motions.sheet_reads) break true;
    } else false;
}

/// The index in `reads` of the declaration that gives `longhand` to the
/// element `subject`, or `none`.
fn winnerOf(motions: *const Motions, rules: *const Rules, longhand: Longhand, subject: *const Rules.Subject) u32 {
    const styles = subject.core.styles orelse return none;
    var winner: u32 = none;
    var highest: Rules.Rank = undefined;
    for (styles.matched.rulesOf(subject.element)) |entry| {
        if (!styles.isApplying(subject.core, subject.element, entry)) continue;
        const ranks = rules.ranksAt(entry, subject);
        const run = motions.runs[rules.index.entries[entry].rule];
        for (motions.reads.items[run.start..run.end], run.start..) |read, r| {
            if (!read.sets.contains(longhand)) continue;
            var rank = if (read.important) ranks.important else ranks.normal;
            rank.order = @intCast(@min(read.declaration, std.math.maxInt(u22)));
            if (winner != none and rank.isBelow(highest)) continue;
            winner = @intCast(r);
            highest = rank;
        }
    }
    return winner;
}

/// Reads the one `@keyframes` rule of the sheet `source` into `arena` as the
/// keyframes of `item`, which the rule stands in the place of, with their
/// lengths times `zoom`, the sides of their flow-relative properties as `flow`
/// has them, and without what `fixed` holds. `element` is the one that runs
/// them, where they hold a CSS-wide keyword.
pub fn readKeyframesOf(motions: *const Motions, gpa: Allocator, arena: *std.heap.ArenaAllocator, rules: *const Rules, source: [:0]const u8, item: *const style.Animation, current: ?geometry.Color, zoom: f32, flow: logical.Flow, fixed: Fixed, element: ?*const keyframe_words.Element) Allocator.Error!*const style.Keyframes {
    var sheet = try Sheet.parseRecovering(gpa, source);
    defer sheet.deinit(gpa);
    var builder: Builder = .{ .gpa = gpa, .points = motions.points, .sheet = &sheet, .index = &rules.index, .skipped = &.{}, .layers = rules.layers, .starting_rules = &rules.starting_rules, .arena = arena.*, .current = current, .flow = flow, .element = element };
    defer {
        arena.* = builder.arena;
        builder.arena = .init(gpa);
        builder.deinitOutput();
        builder.keyframe_rules.deinit(gpa);
    }
    try builder.readKeyframes();
    const kept = builder.arena.allocator();
    const keyframes = try kept.create(style.Keyframes);
    const frames = try kept.dupe(style.Keyframe, attachedFrames(style.Keyframe, builder.frames.items, item.timeline != null));
    if (zoom != 1) for (frames) |*frame| try zooming.scaleKeyframe(kept, frame, zoom);
    keyframes.* = .{ .name = item.keyframes.name, .frames = frames };
    return heldKeyframes(kept, try timedKeyframes(kept, keyframes, item.duration), fixed);
}

/// What `Motions.gated` is for the keyframes of the rules `keyframe_rules`,
/// while every `@media` rule is shut.
fn gatedOf(gpa: Allocator, rules: *const Rules, keyframe_rules: []const u32) Allocator.Error![]Gated {
    const gates = &rules.gates;
    if (!gates.has_media) return &.{};
    const gated = try gpa.alloc(Gated, keyframe_rules.len);
    var is_any_shut = false;
    for (gated, keyframe_rules) |*slot, r| {
        const gate = gates.of_rule[r];
        slot.* = .{ .rule = r, .gate = gate, .layer = rules.layers[r], .applies = Rules.isMediaOpen(gates, &.{}, gate) };
        if (!slot.applies) is_any_shut = true;
    }
    if (is_any_shut) return gated;
    gpa.free(gated);
    return &.{};
}

/// Finds which `@keyframes` rules inside `@media` apply while `media_open`
/// says which gates are open. Returns whether other ones apply than before,
/// after which every element's motions are to be resolved again.
pub fn followMedia(motions: *Motions, gpa: Allocator, rules: *const Rules, media_open: []const bool) bool {
    var is_changed = false;
    const before = motions.appliedHash();
    for (motions.gated) |*gated| {
        const applies = Rules.isMediaOpen(&rules.gates, media_open, gated.gate);
        if (applies != gated.applies) is_changed = true;
        gated.applies = applies;
        gated.layer = rules.layers[gated.rule];
    }
    if (!is_changed) return false;
    // With no room to keep what was built, it is built again.
    motions.built_before.ensureUnusedCapacity(gpa, 1) catch {
        motions.built.clearRetainingCapacity();
        return true;
    };
    const was = motions.built;
    motions.built = if (motions.built_before.fetchRemove(motions.appliedHash())) |kept| kept.value else .empty;
    motions.built_before.putAssumeCapacity(before, was);
    return true;
}

/// A hash of which of `gated` apply.
fn appliedHash(motions: *const Motions) u64 {
    var hasher: std.hash.Wyhash = .init(0);
    for (motions.gated) |gated| hasher.update(&.{@intFromBool(gated.applies)});
    return hasher.final();
}

/// The keyframes that `keyframes[index]` names: of the rules of its name
/// that apply, the last one of the last layer (css-animations-1 §keyframes),
/// or null where none applies.
fn appliedKeyframes(motions: *const Motions, index: u32) ?u32 {
    if (motions.gated.len == 0) return index;
    var found: ?u32 = null;
    for (motions.keyframes, motions.gated, 0..) |keyframes, gated, i| {
        if (!gated.applies or !values.eqlCustomName(keyframes.name, motions.keyframes[index].name)) continue;
        if (found) |earlier| if (gated.layer < motions.gated[earlier].layer) continue;
        found = @intCast(i);
    }
    return found;
}

/// Whether a transition or keyframes may move one of `moved`. One whose
/// property another rule may name, or whose value needs the element, may move
/// them all.
pub fn mayMove(motions: *const Motions, moved: style.Animatable.Set) bool {
    if (moved.count() == 0) return false;
    for (motions.keyframes) |*keyframes| {
        if (keyframes.properties().intersectWith(moved).count() != 0) return true;
    }
    return motions.mayTransition(moved);
}

/// Whether a transition may move every property, and so each custom one that the
/// sheet registers.
pub fn mayTransitionAll(motions: *const Motions) bool {
    for (motions.runs) |run| {
        const reads = motions.reads.items[run.start..run.end];
        if (mayMoveAny(reads)) return true;
        for (reads) |*read| for (motions.namesOf(read)) |item| {
            if (isEvery(item)) return true;
        };
    }
    return false;
}

/// Whether the rule of `reads` gives a transition its time and leaves it to
/// another rule or to the element what that moves.
fn mayMoveAny(reads: []const Read) bool {
    var sets: std.EnumSet(Longhand) = .empty;
    for (reads) |*read| {
        if (read.sets.contains(.transition_property) and !read.needs.eql(.empty)) return true;
        sets.setUnion(read.sets);
    }
    return !sets.contains(.transition_property) and (sets.contains(.transition_duration) or sets.contains(.transition_delay));
}

/// The items of `transition-property` that `read` gives.
fn namesOf(motions: *const Motions, read: *const Read) []const Item {
    if (!read.sets.contains(.transition_property)) return &.{};
    const range = read.lists.get(.transition_property);
    return motions.items.items[range.start..range.end];
}

/// `mayMove` for the transitions alone.
fn mayTransition(motions: *const Motions, moved: style.Animatable.Set) bool {
    for (motions.runs) |run| {
        const reads = motions.reads.items[run.start..run.end];
        if (mayMoveAny(reads)) return true;
        for (reads) |*read| for (motions.namesOf(read)) |item| switch (item) {
            .properties => |set| if (set.intersectWith(moved).count() != 0) return true,
            .axis => |size| for ([_]logical.Flow{ .initial, .{ .mode = .vertical_rl } }) |flow| {
                if (moved.contains(animatableOf(Style.flowed(size, flow)).?)) return true;
            },
            else => {},
        };
    }
    return false;
}

/// Whether an item of a `transition-property` among `reads`, whose lists
/// are in `items`, moves `color` and not every property.
fn movesColorAlone(reads: []const Read, items: []const Item) bool {
    for (reads) |read| {
        if (!read.sets.contains(.transition_property)) continue;
        const range = read.lists.get(.transition_property);
        for (items[range.start..range.end]) |item| switch (item) {
            .properties => |set| if (set.contains(.color) and !set.eql(.full)) return true,
            else => {},
        };
    }
    return false;
}

/// What `Motions.stepping` holds for a sheet of `rules`, whose rules hold `runs`
/// of `reads`, with the lists in `items`: for each rule, what a transition names,
/// or every property where the sheet sets it, and what `frames` declare where it
/// names an animation. One that inherits either may move all of them.
fn steppingOf(gpa: Allocator, rules: *const Rules, runs: []const Sheet.Range, reads: []const Read, items: []const Item, frames: []const StepFrame, set_steps: Stepped.Set, flipping: Flipping) Allocator.Error![]Stepping {
    var framed: Stepped.Set = .empty;
    for (frames) |frame| framed.insert(frame.property);
    const stepping = try gpa.alloc(Stepping, runs.len);
    var has_any = false;
    for (stepping, runs, 0..) |*moved, run, r| {
        moved.* = stillOf(rules, r, set_steps);
        for (reads[run.start..run.end]) |*read| {
            moved.* = moved.with(.of(stepsIn(read, items, set_steps, flipping), if (read.sets.contains(.animation_name)) framed else .empty));
        }
        if (moved.moves()) has_any = true;
    }
    if (has_any) return stepping;
    gpa.free(stepping);
    return &.{};
}

/// What rule `r` of a sheet that sets `set_steps` does besides moving something.
fn stillOf(rules: *const Rules, r: usize, set_steps: Stepped.Set) Stepping {
    return .{ .changes_value = setsValue(rules, r, set_steps), .starts = startsValue(rules, r) };
}

/// Whether rule `r` is inside `@starting-style` and declares something that a
/// value of `Stepped` may start from: one of them, or what one may measure or name.
fn startsValue(rules: *const Rules, r: usize) bool {
    if (rules.starting_runs.len == 0 or !rules.starting_rules.isSet(r)) return false;
    if (rules.starting_custom_runs[r].len() != 0) return true;
    const run = rules.starting_runs[r];
    return for (rules.applications[run.start..run.end]) |application| {
        if (application.property == .color or !isMoved(application.property)) break true;
    } else false;
}

/// Whether rule `r` declares one of `Stepped.valued` that is in `set_steps`.
fn setsValue(rules: *const Rules, r: usize, set_steps: Stepped.Set) bool {
    const values_set = set_steps.intersectWith(Stepped.valued);
    const run = rules.runs[r];
    return for (rules.applications[run.start..run.end]) |application| {
        if (values_set.contains(application.property)) break true;
    } else false;
}

/// The properties of `Stepped` that the transition that `read` declares, with
/// its lists in `items`, may move in a sheet of `flipping`, of which `all` moves
/// `set_steps`.
fn stepsIn(read: *const Read, items: []const Item, set_steps: Stepped.Set, flipping: Flipping) Moves {
    if (read.inherits.contains(.transition_property)) return .{ .all = set_steps, .named = set_steps };
    // A transition that names no property moves every one.
    if (!read.sets.contains(.transition_property)) {
        if (!read.sets.contains(.transition_duration)) return .{};
        return .{ .all = if (flipping == .any) set_steps else set_steps.differenceWith(Stepped.flips) };
    }
    const range = read.lists.get(.transition_property);
    const behaviors = behaviorsOf(read, items);
    var moves: Moves = .{};
    for (items[range.start..range.end], 0..) |item, i| {
        var moved = steppedBy(item, set_steps);
        const has_flips = flipping == .any or (behaviors.len != 0 and behaviors[i % behaviors.len].allows_discrete);
        if (!has_flips) moved = moved.differenceWith(Stepped.flips);
        moves.all.setUnion(moved);
        if (item == .stepped) moves.named.setUnion(moved);
    }
    return moves;
}

/// The properties of `Stepped` that `item` of a `transition-property` moves in a
/// sheet that sets `set_steps`. The lines in the gaps that name no color go with
/// `color`.
fn steppedBy(item: Item, set_steps: Stepped.Set) Stepped.Set {
    return switch (item) {
        .stepped => |named| named.moves,
        .properties => |set| if (isEvery(item)) set_steps else if (set.contains(.color) and set_steps.contains(.gap_ink)) .initOne(.gap_ink) else .empty,
        else => .empty,
    };
}

/// Whether `item` of a `transition-property` is `all`.
fn isEvery(item: Item) bool {
    return item == .properties and item.properties.eql(.full);
}

/// Whether a rule among `entries` may move a property of `Stepped` of the
/// element they match.
pub fn movesStepped(motions: *const Motions, rules: *const Rules, entries: []const u32) bool {
    if (motions.stepping.len == 0) return false;
    return for (entries) |entry| {
        if (motions.stepping[rules.index.entries[entry].rule].moves()) break true;
    } else false;
}

/// The transitions of the properties of `Stepped` that `built` holds.
pub fn stepTransitionsOf(motions: *const Motions, built: *const Built) *const StepTransitions {
    return if (built.steps == .none) &.{} else motions.step_transitions.items[@backingInt(built.steps)];
}

/// What the rules among `entries` do to the properties of `Stepped` of the
/// element that they match.
pub fn steppingBy(motions: *const Motions, rules: *const Rules, entries: []const u32) Stepping {
    var stepping: Stepping = .{};
    if (motions.stepping.len == 0) return stepping;
    for (entries) |entry| stepping = stepping.with(motions.stepping[rules.index.entries[entry].rule]);
    return stepping;
}

/// What the important declarations of `entries` hold against the animations of
/// an element whose flow is `flow`: each side by itself, and a property that has
/// none where they set its every part.
noinline fn fixedBy(rules: *const Rules, entries: []const u32, flow: logical.Flow) Fixed {
    var important: std.EnumSet(Style.Property) = .empty;
    for (entries) |entry| {
        for (rules.applicationsOf(entry)) |application| if (application.is_important) important.insert(application.flowing(flow, .initial)[0]);
    }
    var fixed: Fixed = .{};
    var moving: style.Animatable.Set = .empty;
    for (std.enums.values(Style.Property)) |property| {
        const is_important = important.contains(property);
        const sides = sidesOf(property);
        if (sides.count() != 0) {
            if (is_important) fixed.sides.setUnion(sides);
            continue;
        }
        const animatable = animatableOf(property) orelse continue;
        (if (is_important) &fixed.properties else &moving).insert(animatable);
    }
    fixed.properties = fixed.properties.differenceWith(moving);
    return fixed;
}

/// The properties that `entries` give `currentcolor`. It computes to itself,
/// so a change of `color` moves them with it and no transition of theirs
/// does (css-color-4 §resolving-other-colors).
noinline fn inkedBy(rules: *const Rules, entries: []const u32, subject: ?*const Rules.Subject) style.Animatable.Set {
    const Winner = struct { rank: Rules.Rank, value: u32 };
    const colored = [_]Style.Property{ .background, .border_color, .border_top_color, .border_right_color, .border_bottom_color, .border_left_color };
    var winners: [colored.len]?Winner = @splat(null);
    var has_border = false;
    // The last of the outline's color and of the shadows in the cascade.
    var outline: ?Winner = null;
    var shadow: ?Winner = null;
    for (entries) |entry| {
        const ranks = rules.ranksAt(entry, subject);
        for (rules.applicationsOf(entry)) |application| {
            if (application.property == .border_widths or application.property.whole() == .border_widths) has_border = true;
            const rank = ranks.of(application);
            const later: ?*?Winner = switch (application.property) {
                .outline_color => &outline,
                .shadow => &shadow,
                else => null,
            };
            if (later) |held| {
                if (held.* == null or !rank.isBelow(held.*.?.rank)) held.* = .{ .rank = rank, .value = application.value };
                continue;
            }
            const at = std.mem.findScalar(Style.Property, &colored, application.property) orelse continue;
            if (winners[at]) |winner| if (rank.isBelow(winner.rank)) continue;
            winners[at] = .{ .rank = rank, .value = application.value };
        }
    }
    var inked: style.Animatable.Set = .empty;
    if (winners[0]) |winner| if (rules.isCurrentBackground(winner.rank, winner.value)) inked.insert(.background);
    if (has_border) {
        const is_current = for (winners[1..]) |found| {
            const winner = found orelse continue;
            if (!rules.isCurrent(winner.rank, winner.value)) break false;
        } else true;
        if (is_current) inked.insert(.border_color);
    }
    if (outline) |winner| if (rules.isCurrent(winner.rank, winner.value)) inked.insert(.outline_color);
    if (shadow) |winner| if (rules.holdsCurrent(winner.rank, winner.value)) inked.insert(.shadow);
    return inked;
}

/// The last application of each color in the cascade.
const Colors = struct {
    winners: std.EnumMap(style.Animatable, Winner) = .{},

    const Winner = struct { rank: Rules.Rank, value: u32 };

    /// Those of `entries` in the user action states `states`.
    fn of(rules: *const Rules, entries: []const u32, states: Input.States, subject: ?*const Rules.Subject) Colors {
        var colors: Colors = .{};
        for (entries) |entry| {
            if (!rules.index.entries[entry].requires.subsetOf(states)) continue;
            const ranks = rules.ranksAt(entry, subject);
            for (rules.applicationsOf(entry)) |application| {
                const property = colorOf(application.property) orelse continue;
                const rank = ranks.of(application);
                if (colors.winners.get(property)) |winner| if (rank.isBelow(winner.rank)) continue;
                colors.winners.put(property, .{ .rank = rank, .value = application.value });
            }
        }
        return colors;
    }

    fn colorOf(property: Style.Property) ?style.Animatable {
        const moved: style.Animatable = if (property == .text_decoration_color) .text_decoration_color else animatableOf(property) orelse return null;
        return if (style.Animatable.colored.contains(moved)) moved else null;
    }
};

/// The properties that `entries`, which apply to `subject`, give a color in a
/// syntax that mixes in Oklab (css-color-4 §12.1).
noinline fn oklabBy(rules: *const Rules, entries: []const u32, subject: ?*const Rules.Subject) Allocator.Error!style.Animatable.Set {
    var colors: Colors = .of(rules, entries, .full, subject);
    const customs: Customs.Map = if (subject) |known| known.core.styles.?.customsOf(known.element) else .empty;
    var oklab: style.Animatable.Set = .empty;
    var each = colors.winners.iterator();
    while (each.next()) |found| if (try isModern(rules, found.value.*, customs, subject)) oklab.insert(found.key);
    return oklab;
}

/// Whether one of `entries` for a user action state gives `subject`, an element
/// with a transition and the custom properties `customs`, a color that mixes in
/// Oklab over one that does not, or the other way round.
pub noinline fn statesOklab(motions: *const Motions, rules: *const Rules, entries: []const u32, customs: Customs.Map, subject: *const Rules.Subject) Allocator.Error!bool {
    const has_transition = for (entries) |entry| {
        const run = motions.runs[rules.index.entries[entry].rule];
        const moves = for (motions.reads.items[run.start..run.end]) |read| {
            if (read.sets.contains(.transition_duration)) break true;
        } else false;
        if (moves) break true;
    } else false;
    if (!has_transition) return false;
    const rest: Colors = .of(rules, entries, .empty, subject);
    for (entries) |entry| {
        if (rules.index.entries[entry].requires.count() == 0) continue;
        const ranks = rules.ranksAt(entry, subject);
        for (rules.applicationsOf(entry)) |application| {
            const own = rest.winners.get(Colors.colorOf(application.property) orelse continue);
            const is_modern = try isModern(rules, .{ .rank = ranks.of(application), .value = application.value }, customs, subject);
            if (is_modern != (own != null and try isModern(rules, own.?, customs, subject))) return true;
        }
    }
    return false;
}

/// Whether `color` is written in such a syntax, once what `customs` holds for
/// `subject` is in place.
fn isModern(rules: *const Rules, color: Colors.Winner, customs: Customs.Map, subject: ?*const Rules.Subject) Allocator.Error!bool {
    const sheet = &rules.sheet;
    if (rules.isInitial(color.value) or color.rank.band == .agent or color.rank.order >= sheet.declarations.len) return false;
    const range = sheet.declarations[color.rank.order].value;
    const tokens = sheet.tokens[range.start..range.end];
    if (!values.hasVar(tokens, sheet.source)) return css_color.holdsModern(tokens, sheet.source);
    const known = subject orelse return false;
    const styles = known.core.styles.?;
    const kept = if (color.value & Rules.contextual_value != 0) styles.resolver.substitutions.getPtr(.{ .contextual = color.value & ~Rules.contextual_value, .customs = customs }) else null;
    if (kept) |found| if ((found.* orelse return false).is_modern) |is_modern| return is_modern;
    const substituted = try styles.substituteFor(known.core, known.element, customs, tokens) orelse return false;
    const is_modern = css_color.holdsModern(substituted, styles.customs.sourceOf(sheet.source));
    if (kept) |found| found.*.?.is_modern = is_modern;
    return is_modern;
}

/// Finds, for each property, the declaration inside `@starting-style`
/// among the rules of `entries` that gives the element's starting style its
/// value: the one of the largest rank, where it also wins over every
/// declaration of the property outside `@starting-style`, since the
/// starting style is the element's style with the rules inside
/// `@starting-style` applied as well (css-transitions-2
/// §defining-before-change-style). What the element sets itself is not
/// weighed.
fn startingWinners(motions: *const Motions, rules: *const Rules, entries: []const u32, subject: ?*const Rules.Subject, winners: *StartingWinners) bool {
    var ranks: [@typeInfo(StartingWinners).array.len]Rules.Rank = undefined;
    const flow: logical.Flow = if (subject) |element| element.flow else .initial;
    var has_any = false;
    for (entries) |entry| {
        const run = motions.starting_runs[rules.index.entries[entry].rule];
        const entry_ranks = rules.ranksAt(entry, subject);
        for (motions.startings[run.start..run.end], run.start..) |read, r| {
            var rank = if (read.important) entry_ranks.important else entry_ranks.normal;
            rank.order = @intCast(@min(read.declaration, std.math.maxInt(u22)));
            for (0..winners.len) |slot| {
                const at = switch (placeAt(slot)) {
                    .property => |property| if (Side.of(property) == null and read.values.sets(property)) slot else continue,
                    .side => |side| if (read.values.setsSide(side)) slotOf(if (read.is_flowed) flowedSide(side, flow) else side) else continue,
                };
                if (winners[at] != none and rank.isBelow(ranks[at])) continue;
                winners[at] = @intCast(r);
                ranks[at] = rank;
                has_any = true;
            }
        }
    }
    if (!has_any) return false;
    for (entries) |entry| {
        for (rules.applicationsOf(entry)) |application| {
            const rank = rules.ranksAt(entry, subject).of(application);
            const own = application.flowing(flow, .initial)[0];
            var sides = sidesOf(own).iterator();
            while (sides.next()) |side| {
                const at = slotOf(side);
                if (winners[at] != none and ranks[at].isBelow(rank)) winners[at] = none;
            }
            const at = @backingInt(animatableOf(own) orelse continue);
            if (winners[at] != none and ranks[at].isBelow(rank)) winners[at] = none;
        }
    }
    return true;
}

/// What a place of `StartingWinners` is for.
const Place = union(enum) { property: style.Animatable, side: Side };

fn placeAt(slot: usize) Place {
    return if (slot < animatable_count) .{ .property = @fromBackingInt(@intCast(slot)) } else .{ .side = @fromBackingInt(@intCast(slot - animatable_count)) };
}

fn slotOf(side: Side) usize {
    return animatable_count + @as(usize, @backingInt(side));
}

/// The side or the corner that `side`, one of the initial flow, names in `flow`.
fn flowedSide(side: Side, flow: logical.Flow) Side {
    const property: Style.Property = switch (side) {
        inline else => |tag| @field(Style.Property, @tagName(tag)),
    };
    var sides = sidesOf(Style.flowed(property, flow)).iterator();
    return sides.next().?;
}

/// The sides or the corners that a property of the cascade sets of one of
/// `Side`, or none.
fn sidesOf(property: Style.Property) Side.Set {
    // One set for each property.
    @setEvalBranchQuota(100 * @typeInfo(Style.Property).@"enum".field_names.len);
    switch (property) {
        inline else => |tag| {
            const name = @tagName(tag);
            if (comptime @hasField(Side, name)) return comptime .initOne(@field(Side, name));
            if (comptime !@hasField(style.Animatable, name)) return .empty;
            return comptime if (Side.of(@field(style.Animatable, name))) |sides| .initMany(&sides) else .empty;
        },
    }
}

fn isFlowRelative(declaration: Sheet.Declaration) bool {
    return logical.followsOf(declaration.property.text() orelse return false) != null;
}

/// Whether an animation or a transition moves what `property` sets.
pub fn isMoved(property: Style.Property) bool {
    // It gives the place along each axis that `background-position-x` or its like
    // does not.
    return property == .background_position or animatableOf(property) != null or sidesOf(property).count() != 0;
}

/// The property of `style.Animatable` that a property of the cascade sets,
/// or null for one that no transition moves.
pub fn animatableOf(property: Style.Property) ?style.Animatable {
    return switch (property) {
        .transform => .transform,
        .background => .background,
        .border_color, .border_top_color, .border_right_color, .border_bottom_color, .border_left_color => .border_color,
        .radius => .radius,
        .shadow => .shadow,
        .opacity => .opacity,
        .width => .width,
        .height => .height,
        .padding => .padding,
        .row_gap => .row_gap,
        .column_gap => .column_gap,
        .border_widths => .border_widths,
        .color => .color,
        .translate => .translate,
        .rotate => .rotate,
        .scale => .scale,
        .margin_top, .margin_right, .margin_bottom, .margin_left => .margin,
        .inset_top, .inset_right, .inset_bottom, .inset_left => .inset,
        .min_width => .min_width,
        .max_width => .max_width,
        .min_height => .min_height,
        .max_height => .max_height,
        .filter => .filter,
        .backdrop_filter => .backdrop_filter,
        .clip_path => .clip_path,
        .border_shape => .border_shape,
        .offset_distance => .offset_distance,
        .offset_rotate => .offset_rotate,
        .visibility => .visibility,
        .more_shadows => .shadow,
        .text_shadow => .text_shadow,
        .outline_color => .outline_color,
        .outline_width => .outline_width,
        .outline_offset => .outline_offset,
        .outline_style => .outline_style,
        .pointer_events => .pointer_events,
        .transform_origin => .transform_origin,
        .perspective_origin => .perspective_origin,
        .background_position_x => .background_position_x,
        .background_position_y => .background_position_y,
        .background_size => .background_size,
        .object_position => .object_position,
        .flex_basis => .flex_basis,
        else => null,
    };
}

/// The list of `longhand` that the winners give, or its initial value.
fn listOf(motions: *const Motions, winners: Winners, longhand: Longhand, initial: *const [1]Item) []const Item {
    const winner = winners[@backingInt(longhand)];
    if (winner == none) return initial;
    const range = motions.reads.items[winner].lists.get(longhand);
    return motions.items.items[range.start..range.end];
}

/// Whether a longhand of `transition` has a winner.
fn hasTransition(winners: Winners) bool {
    for (winners[0..5]) |winner| {
        if (winner != none) return true;
    }
    return false;
}

/// Builds what the winners of `key` make, in the arena that lives as long as
/// they do.
fn build(motions: *Motions, gpa: Allocator, key: Key) Allocator.Error!Built {
    var own_arena = motions.own_arena.promote(gpa);
    defer motions.own_arena = own_arena.state;
    const arena = if (motions.isOwn(&key.winners)) own_arena.allocator() else motions.arena.allocator();
    const winners = key.winners;
    const rare: *const Rare = if (key.rare == none) &.{} else &motions.rares.keys()[key.rare];
    var built: Built = .{};
    const starting: ?*animation.Starting = if (std.mem.findNone(u32, &rare.starting, &.{none}) != null) try motions.startingOf(arena, key.rare, &.empty) else null;
    built.starting = starting;
    if (winners[@backingInt(Longhand.interpolate_size)] != none) built.sizes = motions.listOf(winners, .interpolate_size, &.{.{ .sizes = .numeric_only }})[0].sizes;
    if (hasTransition(winners)) {
        const names = motions.listOf(winners, .transition_property, &.{.{ .properties = .full }});
        const durations = motions.listOf(winners, .transition_duration, &.{.{ .time = .zero }});
        const easings = motions.listOf(winners, .transition_timing_function, &.{.{ .easing = .ease }});
        const delays = motions.listOf(winners, .transition_delay, &.{.{ .time = .zero }});
        const behaviors = motions.listOf(winners, .transition_behavior, &.{.{ .allows_discrete = false }});
        const list = try arena.alloc(style.Transition, names.len);
        for (list, 0..) |*item, i| item.* = .{
            // An item that names a custom property moves no other.
            .properties = switch (names[i]) {
                .properties => |set| set,
                .axis => |size| .initOne(animatableOf(Style.flowed(size, rare.flow)).?),
                .stepped => |named| named.properties,
                else => .empty,
            },
            .timing = .{ .eased = .{ .duration = durations[i % durations.len].time, .easing = timed(easings[i % easings.len].easing, durations[i % durations.len].time) } },
            .delay = delays[i % delays.len].time,
            .allows_discrete = behaviors[i % behaviors.len].allows_discrete,
            .next = if (i + 1 < list.len) &list[i + 1] else null,
        };
        // `pointer-events` never interpolates, so an item moves it only where
        // it allows discrete motion, and one that does not takes it from the
        // items before.
        for (list, 0..) |item, i| {
            if (item.allows_discrete or !item.properties.contains(.pointer_events)) continue;
            for (list[0 .. i + 1]) |*named| named.properties.remove(.pointer_events);
        }
        const moves_color = rare.inked.count() != 0 and for (list) |item| {
            if (item.properties.contains(.color)) break true;
        } else false;
        if (moves_color) {
            var inked = rare.inked;
            // Shadows are more than their color, so an item that names them
            // moves them.
            for (list) |item| if (item.properties.contains(.shadow)) inked.remove(.shadow);
            for (list) |*item| {
                item.properties = if (item.properties.contains(.color)) item.properties.unionWith(inked) else item.properties.differenceWith(inked);
            }
        }
        if (list.len != 0) {
            list[0].oklab = rare.oklab;
            built.transition = &list[0];
        }
        built.customs = try customTransitions(arena, names, list, behaviors);
        if (motions.stepping.len != 0) built.steps = try motions.addStepTransitions(gpa, arena, names, list);
    }
    const has_animation = winners[@backingInt(Longhand.animation_name)] != none;
    if (has_animation) {
        const names = motions.listOf(winners, .animation_name, &.{.{ .keyframes = null }});
        const durations = motions.listOf(winners, .animation_duration, &.{.auto});
        const easings = motions.listOf(winners, .animation_timing_function, &.{.{ .easing = .ease }});
        const delays = motions.listOf(winners, .animation_delay, &.{.{ .time = .zero }});
        const counts = motions.listOf(winners, .animation_iteration_count, &.{.{ .count = 1 }});
        const directions = motions.listOf(winners, .animation_direction, &.{.{ .direction = .normal }});
        const fills = motions.listOf(winners, .animation_fill_mode, &.{.{ .fill = .none }});
        const states = motions.listOf(winners, .animation_play_state, &.{.{ .play_state = .running }});
        const compositions = motions.listOf(winners, .animation_composition, &.{.{ .composition = .replace }});
        var first: ?*style.Animation = null;
        var last: ?*style.Animation = null;
        var custom_animations: std.ArrayList(CustomAnimation) = .empty;
        var count: u8 = 0;
        for (names, 0..) |name, i| {
            // `none`, or a name that no `@keyframes` rule has, animates
            // nothing and keeps its place in the lists.
            const index = motions.appliedKeyframes(name.keyframes orelse continue) orelse continue;
            const item = try arena.create(style.Animation);
            const duration = durationOf(durations[i % durations.len]);
            const timeline = if (rare.timeline == none) null else try motions.attach(arena, rare.timeline, i, durations[i % durations.len]);
            const run = motions.custom_runs[index];
            const step_run = motions.step_runs[index];
            count +%= 1;
            if (run.len() != 0 or step_run.len() != 0) try custom_animations.append(arena, .{
                .place = @intCast(i),
                .name = motions.keyframes[index].name,
                .frames = try timedFrames(CustomFrame, arena, attachedFrames(CustomFrame, motions.custom_frames[run.start..run.end], timeline != null), duration),
                .steps = try timedFrames(StepFrame, arena, attachedFrames(StepFrame, motions.step_frames[step_run.start..step_run.end], timeline != null), duration),
                .timing = .{
                    .duration = duration,
                    .delay = delays[i % delays.len].time,
                    .count = counts[i % counts.len].count,
                    .direction = directions[i % directions.len].direction,
                    .fill = fills[i % fills.len].fill,
                },
                .easing = timed(easings[i % easings.len].easing, duration),
                .composition = compositions[i % compositions.len].composition,
                .play_state = states[i % states.len].play_state,
                .timeline = timeline,
                .index = count,
            });
            item.* = .{
                .keyframes = try heldKeyframes(arena, try timedKeyframes(arena, try attachedKeyframes(arena, &motions.keyframes[index], timeline != null), duration), rare.fixed),
                .duration = duration,
                .easing = timed(easings[i % easings.len].easing, duration),
                .delay = delays[i % delays.len].time,
                .iterations = counts[i % counts.len].count,
                .direction = directions[i % directions.len].direction,
                .fill = fills[i % fills.len].fill,
                .play_state = states[i % states.len].play_state,
                .composition = compositions[i % compositions.len].composition,
                .timeline = timeline,
                .oklab = rare.oklab,
            };
            if (motions.waiting_rules.len != 0 and motions.waiting_rules[index] != none) try motions.waiting.put(gpa, item, .{ .rule = motions.waiting_rules[index], .fixed = rare.fixed });
            if (last) |previous| previous.next = item else first = item;
            last = item;
        }
        built.animation = first;
        built.custom_animations = custom_animations.items;
    }
    built.transform = motions.listOf(winners, .transform, &.{.{ .transform = null }})[0].transform;
    return built;
}

/// What the declarations of `@starting-style` that `rares` has at `place` give, in
/// `arena`, with what `words` holds of them for one element.
noinline fn startingOf(motions: *const Motions, arena: Allocator, place: u32, words: *const std.array_hash_map.Auto(u32, style.Keyframe)) Allocator.Error!*animation.Starting {
    const rare = &motions.rares.keys()[place];
    const starting = try arena.create(animation.Starting);
    starting.* = .{};
    var merging: Merging = .init(&starting.values);
    for (rare.starting, 0..) |winner, slot| {
        if (winner == none) continue;
        const read = &motions.startings[winner];
        if (read.waits) starting.place = place;
        const given = words.getPtr(winner);
        const from = given orelse &read.values;
        switch (placeAt(slot)) {
            .property => |property| {
                merging.add(from, property);
                if (property == .transform) if (from.functions) |functions| {
                    const list = try arena.create(style.TransformList);
                    list.* = .{ .functions = functions };
                    starting.transform = list;
                };
            },
            .side => |side| {
                const source = if (!read.is_flowed or given != null) side else for (Side.of(side.whole()).?) |own| {
                    if (flowedSide(own, rare.flow) == side) break own;
                } else unreachable;
                merging.addSide(from, source, side);
            },
        }
    }
    try merging.finish(arena);
    return starting;
}

/// The declarations of `@starting-style` that `rares` has at `place` and that
/// need the element, each once.
pub const WaitingStarts = struct {
    motions: *const Motions,
    winners: *const StartingWinners,
    slot: usize = 0,

    pub fn next(it: *WaitingStarts) ?u32 {
        while (it.slot < it.winners.len) {
            const winner = it.winners[it.slot];
            defer it.slot += 1;
            if (winner == none or !it.motions.startings[winner].waits) continue;
            if (std.mem.findScalar(u32, it.winners[0..it.slot], winner) == null) return winner;
        }
        return null;
    }
};

pub fn waitingStarts(motions: *const Motions, place: u32) WaitingStarts {
    return .{ .motions = motions, .winners = &motions.rares.keys()[place].starting };
}

/// What the declarations of `@starting-style` that `rares` has at `place` give
/// `element`, in `arena`. `source` holds a rule for each of `waitingStarts`.
pub fn readStartingOf(motions: *const Motions, gpa: Allocator, arena: *std.heap.ArenaAllocator, place: u32, element: *const keyframe_words.Element, source: [:0]const u8) Allocator.Error!*const animation.Starting {
    const rules = &element.styles.rules;
    var sheet = try Sheet.parseRecovering(gpa, source);
    defer sheet.deinit(gpa);
    var builder: Builder = .{ .gpa = gpa, .points = motions.points, .sheet = &sheet, .index = &rules.index, .skipped = &.{}, .layers = rules.layers, .starting_rules = &rules.starting_rules, .arena = arena.*, .current = element.ink(), .flow = motions.rares.keys()[place].flow, .element = element };
    defer {
        arena.* = builder.arena;
        builder.arena = .init(gpa);
        builder.deinitOutput();
    }
    var text: std.Io.Writer.Allocating = .init(gpa);
    defer text.deinit();
    var targets: std.ArrayList(Builder.Target) = .empty;
    defer targets.deinit(gpa);
    var words: std.array_hash_map.Auto(u32, style.Keyframe) = .empty;
    defer words.deinit(gpa);
    var waiting = motions.waitingStarts(place);
    var rule = sheet.topLevel();
    while (waiting.next()) |winner| {
        const index: u32 = @intCast(words.count());
        try words.put(gpa, winner, .{ .offset = 0 });
        const own = sheet.rules[rule.next() orelse break].declarations;
        builder.layer = motions.startings[winner].layer;
        for (sheet.declarations[own.start..own.end]) |d| try builder.readKeyframeValue(&words.values()[index], index, d, &text, &targets);
    }
    try builder.fillValues(&text, targets.items, words.values());
    const kept = builder.arena.allocator();
    if (element.zoom != 1) for (words.values()) |*frame| try zooming.scaleKeyframe(kept, frame, element.zoom);
    return motions.startingOf(kept, place, &words);
}

/// The functions that `source`, a rule that sets `transform` to what a value
/// computes to for an element, gives, with each length times `zoom`, or null for
/// what is no list. They go into `arena`.
pub fn readTransformOf(gpa: Allocator, arena: *std.heap.ArenaAllocator, source: [:0]const u8, zoom: f32) Allocator.Error!?*const style.TransformList {
    var sheet = try Sheet.parseRecovering(gpa, source);
    defer sheet.deinit(gpa);
    if (sheet.declarations.len != 1) return null;
    const value = sheet.declarations[0].value;
    var cursor: Cursor = .{ .sheet = &sheet, .at = value.start, .end = value.end };
    var functions: std.ArrayList(style.TransformFunction) = .empty;
    defer functions.deinit(gpa);
    const kept = arena.allocator();
    if (!try readFunctions(gpa, kept, &cursor, &functions)) return null;
    var frame: style.Keyframe = .{ .offset = 0, .functions = try kept.dupe(style.TransformFunction, functions.items) };
    if (zoom != 1) try zooming.scaleKeyframe(kept, &frame, zoom);
    const list = try kept.create(style.TransformList);
    list.* = .{ .functions = frame.functions.? };
    return list;
}

/// The duration that an item of `animation-duration` is on the clock.
fn durationOf(item: Item) std.Io.Duration {
    return if (item == .auto) .zero else item.time;
}

/// How animation `i` of an element, whose duration is the item `duration`,
/// follows what `followed` has it follow, or null for the clock.
fn attach(motions: *const Motions, arena: Allocator, followed: u32, i: usize, duration: Item) Allocator.Error!?*const Attachment {
    const attachment = motions.timelines.followedBy(followed, i, duration == .auto) orelse return null;
    const kept = try arena.create(Attachment);
    kept.* = attachment;
    return kept;
}

/// A rule that applies to a pseudo-element of a view transition, with the
/// ranks of its declarations.
pub const PseudoRule = struct {
    /// The style rule, as an index into the sheet's `rules`.
    rule: u32,
    ranks: Rules.Ranks,
};

/// The winners among the declarations of motion that the rules `applying`
/// hold, each taken by its rank, as `resolve` takes an element's. One that
/// waits for the element is what it computes to for `parent`, whose custom
/// properties the pseudo-element inherits.
pub fn pseudoWinners(motions: *Motions, gpa: Allocator, core: *const Core, parent: tree.Element, applying: []const PseudoRule) Allocator.Error!Winners {
    var winners: Winners = @splat(none);
    var ranks: [longhand_count]Rules.Rank = undefined;
    for (applying) |found| {
        const run = motions.runs[found.rule];
        for (motions.reads.items[run.start..run.end], run.start..) |read, r| {
            var rank = if (read.important) found.ranks.important else found.ranks.normal;
            rank.order = @intCast(@min(read.declaration, std.math.maxInt(u22)));
            var longhands = read.sets.iterator();
            while (longhands.next()) |longhand| {
                const at = @backingInt(longhand);
                if (winners[at] != none and rank.isBelow(ranks[at])) continue;
                winners[at] = @intCast(r);
                ranks[at] = rank;
            }
        }
    }
    for (&winners) |*winner| {
        if (winner.* != none and motions.reads.items[winner.*].needs.count() != 0) winner.* = try OwnMotions.read(gpa, core, parent, winner.*);
    }
    return winners;
}

/// What a pseudo-element of a view transition hands the ones inside it,
/// which inherit their duration, their delay and their fill mode from it
/// (css-view-transitions-1 §ua-styles).
pub const PseudoTiming = struct {
    durations: []const Item = &.{.{ .time = .zero }},
    delays: []const Item = &.{.{ .time = .zero }},
    fills: []const Item = &.{.{ .fill = .none }},
};

/// The animations of a pseudo-element of a view transition, written into
/// `arena`: those that `winners` name, or the one of `agent`, the
/// keyframes the specification's own sheet gives it, when no rule names
/// any. Each takes its duration, delay and fill mode from the winners, or
/// from `inherited` where no rule sets them. `handed` receives what the
/// pseudo-element hands down in turn. `motions` is null for a window with
/// no sheet, whose winners are all `none`.
pub fn pseudoAnimations(motions: ?*const Motions, arena: Allocator, winners: Winners, agent: ?*const style.Keyframes, inherited: PseudoTiming, handed: *PseudoTiming) Allocator.Error!?*const style.Animation {
    const names = pseudoList(motions, winners, .animation_name, &.{});
    const durations = pseudoList(motions, winners, .animation_duration, inherited.durations);
    const easings = pseudoList(motions, winners, .animation_timing_function, &.{.{ .easing = .ease }});
    const delays = pseudoList(motions, winners, .animation_delay, inherited.delays);
    const counts = pseudoList(motions, winners, .animation_iteration_count, &.{.{ .count = 1 }});
    const directions = pseudoList(motions, winners, .animation_direction, &.{.{ .direction = .normal }});
    const fills = pseudoList(motions, winners, .animation_fill_mode, inherited.fills);
    // The winners of the next pseudo-element may move the lists.
    handed.* = .{ .durations = try arena.dupe(Item, durations), .delays = try arena.dupe(Item, delays), .fills = try arena.dupe(Item, fills) };
    const is_named = winners[@backingInt(Longhand.animation_name)] != none;
    var first: ?*style.Animation = null;
    var last: ?*style.Animation = null;
    for (0..if (is_named) names.len else @intFromBool(agent != null)) |i| {
        // `none`, or a name that no `@keyframes` rule has, animates nothing and
        // keeps its place in the lists.
        const keyframes: *const style.Keyframes = if (is_named) &motions.?.keyframes[motions.?.appliedKeyframes(names[i].keyframes orelse continue) orelse continue] else agent.?;
        const duration = durationOf(durations[i % durations.len]);
        const item = try arena.create(style.Animation);
        item.* = .{
            .keyframes = try timedKeyframes(arena, try attachedKeyframes(arena, keyframes, false), duration),
            .duration = duration,
            .easing = timed(easings[i % easings.len].easing, duration),
            .delay = delays[i % delays.len].time,
            .iterations = counts[i % counts.len].count,
            .direction = directions[i % directions.len].direction,
            .fill = fills[i % fills.len].fill,
        };
        if (last) |previous| previous.next = item else first = item;
        last = item;
    }
    return first;
}

/// The list of `longhand` that the winners give, or `fallback`.
fn pseudoList(motions: ?*const Motions, winners: Winners, longhand: Longhand, fallback: []const Item) []const Item {
    const winner = winners[@backingInt(longhand)];
    if (winner == none) return fallback;
    const range = motions.?.reads.items[winner].lists.get(longhand);
    return motions.?.items.items[range.start..range.end];
}

/// The items of a transition that move custom properties: each that names
/// one, and each `all`, with the timing of `list` and the behavior of
/// `behaviors` at its index.
fn customTransitions(arena: Allocator, names: []const Item, list: []const style.Transition, behaviors: []const Item) Allocator.Error![]const CustomTransition {
    var count: usize = 0;
    for (names) |name| {
        if (customName(name) != null) count += 1;
    }
    if (count == 0) return &.{};
    const customs = try arena.alloc(CustomTransition, count);
    var at: usize = 0;
    for (names, list, 0..) |name, item, i| {
        const named = customName(name) orelse continue;
        customs[at] = .{ .name = named, .timing = item.timing, .delay = item.delay, .allows_discrete = behaviors[i % behaviors.len].allows_discrete };
        at += 1;
    }
    return customs;
}

/// Adds the transitions of the properties of `Stepped` that the items `names` of a
/// transition and their timing in `list` make, or none, in `arena`.
fn addStepTransitions(motions: *Motions, gpa: Allocator, arena: Allocator, names: []const Item, list: []const style.Transition) Allocator.Error!StepIndex {
    var items: std.ArrayList(StepTransitions.Moved) = .empty;
    var moves: Stepped.Set = .empty;
    const has_flips = for (list) |item| {
        if (item.allows_discrete) break true;
    } else false;
    for (names, list) |name, item| {
        var moved = steppedBy(name, motions.set_steps);
        if (!has_flips) moved = moved.differenceWith(Stepped.flips);
        if (moved.count() == 0) continue;
        try items.append(arena, .{ .moves = moved, .transition = .{ .timing = item.timing, .delay = item.delay, .allows_discrete = item.allows_discrete } });
        moves.setUnion(if (item.allows_discrete) moved else moved.differenceWith(Stepped.flips));
    }
    if (items.items.len == 0) return .none;
    const made = try arena.create(StepTransitions);
    made.* = .{ .items = items.items, .moves = moves };
    try motions.step_transitions.append(gpa, made);
    return @fromBackingInt(@intCast(motions.step_transitions.items.len - 1));
}

/// What an item of `transition-property` names of custom properties: one
/// by its name, every one as `all` (the inner null), or none.
fn customName(item: Item) ??[]const u8 {
    return switch (item) {
        .custom => |name| name,
        .properties => |set| if (set.eql(.full)) @as(?[]const u8, null) else null,
        else => null,
    };
}

/// The item of `transition-property` that `word`, one identifier, names:
/// `all`, `none`, a custom property, or the properties it moves.
fn propertyItem(word: []const u8) Item {
    if (std.ascii.eqlIgnoreCase(word, "all")) return .{ .properties = .full };
    if (std.ascii.eqlIgnoreCase(word, "none")) return .{ .properties = .empty };
    if (std.mem.startsWith(u8, word, "--")) return .{ .custom = word };
    if (Rules.controlColorOf(word)) |name| return .{ .custom = name };
    var stepping = Stepped.setBy(word);
    stepping.remove(.gap_ink);
    if (stepping.count() != 0) return .{ .stepped = .{ .moves = stepping, .properties = animatedBy(word) } };
    return if (axisSize(word)) |size| .{ .axis = size } else .{ .properties = animatedBy(word) };
}

/// The size that `name` gives along an axis of the flow, as the initial flow
/// has it, or null for any other property.
fn axisSize(name: []const u8) ?Style.Property {
    const known = (properties.lookup(name) orelse return null).text() orelse return null;
    if (logical.physicalOf(known) == null) return null;
    for (Style.propertiesOf(known)) |property| switch (property) {
        .width, .height, .min_width, .max_width, .min_height, .max_height => return property,
        else => {},
    };
    return null;
}

/// `easing`, which runs over `duration`: a spring's progress spans that
/// much real time, as WebKit times one.
fn timed(easing: motion.Easing, duration: std.Io.Duration) motion.Easing {
    var spring = switch (easing) {
        .spring => |curve| curve,
        else => return easing,
    };
    spring.seconds = motion.time.toSeconds(duration);
    return .{ .spring = spring };
}

/// Those of `frames`, each a `Frame`, that an animation runs through: all of
/// them where it `follows` a timeline, and otherwise those before the first
/// that names a range.
fn attachedFrames(comptime Frame: type, frames: []const Frame, follows: bool) []const Frame {
    if (follows or frames.len == 0 or frames[frames.len - 1].range == null) return frames;
    const count = for (frames, 0..) |*frame, i| {
        if (frame.range != null) break i;
    } else unreachable;
    return frames[0..count];
}

/// `keyframes`, or a copy in `arena` with those that `attachedFrames` leaves.
fn attachedKeyframes(arena: Allocator, keyframes: *const style.Keyframes, follows: bool) Allocator.Error!*const style.Keyframes {
    const frames = attachedFrames(style.Keyframe, keyframes.frames, follows);
    if (frames.len == keyframes.frames.len) return keyframes;
    const copy = try arena.create(style.Keyframes);
    copy.* = .{ .name = keyframes.name, .frames = frames };
    return copy;
}

/// `keyframes`, or a copy in `arena` whose keyframes' springs run over
/// `duration`, the animation's iteration, as WebKit times a keyframe's
/// spring.
fn timedKeyframes(arena: Allocator, keyframes: *const style.Keyframes, duration: std.Io.Duration) Allocator.Error!*const style.Keyframes {
    const has_spring = for (keyframes.frames) |frame| {
        if (frame.easing) |easing| if (easing == .spring) break true;
    } else false;
    if (!has_spring) return keyframes;
    const frames = try arena.dupe(style.Keyframe, keyframes.frames);
    for (frames) |*frame| {
        if (frame.easing) |easing| frame.easing = timed(easing, duration);
    }
    const copy = try arena.create(style.Keyframes);
    copy.* = .{ .name = keyframes.name, .frames = frames };
    return copy;
}

/// `keyframes`, or a copy in `arena` that moves nothing of `fixed`.
fn heldKeyframes(arena: Allocator, keyframes: *const style.Keyframes, fixed: Fixed) Allocator.Error!*const style.Keyframes {
    const moved = keyframes.properties();
    const held = fixed.properties.intersectWith(moved);
    var sides: Side.Set = .empty;
    var each = fixed.sides.iterator();
    while (each.next()) |side| if (moved.contains(side.whole())) sides.insert(side);
    if (held.count() == 0 and sides.count() == 0) return keyframes;
    const frames = try arena.dupe(style.Keyframe, keyframes.frames);
    for (frames) |*frame| {
        frame.unset.setUnion(sides);
        inline for (comptime std.enums.values(style.Animatable)) |property| {
            const is_held = if (comptime Side.of(property)) |own| frame.unset.supersetOf(comptime .initMany(&own)) else held.contains(property);
            if (is_held) @field(frame, @tagName(property)) = null;
        }
    }
    const copy = try arena.create(style.Keyframes);
    copy.* = .{ .name = keyframes.name, .frames = frames };
    return copy;
}

/// `frames`, each a `Frame`, or a copy in `arena` whose springs run over
/// `duration`, as `timedKeyframes` times the keyframes of an animation.
fn timedFrames(comptime Frame: type, arena: Allocator, frames: []const Frame, duration: std.Io.Duration) Allocator.Error![]const Frame {
    const has_spring = for (frames) |frame| {
        if (frame.easing) |easing| if (easing == .spring) break true;
    } else false;
    if (!has_spring) return frames;
    const copy = try arena.dupe(Frame, frames);
    for (copy) |*frame| {
        if (frame.easing) |easing| frame.easing = timed(easing, duration);
    }
    return copy;
}

/// The properties of `style.Animatable` that a property named in
/// `transition-property` moves, by its CSS name.
fn animatedBy(name: []const u8) style.Animatable.Set {
    const table = [_]struct { []const u8, []const style.Animatable }{
        .{ "background", &.{ .background, .background_position_x, .background_position_y, .background_size } },
        .{ "background-color", &.{.background} },
        .{ "background-position", &.{ .background_position_x, .background_position_y } },
        .{ "background-position-x", &.{.background_position_x} },
        .{ "background-position-y", &.{.background_position_y} },
        .{ "background-size", &.{.background_size} },
        .{ "border", &.{ .border_color, .border_widths } },
        .{ "border-color", &.{.border_color} },
        .{ "box-shadow", &.{.shadow} },
        .{ "color", &.{.color} },
        .{ "column-gap", &.{.column_gap} },
        .{ "flex", &.{.flex_basis} },
        .{ "flex-basis", &.{.flex_basis} },
        .{ "gap", &.{ .row_gap, .column_gap } },
        .{ "height", &.{.height} },
        .{ "object-position", &.{.object_position} },
        .{ "opacity", &.{.opacity} },
        .{ "rotate", &.{.rotate} },
        .{ "row-gap", &.{.row_gap} },
        .{ "scale", &.{.scale} },
        .{ "text-decoration", &.{.text_decoration_color} },
        .{ "text-decoration-color", &.{.text_decoration_color} },
        .{ "text-shadow", &.{.text_shadow} },
        .{ "transform", &.{.transform} },
        .{ "translate", &.{.translate} },
        .{ "width", &.{.width} },
        .{ "min-width", &.{.min_width} },
        .{ "max-width", &.{.max_width} },
        .{ "min-height", &.{.min_height} },
        .{ "max-height", &.{.max_height} },
        .{ "filter", &.{.filter} },
        .{ "backdrop-filter", &.{.backdrop_filter} },
        .{ "clip-path", &.{.clip_path} },
        .{ "border-shape", &.{.border_shape} },
        .{ "offset", &.{ .offset_distance, .offset_rotate } },
        .{ "offset-distance", &.{.offset_distance} },
        .{ "offset-rotate", &.{.offset_rotate} },
        .{ "visibility", &.{.visibility} },
        .{ "outline", &.{ .outline_color, .outline_width, .outline_style } },
        .{ "outline-color", &.{.outline_color} },
        .{ "outline-width", &.{.outline_width} },
        .{ "outline-offset", &.{.outline_offset} },
        .{ "outline-style", &.{.outline_style} },
        .{ "pointer-events", &.{.pointer_events} },
        .{ "transform-origin", &.{.transform_origin} },
        .{ "perspective-origin", &.{.perspective_origin} },
    };
    for (table) |entry| {
        if (std.ascii.eqlIgnoreCase(entry[0], name)) return .initMany(entry[1]);
    }
    const known = (properties.lookup(name) orelse return .empty).text() orelse return .empty;
    // One that names sides or corners, such as `margin-inline`, moves the
    // properties that have them.
    var moved: style.Animatable.Set = .empty;
    for (Style.propertiesOf(known)) |property| {
        var sides = sidesOf(property).iterator();
        if (sides.next()) |side| moved.insert(side.whole());
    }
    return moved;
}

/// Reads tokens of one value: its items, split at the commas outside any
/// function, and the parts of each, a token or a function with its
/// arguments, with the whitespace left out.
const Cursor = struct {
    sheet: *const Sheet,
    at: u32,
    end: u32,

    /// One part: a token, or a function's token and one past its `)`.
    const Part = struct { start: u32, end: u32 };

    fn tag(cursor: Cursor, index: u32) Token.Tag {
        return cursor.sheet.tokens[index].tag;
    }

    fn text(cursor: Cursor, index: u32) []const u8 {
        return cursor.sheet.tokenText(index);
    }

    /// The next part of the item, or null at its comma or its end.
    fn next(cursor: *Cursor) ?Part {
        while (cursor.at < cursor.end and cursor.tag(cursor.at) == .whitespace) cursor.at += 1;
        if (cursor.at >= cursor.end or cursor.tag(cursor.at) == .comma) return null;
        const start = cursor.at;
        cursor.at += 1;
        if (cursor.tag(start) == .function or cursor.tag(start) == .l_paren) {
            var depth: u32 = 1;
            while (cursor.at < cursor.end and depth > 0) : (cursor.at += 1) {
                switch (cursor.tag(cursor.at)) {
                    .function, .l_paren => depth += 1,
                    .r_paren => depth -= 1,
                    else => {},
                }
            }
        }
        return .{ .start = start, .end = cursor.at };
    }

    /// Moves past the comma that ends the item, and returns whether there
    /// was one.
    fn nextItem(cursor: *Cursor) bool {
        while (cursor.at < cursor.end and cursor.tag(cursor.at) == .whitespace) cursor.at += 1;
        if (cursor.at >= cursor.end or cursor.tag(cursor.at) != .comma) return false;
        cursor.at += 1;
        return true;
    }

    fn isIdent(cursor: Cursor, part: Part, name: []const u8) bool {
        return part.end == part.start + 1 and cursor.tag(part.start) == .ident and std.ascii.eqlIgnoreCase(cursor.text(part.start), name);
    }

    /// The arguments of a transform function, in order, at most
    /// `buffer.len`, each a number in its unit or a math function, whose tree
    /// goes into `arena` where only the box resolves it.
    fn amounts(cursor: Cursor, arena: Allocator, part: Part, buffer: []Amount) Allocator.Error!?[]Amount {
        var reader: values.Reader = .{ .tokens = cursor.sheet.tokens[part.start + 1 .. part.end], .source = cursor.sheet.source };
        var len: usize = 0;
        while (!reader.isClose()) : (len += 1) {
            if (len == buffer.len or (len != 0 and !reader.isComma())) return null;
            buffer[len] = try Amount.read(arena, &reader) orelse return null;
        }
        return buffer[0..len];
    }
};

/// An argument of a transform function.
const Amount = struct {
    numeric: values.Numeric,
    /// What `calc()` adds to a length, as a fraction of the border box.
    fraction: f64 = 0,
    /// The function of a percentage that gives the length, in place of
    /// `numeric`, which is then a percentage of nothing.
    calculation: ?*const style.Calculation = null,

    fn read(arena: Allocator, reader: *values.Reader) Allocator.Error!?Amount {
        const token = reader.peek() orelse return null;
        if (token.tag != .function) {
            _ = reader.next();
            return .{ .numeric = values.Numeric.fromToken(token, reader.source) orelse return null };
        }
        const start = reader.index;
        // A math function is of one type, which it alone tells.
        for ([_]values.Accepts{ .length_percentage, .number_percentage, .angle }) |accepts| {
            reader.index = start;
            var nodes: [values.max_nodes]values.Node = undefined;
            var table: values.Table = .{ .nodes = &nodes };
            switch (values.parse(reader, accepts, &table) orelse continue) {
                .numeric => |numeric| return .{ .numeric = numeric },
                .calc => |calc| {
                    const value: values.Value = .{ .calc = calc };
                    if (value.lengthPercentage(&nodes, .{})) |sum| return .{ .numeric = .init(sum.length, .px), .fraction = sum.fraction };
                    var kept: [values.max_nodes]values.Node = undefined;
                    var room: values.Table = .{ .nodes = &kept };
                    const before = values.beforeLayout(value, &nodes, .{}, &room) orelse return null;
                    return .{ .numeric = .init(0, .percent), .calculation = try deep.dupe(arena, &style.Calculation{ .nodes = before.nodes(&kept) }) };
                },
            }
        }
        return null;
    }
};

/// The longest time that a declaration gives, in seconds, which an infinite
/// one of a math function comes to (css-values-4 §calc-ieee).
const max_seconds = 1e9;

/// A time that `accepts` takes: a dimension in seconds or milliseconds, or a
/// math function.
fn timeOf(cursor: Cursor, part: Cursor.Part, accepts: values.Accepts) ?std.Io.Duration {
    const numeric = numericOf(cursor, part, accepts) orelse return null;
    return motion.time.fromSeconds(@floatCast(std.math.clamp(numeric.value, -max_seconds, max_seconds)));
}

/// The value of `part` in its canonical unit, a token that `accepts` takes or
/// a math function that comes to one, or null for any other.
fn numericOf(cursor: Cursor, part: Cursor.Part, accepts: values.Accepts) ?values.Numeric {
    var reader: values.Reader = .{ .tokens = cursor.sheet.tokens[part.start..part.end], .source = cursor.sheet.source };
    const numeric = nextNumeric(&reader, accepts) orelse return null;
    return if (reader.isEnd()) numeric else null;
}

/// The next value of `reader`, as `numericOf` reads one.
fn nextNumeric(reader: *values.Reader, accepts: values.Accepts) ?values.Numeric {
    var nodes: [values.max_nodes]values.Node = undefined;
    var table: values.Table = .{ .nodes = &nodes };
    const value = values.parse(reader, accepts, &table) orelse return null;
    return value.resolve(&nodes, .{}, accepts);
}

/// The next number of `reader`, clamped to what `accepts` takes.
fn nextNumber(reader: *values.Reader, accepts: values.Accepts) ?f32 {
    const numeric = nextNumeric(reader, accepts) orelse return null;
    return @floatCast(std.math.clamp(numeric.value, -std.math.floatMax(f32), std.math.floatMax(f32)));
}

/// An easing function of css-easing-2: a keyword, `cubic-bezier()`,
/// `steps()` or `linear()`, whose points go in `points`, or WebKit's
/// `spring()`, which `timed` gives its duration.
fn easingOf(gpa: Allocator, points: *LinearPoints, cursor: Cursor, part: Cursor.Part) Allocator.Error!?motion.Easing {
    const keywords = [_]struct { []const u8, motion.Easing }{
        .{ "linear", .linear },
        .{ "ease", .ease },
        .{ "ease-in", .ease_in },
        .{ "ease-out", .ease_out },
        .{ "ease-in-out", .ease_in_out },
        .{ "step-start", .step_start },
        .{ "step-end", .step_end },
    };
    for (keywords) |entry| {
        if (cursor.isIdent(part, entry[0])) return entry[1];
    }
    if (cursor.tag(part.start) != .function) return null;
    const name = cursor.text(part.start);
    var reader: values.Reader = .{ .tokens = cursor.sheet.tokens[part.start + 1 .. part.end], .source = cursor.sheet.source };
    if (std.ascii.eqlIgnoreCase(name, "cubic-bezier(")) {
        const x: values.Accepts = .{ .numbers = true, .min = 0, .max = 1 };
        var numbers: [4]f32 = undefined;
        for (&numbers, [_]values.Accepts{ x, .number, x, .number }, 0..) |*number, accepts, i| {
            if (i != 0 and !reader.isComma()) return null;
            number.* = nextNumber(&reader, accepts) orelse return null;
        }
        if (!reader.isClose()) return null;
        return .{ .bezier = .{ .x1 = numbers[0], .y1 = numbers[1], .x2 = numbers[2], .y2 = numbers[3] } };
    }
    if (std.ascii.eqlIgnoreCase(name, "spring(")) {
        // WebKit's `spring(mass stiffness damping velocity)`, which
        // WebKitGTK reads with its SpringTimingFunction feature on.
        var numbers: [4]f32 = undefined;
        for (&numbers) |*number| number.* = nextNumber(&reader, .number) orelse return null;
        if (!reader.isClose()) return null;
        const mass, const stiffness, const damping, const velocity = numbers;
        if (!(mass > 0) or !(stiffness > 0) or !(damping >= 0)) return null;
        return .{ .spring = .{
            .spring = .{ .mass = mass, .stiffness = stiffness, .damping = damping },
            .velocity = velocity,
        } };
    }
    if (std.ascii.eqlIgnoreCase(name, "linear(")) return linearOf(gpa, points, &reader);
    if (std.ascii.eqlIgnoreCase(name, "steps(")) {
        const jumps = [_]struct { []const u8, motion.Steps.Jump }{
            .{ "jump-start", .start }, .{ "start", .start },
            .{ "jump-end", .end },     .{ "end", .end },
            .{ "jump-none", .none },   .{ "jump-both", .both },
        };
        const steps: values.Accepts = .{ .numbers = true, .integer = true, .min = 1 };
        var count = nextNumber(&reader, steps) orelse return null;
        var jump: motion.Steps.Jump = .end;
        if (reader.isComma()) {
            jump = for (jumps) |entry| {
                if (reader.isKeyword(entry[0])) break entry[1];
            } else return null;
        }
        if (!reader.isClose()) return null;
        if (jump == .none) {
            // It has a step fewer than it has values, so it takes two.
            reader.index = 0;
            var two = steps;
            two.min = 2;
            count = nextNumber(&reader, two) orelse return null;
        }
        return .{ .steps = .{ .count = @intFromFloat(@min(count, 1 << 20)), .jump = jump } };
    }
    return null;
}

/// A `linear()` function, as css-easing-2 §2.1 writes it: items split by
/// commas, two or more, each a number with up to two percentages before it or
/// after it, with its points made canonical. Null for one that is not valid.
fn linearOf(gpa: Allocator, kept: *LinearPoints, reader: *values.Reader) Allocator.Error!?motion.Easing {
    const Point = motion.Easing.Points.Point;
    var points: std.ArrayList(Point) = .empty;
    defer points.deinit(gpa);
    var is_last = false;
    var items: usize = 0;
    while (!is_last) : (items += 1) {
        var output: ?f32 = null;
        var inputs: [2]f32 = undefined;
        var before: u8 = 0;
        var after: u8 = 0;
        while (true) {
            is_last = reader.isClose();
            if (is_last or reader.isComma()) break;
            const numeric = nextNumeric(reader, .number_percentage) orelse return null;
            if (numeric.unit == .number) {
                if (output != null) return null;
                output = @floatCast(numeric.value);
                continue;
            }
            if (output != null) after += 1 else before += 1;
            if (before + after > 2 or (before != 0 and after != 0)) return null;
            inputs[before + after - 1] = @floatCast(numeric.value / 100);
        }
        const value = output orelse return null;
        const count = before + after;
        try points.append(gpa, .{ .input = if (count == 0) Point.missing else inputs[0], .output = value });
        if (count == 2) try points.append(gpa, .{ .input = inputs[1], .output = value });
    }
    if (items < 2) return null;
    motion.Easing.Points.canonicalize(points.items);
    return .{ .linear_points = .{ .points = try kept.keep(gpa, points.items) } };
}

/// The value of one keyword of `options`, by its CSS name.
fn keywordOf(comptime T: type, cursor: Cursor, part: Cursor.Part, options: []const struct { []const u8, T }) ?T {
    for (options) |entry| {
        if (cursor.isIdent(part, entry[0])) return entry[1];
    }
    return null;
}

const direction_names = [_]struct { []const u8, motion.css.Direction }{
    .{ "normal", .normal },
    .{ "reverse", .reverse },
    .{ "alternate", .alternate },
    .{ "alternate-reverse", .alternate_reverse },
};

const fill_names = [_]struct { []const u8, motion.css.Fill }{
    .{ "none", .none },
    .{ "forwards", .forwards },
    .{ "backwards", .backwards },
    .{ "both", .both },
};

const play_state_names = [_]struct { []const u8, style.Animation.PlayState }{
    .{ "running", .running },
    .{ "paused", .paused },
};

const behavior_names = [_]struct { []const u8, bool }{
    .{ "normal", false },
    .{ "allow-discrete", true },
};

const composition_names = [_]struct { []const u8, style.Animation.Composition }{
    .{ "replace", .replace },
    .{ "add", .add },
    .{ "accumulate", .accumulate },
};

const sizes_names = [_]struct { []const u8, style.InterpolateSize }{
    .{ "numeric-only", .numeric_only },
    .{ "allow-keywords", .allow_keywords },
};

/// An iteration count: a number not below zero, or `infinite`.
fn countOf(cursor: Cursor, part: Cursor.Part) ?f32 {
    if (cursor.isIdent(part, "infinite")) return std.math.inf(f32);
    const numeric = numericOf(cursor, part, values.Accepts.number.nonNegative()) orelse return null;
    return @floatCast(numeric.value);
}

const Builder = struct {
    gpa: Allocator,
    sheet: *const Sheet,
    /// Which rules the cascade's index gives entries with declarations of
    /// their own.
    index: *const Index,
    /// What `Rules` skipped, in the order of their declarations, among them
    /// the declarations of every rule that does not apply.
    skipped: []const Rules.Skipped,
    /// For each rule of the sheet, its layer's place in the layer order.
    layers: []const u32,
    /// The rules inside `@starting-style`, whose declarations give only the
    /// style an element's transitions start from.
    starting_rules: *const std.bit_set.Dynamic,
    /// What `Motions` keeps in its own arena.
    arena: std.heap.ArenaAllocator,
    points: *LinearPoints,
    /// Whether the sheet declares a transition.
    has_transitions: bool = false,
    /// Whether an animation may show the functions of an element's own
    /// transform. Without that and a transition no declaration of `transform`
    /// is read.
    shows_transforms: bool = false,
    /// Whether an item names a custom property or allows discrete motion.
    moves_customs: bool = false,
    /// Whether the items outlive the sheet, and keep copies of its names.
    keeps_names: bool = false,
    /// Whether a declaration of `interpolate-size` is read.
    sets_sizes: bool = false,
    /// Whether the sheet sets `zoom`, which multiplies the lengths of a
    /// keyframe by the zoom of each element that runs it.
    has_zoom: bool = false,
    /// Whether a declaration names a flow-relative property, as `Motions` says.
    follows_flow: bool = false,
    names_axes: bool = false,
    /// The color of the element whose own keyframes are read.
    current: ?geometry.Color = null,
    /// That element, where a keyframe holds a CSS-wide keyword.
    element: ?*const keyframe_words.Element = null,
    /// Its writing mode and its direction.
    flow: logical.Flow = .initial,
    /// The place of the layer of the starting style that is read, or null for a
    /// keyframe.
    layer: ?u32 = null,
    /// `Rules.contextual`, among them the values of `Stepped` of the
    /// keyframes.
    contextual: []const Rules.Contextual = &.{},
    keyframes: std.ArrayList(style.Keyframes) = .empty,
    /// For each of `keyframes`, its rule.
    keyframe_rules: std.ArrayList(u32) = .empty,
    frames: std.ArrayList(style.Keyframe) = .empty,
    custom_frames: std.ArrayList(CustomFrame) = .empty,
    custom_runs: std.ArrayList(Sheet.Range) = .empty,
    step_frames: std.ArrayList(StepFrame) = .empty,
    step_runs: std.ArrayList(Sheet.Range) = .empty,
    waiting_rules: std.ArrayList(u32) = .empty,
    waiting_transforms: std.hash_map.Auto(*const style.TransformList, u32) = .empty,
    reads: std.ArrayList(Read) = .empty,
    items: std.ArrayList(Item) = .empty,
    runs: []Sheet.Range = &.{},
    startings: std.ArrayList(StartingRead) = .empty,
    starting_runs: []Sheet.Range = &.{},

    fn deinitOutput(b: *Builder) void {
        b.keyframes.deinit(b.gpa);
        b.frames.deinit(b.gpa);
        b.custom_frames.deinit(b.gpa);
        b.custom_runs.deinit(b.gpa);
        b.step_frames.deinit(b.gpa);
        b.step_runs.deinit(b.gpa);
        b.waiting_rules.deinit(b.gpa);
        b.waiting_transforms.deinit(b.gpa);
        b.reads.deinit(b.gpa);
        b.items.deinit(b.gpa);
        b.gpa.free(b.runs);
        b.startings.deinit(b.gpa);
        b.gpa.free(b.starting_runs);
        b.arena.deinit();
    }

    /// Reads every `@keyframes` rule that applies and their keyframes,
    /// sorted and merged by offset, each keyframes slicing `frames`.
    fn readKeyframes(b: *Builder) Allocator.Error!void {
        const sheet = b.sheet;
        var found: std.ArrayList(u32) = .empty;
        defer found.deinit(b.gpa);
        try b.findKeyframes(sheet.topLevel(), &found);
        // The values of each keyframe rule, read once for all its selectors
        // through `css.compile`.
        var read: std.ArrayList(style.Keyframe) = .empty;
        defer read.deinit(b.gpa);
        var text: std.Io.Writer.Allocating = .init(b.gpa);
        defer text.deinit();
        var targets: std.ArrayList(Target) = .empty;
        defer targets.deinit(b.gpa);
        var has_waiting = false;
        for (found.items) |r| {
            var needs: Rules.Needs = .empty;
            var is_flowed = false;
            var inside = sheet.children(r);
            while (inside.next()) |k| {
                const rule = sheet.rules[k];
                if (rule.kind != .keyframe) continue;
                needs.setUnion(Rules.needsOfKeyframe(sheet, rule));
                var frame: style.Keyframe = .{ .offset = 0 };
                for (sheet.declarations[rule.declarations.start..rule.declarations.end]) |d| {
                    // css-animations-1 §keyframes: an important one is
                    // invalid here.
                    if (d.important) continue;
                    is_flowed = is_flowed or isFlowRelative(d);
                    try b.readKeyframeValue(&frame, @intCast(read.items.len), d, &text, &targets);
                }
                try read.append(b.gpa, frame);
            }
            b.follows_flow = b.follows_flow or is_flowed;
            const is_waiting = b.has_zoom or is_flowed or needs.count() != 0;
            if (is_waiting) has_waiting = true;
            try b.waiting_rules.append(b.gpa, if (is_waiting) r else none);
        }
        if (!has_waiting) b.waiting_rules.clearRetainingCapacity();
        try b.fillValues(&text, targets.items, read.items);
        var at: usize = 0;
        for (found.items) |r| {
            const start = b.frames.items.len;
            const custom_start: u32 = @intCast(b.custom_frames.items.len);
            const step_start: u32 = @intCast(b.step_frames.items.len);
            var inside = sheet.children(r);
            while (inside.next()) |k| {
                const rule = sheet.rules[k];
                if (rule.kind != .keyframe) continue;
                const frame = read.items[at];
                at += 1;
                var cursor: Cursor = .{ .sheet = sheet, .at = rule.prelude.start, .end = rule.prelude.end };
                while (true) {
                    const part = cursor.next() orelse break;
                    const range = rangeNameOf(cursor, part);
                    const offset: ?f32 = if (range != null)
                        shareOf(cursor, cursor.next() orelse break)
                    else if (cursor.isIdent(part, "from"))
                        0
                    else if (cursor.isIdent(part, "to"))
                        1
                    else
                        shareOf(cursor, part);
                    if (offset) |placed| if (range != null or (placed >= 0 and placed <= 1)) {
                        var copy = frame;
                        copy.offset = placed;
                        copy.range = range;
                        try b.frames.append(b.gpa, copy);
                        try b.readCustomFrames(rule, &copy, custom_start);
                        try b.readStepFrames(rule, &copy, step_start);
                    };
                    if (!cursor.nextItem()) break;
                }
            }
            // Keyframes of one offset, one easing and one composition merge at
            // the place of the later, which wins for each property it sets
            // (css-animations-2 §keyframes). The sort keeps the order of equal
            // offsets, and of those that name a range, which it puts last.
            std.sort.insertion(style.Keyframe, b.frames.items[start..], {}, offsetBefore(style.Keyframe));
            var kept = start;
            for (start..b.frames.items.len) |i| {
                const frame = b.frames.items[i];
                if (earlierOf(style.Keyframe, b.frames.items[start..kept], &frame)) |k| {
                    const group = b.frames.items[start + k .. kept];
                    std.mem.rotate(style.Keyframe, group, 1);
                    try merge(b.arena.allocator(), &group[group.len - 1], &frame);
                } else {
                    b.frames.items[kept] = frame;
                    kept += 1;
                }
            }
            b.frames.shrinkRetainingCapacity(kept);
            moveByNumbers(b.frames.items[start..kept]);
            // A later declaration of one property at one offset wins, which
            // the sort keeps after the earlier.
            std.sort.insertion(CustomFrame, b.custom_frames.items[custom_start..], {}, offsetBefore(CustomFrame));
            std.sort.insertion(StepFrame, b.step_frames.items[step_start..], {}, offsetBefore(StepFrame));
            try b.custom_runs.append(b.gpa, .{ .start = custom_start, .end = @intCast(b.custom_frames.items.len) });
            try b.step_runs.append(b.gpa, .{ .start = step_start, .end = @intCast(b.step_frames.items.len) });
            try b.keyframe_rules.append(b.gpa, r);
            try b.keyframes.append(b.gpa, .{ .name = nameOf(sheet, sheet.rules[r]), .frames = &.{} });
            b.keyframes.items[b.keyframes.items.len - 1].frames.len = kept - start;
        }
        // The list of frames stops moving here, and each keyframes slices it
        // in order.
        var offset: usize = 0;
        for (b.keyframes.items) |*keyframes| {
            const len = keyframes.frames.len;
            keyframes.frames = b.frames.items[offset..][0..len];
            offset += len;
        }
    }

    /// Notes each declaration of a custom property of the keyframe `rule`,
    /// which stands where `frame` does with its easing, but those marked
    /// `!important`. Those of the same `@keyframes` begin at `start`.
    fn readCustomFrames(b: *Builder, rule: Sheet.Rule, frame: *const style.Keyframe, start: usize) Allocator.Error!void {
        const sheet = b.sheet;
        for (sheet.declarations[rule.declarations.start..rule.declarations.end]) |d| {
            if (d.important) continue;
            const name = sheet.propertyName(d);
            if (!std.mem.startsWith(u8, name, "--") and
                !(Rules.isControlColor(d) and Rules.isValidControlColor(sheet.tokens[d.value.start..d.value.end], sheet.source))) continue;
            const found: CustomFrame = .{ .offset = frame.offset, .range = frame.range, .easing = frame.easing, .name = name, .value = sheet.tokens[d.value.start..d.value.end] };
            if (found.range != null) if (earlierOf(CustomFrame, b.custom_frames.items[start..], &found)) |k| {
                _ = b.custom_frames.orderedRemove(start + k);
            };
            try b.custom_frames.append(b.gpa, found);
        }
    }

    /// Notes each value of a property of `Stepped` that the keyframe `rule`,
    /// which stands where `frame` does with its easing, declares. Those of the
    /// same `@keyframes` begin at `start`.
    fn readStepFrames(b: *Builder, rule: Sheet.Rule, frame: *const style.Keyframe, start: usize) Allocator.Error!void {
        for (b.contextual, 0..) |contextual, i| {
            const property = contextual.property;
            if (!Stepped.all.contains(property)) continue;
            if (contextual.declaration < rule.declarations.start or contextual.declaration >= rule.declarations.end) continue;
            const found: StepFrame = .{ .offset = frame.offset, .range = frame.range, .easing = frame.easing, .composition = frame.composition, .property = property, .value = Rules.contextual_value | @as(u32, @intCast(i)) };
            if (found.range != null) if (earlierOf(StepFrame, b.step_frames.items[start..], &found)) |k| {
                _ = b.step_frames.orderedRemove(start + k);
            };
            try b.step_frames.append(b.gpa, found);
        }
    }

    /// The `@keyframes` rules among `rules` and inside the `@layer` blocks,
    /// the `@media` and `@container` rules and the `@supports` rules that hold
    /// among them, by their rule's index. A container's query does not hold
    /// back the keyframes inside it (css-conditional-5 §container-rule), nor does
    /// `@starting-style` (css-transitions-2 §defining-before-change-style).
    fn findKeyframes(b: *Builder, rules: Sheet.Children, found: *std.ArrayList(u32)) Allocator.Error!void {
        var it = rules;
        while (it.next()) |r| {
            const rule = b.sheet.rules[r];
            if (rule.kind != .at) continue;
            switch (rule.at) {
                .keyframes => if (nameOf(b.sheet, rule).len != 0) try found.append(b.gpa, r),
                .media, .container, .starting_style => try b.findKeyframes(b.sheet.children(r), found),
                .layer => if (rule.block != null) try b.findKeyframes(b.sheet.children(r), found),
                .supports => if (rule.end > r + 1 and try Rules.Supports.decide(b.gpa, b.sheet, r)) try b.findKeyframes(b.sheet.children(r), found),
                else => {},
            }
        }
    }

    /// Where the value of one declaration of a keyframe goes: which read
    /// keyframe, which property, and its class in the sheet that reads it.
    const Target = struct {
        frame: u32,
        /// More than one of a shorthand.
        properties: style.Animatable.Set,
        /// The sides and the corners of them that the declaration names.
        sides: Side.Set,
        class: u32,
        name: []const u8,
        layer: ?u32,
        /// The CSS-wide keyword that it is, or that stands for one with a `var()`
        /// until an element is known.
        word: ?Style.Value,
        /// Whether it waits for an element.
        waits: bool,
        /// Whether it holds a color in a syntax that mixes in Oklab.
        is_oklab: bool,
    };

    /// Reads declaration `d` of a keyframe into `frame`, the read keyframe
    /// at `index`, or notes it for `fillValues` to read with `css.compile`.
    fn readKeyframeValue(b: *Builder, frame: *style.Keyframe, index: u32, d: Sheet.Declaration, text: *std.Io.Writer.Allocating, targets: *std.ArrayList(Target)) Allocator.Error!void {
        const sheet = b.sheet;
        const tokens = sheet.tokens[d.value.start..d.value.end];
        const needs: Rules.Needs = if (b.element == null) Rules.needsOfMoved(sheet, d) else .empty;
        const name = sheet.propertyName(d);
        var cursor: Cursor = .{ .sheet = sheet, .at = d.value.start, .end = d.value.end };
        if (std.ascii.eqlIgnoreCase(name, "animation-timing-function")) {
            const part = cursor.next() orelse return;
            if (try easingOf(b.gpa, b.points, cursor, part)) |easing| frame.easing = easing;
            return;
        }
        if (std.ascii.eqlIgnoreCase(name, "animation-composition")) {
            const part = cursor.next() orelse return;
            if (keywordOf(style.Animation.Composition, cursor, part, &composition_names)) |composition| frame.composition = composition;
            return;
        }
        const word: ?Style.Value = Customs.keywordOf(tokens, sheet.source) orelse if (needs.contains(.customs)) .unset else null;
        if (word == null and std.ascii.eqlIgnoreCase(name, "transform")) {
            var functions: std.ArrayList(style.TransformFunction) = .empty;
            defer functions.deinit(b.gpa);
            if (try readFunctions(b.gpa, b.arena.allocator(), &cursor, &functions)) {
                for (targets.items) |*target| if (target.frame == index) target.properties.remove(.transform);
                frame.transform = if (Sum.of(functions.items)) |sum| sum.transforms else .identity;
                frame.functions = try b.arena.allocator().dupe(style.TransformFunction, functions.items);
                frame.is_listed = true;
                return;
            }
        }
        const known = d.property.text() orelse return;
        const flow: logical.Flow = if (logical.followsOf(known) == null) .initial else b.flow;
        const turned = logical.turned(known, flow).property;
        const is_all = word != null and std.mem.eql(u8, known, "all");
        const set: style.Animatable.Set = if (is_all) .full else animatedBy(logical.physicalOf(turned) orelse turned);
        if (set.count() == 0) return;
        var sides: Side.Set = if (is_all) .full else .empty;
        for (Style.propertiesOf(known)) |property| sides.setUnion(sidesOf(Style.flowed(property, flow)));
        const class: u32 = @intCast(targets.items.len);
        const start = text.written().len;
        const out = &text.writer;
        out.print(".k{d} {{ ", .{class}) catch return error.OutOfMemory;
        // A shadow and an outline that name no color take the element's.
        if (b.current) |c| if (set.intersectWith(comptime .initMany(&.{ .shadow, .outline_color, .filter, .backdrop_filter })).count() != 0) {
            out.print("color: #{x:0>2}{x:0>2}{x:0>2}{x:0>2}; ", .{ c.r, c.g, c.b, c.a }) catch return error.OutOfMemory;
        };
        out.print("{s}: ", .{name}) catch return error.OutOfMemory;
        const is_waiting = word == null and needs.count() != 0;
        if (is_waiting) {
            if (!(Resolver.writeSample(out, sheet.source, tokens) catch return error.OutOfMemory)) return text.shrinkRetainingCapacity(start);
        } else out.writeAll(sheet.rangeText(d.value)) catch return error.OutOfMemory;
        out.writeAll(" }\n") catch return error.OutOfMemory;
        try targets.append(b.gpa, .{ .frame = index, .properties = set, .sides = sides, .class = class, .name = known, .layer = b.layer, .word = word, .waits = is_waiting, .is_oklab = css_color.holdsModern(tokens, sheet.source) });
    }

    /// Reads the values `targets` note with `css.compile`, and writes each
    /// into its keyframe of `frames`. A value it does not read sets
    /// nothing.
    fn fillValues(b: *Builder, text: *std.Io.Writer.Allocating, targets: []const Target, frames: []style.Keyframe) Allocator.Error!void {
        const gpa = b.gpa;
        const arena = b.arena.allocator();
        if (targets.len == 0) return;
        text.writer.writeByte(0) catch return error.OutOfMemory;
        const written = text.written();
        const source: [:0]const u8 = written[0 .. written.len - 1 :0];
        var parsed = Sheet.parse(gpa, source, null) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.ParseCss => return,
        };
        defer parsed.deinit(gpa);
        var compiled = try classes.compileFlowing(gpa, &parsed, b.flow);
        defer compiled.deinit(gpa);
        for (targets, 0..) |target, t| {
            if (target.class >= compiled.classes.len) continue;
            const compiled_class = &compiled.classes[target.class];
            const is_valid = isValid(&parsed, &compiled, target.class);
            // An `unset` that stands for a value with a `var()` gives way to one
            // that is valid, though no keyframe may hold it.
            const is_fallback = if (target.word) |word| word == .unset and b.element != null and t + 1 < targets.len else false;
            if (is_fallback) {
                const next = &targets[t + 1];
                if (next.frame == target.frame and std.mem.eql(u8, next.name, target.name) and isValid(&parsed, &compiled, next.class)) continue;
            }
            const given: keyframe_words.Given = if (target.word) |value|
                if (b.element) |element| try element.read(.{ .name = target.name, .value = value, .layer = target.layer }, b.flow) else try .standIn(arena)
            else if (target.waits and is_valid)
                try .standIn(arena)
            else
                .{ .box = compiled_class.class.box, .color = compiled_class.class.text.color, .longhands = compiled_class.longhands };
            const box = given.box;
            var longhands = given.longhands;
            if (box.background != null) {
                // The shorthand resets the layers though it names none.
                longhands.background_position = longhands.background_position orelse &.{};
                longhands.background_size = longhands.background_size orelse &.{};
            }
            const into = &frames[target.frame];
            var lengths: style.Keyframe.Lengths = .{};
            var piece: style.Keyframe = .{ .offset = into.offset, .unset = target.sides.complement() };
            const frame = &piece;
            var each = target.properties.iterator();
            while (each.next()) |property_set| switch (property_set) {
                .background => frame.background = box.background,
                .border_color => {
                    // `border` and a side of it reset the color that they name none
                    // of to `currentcolor`.
                    const own = box.border.color orelse if (is_valid and target.word == null) b.current else null;
                    const named = [4]?geometry.Color{ (longhands.border_top_color orelse null) orelse own, (longhands.border_right_color orelse null) orelse own, (longhands.border_bottom_color orelse null) orelse own, (longhands.border_left_color orelse null) orelse own };
                    const first = for (Side.of(.border_color).?, named) |side, color| {
                        if (target.sides.contains(side)) break color;
                    } else null;
                    frame.border_color = first orelse continue;
                    lengths.border_colors = classes.sideColors(first.?, named);
                },
                .border_widths => frame.border_widths = box.border.widths,
                .radius => {
                    frame.radius = box.radius orelse continue;
                    if (longhands.corner_radii) |*radii| lengths.radii = try deep.dupe(arena, @as(*const [4]style.paint.Contour.AnyRadius, radii));
                },
                .shadow => if (box.shadow) |shadow| {
                    const later: []const style.Shadow = if (box.more_shadows) |more| (if (more) |found| found.list else &.{}) else &.{};
                    frame.shadow = if (shadow) |first| try std.mem.concat(arena, style.Shadow, &.{ &.{first}, later }) else &.{};
                },
                .opacity => frame.opacity = box.opacity,
                inline .width, .height, .min_width, .max_width, .min_height, .max_height => |property| {
                    const name = @tagName(property);
                    const held = classes.lengthsOf(box);
                    const calculation = @field(held.calculations, name);
                    // No motion shows a limit of `fit-content()` that a function
                    // gives, or a length from an anchor.
                    if (calculation) |found| switch (found.*) {
                        .limit, .anchored => continue,
                        else => {},
                    };
                    @field(frame, name) = @field(box, name) orelse continue;
                    @field(lengths, name) = @field(held, name);
                    @field(lengths.calculations, name) = try deep.dupe(arena, calculation);
                    if (property == .width or property == .height) @field(lengths, "is_" ++ name ++ "_calc_size") = @field(held, "is_" ++ name ++ "_calc_size");
                },
                .flex_basis => {
                    const basis = longhands.flex_basis orelse continue;
                    frame.flex_basis = basis.length;
                    lengths.basis = basis.offset;
                    lengths.calculations.basis = try deep.dupe(arena, basis.calculation);
                },
                .padding => {
                    frame.padding = box.padding orelse continue;
                    const held = classes.lengthsOf(box);
                    lengths.padding_share = held.padding;
                    lengths.calculations.padding = try deep.dupe(arena, held.calculations.padding);
                },
                inline .row_gap, .column_gap => |property| {
                    const gap = @field(longhands, @tagName(property)) orelse continue;
                    @field(frame, @tagName(property)) = if (style.columns.isNormal(gap.distance)) @as(?style.paint.AnyDistance, null) else try deep.dupe(arena, gap);
                },
                .color => frame.color = given.color,
                // A decoration's `currentcolor` names no color a keyframe
                // holds, and sets none.
                .text_decoration_color => if (longhands.text_decoration_color) |color| {
                    frame.text_decoration_color = color;
                },
                .text_shadow => if (longhands.text_shadow) |held| if (held) |list| {
                    frame.text_shadow = try arena.dupe(style.TextShadow, list);
                },
                .transform => if (given.functions) |functions| {
                    frame.transform = .identity;
                    frame.functions = try deep.dupe(arena, functions);
                    frame.is_listed = true;
                },
                // A keyframe holds `none` as the value that moves as it
                // does: no move, no turn about an axis of no length, and a
                // scale of 1.
                .translate => if (longhands.translate) |found| {
                    frame.translate = try deep.dupe(arena, found orelse style.Translate{});
                },
                .rotate => if (longhands.rotate) |found| {
                    frame.rotate = found orelse .{ .axis = .zero };
                },
                .scale => if (longhands.scale) |found| {
                    frame.scale = found orelse .{};
                },
                .margin => {
                    const held = classes.lengthsOf(box);
                    // Nor has it one for a side that an anchor gives.
                    if (!held.calculations.margin.isMovable()) continue;
                    frame.margin = box.margin orelse continue;
                    lengths.margin = held.margin;
                    lengths.calculations.margin = try deep.dupe(arena, held.calculations.margin);
                },
                .inset => if (box.inset) |found| {
                    const held = classes.lengthsOf(box);
                    if (!held.calculations.inset.isMovable()) continue;
                    frame.inset = if (found) |inset| inset.* else .{};
                    lengths.inset = held.inset;
                    lengths.calculations.inset = try deep.dupe(arena, held.calculations.inset);
                },
                // What the compiled sheet holds goes with it, so the
                // keyframe keeps a copy.
                .filter => if (box.filter) |filters| {
                    frame.filter = try deep.dupe(arena, filters);
                },
                .backdrop_filter => if (box.backdrop_filter) |filters| {
                    frame.backdrop_filter = try deep.dupe(arena, filters);
                },
                .clip_path => if (box.clip_path) |found| {
                    frame.clip_path = if (found) |clip| @as(?style.ClipPath, try clip.dupe(arena)) else @as(?style.ClipPath, null);
                },
                .border_shape => if (longhands.border_shape) |found| {
                    frame.border_shape = if (found) |shape| kept: {
                        const kept = try arena.create(style.paint.BorderShape);
                        kept.* = try shape.dupe(arena);
                        break :kept kept;
                    } else @as(?*const style.paint.BorderShape, null);
                },
                .offset_distance => if (longhands.offset_distance) |found| {
                    frame.offset_distance = try deep.dupe(arena, found);
                },
                .offset_rotate => frame.offset_rotate = longhands.offset_rotate,
                .visibility => frame.visibility = longhands.visibility,
                .outline_color => if (longhands.outline_color) |color| {
                    frame.outline_color = color orelse b.current;
                },
                .outline_width => frame.outline_width = longhands.outline_width,
                // `inset` takes the width that the keyframe names before it.
                .outline_offset => if (longhands.outline_offset) |offset| {
                    frame.outline_offset = offset orelse -(into.outline_width orelse (style.Outline{}).width);
                },
                .outline_style => frame.outline_style = longhands.outline_style,
                .pointer_events => frame.pointer_events = longhands.pointer_events,
                inline .transform_origin, .perspective_origin => |origin| {
                    const name = @tagName(origin);
                    const pivot: style.Pivot = @field(given, name) orelse .init(@field(box, name) orelse continue, @field(classes.lengthsOf(box), name));
                    @field(frame, name) = try deep.dupe(arena, pivot);
                },
                inline .background_position_x, .background_position_y => |axis| @field(frame, @tagName(axis)) = try placesOf(arena, &longhands, axis),
                .background_size => if (longhands.background_size) |sizes| {
                    frame.background_size = if (sizes.len == 0) &.{.auto} else try deep.dupe(arena, sizes);
                },
                .object_position => if (longhands.object_position) |at| {
                    frame.object_position = try deep.dupe(arena, at);
                },
            };
            piece.lengths = &lengths;
            if (target.is_oklab) piece.oklab = target.properties.intersectWith(style.Animatable.colored);
            try merge(arena, into, &piece);
        }
    }

    /// The place of each background layer along `axis` that `longhands` give,
    /// copied into `arena`, or null where they give none.
    fn placesOf(arena: Allocator, longhands: *const classes.Longhands, comptime axis: style.Animatable) Allocator.Error!?[]const style.paint.AnyDistance {
        if (@field(longhands, @tagName(axis))) |own| if (own.len != 0) return try deep.dupe(arena, own);
        const both = longhands.background_position orelse return null;
        if (both.len == 0) return &.{.{}};
        const places = try arena.alloc(style.paint.AnyDistance, both.len);
        for (places, both) |*place, at| place.* = try deep.dupe(arena, if (axis == .background_position_x) at.x else at.y);
        return places;
    }

    /// Whether the property of class `class` of `sheet` takes the value there.
    fn isValid(sheet: *const Sheet, compiled: *const classes.Compiled, class: u32) bool {
        if (class >= compiled.classes.len) return false;
        const own = sheet.rules[class].declarations;
        return for (compiled.unmapped) |unmapped| {
            if (unmapped.declaration >= own.start and unmapped.declaration < own.end and unmapped.reason == .value) break false;
        } else true;
    }

    /// Reads every declaration of motion in a rule that applies: those inside
    /// `@media` and `@container` too, which `resolve` gets only while their
    /// conditions hold (css-conditional-3 §processing), and those straight
    /// inside a group rule nested in a style rule (CSS Nesting
    /// §nested-group-rules).
    fn readDeclarations(b: *Builder) Allocator.Error!void {
        const sheet = b.sheet;
        b.runs = try b.gpa.alloc(Sheet.Range, sheet.rules.len);
        @memset(b.runs, .empty);
        // The names of `transition` and its longhands lie side by side in
        // the sorted list of names.
        const first = comptime @backingInt(properties.lookup("transition").?);
        const last = comptime @backingInt(properties.lookup("transition-timing-function").?);
        b.shows_transforms = b.showsTransforms();
        b.has_transitions = for (sheet.declarations) |declaration| {
            const at = @backingInt(declaration.property);
            if (at >= first and at <= last) break true;
        } else false;
        for (sheet.rules, 0..) |rule, r| {
            if (!b.index.hasDeclarations(@intCast(r)) or b.starting_rules.isSet(r)) continue;
            const start: u32 = @intCast(b.reads.items.len);
            try b.readRun(rule.declarations);
            var inside = sheet.children(@intCast(r));
            while (inside.next()) |child| {
                if (sheet.rules[child].kind == .nested_declarations) try b.readRun(sheet.rules[child].declarations);
            }
            b.runs[r] = .{ .start = start, .end = @intCast(b.reads.items.len) };
        }
    }

    /// Reads every declaration inside `@starting-style` that applies there,
    /// rule by rule, as the values it gives, which `css.compile` reads as
    /// it reads a keyframe's.
    fn readStarting(b: *Builder) Allocator.Error!void {
        const sheet = b.sheet;
        b.starting_runs = try b.gpa.alloc(Sheet.Range, sheet.rules.len);
        @memset(b.starting_runs, .empty);
        var text: std.Io.Writer.Allocating = .init(b.gpa);
        defer text.deinit();
        var targets: std.ArrayList(Target) = .empty;
        defer targets.deinit(b.gpa);
        var frames: std.ArrayList(style.Keyframe) = .empty;
        defer frames.deinit(b.gpa);
        for (sheet.rules, 0..) |rule, r| {
            if (!b.starting_rules.isSet(r) or !b.index.hasDeclarations(@intCast(r))) continue;
            const start: u32 = @intCast(b.startings.items.len);
            b.layer = b.layers[r];
            try b.readStartingRun(rule.declarations, &text, &targets, &frames);
            var inside = sheet.children(@intCast(r));
            while (inside.next()) |child| {
                if (sheet.rules[child].kind == .nested_declarations) try b.readStartingRun(sheet.rules[child].declarations, &text, &targets, &frames);
            }
            b.starting_runs[r] = .{ .start = start, .end = @intCast(b.startings.items.len) };
        }
        try b.fillValues(&text, targets.items, frames.items);
        for (b.startings.items, frames.items) |*read, frame| read.values = frame;
    }

    fn readStartingRun(b: *Builder, range: Sheet.Range, text: *std.Io.Writer.Allocating, targets: *std.ArrayList(Target), frames: *std.ArrayList(style.Keyframe)) Allocator.Error!void {
        for (range.start..range.end) |d| {
            // What `Rules` skips for another reason applies nowhere.
            const found = std.sort.binarySearch(Rules.Skipped, b.skipped, @as(u32, @intCast(d)), orderSkipped) orelse continue;
            if (b.skipped[found].reason != .starting) continue;
            const declaration = b.sheet.declarations[d];
            var frame: style.Keyframe = .{ .offset = 0 };
            try b.readKeyframeValue(&frame, @intCast(frames.items.len), declaration, text, targets);
            const is_flowed = isFlowRelative(declaration);
            b.follows_flow = b.follows_flow or is_flowed;
            try frames.append(b.gpa, frame);
            const is_waiting = b.has_zoom or Rules.needsOfMoved(b.sheet, declaration).count() != 0;
            try b.startings.append(b.gpa, .{ .declaration = @intCast(d), .important = declaration.important, .values = frame, .layer = b.layer.?, .waits = is_waiting, .is_flowed = is_flowed });
        }
    }

    fn readRun(b: *Builder, range: Sheet.Range) Allocator.Error!void {
        if (range.start == range.end or b.isConditioned(range.start)) return;
        for (range.start..range.end) |d| try b.readDeclaration(@intCast(d));
    }

    /// Whether `Rules` skipped declaration `d` because its rule does not apply,
    /// as one inside `@supports` whose condition is false, or inside a group
    /// rule zui does not evaluate. Every declaration of such a rule is skipped
    /// so.
    fn isConditioned(b: *const Builder, d: u32) bool {
        const found = std.sort.binarySearch(Rules.Skipped, b.skipped, d, orderSkipped) orelse return false;
        return b.skipped[found].reason == .condition;
    }

    fn orderSkipped(d: u32, skipped: Rules.Skipped) std.math.Order {
        return std.math.order(d, skipped.declaration);
    }

    /// Reads declaration `d`, when it is one of motion and its value is
    /// valid, into a read and its items.
    fn readDeclaration(b: *Builder, d: u32) Allocator.Error!void {
        const sheet = b.sheet;
        const declaration = sheet.declarations[d];
        const name = sheet.propertyName(declaration);
        const kind = shorthandOf(name) orelse return;
        const mark = b.items.items.len;
        var read: Read = .{ .declaration = d, .important = declaration.important, .sets = .empty, .lists = .initFill(.empty) };
        const is_read = if (std.meta.eql(kind, .{ .longhand = .transform }))
            try b.readTransform(d, &read)
        else if (b.waits(kind, declaration, &read))
            try b.mayCompute(kind, declaration.value, read.needs)
        else
            try b.readValue(kind, declaration.value, &read);
        if (!is_read) {
            b.items.shrinkRetainingCapacity(mark);
            return;
        }
        try b.reads.append(b.gpa, read);
    }

    const Kind = union(enum) { transition, animation, longhand: Longhand };

    /// Reads `value`, that of a declaration of `kind`, but of no transform.
    /// Returns whether it is valid.
    fn readValue(b: *Builder, kind: Kind, value: Sheet.Range, read: *Read) Allocator.Error!bool {
        return switch (kind) {
            .transition => b.readTransition(value, read),
            .animation => b.readAnimation(value, read),
            .longhand => |longhand| b.readLonghand(value, longhand, read),
        };
    }

    /// Whether the value of `declaration`, one of `kind`, needs the element it
    /// applies to. `read` then holds what it needs and sets.
    fn waits(b: *Builder, kind: Kind, declaration: Sheet.Declaration, read: *Read) bool {
        const needs = Rules.needsOf(b.sheet.tokens[declaration.value.start..declaration.value.end], b.sheet.source, .opacity);
        const sizes: Rules.Needs = if (Measured.isReading(declaration.property)) Measured.sizes else .empty;
        read.needs = needs.intersectWith(sizes.unionWith(.initMany(&.{ .customs, .attributes, .siblings })));
        if (read.needs.count() == 0) return false;
        read.sets = switch (kind) {
            .transition => .initMany(&transition_longhands),
            .animation => .initMany(&animation_longhands),
            .longhand => |longhand| .initOne(longhand),
        };
        if (read.sets.contains(.interpolate_size)) b.sets_sizes = true;
        return true;
    }

    /// Whether `value`, that of a declaration of `kind` which needs `needs`,
    /// may be valid. One with a substitution may be whatever it is
    /// (css-values-5 §resolve-property), and one that only counts siblings or
    /// measures the element has the type it has with any number (css-values-5
    /// §tree-counting).
    fn mayCompute(b: *Builder, kind: Kind, value: Sheet.Range, needs: Rules.Needs) Allocator.Error!bool {
        if (needs.contains(.customs) or needs.contains(.attributes)) return true;
        var sample: std.Io.Writer.Allocating = .init(b.gpa);
        defer sample.deinit();
        const tokens = b.sheet.tokens[value.start..value.end];
        sample.writer.writeAll("x { x: ") catch return error.OutOfMemory;
        if (!(Resolver.writeSampleOf(&sample.writer, b.sheet.source, .opacity, tokens) catch return error.OutOfMemory)) return false;
        sample.writer.writeAll(" }\x00") catch return error.OutOfMemory;
        const written = sample.written();
        var sheet = try Sheet.parseRecovering(b.gpa, written[0 .. written.len - 1 :0]);
        defer sheet.deinit(b.gpa);
        if (sheet.declarations.len != 1) return false;
        const whole = b.sheet;
        b.sheet = &sheet;
        defer b.sheet = whole;
        const mark = b.items.items.len;
        defer b.items.shrinkRetainingCapacity(mark);
        var read: Read = .{ .declaration = 0, .important = false, .sets = .empty, .lists = .initFill(.empty) };
        return b.readValue(kind, sheet.declarations[0].value, &read);
    }

    fn shorthandOf(name: []const u8) ?Kind {
        if (std.ascii.eqlIgnoreCase(name, "transition")) return .transition;
        if (std.ascii.eqlIgnoreCase(name, "animation")) return .animation;
        inline for (@typeInfo(Longhand).@"enum".field_names) |field| {
            const css_name = comptime dashed(field);
            if (std.ascii.eqlIgnoreCase(name, css_name)) return .{ .longhand = @field(Longhand, field) };
        }
        return null;
    }

    fn dashed(comptime field: []const u8) []const u8 {
        comptime {
            var buffer: [field.len]u8 = undefined;
            for (field, &buffer) |c, *out| out.* = if (c == '_') '-' else c;
            const final = buffer;
            return &final;
        }
    }

    /// Reads `value` into the longhands `longhands` of `read` when it is a
    /// CSS-wide keyword, and returns whether it is one. `settleWinners`
    /// resolves one that inherits for each element.
    fn readKeyword(b: *Builder, value: Sheet.Range, read: *Read, longhands: []const Longhand) Allocator.Error!bool {
        var cursor: Cursor = .{ .sheet = b.sheet, .at = value.start, .end = value.end };
        const part = cursor.next() orelse return false;
        if (cursor.next() != null or cursor.nextItem()) return false;
        const is_wide = for ([_][]const u8{ "initial", "inherit", "unset", "revert", "revert-layer", "revert-rule" }) |keyword| {
            if (cursor.isIdent(part, keyword)) break true;
        } else false;
        if (!is_wide) return false;
        for (longhands) |longhand| {
            if (cursor.isIdent(part, "initial")) try b.setInitial(read, longhand) else try b.setUnset(read, longhand);
            if (cursor.isIdent(part, "inherit")) read.inherits.insert(longhand);
        }
        return true;
    }

    /// Sets `longhand` as `unset` does: to its initial value, or
    /// `interpolate-size`, which inherits, to the parent's (css-cascade-5
    /// §inherit-initial).
    fn setUnset(b: *Builder, read: *Read, longhand: Longhand) Allocator.Error!void {
        try b.setInitial(read, longhand);
        if (longhand == .interpolate_size) read.inherits.insert(longhand);
    }

    /// The item of `transition-property` that `word` names.
    fn namedItem(b: *Builder, word: []const u8) Allocator.Error!Item {
        const item = propertyItem(word);
        if (item == .axis) {
            b.names_axes = true;
            b.follows_flow = true;
        }
        if (item != .custom or !b.keeps_names) return item;
        return .{ .custom = try b.arena.allocator().dupe(u8, word) };
    }

    /// The initial value of `longhand`.
    fn initialOf(longhand: Longhand) Item {
        return switch (longhand) {
            .transition_property => .{ .properties = .full },
            .transition_duration, .transition_delay, .animation_delay => .{ .time = .zero },
            .animation_duration => .auto,
            .transition_timing_function, .animation_timing_function => .{ .easing = .ease },
            .transition_behavior => .{ .allows_discrete = false },
            .animation_name => .{ .keyframes = null },
            .animation_iteration_count => .{ .count = 1 },
            .animation_direction => .{ .direction = .normal },
            .animation_fill_mode => .{ .fill = .none },
            .animation_play_state => .{ .play_state = .running },
            .transform => .{ .transform = null },
            .animation_composition => .{ .composition = .replace },
            .interpolate_size => .{ .sizes = .numeric_only },
        };
    }

    fn setInitial(b: *Builder, read: *Read, longhand: Longhand) Allocator.Error!void {
        const start: u32 = @intCast(b.items.items.len);
        try b.items.append(b.gpa, initialOf(longhand));
        read.sets.insert(longhand);
        read.lists.set(longhand, .{ .start = start, .end = start + 1 });
    }

    /// Reads a longhand's list. Returns whether it is valid.
    fn readLonghand(b: *Builder, value: Sheet.Range, longhand: Longhand, read: *Read) Allocator.Error!bool {
        if (try b.readKeyword(value, read, &.{longhand})) return true;
        var cursor: Cursor = .{ .sheet = b.sheet, .at = value.start, .end = value.end };
        const start: u32 = @intCast(b.items.items.len);
        while (true) {
            if (longhand == .transition_property) {
                // `none` alone, or names, each moving what it names.
                const part = cursor.next() orelse return false;
                if (cursor.tag(part.start) != .ident or part.end != part.start + 1 or cursor.next() != null) return false;
                if (isReserved(cursor.text(part.start))) {
                    var rest = cursor;
                    if (!cursor.isIdent(part, "none") or b.items.items.len != start or rest.nextItem()) return false;
                }
                const item = try b.namedItem(cursor.text(part.start));
                if (item == .custom) b.moves_customs = true;
                try b.items.append(b.gpa, item);
            } else {
                const part = cursor.next() orelse return false;
                const item: Item = switch (longhand) {
                    .transition_property => unreachable,
                    .transition_duration => .{ .time = timeOf(cursor, part, values.Accepts.time.nonNegative()) orelse return false },
                    .animation_duration => if (cursor.isIdent(part, "auto")) .auto else .{ .time = timeOf(cursor, part, values.Accepts.time.nonNegative()) orelse return false },
                    .transition_delay, .animation_delay => .{ .time = timeOf(cursor, part, .time) orelse return false },
                    .transition_timing_function, .animation_timing_function => .{ .easing = (try easingOf(b.gpa, b.points, cursor, part)) orelse return false },
                    .transition_behavior => .{ .allows_discrete = keywordOf(bool, cursor, part, &behavior_names) orelse return false },
                    .animation_name => .{ .keyframes = b.keyframesNamed(cursor, part) orelse return false },
                    .animation_iteration_count => .{ .count = countOf(cursor, part) orelse return false },
                    .animation_direction => .{ .direction = keywordOf(motion.css.Direction, cursor, part, &direction_names) orelse return false },
                    .animation_fill_mode => .{ .fill = keywordOf(motion.css.Fill, cursor, part, &fill_names) orelse return false },
                    .animation_play_state => .{ .play_state = keywordOf(style.Animation.PlayState, cursor, part, &play_state_names) orelse return false },
                    .animation_composition => .{ .composition = keywordOf(style.Animation.Composition, cursor, part, &composition_names) orelse return false },
                    .interpolate_size => .{ .sizes = keywordOf(style.InterpolateSize, cursor, part, &sizes_names) orelse return false },
                    .transform => unreachable,
                };
                if (cursor.next() != null) return false;
                // `interpolate-size` takes one value, not a list.
                if (item == .sizes) {
                    if (b.items.items.len != start) return false;
                    b.sets_sizes = true;
                }
                if (item == .allows_discrete and item.allows_discrete) b.moves_customs = true;
                try b.items.append(b.gpa, item);
            }
            if (!cursor.nextItem()) break;
        }
        read.sets.insert(longhand);
        read.lists.set(longhand, .{ .start = start, .end = @intCast(b.items.items.len) });
        return true;
    }

    /// The keyframes `animation-name` names: `none`, an identifier or a
    /// string, as an index into `keyframes`, or null for none. The outer
    /// null is a value that is no name.
    fn keyframesNamed(b: *const Builder, cursor: Cursor, part: Cursor.Part) ??u32 {
        if (part.end != part.start + 1) return null;
        const token_text = cursor.text(part.start);
        const name = switch (cursor.tag(part.start)) {
            .ident => if (std.ascii.eqlIgnoreCase(token_text, "none")) return @as(?u32, null) else if (isReserved(token_text)) return null else token_text,
            .string => if (token_text.len > 2) token_text[1 .. token_text.len - 1] else return null,
            else => return null,
        };
        var found: ?u32 = null;
        for (b.keyframes.items, b.keyframe_rules.items, 0..) |keyframes, r, i| {
            if (!values.eqlCustomName(keyframes.name, name)) continue;
            if (found) |earlier| if (b.layers[r] < b.layers[b.keyframe_rules.items[earlier]]) continue;
            found = @intCast(i);
        }
        return found;
    }

    /// Whether keyframes of a transform leave an end to the element's own or
    /// may go over it.
    fn showsTransforms(b: *const Builder) bool {
        const composition = comptime properties.lookup("animation-composition").?;
        const composes = for (b.sheet.declarations) |declaration| {
            if (declaration.property == composition) break true;
        } else false;
        for (b.keyframes.items) |*keyframes| {
            var first: ?f32 = null;
            var last: f32 = 0;
            for (keyframes.frames) |*frame| if (frame.transform != null) {
                first = first orelse frame.offset;
                last = frame.offset;
            };
            if (first) |start| if (composes or start > 0 or last < 1) return true;
        }
        return false;
    }

    /// Reads a declaration of `transform` as its list of functions, in a
    /// sheet that moves its functions and when the cascade applies it.
    /// A value that needs the element, such as one in `em`, goes into
    /// `waiting_transforms`, and a keyword still wins over the declarations
    /// below it, with no list. Returns whether it is read.
    fn readTransform(b: *Builder, d: u32, read: *Read) Allocator.Error!bool {
        if (!(b.has_transitions or b.shows_transforms) or b.isSkipped(d)) return false;
        const value = b.sheet.declarations[d].value;
        var list: ?*const style.TransformList = null;
        var cursor: Cursor = .{ .sheet = b.sheet, .at = value.start, .end = value.end };
        var functions: std.ArrayList(style.TransformFunction) = .empty;
        defer functions.deinit(b.gpa);
        if (try readFunctions(b.gpa, b.arena.allocator(), &cursor, &functions)) {
            const kept = try b.arena.allocator().create(style.TransformList);
            kept.* = .{ .functions = try b.arena.allocator().dupe(style.TransformFunction, functions.items) };
            list = kept;
        } else if (Rules.needsOf(b.sheet.tokens[value.start..value.end], b.sheet.source, .background).count() != 0) {
            const kept = try b.arena.allocator().create(style.TransformList);
            kept.* = .none;
            try b.waiting_transforms.put(b.gpa, kept, d);
            list = kept;
        }
        const start: u32 = @intCast(b.items.items.len);
        try b.items.append(b.gpa, .{ .transform = list });
        read.sets.insert(.transform);
        read.lists.set(.transform, .{ .start = start, .end = start + 1 });
        return true;
    }

    /// Whether `Rules` skipped declaration `d`, for any reason.
    fn isSkipped(b: *const Builder, d: u32) bool {
        return std.sort.binarySearch(Rules.Skipped, b.skipped, d, orderSkipped) != null;
    }

    /// Reads the `transition` shorthand, whose items each hold a property,
    /// a duration, an easing, a delay and a behavior in any order. Returns
    /// whether it is valid.
    fn readTransition(b: *Builder, value: Sheet.Range, read: *Read) Allocator.Error!bool {
        const longhands = transition_longhands;
        if (try b.readKeyword(value, read, &longhands)) return true;
        var lists: [longhands.len]std.ArrayList(Item) = @splat(.empty);
        defer for (&lists) |*list| list.deinit(b.gpa);
        var cursor: Cursor = .{ .sheet = b.sheet, .at = value.start, .end = value.end };
        while (true) {
            var property: ?Item = null;
            var duration: ?std.Io.Duration = null;
            var easing: ?motion.Easing = null;
            var delay: ?std.Io.Duration = null;
            var behavior: ?bool = null;
            while (cursor.next()) |part| {
                if (timeOf(cursor, part, if (duration == null) values.Accepts.time.nonNegative() else .time)) |time| {
                    if (duration == null) duration = time else if (delay == null) delay = time else return false;
                } else if (try easingOf(b.gpa, b.points, cursor, part)) |found| {
                    if (easing != null) return false;
                    easing = found;
                } else if (keywordOf(bool, cursor, part, &behavior_names)) |allows| {
                    if (behavior != null) return false;
                    behavior = allows;
                } else if (cursor.tag(part.start) == .ident and part.end == part.start + 1) {
                    if (property != null) return false;
                    if (isReserved(cursor.text(part.start))) {
                        // `none` is the whole of the list.
                        var rest = cursor;
                        while (rest.next() != null) {}
                        if (!cursor.isIdent(part, "none") or lists[0].items.len != 0 or rest.nextItem()) return false;
                    }
                    property = try b.namedItem(cursor.text(part.start));
                } else return false;
            }
            const item = property orelse Item{ .properties = .full };
            if (item == .custom or behavior == true) b.moves_customs = true;
            try lists[0].append(b.gpa, item);
            try lists[1].append(b.gpa, .{ .time = duration orelse .zero });
            try lists[2].append(b.gpa, .{ .easing = easing orelse .ease });
            try lists[3].append(b.gpa, .{ .time = delay orelse .zero });
            try lists[4].append(b.gpa, .{ .allows_discrete = behavior orelse false });
            if (!cursor.nextItem()) break;
        }
        for (longhands, &lists) |longhand, *list| {
            const start: u32 = @intCast(b.items.items.len);
            try b.items.appendSlice(b.gpa, list.items);
            read.sets.insert(longhand);
            read.lists.set(longhand, .{ .start = start, .end = @intCast(b.items.items.len) });
        }
        return true;
    }

    /// Reads the `animation` shorthand, whose items each hold a name, a
    /// duration, an easing, a delay, an iteration count, a direction, a
    /// fill mode and a play state in any order. A keyword of another
    /// longhand is that longhand's while it has none, and else the name.
    /// Returns whether it is valid.
    fn readAnimation(b: *Builder, value: Sheet.Range, read: *Read) Allocator.Error!bool {
        const longhands = animation_longhands;
        if (try b.readKeyword(value, read, &longhands)) return true;
        var lists: [8]std.ArrayList(Item) = @splat(.empty);
        defer for (&lists) |*list| list.deinit(b.gpa);
        var cursor: Cursor = .{ .sheet = b.sheet, .at = value.start, .end = value.end };
        while (true) {
            var item: [8]?Item = @splat(null);
            while (cursor.next()) |part| {
                const time = timeOf(cursor, part, if (item[1] == null) values.Accepts.time.nonNegative() else .time);
                const easing = if (item[2] == null and time == null) try easingOf(b.gpa, b.points, cursor, part) else null;
                const count = if (item[4] == null and time == null) countOf(cursor, part) else null;
                if (time) |found| {
                    if (item[1] == null) item[1] = .{ .time = found } else if (item[3] == null) item[3] = .{ .time = found } else return false;
                } else if (easing) |found| {
                    item[2] = .{ .easing = found };
                } else if (item[1] == null and cursor.isIdent(part, "auto")) {
                    item[1] = .auto;
                } else if (count) |found| {
                    item[4] = .{ .count = found };
                } else if (item[5] == null and keywordOf(motion.css.Direction, cursor, part, &direction_names) != null) {
                    item[5] = .{ .direction = keywordOf(motion.css.Direction, cursor, part, &direction_names).? };
                } else if (item[6] == null and keywordOf(motion.css.Fill, cursor, part, &fill_names) != null) {
                    item[6] = .{ .fill = keywordOf(motion.css.Fill, cursor, part, &fill_names).? };
                } else if (item[7] == null and keywordOf(style.Animation.PlayState, cursor, part, &play_state_names) != null) {
                    item[7] = .{ .play_state = keywordOf(style.Animation.PlayState, cursor, part, &play_state_names).? };
                } else if (item[0] == null) {
                    item[0] = .{ .keyframes = b.keyframesNamed(cursor, part) orelse return false };
                } else return false;
            }
            for (&lists, item, longhands) |*list, found, longhand| try list.append(b.gpa, found orelse initialOf(longhand));
            if (!cursor.nextItem()) break;
        }
        for (longhands, &lists) |longhand, *list| {
            const start: u32 = @intCast(b.items.items.len);
            try b.items.appendSlice(b.gpa, list.items);
            read.sets.insert(longhand);
            read.lists.set(longhand, .{ .start = start, .end = @intCast(b.items.items.len) });
        }
        return true;
    }
};

/// Whether `name` is no `<custom-ident>` that names keyframes
/// (css-values-4 §custom-idents).
fn isReserved(name: []const u8) bool {
    return Style.Value.keyword(name) != null or std.ascii.eqlIgnoreCase(name, "default") or std.ascii.eqlIgnoreCase(name, "none");
}

/// The name of a `@keyframes` rule: an identifier or a string, or empty for
/// a rule that is invalid as it has none.
fn nameOf(sheet: *const Sheet, rule: Sheet.Rule) []const u8 {
    var cursor: Cursor = .{ .sheet = sheet, .at = rule.prelude.start, .end = rule.prelude.end };
    const part = cursor.next() orelse return "";
    const text = cursor.text(part.start);
    return switch (cursor.tag(part.start)) {
        .ident => if (isReserved(text)) "" else text,
        .string => if (text.len >= 2) text[1 .. text.len - 1] else "",
        else => "",
    };
}

/// The order that a sort gives keyframes, each a `Frame`: by their offset, and
/// after them those that name a range, whose order it keeps.
fn offsetBefore(comptime Frame: type) fn (void, Frame, Frame) bool {
    return struct {
        fn isBefore(_: void, a: Frame, b: Frame) bool {
            if (a.range != null) return false;
            return b.range != null or a.offset < b.offset;
        }
    }.isBefore;
}

/// The one of `frames`, each a `Frame`, that `later` takes the place of: at the
/// same offset of the same range with the same easing and composition, and of
/// the same property where a frame is one of a property.
fn earlierOf(comptime Frame: type, frames: []const Frame, later: *const Frame) ?usize {
    return for (frames, 0..) |*frame, i| {
        if (frame.range != later.range or frame.offset != later.offset or !std.meta.eql(frame.easing, later.easing)) continue;
        if (@hasField(Frame, "composition") and frame.composition != later.composition) continue;
        if (@hasField(Frame, "name") and !values.eqlCustomName(@field(frame, "name"), @field(later, "name"))) continue;
        if (@hasField(Frame, "property") and @field(frame, "property") != @field(later, "property")) continue;
        break i;
    } else null;
}

/// The range that the part `part` of a keyframe's selector names, or null.
fn rangeNameOf(cursor: Cursor, part: Cursor.Part) ?RangeName {
    var reader: values.Reader = .{ .tokens = cursor.sheet.tokens[part.start..part.end], .source = cursor.sheet.source };
    return css_timelines.keywordOf(RangeName, &reader);
}

/// The part `part` of a keyframe's selector as a share of 1, or null for no
/// percentage.
fn shareOf(cursor: Cursor, part: Cursor.Part) ?f32 {
    if (part.end != part.start + 1 or cursor.tag(part.start) != .percentage) return null;
    return @floatCast(tokenizer.numberValue(cursor.text(part.start)) / 100);
}

/// Puts what `later` sets over `earlier`, which stands at the same offset, with
/// lengths in `arena`.
fn merge(arena: Allocator, earlier: *style.Keyframe, later: *const style.Keyframe) Allocator.Error!void {
    if (later.easing) |easing| earlier.easing = easing;
    if (later.functions) |functions| {
        earlier.functions = functions;
        earlier.is_listed = later.is_listed;
    }
    var merging: Merging = .init(earlier);
    for (std.enums.values(style.Animatable)) |property| if (later.sets(property)) merging.add(later, property);
    try merging.finish(arena);
}

/// Gathers what several declarations set in one keyframe, each side and each
/// corner by itself (css-animations-1 §keyframes), with what its lengths hold
/// past its fields.
const Merging = struct {
    into: *style.Keyframe,
    lengths: style.Keyframe.Lengths,
    radii: [4]style.paint.Contour.AnyRadius,

    const side_names = [_][]const u8{ "top", "right", "bottom", "left" };
    const corner_names = [_][]const u8{ "top_left", "top_right", "bottom_right", "bottom_left" };

    fn init(into: *style.Keyframe) Merging {
        const lengths = into.lengthsOf();
        return .{ .into = into, .lengths = lengths.*, .radii = if (lengths.radii) |radii| radii.* else @splat(.box) };
    }

    /// Takes what `from` sets of `property`.
    fn add(merging: *Merging, from: *const style.Keyframe, property: style.Animatable) void {
        if (from.sets(property)) merging.into.oklab.setPresent(property, from.oklab.contains(property));
        if (Side.of(property)) |sides| {
            for (sides) |side| if (from.setsSide(side)) merging.addSide(from, side, side);
            return;
        }
        const lengths = from.lengthsOf();
        switch (property) {
            .padding, .margin, .inset, .border_widths, .radius, .border_color => unreachable,
            inline .width, .height, .min_width, .max_width, .min_height, .max_height => |size| {
                const name = @tagName(size);
                @field(merging.into, name) = @field(from, name);
                @field(merging.lengths, name) = @field(lengths, name);
                @field(merging.lengths.calculations, name) = @field(lengths.calculations, name);
                const mark = "is_" ++ name ++ "_calc_size";
                if (@hasField(style.Keyframe.Lengths, mark)) @field(merging.lengths, mark) = @field(lengths, mark);
            },
            .flex_basis => {
                merging.into.flex_basis = from.flex_basis;
                merging.lengths.basis = lengths.basis;
                merging.lengths.calculations.basis = lengths.calculations.basis;
            },
            inline else => |other| @field(merging.into, @tagName(other)) = @field(from, @tagName(other)),
        }
    }

    /// Takes the side `source` of `from`, which sets it, as `side` of the same
    /// property.
    fn addSide(merging: *Merging, from: *const style.Keyframe, source: Side, side: Side) void {
        const into = merging.into;
        const sides = Side.of(side.whole()).?;
        const lengths = from.lengthsOf();
        const first = @backingInt(sides[0]);
        const at = @backingInt(side) - first;
        const source_at = @backingInt(source) - first;
        switch (side.whole()) {
            inline .padding, .margin, .inset, .border_widths => |property| {
                const name = @tagName(property);
                if (@field(into, name) == null) {
                    @field(into, name) = .{};
                    into.unset.setUnion(.initMany(&sides));
                }
                move(@TypeOf(@field(into, name).?), &side_names, &@field(into, name).?, at, &@field(from, name).?, source_at);
                if (property == .border_widths) return into.unset.remove(side);
                const more = if (property == .padding) "padding_share" else name;
                move(geometry.Edges, &side_names, &@field(merging.lengths, more), at, &@field(lengths, more), source_at);
                move(style.CalculatedSides, &side_names, &@field(merging.lengths.calculations, name), at, &@field(lengths.calculations, name), source_at);
            },
            .radius => {
                if (into.radius == null) {
                    into.radius = .all(0);
                    into.unset.setUnion(.initMany(&sides));
                }
                move(geometry.Corners, &corner_names, &into.radius.?, at, &from.radius.?, source_at);
                merging.radii[at] = if (lengths.radii) |radii| radii[source_at] else .box;
            },
            .border_color => {
                into.oklab.setPresent(.border_color, from.oklab.contains(.border_color));
                const own = from.border_color.?;
                if (into.border_color == null) {
                    into.border_color = own;
                    into.unset.setUnion(.initMany(&sides));
                }
                if (merging.lengths.border_colors == null) merging.lengths.border_colors = .all(into.border_color.?);
                move(style.BorderColors, &side_names, &merging.lengths.border_colors.?, at, &(lengths.border_colors orelse .all(own)), source_at);
            },
            else => unreachable,
        }
        into.unset.remove(side);
    }

    /// Puts the field that `names` lists at `source_at` of `source` where it lists
    /// `at` of `target`.
    fn move(comptime T: type, comptime names: []const []const u8, target: *T, at: usize, source: *const T, source_at: usize) void {
        const value = switch (source_at) {
            inline 0...3 => |i| @field(source, names[i]),
            else => unreachable,
        };
        switch (at) {
            inline 0...3 => |i| @field(target, names[i]) = value,
            else => unreachable,
        }
    }

    /// Writes the lengths of what it took into the keyframe, in `arena`.
    fn finish(merging: *Merging, arena: Allocator) Allocator.Error!void {
        const has_radii = for (merging.radii) |radius| {
            if (radius != .box) break true;
        } else false;
        merging.lengths.radii = null;
        if (has_radii) {
            const radii = try arena.create([4]style.paint.Contour.AnyRadius);
            radii.* = merging.radii;
            merging.lengths.radii = radii;
        }
        if (merging.lengths.border_colors) |*colors| {
            // What a side that the keyframe leaves out holds is no color of it.
            const first = for (Side.of(.border_color).?, colors.sides()) |side, color| {
                if (!merging.into.unset.contains(side)) break color;
            } else unreachable;
            inline for (side_names) |name| {
                if (merging.into.unset.contains(@field(Side, "border_" ++ name ++ "_color"))) @field(colors, name) = first;
            }
            merging.into.border_color = first;
            if (colors.isUniform()) merging.lengths.border_colors = null;
        }
        merging.into.lengths = null;
        if (std.meta.eql(merging.lengths, style.Keyframe.Lengths{})) return;
        const lengths = try arena.create(style.Keyframe.Lengths);
        lengths.* = merging.lengths;
        merging.into.lengths = lengths;
    }
};

/// Has `frames` move by their `Transforms` where each list of functions fits
/// its own and no two differ in the kind of a function, since the numbers of
/// `Transforms` then move as the lists do.
fn moveByNumbers(frames: []style.Keyframe) void {
    var longest: Sum = .{};
    for (frames) |*frame| {
        const sum = Sum.of(frame.functions orelse continue) orelse return;
        const len = @min(sum.len, longest.len);
        if (!std.mem.eql(Sum.Kind, sum.kinds[0..len], longest.kinds[0..len])) return;
        if (sum.len > longest.len) longest = sum;
    }
    for (frames) |*frame| frame.is_listed = false;
}

/// A list of functions as `style.Transforms` holds one: translations, then a
/// turn about each of x, y and z, then a scale.
const Sum = struct {
    transforms: style.Transforms = .identity,
    kinds: [8]Kind = undefined,
    len: u8 = 0,

    /// In the order `style.Transforms` applies them.
    const Kind = enum(u8) { translate, rotate_x, rotate_y, rotate_z, scale };

    /// Null for a list that does not fit.
    fn of(functions: []const style.TransformFunction) ?Sum {
        var sum: Sum = .{};
        if (functions.len > sum.kinds.len) return null;
        for (functions) |function| {
            const kind = sum.add(function) orelse return null;
            if (sum.len != 0) switch (std.math.order(@backingInt(sum.kinds[sum.len - 1]), @backingInt(kind))) {
                .lt => {},
                .eq => if (kind != .translate) return null,
                .gt => return null,
            };
            sum.kinds[sum.len] = kind;
            sum.len += 1;
        }
        return sum;
    }

    /// Takes in `function`, and returns its kind.
    fn add(sum: *Sum, function: style.TransformFunction) ?Kind {
        const transforms = &sum.transforms;
        switch (function) {
            .translate => |by| {
                if (by.calculated != null) return null;
                transforms.translate = transforms.translate.plus(.{ .x = by.x.px, .y = by.y.px, .z = by.z });
                transforms.translate_fraction.x += by.x.percent;
                transforms.translate_fraction.y += by.y.percent;
                return .translate;
            },
            .rotate => |turn| {
                inline for (.{ "x", "y", "z" }, [_]Kind{ .rotate_x, .rotate_y, .rotate_z }) |axis, kind| {
                    var unit: space.Vec3 = .zero;
                    @field(unit, axis) = 1;
                    if (std.meta.eql(turn.axis, unit)) {
                        @field(transforms.rotate, axis) = turn.angle;
                        return kind;
                    }
                }
                return null;
            },
            .scale => |by| {
                transforms.scale = .{ .x = by.x, .y = by.y, .z = by.z };
                return .scale;
            },
            .skew, .skew_x, .skew_y, .perspective, .matrix => return null,
        }
    }
};

/// Reads the functions of a transform into `functions`, in order, none for
/// `none`. Returns whether the value is one. What they point at goes into
/// `arena`.
fn readFunctions(gpa: Allocator, arena: Allocator, cursor: *Cursor, functions: *std.ArrayList(style.TransformFunction)) Allocator.Error!bool {
    while (cursor.next()) |part| {
        if (cursor.isIdent(part, "none")) return functions.items.len == 0 and cursor.next() == null;
        if (cursor.tag(part.start) != .function) return false;
        try functions.append(gpa, try functionOf(arena, cursor.*, part) orelse return false);
    }
    return functions.items.len != 0;
}

/// The transform function of `part` (css-transforms-1 §transform-functions,
/// css-transforms-2 §transform-functions), or null for a value that is none.
/// What it points at goes into `arena`.
fn functionOf(arena: Allocator, cursor: Cursor, part: Cursor.Part) Allocator.Error!?style.TransformFunction {
    const Name = enum { matrix, matrix3d, translate, translatex, translatey, translatez, translate3d, scale, scalex, scaley, scalez, scale3d, rotate, rotatex, rotatey, rotatez, rotate3d, skew, skewx, skewy, perspective };
    const raw = cursor.text(part.start);
    const name = classes.keywordEnum(Name, raw[0 .. raw.len - 1]) orelse return null;
    if (name == .perspective and part.end == part.start + 3 and cursor.tag(part.start + 1) == .ident) {
        return if (std.ascii.eqlIgnoreCase(cursor.text(part.start + 1), "none")) .{ .perspective = 0 } else null;
    }
    var buffer: [16]Amount = undefined;
    const args = try cursor.amounts(arena, part, &buffer) orelse return null;
    const most: usize, const least: usize = switch (name) {
        .matrix => .{ 6, 6 },
        .matrix3d => .{ 16, 16 },
        .translate, .scale, .skew => .{ 2, 1 },
        .translate3d, .scale3d => .{ 3, 3 },
        .rotate3d => .{ 4, 4 },
        else => .{ 1, 1 },
    };
    if (args.len < least or args.len > most) return null;
    switch (name) {
        .matrix, .matrix3d => {
            var numbers: [16]f32 = undefined;
            for (args, numbers[0..args.len]) |argument, *number| number.* = plainNumber(argument) orelse return null;
            const n = &numbers;
            // The arguments go down each column in turn.
            if (name == .matrix) return .{ .matrix = .{
                .r0 = .{ .x = n[0], .y = n[2], .z = 0, .w = n[4] },
                .r1 = .{ .x = n[1], .y = n[3], .z = 0, .w = n[5] },
                .r2 = space.Mat4.identity.r2,
                .r3 = space.Mat4.identity.r3,
            } };
            return .{ .matrix = .{
                .r0 = .{ .x = n[0], .y = n[4], .z = n[8], .w = n[12] },
                .r1 = .{ .x = n[1], .y = n[5], .z = n[9], .w = n[13] },
                .r2 = .{ .x = n[2], .y = n[6], .z = n[10], .w = n[14] },
                .r3 = .{ .x = n[3], .y = n[7], .z = n[11], .w = n[15] },
            } };
        },
        .translate, .translate3d => return .{ .translate = try deep.dupe(arena, style.Translate.init(&.{
            .x = distance(args[0]) orelse return null,
            .y = if (args.len > 1) distance(args[1]) orelse return null else .{},
        }, if (args.len > 2) pixels(args[2]) orelse return null else 0)) },
        .translatex => return .{ .translate = try deep.dupe(arena, style.Translate.init(&.{ .x = distance(args[0]) orelse return null, .y = .{} }, 0)) },
        .translatey => return .{ .translate = try deep.dupe(arena, style.Translate.init(&.{ .x = .{}, .y = distance(args[0]) orelse return null }, 0)) },
        .translatez => return .{ .translate = .{ .z = pixels(args[0]) orelse return null } },
        .scale => {
            const x = fraction(args[0]) orelse return null;
            return .{ .scale = .{ .x = x, .y = if (args.len > 1) fraction(args[1]) orelse return null else x } };
        },
        .scalex => return .{ .scale = .{ .x = fraction(args[0]) orelse return null } },
        .scaley => return .{ .scale = .{ .y = fraction(args[0]) orelse return null } },
        .scalez => return .{ .scale = .{ .z = fraction(args[0]) orelse return null } },
        .scale3d => return .{ .scale = .{ .x = fraction(args[0]) orelse return null, .y = fraction(args[1]) orelse return null, .z = fraction(args[2]) orelse return null } },
        .rotate, .rotatez => return .{ .rotate = .{ .angle = degrees(args[0]) orelse return null } },
        .rotatex => return .{ .rotate = .{ .axis = .{ .x = 1, .y = 0, .z = 0 }, .angle = degrees(args[0]) orelse return null } },
        .rotatey => return .{ .rotate = .{ .axis = .{ .x = 0, .y = 1, .z = 0 }, .angle = degrees(args[0]) orelse return null } },
        .rotate3d => return .{ .rotate = .{
            .axis = .{ .x = plainNumber(args[0]) orelse return null, .y = plainNumber(args[1]) orelse return null, .z = plainNumber(args[2]) orelse return null },
            .angle = degrees(args[3]) orelse return null,
        } },
        .skew => return .{ .skew = .{ .along_x = degrees(args[0]) orelse return null, .along_y = if (args.len > 1) degrees(args[1]) orelse return null else 0 } },
        .skewx => return .{ .skew_x = .{ .along_x = degrees(args[0]) orelse return null } },
        .skewy => return .{ .skew_y = .{ .along_y = degrees(args[0]) orelse return null } },
        .perspective => {
            const away = pixels(args[0]) orelse return null;
            // Nearer than a pixel counts as one (css-transforms-2).
            return if (away < 0) null else .{ .perspective = 1 / @max(away, 1) };
        },
    }
}

fn plainNumber(amount: Amount) ?f32 {
    return if (amount.numeric.unit == .number) @floatCast(amount.numeric.value) else null;
}

/// A length, a percentage of the border box, or a function of both.
fn distance(amount: Amount) ?style.paint.AnyDistance {
    if (amount.calculation) |calculation| return .{ .calculation = calculation };
    if (amount.numeric.unit == .percent) return .share(@floatCast(amount.numeric.value / 100));
    return .{ .distance = .{ .px = pixels(amount) orelse return null, .percent = @floatCast(amount.fraction) } };
}

fn pixels(amount: Amount) ?f32 {
    const numeric = amount.numeric;
    if (numeric.unit == .number and numeric.value == 0) return 0;
    const canonical = numeric.canonical();
    if (canonical.unit != .px) return null;
    return @floatCast(canonical.value);
}

fn degrees(amount: Amount) ?f32 {
    const numeric = amount.numeric;
    if (numeric.unit == .number and numeric.value == 0) return 0;
    const canonical = numeric.canonical();
    if (canonical.unit != .deg) return null;
    return @floatCast(canonical.value);
}

fn fraction(amount: Amount) ?f32 {
    if (amount.calculation != null) return null;
    const numeric = amount.numeric;
    return switch (numeric.unit) {
        .number => @floatCast(numeric.value),
        .percent => @floatCast(numeric.value / 100),
        else => null,
    };
}

const testing = std.testing;

fn motionsOf(source: [:0]const u8, rules: *Rules, points: *LinearPoints) !Motions {
    try rules.init(testing.allocator, source, null);
    return init(testing.allocator, rules, points);
}

test "a keyframes rule reads its offsets, its values and its easings, merged and in order" {
    var rules: Rules = undefined;
    var points: LinearPoints = .{};
    defer points.deinit(testing.allocator);
    var motions = try motionsOf(
        \\@keyframes pulse {
        \\  to { background-color: #0000ff; width: 200px; }
        \\  from { background-color: #ff0000; animation-timing-function: steps(4, jump-start); }
        \\  50%, 75% { opacity: 0.5; transform: translateX(10px) rotate(90deg); }
        \\  50% { opacity: 0.25; }
        \\}
    , &rules, &points);
    defer rules.deinit(testing.allocator);
    defer motions.deinit(testing.allocator);
    try testing.expectEqual(1, motions.keyframes.len);
    const frames = motions.keyframes[0].frames;
    try testing.expectEqualStrings("pulse", motions.keyframes[0].name);
    try testing.expectEqual(4, frames.len);
    try testing.expectEqual(@as(f32, 0), frames[0].offset);
    try testing.expectEqual(geometry.Color.rgb(0xff0000), frames[0].background.?);
    try testing.expectEqual(motion.Easing{ .steps = .{ .count = 4, .jump = .start } }, frames[0].easing.?);
    try testing.expectEqual(@as(f32, 0.5), frames[1].offset);
    try testing.expectEqual(@as(f32, 0.25), frames[1].opacity.?);
    try testing.expectEqual(@as(f32, 10), frames[1].transform.?.translate.x);
    try testing.expectEqual(@as(f32, 90), frames[1].transform.?.rotate.z);
    try testing.expectEqual(@as(f32, 0.75), frames[2].offset);
    try testing.expectEqual(@as(f32, 0.5), frames[2].opacity.?);
    try testing.expectEqual(@as(f32, 1), frames[3].offset);
    try testing.expectEqual(style.Sizing{ .fixed = 200 }, frames[3].width.?);
}

test "a transition shorthand and its longhands cascade one by one and pair up by index" {
    var rules: Rules = undefined;
    var points: LinearPoints = .{};
    defer points.deinit(testing.allocator);
    var motions = try motionsOf(
        \\.a { transition: opacity 1s ease-in 250ms, width 2s; }
        \\.a.b { transition-duration: 3s; }
    , &rules, &points);
    defer rules.deinit(testing.allocator);
    defer motions.deinit(testing.allocator);
    var entries: [2]u32 = undefined;
    for (rules.index.entries, 0..) |entry, i| entries[entry.rule] = @intCast(i);
    const built = try motions.resolve(testing.allocator, &rules, &entries, null);
    const first = built.transition.?;
    try testing.expect(first.properties.eql(.initOne(.opacity)));
    try testing.expectEqual(std.Io.Duration.fromSeconds(3), first.timing.eased.duration);
    try testing.expectEqual(motion.Easing.ease_in, first.timing.eased.easing);
    try testing.expectEqual(std.Io.Duration.fromMilliseconds(250), first.delay);
    const second = first.next.?;
    try testing.expect(second.properties.eql(.initOne(.width)));
    try testing.expectEqual(std.Io.Duration.fromSeconds(3), second.timing.eased.duration);
    try testing.expectEqual(motion.Easing.ease, second.timing.eased.easing);
    try testing.expectEqual(null, second.next);
    // The same winners find what was built, and allocate nothing.
    try testing.expectEqual(built, try motions.resolve(testing.failing_allocator, &rules, &entries, null));
}

test "a transition names custom properties one by one and as all, and allow-discrete lets it move those whose values interpolate only discretely" {
    var rules: Rules = undefined;
    var points: LinearPoints = .{};
    defer points.deinit(testing.allocator);
    var motions = try motionsOf(
        \\.a { transition: --r 1s ease-in 250ms, opacity 2s, --flag 3s allow-discrete; }
        \\.b { transition-property: all, --x; transition-duration: 1s, 2s; transition-behavior: normal, allow-discrete; }
    , &rules, &points);
    defer rules.deinit(testing.allocator);
    defer motions.deinit(testing.allocator);
    try testing.expect(motions.moves_customs);
    var entries: [2]u32 = undefined;
    for (rules.index.entries, 0..) |entry, i| entries[entry.rule] = @intCast(i);
    const a = try motions.resolve(testing.allocator, &rules, entries[0..1], null);
    // An item that names a custom property moves no other.
    try testing.expect(a.transition.?.properties.eql(.empty));
    try testing.expect(a.transition.?.next.?.properties.eql(.initOne(.opacity)));
    try testing.expectEqual(2, a.customs.len);
    try testing.expectEqualStrings("--r", a.customs[0].name.?);
    try testing.expectEqual(std.Io.Duration.fromSeconds(1), a.customs[0].timing.eased.duration);
    try testing.expectEqual(std.Io.Duration.fromMilliseconds(250), a.customs[0].delay);
    try testing.expect(!a.customs[0].allows_discrete);
    try testing.expectEqualStrings("--flag", a.customs[1].name.?);
    try testing.expect(a.customs[1].allows_discrete);
    // A value that interpolates only discretely moves only by an item that
    // allows it.
    try testing.expectEqual(&a.customs[0], CustomTransition.of(a.customs, "--r", true).?);
    try testing.expectEqual(null, CustomTransition.of(a.customs, "--r", false));
    try testing.expectEqual(&a.customs[1], CustomTransition.of(a.customs, "--flag", false).?);
    try testing.expectEqual(null, CustomTransition.of(a.customs, "--other", true));

    const b = try motions.resolve(testing.allocator, &rules, entries[1..2], null);
    try testing.expectEqual(2, b.customs.len);
    try testing.expectEqual(null, b.customs[0].name);
    try testing.expect(!b.customs[0].allows_discrete);
    try testing.expectEqual(&b.customs[0], CustomTransition.of(b.customs, "--y", true).?);
    try testing.expectEqual(null, CustomTransition.of(b.customs, "--y", false));
    try testing.expectEqual(&b.customs[1], CustomTransition.of(b.customs, "--x", false).?);
    try testing.expectEqual(std.Io.Duration.fromSeconds(2), b.customs[1].timing.eased.duration);
}

test "a sheet whose transitions name no custom property and allow no discrete motion moves none" {
    var rules: Rules = undefined;
    var points: LinearPoints = .{};
    defer points.deinit(testing.allocator);
    var motions = try motionsOf(".a { transition: opacity 1s, width 2s normal; }", &rules, &points);
    defer rules.deinit(testing.allocator);
    defer motions.deinit(testing.allocator);
    try testing.expect(motions.has_transitions);
    try testing.expect(!motions.moves_customs);
    const built = try motions.resolve(testing.allocator, &rules, &.{0}, null);
    try testing.expectEqual(0, built.customs.len);
}

test "a transition may move every property as `all`, where it names none, and where the element says what" {
    for ([_]struct { [:0]const u8, bool }{
        .{ ".a { transition: 1s }", true },
        .{ ".a { transition: opacity 1s, ALL 2s }", true },
        .{ ".a { transition-duration: 1s }", true },
        .{ ".a { transition-delay: 1s }", true },
        .{ ".a { transition-property: initial }", true },
        .{ ".a { transition-property: inherit }", true },
        .{ ".a { transition: var(--t) }", true },
        .{ ".a { transition: opacity 1s, --x 2s }", false },
        .{ ".a { transition-property: opacity, width; transition-duration: 1s }", false },
        .{ ".a { transition: none }", false },
        .{ ".a { opacity: 1 }", false },
    }) |case| {
        errdefer std.debug.print("{s}\n", .{case[0]});
        var rules: Rules = undefined;
        var points: LinearPoints = .{};
        defer points.deinit(testing.allocator);
        var motions = try motionsOf(case[0], &rules, &points);
        defer rules.deinit(testing.allocator);
        defer motions.deinit(testing.allocator);
        try testing.expectEqual(case[1], motions.mayTransitionAll());
    }
}

test "a keyframe's custom properties are kept by offset with its easing, an important one left out, and an animation of those keyframes carries them" {
    var rules: Rules = undefined;
    var points: LinearPoints = .{};
    defer points.deinit(testing.allocator);
    var motions = try motionsOf(
        \\@keyframes grow { to { --r: 100px; } 0%, 50% { --r: 0px; --k: a !important; animation-timing-function: linear; opacity: 0.5; } 50% { --r: 10px; } }
        \\@keyframes fade { to { opacity: 0; } }
        \\.a { animation: fade 1s, grow 2s 250ms infinite paused; }
    , &rules, &points);
    defer rules.deinit(testing.allocator);
    defer motions.deinit(testing.allocator);
    try testing.expect(motions.moves_customs);
    try testing.expectEqual(2, motions.custom_runs.len);
    try testing.expectEqual(0, motions.custom_runs[1].len());
    const grow = motions.custom_frames[motions.custom_runs[0].start..motions.custom_runs[0].end];
    try testing.expectEqual(4, grow.len);
    const offsets = [_]f32{ 0, 0.5, 0.5, 1 };
    const texts = [_][]const u8{ "0px", "0px", "10px", "100px" };
    for (grow, offsets, texts) |frame, offset, text| {
        try testing.expectEqualStrings("--r", frame.name);
        try testing.expectEqual(offset, frame.offset);
        try testing.expectEqualStrings(text, rules.sheet.source[frame.value[0].loc.start..frame.value[frame.value.len - 1].loc.end]);
    }
    try testing.expectEqual(motion.Easing.linear, grow[0].easing.?);
    try testing.expectEqual(null, grow[3].easing);

    const built = try motions.resolve(testing.allocator, &rules, &.{0}, null);
    try testing.expectEqual(1, built.custom_animations.len);
    const animated = built.custom_animations[0];
    try testing.expectEqual(1, animated.place);
    try testing.expectEqualStrings("grow", animated.name);
    try testing.expectEqual(4, animated.frames.len);
    try testing.expectEqual(std.Io.Duration.fromSeconds(2), animated.timing.duration);
    try testing.expectEqual(std.Io.Duration.fromMilliseconds(250), animated.timing.delay);
    try testing.expect(std.math.isInf(animated.timing.count));
    try testing.expectEqual(style.Animation.PlayState.paused, animated.play_state);
}

test "an animation shorthand reads its parts in any order, with a keyword of a longhand taken as the name only when the longhand has one" {
    var rules: Rules = undefined;
    var points: LinearPoints = .{};
    defer points.deinit(testing.allocator);
    var motions = try motionsOf(
        \\@keyframes spin { to { transform: rotate(360deg); } }
        \\@keyframes reverse { to { opacity: 0; } }
        \\.a { animation: infinite linear spin 2s -500ms paused, reverse reverse 1s both; }
    , &rules, &points);
    defer rules.deinit(testing.allocator);
    defer motions.deinit(testing.allocator);
    const entries = [_]u32{0};
    const built = try motions.resolve(testing.allocator, &rules, &entries, null);
    const spin = built.animation.?;
    try testing.expectEqualStrings("spin", spin.keyframes.name);
    try testing.expectEqual(std.math.inf(f32), spin.iterations);
    try testing.expectEqual(motion.Easing.linear, spin.easing);
    try testing.expectEqual(std.Io.Duration.fromSeconds(2), spin.duration);
    try testing.expectEqual(std.Io.Duration.fromMilliseconds(-500), spin.delay);
    try testing.expectEqual(style.Animation.PlayState.paused, spin.play_state);
    const second = spin.next.?;
    try testing.expectEqualStrings("reverse", second.keyframes.name);
    try testing.expectEqual(motion.css.Direction.reverse, second.direction);
    try testing.expectEqual(motion.css.Fill.both, second.fill);
}

test "a declaration of motion that is not valid applies nothing" {
    var rules: Rules = undefined;
    var points: LinearPoints = .{};
    defer points.deinit(testing.allocator);
    var motions = try motionsOf(
        \\.a { transition: opacity -1s; transition-timing-function: cubic-bezier(2, 0, 1, 1); animation-duration: 1s 2s; }
    , &rules, &points);
    defer rules.deinit(testing.allocator);
    defer motions.deinit(testing.allocator);
    try testing.expectEqual(0, motions.reads.items.len);
}

test "a linear() easing reads its points, on either side of their number, and makes them canonical" {
    var rules: Rules = undefined;
    var points: LinearPoints = .{};
    defer points.deinit(testing.allocator);
    var motions = try motionsOf(
        \\.a { transition: width 1s linear(0, 0.25 75%, 1); }
        \\.b { transition-timing-function: linear(0, 25% 75% 0.5, 1 90%, 1); }
        \\.c { transition: width 1s linear(0, 0.5 10% 20% 30%, 1); }
        \\.d { transition-timing-function: linear(0 10% 0.5); }
    , &rules, &points);
    defer rules.deinit(testing.allocator);
    defer motions.deinit(testing.allocator);
    // The last two are not valid and apply nothing: three percentages, and
    // percentages on both sides of the number.
    try testing.expectEqual(2, motions.reads.items.len);
    const Point = motion.Easing.Points.Point;
    const a = motions.items.items[motions.reads.items[0].lists.get(.transition_timing_function).start].easing.linear_points.points;
    try testing.expectEqualSlices(Point, &.{ .{ .input = 0, .output = 0 }, .{ .input = 0.75, .output = 0.25 }, .{ .input = 1, .output = 1 } }, a);
    const b = motions.items.items[motions.reads.items[1].lists.get(.transition_timing_function).start].easing.linear_points.points;
    try testing.expectEqual(5, b.len);
    try testing.expectEqual(@as(f32, 0), b[0].input);
    try testing.expectEqual(Point{ .input = 0.25, .output = 0.5 }, b[1]);
    try testing.expectEqual(Point{ .input = 0.75, .output = 0.5 }, b[2]);
    try testing.expectApproxEqAbs(@as(f32, 0.9), b[3].input, 1e-6);
    try testing.expectEqual(@as(f32, 1), b[4].input);
}

test "a keyframe leaves out its important declarations (css-animations-1 §keyframes)" {
    var rules: Rules = undefined;
    var points: LinearPoints = .{};
    defer points.deinit(testing.allocator);
    var motions = try motionsOf("@keyframes x { to { opacity: 0.5; opacity: 1 !important; width: 1px !important } }", &rules, &points);
    defer rules.deinit(testing.allocator);
    defer motions.deinit(testing.allocator);
    try testing.expectEqual(0.5, motions.keyframes[0].frames[0].opacity.?);
    try testing.expectEqual(null, motions.keyframes[0].frames[0].width);
}

test "an important declaration holds its property against an animation (css-cascade-5 §cascade-sort)" {
    var rules: Rules = undefined;
    var points: LinearPoints = .{};
    defer points.deinit(testing.allocator);
    var motions = try motionsOf(
        \\@keyframes x { from { opacity: 0; margin: 1px; width: 1px; } }
        \\.a { animation: x 1s; opacity: 1 !important; margin-top: 2px !important; width: 3px; }
        \\.b { width: 4px !important; }
    , &rules, &points);
    defer rules.deinit(testing.allocator);
    defer motions.deinit(testing.allocator);
    var of_rule: [4]u32 = undefined;
    for (rules.index.entries, 0..) |entry, i| of_rule[entry.rule] = @intCast(i);
    // Only one side of the margin is held, and the animation moves four.
    const a = (try motions.resolve(testing.allocator, &rules, &.{of_rule[2]}, null)).animation.?.keyframes;
    try testing.expectEqualStrings("x", a.name);
    try testing.expect(a.properties().eql(.initMany(&.{ .margin, .width })));
    const b = (try motions.resolve(testing.allocator, &rules, &.{ of_rule[2], of_rule[3] }, null)).animation.?.keyframes;
    try testing.expect(b.properties().eql(.initMany(&.{.margin})));
    try testing.expect(a.sets(.width) and !b.sets(.width));
    try testing.expect(motions.keyframes[0].properties().contains(.opacity));
}

test "a name of keyframes may start with two dashes, as any custom-ident (css-animations-1 §keyframes)" {
    var rules: Rules = undefined;
    var points: LinearPoints = .{};
    defer points.deinit(testing.allocator);
    var motions = try motionsOf("@keyframes --x { from { opacity: 0.5 } } .a { animation: 1s --x }", &rules, &points);
    defer rules.deinit(testing.allocator);
    defer motions.deinit(testing.allocator);
    try testing.expectEqual(1, motions.keyframes.len);
    const named = (try motions.resolve(testing.allocator, &rules, &.{0}, null)).animation.?;
    try testing.expectEqualStrings("--x", named.keyframes.name);
}

test "keyframes inside a @supports that holds are read, and those inside a false one are not" {
    var rules: Rules = undefined;
    var points: LinearPoints = .{};
    defer points.deinit(testing.allocator);
    var motions = try motionsOf(
        \\@supports (display: flex) { @layer a { @keyframes x { from { opacity: 0.5 } } } }
        \\@supports not (display: flex) { @keyframes x { from { opacity: 0.25 } } }
        \\.a { animation: x 1s }
    , &rules, &points);
    defer rules.deinit(testing.allocator);
    defer motions.deinit(testing.allocator);
    try testing.expectEqual(1, motions.keyframes.len);
    try testing.expectEqual(0.5, motions.keyframes[0].frames[0].opacity.?);
}

test "a transition inside @media and @container is read, and one inside a false @supports is not" {
    var rules: Rules = undefined;
    var points: LinearPoints = .{};
    defer points.deinit(testing.allocator);
    var motions = try motionsOf(
        \\@media (min-width: 100px) { .a { transition: width 1s; } }
        \\@container (min-width: 100px) { .b { transition: width 2s; } }
        \\@supports (display: flex) { .c { transition: width 3s; } }
        \\@supports (display: no-such-thing) { .d { transition: width 4s; } }
        \\@layer base { .e { animation-duration: 5s; } }
    , &rules, &points);
    defer rules.deinit(testing.allocator);
    defer motions.deinit(testing.allocator);
    var read: [4]std.Io.Duration = undefined;
    for (motions.reads.items, 0..) |found, i| {
        const list = found.lists.get(if (i == 3) .animation_duration else .transition_duration);
        read[i] = motions.items.items[list.start].time;
    }
    try testing.expectEqual(4, motions.reads.items.len);
    try testing.expectEqualSlices(std.Io.Duration, &.{ .fromSeconds(1), .fromSeconds(2), .fromSeconds(3), .fromSeconds(5) }, &read);
}

test "a time and an iteration count take a math function, clamped to what they take (css-values-4 §calc-range)" {
    var rules: Rules = undefined;
    var points: LinearPoints = .{};
    defer points.deinit(testing.allocator);
    var motions = try motionsOf(
        \\@keyframes x { from { opacity: 0.5 } }
        \\.a { animation: x calc(1s + 500ms) calc(2 * -1s) calc(1 + 2) }
        \\.b { animation-name: x; animation-duration: calc(-1s), max(1s, 20ms); animation-delay: calc(-1s - 1s); animation-iteration-count: calc(-2) }
        \\.c { transition: width min(2s, 3s) calc(-1 * 250ms) }
        \\.d { animation-duration: calc(1s * infinity) }
        \\.e { animation: x 1s; animation-duration: calc(1 + 1); animation-delay: calc(1px); animation-iteration-count: calc(1s); animation-duration: -1s }
    , &rules, &points);
    defer rules.deinit(testing.allocator);
    defer motions.deinit(testing.allocator);
    const Expected = struct { u32, Longhand, Item };
    for ([_]Expected{
        .{ 0, .animation_duration, .{ .time = .fromMilliseconds(1500) } },
        .{ 0, .animation_delay, .{ .time = .fromSeconds(-2) } },
        .{ 0, .animation_iteration_count, .{ .count = 3 } },
        .{ 1, .animation_duration, .{ .time = .zero } },
        .{ 1, .animation_delay, .{ .time = .fromSeconds(-2) } },
        .{ 1, .animation_iteration_count, .{ .count = 0 } },
        .{ 2, .transition_duration, .{ .time = .fromSeconds(2) } },
        .{ 2, .transition_delay, .{ .time = .fromMilliseconds(-250) } },
        .{ 3, .animation_duration, .{ .time = .fromSeconds(max_seconds) } },
        .{ 4, .animation_duration, .{ .time = .fromSeconds(1) } },
    }) |expected| {
        // The keyframes and their one frame are the first two rules.
        const run = motions.runs[2 + expected[0]];
        // Each value of `.e` that is of another type sets nothing.
        if (expected[0] == 4) try testing.expectEqual(1, run.len());
        const list = for (motions.reads.items[run.start..run.end]) |read| {
            if (read.sets.contains(expected[1])) break read.lists.get(expected[1]);
        } else return error.TestUnexpectedResult;
        try testing.expectEqual(expected[2], motions.items.items[list.start]);
    }
}

test "the numbers of an easing function take a math function, clamped to what they take (css-easing-2)" {
    var rules: Rules = undefined;
    var points: LinearPoints = .{};
    defer points.deinit(testing.allocator);
    var motions = try motionsOf(
        \\.a { transition-timing-function: cubic-bezier(calc(-2), calc(0.7 / 2), calc(1.5), calc(0)) }
        \\.b { transition-timing-function: steps(calc(-10), start) }
        \\.c { transition-timing-function: steps(calc(5 / 2), start) }
        \\.d { transition-timing-function: steps(calc(1), jump-none) }
        \\.e { transition-timing-function: steps(calc(1 + 3)) }
        \\.f { transition-timing-function: linear(0 calc(min(50%, 60%)), calc(1 / 2) 75%, 1) }
        \\.g { transition-timing-function: spring(1 calc(50 * 2) 10 0) }
    , &rules, &points);
    defer rules.deinit(testing.allocator);
    defer motions.deinit(testing.allocator);
    const Steps = motion.Steps;
    for ([_]motion.Easing{
        .{ .bezier = .{ .x1 = 0, .y1 = 0.35, .x2 = 1, .y2 = 0 } },
        .{ .steps = Steps{ .count = 1, .jump = .start } },
        .{ .steps = Steps{ .count = 3, .jump = .start } },
        .{ .steps = Steps{ .count = 2, .jump = .none } },
        .{ .steps = Steps{ .count = 4, .jump = .end } },
    }, 0..) |expected, i| {
        const list = motions.reads.items[i].lists.get(.transition_timing_function);
        try testing.expectEqual(expected, motions.items.items[list.start].easing);
    }
    const linear = motions.items.items[motions.reads.items[5].lists.get(.transition_timing_function).start].easing.linear_points.points;
    try testing.expectEqualSlices(motion.Easing.Points.Point, &.{ .{ .input = 0.5, .output = 0 }, .{ .input = 0.75, .output = 0.5 }, .{ .input = 1, .output = 1 } }, linear);
    const spring = motions.items.items[motions.reads.items[6].lists.get(.transition_timing_function).start].easing.spring;
    try testing.expectEqual(100, spring.spring.stiffness);
}

test "an easing function with a number out of its range, a missing comma or a wrong type is dropped (css-easing-2)" {
    for ([_][:0]const u8{
        ".a { transition-timing-function: cubic-bezier(2, 0, 1, 1) }",
        ".a { transition-timing-function: cubic-bezier(0 0 1 1) }",
        ".a { transition-timing-function: cubic-bezier(0, 0, 1, 1, 1) }",
        ".a { transition-timing-function: cubic-bezier(0, 0, 1, calc(1px)) }",
        ".a { transition-timing-function: steps(0) }",
        ".a { transition-timing-function: steps(1, jump-none) }",
        ".a { transition-timing-function: steps(2.5) }",
        ".a { transition-timing-function: steps(start, 2) }",
        ".a { transition-timing-function: linear(0 calc(50px - 50%), 1) }",
        ".a { transition-timing-function: linear(0,, 1) }",
    }) |sheet| {
        var rules: Rules = undefined;
        var points: LinearPoints = .{};
        defer points.deinit(testing.allocator);
        var motions = try motionsOf(sheet, &rules, &points);
        defer rules.deinit(testing.allocator);
        defer motions.deinit(testing.allocator);
        try testing.expectEqual(0, motions.reads.items.len);
    }
}

test "of two keyframes of one name, the one in the later layer wins, css-cascade-5 §layering" {
    // The example of §layering: the `override` layer comes after
    // `framework`, so its `slide-left` wins, though `framework`'s comes
    // later in the sheet. zui maps no `translate` or `margin-left`, so
    // `width` and `height` stand in.
    var rules: Rules = undefined;
    var points: LinearPoints = .{};
    defer points.deinit(testing.allocator);
    var motions = try motionsOf(
        \\@layer framework, override;
        \\@layer override {
        \\  @keyframes slide-left { from { width: 0px; } to { width: 100px; } }
        \\}
        \\@layer framework {
        \\  @keyframes slide-left { from { height: 0px; } to { height: 100px; } }
        \\}
        \\.sidebar { animation: slide-left 300ms; }
    , &rules, &points);
    defer rules.deinit(testing.allocator);
    defer motions.deinit(testing.allocator);
    const entries = [_]u32{0};
    const built = try motions.resolve(testing.allocator, &rules, &entries, null);
    const sets = built.animation.?.keyframes.properties();
    try testing.expect(sets.contains(.width));
    try testing.expect(!sets.contains(.height));
}

test "a transition straight inside a group rule nested in a style rule is read behind that rule's condition (CSS Nesting §nested-group-rules)" {
    var rules: Rules = undefined;
    var points: LinearPoints = .{};
    defer points.deinit(testing.allocator);
    var motions = try motionsOf(
        \\.a { width: 10px; @media (min-width: 100px) { transition: width 2s; } }
        \\.b { @supports (display: no-such-thing) { transition: width 4s; } }
    , &rules, &points);
    defer rules.deinit(testing.allocator);
    defer motions.deinit(testing.allocator);
    // The false `@supports` reads nothing.
    try testing.expectEqual(1, motions.reads.items.len);
    var entries: [4]u32 = undefined;
    var len: usize = 0;
    for (rules.index.entries, 0..) |entry, i| {
        if (entry.rule < 2) {
            entries[len] = @intCast(i);
            len += 1;
        }
    }
    const built = try motions.resolve(testing.allocator, &rules, entries[0..len], null);
    try testing.expectEqual(std.Io.Duration.fromSeconds(2), built.transition.?.timing.eased.duration);
}

test "a transform is read as its functions only in a sheet that declares a transition, and one that needs its element waits for it" {
    {
        var rules: Rules = undefined;
        var points: LinearPoints = .{};
        defer points.deinit(testing.allocator);
        var motions = try motionsOf(".a { transform: rotate(10deg); }", &rules, &points);
        defer rules.deinit(testing.allocator);
        defer motions.deinit(testing.allocator);
        try testing.expectEqual(0, motions.reads.items.len);
    }
    var rules: Rules = undefined;
    var points: LinearPoints = .{};
    defer points.deinit(testing.allocator);
    var motions = try motionsOf(
        \\.a { transition: transform 1s; transform: translateX(5px) rotate(360deg); }
        \\.a.b { transform: translateX(1em); }
        \\.c { transition: opacity 1s; transform: rotate(90deg); }
    , &rules, &points);
    defer rules.deinit(testing.allocator);
    defer motions.deinit(testing.allocator);
    var of_rule: [3]u32 = undefined;
    for (rules.index.entries, 0..) |entry, i| of_rule[entry.rule] = @intCast(i);
    const a = try motions.resolve(testing.allocator, &rules, of_rule[0..1], null);
    const list = a.transform.?;
    try testing.expectEqualDeep(&[_]style.TransformFunction{ .{ .translate = .{ .x = .pixels(5) } }, .{ .rotate = .{ .angle = 360 } } }, list.functions);
    // A length in `em` wins over the rule below it, and waits for its element.
    try testing.expect(motions.waiting_transforms.contains((try motions.resolve(testing.allocator, &rules, of_rule[0..2], null)).transform.?));
    // Where a transition of the sheet may move the transform later, an element
    // hands the list it would start from.
    const c = try motions.resolve(testing.allocator, &rules, of_rule[2..3], null);
    try testing.expectEqualDeep(&[_]style.TransformFunction{.{ .rotate = .{ .angle = 90 } }}, c.transform.?.functions);
}

test "a sheet whose transitions move no transform hands no list of its functions" {
    var rules: Rules = undefined;
    var points: LinearPoints = .{};
    defer points.deinit(testing.allocator);
    var motions = try motionsOf(".a { transition: opacity 1s; transform: rotate(90deg); }", &rules, &points);
    defer rules.deinit(testing.allocator);
    defer motions.deinit(testing.allocator);
    try testing.expectEqual(null, (try motions.resolve(testing.allocator, &rules, &.{0}, null)).transform);
}

test "@starting-style gives a value where its declaration wins the cascade among the rules that match, css-transitions-2 §defining-before-change-style" {
    var rules: Rules = undefined;
    var points: LinearPoints = .{};
    defer points.deinit(testing.allocator);
    var motions = try motionsOf(
        \\@starting-style { .a { opacity: 0; width: 10px; } }
        \\.a { transition: opacity 1s, width 1s; opacity: 1; }
        \\.b { transition: opacity 1s; @starting-style { opacity: 0.25; transform: rotate(90deg); } }
        \\.c { opacity: 0.5; }
    , &rules, &points);
    defer rules.deinit(testing.allocator);
    defer motions.deinit(testing.allocator);
    // The rules are the first `@starting-style`, the `.a` inside it, `.a`,
    // `.b`, the `@starting-style` nested in it, and `.c`.
    var of_rule: [6]u32 = undefined;
    for (rules.index.entries, 0..) |entry, i| of_rule[entry.rule] = @intCast(i);
    // `.a`: the later `opacity: 1` wins over the starting style's, and its
    // width, which no other rule sets, starts from 10.
    const a = (try motions.resolve(testing.allocator, &rules, &.{ of_rule[1], of_rule[2] }, null)).starting.?;
    try testing.expectEqual(null, a.values.opacity);
    try testing.expectEqual(style.Sizing{ .fixed = 10 }, a.values.width.?);
    // `.b`: its nested `@starting-style` gives an opacity and a transform
    // with its functions.
    const b = (try motions.resolve(testing.allocator, &rules, &.{ of_rule[3], of_rule[4] }, null)).starting.?;
    try testing.expectEqual(@as(f32, 0.25), b.values.opacity.?);
    try testing.expectEqualDeep(&[_]style.TransformFunction{.{ .rotate = .{ .angle = 90 } }}, b.transform.?.functions);
    // A later rule outside `@starting-style` wins over `.b`'s.
    const c = try motions.resolve(testing.allocator, &rules, &.{ of_rule[3], of_rule[4], of_rule[5] }, null);
    try testing.expectEqual(null, c.starting.?.values.opacity);
    // An element with no transition takes no starting style.
    try testing.expectEqual(null, (try motions.resolve(testing.allocator, &rules, &.{of_rule[1]}, null)).starting);
}

test "a spring() easing reads as WebKit's and runs over its transition's or its animation's duration" {
    var rules: Rules = undefined;
    var points: LinearPoints = .{};
    defer points.deinit(testing.allocator);
    var motions = try motionsOf(
        \\.a { transition: transform 1.2s spring(1 199.25 11 5.5); animation: swing 2s spring(2 50 4 -1); }
        \\@keyframes swing { from { width: 0px; animation-timing-function: spring(1 100 10 0); } to { width: 10px; } }
        \\.b { transition-timing-function: spring(0 100 10 0); }
        \\.c { transition-timing-function: spring(1 100 -1 0); }
        \\.d { transition-timing-function: spring(1 100 10); }
        \\.e { transition-timing-function: spring(1 100px 10 0); }
    , &rules, &points);
    defer rules.deinit(testing.allocator);
    defer motions.deinit(testing.allocator);
    // A mass of none, a negative damping, three numbers and a length are
    // not valid, and apply nothing.
    try testing.expectEqual(2, motions.reads.items.len);
    var entries: [1]u32 = undefined;
    for (rules.index.entries, 0..) |entry, i| {
        if (entry.rule == 0) entries[0] = @intCast(i);
    }
    const built = try motions.resolve(testing.allocator, &rules, &entries, null);
    const press = built.transition.?.timing.eased.easing.spring;
    try testing.expectEqual(motion.Spring{ .stiffness = 199.25, .damping = 11 }, press.spring);
    try testing.expectEqual(@as(f32, 5.5), press.velocity);
    try testing.expectApproxEqAbs(@as(f32, 1.2), press.seconds, 1e-6);
    const swing = built.animation.?;
    try testing.expectEqual(motion.Spring{ .mass = 2, .stiffness = 50, .damping = 4 }, swing.easing.spring.spring);
    try testing.expectEqual(@as(f32, -1), swing.easing.spring.velocity);
    try testing.expectEqual(@as(f32, 2), swing.easing.spring.seconds);
    // A keyframe's spring runs over the iteration, in a copy of the
    // keyframes, which the sheet's own keep at a second.
    try testing.expectEqual(@as(f32, 2), swing.keyframes.frames[0].easing.?.spring.seconds);
    try testing.expectEqual(@as(f32, 1), motions.keyframes[0].frames[0].easing.?.spring.seconds);
}
