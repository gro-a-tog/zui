//! Animations: values of an element that move from frame to frame while no
//! body runs. One table, keyed by element and property, holds transitions of
//! `transform`, transitions of any other `style.Animatable` (css-transitions-1
//! §3) and animations through `@keyframes` (css-animations-1 §4). A window
//! whose bodies declare none does no work for them.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const line_snap = @import("css/cascade/line_snap.zig");
const MovingLists = @import("css/cascade/MovingLists.zig");
const Rules = @import("css/cascade/Rules.zig");
const color_math = @import("color.zig");
const geometry = @import("geometry.zig");
const grid = @import("layout/grid.zig");
const hit = @import("hit.zig");
const inherit = @import("inherit.zig");
const looks = @import("looks.zig");
const motion = @import("motion.zig");
const scene = @import("scene.zig");
const layout_position = @import("layout/position.zig");
const length_lists = @import("animation/length_lists.zig");
const deep = @import("style/deep.zig");
const shadows = @import("animation/shadows.zig");
const text_color = @import("animation/text_color.zig");
const ink = @import("css/cascade/ink.zig");
const space = @import("space.zig");
const style = @import("style.zig");
const Tape = @import("Tape.zig");
const timer = @import("timer.zig");
pub const timelines = @import("animation/timelines.zig");
const text_decoration = @import("scene/text_decoration.zig");
const text_shadow = @import("scene/text_shadow.zig");
const visibility = @import("visibility.zig");
const Core = @import("Window.zig");
const event_pass = @import("event_pass.zig");
const BorderShape = style.paint.BorderShape;
const Color = geometry.Color;
const Mat4 = space.Mat4;
const css = motion.css;
const Vector = css.Vector;

/// What an animation moves.
pub const Property = style.Animatable;

/// The inherited properties that an element keeps in a record of its own.
/// What a motion of one shows stands there beside what the element declares,
/// so that the element goes on inheriting.
pub const handed_down: Property.Set = .initMany(&.{ .visibility, .text_shadow, .pointer_events });

/// Those and the text color, which an element without a motion of its own shows
/// as the elements around it do.
const inherited: Property.Set = handed_down.unionWith(.initOne(.color));

/// The properties whose move a step writes to the element's own record.
const record_properties: Property.Set = set: {
    var set: Property.Set = .empty;
    for (std.enums.values(Property)) |property| {
        if (Moved.asked[@backingInt(property)].own) set.insert(property);
    }
    break :set set;
};

const property_count = @typeInfo(Property).@"enum".field_names.len;

/// An element's property that a body or a sheet declared a transition or an
/// animation for.
pub const Key = struct {
    element: Tape.Key,
    property: Property,
    /// For an animation through keyframes, one more than its place in the
    /// element's list of animations, whose property is `transform` whatever
    /// it sets. Zero for a transition.
    animation: u8 = 0,

    /// That of the `Unmoved` of `element`, which no animation has, as it has
    /// another property than theirs.
    fn ofUnmoved(element: Tape.Key) Key {
        return .{ .element = element, .property = .opacity, .animation = 1 };
    }
};

/// One animated property of one element, or one animation of one element.
pub const Entry = struct {
    /// The segment of the element's view.
    segment: u32,
    /// For a transition of `transform`, the `generation` of the segment after
    /// the paint that last found the element declaring it. For the others,
    /// the `Table.pass` of the take-in that last found it.
    seen: u32,
    /// Its place in `Table.active`, or `resting`.
    active: u32 = resting,
    /// Whether the columns hold what the element declares until the next
    /// take-in, as `restore` leaves them.
    is_restored: bool = false,
    /// Aligned past the keys, so that the table holds the entries before them,
    /// where a frame finds them at once.
    value: Value align(16),

    const resting = std.math.maxInt(u32);

    /// Whether it moves at `now` or follows a timeline, or the element's
    /// columns show another value than the element declares.
    fn isActive(entry: *const Entry, now: Io.Timestamp) bool {
        return switch (entry.value) {
            .transform => |transform| transform.running != null,
            .property => |moving| moving.running != null or !moving.target.eql(moving.declared),
            .keyframes => |keyframed| keyframed.applied or keyframed.timeline != null or keyframed.isMoving(now),
            .unmoved => false,
        };
    }
};

/// What an entry keeps, by its kind, in a pool of the table.
pub const Value = union(enum) {
    transform: *Transform,
    property: *Moving,
    keyframes: *Keyframed,
    unmoved: *Unmoved,

    /// Where the last take-in found an element.
    pub const Place = struct { view: u32, node: u32, renders: u32 };

    /// The place of the element that it moves, or null for a transition of
    /// `transform`, which paint finds.
    pub fn place(value: *const Value) ?Place {
        return switch (value.*) {
            .transform => null,
            .property => |moving| .{ .view = moving.view, .node = moving.node, .renders = moving.renders },
            .keyframes => |keyframed| .{ .view = keyframed.view, .node = keyframed.node, .renders = keyframed.renders },
            .unmoved => |unmoved| unmoved.place,
        };
    }
};

/// The properties that the transition of an element moves and that stand at
/// their initial values, which have no entry of their own.
const Unmoved = struct {
    /// The element, as the last take-in found it.
    place: Value.Place,
    properties: Property.Set = .empty,
    /// `Moving.is_hidden` of all of them.
    is_hidden: bool = false,
};

/// A transition of an element's transform.
pub const Transform = struct {
    /// The element's plane, as the last paint of its view numbered them.
    plane: u32,
    /// The transform the body declared last, where the element comes to
    /// rest.
    target: Mat4,
    /// The functions a sheet declared `target` with, when it gave a list
    /// and its matrix is `target`. The sheet's, or `Table.lists`' once that
    /// sheet is gone, as `declared` is.
    functions: ?*const style.TransformList = null,
    /// What the body declared `target` with, when it takes shares of the
    /// element's box.
    sized: ?*const style.SizedTransform = null,
    /// The functions the sheet declares at the last take-in, which the
    /// paint after it finds the matrix of.
    declared: ?*const style.TransformList = null,
    /// The transition under way, or null when the element rests at
    /// `target`.
    running: ?Running = null,
    /// The matrix of the element's individual transforms, which
    /// css-transforms-2 §ctm applies before its transform, as the last paint
    /// or step found them.
    pre: Mat4 = .identity,
    /// Whether the element or one around it had `display: none` at the last
    /// take-in, so that it has no before-change style.
    is_hidden: bool = false,
    /// Whether it rests where a starting style has it, and the box is not known of
    /// which that may take a share.
    waits_for_box: bool = false,
};

/// A transform on its way, as css-transitions-1 §3 runs a transition of
/// any property. It moves between two lists of functions as css-transforms-2
/// §interpolation-of-transforms says, and between matrices where the
/// functions of either are not known.
pub const Running = struct {
    way: Way,
    run: css.Run,
    /// The reversing-adjusted start value, a change back to which reverses
    /// the transition: its matrix, and the functions a sheet declared it
    /// with, when they are known.
    reversing_from: Mat4,
    reversing_list: ?Functions,

    pub const Way = union(enum) {
        matrix: motion.matrix.Between,
        functions: Lists,
    };

    /// The two lists of a way, their shares resolved.
    pub const Lists = struct {
        from: Functions,
        to: Functions,

        fn between(lists: *const Lists) style.transform_function.Between {
            return .{ .from = lists.from.slice(), .to = lists.to.slice(), .size = .{} };
        }

        fn at(lists: *const Lists, fraction: f32) Mat4 {
            return lists.between().at(fraction);
        }
    };

    /// A list of functions kept apart from the sheet.
    pub const Functions = struct {
        buffer: [max_len]style.TransformFunction = undefined,
        len: u8 = 0,

        /// The most functions of a list that moves by them.
        const max_len = 8;

        /// Holds a copy of `list`, whose shares are resolved where `size` gives
        /// the reference box. Returns false for a list that is null or too long.
        fn take(kept: *Functions, list: ?*const style.TransformList, size: ?geometry.Size) bool {
            const functions = (list orelse return false).functions;
            if (functions.len > max_len) return false;
            kept.len = @intCast(functions.len);
            const copies = kept.buffer[0..functions.len];
            @memcpy(copies, functions);
            if (size) |box| for (copies) |*copy| copy.resolve(box);
            return true;
        }

        pub fn slice(kept: *const Functions) []const style.TransformFunction {
            return kept.buffer[0..kept.len];
        }
    };

    /// The matrix at `now`.
    pub fn at(running: *const Running, now: Io.Timestamp) Mat4 {
        return running.along(running.run.output(now));
    }

    /// The matrix where the run has the output `fraction`.
    fn along(running: *const Running, fraction: f32) Mat4 {
        return switch (running.way) {
            inline else => |*way| way.at(fraction),
        };
    }

    /// Whether the transform has arrived by `now`.
    pub fn isDone(running: *const Running, now: Io.Timestamp) bool {
        return running.run.isDone(now);
    }

    /// Finds the way from `from` to `target`: between the lists of `way` where
    /// `has_lists` says that it holds both, else between the two matrices.
    /// Returns false when it jumps, where a matrix cannot be decomposed.
    fn findWay(running: *Running, has_lists: bool, from: Mat4, target: Mat4) bool {
        if (has_lists) return running.way.functions.between().isContinuous();
        running.way = .{ .matrix = motion.matrix.Between.init(from, target) orelse return false };
        return true;
    }

    /// Makes `from`, which `functions` give where they are known, what a change
    /// reverses the transition to.
    fn reverseTo(running: *Running, from: Mat4, functions: ?*const style.TransformList) void {
        running.reversing_from = from;
        running.reversing_list = @as(Functions, .{});
        if (!running.reversing_list.?.take(functions, null)) running.reversing_list = null;
    }
};

/// A value of a property as the motion math moves it: its numbers, and what
/// kind of value they are.
pub const Shown = struct {
    vector: Vector = @splat(0),
    class: Class = .number,
    /// Of shadows or a clip path, whether it is `none`, which the zero
    /// vector of a transparent shadow or of an inset of nothing also stands
    /// for while it moves.
    is_none: bool = false,
    /// Of a margin or an inset, the sides that are `auto`, top first, whose
    /// numbers are zero. Each side moves on its own (css-box-4
    /// §margin-physical, css-position-3 §3.1), and one that turns to or from
    /// `auto` jumps.
    autos: u4 = 0,
    /// Of a width or a height, whether it was written as `calc-size()`,
    /// which moves between a size of content and a length whatever
    /// `interpolate-size` says (css-sizing-4 §7.2).
    is_calc_size: bool = false,
    /// Of a filter list, which functions its numbers are of: the tag of each
    /// plus one in four bits, the first function in the lowest. Of the sizes of
    /// background layers, which kind each side is, so that sizes of other kinds
    /// jump as lists of other functions do.
    filters: u32 = 0,
    /// Of a clip path or a border shape that an element, a keyframe or a
    /// `Stored` holds, that one. Of shadows, the list in place of the one that
    /// `vector` holds, for an element that shows more than one.
    held: Kept = .{ .clip = null },

    /// Which of them it is follows from `class`.
    const Kept = union {
        clip: ?*const style.ClipPath,
        /// Of the class `border`.
        border: *const BorderShape,
        /// Of the classes of shadows. A `Stored` keeps it.
        list: ?*const shadows.List,
        /// Of the class `lengths`. A `Stored` keeps it past the call that read
        /// it.
        lengths: *const length_lists.List,
        /// Of the class `filters`, which a `Stored` keeps so too.
        filters: *const []const style.Filter,
    };

    comptime {
        // Most properties of every element that moves hold one, so what only
        // a few of them need goes behind a pointer. A safe build adds a tag.
        if (!builtin.mode.runtimeSafety()) std.safety.assert(@sizeOf(Shown) == 64);
    }

    pub const Class = enum {
        /// Numbers that move: a color, a length, edges, corners.
        number,
        /// Numbers that move among themselves and to no `number`: the circle
        /// of a clip path, an angle that follows a path.
        other,
        /// A width or a height of logical pixels, which its first number
        /// holds.
        fixed,
        /// A width or a height with a share of the parent's in its second
        /// number, beside the pixels in its first. It moves to and from
        /// `fixed`, as CSS interpolates a `<length-percentage>`
        /// (css-values-4 §combine-mixed).
        percent,
        /// A size that does not move, such as `auto`, whose kind and numbers
        /// the vector holds, and which a transition jumps to or from.
        discrete,
        /// The shadows of a box or of a text: none, one or a list of them. The
        /// first of the classes that `mayHold` names, which end the list.
        shadow,
        /// One shadow that is inset, or `none` on its way to or from one.
        inset_shadow,
        /// One shadow in the color of each text it falls from.
        current_shadow,
        /// A clip path that `clip` alone holds, and which moves to one of its
        /// kind and to no other.
        shape,
        /// A border shape, which moves so too.
        border,
        /// Lengths of which a math function gives one or more, or the colors of a
        /// border in more than one, which `lengths` alone holds. They move to and
        /// from the numbers of the same property.
        lengths,
        /// A color that mixes with any other in Oklab: its numbers there after
        /// those of sRGB, each with the alpha multiplied in.
        oklab,
        /// As `oklab`, one that moves so for the sake of the color it comes
        /// from, and is a `number` again once it rests.
        oklab_guest,
        /// Filters that no numbers hold, as a `url()` is one or there are too
        /// many, which `filters` alone holds. They move to no other.
        filters,
    };

    pub fn eql(a: Shown, b: Shown) bool {
        if (a.class != b.class or a.filters != b.filters or a.mayHold()) return a.eqlHeld(b);
        return a.eqlNumbers(b);
    }

    fn eqlNumbers(a: Shown, b: Shown) bool {
        return a.is_none == b.is_none and a.autos == b.autos and a.is_calc_size == b.is_calc_size and css.eql(a.vector, b.vector);
    }

    /// `eql` for two of different classes or lists of filters, and for shapes and
    /// shadows. Out of line, as most values are numbers of one class.
    noinline fn eqlHeld(a: Shown, b: Shown) bool {
        if (a.isShadow() and b.isShadow()) return shadows.eql(a.items().slice(), b.items().slice());
        if (a.filters != b.filters) {
            const pair = pairFilters(a, b) orelse return false;
            return css.eql(pair[0].vector, pair[1].vector);
        }
        return a.class == b.class and a.eqlNumbers(b) and switch (a.class) {
            .shape => a.held.clip.?.eql(b.held.clip.?),
            .border => a.held.border.eql(b.held.border),
            .lengths => a.held.lengths.eql(b.held.lengths),
            .filters => areEqualFilters(a.held.filters.*, b.held.filters.*),
            else => true,
        };
    }

    /// `isInterpolable` for two values of which `held` holds one. Out of line,
    /// as few motions move one.
    noinline fn canReshape(a: Shown, b: Shown) bool {
        if (a.class == .filters or b.class == .filters) return false;
        if (a.class == .lengths or b.class == .lengths) {
            if (a.class == .discrete or b.class == .discrete) return false;
            const from = heldLengths(a) orelse &length_lists.List{};
            const to = heldLengths(b) orelse &length_lists.List{};
            return a.lengthBasis().meets(b.lengthBasis()) and from.isMovable() and to.isMovable();
        }
        if (a.isShadow() or b.isShadow()) return a.isShadow() and b.isShadow() and shadows.isInterpolable(a.items().slice(), b.items().slice());
        if (a.class == .border or b.class == .border) return a.class == b.class and a.held.border.isMovable(b.held.border);
        return a.held.clip != null and b.held.clip != null and a.held.clip.?.isMovable(b.held.clip.?);
    }

    /// Whether it is of a class whose values `held` holds, or some of them.
    fn mayHold(shown: Shown) bool {
        return @backingInt(shown.class) >= @backingInt(Class.shadow);
    }

    /// Whether `held` holds the value, a clip path or a border shape, which no
    /// numbers do.
    fn isShape(shown: Shown) bool {
        return shown.class == .shape or shown.class == .border;
    }

    /// The clip path that `held` points at, or the outer shape of the border
    /// shape.
    fn outer(shown: Shown) ?*const style.ClipPath {
        return if (shown.class == .border) &shown.held.border.outer else shown.held.clip;
    }

    /// Whether it is a width or a height that moves as numbers: pixels, a
    /// share, or both.
    fn isLength(shown: Shown) bool {
        return shown.class == .fixed or shown.class == .percent;
    }

    /// What it is over, a length.
    fn lengthBasis(shown: Shown) length_lists.List.Basis {
        if (shown.class == .lengths) return shown.held.lengths.basis;
        return if (shown.class == .percent and shown.is_calc_size) .share else .none;
    }

    /// The keyword that it is or is over, what `lengthBasis` gives for a length,
    /// or null for a value of the size `property` that moves to no other.
    fn basisOf(shown: Shown, property: Property) ?length_lists.List.Basis {
        if (shown.class != .discrete) return shown.lengthBasis();
        if (shown.eql(calculated)) return null;
        if (shown.eql(stretch)) return .stretch;
        return if (isSize(property)) basisOfSizing(sizingOf(shown)) else basisOfLimit(mixedOf(shown.vector, 0).length, property);
    }

    /// Whether a `calc-size()` gives it.
    fn isCalcSize(shown: Shown) bool {
        return shown.is_calc_size or (shown.class == .lengths and shown.held.lengths.basis != .none);
    }

    fn ofLengths(list: *const length_lists.List) Shown {
        return .{ .class = .lengths, .autos = list.autos, .filters = list.kinds, .held = .{ .lengths = list } };
    }

    /// The lengths that it holds of a property whose numbers are pixels and
    /// shares in turn.
    fn lengthList(shown: Shown) length_lists.List {
        if (shown.class == .lengths) return shown.held.lengths.*;
        const values: [@typeInfo(Vector).vector.len]f32 = shown.vector;
        var list: length_lists.List = .{ .autos = shown.autos, .kinds = shown.filters };
        for (list.items[0 .. values.len / 2], 0..) |*of, i| of.distance = .{ .px = values[2 * i], .percent = values[(2 * i) + 1] };
        return list;
    }

    /// `lengthList` for a value of `layer_properties`, whose numbers stand for
    /// twice as many lengths.
    fn layerList(shown: Shown) length_lists.List {
        var list = shown.lengthList();
        if (shown.class != .lengths) list.items[4..8].* = list.items[0..4].*;
        return list;
    }

    /// `lengthList` of a value of `property`, whose numbers are otherwise where
    /// it is a radius, as `radiiShown` has them, or widths or a color of a border,
    /// and which may be a keyword where it is a size.
    fn lengthsAs(shown: Shown, property: Property) length_lists.List {
        if (shown.class == .discrete and size_properties.contains(property)) {
            const basis = shown.basisOf(property).?;
            var list: length_lists.List = .of(&.{.{ .calculation = if (basis == .stretch) &style.Calculation.filled else &style.Calculation.content }});
            list.basis = basis;
            return list;
        }
        if (layer_properties.contains(property)) return shown.layerList();
        if ((property != .radius and property != .border_widths and property != .border_color) or shown.class == .lengths) return shown.lengthList();
        const values: [@typeInfo(Vector).vector.len]f32 = shown.vector;
        var list: length_lists.List = .{};
        if (property == .border_color) {
            for (0..4) |side| list.items[2 * side ..][0..2].* = colorPair(values[0..4].*);
            return list;
        }
        if (property == .border_widths) {
            for (list.items[0..4], values[0..4]) |*of, px| of.* = .pixels(px);
            return list;
        }
        for (&list.items, 0..) |*of, i| of.* = switch (shown.class) {
            .percent => .share(values[i]),
            .other => .pixels(values[i]),
            else => .pixels(values[i / 2]),
        };
        return list;
    }

    /// Whether a value of `property` moves from `from` to `to` length by length,
    /// not number by number: a function gives one, or their numbers are of two
    /// kinds of radii.
    fn movesByLength(property: Property, from: Shown, to: Shown) bool {
        return from.class == .lengths or to.class == .lengths or (property == .radius and from.class != to.class);
    }

    /// Whether one of two values of a color mixes with the other in Oklab.
    fn mixesInOklab(a: Shown, b: Shown) bool {
        return (a.isOklab() and (b.isOklab() or b.class == .number)) or (b.isOklab() and a.class == .number);
    }

    fn isOklab(shown: Shown) bool {
        return shown.class == .oklab or shown.class == .oklab_guest;
    }

    /// `shown`, a color, as one of the class `class` that moves in Oklab.
    fn inOklab(shown: Shown, class: Class) Shown {
        var vector = shown.vector;
        if (!shown.isOklab()) {
            const mixed: color_math.Oklab = .fromColor(colorOf(vector, 0));
            vector = std.simd.extract(vector, 0, 4) ++ @Vector(4, f32){ mixed.l * mixed.alpha, mixed.a * mixed.alpha, mixed.b * mixed.alpha, mixed.alpha };
        }
        return .{ .vector = vector, .class = class };
    }

    /// The color of the class `class` whose numbers in Oklab `vector` holds.
    /// Out of line, as few colors move there.
    noinline fn ofOklab(vector: Vector, class: Class) Shown {
        const alpha = vector[7];
        const mixed: Color = if (alpha > 0) (color_math.Oklab{ .l = vector[4] / alpha, .a = vector[5] / alpha, .b = vector[6] / alpha, .alpha = alpha }).toColor() else .transparent;
        return .{ .vector = std.simd.extract(colorShown(mixed).vector, 0, 4) ++ std.simd.extract(vector, 4, 4), .class = class };
    }

    /// One shadow of the class `class`, which `vector` holds.
    fn ofShadow(vector: Vector, class: Class) Shown {
        return .{ .vector = vector, .class = class, .held = .{ .list = null } };
    }

    fn isShadow(shown: Shown) bool {
        return switch (shown.class) {
            .shadow, .inset_shadow, .current_shadow => true,
            else => false,
        };
    }

    /// The shadows that a shadow list holds.
    fn items(shown: *const Shown) shadows.Items {
        if (shown.held.list) |list| return .{ .list = list.items };
        return .{ .one = shown.item(), .len = @intFromBool(!shown.is_none) };
    }

    /// The one shadow that `vector` holds.
    fn item(shown: Shown) shadows.Item {
        return .{ .numbers = shown.vector, .is_inset = shown.class == .inset_shadow, .is_current = shown.class == .current_shadow };
    }

    /// Whether a value can move from `a` to `b`, which CSS asks before it
    /// starts a transition (css-transitions-1 §3). Of a margin or an inset,
    /// whether some side can. Two values that are both `none` and differ, as
    /// two hidden visibilities, do not. Inlined, as each keyframe animation
    /// asks it in each frame.
    pub inline fn isInterpolable(a: Shown, b: Shown) bool {
        if (a.filters != b.filters and pairFilters(a, b) == null) return false;
        if (a.mayHold() or b.mayHold()) return canReshape(a, b);
        return (a.class == b.class or (a.isLength() and b.isLength())) and a.class != .discrete and !(a.is_none and b.is_none and !css.eql(a.vector, b.vector));
    }
};

/// A transition of a property other than `transform`, as css-transitions-1
/// §3 runs it.
pub const Moving = struct {
    /// The element's view, as a row of the window's views, and the element,
    /// as an index into its tape, as the last take-in found them.
    view: u32,
    node: u32,
    /// The view's `renders` at that take-in.
    renders: u32,
    /// What the element's body and sheet give it.
    declared: Shown,
    /// Where it comes to rest: what it declared, with a look over it that
    /// applies.
    target: Shown,
    /// The transition that moves it, as the element declared it last.
    timing: motion.Timing,
    delay: Io.Duration,
    running: ?css.Transition = null,
    /// Whether its element or one around it had `display: none` at the last
    /// take-in, so that it moved nothing, and leaves it with no
    /// before-change style.
    is_hidden: bool = false,
    /// What it showed before a value that does not interpolate, or one with a
    /// side that does not, which it shows for the first half of `running`, as
    /// `transition-behavior: allow-discrete` asks (css-transitions-2
    /// §transition-behavior). Null for a transition that interpolates.
    flips: ?Shown = null,
    /// Of a clip path, a border shape or lengths that functions give, what
    /// holds the two that `running` goes between, whose first number says how
    /// far it is, or null while it moves numbers.
    stored: ?*Stored = null,
    /// Where its shadows are kept once it moves more than one. The numbers
    /// of `running` then go from 0 to 1, and weigh two of the lists.
    lists: ?*shadows.Lists = null,
    /// Whether what its one shadow comes from has a color of its own, so that
    /// a target in `currentcolor` moves by the color of the first text.
    is_colored: bool = false,
    /// Whether it moves one of `inherited`, here so that a step of any other
    /// property looks up no key for it.
    is_inherited: bool,
    /// Whether it moves the text color of an element with a view mounted inside,
    /// or something that a sheet draws in `currentcolor`, which take it too.
    has_views: bool = false,

    /// The value at `now`.
    pub fn at(moving: *const Moving, now: Io.Timestamp) Shown {
        const running = if (moving.running) |*running| running else return moving.target;
        return if (running.isDone(now)) moving.target else moving.during(running, running.run.output(now));
    }

    /// The value where `running`, its transition, has the output `output` before
    /// its end. In line, as each frame asks it of each transition under way.
    inline fn during(moving: *const Moving, running: *const css.Transition, output: f32) Shown {
        const shown = css.lerp(running.from, running.to, output);
        if (moving.flips != null or moving.stored != null or moving.lists != null) return moving.duringHeld(shown[0]);
        const class: Shown.Class = switch (moving.target.class) {
            // The share it leaves goes with the way it has left.
            .fixed => if (shown[1] == 0) .fixed else .percent,
            .shadow, .inset_shadow => |class| return .ofShadow(shown, class),
            .current_shadow => return .ofShadow(shown, if (moving.is_colored) .shadow else .current_shadow),
            .oklab, .oklab_guest => |class| return .ofOklab(shown, class),
            else => |class| class,
        };
        return .{ .vector = shown, .class = class, .autos = moving.target.autos, .filters = moving.target.filters };
    }

    /// `during` for a value that no numbers hold, `fraction` of its way.
    noinline fn duringHeld(moving: *const Moving, fraction: f32) Shown {
        if (moving.flips) |from| {
            if (from.isInterpolable(moving.target)) return betweenSides(from, moving.target, fraction);
            return if (fraction < 0.5) from else moving.target;
        }
        if (moving.stored) |stored| return switch (stored.ends) {
            .clips => |clips| stored.between(moving.target.class == .border, clips[0], clips[1], fraction),
            .lengths => |ends| .ofLengths(stored.lengths.?.between(ends[0], ends[1], fraction, moving.target.autos)),
        };
        return shadowsShown(moving.lists.?.at(fraction));
    }

    /// Has `running`, the transition between the two that `stored` holds, go on
    /// toward end `end` of them.
    fn turn(moving: *Moving, running: css.Transition, end: usize, now: Io.Timestamp) void {
        moving.running = running.change(numbers(1, .{@floatFromInt(end)}).vector, now, moving.timing, moving.delay);
    }

    /// Comes to rest at `after`.
    fn settleAt(moving: *Moving, after: Shown) void {
        moving.target = if (moving.lists) |lists| shadowsShown(lists.keep(.target, after.items().slice())) else after;
    }

    /// Readies it to move from a color to `next`, where one of the two mixes in
    /// Oklab and the other does not, and returns `next` as it moves, or null
    /// where it is there or on its way. Out of line, as few colors do.
    noinline fn meetInOklab(moving: *Moving, next: Shown, now: Io.Timestamp) ?Shown {
        const is_running = if (moving.running) |*running| !running.isDone(now) else false;
        if (moving.target.class == .oklab_guest and next.class == .number) {
            if (css.eql(moving.target.vector, next.inOklab(.oklab_guest).vector)) return null;
            // At rest it is a color of sRGB as `next` is.
            if (!is_running) {
                moving.target = colorShown(colorOf(moving.target.vector, 0));
                moving.running = null;
                return next;
            }
        }
        const class: Shown.Class = if (next.class == .number) .oklab_guest else .oklab;
        if (is_running and !moving.target.isOklab()) {
            moving.target = moving.at(now);
            moving.running = null;
        }
        moving.target = moving.target.inOklab(class);
        return next.inOklab(class);
    }

    /// Moves by `lists` from here on, whatever it was moving by, or by what
    /// it did where `lists` is null.
    fn moveBy(moving: *Moving, lists: ?*shadows.Lists) void {
        const kept = lists orelse return;
        if (moving.lists != null) return;
        if (moving.flips) |from| moving.flips = shadowsShown(kept.keep(.from, from.items().slice()));
        if (moving.running) |*running| if (moving.flips == null) {
            var from = moving.target.item();
            from.is_current = from.is_current and !moving.is_colored;
            from.numbers = running.from;
            _ = kept.keep(.from, &.{from});
            from.numbers = running.reversing_from;
            _ = kept.keep(.reversing_from, &.{from});
            running.* = weighing(running.run);
        };
        moving.lists = kept;
        moving.settleAt(moving.target);
    }

    /// Whether it moves a size that has pixels and a share on its way, or a
    /// padding or a gap that has a share, of which `style.Lengths` holds a part.
    fn isMixed(moving: *const Moving, property: Property) bool {
        const has_shares = share_properties.contains(property);
        if (!isSize(property) and !has_shares) return false;
        if (moving.target.class == .lengths or moving.stored != null) return true;
        if (moving.flips) |from| if (from.class == .lengths or (from.class == .percent and from.vector[0] != 0) or from.eql(stretch)) return true;
        if (has_shares) {
            var most = @abs(moving.target.vector);
            if (moving.running) |*running| most += @abs(running.from) + @abs(running.to);
            const shares: Vector = .{ 0, 1, 0, 1, 0, 1, 0, 1 };
            return @reduce(.Add, most * shares) != 0;
        }
        if (!moving.target.isLength()) return false;
        const running = moving.running orelse return false;
        const either = @abs(running.from) + @abs(running.to);
        return either[0] != 0 and (either[1] != 0 or moving.target.class == .percent);
    }
};

/// A transition whose number is how far `run` has come, which weighs what
/// one vector does not hold.
fn weighing(run: css.Run) css.Transition {
    return .{ .from = @splat(0), .to = numbers(1, .{1}).vector, .reversing_from = @splat(0), .run = run };
}

/// An animation through keyframes of one element.
pub const Keyframed = struct {
    view: u32,
    node: u32,
    renders: u32,
    /// The keyframes it runs through, as the last take-in found them. A
    /// sheet's keyframes live as long as the sheet, and the take-in after a
    /// new sheet finds them again.
    keyframes: *const style.Keyframes,
    /// The properties that `keyframes` sets, as `runThrough` found them.
    sets: Property.Set = .empty,
    /// Those of them of which a keyframe sets some sides or corners alone.
    split: Property.Set = .empty,
    /// A hash of the keyframes' name, which tells another animation from
    /// this one across a new sheet.
    name: u64,
    timing: css.Iterations,
    /// The easing of each keyframe that names none.
    easing: motion.Easing,
    /// When it was first declared, moved on by the time it spent paused.
    start: Io.Timestamp,
    /// How far it had run when it paused, or null while it runs.
    paused: ?Io.Duration = null,
    /// The element's own value of each property, by property, which a
    /// keyframe that the keyframes leave out at 0 or at 1 takes.
    base: [property_count]Shown,
    /// How the value of a keyframe that says nothing of it goes with the
    /// element's own.
    composition: style.Animation.Composition = .replace,
    /// The functions of the element's own transform, where a sheet gives them.
    functions: ?*const style.TransformList = null,
    /// The element's plane, as the last paint numbered them, for an
    /// animation of its transform.
    plane: u32 = std.math.maxInt(u32),
    /// Whether it applied at the last step, so that the step after it ends
    /// puts the element's own values back.
    applied: bool = false,
    /// Whether it runs forever and its element did not show at the last
    /// count, so that it asks for no frame.
    hidden: bool = false,
    /// The timeline it follows in place of the clock, which holds it as a
    /// pause does.
    timeline: ?*timelines.Follower = null,
    /// Whether it ended and its element shows where, so that a step leaves
    /// the element to what else moves it.
    is_held: bool = false,
    /// `Moving.has_views` for keyframes that set the text color.
    has_views: bool = false,
    /// Whether a transform of theirs, or the element's own list, takes a share of
    /// its reference box.
    has_share: bool = false,
    /// Whether they set one of `inherited`, which `runThrough` notes so that a
    /// step of any others asks once.
    is_inherited: bool = false,
    /// Whether its sizes move to and from keywords, as `interpolate-size:
    /// allow-keywords` of its element says.
    allows_keywords: bool = false,

    /// Takes `keyframes` as those it runs through.
    pub fn runThrough(keyframed: *Keyframed, keyframes: *const style.Keyframes) void {
        keyframed.keyframes = keyframes;
        keyframed.sets = keyframes.properties();
        keyframed.split = keyframes.split();
        keyframed.has_share = keyframed.functions != null or keyframes.hasShare();
        keyframed.is_inherited = keyframed.sets.intersectWith(inherited).count() != 0;
    }

    /// How the values of `frame`, one of its keyframes, go with those under them.
    inline fn compositionOf(keyframed: *const Keyframed, frame: *const style.Keyframe) style.Animation.Composition {
        return frame.composition orelse keyframed.composition;
    }

    /// How far it has run at `now`, its pauses left out.
    pub fn elapsed(keyframed: *const Keyframed, now: Io.Timestamp) Io.Duration {
        return keyframed.paused orelse keyframed.start.durationTo(now);
    }

    /// Whether the next step moves it: it runs, and it has not ended, or its
    /// timeline moved.
    pub fn isMoving(keyframed: *const Keyframed, now: Io.Timestamp) bool {
        if (keyframed.paused != null) return if (keyframed.timeline) |timeline| timeline.has_moved else false;
        return keyframed.timing.phaseOf(keyframed.elapsed(now)) != .after;
    }
};

/// An element that the step under way moved, and what moving it asks for.
const Moved = bitpack struct(u128) {
    view: u32 = 0,
    node: u32 = 0,
    /// A property that layout reads moved.
    layout: bool = false,
    /// A property that the element's own records show moved.
    own: bool = false,
    /// Its opacity moved, which fades what is inside it too.
    opacity: bool = false,
    /// A property besides the opacity that its own records show moved.
    look: bool = false,
    /// Its text color moved, which the glyph records of the texts and
    /// icons that take their color from it show.
    recolor: bool = false,
    /// Its own records no longer show what it draws, as `write` says.
    reshaped: bool = false,
    /// A property that moves its plane moved, an individual transform or
    /// the transform of an animation.
    plane: bool = false,
    /// An origin moved, about which its plane turns or those inside it are
    /// seen.
    origin: bool = false,
    _: u56 = 0,

    /// What a move of each property asks for, by property, of no element.
    const asked: [property_count]Moved = table: {
        var table: [property_count]Moved = undefined;
        for (std.enums.values(Property)) |property| {
            const is_own = !property.isLayout() and property != .color and property != .visibility and property != .pointer_events and !property.isPlane() and !property.isOrigin();
            table[@backingInt(property)] = .{
                .layout = property.isLayout(),
                .own = is_own,
                .opacity = property == .opacity,
                .look = is_own and property != .opacity,
                .recolor = property == .color,
                .plane = property.isPlane() or property.isOrigin(),
                .origin = property.isOrigin(),
            };
        }
        break :table table;
    };

    /// Whether nothing but its plane shows what moved.
    fn isPlaneAlone(moved: Moved) bool {
        return !moved.layout and !moved.own and !moved.recolor and !moved.reshaped;
    }

    /// Adds what a move of `property` asks for.
    fn ask(moved: *Moved, property: Property) void {
        moved.* = @bitCast(@as(u128, @bitCast(moved.*)) | @as(u128, @bitCast(asked[@backingInt(property)])));
    }
};

/// How many entries the elements of one view have.
const Held = struct {
    /// Transitions of `transform`, which the view's paint finds.
    transforms: u32 = 0,
    /// The others, which a take-in finds.
    others: u32 = 0,

    fn countOf(held: *Held, value: std.meta.Tag(Value)) *u32 {
        return if (value == .transform) &held.transforms else &held.others;
    }
};

/// An element that a restyle with no body may have given other values.
const Touched = struct {
    view: u32,
    node: u32,
    /// Whether it declares another transition or animation than it did.
    has_new_motion: bool,

    fn lessThan(_: void, a: Touched, b: Touched) bool {
        if (a.view != b.view) return a.view < b.view;
        return a.node < b.node;
    }
};

/// What the table did since `Table.stats` was last set to zero.
pub const Stats = struct {
    /// Views that a take-in walked for what their elements declare.
    views: u32 = 0,
    /// Elements that a take-in read, those of such views among them.
    elements: u32 = 0,
    /// Entries whose declared value a restyle put back.
    restored: u32 = 0,
    /// Entries that a step of the clock looked at.
    stepped: u32 = 0,
    /// Animations through keyframes whose values a step wrote.
    animated: u32 = 0,
};

/// The animations of one window.
pub const Table = struct {
    /// `put` adds to them and `removeAt` takes from them, which keep `active`
    /// and `held`.
    entries: std.array_hash_map.Auto(Key, Entry) = .empty,
    /// What `Value` points at.
    transforms: std.heap.MemoryPool(Transform) = .empty,
    moving: std.heap.MemoryPool(Moving) = .empty,
    animated: std.heap.MemoryPool(Keyframed) = .empty,
    at_rest: std.heap.MemoryPool(Unmoved) = .empty,
    /// The entries for which `Entry.isActive` holds, by index, with room for
    /// all. Those at rest cost a frame and a restyle of others nothing.
    active: std.ArrayList(u32) = .empty,
    /// How many entries each view has, by its segment.
    held: std.ArrayList(Held) = .empty,
    /// How many entries are animations through keyframes.
    keyframed: u32 = 0,
    /// How many entries are each an `Unmoved`.
    unmoved: u32 = 0,
    /// How many transitions and animations move, which ask for frames.
    running: u32 = 0,
    /// How many animations ask for no frame until something else than the
    /// clock moves them on: those that run forever and did not show at the
    /// last count, and those that follow a timeline.
    hidden: u32 = 0,
    /// How many animations hold a value without moving, those that ended
    /// and those that are paused.
    holding: u32 = 0,
    /// The window's clock, as `Window.runTimers` last set it, which paint
    /// samples a running transition at.
    now: Io.Timestamp align(8) = .zero,
    /// The output of the transition that a step asked for last.
    outputs: css.Outputs align(8) = .{},
    /// The device pixels in a logical one, to which the width of a line snaps
    /// as it moves.
    scale: f32 = 1,
    /// The views that declared a transition or an animation since the last
    /// take-in, by row, which `takeDeclared` takes in.
    declared: std.ArrayList(u32) = .empty,
    /// The elements that a restyle with no body restyled alone since the last
    /// take-in, among those that declare a transition or an animation.
    touched: std.ArrayList(Touched) = .empty,
    /// How many of a view's entries the take-in under way found.
    found: u32 = 0,
    /// How many take-ins there have been, which tells the entries a take-in
    /// found from those it did not.
    pass: u32 = 0,
    /// The elements the step under way moved, kept for their capacity.
    moved: std.ArrayList(Moved) = .empty,
    /// What the elements that a restyle with no body gave a transition they
    /// had no entry for showed before it, which the next take-in starts
    /// their transitions from, and then empties.
    before: std.ArrayList(Before) = .empty,
    /// The elements of the view the take-in under way is at whose `display`
    /// is `none`, kept for their capacity.
    hidden_nodes: std.ArrayList(u32) = .empty,
    /// Whether an animation follows a timeline, which `measure` places after
    /// each layout.
    measures: bool = false,
    /// The filter lists and clip paths that motions show, by element and
    /// property, which the elements' decors point at while they move.
    stored: std.array_hash_map.Auto(Stored.Key, *Stored) = .empty,
    /// The views and the elements that hold the color of a motion around them.
    colored: std.array_hash_map.Auto(text_color.Colored.Key, text_color.Colored) = .empty,
    /// Whether a color that moves may reach a mounted view or what a sheet draws
    /// in `currentcolor`, which each take-in then hands it to.
    hands_color: bool = false,
    /// Whether one of `stored` may have lost its motion since the last
    /// take-in.
    may_prune: bool = false,
    /// The properties that a take-in has found a motion of, but for the
    /// transform, so that nothing looks for an entry of another.
    properties: Property.Set = .empty,
    /// What the views that asked to hear of an element's motions are told,
    /// or null in a window where no view asked.
    hearing: ?*Hearing = null,
    /// The lists of functions that transforms hold of a sheet that is gone.
    lists: std.heap.ArenaAllocator.State = .init,
    timelines: timelines.Store = .empty,
    stats: Stats = .{},

    pub const empty: Table = .{};

    pub fn deinit(table: *Table, gpa: Allocator) void {
        if (table.hearing) |hearing| {
            hearing.deinit(gpa);
            gpa.destroy(hearing);
        }
        for (table.stored.values()) |stored| {
            stored.deinit(gpa);
            gpa.destroy(stored);
        }
        table.stored.deinit(gpa);
        table.timelines.deinit(gpa);
        table.entries.deinit(gpa);
        table.transforms.deinit(gpa);
        table.moving.deinit(gpa);
        table.animated.deinit(gpa);
        table.at_rest.deinit(gpa);
        table.active.deinit(gpa);
        table.held.deinit(gpa);
        table.declared.deinit(gpa);
        table.touched.deinit(gpa);
        table.moved.deinit(gpa);
        table.colored.deinit(gpa);
        table.before.deinit(gpa);
        table.hidden_nodes.deinit(gpa);
        table.lists.promote(gpa).deinit();
        table.* = undefined;
    }

    /// Copies the lists of functions that the transforms and the tapes of
    /// `core` hold and the points of the easings they run along, for a sheet
    /// that is about to free them. A list there is no memory for goes: its
    /// transform is known by its matrix alone, and its easing is `linear`.
    pub fn keepLists(table: *Table, core: *Core) void {
        const gpa = core.gpa;
        var arena: std.heap.ArenaAllocator = .init(gpa);
        for (core.views.items(.tape)) |*tape| keepFunctions(arena.allocator(), tape);
        for (core.spares.items) |spare| if (spare.tape) |tape| keepFunctions(arena.allocator(), tape);
        for (table.entries.values()) |*entry| switch (entry.value) {
            .transform => |transform| {
                transform.functions = copyOf(arena.allocator(), transform.functions);
                transform.declared = copyOf(arena.allocator(), transform.declared);
                // Known by where it stands, which another sheet's may take.
                transform.sized = null;
                if (transform.running) |*running| keepPoints(arena.allocator(), &running.run.timing);
            },
            // The next take-in ends them where their points go with the sheet.
            .property, .keyframes, .unmoved => {},
        };
        table.lists.promote(gpa).deinit();
        table.lists = arena.state;
    }

    fn keepFunctions(arena: Allocator, tape: *Tape) void {
        for (tape.declaredTransforms()) |*record| record.functions = copyOf(arena, record.functions);
    }

    fn copyOf(arena: Allocator, list: ?*const style.TransformList) ?*const style.TransformList {
        return deep.dupe(arena, list) catch null;
    }

    fn keepPoints(arena: Allocator, timing: *motion.Timing) void {
        const eased = switch (timing.*) {
            .eased => |*eased| eased,
            .spring => return,
        };
        if (eased.easing != .linear_points) return;
        const points = arena.dupe(motion.Easing.Points.Point, eased.easing.linear_points.points) catch {
            eased.easing = .linear;
            return;
        };
        eased.easing = .{ .linear_points = .{ .points = points } };
    }

    /// Names, for a sweep of `rules` and of `lists` under way, the images, the
    /// motion paths, the grid templates, the background layers, the filters and
    /// the clip paths that an element takes back once what moves it ends.
    pub fn nameHeld(table: *const Table, rules: *Rules, lists: *MovingLists) void {
        for (table.stored.values()) |stored| switch (stored.own) {
            .offset => |own| if (own) |offset| rules.offsets.name(offset),
            .images => |own| if (own) |images| rules.moving.name(rules, &.{ .images = images }),
            .template => |own| if (own) |template| rules.templates.name(template),
            .layers => |own| rules.moving.name(rules, &.{ .backgrounds = own.list }),
            .filters => |own| lists.filters.nameList(own),
            .clip => |own| if (own) |clip| lists.clips.name(clip),
            .border => {},
        };
    }

    /// Whether a take-in has something to find.
    pub fn isNoted(table: *const Table) bool {
        return table.declared.items.len != 0 or table.touched.items.len != 0 or table.hands_color;
    }

    /// How far the timeline is that animation `index` of the element with
    /// `key` follows, through keyframes whose name has the hash `name`. Null
    /// while the timeline is inactive and before the take-in of such an
    /// animation.
    pub fn progressOn(table: *const Table, key: Tape.Key, index: u8, name: u64) ?f64 {
        const entry = table.entries.getPtr(.{ .element = key, .property = .transform, .animation = index }) orelse return null;
        const keyframed = entry.value.keyframes;
        if (keyframed.name != name) return null;
        return if (keyframed.timeline) |timeline| timeline.progress else null;
    }

    /// The entry of `key`, for the view whose segment is `segment`. A new one
    /// is counted, and the caller gives it its value.
    fn put(table: *Table, gpa: Allocator, key: Key, segment: u32) Allocator.Error!std.array_hash_map.Auto(Key, Entry).GetOrPutResult {
        if (table.held.items.len <= segment) try table.held.appendNTimes(gpa, .{}, segment + 1 - table.held.items.len);
        try table.active.ensureTotalCapacity(gpa, table.entries.count() + 1);
        const found = try table.entries.getOrPut(gpa, key);
        const kind = kindOf(key);
        if (!found.found_existing) {
            errdefer table.entries.swapRemoveAt(found.index);
            found.value_ptr.value = switch (kind) {
                .transform => .{ .transform = try table.transforms.create(gpa) },
                .property => .{ .property = try table.moving.create(gpa) },
                .keyframes => .{ .keyframes = try table.animated.create(gpa) },
                .unmoved => .{ .unmoved = try table.at_rest.create(gpa) },
            };
            table.held.items[segment].countOf(kind).* += 1;
            table.keyframed += @intFromBool(kind == .keyframes);
            table.unmoved += @intFromBool(kind == .unmoved);
        } else if (found.value_ptr.segment != segment) {
            table.held.items[found.value_ptr.segment].countOf(kind).* -= 1;
            table.held.items[segment].countOf(kind).* += 1;
            found.value_ptr.segment = segment;
        }
        return found;
    }

    /// Which kind of entry `key` names.
    fn kindOf(key: Key) std.meta.Tag(Value) {
        if (key.animation != 0) return if (key.property == .transform) .keyframes else .unmoved;
        return if (key.property == .transform) .transform else .property;
    }

    /// Puts the entry at `at` among the active ones or takes it from them,
    /// after its motion changed.
    fn follow(table: *Table, at: usize) void {
        const entry = &table.entries.values()[at];
        const is_active = entry.isActive(table.now);
        if (is_active == (entry.active != Entry.resting)) return;
        if (!is_active) return table.settle(at);
        entry.active = @intCast(table.active.items.len);
        table.active.appendAssumeCapacity(@intCast(at));
    }

    /// Takes the entry at `at` from the active ones, where the last of them
    /// takes its place.
    fn settle(table: *Table, at: usize) void {
        const values = table.entries.values();
        const place = values[at].active;
        if (place == Entry.resting) return;
        values[at].active = Entry.resting;
        _ = table.active.swapRemove(place);
        if (place < table.active.items.len) values[table.active.items[place]].active = place;
    }

    /// Removes the entry at `at`, where the last entry takes its place.
    fn removeAt(table: *Table, at: usize) void {
        table.settle(at);
        const entry = &table.entries.values()[at];
        table.held.items[entry.segment].countOf(entry.value).* -= 1;
        switch (entry.value) {
            .transform => |transform| table.transforms.destroy(transform),
            .property => |moving| table.moving.destroy(moving),
            .unmoved => |unmoved| {
                table.unmoved -= 1;
                table.at_rest.destroy(unmoved);
            },
            .keyframes => |keyframed| {
                timelines.leave(&table.timelines, keyframed);
                table.keyframed -= 1;
                table.animated.destroy(keyframed);
            },
        }
        if (table.stored.count() != 0) table.may_prune = true;
        table.entries.swapRemoveAt(at);
        if (at == table.entries.count()) return;
        const place = table.entries.values()[at].active;
        if (place != Entry.resting) table.active.items[place] = @intCast(at);
    }

    /// The `Unmoved` of `element`, or null for an element with none.
    fn unmovedOf(table: *const Table, element: Tape.Key) ?*Entry {
        if (table.unmoved == 0) return null;
        return table.entries.getPtr(.ofUnmoved(element));
    }

    /// Whether the element with `key` has a transition of `property`, one that is
    /// no transform.
    fn hasTransition(table: *const Table, key: Tape.Key, property: Property) bool {
        return table.properties.contains(property) and table.entries.contains(.{ .element = key, .property = property });
    }

    /// Removes the entry of `key`, and returns whether there was one.
    fn remove(table: *Table, key: Key) bool {
        table.removeAt(table.entries.getIndex(key) orelse return false);
        return true;
    }

    /// How many entries the view whose segment is `segment` has.
    fn heldOf(table: *const Table, segment: u32) Held {
        return if (segment < table.held.items.len) table.held.items[segment] else .{};
    }
};

/// A filter list, a clip path, a border shape or a motion path that a motion
/// shows: what the element's decor or transform record points at while it
/// moves, since a decor holds a filter list as a slice and a clip path and
/// the images that hold a border shape behind a pointer, and a transform
/// record holds the motion path behind a pointer.
pub const Stored = struct {
    const nothing_cut: BorderShape = .{ .outer = .{ .shape = .{ .inset = .{} } } };

    filters: [@typeInfo(Vector).vector.len]style.Filter = undefined,
    /// The lists of filters that no numbers hold. An animation of the filters
    /// and an element that declares such a list allocate it.
    filter_lists: ?*FilterLists = null,
    /// The border shape, or the clip path as one with no inner shape.
    clip: BorderShape = .{ .outer = .{} },
    /// The element's images as it declares them, with the border shape in
    /// `clip` or the place of its picture in `place`. A motion of either
    /// allocates it.
    images: ?*style.Images = null,
    /// What a motion of the radii shows, which allocates it.
    corners: ?*Corners = null,
    /// A grid's template as it declares it, with the gaps of now. A motion of
    /// either gap allocates it, in what is stored of `row_gap`.
    template: ?*grid.Template = null,
    /// The element's background layers as it declares them, with the places and
    /// the sizes of now. A motion of either makes it, in what is stored of
    /// `background_position_x`.
    layers: ?*Layers = null,
    /// The element's motion path as it declares it, with the turn that
    /// `offset-rotate` moves.
    offset: style.Offset = .{ .path = .{ .line = .edge } },
    /// What the element declares, as the last take-in read it, and the list,
    /// the shape or the path it declares it with, which its decor or its record
    /// points at wherever the motion shows that value.
    declared: Shown = .{ .is_none = true },
    own: Kept = .{ .filters = &.{} },
    /// The lengths of a property that functions give some of, or null.
    lengths: ?*length_lists.Lists = null,
    /// Whether the last frame that showed it had a filter in the list, which
    /// places what is positioned inside the element. Null before the first.
    was_filter: ?bool = null,
    /// The place of x and y of a translation or an origin with such a length,
    /// which the element's transform record points at, or of a picture, which the
    /// images point at.
    place: style.paint.AnyPosition = .{},
    /// What places the picture: the images that the element declares, no more than
    /// its numbers, or `place`.
    placed_by: enum { declared, numbers, place } = .declared,
    /// The lists of shadows of an element that shows more than one.
    shadows: shadows.Lists = .{},
    /// Whether the colors of the shadows that the element declares mix in Oklab.
    is_oklab: bool = false,
    /// The clip paths or the border shapes that a motion goes between, copied,
    /// since the sheet or the tape that they come from may go first: two under
    /// way and the one declared since.
    clips: [3]Clip = @splat(.{}),
    /// The two of `clips` or of `lengths` that a transition is between.
    ends: Ends = .{ .clips = @splat(&nothing_cut) },
    /// The lists of `clip` on its way between two of them.
    lists: Lists = .{},

    /// The element's images as it declares them, with the radii of now, those
    /// that a function gives in `radii`.
    const Corners = struct {
        images: style.Images = .{},
        radii: [4]style.paint.Contour.CalculatedRadius = @splat(.{}),
    };

    const FilterLists = struct {
        /// Those that a motion goes between, copied with their text, since the
        /// sheet or the tape that they come from may go first: the two of a flip
        /// and the one declared since.
        kept: [3][]const style.Filter = @splat(&.{}),
        /// What an animation shows, which lasts until its next step.
        shown: Sum = .{},

        /// The filters of a list over another, or between two.
        const Sum = struct {
            items: [@typeInfo(Vector).vector.len]style.Filter = undefined,
            list: []const style.Filter = &.{},

            /// Adds `filters` to the list, or returns false where it has no room.
            fn append(made: *Sum, filters: []const style.Filter) bool {
                const len = made.list.len;
                if (len + filters.len > made.items.len) return false;
                @memcpy(made.items[len..][0..filters.len], filters);
                made.list = made.items[0 .. len + filters.len];
                return true;
            }
        };

        /// The copy of `filters`, made where none is equal, in the place of one
        /// that `used` does not hold.
        fn keep(lists: *FilterLists, gpa: Allocator, filters: []const style.Filter, used: []const ?*const []const style.Filter) Allocator.Error!*const []const style.Filter {
            for (&lists.kept) |*list| if (areEqualFilters(list.*, filters)) return list;
            const list = for (&lists.kept) |*list| {
                if (std.mem.findScalar(?*const []const style.Filter, used, list) == null) break list;
            } else unreachable;
            const copy = try dupe(gpa, filters);
            free(gpa, list.*);
            list.* = copy;
            return list;
        }

        fn dupe(gpa: Allocator, filters: []const style.Filter) Allocator.Error![]const style.Filter {
            const copy = try gpa.dupe(style.Filter, filters);
            errdefer gpa.free(copy);
            for (copy, 0..) |*filter, i| switch (filter.*) {
                .url => |*id| {
                    errdefer freeText(gpa, copy[0..i]);
                    id.* = try gpa.dupe(u8, id.*);
                },
                else => {},
            };
            return copy;
        }

        fn free(gpa: Allocator, filters: []const style.Filter) void {
            freeText(gpa, filters);
            gpa.free(filters);
        }

        fn freeText(gpa: Allocator, filters: []const style.Filter) void {
            for (filters) |filter| switch (filter) {
                .url => |id| gpa.free(id),
                else => {},
            };
        }
    };

    /// It stays where it is while a kept tape may point at it.
    const Layers = struct {
        list: [length_lists.List.max]style.Background = undefined,
        /// The images of `list` that a math function places.
        placed: [length_lists.List.max]style.paint.ComposedImage = undefined,
        /// The colors of a gradient that the decor draws as its only layer.
        stops: [2]style.paint.Stop = undefined,
        len: usize = 0,
    };

    const Ends = union(enum) {
        clips: [2]*const BorderShape,
        lengths: [2]*const length_lists.List,
    };

    const Clip = struct {
        value: BorderShape = nothing_cut,
        lists: Lists = .{},
    };

    /// The lists of an outer and an inner shape.
    const Lists = struct {
        outer: style.Shape.Lists = .{},
        inner: style.Shape.Lists = .{},

        fn deinit(lists: *Lists, gpa: Allocator) void {
            lists.outer.deinit(gpa);
            lists.inner.deinit(gpa);
        }

        /// Makes room for the lists of `clip`, or of one that moves to it.
        fn ensureRoom(lists: *Lists, gpa: Allocator, clip: *const BorderShape) Allocator.Error!void {
            if (clip.outer.shape) |shape| try lists.outer.ensureRoom(gpa, shape);
            if (clip.innerOrOuter().shape) |shape| try lists.inner.ensureRoom(gpa, shape);
        }

        /// Makes room for shapes on their way whose functions hold `parts` trees
        /// together.
        fn ensureParts(lists: *Lists, gpa: Allocator, parts: usize) Allocator.Error!void {
            try lists.outer.ensureParts(gpa, parts);
            try lists.inner.ensureParts(gpa, parts);
        }
    };

    const Kept = union(enum) {
        filters: []const style.Filter,
        clip: ?*const style.ClipPath,
        /// The images that hold a border shape or radii.
        images: ?*const style.Images,
        offset: ?*const style.Offset,
        template: ?*const grid.Template,
        layers: struct { gradient: ?style.Gradient = null, list: []const style.Background = &.{} },
        border: struct { color: Color, by_side: ?style.BorderColors },
    };

    /// Keeps what element `node` of `tape` declares of `property`, which reads
    /// as `declared`.
    fn keepOwn(stored: *Stored, tape: *const Tape, node: u32, property: Property, declared: Shown) void {
        const effect: Tape.Effect = if (tape.decorOf(node)) |index| tape.decors.items[index].effect else .{};
        stored.declared = declared;
        stored.own = switch (property) {
            .filter => .{ .filters = effect.filter },
            .backdrop_filter => .{ .filters = effect.backdrop_filter },
            .clip_path => .{ .clip = effect.clip_path },
            .border_shape, .radius, .object_position => .{ .images = effect.images },
            .offset_rotate => .{ .offset = individualOf(tape, node).offset },
            .border_color => .{ .border = .{ .color = tape.nodes.items(.paint)[node].border_color, .by_side = effect.border_colors } },
            else => unreachable,
        };
    }

    /// The copy of the element's images that a motion writes into, or null for a
    /// property that they do not hold.
    fn copyOfImages(stored: *const Stored) ?*style.Images {
        return if (stored.corners) |corners| &corners.images else stored.images;
    }

    fn deinit(stored: *Stored, gpa: Allocator) void {
        if (stored.lengths) |lists| {
            lists.deinit(gpa);
            gpa.destroy(lists);
        }
        if (stored.filter_lists) |lists| {
            for (lists.kept) |filters| FilterLists.free(gpa, filters);
            gpa.destroy(lists);
        }
        stored.shadows.deinit(gpa);
        for (&stored.clips) |*copy| copy.lists.deinit(gpa);
        stored.lists.deinit(gpa);
        if (stored.images) |images| gpa.destroy(images);
        if (stored.corners) |corners| gpa.destroy(corners);
        if (stored.template) |template| gpa.destroy(template);
        if (stored.layers) |layers| gpa.destroy(layers);
        stored.* = undefined;
    }

    /// The copy of `clip`, made where none is equal, in the place of one whose
    /// outer shape `used` does not hold, with room for one on its way to or
    /// from it.
    fn keepClip(stored: *Stored, gpa: Allocator, clip: *const BorderShape, used: []const ?*const style.ClipPath) Allocator.Error!*const BorderShape {
        try stored.lists.ensureRoom(gpa, clip);
        for (&stored.clips) |*copy| if (copy.value.eql(clip)) return &copy.value;
        const copy = for (&stored.clips) |*copy| {
            if (std.mem.findScalar(?*const style.ClipPath, used, &copy.value.outer) == null) break copy;
        } else unreachable;
        copy.value = clip.*;
        if (clip.outer.shape) |shape| copy.value.outer.shape = try copy.lists.outer.hold(gpa, shape);
        if (clip.inner) |inner| if (inner.shape) |shape| {
            copy.value.inner.?.shape = try copy.lists.inner.hold(gpa, shape);
        };
        var parts: usize = 0;
        for (&stored.clips) |*held| parts += held.value.countParts();
        try stored.lists.ensureParts(gpa, parts);
        return &copy.value;
    }

    /// The one of `clips` that `shown` points into, or the one that cuts
    /// nothing.
    fn copyOf(stored: *const Stored, shown: Shown) *const BorderShape {
        for (&stored.clips) |*copy| if (shown.outer() == &copy.value.outer) return &copy.value;
        return &nothing_cut;
    }

    /// The clip path, or with `is_border` the border shape, `t` of the way
    /// from `from` to `to`, which lasts until the next.
    fn between(stored: *Stored, is_border: bool, from: *const BorderShape, to: *const BorderShape, t: f32) Shown {
        return stored.sum(is_border, &.{ .{ .of = from, .weight = 1 - t }, .{ .of = to, .weight = t } });
    }

    /// A clip path as a border shape, and how much of it a sum takes.
    const Term = struct { of: *const BorderShape, weight: f32 };

    /// `terms` together, as `between` gives two. One of them may be what this
    /// gave last, under another animation.
    fn sum(stored: *Stored, is_border: bool, terms: []const Term) Shown {
        var outer: [style.shape.most_terms]style.Shape.Term = undefined;
        var inner: [style.shape.most_terms]style.Shape.Term = undefined;
        var has_inner = false;
        for (terms, outer[0..terms.len], inner[0..terms.len]) |term, *out, *in| {
            out.* = .{ .shape = term.of.outer.shape.?, .weight = term.weight };
            in.* = .{ .shape = term.of.innerOrOuter().shape.?, .weight = term.weight };
            has_inner = has_inner or term.of.inner != null;
        }
        const last = terms[terms.len - 1].of;
        const boxes = [2]style.shape.Box{ last.outer.box, last.innerOrOuter().box };
        stored.clip = .{
            .outer = .{ .shape = .sum(outer[0..terms.len], &stored.lists.outer), .box = boxes[0] },
            .inner = if (has_inner) .{ .shape = .sum(inner[0..terms.len], &stored.lists.inner), .box = boxes[1] } else null,
        };
        return if (is_border) .{ .class = .border, .held = .{ .border = &stored.clip } } else .{ .class = .shape, .held = .{ .clip = &stored.clip.outer } };
    }

    fn lengthLists(stored: *Stored, gpa: Allocator) Allocator.Error!*length_lists.Lists {
        if (stored.lengths) |lists| return lists;
        const lists = try gpa.create(length_lists.Lists);
        lists.* = .{};
        stored.lengths = lists;
        return lists;
    }

    pub const Key = struct { element: Tape.Key, property: Property };
};

/// What an element showed of a property before a change, its before-change
/// value, which a transition the element had no entry for starts from
/// (css-transitions-1 §starting).
pub const Before = struct {
    element: Tape.Key,
    property: Property,
    value: Showed,

    pub const Showed = union(enum) {
        /// A property other than `transform`.
        shown: Shown,
        transform: Rest,
        /// It has no before-change style: it was not there, or its
        /// `display` was `none` (css-transitions-2
        /// §defining-before-change-style).
        none,
    };

    /// A transform at rest, with its functions where a sheet gave a list.
    pub const Rest = struct {
        matrix: Mat4,
        functions: ?*const style.TransformList,
    };
};

/// What a sheet's `@starting-style` rules give an element for the
/// properties its transition moves, where it has no before-change style
/// (css-transitions-2 §defining-before-change-style).
pub const Starting = struct {
    /// The values, as a keyframe holds them, null where the rules give none.
    values: style.Keyframe = .{ .offset = 0 },
    /// The functions of the `transform` they give, when a list holds them.
    transform: ?*const style.TransformList = null,
    /// The place in `rares` of `css.Motions` of what gives them, where a CSS-wide
    /// keyword has a part in that.
    place: ?u32 = null,
};

/// What a sheet gives one element of a view: the transition and the
/// animation of its winning declarations.
pub const Declared = struct {
    /// The element, as an index into its view's tape.
    node: u32,
    transition: ?*const style.Transition = null,
    animation: ?*const style.Animation = null,
    /// The functions of its `transform` as the sheet declares them, when a
    /// transition or an animation of the sheet may move them.
    transform: ?*const style.TransformList = null,
    /// What the sheet's `@starting-style` gives it.
    starting: ?*const Starting = null,
    /// The `interpolate-size` it has, which it declares or inherits.
    sizes: style.InterpolateSize = .numeric_only,

    /// Whether a take-in has work with it: the table holds something that it
    /// moves, or its element's 3D record keeps its functions. The cascade
    /// steps a font size and custom properties by itself.
    pub fn isTakenIn(declared: *const Declared) bool {
        return declared.animation != null or declared.transform != null or (if (declared.transition) |list| list.movesAny() else false);
    }
};

/// Notes that the element of `declared` in `tape`, of the view at row
/// `index`, declares a transition or an animation: gives it a target whose
/// record paint keeps, unless its motion moves its transform, and notes the
/// view for `takeDeclared`. `Ui` calls it after the element's own target.
pub fn declare(core: *Core, tape: *Tape, index: u32, declared: Tape.Transform) Allocator.Error!void {
    try note(&core.scene.animations, core.gpa, index);
    if (declared.movesTransform()) return;
    const node = declared.node;
    const targets = &tape.targets;
    if (targets.items.len != 0 and targets.items[targets.items.len - 1].node == node) {
        targets.items[targets.items.len - 1].flags.animates = true;
    } else {
        try targets.append(core.gpa, .{ .node = node, .flags = .{ .animates = true }, .hover = .{}, .active = .{}, .focus = .{}, .key_context = .none });
    }
}

/// Notes view `index` for the next `takeDeclared`, as a body or a sheet
/// that gives one of its elements a transition or an animation does.
pub fn note(table: *Table, gpa: Allocator, index: u32) Allocator.Error!void {
    const declared = &table.declared;
    if (declared.items.len != 0 and declared.items[declared.items.len - 1] == index) return;
    try declared.append(gpa, index);
}

/// Notes the view at row `row`, whose sheet gives its elements `motions`, for
/// the next `takeDeclared`, unless the table neither holds nor takes in
/// anything of it.
pub fn noteStyled(core: *Core, row: u32, motions: []const Declared) Allocator.Error!void {
    const table = &core.scene.animations;
    const held = table.heldOf(core.views.items(.segment)[row]);
    if (held.transforms + held.others == 0) {
        for (motions) |*declared| {
            if (declared.isTakenIn()) break;
        } else return;
    }
    try note(table, core.gpa, row);
}

/// Notes element `node` of the view at row `row` for the next `takeDeclared`,
/// as a restyle of it alone does. `has_new_motion` says whether it gave the
/// element another transition or animation.
pub fn noteElement(core: *Core, row: u32, node: u32, has_new_motion: bool) Allocator.Error!void {
    const touched = &core.scene.animations.touched;
    if (touched.items.len != 0) {
        const last = &touched.items[touched.items.len - 1];
        if (last.view == row and last.node == node) {
            last.has_new_motion = last.has_new_motion or has_new_motion;
            return;
        }
    }
    try touched.append(core.gpa, .{ .view = row, .node = node, .has_new_motion = has_new_motion });
}

/// Has the next take-in find element `node` of the view at row `row` as one that was
/// not rendered before, whatever its transitions show now.
pub fn startAgain(core: *Core, row: u32, node: u32) Allocator.Error!void {
    const table = &core.scene.animations;
    const key = core.views.items(.tape)[row].nodes.items(.key)[node];
    if (table.unmovedOf(key)) |entry| entry.value.unmoved.is_hidden = true;
    for (std.enums.values(Property)) |property| {
        const entry = table.entries.getPtr(.{ .element = key, .property = property }) orelse continue;
        switch (entry.value) {
            inline .transform, .property => |moving| moving.is_hidden = true,
            .keyframes, .unmoved => unreachable,
        }
    }
    try noteElement(core, row, node, true);
}

/// Whether the view at row `row` has an entry that a take-in finds.
pub fn holds(core: *const Core, row: u32) bool {
    return core.scene.animations.heldOf(core.views.items(.segment)[row]).others != 0;
}

/// Notes each view whose body ran since the take-in that found its entries,
/// in a window with no sheet, whose restyle would note it. Out of line, as
/// `drop` is.
pub noinline fn noteRuns(core: *Core) Allocator.Error!void {
    const table = &core.scene.animations;
    const renders = core.views.items(.renders);
    for (table.entries.values()) |*entry| {
        const found = entry.value.place() orelse continue;
        if (found.view < renders.len and found.renders != renders[found.view]) try note(table, core.gpa, found.view);
    }
}

/// Takes in what the noted views and elements declare: starts, reverses or
/// retargets the transition of each property whose value changed, starts each
/// new animation, drops what no element declares any more, and writes what
/// moves into its element's columns. With `everything`, takes in every view
/// that has an entry. Out of line, so a frame with no animation pays only the
/// test.
pub noinline fn takeDeclared(core: *Core, everything: bool) Allocator.Error!void {
    const table = &core.scene.animations;
    const gpa = core.gpa;
    const views = core.views.slice();
    if (everything) for (views.items(.segment), 0..) |segment, row| {
        const held = table.heldOf(segment);
        if (held.transforms + held.others != 0) try note(table, gpa, @intCast(row));
    };
    if (!table.isNoted()) return;
    table.pass +%= 1;
    std.mem.sortUnstable(u32, table.declared.items, {}, std.sort.asc(u32));
    var previous: ?u32 = null;
    for (table.declared.items) |row| {
        if (previous == row) continue;
        previous = row;
        if (row < views.len) try takeInView(core, row);
    }
    if (table.touched.items.len != 0) try takeInTouched(core);
    if (table.hearing) |hearing| if (hearing.listeners.count() != 0) try timer.declareOwn(core, timer_id);
    table.declared.clearRetainingCapacity();
    table.touched.clearRetainingCapacity();
    table.before.clearRetainingCapacity();
    if (table.hands_color) try text_color.takeDeclared(core);
    if (table.may_prune) pruneStored(table, gpa);
    // The tapes just declared have no rectangles until layout, so each
    // animation keeps what the last step found of its element.
    count(table);
}

/// Takes in the elements that were restyled alone, but for those of the
/// views that this take-in took in whole.
fn takeInTouched(core: *Core) Allocator.Error!void {
    const table = &core.scene.animations;
    const views = core.views.slice();
    std.mem.sortUnstable(Touched, table.touched.items, {}, Touched.lessThan);
    var row: ?u32 = null;
    var is_taken = false;
    for (table.touched.items, 0..) |element, i| {
        if (element.view >= views.len) continue;
        const tape = &views.items(.tape)[element.view];
        if (element.node >= tape.nodes.len) continue;
        if (row != element.view) {
            row = element.view;
            is_taken = std.sort.binarySearch(u32, table.declared.items, element.view, orderRow) != null;
        }
        if (is_taken) continue;
        // The last of several notes of one element stands for all.
        const following = table.touched.items[i + 1 ..];
        if (following.len != 0 and following[0].view == element.view and following[0].node == element.node) {
            following[0].has_new_motion = following[0].has_new_motion or element.has_new_motion;
            continue;
        }
        const motions: Motions = .of(core, element.view, element.node);
        if (!motions.isNone()) try takeInElement(core, element.view, motions, isHidden(tape, element.node));
        if (tape.transformOf(element.node)) |found| tape.declaredTransforms()[found].functions = motions.functions;
        if (element.has_new_motion) dropUnfound(core, element.view, tape.nodes.items(.key)[element.node]);
    }
}

fn orderRow(row: u32, at: u32) std.math.Order {
    return std.math.order(row, at);
}

/// Drops each entry of the element with `key` of the view at row `row` that
/// the take-in under way did not find.
noinline fn dropUnfound(core: *Core, row: u32, key: Tape.Key) void {
    const table = &core.scene.animations;
    if (table.unmovedOf(key)) |entry| if (entry.seen != table.pass) std.safety.assert(table.remove(.ofUnmoved(key)));
    var each = table.properties.iterator();
    while (each.next()) |property| {
        const at = table.entries.getIndex(.{ .element = key, .property = property }) orelse continue;
        if (table.entries.values()[at].seen != table.pass) table.removeAt(at);
    }
    var index: u8 = 1;
    while (table.entries.getIndex(.{ .element = key, .property = .transform, .animation = index })) |at| : (index +%= 1) {
        if (table.entries.values()[at].seen == table.pass) continue;
        const value = table.entries.values()[at].value;
        const had_color = value == .keyframes and value.keyframes.sets.contains(.color);
        inherit.markLayout(core, row);
        table.removeAt(at);
        if (had_color) takeColorAround(core, row, key);
    }
}

/// Gives the texts of the element with `key` of the view at row `row`, whose
/// keyframes of a color went, the one that a motion around it shows. It wrote
/// its own while they were still there, and the view paints for their end.
noinline fn takeColorAround(core: *Core, row: u32, key: Tape.Key) void {
    const table = &core.scene.animations;
    if (table.active.items.len == 0 or text_color.moves(table, key)) return;
    const tape = &core.views.items(.tape)[row];
    const node = nodeOf(tape, key) orelse return;
    const color = text_color.around(core, row, node) orelse return;
    _ = writeTextColor(table, tape, node, node, color);
}

/// What the body and the sheet give one element that moves it. The fields an
/// element sets itself win over a sheet's, as a style attribute does
/// (css-cascade-5 §style-attr).
const Motions = struct {
    node: u32,
    transition: ?*const style.Transition = null,
    animation: ?*const style.Animation = null,
    /// The functions of its transform, when the sheet gives a list.
    functions: ?*const style.TransformList = null,
    starting: ?*const Starting = null,
    sizes: style.InterpolateSize = .numeric_only,

    /// Those of element `node` of the view at row `row`.
    fn of(core: *const Core, row: u32, node: u32) Motions {
        const tape = &core.views.items(.tape)[row];
        const record = if (tape.transformOf(node)) |found| &tape.declaredTransforms()[found] else null;
        return .from(node, record, givenOf(core, row, node));
    }

    fn from(node: u32, record: ?*const Tape.Transform, given: ?*const Declared) Motions {
        var motions: Motions = .{ .node = node };
        if (record) |found| {
            motions.transition = found.transition;
            motions.animation = found.animation;
        }
        if (given) |found| {
            motions.transition = motions.transition orelse found.transition;
            motions.animation = motions.animation orelse found.animation;
            motions.functions = found.transform;
            motions.starting = found.starting;
            motions.sizes = found.sizes;
        }
        return motions;
    }

    fn isNone(motions: Motions) bool {
        return motions.transition == null and motions.animation == null;
    }
};

fn orderDeclared(node: u32, declared: Declared) std.math.Order {
    return std.math.order(node, declared.node);
}

/// Takes in every element of the view at row `row` that declares a
/// transition or an animation, through its body or through the sheet, and
/// drops the view's entries that no element declares any more.
fn takeInView(core: *Core, row: u32) Allocator.Error!void {
    const table = &core.scene.animations;
    const tape = &core.views.items(.tape)[row];
    var records = tape.declaredTransforms();
    const sheet = sheetOf(core, row);
    table.stats.views += 1;
    table.hidden_nodes.clearRetainingCapacity();
    if (tape.lasting.may_hide) for (tape.rare_layouts.items) |flexbox| {
        if (flexbox.display == .none) try table.hidden_nodes.append(core.gpa, flexbox.node);
    };
    table.found = 0;
    var r: usize = 0;
    var s: usize = 0;
    while (r < records.len or s < sheet.len) {
        const node = @min(if (r < records.len) records[r].node else std.math.maxInt(u32), if (s < sheet.len) sheet[s].node else std.math.maxInt(u32));
        const record = if (r < records.len and records[r].node == node) &records[r] else null;
        const given = if (s < sheet.len and sheet[s].node == node) &sheet[s] else null;
        const motions: Motions = .from(node, record, given);
        r += @intFromBool(record != null);
        s += @intFromBool(given != null);
        if (record) |found| found.functions = motions.functions;
        if (motions.isNone()) continue;
        try takeInElement(core, row, motions, tape.lasting.is_boxless or isHiddenAmong(table.hidden_nodes.items, tape, node));
        // A record given to an element that a sheet moves the transform of
        // goes where the walk stands.
        if (tape.declaredTransforms().len != records.len) {
            records = tape.declaredTransforms();
            r += 1;
        }
    }
    // What this take-in did not find, the view no longer declares.
    const segment = core.views.items(.segment)[row];
    var at = table.entries.count();
    while (at != 0 and table.heldOf(segment).others != table.found) {
        at -= 1;
        const entry = &table.entries.values()[at];
        if (entry.value == .transform or entry.segment != segment or entry.seen == table.pass) continue;
        // Its keyframes may have gone with their sheet, so nothing tells
        // whether it moved a size.
        const key = table.entries.keys()[at].element;
        const had_color = entry.value == .keyframes and entry.value.keyframes.sets.contains(.color);
        if (entry.value == .keyframes) inherit.markLayout(core, row);
        table.removeAt(at);
        if (had_color) takeColorAround(core, row, key);
    }
    // The paint of a view with no 3D record looks for no transition of one.
    if (tape.declaredTransforms().len == 0 and table.heldOf(segment).transforms != 0) sweep(table, segment, null);
}

/// What the window's sheet gives the elements of the view at row `row`, in
/// the order of their elements.
fn sheetOf(core: *const Core, row: u32) []const Declared {
    const styles = core.styles orelse return &.{};
    return styles.motionsOf(row);
}

/// What the window's sheet gives element `node` of the view at row `row`, or
/// null.
fn givenOf(core: *const Core, row: u32, node: u32) ?*const Declared {
    const sheet = sheetOf(core, row);
    return if (std.sort.binarySearch(Declared, sheet, node, orderDeclared)) |found| &sheet[found] else null;
}

/// Takes in the element of the view at row `row` that declares `motions`, and
/// writes what moves into its columns. `is_hidden` says whether it or one
/// around it has `display: none`.
fn takeInElement(core: *Core, row: u32, taken: Motions, is_hidden: bool) Allocator.Error!void {
    var motions = taken;
    // Nothing animates it, and what did starts anew once it makes a box
    // (css-animations-1 §animations).
    if (is_hidden) motions.animation = null;
    const node = motions.node;
    const transition = motions.transition;
    const animated = motions.animation;
    const functions = motions.functions;
    const starting = motions.starting;
    const sizes = motions.sizes;
    const table = &core.scene.animations;
    table.stats.elements += 1;
    const gpa = core.gpa;
    const views = core.views.slice();
    const tape = &views.items(.tape)[row];
    const segment = views.items(.segment)[row];
    const renders = views.items(.renders)[row];
    const key = tape.nodes.items(.key)[node];
    const now = table.now;

    // Only what the element's motions move is read, and the color and what
    // the element gives its text, which walk what is inside it, only for a
    // motion of them.
    var wanted: Property.Set = .empty;
    var rest: Resting = .{};
    if (transition) |list| {
        const moved = movedBy(list);
        rest = try takeInResting(core, row, motions, moved, is_hidden);
        wanted = moved.differenceWith(rest.is);
    }
    const moves_transform = wanted.contains(.transform);

    var needs_decor = false;
    var needs_line = false;
    // Whether a step rewrites the element's record.
    var steps_record = false;
    // Whether a color it declares or moves to mixes in Oklab.
    var has_oklab = false;
    var stores: Property.Set = .empty;
    if (transition) |list| {
        needs_decor = wanted.intersectWith(comptime outline_properties.unionWith(.initMany(&.{ .shadow, .opacity }))).count() != 0;
        needs_line = wanted.contains(.text_decoration_color);
        has_oklab = list.oklab.count() != 0;
        stores = wanted.intersectWith(comptime .initMany(&.{ .filter, .backdrop_filter, .clip_path, .offset_rotate }));
        if (wanted.contains(.border_shape) and (borderShapeOf(tape, node) != null or table.entries.contains(.{ .element = key, .property = .border_shape }))) stores.insert(.border_shape);
    }
    var item_at = animated;
    while (item_at) |item| : (item_at = item.next) {
        const sets = item.keyframes.properties();
        wanted.setUnion(sets);
        steps_record = steps_record or sets.intersectWith(record_properties).count() != 0;
        if (sets.intersectWith(comptime outline_properties.unionWith(.initMany(&.{ .shadow, .opacity }))).count() != 0) needs_decor = true;
        needs_line = needs_line or sets.contains(.text_decoration_color);
        has_oklab = has_oklab or item.oklab.count() != 0 or item.keyframes.oklab().count() != 0;
        stores.setUnion(sets.intersectWith(.initMany(&.{ .filter, .backdrop_filter, .clip_path, .border_shape, .offset_rotate })));
    }
    if (stores.count() != 0) {
        needs_decor = needs_decor or stores.contains(.filter) or stores.contains(.backdrop_filter) or stores.contains(.clip_path) or stores.contains(.border_shape);
        var each = stores.iterator();
        while (each.next()) |property| try ensureStored(table, gpa, key, property);
    }
    if (needs_decor) try ensureDecor(tape, gpa, node);
    if (needs_line) try ownLine(tape, gpa, node);
    wanted.remove(.transform);
    var fresh: [property_count]Shown = undefined;
    // One test for both, since most motions move none of either.
    if (wanted.intersectWith(comptime mixed_properties.unionWith(picture_properties)).count() != 0) {
        if (wanted.intersectWith(mixed_properties).count() != 0) try ensureOffsets(tape, gpa, node);
        if (wanted.intersectWith(picture_properties).count() != 0) wanted = try keepPictures(table, tape, gpa, key, node, wanted, &fresh);
    }
    if (showsContentSize(animated, starting)) try ensureRareLayout(tape, gpa, node);
    if (moves_transform or wanted.intersectWith(Property.planes).count() != 0 or (if (animated) |list| list.setsPlane() else false)) try giveMotion(tape, gpa, node, transition, animated);
    if (moves_transform) {
        const own = ownTransform(tape, node);
        var from = own;
        var from_functions = functions;
        var starts = false;
        if (is_hidden) {
            // An element whose `display` is `none` moves nothing.
        } else if (rest.was.contains(.transform) and !rest.was_hidden) {
            from = .identity;
            from_functions = null;
        } else rests: {
            const known = table.entries.getPtr(.{ .element = key, .property = .transform });
            if (known) |entry| if (!entry.value.transform.is_hidden) break :rests;
            var none: length_lists.List = undefined;
            const before = if (known == null) beforeOf(core, row, key, .transform, &none) else null;
            if (before != null and before.? == .transform) {
                from = before.?.transform.matrix;
                from_functions = before.?.transform.functions;
            } else if (starting) |found| if (found.transform) |list_shown| {
                from = style.transform_function.matrixOf(list_shown.functions, .{});
                from_functions = list_shown;
                starts = true;
            };
        }
        try declareFunctions(core, row, key, own, functions, from, from_functions, is_hidden);
        if (starts) table.entries.getPtr(.{ .element = key, .property = .transform }).?.value.transform.waits_for_box = true;
    }
    table.properties.setUnion(wanted);
    var wanted_each = wanted.iterator();
    while (wanted_each.next()) |property| {
        var list: length_lists.List = undefined;
        const shown = &fresh[@backingInt(property)];
        shown.* = if (inherited.contains(property)) computed(core, row, node, property) else read(tape, node, property, &list);
        if (shown.class == .lengths) try keepLengths(table, gpa, key, property, shown);
    }
    if (wanted.intersectWith(gap_properties).count() != 0) try keepGaps(core, row, key, node, wanted, &fresh);
    if (animated != null and wanted.intersectWith(length_properties).count() != 0) try reserveLengths(table, tape, gpa, key, node, wanted, animated, &fresh, sizes);
    if (table.stored.count() != 0) {
        if (wanted.contains(.radius)) try keepCorners(table, tape, gpa, key, node, fresh[@backingInt(Property.radius)]);
        if (wanted.contains(.border_color)) try keepSideColors(table, tape, gpa, key, node, fresh[@backingInt(Property.border_color)]);
        if (wanted.contains(.object_position)) keepPlace(table, tape, key, node, fresh[@backingInt(Property.object_position)]);
    }
    if (wanted.intersectWith(size_properties).count() != 0) if (mixesSizes(animated, &fresh, sizes)) try ensureOffsets(tape, gpa, node);
    if (animated != null and wanted.intersectWith(share_properties).count() != 0) if (addsShares(animated)) try ensureOffsets(tape, gpa, node);
    if (has_oklab) try markOklab(table, gpa, key, transition, animated, wanted, &fresh);
    if (wanted.intersectWith(shadow_properties).count() != 0) try keepShadows(table, tape, gpa, key, node, wanted, animated, &fresh);
    if (wanted.contains(.outline_color)) inkOutline(core, row, node, &fresh[@backingInt(Property.outline_color)]);
    if (wanted.contains(.clip_path)) try keepClips(core, row, key, .clip_path, animated, &fresh[@backingInt(Property.clip_path)]);
    if (stores.contains(.border_shape)) try keepClips(core, row, key, .border_shape, animated, &fresh[@backingInt(Property.border_shape)]);
    var stores_each = stores.iterator();
    while (stores_each.next()) |property| {
        const shown = &fresh[@backingInt(property)];
        const stored = table.stored.get(.{ .element = key, .property = property }).?;
        if (isFilter(property) and (animated != null or shown.class == .filters)) try keepFilters(table, gpa, key, property, stored, shown);
        stored.keepOwn(tape, node, property, shown.*);
    }

    var moved_each = wanted.iterator();
    if (transition) |list| while (moved_each.next()) |property| {
        const item = list.of(property) orelse continue;
        const declared = fresh[@backingInt(property)];
        // An element at rest with no border shape needs none, though `all`
        // names it.
        if (property == .border_shape and declared.class == .discrete and !table.entries.contains(.{ .element = key, .property = property })) {
            _ = table.remove(.{ .element = key, .property = property });
            continue;
        }
        const after = afterChange(core, tape, node, key, property, declared);
        const allows: Allows = .{
            .keywords = sizes == .allow_keywords or item.sizes == .allow_keywords,
            .discrete = item.allows_discrete,
        };
        const found = try table.put(gpa, .{ .element = key, .property = property }, segment);
        table.found += @intFromBool(!found.found_existing or found.value_ptr.seen != table.pass);
        if (!found.found_existing) {
            // An element with no entry starts from what it showed before the
            // change, or with no before-change style from its starting style
            // (css-transitions-1 §starting, css-transitions-2
            // §defining-before-change-style).
            var held: length_lists.List = undefined;
            var start = if (rest.was.contains(property))
                (if (is_hidden) null else if (!rest.was_hidden) initial_values.get(property) else if (declared.isShadow()) try startingShadows(table, tape, gpa, key, node, property, starting) else startingOf(starting, property, tape, node, declared, &held))
            else if (declared.isShadow()) try startOfShadows(core, row, key, node, property, starting, is_hidden) else startOf(core, row, key, node, property, starting, declared, is_hidden, &held);
            if (start) |*from| if (fitted_properties.contains(property)) fitStart(core, row, node, property, from);
            if (start) |from| if (from.eql(after)) {
                start = null;
            };
            if (start) |*from| if (from.class == .lengths) try keepLengthsBeside(table, gpa, key, property, from, after);
            if (start) |*from| if (from.class == .filters) try keepFiltersBeside(table, gpa, key, property, from, after);
            if (holdsShape(property)) if (start) |*from| {
                from.* = try keepClipOf(table, gpa, key, property, from.*, &.{after.outer()});
            };
            if (start) |from| if (isSize(property) and from.class == .discrete and sizingOf(from).isIntrinsic()) try ensureRareLayout(tape, gpa, node);
            found.value_ptr.* = .{ .segment = segment, .seen = table.pass, .value = found.value_ptr.value };
            found.value_ptr.value.property.* = .{
                .is_inherited = inherited.contains(property),
                .view = row,
                .node = node,
                .renders = renders,
                .declared = declared,
                .target = start orelse after,
                .timing = item.timing,
                .delay = item.delay,
                .is_hidden = is_hidden,
            };
            if (declared.isShadow()) found.value_ptr.value.property.moveBy(try listsWith(table, gpa, key, property, start));
            if (start) |from| try send(table, tape, gpa, key, property, found.value_ptr.value.property, after, now, allowsBetween(allows, property, from, after));
        } else if (is_hidden or found.value_ptr.value.property.is_hidden) {
            // An element whose `display` is `none` moves nothing, and one that
            // leaves it has no before-change style.
            const entry = found.value_ptr;
            entry.seen = table.pass;
            const moving = entry.value.property;
            moving.view = row;
            moving.node = node;
            moving.renders = renders;
            moving.declared = declared;
            moving.timing = item.timing;
            moving.delay = item.delay;
            moving.running = null;
            var held: length_lists.List = undefined;
            const given = if (is_hidden) null else if (declared.isShadow()) try startingShadows(table, tape, gpa, key, node, property, starting) else startingOf(starting, property, tape, node, declared, &held);
            if (declared.isShadow()) moving.moveBy(try listsWith(table, gpa, key, property, given));
            moving.settleAt(after);
            if (!is_hidden) {
                if (given) |from| {
                    var start = from;
                    if (from.class == .lengths) try keepLengthsBeside(table, gpa, key, property, &start, after);
                    if (from.class == .filters) try keepFiltersBeside(table, gpa, key, property, &start, after);
                    if (holdsShape(property)) start = try keepClipOf(table, gpa, key, property, start, &.{after.outer()});
                    if (!start.eql(after)) {
                        moving.settleAt(start);
                        try send(table, tape, gpa, key, property, moving, after, now, allowsBetween(allows, property, start, after));
                    }
                }
            }
            moving.is_hidden = is_hidden;
        } else {
            const entry = found.value_ptr;
            entry.seen = table.pass;
            const moving = entry.value.property;
            if (declared.isShadow()) moving.moveBy(listsOf(table, key, property));
            moving.view = row;
            moving.node = node;
            moving.renders = renders;
            moving.declared = declared;
            moving.timing = item.timing;
            moving.delay = item.delay;
            if (!moving.target.eql(after)) try send(table, tape, gpa, key, property, moving, after, now, allowsBetween(allows, property, moving.target, after));
        }
        const entered = found.value_ptr.value.property;
        if (entered.isMixed(property)) try ensureOffsets(tape, gpa, node);
        const at_now = entered.at(now);
        if (holdsShape(property) and !at_now.is_none) try tape.markStepped(gpa);
        const is_handed = handed_down.contains(property);
        if (is_handed and entered.running == null) {
            unmove(tape, node, property);
        } else if (property == .color) {
            takeInColor(core, row, entered, at_now);
        } else {
            if (is_handed) try ownRecord(core, row, node, property);
            _ = write(table, tape, node, property, at_now);
        }
        found.value_ptr.is_restored = false;
        table.follow(found.index);
        steps_record = steps_record or (entered.running != null and record_properties.contains(property));
    };
    if (animated) |first| if (wanted.intersectWith(handed_down).count() != 0) try ownRecords(core, row, node, first);

    var index: u8 = 1;
    item_at = animated;
    while (item_at) |item| : ({
        item_at = item.next;
        index +%= 1;
    }) {
        const name = std.hash.Wyhash.hash(0, item.keyframes.name);
        const found = try table.put(gpa, .{ .element = key, .property = .transform, .animation = index }, segment);
        table.found += @intFromBool(!found.found_existing or found.value_ptr.seen != table.pass);
        const is_new = !found.found_existing or found.value_ptr.value.keyframes.name != name;
        if (found.found_existing and is_new) {
            table.settle(found.index);
            timelines.leave(&table.timelines, found.value_ptr.value.keyframes);
        }
        const entry = found.value_ptr;
        const keyframed = entry.value.keyframes;
        if (is_new) {
            entry.* = .{ .segment = segment, .seen = table.pass, .value = entry.value };
            keyframed.* = .{
                .view = row,
                .node = node,
                .renders = renders,
                .keyframes = item.keyframes,
                .name = name,
                .timing = undefined,
                .easing = item.easing,
                .start = now,
                .paused = if (item.play_state == .paused) .zero else null,
                .base = undefined,
            };
        }
        entry.seen = table.pass;
        entry.is_restored = false;
        const timing: css.Iterations = .{ .duration = item.duration, .delay = item.delay, .count = item.iterations, .direction = item.direction, .fill = item.fill };
        const is_changed = is_new or (keyframed.keyframes != item.keyframes and !table.timelines.placed.isPlacing(found.key_ptr.*, keyframed.keyframes, item.keyframes)) or (keyframed.is_held and (keyframed.composition != item.composition or !std.meta.eql(keyframed.timing, timing))) or
            (keyframed.timeline != null and (keyframed.composition != item.composition or item.timeline == null));
        if (is_changed) try markShown(core, row, item.keyframes);
        // The paint that follows a body or a mark shows where it ended.
        const is_painted = is_changed or keyframed.renders != renders;
        keyframed.view = row;
        keyframed.node = node;
        keyframed.renders = renders;
        keyframed.runThrough(item.keyframes);
        keyframed.sets = keyframed.sets.intersectWith(wanted.unionWith(.initOne(.transform)));
        if (has_oklab) keyframed.split.setUnion(item.oklab.unionWith(item.keyframes.oklab()).differenceWith(shadow_properties));
        keyframed.easing = item.easing;
        keyframed.base = fresh;
        keyframed.composition = item.composition;
        keyframed.allows_keywords = sizes == .allow_keywords;
        keyframed.functions = functions;
        keyframed.has_share = keyframed.has_share or functions != null;
        keyframed.has_views = keyframed.sets.contains(.color) and text_color.reachesPast(core, row, node);
        table.hands_color = table.hands_color or keyframed.has_views;
        if (item.timeline) |attachment| {
            try followTimeline(core, row, found.key_ptr.*, keyframed, item, timing, attachment);
            continue;
        }
        if (keyframed.timeline != null) {
            timelines.leave(&table.timelines, keyframed);
            keyframed.start = now;
            keyframed.paused = null;
        }
        keyframed.timing = timing;
        // A pause holds the time it has run, and running again goes on from
        // there (css-animations-1 §4.8, `animation-play-state`).
        switch (item.play_state) {
            .paused => if (keyframed.paused == null) {
                keyframed.paused = keyframed.start.durationTo(now);
            },
            .running => if (keyframed.paused) |held| {
                keyframed.start = now.subDuration(held);
                keyframed.paused = null;
            },
        }
        keyframed.is_held = (keyframed.is_held or is_painted) and !keyframed.isMoving(now);
    }
    // What the animations show together waits until each is taken in and
    // those past the end of the list are gone.
    while (table.remove(.{ .element = key, .property = .transform, .animation = index })) : (index +%= 1) inherit.markLayout(core, row);
    if (animated != null) {
        index = 1;
        while (table.entries.getIndex(.{ .element = key, .property = .transform, .animation = index })) |at| : (index +%= 1) {
            _ = applyKeyframes(table, tape, key, table.entries.values()[at].value.keyframes, now);
            table.follow(at);
        }
    }
    if (wanted.contains(.outline_style)) if (tape.decorOf(node)) |at| {
        const shows = if (tape.decors.items[at].effect.outline) |outline| !outline.style.isNone() else false;
        if (shows or setsOutline(animated)) try tape.markOutline(gpa);
    };
    if (stores.count() != 0) if (try moveFilter(core, row, node)) inherit.markLayout(core, row);
    if (steps_record and tape.targetOf(node) == null) try keepRecord(core, row, node);
    // The views inside took what the sheet declares.
    if (wanted.contains(.text_shadow) and tape.text_shadows != null) try handShadows(core, row, node);
}

/// Notes whether a motion shows a filter on element `node` of the view at row
/// `row`, and returns whether that is new, which moves what is positioned
/// inside the element (filter-effects-1 §5).
fn moveFilter(core: *Core, row: u32, node: u32) Allocator.Error!bool {
    const tape = &core.views.items(.tape)[row];
    if (!tape.isPlacedByFilters()) return false;
    const effect = &tape.decors.items[tape.decorOf(node) orelse return false].effect;
    const key = tape.nodes.items(.key)[node];
    var is_new = false;
    for ([_]Property{ .filter, .backdrop_filter }, [_][]const style.Filter{ effect.filter, effect.backdrop_filter }) |property, filters| {
        const stored = core.scene.animations.stored.get(.{ .element = key, .property = property }) orelse continue;
        const was_filter = stored.was_filter orelse (stored.own.filters.len != 0);
        stored.was_filter = filters.len != 0;
        is_new = is_new or was_filter != stored.was_filter.?;
    }
    if (is_new and effect.isFilter()) try tape.markFilter(core.gpa, effect.*);
    return is_new;
}

/// Writes what `moving`, a transition of the text color of an element of the
/// view at row `row`, shows now, or at rest the color of a motion around it.
fn takeInColor(core: *Core, row: u32, moving: *Moving, shown: Shown) void {
    const table = &core.scene.animations;
    const rests = moving.running == null;
    const around = if (rests and table.active.items.len != 0) text_color.around(core, row, moving.node) else null;
    _ = write(table, &core.views.items(.tape)[row], moving.node, .color, if (around) |color| colorShown(color) else shown);
    moving.has_views = !rests and text_color.reachesPast(core, row, moving.node);
    table.hands_color = table.hands_color or moving.has_views;
}

/// Whether a keyframe of `animated` gives an outline a style, which paint
/// finds only on a tape that `Tape.markOutline` marked.
fn setsOutline(animated: ?*const style.Animation) bool {
    return if (animated) |list| list.sets(.outline_style) else false;
}

/// Has `keyframed`, the animation `key` of the view at row `row` that declares
/// `item`, follow the timeline of `attachment`, and marks the view for what
/// that changes. Out of line, as few animations have a timeline.
noinline fn followTimeline(core: *Core, row: u32, key: Key, keyframed: *Keyframed, item: *const style.Animation, declared: css.Iterations, attachment: *const timelines.Attachment) Allocator.Error!void {
    const store = &core.scene.animations.timelines;
    const followed = try timelines.follow(store, core.gpa, keyframed, declared, item.play_state, attachment);
    // Where keyframes stand that name a range depends on the delay too.
    if (timelines.awaitsPlaces(store, key, keyframed) or followed == .timeline or (followed == .timing and keyframed.keyframes != item.keyframes)) {
        core.scene.animations.measures = true;
        inherit.markLayout(core, row);
    } else if (followed == .timing) try markShown(core, row, item.keyframes);
}

/// Marks the view at row `row` for what an animation through `keyframes`
/// that starts or takes other values shows, which a restyle with no
/// body has not, and which no step shows while the animation is paused.
fn markShown(core: *Core, row: u32, keyframes: *const style.Keyframes) Allocator.Error!void {
    var properties = keyframes.properties().iterator();
    while (properties.next()) |property| {
        if (property.isLayout()) return inherit.markLayout(core, row);
    }
    try inherit.mark(core, row, .paint);
}

/// Makes what element `key` shows of `property`, a filter list, a clip path,
/// lengths with a function or a list of shadows, while it moves, unless it
/// has it.
fn ensureStored(table: *Table, gpa: Allocator, key: Tape.Key, property: Property) Allocator.Error!void {
    const found = try table.stored.getOrPut(gpa, .{ .element = key, .property = property });
    if (found.found_existing) return;
    errdefer table.stored.swapRemoveAt(found.index);
    const stored = try gpa.create(Stored);
    errdefer gpa.destroy(stored);
    stored.* = .{
        .images = if (property == .border_shape or property == .object_position) try gpa.create(style.Images) else null,
        .corners = if (property == .radius) try gpa.create(Stored.Corners) else null,
    };
    if (stored.images) |images| images.* = .{};
    if (stored.corners) |corners| corners.* = .{};
    found.value_ptr.* = stored;
    table.may_prune = true;
}

/// Lets go of what each element showed of a property of `ensureStored` that
/// no motion moves any more, once the take-in found every motion.
noinline fn pruneStored(table: *Table, gpa: Allocator) void {
    table.may_prune = false;
    var at = table.stored.count();
    while (at != 0) {
        at -= 1;
        const key = table.stored.keys()[at];
        if (isAnimated(table, key.element, key.property)) continue;
        // What is stored of one property holds what others move too.
        switch (key.property) {
            .row_gap => if (isAnimated(table, key.element, .column_gap)) continue,
            .background_position_x => if (isAnimated(table, key.element, .background_position_y) or isAnimated(table, key.element, .background_size)) continue,
            else => {},
        }
        const stored = table.stored.values()[at];
        stored.deinit(gpa);
        gpa.destroy(stored);
        table.stored.swapRemoveAt(at);
    }
}

/// The properties whose percentages add pixels that `style.Lengths` holds
/// beside the rare layout record, which a motion between a length and a
/// percentage writes, as `calc()` holds both parts.
const mixed_properties: Property.Set = .initMany(&.{ .margin, .inset, .min_width, .max_width, .min_height, .max_height, .flex_basis });

/// Gives element `node` the records through which a motion of its
/// `pointer-events` reaches a hit test: the one that holds the value, and a
/// target, which an element that turns to `auto` inside one of `none` needs.
fn ensurePointerEvents(tape: *Tape, gpa: Allocator, node: u32) Allocator.Error!void {
    try tape.declarePointerEvents(gpa, node, tape.pointerEventsOf(node));
    const targets = &tape.targets;
    const at = std.sort.lowerBound(Tape.Target, targets.items, node, orderTarget);
    if (at == targets.items.len or targets.items[at].node != node) {
        try targets.insert(gpa, at, .{ .node = node, .flags = .{}, .hover = .{}, .active = .{}, .focus = .{}, .key_context = .none });
    }
    targets.items[at].flags.restores = true;
}

fn orderTarget(node: u32, target: Tape.Target) std.math.Order {
    return std.math.order(node, target.node);
}

/// The gaps, which a flexbox, a grid and columns each hold in a place of its
/// own.
const gap_properties: Property.Set = .initMany(&.{ .row_gap, .column_gap });

/// The gaps and the padding, which hold a share beside their pixels.
const share_properties: Property.Set = gap_properties.unionWith(.initOne(.padding));

/// The properties of background layers, whose values hold one for each of eight
/// layers, or a width and a height for each of four, over again where the element
/// has fewer.
const layer_properties: Property.Set = .initMany(&.{ .background_position_x, .background_position_y, .background_size });

/// The properties that move nothing of an element with no background layer or no
/// picture.
const picture_properties: Property.Set = layer_properties.unionWith(.initOne(.object_position));

/// The properties that a calculation may stand in for.
const size_properties: Property.Set = .initMany(&.{ .width, .height, .min_width, .max_width, .min_height, .max_height });

/// The properties whose lengths a math function may give, and the color of a
/// border, which a list holds where its sides are in more than one.
const length_properties: Property.Set = size_properties.unionWith(.initMany(&.{ .border_color, .margin, .inset, .padding, .row_gap, .column_gap, .radius, .translate, .offset_distance, .transform_origin, .perspective_origin, .flex_basis })).unionWith(picture_properties);

/// Has `shown`, lengths of `property` that element `key` declares or showed,
/// point at the copy that its `Stored` keeps. Out of line, as few lengths have a
/// function.
noinline fn keepLengths(table: *Table, gpa: Allocator, key: Tape.Key, property: Property, shown: *Shown) Allocator.Error!void {
    var used: [4]?*const length_lists.List = @splat(null);
    if (table.entries.getPtr(.{ .element = key, .property = property })) |entry| {
        const moving = entry.value.property;
        used[0] = heldLengths(moving.target);
        if (moving.flips) |from| used[1] = heldLengths(from);
        if (moving.stored) |stored| used[2..4].* = stored.ends.lengths;
    } else for (table.before.items) |before| {
        if (before.element == key and before.property == property and before.value == .shown) used[0] = heldLengths(before.value.shown);
    }
    try ensureStored(table, gpa, key, property);
    const lists = try table.stored.get(.{ .element = key, .property = property }).?.lengthLists(gpa);
    shown.* = .ofLengths(try lists.keep(gpa, shown.held.lengths, &used));
}

/// `keepLengths` for what a motion toward `after` starts from.
noinline fn keepLengthsBeside(table: *Table, gpa: Allocator, key: Tape.Key, property: Property, shown: *Shown, after: Shown) Allocator.Error!void {
    try ensureStored(table, gpa, key, property);
    const lists = try table.stored.get(.{ .element = key, .property = property }).?.lengthLists(gpa);
    shown.* = .ofLengths(try lists.keep(gpa, shown.held.lengths, &.{heldLengths(after)}));
}

/// Has `shown`, the filters that element `key` declares, point at the copy that
/// `stored`, its `Stored`, keeps where no numbers hold them, with room for what an
/// animation of them shows. Out of line, as few motions need either.
noinline fn keepFilters(table: *Table, gpa: Allocator, key: Tape.Key, property: Property, stored: *Stored, shown: *Shown) Allocator.Error!void {
    const lists = try filterListsOf(gpa, stored);
    if (shown.class != .filters) return;
    var used: [2]?*const []const style.Filter = @splat(null);
    if (table.entries.getPtr(.{ .element = key, .property = property })) |entry| {
        const moving = entry.value.property;
        used[0] = heldFilters(moving.target);
        if (moving.flips) |from| used[1] = heldFilters(from);
    } else for (table.before.items) |before| {
        if (before.element == key and before.property == property and before.value == .shown) used[0] = heldFilters(before.value.shown);
    }
    shown.held = .{ .filters = try lists.keep(gpa, shown.held.filters.*, &used) };
}

/// `keepFilters` for what a motion toward `after` starts from.
noinline fn keepFiltersBeside(table: *Table, gpa: Allocator, key: Tape.Key, property: Property, shown: *Shown, after: Shown) Allocator.Error!void {
    try ensureStored(table, gpa, key, property);
    const lists = try filterListsOf(gpa, table.stored.get(.{ .element = key, .property = property }).?);
    shown.held = .{ .filters = try lists.keep(gpa, shown.held.filters.*, &.{heldFilters(after)}) };
}

fn filterListsOf(gpa: Allocator, stored: *Stored) Allocator.Error!*Stored.FilterLists {
    if (stored.filter_lists) |lists| return lists;
    const lists = try gpa.create(Stored.FilterLists);
    lists.* = .{};
    stored.filter_lists = lists;
    return lists;
}

/// The filters that `shown` holds, or null where numbers hold them.
fn heldFilters(shown: Shown) ?*const []const style.Filter {
    return if (shown.class == .filters) shown.held.filters else null;
}

/// Has the `Stored` of the radii of element `node` of `tape`, where there is
/// one, keep what the element declares of them, which reads as `declared`, and
/// gives the element the decor that a motion writes them into.
noinline fn keepCorners(table: *Table, tape: *Tape, gpa: Allocator, key: Tape.Key, node: u32, declared: Shown) Allocator.Error!void {
    const stored = table.stored.get(.{ .element = key, .property = .radius }) orelse return;
    try ensureDecor(tape, gpa, node);
    try tape.markStepped(gpa);
    const images = declaredImages(table, tape, key, node);
    stored.keepOwn(tape, node, .radius, declared);
    stored.own = .{ .images = images };
}

/// Makes the `Stored` of the radii that `moving` takes to `after`, which the
/// element of `tape` declares, unless the element's paint holds them at both
/// ends.
noinline fn reserveCorners(table: *Table, tape: *Tape, gpa: Allocator, key: Tape.Key, moving: *const Moving, after: Shown) Allocator.Error!void {
    if (moving.target.class == .number and after.class == .number) return;
    try ensureStored(table, gpa, key, .radius);
    _ = try table.stored.get(.{ .element = key, .property = .radius }).?.lengthLists(gpa);
    try keepCorners(table, tape, gpa, key, moving.node, after);
}

/// Has the `Stored` of the border of element `node` of `tape`, where there is
/// one, keep what the element declares of its color, which reads as `declared`,
/// and gives the element the decor that a motion writes the sides into.
noinline fn keepSideColors(table: *Table, tape: *Tape, gpa: Allocator, key: Tape.Key, node: u32, declared: Shown) Allocator.Error!void {
    const stored = table.stored.get(.{ .element = key, .property = .border_color }) orelse return;
    try ensureDecor(tape, gpa, node);
    stored.keepOwn(tape, node, .border_color, declared);
}

fn heldLengths(shown: Shown) ?*const length_lists.List {
    return if (shown.class == .lengths) shown.held.lengths else null;
}

/// Makes the `Stored` of each property among `wanted` of which a keyframe of
/// `animated`, or element `key`, whose own values `fresh` holds, has a length
/// that a function gives, with room for what the animations show together.
noinline fn reserveLengths(table: *Table, tape: *const Tape, gpa: Allocator, key: Tape.Key, node: u32, wanted: Property.Set, animated: ?*const style.Animation, fresh: *const [property_count]Shown, sizes: style.InterpolateSize) Allocator.Error!void {
    var each = wanted.intersectWith(length_properties).iterator();
    while (each.next()) |property| {
        const own = fresh[@backingInt(property)];
        // Paint holds one length at each corner and no other radii.
        const is_radius = property == .radius;
        const moves_keywords = size_properties.contains(property) and (sizes == .allow_keywords or own.is_calc_size or haveCalcSize(animated, property));
        var is_held = own.class == .lengths or (is_radius and own.class != .number) or (moves_keywords and isKeyword(own, property));
        var parts = countParts(own, property);
        var at = animated;
        while (at) |item| : (at = item.next) {
            var most: usize = 0;
            for (item.keyframes.frames) |*frame| {
                if (!frame.sets(property)) continue;
                var list: length_lists.List = undefined;
                const shown = encodeKeyframe(frame, property, tape, node, &list);
                is_held = is_held or shown.class == .lengths or (is_radius and shown.class != .number) or (moves_keywords and isKeyword(shown, property));
                most = @max(most, countParts(shown, property));
            }
            const is_split = item.keyframes.split().contains(property);
            is_held = is_held or (is_split and (own.class == .discrete or property == .border_color));
            // A step is between two of them, or two for each side.
            parts += (if (is_split) @as(usize, 8) else 2) * most;
        }
        if (!is_held) continue;
        try ensureStored(table, gpa, key, property);
        const lists = try table.stored.get(.{ .element = key, .property = property }).?.lengthLists(gpa);
        try lists.ensureRoom(gpa, parts);
    }
}

/// Whether a keyframe of `animated` gives `property` a `calc-size()`.
fn haveCalcSize(animated: ?*const style.Animation, property: Property) bool {
    var at = animated;
    while (at) |item| : (at = item.next) {
        for (item.keyframes.frames) |*frame| {
            const lengths = frame.lengthsOf();
            if (if (property == .width) lengths.is_width_calc_size else property == .height and lengths.is_height_calc_size) return true;
        }
    }
    return false;
}

/// How many trees the lengths of `shown`, a value of `property`, hold together,
/// of which a keyword of a size is one.
fn countParts(shown: Shown, property: Property) usize {
    if (shown.class == .lengths) return shown.held.lengths.countParts();
    return @intFromBool(size_properties.contains(property) and isKeyword(shown, property));
}

const shadow_properties: Property.Set = .initMany(&.{ .shadow, .text_shadow });
const outline_properties: Property.Set = .initMany(&.{ .outline_color, .outline_width, .outline_offset, .outline_style });

/// The properties that some item of the list `transition` moves.
fn movedBy(transition: *const style.Transition) Property.Set {
    var moved = transition.properties;
    var at = transition.next;
    while (at) |item| : (at = item.next) moved.setUnion(item.properties);
    return moved;
}

/// Whether each of `moved`, the properties of a transition, keeps an entry at
/// rest. For a few that costs a restyle less than to look which of them stand at
/// their initial values. A transform's needs a plane too.
fn keepsEach(moved: Property.Set) bool {
    return moved.count() <= 3 and !moved.contains(.transform);
}

/// What `takeInResting` finds: the properties that have no entry.
const Resting = struct {
    /// Those that stood at their initial values before the change.
    was: Property.Set = .empty,
    /// Whether the element had no before-change style then, as its `display` was
    /// `none`.
    was_hidden: bool = false,
    /// Those that stand there now and start no motion.
    is: Property.Set = .empty,
};

/// Takes in which of `moved`, the properties that the transition of the element
/// of `motions` moves, stood at their initial values and still do. Under
/// `transition: all` those are most of what can move, and one `Unmoved` stands for
/// all of them in the place of an entry, a decor and records for each.
fn takeInResting(core: *Core, row: u32, motions: Motions, moved: Property.Set, is_hidden: bool) Allocator.Error!Resting {
    const table = &core.scene.animations;
    const tape = &core.views.items(.tape)[row];
    const node = motions.node;
    const key = tape.nodes.items(.key)[node];
    const known = table.unmovedOf(key);
    const keeps_each = keepsEach(moved);
    if (keeps_each and known == null) return .{};
    // A look moves its color with no memory of its own, and an animation
    // composes with an entry.
    var asked = if (keeps_each) Property.Set.empty else moved.differenceWith(lookedAt(tape, node));
    var item_at = motions.animation;
    while (item_at) |item| : (item_at = item.next) asked = asked.differenceWith(item.keyframes.properties());
    if (asked.intersectWith(picture_properties).count() != 0) asked = asked.differenceWith(missingOf(tape, node, asked));
    if (motions.functions) |list| if (list.functions.len != 0) asked.remove(.transform);
    var found: Resting = .{ .is = initialAmong(core, row, tape, node, asked, .declared) };
    if (known) |entry| {
        found.was = entry.value.unmoved.properties;
        found.was_hidden = entry.value.unmoved.is_hidden;
    } else if (found.is.count() == 0) return found;
    const has_starting = motions.starting != null and !is_hidden;
    if (found.was_hidden and has_starting) found.is = found.is.differenceWith(startedBy(motions.starting.?, found.was));
    var unknown = found.is.differenceWith(found.was);
    var each = unknown.intersectWith(table.properties.unionWith(.initOne(.transform))).iterator();
    while (each.next()) |property| {
        const at = table.entries.getIndex(.{ .element = key, .property = property }) orelse continue;
        unknown.remove(property);
        if (!endsAtInitial(core, row, node, at) or (has_starting and startedBy(motions.starting.?, .initOne(property)).count() != 0)) {
            found.is.remove(property);
            continue;
        }
        table.removeAt(at);
        if (handed_down.contains(property)) unmove(tape, node, property);
    }
    if (unknown.count() != 0 and !is_hidden) found.is = found.is.differenceWith(changedAmong(core, row, key, unknown, motions.starting));
    if (found.is.count() == 0) {
        _ = table.remove(.ofUnmoved(key));
        return found;
    }
    const views = core.views.slice();
    const put = try table.put(core.gpa, .ofUnmoved(key), views.items(.segment)[row]);
    table.found += @intFromBool(!put.found_existing or put.value_ptr.seen != table.pass);
    put.value_ptr.* = .{ .segment = views.items(.segment)[row], .seen = table.pass, .value = put.value_ptr.value };
    put.value_ptr.value.unmoved.* = .{
        .place = .{ .view = row, .node = node, .renders = views.items(.renders)[row] },
        .properties = found.is,
        .is_hidden = is_hidden,
    };
    return found;
}

/// Whether the entry at `at`, a transition whose element, `node` of the view at
/// row `row`, declares the initial value now, came to rest there, so that nothing
/// needs it any more.
fn endsAtInitial(core: *const Core, row: u32, node: u32, at: usize) bool {
    const table = &core.scene.animations;
    const key = table.entries.keys()[at];
    // A view that listens has yet to hear of its end.
    if (table.hearing) |hearing| if (hearing.heard.contains(key)) return false;
    return switch (table.entries.values()[at].value) {
        .transform => |transform| transform.running == null and transform.sized == null and isSame(transform.target, transform.functions, .identity, null),
        .property => |moving| at_rest: {
            var initial = initial_values.get(key.property);
            if (fitted_properties.contains(key.property)) fitStart(core, row, node, key.property, &initial);
            break :at_rest moving.running == null and moving.target.eql(initial);
        },
        .keyframes, .unmoved => unreachable,
    };
}

/// Which of `unknown`, properties of element `key` that have no entry and that no
/// `Unmoved` names, may start elsewhere than at their initial values.
fn changedAmong(core: *const Core, row: u32, key: Tape.Key, unknown: Property.Set, starting: ?*const Starting) Property.Set {
    var changed: Property.Set = .empty;
    // Those with no before-change style.
    var absent = unknown;
    for (core.scene.animations.before.items) |*before| {
        if (before.element != key or before.value == .none) continue;
        absent.remove(before.property);
        changed.insert(before.property);
    }
    if (core.keptTape(row)) |old| if (nodeOf(old, key)) |node| if (!isHidden(old, node)) {
        changed.setUnion(absent.differenceWith(initialAmong(core, row, old, node, absent, .kept)));
        absent = .empty;
    };
    if (starting) |found| changed.setUnion(startedBy(found, absent));
    return changed.intersectWith(unknown);
}

/// Those of `properties` that `starting` gives a value.
fn startedBy(starting: *const Starting, properties: Property.Set) Property.Set {
    var set: Property.Set = .empty;
    var each = properties.iterator();
    while (each.next()) |property| {
        if (if (property == .transform) starting.transform != null else starting.values.sets(property)) set.insert(property);
    }
    return set;
}

/// The properties that a look of element `node` of `tape` gives a color.
fn lookedAt(tape: *const Tape, node: u32) Property.Set {
    var set: Property.Set = .empty;
    const target = &tape.targets.items[tape.targetOf(node) orelse return set];
    for ([_]*const Tape.Target.Look{ &target.hover, &target.active, &target.focus }) |look| {
        if (look.set.background) set.insert(.background);
        if (look.set.border_color) set.insert(.border_color);
        if (look.set.color) set.insert(.color);
        if (look.set.shadow_color) set.insert(.shadow);
    }
    return set;
}

/// The value of each property of an element that neither its body nor a sheet
/// gives it, as `read` has it. What an element has only beside something else,
/// such as the color of an outline, has the value of an element without it.
const initial_values: std.EnumArray(Property, Shown) = values: {
    @setEvalBranchQuota(100_000);
    var list: length_lists.List = undefined;
    const no_sides: style.CalculatedSides = .{};
    const auto = sizingShown(.{ .fit = .{} });
    const no_limit = lengthShown(.auto, 0);
    const center = pivotShown(.{}, &list);
    break :values .init(.{
        .transform = undefined,
        .background = colorShown(.transparent),
        .border_color = colorShown(.transparent),
        .radius = numbers(4, .{ 0, 0, 0, 0 }),
        .shadow = shadowShown(null),
        .opacity = numbers(1, .{1}),
        .width = auto,
        .height = auto,
        .padding = numbers(8, @splat(0)),
        .row_gap = numbers(2, .{ 0, 0 }),
        .column_gap = numbers(2, .{ 0, 0 }),
        .border_widths = edgesShown(.{}),
        .color = .{ .class = .discrete },
        .translate = translateShown(null, &list),
        .rotate = rotateShown(null),
        .scale = scaleShown(null),
        .margin = sidesShown(style.Margin{}, .{}, &no_sides, &list),
        .inset = sidesShown(style.Inset{}, .{}, &no_sides, &list),
        .min_width = no_limit,
        .max_width = no_limit,
        .min_height = no_limit,
        .max_height = no_limit,
        .filter = filterShown(&.{}),
        .backdrop_filter = filterShown(&.{}),
        .clip_path = clipShown(null),
        .border_shape = borderShown(null),
        .offset_distance = numbers(2, .{ 0, 0 }),
        .offset_rotate = rotationShown(.{}),
        .text_decoration_color = .{ .class = .discrete },
        .text_shadow = shadowShown(null),
        .visibility = visibilityShown(.visible),
        .outline_color = outlineShown(null, .outline_color),
        .outline_width = outlineShown(null, .outline_width),
        .outline_offset = outlineShown(null, .outline_offset),
        .outline_style = outlineShown(null, .outline_style),
        .pointer_events = pointerEventsShown(.auto),
        .transform_origin = center,
        .perspective_origin = center,
        .background_position_x = numbers(8, @splat(0)),
        .background_position_y = numbers(8, @splat(0)),
        .background_size = sizesShown(&.{.auto}, &list),
        .object_position = numbers(4, .{ 0, 0.5, 0, 0.5 }),
        .flex_basis = flexBasisShown(.auto, 0, null, &list),
    });
};

/// The properties that an element without a decor has at their initial values.
const decor_properties: Property.Set = outline_properties.unionWith(.initMany(&.{ .shadow, .opacity, .filter, .backdrop_filter, .clip_path, .border_shape, .text_decoration_color }));
/// Those of an element without a rare layout record.
const rare_layout_properties: Property.Set = set: {
    var set: Property.Set = .empty;
    for (std.enums.values(Property)) |property| if (property.isRareLayout()) set.insert(property);
    break :set set;
};

/// Which of `asked` element `node` of `tape` has at their initial values: those
/// that it declares, or with `shown` those that it shows. With `kept`, `tape` is
/// the one that the window kept of the view at row `row`, and otherwise its own.
fn initialAmong(core: *const Core, row: u32, tape: *const Tape, node: u32, asked: Property.Set, how: enum { declared, shown, kept }) Property.Set {
    var found: Property.Set = .empty;
    if (tape.decorOf(node) == null) found.setUnion(decor_properties);
    if (rareLayoutOf(tape, node) == null) found.setUnion(rare_layout_properties);
    if (tape.transformOf(node) == null) found.setUnion(comptime Property.planes.unionWith(origin_properties));
    found = found.intersectWith(asked);
    // A kept tape leaves its texts and their shadows to the view's.
    const own = &core.views.items(.tape)[row];
    var each = asked.differenceWith(found).iterator();
    while (each.next()) |property| {
        var list: length_lists.List = undefined;
        const is_initial = switch (property) {
            .transform => is_none: {
                const record = &tape.declaredTransforms()[tape.transformOf(node).?];
                break :is_none record.sized == null and record.functions == null and (record.matrix == null or std.meta.eql(record.matrix.?, Mat4.identity));
            },
            .row_gap, .column_gap => normal: {
                const gap = gapOf(tape, node, property);
                break :normal gap.calculation == null and style.columns.isNormal(gap.distance);
            },
            // What draws in it is known of the view's own tape alone.
            .color => !hasSlot(tape, node) and textColorAmong(tape, node, if (how == .kept) own.last_texts.items else tape.texts.items).class == .discrete and (how == .kept or !text_color.reachesPast(core, row, node)),
            .text_shadow => own.text_shadows == null or (how == .declared and computed(core, row, node, .text_shadow).eql(initial_values.get(.text_shadow))),
            .visibility, .pointer_events => (if (how == .declared) computed(core, row, node, property) else readIn(core, row, tape, node, property, &list)).eql(initial_values.get(property)),
            else => read(tape, node, property, &list).eql(initial_values.get(property)),
        };
        if (is_initial) found.insert(property);
    }
    return found;
}

/// The lists of shadows that element `key` shows of `property`, or null
/// where it shows no more than one shadow.
fn listsOf(table: *const Table, key: Tape.Key, property: Property) ?*shadows.Lists {
    if (table.stored.count() == 0) return null;
    const stored = table.stored.get(.{ .element = key, .property = property }) orelse return null;
    return &stored.shadows;
}

/// The same, with room for what a transition starts from.
fn listsWith(table: *const Table, gpa: Allocator, key: Tape.Key, property: Property, start: ?Shown) Allocator.Error!?*shadows.Lists {
    const lists = listsOf(table, key, property) orelse return null;
    try lists.reserve(gpa, if (start) |from| @max(from.items().slice().len, 1) else 1);
    return lists;
}

/// Has `fresh` hold in Oklab each color of element `key` that `transition` or
/// `animated` says mixes there, and makes the lists of the shadows that do, which
/// `keepShadows` fills. Out of line, as few sheets write such a color.
noinline fn markOklab(table: *Table, gpa: Allocator, key: Tape.Key, transition: ?*const style.Transition, animated: ?*const style.Animation, wanted: Property.Set, fresh: *[property_count]Shown) Allocator.Error!void {
    var own: Property.Set = if (transition) |list| list.oklab else .empty;
    var moved: Property.Set = .empty;
    var at = animated;
    while (at) |item| : (at = item.next) {
        own.setUnion(item.oklab);
        moved.setUnion(item.keyframes.oklab());
    }
    var each = own.unionWith(moved).intersectWith(wanted).iterator();
    while (each.next()) |property| {
        const shown = &fresh[@backingInt(property)];
        if (shadow_properties.contains(property)) {
            try ensureStored(table, gpa, key, property);
            table.stored.get(.{ .element = key, .property = property }).?.is_oklab = own.contains(property);
        } else if (own.contains(property) and shown.class == .number) shown.* = shown.inOklab(.oklab);
    }
}

/// Makes the lists of each property of `shadow_properties` among `wanted`
/// that element `key`, at `node` of `tape`, or an animation of `animated`
/// shows more than one shadow of, and has `fresh` point at what the element
/// declares. Out of line, as few elements have more than one.
noinline fn keepShadows(table: *Table, tape: *Tape, gpa: Allocator, key: Tape.Key, node: u32, wanted: Property.Set, animated: ?*const style.Animation, fresh: *[property_count]Shown) Allocator.Error!void {
    var each = wanted.intersectWith(shadow_properties).iterator();
    while (each.next()) |property| {
        const own = shadowCount(tape, node, property);
        // What every animation adds to the element's own is the most a step
        // shows, and one that adds shows more than any of its keyframes.
        var most = own;
        var longest = own;
        var adds = false;
        var at = animated;
        while (at) |item| : (at = item.next) {
            var len: usize = 0;
            for (item.keyframes.frames) |*frame| {
                const own_len = frameShadows(frame, property);
                len = @max(len, own_len);
                adds = adds or (own_len != 0 and (frame.composition orelse item.composition) == .add);
            }
            most += len;
            longest = @max(longest, len);
        }
        if ((if (adds) most else longest) <= 1 and listsOf(table, key, property) == null) continue;
        try ensureStored(table, gpa, key, property);
        const lists = listsOf(table, key, property).?;
        // The columns may point into what `reserve` moves, so they are read
        // first.
        const declared = lists.slots.getPtr(.declared);
        try declared.resize(gpa, own);
        readShadows(tape, node, property, declared.items);
        for (declared.items) |*item| item.is_oklab = table.stored.get(.{ .element = key, .property = property }).?.is_oklab;
        try lists.reserve(gpa, most);
        fresh[@backingInt(property)] = shadowsShown(declared);
        _ = write(table, tape, node, property, fresh[@backingInt(property)]);
    }
}

/// How many shadows element `node` of `tape` declares for `property`, or
/// inherits of a text's.
fn shadowCount(tape: *const Tape, node: u32, property: Property) usize {
    if (property == .text_shadow) return if (tape.text_shadows) |declared| declared.computed(tape, node).len else 0;
    const decor = &tape.decors.items[tape.decorOf(node) orelse return 0];
    return @as(usize, @intFromBool(decor.shadow != null)) + decor.effect.more_shadows_len;
}

/// Writes those shadows into `out`, which holds as many.
fn readShadows(tape: *const Tape, node: u32, property: Property, out: []shadows.Item) void {
    if (out.len == 0) return;
    if (property == .text_shadow) {
        const current = currentOf(tape, node);
        for (out, tape.text_shadows.?.computed(tape, node)) |*item, shadow| item.* = .ofText(shadow, current);
        return;
    }
    const decor = &tape.decors.items[tape.decorOf(node).?];
    out[0] = .of(decor.shadow.?);
    for (out[1..], decor.effect.moreShadows()) |*item, shadow| item.* = .of(shadow);
}

/// How many shadows `frame` sets for `property`.
fn frameShadows(frame: *const style.Keyframe, property: Property) usize {
    if (property == .text_shadow) return if (frame.text_shadow) |list| list.len else 0;
    return if (frame.shadow) |list| list.len else 0;
}

/// Appends those shadows to `out`, one of a text in `currentcolor` with the
/// color that `currentOf` gives.
fn appendFrame(out: *shadows.List, frame: *const style.Keyframe, property: Property, tape: *const Tape, node: u32) void {
    const first = out.items.len;
    defer if (frame.oklab.contains(property)) for (out.items[first..]) |*item| {
        item.is_oklab = true;
    };
    if (property == .shadow) {
        for (frame.shadow.?) |shadow| out.appendAssumeCapacity(.of(shadow));
        return;
    }
    const current = currentOf(tape, node);
    for (frame.text_shadow.?) |shadow| out.appendAssumeCapacity(.ofText(shadow, current));
}

/// The shadows of element `node` that `tape` shows, kept as the lists of
/// element `key` keep what a transition starts from.
fn keepShown(table: *Table, tape: *const Tape, gpa: Allocator, key: Tape.Key, node: u32) Allocator.Error!Shown {
    const count_shown = shadowCount(tape, node, .shadow);
    if (count_shown <= 1) {
        var none: length_lists.List = undefined;
        return read(tape, node, .shadow, &none);
    }
    const list = try beforeList(table, gpa, key, .shadow, count_shown);
    readShadows(tape, node, .shadow, list.addManyAsSliceAssumeCapacity(count_shown));
    return shadowsShown(list);
}

/// `keepShown` for the shadows that `entry` gives the texts inside, whose
/// color is `current`.
fn keepTexts(table: *Table, gpa: Allocator, key: Tape.Key, entry: *const text_shadow.Declared.Entry, current: Color) Allocator.Error!Shown {
    const shown = entry.list();
    if (shown.len <= 1) return textShadowOf(shown, current);
    const list = try beforeList(table, gpa, key, .text_shadow, shown.len);
    for (shown) |shadow| list.appendAssumeCapacity(.ofText(shadow, current));
    return shadowsShown(list);
}

/// The empty list of what element `key` showed of `property` before a
/// change, with room for `len`.
fn beforeList(table: *Table, gpa: Allocator, key: Tape.Key, property: Property, len: usize) Allocator.Error!*shadows.List {
    try ensureStored(table, gpa, key, property);
    const list = listsOf(table, key, property).?.slots.getPtr(.before);
    list.clearRetainingCapacity();
    try list.ensureTotalCapacity(gpa, len);
    return list;
}

/// `startOf` for the shadows of a box or of a text.
fn startOfShadows(core: *Core, row: u32, key: Tape.Key, node: u32, property: Property, starting: ?*const Starting, is_hidden: bool) Allocator.Error!?Shown {
    if (is_hidden) return null;
    const table = &core.scene.animations;
    const tape = &core.views.items(.tape)[row];
    const start = start: {
        var none: length_lists.List = undefined;
        if (beforeOf(core, row, key, property, &none)) |before| switch (before) {
            .shown => |shown| {
                if (shown.isShadow()) break :start shown;
                const old = core.keptTape(row).?;
                const old_node = nodeOf(old, key).?;
                if (property == .shadow) break :start try keepShown(table, old, core.gpa, key, old_node);
                // The kept tape leaves its texts and their shadows to the
                // view's.
                const entry = if (tape.text_shadows) |found| found.before(old, old_node) else return shadowShown(null);
                break :start try keepTexts(table, core.gpa, key, entry, colorOf(textColorAmong(old, old_node, tape.last_texts.items).vector, 0));
            },
            .transform => return null,
            .none => {},
        };
        break :start try startingShadows(table, tape, core.gpa, key, node, property, starting) orelse return null;
    };
    return start;
}

/// `startingOf` for the shadows of a box or of a text.
fn startingShadows(table: *Table, tape: *const Tape, gpa: Allocator, key: Tape.Key, node: u32, property: Property, starting: ?*const Starting) Allocator.Error!?Shown {
    const found = starting orelse return null;
    if (!found.values.sets(property)) return null;
    const len = frameShadows(&found.values, property);
    if (len <= 1) {
        var none: length_lists.List = undefined;
        return encodeKeyframe(&found.values, property, tape, node, &none);
    }
    const list = try beforeList(table, gpa, key, property, len);
    appendFrame(list, &found.values, property, tape, node);
    return shadowsShown(list);
}

/// Whether a keyframe of `animated` or `starting` gives a width or a height
/// a size of content, which layout sizes only for an element with a rare
/// layout record, as `style.Box.hasRareLayout` gives one to an element that
/// declares such a size.
fn showsContentSize(animated: ?*const style.Animation, starting: ?*const Starting) bool {
    var at = animated;
    while (at) |item| : (at = item.next) {
        for (item.keyframes.frames) |*frame| {
            if (isContentSize(frame.width) or isContentSize(frame.height)) return true;
        }
    }
    const found = starting orelse return false;
    return isContentSize(found.values.width) or isContentSize(found.values.height);
}

/// Whether a width or a height that the keyframes of `animated` move over the
/// element's own, which `fresh` holds of each property they set, needs lengths
/// of the element's own on its way, as `Moving.isMixed` asks of a transition.
/// `sizes` is the element's.
fn mixesSizes(animated: ?*const style.Animation, fresh: *const [property_count]Shown, sizes: style.InterpolateSize) bool {
    if (animated == null) return false;
    inline for (.{ Property.width, Property.height }) |property| {
        var has_pixels = false;
        var has_share = false;
        const own = fresh[@backingInt(property)];
        const moves_keywords = sizes == .allow_keywords or own.is_calc_size or haveCalcSize(animated, property);
        var at = animated;
        while (at) |item| : (at = item.next) {
            for (item.keyframes.frames) |*frame| {
                if (!frame.sets(property)) continue;
                var list: length_lists.List = undefined;
                inline for (.{ keyframeSize(frame, property, &list), own }) |shown| {
                    if (shown.class == .lengths or shown.eql(stretch) or (moves_keywords and isKeyword(shown, property))) return true;
                    if (shown.isLength() and shown.vector[0] != 0) has_pixels = true;
                    if (shown.class == .percent) has_share = true;
                }
            }
        }
        if (has_pixels and has_share) return true;
    }
    return false;
}

/// Whether a keyframe of `animated` gives a padding or a gap a share.
fn addsShares(animated: ?*const style.Animation) bool {
    var at = animated;
    while (at) |item| : (at = item.next) for (item.keyframes.frames) |*frame| {
        const lengths = frame.lengthsOf();
        if (!std.meta.eql(lengths.padding_share, .{})) return true;
        for ([_]??style.paint.AnyDistance{ frame.row_gap, frame.column_gap }) |given| if (given) |gap| {
            if (gap != null and gap.?.distance.percent != 0) return true;
        };
    };
    return false;
}

fn isContentSize(sizing: ?style.Sizing) bool {
    const found = sizing orelse return false;
    return found.isIntrinsic();
}

/// Gives the 3D record of the element at `node` the transition and the
/// animation that a sheet gives it, where its body gave none, so that paint
/// makes it a plane its motion moves. The take-in after each restyle gives
/// them again.
fn giveMotion(tape: *Tape, gpa: Allocator, node: u32, transition: ?*const style.Transition, animated: ?*const style.Animation) Allocator.Error!void {
    if (tape.transformOf(node)) |found| {
        const record = &tape.declaredTransforms()[found];
        if (record.transition == null) record.transition = transition;
        if (record.animation == null) record.animation = animated;
        return;
    }
    const record: Tape.Transform = .{
        .node = node,
        .matrix = null,
        .origin = .{},
        .style = .flat,
        .perspective = null,
        .perspective_origin = .{},
        .backface = .visible,
        .transition = transition,
        .animation = animated,
    };
    try tape.insertTransform(gpa, record);
}

/// Takes back what `giveMotion` gave the 3D record of the element of
/// `declared`, so that a restyle finds what the element declares.
fn takeMotion(tape: *Tape, declared: *const Declared) void {
    const record = &tape.declaredTransforms()[tape.transformOf(declared.node) orelse return];
    if (record.transition == declared.transition) record.transition = null;
    if (record.animation == declared.animation) record.animation = null;
}

/// Notes the functions `functions` that the element with `key` declares its
/// transform `own` with, for the paint after the take-in, which starts its
/// transition. An element with no transition of its transform yet, one that
/// `is_hidden`, and one that was until now rest at `rest`, of the functions
/// `rest_functions`.
fn declareFunctions(core: *Core, row: u32, key: Tape.Key, own: Mat4, functions: ?*const style.TransformList, rest: Mat4, rest_functions: ?*const style.TransformList, is_hidden: bool) Allocator.Error!void {
    const table = &core.scene.animations;
    const segment = core.views.items(.segment)[row];
    const found = try table.put(core.gpa, .{ .element = key, .property = .transform }, segment);
    if (found.found_existing) {
        const transform = found.value_ptr.value.transform;
        transform.declared = functions;
        if (is_hidden or transform.is_hidden) {
            transform.running = null;
            transform.target = rest;
            transform.functions = rest_functions;
            // Its own share is no change of the size alone.
            transform.sized = null;
            transform.is_hidden = is_hidden;
            transform.waits_for_box = false;
            table.follow(found.index);
            if (isChanged(transform, own, functions)) try inherit.mark(core, row, .paint);
            return;
        }
        // Lists of one matrix, as `rotate(0deg)` and `rotate(360deg)`, are no
        // change to the restyle, which asks for no paint then.
        if (transform.functions) |was| if (functions) |next| {
            if (was != next and !was.eql(next.*)) try inherit.mark(core, row, .paint);
        };
        return;
    }
    // The paint after this take-in finds it and gives it its plane, and
    // `sweep` drops it from a paint that does not.
    const generation = if (segment < core.scene.segments.items.len) core.scene.segments.items[segment].generation else 0;
    found.value_ptr.* = .{ .segment = segment, .seen = generation, .value = found.value_ptr.value };
    found.value_ptr.value.transform.* = .{
        .plane = scene.Plane.none,
        .target = rest,
        .functions = rest_functions,
        .declared = functions,
        .is_hidden = is_hidden,
    };
    if (isChanged(found.value_ptr.value.transform, own, functions)) try inherit.mark(core, row, .paint);
}

/// Where the transition of `property` of element `key`, which has no entry,
/// starts: what it showed before the change, or what `starting` gives beside
/// `declared`, or null when it rests where it is. `list` takes the lengths of
/// `starting`.
fn startOf(core: *const Core, row: u32, key: Tape.Key, node: u32, property: Property, starting: ?*const Starting, declared: Shown, is_hidden: bool, list: *length_lists.List) ?Shown {
    if (is_hidden) return null;
    if (beforeOf(core, row, key, property, list)) |before| switch (before) {
        .shown => |shown| return shown,
        .transform => return null,
        .none => {},
    };
    return startingOf(starting, property, &core.views.items(.tape)[row], node, declared, list);
}

/// The value of `property` that `starting` gives, with each side it leaves out
/// as `declared`, the element's own, has it. Its lengths go into `list`. Null for
/// none.
fn startingOf(starting: ?*const Starting, property: Property, tape: *const Tape, node: u32, declared: Shown, list: *length_lists.List) ?Shown {
    const found = starting orelse return null;
    if (property == .transform or !found.values.sets(property)) return null;
    const shown = encodeKeyframe(&found.values, property, tape, node, list);
    if (found.values.oklab.contains(property) and shown.class == .number) return shown.inOklab(.oklab);
    return if (found.values.isSplit(property) and declared.class != .discrete) startingSides(&found.values, property, shown, declared, list) else shown;
}

/// `shown`, which `values` gives of `property`, with each side that they leave
/// out as `declared` has it, in `list`. Out of line, as few rules start one side.
noinline fn startingSides(values: *const style.Keyframe, property: Property, shown: Shown, declared: Shown, list: *length_lists.List) Shown {
    var sides = shown.lengthsAs(property);
    const own = declared.lengthsAs(property);
    const width = sideWidth(property);
    for (Property.Side.of(property).?, 0..) |side, i| {
        if (values.setsSide(side)) continue;
        const bit = @as(u4, 1) << @intCast(i);
        sides.autos = (sides.autos & ~bit) | (own.autos & bit);
        @memcpy(sides.items[i * width ..][0..width], own.items[i * width ..][0..width]);
    }
    list.* = sides;
    return shownIn(list, property);
}

/// What element `key` of the view at row `row` showed of `property` before
/// the change: what `keepBefore` kept, or what the tape held that the window
/// kept while the view's body ran. Null when nothing kept it.
/// `list` is as `read` has it.
fn beforeOf(core: *const Core, row: u32, key: Tape.Key, property: Property, list: *length_lists.List) ?Before.Showed {
    for (core.scene.animations.before.items) |before| {
        if (before.element == key and before.property == property) return before.value;
    }
    if (spareBefore(core, row, key, property, list)) |value| return value;
    if (core.views.items(.renders)[row] == 1) return .none;
    return null;
}

/// What element `key` showed of `property` in the tape that the window kept
/// while the view's body ran: none when the element was not there or not
/// displayed, and null with no kept tape. A text color is read from the view's
/// tape, which holds the texts.
fn spareBefore(core: *const Core, row: u32, key: Tape.Key, property: Property, list: *length_lists.List) ?Before.Showed {
    const old = core.keptTape(row) orelse return null;
    const node = nodeOf(old, key) orelse return .none;
    if (isHidden(old, node)) return .none;
    return switch (property) {
        .transform => .{ .transform = restingTransform(old, node) },
        .color => .{ .shown = textColorAmong(old, node, core.views.items(.tape)[row].last_texts.items) },
        // `startOfShadows` reads those of a text.
        .text_shadow => .{ .shown = .{ .class = .discrete } },
        else => {
            const shown = readIn(core, row, old, node, property, list);
            // What holds its functions may have gone.
            return .{ .shown = if (shown.class == .lengths and list.countParts() != 0) calculated else shown };
        },
    };
}

/// `read` for element `node` of `tape`, the tape of the view at row `row` or
/// one kept of it, whose first element inherits from the view's slot.
fn readIn(core: *const Core, row: u32, tape: *const Tape, node: u32, property: Property, list: *length_lists.List) Shown {
    return switch (property) {
        .visibility => visibilityShown(visibility.visibilityUnder(tape, node, visibility.inheritedBy(core, row))),
        .pointer_events => pointerEventsShown(if (hit.isPassedOver(tape, node, hit.inheritedBy(core, row))) .none else .auto),
        .color => colored: {
            const shown = textColorShown(tape, node);
            if (shown.class != .discrete or !(hasSlot(tape, node) or text_color.reachesPast(core, row, node))) break :colored shown;
            break :colored colorShown(text_color.around(core, row, node) orelse text_color.declaredIn(core, row, node));
        },
        else => read(tape, node, property, list),
    };
}

/// The element of `tape` with `key`, or null when it has none.
pub fn nodeOf(tape: *const Tape, key: Tape.Key) ?u32 {
    return if (std.mem.findScalar(Tape.Key, tape.nodes.items(.key), key)) |node| @intCast(node) else null;
}

/// Whether element `node` of `tape`, or one around it, there or in the views
/// around it, declares `display: none`, and so makes no box. A tape's rare layout
/// records need not follow its elements, so this walks them.
pub fn isHidden(tape: *const Tape, node: u32) bool {
    if (!tape.mayHide()) return false;
    if (tape.lasting.is_boxless) return true;
    const ends = tape.nodes.items(.end);
    return for (tape.rare_layouts.items) |*flexbox| {
        if (flexbox.display == .none and flexbox.node <= node and node < ends[flexbox.node]) break true;
    } else false;
}

/// Whether element `node` of `tape`, or one around it, is among `hidden`,
/// the elements of the tape whose `display` is `none`.
fn isHiddenAmong(hidden: []const u32, tape: *const Tape, node: u32) bool {
    if (hidden.len == 0) return false;
    const parents = tape.nodes.items(.parent);
    var at = node;
    while (true) {
        if (std.mem.findScalar(u32, hidden, at) != null) return true;
        if (parents[at] == at) return false;
        at = parents[at];
    }
}

/// Keeps what element `node` of the view at row `row` shows of each
/// property that `list` moves and that has no entry, before a restyle with
/// no body writes its new style (css-transitions-1 §starting). Out of line,
/// so that the restyle of an element with no transition pays only the test.
/// `reach` says whether the restyle is of the whole view, which has put the
/// text shadows of its elements aside.
pub noinline fn keepBefore(core: *Core, row: u32, node: u32, list: *const style.Transition, reach: enum { whole, alone }) Allocator.Error!void {
    const table = &core.scene.animations;
    const tape = &core.views.items(.tape)[row];
    const key = tape.nodes.items(.key)[node];
    // The properties some item of the list moves, gathered once, so that a
    // list of custom properties alone walks none, and a property that no
    // item names costs nothing however many properties can move.
    var moved = movedBy(list);
    const keeps_each = keepsEach(moved);
    const known = table.unmovedOf(key);
    if (known) |entry| moved = moved.differenceWith(entry.value.unmoved.properties);
    if (moved.intersectWith(picture_properties).count() != 0) moved = moved.differenceWith(missingOf(tape, node, moved));
    var each = moved.iterator();
    while (each.next()) |property| {
        if (table.entries.contains(.{ .element = key, .property = property })) moved.remove(property);
    }
    if (moved.count() == 0) return;
    const hidden = isHidden(tape, node);
    if (!keeps_each and (known == null or known.?.value.unmoved.is_hidden == hidden)) {
        // One that shows nothing has no before-change style, whatever it
        // declares.
        const initial = if (hidden) moved else initialAmong(core, row, tape, node, moved, .shown);
        if (initial.count() != 0) {
            const views = core.views.slice();
            const found = try table.put(core.gpa, .ofUnmoved(key), views.items(.segment)[row]);
            if (!found.found_existing) {
                found.value_ptr.* = .{ .segment = views.items(.segment)[row], .seen = table.pass, .value = found.value_ptr.value };
                found.value_ptr.value.unmoved.* = .{
                    .place = .{ .view = row, .node = node, .renders = views.items(.renders)[row] },
                    .is_hidden = hidden,
                };
            }
            found.value_ptr.value.unmoved.properties.setUnion(initial);
            moved = moved.differenceWith(initial);
        }
    }
    each = moved.iterator();
    while (each.next()) |property| {
        const value: Before.Showed = if (hidden) .none else switch (property) {
            .transform => .{ .transform = restingTransform(tape, node) },
            .shadow => .{ .shown = try keepShown(table, tape, core.gpa, key, node) },
            .text_shadow => .{ .shown = if (tape.text_shadows) |declared| try keepTexts(table, core.gpa, key, switch (reach) {
                .whole => declared.before(tape, node),
                .alone => declared.around(tape, node),
            }, currentOf(tape, node)) else shadowShown(null) },
            .clip_path, .border_shape => shown: {
                var none: length_lists.List = undefined;
                const shown = read(tape, node, property, &none);
                if (shown.is_none or shown.class == .discrete) break :shown .{ .shown = shown };
                try ensureStored(table, core.gpa, key, property);
                break :shown .{ .shown = try keepClipOf(table, core.gpa, key, property, shown, &.{}) };
            },
            else => shown: {
                var held: length_lists.List = undefined;
                var shown = readIn(core, row, tape, node, property, &held);
                if (shown.class == .lengths) try keepLengths(table, core.gpa, key, property, &shown);
                if (shown.class == .filters) try keepFiltersBeside(table, core.gpa, key, property, &shown, .{});
                break :shown .{ .shown = shown };
            },
        };
        try table.before.append(core.gpa, .{ .element = key, .property = property, .value = value });
    }
}

/// The transform that element `node` of `tape` declares, or identity, with the
/// functions that a sheet gave it.
fn restingTransform(tape: *const Tape, node: u32) Before.Rest {
    const found = tape.transformOf(node) orelse return .{ .matrix = .identity, .functions = null };
    const record = &tape.declaredTransforms()[found];
    const matrix = declaredMatrix(tape, record);
    // The body may set the transform over the sheet's.
    const functions = if (record.functions) |list| (if (isListOf(list, matrix, shareSize(tape, record))) list else null) else null;
    return .{ .matrix = matrix, .functions = functions };
}

/// The matrix of the transform that element `node` of `tape` declares.
fn ownTransform(tape: *const Tape, node: u32) Mat4 {
    const found = tape.transformOf(node) orelse return .identity;
    return declaredMatrix(tape, &tape.declaredTransforms()[found]);
}

/// The matrix of the `transform` that `declared`, a 3D record of `tape`,
/// declares, or identity, with its shares of the element's reference box.
fn declaredMatrix(tape: *const Tape, declared: *const Tape.Transform) Mat4 {
    const own = declared.matrix orelse return .identity;
    const sized = declared.sized orelse return own;
    return sized.matrix(shareSize(tape, declared));
}

/// What an item of a transition allows past values that interpolate.
const Allows = struct {
    /// A size moves to and from a keyword, as `interpolate-size:
    /// allow-keywords` says.
    keywords: bool = false,
    /// A value that does not interpolate flips halfway, as
    /// `transition-behavior: allow-discrete` says.
    discrete: bool = false,
};

/// Sends `moving`, of `property` of element `key`, on toward `after` as
/// `sendOn` does, or as `sendHeld` does where no numbers hold a value of it.
/// `allows` is as `allowsBetween` has it.
inline fn send(table: *Table, tape: *Tape, gpa: Allocator, key: Tape.Key, property: Property, moving: *Moving, after: Shown, now: Io.Timestamp, allows: Allows) Allocator.Error!void {
    if (property == .radius) try reserveCorners(table, tape, gpa, key, moving, after);
    if (property == .border_color and moving.target.class == .lengths) try keepSideColors(table, tape, gpa, key, moving.node, moving.declared);
    if (property == .object_position and moving.target.class == .lengths) keepPlace(table, tape, key, moving.node, moving.declared);
    if (allows.keywords or holdsShape(property) or Shown.movesByLength(property, moving.target, after) or moving.stored != null) return sendHeld(table, gpa, key, property, moving, after, now, allows);
    sendOn(moving, after, now, allows);
}

/// Sends `moving` on toward `after` as `restart` does, and past it as
/// `allows` lets it: two values that do not interpolate flip halfway
/// (css-transitions-2 §transition-behavior).
fn sendOn(moving: *Moving, after: Shown, now: Io.Timestamp, allows: Allows) void {
    if (allows.discrete and (moving.target.autos != after.autos or !moving.target.isInterpolable(after))) {
        if (moving.target.mixesInOklab(after)) return restart(moving, after, now);
        const shown = moving.at(now);
        const is_there = shown.eql(after);
        moving.flips = if (moving.lists) |lists| shadowsShown(lists.keep(.from, shown.items().slice())) else shown;
        moving.settleAt(after);
        moving.running = if (is_there) null else css.Transition.init(numbers(1, .{0}).vector, numbers(1, .{1}).vector, now, moving.timing, moving.delay);
        return;
    }
    restart(moving, after, now);
}

/// Whether the size `property` moves between `a` and `b`, one of which is a
/// size of content or over one, where `is_allowed` says that keywords do or
/// `calc-size()` gives either (css-values-5 §interpolate-size).
fn movesOverContent(property: Property, a: Shown, b: Shown, is_allowed: bool) bool {
    if (!size_properties.contains(property) or !(is_allowed or a.isCalcSize() or b.isCalcSize())) return false;
    const one = a.basisOf(property) orelse return false;
    const other = b.basisOf(property) orelse return false;
    if (!(one.isKeyword() or other.isKeyword()) or !one.meets(other)) return false;
    return for ([_]Shown{ a, b }) |shown| {
        if (shown.class == .lengths and !shown.held.lengths.isMovable()) break false;
    } else true;
}

/// Whether `shown`, a value of the size `property`, is a keyword that a motion
/// is over.
fn isKeyword(shown: Shown, property: Property) bool {
    return shown.class == .discrete and shown.basisOf(property) != null;
}

fn isSize(property: Property) bool {
    return property == .width or property == .height;
}

/// Reads the timelines of what the layout of the frame under way placed, and
/// writes where the animations that follow them are. Returns whether that asks
/// the window to lay out again before it paints.
pub fn measure(core: *Core) Allocator.Error!bool {
    const table = &core.scene.animations;
    table.measures = false;
    table.timelines.measured = null;
    var lays_out = false;
    const keys = table.entries.keys();
    for (table.active.items) |at| {
        const entry = &table.entries.values()[at];
        if (entry.value != .keyframes or entry.value.keyframes.timeline == null) continue;
        table.measures = true;
        if (try timelines.place(core, keys[at], entry.value.keyframes)) lays_out = try showPlaced(core, keys[at].element, entry.value.keyframes) or lays_out;
    }
    if (table.timelines.placed.map.count() != 0) table.timelines.placed.sweep(core.gpa);
    return lays_out;
}

/// Writes what the element with `key` shows once a layout placed the timeline
/// of `keyframed`, one of its animations, and marks its view for it. Returns
/// whether the view lays out again.
fn showPlaced(core: *Core, key: Tape.Key, keyframed: *Keyframed) Allocator.Error!bool {
    const table = &core.scene.animations;
    _ = applyKeyframes(table, &core.views.items(.tape)[keyframed.view], key, keyframed, table.now);
    var properties = keyframed.sets.iterator();
    while (properties.next()) |property| {
        if (!property.isLayout()) continue;
        relayout(core, keyframed.view);
        return true;
    }
    try repaint(core, keyframed.view);
    return false;
}

/// Keeps in the `Stored` of element `key` the clip path or the border shape
/// that `fresh` shows, and has it point at the copy, with room for those that
/// the keyframes of `animated` give it.
noinline fn keepClips(core: *Core, row: u32, key: Tape.Key, property: Property, animated: ?*const style.Animation, fresh: *Shown) Allocator.Error!void {
    const table = &core.scene.animations;
    const gpa = core.gpa;
    const used: [4]?*const style.ClipPath = if (table.entries.getPtr(.{ .element = key, .property = property })) |entry| switch (entry.value) {
        .property => |moving| .{
            moving.target.outer(),
            if (moving.flips) |from| from.outer() else null,
            if (moving.stored) |stored| &stored.ends.clips[0].outer else null,
            if (moving.stored) |stored| &stored.ends.clips[1].outer else null,
        },
        else => @splat(null),
    } else for (table.before.items) |before| {
        if (before.element != key or before.property != property or before.value != .shown) continue;
        break .{ before.value.shown.outer(), null, null, null };
    } else @splat(null);
    fresh.* = try keepClipOf(table, gpa, key, property, fresh.*, &used);
    const stored = table.stored.get(.{ .element = key, .property = property }) orelse return;
    var parts = if (fresh.isShape() and !fresh.is_none) shapesOf(fresh.*).countParts() else 0;
    var at = animated;
    while (at) |item| : (at = item.next) {
        var most: usize = 0;
        for (item.keyframes.frames) |*frame| {
            const clip: BorderShape = if (property == .border_shape)
                ((frame.border_shape orelse continue) orelse continue).*
            else
                .{ .outer = (frame.clip_path orelse continue) orelse continue };
            try core.views.items(.tape)[row].markStepped(gpa);
            try stored.lists.ensureRoom(gpa, &clip);
            most = @max(most, clip.countParts());
        }
        // A step is between two of them.
        parts += 2 * most;
    }
    try stored.lists.ensureParts(gpa, parts);
}

/// `shown`, a value of `property`, which `holdsShape`, as the `Stored` of
/// element `key` keeps it.
fn keepClipOf(table: *Table, gpa: Allocator, key: Tape.Key, property: Property, shown: Shown, used: []const ?*const style.ClipPath) Allocator.Error!Shown {
    if (shown.is_none or shown.class == .discrete or shown.outer() == null) return shown;
    const clip = shapesOf(shown);
    const kept = try table.stored.get(.{ .element = key, .property = property }).?.keepClip(gpa, &clip, used);
    var result = shown;
    result.held = if (shown.class == .border) .{ .border = kept } else .{ .clip = &kept.outer };
    return result;
}

/// `sendOn` for a clip path, a border shape, lengths of which a function gives
/// some at an end, or a size that is of content at one. Two values that numbers hold move by them, and others
/// between copies: back toward the one it came from, or on from what it shows.
noinline fn sendHeld(table: *Table, gpa: Allocator, key: Tape.Key, property: Property, moving: *Moving, after: Shown, now: Io.Timestamp, allows: Allows) Allocator.Error!void {
    const running: ?css.Transition = if (moving.running) |found| (if (found.isDone(now)) null else found) else null;
    const is_between = running != null and moving.flips == null and moving.stored != null;
    if (allows.keywords) {
        try ensureStored(table, gpa, key, property);
        _ = try table.stored.get(.{ .element = key, .property = property }).?.lengthLists(gpa);
    } else if (!moving.target.isShape() and !after.isShape() and !Shown.movesByLength(property, moving.target, after) and !is_between) {
        moving.stored = null;
        return sendOn(moving, after, now, allows);
    }
    if (property != .radius and !allows.keywords and !moving.target.isInterpolable(after)) {
        if (is_between and moving.stored.?.ends == .lengths) {
            // A flip outlives the steps that what it shows would last for.
            const stored = moving.stored.?;
            const ends = stored.ends.lengths;
            moving.target = .ofLengths(try stored.lengths.?.keep(gpa, moving.at(now).held.lengths, &.{ ends[0], ends[1] }));
            moving.running = null;
        }
        sendOn(moving, after, now, allows);
        moving.stored = null;
        return;
    }
    const stored = table.stored.get(.{ .element = key, .property = property }).?;
    const shown = if (running != null and moving.flips == null) moving.at(now) else null;
    const was = moving.target;
    moving.target = after;
    if (holdsShape(property)) {
        const to = stored.copyOf(after);
        if (is_between) for (stored.ends.clips, 0..) |end, i| if (end.eql(to)) return moving.turn(running.?, i, now);
        const from = if (shown) |found| try stored.keepClip(gpa, &shapesOf(found), &.{after.outer()}) else stored.copyOf(was);
        stored.ends = .{ .clips = .{ from, to } };
    } else {
        const lists = stored.lengths.?;
        const ends: [2]?*const length_lists.List = if (is_between) stored.ends.lengths else .{ heldLengths(was), null };
        const to = try lists.keep(gpa, &after.lengthsAs(property), &ends);
        if (is_between) for (ends, 0..) |end, i| if (end.?.eql(to)) return moving.turn(running.?, i, now);
        const from = try lists.keep(gpa, &(shown orelse was).lengthsAs(property), &.{ to, ends[0], ends[1] });
        stored.ends = .{ .lengths = .{ from, to } };
    }
    moving.flips = null;
    moving.stored = stored;
    moving.running = css.Transition.init(numbers(1, .{0}).vector, numbers(1, .{1}).vector, now, moving.timing, moving.delay);
}

/// Sends `moving` on toward `after`, which the element now declares or
/// shows, at `now`, as css-transitions-1 §3 says: a value it cannot move to
/// it jumps to, a running transition reverses or starts again from where it
/// shows, and one at rest starts from where it rests.
fn restart(moving: *Moving, next: Shown, now: Io.Timestamp) void {
    // A flip under way does not reverse as a number does.
    if (moving.flips != null) {
        moving.flips = null;
        moving.running = null;
    }
    if (next.isShadow()) return restartShadows(moving, next, now);
    var after = next;
    defer moving.target = after;
    if (!moving.target.isInterpolable(after)) {
        if (!moving.target.mixesInOklab(after)) {
            moving.running = null;
            return;
        }
        after = moving.meetInOklab(after, now) orelse {
            after = moving.target;
            return;
        };
    }
    if (moving.target.filters != after.filters) {
        // A list that gains functions goes on from what it shows, since what
        // it was on its way from holds no numbers for them.
        const shown = if (moving.target.filters < after.filters) moving.at(now) else moving.target;
        if (moving.target.filters < after.filters) moving.running = null;
        moving.target, after = pairFilters(shown, after).?;
    }
    const running: ?css.Transition = if (moving.running) |found| (if (found.isDone(now)) null else found) else null;
    if (moving.target.autos == after.autos) {
        moving.running = if (running) |found|
            found.change(after.vector, now, moving.timing, moving.delay)
        else
            css.Transition.init(moving.target.vector, after.vector, now, moving.timing, moving.delay);
        return;
    }
    // A side that turns from `auto` starts at its new length, and one that
    // turns to `auto` keeps its numbers, which it no longer shows, so that
    // neither moves while the other sides do. A change back finds the
    // numbers it started from, and reverses.
    const from = if (running) |found| found.at(now) else moving.target.vector;
    const start = alignSides(from, moving.target.autos, after.vector, after.autos);
    const to = alignSides(after.vector, after.autos, from, moving.target.autos);
    if (running) |found| if (css.eql(found.reversing_from, to)) {
        moving.running = found.change(to, now, moving.timing, moving.delay);
        return;
    };
    moving.running = css.Transition.init(start, to, now, moving.timing, moving.delay);
}

/// `restart` for the shadows of a box or of a text.
fn restartShadows(moving: *Moving, next: Shown, now: Io.Timestamp) void {
    const running: ?css.Transition = if (moving.running) |found| (if (found.isDone(now)) null else found) else null;
    if (moving.lists) |lists| {
        const run = lists.change(if (running) |found| found.run else null, next.items().slice(), now, moving.timing, moving.delay);
        moving.running = if (run) |found| weighing(found) else null;
        moving.target = shadowsShown(lists.slots.getPtrConst(.target));
        return;
    }
    var after = next;
    defer moving.target = after;
    var from = if (running != null) moving.at(now) else moving.target;
    // `none` is inset as the shadow is that it goes to or comes from.
    if (after.is_none) after.class = if (from.class == .inset_shadow) .inset_shadow else .shadow;
    if (from.is_none) from.class = if (after.class == .inset_shadow) .inset_shadow else .shadow;
    if ((from.class == .inset_shadow) != (after.class == .inset_shadow)) {
        moving.running = null;
        return;
    }
    moving.is_colored = from.class != .current_shadow;
    moving.running = if (running) |found|
        found.change(after.vector, now, moving.timing, moving.delay)
    else
        css.Transition.init(moving.target.vector, after.vector, now, moving.timing, moving.delay);
}

/// `vector`, the sides of a margin or an inset whose `auto` sides are
/// `autos`, with the numbers of `other` for each side that is `auto` in
/// `autos` and not in `other_autos`.
fn alignSides(vector: Vector, autos: u4, other: Vector, other_autos: u4) Vector {
    var aligned = vector;
    const only = autos & ~other_autos;
    inline for (0..4) |side| {
        if ((only & (@as(u4, 1) << side)) != 0) {
            aligned[side * 2] = other[side * 2];
            aligned[side * 2 + 1] = other[side * 2 + 1];
        }
    }
    return aligned;
}

/// Writes what `keyframed` shows at `now` into the columns of its element
/// in `tape`, or the element's own values when it has just stopped
/// applying. Its transform goes to its plane at paint, through `shownOf`,
/// and in a step. Returns whether what the element draws changed shape.
fn applyKeyframes(table: *const Table, tape: *Tape, key: Tape.Key, keyframed: *Keyframed, now: Io.Timestamp) bool {
    const applies = keyframed.timing.appliesAt(keyframed.elapsed(now));
    if (!applies and !keyframed.applied) return false;
    keyframed.applied = applies;
    var reshaped = false;
    var properties = keyframed.sets.iterator();
    while (properties.next()) |property| {
        if (property != .transform and write(table, tape, keyframed.node, property, stacked(table, tape, key, property, keyframed.base[@backingInt(property)], now))) reshaped = true;
    }
    return reshaped;
}

/// What the animations of the element with `key` show of `property` at
/// `now`, each over those before it and the first over `base`, as the
/// effect stack of web-animations-1 §the-effect-stack composes them.
fn stacked(table: *const Table, tape: *const Tape, key: Tape.Key, property: Property, base: Shown, now: Io.Timestamp) Shown {
    var under = base;
    const stored = if (table.stored.count() != 0 and (base.isShadow() or isStored(property) or length_properties.contains(property))) table.stored.get(.{ .element = key, .property = property }) else null;
    var index: u8 = 1;
    while (table.entries.getPtr(.{ .element = key, .property = .transform, .animation = index })) |entry| : (index +%= 1) {
        if (entry.value != .keyframes) break;
        const keyframed = entry.value.keyframes;
        if (!keyframed.sets.contains(property)) continue;
        const at = css.sample(keyframed.timing, keyframed.elapsed(now)) orelse continue;
        under = if (keyframed.split.contains(property)) keyframeSides(keyframed, stored, tape, property, at, under) else keyframeValue(keyframed, stored, tape, property, at, under);
    }
    return under;
}

/// The text color that the animations of the element with `key` show, of which
/// `isHeld` says that one shows it.
pub fn heldColor(table: *const Table, tape: *const Tape, key: Tape.Key) Shown {
    var index: u8 = 1;
    while (true) : (index += 1) {
        const keyframed = table.entries.getPtr(.{ .element = key, .property = .transform, .animation = index }).?.value.keyframes;
        if (keyframed.sets.contains(.color)) return stacked(table, tape, key, .color, keyframed.base[@backingInt(Property.color)], table.now);
    }
}

/// The most keyframes of one property that an animation reads, with the
/// two it adds at 0 and at 1.
const max_stops = 32;

/// The keyframes that set a property, or one side of it, where they stand, with
/// the element's own value at 0 and at 1 where none does (css-animations-1 §3).
const Stops = struct {
    stops: [max_stops]css.Stop,
    /// The keyframe at each, or null for the element's own value.
    frames: [max_stops]?*const style.Keyframe,
    len: usize,

    /// Finds those of `property`, or of its side `side`.
    inline fn gather(found: *Stops, keyframed: *const Keyframed, property: Property, side: ?Property.Side) void {
        var len: usize = 0;
        for (keyframed.keyframes.frames) |*frame| {
            if (!(if (side) |one| frame.setsSide(one) else frame.sets(property))) continue;
            if (len == 0 and frame.offset > 0) {
                found.stops[0] = .{ .offset = 0, .easing = keyframed.easing };
                found.frames[0] = null;
                len = 1;
            }
            if (len == max_stops - 1) break;
            found.stops[len] = .{ .offset = frame.offset, .easing = frame.easing orelse keyframed.easing };
            found.frames[len] = frame;
            len += 1;
        }
        if (len != 0 and found.stops[len - 1].offset < 1) {
            found.stops[len] = .{ .offset = 1, .easing = keyframed.easing };
            found.frames[len] = null;
            len += 1;
        }
        found.len = len;
    }

    /// The two of them that `at` is between.
    inline fn around(found: *const Stops, at: f32) css.Interval {
        return if (found.len == 1) .{ .first = 0, .second = 0, .fraction = 0 } else css.between(found.stops[0..found.len], at);
    }
};

/// The value of `property` that `keyframed` gives at `at` over `base`,
/// between the two keyframes that set it on either side, with `base` at 0
/// and 1 where none does (css-animations-1 §3). A discrete value changes
/// half way. `stored` keeps the shapes of a clip path or a border shape, the
/// shadows of an element that shows more than one, and lengths that a function
/// gives.
fn keyframeValue(keyframed: *const Keyframed, stored: ?*Stored, tape: *const Tape, property: Property, at: f32, base: Shown) Shown {
    var stops: Stops = undefined;
    stops.gather(keyframed, property, null);
    if (stops.len == 0) return base;
    const frames = &stops.frames;
    const interval = stops.around(at);
    if (isStored(property)) {
        const held = stored orelse return base;
        const between = [2]?*const style.Keyframe{ frames[interval.first], frames[interval.second] };
        return if (isFilter(property)) keyframeFilters(keyframed, held, tape, property, between, interval.fraction, base) else keyframeShape(keyframed, held, tape, property, between, interval.fraction, base);
    }
    if (base.isShadow()) if (stored) |found| {
        const kept = &found.shadows;
        const from = frameList(keyframed, kept.slots.getPtr(.first), tape, property, frames[interval.first], &base);
        const to = frameList(keyframed, kept.slots.getPtr(.second), tape, property, frames[interval.second], &base);
        if (!shadows.isInterpolable(from, to)) return shadowsShown(kept.keep(.shown, if (interval.fraction < 0.5) from else to));
        const shown = kept.slots.getPtr(.shown);
        shadows.interpolate(shown, from, to, interval.fraction);
        return shadowsShown(shown);
    };
    var lists: [2]length_lists.List = undefined;
    const from = frameValue(keyframed, stored, tape, property, frames[interval.first], base, &lists[0]);
    if (interval.first == interval.second) return lasting(stored, from);
    const to = frameValue(keyframed, stored, tape, property, frames[interval.second], base, &lists[1]);
    if (Shown.movesByLength(property, from, to)) return betweenLengths(stored.?.lengths.?, property, from, to, interval.fraction, keyframed.allows_keywords);
    if (!from.isInterpolable(to)) {
        if (movesOverContent(property, from, to, keyframed.allows_keywords)) return betweenLengths(stored.?.lengths.?, property, from, to, interval.fraction, true);
        return if (interval.fraction < 0.5) from else to;
    }
    if (from.autos != to.autos) return betweenSides(from, to, interval.fraction);
    if (from.filters != to.filters) {
        const pair = pairFilters(from, to).?;
        return .{ .vector = css.lerp(pair[0].vector, pair[1].vector, interval.fraction), .filters = pair[0].filters };
    }
    const vector = css.lerp(from.vector, to.vector, interval.fraction);
    if (from.isShadow()) return .ofShadow(vector, shadowBetween(from, to));
    const class = if (to.class == .percent or from.is_none) to.class else from.class;
    return .{ .vector = vector, .class = class, .autos = from.autos, .filters = from.filters };
}

/// `keyframeValue` for a clip path or a border shape `fraction` of the way
/// between what two of `frames` give, of which null stands for `base`. A
/// keyframe that does not replace adds its numbers to those of `base` where both
/// are of one kind (css-shapes-2 §interpolating-shape). Out of line, as few
/// keyframes move a shape.
noinline fn keyframeShape(keyframed: *const Keyframed, stored: *Stored, tape: *const Tape, property: Property, frames: [2]?*const style.Keyframe, fraction: f32, base: Shown) Shown {
    var ends: [2]Shown = @splat(base);
    var is_added: [2]bool = @splat(false);
    var list: length_lists.List = undefined;
    for (&ends, &is_added, frames) |*end, *adds, frame| if (frame) |found| {
        end.* = encodeKeyframe(found, property, tape, keyframed.node, &list);
        adds.* = keyframed.compositionOf(found) != .replace and base.isInterpolable(end.*);
    };
    var weights = [2]f32{ 1 - fraction, fraction };
    if (!ends[0].isInterpolable(ends[1])) {
        const nearer = @intFromBool(fraction >= 0.5);
        if (!is_added[nearer]) return ends[nearer];
        weights = @splat(0);
        weights[nearer] = 1;
        ends[1 - nearer] = ends[nearer];
    }
    const under = (if (is_added[0]) weights[0] else 0) + (if (is_added[1]) weights[1] else 0);
    const adds = is_added[0] or is_added[1];
    if (!ends[0].isShape() and !ends[1].isShape() and !(adds and base.isShape())) {
        const moved = ends[0].vector * @as(Vector, @splat(weights[0])) + ends[1].vector * @as(Vector, @splat(weights[1]));
        return .{ .vector = if (adds) moved + base.vector * @as(Vector, @splat(under)) else moved, .class = ends[0].class };
    }
    const shapes = [3]BorderShape{ shapesOf(ends[0]), shapesOf(ends[1]), if (adds) shapesOf(base) else Stored.nothing_cut };
    const terms = [3]Stored.Term{ .{ .of = &shapes[0], .weight = weights[0] }, .{ .of = &shapes[1], .weight = weights[1] }, .{ .of = &shapes[2], .weight = under } };
    return stored.sum(property == .border_shape, terms[0..if (adds) 3 else 2]);
}

/// `keyframeValue` for a list of filters, as `keyframeShape` is for a shape. A
/// keyframe that adds puts its functions after those of `base`. Out of line, as
/// few keyframes move one.
noinline fn keyframeFilters(keyframed: *const Keyframed, stored: *Stored, tape: *const Tape, property: Property, frames: [2]?*const style.Keyframe, fraction: f32, base: Shown) Shown {
    const lists = stored.filter_lists orelse return base;
    var ends: [2]Shown = @splat(base);
    var sums: [2]Stored.FilterLists.Sum = @splat(.{});
    for (&ends, &sums, frames) |*end, *sum, frame| if (frame) |found| {
        var none: length_lists.List = undefined;
        end.* = composeFilters(base, encodeKeyframe(found, property, tape, keyframed.node, &none), keyframed.compositionOf(found), sum);
    };
    if (pairFilters(ends[0], ends[1])) |pair| return .{ .vector = css.lerp(pair[0].vector, pair[1].vector, fraction), .filters = pair[0].filters };
    var buffers: [2][@typeInfo(Vector).vector.len]style.Filter = undefined;
    lists.shown = .{};
    // Two lists of functions that differ jump, though what does nothing is
    // left out of what each shows.
    if (!mixFilters(&lists.shown, listOf(&ends[0], &buffers[0]), listOf(&ends[1], &buffers[1]), fraction)) {
        const nearer = @intFromBool(fraction >= 0.5);
        if (ends[nearer].class != .filters or ends[nearer].held.filters != &sums[nearer].list) return ends[nearer];
        lists.shown = .{};
        _ = lists.shown.append(sums[nearer].list);
    }
    return .{ .class = .filters, .held = .{ .filters = &lists.shown.list } };
}

/// Makes `out`, which is empty, the filters `fraction` of the way from `from` to
/// `to`, function by function, for more than a vector holds the numbers of.
/// Returns false where they do not move or there is no room.
fn mixFilters(out: *Stored.FilterLists.Sum, from: []const style.Filter, to: []const style.Filter, fraction: f32) bool {
    return for (0..@max(from.len, to.len)) |i| {
        const pair = pairFilters(filterShown(from[@min(i, from.len)..@min(i + 1, from.len)]), filterShown(to[@min(i, to.len)..@min(i + 1, to.len)])) orelse break false;
        var buffer: [@typeInfo(Vector).vector.len]style.Filter = undefined;
        if (!out.append(filtersOf(.{ .vector = css.lerp(pair[0].vector, pair[1].vector, fraction), .filters = pair[0].filters }, &buffer))) break false;
    } else true;
}

/// `keyframeValue` for a property of which some keyframe sets some sides or
/// corners alone: each goes between the keyframes that set it, and one that none
/// sets stays as `base` has it. Out of line, as few keyframes set one side.
noinline fn keyframeSides(keyframed: *const Keyframed, stored: ?*Stored, tape: *const Tape, property: Property, at: f32, base: Shown) Shown {
    if (!keyframed.keyframes.split().contains(property)) return keyframeColor(keyframed, stored, tape, property, at, base);
    var own = base.lengthsAs(property);
    // The element's record alone holds a function that does not move, such as
    // `anchor()`, on each side that no motion wrote.
    if (base.class == .discrete) {
        const left = read(tape, keyframed.node, property, &own);
        if (left.class != .discrete) own = left.lengthsAs(property);
    }
    var local: length_lists.Lists.Shown = .{};
    const lists = if (stored) |found| found.lengths else null;
    const shown = if (lists) |found| found.start(0) else &local;
    const width = sideWidth(property);
    for (Property.Side.of(property).?, 0..) |side, i| {
        const bit = @as(u4, 1) << @intCast(i);
        var stops: Stops = undefined;
        stops.gather(keyframed, property, side);
        const interval: css.Interval = if (stops.len == 0) .{ .first = 0, .second = 0, .fraction = 0 } else stops.around(at);
        const frames: [2]?*const style.Keyframe = if (stops.len == 0) .{ null, null } else .{ stops.frames[interval.first], stops.frames[interval.second] };
        var ends: [2]length_lists.List = @splat(own);
        for (&ends, frames) |*end, frame| if (frame) |found| {
            var list: length_lists.List = undefined;
            end.* = encodeKeyframe(found, property, tape, keyframed.node, &list).lengthsAs(property);
        };
        const nearer = &ends[@intFromBool(interval.fraction >= 0.5)];
        const is_auto = [2]bool{ ends[0].autos & bit != 0, ends[1].autos & bit != 0 };
        shown.list.autos |= nearer.autos & bit;
        // One that is `auto` at one end stands where it is at the other.
        const weights: [2]f32 = if (is_auto[0] == is_auto[1]) .{ 1 - interval.fraction, interval.fraction } else if (is_auto[0]) .{ 0, 1 } else .{ 1, 0 };
        for (i * width..(i + 1) * width) |n| {
            if (!ends[0].moves(n) or !ends[1].moves(n)) {
                shown.list.items[n] = nearer.items[n];
                continue;
            }
            var under: f32 = 0;
            if (own.autos & bit == 0 and own.moves(n)) for (frames, is_auto, weights) |frame, stands, weight| {
                if (!stands and keyframed.compositionOf(frame orelse continue) != .replace) under += weight;
            };
            shown.list.items[n] = shown.sums.add(&.{ .{ .of = ends[0].items[n], .weight = weights[0] }, .{ .of = ends[1].items[n], .weight = weights[1] }, .{ .of = own.items[n], .weight = under } });
        }
    }
    return if (lists == null) shownIn(&shown.list, property) else .ofLengths(&shown.list);
}

/// `keyframeValue` for a color of which some keyframe or `base` mixes in Oklab.
fn keyframeColor(keyframed: *const Keyframed, stored: ?*Stored, tape: *const Tape, property: Property, at: f32, base: Shown) Shown {
    // What a keyframe adds to, and what one after this animation goes over.
    const own = if (base.isOklab()) colorShown(colorOf(base.vector, 0)) else base;
    var stops: Stops = undefined;
    stops.gather(keyframed, property, null);
    if (stops.len == 0) return own;
    const interval = stops.around(at);
    var is_oklab = false;
    var ends: [2]Shown = undefined;
    for (&ends, [_]usize{ interval.first, interval.second }) |*end, i| {
        const frame = stops.frames[i];
        var list: length_lists.List = undefined;
        end.* = frameValue(keyframed, stored, tape, property, frame, own, &list);
        is_oklab = is_oklab or if (frame) |found| found.oklab.contains(property) else base.isOklab();
    }
    if (interval.first == interval.second) return ends[0];
    if (!ends[0].isInterpolable(ends[1])) return ends[@intFromBool(interval.fraction >= 0.5)];
    // As `keyframeValue` has it, which is called once so that it is inlined there.
    if (!is_oklab) return .{ .vector = css.lerp(ends[0].vector, ends[1].vector, interval.fraction), .class = if (ends[0].is_none) ends[1].class else ends[0].class };
    return colorShown(color_math.extrapolate(colorOf(ends[0].vector, 0), colorOf(ends[1].vector, 0), interval.fraction));
}

/// How many items of a list hold one side or one corner of `property`: the two
/// radii of a corner, or the four numbers of a color.
fn sideWidth(property: Property) usize {
    return if (property == .radius or property == .border_color) 2 else 1;
}

/// `list`, the lengths of the sides or the corners of `property`, as the numbers
/// that move among themselves where there are such, as `Shown.lengthsAs` reads
/// them.
fn shownIn(list: *const length_lists.List, property: Property) Shown {
    var pixels: [length_lists.List.max]f32 = undefined;
    var shares: [length_lists.List.max]f32 = undefined;
    for (&list.items, &pixels, &shares) |item, *px, *share| {
        if (item.calculation != null) return .ofLengths(list);
        px.*, share.* = .{ item.distance.px, item.distance.percent };
    }
    switch (property) {
        .border_widths => return numbers(4, pixels[0..4].*),
        .border_color => return .ofLengths(list),
        .radius => {
            const has_share = !css.eql(shares, @splat(0));
            if (has_share) return if (css.eql(pixels, @splat(0))) .{ .vector = shares, .class = .percent } else .ofLengths(list);
            const own = [4]f32{ pixels[0], pixels[2], pixels[4], pixels[6] };
            return if (std.mem.eql(f32, &own, &.{ pixels[1], pixels[3], pixels[5], pixels[7] })) numbers(4, own) else .{ .vector = pixels, .class = .other };
        },
        else => {
            var vector: [length_lists.List.max]f32 = undefined;
            for (0..4) |side| vector[2 * side ..][0..2].* = .{ pixels[side], shares[side] };
            return .{ .vector = vector, .autos = list.autos };
        },
    }
}

/// The class of one shadow on its way between two that interpolate, of which
/// either may be `none`.
fn shadowBetween(from: Shown, to: Shown) Shown.Class {
    if ((if (from.is_none) to else from).class == .inset_shadow) return .inset_shadow;
    return if (from.is_none or to.is_none or from.class != to.class) .shadow else from.class;
}

/// The value of `property` that `frame` of `keyframed` gives over `base`, or
/// `base` where `frame` is null. `list` takes its lengths where a function gives
/// one.
inline fn frameValue(keyframed: *const Keyframed, stored: ?*Stored, tape: *const Tape, property: Property, frame: ?*const style.Keyframe, base: Shown, list: *length_lists.List) Shown {
    const own = frame orelse return base;
    const value = encodeKeyframe(own, property, tape, keyframed.node, list);
    const composition = keyframed.compositionOf(own);
    if (composition == .replace) return value;
    if (Shown.movesByLength(property, base, value) or movesOverContent(property, base, value, keyframed.allows_keywords)) return composeLengths(stored.?.lengths.?, property, base, value, keyframed.allows_keywords);
    return compose(property, base, value, composition);
}

/// `shown` with the lengths that it holds in `stored`.
fn lasting(stored: ?*Stored, shown: Shown) Shown {
    return if (shown.class == .lengths) .ofLengths(stored.?.lengths.?.show(shown.held.lengths)) else shown;
}

/// `frameValue` for a list of shadows, which `out` keeps unless it is
/// that of `base`.
fn frameList(keyframed: *const Keyframed, out: *shadows.List, tape: *const Tape, property: Property, frame: ?*const style.Keyframe, base: *const Shown) []const shadows.Item {
    out.clearRetainingCapacity();
    const own = base.items();
    const composition: style.Animation.Composition = if (frame) |found| keyframed.compositionOf(found) else .add;
    if (composition == .add) out.appendSliceAssumeCapacity(own.slice());
    if (frame) |found| appendFrame(out, found, property, tape, keyframed.node);
    if (composition == .accumulate) shadows.accumulate(out, own.slice());
    return out.items;
}

/// The lengths of `property` `fraction` of the way from `from` to `to`, which
/// `movesByLength` says it moves by. A value that does not move, and a side that
/// is `auto` at one end only, flips half way. `allows_keywords` is as `Keyframed`
/// has it.
noinline fn betweenLengths(lists: *length_lists.Lists, property: Property, from: Shown, to: Shown, fraction: f32, allows_keywords: bool) Shown {
    const nearer = if (fraction < 0.5) from else to;
    if (property != .radius and !from.isInterpolable(to) and !movesOverContent(property, from, to, allows_keywords)) return if (nearer.class == .lengths) .ofLengths(lists.show(nearer.held.lengths)) else nearer;
    return .ofLengths(lists.between(&from.lengthsAs(property), &to.lengthsAs(property), fraction, nearer.autos));
}

/// `compose` for lengths of `property` that `movesByLength` says it moves by.
noinline fn composeLengths(lists: *length_lists.Lists, property: Property, under: Shown, value: Shown, allows_keywords: bool) Shown {
    if (property != .radius and !movesOverContent(property, under, value, allows_keywords) and (!under.isInterpolable(value) or under.autos != value.autos or under.is_none or value.is_none)) return value;
    return .ofLengths(lists.sum(&under.lengthsAs(property), &value.lengthsAs(property)));
}

/// The sides of a margin or an inset `fraction` of the way from `from` to
/// `to`, each on its own: one that is `auto` at one end only flips half way
/// (web-animations-1 §discrete-animation-type).
fn betweenSides(from: Shown, to: Shown, fraction: f32) Shown {
    const autos = if (fraction < 0.5) from.autos else to.autos;
    const start = alignSides(from.vector, from.autos, to.vector, to.autos);
    const end = alignSides(to.vector, to.autos, from.vector, from.autos);
    return .{ .vector = css.lerp(start, end, fraction), .class = from.class, .autos = autos };
}

/// `value`, a keyframe's, over `under`, as `composition` combines them
/// (web-animations-1 §the-effect-value-of-a-keyframe-animation-effect). A
/// `rotate` or a `scale` goes after the one under it (css-transforms-2
/// §combining-transform-lists).
fn compose(property: Property, under: Shown, value: Shown, composition: style.Animation.Composition) Shown {
    if (composition == .replace) return value;
    switch (property) {
        .rotate => return if (under.is_none) value else if (value.is_none) under else composeTurns(under.vector, value.vector),
        .scale => {
            if (under.is_none) return value;
            if (value.is_none) return under;
            const ones: Vector = @splat(1);
            return .{ .vector = if (composition == .add) under.vector * value.vector else under.vector + value.vector - ones };
        },
        // Only lists add to more than one shadow.
        .shadow, .text_shadow => {
            if (composition == .add) return if (value.is_none) under else value;
            if (under.is_none or value.is_none or !under.isInterpolable(value)) return value;
            return .ofShadow(under.vector + value.vector, shadowBetween(under, value));
        },
        .background, .color, .border_color, .outline_color, .text_decoration_color => if (under.class == .number and value.class == .number) {
            // Two colors together are opaque at most, also where the sum moves
            // on to another.
            var sum = under.vector + value.vector;
            sum[3] = @min(sum[3], 1);
            return .{ .vector = sum };
        },
        else => {},
    }
    if (!under.isInterpolable(value) or under.autos != value.autos or under.is_none or value.is_none) return value;
    const class = if (under.class == .percent) under.class else value.class;
    return .{ .vector = under.vector + value.vector, .class = class, .autos = value.autos, .filters = value.filters };
}

/// The turn of `first` and then `second`, each an axis and an angle in
/// degrees: about one axis the sum of the angles, which keeps whole turns,
/// and about two the turn of the product of their quaternions.
fn composeTurns(first: Vector, second: Vector) Shown {
    const a: space.Vec3 = .{ .x = first[0], .y = first[1], .z = first[2] };
    const b: space.Vec3 = .{ .x = second[0], .y = second[1], .z = second[2] };
    const a_axis = a.normalized();
    const b_axis = b.normalized();
    if (first[3] == 0) return .{ .vector = second };
    if (second[3] == 0) return .{ .vector = first };
    if (a_axis.innerProd(b_axis) > 1 - 1e-6) return numbers(4, .{ b.x, b.y, b.z, first[3] + second[3] });
    const half_a = first[3] * std.math.pi / 360;
    const half_b = second[3] * std.math.pi / 360;
    const va = a_axis.scaled(@sin(half_a));
    const vb = b_axis.scaled(@sin(half_b));
    const wa = @cos(half_a);
    const wb = @cos(half_b);
    // The Hamilton product, whose matrix is the product of theirs in this
    // order.
    const w = std.math.clamp(wa * wb - va.innerProd(vb), -1, 1);
    const v: space.Vec3 = .{
        .x = wa * vb.x + wb * va.x + (va.y * vb.z - va.z * vb.y),
        .y = wa * vb.y + wb * va.y + (va.z * vb.x - va.x * vb.z),
        .z = wa * vb.z + wb * va.z + (va.x * vb.y - va.y * vb.x),
    };
    const length = v.mag();
    if (length < 1e-6) return numbers(4, .{ 0, 0, 1, 0 });
    const axis = v.scaled(1 / length);
    return numbers(4, .{ axis.x, axis.y, axis.z, 2 * std.math.atan2(length, w) * 180 / std.math.pi });
}

/// `transforms` with its translation in fractions of the border box added
/// to its translation in pixels, for a box of `size`.
fn inBox(transforms: style.Transforms, size: geometry.Size) style.Transforms {
    var resolved = transforms;
    resolved.translate.x += transforms.translate_fraction.x * size.w;
    resolved.translate.y += transforms.translate_fraction.y * size.h;
    resolved.translate_fraction = .{};
    return resolved;
}

/// The transform that `keyframed` gives at `at` to an element whose reference
/// box is of `size`, over `under`.
fn keyframeTransform(keyframed: *const Keyframed, at: f32, size: geometry.Size, under: Mat4) Mat4 {
    var stops: [max_stops]css.Stop = undefined;
    var frames: [max_stops]?*const style.Keyframe = undefined;
    var len: usize = 0;
    for (keyframed.keyframes.frames) |*frame| {
        if (frame.transform == null) continue;
        if (len == 0 and frame.offset > 0) {
            stops[0] = .{ .offset = 0, .easing = keyframed.easing };
            frames[0] = null;
            len = 1;
        }
        if (len == max_stops - 1) break;
        stops[len] = .{ .offset = frame.offset, .easing = frame.easing orelse keyframed.easing };
        frames[len] = frame;
        len += 1;
    }
    if (len == 0) return under;
    if (stops[len - 1].offset < 1) {
        stops[len] = .{ .offset = 1, .easing = keyframed.easing };
        frames[len] = null;
        len += 1;
    }
    const interval: css.Interval = if (len == 1) .{ .first = 0, .second = 0, .fraction = 0 } else css.between(stops[0..len], at);
    const ends = [2]?*const style.Keyframe{ frames[interval.first], frames[interval.second] };
    const t = interval.fraction;
    const has_own = !std.meta.eql(under, Mat4.identity) or (if (keyframed.functions) |list| list.functions.len != 0 else false);
    if (has_own) for (ends) |end| {
        const frame = end orelse return transformOver(keyframed, &ends, t, size, under);
        if (keyframed.compositionOf(frame) != .replace) return transformOver(keyframed, &ends, t, size, under);
    };
    var lists: [2][]const style.TransformFunction = undefined;
    var numbers_of: [2]style.Transforms = undefined;
    var is_listed = false;
    for (ends, &lists, &numbers_of) |end, *list, *transforms| {
        list.* = &.{};
        transforms.* = .identity;
        const frame = end orelse continue;
        if (frame.is_listed) list.* = frame.functions.? else transforms.* = inBox(frame.transform.?, size);
        is_listed = is_listed or frame.is_listed;
    }
    // The frames of one animation all move by lists or all by numbers.
    if (is_listed) return (style.transform_function.Between{ .from = lists[0], .to = lists[1], .size = size }).at(t);
    const lerp = motion.interpolate.lerp;
    return (style.Transforms{
        .translate = lerp(space.Vec3, numbers_of[0].translate, numbers_of[1].translate, t),
        .rotate = lerp(space.Vec3, numbers_of[0].rotate, numbers_of[1].rotate, t),
        .scale = lerp(space.Vec3, numbers_of[0].scale, numbers_of[1].scale, t),
    }).matrix();
}

/// `keyframeTransform` where one of `ends` is the element's own transform,
/// which null stands for, or goes over `under` (css-transforms-2
/// §combining-transform-lists). A transform of no known functions counts as one
/// matrix. Out of line, as few keyframes leave an end out or compose.
noinline fn transformOver(keyframed: *const Keyframed, ends: *const [2]?*const style.Keyframe, t: f32, size: geometry.Size, under: Mat4) Mat4 {
    const TransformFunction = style.TransformFunction;
    const matrixOf = style.transform_function.matrixOf;
    const whole = [1]TransformFunction{.{ .matrix = under }};
    const own: []const TransformFunction = if (keyframed.functions) |list| (if (isListOf(list, under, size)) list.functions else &whole) else &whole;
    var buffers: [2][2 * Running.Functions.max_len]TransformFunction = undefined;
    var lists: [2][]const TransformFunction = undefined;
    for (ends, &buffers, &lists) |end, *buffer, *list| {
        const frame = end orelse {
            list.* = own;
            continue;
        };
        const single = [1]TransformFunction{.{ .matrix = if (frame.functions == null) inBox(frame.transform.?, size).matrix() else undefined }};
        const value = frame.functions orelse &single;
        const composition = keyframed.compositionOf(frame);
        const longest = if (composition == .add) own.len + value.len else @max(own.len, value.len);
        if (longest > buffer.len) {
            const matrix = matrixOf(value, size);
            buffer[0] = .{ .matrix = if (composition == .replace) matrix else under.times(matrix) };
            list.* = buffer[0..1];
        } else switch (composition) {
            .replace => {
                @memcpy(buffer[0..value.len], value);
                list.* = buffer[0..value.len];
            },
            .add => {
                @memcpy(buffer[0..own.len], own);
                @memcpy(buffer[own.len..][0..value.len], value);
                list.* = buffer[0..longest];
            },
            .accumulate => list.* = (style.transform_function.Between{ .from = own, .to = value, .size = size }).accumulate(buffer),
        }
    }
    const between: style.transform_function.Between = .{ .from = lists[0], .to = lists[1], .size = size };
    // A matrix that cannot be decomposed has the whole transform flip half way.
    return if (between.isContinuous()) between.at(t) else matrixOf(lists[@intFromBool(t >= 0.5)], size);
}

/// The transform of the element whose 3D record of `tape` is `declared`, whose
/// key is `key` and whose own is `own`, that an animation of its transform gives
/// it at the table's clock, or null when none applies.
fn animatedTransform(table: *const Table, tape: *const Tape, declared: *const Tape.Transform, key: Tape.Key, own: Mat4) ?Mat4 {
    var shown: ?Mat4 = null;
    var index: u8 = 1;
    while (table.entries.getPtr(.{ .element = key, .property = .transform, .animation = index })) |entry| : (index +%= 1) {
        if (entry.value != .keyframes) break;
        const keyframed = entry.value.keyframes;
        if (!keyframed.keyframes.sets(.transform)) continue;
        const at = css.sample(keyframed.timing, keyframed.elapsed(table.now)) orelse continue;
        const size = if (keyframed.has_share) shareSize(tape, declared) else geometry.Size{};
        shown = keyframeTransform(keyframed, at, size, shown orelse own);
    }
    return shown;
}

/// The transform the element whose 3D record is `declared` shows: where its
/// animation or transition has it at the table's clock, where it rests, or
/// what its body declared. Paint draws its plane there.
pub fn shownOf(table: *const Table, tape: *const Tape, declared: *const Tape.Transform) Mat4 {
    const transform = transformShown(table, tape, declared);
    if (!declared.individual.isSet()) return transform;
    return individualMatrix(tape, declared).times(transform);
}

/// Whether an animation or a transition moves the plane of the element whose
/// 3D record of `tape` is `declared`, shown by `matrix`, at the table's clock, and
/// has it away from its place, but does no more than move it. Letters under any
/// other matrix are off the device pixels whether it moves or not.
pub inline fn isGliding(table: *const Table, tape: *const Tape, declared: *const Tape.Transform, matrix: Mat4) bool {
    // A plane that is scaled ends here, and its bits compare in fewer instructions
    // than its numbers.
    const one: u32 = @bitCast(@as(f32, 1));
    if (@as(u32, @bitCast(matrix.r0.x)) != one or @as(u32, @bitCast(matrix.r1.y)) != one) return false;
    return table.entries.count() != 0 and (matrix.r0.w != 0 or matrix.r1.w != 0) and isMoving(table, tape, declared);
}

/// `isGliding` for any matrix. A motion that waits in its delay, is paused,
/// follows a timeline or has ended leaves the plane at rest.
noinline fn isMoving(table: *const Table, tape: *const Tape, declared: *const Tape.Transform) bool {
    const key = tape.nodes.items(.key)[declared.node];
    if (declared.transition) |transition| {
        if (transition.moves(.transform)) if (table.entries.getPtr(.{ .element = key, .property = .transform })) |entry| {
            if (entry.value.transform.running) |*running| if (running.run.isMoving(table.now)) return true;
        };
        if (declared.individual.isSet()) {
            var planes = comptime Property.planes.differenceWith(.initOne(.transform)).iterator();
            while (planes.next()) |property| {
                if (!transition.moves(property)) continue;
                const entry = table.entries.getPtr(.{ .element = key, .property = property }) orelse continue;
                if (entry.value.property.running) |*running| if (running.run.isMoving(table.now)) return true;
            }
        }
    }
    if (declared.animation == null) return false;
    var index: u8 = 1;
    while (table.entries.getPtr(.{ .element = key, .property = .transform, .animation = index })) |entry| : (index +%= 1) {
        if (entry.value != .keyframes) break;
        const keyframed = entry.value.keyframes;
        if (keyframed.paused != null or keyframed.sets.intersectWith(Property.planes).count() == 0) continue;
        if (keyframed.timing.phaseOf(keyframed.elapsed(table.now)) == .active) return true;
    }
    return false;
}

/// The transform that the element whose 3D record of `tape` is `declared`
/// declares, where it rests once no animation and no transition moves it.
pub fn restOf(tape: *const Tape, declared: *const Tape.Transform) Mat4 {
    const transform = declaredMatrix(tape, declared);
    if (!declared.individual.isSet()) return transform;
    return individualMatrix(tape, declared).times(transform);
}

/// The matrix of the individual transforms of the element whose 3D record
/// of `tape` is `declared`, with their shares of its reference box.
fn individualMatrix(tape: *const Tape, declared: *const Tape.Transform) Mat4 {
    const has_share = if (declared.individual.translate) |*translate| translate.hasShare() else false;
    const matrix = declared.individual.matrix(if (has_share) shareSize(tape, declared) else .{});
    const offset = declared.individual.offset orelse return matrix;
    return matrix.times(offsetMatrix(tape, declared, offset));
}

/// The transform that puts the element whose 3D record is `declared` on its
/// motion path `offset`, turned as `offset-rotate` says (motion-1
/// §calculating-the-offset-transform).
noinline fn offsetMatrix(tape: *const Tape, declared: *const Tape.Transform, offset: *const style.Offset) Mat4 {
    const rect = tape.nodes.items(.rect)[declared.node];
    const pivot = declared.origin.in(referenceBox(tape, declared));
    // Measured from the transform origin, so that a place near it is exact.
    const own: geometry.Rect = .{ .x = rect.x - pivot.x, .y = rect.y - pivot.y, .w = rect.w, .h = rect.h };
    var block = layout_position.containerBoxesOf(tape, declared.node);
    block.border.x -= pivot.x;
    block.border.y -= pivot.y;
    const anchor: geometry.Point = if (offset.anchor) |at| .{ .x = own.x + at.x.resolve(rect.w), .y = own.y + at.y.resolve(rect.h) } else .{};
    const place = offset.placeAt(declared.individual.distance, own, block);
    const angle = switch (offset.rotate.follows) {
        .fixed => offset.rotate.angle,
        .auto => place.direction + offset.rotate.angle,
        .reverse => place.direction + 180 + offset.rotate.angle,
    };
    return Mat4.translation(.{ .x = place.point.x, .y = place.point.y, .z = 0 })
        .times(.rotationZ(std.math.degreesToRadians(angle)))
        .times(.translation(.{ .x = -anchor.x, .y = -anchor.y, .z = 0 }));
}

/// The box that the transform origin of the element whose 3D record is
/// `declared` is of, in the view's coordinates
/// (css-transforms-1 §transform-box).
pub fn referenceBox(tape: *const Tape, declared: *const Tape.Transform) geometry.Rect {
    const nodes = tape.nodes.slice();
    const rect = nodes.items(.rect)[declared.node];
    if (!declared.individual.box.isContent()) return rect;
    const padding = nodes.items(.layout)[declared.node].padding;
    return .{
        .x = rect.x + padding.left,
        .y = rect.y + padding.top,
        .w = @max(rect.w - padding.left - padding.right, 0),
        .h = @max(rect.h - padding.top - padding.bottom, 0),
    };
}

/// The size of `referenceBox` before its edges moved to device pixels, of
/// which a translation takes its shares.
fn shareSize(tape: *const Tape, declared: *const Tape.Transform) geometry.Size {
    const size = layout_position.exactSizeOf(tape, declared.node);
    if (!declared.individual.box.isContent()) return size;
    const padding = tape.nodes.items(.layout)[declared.node].padding;
    return .{ .w = @max(size.w - padding.left - padding.right, 0), .h = @max(size.h - padding.top - padding.bottom, 0) };
}

/// The size to resolve a list of functions for: `shareSize` where one of them
/// `has_share`, and else that of `referenceBox`, which takes less to find.
inline fn listSizeOf(tape: *const Tape, declared: *const Tape.Transform, has_share: bool) geometry.Size {
    if (has_share) return shareSize(tape, declared);
    const box = referenceBox(tape, declared);
    return .{ .w = box.w, .h = box.h };
}

/// The matrix of the `transform` alone that the element whose 3D record of
/// `tape` is `declared` shows, as `shownOf` says.
fn transformShown(table: *const Table, tape: *const Tape, declared: *const Tape.Transform) Mat4 {
    const own = declaredMatrix(tape, declared);
    if (table.entries.count() == 0) return own;
    const key = tape.nodes.items(.key)[declared.node];
    if (declared.animation != null) {
        if (animatedTransform(table, tape, declared, key, own)) |matrix| return matrix;
    }
    const transition = declared.transition orelse return own;
    if (!transition.moves(.transform)) return own;
    const entry = table.entries.getPtr(.{ .element = key, .property = .transform }) orelse return own;
    const transform = entry.value.transform;
    if (transform.running) |*running| return running.at(table.now);
    return transform.target;
}

/// Takes in what the paint of the view whose segment is `index` found it
/// declaring: keeps, starts or retargets each transition of `transform`,
/// gives each animation of a transform its plane, and drops the transitions
/// the tape no longer declares. `scene.paint` calls it. Inline, as
/// `scene.placePlanes` is.
pub inline fn takeIn(drawn: *scene.Scene, gpa: Allocator, tape: *const Tape, index: u32) Allocator.Error!void {
    const table = &drawn.animations;
    const stamp = drawn.segments.items[index].generation;
    const keys = tape.nodes.items(.key);
    var found_count: u32 = 0;
    for (tape.declaredTransforms()) |*declared| {
        if (table.entries.count() != 0) givePlane(table, keys[declared.node], declared.plane);
        const list = declared.transition orelse continue;
        const declared_transition = list.of(.transform) orelse continue;
        const key: Key = .{ .element = keys[declared.node], .property = .transform };
        // The `Unmoved` of its element stands for one that is `none`.
        if (declared.matrix == null and declared.sized == null and !table.entries.contains(key)) continue;
        const target = declaredMatrix(tape, declared);
        const found = try table.put(gpa, key, index);
        found_count += 1;
        if (!found.found_existing) {
            // An element's first transform is where it starts, not where it
            // goes.
            found.value_ptr.* = .{ .segment = index, .seen = stamp, .value = found.value_ptr.value };
            found.value_ptr.value.transform.* = .{ .plane = declared.plane, .target = target, .sized = declared.sized };
            continue;
        }
        const entry = found.value_ptr;
        entry.seen = stamp;
        const transform = entry.value.transform;
        transform.plane = declared.plane;
        transform.pre = if (declared.individual.isSet()) individualMatrix(tape, declared) else .identity;
        // A list whose matrix is not the one declared, as when the body sets
        // the transform over the sheet's, says nothing of it.
        const was_sized = transform.sized;
        const has_share = was_sized != null or declared.sized != null;
        const functions = if (transform.declared) |functions| (if (isListOf(functions, target, listSizeOf(tape, declared, has_share))) functions else null) else null;
        transform.sized = declared.sized;
        if ((was_sized != null and was_sized == declared.sized) or !isChanged(transform, target, functions)) {
            transform.functions = functions;
            // A share of the box is the same value at another size of it, so
            // the element moves with no transition.
            if (declared.sized != null) {
                transform.target = target;
                if (transform.running == null) showPlane(drawn, index, tape, declared);
            }
            continue;
        }
        const is_placed = transform.waits_for_box and placeStart(tape, declared, transform);
        change(table, transform, target, functions, declared_transition.*, listSizeOf(tape, declared, has_share or is_placed));
        table.follow(found.index);
        // A change that starts no transition jumps, and the paint drew the
        // plane where it was. An animation's value wins over both.
        if (is_placed or transform.running == null) showPlane(drawn, index, tape, declared);
    }
    if (table.heldOf(index).transforms != found_count) sweep(table, index, stamp);
    count(table);
}

/// Moves `transform`, at rest, to where its functions put the element whose 3D
/// record of `tape` is `declared`, when they take shares of its box, which the
/// take-in of a starting style did not know. Returns whether they do.
noinline fn placeStart(tape: *const Tape, declared: *const Tape.Transform, transform: *Transform) bool {
    transform.waits_for_box = false;
    if (transform.running != null) return false;
    const list = transform.functions orelse return false;
    for (list.functions) |*function| {
        if (function.* == .translate and function.translate.hasShare()) break;
    } else return false;
    transform.target = style.transform_function.matrixOf(list.functions, shareSize(tape, declared));
    return true;
}

/// Draws the plane of the element whose 3D record of `tape` is `declared` where
/// `shownOf` says, in the view whose segment is `index`.
fn showPlane(drawn: *scene.Scene, index: u32, tape: *const Tape, declared: *const Tape.Transform) void {
    const matrix = shownOf(&drawn.animations, tape, declared);
    _ = scene.setPlane(drawn, index, declared.plane, matrix, isGliding(&drawn.animations, tape, declared, matrix));
}

/// Whether the element whose 3D record of `tape` is `declared` rests where it
/// has no transform and starts no motion of it in the paint under way, so
/// that it needs no plane.
pub fn restsFlat(table: *const Table, tape: *const Tape, declared: *const Tape.Transform) bool {
    if (declared.individual.isSet() or declared.sized != null) return false;
    const own = declared.matrix orelse Mat4.identity;
    if (!own.keepsPlane()) return false;
    if (declared.animation) |list| if (list.setsPlane()) return false;
    const transition = declared.transition orelse return true;
    if (table.entries.count() == 0 or !transition.movesPlane()) return true;
    const key = tape.nodes.items(.key)[declared.node];
    var planes = Property.planes.iterator();
    while (planes.next()) |property| {
        const entry = table.entries.getPtr(.{ .element = key, .property = property }) orelse continue;
        if (property != .transform) {
            if (entry.value.property.running != null) return false;
            continue;
        }
        const transform = entry.value.transform;
        if (transform.running != null or !transform.target.keepsPlane()) return false;
        // The take-in after this paint starts the transition between two
        // lists of functions, even ones that show the same.
        const functions = if (transform.declared) |list| (if (isListOf(list, own, .{})) list else null) else null;
        if (isChanged(transform, own, functions)) return false;
    }
    return true;
}

/// Gives each animation of the element with `key` the plane `plane` of its
/// view.
fn givePlane(table: *Table, key: Tape.Key, plane: u32) void {
    var at: u8 = 1;
    while (table.entries.getPtr(.{ .element = key, .property = .transform, .animation = at })) |entry| : (at +%= 1) {
        entry.value.keyframes.plane = plane;
    }
}

/// Whether `list`, resolved for a reference box of `size`, is a list of the
/// matrix `matrix`, within what rounding leaves between the cascade's
/// product of the functions and theirs.
fn isListOf(list: *const style.TransformList, matrix: Mat4, size: geometry.Size) bool {
    const made = style.transform_function.matrixOf(list.functions, size);
    const rows = [_][2]space.Vec4{ .{ made.r0, matrix.r0 }, .{ made.r1, matrix.r1 }, .{ made.r2, matrix.r2 }, .{ made.r3, matrix.r3 } };
    for (rows) |pair| {
        const a: [4]f32 = .{ pair[0].x, pair[0].y, pair[0].z, pair[0].w };
        const b: [4]f32 = .{ pair[1].x, pair[1].y, pair[1].z, pair[1].w };
        for (a, b) |x, y| {
            if (@abs(x - y) > 1e-3 * @max(1, @abs(y))) return false;
        }
    }
    return true;
}

/// The list of functions that `transform` rests at, or would rest at with
/// `target` and `functions`: the list the sheet gave, `none` for no
/// transform, or null for a matrix of no list.
fn restingList(target: Mat4, functions: ?*const style.TransformList) ?*const style.TransformList {
    if (functions) |list| return list;
    if (std.meta.eql(target, Mat4.identity)) return &style.TransformList.none;
    return null;
}

/// Whether `target` with `functions` is another transform than the one
/// `transform` goes to, as `isSame` tells them apart.
fn isChanged(transform: *const Transform, target: Mat4, functions: ?*const style.TransformList) bool {
    return !isSame(transform.target, transform.functions, target, functions);
}

/// Whether the transform `a` with the functions `a_list` is the same value
/// to CSS as `b` with `b_list`: the same functions where both are lists,
/// since two lists of one matrix, as `rotate(0deg)` and `rotate(360deg)`,
/// are other values, and the same matrix otherwise.
fn isSame(a: Mat4, a_list: ?*const style.TransformList, b: Mat4, b_list: ?*const style.TransformList) bool {
    const was = restingList(a, a_list);
    const next = restingList(b, b_list);
    if (was != null and next != null) return was.?.eql(next.?.*);
    return std.meta.eql(a, b);
}

/// Sends `transform` toward `target`, as css-transitions-1 §3 starts a
/// transition: from where it rests, or from where it shows, reversed when
/// it goes back to where it started. A transform that cannot be decomposed,
/// or a transition with no time, jumps.
fn change(table: *Table, transform: *Transform, target: Mat4, functions: ?*const style.TransformList, declared: style.Transition, size: geometry.Size) void {
    const now = table.now;
    // Built in place, since a transition holds two lists of functions.
    var next: Running = undefined;
    const has_started = if (transform.running) |*running|
        (if (running.isDone(now)) startAtRest(&next, transform, target, functions, declared, size, now) else changeRunning(&next, running, transform, target, functions, declared, size, now))
    else
        startAtRest(&next, transform, target, functions, declared, size, now);
    transform.target = target;
    transform.functions = functions;
    if (has_started and !next.isDone(now)) transform.running = next else transform.running = null;
}

/// Makes `next` the transition that a change of `transform`, at rest, to
/// `target` starts at `now`. Returns false when it jumps.
fn startAtRest(next: *Running, transform: *const Transform, target: Mat4, functions: ?*const style.TransformList, declared: style.Transition, size: geometry.Size, now: Io.Timestamp) bool {
    next.run = css.Run.init(now, declared.timing, declared.delay) orelse return false;
    next.way = .{ .functions = undefined };
    const lists = &next.way.functions;
    const has_lists = lists.from.take(restingList(transform.target, transform.functions), size) and lists.to.take(restingList(target, functions), size);
    if (!next.findWay(has_lists, transform.target, target)) return false;
    next.reverseTo(transform.target, transform.functions);
    return true;
}

/// Makes `next` the transition of `transform` to `target` at `now` after
/// `running`: reversed where `target` is its reversing-adjusted start value,
/// and anew otherwise (css-transitions-1 §3). Returns false when it jumps.
fn changeRunning(next: *Running, running: *const Running, transform: *const Transform, target: Mat4, functions: ?*const style.TransformList, declared: style.Transition, size: geometry.Size, now: Io.Timestamp) bool {
    const shown = running.at(now);
    if (std.meta.eql(shown, target)) return false;
    next.way = .{ .functions = undefined };
    const lists = &next.way.functions;
    const has_lists = switch (running.way) {
        .functions => |*way| has_lists: {
            lists.from.len = @intCast(way.between().functionsAt(running.run.output(now), &lists.from.buffer).len);
            break :has_lists lists.to.take(restingList(target, functions), size);
        },
        .matrix => false,
    };
    if (!next.findWay(has_lists, shown, target)) return false;
    const reversing_list: ?style.TransformList = if (running.reversing_list) |*list| .{ .functions = list.slice() } else null;
    const is_reversed = isSame(running.reversing_from, if (reversing_list) |*list| list else null, target, functions);
    next.run = (if (is_reversed) running.run.reversed(now, declared.timing, declared.delay) else css.Run.init(now, declared.timing, declared.delay)) orelse return false;
    if (is_reversed) next.reverseTo(transform.target, transform.functions) else next.reverseTo(shown, null);
    return true;
}

/// Drops the transitions of `transform` of the view whose segment is
/// `index` that its paint `stamp` did not find, or all of them for a view
/// that declares none.
noinline fn sweep(table: *Table, index: u32, stamp: ?u32) void {
    var at = table.entries.count();
    while (at != 0) {
        at -= 1;
        const entry = &table.entries.values()[at];
        if (entry.value != .transform or entry.segment != index or entry.seen == stamp) continue;
        table.removeAt(at);
    }
}

/// Drops every entry of the view whose segment is `index`, which is going.
/// Out of line, as `timer.drop` is, so that a window with no animation pays
/// for the test before the call alone.
pub noinline fn drop(table: *Table, index: u32) void {
    const held = table.heldOf(index);
    var left = held.transforms + held.others;
    if (left == 0) return;
    var at = table.entries.count();
    while (left != 0) {
        at -= 1;
        if (table.entries.values()[at].segment != index) continue;
        table.removeAt(at);
        left -= 1;
    }
    count(table);
}

/// Counts what moves, with what each animation that runs forever found of
/// its element at the last `recount`.
fn count(table: *Table) void {
    var running: u32 = 0;
    var hidden: u32 = 0;
    var holding: u32 = 0;
    const values = table.entries.values();
    for (table.active.items) |at| switch (values[at].value) {
        .transform => |transform| running += @intFromBool(transform.running != null),
        .property => |moving| running += @intFromBool(moving.running != null),
        .keyframes => |keyframed| {
            if (!keyframed.isMoving(table.now)) {
                if (keyframed.timeline != null) hidden += 1 else holding += 1;
                continue;
            }
            if (keyframed.hidden) hidden += 1 else running += 1;
        },
        .unmoved => unreachable,
    };
    table.running = running;
    table.hidden = hidden;
    table.holding = holding;
}

/// Counts what moves, after it read the timelines and found again whether the
/// element of each animation that runs forever shows in the scene the last
/// frame composed.
fn recount(core: *Core) void {
    const table = &core.scene.animations;
    const values = table.entries.values();
    for (table.active.items) |at| switch (values[at].value) {
        .keyframes => |keyframed| if (keyframed.timeline != null) timelines.sample(core, keyframed) else {
            keyframed.hidden = std.math.isInf(keyframed.timing.count) and !isShown(core, values[at].segment, keyframed.view, keyframed.node);
        },
        else => {},
    };
    count(table);
}

/// Whether element `node` of the view at row `view` shows in the scene the
/// last frame composed: the run that holds its record was drawn, and its
/// rectangle meets the clip it was drawn with.
fn isShown(core: *const Core, index: u32, view: u32, node: u32) bool {
    const drawn = &core.scene;
    const tape = &core.views.items(.tape)[view];
    const rect = tape.nodes.items(.rect)[node];
    if (rect.w <= 0 or rect.h <= 0) return false;
    const found = tape.targetOf(node);
    const record = if (found) |at| tape.targets.items[at].record else Tape.Target.no_record;
    if (record == Tape.Target.no_record) {
        const planes = if (index < drawn.spatial.items.len) drawn.spatial.items[index].segment else scene.Plane.none;
        for (drawn.items.items) |item| {
            if (item.segment == index or item.segment == planes) return true;
        }
        return false;
    }
    for (drawn.items.items) |item| {
        if (item.segment != index or record < item.first or record >= item.first + item.len) continue;
        const placement = drawn.placements.items[item.placement];
        const x = rect.x + placement.offset.x;
        const y = rect.y + placement.offset.y;
        const clip = placement.clip;
        if (x < clip.x + clip.w and x + rect.w > clip.x and y < clip.y + clip.h and y + rect.h > clip.y) return true;
    }
    return false;
}

/// Moves each transition and animation under way to where it is at the
/// window's clock: a transform moves its plane, what paint alone reads is
/// rewritten in the element's records, and what layout reads lays out its
/// view. While anything moves, each call gives the window a frame to draw,
/// after which it asks for the next.
pub fn step(core: *Core) Allocator.Error!void {
    const table = &core.scene.animations;
    if (table.running == 0 and table.hidden == 0) return;
    // What moved at the last count takes this step too, so that an
    // animation that ends by now shows where it ends.
    const was_running = table.running;
    // Time ends no transition before this step does, so without keyframes the
    // last count holds.
    if (table.keyframed != 0) recount(core);
    if (table.running == 0 and was_running == 0) return;
    const now = table.now;
    const none = std.math.maxInt(u32);
    var moved: u32 = none;
    table.moved.clearRetainingCapacity();
    try table.moved.ensureTotalCapacity(core.gpa, table.active.items.len);
    const keys = table.entries.keys();
    const values = table.entries.values();
    // One that comes to rest leaves its place to the last, which this walk
    // back from the end has been to.
    var i = table.active.items.len;
    table.stats.stepped += @intCast(i);
    while (i != 0) {
        i -= 1;
        const at = table.active.items[i];
        const entry = &values[at];
        switch (entry.value) {
            .transform => |transform| {
                const running = if (transform.running) |*running| running else continue;
                const is_done = running.isDone(now);
                const fraction = if (is_done) 0 else running.run.output(now);
                const value = if (is_done) transform.target else running.along(fraction);
                if (is_done) {
                    transform.running = null;
                    table.settle(at);
                }
                if (table.holding + table.hidden != 0) if (animationOf(table, keys[at].element)) |keyframed| {
                    noteMoved(table, keyframed.view, keyframed.node).plane = true;
                    continue;
                };
                // A paint that failed may have left the plane out, and the next
                // paint draws it where it shows.
                if (!scene.setPlane(&core.scene, entry.segment, transform.plane, transform.pre.times(value), fraction != 0)) continue;
                if (moved != entry.segment) {
                    if (moved != none) try scene.sortPlanes(&core.scene, moved);
                    moved = entry.segment;
                }
            },
            .property => |moving| {
                const running = if (moving.running) |*running| running else continue;
                if (moving.is_inherited) {
                    try stepInherited(core, at);
                    continue;
                }
                const is_done = running.isDone(now);
                const shown = if (is_done) moving.target else moving.during(running, table.outputs.at(&running.run, now));
                if (is_done) moving.running = null;
                entry.is_restored = false;
                move(core, moving.view, moving.node, keys[at].property, shown);
                if (table.holding + table.hidden != 0) if (animationOf(table, keys[at].element) != null) try holdOver(core, moving.view, moving.node);
                if (is_done) table.follow(at);
            },
            .keyframes => {},
            .unmoved => unreachable,
        }
    }
    // An animation's value wins over a transition's, and one that holds its
    // value wrote it above over what a transition moved.
    i = if (table.keyframed != 0) table.active.items.len else 0;
    while (i != 0) {
        i -= 1;
        const at = table.active.items[i];
        switch (values[at].value) {
            .keyframes => |keyframed| {
                if (keyframed.hidden) continue;
                if (keyframed.timeline) |timeline| {
                    if (!timeline.has_moved) continue;
                    timeline.has_moved = false;
                    if (table.hearing) |hearing| hearing.was_moving = true;
                } else if (keyframed.paused != null or (keyframed.is_held and !values[at].is_restored)) continue;
                table.stats.animated += 1;
                values[at].is_restored = false;
                if (keyframed.is_inherited) {
                    try stepInheritedKeyframes(core, at);
                    continue;
                }
                try stepKeyframes(core, keys[at].element, keyframed, false);
                // One that applies a value stays active.
                if (!keyframed.applied) table.follow(at);
            },
            else => {},
        }
    }
    if (table.properties.intersectWith(origin_properties).count() != 0) moved = try moveOrigins(core, moved);
    for (table.moved.items) |element| {
        if (!element.plane) continue;
        const segment = movePlane(core, element) orelse continue;
        if (moved != segment) {
            if (moved != none) try scene.sortPlanes(&core.scene, moved);
            moved = segment;
        }
    }
    if (moved != none) try scene.sortPlanes(&core.scene, moved);
    var rewritten: u32 = 0;
    for (table.moved.items) |element| {
        if (element.isPlaneAlone()) {
            rewritten += 1;
        } else if (element.layout) {
            relayout(core, element.view);
        } else if (rewrite(core, element)) {
            rewritten += 1;
        } else {
            try repaintMoved(core, element);
        }
    }
    count(table);
    // Records rewritten in place leave every element where it was, as those a
    // look rewrites do, so such a frame places nothing and looks for no
    // element under the pointer. A listener and a view transition follow each
    // frame that paints.
    if (moved == none and table.moved.items.len != 0 and !core.after_paint.has_hearing and !core.after_paint.has_transition) {
        core.pending.records_patched += rewritten;
        // The damage has them already, so the looks that `damageLooks` counts
        // are fewer than the records patched.
        core.relit.elements_len = null;
    } else {
        core.is_stale = true;
    }
}

/// The first animation of the element with `key`, or null when it has none.
fn animationOf(table: *const Table, key: Tape.Key) ?*Keyframed {
    const entry = table.entries.getPtr(.{ .element = key, .property = .transform, .animation = 1 }) orelse return null;
    return entry.value.keyframes;
}

/// Writes what the animations of element `node` of the view at row `view` show
/// over what a transition moved of it.
noinline fn holdOver(core: *Core, view: u32, node: u32) Allocator.Error!void {
    const table = &core.scene.animations;
    const tape = &core.views.items(.tape)[view];
    const key = tape.nodes.items(.key)[node];
    var hands = false;
    var index: u8 = 1;
    while (table.entries.getPtr(.{ .element = key, .property = .transform, .animation = index })) |entry| : (index +%= 1) {
        const keyframed = entry.value.keyframes;
        if (keyframed.sets.contains(.text_shadow)) {
            try ownRecord(core, view, node, .text_shadow);
            hands = true;
        }
        if (applyKeyframes(table, tape, key, keyframed, table.now)) noteMoved(table, view, node).reshaped = true;
    }
    if (hands) try handShadows(core, view, node);
}

/// Steps the transition at `at`, which runs, of one of `inherited`. Its
/// element goes back to what it inherits once the motion is over, but for as
/// long as one around it moves the same.
noinline fn stepInherited(core: *Core, at: u32) Allocator.Error!void {
    const table = &core.scene.animations;
    const key = table.entries.keys()[at];
    const entry = &table.entries.values()[at];
    const moving = entry.value.property;
    const running = &moving.running.?;
    const is_done = running.isDone(table.now);
    entry.is_restored = false;
    const hands_color = moving.has_views and !isHeld(table, key.element, .initOne(.color));
    try moveInherited(core, moving.view, moving.node, key.property, if (is_done) moving.target else moving.during(running, table.outputs.at(&running.run, table.now)), if (hands_color) .step else null);
    if (is_done and !isInsideMoving(core, moving.view, moving.node, key.property)) {
        moving.running = null;
        if (handed_down.contains(key.property)) unmove(&core.views.items(.tape)[moving.view], moving.node, key.property);
        if (key.property == .text_shadow) try handShadows(core, moving.view, moving.node);
    }
    if (table.holding + table.hidden != 0) if (animationOf(table, key.element) != null) try holdOver(core, moving.view, moving.node);
    if (moving.running == null) table.follow(at);
}

/// Shows what `keyframed`, of the element with key `element`, gives each
/// property now, and notes where that leaves it. Only with `inherits` may it set
/// one of `inherited`.
inline fn stepKeyframes(core: *Core, element: Tape.Key, keyframed: *Keyframed, comptime inherits: bool) Allocator.Error!void {
    const table = &core.scene.animations;
    const now = table.now;
    var properties = keyframed.sets.iterator();
    while (properties.next()) |property| {
        // `shownOf` samples the transform at the same clock, and the plane takes
        // it with the individual transforms, as `movePlane` moves them.
        if (property == .transform) {
            noteMoved(table, keyframed.view, keyframed.node).plane = true;
            continue;
        }
        const tape = &core.views.items(.tape)[keyframed.view];
        const shown = stacked(table, tape, element, property, keyframed.base[@backingInt(property)], now);
        // Those that begin now found nothing to hand a color to before.
        const giver: ?text_color.Giver = if (!keyframed.has_views) null else if (keyframed.applied) .step else .begin;
        if (inherits and inherited.contains(property)) try moveInherited(core, keyframed.view, keyframed.node, property, shown, giver) else move(core, keyframed.view, keyframed.node, property, shown);
    }
    const phase = keyframed.timing.phaseOf(keyframed.elapsed(now));
    keyframed.applied = keyframed.timing.applies(phase);
    keyframed.is_held = keyframed.timeline == null and phase == .after;
}

/// Steps the keyframes at `at`, which set one of `inherited`. Once they apply
/// no more, their element goes back to what it inherits.
noinline fn stepInheritedKeyframes(core: *Core, at: u32) Allocator.Error!void {
    const table = &core.scene.animations;
    const element = table.entries.keys()[at].element;
    const keyframed = table.entries.values()[at].value.keyframes;
    try stepKeyframes(core, element, keyframed, true);
    const handed = keyframed.sets.intersectWith(handed_down);
    // One that applies a value stays active.
    if (!keyframed.applied) {
        table.follow(at);
        var each = handed.iterator();
        while (each.next()) |property| {
            const transition = table.entries.getPtr(.{ .element = element, .property = property });
            if (transition == null or transition.?.value.property.running == null) unmove(&core.views.items(.tape)[keyframed.view], keyframed.node, property);
        }
    }
    if (handed.contains(.text_shadow)) try handShadows(core, keyframed.view, keyframed.node);
    if (!keyframed.applied and keyframed.sets.contains(.color)) if (text_color.around(core, keyframed.view, keyframed.node)) |color| {
        try moveInherited(core, keyframed.view, keyframed.node, .color, colorShown(color), if (keyframed.has_views) .step else null);
    };
}

/// Writes `shown` as `property` of element `node` of the view at row
/// `view`, and notes what that asks of the frame.
inline fn move(core: *Core, view: u32, node: u32, property: Property, shown: Shown) void {
    const reshaped = write(&core.scene.animations, &core.views.items(.tape)[view], node, property, shown);
    const element = noteMoved(&core.scene.animations, view, node);
    element.ask(property);
    if (reshaped) element.reshaped = true;
}

/// `move` for one of `inherited`. With `giver` a color goes to the views mounted
/// inside too, and to what a sheet draws in `currentcolor`.
noinline fn moveInherited(core: *Core, view: u32, node: u32, property: Property, shown: Shown, giver: ?text_color.Giver) Allocator.Error!void {
    // Keyframes that a delay held back took the entry of an element that only
    // inherits.
    if (property == .text_shadow) try ownRecord(core, view, node, property);
    const reshaped = write(&core.scene.animations, &core.views.items(.tape)[view], node, property, shown);
    switch (property) {
        // It shows nothing, so the pointer looks again and nothing paints.
        .pointer_events => if (reshaped) {
            core.is_stale = true;
            return;
        },
        .text_shadow => try handShadows(core, view, node),
        .color => if (giver) |how| if (text_color.colorIn(shown)) |color| try text_color.hand(core, view, node, color, how),
        else => {},
    }
    const element = noteMoved(&core.scene.animations, view, node);
    element.ask(property);
    if (reshaped) element.reshaped = true;
}

/// Hands the text shadows that element `node` of the view at row `view` shows
/// to the views mounted inside it, and paints again each that had others.
noinline fn handShadows(core: *Core, view: u32, node: u32) Allocator.Error!void {
    const views = core.views.slice();
    const tape = &views.items(.tape)[view];
    if (tape.text_shadows == null) return;
    const end = tape.nodes.items(.end)[node];
    for (views.items(.children)[view].items) |child| {
        const slot = views.items(.slot)[child];
        if (slot < node or slot >= end) continue;
        const inner = views.items(.tape)[child].text_shadows orelse continue;
        const handed = text_shadow.Declared.handedBy(tape, slot);
        // A list that moves is written in place.
        if (handed.moved != .list and handed.eql(inner.handed)) continue;
        inner.handed = handed;
        try repaint(core, child);
        try handShadows(core, child, 0);
    }
}

/// The note of element `node` of the view at row `view` among the elements
/// the step under way moved, added when it has none. `step` made room for one
/// from each active entry.
inline fn noteMoved(table: *Table, view: u32, node: u32) *Moved {
    const items = table.moved.items;
    // The entries of one element are taken in together and lie side by side,
    // so the last element noted is the one to look at. An element noted twice
    // is rewritten twice, which changes nothing.
    if (items.len != 0) {
        const last = &items[items.len - 1];
        if (last.view == view and last.node == node) return last;
    }
    const added = table.moved.addOneAssumeCapacity();
    added.* = .{ .view = view, .node = node };
    return added;
}

/// Gives the planes of each view in which an origin moved the origins of now,
/// and returns the segment of the last, which waits for `scene.sortPlanes`.
/// `last` is one that waits for it already. Out of line, as few motions move
/// one.
noinline fn moveOrigins(core: *Core, last: u32) Allocator.Error!u32 {
    const views = core.views.slice();
    var moved = last;
    var row: ?u32 = null;
    for (core.scene.animations.moved.items) |element| {
        if (!element.origin or element.view == row) continue;
        row = element.view;
        const segment = views.items(.segment)[element.view];
        if (moved != segment) try scene.sortPlanes(&core.scene, moved);
        moved = segment;
        scene.setOrigins(&core.scene, segment, &views.items(.tape)[element.view]);
    }
    return moved;
}

/// Draws the plane of `element` where it shows now, its individual
/// transforms and its transform as they move, and returns the segment of
/// its view, or null when the last paint left it no plane.
fn movePlane(core: *Core, element: Moved) ?u32 {
    const views = core.views.slice();
    const tape = &views.items(.tape)[element.view];
    const found = tape.transformOf(element.node) orelse return null;
    const declared = &tape.declaredTransforms()[found];
    const segment = views.items(.segment)[element.view];
    const table = &core.scene.animations;
    // A step that moves the transform alone draws the plane with these.
    if (declared.transition != null) {
        if (table.entries.getPtr(.{ .element = tape.nodes.items(.key)[element.node], .property = .transform })) |entry|
            entry.value.transform.pre = if (declared.individual.isSet()) individualMatrix(tape, declared) else .identity;
    }
    const matrix = shownOf(table, tape, declared);
    if (!scene.setPlane(&core.scene, segment, declared.plane, matrix, false)) return null;
    // Few planes glide, so the others only have the flag cleared.
    if (isGliding(table, tape, declared, matrix)) _ = scene.setPlane(&core.scene, segment, declared.plane, matrix, true);
    return segment;
}

/// Rewrites the records of `element` to what its columns hold, with the
/// looks over what does not move, as `looks.apply` does, and the records
/// that take its color or its opacity, and adds where they show to the
/// damage. Returns false when it cannot, and the element is painted again
/// instead.
noinline fn rewrite(core: *Core, element: Moved) bool {
    if (element.reshaped) return false;
    if (element.recolor and !recolorInside(core, element.view, element.node + 1, element.node)) return false;
    if (!element.own) return true;
    const index = core.views.items(.segment)[element.view];
    const segment = &core.scene.segments.items[index];
    const was = segment.generation;
    var own: ?Own = null;
    const is_rewritten = rewriteRecords(core, element, &own);
    if (!core.scene.has_damage or segment.generation == was or index >= core.scene.drawn.items.len) return is_rewritten;
    const drawn = &core.scene.drawn.items[index];
    // `compose` compares a painted segment with what was drawn.
    if (drawn.state != .composed) {
        core.scene.damageMounted(index);
        return is_rewritten;
    }
    if (own) |records| {
        damageOwn(&core.scene, index, records);
        if (records.fades) damageInside(core, element.view, element.node + 1, element.node, true);
    } else {
        core.scene.damageRect(drawn.covered);
    }
    drawn.generation +%= segment.generation -% was;
    return is_rewritten;
}

/// Has the view of `element`, whose records `rewrite` could not write, paint
/// again, after a layout where a filter came or went.
noinline fn repaintMoved(core: *Core, element: Moved) Allocator.Error!void {
    if (try moveFilter(core, element.view, element.node)) return relayout(core, element.view);
    try repaint(core, element.view);
}

/// Rewrites the records of the texts and icons from element `first` to the end
/// of element `node` of the view at row `view` that take their color from it or
/// from around it, and adds where they show to the damage. Returns false when
/// only a paint of the view shows the color of all of them.
pub noinline fn recolorInside(core: *Core, view: u32, first: u32, node: u32) bool {
    const index = core.views.items(.segment)[view];
    const segment = &core.scene.segments.items[index];
    const was = segment.generation;
    const recolored = recolorTexts(core, view, first, node);
    if (!recolored.is_changed or !core.scene.has_damage or index >= core.scene.drawn.items.len) return !recolored.is_held;
    const drawn = &core.scene.drawn.items[index];
    // `compose` compares a painted segment with what was drawn.
    if (drawn.state != .composed) {
        core.scene.damageMounted(index);
        return !recolored.is_held;
    }
    damageInside(core, view, first, node, false);
    drawn.generation +%= segment.generation -% was;
    return !recolored.is_held;
}

/// Adds to the damage where the texts and the icons from element `first` to
/// the end of element `node` of the view at row `view` show that take their
/// color from it or from around it, with the lines and the shadows of those
/// texts. With `fades` it adds all that `looks.fadeInside` rewrites.
pub noinline fn damageInside(core: *Core, view: u32, first: u32, node: u32, fades: bool) void {
    const views = core.views.slice();
    const tape = &views.items(.tape)[view];
    const nodes = tape.nodes.slice();
    const end = nodes.items(.end)[node];
    var shown: Damaged = .{ .target = &core.scene, .index = views.items(.segment)[view] };
    const source = if (fades) std.math.maxInt(u32) else node;
    for (first..end) |n| {
        const payload = nodes.items(.payload)[n];
        switch (nodes.items(.kind)[n]) {
            .slot => {},
            .box => if (fades) if (tape.targetOf(@intCast(n))) |found| {
                // A look may have rewritten a record on each line of the box.
                if (tape.targets.items[found].flags.hasAny(.looks)) return core.scene.damageRect(core.scene.drawn.items[shown.index].covered);
            },
            .text => {
                const run = tape.texts.items[payload];
                if (run.color_source <= source) shown.add(run.first_record, run.end_record);
            },
            .icon => {
                const drawn = tape.icons.items[payload];
                if (drawn.color_source <= source and drawn.record != Tape.Target.no_record) shown.add(drawn.record, drawn.record + 1);
            },
        }
    }
    const isInside = struct {
        fn isInside(of: *const Tape, text: u32, from: u32, to: u32, of_source: u32) bool {
            return text >= from and text < to and of.texts.items[of.nodes.items(.payload)[text]].color_source <= of_source and !scene.isHeld(of, text);
        }
    }.isInside;
    if (tape.decorations != null) for (text_decoration.drawnOf(tape)) |drawn| {
        // The lines of a first line are in the color of the paragraph's anchor.
        const text = switch (drawn.by) {
            .first_line => |paragraph| paragraph + 1,
            .decor, .first_letter => drawn.text,
        };
        // An element draws them in its own color, whatever that of the text is.
        const line_source = if (drawn.by == .decor) std.math.maxInt(u32) else source;
        if (isInside(tape, text, first, end, line_source)) shown.add(drawn.first, drawn.end);
    };
    if (tape.text_shadows) |declared| for (declared.drawn.items) |drawn| {
        if (isInside(tape, drawn.text, first, end, source)) shown.add(drawn.first, drawn.end);
    };
    if (shown.rect) |rect| core.scene.damageRect(rect);
}

/// The rectangle around where records of segment `index` show.
const Damaged = struct {
    target: *const scene.Scene,
    index: u32,
    rect: ?geometry.Rect = null,

    fn add(damaged: *Damaged, first: u32, end: u32) void {
        // A plane keeps the records of what it holds in a segment of its own.
        if (first >= end or end > damaged.target.segments.items[damaged.index].records.items.len) return;
        const rect = scene.shownRecords(damaged.target, damaged.index, first, end);
        if (rect.w <= 0 or rect.h <= 0) return;
        damaged.rect = if (damaged.rect) |held| scene.hull(held, rect) else rect;
    }
};

/// The records of one element in its view's segment: its own, and that of
/// its shadow when it has one. `fades` says whether its opacity rewrote what is
/// inside it too.
const Own = struct { first: u32, len: u32, fades: bool };

/// Adds to the damage where `records` of segment `index` show, and grows
/// what the segment covers by them, since a shadow may reach out of it.
fn damageOwn(target: *scene.Scene, index: u32, records: Own) void {
    const segment = &target.segments.items[index];
    const drawn = &target.drawn.items[index];
    const end = @min(records.first + records.len, segment.records.items.len);
    for (records.first..end) |record| {
        const rect = scene.shownComposed(target, index, @intCast(record));
        target.damageRect(rect);
        if (records.len == 1 or rect.w == 0 or rect.h == 0) continue;
        segment.bounds = scene.hull(segment.bounds, scene.drawnRect(segment.records.items[record]));
        drawn.covered = scene.hull(drawn.covered, rect);
    }
}

/// Rewrites the records of `element` and those its opacity fades. Sets `own`
/// to the records of the element when it rewrote no other of the element.
fn rewriteRecords(core: *Core, element: Moved, own: *?Own) bool {
    const views = core.views.slice();
    const tape = &views.items(.tape)[element.view];
    const index = views.items(.segment)[element.view];
    const segment = &core.scene.segments.items[index];
    const was = segment.generation;
    var fades = false;
    // The decor whose opacity fades each part of the element apart.
    var apart: u32 = Tape.Decor.none;
    if (element.opacity) {
        const faded = tape.decorOf(element.node) orelse return false;
        const decor = &tape.decors.items[faded];
        if (decor.opened == Tape.Decor.none or decor.opened == Tape.Decor.apart) {
            // It is a stacking context from the first step on to the last.
            if ((decor.opened == Tape.Decor.none) != (decor.opacity == 1) and scene.mounted_reach.mayReorder(core, element.view, element.node)) return false;
            apart = faded;
        } else {
            // An opaque element needs no group, which a paint takes away.
            if (decor.opacity == 1) return false;
            if (!scene.fadeGroup(&core.scene, index, decor, alphaAround(tape, faded) * decor.opacity)) return false;
            if (!element.look) return true;
        }
    }
    const found = tape.targetOf(element.node) orelse return false;
    const target = &tape.targets.items[found];
    if (target.record == Tape.Target.no_record) return !element.recolor and !element.opacity and repaintHeld(core, element.view, @intCast(found)) != null;
    // A part of a table paints its background in a record for each cell.
    if (scene.tablePieces(tape, element.node) != null) return false;
    const nodes = tape.nodes.slice();
    if (apart != Tape.Decor.none) {
        if (nodes.items(.kind)[element.node] != .box) return false;
        const decor = &tape.decors.items[apart];
        const records = segment.records.items;
        if (decor.opened == Tape.Decor.none or
            (element.look and (target.record >= records.len or scene.fade.mayMeet(decor, &nodes.items(.paint)[element.node], &records[target.record]))))
        {
            if (scene.fade.isWhole(tape, decor)) return false;
            decor.opened = Tape.Decor.apart;
        }
        decor.alpha = alphaAround(tape, apart) * decor.opacity;
        target.alpha = decor.alpha;
        // What is inside fades with it, as a group of its own would, where
        // paint left a note of where each record is.
        if (nodes.items(.end)[element.node] != element.node + 1) {
            if (!looks.fadeInside(core, element.view, element.node)) return false;
            fades = segment.generation != was;
        }
    }
    const key = nodes.items(.key)[element.node];
    const shown = paintOf(core, tape, element.node, target.*, looks.stateOf(core, key));
    if (shown.decor.shadow) |shadow| {
        if (core.scene.holdsBounds(index) and !scene.holdShadow(&core.scene, index, tape, element.node, shadow)) return false;
    }
    if (looks.repaintParts(tape, segment, target, target.record, shown.paint, &shown.decor) != null) return segment.effect_looks.items.len == 0 or !recolorsPast(core, element.view, element.node);
    if (segment.effect_looks.items.len == 0) {
        const has_shadow = shown.decor.shadow != null;
        own.* = .{ .first = target.record, .len = 1 + @as(u32, @intFromBool(has_shadow)), .fades = fades };
        // A shadow may reach less far than it did.
        if (has_shadow and core.scene.has_damage and index < core.scene.drawn.items.len) damageOwn(&core.scene, index, own.*.?);
    } else if (recolorsPast(core, element.view, element.node)) return false;
    _ = scene.repaint(segment, target.record, nodes.items(.rect)[element.node], shown.paint, shown.decor.shadow, shown.decor.gradient, target.alpha);
    return true;
}

/// `scene.recolorsPast` for the colors that element `node` of the view at row
/// `view` shows now. Out of line, and it finds the element again, so that
/// `rewriteRecords` keeps what it holds of it in registers.
noinline fn recolorsPast(core: *Core, view: u32, node: u32) bool {
    @branchHint(.cold);
    const views = core.views.slice();
    const tape = &views.items(.tape)[view];
    const effect = &tape.decors.items[tape.decorOf(node) orelse return false].effect;
    if (effect.backgrounds.len == 0) return false;
    const target = tape.targets.items[tape.targetOf(node).?];
    const shown = paintOf(core, tape, node, target, looks.stateOf(core, tape.nodes.items(.key)[node]));
    const segment = &core.scene.segments.items[views.items(.segment)[view]];
    return scene.recolorsPast(segment, target.record, tape, node, &shown.paint, shown.decor.shadow);
}

/// What the elements around the element of decor `index` of `tape` fade it by,
/// up to the innermost that fades as one picture.
fn alphaAround(tape: *const Tape, index: u32) f32 {
    const Order = struct {
        fn node(n: u32, decor: Tape.Decor) std.math.Order {
            return std.math.order(n, decor.node);
        }
    };
    const parents = tape.nodes.items(.parent);
    var at = tape.decors.items[index].node;
    // The elements around one come before it, and so do their decors.
    var around = tape.decors.items[0..index];
    while (around.len != 0 and parents[at] != at) {
        at = parents[at];
        const found = std.sort.lowerBound(Tape.Decor, around, at, Order.node);
        if (found != around.len and around[found].node == at and around[found].opacity != 1) return around[found].alpha;
        around = around[0..found];
    }
    return 1;
}

/// Repaints target `found` of the view at row `view`, whose record a plane
/// of CSS's 3D space holds, or a segment its view hands to the view around
/// it, as `looks.applyHeld` does. Returns whether that changed the record,
/// or null where only a paint shows the element: neither holds it, its colors
/// reach past its box, or its shadow moved, which may leave the box that paint
/// measured for its context.
noinline fn repaintHeld(core: *Core, view: u32, found: u32) ?bool {
    @branchHint(.cold);
    const views = core.views.slice();
    const tape = &views.items(.tape)[view];
    const index = views.items(.segment)[view];
    const held, const record = scene.heldLook(&core.scene, index, found) orelse return null;
    const target = tape.targets.items[found];
    const shown = paintOf(core, tape, target.node, target, looks.stateOf(core, tape.nodes.items(.key)[target.node]));
    const segment = &core.scene.segments.items[held];
    if (scene.recolorsPast(segment, record, tape, target.node, &shown.paint, shown.decor.shadow)) return null;
    if (looks.repaintParts(tape, segment, &tape.targets.items[found], record, shown.paint, &shown.decor)) |is_changed| {
        if (is_changed) scene.damageHeld(&core.scene, index, held, null);
        return if (shown.decor.shadow == null) is_changed else null;
    }
    const before = scene.drawnRect(segment.records.items[record]);
    const is_changed = scene.repaint(segment, record, tape.nodes.items(.rect)[target.node], shown.paint, shown.decor.shadow, shown.decor.gradient, target.alpha);
    if (is_changed) scene.damageHeld(&core.scene, index, held, record);
    return if (std.meta.eql(before, scene.drawnRect(segment.records.items[record]))) is_changed else null;
}

/// What an element paints: its columns, with the looks of `target` in
/// `state` over each field that no transition or animation moves.
const Painted = struct { paint: Tape.Paint, decor: looks.DecorLook };

fn paintOf(core: *const Core, tape: *const Tape, node: u32, target: Tape.Target, state: looks.State) Painted {
    const table = &core.scene.animations;
    const own = tape.nodes.items(.paint)[node];
    const own_decor: looks.DecorLook = .of(tape, node);
    // An element with no look paints what its columns hold.
    if (!target.flags.hasAny(.{ .hover = true, .active = true, .focus = true })) return .{ .paint = own, .decor = own_decor };
    var paint = looks.resolve(own, target, state);
    var decor = looks.resolveDecor(own_decor, target, state);
    const key = tape.nodes.items(.key)[node];
    if (hidesLook(table, key, .background)) paint.background = own.background;
    if (hidesLook(table, key, .border_color)) paint.border_color = own.border_color;
    if (hidesLook(table, key, .shadow)) decor.shadow = own_decor.shadow;
    return .{ .paint = paint, .decor = decor };
}

/// Whether a transition or an animation of the element with `key` moves
/// `property`.
fn isAnimated(table: *const Table, key: Tape.Key, property: Property) bool {
    if (table.hasTransition(key, property)) return true;
    var index: u8 = 1;
    while (table.entries.getPtr(.{ .element = key, .property = .transform, .animation = index })) |entry| : (index +%= 1) {
        if (entry.value != .keyframes) return false;
        if (entry.value.keyframes.keyframes.sets(property)) return true;
    }
    return false;
}

/// Whether an animation of the element with `key` that applies now moves or
/// holds one of `properties`, and so shows it over the element's looks
/// (css-cascade-5 §cascade-sort).
///
/// In line, so that a window without animations tests one count for it.
pub inline fn isHeld(table: *const Table, key: Tape.Key, properties: Property.Set) bool {
    return table.keyframed != 0 and isHeldOf(table, key, properties);
}

noinline fn isHeldOf(table: *const Table, key: Tape.Key, properties: Property.Set) bool {
    var index: u8 = 1;
    while (table.entries.getPtr(.{ .element = key, .property = .transform, .animation = index })) |entry| : (index +%= 1) {
        if (entry.value != .keyframes) return false;
        const keyframed = entry.value.keyframes;
        if (keyframed.applied and keyframed.sets.intersectWith(properties).count() != 0) return true;
    }
    return false;
}

/// Whether a transition or an animation shows `property` of the element with
/// `key`, so that no look does.
fn hidesLook(table: *const Table, key: Tape.Key, property: Property) bool {
    return table.hasTransition(key, property) or isHeld(table, key, .initOne(property));
}

/// What `recolorTexts` did.
pub const Recolored = struct {
    /// Whether a record of the view's segment changed.
    is_changed: bool,
    /// Whether a plane or what the view hands to the one around it holds a
    /// text or an icon, which keeps the color it was painted in.
    is_held: bool,
};

/// Gives the glyph records of the texts and icons from element `first` to the
/// end of element `node` of the view at row `view` that take their color from
/// it or from around it the color their runs hold, as `looks` colors them.
pub fn recolorTexts(core: *Core, view: u32, first: u32, node: u32) Recolored {
    const views = core.views.slice();
    const tape = &views.items(.tape)[view];
    const index = views.items(.segment)[view];
    const segment = &core.scene.segments.items[index];
    const records = segment.records.items;
    const nodes = tape.nodes.slice();
    const casts = tape.text_shadows != null;
    var changed = false;
    // Paint forgets where the records are that it wrote elsewhere, and those
    // of what it passed over.
    var is_lost = false;
    for (first..nodes.items(.end)[node]) |n| {
        const payload = nodes.items(.payload)[n];
        switch (nodes.items(.kind)[n]) {
            .box, .slot => {},
            .text => {
                const run = tape.texts.items[payload];
                if (run.color_source > node) continue;
                is_lost = is_lost or run.end_record == 0 or run.end_record & Tape.Text.held_flag != 0;
                changed = looks.recolorText(tape, records, n, run.color, looks.alphaOf(tape, n)) or changed;
                if (casts) changed = text_shadow.recolor(tape, records, @intCast(n), run.color, looks.alphaOf(tape, n)) or changed;
            },
            .icon => {
                const drawn = tape.icons.items[payload];
                if (drawn.color_source > node) continue;
                if (drawn.record & Tape.Text.held_flag != 0) {
                    is_lost = true;
                    continue;
                }
                changed = looks.recolor(records, drawn.record, drawn.record + 1, drawn.color, looks.alphaOf(tape, n)) or changed;
            },
        }
    }
    if (tape.decorations != null) changed = recolorLines(tape, records, node, &is_lost) or changed;
    if (changed) segment.generation +%= 1;
    return .{ .is_changed = changed, .is_held = is_lost and scene.holdsElsewhere(&core.scene, index) };
}

/// Gives the lines in `currentcolor` that element `node` and those inside
/// it drew across a text that takes its color from around it that text's
/// color, and returns whether a record changed. Sets `is_lost` where the lines
/// are in another segment. Out of line, as few tapes decorate a text.
noinline fn recolorLines(tape: *const Tape, records: []scene.Record, node: u32, is_lost: *bool) bool {
    const nodes = tape.nodes.slice();
    const end = nodes.items(.end)[node];
    var changed = false;
    for (text_decoration.drawnOf(tape)) |*drawn| {
        const element = switch (drawn.by) {
            .decor => |decor| tape.decors.items[decor].node,
            // `looks.recolorText` recolors them.
            .first_line, .first_letter => continue,
        };
        if (element < node or element >= end) continue;
        const run = tape.texts.items[nodes.items(.payload)[drawn.text]];
        if (run.color_source > node) continue;
        if (scene.isHeld(tape, drawn.text)) {
            is_lost.* = true;
            continue;
        }
        changed = drawn.recolor(records, run.color, looks.alphaOf(tape, drawn.text)) or changed;
    }
    return changed;
}

/// The properties a look sets, which `restate` moves.
const look_properties: Property.Set = .initMany(&.{ .background, .border_color, .shadow, .color });

/// Whether a transition or an animation moves a property that a look of the
/// element with `key` sets, so that `looks.apply` hands the look to
/// `restate`, as it does for an element whose body declared a transition. An
/// element that a sheet gives a motion has no flag that says so.
///
/// In line, so that a window in which nothing moves tests one count for it
/// and no look pays for a call.
pub inline fn movesLook(table: *const Table, key: Tape.Key) bool {
    if (table.entries.count() == 0) return false;
    var each = table.properties.intersectWith(look_properties).iterator();
    while (each.next()) |property| {
        if (table.entries.contains(.{ .element = key, .property = property })) return true;
    }
    return isHeld(table, key, look_properties);
}

/// Takes in what the pointer and the keyboard now do to the element `at`
/// names: each property that a look sets and a transition moves goes on
/// toward what it shows in `state`. Returns whether a record changed.
pub fn restate(core: *Core, at: hit.Hit, state: looks.State) bool {
    const table = &core.scene.animations;
    const tape = &core.views.items(.tape)[at.view];
    const target = &tape.targets.items[at.target];
    const node = target.node;
    const key = tape.nodes.items(.key)[node];
    var has_color = false;
    if (target.flags.hasAny(.{ .hover = true, .active = true, .focus = true })) {
        var is_moved = false;
        var each = table.properties.intersectWith(look_properties).iterator();
        while (each.next()) |property| {
            const index = table.entries.getIndex(.{ .element = key, .property = property }) orelse continue;
            const entry = &table.entries.values()[index];
            const moving = entry.value.property;
            has_color = has_color or property == .color;
            const after = lookOver(table, tape, node, target.*, state, property, moving.declared);
            if (moving.target.eql(after)) continue;
            if (moving.stored == null) restart(moving, after, table.now) else sendHeld(table, core.gpa, key, property, moving, after, table.now, .{}) catch |err| switch (err) {
                // Colors hold no function, and the lists of theirs have room.
                error.OutOfMemory => unreachable,
            };
            _ = write(table, tape, node, property, moving.at(table.now));
            entry.is_restored = false;
            table.follow(index);
            is_moved = true;
        }
        if (is_moved) count(table);
    }
    // A look's color colored the texts where it goes, and they show where
    // the transition has them.
    const recolored = has_color and recolorTexts(core, at.view, node + 1, node).is_changed;
    if (has_color) handLook(core, at.view, node);
    if (target.record == Tape.Target.no_record) return (repaintHeld(core, at.view, at.target) orelse false) or recolored;
    const shown = paintOf(core, tape, node, target.*, state);
    const segment = &core.scene.segments.items[core.views.items(.segment)[at.view]];
    if (looks.repaintParts(tape, segment, target, target.record, shown.paint, &shown.decor)) |changed| {
        core.relit.has_parts = true;
        return changed or recolored;
    }
    return scene.repaint(segment, target.record, tape.nodes.items(.rect)[node], shown.paint, shown.decor.shadow, shown.decor.gradient, target.alpha) or recolored;
}

/// Hands on the color that a transition or keyframes show on element `node` of
/// the view at row `view`, over what its look gave the views inside.
fn handLook(core: *Core, view: u32, node: u32) void {
    if (!text_color.hasViews(core, view, node)) return;
    const table = &core.scene.animations;
    const tape = &core.views.items(.tape)[view];
    const key = tape.nodes.items(.key)[node];
    const color = text_color.movedOf(table, tape, key) orelse return;
    table.entries.getPtr(.{ .element = key, .property = .color }).?.value.property.has_views = true;
    table.hands_color = true;
    text_color.hand(core, view, node, color, .look) catch |err| switch (err) {
        // A look hands with no memory of its own.
        error.OutOfMemory => unreachable,
    };
}

/// The value of `property` that an element which declared `declared` shows
/// in the state of the pointer and the keyboard now, as the looks of its
/// target set it. CSS takes a change of state as a change of style, which
/// starts a transition (css-transitions-1 §3).
///
/// In line, for the take-in of each element that moves something.
inline fn afterChange(core: *const Core, tape: *const Tape, node: u32, key: Tape.Key, property: Property, declared: Shown) Shown {
    const found = tape.targetOf(node) orelse return declared;
    const target = tape.targets.items[found];
    if (!target.flags.hasAny(.{ .hover = true, .active = true, .focus = true })) return declared;
    return lookOver(&core.scene.animations, tape, node, target, looks.stateOf(core, key), property, declared);
}

fn lookOver(table: *const Table, tape: *const Tape, node: u32, target: Tape.Target, state: looks.State, property: Property, declared: Shown) Shown {
    var paint = tape.nodes.items(.paint)[node];
    switch (property) {
        .background => {
            paint.background = colorOf(declared.vector, 0);
            return lookedColor(declared, paint.background, looks.resolve(paint, target, state).background);
        },
        .border_color => {
            // Sides in colors of their own keep them under a look.
            if (declared.class == .lengths) return declared;
            paint.border_color = colorOf(declared.vector, 0);
            return lookedColor(declared, paint.border_color, looks.resolve(paint, target, state).border_color);
        },
        .shadow => return lookOverShadow(table, tape, node, target, state, declared),
        .color => {
            if (declared.class == .discrete) return declared;
            return if (looks.colorOf(target, state)) |looked| colorShown(looked) else declared;
        },
        else => return declared,
    }
}

/// `declared`, which holds the color `own`, where no look puts another over it
/// than `looked`, or that one.
inline fn lookedColor(declared: Shown, own: Color, looked: Color) Shown {
    return if (std.meta.eql(own, looked)) declared else colorShown(looked);
}

/// `lookOver` for the shadows of an element, of which a look colors the first
/// and gives none to an element with none.
noinline fn lookOverShadow(table: *const Table, tape: *const Tape, node: u32, target: Tape.Target, state: looks.State, declared: Shown) Shown {
    if (declared.is_none) return declared;
    const items = declared.items();
    const looked = shadowShown(looks.resolveDecor(.{ .shadow = items.slice()[0].toShadow() }, target, state).shadow);
    if (declared.held.list == null) return looked;
    const list = listsOf(table, tape.nodes.items(.key)[node], .shadow).?.keep(.looked, items.slice());
    list.items[0] = looked.items().slice()[0];
    return shadowsShown(list);
}

/// Puts back in each element's columns what its body and its sheet gave it,
/// in place of the values that move, so that a restyle with no body reads what
/// was declared. A window that takes another sheet calls it before it
/// restyles.
pub fn restoreDeclared(core: *Core) void {
    for (0..core.views.len) |row| takeMotions(core, @intCast(row));
    const table = &core.scene.animations;
    for (table.active.items) |at| restore(core, at);
}

/// Takes back what `giveMotion` gave the elements of the view at row `row`.
fn takeMotions(core: *Core, row: u32) void {
    const tape = &core.views.items(.tape)[row];
    if (tape.transforms == null) return;
    for (sheetOf(core, row)) |*declared| takeMotion(tape, declared);
}

/// `restoreDeclared` for the view at row `row`, noted for the next take-in.
pub noinline fn restoreView(core: *Core, row: u32) Allocator.Error!void {
    const table = &core.scene.animations;
    const segment = core.views.items(.segment)[row];
    const held = table.heldOf(segment);
    takeMotions(core, row);
    if (held.transforms + held.others == 0) return;
    try note(table, core.gpa, row);
    for (table.active.items) |at| {
        if (table.entries.values()[at].segment == segment) restore(core, at);
    }
}

/// `restoreDeclared` for element `node` of the view at row `row`, noted for
/// the next take-in when it declares a transition or an animation.
pub noinline fn restoreElement(core: *Core, row: u32, node: u32) Allocator.Error!void {
    const table = &core.scene.animations;
    if (Motions.of(core, row, node).isNone()) return;
    try noteElement(core, row, node, false);
    const tape = &core.views.items(.tape)[row];
    const sheet = sheetOf(core, row);
    if (tape.transforms != null) if (std.sort.binarySearch(Declared, sheet, node, orderDeclared)) |found| takeMotion(tape, &sheet[found]);
    const key = tape.nodes.items(.key)[node];
    for (table.active.items) |at| {
        if (table.entries.keys()[at].element == key) restore(core, at);
    }
}

/// `restoreDeclared` for a restyle of a few elements, each of them noted for
/// the next take-in.
pub noinline fn restoreMoving(core: *Core) Allocator.Error!void {
    const table = &core.scene.animations;
    for (table.active.items) |at| {
        const entry = &table.entries.values()[at];
        if (entry.is_restored) continue;
        restore(core, at);
        const found = entry.value.place() orelse continue;
        if (tapeTakenIn(core, table.entries.keys()[at].element, found.view, found.node, found.renders) != null) try noteElement(core, found.view, found.node, false);
    }
}

/// Writes what its element declares for the active entry at `at`, once
/// between two take-ins.
fn restore(core: *Core, at: u32) void {
    const table = &core.scene.animations;
    const entry = &table.entries.values()[at];
    if (entry.is_restored) return;
    table.stats.restored += 1;
    const key = table.entries.keys()[at];
    switch (entry.value) {
        .transform, .unmoved => return,
        .property => |moving| if (tapeTakenIn(core, key.element, moving.view, moving.node, moving.renders)) |tape| {
            if (handed_down.contains(key.property)) unmove(tape, moving.node, key.property) else _ = write(table, tape, moving.node, key.property, moving.declared);
        },
        .keyframes => |keyframed| if (tapeTakenIn(core, key.element, keyframed.view, keyframed.node, keyframed.renders)) |tape| {
            var properties = keyframed.sets.iterator();
            while (properties.next()) |property| {
                if (property == .transform) continue;
                if (handed_down.contains(property)) unmove(tape, keyframed.node, property) else _ = write(table, tape, keyframed.node, property, keyframed.base[@backingInt(property)]);
            }
        },
    }
    entry.is_restored = true;
}

/// Puts back what element `node` of the view at row `row` declares of what its
/// motions move, which `showInked` takes away again.
pub noinline fn restoreOwn(core: *Core, row: u32, node: u32) void {
    const table = &core.scene.animations;
    const key = core.views.items(.tape)[row].nodes.items(.key)[node];
    for (table.active.items) |at| {
        if (table.entries.keys()[at].element == key) restore(core, at);
    }
}

/// Writes what the motions of element `node` of the view at row `row` show over
/// its `parts` that `ink` drew in `currentcolor`, and returns whether its records
/// no longer show it. A transition that only the color it inherits started ends
/// where it is, in the take-in that started it, as `currentcolor` computes to what
/// it did, and one at rest starts from what was drawn.
pub noinline fn showInked(core: *Core, row: u32, node: u32, parts: ink.Parts, when: ink.When) Allocator.Error!bool {
    const table = &core.scene.animations;
    if (table.entries.count() == 0) return false;
    const tape = &core.views.items(.tape)[row];
    const key = tape.nodes.items(.key)[node];
    const inked = inkedBy(parts);
    var is_reshaped = false;
    var each = table.properties.differenceWith(comptime handed_down.unionWith(.initMany(&.{ .transform, .color }))).iterator();
    while (each.next()) |property| {
        const at = table.entries.getIndex(.{ .element = key, .property = property }) orelse continue;
        const entry = &table.entries.values()[at];
        const moving = entry.value.property;
        if (inked.contains(property)) {
            var list: length_lists.List = undefined;
            var drawn = afterChange(core, tape, node, key, property, read(tape, node, property, &list));
            if (moving.target.isOklab() and drawn.class == .number) drawn = drawn.inOklab(moving.target.class);
            // What holds lists of its own starts from what it declares.
            const is_plain = !drawn.mayHold() and drawn.class != .discrete;
            if (when == .take_in) if (moving.running) |*running| {
                // A negative delay puts its start before now.
                const since = running.run.start.nanoseconds - table.now.nanoseconds;
                if (if (is_plain) since >= @min(0, moving.delay.nanoseconds) and moving.at(running.run.start).eql(drawn) else since >= 0) {
                    moving.running = null;
                    table.follow(at);
                }
            };
            if (moving.running == null) {
                if (!is_plain) continue;
                moving.settleAt(drawn);
            }
        } else if (moving.running == null or !entry.is_restored) continue;
        entry.is_restored = false;
        if (write(table, tape, node, property, moving.at(table.now))) is_reshaped = true;
    }
    var index: u8 = 1;
    while (table.entries.getPtr(.{ .element = key, .property = .transform, .animation = index })) |entry| : (index +%= 1) {
        if (entry.value != .keyframes) break;
        const keyframed = entry.value.keyframes;
        if (!entry.is_restored and keyframed.sets.intersectWith(inked).count() == 0) continue;
        entry.is_restored = false;
        if (applyKeyframes(table, tape, key, keyframed, table.now)) is_reshaped = true;
    }
    return is_reshaped;
}

/// What the sheet draws of element `node` of the view at row `row` in its
/// `color`, but for what a transition or keyframes of the element move by
/// themselves.
pub noinline fn ownInk(core: *const Core, row: u32, node: u32) ink.Parts {
    const styles = core.styles orelse return .empty;
    var parts = ink.ownParts(styles, core, row, node);
    if (parts.count() == 0) return parts;
    const motions: Motions = .of(core, row, node);
    var moved: Property.Set = .empty;
    var item = motions.animation;
    while (item) |found| : (item = found.next) moved.setUnion(found.keyframes.properties());
    // A change of `color` starts the transitions, and keyframes make none.
    if (!moved.contains(.color)) if (motions.transition) |list| {
        moved.setUnion(movedBy(list));
        // The cascade moves the lines in gaps with it.
        if (moved.contains(.color)) parts.remove(.gaps);
    };
    var each = parts.iterator();
    while (each.next()) |part| {
        if (inkedBy(.initOne(part)).intersectWith(moved).count() != 0) parts.remove(part);
    }
    return parts;
}

/// The colors that a transition moves of `parts`.
fn inkedBy(parts: ink.Parts) Property.Set {
    var set: Property.Set = .empty;
    if (parts.contains(.background)) set.insert(.background);
    if (parts.contains(.border)) set.insert(.border_color);
    if (parts.contains(.shadow)) set.insert(.shadow);
    if (parts.contains(.outline)) set.insert(.outline_color);
    if (parts.contains(.lines)) set.insert(.text_decoration_color);
    if (parts.contains(.filter)) set.insert(.filter);
    return set;
}

/// Whether a motion places the layers of the background of the element with
/// `key`, which then has a list of its own.
pub fn holdsLayers(table: *const Table, key: Tape.Key) bool {
    return holdsOneOf(table, key, comptime .initMany(&.{ .background_position_x, .background_position_y, .background_size }));
}

/// Whether a motion moves what the images of the element with `key` are held
/// with, which then has a copy of its own.
pub fn holdsImages(table: *const Table, key: Tape.Key) bool {
    return holdsOneOf(table, key, comptime .initMany(&.{ .radius, .border_shape, .object_position }));
}

fn holdsOneOf(table: *const Table, key: Tape.Key, properties: Property.Set) bool {
    if (table.stored.count() == 0) return false;
    var each = properties.iterator();
    return while (each.next()) |property| {
        if (table.stored.contains(.{ .element = key, .property = property })) break true;
    } else false;
}

/// Has the step under way show what `ink` drew of element `node` of the view at
/// row `view`.
pub fn noteInked(core: *Core, view: u32, node: u32, is_reshaped: bool) Allocator.Error!void {
    const table = &core.scene.animations;
    // `step` made room for the elements that its entries move.
    try table.moved.ensureUnusedCapacity(core.gpa, table.active.items.len + 1);
    const moved = noteMoved(table, view, node);
    moved.ask(.background);
    if (is_reshaped) moved.reshaped = true;
}

/// The tape that still holds the element `key` at `node` as a take-in found
/// it, or null when the body of its view ran since, which declared every
/// value anew, or when the view went.
pub fn tapeTakenIn(core: *Core, key: Tape.Key, view: u32, node: u32, renders: u32) ?*Tape {
    const views = core.views.slice();
    if (view >= views.len or views.items(.renders)[view] != renders) return null;
    const tape = &views.items(.tape)[view];
    const keys = tape.nodes.items(.key);
    return if (node < keys.len and keys[node] == key) tape else null;
}

/// Whether a transition or an animation is under way, so that the window
/// needs the next frame.
pub fn isRunning(table: *const Table) bool {
    return table.running != 0;
}

/// What a transition or an animation of an element did, which a view that
/// asked with `Ui.motionEvent` hears: the events of css-transitions-1 §6
/// and css-animations-1 §4.
pub const Event = struct {
    /// The element whose motion it is.
    element: Tape.Key,
    kind: Kind,
    motion: Motion,
    /// How long the motion had moved, its delay left out. At its start that
    /// is nothing, or what a negative delay skipped. At its end it is all
    /// its time, and at a cancel as far as the last frame showed it. It is
    /// always nothing for an animation that follows a timeline.
    elapsed: Io.Duration,

    pub const Kind = enum {
        /// Its delay is over, and it moves.
        start,
        /// It came to its end.
        end,
        /// It stopped before its end: its element declares it no longer,
        /// changed again on the way, or is gone.
        cancel,
    };

    pub const Motion = union(enum) {
        /// A transition of this property.
        transition: Property,
        /// An animation through the keyframes of this name, which the
        /// window keeps until the event pass ends.
        animation: []const u8,
    };
};

/// What a window keeps for the views that asked to hear of an element's
/// motions. Only a window where a view asked has one.
pub const Hearing = struct {
    /// Who asked, by the key of the element asked about, as
    /// `element_rect.Store` keeps its reads.
    listeners: std.array_hash_map.Auto(Tape.Key, Listener) = .empty,
    /// The motions under way at the last `tell`.
    heard: std.array_hash_map.Auto(Key, Heard) = .empty,
    /// The events of the `tell` under way and the names of their
    /// animations, kept for their capacity.
    queued: std.ArrayList(Queued) = .empty,
    names: std.ArrayList(u8) = .empty,
    /// How many times `tell` ran, which tells the motions it found from
    /// those that are gone.
    turn: u32 = 0,
    /// Whether a motion was under way at the last `keepTelling`, so that
    /// the frame after the last one ends tells of its end.
    was_moving: bool = false,

    /// One element that a body asked about.
    pub const Listener = struct {
        /// The view whose body asked, and that view's key, which tells it
        /// from a view that took the same row since.
        view: u32,
        view_key: Tape.Key,
        /// The view's `renders` when its body last asked.
        renders: u32,
    };

    /// What `tell` knew of one motion at the last frame.
    const Heard = struct {
        /// What tells it from the motion that follows it under the same
        /// key: of a transition when it starts to move, and of an animation
        /// the hash of its name.
        id: u64,
        /// Of a transition, when it ends on the window's clock.
        ends: Io.Timestamp,
        length: Io.Duration,
        /// How long it had moved at the last frame.
        ran: Io.Duration,
        skipped: Io.Duration,
        /// Whether its start was told.
        is_started: bool,
        /// The `turn` that last found it.
        turn: u32,
        /// An animation's name, which the window's allocator owns, since
        /// the sheet that held it may be gone when the animation is.
        name: []u8,
    };

    const Queued = struct {
        key: Key,
        kind: Event.Kind,
        elapsed: Io.Duration,
        /// Where its animation's name starts in `names`, and its length.
        name: u32,
        name_len: u32,
    };

    fn deinit(hearing: *Hearing, gpa: Allocator) void {
        for (hearing.heard.values()) |known| gpa.free(known.name);
        hearing.listeners.deinit(gpa);
        hearing.heard.deinit(gpa);
        hearing.queued.deinit(gpa);
        hearing.names.deinit(gpa);
        hearing.* = undefined;
    }

    fn queue(hearing: *Hearing, gpa: Allocator, key: Key, name: []const u8, kind: Event.Kind, elapsed: Io.Duration) Allocator.Error!void {
        const start = hearing.names.items.len;
        try hearing.names.appendSlice(gpa, name);
        try hearing.queued.append(gpa, .{ .key = key, .kind = kind, .elapsed = elapsed, .name = @intCast(start), .name_len = @intCast(name.len) });
    }

    /// Keeps `live` as the motion of `key`, in place of one it kept before,
    /// whose name the caller freed. With `tells`, queues its start when it
    /// moves already.
    fn know(hearing: *Hearing, gpa: Allocator, key: Key, live: Live, tells: bool) Allocator.Error!void {
        try hearing.heard.ensureUnusedCapacity(gpa, 1);
        if (tells and live.is_moving) try hearing.queue(gpa, key, live.name, .start, live.skipped);
        const name = try gpa.dupe(u8, live.name);
        hearing.heard.putAssumeCapacity(key, .{
            .id = live.id,
            .ends = live.ends,
            .length = live.length,
            .ran = live.ran,
            .skipped = live.skipped,
            .is_started = live.is_moving,
            .turn = hearing.turn,
            .name = name,
        });
    }

    /// Queues what `known` came to: its end, after its start when a frame
    /// came too late to tell that, or its cancel.
    fn finish(hearing: *Hearing, gpa: Allocator, key: Key, known: Heard, has_ended: bool) Allocator.Error!void {
        if (has_ended and !known.is_started) try hearing.queue(gpa, key, known.name, .start, known.skipped);
        try hearing.queue(gpa, key, known.name, if (has_ended) .end else .cancel, if (has_ended) known.length else known.ran);
    }
};

/// A motion that has not ended, as `tell` reads it from its entry.
const Live = struct {
    id: u64,
    /// Whether its delay is over.
    is_moving: bool,
    ends: Io.Timestamp,
    length: Io.Duration,
    ran: Io.Duration,
    /// What a negative delay skipped of it. A reversed transition, whose
    /// delay css-transitions-1 §3 shortens, reports the delay as declared,
    /// and a transition of the transform, which keeps no delay, reports
    /// nothing.
    skipped: Io.Duration,
    name: []const u8,
};

/// The motion of `entry` at `now`, or null when it rests or has ended.
fn liveOf(entry: *const Entry, now: Io.Timestamp) ?Live {
    const run: css.Run, const delay: Io.Duration = switch (entry.value) {
        .transform => |transform| .{ (transform.running orelse return null).run, .zero },
        .property => |moving| .{ (moving.running orelse return null).run, moving.delay },
        .keyframes => |keyframed| {
            const timing = keyframed.timing;
            const elapsed = keyframed.elapsed(now);
            const phase = timing.phaseOf(elapsed);
            if (phase == .after) return null;
            const active = timing.activeSeconds();
            // A timeline has no time to tell of.
            const length: Io.Duration = if (keyframed.timeline != null) .zero else if (std.math.isInf(active)) .max else .fromNanoseconds(std.math.lossyCast(i96, @round(active * std.time.ns_per_s)));
            return .{
                .id = keyframed.name,
                .is_moving = phase == .active,
                .ends = .zero,
                .length = length,
                .ran = within(elapsed.nanoseconds - timing.delay.nanoseconds, length),
                .skipped = within(-timing.delay.nanoseconds, length),
                .name = keyframed.keyframes.name,
            };
        },
        .unmoved => return null,
    };
    if (run.isDone(now)) return null;
    const moved = run.start.durationTo(now);
    return .{
        .id = @truncate(@as(u96, @bitCast(run.start.nanoseconds))),
        .is_moving = moved.nanoseconds >= 0,
        .ends = run.start.addDuration(run.duration),
        .length = run.duration,
        .ran = within(moved.nanoseconds, run.duration),
        .skipped = within(-delay.nanoseconds, run.duration),
        .name = "",
    };
}

/// `nanoseconds` as a duration from nothing to `whole`.
fn within(nanoseconds: i96, whole: Io.Duration) Io.Duration {
    return .fromNanoseconds(std.math.clamp(nanoseconds, 0, @max(whole.nanoseconds, 0)));
}

/// Notes that the body of the view at row `index` asks to hear of the
/// motions of the element `element`. The note stays while each render asks
/// again, and a motion under way when a body first asks is told from where it is.
pub fn listen(core: *Core, element: Tape.Key, index: u32) Allocator.Error!void {
    const table = &core.scene.animations;
    const gpa = core.gpa;
    const hearing = table.hearing orelse made: {
        const made = try gpa.create(Hearing);
        made.* = .{};
        table.hearing = made;
        break :made made;
    };
    const views = core.views.slice();
    const found = try hearing.listeners.getOrPut(gpa, element);
    found.value_ptr.* = .{ .view = index, .view_key = views.items(.key)[index], .renders = views.items(.renders)[index] };
    if (found.found_existing) return;
    core.after_paint.has_hearing = true;
    for (table.entries.keys(), table.entries.values()) |key, *entry| {
        if (key.element != element or hearing.heard.contains(key)) continue;
        try hearing.know(gpa, key, liveOf(entry, table.now) orelse continue, false);
    }
}

/// The window's own frame timer that runs `tell`.
pub const timer_id: Tape.Id = .named("motion events");

/// After the paint of each frame of a window where a view asked to hear of
/// motions: asks for the frame timer that runs `tell` while a motion is
/// under way, and once more after the last one ended.
pub fn keepTelling(core: *Core) Allocator.Error!void {
    const table = &core.scene.animations;
    const hearing = table.hearing orelse return;
    if (hearing.listeners.count() == 0 and hearing.heard.count() == 0) {
        core.after_paint.has_hearing = false;
        return;
    }
    const is_moving = table.running != 0;
    if (is_moving or hearing.was_moving) try timer.declareOwn(core, timer_id);
    hearing.was_moving = is_moving;
}

/// Tells the views that asked what the motions of their elements did since
/// the last frame, each start, end and cancel once, in an event pass where
/// `Ui.motionEvent` returns it. A motion that came and went between two
/// frames is never told. Out of line, as `drop` is.
pub noinline fn tell(core: *Core) Allocator.Error!void {
    const table = &core.scene.animations;
    const hearing = table.hearing orelse return;
    const gpa = core.gpa;
    const now = table.now;
    forget(core, hearing);
    hearing.turn +%= 1;
    hearing.queued.clearRetainingCapacity();
    hearing.names.clearRetainingCapacity();
    const keys = table.entries.keys();
    const values = table.entries.values();
    if (hearing.listeners.count() != 0) {
        var i: usize = 0;
        while (i < hearing.heard.count()) {
            const key = hearing.heard.keys()[i];
            const known = &hearing.heard.values()[i];
            i += 1;
            if (!hearing.listeners.contains(key.element)) continue;
            const entry = &values[table.entries.getIndex(key) orelse continue];
            const live = liveOf(entry, now);
            if (live) |found| if (found.id == known.id) {
                known.turn = hearing.turn;
                known.ends = found.ends;
                known.length = found.length;
                known.ran = found.ran;
                if (!known.is_started and found.is_moving) {
                    known.is_started = true;
                    try hearing.queue(gpa, key, known.name, .start, known.skipped);
                } else if (known.is_started and !found.is_moving) {
                    // It is before its start again (css-animations-2 §event-dispatch).
                    known.is_started = false;
                    try hearing.queue(gpa, key, known.name, .end, known.ran);
                }
                continue;
            };
            // The motion it knew is over. An animation that its element
            // still declares ended, and a transition did when its time is
            // up.
            const has_ended = switch (entry.value) {
                .keyframes => |keyframed| live == null and keyframed.name == known.id,
                .transform, .property, .unmoved => known.ends.nanoseconds <= now.nanoseconds,
            };
            try hearing.finish(gpa, key, known.*, has_ended);
            gpa.free(known.name);
            known.name = &.{};
            if (live) |found| {
                try hearing.know(gpa, key, found, true);
            } else {
                i -= 1;
                hearing.heard.swapRemoveAt(i);
            }
        }
        for (table.active.items) |active| {
            const key = keys[active];
            if (!hearing.listeners.contains(key.element) or hearing.heard.contains(key)) continue;
            try hearing.know(gpa, key, liveOf(&values[active], now) orelse continue, true);
        }
    }
    var at = hearing.heard.count();
    while (at != 0) {
        at -= 1;
        const known = hearing.heard.values()[at];
        if (known.turn == hearing.turn) continue;
        const key = hearing.heard.keys()[at];
        if (hearing.listeners.contains(key.element)) {
            try hearing.finish(gpa, key, known, key.animation == 0 and known.ends.nanoseconds <= now.nanoseconds);
        }
        gpa.free(known.name);
        hearing.heard.swapRemoveAt(at);
    }
    for (hearing.queued.items) |queued| {
        const listener = hearing.listeners.get(queued.key.element) orelse continue;
        const event: Event = .{
            .element = queued.key.element,
            .kind = queued.kind,
            .motion = if (queued.key.animation == 0)
                .{ .transition = queued.key.property }
            else
                .{ .animation = hearing.names.items[queued.name..][0..queued.name_len] },
            .elapsed = queued.elapsed,
        };
        try event_pass.run(core, listener.view, .{ .motion = &event });
    }
}

/// Forgets the listeners of views that are gone and those that the last
/// render of their view did not make.
fn forget(core: *const Core, hearing: *Hearing) void {
    const views = core.views.slice();
    var at = hearing.listeners.count();
    while (at != 0) {
        at -= 1;
        const listener = hearing.listeners.values()[at];
        const is_mounted = listener.view < views.len and views.items(.key)[listener.view] == listener.view_key and core.by_key.get(listener.view_key) == listener.view;
        if (is_mounted and listener.renders == views.items(.renders)[listener.view]) continue;
        hearing.listeners.swapRemoveAt(at);
    }
}

/// Marks view `row` and every view around it to lay out again, with no
/// size kept, as a sheet that restyles a view marks it, and runs no body.
fn relayout(core: *Core, row: u32) void {
    const views = core.views.slice();
    const dirty = views.items(.dirty);
    const parents = views.items(.parent);
    const nodes = &views.items(.tape)[row].nodes;
    if (nodes.len > 0) {
        const first = nodes.items(.layout)[0];
        dirty[row].takes_width = first.width == .grow or first.width == .percent;
        dirty[row].takes_height = first.height == .grow or first.height == .percent;
    }
    var at = row;
    while (true) {
        dirty[at].layout = true;
        dirty[at].has_content = false;
        dirty[at].has_measured = false;
        if (parents[at] == at) break;
        at = parents[at];
    }
}

/// Marks view `row` to paint again with no layout.
pub fn repaint(core: *Core, row: u32) Allocator.Error!void {
    const marks = &core.views.items(.dirty)[row];
    if (marks.paint) return;
    try core.repaint.ensureUnusedCapacity(core.gpa, 1);
    core.repaint.appendAssumeCapacity(row);
    marks.paint = true;
}

/// What the animations of a pseudo-element of a view transition give it
/// at one time: the properties that `view_transition.zig` moves a picture
/// or a group by. A pseudo-element is no element of a tape, so no column
/// holds these.
pub const PseudoValues = struct {
    opacity: f32 = 1,
    /// How far it moves from where it lies, in logical pixels, from
    /// `translate` and the translations of `transform`.
    translate: geometry.Point = .{},
    /// How much it grows about its center, from `scale` and the scales of
    /// `transform`.
    scale: geometry.Point = .{ .x = 1, .y = 1 },
    /// Its size, where a keyframe sets one in pixels.
    width: ?f32 = null,
    height: ?f32 = null,
};

/// What the animations from `list` on give a pseudo-element `elapsed`
/// after its transition started, over `base`, a later one over an earlier
/// (css-animations-1 §animation-name). A percentage is of `size`.
pub fn samplePseudo(list: ?*const style.Animation, elapsed: Io.Duration, base: PseudoValues, size: geometry.Size) PseudoValues {
    var values = base;
    var at: ?*const style.Animation = list;
    while (at) |item| : (at = item.next) {
        const progress = css.sample(.{
            .duration = item.duration,
            .delay = item.delay,
            .count = item.iterations,
            .direction = item.direction,
            .fill = item.fill,
        }, elapsed) orelse continue;
        values.opacity = pseudoNumbers(1, item, progress, .{values.opacity}, size, pseudoOpacity)[0];
        const moved = pseudoNumbers(4, item, progress, .{ 0, 0, 1, 1 }, size, pseudoTransform);
        const shifted = pseudoNumbers(2, item, progress, .{ 0, 0 }, size, pseudoTranslate);
        const grown = pseudoNumbers(2, item, progress, .{ 1, 1 }, size, pseudoScale);
        values.translate.x += moved[0] + shifted[0];
        values.translate.y += moved[1] + shifted[1];
        values.scale.x *= moved[2] * grown[0];
        values.scale.y *= moved[3] * grown[1];
        const sized = pseudoNumbers(2, item, progress, .{ values.width orelse size.w, values.height orelse size.h }, size, pseudoSize);
        if (item.keyframes.sets(.width)) values.width = sized[0];
        if (item.keyframes.sets(.height)) values.height = sized[1];
    }
    return values;
}

/// Whether every animation from `list` on has ended `elapsed` after its
/// transition started. One that repeats for ever never has.
pub fn isPseudoDone(list: ?*const style.Animation, elapsed: Io.Duration) bool {
    var at: ?*const style.Animation = list;
    while (at) |item| : (at = item.next) {
        const iterations: css.Iterations = .{ .duration = item.duration, .delay = item.delay, .count = item.iterations, .direction = item.direction, .fill = item.fill };
        if (iterations.phaseOf(elapsed) != .after) return false;
    }
    return true;
}

fn pseudoOpacity(frame: *const style.Keyframe, _: geometry.Size) ?[1]f32 {
    return .{frame.opacity orelse return null};
}

fn pseudoTransform(frame: *const style.Keyframe, size: geometry.Size) ?[4]f32 {
    const transforms = frame.transform orelse return null;
    return .{
        transforms.translate.x + transforms.translate_fraction.x * size.w,
        transforms.translate.y + transforms.translate_fraction.y * size.h,
        transforms.scale.x,
        transforms.scale.y,
    };
}

fn pseudoTranslate(frame: *const style.Keyframe, size: geometry.Size) ?[2]f32 {
    const vector = (frame.translate orelse return null).vector(size);
    return .{ vector.x, vector.y };
}

fn pseudoScale(frame: *const style.Keyframe, _: geometry.Size) ?[2]f32 {
    const scale = frame.scale orelse return null;
    return .{ scale.x, scale.y };
}

fn pseudoSize(frame: *const style.Keyframe, size: geometry.Size) ?[2]f32 {
    if (frame.width == null and frame.height == null) return null;
    const lengths = frame.lengthsOf();
    return .{
        if (lengths.calculations.width) |calculation| calculation.resolve(size.w, 0) else pseudoLength(frame.width, lengths.width, size.w),
        if (lengths.calculations.height) |calculation| calculation.resolve(size.h, 0) else pseudoLength(frame.height, lengths.height, size.h),
    };
}

fn pseudoLength(sizing: ?style.Sizing, offset: f32, whole: f32) f32 {
    return switch (sizing orelse return whole) {
        .fixed => |length| length,
        .percent => |fraction| (whole * fraction) + offset,
        else => whole,
    };
}

/// The `n` numbers that `valueOf` takes from the keyframes of `item` at
/// `progress` through its iteration, between the two keyframes that set
/// them on either side, with `base` at 0 and at 1 where no keyframe sets
/// them there, as `keyframeValue` takes an element's.
fn pseudoNumbers(comptime n: usize, item: *const style.Animation, progress: f32, base: [n]f32, size: geometry.Size, comptime valueOf: fn (*const style.Keyframe, geometry.Size) ?[n]f32) [n]f32 {
    var stops: [max_stops]css.Stop = undefined;
    var values: [max_stops][n]f32 = undefined;
    var len: usize = 0;
    for (item.keyframes.frames) |*frame| {
        const value = valueOf(frame, size) orelse continue;
        if (len == 0 and frame.offset > 0) {
            stops[0] = .{ .offset = 0, .easing = item.easing };
            values[0] = base;
            len = 1;
        }
        if (len == max_stops - 1) break;
        stops[len] = .{ .offset = frame.offset, .easing = frame.easing orelse item.easing };
        values[len] = value;
        len += 1;
    }
    if (len == 0) return base;
    if (stops[len - 1].offset < 1) {
        stops[len] = .{ .offset = 1, .easing = item.easing };
        values[len] = base;
        len += 1;
    }
    if (len == 1) return values[0];
    const interval = css.between(stops[0..len], progress);
    var result: [n]f32 = undefined;
    for (&result, values[interval.first], values[interval.second]) |*out, from, to| out.* = from + (to - from) * interval.fraction;
    return result;
}

/// Gives the element at `node` of the view at row `row` the records that hold
/// each of `handed_down` that the keyframes from `first` on set.
noinline fn ownRecords(core: *Core, row: u32, node: u32, first: *const style.Animation) Allocator.Error!void {
    var next: ?*const style.Animation = first;
    while (next) |item| : (next = item.next) {
        var handed = item.keyframes.properties().intersectWith(handed_down).iterator();
        while (handed.next()) |property| try ownRecord(core, row, node, property);
    }
}

/// Gives element `node` of the view at row `row`, which has no target, one, so
/// that the next paint keeps where its record is and a step rewrites it.
pub noinline fn keepRecord(core: *Core, row: u32, node: u32) Allocator.Error!void {
    const targets = &core.views.items(.tape)[row].targets;
    const at = std.sort.lowerBound(Tape.Target, targets.items, node, orderTarget);
    try targets.insert(core.gpa, at, .{ .node = node, .flags = .{ .animates = true }, .hover = .{}, .active = .{}, .focus = .{}, .key_context = .none });
    try inherit.mark(core, row, .paint);
}

/// Gives element `node` of `tape` a decor when it has none, so that its
/// shadow and its opacity can move.
pub fn ensureDecor(tape: *Tape, gpa: Allocator, node: u32) Allocator.Error!void {
    if (tape.decorOf(node) != null) return;
    try tape.decors.ensureUnusedCapacity(gpa, 1);
    const at = std.sort.lowerBound(Tape.Decor, tape.decors.items, node, orderDecor);
    tape.decors.insertAssumeCapacity(at, .{ .node = node, .shadow = null, .gradient = null, .opacity = 1 });
}

/// The radii `radius` of an element with `decor`, whose contour may give others.
fn cornersShown(radius: geometry.Corners, decor: ?Tape.Decor, list: *length_lists.List) Shown {
    if (decor) |found| if (found.effect.images) |images| if (images.contour) |*contour| return radiiShown(radius, &contour.radii, list);
    return numbers(4, .{ radius.top_left, radius.top_right, radius.bottom_right, radius.bottom_left });
}

/// The radii `radius` as four numbers of pixels, or where `radii` gives a corner
/// others, all eight, across and down in turn: as pixels of the class `other`,
/// as shares of the class `percent`, or in `list`. Out of line, as few elements
/// have a contour.
noinline fn radiiShown(radius: geometry.Corners, radii: *const [4]style.paint.Contour.AnyRadius, list: *length_lists.List) Shown {
    const own: [4]f32 = .{ radius.top_left, radius.top_right, radius.bottom_right, radius.bottom_left };
    var items: [length_lists.List.max]style.paint.AnyDistance = undefined;
    var is_plain = true;
    for (radii, own, 0..) |given, px, i| {
        is_plain = is_plain and given == .box;
        items[2 * i ..][0..2].* = switch (given) {
            .box => @splat(.pixels(px)),
            .radius => |both| .{ .{ .distance = both.x }, .{ .distance = both.y } },
            .calculated => |both| .{ both.x, both.y },
        };
    }
    if (is_plain) return numbers(4, own);
    var pixels: [items.len]f32 = undefined;
    var shares: [items.len]f32 = undefined;
    for (&items, &pixels, &shares) |item, *px, *share| {
        if (item.calculation != null) return listShown(&items, list);
        px.*, share.* = .{ item.distance.px, item.distance.percent };
    }
    if (css.eql(shares, @splat(0))) return .{ .vector = pixels, .class = .other };
    return if (css.eql(pixels, @splat(0))) .{ .vector = shares, .class = .percent } else listShown(&items, list);
}

fn orderDecor(node: u32, decor: Tape.Decor) std.math.Order {
    return std.math.order(node, decor.node);
}

/// The value of `property` that the columns of element `node` of `tape`
/// hold. `list` takes its lengths where a function gives one.
fn read(tape: *const Tape, node: u32, property: Property, list: *length_lists.List) Shown {
    const nodes = tape.nodes.slice();
    const paint = nodes.items(.paint)[node];
    const layout = nodes.items(.layout)[node];
    const decor: ?Tape.Decor = if (tape.decorOf(node)) |index| tape.decors.items[index] else null;
    return switch (property) {
        .transform => unreachable,
        .background => colorShown(paint.background),
        .border_color => borderColorsShown(paint.border_color, if (decor) |*found| (if (found.effect.border_colors) |*colors| colors else null) else null, list),
        .radius => cornersShown(paint.radius, decor, list),
        // `keepShown` and `keepShadows` read more than one.
        .shadow => if (decor) |found| (if (found.effect.more_shadows_len == 0) shadowShown(found.shadow) else .{ .class = .discrete }) else shadowShown(null),
        .opacity => numbers(1, .{if (decor) |found| found.opacity else 1}),
        .width => sizeShown(tape, node, layout.width, .width, list),
        .height => sizeShown(tape, node, layout.height, .height, list),
        .padding => paddingShown(tape, node, list),
        inline .row_gap, .column_gap => |gap| gapShown(tape, node, gap, list),
        .border_widths => edgesShown(paint.border_widths),
        .color => textColorShown(tape, node),
        .translate => translateShown(individualOf(tape, node).translate, list),
        .rotate => rotateShown(individualOf(tape, node).rotate),
        .scale => scaleShown(individualOf(tape, node).scale),
        .margin, .min_width, .max_width, .min_height, .max_height, .flex_basis => rareLayoutShown(tape, node, property, list),
        .inset => insetShown(tape, node, list),
        .filter => filtersShown(if (tape.decorOf(node)) |index| &tape.decors.items[index].effect.filter else &no_filters),
        .backdrop_filter => filtersShown(if (tape.decorOf(node)) |index| &tape.decors.items[index].effect.backdrop_filter else &no_filters),
        .clip_path => clipShown(if (decor) |found| found.effect.clip_path else null),
        .border_shape => borderShown(borderShapeOf(tape, node)),
        .offset_distance => distanceShown(individualOf(tape, node).distance, list),
        .offset_rotate => rotationShown(if (individualOf(tape, node).offset) |offset| offset.rotate else .{}),
        .text_decoration_color => decorationColorShown(tape, node),
        .text_shadow => textShadowShown(tape, node),
        .visibility => visibilityShown(visibility.visibilityOf(tape, node)),
        .outline_color, .outline_width, .outline_offset, .outline_style => outlineShown(outlineOf(decor), property),
        .pointer_events => pointerEventsShown(if (hit.isPassedOver(tape, node, .auto)) .none else .auto),
        inline .transform_origin, .perspective_origin => |origin| originShown(tape, node, origin, list),
        inline .background_position_x, .background_position_y, .background_size => |layered| layersShown(tape, node, layered, list),
        .object_position => pictureShown(tape, node, list),
    };
}

/// Gives `shown`, the color of the outline of element `node` of the view at row
/// `row`, the color of the element where it has no outline, as
/// `outline-color: auto` computes to `currentcolor` (css-ui-4
/// §outline-color).
fn inkOutline(core: *const Core, row: u32, node: u32, shown: *Shown) void {
    if (shown.class != .discrete) return;
    if (core.styles) |styles| if (styles.groupOf(row, node)) |group| {
        shown.* = colorShown(core.groups.get(group).color);
        return;
    };
    shown.* = colorShown(currentOf(&core.views.items(.tape)[row], node));
}

/// What `outline` gives `property`, a part of an outline. One that is null
/// has the initial parts, whose color `inkOutline` knows.
fn outlineShown(outline: ?style.Outline, property: Property) Shown {
    const parts = outline orelse style.Outline{ .style = .none };
    return switch (property) {
        .outline_color => if (outline == null) .{ .class = .discrete } else colorShown(parts.color),
        .outline_width => numbers(1, .{parts.width}),
        .outline_offset => numbers(1, .{parts.offset}),
        .outline_style => outlineStyleShown(parts.style),
        else => unreachable,
    };
}

fn outlineOf(decor: ?Tape.Decor) ?style.Outline {
    return if (decor) |found| found.effect.outline else null;
}

/// A style of an outline, which does not interpolate.
fn outlineStyleShown(outline_style: style.BorderStyle) Shown {
    return .{ .vector = numbers(1, .{@floatFromInt(@backingInt(outline_style))}).vector, .class = .discrete };
}

/// A visibility as css-transitions-1 §animatable-css moves one: `visible`
/// is 1, and `hidden` and `collapse` are 0, told apart by a second number,
/// so that a motion between them shows `visible`.
fn visibilityShown(shown: visibility.Visibility) Shown {
    return switch (shown) {
        .visible => numbers(2, .{ 1, 0 }),
        .hidden => .{ .is_none = true },
        .collapse => .{ .vector = numbers(2, .{ 0, 1 }).vector, .is_none = true },
    };
}

fn visibilityOf(vector: Vector) visibility.Visibility {
    if (vector[0] > 0) return .visible;
    return if (vector[1] > 0.5) .collapse else .hidden;
}

/// A `pointer-events`, of which `none` is 1.
fn pointerEventsShown(shown: style.PointerEvents) Shown {
    return .{ .vector = numbers(1, .{@floatFromInt(@intFromBool(shown == .none))}).vector, .class = .discrete };
}

fn pointerEventsOf(vector: Vector) style.PointerEvents {
    return if (vector[0] != 0) .none else .auto;
}

/// The record of element `node` of `tape` that holds the visibility and the
/// `pointer-events` it declares, or null for none.
fn inheritedOf(tape: *const Tape, node: u32) ?*Tape.Inherited {
    const records = tape.inherited.items;
    const at = std.sort.binarySearch(Tape.Inherited, records, node, orderInherited) orelse return null;
    return &records[at];
}

fn orderInherited(node: u32, record: Tape.Inherited) std.math.Order {
    return std.math.order(node, record.node);
}

fn distanceShown(distance: style.paint.AnyDistance, list: *length_lists.List) Shown {
    if (distance.calculation != null) return listShown(&.{distance}, list);
    return numbers(2, .{ distance.distance.px, distance.distance.percent });
}

/// An `offset-rotate` as css-motion-1 §offset-rotate moves one: its angle,
/// with `reverse` as `auto` turned half way round. A fixed angle and one
/// that follows the path take classes of their own, so a motion jumps.
fn rotationShown(rotation: style.Offset.Rotation) Shown {
    return switch (rotation.follows) {
        .fixed => numbers(1, .{rotation.angle}),
        .auto => .{ .vector = numbers(1, .{rotation.angle}).vector, .class = .other },
        .reverse => .{ .vector = numbers(1, .{rotation.angle + 180}).vector, .class = .other },
    };
}

fn rotationOf(shown: Shown) style.Offset.Rotation {
    return .{ .follows = if (shown.class == .other) .auto else .fixed, .angle = shown.vector[0] };
}

fn isStored(property: Property) bool {
    return isFilter(property) or holdsShape(property);
}

fn isFilter(property: Property) bool {
    return property == .filter or property == .backdrop_filter;
}

/// Whether `Shown.held` holds a value of `property`.
fn holdsShape(property: Property) bool {
    return property == .clip_path or property == .border_shape;
}

const FilterKind = std.meta.Tag(style.Filter);

/// The function that the lowest four bits of `Shown.filters` name.
fn filterKind(filters: u32) FilterKind {
    return @fromBackingInt(@intCast((filters & 15) - 1));
}

/// How many numbers a function of `kind` moves by: an amount, or the
/// offset, the blur and the color of a shadow.
fn filterWidth(kind: FilterKind) usize {
    return if (kind == .drop_shadow) 7 else 1;
}

/// The amount of a function of `kind` that does nothing
/// (filter-effects-1 §FilterProperty).
fn filterRest(kind: FilterKind) f32 {
    return switch (kind) {
        .brightness, .contrast, .opacity, .saturate => 1,
        else => 0,
    };
}

const no_filters: []const style.Filter = &.{};

/// The filters that `list` holds as a motion shows them, which the value may
/// point at.
fn filtersShown(list: *const []const style.Filter) Shown {
    const shown = filterShown(list.*);
    return if (shown.class == .discrete) .{ .class = .filters, .held = .{ .filters = list } } else shown;
}

fn areEqualFilters(a: []const style.Filter, b: []const style.Filter) bool {
    if (a.len != b.len) return false;
    return for (a, b) |one, other| {
        if (one == .url and other == .url) {
            if (!std.mem.eql(u8, one.url, other.url)) break false;
        } else if (!std.meta.eql(one, other)) break false;
    } else true;
}

/// A filter list as it moves: the numbers of its functions, in order. A
/// list with a `url()`, or with more numbers than a vector holds, is
/// `discrete`.
fn filterShown(filters: []const style.Filter) Shown {
    var values: [@typeInfo(Vector).vector.len]f32 = @splat(0);
    var kinds: u32 = 0;
    var len: usize = 0;
    for (filters, 0..) |filter, i| {
        const width = filterWidth(filter);
        if (len + width > values.len) return .{ .class = .discrete };
        switch (filter) {
            .color_matrix, .url => return .{ .class = .discrete },
            .drop_shadow => |cast| {
                const color: [values.len]f32 = colorShown(cast.color).vector;
                values[len..][0..7].* = .{ cast.offset.x, cast.offset.y, cast.blur, color[0], color[1], color[2], color[3] };
            },
            inline else => |amount| values[len] = amount,
        }
        kinds |= (@as(u32, @backingInt(filter)) + 1) << @intCast(4 * i);
        len += width;
    }
    return .{ .vector = values, .filters = kinds };
}

/// The filters of `shown`, which `buffer` takes where numbers hold them.
fn listOf(shown: *const Shown, buffer: *[@typeInfo(Vector).vector.len]style.Filter) []const style.Filter {
    return if (shown.class == .filters) shown.held.filters.* else functionsOf(shown.*, buffer);
}

/// Writes the list that the numbers of `shown` hold into `buffer`: each
/// function that does something, in order, or all of them where none does, since
/// any list makes the element a stacking context (filter-effects-1
/// §FilterProperty).
fn filtersOf(shown: Shown, buffer: *[@typeInfo(Vector).vector.len]style.Filter) []const style.Filter {
    const functions = functionsOf(shown, buffer);
    var len: usize = 0;
    for (functions) |filter| {
        const does_nothing = switch (filter) {
            .color_matrix, .url => false,
            .drop_shadow => |cast| cast.color.a == 0,
            inline else => |amount, tag| amount == filterRest(tag),
        };
        if (does_nothing) continue;
        buffer[len] = filter;
        len += 1;
    }
    return if (len == 0) functions else buffer[0..len];
}

/// `filtersOf` with the functions that do nothing, which pair with those of
/// another list.
fn functionsOf(shown: Shown, buffer: *[@typeInfo(Vector).vector.len]style.Filter) []const style.Filter {
    const values: [@typeInfo(Vector).vector.len]f32 = shown.vector;
    var len: usize = 0;
    var at: usize = 0;
    var kinds = shown.filters;
    while (kinds != 0) : (kinds >>= 4) {
        const kind = filterKind(kinds);
        defer at += filterWidth(kind);
        const filter: style.Filter = switch (kind) {
            .color_matrix, .url => unreachable,
            .drop_shadow => shadow: {
                const color = colorOf(numbers(4, values[at + 3 ..][0..4].*).vector, 0);
                break :shadow .{ .drop_shadow = .{ .offset = .{ .x = values[at], .y = values[at + 1] }, .blur = @max(values[at + 2], 0), .color = color } };
            },
            // Only a turn is ever below nothing.
            inline else => |tag| @unionInit(style.Filter, @tagName(tag), if (tag == .hue_rotate) values[at] else @max(values[at], 0)),
        };
        buffer[len] = filter;
        len += 1;
    }
    return buffer[0..len];
}

/// `a` and `b`, two filter lists, the shorter with the functions it lacks
/// after its own, each doing nothing, or null when their functions differ,
/// which move at once (filter-effects-1 §interpolation-of-filters).
fn pairFilters(a: Shown, b: Shown) ?[2]Shown {
    // A list that goes on after another is the greater number.
    const kinds = @max(a.filters, b.filters);
    return .{ fillFilters(a, kinds) orelse return null, fillFilters(b, kinds) orelse return null };
}

fn fillFilters(shown: Shown, kinds: u32) ?Shown {
    if (shown.class == .discrete or shown.class == .filters) return null;
    var values: [@typeInfo(Vector).vector.len]f32 = shown.vector;
    var own = shown.filters;
    var rest = kinds;
    var at: usize = 0;
    while (rest != 0) : ({
        own >>= 4;
        rest >>= 4;
    }) {
        const kind = filterKind(rest);
        if (own == 0) values[at] = filterRest(kind) else if ((own & 15) != (rest & 15)) return null;
        at += filterWidth(kind);
    }
    return .{ .vector = values, .filters = kinds };
}

/// The filter list `value` over `under`: the functions of both in order for
/// `add`, which `sum`, an empty one, holds where no numbers do, and for
/// `accumulate` those of each pair added to what they are past doing nothing
/// (filter-effects-1 §addition).
fn composeFilters(under: Shown, value: Shown, composition: style.Animation.Composition, sum: *Stored.FilterLists.Sum) Shown {
    if (composition == .replace) return value;
    if (composition == .accumulate) {
        const pair = pairFilters(under, value) orelse return value;
        const nothing = fillFilters(.{}, pair[0].filters).?;
        return .{ .vector = pair[0].vector + pair[1].vector - nothing.vector, .filters = pair[0].filters };
    }
    var buffers: [2][@typeInfo(Vector).vector.len]style.Filter = undefined;
    if (!sum.append(listOf(&under, &buffers[0])) or !sum.append(listOf(&value, &buffers[1]))) return value;
    return filtersShown(&sum.list);
}

/// A clip path as it moves: an `inset()` with no rounded corners by its
/// four sides, or a `circle()` of a length by its radius and its center,
/// each distance by its pixels and its share, in the border box. `none` moves
/// to no other. Any other moves whole.
fn clipShown(clip: ?*const style.ClipPath) Shown {
    const none: Shown = .{ .is_none = true, .class = .discrete, .held = .{ .clip = null } };
    const found = clip orelse return none;
    // The motions of `clip` are the cascade's.
    if (found.is_clip) return none;
    const whole: Shown = .{ .class = .shape, .held = .{ .clip = found } };
    if (found.box != .border_box) return whole;
    var shown = whole;
    switch (found.shape orelse return whole) {
        .inset => |inset| {
            if (!std.meta.eql(inset.radii, (style.Shape.Inset{}).radii)) return whole;
            shown.class = .number;
            shown.vector = numbers(8, .{ inset.top.px, inset.top.percent, inset.right.px, inset.right.percent, inset.bottom.px, inset.bottom.percent, inset.left.px, inset.left.percent }).vector;
        },
        .circle => |circle| {
            if (circle.radius != .length) return whole;
            const radius = circle.radius.length;
            const center = circle.center orelse style.paint.Position.center;
            shown.class = .other;
            shown.vector = numbers(6, .{ radius.px, radius.percent, center.x.px, center.x.percent, center.y.px, center.y.percent }).vector;
        },
        .ellipse, .polygon, .path, .calculated => return whole,
    }
    return shown;
}

/// The clip path `clipShown` holds.
fn clipOf(shown: Shown) style.ClipPath {
    const v = shown.vector;
    return switch (shown.class) {
        .shape => shown.held.clip.?.*,
        .other => .{ .shape = .{ .circle = .{ .radius = .{ .length = style.shape.notNegative(style.paint.Distance{ .px = v[0], .percent = v[1] }) }, .center = .{ .x = .{ .px = v[2], .percent = v[3] }, .y = .{ .px = v[4], .percent = v[5] } } } } },
        else => .{ .shape = .{ .inset = .{ .top = .{ .px = v[0], .percent = v[1] }, .right = .{ .px = v[2], .percent = v[3] }, .bottom = .{ .px = v[4], .percent = v[5] }, .left = .{ .px = v[6], .percent = v[7] } } } },
    };
}

/// A border shape as it moves, whole. `none` jumps.
fn borderShown(border: ?*const BorderShape) Shown {
    return if (border) |found| .{ .class = .border, .held = .{ .border = found } } else .{ .class = .discrete };
}

/// The border shape of element `node` of `tape`, or null.
fn borderShapeOf(tape: *const Tape, node: u32) ?*const BorderShape {
    const declared = tape.contourOf(node) orelse return null;
    return declared.border_shape;
}

/// The border shape that `shown` holds, or its clip path as one with no
/// inner shape.
fn shapesOf(shown: Shown) BorderShape {
    return if (shown.class == .border) shown.held.border.* else .{ .outer = clipOf(shown) };
}

/// The value of `property`, which the rare layout record holds, of element
/// `node` of `tape`, or its default for an element with no record. `list` is
/// as `read` has it.
fn rareLayoutShown(tape: *const Tape, node: u32, property: Property, list: *length_lists.List) Shown {
    const record: Tape.RareLayout = if (rareLayoutOf(tape, node)) |found| tape.rare_layouts.items[found] else .{ .node = node };
    const lengths = tape.lengthsOf(&record) orelse &no_lengths;
    return switch (property) {
        .margin => sidesShown(record.margin, lengths.margin, &lengths.calculations.margin, list),
        inline .min_width, .max_width, .min_height, .max_height => |limit| if (@field(lengths.calculations, @tagName(limit))) |calculation|
            calculationShown(calculation, basisOfLimit(@field(record, @tagName(limit)), limit), list)
        else
            lengthShown(@field(record, @tagName(limit)), @field(lengths, @tagName(limit))),
        .flex_basis => flexBasisShown(record.flex.basis, lengths.basis, lengths.calculations.basis, list),
        else => unreachable,
    };
}

/// The insets of element `node` of `tape`. `list` is as `read` has it.
fn insetShown(tape: *const Tape, node: u32, list: *length_lists.List) Shown {
    const lengths = lengthsAt(tape, node) orelse &no_lengths;
    return sidesShown(if (positionOf(tape, node)) |found| tape.declaredPositions()[found].inset else style.Inset{}, lengths.inset, &lengths.calculations.inset, list);
}

/// The padding of element `node` of `tape`. `list` is as `read` has it.
fn paddingShown(tape: *const Tape, node: u32, list: *length_lists.List) Shown {
    const padding = minus(tape.nodes.items(.layout)[node].padding, tape.nodes.items(.paint)[node].border_widths);
    const found = rareLayoutOf(tape, node) orelse return pairsShown(padding, .{}, &.{}, list);
    const record = &tape.rare_layouts.items[found];
    const lengths = tape.lengthsOf(record) orelse &no_lengths;
    return pairsShown(record.declaredPadding(padding), lengths.padding, &lengths.calculations.padding, list);
}

/// A gap of `normal`, which moves to no length (css-align-3 §column-row-gap).
const normal: Shown = .{ .class = .discrete };

/// The properties whose start takes more than what showed of them.
const fitted_properties: Property.Set = gap_properties.unionWith(.initOne(.outline_color));

/// Makes `start`, where one of `fitted_properties` of element `node` of the
/// view at row `row` starts, the value that it moves from.
noinline fn fitStart(core: *const Core, row: u32, node: u32, property: Property, start: *Shown) void {
    if (property == .outline_color) return inkOutline(core, row, node, start);
    if (givenOf(core, row, node) != null) fixNormal(start);
}

/// Makes `shown`, a gap that a sheet gives its element, `normal` where it is.
/// A body has no such gap, and its gap of zero moves as a length.
fn fixNormal(shown: *Shown) void {
    if (shown.class == .number and style.columns.isNormal(.{ .px = shown.vector[0], .percent = shown.vector[1] })) shown.* = normal;
}

/// The gap `property` of element `node` of `tape`. Out of line, as few motions
/// move one.
noinline fn gapShown(tape: *const Tape, node: u32, property: Property, list: *length_lists.List) Shown {
    return distanceShown(gapOf(tape, node, property), list);
}

/// The gap `property` of element `node` of `tape`, as its records hold it.
fn gapOf(tape: *const Tape, node: u32, property: Property) style.paint.AnyDistance {
    if (gridOf(tape, node)) |record| return (if (property == .row_gap) record.template.?.row_gap else record.template.?.column_gap).toDistance();
    const layout = tape.nodes.items(.layout)[node];
    const is_along = (property == .column_gap) == (layout.direction == .row);
    var gap: style.paint.AnyDistance = if (is_along) .pixels(layout.gap) else .{};
    const found = rareLayoutOf(tape, node) orelse return gap;
    const record = &tape.rare_layouts.items[found];
    gap.distance = if (is_along) .{ .px = layout.gap, .percent = record.gap_percent } else .{ .px = record.line_gap, .percent = record.line_gap_percent };
    const lengths = tape.lengthsOf(record) orelse return gap;
    // A body gives columns a gap of their own, and a sheet the one it gives
    // the box.
    const columns = &lengths.columns;
    if (columns.isContainer() and columns.em == 0) gap.distance = if (property == .row_gap) columns.row_gap else columns.gap;
    gap.calculation = if (property == .row_gap) lengths.calculations.row_gap else lengths.calculations.column_gap;
    return gap;
}

/// The grid record of element `node` of `tape`, or null for one that is no
/// grid container.
fn gridOf(tape: *const Tape, node: u32) ?*Tape.Grid {
    const found = std.sort.binarySearch(Tape.Grid, tape.grids.items, node, orderGrid) orelse return null;
    const record = &tape.grids.items[found];
    return if (record.template == null) null else record;
}

fn orderGrid(node: u32, record: Tape.Grid) std.math.Order {
    return std.math.order(node, record.node);
}

/// Readies the gaps among `wanted` of element `node` of the view at row `row`,
/// whose values are in `fresh`, to move. Out of line, as few motions move one.
noinline fn keepGaps(core: *Core, row: u32, key: Tape.Key, node: u32, wanted: Property.Set, fresh: *[property_count]Shown) Allocator.Error!void {
    try keepTemplate(&core.scene.animations, &core.views.items(.tape)[row], core.gpa, key, node);
    if (givenOf(core, row, node) == null) return;
    var each = wanted.intersectWith(gap_properties).iterator();
    while (each.next()) |property| fixNormal(&fresh[@backingInt(property)]);
}

/// Keeps the template that element `node` of `tape` declares where it is a
/// grid, beside a copy that its record points at while a gap moves.
fn keepTemplate(table: *Table, tape: *const Tape, gpa: Allocator, key: Tape.Key, node: u32) Allocator.Error!void {
    const record = gridOf(tape, node) orelse {
        // The template of a grid that it was may go.
        if (table.stored.get(.{ .element = key, .property = .row_gap })) |stored| stored.own = .{ .template = null };
        return;
    };
    try ensureStored(table, gpa, key, .row_gap);
    const stored = table.stored.get(.{ .element = key, .property = .row_gap }).?;
    if (stored.template == null) stored.template = try gpa.create(grid.Template);
    const own = record.template.?;
    if (own == stored.template.?) return;
    stored.own = .{ .template = own };
    stored.template.?.* = own.*;
}

/// Gives element `node` of `tape` the padding `shown`. The take-in gave it
/// lengths of its own where a side has a share. Out of line, as few
/// motions have one.
noinline fn writePadding(tape: *Tape, node: u32, shown: Shown) void {
    const sides = shown.lengthList().items[0..4].*;
    var padding: geometry.Edges = .{};
    var shares: geometry.Edges = .{};
    var calculations: style.CalculatedSides = .{};
    inline for (side_names, &sides) |name, *side| {
        const held: style.Distance = if (side.calculation) |calculation| calculation.standIn() else side.distance;
        // Layout adds a share to pixels, which may be below zero beside one.
        @field(padding, name) = if (held.percent == 0) @max(held.px, 0) else held.px;
        @field(shares, name) = held.percent;
        @field(calculations, name) = side.calculation;
    }
    const whole = &tape.nodes.items(.layout)[node].padding;
    whole.* = plus(tape.nodes.items(.paint)[node].border_widths, padding);
    const found = rareLayoutOf(tape, node) orelse return;
    const record = &tape.rare_layouts.items[found];
    // The next layout takes away what the last one added.
    whole.* = plus(whole.*, record.padding_added);
    const lengths = lengthsAt(tape, node) orelse return;
    lengths.padding = shares;
    lengths.calculations.padding = calculations;
    record.has_padding_share = record.has_padding_share or lengths.hasPaddingShare();
}

/// Gives element `node` of `tape` the gap `shown` as `property`, as
/// `writePadding` gives it a padding.
noinline fn writeGap(table: *const Table, tape: *Tape, node: u32, property: Property, shown: Shown) void {
    var gap: style.paint.AnyDistance = switch (shown.class) {
        .lengths => shown.held.lengths.items[0],
        .discrete => .{},
        else => .{ .distance = .{ .px = shown.vector[0], .percent = shown.vector[1] } },
    };
    if (gap.calculation) |calculation| gap.distance = calculation.standIn();
    // Layout adds a share to pixels, which may be below zero beside one.
    if (gap.distance.percent == 0 and gap.distance.px < 0) gap.distance.px = -0.0;
    if (gridOf(tape, node)) |record| return writeTemplate(table, record, tape.nodes.items(.key)[node], property, shown, gap);
    const held = gap.distance;
    const layout = &tape.nodes.items(.layout)[node];
    const is_along = (property == .column_gap) == (layout.direction == .row);
    if (is_along) layout.gap = held.px;
    const found = rareLayoutOf(tape, node) orelse return;
    const record = &tape.rare_layouts.items[found];
    if (is_along) record.gap_percent = held.percent else {
        record.line_gap = held.px;
        record.line_gap_percent = held.percent;
    }
    const lengths = lengthsAt(tape, node) orelse return;
    (if (property == .row_gap) &lengths.calculations.row_gap else &lengths.calculations.column_gap).* = gap.calculation;
    const columns = &lengths.columns;
    if (columns.isContainer()) (if (property == .row_gap) &columns.row_gap else &columns.gap).* = if (shown.class == .discrete) .pixels(columns.em) else held;
}

/// `writeGap` for the grid of `record`: its record points at the copy of its
/// template that `keepTemplate` made wherever a gap is not the declared one.
fn writeTemplate(table: *const Table, record: *Tape.Grid, key: Tape.Key, property: Property, shown: Shown, gap: style.paint.AnyDistance) void {
    const stored = table.stored.get(.{ .element = key, .property = .row_gap }) orelse return;
    const copy = stored.template orelse return;
    const own = stored.own.template orelse return;
    const to, const declared = if (property == .row_gap) .{ &copy.row_gap, own.row_gap } else .{ &copy.column_gap, own.column_gap };
    var list: length_lists.List = undefined;
    to.* = if (shown.eql(distanceShown(declared.toDistance(), &list))) declared else .ofGap(gap);
    record.template = if (std.meta.eql(copy.row_gap, own.row_gap) and std.meta.eql(copy.column_gap, own.column_gap)) own else copy;
}

/// The properties of `wanted` that move nothing of element `node` of `tape`. Out
/// of line, as few motions name one.
noinline fn missingOf(tape: *const Tape, node: u32, wanted: Property.Set) Property.Set {
    var missing: Property.Set = picture_properties;
    if (tape.decorOf(node)) |index| {
        const decor = &tape.decors.items[index];
        const layers = if (decor.gradient != null) 1 else decor.effect.backgrounds.len;
        if (layers != 0 and layers <= length_lists.List.max) missing = missing.differenceWith(layer_properties);
        if (decor.image != null) missing.remove(.object_position);
    }
    return missing.intersectWith(wanted);
}

/// Readies the layers of element `node` of `tape` to move, and returns those of
/// `wanted` that move something of it. The others get values in `fresh` that
/// nothing reads. Out of line, as few motions move one.
noinline fn keepPictures(table: *Table, tape: *const Tape, gpa: Allocator, key: Tape.Key, node: u32, wanted: Property.Set, fresh: *[property_count]Shown) Allocator.Error!Property.Set {
    const missing = missingOf(tape, node, wanted);
    var each = missing.iterator();
    while (each.next()) |property| fresh[@backingInt(property)] = .{};
    const found = wanted.differenceWith(missing);
    if (found.intersectWith(layer_properties).count() != 0) {
        try keepLayers(table, tape, gpa, key, node);
    } else if (table.stored.get(.{ .element = key, .property = .background_position_x })) |stored| {
        // The layers that it had may go.
        stored.own = .{ .layers = .{} };
    }
    return found;
}

/// Keeps the background layers that element `node` of `tape` declares, beside
/// a copy that its decor points at while a motion moves them.
fn keepLayers(table: *Table, tape: *const Tape, gpa: Allocator, key: Tape.Key, node: u32) Allocator.Error!void {
    const decor = &tape.decors.items[tape.decorOf(node).?];
    try ensureStored(table, gpa, key, .background_position_x);
    const stored = table.stored.get(.{ .element = key, .property = .background_position_x }).?;
    if (stored.layers == null) stored.layers = try gpa.create(Stored.Layers);
    const copy = stored.layers.?;
    const declared = decor.effect.backgrounds;
    if (declared.len != 0 and declared.ptr == &copy.list) return;
    copy.len = @max(declared.len, 1);
    if (decor.gradient) |gradient| {
        copy.stops = .{ .{ .color = gradient.from }, .{ .color = gradient.to } };
        copy.list[0] = .{ .image = .{ .linear = .{ .angle = gradient.angle, .stops = &copy.stops } } };
    } else @memcpy(copy.list[0..copy.len], declared);
    stored.own = .{ .layers = .{ .gradient = decor.gradient, .list = declared } };
}

/// What the background layers of element `node` of `tape` give `property`, one of
/// `layer_properties`, which moves nothing where a value cannot hold them. A
/// gradient alone has the initial value. Out of line, as few motions move one.
noinline fn layersShown(tape: *const Tape, node: u32, property: Property, list: *length_lists.List) Shown {
    // Found again here, or `read` would load them for every property.
    const layers: []const style.Background = if (tape.decorOf(node)) |index| tape.decors.items[index].effect.backgrounds else &.{};
    if (property == .background_size) {
        var sizes: [length_lists.List.max / 2]style.paint.LayerSize = @splat(.auto);
        if (layers.len != 0) for (&sizes, 0..) |*size, i| {
            size.* = layers[i % layers.len].size;
        };
        for (layers, 0..) |*layer, i| if (!deep.eql(layer.size, sizes[i % sizes.len])) return calculated;
        return sizesShown(&sizes, list);
    }
    var places: [length_lists.List.max]style.paint.AnyDistance = @splat(.{});
    if (layers.len != 0) for (&places, 0..) |*place, i| {
        const at = layers[i % layers.len].place();
        place.* = if (property == .background_position_x) at.x else at.y;
    };
    return placesShown(&places, list);
}

/// The places of layers along one axis, over again where there are fewer than a
/// value holds: as numbers where half of them stand for all, or in `list`.
fn placesShown(places: []const style.paint.AnyDistance, list: *length_lists.List) Shown {
    var items: [length_lists.List.max]style.paint.AnyDistance = undefined;
    for (&items, 0..) |*item, i| item.* = places[i % places.len];
    const half = items[0 .. items.len / 2];
    var vector: [@typeInfo(Vector).vector.len]f32 = undefined;
    for (half, items[half.len..], 0..) |item, other, i| {
        if (item.calculation != null or !std.meta.eql(item, other)) return listShown(&items, list);
        vector[2 * i ..][0..2].* = .{ item.distance.px, item.distance.percent };
    }
    return .{ .vector = vector };
}

/// The sizes of layers, a width and a height each, as `placesShown` has places,
/// with the kind of each side in `Shown.filters`.
fn sizesShown(sizes: []const style.paint.LayerSize, list: *length_lists.List) Shown {
    var sides: [length_lists.List.max]style.paint.AnyDistance = @splat(.{});
    var kinds: u32 = 0;
    for (&sides, 0..) |*side, i| {
        const kind: SizeKind = switch (sizes[(i / 2) % sizes.len]) {
            .contain => .contain,
            .cover => .cover,
            .size => |size| switch (if (i % 2 == 0) size.width else size.height) {
                .auto => .auto,
                .length => |length| length: {
                    side.* = .{ .distance = length };
                    break :length .length;
                },
                .calculation => |calculation| length: {
                    side.* = .{ .calculation = calculation };
                    break :length .length;
                },
            },
        };
        kinds |= @as(u32, @backingInt(kind)) << @intCast(4 * i);
    }
    var shown = placesShown(&sides, list);
    shown.filters = kinds;
    if (shown.class == .lengths) list.kinds = kinds;
    return shown;
}

/// What a side of a layer's size is, in four bits of `Shown.filters`, none of
/// them zero, which would stand for a list that ends.
const SizeKind = enum(u4) { length = 1, auto, contain, cover };

/// `write` for background layers: the decor points at the copy of them that
/// `keepLayers` made wherever one is not as declared. Returns whether the view
/// paints again.
noinline fn writeLayers(table: *const Table, tape: *Tape, node: u32, property: Property, shown: Shown) bool {
    const index = tape.decorOf(node) orelse return false;
    const stored = table.stored.get(.{ .element = tape.nodes.items(.key)[node], .property = .background_position_x }) orelse return false;
    const copy = stored.layers orelse return false;
    if (shown.class == .discrete) return false;
    const own = stored.own.layers;
    const list = shown.layerList();
    var is_own = true;
    for (copy.list[0..copy.len], copy.placed[0..copy.len], 0..) |*layer, *placed, i| {
        if (property == .background_size) layer.size = sizeOf(shown.filters, &list, i % (list.items.len / 2)) else {
            var place = layer.place();
            (if (property == .background_position_x) &place.x else &place.y).* = list.items[i % list.items.len];
            layer.image = layer.unplaced();
            layer.placeAt(placed, place);
        }
        const declared: style.Background = if (own.list.len == 0) .{ .image = .none } else own.list[i];
        is_own = is_own and deep.eql(layer.place(), declared.place()) and deep.eql(layer.size, declared.size);
    }
    const decor = &tape.decors.items[index];
    decor.gradient = if (is_own) own.gradient else null;
    decor.effect.backgrounds = if (is_own) own.list else copy.list[0..copy.len];
    return true;
}

/// The size of layer `i` of `list`, whose sides are of the kinds `kinds`.
fn sizeOf(kinds: u32, list: *const length_lists.List, i: usize) style.paint.LayerSize {
    var sides: [2]style.paint.LayerLength = undefined;
    for (&sides, list.items[2 * i ..][0..2], 2 * i..) |*side, item, at| switch (@as(SizeKind, @fromBackingInt(@as(u4, @truncate(kinds >> @intCast(4 * at)))))) {
        .auto => side.* = .auto,
        .contain => return .contain,
        .cover => return .cover,
        // A step past an end may take a length below zero.
        .length => side.* = if (item.calculation) |calculation| .{ .calculation = calculation } else .{ .length = if (item.distance.percent == 0) .{ .px = @max(item.distance.px, 0) } else item.distance },
    };
    return .{ .size = .{ .width = sides[0], .height = sides[1] } };
}

/// Where the picture of element `node` of `tape` lies in its box. `list` is as
/// `read` has it. Out of line, as `layersShown` is.
noinline fn pictureShown(tape: *const Tape, node: u32, list: *length_lists.List) Shown {
    const decor = &tape.decors.items[tape.decorOf(node) orelse return .{}];
    if (decor.effect.images) |images| if (images.object_position) |at| return listShown(&.{ at.x, at.y }, list);
    const at = (decor.image orelse return .{}).position;
    return numbers(4, .{ at.x.fixed, at.x.percent, at.y.fixed, at.y.percent });
}

/// `pictureShown` for where a keyframe places it.
fn placeShown(at: style.paint.AnyPosition, list: *length_lists.List) Shown {
    if (at.isCalculated()) return listShown(&.{ at.x, at.y }, list);
    return numbers(4, .{ at.x.distance.px, at.x.distance.percent, at.y.distance.px, at.y.distance.percent });
}

/// Has the `Stored` of where the picture of element `node` of `tape` lies, where
/// there is one, keep what the element declares of it, which reads as `declared`.
noinline fn keepPlace(table: *const Table, tape: *const Tape, key: Tape.Key, node: u32, declared: Shown) void {
    const stored = table.stored.get(.{ .element = key, .property = .object_position }) orelse return;
    const images = declaredImages(table, tape, key, node);
    stored.keepOwn(tape, node, .object_position, declared);
    stored.own = .{ .images = images };
}

/// The images that element `node` of `tape` declares, which its decor points at
/// unless a motion written before shows a copy of them.
fn declaredImages(table: *const Table, tape: *const Tape, key: Tape.Key, node: u32) ?*const style.Images {
    const shown = tape.decors.items[tape.decorOf(node) orelse return null].effect.images orelse return null;
    return for ([_]Property{ .object_position, .radius, .border_shape }) |property| {
        const stored = table.stored.get(.{ .element = key, .property = property }) orelse continue;
        if (stored.copyOfImages() == shown) break stored.own.images;
    } else shown;
}

/// `write` for where a picture lies in its box.
noinline fn writePicture(table: *const Table, tape: *Tape, node: u32, shown: Shown) bool {
    if (shown.class != .number and shown.class != .lengths) return false;
    const decor = &tape.decors.items[tape.decorOf(node) orelse return false];
    const key = tape.nodes.items(.key)[node];
    if (shown.class == .number) {
        const v = shown.vector;
        if (decor.image) |*picture| picture.position = .{ .x = .{ .fixed = v[0], .percent = v[1] }, .y = .{ .fixed = v[2], .percent = v[3] } };
    }
    const stored = table.stored.get(.{ .element = key, .property = .object_position }) orelse return true;
    stored.placed_by = if (shown.eql(stored.declared)) .declared else if (shown.class == .number) .numbers else .place;
    if (stored.placed_by == .place) {
        const items = &shown.held.lengths.items;
        stored.place = .{ .x = items[0], .y = items[1] };
    }
    placePicture(table, &decor.effect, key);
    return true;
}

/// Has the images of `effect`, that of element `key`, say where a motion places its
/// picture: those that a motion of its radii or its border shape shows, or else a
/// copy of the declared ones.
fn placePicture(table: *const Table, effect: *Tape.Effect, key: Tape.Key) void {
    const stored = table.stored.get(.{ .element = key, .property = .object_position }) orelse return;
    const own = stored.own.images;
    const declared = if (own) |images| images.object_position else null;
    const at = switch (stored.placed_by) {
        .declared => declared,
        .numbers => null,
        .place => &stored.place,
    };
    if (effect.images) |shown| for ([_]Property{ .radius, .border_shape }) |property| {
        const other = table.stored.get(.{ .element = key, .property = property }) orelse continue;
        const copy = other.copyOfImages().?;
        if (copy != shown) continue;
        copy.object_position = at;
        return;
    };
    const images = stored.images.?;
    // What the copy points at may go while no motion shows it.
    images.* = .{};
    effect.images = if (at == declared) own else moved: {
        if (own) |found| images.* = found.*;
        images.object_position = at;
        break :moved images;
    };
}

const no_lengths: style.Lengths = .{};

/// What the rare layout record of element `node` of `tape` holds past its
/// fields, or null for an element with no record or none of it.
fn lengthsAt(tape: *const Tape, node: u32) ?*style.Lengths {
    const found = rareLayoutOf(tape, node) orelse return null;
    const index = tape.rare_layouts.items[found].lengths;
    if (index == Tape.RareLayout.none) return null;
    return &tape.declaredLengths()[index];
}

/// The rare layout record of element `node` of `tape`, as an index into
/// `rare_layouts`, which need not follow the elements, or null.
fn rareLayoutOf(tape: *const Tape, node: u32) ?u32 {
    for (tape.rare_layouts.items, 0..) |flexbox, i| {
        if (flexbox.node == node) return @intCast(i);
    }
    return null;
}

/// The position record of element `node` of `tape`, or null for an element
/// that is not positioned, whose insets do nothing.
fn positionOf(tape: *const Tape, node: u32) ?u32 {
    for (tape.declaredPositions(), 0..) |position, i| {
        if (position.node == node) return @intCast(i);
    }
    return null;
}

/// Gives element `node` of `tape` a rare layout record when it has none, so
/// that its margin and its limits can move, in the order of the elements,
/// which `layout/position.zig` searches. One with every field at its
/// default lays out as none.
fn ensureRareLayout(tape: *Tape, gpa: Allocator, node: u32) Allocator.Error!void {
    if (rareLayoutOf(tape, node) != null) return;
    const at = std.sort.lowerBound(Tape.RareLayout, tape.rare_layouts.items, node, orderRareLayout);
    // `appendRareLayout` gives the tape the scratch that layout looks for
    // a record in.
    try tape.appendRareLayout(gpa, .{ .node = node }, null);
    const records = tape.rare_layouts.items;
    std.mem.rotate(Tape.RareLayout, records[at..], records.len - 1 - at);
}

fn orderRareLayout(node: u32, record: Tape.RareLayout) std.math.Order {
    return std.math.order(node, record.node);
}

/// Gives the rare layout record of element `node` of `tape` lengths of its
/// own when it names none, so that a motion between a length and a
/// percentage can write both parts. Empty lengths lay out as none.
fn ensureLengths(tape: *Tape, gpa: Allocator, node: u32) Allocator.Error!void {
    const found = rareLayoutOf(tape, node) orelse return;
    if (tape.rare_layouts.items[found].lengths != Tape.RareLayout.none) return;
    try tape.putLengths(gpa, found, &no_lengths);
}

/// `ensureLengths` for an element that may have no rare layout record.
fn ensureOffsets(tape: *Tape, gpa: Allocator, node: u32) Allocator.Error!void {
    try ensureRareLayout(tape, gpa, node);
    try ensureLengths(tape, gpa, node);
}

/// The individual transforms of element `node` of `tape`, or none for an
/// element with no 3D record.
fn individualOf(tape: *const Tape, node: u32) *const style.Individual {
    const found = tape.transformOf(node) orelse return &.none;
    return &tape.declaredTransforms()[found].individual;
}

/// A translation as css-transforms-2 §interpolation-of-individual-transforms
/// moves one: its lengths and shares one by one, with `none` as no move.
/// `list` is as `read` has it.
fn translateShown(translate: ?style.Translate, list: *length_lists.List) Shown {
    const found = translate orelse return .{ .is_none = true };
    if (found.calculated) |by| return listShown(&.{ by.x, by.y, .pixels(found.z) }, list);
    return numbers(5, .{ found.x.px, found.x.percent, found.y.px, found.y.percent, found.z });
}

/// The properties that a plane turns or is seen about.
const origin_properties: Property.Set = .initMany(&.{ .transform_origin, .perspective_origin });

/// Whether an origin of an element of the view whose segment is `segment` is on
/// its way.
pub fn movesOrigins(table: *const Table, segment: u32) bool {
    return movesAny(table, segment, origin_properties);
}

/// Whether a shadow or an outline of an element of the view whose segment is
/// `segment` is on its way.
pub fn movesInk(table: *const Table, segment: u32) bool {
    return movesAny(table, segment, comptime shadow_properties.unionWith(outline_properties));
}

fn movesAny(table: *const Table, segment: u32, properties: Property.Set) bool {
    if (table.properties.intersectWith(properties).count() == 0) return false;
    return for (table.active.items) |at| {
        const entry = &table.entries.values()[at];
        if (entry.segment != segment) continue;
        switch (entry.value) {
            .transform, .unmoved => {},
            .property => |moving| if (moving.running != null and properties.contains(table.entries.keys()[at].property)) break true,
            .keyframes => |keyframed| if (keyframed.sets.intersectWith(properties).count() != 0) break true,
        }
    } else false;
}

/// The origin `property` of element `node` of `tape`, or null for one with no
/// 3D record.
fn originOf(tape: *const Tape, node: u32, property: Property) ?*style.Pivot {
    const declared = &tape.declaredTransforms()[tape.transformOf(node) orelse return null];
    return if (property == .transform_origin) &declared.origin else &declared.perspective_origin;
}

/// The origin `property` of element `node` of `tape`. Out of line, as few
/// motions move one.
noinline fn originShown(tape: *const Tape, node: u32, property: Property, list: *length_lists.List) Shown {
    return pivotShown(if (originOf(tape, node, property)) |origin| origin.* else .{}, list);
}

/// Gives element `node` of `tape` the origin `v` as `property`, and returns
/// whether only a paint can show it. Out of line, as `originShown` is.
noinline fn writeOrigin(tape: *const Tape, node: u32, property: Property, v: Vector) bool {
    const origin = originOf(tape, node, property) orelse return false;
    origin.* = .{ .at = .{ .x = .{ .px = v[0], .percent = v[1] }, .y = .{ .px = v[2], .percent = v[3] } }, .z = v[4] };
    // A paint places the origin of each fragment of a broken box.
    return tape.columnScratch() != null;
}

/// An origin by its place across and down and its depth, as `translateShown`
/// has a translation.
fn pivotShown(pivot: style.Pivot, list: *length_lists.List) Shown {
    if (pivot.calculated) |by| return listShown(&.{ by.x, by.y, .pixels(pivot.z) }, list);
    return numbers(5, .{ pivot.at.x.px, pivot.at.x.percent, pivot.at.y.px, pivot.at.y.percent, pivot.z });
}

/// A turn by its axis and its angle, with `none` as no turn about an axis
/// of no length, so that a move from `none` turns about the other value's
/// axis alone.
fn rotateShown(rotate: ?style.Rotate) Shown {
    const found = rotate orelse return .{ .is_none = true };
    return numbers(4, .{ found.axis.x, found.axis.y, found.axis.z, found.angle });
}

/// A scale by its factors, with `none` as a factor of 1 along each axis.
fn scaleShown(scale: ?style.Scale) Shown {
    const found = scale orelse return .{ .vector = numbers(3, .{ 1, 1, 1 }).vector, .is_none = true };
    return numbers(3, .{ found.x, found.y, found.z });
}

/// Gives element `node` of `tape` a decoration of its own, for a motion of its
/// color to write into. A restyle replaces it, and the take-in calls this
/// again.
fn ownLine(tape: *Tape, gpa: Allocator, node: u32) Allocator.Error!void {
    const declared = tape.decorations orelse return;
    if (tape.decorOf(node)) |index| try declared.own(gpa, tape.decors.items, @intCast(index));
}

/// Gives element `node` of the view at row `row` the record that a motion of
/// `property`, one of `handed_down`, writes into, if it has none.
noinline fn ownRecord(core: *Core, row: u32, node: u32, property: Property) Allocator.Error!void {
    const tape = &core.views.items(.tape)[row];
    switch (property) {
        .visibility => if (inheritedOf(tape, node) == null) try tape.declareVisibility(core.gpa, node, null),
        // Only a tape that a sheet gave shadows has any to move.
        .text_shadow => if (tape.text_shadows) |declared| try declared.own(core.gpa, node),
        .pointer_events => try ensurePointerEvents(tape, core.gpa, node),
        else => unreachable,
    }
}

/// Has element `node` of `tape` show what it declares or inherits of
/// `property`, one of `handed_down`, which nothing moves.
fn unmove(tape: *Tape, node: u32, property: Property) void {
    switch (property) {
        .visibility => if (inheritedOf(tape, node)) |record| {
            record.moveVisibility(null);
        },
        .text_shadow => if (tape.text_shadows) |declared| declared.stop(node),
        .pointer_events => if (inheritedOf(tape, node)) |record| {
            record.moved_pointer_events = .inherit;
        },
        else => unreachable,
    }
}

/// What `property`, one of `inherited`, computes to for element `node` of
/// the view at row `row`, whatever its transition and those around it show
/// (css-transitions-1 §starting).
fn computed(core: *const Core, row: u32, node: u32, property: Property) Shown {
    const tape = &core.views.items(.tape)[row];
    return switch (property) {
        .visibility => visibilityShown(visibility.declaredIn(core, row, node)),
        .pointer_events => pointerEventsShown(hit.declaredIn(core, row, node)),
        .text_shadow => if (tape.text_shadows) |declared| textShadowsShown(tape, node, declared.computed(tape, node)) else shadowShown(null),
        .color => if (hasSlot(tape, node) or textColorShown(tape, node).class != .discrete or text_color.reachesPast(core, row, node)) colorShown(text_color.declaredIn(core, row, node)) else .{ .class = .discrete },
        else => unreachable,
    };
}

/// Whether a view is mounted inside element `node` of `tape`.
fn hasSlot(tape: *const Tape, node: u32) bool {
    const nodes = tape.nodes.slice();
    return std.mem.findScalar(Tape.Kind, nodes.items(.kind)[node..nodes.items(.end)[node]], .slot) != null;
}

/// Whether a transition of `property`, one of `inherited`, runs on an
/// element around element `node` of the view at row `row`. One that ended
/// inside it goes on showing its end until that one ends too, since what it
/// inherits still moves.
fn isInsideMoving(core: *const Core, row: u32, node: u32, property: Property) bool {
    const views = core.views.slice();
    var view = row;
    var at = node;
    while (true) {
        const nodes = views.items(.tape)[view].nodes.slice();
        while (nodes.items(.parent)[at] != at) {
            at = nodes.items(.parent)[at];
            const entry = core.scene.animations.entries.getPtr(.{ .element = nodes.items(.key)[at], .property = property }) orelse continue;
            if (entry.value.property.running) |running| if (!running.isDone(core.scene.animations.now)) return true;
        }
        if (view == Core.root) return false;
        at = views.items(.slot)[view];
        view = views.items(.parent)[view];
    }
}

/// Notes for the next `takeDeclared` each element of the view at row `row`
/// from `first` up to `end` that moves one of `properties`, which are
/// `handed_down`, once what an element around it declares of them changed.
/// `by_sheet` says whether the sheet may move one.
pub noinline fn noteInheritors(core: *Core, row: u32, first: u32, end: u32, properties: Property.Set, by_sheet: bool) Allocator.Error!void {
    if (by_sheet) for (sheetOf(core, row)) |*declared| {
        if (declared.node < first or declared.node >= end) continue;
        if (movesOneOf(declared.transition, declared.animation, properties)) try restoreElement(core, row, declared.node);
    };
    for (core.views.items(.tape)[row].declaredTransforms()) |*declared| {
        if (declared.node < first or declared.node >= end) continue;
        if (movesOneOf(declared.transition, declared.animation, properties)) try restoreElement(core, row, declared.node);
    }
}

/// Whether an item of `transition` or keyframes of `animated` move one of
/// `properties`.
fn movesOneOf(transition: ?*const style.Transition, animated: ?*const style.Animation, properties: Property.Set) bool {
    var item = transition;
    while (item) |found| : (item = found.next) {
        if (found.properties.intersectWith(properties).count() != 0) return true;
    }
    var animation = animated;
    while (animation) |found| : (animation = found.next) {
        if (found.keyframes.properties().intersectWith(properties).count() != 0) return true;
    }
    return false;
}

/// The color of the lines that element `node` of `tape` draws, or a value
/// that does not move for an element that draws none.
fn decorationColorShown(tape: *const Tape, node: u32) Shown {
    const index = tape.decorOf(node) orelse return .{ .class = .discrete };
    const entry = text_decoration.Declared.get(tape, index) orelse return .{ .class = .discrete };
    return colorShown(entry.declared.color orelse entry.color);
}

/// The shadow that element `node` of `tape` gives the texts inside it, as
/// `read` gives a box's. One in `currentcolor` moves from the text's color.
fn textShadowShown(tape: *const Tape, node: u32) Shown {
    const declared = tape.text_shadows orelse return shadowShown(null);
    return textShadowsShown(tape, node, declared.around(tape, node).list());
}

/// `list`, which element `node` of `tape` gives the texts inside it, or a value
/// that does not move for more than one, which `keepShadows` reads.
fn textShadowsShown(tape: *const Tape, node: u32, list: []const style.TextShadow) Shown {
    if (list.len > 1) return .{ .class = .discrete };
    return textShadowOf(list, if (list.len == 1 and list[0].color == null) currentOf(tape, node) else .transparent);
}

/// `list`, of one shadow or none, that an element gives the texts inside it,
/// whose color is `current`.
fn textShadowOf(list: []const style.TextShadow, current: Color) Shown {
    if (list.len == 0) return shadowShown(null);
    const item: shadows.Item = .ofText(list[0], current);
    return .ofShadow(item.numbers, if (item.is_current) .current_shadow else .shadow);
}

/// The color that a text shadow in `currentcolor` of element `node` of `tape`
/// has where it needs one: that of the text inside it, its motion included
/// (css-color-4 §currentcolor-color).
fn currentOf(tape: *const Tape, node: u32) Color {
    const own = textColorShown(tape, node);
    if (own.class != .discrete) return colorOf(own.vector, 0);
    const nodes = tape.nodes.slice();
    for (node + 1..nodes.items(.end)[node]) |n| {
        if (nodes.items(.kind)[n] == .text) return tape.texts.items[nodes.items(.payload)[n]].color;
    }
    return .transparent;
}

/// The color that the texts and icons inside element `node` of `tape` take
/// from it or around it, which a transition of `color` moves (css-color-4
/// §3.2), or a value that does not move for an element with none of them.
fn textColorShown(tape: *const Tape, node: u32) Shown {
    return textColorAmong(tape, node, tape.texts.items);
}

/// `textColorShown` with the tape's texts in `texts`, which a kept tape
/// leaves to the view's tape. A text that `texts` does not hold shows no
/// color.
fn textColorAmong(tape: *const Tape, node: u32, texts: []const Tape.Text) Shown {
    const nodes = tape.nodes.slice();
    for (node + 1..nodes.items(.end)[node]) |n| {
        const payload = nodes.items(.payload)[n];
        switch (nodes.items(.kind)[n]) {
            .box, .slot => {},
            .text => {
                if (payload >= texts.len) return .{ .class = .discrete };
                const run = texts[payload];
                if (run.color_source <= node) return colorShown(run.color);
            },
            .icon => {
                const drawn = tape.icons.items[payload];
                if (drawn.color_source <= node) return colorShown(drawn.color);
            },
        }
    }
    return .{ .class = .discrete };
}

/// Gives `color` to the texts and icons from element `first` to the end of
/// element `node` of `tape` that take their color from it or from around it,
/// but for those inside an element that moves its own. Returns whether one had
/// another.
pub fn writeTextColor(table: *const Table, tape: *Tape, first: u32, node: u32, color: Color) bool {
    const nodes = tape.nodes.slice();
    const parents = nodes.items(.parent);
    var is_changed = false;
    for (first..nodes.items(.end)[node]) |n| {
        const payload = nodes.items(.payload)[n];
        const source, const held = switch (nodes.items(.kind)[n]) {
            .box, .slot => continue,
            .text => .{ tape.texts.items[payload].color_source, &tape.texts.items[payload].color },
            .icon => .{ tape.icons.items[payload].color_source, &tape.icons.items[payload].color },
        };
        if (source > node or std.meta.eql(held.*, color)) continue;
        var at = parents[n];
        while (at > node and !text_color.moves(table, nodes.items(.key)[at])) at = parents[at];
        if (at > node) continue;
        held.* = color;
        is_changed = true;
    }
    return is_changed;
}

/// `write` for a border shape, which the images of the element's decor hold:
/// the decor points at a copy of them that the table keeps wherever the shape
/// is not the declared one. Out of line, as few elements have one.
noinline fn writeBorderShape(table: *const Table, tape: *Tape, node: u32, shown: Shown) bool {
    const index = tape.decorOf(node) orelse return false;
    const stored = table.stored.get(.{ .element = tape.nodes.items(.key)[node], .property = .border_shape }) orelse return false;
    const own = stored.own.images;
    const images = stored.images.?;
    // What the copy points at may go while no motion shows it.
    images.* = .{};
    tape.decors.items[index].effect.images = if (shown.eql(stored.declared)) own else moved: {
        if (own) |declared| images.* = declared.*;
        if (images.contour == null) images.contour = .{};
        if (shown.class == .border) stored.clip = shown.held.border.*;
        images.contour.?.border_shape = if (shown.class == .border) &stored.clip else null;
        break :moved images;
    };
    placePicture(table, &tape.decors.items[index].effect, tape.nodes.items(.key)[node]);
    return true;
}

/// Whether only a paint shows the border of element `node` of `tape` as its alpha
/// goes from `was` to `now`. Background layers keep inside an opaque border and go
/// under any other, and one drawn over them has no record while it is transparent.
pub inline fn showsUnderBorder(tape: *const Tape, node: u32, was: u8, now: u8) bool {
    return was != now and (was == 255 or now == 255 or was == 0 or now == 0) and paintsUnderBorder(tape, node);
}

/// Whether element `node` of `tape` paints its border apart from its box, over
/// background layers, an inset shadow or a gradient.
noinline fn paintsUnderBorder(tape: *const Tape, node: u32) bool {
    const decor = &tape.decors.items[tape.decorOf(node) orelse return false];
    const effect = &decor.effect;
    if (effect.backgrounds.len != 0) return true;
    if (decor.shadow) |cast| if (cast.inset) return true;
    for (effect.moreShadows()) |cast| if (cast.inset) return true;
    return decor.gradient != null and (!effect.border_styles.isSolid() or effect.border_colors != null);
}

/// Whether the corners of element `node` of `tape` shape more than its box and its
/// first shadow, whose records a move rewrites.
noinline fn shapesMore(tape: *const Tape, node: u32) bool {
    if (tape.clipOf(node) != null) return true;
    const decor = &tape.decors.items[tape.decorOf(node) orelse return false];
    const effect = &decor.effect;
    return decor.image != null or decor.isGroup() or effect.backgrounds.len != 0 or effect.more_shadows_len != 0 or
        effect.outline != null or effect.images != null or effect.border_colors != null or effect.border_styles.isShaded();
}

/// `write` for radii that move from or to some that are not one length at each
/// corner: the decor points at a copy of the element's images that holds those
/// of now wherever they are not the declared ones. Null where the element's
/// paint holds them. Out of line, as few do.
noinline fn writeRadii(table: *const Table, tape: *Tape, node: u32, shown: Shown) ?bool {
    const key = tape.nodes.items(.key)[node];
    // Without a copy, the element's contour has any others as they rest.
    const stored = table.stored.get(.{ .element = key, .property = .radius }) orelse return if (shown.class == .number) null else false;
    const index = tape.decorOf(node) orelse return false;
    // `writeBorderShape` writes the images too, and no radii show beside it.
    if (table.stored.contains(.{ .element = key, .property = .border_shape })) return false;
    const own = stored.own.images;
    const corners = stored.corners.?;
    // What the copy points at may go while no motion shows it.
    corners.images = .{};
    tape.decors.items[index].effect.images = if (shown.eql(stored.declared)) own else moved: {
        if (own) |declared| corners.images = declared.*;
        if (corners.images.contour == null) corners.images.contour = .{};
        const list = shown.lengthsAs(.radius);
        for (&corners.images.contour.?.radii, &corners.radii, 0..) |*radius, *held, i| {
            const x, const y = list.items[2 * i ..][0..2].*;
            held.* = .{ .x = x, .y = y };
            radius.* = if (x.calculation == null and y.calculation == null) .{ .radius = .{ .x = x.distance, .y = y.distance } } else .{ .calculated = held };
        }
        break :moved &corners.images;
    };
    placePicture(table, &tape.decors.items[index].effect, key);
    return true;
}

/// Writes `shown`, the color of a border or the colors of its sides, into element
/// `node` of `tape` where the element has a `Stored` of it, and returns whether a
/// side is drawn apart now or was. Null for an element with none. Out of line, as
/// few borders have more than one color.
noinline fn writeSideColors(table: *const Table, tape: *Tape, node: u32, shown: Shown) ?bool {
    const nodes = tape.nodes.slice();
    const stored = table.stored.get(.{ .element = nodes.items(.key)[node], .property = .border_color }) orelse return null;
    const index = tape.decorOf(node) orelse return null;
    const color = &nodes.items(.paint)[node].border_color;
    const by_side = &tape.decors.items[index].effect.border_colors;
    const was_apart = by_side.* != null;
    if (shown.eql(stored.declared)) {
        color.* = stored.own.border.color;
        by_side.* = stored.own.border.by_side;
    } else if (shown.class == .lengths) {
        const items = &shown.held.lengths.items;
        by_side.* = .{ .top = colorIn(items[0..2]), .right = colorIn(items[2..4]), .bottom = colorIn(items[4..6]), .left = colorIn(items[6..8]) };
    } else {
        color.* = colorOf(shown.vector, 0);
        by_side.* = null;
    }
    return was_apart or by_side.* != null;
}

/// Writes `shown` as `property` into the columns of element `node` of
/// `tape`, and returns whether the element's own records no longer show it:
/// a shadow came or went, or a row paints under the corners it rounds.
fn write(table: *const Table, tape: *Tape, node: u32, property: Property, shown: Shown) bool {
    if (shown.class == .lengths) {
        if (property == .radius) return writeRadii(table, tape, node, shown) orelse false;
        if (property == .border_color) return writeSideColors(table, tape, node, shown) orelse false;
        if (layer_properties.contains(property)) return writeLayers(table, tape, node, property, shown);
        if (property == .object_position) return writePicture(table, tape, node, shown);
        writeLengths(table, tape, node, property, shown.held.lengths);
        return false;
    }
    const nodes = tape.nodes.slice();
    const paint = &nodes.items(.paint)[node];
    const layout = &nodes.items(.layout)[node];
    const v = shown.vector;
    switch (property) {
        .transform => unreachable,
        .background => paint.background = colorOf(v, 0),
        .border_color => {
            const was = paint.border_color.a;
            const is_reshaped = if (table.stored.count() != 0) writeSideColors(table, tape, node, shown) else null;
            if (is_reshaped == null) paint.border_color = colorOf(v, 0);
            return (is_reshaped orelse false) or showsUnderBorder(tape, node, was, paint.border_color.a);
        },
        .radius => {
            if (table.stored.count() != 0 or shown.class != .number) if (writeRadii(table, tape, node, shown)) |is_reshaped| return is_reshaped;
            paint.radius = .{ .top_left = @max(v[0], 0), .top_right = @max(v[1], 0), .bottom_right = @max(v[2], 0), .bottom_left = @max(v[3], 0) };
            return scene.paintsUnderCells(tape) or shapesMore(tape, node);
        },
        .shadow => {
            const index = tape.decorOf(node) orelse return false;
            const decor = &tape.decors.items[index];
            const items = shown.items();
            const list = items.slice();
            const next: ?style.Shadow = if (list.len == 0) null else list[0].toShadow();
            // Only the first shadow is rewritten in place.
            const reshaped = (decor.shadow == null) != (next == null) or decor.effect.more_shadows_len != 0 or list.len > 1;
            decor.shadow = next;
            const more: []const style.Shadow = if (list.len > 1) listsOf(table, nodes.items(.key)[node], property).?.moreOf(list) else &.{};
            decor.effect.more_shadows_ptr = more.ptr;
            decor.effect.more_shadows_len = @intCast(more.len);
            return reshaped;
        },
        .opacity => {
            const decor = &tape.decors.items[tape.decorOf(node) orelse return false];
            // What the element holds may have moved since the last fade.
            if (decor.opacity == 0 or decor.opacity == 1) decor.opened = Tape.Decor.none;
            decor.opacity = std.math.clamp(v[0], 0, 1);
        },
        inline .width, .height => |size| {
            if (shown.class == .discrete) {
                if (shown.eql(calculated)) return false;
                if (shown.eql(stretch)) {
                    writeStretch(table, tape, node, property);
                    return false;
                }
            }
            @field(layout, @tagName(size)) = shownSizing(tape, node, shown);
            // The take-in gave an element whose size has pixels beside its
            // share, or is over a size of content, lengths of its own.
            if (shown.class == .percent or (shown.class == .discrete and hasCalculation(tape))) if (lengthsAt(tape, node)) |lengths| {
                @field(lengths.calculations, @tagName(size)) = null;
                @field(lengths, @tagName(size)) = if (shown.class == .percent) v[0] else 0;
            };
        },
        .padding => writePadding(tape, node, shown),
        // Known when it is compiled, which leaves `property` out of the
        // registers of every other write.
        inline .row_gap, .column_gap => |gap| writeGap(table, tape, node, gap, shown),
        .border_widths => {
            const padding = minus(layout.padding, paint.border_widths);
            paint.border_widths = line_snap.snappedEdges(edgesOf(v), table.scale);
            layout.padding = plus(paint.border_widths, padding);
        },
        .color => if (shown.class != .discrete) {
            _ = writeTextColor(table, tape, node + 1, node, colorOf(v, 0));
        },
        .translate, .rotate, .scale, .offset_distance => {
            const found = tape.transformOf(node) orelse return false;
            const individual = &tape.declaredTransforms()[found].individual;
            switch (property) {
                .offset_distance => individual.distance = .{ .distance = .{ .px = v[0], .percent = v[1] } },
                .translate => individual.translate = if (shown.is_none) null else .{ .x = .{ .px = v[0], .percent = v[1] }, .y = .{ .px = v[2], .percent = v[3] }, .z = v[4] },
                .rotate => individual.rotate = if (shown.is_none) null else .{ .axis = .{ .x = v[0], .y = v[1], .z = v[2] }, .angle = v[3] },
                .scale => individual.scale = if (shown.is_none) null else .{ .x = v[0], .y = v[1], .z = v[2] },
                else => unreachable,
            }
        },
        .margin, .min_width, .max_width, .min_height, .max_height, .flex_basis => {
            if (shown.eql(calculated)) return false;
            if (shown.eql(stretch)) {
                writeStretch(table, tape, node, property);
                return false;
            }
            const found = rareLayoutOf(tape, node) orelse return false;
            const record = &tape.rare_layouts.items[found];
            // A value between a length and a percentage keeps both parts
            // where the take-in gave the record lengths of its own.
            const lengths = lengthsAt(tape, node);
            switch (property) {
                .margin => {
                    if (lengths) |found_lengths| found_lengths.calculations.margin = .{};
                    record.margin = sidesOf(style.Margin, shown, if (lengths) |found_lengths| &found_lengths.margin else null);
                    if (record.margin.mayOverlap()) tape.layout_scratch.?.may_overlap = true;
                },
                inline .min_width, .max_width, .min_height, .max_height => |limit| {
                    const name = @tagName(limit);
                    if (lengths) |found_lengths| {
                        const mixed = mixedOf(v, 0);
                        @field(record, name) = mixed.length;
                        @field(found_lengths, name) = mixed.offset;
                        @field(found_lengths.calculations, name) = null;
                    } else {
                        @field(record, name) = lengthOf(v, 0);
                    }
                },
                .flex_basis => {
                    record.flex.basis = flexBasisOf(shown);
                    if (lengths) |found_lengths| {
                        found_lengths.basis = if (record.flex.basis == .percent) v[0] else 0;
                        found_lengths.calculations.basis = null;
                    }
                },
                else => unreachable,
            }
        },
        .inset => {
            if (shown.eql(calculated)) return false;
            const found = positionOf(tape, node) orelse return false;
            const lengths = lengthsAt(tape, node);
            if (lengths) |found_lengths| found_lengths.calculations.inset = .{};
            tape.positionScratch().?.records.items[found].inset = sidesOf(style.Inset, shown, if (lengths) |found_lengths| &found_lengths.inset else null);
        },
        // The transform record points at the element's motion path, so a
        // motion of its turn points it at a copy that the table keeps.
        .offset_rotate => {
            const found = tape.transformOf(node) orelse return false;
            const stored = table.stored.get(.{ .element = nodes.items(.key)[node], .property = property }) orelse return false;
            const own = stored.own.offset orelse return false;
            const individual = &tape.declaredTransforms()[found].individual;
            individual.offset = if (shown.eql(stored.declared)) own else moved: {
                stored.offset = own.*;
                stored.offset.rotate = rotationOf(shown);
                break :moved &stored.offset;
            };
        },
        // A new filter list or clip path draws other layers, which the
        // records of the element cannot say, so the view paints again.
        .filter, .backdrop_filter, .clip_path => {
            const index = tape.decorOf(node) orelse return false;
            const stored = table.stored.get(.{ .element = nodes.items(.key)[node], .property = property }) orelse return false;
            const effect = &tape.decors.items[index].effect;
            const is_own = shown.eql(stored.declared);
            if (shown.class == .discrete and !shown.is_none and !is_own) return false;
            if (property == .filter) {
                effect.filter = if (is_own) stored.own.filters else if (shown.class == .filters) shown.held.filters.* else filtersOf(shown, &stored.filters);
            } else if (property == .backdrop_filter) {
                effect.backdrop_filter = if (is_own) stored.own.filters else if (shown.class == .filters) shown.held.filters.* else filtersOf(shown, &stored.filters);
            } else if (is_own) {
                effect.clip_path = stored.own.clip;
            } else if (shown.is_none) {
                effect.clip_path = null;
            } else {
                stored.clip = .{ .outer = clipOf(shown) };
                effect.clip_path = &stored.clip.outer;
            }
            return true;
        },
        .border_shape => return writeBorderShape(table, tape, node, shown),
        // What an element gives its text paints its view again.
        .text_decoration_color => {
            if (shown.class == .discrete) return false;
            const index = tape.decorOf(node) orelse return false;
            const at = tape.decors.items[index].effect.text_decoration;
            if (at == 0) return false;
            tape.decorations.?.entries.items[at - 1].declared.color = colorOf(v, 0);
            return true;
        },
        .text_shadow => {
            const declared = tape.text_shadows orelse return false;
            const entry = declared.find(node) orelse return false;
            const items = shown.items();
            const list = items.slice();
            entry.moved = if (list.len == 1) .{ .one = list[0].toText() } else .{ .list = if (list.len == 0) &.{} else listsOf(table, nodes.items(.key)[node], property).?.textsOf(list) };
            return true;
        },
        // A visibility that flips paints the view again, and one that does
        // not asks for nothing.
        .visibility => {
            const record = inheritedOf(tape, node) orelse return false;
            const next = visibilityOf(v);
            const was = record.moved_visibility;
            record.moveVisibility(next);
            return was != next;
        },
        // An outline that draws nothing before and after paints nothing again.
        .outline_color, .outline_width, .outline_offset, .outline_style => {
            const index = tape.decorOf(node) orelse return false;
            const held = &tape.decors.items[index].effect.outline;
            const was: style.Outline = held.* orelse .{ .style = .none };
            var outline = was;
            switch (property) {
                .outline_color => if (shown.class == .discrete) return false else {
                    outline.color = colorOf(v, 0);
                },
                .outline_width => outline.width = line_snap.snapped(@max(v[0], 0), table.scale),
                .outline_offset => outline.offset = v[0],
                .outline_style => outline.style = @fromBackingInt(@intFromFloat(v[0])),
                else => unreachable,
            }
            held.* = outline;
            return (!was.style.isNone() or !outline.style.isNone()) and !std.meta.eql(was, outline);
        },
        .pointer_events => {
            const record = inheritedOf(tape, node) orelse return false;
            const next: style.PointerEvents.Declared = .fromOptional(pointerEventsOf(v));
            const was = record.moved_pointer_events;
            record.moved_pointer_events = next;
            return was != next;
        },
        inline .transform_origin, .perspective_origin => |origin| return writeOrigin(tape, node, origin, v),
        inline .background_position_x, .background_position_y, .background_size => |layered| return writeLayers(table, tape, node, layered, shown),
        .object_position => return writePicture(table, tape, node, shown),
    }
    return false;
}

fn numbers(comptime n: usize, values: [n]f32) Shown {
    var vector: Vector = @splat(0);
    inline for (values, 0..) |value, i| vector[i] = value;
    return .{ .vector = vector };
}

/// A color as CSS interpolates it: in gamma-encoded sRGB, with its alpha
/// multiplied in, as css-color-4 §12 has it for the legacy colors every
/// `Color` is.
fn colorShown(color: Color) Shown {
    var vector: Vector = @splat(0);
    writeColor(&vector, 0, color);
    return .{ .vector = vector };
}

/// The color of a border, or the colors of its sides in `list`, each of which
/// two of its items hold.
fn borderColorsShown(color: Color, by_side: ?*const style.BorderColors, list: *length_lists.List) Shown {
    const colors = by_side orelse return colorShown(color);
    list.* = .{};
    for (colors.sides(), 0..) |side, i| {
        const values: [@typeInfo(Vector).vector.len]f32 = colorShown(side).vector;
        list.items[2 * i ..][0..2].* = colorPair(values[0..4].*);
    }
    return .ofLengths(list);
}

/// The four numbers of a color as two items of a list, whose parts move each on
/// its own as they do.
fn colorPair(values: [4]f32) [2]style.paint.AnyDistance {
    return .{ .{ .distance = .{ .px = values[0], .percent = values[1] } }, .{ .distance = .{ .px = values[2], .percent = values[3] } } };
}

/// The color that `colorPair` gives `pair` of.
fn colorIn(pair: *const [2]style.paint.AnyDistance) Color {
    return colorOf(numbers(4, .{ pair[0].distance.px, pair[0].distance.percent, pair[1].distance.px, pair[1].distance.percent }).vector, 0);
}

/// Writes `color` from `at` on, for `colorOf` to read, in gamma-encoded sRGB
/// with its alpha multiplied in.
pub fn writeColor(vector: *Vector, comptime at: usize, color: Color) void {
    const alpha = @as(f32, @floatFromInt(color.a)) / 255;
    vector[at] = @as(f32, @floatFromInt(color.r)) / 255 * alpha;
    vector[at + 1] = @as(f32, @floatFromInt(color.g)) / 255 * alpha;
    vector[at + 2] = @as(f32, @floatFromInt(color.b)) / 255 * alpha;
    vector[at + 3] = alpha;
}

/// The color whose numbers start at `at` of `vector`, its alpha divided
/// out, each channel held within its range.
pub fn colorOf(vector: Vector, comptime at: usize) Color {
    const alpha = std.math.clamp(vector[at + 3], 0, 1);
    const a: u8 = @intFromFloat(@round(alpha * 255));
    if (a == 0) return .transparent;
    return .{ .r = level(vector[at] / alpha), .g = level(vector[at + 1] / alpha), .b = level(vector[at + 2] / alpha), .a = a };
}

/// The color `t` of the way from `a` to `b`, mixed as `writeColor` says.
pub fn mixColors(a: Color, b: Color, t: f32) Color {
    var from: Vector = @splat(0);
    var to: Vector = @splat(0);
    writeColor(&from, 0, a);
    writeColor(&to, 0, b);
    return colorOf(from + (to - from) * @as(Vector, @splat(t)), 0);
}

fn level(channel: f32) u8 {
    return @intFromFloat(@round(std.math.clamp(channel, 0, 1) * 255));
}

/// A shadow as CSS interpolates it, where `none` is a transparent shadow
/// with no offset, blur or spread (css-backgrounds-3 §box-shadow).
fn shadowShown(shadow: ?style.Shadow) Shown {
    const item: shadows.Item = .of(shadow orelse return .{ .is_none = true, .class = .shadow, .held = .{ .list = null } });
    return .ofShadow(item.numbers, if (item.is_inset) .inset_shadow else .shadow);
}

/// The shadows of `list`, which the lists of an element keep.
fn shadowsShown(list: *const shadows.List) Shown {
    return .{ .class = .shadow, .is_none = list.items.len == 0, .held = .{ .list = list } };
}

fn edgesShown(edges: geometry.Edges) Shown {
    return numbers(4, .{ edges.top, edges.right, edges.bottom, edges.left });
}

fn edgesOf(vector: Vector) geometry.Edges {
    return .{ .top = @max(vector[0], 0), .right = @max(vector[1], 0), .bottom = @max(vector[2], 0), .left = @max(vector[3], 0) };
}

fn plus(a: geometry.Edges, b: geometry.Edges) geometry.Edges {
    return .{ .top = a.top + b.top, .right = a.right + b.right, .bottom = a.bottom + b.bottom, .left = a.left + b.left };
}

fn minus(a: geometry.Edges, b: geometry.Edges) geometry.Edges {
    return .{ .top = a.top - b.top, .right = a.right - b.right, .bottom = a.bottom - b.bottom, .left = a.left - b.left };
}

/// A size as CSS interpolates it: a length and a percentage move, and
/// anything else, such as `auto`, does not.
fn sizingShown(sizing: style.Sizing) Shown {
    return switch (sizing) {
        .fixed => |length| .{ .vector = numbers(1, .{length}).vector, .class = .fixed },
        .percent => |fraction| .{ .vector = numbers(2, .{ 0, fraction }).vector, .class = .percent },
        .fit => |bounds| .{ .vector = numbers(3, .{ 0, bounds.min, bounds.max }).vector, .class = .discrete },
        .grow => |weight| .{ .vector = numbers(2, .{ 1, weight }).vector, .class = .discrete },
        .min_content => .{ .vector = numbers(1, .{2}).vector, .class = .discrete },
        .max_content => .{ .vector = numbers(1, .{3}).vector, .class = .discrete },
        .fit_content => |limit| .{ .vector = numbers(3, .{ 4, limit.px, limit.percent }).vector, .class = .discrete },
    };
}

/// A size, or the sides of a margin or an inset, that only layout works out,
/// such as those of an anchor function. It moves to no other, and `write` leaves
/// what the element declares.
const calculated: Shown = .{ .vector = numbers(1, .{-1}).vector, .class = .discrete };

/// The size `stretch`, which moves over the room that it fills.
const stretch: Shown = .{ .vector = numbers(1, .{-2}).vector, .class = .discrete };

/// The keyword of the size of content that `sizing` is, `none` for a length, or
/// null for one that no motion is over, as `fit-content()` is.
fn basisOfSizing(sizing: style.Sizing) ?length_lists.List.Basis {
    return switch (sizing) {
        .fixed, .percent => .none,
        .fit => if (std.meta.eql(sizing, style.Sizing.auto)) .auto else null,
        .grow => null,
        .min_content => .min_content,
        .max_content => .max_content,
        .fit_content => if (std.meta.eql(sizing, style.Sizing.fit_content_stretch)) .fit_content else null,
    };
}

/// `basisOfSizing` for `length`, the limit `property`, of which a maximum of
/// `none` is no size.
fn basisOfLimit(length: style.Length, property: Property) ?length_lists.List.Basis {
    return switch (length) {
        .fixed, .percent => .none,
        .auto => if (property == .min_width or property == .min_height) .auto else null,
        .min_content => .min_content,
        .max_content => .max_content,
        .fit_content => .fit_content,
    };
}

/// A size that `calculation` stands in for, over `basis` where it is over a size
/// of content. `list` is as `read` has it.
fn calculationShown(calculation: *const style.Calculation, basis: ?length_lists.List.Basis, list: *length_lists.List) Shown {
    if (calculation.* == .stretch) return stretch;
    // One nested too deep is what each end of a jump shows.
    const is_nested = calculation.* == .mix and calculation.mix.is_nested;
    const shown = listShown(&.{.{ .calculation = calculation }}, list);
    list.basis = switch (calculation.over()) {
        .length => .none,
        .content => basis orelse return calculated,
        .stretch => .stretch,
    };
    return if (is_nested) .ofLengths(list) else shown;
}

/// `items`, of which a function gives one, in `list`, or `calculated` where one
/// of them does not move (css-values-4 §combine-math).
fn listShown(items: []const style.paint.AnyDistance, list: *length_lists.List) Shown {
    list.* = .of(items);
    return if (list.isMovable()) .ofLengths(list) else calculated;
}

/// `write` for lengths of which a function gives some. Out of line, as few
/// motions have one.
noinline fn writeLengths(table: *const Table, tape: *Tape, node: u32, property: Property, list: *const length_lists.List) void {
    const items = &list.items;
    switch (property) {
        inline .width, .height, .min_width, .max_width, .min_height, .max_height => |size| {
            // Where a motion starts or ends, the function weighs nothing.
            const calculation = items[0].calculation orelse {
                const distance = items[0].distance;
                _ = write(table, tape, node, property, .{ .vector = numbers(2, .{ distance.px, distance.percent }).vector, .class = if (distance.percent == 0) .fixed else .percent });
                return;
            };
            // The take-in gave the element lengths of its own.
            const held = lengthsAt(tape, node) orelse return;
            const record = &tape.rare_layouts.items[rareLayoutOf(tape, node).?];
            const name = @tagName(size);
            const is_limit = size != .width and size != .height;
            const field = &@field(if (is_limit) record else &tape.nodes.items(.layout)[node], name);
            field.* = switch (list.basis) {
                .none, .share, .stretch => .{ .percent = 0 },
                .auto => .auto,
                .min_content => .min_content,
                .max_content => .max_content,
                .fit_content => if (is_limit) .fit_content else .fit_content_stretch,
            };
            if (calculation.isContent()) {
                @field(held, name) = 0;
                @field(held.calculations, name) = null;
                return;
            }
            // Layout asks for the calculation where the record says so.
            if (list.basis.isKeyword() and record.aspect_ratio == 0) record.aspect_ratio = Tape.RareLayout.calculated_ratio;
            @field(held, name) = style.Calculation.placeholder;
            @field(held.calculations, name) = calculation;
            tape.layout_scratch.?.has_calculation = true;
        },
        .flex_basis => {
            const calculation = items[0].calculation orelse {
                const distance = items[0].distance;
                _ = write(table, tape, node, property, .{ .vector = numbers(2, .{ distance.px, distance.percent }).vector, .class = if (distance.percent == 0) .fixed else .percent });
                return;
            };
            const found = rareLayoutOf(tape, node) orelse return;
            const held = lengthsAt(tape, node) orelse return;
            tape.rare_layouts.items[found].flex.basis = .{ .percent = 0 };
            held.basis = style.Calculation.placeholder;
            held.calculations.basis = calculation;
            tape.layout_scratch.?.has_calculation = true;
        },
        .margin => {
            const found = rareLayoutOf(tape, node) orelse return;
            const held = lengthsAt(tape, node) orelse return;
            tape.rare_layouts.items[found].margin = sidesIn(style.Margin, list, &held.margin, &held.calculations.margin);
            tape.layout_scratch.?.has_calculation = true;
            tape.layout_scratch.?.may_overlap = true;
        },
        .inset => {
            const found = positionOf(tape, node) orelse return;
            const held = lengthsAt(tape, node) orelse return;
            tape.positionScratch().?.records.items[found].inset = sidesIn(style.Inset, list, &held.inset, &held.calculations.inset);
            tape.layout_scratch.?.has_calculation = true;
        },
        .padding => {
            writePadding(tape, node, .ofLengths(list));
            tape.layout_scratch.?.has_calculation = true;
        },
        .row_gap, .column_gap => {
            writeGap(table, tape, node, property, .ofLengths(list));
            tape.layout_scratch.?.has_calculation = true;
        },
        .translate => {
            const found = tape.transformOf(node) orelse return;
            const stored = table.stored.get(.{ .element = tape.nodes.items(.key)[node], .property = property }) orelse return;
            stored.place = .{ .x = items[0], .y = items[1] };
            tape.declaredTransforms()[found].individual.translate = .{ .z = items[2].distance.px, .calculated = &stored.place };
        },
        .offset_distance => {
            const found = tape.transformOf(node) orelse return;
            tape.declaredTransforms()[found].individual.distance = items[0];
        },
        .transform_origin, .perspective_origin => {
            const origin = originOf(tape, node, property) orelse return;
            const stored = table.stored.get(.{ .element = tape.nodes.items(.key)[node], .property = property }) orelse return;
            stored.place = .{ .x = items[0], .y = items[1] };
            origin.* = .{ .z = items[2].distance.px, .calculated = &stored.place };
        },
        else => unreachable,
    }
}

/// Gives the size `property` of element `node` of `tape` the size `stretch`.
/// Out of line, as few motions show one.
noinline fn writeStretch(table: *const Table, tape: *Tape, node: u32, property: Property) void {
    writeLengths(table, tape, node, property, &.of(&.{.{ .calculation = &style.Calculation.filled }}));
}

/// Whether a length of some element of `tape` may have a calculation.
fn hasCalculation(tape: *const Tape) bool {
    return if (tape.layout_scratch) |scratch| scratch.has_calculation else false;
}

/// The width or the height `sizing` of element `node` of `tape`, marked
/// when its lengths say that it was written as `calc-size()`.
fn sizeShown(tape: *const Tape, node: u32, sizing: style.Sizing, comptime property: Property, list: *length_lists.List) Shown {
    var shown = sizingShown(sizing);
    if (lengthsAt(tape, node)) |lengths| {
        const name = @tagName(property);
        const is_calc_size = @field(lengths, "is_" ++ name ++ "_calc_size");
        if (sizing != .fixed) if (@field(lengths.calculations, name)) |calculation| return calculatedSize(calculation, sizing, is_calc_size, list);
        if (sizing == .percent) shown.vector[0] = @field(lengths, name);
        shown.is_calc_size = is_calc_size;
    }
    return shown;
}

/// The width or the height that `calculation` stands in for beside `sizing`,
/// and that a `calc-size()` gives where `is_calc_size` says so.
fn calculatedSize(calculation: *const style.Calculation, sizing: style.Sizing, is_calc_size: bool, list: *length_lists.List) Shown {
    const shown = calculationShown(calculation, basisOfSizing(sizing), list);
    // Only one with a percentage is no length by now.
    if (is_calc_size and shown.class == .lengths and list.basis == .none) list.basis = .share;
    return shown;
}

/// What `allows` lets `property` do between `before` and `after`: a size moves
/// over a size of content as `movesOverContent` says, and no value flips to or
/// from what only layout works out.
fn allowsBetween(allows: Allows, property: Property, before: Shown, after: Shown) Allows {
    return .{
        .keywords = movesOverContent(property, before, after, allows.keywords),
        .discrete = allows.discrete and !before.eql(calculated) and !after.eql(calculated),
    };
}

/// The size `shown` gives element `node` of `tape`. A size of content needs
/// a rare layout record, which the take-in gives the element, and one with
/// none shows `auto`.
fn shownSizing(tape: *const Tape, node: u32, shown: Shown) style.Sizing {
    const sizing = sizingOf(shown);
    if (!sizing.isIntrinsic()) return sizing;
    return if (rareLayoutOf(tape, node) != null) sizing else .auto;
}

fn sizingOf(shown: Shown) style.Sizing {
    const v = shown.vector;
    return switch (shown.class) {
        .fixed, .number, .other, .shadow, .inset_shadow, .current_shadow => .{ .fixed = @max(v[0], 0) },
        // Layout bounds the sum of a share and pixels.
        .percent => .{ .percent = if (v[0] == 0) @max(v[1], 0) else v[1] },
        .discrete => if (v[0] == 0)
            .{ .fit = .{ .min = v[1], .max = v[2] } }
        else if (v[0] == 1)
            .{ .grow = v[1] }
        else if (v[0] == 2)
            .min_content
        else if (v[0] == 3)
            .max_content
        else
            .{ .fit_content = .{ .px = v[1], .percent = v[2] } },
        .shape, .border, .lengths, .filters, .oklab, .oklab_guest => unreachable,
    };
}

/// The value of `property` that `keyframe` sets, which sets it, for
/// element `node` of `tape`. `list` is as `read` has it.
fn encodeKeyframe(keyframe: *const style.Keyframe, property: Property, tape: *const Tape, node: u32, list: *length_lists.List) Shown {
    return switch (property) {
        .transform => unreachable,
        .background => colorShown(keyframe.background.?),
        .border_color => borderColorsShown(keyframe.border_color.?, if (keyframe.lengthsOf().border_colors) |*colors| colors else null, list),
        .radius => radiiShown(keyframe.radius.?, keyframe.lengthsOf().radii orelse &@splat(.box), list),
        .shadow => shadowShown(if (keyframe.shadow.?.len == 0) null else keyframe.shadow.?[0]),
        .opacity => numbers(1, .{keyframe.opacity.?}),
        inline .width, .height => |size| keyframeSize(keyframe, size, list),
        .padding => pairsShown(keyframe.padding.?, keyframe.lengthsOf().padding_share, &keyframe.lengthsOf().calculations.padding, list),
        inline .row_gap, .column_gap => |gap| if (@field(keyframe, @tagName(gap)).?) |distance| distanceShown(distance, list) else normal,
        .border_widths => edgesShown(keyframe.border_widths.?),
        .color => colorShown(keyframe.color.?),
        .translate => translateShown(keyframe.translate.?, list),
        .rotate => rotateShown(keyframe.rotate.?),
        .scale => scaleShown(keyframe.scale.?),
        inline .margin, .inset => |sides| {
            const lengths = keyframe.lengthsOf();
            return sidesShown(@field(keyframe, @tagName(sides)).?, @field(lengths, @tagName(sides)), &@field(lengths.calculations, @tagName(sides)), list);
        },
        inline .min_width, .max_width, .min_height, .max_height => |limit| if (@field(keyframe.lengthsOf().calculations, @tagName(limit))) |calculation|
            calculationShown(calculation, basisOfLimit(@field(keyframe, @tagName(limit)).?, limit), list)
        else
            lengthShown(@field(keyframe, @tagName(limit)).?, @field(keyframe.lengthsOf(), @tagName(limit))),
        .flex_basis => flexBasisShown(keyframe.flex_basis.?, keyframe.lengthsOf().basis, keyframe.lengthsOf().calculations.basis, list),
        inline .filter, .backdrop_filter => |filters| filtersShown(&@field(keyframe, @tagName(filters)).?),
        .clip_path => clipShown(if (keyframe.clip_path.?) |*clip| clip else null),
        .border_shape => borderShown(keyframe.border_shape.?),
        .offset_distance => distanceShown(keyframe.offset_distance.?, list),
        .offset_rotate => rotationShown(keyframe.offset_rotate.?),
        .text_decoration_color => colorShown(keyframe.text_decoration_color.?),
        // One in `currentcolor` takes the color of the element's text as it
        // shows when the keyframe is read, its motion included (css-color-4
        // §currentcolor-color).
        .text_shadow => textShadowOf(keyframe.text_shadow.?, currentOf(tape, node)),
        .visibility => visibilityShown(keyframe.visibility.?),
        .outline_color => colorShown(keyframe.outline_color.?),
        .outline_width => numbers(1, .{keyframe.outline_width.?}),
        .outline_offset => numbers(1, .{keyframe.outline_offset.?}),
        .outline_style => outlineStyleShown(keyframe.outline_style.?),
        .pointer_events => pointerEventsShown(keyframe.pointer_events.?),
        inline .transform_origin, .perspective_origin => |origin| pivotShown(@field(keyframe, @tagName(origin)).?, list),
        inline .background_position_x, .background_position_y => |axis| placesShown(@field(keyframe, @tagName(axis)).?, list),
        .background_size => sizesShown(keyframe.background_size.?, list),
        .object_position => placeShown(keyframe.object_position.?, list),
    };
}

/// The width or the height that `keyframe` sets. `list` is as `read` has it.
fn keyframeSize(keyframe: *const style.Keyframe, comptime property: Property, list: *length_lists.List) Shown {
    const lengths = keyframe.lengthsOf();
    const sizing = @field(keyframe, @tagName(property)).?;
    const is_calc_size = @field(lengths, "is_" ++ @tagName(property) ++ "_calc_size");
    if (@field(lengths.calculations, @tagName(property))) |calculation| return calculatedSize(calculation, sizing, is_calc_size, list);
    var shown = sizingShown(sizing);
    if (shown.class == .percent) shown.vector[0] = @field(lengths, @tagName(property));
    shown.is_calc_size = is_calc_size;
    return shown;
}

/// A length as CSS interpolates a `<length-percentage>`: its pixels and its
/// fraction of the parent, each on its own (css-values-4 §combine-math),
/// with `offset` the pixels a percentage adds. `auto`, `none` and a size of
/// content do not move.
fn lengthShown(length: style.Length, offset: f32) Shown {
    return switch (length) {
        .auto => .{ .vector = numbers(2, .{ -std.math.inf(f32), 0 }).vector, .class = .discrete },
        .fixed => |px| numbers(2, .{ px, 0 }),
        .percent => |fraction| numbers(2, .{ offset, fraction }),
        .min_content => .{ .vector = numbers(2, .{ -std.math.inf(f32), 1 }).vector, .class = .discrete },
        .max_content => .{ .vector = numbers(2, .{ -std.math.inf(f32), 2 }).vector, .class = .discrete },
        .fit_content => .{ .vector = numbers(2, .{ -std.math.inf(f32), 3 }).vector, .class = .discrete },
    };
}

/// The basis of a flex item as CSS interpolates it (css-flexbox-1 §7.2.3), as a
/// width moves, with `offset` the pixels that a percentage adds. `list` is as
/// `read` has it.
fn flexBasisShown(basis: style.Basis, offset: f32, calculation: ?*const style.Calculation, list: *length_lists.List) Shown {
    if (calculation) |found| return calculationShown(found, null, list);
    return switch (basis) {
        .fixed => |px| .{ .vector = numbers(1, .{px}).vector, .class = .fixed },
        .percent => |fraction| .{ .vector = numbers(2, .{ offset, fraction }).vector, .class = .percent },
        .auto, .content, .min_content, .max_content, .fit_content => .{ .vector = numbers(1, .{@floatFromInt(@backingInt(basis))}).vector, .class = .discrete },
    };
}

/// The basis that `shown` holds, whose vector has the pixels that a percentage
/// adds.
fn flexBasisOf(shown: Shown) style.Basis {
    const v = shown.vector;
    if (shown.class == .fixed) return .{ .fixed = @max(v[0], 0) };
    // Layout bounds the sum of a share and pixels.
    if (shown.class == .percent) return .{ .percent = if (v[0] == 0) @max(v[1], 0) else v[1] };
    return switch (@as(std.meta.Tag(style.Basis), @fromBackingInt(@intFromFloat(v[0])))) {
        .fixed, .percent => unreachable,
        inline else => |keyword| keyword,
    };
}

/// A length and the pixels it adds to its percentage, as a field and
/// `style.Lengths` hold the two parts of a `<length-percentage>`.
const Mixed = struct { length: style.Length, offset: f32 = 0 };

/// The length the two numbers of `vector` from `at` on hold, as
/// `lengthShown` wrote them: a percentage with the pixels it adds where it
/// has both, as `calc(10px + 50%)` is.
fn mixedOf(vector: Vector, comptime at: usize) Mixed {
    const px = vector[at];
    const fraction = vector[at + 1];
    if (px == -std.math.inf(f32)) {
        return .{ .length = if (fraction == 1) .min_content else if (fraction == 2) .max_content else if (fraction == 3) .fit_content else .auto };
    }
    if (fraction == 0) return .{ .length = .{ .fixed = px } };
    return .{ .length = .{ .percent = fraction }, .offset = px };
}

/// The length `mixedOf` reads, for a field with nowhere to keep the pixels
/// a percentage adds: a value with both takes the side it is nearer.
fn lengthOf(vector: Vector, comptime at: usize) style.Length {
    const mixed = mixedOf(vector, at);
    if (mixed.offset == 0) return mixed.length;
    return if (@abs(mixed.offset) >= @abs(mixed.length.percent) * 100) .{ .fixed = mixed.offset } else mixed.length;
}

const side_names = .{ "top", "right", "bottom", "left" };

/// The four sides of a margin or an inset, each as `lengthShown` holds a
/// length with what `offsets` adds to its percentage, and those that are
/// `auto` in `autos`, with numbers of zero. Where `calculations` has any, all
/// four go into `list`.
fn sidesShown(sides: anytype, offsets: geometry.Edges, calculations: *const style.CalculatedSides, list: *length_lists.List) Shown {
    var vector: Vector = @splat(0);
    var autos: u4 = 0;
    inline for (side_names, 0..) |side, i| {
        const length: style.Length = @field(sides, side);
        if (length == .auto) {
            autos |= @as(u4, 1) << i;
        } else {
            const one = lengthShown(length, @field(offsets, side));
            vector[i * 2] = one.vector[0];
            vector[i * 2 + 1] = one.vector[1];
        }
    }
    const shown: Shown = .{ .vector = vector, .autos = autos };
    return if (calculations.isAny()) calculatedSides(shown, calculations, list) else shown;
}

/// The four sides of a padding, each as its pixels and its share. `calculations`
/// and `list` are as `sidesShown` has them.
fn pairsShown(sides: geometry.Edges, shares: geometry.Edges, calculations: *const style.CalculatedSides, list: *length_lists.List) Shown {
    var vector: Vector = @splat(0);
    inline for (side_names, 0..) |side, i| {
        vector[i * 2] = @field(sides, side);
        vector[i * 2 + 1] = @field(shares, side);
    }
    const shown: Shown = .{ .vector = vector };
    return if (calculations.isAny()) calculatedSides(shown, calculations, list) else shown;
}

/// `shown`, four sides, with those that `calculations` gives, in `list`. Out of
/// line, as few sides have one.
noinline fn calculatedSides(shown: Shown, calculations: *const style.CalculatedSides, list: *length_lists.List) Shown {
    list.* = shown.lengthList();
    inline for (side_names, 0..) |side, i| {
        if (@field(calculations, side)) |calculation| list.items[i] = .{ .calculation = calculation };
    }
    return if (list.isMovable()) .ofLengths(list) else calculated;
}

/// The sides that `list` holds, with what each adds to its percentage in
/// `offsets` and the function that gives it in `calculations`.
fn sidesIn(comptime T: type, list: *const length_lists.List, offsets: *geometry.Edges, calculations: *style.CalculatedSides) T {
    var sides: T = .{};
    inline for (side_names, 0..) |side, i| {
        const item = &list.items[i];
        const mixed: style.Mixed(style.Length) = if ((list.autos & (@as(u4, 1) << i)) != 0)
            .{ .length = .auto }
        else if (item.calculation) |calculation|
            .calculatedSide(calculation)
        else if (item.distance.percent == 0)
            .{ .length = .{ .fixed = item.distance.px } }
        else
            .{ .length = .{ .percent = item.distance.percent }, .offset = item.distance.px };
        @field(sides, side) = mixed.length;
        @field(offsets, side) = mixed.offset;
        @field(calculations, side) = mixed.calculation;
    }
    return sides;
}

/// The sides `sidesShown` wrote into `shown`, and in `offsets`, when it is
/// not null, what each adds to its percentage. With no `offsets`, a side
/// with both takes the part it is nearer.
fn sidesOf(comptime T: type, shown: Shown, offsets: ?*geometry.Edges) T {
    const v = shown.vector;
    var sides: T = .{};
    inline for (side_names, 0..) |side, i| {
        if ((shown.autos & (@as(u4, 1) << i)) != 0) {
            @field(sides, side) = .auto;
            if (offsets) |found| @field(found, side) = 0;
        } else if (offsets) |found| {
            const mixed = mixedOf(v, i * 2);
            @field(sides, side) = mixed.length;
            @field(found, side) = mixed.offset;
        } else {
            @field(sides, side) = lengthOf(v, i * 2);
        }
    }
    return sides;
}

const testing = std.testing;
const Harness = @import("testing.zig").Harness;
const Ui = @import("Ui.zig");
const pi = std.math.pi;

const linear_second: style.Transition = .{ .timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .linear } } };

/// A card seen through a perspective, which turns over in a second when
/// `flipped` says, with a face on each side.
const Card = struct {
    pub const Props = struct {
        flipped: *const bool,
        renders: *u32,
        /// Changes with `flipped` where a parent mounts the card.
        revision: u32 = 0,
    };

    pub fn render(_: *Card, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill, .align_main = .center, .align_cross = .center, .perspective = 600 });
        defer ui.close(page);
        const card = ui.open(.{
            .id = .named("card"),
            .width = .{ .fixed = 120 },
            .height = .{ .fixed = 80 },
            .transform_style = .preserve_3d,
            .transform = if (props.flipped.*) .rotationY(pi) else null,
            .transition = &linear_second,
        });
        defer ui.close(card);
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 80 }, .background = .rgb(0x2050c0), .backface_visibility = .hidden, .transform = .rotationY(pi) }));
        // Laid out under the back face, and moved up onto it.
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 80 }, .background = .rgb(0xc03020), .backface_visibility = .hidden, .transform = .translation(.{ .x = 0, .y = -80, .z = 0 }) }));
    }
};

fn expectNear(expected: Mat4, actual: Mat4) !void {
    const rows = [_][2]space.Vec4{ .{ expected.r0, actual.r0 }, .{ expected.r1, actual.r1 }, .{ expected.r2, actual.r2 }, .{ expected.r3, actual.r3 } };
    for (rows) |pair| {
        try testing.expectApproxEqAbs(pair[0].x, pair[1].x, 1e-5);
        try testing.expectApproxEqAbs(pair[0].y, pair[1].y, 1e-5);
        try testing.expectApproxEqAbs(pair[0].z, pair[1].z, 1e-5);
        try testing.expectApproxEqAbs(pair[0].w, pair[1].w, 1e-5);
    }
}

/// The card's transform where CSS's interpolation puts it `fraction` of
/// the way from facing the viewer to turned over.
fn cssFlip(fraction: f32) Mat4 {
    const matrix = motion.matrix;
    return matrix.recompose(matrix.interpolate(matrix.decompose(.identity).?, matrix.decompose(.rotationY(pi)).?, fraction));
}

/// The transform CSS's interpolation of matrices puts `fraction` of the way
/// from `from` to `to`.
fn cssBetween(from: Mat4, to: Mat4, fraction: f32) Mat4 {
    const matrix = motion.matrix;
    return matrix.recompose(matrix.interpolate(matrix.decompose(from).?, matrix.decompose(to).?, fraction));
}

test "the frames of a transition move its plane as CSS interpolates it, and run no body, no layout and no paint" {
    var flipped = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Card, .{ .flipped = &flipped, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 } });
    const core = &driver.window.core;
    try testing.expect(!driver.window.hasFrameTimers());

    flipped = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try testing.expectEqual(1, driver.lastFrame().stats.views_rendered);
    try testing.expect(driver.window.hasFrameTimers());
    const segment = core.views.items(.segment)[0];
    const spatial = &core.scene.spatial.items[segment];
    try expectNear(.identity, spatial.planes.items[0].transform);
    const generation = core.scene.segments.items[segment].generation;
    const held = core.scene.segments.items[spatial.segment].generation;

    for (1..10) |tenth| {
        try harness.advance(.fromMilliseconds(100));
        const frame = driver.lastFrame();
        try testing.expectEqual(1, frame.frames);
        try testing.expectEqual(0, frame.stats.views_rendered);
        try testing.expectEqual(0, frame.stats.layouts);
        try testing.expectEqual(0, frame.stats.segments_painted);
        try testing.expectEqual(generation, core.scene.segments.items[segment].generation);
        try testing.expectEqual(held, core.scene.segments.items[spatial.segment].generation);
        try expectNear(cssFlip(@as(f32, @floatFromInt(tenth)) / 10), spatial.planes.items[0].transform);
        try testing.expect(driver.window.hasFrameTimers());
    }
    try harness.advance(.fromMilliseconds(100));
    try testing.expectEqual(Mat4.rotationY(pi), spatial.planes.items[0].transform);
    try testing.expect(!driver.window.hasFrameTimers());
    try harness.advance(.fromMilliseconds(100));
    try testing.expectEqual(0, driver.lastFrame().frames);
    try testing.expectEqual(2, renders);
}

test "a body that declares the same transform mid-way leaves the transition alone" {
    var flipped = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Card, .{ .flipped = &flipped, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 } });
    const core = &driver.window.core;
    flipped = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(400));
    driver.window.invalidate();
    try harness.advance(.fromMilliseconds(100));
    try testing.expectEqual(1, driver.lastFrame().stats.views_rendered);
    const spatial = &core.scene.spatial.items[core.views.items(.segment)[0]];
    try expectNear(cssFlip(0.5), spatial.planes.items[0].transform);
    try harness.advance(.fromMilliseconds(250));
    try expectNear(cssFlip(0.75), spatial.planes.items[0].transform);
    try harness.advance(.fromMilliseconds(250));
    try testing.expectEqual(Mat4.rotationY(pi), spatial.planes.items[0].transform);
    try testing.expect(!driver.window.hasFrameTimers());
}

test "a new transform mid-way turns the card back from where it is" {
    var flipped = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Card, .{ .flipped = &flipped, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 } });
    const core = &driver.window.core;
    flipped = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(400));
    const spatial = &core.scene.spatial.items[core.views.items(.segment)[0]];
    const shown = spatial.planes.items[0].transform;

    flipped = false;
    driver.window.invalidate();
    try harness.advance(.zero);
    try testing.expectEqual(1, driver.lastFrame().stats.views_rendered);
    try expectNear(shown, spatial.planes.items[0].transform);
    const angle = struct {
        fn of(m: Mat4) f32 {
            return std.math.atan2(@abs(m.r0.z), m.r0.x);
        }
    }.of;
    try harness.advance(.fromMilliseconds(5));
    try testing.expectApproxEqAbs(angle(shown), angle(spatial.planes.items[0].transform), 0.05);
    try testing.expect(driver.window.hasFrameTimers());
    try harness.advance(.fromMilliseconds(1000));
    try testing.expectEqual(Mat4.identity, spatial.planes.items[0].transform);
    try testing.expect(!driver.window.hasFrameTimers());
    try testing.expectEqual(3, renders);
}

test "a view that goes takes its transitions with it" {
    const Host = struct {
        pub const Props = struct { shows: *const bool, flipped: *const bool, renders: *u32 };

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const page = ui.open(.{ .width = .fill, .height = .fill });
            defer ui.close(page);
            if (props.shows.*) _ = ui.mount(Card, .{ .flipped = props.flipped, .renders = props.renders, .revision = @intFromBool(props.flipped.*) }, .{ .id = .named("card"), .width = .fill, .height = .fill });
        }
    };
    var shows = true;
    var flipped = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Host, .{ .shows = &shows, .flipped = &flipped, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 } });
    flipped = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try testing.expectEqual(1, driver.window.core.scene.animations.running);
    shows = false;
    driver.window.invalidate();
    try harness.advance(.fromMilliseconds(100));
    try testing.expectEqual(0, driver.window.core.scene.animations.entries.count());
    try testing.expect(!driver.window.hasFrameTimers());
}

/// A transition of the background alone, in a second, at an even pace.
const color_second: style.Transition = .{ .properties = .initOne(.background), .timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .linear } } };

/// A transition of the width alone, in a second, at an even pace.
const width_second: style.Transition = .{ .properties = .initOne(.width), .timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .linear } } };

/// A swatch that turns from red and 100 wide to blue and 200 wide when `on`
/// says, with the transition and the animation its props name.
const Swatch = struct {
    pub const Props = struct {
        on: *const bool,
        renders: *u32,
        transition: ?*const style.Transition = &color_second,
        animation: ?*const style.Animation = null,
        hover: ?Color = null,
    };

    pub fn render(_: *Swatch, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        ui.close(ui.open(.{
            .id = .named("swatch"),
            .width = .{ .fixed = if (props.on.*) 200 else 100 },
            .height = .{ .fixed = 50 },
            .background = if (props.on.*) .rgb(0x0000ff) else .rgb(0xff0000),
            .hover = .{ .background = props.hover },
            .transition = props.transition,
            .animation = props.animation,
        }));
    }
};

/// The swatch of `driver`'s window as the last frame left it: its record in
/// its view's segment, and its rectangle.
const Drawn = struct { record: scene.Record, rect: geometry.Rect };

fn drawnSwatch(driver: *const Harness.Driver) !Drawn {
    const core = &driver.window.core;
    const found = try driver.find(.{ .id = .named("swatch") });
    const tape = &core.views.items(.tape)[0];
    const node: u32 = @intCast(std.mem.findScalar(Tape.Key, tape.nodes.items(.key), found.key).?);
    const target = tape.targets.items[tape.targetOf(node).?];
    const segment = core.scene.segments.items[core.views.items(.segment)[0]];
    return .{ .record = segment.records.items[target.record], .rect = tape.nodes.items(.rect)[node] };
}

test "the frames of a color transition rewrite the element's record as CSS interpolates the color, and run no body, no layout and no paint" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Swatch, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 } });
    try testing.expect(!driver.window.hasFrameTimers());
    try testing.expectEqual(Color.rgb(0xff0000), (try drawnSwatch(driver)).record.color);

    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try testing.expectEqual(1, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(Color.rgb(0xff0000), (try drawnSwatch(driver)).record.color);
    try testing.expect(driver.window.hasFrameTimers());
    try testing.expectEqual(@as(f32, 200), (try drawnSwatch(driver)).rect.w);

    // css-color-4 §12 mixes the legacy colors in gamma-encoded sRGB: a
    // quarter of the way from red to blue is rgb(191, 0, 64).
    const expected = [_]Color{ .rgb(0xbf0040), .rgb(0x800080), .rgb(0x4000bf) };
    for (expected) |color| {
        try harness.advance(.fromMilliseconds(250));
        const frame = driver.lastFrame();
        try testing.expectEqual(1, frame.frames);
        try testing.expectEqual(0, frame.stats.views_rendered);
        try testing.expectEqual(0, frame.stats.layouts);
        try testing.expectEqual(0, frame.stats.segments_painted);
        try testing.expectEqual(color, (try drawnSwatch(driver)).record.color);
    }
    try harness.advance(.fromMilliseconds(250));
    try testing.expectEqual(Color.rgb(0x0000ff), (try drawnSwatch(driver)).record.color);
    try testing.expect(!driver.window.hasFrameTimers());
    try harness.advance(.fromMilliseconds(100));
    try testing.expectEqual(0, driver.lastFrame().frames);
    try testing.expectEqual(2, renders);
}

test "the frames of a width transition lay the view out again and run no body" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Swatch, .{ .on = &on, .renders = &renders, .transition = &width_second }, .{ .size = .{ .w = 320, .h = 240 } });
    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try testing.expectEqual(@as(f32, 100), (try drawnSwatch(driver)).rect.w);
    try testing.expectEqual(Color.rgb(0x0000ff), (try drawnSwatch(driver)).record.color);
    for ([_]f32{ 125, 150, 175 }) |width| {
        try harness.advance(.fromMilliseconds(250));
        const frame = driver.lastFrame();
        try testing.expectEqual(0, frame.stats.views_rendered);
        try testing.expectEqual(1, frame.stats.layouts);
        try testing.expectEqual(width, (try drawnSwatch(driver)).rect.w);
        try testing.expectEqual(width, (try drawnSwatch(driver)).record.rect.w);
    }
    try harness.advance(.fromMilliseconds(250));
    try testing.expectEqual(@as(f32, 200), (try drawnSwatch(driver)).rect.w);
    try testing.expect(!driver.window.hasFrameTimers());
    try testing.expectEqual(2, renders);
}

test "a transition sent back mid-way reverses from where it shows in the time it has run" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Swatch, .{ .on = &on, .renders = &renders, .transition = &width_second }, .{ .size = .{ .w = 320, .h = 240 } });
    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(400));
    try testing.expectEqual(@as(f32, 140), (try drawnSwatch(driver)).rect.w);

    on = false;
    driver.window.invalidate();
    try harness.advance(.zero);
    // css-transitions-1 §3: back to where it came from, from 140, in the
    // 400 milliseconds it ran, so 20 every 100 milliseconds.
    try testing.expectEqual(@as(f32, 140), (try drawnSwatch(driver)).rect.w);
    try harness.advance(.fromMilliseconds(100));
    try testing.expectEqual(@as(f32, 130), (try drawnSwatch(driver)).rect.w);
    try harness.advance(.fromMilliseconds(200));
    try testing.expectEqual(@as(f32, 110), (try drawnSwatch(driver)).rect.w);
    try harness.advance(.fromMilliseconds(100));
    try testing.expectEqual(@as(f32, 100), (try drawnSwatch(driver)).rect.w);
    try harness.advance(.fromMilliseconds(1));
    try testing.expect(!driver.window.hasFrameTimers());
}

test "a hover look over a transition of the background moves to it and back" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Swatch, .{ .on = &on, .renders = &renders, .hover = .rgb(0xffffff) }, .{ .size = .{ .w = 320, .h = 240 } });
    try driver.hover(.{ .id = .named("swatch") });
    try harness.advance(.zero);
    try testing.expectEqual(Color.rgb(0xff0000), (try drawnSwatch(driver)).record.color);
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(0, driver.lastFrame().stats.segments_painted);
    try testing.expectEqual(Color.rgb(0xff8080), (try drawnSwatch(driver)).record.color);
    try driver.leave();
    try harness.advance(.fromMilliseconds(250));
    try testing.expectEqual(Color.rgb(0xff4040), (try drawnSwatch(driver)).record.color);
    try harness.advance(.fromMilliseconds(250));
    try testing.expectEqual(Color.rgb(0xff0000), (try drawnSwatch(driver)).record.color);
    try testing.expectEqual(1, renders);
}

/// From red to blue and back, through purple at the middle.
const red_blue: style.Keyframes = .{ .name = "red-blue", .frames = &.{
    .{ .offset = 0, .background = .rgb(0xff0000) },
    .{ .offset = 1, .background = .rgb(0x0000ff) },
} };

const alternate_both: style.Animation = .{
    .keyframes = &red_blue,
    .duration = .fromSeconds(1),
    .easing = .linear,
    .delay = .fromSeconds(1),
    .iterations = 2.5,
    .direction = .alternate,
    .fill = .both,
};

test "an alternate animation that fills both ends shows its first keyframe in its delay and holds where it ended" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Swatch, .{ .on = &on, .renders = &renders, .transition = null, .animation = &alternate_both }, .{ .size = .{ .w = 320, .h = 240 } });
    try testing.expectEqual(Color.rgb(0xff0000), (try drawnSwatch(driver)).record.color);
    try testing.expect(driver.window.hasFrameTimers());
    const expected = [_]struct { i64, Color }{
        .{ 500, .rgb(0xff0000) },
        // A quarter into the first iteration, forwards.
        .{ 750, .rgb(0xbf0040) },
        // A quarter into the second, which runs backwards.
        .{ 1000, .rgb(0x4000bf) },
        // Half into the third, forwards, where it ends.
        .{ 1250, .rgb(0x800080) },
        .{ 250, .rgb(0x800080) },
        .{ 5000, .rgb(0x800080) },
    };
    for (expected) |sample| {
        try harness.advance(.fromMilliseconds(sample[0]));
        try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
        try testing.expectEqual(sample[1], (try drawnSwatch(driver)).record.color);
    }
    try testing.expect(!driver.window.hasFrameTimers());
    try testing.expectEqual(1, renders);
}

const forever: style.Animation = .{ .keyframes = &red_blue, .duration = .fromSeconds(1), .easing = .linear, .iterations = std.math.inf(f32) };
const paused: style.Animation = .{ .keyframes = &red_blue, .duration = .fromSeconds(1), .easing = .linear, .iterations = std.math.inf(f32), .play_state = .paused };

/// A swatch whose animation runs or pauses as `on` says.
const Pausing = struct {
    pub const Props = struct { on: *const bool, renders: *u32 };

    pub fn render(_: *Pausing, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        ui.close(ui.open(.{ .id = .named("swatch"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 50 }, .background = .rgb(0x00ff00), .animation = if (props.on.*) &forever else &paused }));
    }
};

test "a paused animation holds where it is and runs on from there" {
    var on = true;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Pausing, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 } });
    try harness.advance(.fromMilliseconds(250));
    try testing.expectEqual(Color.rgb(0xbf0040), (try drawnSwatch(driver)).record.color);
    on = false;
    driver.window.invalidate();
    try harness.advance(.zero);
    try testing.expect(!driver.window.hasFrameTimers());
    try harness.advance(.fromSeconds(10));
    try testing.expectEqual(0, driver.lastFrame().frames);
    try testing.expectEqual(Color.rgb(0xbf0040), (try drawnSwatch(driver)).record.color);
    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try testing.expect(driver.window.hasFrameTimers());
    try harness.advance(.fromMilliseconds(250));
    try testing.expectEqual(Color.rgb(0x800080), (try drawnSwatch(driver)).record.color);
    try harness.advance(.fromMilliseconds(750));
    try testing.expectEqual(Color.rgb(0xbf0040), (try drawnSwatch(driver)).record.color);
    try testing.expect(driver.window.hasFrameTimers());
}

/// A swatch that runs forever inside a scroll container, which can scroll
/// it out of sight.
const Scrolled = struct {
    pub const Props = struct {};

    pub fn render(_: *Scrolled, ui: *Ui, _: Props) !void {
        const page = ui.scroll(.{ .id = .named("page"), .width = .fill, .height = .fill });
        defer ui.close(page);
        ui.close(ui.open(.{ .id = .named("swatch"), .width = .{ .fixed = 100 }, .height = .{ .fixed = 50 }, .background = .rgb(0x00ff00), .animation = &forever }));
        ui.close(ui.open(.{ .width = .{ .fixed = 100 }, .height = .{ .fixed = 1000 } }));
    }
};

test "an animation that runs forever asks for frames only while its element shows" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Scrolled, .{}, .{ .size = .{ .w = 320, .h = 240 } });
    try harness.advance(.fromMilliseconds(100));
    try testing.expect(driver.window.hasFrameTimers());
    try testing.expectEqual(1, driver.lastFrame().frames);
    try driver.scroll(.{ .id = .named("page") }, .{ .x = 0, .y = 400 });
    try harness.advance(.fromMilliseconds(100));
    try testing.expect(!driver.window.hasFrameTimers());
    try harness.advance(.fromMilliseconds(100));
    try testing.expectEqual(0, driver.lastFrame().frames);
    try driver.scroll(.{ .id = .named("page") }, .{ .x = 0, .y = -400 });
    try harness.advance(.fromMilliseconds(100));
    try harness.advance(.fromMilliseconds(100));
    try testing.expect(driver.window.hasFrameTimers());
    try testing.expectEqual(1, driver.lastFrame().frames);
}

test "a warm frame in the middle of a color or a width transition allocates nothing" {
    for ([_]*const style.Transition{ &color_second, &width_second }) |transition| {
        var failing: testing.FailingAllocator = .init(testing.allocator, .{});
        var on = false;
        var renders: u32 = 0;
        var window: TestWindow = try .init(failing.allocator(), testing.io, Swatch, .{ .on = &on, .renders = &renders, .transition = transition }, .{});
        defer window.deinit();
        try window.frame();
        var now: Io.Timestamp = .zero;
        for (0..3) |turn| {
            on = !on;
            window.invalidate();
            for (0..12) |step_index| {
                const before = failing;
                try window.runTimers(now);
                try window.runFrameTimers();
                try window.frame();
                if (turn == 2 and step_index != 0) {
                    try testing.expectEqual(step_index < 10, window.hasFrameTimers());
                    try testing.expectEqual(before.allocations, failing.allocations);
                    try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
                }
                now = now.addDuration(.fromMilliseconds(100));
            }
        }
    }
}

const TestWindow = @import("testing.zig").Window;

/// A swatch styled by the window's sheet, open or closed as `on` says,
/// which `:open` reads.
const Sheeted = struct {
    pub const Props = struct { on: *const bool, renders: *u32 };

    pub fn render(_: *Sheeted, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        ui.close(ui.open(.{ .id = .named("swatch"), .classes = &.{.named("swatch")}, .states = .init(.{ .open = props.on.* }) }));
    }
};

/// The swatch of `driver`'s window as the last frame left it, found by its
/// rectangle among its view's records, since an element that a sheet gives
/// a transition has no target whose record paint keeps.
fn sheetedSwatch(driver: *const Harness.Driver) !Drawn {
    const core = &driver.window.core;
    const found = try driver.find(.{ .id = .named("swatch") });
    const segment = core.scene.segments.items[core.views.items(.segment)[0]];
    for (segment.records.items) |record| {
        if (std.meta.eql(record.rect, found.rect)) return .{ .record = record, .rect = found.rect };
    }
    return .{ .record = undefined, .rect = found.rect };
}

const swatch_sheet =
    \\.swatch { width: 100px; height: 50px; background-color: #ff0000; transition: background-color 1s linear, width 1s linear; }
    \\.swatch:open { background-color: #0000ff; width: 200px; }
;

test "a sheet's transition moves what a state rule of the sheet changes, and runs no body for its frames" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = swatch_sheet });
    try testing.expectEqual(Color.rgb(0xff0000), (try sheetedSwatch(driver)).record.color);
    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try testing.expectEqual(Color.rgb(0xff0000), (try sheetedSwatch(driver)).record.color);
    try testing.expectEqual(@as(f32, 100), (try sheetedSwatch(driver)).rect.w);
    try harness.advance(.fromMilliseconds(250));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(Color.rgb(0xbf0040), (try sheetedSwatch(driver)).record.color);
    try testing.expectEqual(@as(f32, 125), (try sheetedSwatch(driver)).rect.w);
    try harness.advance(.fromMilliseconds(750));
    try testing.expectEqual(Color.rgb(0x0000ff), (try sheetedSwatch(driver)).record.color);
    try testing.expectEqual(@as(f32, 200), (try sheetedSwatch(driver)).rect.w);
    try testing.expect(!driver.window.hasFrameTimers());
    try testing.expectEqual(2, renders);
}

test "a new sheet that changes a value starts its transition" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = swatch_sheet });
    try driver.window.setSheet(
        \\.swatch { width: 100px; height: 50px; background-color: #00ff00; transition: background-color 1s linear; }
    , null);
    try harness.advance(.zero);
    try testing.expectEqual(Color.rgb(0xff0000), (try sheetedSwatch(driver)).record.color);
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(Color.rgb(0x808000), (try sheetedSwatch(driver)).record.color);
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(Color.rgb(0x00ff00), (try sheetedSwatch(driver)).record.color);
    try testing.expectEqual(1, renders);
}

test "a sheet's keyframes, paused part of the way in by a negative delay, show that point at once" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\@keyframes grow { from { width: 100px; background-color: #ff0000; } 50% { background-color: #0000ff; } to { width: 300px; } }
        \\.swatch { height: 50px; width: 10px; background-color: #00ff00; animation: grow 4s linear -1s paused; }
    });
    try testing.expectEqual(Color.rgb(0x800080), (try sheetedSwatch(driver)).record.color);
    try testing.expectEqual(@as(f32, 150), (try sheetedSwatch(driver)).rect.w);
    try testing.expect(!driver.window.hasFrameTimers());
}

test "a size limit of content or auto moves as a discrete value and reads back as itself" {
    inline for (.{ style.Length.auto, style.Length.min_content, style.Length.max_content, style.Length.fit_content }) |length| {
        const shown = lengthShown(length, 0);
        try testing.expectEqual(Shown.Class.discrete, shown.class);
        try testing.expectEqual(length, lengthOf(shown.vector, 0));
    }
}

/// A swatch styled by the window's sheet that holds two boxes, 40 and 60
/// wide, so that its sizes of content differ where it wraps them.
const Wrapped = struct {
    pub const Props = struct {};

    pub fn render(_: *Wrapped, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill, .classes = &.{.named("page")} });
        defer ui.close(page);
        const swatch = ui.open(.{ .id = .named("swatch"), .classes = &.{.named("swatch")} });
        defer ui.close(swatch);
        ui.close(ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 10 } }));
        ui.close(ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 10 } }));
    }
};

/// The width of the swatch of a window of `Wrapped` that reads `sheet`.
fn wrappedWidth(sheet: [:0]const u8) !f32 {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Wrapped, .{}, .{ .size = .{ .w = 320, .h = 240 }, .sheet = sheet });
    return (try driver.find(.{ .id = .named("swatch") })).rect.w;
}

test "a sheet's keyframe that shows a size of content lays the element out at it, as its own declaration of that size does (css-sizing-3 §3.2)" {
    inline for (.{ .{ "min-content", 60 }, .{ "max-content", 100 } }) |size| {
        const animated = try wrappedWidth("@keyframes size { from { width: " ++ size[0] ++ "; } to { width: 300px; } }\n" ++
            ".swatch { flex-direction: row; flex-wrap: wrap; height: 50px; width: 10px; animation: size 4s linear -1s paused; }");
        try testing.expectEqual(@as(f32, size[1]), animated);
        try testing.expectEqual(animated, try wrappedWidth(".swatch { flex-direction: row; flex-wrap: wrap; height: 50px; width: " ++ size[0] ++ "; }"));
    }
    const page = ".page { flex-direction: column; align-items: stretch; }\n";
    try testing.expectEqual(@as(f32, 320), try wrappedWidth(page ++ ".swatch { height: 50px; }"));
    const alone = try wrappedWidth(page ++ "@keyframes size { from { width: max-content; } to { width: 300px; } }\n" ++
        ".swatch { height: 50px; width: 10px; animation: size 4s linear -1s paused; }");
    try testing.expectEqual(try wrappedWidth(page ++ ".swatch { height: 50px; width: max-content; }"), alone);
    try testing.expect(alone < 300);
}

test "each side of an inset moves on its own: one that turns to or from auto jumps, the others move, and a change back reverses them (css-position-3 §3.1)" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { position: absolute; top: 0px; right: 0px; width: 40px; height: 40px; transition: inset 1s linear; }
        \\.swatch:open { top: 40px; left: 20px; right: auto; }
    });
    try testing.expectEqual(@as(f32, 280), (try sheetedSwatch(driver)).rect.x);
    try setOn(&harness, driver, &on, true);
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    var half = (try sheetedSwatch(driver)).rect;
    try testing.expectApproxEqAbs(@as(f32, 20), half.x, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 20), half.y, 0.01);
    try setOn(&harness, driver, &on, false);
    try harness.advance(.fromMilliseconds(250));
    half = (try sheetedSwatch(driver)).rect;
    try testing.expectApproxEqAbs(@as(f32, 280), half.x, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 10), half.y, 0.01);
    try harness.advance(.fromMilliseconds(300));
    try testing.expectEqual(@as(f32, 0), (try sheetedSwatch(driver)).rect.y);
    try testing.expect(!driver.window.hasFrameTimers());
}

test "a margin, an inset and a limit between a length and a percentage move through the sum calc() holds (css-values-4 §combine-math)" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { position: relative; top: 10px; width: 300px; max-width: 300px; height: 40px; margin-left: 20px; transition: margin 1s linear, top 1s linear, max-width 1s linear; }
        \\.swatch:open { top: 50%; margin-left: 50%; max-width: 50%; }
    });
    try setOn(&harness, driver, &on, true);
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    const half = (try sheetedSwatch(driver)).rect;
    try testing.expectApproxEqAbs(@as(f32, 90), half.x, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 65), half.y, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 230), half.w, 0.01);
    try harness.advance(.fromMilliseconds(600));
    const end = (try sheetedSwatch(driver)).rect;
    try testing.expectApproxEqAbs(@as(f32, 160), end.x, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 120), end.y, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 160), end.w, 0.01);
}

/// A transition of the text color alone, in a second, at an even pace.
const color_text_second: style.Transition = .{ .properties = .initOne(.color), .timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .linear } } };

/// A label whose text turns from red to blue when `on` says, with a text
/// of its own color beside, which takes no part.
const Label = struct {
    pub const Props = struct { on: *const bool, renders: *u32 };

    pub fn render(_: *Label, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const label = ui.open(.{ .id = .named("label"), .direction = .row, .padding = .all(4), .transition = &color_text_second });
        defer ui.close(label);
        ui.styleText(.{ .color = if (props.on.*) .rgb(0x0000ff) else .rgb(0xff0000), .size = 10 });
        ui.write("ok", .{});
        ui.write("!", .{ .color = .rgb(0x00ff00) });
    }
};

/// The colors of the glyph records `driver`'s window draws, in order.
fn glyphColors(driver: *const Harness.Driver, out: []Color) ![]const Color {
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    var len: usize = 0;
    for (records) |record| {
        if (record.kind != .glyph) continue;
        out[len] = record.color;
        len += 1;
    }
    return out[0..len];
}

test "the frames of a text color transition rewrite the glyphs' records as CSS interpolates the color, and run no body, no layout and no paint" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Label, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 } });
    const red: Color = .rgb(0xff0000);
    const green: Color = .rgb(0x00ff00);
    var buffer: [4]Color = undefined;
    try testing.expectEqualSlices(Color, &.{ red, red, green }, try glyphColors(driver, &buffer));
    try testing.expect(!driver.window.hasFrameTimers());

    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try testing.expectEqual(1, driver.lastFrame().stats.views_rendered);
    try testing.expectEqualSlices(Color, &.{ red, red, green }, try glyphColors(driver, &buffer));
    try testing.expect(driver.window.hasFrameTimers());
    // css-color-4 §12 mixes the legacy colors in gamma-encoded sRGB.
    for ([_]Color{ .rgb(0xbf0040), .rgb(0x800080), .rgb(0x4000bf) }) |color| {
        try harness.advance(.fromMilliseconds(250));
        const frame = driver.lastFrame();
        try testing.expectEqual(1, frame.frames);
        try testing.expectEqual(0, frame.stats.views_rendered);
        try testing.expectEqual(0, frame.stats.layouts);
        try testing.expectEqual(0, frame.stats.segments_painted);
        try testing.expectEqualSlices(Color, &.{ color, color, green }, try glyphColors(driver, &buffer));
    }
    try harness.advance(.fromMilliseconds(250));
    const blue: Color = .rgb(0x0000ff);
    try testing.expectEqualSlices(Color, &.{ blue, blue, green }, try glyphColors(driver, &buffer));
    try testing.expect(!driver.window.hasFrameTimers());
    try testing.expectEqual(2, renders);
}

/// A label styled by the window's sheet, whose text a hover rule colors.
const SheetedLabel = struct {
    pub const Props = struct { renders: *u32 };

    pub fn render(_: *SheetedLabel, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const label = ui.open(.{ .id = .named("label"), .classes = &.{.named("label")} });
        defer ui.close(label);
        ui.write("ok", .{});
    }
};

test "a sheet's transition of the text color moves what a hover rule colors, there and back, with no body" {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(SheetedLabel, .{ .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.label { width: 100px; height: 40px; font-size: 10px; color: #ff0000; background-color: #ffffff; transition: color 1s linear, background-color 1s linear; }
        \\.label:hover { color: #0000ff; background-color: #000000; }
    });
    var buffer: [4]Color = undefined;
    try testing.expectEqualSlices(Color, &.{ .rgb(0xff0000), .rgb(0xff0000) }, try glyphColors(driver, &buffer));
    try driver.hover(.{ .id = .named("label") });
    try harness.advance(.zero);
    try testing.expectEqualSlices(Color, &.{ .rgb(0xff0000), .rgb(0xff0000) }, try glyphColors(driver, &buffer));
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(0, driver.lastFrame().stats.layouts);
    try testing.expectEqual(0, driver.lastFrame().stats.segments_painted);
    try testing.expectEqualSlices(Color, &.{ .rgb(0x800080), .rgb(0x800080) }, try glyphColors(driver, &buffer));
    try testing.expectEqual(Color.rgb(0x808080), (try sheetedLabel(driver)).color);
    try driver.leave();
    try harness.advance(.fromMilliseconds(250));
    try testing.expectEqualSlices(Color, &.{ .rgb(0xbf0040), .rgb(0xbf0040) }, try glyphColors(driver, &buffer));
    try testing.expectEqual(Color.rgb(0xbfbfbf), (try sheetedLabel(driver)).color);
    try harness.advance(.fromMilliseconds(250));
    try testing.expectEqualSlices(Color, &.{ .rgb(0xff0000), .rgb(0xff0000) }, try glyphColors(driver, &buffer));
    try testing.expect(!driver.window.hasFrameTimers());
    try testing.expectEqual(1, renders);
}

test "a shadow in currentcolor in a sheet's keyframes takes the color of the element's text (css-color-4 §currentcolor-color)" {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(SheetedLabel, .{ .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\@keyframes glow { from { text-shadow: 0px 0px 0px currentcolor; } to { text-shadow: 10px 0px 0px currentcolor; } }
        \\.label { font-size: 10px; color: #ff0000; text-shadow: 1px 1px 0px #000000; animation: glow 1s linear -0.5s paused; }
    });
    const tape = &driver.window.core.views.items(.tape)[0];
    const found = try driver.find(.{ .id = .named("label") });
    const node: u32 = @intCast(std.mem.findScalar(Tape.Key, tape.nodes.items(.key), found.key).?);
    const shadow = tape.text_shadows.?.find(node).?.moved.one;
    try testing.expectApproxEqAbs(@as(f32, 5), shadow.offset.x, 0.01);
    try testing.expectEqual(null, shadow.color);
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    for (records) |record| if (record.kind == .glyph) try testing.expectEqual(Color.rgb(0xff0000), record.color);
}

/// The quad of the label of `driver`'s window, found by its rectangle.
fn sheetedLabel(driver: *const Harness.Driver) !scene.Record {
    const found = try driver.find(.{ .id = .named("label") });
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    for (records) |record| {
        if (record.kind == .quad and std.meta.eql(record.rect, found.rect)) return record;
    }
    return error.TestUnexpectedResult;
}

/// The matrix of the first plane of `driver`'s window, the swatch's, or none
/// where the swatch draws flat.
fn swatchPlane(driver: *const Harness.Driver) Mat4 {
    const core = &driver.window.core;
    const segment = core.views.items(.segment)[0];
    if (segment >= core.scene.spatial.items.len) return .identity;
    const planes = core.scene.spatial.items[segment].planes.items;
    if (planes.len == 0) return .identity;
    return planes[0].transform;
}

test "a sheet's transition of the transform moves the plane it gives the element, and runs no body, no layout and no paint" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; transition: transform 1s linear; }
        \\.swatch:open { transform: translateX(100px); }
    });
    try expectNear(.identity, swatchPlane(driver));
    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try testing.expectEqual(1, driver.lastFrame().stats.views_rendered);
    try expectNear(.identity, swatchPlane(driver));
    for ([_]f32{ 25, 50, 75 }) |x| {
        try harness.advance(.fromMilliseconds(250));
        const frame = driver.lastFrame();
        try testing.expectEqual(0, frame.stats.views_rendered);
        try testing.expectEqual(0, frame.stats.layouts);
        try testing.expectEqual(0, frame.stats.segments_painted);
        try expectNear(.translation(.{ .x = x, .y = 0, .z = 0 }), swatchPlane(driver));
    }
    try harness.advance(.fromMilliseconds(250));
    try expectNear(.translation(.{ .x = 100, .y = 0, .z = 0 }), swatchPlane(driver));
    try testing.expect(!driver.window.hasFrameTimers());
    on = false;
    driver.window.invalidate();
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(500));
    try expectNear(.translation(.{ .x = 50, .y = 0, .z = 0 }), swatchPlane(driver));
    try testing.expectEqual(3, renders);
}

test "a sheet's animation of the transform gives an element with none a plane, and moves it by a percentage of its box" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\@keyframes slide { from { transform: translateX(0); } to { transform: translate(50%, 10px); } }
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; animation: slide 1s linear; }
    });
    try expectNear(.identity, swatchPlane(driver));
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(0, driver.lastFrame().stats.segments_painted);
    try expectNear(.translation(.{ .x = 25, .y = 5, .z = 0 }), swatchPlane(driver));
    try harness.advance(.fromMilliseconds(250));
    try expectNear(.translation(.{ .x = 37.5, .y = 7.5, .z = 0 }), swatchPlane(driver));
    try testing.expectEqual(1, renders);
}

test "a sheet's keyframes take transform functions in any order: an orbit keeps its distance, a flip its perspective, and a lean its share of the box" {
    const turned = struct {
        fn y(angle: f32) Mat4 {
            return .rotationY(std.math.degreesToRadians(angle));
        }
        fn leaning(angle: f32) Mat4 {
            var m: Mat4 = .identity;
            m.r0.y = @tan(std.math.degreesToRadians(angle));
            return m;
        }
    };
    const cases = [_]struct { []const u8, Mat4, Mat4 }{
        .{ "from { transform: rotate(0deg) translateX(40px) rotate(0deg); } to { transform: rotate(360deg) translateX(40px) rotate(-360deg); }", .translation(.{ .x = 40, .y = 0, .z = 0 }), .translation(.{ .x = 0, .y = 40, .z = 0 }) },
        .{ "from { transform: PERSPECTIVE(400px); } to { transform: perspective(400px) rotateY(180deg); }", .perspective(400), Mat4.perspective(400).times(turned.y(45)) },
        .{ "from { transform: none; } to { transform: skewX(40deg) translate(80%, 20px); }", .identity, turned.leaning(10).times(.translation(.{ .x = 20, .y = 5, .z = 0 })) },
        .{ "from { transform: matrix(1, 0, 0, 1, 8, 0); } to { transform: matrix(1, 0, 0, 1, 24, 8); }", .translation(.{ .x = 8, .y = 0, .z = 0 }), .translation(.{ .x = 12, .y = 2, .z = 0 }) },
        // Lists that differ in a kind move as matrices, whose whole turn is none.
        .{ "from { transform: translateX(8px); } to { transform: rotate(360deg); }", .translation(.{ .x = 8, .y = 0, .z = 0 }), .translation(.{ .x = 6, .y = 0, .z = 0 }) },
    };
    for (cases) |case| {
        const frames, const first, const quarter = case;
        var on = false;
        var renders: u32 = 0;
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const sheet = try testing.allocator.print("@keyframes move {{ {s} }} .swatch {{ width: 100px; height: 50px; background-color: #ff0000; animation: move 1s linear; }}", .{frames});
        defer testing.allocator.free(sheet);
        const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = sheet });
        try expectNear(first, swatchPlane(driver));
        try harness.advance(.fromMilliseconds(250));
        try testing.expectEqual(0, driver.lastFrame().stats.segments_painted);
        try expectNear(quarter, swatchPlane(driver));
        try testing.expectEqual(1, renders);
    }
}

test "a transform that starts from a list in any order, one that adds to the element's own, and one under zoom" {
    const cases = [_]struct { []const u8, Mat4 }{
        .{ "@starting-style { .swatch { transform: matrix(1, 0, 0, 1, 40, 0); } } .swatch { transition: transform 1s linear; }", .translation(.{ .x = 30, .y = 0, .z = 0 }) },
        .{ "@starting-style { .swatch { transform: perspective(400px) translateX(100%); } } .swatch { transition: transform 1s linear; }", Mat4.perspective(400.0 / 0.75).times(.translation(.{ .x = 75, .y = 0, .z = 0 })) },
        .{ "@keyframes move { from, to { transform: matrix(1, 0, 0, 1, 25, 50); } } .swatch { transform: translateX(20px); animation: move 1s linear; animation-composition: accumulate; }", .translation(.{ .x = 45, .y = 50, .z = 0 }) },
        .{ "@keyframes move { from, to { transform: matrix(1, 0, 0, 1, 25, 50); } } .swatch { transform: translateX(calc(20px + 50%)); animation: move 1s linear; animation-composition: add; }", .translation(.{ .x = 95, .y = 50, .z = 0 }) },
        .{ "@keyframes move { from { transform: translate(-50%, 50%) scale(3); } } .swatch { transform: translate(-50%, 50%); animation: move 1s linear; }", Mat4.translation(.{ .x = -50, .y = 25, .z = 0 }).times(.scaling(.{ .x = 2.5, .y = 2.5, .z = 1 })) },
        .{ "@keyframes move { from, to { transform: translateX(50%); } } .swatch { padding: 0px 10px; transform-box: content-box; animation: move 1s linear; }", .translation(.{ .x = 40, .y = 0, .z = 0 }) },
        .{ "@keyframes move { from, to { transform: scale(2) translate(3px, 10%); } } .swatch { zoom: 2; animation: move 1s linear; }", Mat4.scaling(.{ .x = 2, .y = 2, .z = 1 }).times(.translation(.{ .x = 6, .y = 10, .z = 0 })) },
        .{ "@keyframes move { from, to { transform: perspective(200px) translateZ(20px); } } .swatch { zoom: 2; animation: move 1s linear; }", Mat4.perspective(400).times(.translation(.{ .x = 0, .y = 0, .z = 40 })) },
    };
    for (cases) |case| {
        const rules, const quarter = case;
        var on = false;
        var renders: u32 = 0;
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const sheet = try testing.allocator.print("{s} .swatch {{ width: 100px; height: 50px; background-color: #ff0000; }}", .{rules});
        defer testing.allocator.free(sheet);
        const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = sheet });
        try harness.advance(.fromMilliseconds(250));
        try expectNear(quarter, swatchPlane(driver));
    }
}

test "a sheet's transition moves transform functions in any order, and back from where they show: a flip turns one way and an orbit keeps its distance" {
    const Turns = struct {
        fn flip(angle: f32) Mat4 {
            return Mat4.perspective(400).times(.rotationY(std.math.degreesToRadians(angle)));
        }
        fn orbit(angle: f32) Mat4 {
            return Mat4.rotationZ(std.math.degreesToRadians(angle)).times(.translation(.{ .x = 40, .y = 0, .z = 0 }));
        }
        fn mixed(angle: f32) Mat4 {
            // The translations pair up, and the turn and the scale move as
            // matrices, whose whole turn is none.
            const part = angle / 360;
            return Mat4.translation(.{ .x = 10 + part * 40, .y = 0, .z = 0 }).times(.scaling(.{ .x = 1 + part * 2, .y = 1 + part * 2, .z = 1 }));
        }
    };
    const cases = [_]struct { []const u8, []const u8, f32, *const fn (f32) Mat4 }{
        .{ "perspective(400px) rotateY(0deg)", "perspective(400px) rotateY(180deg)", 180, Turns.flip },
        .{ "rotate(0deg) translateX(40px)", "rotate(270deg) translateX(40px)", 270, Turns.orbit },
        .{ "translateX(10px) rotate(360deg)", "translateX(50px) scale(3)", 360, Turns.mixed },
    };
    for (cases) |case| {
        const from, const to, const angle, const shown = case;
        var on = false;
        var renders: u32 = 0;
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const sheet = try testing.allocator.print(".swatch {{ width: 100px; height: 50px; background-color: #ff0000; transform: {s}; transition: transform 1s linear; }} .swatch:open {{ transform: {s}; }}", .{ from, to });
        defer testing.allocator.free(sheet);
        const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = sheet });
        // A perspective around no turn moves nothing, and draws flat.
        try expectNear(if (shown(0).keepsPlane()) .identity else shown(0), swatchPlane(driver));
        on = true;
        driver.window.invalidate();
        try harness.advance(.zero);
        try harness.advance(.fromMilliseconds(250));
        try expectNear(shown(angle / 4), swatchPlane(driver));
        try harness.advance(.fromMilliseconds(250));
        on = false;
        driver.window.invalidate();
        try harness.advance(.zero);
        try expectNear(shown(angle / 2), swatchPlane(driver));
        try harness.advance(.fromMilliseconds(250));
        try expectNear(shown(angle / 4), swatchPlane(driver));
        try harness.advance(.fromMilliseconds(250));
        try expectNear(shown(0), swatchPlane(driver));
        try testing.expect(!driver.window.hasFrameTimers());
    }
}

test "a transform's transition outlives the sheet it began with: the next sheet's functions start from the last one's" {
    const rule = ".swatch {{ width: 100px; height: 50px; background-color: #ff0000; transform: perspective(400px) rotateY({d}deg); transition: transform 1s linear; }}";
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const still = try testing.allocator.print(rule, .{0});
    defer testing.allocator.free(still);
    const turned = try testing.allocator.print(rule, .{360});
    defer testing.allocator.free(turned);
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = still });
    for (0..2) |_| {
        // The same functions in another sheet change nothing.
        try driver.window.setSheet(still, null);
        try harness.advance(.zero);
        try testing.expect(!driver.window.hasFrameTimers());
    }
    try driver.window.setSheet(turned, null);
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(250));
    try expectNear(Mat4.perspective(400).times(.rotationY(std.math.pi / 2.0)), swatchPlane(driver));
    // A sheet that comes on the way leaves the way as it is.
    try driver.window.setSheet(turned, null);
    try harness.advance(.fromMilliseconds(250));
    try expectNear(Mat4.perspective(400).times(.rotationY(std.math.pi)), swatchPlane(driver));
    try driver.window.setSheet(null, null);
    try harness.advance(.fromSeconds(1));
    try expectNear(.identity, swatchPlane(driver));
}

test "a transition that begins with a new sheet reads no clip path of the last one, whose memory is gone" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{
        .size = .{ .w = 320, .h = 240 },
        .sheet = ".swatch { width: 100px; height: 50px; background-color: #ff0000; clip-path: polygon(0 0, 50% 0, 50% 100%, 0 100%); mask-image: linear-gradient(red, blue); box-shadow: 0 1px red, 0 2px red, 0 3px red; }",
    });
    try driver.window.setSheet(".swatch { width: 100px; height: 50px; background-color: #ff0000; clip-path: circle(20px); transition: all 1s linear; }", null);
    try harness.advance(.zero);
    try harness.advance(.fromSeconds(2));
    try testing.expect(!driver.window.hasFrameTimers());
}

test "a percentage of a transform is of the element's box: another percentage moves in the transition, and another size of the box at once" {
    var on = false;
    var renders: u32 = 0;
    const sheets = [_][]const u8{
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; transform: translate(50%, 10px); transition: transform 1s linear; }
        \\.swatch:open { transform: translate(-50%, 10px); }
        ,
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; transform: translate(50%, 10px); transition: transform 1s linear; }
        \\.swatch:open { width: 200px; }
    };
    const halfway = [_]f32{ 0, 100 };
    const ends = [_]f32{ -50, 100 };
    for (sheets, halfway, ends) |sheet, half, end| {
        on = false;
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = sheet });
        try expectNear(.translation(.{ .x = 50, .y = 10, .z = 0 }), swatchPlane(driver));
        on = true;
        driver.window.invalidate();
        try harness.advance(.zero);
        try harness.advance(.fromMilliseconds(500));
        try expectNear(.translation(.{ .x = half, .y = 10, .z = 0 }), swatchPlane(driver));
        try harness.advance(.fromMilliseconds(500));
        try expectNear(.translation(.{ .x = end, .y = 10, .z = 0 }), swatchPlane(driver));
        try testing.expect(!driver.window.hasFrameTimers());
    }
}

/// A transition of the opacity alone, in a second, at an even pace.
const fade_second: style.Transition = .{ .properties = .initOne(.opacity), .timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .linear } } };

/// A panel that fades from opaque to a fifth when `on` goes, with a text,
/// a box that draws nothing and a button with a hover look inside.
const Panel = struct {
    pub const Props = struct { on: *const bool, renders: *u32, fill: Color = .rgb(0x202020), border: Color = .transparent };

    const button_fill: Color = .rgb(0x2563eb);
    const button_hover: Color = .rgb(0xff0000);

    pub fn render(_: *Panel, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const panel = ui.open(.{
            .id = .named("panel"),
            .width = .{ .fixed = 200 },
            .height = .{ .fixed = 100 },
            .padding = .all(8),
            .gap = 4,
            .background = props.fill,
            .border = .{ .widths = .all(2), .color = props.border },
            .opacity = if (props.on.*) 1 else 0.2,
            .transition = &fade_second,
        });
        defer ui.close(panel);
        ui.styleText(.{ .color = .rgb(0xffffff), .size = 10 });
        ui.write("ok", .{});
        ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 } }));
        ui.close(ui.open(.{ .id = .named("button"), .width = .{ .fixed = 60 }, .height = .{ .fixed = 20 }, .background = button_fill, .hover = .{ .background = button_hover } }));
    }
};

/// How far the quad of the element `target` names shows, of 255, and every
/// glyph of `driver`'s window, which are all the same.
fn alphas(driver: *const Harness.Driver, target: Harness.Target) !struct { quad: u8, glyphs: u8 } {
    const rect = (try driver.find(target)).rect;
    const placed = try driver.window.renderer.placed(testing.allocator);
    defer testing.allocator.free(placed);
    var quad: ?u8 = null;
    var glyphs: ?u8 = null;
    for (placed) |drawn| {
        if (drawn.record.groupOf() != null) continue;
        const alpha: u8 = @round(drawn.opacity * @as(f32, @floatFromInt(drawn.record.color.a)));
        switch (drawn.record.kind) {
            .quad => if (std.meta.eql(drawn.record.rect, rect)) {
                quad = alpha;
            },
            .glyph => {
                if (glyphs) |seen| try testing.expectEqual(seen, alpha);
                glyphs = alpha;
            },
            else => {},
        }
    }
    return .{ .quad = quad.?, .glyphs = glyphs.? };
}

test "the frames of an opacity transition fade parts that lie beside each other in their records, and paint nothing" {
    var on = true;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Panel, .{ .on = &on, .renders = &renders, .fill = .transparent, .border = .rgb(0x808080) }, .{ .size = .{ .w = 320, .h = 240 } });
    on = false;
    driver.window.invalidate();
    try harness.advance(.zero);
    for ([_]u8{ 204, 153, 102, 51 }) |alpha| {
        try harness.advance(.fromMilliseconds(250));
        try testing.expectEqual(0, driver.lastFrame().stats.segments_painted);
        try testing.expectEqual(alpha, (try alphas(driver, .{ .id = .named("button") })).glyphs);
        try testing.expectEqual(alpha, (try recordOf(driver, .{ .id = .named("button") })).color.a);
    }
    try testing.expectEqual(2, renders);
}

test "the frames of an opacity transition of parts that lie over each other fade one picture, and paint only for the first" {
    var on = true;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Panel, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 } });
    try testing.expectEqual(255, (try alphas(driver, .{ .id = .named("panel") })).quad);
    on = false;
    driver.window.invalidate();
    try harness.advance(.zero);
    try testing.expectEqual(1, driver.lastFrame().stats.views_rendered);
    for ([_]u8{ 204, 153, 102 }, 0..) |alpha, i| {
        const before = driver.window.core.scene.segments.items[0].generation;
        try harness.advance(.fromMilliseconds(250));
        const frame = driver.lastFrame();
        try testing.expectEqual(0, frame.stats.views_rendered);
        try testing.expectEqual(0, frame.stats.layouts);
        try testing.expectEqual(@intFromBool(i == 0), frame.stats.segments_painted);
        if (i != 0) try testing.expectEqual(before, driver.window.core.scene.segments.items[0].generation);
        const panel = try alphas(driver, .{ .id = .named("panel") });
        try testing.expectEqual(alpha, panel.quad);
        try testing.expectEqual(alpha, panel.glyphs);
        try testing.expectEqual(alpha, (try alphas(driver, .{ .id = .named("button") })).quad);
    }
    try driver.hover(.{ .id = .named("button") });
    const hovered = try recordOf(driver, .{ .id = .named("button") });
    try testing.expectEqual(Panel.button_hover, hovered.color);
    try harness.advance(.fromMilliseconds(250));
    try testing.expectEqual(0, driver.lastFrame().stats.segments_painted);
    try testing.expectEqual(Panel.button_hover, (try recordOf(driver, .{ .id = .named("button") })).color);
    try testing.expectEqual(51, (try alphas(driver, .{ .id = .named("button") })).quad);
    try testing.expectEqual(51, (try alphas(driver, .{ .id = .named("panel") })).glyphs);
    try testing.expect(!driver.window.hasFrameTimers());
    try testing.expectEqual(2, renders);
}

/// The quad of the element `target` names in `driver`'s window.
fn recordOf(driver: *const Harness.Driver, target: Harness.Target) !scene.Record {
    const rect = (try driver.find(target)).rect;
    const records = try driver.records(testing.allocator);
    defer testing.allocator.free(records);
    for (records) |record| {
        if (record.kind == .quad and std.meta.eql(record.rect, rect)) return record;
    }
    return error.TestUnexpectedResult;
}

/// A card whose body declares three shadows and an outline, which move as `on`
/// turns, over a dot whose shadows an animation of the body moves.
const Shaded = struct {
    pub const Props = struct { on: *const bool, renders: *u32 };

    const flat = [_]style.Shadow{ .{ .offset = .{ .y = 2 }, .blur = 4 }, .{ .spread = 0, .color = .rgb(0x4060ff) }, .{ .offset = .{ .y = 2 }, .color = .rgb(0xffffff), .inset = true } };
    const raised = [_]style.Shadow{ .{ .offset = .{ .y = 6 }, .blur = 8 }, .{ .spread = 4, .color = .rgb(0x4060ff) }, .{ .offset = .{ .y = 6 }, .color = .rgb(0xffffff), .inset = true } };
    const all: style.Transition = .{ .properties = .full, .timing = fade_second.timing };
    const pulse: style.Keyframes = .{ .name = "pulse", .frames = &.{
        .{ .offset = 0, .shadow = &.{} },
        .{ .offset = 1, .shadow = &.{ .{ .spread = 8 }, .{ .offset = .{ .y = 10 }, .color = .rgb(0xff0000) } } },
    } };

    pub fn render(_: *Shaded, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const is_on = props.on.*;
        const card = ui.open(.{
            .id = .named("card"),
            .width = .{ .fixed = 40 },
            .height = .{ .fixed = 20 },
            .shadow = if (is_on) raised[0] else flat[0],
            .more_shadows = if (is_on) comptime &.{ .list = raised[1..] } else comptime &.{ .list = flat[1..] },
            .outline = if (is_on) comptime &.{ .width = 6, .color = .rgb(0x0000ff), .offset = 4 } else comptime &.{ .width = 2, .color = .rgb(0xff0000) },
            .transition = &all,
        });
        defer ui.close(card);
        ui.close(ui.open(.{ .id = .named("dot"), .animation = if (is_on) comptime &.{ .keyframes = &pulse, .duration = .fromSeconds(1), .easing = .linear } else null }));
    }

    fn decorOf(window: *const TestWindow, n: u32) Tape.Decor {
        const tape = &window.core.views.items(.tape)[0];
        return tape.decors.items[tape.decorOf(n).?];
    }
};

test "a transition and an animation that a body declares move each of its shadows and its outline" {
    var on = false;
    var renders: u32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Shaded, .{ .on = &on, .renders = &renders }, .{});
    defer window.deinit();
    try window.frame();
    on = true;
    window.invalidate();
    try window.frame();
    try window.runTimers(.fromNanoseconds(500 * std.time.ns_per_ms));
    try window.runFrameTimers();
    try window.frame();
    try testing.expectEqual(2, renders);
    const card = Shaded.decorOf(&window, 0);
    try testing.expectEqual(style.Shadow{ .offset = .{ .y = 4 }, .blur = 6 }, card.shadow.?);
    const more = card.effect.moreShadows();
    try testing.expectEqual(2, more.len);
    try testing.expectEqual(2, more[0].spread);
    try testing.expectEqual(4, more[1].offset.y);
    try testing.expect(more[1].inset);
    try testing.expectEqual(style.Outline{ .width = 4, .color = .rgb(0x800080), .offset = 2 }, card.effect.outline.?);
    const dot = Shaded.decorOf(&window, 1);
    try testing.expectEqual(4, dot.shadow.?.spread);
    try testing.expectEqual(5, dot.effect.moreShadows()[0].offset.y);
}

test "a warm frame in the middle of a transition of three shadows and an outline allocates nothing" {
    try expectWarmFramesAllocateNothing(Shaded);
}

/// Turns `on` three times in a window of `View`, and checks that each
/// frame of the third turn but the first allocates nothing.
fn expectWarmFramesAllocateNothing(comptime View: type) !void {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var on = false;
    var renders: u32 = 0;
    var window: TestWindow = try .init(failing.allocator(), testing.io, View, .{ .on = &on, .renders = &renders }, .{});
    defer window.deinit();
    try window.frame();
    var now: Io.Timestamp = .zero;
    for (0..3) |turn| {
        on = !on;
        window.invalidate();
        for (0..12) |step_index| {
            const before = failing;
            try window.runTimers(now);
            try window.runFrameTimers();
            try window.frame();
            if (turn == 2 and step_index != 0) {
                try testing.expectEqual(step_index < 10, window.hasFrameTimers());
                try testing.expectEqual(before.allocations, failing.allocations);
                try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
            }
            now = now.addDuration(.fromMilliseconds(100));
        }
    }
}

test "a warm frame in the middle of a text color or an opacity transition allocates nothing" {
    try expectWarmFramesAllocateNothing(Label);
    try expectWarmFramesAllocateNothing(Panel);
}

test "a sheet's transition along a linear() easing moves as its points say" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; transition: width 1s linear(0, 0.25 75%, 1); }
        \\.swatch:open { width: 200px; }
    });
    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    // css-easing-2 §2.1.2: a quarter of the change in three quarters of the
    // time, and the rest in the last quarter.
    for ([_]struct { i64, f32 }{ .{ 600, 120 }, .{ 150, 125 }, .{ 150, 170 }, .{ 100, 200 } }) |sample| {
        try harness.advance(.fromMilliseconds(sample[0]));
        try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
        try testing.expectApproxEqAbs(sample[1], (try sheetedSwatch(driver)).rect.w, 1e-3);
    }
    try testing.expect(!driver.window.hasFrameTimers());
}

test "a transition written straight inside a nested @media rule moves what a state rule changes (CSS Nesting §nested-group-rules)" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 100px; height: 50px; @media (min-width: 200px) { transition: width 1s linear; } }
        \\.swatch:open { width: 200px; }
    });
    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try testing.expectEqual(@as(f32, 100), (try sheetedSwatch(driver)).rect.w);
    try harness.advance(.fromMilliseconds(250));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(@as(f32, 125), (try sheetedSwatch(driver)).rect.w);
    try harness.advance(.fromMilliseconds(750));
    try testing.expectEqual(@as(f32, 200), (try sheetedSwatch(driver)).rect.w);
    try testing.expect(!driver.window.hasFrameTimers());
}

test "a sheet's transition between lists of the same transform functions moves them one by one, so a full turn turns (css-transforms-1 §interpolation-of-transforms)" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; transition: transform 1s linear; }
        \\.swatch:open { transform: rotate(360deg); }
    });
    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    for ([_]f32{ 0.25, 0.5, 0.75 }) |fraction| {
        try harness.advance(.fromMilliseconds(250));
        try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
        try expectNear(.rotationZ(fraction * 2 * pi), swatchPlane(driver));
    }
    try harness.advance(.fromMilliseconds(250));
    try expectNear(.identity, swatchPlane(driver));
    try testing.expect(!driver.window.hasFrameTimers());
    on = false;
    driver.window.invalidate();
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(250));
    try expectNear(.rotationZ(0.75 * 2 * pi), swatchPlane(driver));
}

test "a sheet's transition between lists whose functions differ moves their matrices, as css-transforms-1 §interpolation-of-transforms does past the first pair that differs" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; transition: transform 1s linear; transform: rotate(0deg); }
        \\.swatch:open { transform: translateX(100px) rotate(360deg); }
    });
    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(500));
    // The example of the section: the turn is lost to the matrices.
    try expectNear(.translation(.{ .x = 50, .y = 0, .z = 0 }), swatchPlane(driver));
}

/// Turns `driver`'s swatch on or off and takes the frame that starts its
/// transition.
fn setOn(harness: *Harness, driver: *Harness.Driver, on: *bool, value: bool) !void {
    on.* = value;
    driver.window.invalidate();
    try harness.advance(.zero);
}

test "a sheet's translation sent back mid-way goes back from where it shows in the time it has run (css-transitions-1 §3)" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; transition: transform 1s linear; }
        \\.swatch:open { transform: translateX(200px); }
    });
    try setOn(&harness, driver, &on, true);
    try harness.advance(.fromMilliseconds(500));
    try expectNear(.translation(.{ .x = 100, .y = 0, .z = 0 }), swatchPlane(driver));
    try setOn(&harness, driver, &on, false);
    try expectNear(.translation(.{ .x = 100, .y = 0, .z = 0 }), swatchPlane(driver));
    try harness.advance(.fromMilliseconds(250));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try expectNear(.translation(.{ .x = 50, .y = 0, .z = 0 }), swatchPlane(driver));
    try setOn(&harness, driver, &on, true);
    try harness.advance(.fromMilliseconds(375));
    try expectNear(.translation(.{ .x = 125, .y = 0, .z = 0 }), swatchPlane(driver));
    try harness.advance(.fromMilliseconds(374));
    try testing.expect(driver.window.hasFrameTimers());
    try harness.advance(.fromMilliseconds(1));
    try expectNear(.translation(.{ .x = 200, .y = 0, .z = 0 }), swatchPlane(driver));
    try testing.expect(!driver.window.hasFrameTimers());
}

test "a sheet's turn sent back mid-way turns back through its functions in the time it has run (css-transitions-1 §3)" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; transition: transform 1s linear; transform: rotate(0deg); }
        \\.swatch:open { transform: rotate(360deg); }
    });
    try setOn(&harness, driver, &on, true);
    try harness.advance(.fromMilliseconds(750));
    try expectNear(.rotationZ(1.5 * pi), swatchPlane(driver));
    try setOn(&harness, driver, &on, false);
    try harness.advance(.fromMilliseconds(375));
    try expectNear(.rotationZ(0.75 * pi), swatchPlane(driver));
    try harness.advance(.fromMilliseconds(375));
    try expectNear(.identity, swatchPlane(driver));
    try testing.expect(!driver.window.hasFrameTimers());
}

test "a sheet's transform of two lists that do not pair, sent back mid-way, goes back by matrices in the time it has run (css-transitions-1 §3)" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; transition: transform 1s linear; transform: scale(1); }
        \\.swatch:open { transform: translateX(100px) rotate(90deg); }
    });
    const out = Mat4.translation(.{ .x = 100, .y = 0, .z = 0 }).times(.rotationZ(pi / 2.0));
    try setOn(&harness, driver, &on, true);
    try harness.advance(.fromMilliseconds(500));
    const shown = swatchPlane(driver);
    try expectNear(cssBetween(.identity, out, 0.5), shown);
    try setOn(&harness, driver, &on, false);
    try harness.advance(.fromMilliseconds(250));
    try expectNear(cssBetween(shown, .identity, 0.5), swatchPlane(driver));
    try harness.advance(.fromMilliseconds(250));
    try expectNear(.identity, swatchPlane(driver));
    try testing.expect(!driver.window.hasFrameTimers());
}

/// A swatch styled by the window's sheet, which `:open` and `:checked`
/// read as `open` and `checked` say, so that the sheet gives it three
/// transforms.
const Stated = struct {
    pub const Props = struct { open: *const bool, checked: *const bool };

    pub fn render(_: *Stated, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        ui.close(ui.open(.{ .id = .named("swatch"), .classes = &.{.named("swatch")}, .states = .init(.{ .open = props.open.*, .checked = props.checked.* }) }));
    }
};

test "a change of the transform to a third value mid-way starts from where it shows, with its whole time and no speed carried over (css-transitions-1 §3)" {
    var open = false;
    var checked = false;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Stated, .{ .open = &open, .checked = &checked }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; transition: transform 1s linear; }
        \\.swatch:open { transform: translateX(200px); }
        \\.swatch:open:checked { transform: translate(200px, 100px); }
    });
    open = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(500));
    try expectNear(.translation(.{ .x = 100, .y = 0, .z = 0 }), swatchPlane(driver));
    checked = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try expectNear(.translation(.{ .x = 100, .y = 0, .z = 0 }), swatchPlane(driver));
    try harness.advance(.fromMilliseconds(250));
    try expectNear(.translation(.{ .x = 125, .y = 25, .z = 0 }), swatchPlane(driver));
    try harness.advance(.fromMilliseconds(749));
    try testing.expect(driver.window.hasFrameTimers());
    try harness.advance(.fromMilliseconds(1));
    try expectNear(.translation(.{ .x = 200, .y = 100, .z = 0 }), swatchPlane(driver));
    try testing.expect(!driver.window.hasFrameTimers());
}

/// A swatch that a body widens from 100 to 200 and moves 100 pixels right
/// when `on` says, both with one spring.
const Springing = struct {
    pub const Props = struct { on: *const bool };

    const sprung: style.Transition = .{ .timing = .{ .spring = .{ .stiffness = 170, .damping = 26 } } };

    pub fn render(_: *Springing, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        ui.close(ui.open(.{
            .id = .named("swatch"),
            .width = .{ .fixed = if (props.on.*) 200 else 100 },
            .height = .{ .fixed = 50 },
            .background = .rgb(0xff0000),
            .transform = if (props.on.*) .translation(.{ .x = 100, .y = 0, .z = 0 }) else null,
            .transition = &sprung,
        }));
    }
};

test "a body's transform that springs, sent back mid-way, moves as its width does, with no speed carried over" {
    var on = false;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Springing, .{ .on = &on }, .{ .size = .{ .w = 320, .h = 240 } });
    try setOn(&harness, driver, &on, true);
    try harness.advance(.fromMilliseconds(100));
    try setOn(&harness, driver, &on, false);
    var moved: f32 = 0;
    for (0..12) |_| {
        const plane = swatchPlane(driver);
        const width = (try driver.find(.{ .id = .named("swatch") })).rect.w;
        try testing.expectApproxEqAbs(width - 100, plane.r0.w, 0.5);
        moved = @max(moved, plane.r0.w);
        try harness.advance(.fromMilliseconds(25));
    }
    try testing.expect(moved > 10);
}

test "a hover rule that gives an element a transition it had none of starts it from the value the element showed (css-transitions-1 §starting)" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; }
        \\.swatch:hover { width: 200px; transition: width 1s linear; }
    });
    try driver.hover(.{ .id = .named("swatch") });
    try harness.advance(.zero);
    try testing.expectEqual(@as(f32, 100), (try sheetedSwatch(driver)).rect.w);
    try harness.advance(.fromMilliseconds(250));
    try testing.expectEqual(@as(f32, 125), (try sheetedSwatch(driver)).rect.w);
    try harness.advance(.fromMilliseconds(750));
    try testing.expectEqual(@as(f32, 200), (try sheetedSwatch(driver)).rect.w);
    try driver.leave();
    try harness.advance(.zero);
    try testing.expectEqual(@as(f32, 100), (try sheetedSwatch(driver)).rect.w);
    try testing.expectEqual(1, renders);
}

/// A swatch styled by the window's sheet that a click opens and closes,
/// which `:open` reads.
const Toggled = struct {
    is_open: bool = false,

    pub const Props = struct { renders: *u32 };

    pub fn render(toggled: *Toggled, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const swatch = ui.open(.{ .id = .named("swatch"), .classes = &.{.named("swatch")}, .states = .init(.{ .open = toggled.is_open }), .clickable = true });
        if (ui.wasClicked(swatch)) toggled.is_open = !toggled.is_open;
        ui.close(swatch);
    }
};

test "a click whose body gives an element a transition it had none of starts it from the value the element showed (css-transitions-1 §starting)" {
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Toggled, .{ .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; }
        \\.swatch:open { width: 200px; background-color: #0000ff; transition: width 1s linear, background-color 1s linear; }
    });
    try driver.click(.{ .id = .named("swatch") });
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(250));
    try testing.expectEqual(@as(f32, 125), (try sheetedSwatch(driver)).rect.w);
    try testing.expectEqual(Color.rgb(0xbf0040), (try sheetedSwatch(driver)).record.color);
}

/// A label whose text a click opens, which `:open` reads.
const ToggledLabel = struct {
    is_open: bool = false,

    pub const Props = struct {};

    pub fn render(toggled: *ToggledLabel, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const label = ui.open(.{ .id = .named("label"), .classes = &.{.named("label")}, .states = .init(.{ .open = toggled.is_open }), .clickable = true });
        defer ui.close(label);
        if (ui.wasClicked(label)) toggled.is_open = !toggled.is_open;
        ui.write("ok", .{});
    }
};

test "a click whose body gives an element its first transition of the text color starts it from the color its text showed (css-transitions-1 §starting)" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(ToggledLabel, .{}, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.label { width: 100px; height: 40px; font-size: 10px; color: #ff0000; }
        \\.label:open { color: #0000ff; transition: color 1s linear; }
    });
    try driver.click(.{ .id = .named("label") });
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(250));
    var buffer: [4]Color = undefined;
    try testing.expectEqualSlices(Color, &.{ .rgb(0xbf0040), .rgb(0xbf0040) }, try glyphColors(driver, &buffer));
}

test "@starting-style gives an element's first style the values its transitions start from (css-transitions-2 §defining-before-change-style)" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 200px; height: 50px; background-color: #0000ff; transition: width 1s linear, background-color 1s linear; }
        \\@starting-style { .swatch { width: 100px; background-color: #ff0000; } }
    });
    try testing.expectEqual(@as(f32, 100), (try sheetedSwatch(driver)).rect.w);
    try harness.advance(.fromMilliseconds(250));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(@as(f32, 125), (try sheetedSwatch(driver)).rect.w);
    try testing.expectEqual(Color.rgb(0xbf0040), (try sheetedSwatch(driver)).record.color);
    try harness.advance(.fromMilliseconds(750));
    try testing.expectEqual(@as(f32, 200), (try sheetedSwatch(driver)).rect.w);
    try driver.window.setSheet(
        \\.swatch { width: 300px; height: 50px; background-color: #0000ff; transition: width 1s linear; }
        \\@starting-style { .swatch { width: 100px; } }
    , null);
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(@as(f32, 250), (try sheetedSwatch(driver)).rect.w);
}

test "a nested @starting-style gives an element that leaves display: none the values its transitions start from (css-transitions-2 §defining-before-change-style)" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 200px; height: 50px; background-color: #0000ff; display: none; transition: width 1s linear; }
        \\.swatch:open { display: flex; @starting-style { width: 100px; } }
    });
    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try testing.expectEqual(@as(f32, 100), (try sheetedSwatch(driver)).rect.w);
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(@as(f32, 150), (try sheetedSwatch(driver)).rect.w);
}

test "an element that leaves display: none starts its transform from its @starting-style, whatever it declared while hidden, and a turn ends with its display (css-transitions-2 §defining-before-change-style)" {
    for ([_][]const u8{ "transform", "all" }) |name| {
        var on = false;
        var renders: u32 = 0;
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const sheet = try testing.allocator.print(
            \\.swatch {{ width: 100px; height: 50px; background-color: #ff0000; transform: translateX(40px); display: none; transition: {s} 1s linear; }}
            \\.swatch:open {{ display: flex; }}
            \\@starting-style {{ .swatch {{ transform: translateX(80px); }} }}
        , .{name});
        defer testing.allocator.free(sheet);
        const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = sheet });
        // The second time it goes and comes in the middle of its way.
        for (0..2) |_| {
            on = true;
            driver.window.invalidate();
            try harness.advance(.zero);
            try expectNear(.translation(.{ .x = 80, .y = 0, .z = 0 }), swatchPlane(driver));
            try harness.advance(.fromMilliseconds(500));
            try expectNear(.translation(.{ .x = 60, .y = 0, .z = 0 }), swatchPlane(driver));
            on = false;
            driver.window.invalidate();
            try harness.advance(.zero);
            try testing.expect(!isRunning(&driver.window.core.scene.animations));
        }
    }
}

test "a starting transform that takes a share of the box shows there from the first frame, of an element that is new or leaves display: none" {
    // With an end whose functions are known and one that needs the element.
    for ([_][]const u8{ "translate(20px, 100%)", "translate(2em, 100%)" }) |end| for ([_]bool{ false, true }) |is_hidden| {
        errdefer std.debug.print("{s} {}\n", .{ end, is_hidden });
        var on = false;
        var renders: u32 = 0;
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const sheet = try testing.allocator.print(
            \\.swatch {{ width: 100px; height: 50px; font-size: 10px; background-color: #ff0000; transform: {s}; transition: transform 1s linear; {s} }}
            \\.swatch:open {{ display: flex; }}
            \\@starting-style {{ .swatch {{ transform: translate(1em, 20%); }} }}
        , .{ end, if (is_hidden) "display: none" else "" });
        defer testing.allocator.free(sheet);
        const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = sheet });
        if (is_hidden) {
            on = true;
            driver.window.invalidate();
            try harness.advance(.zero);
        }
        try expectNear(.translation(.{ .x = 10, .y = 10, .z = 0 }), swatchPlane(driver));
        try harness.advance(.fromMilliseconds(500));
        try expectNear(.translation(.{ .x = 15, .y = 30, .z = 0 }), swatchPlane(driver));
    };
}

test "a warm frame in the middle of a sheet's turn, or of a transition from a starting style, allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var on = false;
    var renders: u32 = 0;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Sheeted, .{ .on = &on, .renders = &renders }, .{ .sheet =
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; transition: transform 1s linear, width 1s linear; }
        \\.swatch:open { transform: rotate(360deg); width: 200px; }
        \\@starting-style { .swatch { width: 50px; } }
    });
    defer window.deinit();
    try window.frame();
    var now: Io.Timestamp = .zero;
    for (0..3) |turn| {
        on = !on;
        window.invalidate();
        for (0..12) |step_index| {
            const before = failing;
            try window.runTimers(now);
            try window.runFrameTimers();
            try window.frame();
            if (turn == 2 and step_index != 0) {
                try testing.expectEqual(step_index < 10, window.hasFrameTimers());
                try testing.expectEqual(before.allocations, failing.allocations);
                try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
            }
            now = now.addDuration(.fromMilliseconds(100));
        }
    }
}

test "translate, rotate and scale apply in that order before the transform, the translation's share of the border box or of the content box as transform-box says (css-transforms-2 §ctm)" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 100px; height: 50px; padding: 10px; translate: 10px 20%; rotate: 90deg; scale: 2 1; transform: translateX(5px); }
        \\.swatch:open { transform-box: content-box; }
    });
    const radians = pi / 180.0;
    const expected = Mat4.translation(.{ .x = 10, .y = 10, .z = 0 }).times(.rotationZ(90 * radians)).times(.scaling(.{ .x = 2, .y = 1, .z = 1 })).times(.translation(.{ .x = 5, .y = 0, .z = 0 }));
    try expectNear(expected, swatchPlane(driver));
    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try expectNear(Mat4.translation(.{ .x = 10, .y = 6, .z = 0 }).times(.rotationZ(90 * radians)).times(.scaling(.{ .x = 2, .y = 1, .z = 1 })).times(.translation(.{ .x = 5, .y = 0, .z = 0 })), swatchPlane(driver));
}

test "a sheet's transition of rotate moves the turn alone, beside a transform that jumps, and runs no body, no layout and no paint" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; transition: rotate 1s linear; }
        \\.swatch:open { rotate: 90deg; transform: translateX(100px); }
    });
    try expectNear(.identity, swatchPlane(driver));
    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    const radians = pi / 180.0;
    const moved = Mat4.translation(.{ .x = 100, .y = 0, .z = 0 });
    try expectNear(moved, swatchPlane(driver));
    for ([_]f32{ 22.5, 45, 67.5 }) |angle| {
        try harness.advance(.fromMilliseconds(250));
        const frame = driver.lastFrame();
        try testing.expectEqual(0, frame.stats.views_rendered);
        try testing.expectEqual(0, frame.stats.layouts);
        try testing.expectEqual(0, frame.stats.segments_painted);
        try expectNear(Mat4.rotationZ(angle * radians).times(moved), swatchPlane(driver));
    }
    try harness.advance(.fromMilliseconds(250));
    try expectNear((style.Rotate{ .angle = 90 }).matrix().times(moved), swatchPlane(driver));
    try testing.expect(!driver.window.hasFrameTimers());
    try testing.expectEqual(2, renders);
}

test "a sheet's keyframes of scale and translate move the plane from none, each by its own numbers" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\@keyframes grow { to { scale: 3; translate: 40px } }
        \\.swatch { width: 100px; height: 50px; }
        \\.swatch:open { animation: grow 1s linear forwards; }
    });
    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try expectNear(Mat4.translation(.{ .x = 20, .y = 0, .z = 0 }).times(.scaling(.{ .x = 2, .y = 2, .z = 1 })), swatchPlane(driver));
    try harness.advance(.fromMilliseconds(600));
    try expectNear(Mat4.translation(.{ .x = 40, .y = 0, .z = 0 }).times(.scaling(.{ .x = 3, .y = 3, .z = 1 })), swatchPlane(driver));
    try testing.expect(!driver.window.hasFrameTimers());
}

/// A panel that opens from no height to the height of its content when
/// `on` says, with the transition its props name, and with the class
/// `panel` inside a page of the class `page`, for a sheet.
const Accordion = struct {
    pub const Props = struct {
        on: *const bool,
        renders: *u32,
        transition: ?*const style.Transition = null,
    };

    pub fn render(_: *Accordion, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .classes = &.{.named("page")}, .width = .fill, .height = .fill });
        defer ui.close(page);
        const panel = ui.open(.{
            .id = .named("panel"),
            .classes = &.{.named("panel")},
            .states = .init(.{ .open = props.on.* }),
            .width = .{ .fixed = 200 },
            .height = if (props.transition == null) .auto else if (props.on.*) .auto else .{ .fixed = 0 },
            .transition = props.transition,
        });
        ui.close(ui.open(.{ .width = .fill, .height = .{ .fixed = 120 } }));
        ui.close(panel);
    }
};

fn panelHeight(driver: *const Harness.Driver) !f32 {
    return (try driver.find(.{ .id = .named("panel") })).rect.h;
}

const height_to_auto: style.Transition = .{
    .properties = .initOne(.height),
    .timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .linear } },
    .sizes = .allow_keywords,
};

test "a transition of a height to auto that allows keywords moves to the height the content lays out at and back, and its frames run no body (css-values-5 §interpolate-size)" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Accordion, .{ .on = &on, .renders = &renders, .transition = &height_to_auto }, .{ .size = .{ .w = 320, .h = 240 } });
    try testing.expectEqual(@as(f32, 0), try panelHeight(driver));

    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try testing.expectEqual(@as(f32, 0), try panelHeight(driver));
    try testing.expect(driver.window.hasFrameTimers());
    for ([_]f32{ 30, 60, 90 }) |height| {
        try harness.advance(.fromMilliseconds(250));
        try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
        try testing.expectApproxEqAbs(height, try panelHeight(driver), 0.01);
    }
    try harness.advance(.fromMilliseconds(250));
    try testing.expectEqual(@as(f32, 120), try panelHeight(driver));
    try testing.expect(!driver.window.hasFrameTimers());
    const tape = &driver.window.core.views.items(.tape)[0];
    const found = try driver.find(.{ .id = .named("panel") });
    const node = std.mem.findScalar(Tape.Key, tape.nodes.items(.key), found.key).?;
    try testing.expectEqual(style.Sizing.auto, tape.nodes.items(.layout)[node].height);

    on = false;
    driver.window.invalidate();
    try harness.advance(.zero);
    try testing.expectEqual(@as(f32, 120), try panelHeight(driver));
    try harness.advance(.fromMilliseconds(500));
    try testing.expectApproxEqAbs(@as(f32, 60), try panelHeight(driver), 0.01);
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(@as(f32, 0), try panelHeight(driver));
    try testing.expectEqual(3, renders);
}

test "a height that a sheet moves to auto, where an element around it allows keywords, moves to the height of its content, and one that allows none jumps" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Accordion, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.page { interpolate-size: allow-keywords; }
        \\.panel { height: 0; overflow: hidden; transition: height 1s linear; }
        \\.panel:open { height: auto; }
    });
    try testing.expectEqual(@as(f32, 0), try panelHeight(driver));
    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try testing.expectEqual(@as(f32, 0), try panelHeight(driver));
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectApproxEqAbs(@as(f32, 60), try panelHeight(driver), 0.01);
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(@as(f32, 120), try panelHeight(driver));

    var still = false;
    var harness_still: Harness = .init(testing.allocator, testing.io, .{});
    defer harness_still.deinit();
    const jumps = try harness_still.openWindow(Accordion, .{ .on = &still, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.panel { height: 0; overflow: hidden; transition: height 1s linear; }
        \\.panel:open { height: auto; }
    });
    still = true;
    jumps.window.invalidate();
    try harness_still.advance(.zero);
    try testing.expectEqual(@as(f32, 120), try panelHeight(jumps));
}

test "a height written as calc-size() moves to and from auto where nothing allows keywords (css-sizing-4 §7.2)" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Accordion, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.panel { height: 0; overflow: hidden; transition: height 1s linear; }
        \\.panel:open { height: calc-size(auto, size); }
    });
    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try testing.expectEqual(@as(f32, 0), try panelHeight(driver));
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectApproxEqAbs(@as(f32, 60), try panelHeight(driver), 0.01);
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(@as(f32, 120), try panelHeight(driver));
    on = false;
    driver.window.invalidate();
    try harness.advance(.zero);
    try testing.expectEqual(@as(f32, 120), try panelHeight(driver));
    try harness.advance(.fromMilliseconds(500));
    try testing.expectApproxEqAbs(@as(f32, 60), try panelHeight(driver), 0.01);
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(@as(f32, 0), try panelHeight(driver));

    // The spec's own example: a plain `auto` moves to and from
    // `calc-size(any, 0px)`.
    var open = false;
    var harness_any: Harness = .init(testing.allocator, testing.io, .{});
    defer harness_any.deinit();
    const any = try harness_any.openWindow(Accordion, .{ .on = &open, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.panel { height: calc-size(any, 0px); overflow: hidden; transition: height 1s linear; }
        \\.panel:open { height: auto; }
    });
    open = true;
    any.window.invalidate();
    try harness_any.advance(.zero);
    try harness_any.advance(.fromMilliseconds(500));
    try testing.expectApproxEqAbs(@as(f32, 60), try panelHeight(any), 0.01);
    try harness_any.advance(.fromMilliseconds(500));
    try testing.expectEqual(@as(f32, 120), try panelHeight(any));
}

test "a transition that allows discrete motion flips a size that does not interpolate halfway through its time (css-transitions-2 §transition-behavior)" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 100px; height: 50px; transition: width 1s linear allow-discrete; }
        \\.swatch:open { width: auto; }
    });
    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try testing.expectEqual(@as(f32, 100), (try sheetedSwatch(driver)).rect.w);
    try harness.advance(.fromMilliseconds(450));
    try testing.expectEqual(@as(f32, 100), (try sheetedSwatch(driver)).rect.w);
    try harness.advance(.fromMilliseconds(100));
    try testing.expectEqual(@as(f32, 0), (try sheetedSwatch(driver)).rect.w);
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
}

/// The decor of the swatch of `driver`'s window.
fn swatchDecor(driver: *const Harness.Driver) !Tape.Decor {
    const tape = &driver.window.core.views.items(.tape)[0];
    const found = try driver.find(.{ .id = .named("swatch") });
    const node: u32 = @intCast(std.mem.findScalar(Tape.Key, tape.nodes.items(.key), found.key).?);
    return tape.decors.items[tape.decorOf(node).?];
}

test "an inset moves the sides it sets while the others stay auto" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { position: absolute; top: 0px; left: 0px; width: 40px; height: 40px; background-color: #ff0000; transition: top 1s linear, left 1s linear; }
        \\.swatch:open { top: 20px; left: 200px; }
    });
    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    const half = (try sheetedSwatch(driver)).rect;
    try testing.expectApproxEqAbs(@as(f32, 100), half.x, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 10), half.y, 0.01);
    try harness.advance(.fromMilliseconds(600));
    const end = (try sheetedSwatch(driver)).rect;
    try testing.expectEqual(@as(f32, 200), end.x);
    try testing.expectEqual(@as(f32, 20), end.y);
}

test "a sheet moves a margin, a filter and a clip path, laying out only for the margin and running no body" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; margin-left: 0px; filter: blur(0px); clip-path: circle(10px at 50% 50%); transition: margin 1s linear, filter 1s linear, clip-path 1s linear; }
        \\.swatch:open { margin-left: 100px; filter: blur(8px) grayscale(1); clip-path: circle(50px at 50% 50%); }
    });
    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(500));
    const frame = driver.lastFrame();
    try testing.expectEqual(0, frame.stats.views_rendered);
    try testing.expectEqual(1, frame.stats.layouts);
    try testing.expectApproxEqAbs(@as(f32, 50), (try sheetedSwatch(driver)).rect.x, 0.01);
    const decor = try swatchDecor(driver);
    try testing.expectEqualSlices(style.Filter, &.{ .{ .blur = 4 }, .{ .grayscale = 0.5 } }, decor.effect.filter);
    try testing.expectApproxEqAbs(@as(f32, 30), decor.effect.clip_path.?.shape.?.circle.radius.length.px, 0.01);
    try harness.advance(.fromMilliseconds(600));
    try testing.expectEqual(@as(f32, 100), (try sheetedSwatch(driver)).rect.x);
    try testing.expectEqualSlices(style.Filter, &.{ .{ .blur = 8 }, .{ .grayscale = 1 } }, (try swatchDecor(driver)).effect.filter);
    try testing.expect(!driver.window.hasFrameTimers());

    var still = false;
    var harness_paint: Harness = .init(testing.allocator, testing.io, .{});
    defer harness_paint.deinit();
    const painted = try harness_paint.openWindow(Sheeted, .{ .on = &still, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; transition: filter 1s linear; }
        \\.swatch:open { filter: brightness(2); }
    });
    still = true;
    painted.window.invalidate();
    try harness_paint.advance(.zero);
    try harness_paint.advance(.fromMilliseconds(500));
    try testing.expectEqual(0, painted.lastFrame().stats.layouts);
    try testing.expectEqual(1, painted.lastFrame().stats.segments_painted);
    try testing.expectEqualSlices(style.Filter, &.{.{ .brightness = 1.5 }}, (try swatchDecor(painted)).effect.filter);
}

/// A window of `Sheeted` whose swatch `sheet` clips, at rest and closed.
const Clipped = struct {
    on: bool = false,
    renders: u32 = 0,
    harness: Harness,
    driver: *Harness.Driver = undefined,

    fn open(clipped: *Clipped, gpa: Allocator, sheet: []const u8) !void {
        clipped.* = .{ .harness = .init(gpa, testing.io, .{}) };
        errdefer clipped.harness.deinit();
        clipped.driver = try clipped.harness.openWindow(Sheeted, .{ .on = &clipped.on, .renders = &clipped.renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = sheet });
    }

    fn turn(clipped: *Clipped, is_on: bool) !void {
        clipped.on = is_on;
        clipped.driver.window.invalidate();
        try clipped.harness.advance(.zero);
    }

    fn wait(clipped: *Clipped, milliseconds: i64) !void {
        try clipped.harness.advance(.fromMilliseconds(milliseconds));
    }

    fn shape(clipped: *Clipped) !style.Shape {
        return (try swatchDecor(clipped.driver)).effect.clip_path.?.shape.?;
    }

    /// The radius of each circle that the swatch's border follows, or how far
    /// across the first point of its polygon or its path is.
    fn borderLengths(clipped: *Clipped) !struct { f32, ?f32 } {
        const border = (try swatchDecor(clipped.driver)).effect.images.?.contour.?.border_shape.?;
        const first = struct {
            fn of(clip: style.ClipPath) f32 {
                return switch (clip.shape.?) {
                    .circle => |circle| circle.radius.length.px,
                    .polygon => |polygon| polygon.points[0].x.px,
                    .path => |path| path.commands[0].move.x.px,
                    else => unreachable,
                };
            }
        };
        return .{ first.of(border.outer), if (border.inner) |inner| first.of(inner) else null };
    }

    /// How far across the first point of the swatch's `border-shape` or
    /// `clip-path` is.
    fn firstLength(clipped: *Clipped, property: []const u8) !f32 {
        if (std.mem.eql(u8, property, "border-shape")) return (try clipped.borderLengths())[0];
        return switch (try clipped.shape()) {
            .polygon => |polygon| polygon.points[0].x.px,
            .path => |path| path.commands[0].move.x.px,
            else => unreachable,
        };
    }

    /// Whether the swatch has a clip path or a border shape.
    fn isCut(clipped: *Clipped) !bool {
        const tape = &clipped.driver.window.core.views.items(.tape)[0];
        const found = try clipped.driver.find(.{ .id = .named("swatch") });
        const decor = tape.decorOf(nodeOf(tape, found.key).?) orelse return false;
        const effect = &tape.decors.items[decor].effect;
        const images = effect.images orelse return effect.clip_path != null;
        return effect.clip_path != null or (images.contour orelse return false).border_shape != null;
    }

    /// Expects the first point of the polygon that clips the swatch.
    fn expectPoint(clipped: *Clipped, x: f32, y: f32) !void {
        const point = (try clipped.shape()).polygon.points[0];
        try testing.expectApproxEqAbs(x, point.x.px, 0.01);
        try testing.expectApproxEqAbs(y, point.y.px, 0.01);
    }
};

test "a polygon and a path move point by point to one of as many, and to any other they jump (css-shapes-1 §basic-shape-interpolation)" {
    const Case = struct { from: []const u8, to: []const u8, half: ?style.Distance };
    for ([_]Case{
        .{ .from = "polygon(0px 0px, 80px 0px, 0px 40px)", .to = "polygon(20px 10%, 80px 0px, 0px 40px)", .half = .pixels(10) },
        .{ .from = "polygon(0px 0px, 80px 0px, 0px 40px)", .to = "polygon(100% 0px, 80px 0px, 0px 40px)", .half = .share(0.5) },
        .{ .from = "path('M 0 0 H 80 L 0 40 z')", .to = "path('M 20 0 H 80 L 0 40 z')", .half = .pixels(10) },
        .{ .from = "path('M 0 0 L 80 0 L 0 40 z')", .to = "shape(from 20px 0px, line to 80px 0px, line to 0px 40px, close)", .half = .pixels(10) },
        .{ .from = "path('M 0 0 H 80 L 0 40 z')", .to = "shape(from 20px 0px, line to 80px 0px, line to 0px 40px, close)", .half = null },
        .{ .from = "ellipse(10px 20px at 0px 0px)", .to = "ellipse(30px 20px at 0px 0px)", .half = .pixels(20) },
        .{ .from = "polygon(0px 0px, 80px 0px, 0px 40px)", .to = "polygon(20px 0px, 80px 0px)", .half = null },
        .{ .from = "polygon(0px 0px, 80px 0px, 0px 40px)", .to = "polygon(evenodd, 20px 0px, 80px 0px, 0px 40px)", .half = null },
        .{ .from = "path('M 0 0 H 80 L 0 40 z')", .to = "path('M 20 0 H 80 L 0 40')", .half = null },
        .{ .from = "polygon(0px 0px, 80px 0px, 0px 40px)", .to = "polygon(20px 0px, 80px 0px, 0px 40px) content-box", .half = null },
        .{ .from = "circle(10px)", .to = "circle(closest-side)", .half = null },
    }) |case| for ([_][]const u8{ "transition: clip-path 1s linear", "animation: turn 1s linear" }) |motion_of| {
        errdefer std.debug.print("{s} to {s}, {s}\n", .{ case.from, case.to, motion_of });
        var buffer: [600]u8 = undefined;
        const is_animation = std.mem.startsWith(u8, motion_of, "animation");
        var clipped: Clipped = undefined;
        try clipped.open(testing.allocator, try std.mem.print(&buffer,
            \\.swatch {{ width: 100px; height: 50px; background-color: #ff0000; clip-path: {s}; {s} }}
            \\.swatch:open {{ clip-path: {s} }}
            \\@keyframes turn {{ from {{ clip-path: {s} }} to {{ clip-path: {s} }} }}
        , .{ case.from, motion_of, case.to, case.from, case.to }));
        defer clipped.harness.deinit();
        try clipped.turn(true);
        try clipped.wait(500);
        try testing.expectEqual(0, clipped.driver.lastFrame().stats.views_rendered);
        const shape = try clipped.shape();
        const first: ?style.Distance = switch (shape) {
            .polygon => |polygon| polygon.points[0].x,
            .path => |path| path.commands[0].move.x,
            .ellipse => |ellipse| ellipse.x.length,
            else => null,
        };
        if (case.half) |half| {
            try testing.expectApproxEqAbs(half.px, first.?.px, 0.01);
            try testing.expectApproxEqAbs(half.percent, first.?.percent, 0.0001);
        } else if (first) |at| try testing.expectEqual(20, at.px) else try testing.expect(shape.circle.radius == .closest_side);
        try testing.expectEqual(case.half != null or is_animation, clipped.driver.window.hasFrameTimers());
        try clipped.wait(600);
        try testing.expect(!clipped.driver.window.hasFrameTimers());
    };
}

test "a border shape moves with its one shape or its two, point by point, and jumps to one of another kind (css-borders-4 §border-shape-prop)" {
    const Case = struct { from: []const u8, to: []const u8, outer: ?f32, inner: ?f32 = null, end: f32 = 40 };
    for ([_]Case{
        .{ .from = "polygon(0px 0px, 80px 0px, 0px 40px)", .to = "polygon(20px 10%, 80px 0px, 0px 40px)", .outer = 10, .end = 20 },
        .{ .from = "path('M 0 0 H 80 L 0 40 z') border-box", .to = "path('M 30 0 H 80 L 0 40 z') border-box", .outer = 15, .end = 30 },
        .{ .from = "circle(20px) circle(10px)", .to = "circle(40px) circle(20px)", .outer = 30, .inner = 15 },
        .{ .from = "circle(20px)", .to = "circle(40px) half-border-box circle(10px) half-border-box", .outer = 30, .inner = 15 },
        .{ .from = "circle(20px)", .to = "circle(40px) border-box", .outer = null },
        .{ .from = "circle(20px)", .to = "circle(40px) circle(10px)", .outer = null },
        .{ .from = "none", .to = "circle(40px)", .outer = null },
        .{ .from = "polygon(0px 0px, 80px 0px, 0px 40px)", .to = "polygon(40px 0px, 80px 0px)", .outer = null },
    }) |case| for ([_][]const u8{ "transition: border-shape 1s linear", "transition: all 1s linear", "animation: turn 1s linear" }) |motion_of| {
        errdefer std.debug.print("{s} to {s}, {s}\n", .{ case.from, case.to, motion_of });
        var buffer: [600]u8 = undefined;
        const is_animation = std.mem.startsWith(u8, motion_of, "animation");
        var clipped: Clipped = undefined;
        try clipped.open(testing.allocator, try std.mem.print(&buffer,
            \\.swatch {{ width: 100px; height: 50px; border: 4px solid; background-color: #ff0000; border-shape: {s}; {s} }}
            \\.swatch:open {{ border-shape: {s} }}
            \\@keyframes turn {{ from {{ border-shape: {s} }} to {{ border-shape: {s} }} }}
        , .{ case.from, motion_of, case.to, case.from, case.to }));
        defer clipped.harness.deinit();
        try clipped.turn(true);
        try clipped.wait(500);
        try testing.expectEqual(0, clipped.driver.lastFrame().stats.views_rendered);
        const outer, const inner = try clipped.borderLengths();
        try testing.expectApproxEqAbs(case.outer orelse 40, outer, 0.01);
        if (case.inner) |half| try testing.expectApproxEqAbs(half, inner.?, 0.01);
        try testing.expectEqual(case.outer != null or is_animation, clipped.driver.window.hasFrameTimers());
        try clipped.wait(600);
        try testing.expect(!clipped.driver.window.hasFrameTimers());
        if (!is_animation) try testing.expectApproxEqAbs(case.end, (try clipped.borderLengths())[0], 0.01);
    };
}

test "a border shape or a clip path on its way outlives the sheet it began with, whatever the next sheet says of it" {
    const Case = struct { property: []const u8, from: []const u8, to: []const u8 };
    for ([_]Case{
        .{ .property = "border-shape", .from = "polygon(0px 0px, 80px 0px, 0px 40px)", .to = "polygon(40px 0px, 80px 0px, 0px 40px)" },
        .{ .property = "border-shape", .from = "path('M 0 0 H 80 L 0 40 z')", .to = "path('M 40 0 H 80 L 0 40 z')" },
        .{ .property = "border-shape", .from = "polygon(0px 0px, 80px 0px, 0px 40px) polygon(4px 4px, 60px 4px, 4px 30px)", .to = "polygon(40px 0px, 80px 0px, 0px 40px) polygon(44px 4px, 60px 4px, 4px 30px)" },
        .{ .property = "clip-path", .from = "polygon(0px 0px, 80px 0px, 0px 40px)", .to = "polygon(40px 0px, 80px 0px, 0px 40px)" },
        .{ .property = "clip-path", .from = "path('M 0 0 H 80 L 0 40 z')", .to = "path('M 40 0 H 80 L 0 40 z')" },
    }) |case| for ([_][]const u8{ "transition: all 1s linear", "animation: turn 1s linear" }) |motion_of| for ([_]enum { same, back, still, gone }{ .same, .back, .still, .gone }) |next| {
        errdefer std.debug.print("{s}: {s} to {s}, {s}, then {t}\n", .{ case.property, case.from, case.to, motion_of, next });
        const sheet =
            \\.swatch {{ width: 100px; height: 50px; border: 4px solid; background: linear-gradient(#ff0000, #0000ff); {s}: {s}; {s} }}
            \\@keyframes turn {{ from {{ {s}: {s} }} to {{ {s}: {s} }} }}
        ;
        const is_animation = std.mem.startsWith(u8, motion_of, "animation");
        const gpa = testing.allocator;
        const first = try gpa.print(sheet, .{ case.property, case.from, motion_of, case.property, case.from, case.property, case.to });
        defer gpa.free(first);
        const second = try gpa.print(sheet, .{ case.property, case.to, motion_of, case.property, case.from, case.property, case.to });
        defer gpa.free(second);
        const still = try gpa.print(sheet, .{ case.property, case.to, "", case.property, case.from, case.property, case.to });
        defer gpa.free(still);
        var clipped: Clipped = undefined;
        try clipped.open(gpa, first);
        defer clipped.harness.deinit();
        const window = &clipped.driver.window;
        // Each frame draws from a sheet that is the window's no more.
        try window.setSheet(second, null);
        try clipped.wait(0);
        try clipped.wait(500);
        try testing.expectApproxEqAbs(20, try clipped.firstLength(case.property), 0.01);
        try window.setSheet(switch (next) {
            .same => second,
            .back => first,
            .still => still,
            .gone => null,
        }, null);
        if (next == .gone) {
            try clipped.wait(0);
            try clipped.wait(100);
            continue;
        }
        const at_once: f32, const later: f32, const at_rest: f32 = switch (next) {
            .same => .{ 20, 30, 40 },
            .back => .{ 20, if (is_animation) 30 else 10, 0 },
            .still, .gone => .{ 40, 40, 40 },
        };
        try clipped.wait(0);
        try testing.expectApproxEqAbs(at_once, try clipped.firstLength(case.property), 0.01);
        try clipped.wait(250);
        try testing.expectApproxEqAbs(later, try clipped.firstLength(case.property), 0.01);
        window.invalidate();
        try clipped.wait(0);
        try clipped.wait(1000);
        try testing.expect(!window.hasFrameTimers());
        try testing.expectApproxEqAbs(at_rest, try clipped.firstLength(case.property), 0.01);
    };
}

test "a border shape on its way turns back from where it shows, stays while another property changes, and allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var clipped: Clipped = undefined;
    try clipped.open(failing.allocator(),
        \\.swatch { width: 100px; height: 50px; border: 4px solid; background-color: #ff0000; border-shape: polygon(0px 0px, 80px 0px, 0px 40px); transition: border-shape 1s linear }
        \\.swatch:open { border-shape: polygon(40px 20px, 80px 0px, 0px 40px) }
    );
    defer clipped.harness.deinit();
    try clipped.turn(true);
    try clipped.wait(250);
    try testing.expectApproxEqAbs(10, (try clipped.borderLengths())[0], 0.01);
    clipped.driver.window.invalidate();
    try clipped.harness.advance(.zero);
    try testing.expectApproxEqAbs(10, (try clipped.borderLengths())[0], 0.01);
    try clipped.turn(false);
    try clipped.wait(125);
    try testing.expectApproxEqAbs(5, (try clipped.borderLengths())[0], 0.01);
    try clipped.wait(150);
    try testing.expectApproxEqAbs(0, (try clipped.borderLengths())[0], 0.01);
    try testing.expect(!clipped.driver.window.hasFrameTimers());
    for ([_]bool{ true, false, true }) |is_on| {
        try clipped.turn(is_on);
        for (0..10) |frame| {
            const before = failing;
            try clipped.wait(125);
            if (frame < 3 or frame > 6) continue;
            try testing.expectEqual(before.allocations, failing.allocations);
            try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
        }
    }
}

test "a clip path on its way turns back from where it shows, and goes on from there to a third (css-transitions-1 §reversing)" {
    var clipped: Clipped = undefined;
    try clipped.open(testing.allocator,
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; clip-path: polygon(0px 0px, 80px 0px, 0px 40px); transition: clip-path 1s linear }
        \\.swatch:open { clip-path: polygon(40px 20px, 80px 0px, 0px 40px) }
    );
    defer clipped.harness.deinit();
    const window = &clipped.driver.window;
    try clipped.turn(true);
    try clipped.wait(250);
    try clipped.expectPoint(10, 5);
    try clipped.turn(false);
    try clipped.expectPoint(10, 5);
    try clipped.wait(125);
    try clipped.expectPoint(5, 2.5);
    try clipped.wait(150);
    try clipped.expectPoint(0, 0);
    try testing.expect(!window.hasFrameTimers());

    try clipped.turn(true);
    try clipped.wait(500);
    try clipped.expectPoint(20, 10);
    for ([_][]const u8{ "60px 10px", "20px 50px" }, [_]geometry.Point{ .{ .x = 40, .y = 10 }, .{ .x = 30, .y = 30 } }) |to, half| {
        var buffer: [300]u8 = undefined;
        try window.setSheet(try std.mem.print(&buffer,
            \\.swatch {{ width: 100px; height: 50px; background-color: #ff0000; clip-path: polygon({s}, 80px 0px, 0px 40px); transition: clip-path 1s linear }}
        , .{to}), null);
        try clipped.harness.advance(.zero);
        try clipped.wait(500);
        try clipped.expectPoint(half.x, half.y);
    }
    try clipped.wait(600);
    try clipped.expectPoint(20, 50);
}

test "a clip path moves from what the element showed when a look brings the transition with it" {
    var clipped: Clipped = undefined;
    try clipped.open(testing.allocator,
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; clip-path: polygon(0px 0px, 100px 0px, 100px 50px, 0px 50px) }
        \\.swatch:hover { clip-path: polygon(40px 20px, 100px 0px, 100px 50px, 0px 50px); transition: clip-path 1s linear }
    );
    defer clipped.harness.deinit();
    try clipped.driver.hover(.{ .id = .named("swatch") });
    try clipped.wait(0);
    try clipped.wait(500);
    try testing.expectEqual(1, clipped.renders);
    try clipped.expectPoint(20, 10);
}

test "a clip path and a border shape jump to and from none, half way where the transition allows it (css-shapes-1 §interpolating-shape)" {
    for ([_][2][]const u8{
        .{ "clip-path", "inset(10px)" },
        .{ "clip-path", "inset(10px round 8px)" },
        .{ "clip-path", "polygon(0px 0px, 80px 0px, 0px 40px)" },
        .{ "border-shape", "circle(20px)" },
    }) |case| for ([_]bool{ false, true }) |is_discrete| {
        const property, const shape = case;
        errdefer std.debug.print("{s}: {s} {}\n", .{ property, shape, is_discrete });
        var buffer: [512]u8 = undefined;
        var clipped: Clipped = undefined;
        try clipped.open(testing.allocator, try std.mem.print(&buffer,
            \\.swatch {{ width: 100px; height: 50px; background-color: #ff0000; border: 1px solid; transition: {s} 1s linear{s} }}
            \\.swatch:open {{ {s}: {s} }}
        , .{ property, if (is_discrete) " allow-discrete" else "", property, shape }));
        defer clipped.harness.deinit();
        try testing.expect(!try clipped.isCut());
        for ([_]bool{ true, false }) |is_cut| {
            clipped.driver.window.core.allowKeep(0);
            try clipped.turn(is_cut);
            try clipped.wait(400);
            try testing.expectEqual(is_cut != is_discrete, try clipped.isCut());
            try clipped.wait(200);
            try testing.expectEqual(is_cut, try clipped.isCut());
            try clipped.wait(600);
            try testing.expectEqual(is_cut, try clipped.isCut());
            try testing.expect(!clipped.driver.window.hasFrameTimers());
        }
    };
}

test "keyframes move a clip path over what the animation before them shows of it" {
    var clipped: Clipped = undefined;
    try clipped.open(testing.allocator,
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; clip-path: polygon(0px 0px, 80px 0px, 0px 40px); animation: across 1s linear, on 1s linear }
        \\@keyframes across { to { clip-path: polygon(40px 0px, 80px 0px, 0px 40px) } }
        \\@keyframes on { to { clip-path: polygon(0px 40px, 80px 0px, 0px 40px) } }
    );
    defer clipped.harness.deinit();
    try clipped.wait(500);
    // Half of the way from the point (20, 0) that the first shows to (0, 40).
    try clipped.expectPoint(10, 20);
}

test "a frame in the middle of a clip path's transition allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var clipped: Clipped = undefined;
    try clipped.open(failing.allocator(),
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; clip-path: polygon(0px 0px, 80px 0px, 0px 40px); transition: clip-path 1s linear }
        \\.swatch:open { clip-path: polygon(40px 20px, 80px 0px, 0px 40px) }
    );
    defer clipped.harness.deinit();
    for ([_]bool{ true, false, true }) |is_on| {
        try clipped.turn(is_on);
        for (0..10) |frame| {
            const before = failing;
            try clipped.wait(125);
            if (frame < 3 or frame > 6) continue;
            try testing.expectEqual(before.allocations, failing.allocations);
            try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
        }
    }
}

test "a clip path that may move and is none makes no group at rest" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; transition: all 1s linear; }
        \\.swatch:open { clip-path: inset(10px); }
    });
    const tape = &driver.window.core.views.items(.tape)[0];
    try testing.expectEqual(null, tape.decorOf(nodeOf(tape, (try driver.find(.{ .id = .named("swatch") })).key).?));
    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(10, (try swatchDecor(driver)).effect.clip_path.?.shape.?.inset.top.px);
    on = false;
    driver.window.invalidate();
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(1100));
    try testing.expect(!(try swatchDecor(driver)).effect.isGroup());
}

test "a list of filters moves function by function in any order, the shorter by functions that do nothing, and two lists that do not pair jump (filter-effects-1 §interpolation-of-filters)" {
    const Case = struct { []const u8, []const u8, []const style.Filter };
    const cases = [_]Case{
        .{ "sepia(1) blur(4px)", "sepia(0.5) blur(8px)", &.{ .{ .sepia = 0.75 }, .{ .blur = 6 } } },
        .{ "none", "saturate(3) drop-shadow(10px -20px 4px #ff000080)", &.{ .{ .saturate = 2 }, .{ .drop_shadow = .{ .offset = .{ .x = 5, .y = -10 }, .blur = 2, .color = .{ .r = 255, .g = 0, .b = 0, .a = 64 } } } } },
        .{ "blur(4px) hue-rotate(90deg) hue-rotate(20deg)", "blur(8px)", &.{ .{ .blur = 6 }, .{ .hue_rotate = 45 }, .{ .hue_rotate = 10 } } },
        .{ "blur(4px) sepia(1)", "sepia(1) blur(4px)", &.{ .{ .sepia = 1 }, .{ .blur = 4 } } },
    };
    for (cases) |case| for ([_][]const u8{ "filter", "backdrop-filter" }) |property| {
        var on = false;
        var renders: u32 = 0;
        const sheet = try testing.allocator.print(
            \\.swatch {{ width: 100px; height: 50px; background-color: #ff0000; {s}: {s}; transition: {s} 1s linear; }}
            \\.swatch:open {{ {s}: {s}; }}
        , .{ property, case[0], property, property, case[1] });
        defer testing.allocator.free(sheet);
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = sheet });
        on = true;
        driver.window.invalidate();
        try harness.advance(.zero);
        try harness.advance(.fromMilliseconds(500));
        try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
        const effect = (try swatchDecor(driver)).effect;
        try testing.expectEqualDeep(case[2], if (std.mem.eql(u8, property, "filter")) effect.filter else effect.backdrop_filter);
        try harness.advance(.fromMilliseconds(500));
        try testing.expect(!driver.window.hasFrameTimers());
    };
}

test "a filter sent to a longer list and back mid-way goes on from what it shows" {
    const timing: motion.Timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .linear } };
    const blurred = filterShown(&.{.{ .blur = 8 }});
    const both = filterShown(&.{ .{ .blur = 8 }, .{ .brightness = 3 } });
    var moving: Moving = .{ .view = 0, .node = 0, .renders = 0, .declared = blurred, .target = filterShown(&.{}), .timing = timing, .delay = .zero, .is_inherited = false };
    var buffer: [@typeInfo(Vector).vector.len]style.Filter = undefined;
    const start: Io.Timestamp = .zero;
    restart(&moving, blurred, start);
    const first = start.addDuration(.fromMilliseconds(500));
    try testing.expectEqualDeep(&[_]style.Filter{.{ .blur = 4 }}, filtersOf(moving.at(first), &buffer));
    restart(&moving, both, first);
    try testing.expectEqualDeep(&[_]style.Filter{.{ .blur = 4 }}, filtersOf(moving.at(first), &buffer));
    const second = first.addDuration(.fromMilliseconds(500));
    try testing.expectEqualDeep(&[_]style.Filter{ .{ .blur = 6 }, .{ .brightness = 2 } }, filtersOf(moving.at(second), &buffer));
    restart(&moving, filterShown(&.{}), second);
    const third = second.addDuration(.fromMilliseconds(500));
    try testing.expectEqualDeep(&[_]style.Filter{ .{ .blur = 3 }, .{ .brightness = 1.5 } }, filtersOf(moving.at(third), &buffer));
    try testing.expect(moving.target.eql(filterShown(&.{})));
    try testing.expectEqualDeep(&[_]style.Filter{ .{ .blur = 0 }, .{ .brightness = 1 } }, filtersOf(moving.at(second.addDuration(.fromSeconds(1))), &buffer));
}

test "a filter that adds goes after the element's own, and one that accumulates adds to it past doing nothing (filter-effects-1 §addition)" {
    const under = filterShown(&.{ .{ .blur = 2 }, .{ .brightness = 1.5 } });
    const value = filterShown(&.{ .{ .blur = 3 }, .{ .brightness = 2 } });
    var buffer: [@typeInfo(Vector).vector.len]style.Filter = undefined;
    var sum: Stored.FilterLists.Sum = .{};
    try testing.expectEqualDeep(&[_]style.Filter{ .{ .blur = 2 }, .{ .brightness = 1.5 }, .{ .blur = 3 }, .{ .brightness = 2 } }, filtersOf(composeFilters(under, value, .add, &sum), &buffer));
    sum = .{};
    try testing.expectEqualDeep(&[_]style.Filter{ .{ .blur = 5 }, .{ .brightness = 2.5 } }, filtersOf(composeFilters(under, value, .accumulate, &sum), &buffer));
    // A list whose functions differ replaces, and one of more numbers than a
    // vector holds adds as well.
    const shadow: style.Filter = .{ .drop_shadow = .{ .offset = .{ .x = 1, .y = 1 } } };
    try testing.expect(composeFilters(under, filterShown(&.{shadow}), .accumulate, &sum).eql(filterShown(&.{shadow})));
    const both = composeFilters(under, filterShown(&.{shadow}), .add, &sum);
    try testing.expectEqualDeep(&[_]style.Filter{ .{ .blur = 2 }, .{ .brightness = 1.5 }, shadow }, both.held.filters.*);
}

test "an animation that adds or accumulates goes over the element's own value, and one that replaces does not (css-animations-2 §animation-composition)" {
    const sheets = [_][:0]const u8{
        \\@keyframes widen { from { width: 20px; } to { width: 100px; } }
        \\.swatch { width: 60px; height: 50px; }
        \\.swatch:open { animation: widen 1s linear forwards; }
        ,
        \\@keyframes widen { from { width: 20px; } to { width: 100px; } }
        \\.swatch { width: 60px; height: 50px; }
        \\.swatch:open { animation: widen 1s linear forwards; animation-composition: add; }
        ,
        \\@keyframes widen { from { width: 20px; } to { width: 100px; } }
        \\.swatch { width: 60px; height: 50px; }
        \\.swatch:open { animation: widen 1s linear forwards; animation-composition: accumulate; }
    };
    for (sheets, [_]f32{ 60, 120, 120 }) |sheet, width| {
        var on = false;
        var renders: u32 = 0;
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = sheet });
        on = true;
        driver.window.invalidate();
        try harness.advance(.zero);
        try harness.advance(.fromMilliseconds(500));
        try testing.expectApproxEqAbs(width, (try sheetedSwatch(driver)).rect.w, 0.01);
    }
}

test "an animation composes onto what the animations before it in the list show, and one with no keyframe at an end starts there (web-animations-1 §the-effect-stack)" {
    const sheets = [_][:0]const u8{
        \\@keyframes widen { from { width: 20px; } to { width: 100px; } }
        \\@keyframes more { from { width: 10px; } to { width: 30px; } }
        \\.swatch { width: 50px; height: 50px; animation: widen 1s linear -0.5s paused, more 1s linear -0.5s paused; animation-composition: replace, add; }
        ,
        \\@keyframes widen { from { width: 20px; } to { width: 100px; } }
        \\@keyframes reach { to { width: 200px; } }
        \\.swatch { width: 50px; height: 50px; animation: widen 1s linear -0.5s paused, reach 1s linear -0.5s paused; }
    };
    for (sheets, [_]f32{ 80, 130 }) |sheet, width| {
        var on = false;
        var renders: u32 = 0;
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = sheet });
        try testing.expectApproxEqAbs(width, (try sheetedSwatch(driver)).rect.w, 0.01);
    }
}

test "an animation that adds or accumulates goes after the element's own rotate and scale: the turns add, and the scales multiply or accumulate as a + b - 1 (css-transforms-2 §combining-transform-lists)" {
    const cases = [_]struct { sheet: [:0]const u8, plane: Mat4 }{
        .{ .sheet =
        \\@keyframes turn { from { rotate: 0deg; } to { rotate: 90deg; } }
        \\.swatch { width: 40px; height: 40px; rotate: 30deg; animation: turn 1s linear -0.5s paused; animation-composition: add; }
        , .plane = (style.Rotate{ .angle = 75 }).matrix() },
        .{ .sheet =
        \\@keyframes grow { from { scale: 1; } to { scale: 3; } }
        \\.swatch { width: 40px; height: 40px; scale: 2; animation: grow 1s linear -0.5s paused; animation-composition: add; }
        , .plane = .scaling(.{ .x = 4, .y = 4, .z = 1 }) },
        .{ .sheet =
        \\@keyframes grow { from { scale: 1; } to { scale: 3; } }
        \\.swatch { width: 40px; height: 40px; scale: 2; animation: grow 1s linear -0.5s paused; animation-composition: accumulate; }
        , .plane = .scaling(.{ .x = 3, .y = 3, .z = 1 }) },
    };
    for (cases) |case| {
        var on = false;
        var renders: u32 = 0;
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = case.sheet });
        try expectNear(case.plane, swatchPlane(driver));
    }
}

test "two turns about other axes compose into the turn whose matrix is theirs in order" {
    const shown = composeTurns(numbers(4, .{ 1, 0, 0, 90 }).vector, numbers(4, .{ 0, 1, 0, 90 }).vector);
    const turn: style.Rotate = .{ .axis = .{ .x = shown.vector[0], .y = shown.vector[1], .z = shown.vector[2] }, .angle = shown.vector[3] };
    try expectNear((style.Rotate{ .axis = .{ .x = 1, .y = 0, .z = 0 }, .angle = 90 }).matrix().times((style.Rotate{ .axis = .{ .x = 0, .y = 1, .z = 0 }, .angle = 90 }).matrix()), turn.matrix());
}

test "an animation that accumulates a shadow adds its offsets, blur, spread and color to the element's own" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\@keyframes cast { from { box-shadow: 2px 4px 6px rgba(0, 0, 255, 0.25); } to { box-shadow: 2px 4px 6px rgba(0, 0, 255, 0.25); } }
        \\.swatch { width: 40px; height: 40px; box-shadow: 10px 0px 4px rgba(255, 0, 0, 0.25); animation: cast 1s linear -0.5s paused; animation-composition: accumulate; }
    });
    const shadow = (try swatchDecor(driver)).shadow.?;
    try testing.expectApproxEqAbs(@as(f32, 12), shadow.offset.x, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 4), shadow.offset.y, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 10), shadow.blur, 0.01);
    try testing.expectEqual(Color{ .r = 0x80, .g = 0, .b = 0x80, .a = 0x80 }, shadow.color);
}

/// Two views, each with a link of its own, so that a sheet's motion of one
/// link's decoration shows which views a frame paints.
const TwoLinks = struct {
    pub const Props = struct { renders: *u32 };

    pub fn render(_: *TwoLinks, ui: *Ui, props: Props) !void {
        props.renders.* += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        _ = ui.mount(Link, .{ .is_moving = true, .renders = props.renders }, .{ .id = .named("moving") });
        _ = ui.mount(Link, .{ .is_moving = false, .renders = props.renders }, .{ .id = .named("still") });
    }

    const Link = struct {
        pub const Props = struct { is_moving: bool, renders: *u32 };

        pub fn render(_: *Link, ui: *Ui, props: Link.Props) !void {
            props.renders.* += 1;
            const link = ui.open(.{ .classes = if (props.is_moving) &.{.named("moving")} else &.{.named("still")} });
            defer ui.close(link);
            ui.styleText(.{ .size = 16 });
            ui.write("abc", .{});
        }
    };
};

test "a motion of a decoration's color or of a text shadow paints the view it moves and no other, and runs no body" {
    const sheets = [_][:0]const u8{
        \\@keyframes lines { from { text-decoration-color: #ff0000 } to { text-decoration-color: #0000ff } }
        \\.moving { color: #ff0000; text-decoration: underline; animation: lines 1s linear }
        \\.still { color: #ff0000; text-decoration: underline }
        ,
        \\@keyframes cast { from { text-shadow: 1px 1px 0px #ff0000 } to { text-shadow: 3px 3px 0px #0000ff } }
        \\.moving { color: #ff0000; text-shadow: 1px 1px 0px #ff0000; animation: cast 1s linear }
        \\.still { color: #ff0000; text-shadow: 1px 1px 0px #ff0000 }
    };
    for (sheets) |sheet| {
        var renders: u32 = 0;
        var harness: Harness = .init(testing.allocator, testing.io, .{});
        defer harness.deinit();
        const driver = try harness.openWindow(TwoLinks, .{ .renders = &renders }, .{ .size = .{ .w = 200, .h = 100 }, .sheet = sheet });
        const before = renders;
        try harness.advance(.zero);
        try harness.advance(.fromMilliseconds(250));
        try testing.expectEqual(before, renders);
        try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
        try testing.expectEqual(0, driver.lastFrame().stats.layouts);
        try testing.expectEqual(1, driver.lastFrame().stats.segments_painted);
    }
}

/// The visibility of the swatch of `driver`'s window.
fn swatchVisibility(driver: *const Harness.Driver) !visibility.Visibility {
    const tape = &driver.window.core.views.items(.tape)[0];
    const found = try driver.find(.{ .id = .named("swatch") });
    const node: u32 = @intCast(std.mem.findScalar(Tape.Key, tape.nodes.items(.key), found.key).?);
    return visibility.visibilityOf(tape, node);
}

test "a transition of visibility shows visible through the whole of its time when either end is visible, and paints only when it flips (css-transitions-1 §animatable-css)" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 40px; height: 40px; background-color: #ff0000; visibility: hidden; transition: visibility 1s linear; }
        \\.swatch:open { visibility: visible; }
    });
    try testing.expectEqual(.hidden, try swatchVisibility(driver));
    try setOn(&harness, driver, &on, true);
    try testing.expectEqual(.hidden, try swatchVisibility(driver));
    try harness.advance(.fromMilliseconds(100));
    try testing.expectEqual(.visible, try swatchVisibility(driver));
    try testing.expectEqual(1, driver.lastFrame().stats.segments_painted);
    try harness.advance(.fromMilliseconds(1000));
    try testing.expectEqual(.visible, try swatchVisibility(driver));
    try testing.expect(!driver.window.hasFrameTimers());
    try setOn(&harness, driver, &on, false);
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(.visible, try swatchVisibility(driver));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(0, driver.lastFrame().stats.segments_painted);
    try harness.advance(.fromMilliseconds(400));
    try testing.expectEqual(.visible, try swatchVisibility(driver));
    try harness.advance(.fromMilliseconds(200));
    try testing.expectEqual(.hidden, try swatchVisibility(driver));
    try testing.expectEqual(1, driver.lastFrame().stats.segments_painted);
}

test "a visibility between hidden and collapse does not interpolate, and keyframes of it flip half way" {
    try testing.expect(!visibilityShown(.hidden).isInterpolable(visibilityShown(.collapse)));
    try testing.expect(visibilityShown(.hidden).isInterpolable(visibilityShown(.visible)));
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\@keyframes blink { from { visibility: hidden; } to { visibility: collapse; } }
        \\.swatch { width: 40px; height: 40px; animation: blink 1s linear -0.75s paused; }
    });
    try testing.expectEqual(.collapse, try swatchVisibility(driver));
}

test "an element on a motion path stands where its distance along the path puts its anchor, turned with the path, and a transition of the distance moves its plane (css-motion-1)" {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 40px; height: 20px; offset-path: path("M 0 100 L 200 100"); offset-distance: 0%; transition: offset-distance 1s linear; }
        \\.swatch:open { offset-distance: 100%; }
    });
    try expectNear(Mat4.translation(.{ .x = -20, .y = 90, .z = 0 }), swatchPlane(driver));
    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try testing.expectEqual(0, driver.lastFrame().stats.layouts);
    try expectNear(Mat4.translation(.{ .x = 80, .y = 90, .z = 0 }), swatchPlane(driver));
    try harness.advance(.fromMilliseconds(600));
    try expectNear(Mat4.translation(.{ .x = 180, .y = 90, .z = 0 }), swatchPlane(driver));

    var still = false;
    var harness_turn: Harness = .init(testing.allocator, testing.io, .{});
    defer harness_turn.deinit();
    const turned = try harness_turn.openWindow(Sheeted, .{ .on = &still, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet =
        \\.swatch { width: 40px; height: 20px; offset-path: path("M 100 100 L 200 0"); offset-distance: 0px; }
    });
    try expectNear(Mat4.translation(.{ .x = 80, .y = 90, .z = 0 }).times(.rotationZ(-std.math.pi / 4.0)), swatchPlane(turned));
}

/// The plane of the swatch of a window whose sheet is `sheet`, in its
/// first frame.
fn sheetedPlane(sheet: []const u8) !Mat4 {
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = sheet });
    return swatchPlane(driver);
}

test "an element is moved from the box of its containing block along a ray, a shape or the edge of that box (motion-1 §offset-path-property)" {
    const Case = struct { []const u8, geometry.Point };
    for ([_]Case{
        .{ "offset-path: ray(90deg farthest-side at 10px 50%); offset-distance: 50%", .{ .x = 165, .y = 120 } },
        .{ "offset-path: ray(180deg sides contain at 100px 40px); offset-distance: 100%", .{ .x = 100, .y = 220 } },
        .{ "offset-path: ray(0deg closest-side); offset-position: 60px 70px", .{ .x = 60, .y = 70 } },
        .{ "offset-path: ray(0deg closest-side); offset-position: auto", .{ .x = 0, .y = 0 } },
        .{ "offset-path: circle(50px at 100px 100px); offset-distance: 25%", .{ .x = 100, .y = 150 } },
        .{ "offset-path: circle(50px); offset-position: 60px 70px", .{ .x = 110, .y = 70 } },
        .{ "offset-path: border-box; offset-distance: 330px", .{ .x = 320, .y = 10 } },
        .{ "offset-path: border-box; offset-distance: 110%", .{ .x = 112, .y = 0 } },
        .{ "offset-path: border-box; offset-anchor: 0 0", .{ .x = 20, .y = 10 } },
        .{ "offset-path: content-box } :root { padding: 15px", .{ .x = 0, .y = 0 } },
        // What no positioned element holds goes around the window.
        .{ "position: absolute; left: 30px; top: 40px; offset-path: content-box; offset-distance: 10px } :root { padding: 15px", .{ .x = -20, .y = -40 } },
    }) |case| {
        const declared, const middle = case;
        errdefer std.debug.print("{s}\n", .{declared});
        var buffer: [300]u8 = undefined;
        const plane = try sheetedPlane(try std.mem.print(&buffer, ".swatch {{ width: 40px; height: 20px; offset-rotate: 0deg; {s} }}", .{declared}));
        try expectNear(Mat4.translation(.{ .x = middle.x - 20, .y = middle.y - 10, .z = 0 }), plane);
    }
}

test "a transition of offset-rotate turns the plane through the angles between, reverse moves as auto turned half way round, and a fixed angle and one that follows the path jump (css-motion-1 §offset-rotate)" {
    const path = ".swatch { width: 40px; height: 20px; offset-path: path(\"M 0 100 L 200 0\"); offset-distance: 50%; ";
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = path ++
        \\offset-rotate: 10deg; transition: offset-rotate 1s linear; }
        \\.swatch:open { offset-rotate: 90deg; }
    });
    on = true;
    driver.window.invalidate();
    try harness.advance(.zero);
    const before = renders;
    try harness.advance(.fromMilliseconds(500));
    try testing.expectEqual(before, renders);
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
    try expectNear(try sheetedPlane(path ++ "offset-rotate: 50deg; }"), swatchPlane(driver));
    try harness.advance(.fromMilliseconds(600));
    try expectNear(try sheetedPlane(path ++ "offset-rotate: 90deg; }"), swatchPlane(driver));

    var reversed = false;
    var harness_reverse: Harness = .init(testing.allocator, testing.io, .{});
    defer harness_reverse.deinit();
    const reversing = try harness_reverse.openWindow(Sheeted, .{ .on = &reversed, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = path ++
        \\offset-rotate: reverse; transition: offset-rotate 1s linear; }
        \\.swatch:open { offset-rotate: auto 90deg; }
    });
    reversed = true;
    reversing.window.invalidate();
    try harness_reverse.advance(.zero);
    try harness_reverse.advance(.fromMilliseconds(500));
    try expectNear(try sheetedPlane(path ++ "offset-rotate: auto 135deg; }"), swatchPlane(reversing));

    var jumped = false;
    var harness_jump: Harness = .init(testing.allocator, testing.io, .{});
    defer harness_jump.deinit();
    const jumping = try harness_jump.openWindow(Sheeted, .{ .on = &jumped, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = path ++
        \\offset-rotate: 0deg; transition: offset-rotate 1s linear; }
        \\.swatch:open { offset-rotate: auto; }
    });
    jumped = true;
    jumping.window.invalidate();
    try harness_jump.advance(.zero);
    try harness_jump.advance(.fromMilliseconds(500));
    try expectNear(try sheetedPlane(path ++ "offset-rotate: auto; }"), swatchPlane(jumping));
}

test "keyframes of offset-rotate turn the plane through the angles between them" {
    const path = ".swatch { width: 40px; height: 20px; offset-path: path(\"M 0 100 L 200 100\"); offset-distance: 50%; ";
    var on = false;
    var renders: u32 = 0;
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Sheeted, .{ .on = &on, .renders = &renders }, .{ .size = .{ .w = 320, .h = 240 }, .sheet = path ++
        \\animation: turn 1s linear; }
        \\@keyframes turn { from { offset-rotate: 0deg; } to { offset-rotate: 80deg; } }
    });
    try harness.advance(.zero);
    try harness.advance(.fromMilliseconds(250));
    try expectNear(try sheetedPlane(path ++ "offset-rotate: 20deg; }"), swatchPlane(driver));
}

/// A swatch styled by the window's sheet, open or closed as `on` says,
/// whose view asks to hear of its motions when `listens` says, and keeps
/// what it hears.
const Hearer = struct {
    pub const Props = struct { on: *const bool, log: *Log, listens: bool = true };

    pub const Log = struct {
        /// How many times the body ran in an event pass.
        passes: u32 = 0,
        told: [8]Told = undefined,
        /// How many events it heard.
        len: usize = 0,
    };

    pub const Told = struct {
        kind: Event.Kind,
        /// The property of a transition, or null for an animation.
        property: ?Property = null,
        /// The first bytes of an animation's name.
        name: [8]u8 = @splat(0),
        milliseconds: i64,
    };

    pub fn render(_: *Hearer, ui: *Ui, props: Props) !void {
        const log = props.log;
        if (ui.mode == .event) log.passes += 1;
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        const swatch = ui.open(.{ .id = .named("swatch"), .classes = &.{.named("swatch")}, .states = .init(.{ .open = props.on.* }) });
        ui.close(swatch);
        if (!props.listens) return;
        const event = ui.motionEvent(swatch) orelse return;
        var told: Told = .{ .kind = event.kind, .milliseconds = @intCast(@divFloor(event.elapsed.nanoseconds + std.time.ns_per_ms / 2, std.time.ns_per_ms)) };
        switch (event.motion) {
            .transition => |property| told.property = property,
            .animation => |name| @memcpy(told.name[0..@min(name.len, told.name.len)], name[0..@min(name.len, told.name.len)]),
        }
        // One more than it has room for is counted, and a test then fails
        // on the count.
        if (log.len < log.told.len) log.told[log.len] = told;
        log.len += 1;
    }
};

/// Moves the clock of `window` on by `milliseconds` and takes a frame, as
/// an app does.
fn turnHearer(window: *TestWindow, now: *Io.Timestamp, milliseconds: i64) !void {
    now.* = now.addDuration(.fromMilliseconds(milliseconds));
    try window.runTimers(now.*);
    try window.runFrameTimers();
    try window.frame();
}

fn expectTold(log: *const Hearer.Log, at: usize, kind: Event.Kind, property: ?Property, name: []const u8, milliseconds: i64) !void {
    try testing.expect(at < log.len and at < log.told.len);
    const told = log.told[at];
    try testing.expectEqual(kind, told.kind);
    try testing.expectEqual(property, told.property);
    try testing.expectEqualStrings(name, std.mem.sliceTo(&told.name, 0));
    try testing.expectEqual(milliseconds, told.milliseconds);
}

const hearer_transition =
    \\.swatch { width: 100px; height: 50px; background-color: #ff0000; transition: background-color 1s linear 0.25s; }
    \\.swatch:open { background-color: #0000ff; }
;

test "a view that asked hears the start and the end of its element's transition once each, with the property and the time, and one that did not ask is never run" {
    var on = false;
    var log: Hearer.Log = .{};
    var window: TestWindow = try .init(testing.allocator, testing.io, Hearer, .{ .on = &on, .log = &log }, .{ .sheet = hearer_transition });
    defer window.deinit();
    var now: Io.Timestamp = .zero;
    try turnHearer(&window, &now, 0);
    on = true;
    window.invalidate();
    try turnHearer(&window, &now, 0);
    try turnHearer(&window, &now, 125);
    try testing.expectEqual(0, log.len);
    try turnHearer(&window, &now, 125);
    try testing.expectEqual(1, log.len);
    try expectTold(&log, 0, .start, .background, "", 0);
    try turnHearer(&window, &now, 500);
    try testing.expectEqual(1, log.len);
    try turnHearer(&window, &now, 500);
    try testing.expectEqual(2, log.len);
    try expectTold(&log, 1, .end, .background, "", 1000);
    try turnHearer(&window, &now, 125);
    try turnHearer(&window, &now, 125);
    try testing.expectEqual(2, log.len);
    try testing.expectEqual(2, log.passes);
    try testing.expect(!window.hasFrameTimers());

    var deaf_on = false;
    var deaf_log: Hearer.Log = .{};
    var deaf: TestWindow = try .init(testing.allocator, testing.io, Hearer, .{ .on = &deaf_on, .log = &deaf_log, .listens = false }, .{ .sheet = hearer_transition });
    defer deaf.deinit();
    now = .zero;
    try turnHearer(&deaf, &now, 0);
    deaf_on = true;
    deaf.invalidate();
    for (0..12) |_| try turnHearer(&deaf, &now, 125);
    try testing.expectEqual(0, deaf_log.passes);
    try testing.expectEqual(null, deaf.core.scene.animations.hearing);
}

test "a transition that turns back on its way is cancelled, and the one that takes it back starts and ends" {
    var on = false;
    var log: Hearer.Log = .{};
    var window: TestWindow = try .init(testing.allocator, testing.io, Hearer, .{ .on = &on, .log = &log }, .{ .sheet = hearer_transition });
    defer window.deinit();
    var now: Io.Timestamp = .zero;
    try turnHearer(&window, &now, 0);
    on = true;
    window.invalidate();
    try turnHearer(&window, &now, 0);
    try turnHearer(&window, &now, 500);
    try expectTold(&log, 0, .start, .background, "", 0);
    on = false;
    window.invalidate();
    try turnHearer(&window, &now, 250);
    try testing.expectEqual(1, log.len);
    try turnHearer(&window, &now, 125);
    try testing.expectEqual(2, log.len);
    try expectTold(&log, 1, .cancel, .background, "", 500);
    try turnHearer(&window, &now, 125);
    try testing.expectEqual(3, log.len);
    try expectTold(&log, 2, .start, .background, "", 0);
    try turnHearer(&window, &now, 500);
    try testing.expectEqual(4, log.len);
    try expectTold(&log, 3, .end, .background, "", 500);
    try testing.expectEqual(4, log.passes);
}

test "a view hears an animation start, be cancelled when its element stops declaring it, and end, with its name" {
    var on = false;
    var log: Hearer.Log = .{};
    var window: TestWindow = try .init(testing.allocator, testing.io, Hearer, .{ .on = &on, .log = &log }, .{ .sheet =
        \\.swatch { width: 100px; height: 50px; background-color: #ff0000; }
        \\.swatch:open { animation: pulse 1s linear; }
        \\@keyframes pulse { to { opacity: 0; } }
    });
    defer window.deinit();
    var now: Io.Timestamp = .zero;
    try turnHearer(&window, &now, 0);
    on = true;
    window.invalidate();
    try turnHearer(&window, &now, 0);
    try turnHearer(&window, &now, 125);
    try testing.expectEqual(1, log.len);
    try expectTold(&log, 0, .start, null, "pulse", 0);
    on = false;
    window.invalidate();
    try turnHearer(&window, &now, 375);
    try testing.expectEqual(1, log.len);
    try turnHearer(&window, &now, 125);
    try testing.expectEqual(2, log.len);
    try expectTold(&log, 1, .cancel, null, "pulse", 500);
    on = true;
    window.invalidate();
    try turnHearer(&window, &now, 0);
    try turnHearer(&window, &now, 125);
    try expectTold(&log, 2, .start, null, "pulse", 0);
    try turnHearer(&window, &now, 1000);
    try testing.expectEqual(4, log.len);
    try expectTold(&log, 3, .end, null, "pulse", 1000);
    try testing.expectEqual(4, log.passes);
}

test "a view hears an animation start and end each time the pointer goes into its range and out of it at either side" {
    var on = true;
    var log: Hearer.Log = .{};
    var window: TestWindow = try .init(testing.allocator, testing.io, Hearer, .{ .on = &on, .log = &log }, .{ .sheet =
        \\.swatch { width: 100px; height: 50px; animation: pulse linear; animation-timeline: pointer(x); }
        \\@keyframes pulse { to { opacity: 0; } }
    });
    defer window.deinit();
    var now: Io.Timestamp = .zero;
    try turnHearer(&window, &now, 0);
    try turnHearer(&window, &now, 125);
    try testing.expectEqual(0, log.len);
    for ([_]f32{ 50, 60, 150, 40, -10, 20 }, [_]usize{ 1, 1, 2, 3, 4, 5 }, [_]Event.Kind{ .start, .start, .end, .start, .end, .start }) |x, len, kind| {
        try window.dispatch(.{ .pointer_move = .{ .x = x, .y = 10 } });
        // The first frame moves it, the second tells of it, and the render
        // that follows asks for one more.
        for (0..3) |_| try turnHearer(&window, &now, 125);
        try testing.expectEqual(len, log.len);
        try expectTold(&log, len - 1, kind, null, "pulse", 0);
        try testing.expect(!window.hasFrameTimers());
    }
}

test "a frame in the middle of a transition that a view listens to allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var on = false;
    var log: Hearer.Log = .{};
    var window: TestWindow = try .init(failing.allocator(), testing.io, Hearer, .{ .on = &on, .log = &log }, .{ .sheet = hearer_transition });
    defer window.deinit();
    var now: Io.Timestamp = .zero;
    try turnHearer(&window, &now, 0);
    for (0..3) |turn| {
        on = !on;
        window.invalidate();
        try turnHearer(&window, &now, 0);
        for (0..12) |frame_index| {
            const before = failing;
            try turnHearer(&window, &now, 125);
            if (turn == 2 and frame_index >= 3 and frame_index < 8) {
                try testing.expectEqual(before.allocations, failing.allocations);
                try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
            }
        }
    }
    try testing.expectEqual(6, log.len);
    try testing.expectEqual(6, log.passes);
}

/// Two views: a list of three links whose click leaves the last, with a box
/// that moves nothing where the second stood, and offers a component's look
/// for the first time, and a link whose body does not run again.
const Relisted = struct {
    pub const Props = struct {};

    const late_look: @import("css/cascade/Look.zig") = .{ .css = ".late { padding: 4px }" };

    pub fn render(_: *Relisted, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(page);
        _ = ui.mount(List, .{}, .{ .id = .named("list view") });
        _ = ui.mount(Kept, .{}, .{ .id = .named("kept view") });
    }

    const List = struct {
        is_turned: bool = false,

        pub const Props = struct {};

        pub fn render(list: *List, ui: *Ui, _: List.Props) !void {
            const box = ui.open(.{ .id = .named("links"), .width = .fill, .clickable = true });
            defer ui.close(box);
            if (ui.wasClicked(box)) list.is_turned = true;
            if (list.is_turned) {
                _ = late_look.offer(ui);
                link(ui, "last");
                ui.close(ui.open(.{ .id = .named("still"), .classes = &.{.named("still")} }));
            } else {
                link(ui, "first");
                link(ui, "middle");
                link(ui, "last");
            }
        }
    };

    const Kept = struct {
        pub const Props = struct {};

        pub fn render(_: *Kept, ui: *Ui, _: Kept.Props) !void {
            link(ui, "kept");
        }
    };

    fn link(ui: *Ui, comptime name: []const u8) void {
        ui.close(ui.open(.{ .id = .named(name), .classes = &.{ .named("link"), .named(name) } }));
    }
};

/// The background that the columns of the element named `name` hold.
fn backgroundOf(driver: *const Harness.Driver, comptime name: []const u8) !Color {
    const found = try driver.find(.{ .id = .named(name) });
    for (driver.window.core.views.items(.tape)) |*tape| {
        const node = std.mem.findScalar(Tape.Key, tape.nodes.items(.key), found.key) orelse continue;
        return tape.nodes.items(.paint)[node].background;
    }
    return error.TestUnexpectedResult;
}

test "a sheet read again in the frame of a body leaves that body's elements what they declare" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Relisted, .{}, .{ .size = .{ .w = 200, .h = 100 }, .sheet =
        \\.link { width: 40px; height: 10px; transition: background-color 1s linear }
        \\.first { background-color: #ff0000 }
        \\.middle { background-color: #00ff00 }
        \\.last, .kept { background-color: #0000ff }
        \\.still { width: 40px; height: 10px; background-color: #ffff00 }
    });
    try driver.click(.{ .id = .named("links") });
    for ([_]Io.Duration{ .zero, .fromMilliseconds(100), .fromSeconds(2) }) |time| {
        try harness.advance(time);
        try testing.expectEqual(1, driver.window.core.component_looks.list.items.len);
        try testing.expectEqual(Color.rgb(0x0000ff), try backgroundOf(driver, "last"));
        try testing.expectEqual(Color.rgb(0xffff00), try backgroundOf(driver, "still"));
        try testing.expectEqual(Color.rgb(0x0000ff), try backgroundOf(driver, "kept"));
        try testing.expect(!isRunning(&driver.window.core.scene.animations));
    }
}

test {
    _ = @import("animation/length_lists.zig");
    _ = timelines;
}
