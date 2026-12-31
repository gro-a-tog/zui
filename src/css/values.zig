//! The values of css-values-4: numbers, percentages and dimensions in every
//! unit, the math functions, and the substitution of `var()` and `if()`. A
//! value that needs no context becomes a number in its canonical unit as it
//! is parsed, and the rest resolve at restyle or in layout from `Context`.
//! Parsing uses a pool of fixed size, so nothing here allocates.

const std = @import("std");
const Brackets = @import("Brackets.zig");
const tokenizer = @import("tokenizer.zig");
const Truth = @import("query/evaluate.zig").Truth;
const Customs = @import("cascade/Customs.zig");
const css_anchor = @import("anchor.zig");
const Token = tokenizer.Token;

const inf = std.math.inf(f64);
const nan = std.math.nan(f64);

/// The base types of a numeric value's type, from CSS Typed OM Level 1,
/// §numeric-typing, in its order.
pub const BaseType = enum(u3) { length, angle, time, frequency, resolution, flex, percent };

/// The unit of a numeric value: none for a `<number>`, `%` for a
/// `<percentage>`, or a dimension's unit, as CSS Typed OM names them.
pub const Unit = enum(u8) {
    number,
    percent,
    /// The size that `size` names inside a `calc-size()` (css-sizing-4 §7),
    /// which no token writes.
    size,
    // §absolute-lengths
    px,
    cm,
    mm,
    q,
    in,
    pt,
    pc,
    // §font-relative-lengths
    em,
    rem,
    ex,
    rex,
    cap,
    rcap,
    ch,
    rch,
    ic,
    ric,
    lh,
    rlh,
    // §viewport-relative-units: the default, small, large and dynamic sizes
    vw,
    vh,
    vi,
    vb,
    vmin,
    vmax,
    svw,
    svh,
    svi,
    svb,
    svmin,
    svmax,
    lvw,
    lvh,
    lvi,
    lvb,
    lvmin,
    lvmax,
    dvw,
    dvh,
    dvi,
    dvb,
    dvmin,
    dvmax,
    // css-contain-3 §container-lengths
    cqw,
    cqh,
    cqi,
    cqb,
    cqmin,
    cqmax,
    // §angles
    deg,
    grad,
    rad,
    turn,
    // §time
    s,
    ms,
    // §frequency
    hz,
    khz,
    // §resolution
    dpi,
    dpcm,
    dppx,
    x,
    // css-grid-1 §fr-unit
    fr,

    /// The unit a dimension token names, compared as CSS compares units,
    /// ASCII case-insensitive with escapes decoded, or null when CSS defines
    /// no such unit.
    pub fn parse(raw: []const u8) ?Unit {
        var buffer: [5]u8 = undefined;
        var len: usize = 0;
        var it: tokenizer.CodePoints = .{ .raw = raw };
        while (it.next()) |c| {
            if (len == buffer.len or c > 0x7f) return null;
            buffer[len] = std.ascii.toLower(@intCast(c));
            len += 1;
        }
        return dimension_units.get(buffer[0..len]);
    }

    /// The base type of its values, or null for a number.
    pub fn baseType(unit: Unit) ?BaseType {
        return switch (unit) {
            .number => null,
            .percent => .percent,
            .size, .px, .cm, .mm, .q, .in, .pt, .pc => .length,
            .em, .rem, .ex, .rex, .cap, .rcap, .ch, .rch, .ic, .ric, .lh, .rlh => .length,
            .vw, .vh, .vi, .vb, .vmin, .vmax, .svw, .svh, .svi, .svb, .svmin, .svmax => .length,
            .lvw, .lvh, .lvi, .lvb, .lvmin, .lvmax, .dvw, .dvh, .dvi, .dvb, .dvmin, .dvmax => .length,
            .cqw, .cqh, .cqi, .cqb, .cqmin, .cqmax => .length,
            .deg, .grad, .rad, .turn => .angle,
            .s, .ms => .time,
            .hz, .khz => .frequency,
            .dpi, .dpcm, .dppx, .x => .resolution,
            .fr => .flex,
        };
    }

    /// How many of its base type's canonical unit one of it is, for the
    /// units whose ratio is fixed (§compat), or null for the units that
    /// need context.
    pub fn factor(unit: Unit) ?f64 {
        return switch (unit) {
            .number, .percent, .px, .deg, .s, .hz, .dppx, .x, .fr => 1,
            .cm => 96.0 / 2.54,
            .mm => 96.0 / 25.4,
            .q => 96.0 / 101.6,
            .in => 96,
            .pt => 96.0 / 72.0,
            .pc => 16,
            .grad => 0.9,
            .rad => 180.0 / std.math.pi,
            .turn => 360,
            .ms => 0.001,
            .khz => 1000,
            .dpi => 1.0 / 96.0,
            .dpcm => 2.54 / 96.0,
            else => null,
        };
    }

    /// When a value in it becomes a number in its canonical unit.
    pub fn stage(unit: Unit) Stage {
        if (unit.factor() != null) return if (unit == .percent) .layout else .parse;
        return switch (unit) {
            .size, .cqw, .cqh, .cqi, .cqb, .cqmin, .cqmax => .layout,
            else => .restyle,
        };
    }

    /// The canonical unit of a base type (§compat), in which a value that
    /// needs no context is kept.
    pub fn canonical(base: ?BaseType) Unit {
        return switch (base orelse return .number) {
            .length => .px,
            .angle => .deg,
            .time => .s,
            .frequency => .hz,
            .resolution => .dppx,
            .flex => .fr,
            .percent => .percent,
        };
    }
};

/// When a value's unit resolves. `Context` holds what each stage knows.
pub const Stage = enum(u2) {
    /// In the parse: a number, or a unit whose ratio to its canonical unit
    /// is fixed.
    parse,
    /// At restyle, from the fonts and the size of the window.
    restyle,
    /// In layout, from the query container and the size a percentage is of.
    layout,
};

/// The units a dimension token can name: all but `number`, `percent` and
/// `size`.
const dimension_units = map: {
    const names = @typeInfo(Unit).@"enum".field_names;
    var entries: [names.len - 3]struct { []const u8, Unit } = undefined;
    for (names[3..], &entries) |name, *entry| entry.* = .{ name, @field(Unit, name) };
    break :map std.StaticStringMap(Unit).initComptime(entries);
};

/// A number, a percentage, or a dimension: a value and its unit, as CSS
/// Typed OM's `CSSUnitValue` is.
pub const Numeric = struct {
    value: f64,
    unit: Unit,

    pub fn init(value: f64, unit: Unit) Numeric {
        return .{ .value = value, .unit = unit };
    }

    /// The value of a number, percentage or dimension token, or null for a
    /// dimension whose unit CSS does not define, or another token.
    pub fn fromToken(token: Token, source: []const u8) ?Numeric {
        const text = token.loc.slice(source);
        return switch (token.tag) {
            .number => .init(tokenizer.numberValue(text), .number),
            .percentage => .init(tokenizer.numberValue(text), .percent),
            .dimension => .init(tokenizer.numberValue(text), Unit.parse(tokenizer.unit(text)) orelse return null),
            else => null,
        };
    }

    /// The same quantity in its base type's canonical unit when the ratio
    /// is fixed, or in the unit it has otherwise.
    pub fn canonical(numeric: Numeric) Numeric {
        const ratio = numeric.unit.factor() orelse return numeric;
        return .held(numeric.value * ratio, Unit.canonical(numeric.unit.baseType()));
    }

    /// `value` in `unit`, where a length past `longest` is as long as that
    /// (§numeric-ranges) and NaN stays NaN for the functions around it.
    fn held(value: f64, unit: Unit) Numeric {
        if (unit != .px) return .init(value, unit);
        if (@abs(value) > longest) {
            @branchHint(.unlikely);
            return .init(std.math.copysign(@as(f64, longest), value), unit);
        }
        return .init(value, unit);
    }

    /// The same quantity in its canonical unit, with what `context` knows,
    /// or null when it needs more. A percentage stays one: what it is of
    /// depends on where it is used, which `Value.resolve` knows.
    pub fn resolve(numeric: Numeric, context: Context) ?Numeric {
        if (numeric.unit.factor() != null) return numeric.canonical();
        const px = context.pixels(numeric.unit) orelse return null;
        return .held(numeric.value * px, .px);
    }

    /// The longest length a sheet writes, in pixels, which is that of browsers.
    /// A rectangle as far out as it still keeps its other edge within a few
    /// pixels in `f32`.
    pub const longest = 1 << 25;
};

/// What a value that needs context needs, each field null until the stage
/// that knows it. The fields of the window and the container are in logical
/// pixels.
pub const Context = struct {
    /// The metrics of the element's font. In a property that sets the font,
    /// such as `font-size`, they are those of the parent (§font-relative-
    /// lengths), which the caller passes here.
    font: ?Font = null,
    /// The metrics of the root element's font, for `rem` and its kin.
    root: ?Font = null,
    viewport: ?Viewport = null,
    /// The content box of the nearest query container, for `cqw` and its
    /// kin, or null when there is none: css-contain-3 then takes the small
    /// viewport size.
    container: ?Size = null,
    /// What a percentage is of, in the canonical unit of the type it
    /// resolves to, such as the width of the containing block in pixels.
    percent_basis: ?f64 = null,
    /// What the basis of a `calc-size()` lays out at, for `size`.
    size: ?f64 = null,
    /// The size of a device pixel in logical pixels, which
    /// `round(line-width, ...)` snaps to.
    device_pixel: ?f64 = null,

    /// How many pixels one of a length unit that needs context is.
    fn pixels(context: Context, unit: Unit) ?f64 {
        return switch (unit) {
            .size => context.size,
            .em, .ex, .cap, .ch, .ic, .lh => (context.font orelse return null).unit(unit),
            .rem => (context.root orelse return null).unit(.em),
            .rex => (context.root orelse return null).unit(.ex),
            .rcap => (context.root orelse return null).unit(.cap),
            .rch => (context.root orelse return null).unit(.ch),
            .ric => (context.root orelse return null).unit(.ic),
            .rlh => (context.root orelse return null).unit(.lh),
            .cqw, .cqh, .cqi, .cqb, .cqmin, .cqmax => {
                const size = context.container orelse (context.viewport orelse return null).small;
                return size.percentOf(switch (unit) {
                    .cqw, .cqi => .vw,
                    .cqh, .cqb => .vh,
                    .cqmin => .vmin,
                    else => .vmax,
                });
            },
            .vw, .vh, .vi, .vb, .vmin, .vmax => (context.viewport orelse return null).large.percentOf(unit),
            .lvw, .lvh, .lvi, .lvb, .lvmin, .lvmax => (context.viewport orelse return null).large.percentOf(shortUnit(unit, .lvw)),
            .svw, .svh, .svi, .svb, .svmin, .svmax => (context.viewport orelse return null).small.percentOf(shortUnit(unit, .svw)),
            .dvw, .dvh, .dvi, .dvb, .dvmin, .dvmax => (context.viewport orelse return null).dynamic.percentOf(shortUnit(unit, .dvw)),
            else => null,
        };
    }

    /// The `v*` unit that a `sv*`, `lv*` or `dv*` unit measures as.
    fn shortUnit(unit: Unit, first: Unit) Unit {
        return @fromBackingInt(@backingInt(Unit.vw) + (@backingInt(unit) - @backingInt(first)));
    }
};

/// The metrics of a font that the font-relative lengths take, in logical
/// pixels (§font-relative-lengths). A metric not known yet is null, as
/// when a class compiled alone knows its font size but not its font.
pub const Font = struct {
    /// The computed `font-size`, which is `em`.
    size: f64,
    /// The x-height, which is `ex`.
    x_height: ?f64 = null,
    /// The height of a capital letter, which is `cap`.
    cap_height: ?f64 = null,
    /// The advance of "0", which is `ch`.
    zero_advance: ?f64 = null,
    /// The advance of "水", which is `ic`.
    water_advance: ?f64 = null,
    /// The computed `line-height` as a length, which is `lh`.
    line_height: ?f64 = null,

    /// The metrics a font that gives only its size, ascent and line height
    /// has, with the fallbacks §font-relative-lengths gives for the rest:
    /// an x-height of half an em, the ascent for the height of a capital, a
    /// "0" half an em wide, and a "水" an em wide.
    pub fn fallback(size: f64, ascent: f64, line_height: f64) Font {
        return .{ .size = size, .x_height = size / 2, .cap_height = ascent, .zero_advance = size / 2, .water_advance = size, .line_height = line_height };
    }

    fn unit(font: Font, of: Unit) ?f64 {
        return switch (of) {
            .ex => font.x_height,
            .cap => font.cap_height,
            .ch => font.zero_advance,
            .ic => font.water_advance,
            .lh => font.line_height,
            else => font.size,
        };
    }
};

/// What the font of a window's text measures for each logical pixel of its
/// size, read from the text stack once, as `text.Metrics` gives a face's
/// metrics at one size: its x-height, which is `ex`, the height of its
/// capitals, which is `cap`, the advance of its "0", which is `ch`, and its
/// ascent, descent and gap, which make the line height of
/// `line-height: normal`, which is `lh` there.
pub const Proportions = struct {
    x_height: f64,
    cap_height: f64,
    zero_advance: f64,
    /// The advance of "水", which is `ic`, or null when no sheet asked.
    water_advance: ?f64 = null,
    ascent: f64,
    descent: f64,
    line_gap: f64,

    /// The line height of `line-height: normal` at `size`, whose parts land
    /// on whole pixels, as the text stack's lines do.
    pub fn normalLineHeight(p: Proportions, size: f64) f64 {
        return @round(p.ascent * size) + @round(p.descent * size) + @round(p.line_gap * size);
    }
};

/// The three sizes of the viewport that §viewport-variants defines. zui's
/// window has no interface that shows and hides, so the three are the same
/// size there, but a platform may tell them apart.
pub const Viewport = struct {
    small: Size,
    large: Size,
    dynamic: Size,

    /// A viewport whose three sizes are one.
    pub fn init(size: Size) Viewport {
        return .{ .small = size, .large = size, .dynamic = size };
    }
};

pub const Size = struct {
    width: f64,
    height: f64,

    /// One of `vw`, `vh`, `vi`, `vb`, `vmin` and `vmax` of this size. zui
    /// lays out horizontally, so the inline axis is the width.
    fn percentOf(size: Size, unit: Unit) f64 {
        return switch (unit) {
            .vw, .vi => size.width,
            .vh, .vb => size.height,
            .vmin => @min(size.width, size.height),
            else => @max(size.width, size.height),
        } / 100;
    }
};

/// The type of a numeric value, from CSS Typed OM Level 1, §numeric-typing:
/// the power of each base type, such as 2 for length in `1px * 1em`, and the
/// percent hint, the base type a percentage in it resolves to.
pub const Type = struct {
    powers: [7]i16 = @splat(0),
    hint: ?BaseType = null,

    /// The type of a value in `unit`: "create a type".
    pub fn of(unit: Unit) Type {
        var result: Type = .{};
        if (unit.baseType()) |base| result.powers[@backingInt(base)] = 1;
        return result;
    }

    /// "Add two types": the type of a sum, or null when the types do not
    /// add, as a length and a time do not.
    pub fn add(first: Type, second: Type) ?Type {
        var a = first;
        var b = second;
        if (a.hint != null and b.hint != null and a.hint != b.hint) return null;
        if (a.hint) |hint| {
            if (b.hint == null) b = b.withHint(hint);
        } else if (b.hint) |hint| a = a.withHint(hint);
        if (std.mem.eql(i16, &a.powers, &b.powers)) return .{ .powers = a.powers, .hint = a.hint };
        const percent = @backingInt(BaseType.percent);
        const has_percent = a.powers[percent] != 0 or b.powers[percent] != 0;
        if (!has_percent or !(a.hasOtherThanPercent() or b.hasOtherThanPercent())) return null;
        for (0..percent) |i| {
            const hint: BaseType = @fromBackingInt(@intCast(i));
            const hinted_a = a.withHint(hint);
            const hinted_b = b.withHint(hint);
            if (std.mem.eql(i16, &hinted_a.powers, &hinted_b.powers)) return .{ .powers = hinted_a.powers, .hint = hint };
        }
        return null;
    }

    /// "Multiply two types", or null when their percent hints differ.
    pub fn multiply(first: Type, second: Type) ?Type {
        var a = first;
        var b = second;
        if (a.hint != null and b.hint != null and a.hint != b.hint) return null;
        if (a.hint) |hint| {
            if (b.hint == null) b = b.withHint(hint);
        } else if (b.hint) |hint| a = a.withHint(hint);
        var result: Type = .{ .hint = a.hint };
        for (&result.powers, a.powers, b.powers) |*power, pa, pb| power.* = pa + pb;
        return result;
    }

    /// "Invert a type": the type of one over the value.
    pub fn invert(t: Type) Type {
        var result: Type = .{ .hint = t.hint };
        for (&result.powers, t.powers) |*power, p| power.* = -p;
        return result;
    }

    /// "Make a type consistent" with another, from §calc-type-checking: it
    /// takes the other's percent hint, or null when both have one and the
    /// two differ.
    pub fn consistentWith(base: Type, input: Type) ?Type {
        if (base.hint != null and input.hint != null and base.hint != input.hint) return null;
        var result = base;
        if (result.hint == null) result.hint = input.hint;
        return result;
    }

    /// "Apply the percent hint" to a type that has none.
    fn withHint(t: Type, hint: BaseType) Type {
        var result = t;
        result.hint = hint;
        if (hint != .percent) {
            const percent = @backingInt(BaseType.percent);
            result.powers[@backingInt(hint)] += result.powers[percent];
            result.powers[percent] = 0;
        }
        return result;
    }

    fn hasOtherThanPercent(t: Type) bool {
        for (t.powers[0..@backingInt(BaseType.percent)]) |power| {
            if (power != 0) return true;
        }
        return false;
    }

    /// The base type whose power is 1 when every other is 0, or null for a
    /// number, or when the type is not one base type.
    fn single(t: Type) ?BaseType {
        var found: ?BaseType = null;
        for (t.powers, 0..) |power, i| {
            if (power == 0) continue;
            if (power != 1 or found != null) return null;
            found = @fromBackingInt(@intCast(i));
        }
        return found;
    }

    fn isNumber(t: Type) bool {
        return std.mem.allEqual(i16, &t.powers, 0);
    }

    /// Which production of `accepts` the type matches, by CSS Typed OM's
    /// "match", or null when it matches none and the math function of this
    /// type is invalid there.
    pub fn match(t: Type, accepts: Accepts) ?Unit {
        const base = t.single();
        if (accepts.numbers and t.isNumber()) {
            const allowed = switch (accepts.percentages) {
                .none => t.hint == null,
                .raw => t.hint == null or t.hint == .percent,
                .dimension => t.hint == null or t.hint == accepts.dimension,
            };
            if (allowed) return .number;
        }
        if (accepts.dimension) |dimension| {
            if (base == dimension) {
                const allowed = switch (accepts.percentages) {
                    .dimension => t.hint == null or t.hint == dimension,
                    else => t.hint == null,
                };
                if (allowed) return Unit.canonical(dimension);
            }
        }
        if (accepts.percentages != .none and base == .percent and (t.hint == null or t.hint == .percent)) return .percent;
        return null;
    }
};

/// What a value takes where it is used: which of numbers, a dimension and
/// percentages, and in what range, as a property's grammar writes it, such
/// as `<length-percentage [0,∞]>`.
pub const Accepts = struct {
    numbers: bool = false,
    /// A number must be an integer, to which a math function rounds.
    integer: bool = false,
    dimension: ?BaseType = null,
    percentages: Percentages = .none,
    /// The range, inclusive. A literal outside it is invalid, and a math
    /// function clamps to it (§calc-range).
    min: f64 = -inf,
    max: f64 = inf,

    pub const Percentages = enum(u2) {
        none,
        /// A percentage is itself, as in `opacity` and the channels of a
        /// color, and mixes with no number or dimension in a math function.
        raw,
        /// A percentage resolves to `dimension`: `<length-percentage>`.
        dimension,
    };

    pub const number: Accepts = .{ .numbers = true };
    pub const length: Accepts = .{ .dimension = .length };
    pub const length_percentage: Accepts = .{ .dimension = .length, .percentages = .dimension };
    pub const angle: Accepts = .{ .dimension = .angle };
    pub const time: Accepts = .{ .dimension = .time };
    pub const resolution: Accepts = .{ .dimension = .resolution, .min = 0 };
    pub const flex: Accepts = .{ .dimension = .flex };
    /// `<number> | <percentage>`, as `opacity` and an alpha take it.
    pub const number_percentage: Accepts = .{ .numbers = true, .percentages = .raw };
    /// `<number> | <angle>`, which css-color-4 calls `<hue>`.
    pub const hue: Accepts = .{ .numbers = true, .dimension = .angle };

    /// The same, with no value below zero.
    pub fn nonNegative(accepts: Accepts) Accepts {
        var result = accepts;
        result.min = 0;
        return result;
    }

    /// Whether a value in `unit` is one this takes, before range checks.
    fn takes(accepts: Accepts, unit: Unit) bool {
        return switch (unit) {
            .number => accepts.numbers,
            .percent => accepts.percentages != .none,
            else => accepts.dimension == unit.baseType(),
        };
    }
};

/// A numeric value as a property's value holds it: a number, a percentage
/// or a dimension, known or kept in its unit, or a calculation in a side
/// table.
pub const Value = union(enum) {
    numeric: Numeric,
    calc: Calc,

    /// The value in its canonical unit, with what `context` knows, or null
    /// when it needs more. A calculation is simplified with the context,
    /// clamped to its range, and rounded when it takes integers, as its
    /// computed or used value is (§calc-computed-value). A percentage that
    /// resolves to a dimension becomes one when the context has its basis,
    /// and one that is raw stays a percentage.
    pub fn resolve(value: Value, nodes: []const Node, context: Context, accepts: Accepts) ?Numeric {
        switch (value) {
            .numeric => |numeric| {
                if (numeric.unit == .percent) {
                    if (accepts.percentages != .dimension) return numeric;
                    const basis = context.percent_basis orelse return null;
                    return .init(numeric.value / 100 * basis, Unit.canonical(accepts.dimension));
                }
                return numeric.resolve(context);
            },
            .calc => |calc| {
                var pool: Pool = .{};
                const root = pool.load(nodes[calc.start..][0..calc.len]) orelse return null;
                const info: Info = .{ .context = context, .percentages = calc.accepts.percentages, .percent_to = calc.accepts.dimension };
                const simple = simplify(&pool, root, &info) orelse return null;
                const node = pool.at(simple);
                if (node.tag != .value) return null;
                const known = node.value.unit.stage() == .parse or (node.value.unit == .percent and calc.accepts.percentages != .dimension);
                if (!known) return null;
                return finish(node.value, calc.accepts);
            },
        }
    }

    /// The length, in pixels, and the fraction of its basis that a
    /// calculation of lengths and percentages computes to, as
    /// §calc-computed-value keeps such a sum, with what `context` knows of
    /// the lengths. Null for any other value, for a calculation whose
    /// `min()`, `max()` or other function only its basis resolves, and for
    /// one that needs more than `context` knows. Read the value with a
    /// range that has no bounds, since the sum may fall below one for some
    /// basis and not for another.
    pub fn lengthPercentage(value: Value, nodes: []const Node, context: Context) ?LengthPercentage {
        const calc = switch (value) {
            .calc => |calc| calc,
            .numeric => return null,
        };
        if (calc.accepts.percentages != .dimension) return null;
        for (calc.nodes(nodes)) |node| switch (node.tag) {
            // Type checking lets a percentage be added, negated and scaled
            // by a number, and nothing more, so these keep it linear.
            .value, .sum, .product, .negate, .invert => {},
            else => return null,
        };
        var probe = context;
        probe.percent_basis = 0;
        const at_none = value.resolve(nodes, probe, calc.accepts) orelse return null;
        probe.percent_basis = 100;
        const at_whole = value.resolve(nodes, probe, calc.accepts) orelse return null;
        return .{ .length = at_none.value, .fraction = (at_whole.value - at_none.value) / 100 };
    }
};

/// Keeps in `table` what `value`, a calculation of lengths and percentages
/// under `nodes`, is before layout: its tree with the lengths that
/// `context` knows in pixels. Null for any other value, and for one that
/// needs more than `context` knows before layout does.
pub fn beforeLayout(value: Value, nodes: []const Node, context: Context, table: *Table) ?Calc {
    const calc = switch (value) {
        .calc => |calc| calc,
        .numeric => return null,
    };
    if (calc.accepts.percentages != .dimension) return null;
    var pool: Pool = .{};
    const root = pool.load(calc.nodes(nodes)) orelse return null;
    const info: Info = .{ .context = context, .percentages = .dimension, .percent_to = calc.accepts.dimension };
    const simple = simplify(&pool, root, &info) orelse return null;
    const kept = store(&pool, simple, calc.accepts, table);
    if (table.len > table.nodes.len) return null;
    for (kept.nodes(table.nodes)) |node| {
        if (node.tag != .value or node.value.unit == .percent or node.value.unit == .size) continue;
        if (node.value.unit.stage() != .parse) return null;
    }
    return kept;
}

/// The tree of the sum of `terms`, as `beforeLayout` keeps one.
pub fn sumOf(terms: *const [3]Numeric) [4]Node {
    var nodes: [4]Node = undefined;
    nodes[0] = .{ .tag = .sum, .first = @fromBackingInt(1) };
    for (terms, nodes[1..], 2..) |term, *node, next| node.* = .{ .tag = .value, .value = term, .next = if (next == nodes.len) .none else @fromBackingInt(@intCast(next)) };
    return nodes;
}

/// A tree as `beforeLayout` keeps one, and how many times it counts.
pub const Weighted = struct { nodes: []const Node, weight: f64 };

/// The tree in `buffer` of the sum of `base` and `parts`, each times its
/// weight, or null where that takes more nodes than a tree has.
pub fn weightedSum(base: LengthPercentage, parts: []const Weighted, buffer: *[max_nodes]Node) ?[]const Node {
    buffer[0..3].* = .{
        .{ .tag = .sum, .first = @fromBackingInt(1) },
        .{ .tag = .value, .value = .init(base.length, .px), .next = @fromBackingInt(2) },
        .{ .tag = .value, .value = .init(base.fraction * 100, .percent) },
    };
    var len: usize = 3;
    var last: usize = 2;
    for (parts) |part| {
        if (part.weight == 0) continue;
        if (len + 2 + part.nodes.len > buffer.len) return null;
        buffer[last].next = @fromBackingInt(@intCast(len));
        buffer[len] = .{ .tag = .product, .first = @fromBackingInt(@intCast(len + 1)) };
        buffer[len + 1] = .{ .tag = .value, .value = .init(part.weight, .number), .next = @fromBackingInt(@intCast(len + 2)) };
        last = len;
        len += 2;
        moveTree(part.nodes, buffer, len);
        len += part.nodes.len;
    }
    return buffer[0..len];
}

/// The tree in `buffer` of what `nodes`, a tree as `beforeLayout` keeps one,
/// comes to, or of zero where that is less, or null where that takes more nodes
/// than a tree has.
pub fn notNegative(nodes: []const Node, buffer: *[max_nodes]Node) ?[]const Node {
    if (nodes.len + 2 > buffer.len) return null;
    buffer[0] = .{ .tag = .max, .first = @fromBackingInt(1) };
    buffer[1] = .{ .tag = .value, .value = .init(0, .px), .next = @fromBackingInt(2) };
    moveTree(nodes, buffer, 2);
    return buffer[0 .. nodes.len + 2];
}

/// Copies the tree of `nodes` into `buffer` from `start` on.
fn moveTree(nodes: []const Node, buffer: *[max_nodes]Node, start: usize) void {
    const by: u8 = @intCast(start);
    for (nodes, buffer[start..][0..nodes.len]) |node, *to| {
        to.* = node;
        for ([_]*Index{ &to.first, &to.next }) |link| {
            if (link.* != .none) link.* = @fromBackingInt(@backingInt(link.*) + by);
        }
    }
}

/// The tree of `nodes`, as `beforeLayout` keeps one, with the length that
/// `lengths` hold for it in the place of each function that takes one from an
/// anchor, and its fallback where they hold none. Null where a function that
/// counts has neither. `buffer` has room for `nodes`.
pub fn withAnchors(nodes: []const Node, lengths: []const ?f32, buffer: []Node) ?[]const Node {
    const tree = buffer[0..nodes.len];
    @memcpy(tree, nodes);
    for (tree) |*node| {
        if (node.tag != .anchor) continue;
        const next = node.next;
        const index: usize = @intFromFloat(node.value.value);
        if (lengths[index]) |length| {
            node.* = .{ .tag = .value, .value = .init(length, .px), .next = next };
        } else if (node.first != .none) {
            node.* = .{ .tag = .sum, .first = node.first, .next = next };
        }
    }
    return if (isWhole(tree, 0)) tree else null;
}

/// Whether the node at `at` and those under it name no anchor.
fn isWhole(nodes: []const Node, at: u8) bool {
    if (nodes[at].tag == .anchor) return false;
    var child = nodes[at].first;
    while (child != .none) : (child = nodes[@backingInt(child)].next) {
        if (!isWhole(nodes, @backingInt(child))) return false;
    }
    return true;
}

/// What the tree of `nodes`, as `beforeLayout` keeps one, comes to in
/// pixels where its percentages are of `basis` and `size` is `size`. NaN is
/// zero, and an infinity is the largest length (§calc-ieee).
pub fn inLayout(nodes: []const Node, basis: f64, size: f64) f64 {
    const known = evaluate(nodes, 0, basis, size) orelse resolved: {
        const accepts: Accepts = .length_percentage;
        const value: Value = .{ .calc = .{ .start = 0, .len = @intCast(nodes.len), .accepts = accepts } };
        const found = value.resolve(nodes, .{ .percent_basis = basis, .size = size }, accepts) orelse break :resolved 0;
        break :resolved found.value;
    };
    return if (std.math.isNan(known)) 0 else std.math.clamp(known, -1e9, 1e9);
}

/// What the node at `at` comes to, where it and those under it are the sums
/// and comparisons that most sizes are made of, or null for another.
fn evaluate(nodes: []const Node, at: u8, basis: f64, size: f64) ?f64 {
    const node = &nodes[at];
    var total: f64 = switch (node.tag) {
        .value => return switch (node.value.unit) {
            .percent => node.value.value / 100 * basis,
            .size => node.value.value * size,
            else => node.value.value,
        },
        .sum => 0,
        .product => 1,
        .negate => return -(evaluate(nodes, @backingInt(node.first), basis, size) orelse return null),
        .invert => return 1 / (evaluate(nodes, @backingInt(node.first), basis, size) orelse return null),
        .min, .max, .clamp => evaluate(nodes, @backingInt(node.first), basis, size) orelse return null,
        else => return null,
    };
    if (node.tag == .clamp) {
        const middle = nodes[@backingInt(node.first)].next;
        const value = evaluate(nodes, @backingInt(middle), basis, size) orelse return null;
        const most = evaluate(nodes, @backingInt(nodes[@backingInt(middle)].next), basis, size) orelse return null;
        return maximum(total, minimum(value, most));
    }
    var child = if (node.tag == .min or node.tag == .max) nodes[@backingInt(node.first)].next else node.first;
    while (child != .none) : (child = nodes[@backingInt(child)].next) {
        const value = evaluate(nodes, @backingInt(child), basis, size) orelse return null;
        total = switch (node.tag) {
            .sum => total + value,
            .product => total * value,
            .min => minimum(total, value),
            .max => maximum(total, value),
            else => unreachable,
        };
    }
    return total;
}

/// A length and a fraction of a basis together, which a length-percentage
/// computes to when it mixes the two (§mixed-percentages).
pub const LengthPercentage = struct {
    /// In the canonical unit of a length, pixels.
    length: f64,
    /// Of the basis, from 0 to 1 for 0% to 100%.
    fraction: f64,
};

/// A math function that did not simplify to one value: its tree, kept in a
/// `Table` from `start`, with what it takes.
pub const Calc = struct {
    start: u32,
    len: u16,
    accepts: Accepts,

    /// The nodes of its tree, the root first.
    pub fn nodes(calc: Calc, table: []const Node) []const Node {
        return table[calc.start..][0..calc.len];
    }
};

/// The side table of calculations. It writes nodes while it has room and
/// counts them always, as the parser's buffers do, so that a caller can
/// size it by a parse that only counts.
pub const Table = struct {
    nodes: []Node,
    len: u32 = 0,
};

/// One node of a calculation tree (§calc-internal): a value, an operator of
/// a calculation, or a math function, whose children follow its `first`
/// and each other's `next`.
pub const Node = struct {
    tag: Tag,
    value: Numeric = .init(0, .number),
    first: Index = .none,
    next: Index = .none,
    rounding: Rounding = .nearest,

    pub const Tag = enum(u8) {
        value,
        sum,
        product,
        negate,
        invert,
        /// A function that takes a length from an anchor, whose value is its
        /// index among them and whose one child is its fallback.
        anchor,
        min,
        max,
        clamp,
        round,
        mod,
        rem,
        sin,
        cos,
        tan,
        asin,
        acos,
        atan,
        atan2,
        pow,
        sqrt,
        hypot,
        log,
        exp,
        abs,
        sign,
        progress,
        /// A `progress()` with `no-clamp`.
        progress_unclamped,
    };
};

/// The index of a node in its tree.
pub const Index = enum(u8) {
    none = std.math.maxInt(u8),
    _,
};

/// The strategies of `round()` (§round-func).
pub const Rounding = enum(u3) { nearest, up, down, to_zero, line_width };

/// The nodes a calculation may have: more than the 32 terms and 32 levels
/// that §calc-syntax asks a parse to support. A longer one is invalid, so a
/// `Table` with room for this many holds what one `parse` keeps.
pub const max_nodes = std.math.maxInt(u8);
/// The deepest nesting of parentheses and functions a calculation may have.
const max_depth = 32;

const Pool = struct {
    nodes: [max_nodes]Node = undefined,
    len: u16 = 0,

    fn add(pool: *Pool, node: Node) ?Index {
        if (pool.len == max_nodes) return null;
        pool.nodes[pool.len] = node;
        defer pool.len += 1;
        return @fromBackingInt(@intCast(pool.len));
    }

    fn at(pool: *Pool, index: Index) *Node {
        return &pool.nodes[@backingInt(index)];
    }

    fn leaf(pool: *Pool, value: Numeric) ?Index {
        return pool.add(.{ .tag = .value, .value = value });
    }

    /// A node with `children`, linked in order.
    fn branch(pool: *Pool, tag: Node.Tag, children: []const Index) ?Index {
        const index = pool.add(.{ .tag = tag }) orelse return null;
        var last: Index = .none;
        for (children) |child| {
            pool.at(child).next = .none;
            if (last == .none) pool.at(index).first = child else pool.at(last).next = child;
            last = child;
        }
        return index;
    }

    /// Copies a tree stored by `store`, whose links count from its root.
    fn load(pool: *Pool, stored: []const Node) ?Index {
        if (stored.len > max_nodes) return null;
        for (stored, 0..) |node, i| pool.nodes[i] = node;
        pool.len = @intCast(stored.len);
        return @fromBackingInt(0);
    }

    fn childCount(pool: *Pool, index: Index) usize {
        var count: usize = 0;
        var child = pool.at(index).first;
        while (child != .none) : (child = pool.at(child).next) count += 1;
        return count;
    }

    /// The child at `n`.
    fn nth(pool: *Pool, index: Index, n: usize) Index {
        var c = pool.at(index).first;
        for (0..n) |_| c = pool.at(c).next;
        return c;
    }
};

/// The tokens of a value, read in order with the whitespace between them
/// skipped, except where a calculation needs to see it around `+` and `-`.
pub const Reader = struct {
    tokens: []const Token,
    source: []const u8,
    index: usize = 0,
    /// Names that a math function reads as numbers beside the constants of
    /// §calc-keywords, such as the channel keywords of a relative color
    /// (css-color-5 §relative-colors). Empty for most values.
    keywords: []const Keyword = &.{},
    /// Where the functions that take a length from an anchor go, or null for a
    /// value that takes none.
    anchors: ?*css_anchor.Functions = null,
    /// Whether a number of a color that it read waits for context, as
    /// `sign(1em - 10px)` does.
    is_waiting: bool = false,

    /// A name that a math function reads as a number, or as a dimension
    /// of `unit`, as `calc-size()` reads `size` as a length (css-sizing-4
    /// §7).
    pub const Keyword = struct {
        name: []const u8,
        value: f64,
        unit: Unit = .number,
    };

    /// The number the keyword `raw` stands for, compared as CSS compares
    /// keywords, or null when `keywords` names none.
    pub fn keyword(r: *const Reader, raw: []const u8) ?f64 {
        const found = r.keywordOf(raw) orelse return null;
        return found.value;
    }

    /// The value the keyword `raw` stands for, in its unit, or null when
    /// `keywords` names none.
    fn keywordOf(r: *const Reader, raw: []const u8) ?Numeric {
        for (r.keywords) |entry| {
            if (tokenizer.eqlKeyword(raw, entry.name)) return .init(entry.value, entry.unit);
        }
        return null;
    }

    /// The next token that is not whitespace, left unread.
    pub fn peek(r: *Reader) ?Token {
        _ = r.skipWhitespace();
        return if (r.index < r.tokens.len) r.tokens[r.index] else null;
    }

    pub fn next(r: *Reader) ?Token {
        const token = r.peek() orelse return null;
        r.index += 1;
        return token;
    }

    pub fn isEnd(r: *Reader) bool {
        return r.peek() == null;
    }

    pub fn text(r: *const Reader, token: Token) []const u8 {
        return token.loc.slice(r.source);
    }

    /// Skips whitespace, and returns whether there was some.
    pub fn skipWhitespace(r: *Reader) bool {
        const start = r.index;
        while (r.index < r.tokens.len and r.tokens[r.index].tag == .whitespace) r.index += 1;
        return r.index != start;
    }

    /// Reads the keyword `word` if it is next.
    pub fn isKeyword(r: *Reader, word: []const u8) bool {
        const token = r.peek() orelse return false;
        if (token.tag != .ident or !tokenizer.eqlKeyword(r.text(token), word)) return false;
        r.index += 1;
        return true;
    }

    /// Reads a comma if it is next.
    pub fn isComma(r: *Reader) bool {
        const token = r.peek() orelse return false;
        if (token.tag != .comma) return false;
        r.index += 1;
        return true;
    }

    /// Reads the delimiter `c` if it is next.
    pub fn isDelim(r: *Reader, c: u8) bool {
        const token = r.peek() orelse return false;
        if (token.tag != .delim or r.text(token)[0] != c) return false;
        r.index += 1;
        return true;
    }

    /// Reads the `)` that closes a function if it is next.
    pub fn isClose(r: *Reader) bool {
        const token = r.peek() orelse return false;
        if (token.tag != .r_paren) return false;
        r.index += 1;
        return true;
    }

    /// The name of a function token, without its `(`.
    pub fn functionName(r: *const Reader, token: Token) []const u8 {
        const raw = r.text(token);
        return raw[0 .. raw.len - 1];
    }
};

/// The math functions, by their names.
const MathFunction = enum { calc, min, max, clamp, round, mod, rem, sin, cos, tan, asin, acos, atan, atan2, pow, sqrt, hypot, log, exp, abs, sign, progress };

const math_functions = std.StaticStringMapWithEql(MathFunction, std.static_string_map.eqlAsciiIgnoreCase).initEnum();

/// Whether a function token is a math function's.
pub fn isMathFunction(reader: *const Reader, token: Token) bool {
    return token.tag == .function and mathFunction(reader, token) != null;
}

fn mathFunction(reader: *const Reader, token: Token) ?MathFunction {
    const name = reader.functionName(token);
    if (std.mem.findAny(u8, name, "\\\x00") != null) {
        inline for (@typeInfo(MathFunction).@"enum".field_names) |field| {
            if (tokenizer.eqlKeyword(name, field)) return @field(MathFunction, field);
        }
        return null;
    }
    return math_functions.get(name);
}

/// Reads one numeric value that `accepts` takes: a number, a percentage, a
/// dimension or a math function. A literal outside the range is invalid. A
/// math function is type-checked as §calc-type-checking says, simplified
/// with what the parse knows (§calc-simplification), and kept in `table`
/// when it does not simplify to one value. Returns null when the value is
/// not one `accepts` takes, having read what it looked at.
pub fn parse(reader: *Reader, accepts: Accepts, table: *Table) ?Value {
    const token = reader.next() orelse return null;
    switch (token.tag) {
        .number, .percentage, .dimension => {
            var numeric = Numeric.fromToken(token, reader.source) orelse return null;
            if (numeric.unit == .number and !accepts.numbers) {
                // A bare zero is a length (§lengths), but a number where both are taken.
                if (numeric.value != 0 or accepts.dimension != .length) return null;
                numeric.unit = .px;
            }
            if (!accepts.takes(numeric.unit)) return null;
            if (numeric.unit == .number and accepts.integer and !token.flags.is_integer) return null;
            numeric = numeric.canonical();
            if (!inRange(numeric, accepts)) return null;
            return .{ .numeric = numeric };
        },
        .function => {
            const function = mathFunction(reader, token) orelse return null;
            return parseMath(reader, function, accepts, table);
        },
        else => return null,
    }
}

/// Whether a value in its canonical unit is inside the range. A value in a
/// unit that needs context keeps its sign when it resolves, so only a bound
/// at zero says anything about it.
fn inRange(numeric: Numeric, accepts: Accepts) bool {
    if (numeric.unit.stage() == .parse or numeric.unit == .percent) {
        return numeric.value >= accepts.min and numeric.value <= accepts.max;
    }
    if (accepts.min >= 0 and numeric.value < 0) return false;
    if (accepts.max <= 0 and numeric.value > 0) return false;
    return accepts.min <= 0 and accepts.max >= 0;
}

/// Reads a `<calc-sum>` that stands bare as the argument of a function
/// that is no math function, such as each argument of `calc-size()`
/// (css-sizing-4 §7), up to the token that ends it, which it leaves
/// unread. It is checked, simplified and kept as `parse` does the inside
/// of a `calc()`.
pub fn parseSum(reader: *Reader, accepts: Accepts, table: *Table) ?Value {
    var p: Parser = .{ .reader = reader };
    const root = p.sum() orelse return null;
    return finishMath(&p, root, accepts, table);
}

/// Reads a function that takes a length from an anchor, which `reader` must
/// have room for, as `parseSum` reads a sum.
pub fn parseAnchor(reader: *Reader, accepts: Accepts, table: *Table) ?Value {
    var p: Parser = .{ .reader = reader };
    const token = reader.next() orelse return null;
    if (token.tag != .function) return null;
    const root = p.anchor(token) orelse return null;
    return finishMath(&p, root, accepts, table);
}

/// Reads a math function's arguments and `)`, after its name.
fn parseMath(reader: *Reader, function: MathFunction, accepts: Accepts, table: *Table) ?Value {
    var p: Parser = .{ .reader = reader };
    const root = p.function(function) orelse return null;
    return finishMath(&p, root, accepts, table);
}

/// The value of the calculation that `p` read, whose tree is under
/// `root`: checked as `accepts` says, simplified, and kept in `table` when
/// it does not simplify to one value.
fn finishMath(p: *Parser, root: Index, accepts: Accepts, table: *Table) ?Value {
    const t = p.typeOf(root, accepts) orelse return null;
    _ = t.match(accepts) orelse return null;
    const info: Info = .{ .context = .{}, .percentages = accepts.percentages, .percent_to = accepts.dimension };
    const simple = simplify(&p.pool, root, &info) orelse return null;
    const node = p.pool.at(simple);
    if (node.tag == .value) {
        const value = node.value;
        if (value.unit.stage() == .parse or (value.unit == .percent and accepts.percentages != .dimension)) {
            return .{ .numeric = finish(value, accepts) };
        }
        // One value that waits for context, which its range would not
        // clamp, is that value. Another keeps its tree to clamp it later.
        if (inRange(value, accepts) and !std.math.isNan(value.value) and !std.math.isInf(value.value)) {
            return .{ .numeric = .init(if (value.value == 0) 0 else value.value, value.unit) };
        }
        // A size is not below zero, and so no negative share of it is over zero.
        if (value.unit == .percent and accepts.min == 0 and value.value < 0) return .{ .numeric = .init(0, .percent) };
        // Of any basis NaN is zero and an infinity is the largest length,
        // which a percentage this large is of any that a layout has
        // (§calc-ieee).
        if (value.unit == .percent and !std.math.isFinite(value.value)) {
            const largest = std.math.clamp(if (std.math.isNan(value.value)) 0 else value.value, -1e9, 1e9);
            return .{ .numeric = .init(std.math.clamp(largest, accepts.min, accepts.max), value.unit) };
        }
    }
    return .{ .calc = store(&p.pool, simple, accepts, table) };
}

/// Copies the tree under `root` into `table`, its links counted from it.
fn store(pool: *Pool, root: Index, accepts: Accepts, table: *Table) Calc {
    const start = table.len;
    var order: [max_nodes]Index = undefined;
    var len: usize = 0;
    collect(pool, root, &order, &len);
    var new_index: [max_nodes]Index = @splat(.none);
    for (order[0..len], 0..) |old, i| new_index[@backingInt(old)] = @fromBackingInt(@intCast(i));
    for (order[0..len]) |old| {
        var node = pool.at(old).*;
        if (node.first != .none) node.first = new_index[@backingInt(node.first)];
        node.next = if (node.next != .none and old != root) new_index[@backingInt(node.next)] else .none;
        if (table.len < table.nodes.len) table.nodes[table.len] = node;
        table.len += 1;
    }
    return .{ .start = start, .len = @intCast(len), .accepts = accepts };
}

fn collect(pool: *Pool, index: Index, order: *[max_nodes]Index, len: *usize) void {
    order[len.*] = index;
    len.* += 1;
    var child = pool.at(index).first;
    while (child != .none) : (child = pool.at(child).next) collect(pool, child, order, len);
}

/// A top-level calculation's result made representable (§calc-ieee): NaN
/// becomes zero, a zero loses its sign, an infinity takes the end of the
/// range or of what a float holds, and the value is clamped to the range
/// and rounded where an integer is taken (§calc-range).
fn finish(value: Numeric, accepts: Accepts) Numeric {
    var v = value.value;
    if (std.math.isNan(v)) v = 0;
    if (v == 0) v = 0;
    const largest: f64 = if (value.unit == .px) Numeric.longest else std.math.floatMax(f32);
    v = std.math.clamp(v, @max(accepts.min, -largest), @min(accepts.max, largest));
    if (accepts.integer and value.unit == .number) v = @floor(v + 0.5);
    return .init(v, value.unit);
}

/// What a simplification knows: the context, and whether percentages are
/// raw or resolve to a dimension.
const Info = struct {
    context: Context,
    percentages: Accepts.Percentages,
    percent_to: ?BaseType,
};

const Parser = struct {
    reader: *Reader,
    pool: Pool = .{},
    depth: u8 = 0,

    /// A math function's arguments and its `)`: its tree (§calc-internal).
    fn function(p: *Parser, which: MathFunction) ?Index {
        if (p.depth == max_depth) return null;
        p.depth += 1;
        defer p.depth -= 1;
        const r = p.reader;
        const node: Index = switch (which) {
            .calc => p.sum() orelse return null,
            .min, .max, .hypot => node: {
                var args: [max_nodes]Index = undefined;
                var len: usize = 0;
                while (true) {
                    if (len == args.len) return null;
                    args[len] = p.sum() orelse return null;
                    len += 1;
                    if (!r.isComma()) break;
                }
                break :node p.pool.branch(tagOf(which), args[0..len]) orelse return null;
            },
            .clamp => node: {
                const low: ?Index = if (r.isKeyword("none")) null else p.sum() orelse return null;
                if (!r.isComma()) return null;
                const middle = p.sum() orelse return null;
                if (!r.isComma()) return null;
                const high: ?Index = if (r.isKeyword("none")) null else p.sum() orelse return null;
                // `clamp(MIN, VAL, none)` is `max(MIN, VAL)`, and so on (§comp-func).
                if (low) |l| {
                    if (high) |h| break :node p.pool.branch(.clamp, &.{ l, middle, h }) orelse return null;
                    break :node p.pool.branch(.max, &.{ l, middle }) orelse return null;
                }
                if (high) |h| break :node p.pool.branch(.min, &.{ middle, h }) orelse return null;
                break :node middle;
            },
            .round => node: {
                var rounding: Rounding = .nearest;
                if (r.peek()) |token| if (token.tag == .ident) if (roundingOf(r.text(token))) |strategy| {
                    rounding = strategy;
                    r.index += 1;
                    if (!r.isComma()) return null;
                };
                const a = p.sum() orelse return null;
                const index = if (r.isComma()) p.pool.branch(.round, &.{ a, p.sum() orelse return null }) orelse return null else p.pool.branch(.round, &.{a}) orelse return null;
                p.pool.at(index).rounding = rounding;
                break :node index;
            },
            .mod, .rem, .atan2, .pow => node: {
                const a = p.sum() orelse return null;
                if (!r.isComma()) return null;
                break :node p.pool.branch(tagOf(which), &.{ a, p.sum() orelse return null }) orelse return null;
            },
            .progress => node: {
                const tag: Node.Tag = if (r.isKeyword("no-clamp")) .progress_unclamped else .progress;
                const at = p.sum() orelse return null;
                if (!r.isComma()) return null;
                const start = p.sum() orelse return null;
                if (!r.isComma()) return null;
                break :node p.pool.branch(tag, &.{ at, start, p.sum() orelse return null }) orelse return null;
            },
            .log => node: {
                const a = p.sum() orelse return null;
                if (r.isComma()) break :node p.pool.branch(.log, &.{ a, p.sum() orelse return null }) orelse return null;
                break :node p.pool.branch(.log, &.{a}) orelse return null;
            },
            .sin, .cos, .tan, .asin, .acos, .atan, .sqrt, .exp, .abs, .sign => p.pool.branch(tagOf(which), &.{p.sum() orelse return null}) orelse return null,
        };
        if (!r.isClose()) return null;
        return node;
    }

    /// `<calc-sum>`: products joined by `+` and `-`, which need whitespace
    /// on both sides (§calc-syntax). A `-` makes a Negate node.
    fn sum(p: *Parser) ?Index {
        const r = p.reader;
        var items: [max_nodes]Index = undefined;
        var len: usize = 1;
        items[0] = p.product() orelse return null;
        while (true) {
            const before = r.index;
            const spaced = r.skipWhitespace();
            if (r.index >= r.tokens.len) break;
            const token = r.tokens[r.index];
            const op = if (token.tag == .delim) r.text(token)[0] else 0;
            if (op != '+' and op != '-') {
                r.index = before;
                break;
            }
            r.index += 1;
            if (!spaced or !r.skipWhitespace()) return null;
            var item = p.product() orelse return null;
            if (op == '-') item = p.pool.branch(.negate, &.{item}) orelse return null;
            if (len == items.len) return null;
            items[len] = item;
            len += 1;
        }
        if (len == 1) return items[0];
        return p.pool.branch(.sum, items[0..len]);
    }

    /// `<calc-product>`: values joined by `*` and `/`. A `/` makes an
    /// Invert node of what follows it.
    fn product(p: *Parser) ?Index {
        const r = p.reader;
        var items: [max_nodes]Index = undefined;
        var len: usize = 1;
        items[0] = p.value() orelse return null;
        while (true) {
            const before = r.index;
            _ = r.skipWhitespace();
            if (r.index >= r.tokens.len) break;
            const token = r.tokens[r.index];
            const op = if (token.tag == .delim) r.text(token)[0] else 0;
            if (op != '*' and op != '/') {
                r.index = before;
                break;
            }
            r.index += 1;
            var item = p.value() orelse return null;
            if (op == '/') item = p.pool.branch(.invert, &.{item}) orelse return null;
            if (len == items.len) return null;
            items[len] = item;
            len += 1;
        }
        if (len == 1) return items[0];
        return p.pool.branch(.product, items[0..len]);
    }

    /// `<calc-value>`: a number, a dimension, a percentage, a constant, a
    /// parenthesized calculation, or a nested math function.
    fn value(p: *Parser) ?Index {
        const r = p.reader;
        const token = r.next() orelse return null;
        switch (token.tag) {
            .number, .percentage, .dimension => return p.pool.leaf(Numeric.fromToken(token, r.source) orelse return null),
            .ident => return p.pool.leaf(r.keywordOf(r.text(token)) orelse .init(constant(r.text(token)) orelse return null, .number)),
            .l_paren => {
                if (p.depth == max_depth) return null;
                p.depth += 1;
                defer p.depth -= 1;
                const inner = p.sum() orelse return null;
                if (!r.isClose()) return null;
                return inner;
            },
            .function => return p.function(mathFunction(r, token) orelse return p.anchor(token)),
            else => return null,
        }
    }

    /// `anchor()` or `anchor-size()`, whose name `token` is, up to its `)`, with
    /// its fallback under it (css-anchor-position-1 §3.2 and §5.1).
    fn anchor(p: *Parser, token: Token) ?Index {
        const r = p.reader;
        const functions = r.anchors orelse return null;
        if (p.depth == max_depth) return null;
        // Nothing stands before a comma but its size or its side.
        if (r.peek()) |next| if (next.tag == .comma) return null;
        const start = r.index;
        p.depth += 1;
        defer p.depth -= 1;
        const index = functions.read(r, r.functionName(token)) orelse return null;
        const node = p.pool.add(.{ .tag = .anchor, .value = .init(@floatFromInt(index), .number) }) orelse return null;
        // The comma goes with what stands before it (css-values-4 §2.1).
        const is_alone = r.index == start and (if (r.peek()) |next| next.tag != .r_paren else false);
        if (is_alone or r.isComma()) {
            const fallback = p.value() orelse return null;
            const child = p.pool.at(fallback);
            // A bare zero is a length (§lengths).
            if (child.tag == .value and child.value.unit == .number and child.value.value == 0) child.value.unit = .px;
            p.pool.at(node).first = fallback;
        }
        return if (r.isClose()) node else null;
    }

    /// The type of the tree under `index` (§calc-type-checking), or null when
    /// it has none, which makes the math function invalid. A percentage has
    /// the type of what it resolves to in `accepts`, with that as its hint.
    fn typeOf(p: *Parser, index: Index, accepts: Accepts) ?Type {
        const node = p.pool.at(index);
        switch (node.tag) {
            .value => {
                if (node.value.unit != .percent) return .of(node.value.unit);
                if (accepts.percentages == .dimension) {
                    var t: Type = .{ .hint = accepts.dimension };
                    t.powers[@backingInt(accepts.dimension.?)] = 1;
                    return t;
                }
                return .{ .powers = Type.of(.percent).powers, .hint = .percent };
            },
            .negate => return p.typeOf(node.first, accepts),
            .anchor => {
                if (node.first != .none) {
                    const t = p.typeOf(node.first, .length_percentage) orelse return null;
                    _ = t.match(.length_percentage) orelse return null;
                }
                return .of(.px);
            },
            .invert => return (p.typeOf(node.first, accepts) orelse return null).invert(),
            .product => {
                var t: Type = .{};
                var child = node.first;
                while (child != .none) : (child = p.pool.at(child).next) {
                    t = t.multiply(p.typeOf(child, accepts) orelse return null) orelse return null;
                }
                return t;
            },
            .sum, .min, .max, .clamp, .hypot, .round, .mod, .rem, .abs => {
                var t = p.typeOf(node.first, accepts) orelse return null;
                var child = p.pool.at(node.first).next;
                while (child != .none) : (child = p.pool.at(child).next) {
                    t = t.add(p.typeOf(child, accepts) orelse return null) orelse return null;
                }
                if (node.tag == .round) {
                    if (node.rounding == .line_width) {
                        if (t.single() != .length) return null;
                    } else if (p.pool.childCount(index) == 1 and !t.isNumber()) return null;
                }
                return t;
            },
            .sin, .cos, .tan => {
                const t = p.typeOf(node.first, accepts) orelse return null;
                if (!t.isNumber() and t.single() != .angle) return null;
                return Type.consistentWith(.{}, t);
            },
            .asin, .acos, .atan => {
                const t = p.typeOf(node.first, accepts) orelse return null;
                if (!t.isNumber()) return null;
                return Type.of(.deg).consistentWith(t);
            },
            .atan2 => {
                const a = p.typeOf(node.first, accepts) orelse return null;
                const t = a.add(p.typeOf(p.pool.at(node.first).next, accepts) orelse return null) orelse return null;
                return Type.of(.deg).consistentWith(t);
            },
            .pow, .sqrt, .log, .exp, .sign, .progress, .progress_unclamped => {
                var t = p.typeOf(node.first, accepts) orelse return null;
                var child = p.pool.at(node.first).next;
                while (child != .none) : (child = p.pool.at(child).next) {
                    t = t.add(p.typeOf(child, accepts) orelse return null) orelse return null;
                }
                if (!t.isNumber()) switch (node.tag) {
                    .sign => {},
                    .progress, .progress_unclamped => if (t.single() == null) return null,
                    else => return null,
                };
                return Type.consistentWith(.{}, t);
            },
        }
    }
};

fn tagOf(function: MathFunction) Node.Tag {
    return switch (function) {
        .calc => unreachable,
        inline else => |f| @field(Node.Tag, @tagName(f)),
    };
}

fn roundingOf(raw: []const u8) ?Rounding {
    const names = .{ .{ "nearest", Rounding.nearest }, .{ "up", Rounding.up }, .{ "down", Rounding.down }, .{ "to-zero", Rounding.to_zero }, .{ "line-width", Rounding.line_width } };
    inline for (names) |entry| {
        if (tokenizer.eqlKeyword(raw, entry[0])) return entry[1];
    }
    return null;
}

/// The value of a numeric constant (§calc-keywords).
fn constant(raw: []const u8) ?f64 {
    if (tokenizer.eqlKeyword(raw, "e")) return std.math.e;
    if (tokenizer.eqlKeyword(raw, "pi")) return std.math.pi;
    if (tokenizer.eqlKeyword(raw, "infinity")) return inf;
    if (tokenizer.eqlKeyword(raw, "-infinity")) return -inf;
    if (tokenizer.eqlKeyword(raw, "nan")) return nan;
    return null;
}

/// "Simplify a calculation tree" (§calc-simplification), with what `info`
/// knows. Returns the root of the simplified tree, or null when the pool
/// runs out.
fn simplify(pool: *Pool, root: Index, info: *const Info) ?Index {
    const node = pool.at(root);
    if (node.tag == .value) {
        node.value = resolveLeaf(node.value, info);
        return root;
    }
    var previous: Index = .none;
    var child = node.first;
    while (child != .none) {
        const after = pool.at(child).next;
        const simple = simplify(pool, child, info) orelse return null;
        pool.at(simple).next = after;
        if (previous == .none) node.first = simple else pool.at(previous).next = simple;
        previous = simple;
        child = after;
    }
    return switch (node.tag) {
        .value => unreachable,
        .anchor => root,
        .negate => negate(pool, root),
        .invert => invert(pool, root),
        .sum => simplifySum(pool, root),
        .product => simplifyProduct(pool, root, info),
        else => {
            if (computable(pool, root, info)) {
                node.value = compute(pool, root, info) orelse return root;
                node.tag = .value;
                node.first = .none;
                return root;
            }
            if (node.tag == .min or node.tag == .max) return partialMinMax(pool, root, info);
            return root;
        },
    };
}

/// A value in its canonical unit when what is known allows (steps 1.1 and
/// 1.2): a fixed ratio, the context, or the basis of a percentage that
/// resolves to a dimension.
fn resolveLeaf(value: Numeric, info: *const Info) Numeric {
    if (value.unit == .percent) {
        if (info.percentages != .dimension) return value;
        const basis = info.context.percent_basis orelse return value;
        return .init(value.value / 100 * basis, Unit.canonical(info.percent_to));
    }
    return value.resolve(info.context) orelse value;
}

/// Whether a value is known well enough to compute with any other: in its
/// canonical unit, or a raw percentage.
fn isComputable(value: Numeric, info: *const Info) bool {
    if (value.unit == .percent) return info.percentages != .dimension;
    return value.unit == Unit.canonical(value.unit.baseType());
}

/// Whether a value compares with another in the same unit. A percentage
/// that resolves to a dimension does not, since its basis may be negative
/// and turn the order around (§calc-simplification, the note in step 4).
fn isComparable(value: Numeric, info: *const Info) bool {
    return value.unit != .percent or info.percentages != .dimension;
}

/// Whether the math function at `root` can run on its children: values in
/// canonical units, or values all in one unit for a function that scales
/// with its arguments, as `min(2em, 3em)` is `2em` whatever an em is.
/// `sign(2em)` waits, since it is 0 where an em is.
fn computable(pool: *Pool, root: Index, info: *const Info) bool {
    const node = pool.at(root);
    const first = pool.at(node.first);
    if (first.tag != .value) return false;
    var canonical = true;
    var one_unit = true;
    var child = node.first;
    while (child != .none) : (child = pool.at(child).next) {
        const c = pool.at(child);
        if (c.tag != .value or !isComparable(c.value, info)) return false;
        if (!isComputable(c.value, info)) canonical = false;
        if (c.value.unit != first.value.unit) one_unit = false;
    }
    if (node.tag == .round and node.rounding == .line_width) {
        // It snaps to device pixels, which a context gives, in pixels.
        return canonical and info.context.device_pixel != null;
    }
    if (canonical) return true;
    return one_unit and switch (node.tag) {
        .min, .max, .clamp, .hypot, .abs, .round, .mod, .rem, .atan2, .progress, .progress_unclamped => true,
        else => false,
    };
}

/// Step 6.
fn negate(pool: *Pool, root: Index) ?Index {
    const child = pool.at(root).first;
    const c = pool.at(child);
    switch (c.tag) {
        .value => {
            c.value.value = -c.value.value;
            return child;
        },
        .negate => return c.first,
        .sum => {
            var grandchild = c.first;
            var previous: Index = .none;
            while (grandchild != .none) {
                const after = pool.at(grandchild).next;
                var replaced = grandchild;
                const g = pool.at(grandchild);
                if (g.tag == .value) {
                    g.value.value = -g.value.value;
                } else if (g.tag == .negate) {
                    replaced = g.first;
                } else {
                    replaced = pool.branch(.negate, &.{grandchild}) orelse return null;
                }
                pool.at(replaced).next = after;
                if (previous == .none) c.first = replaced else pool.at(previous).next = replaced;
                previous = replaced;
                grandchild = after;
            }
            return child;
        },
        else => return root,
    }
}

/// Step 7.
fn invert(pool: *Pool, root: Index) ?Index {
    const child = pool.at(root).first;
    const c = pool.at(child);
    if (c.tag == .value and c.value.unit == .number) {
        c.value.value = 1 / c.value.value;
        return child;
    }
    if (c.tag == .invert) return c.first;
    return root;
}

/// Step 8: flattens nested sums, and adds the values of one unit together.
fn simplifySum(pool: *Pool, root: Index) ?Index {
    flatten(pool, root, .sum);
    var a = pool.at(root).first;
    while (a != .none) : (a = pool.at(a).next) {
        if (pool.at(a).tag != .value) continue;
        var previous = a;
        var b = pool.at(a).next;
        while (b != .none) {
            const after = pool.at(b).next;
            if (pool.at(b).tag == .value and pool.at(b).value.unit == pool.at(a).value.unit) {
                pool.at(a).value.value += pool.at(b).value.value;
                pool.at(previous).next = after;
            } else previous = b;
            b = after;
        }
    }
    const first = pool.at(root).first;
    if (pool.at(first).next == .none) return first;
    return root;
}

/// Step 9.
fn simplifyProduct(pool: *Pool, root: Index, info: *const Info) ?Index {
    flatten(pool, root, .product);
    // 9.2: multiply the numbers together.
    var number: ?Index = null;
    var previous: Index = .none;
    var child = pool.at(root).first;
    while (child != .none) {
        const after = pool.at(child).next;
        const c = pool.at(child);
        if (c.tag == .value and c.value.unit == .number) {
            if (number) |n| {
                pool.at(n).value.value *= c.value.value;
                pool.at(previous).next = after;
                child = after;
                continue;
            }
            number = child;
        }
        previous = child;
        child = after;
    }
    const first = pool.at(root).first;
    if (pool.at(first).next == .none) return first;
    // 9.3: a number times a sum of values distributes over the sum.
    if (pool.childCount(root) == 2) if (number) |n| {
        const other = if (pool.at(root).first == n) pool.at(n).next else pool.at(root).first;
        if (pool.at(other).tag == .sum and allValues(pool, other)) {
            var term = pool.at(other).first;
            while (term != .none) : (term = pool.at(term).next) pool.at(term).value.value *= pool.at(n).value.value;
            return other;
        }
    };
    // 9.4: values and inverted values multiply when their type is one a
    // math function resolves to.
    var t: Type = .{};
    var result: f64 = 1;
    var all_computable = true;
    // The one value with a unit, when there is one and it is not inverted.
    var only: ?Numeric = null;
    var units: usize = 0;
    child = pool.at(root).first;
    while (child != .none) : (child = pool.at(child).next) {
        const c = pool.at(child);
        const inverted = c.tag == .invert and pool.at(c.first).tag == .value;
        if (c.tag != .value and !inverted) return root;
        const v = if (inverted) pool.at(c.first).value else c.value;
        const vt = Type.of(v.unit);
        t = t.multiply(if (inverted) vt.invert() else vt) orelse return root;
        result = if (inverted) result / v.value else result * v.value;
        if (v.unit == .number) continue;
        units += 1;
        if (!isComputable(v, info)) all_computable = false;
        if (!inverted) only = v;
    }
    const base = t.single();
    if (!t.isNumber() and base == null) return root;
    if (all_computable) {
        pool.at(root).* = .{ .tag = .value, .value = .init(result, Unit.canonical(base)) };
        return root;
    }
    // A value in a unit that waits for context, times numbers, keeps its unit.
    if (units == 1) if (only) |v| {
        pool.at(root).* = .{ .tag = .value, .value = .init(result, v.unit) };
        return root;
    };
    return root;
}

fn allValues(pool: *Pool, root: Index) bool {
    var child = pool.at(root).first;
    while (child != .none) : (child = pool.at(child).next) {
        if (pool.at(child).tag != .value) return false;
    }
    return true;
}

/// Replaces each child that is itself a `tag` node with its children.
fn flatten(pool: *Pool, root: Index, tag: Node.Tag) void {
    var previous: Index = .none;
    var child = pool.at(root).first;
    while (child != .none) {
        const after = pool.at(child).next;
        if (pool.at(child).tag == tag and pool.at(child).first != .none) {
            const inner = pool.at(child).first;
            var last = inner;
            while (pool.at(last).next != .none) last = pool.at(last).next;
            pool.at(last).next = after;
            if (previous == .none) pool.at(root).first = inner else pool.at(previous).next = inner;
            previous = last;
        } else previous = child;
        child = after;
    }
}

/// Step 5: the values of one unit in a min or max narrow to one.
fn partialMinMax(pool: *Pool, root: Index, info: *const Info) Index {
    const is_min = pool.at(root).tag == .min;
    var a = pool.at(root).first;
    while (a != .none) : (a = pool.at(a).next) {
        const va = pool.at(a);
        if (va.tag != .value or !isComparable(va.value, info)) continue;
        var previous = a;
        var b = va.next;
        while (b != .none) {
            const after = pool.at(b).next;
            const vb = pool.at(b);
            if (vb.tag == .value and vb.value.unit == va.value.unit) {
                va.value.value = if (is_min) minimum(va.value.value, vb.value.value) else maximum(va.value.value, vb.value.value);
                pool.at(previous).next = after;
            } else previous = b;
            b = after;
        }
    }
    const first = pool.at(root).first;
    if (pool.at(first).next == .none) return first;
    return root;
}

/// The smaller of two values as §calc-ieee compares them: NaN wins, and
/// 0⁻ is less than 0⁺.
fn minimum(a: f64, b: f64) f64 {
    if (std.math.isNan(a) or std.math.isNan(b)) return nan;
    if (a == b) return if (std.math.signbit(a)) a else b;
    return @min(a, b);
}

fn maximum(a: f64, b: f64) f64 {
    if (std.math.isNan(a) or std.math.isNan(b)) return nan;
    if (a == b) return if (std.math.signbit(a)) b else a;
    return @max(a, b);
}

/// Step 4: runs a math function whose children are all known values, by
/// its section's rules for infinities, NaN and signed zeros.
fn compute(pool: *Pool, root: Index, info: *const Info) ?Numeric {
    const node = pool.at(root);
    const count = pool.childCount(root);
    var args: [max_nodes]f64 = undefined;
    var any_nan = false;
    var unit: Unit = .number;
    for (0..count) |i| {
        const v = pool.at(pool.nth(root, i)).value;
        args[i] = v.value;
        if (std.math.isNan(v.value)) any_nan = true;
        if (i == 0) unit = v.unit;
    }
    const a = args[0];
    const b = if (count > 1) args[1] else 0;
    const degrees = std.math.pi / 180.0;
    const value: f64 = switch (node.tag) {
        .min => blk: {
            var m = a;
            for (args[1..count]) |arg| m = minimum(m, arg);
            break :blk m;
        },
        .max => blk: {
            var m = a;
            for (args[1..count]) |arg| m = maximum(m, arg);
            break :blk m;
        },
        .clamp => maximum(a, minimum(b, args[2])),
        .hypot => blk: {
            if (any_nan) break :blk nan;
            var h: f64 = 0;
            for (args[0..count]) |arg| {
                if (std.math.isInf(arg)) break :blk inf;
                h = std.math.hypot(h, arg);
            }
            break :blk h;
        },
        .round => blk: {
            const step = if (count > 1) b else if (node.rounding == .line_width) info.context.device_pixel.? else 1;
            break :blk roundStep(node.rounding, a, step, count > 1, info.context.device_pixel orelse 1);
        },
        .mod => modulo(a, b),
        .rem => remainder(a, b),
        .sin, .cos, .tan => blk: {
            if (std.math.isInf(a)) break :blk nan;
            const radians = if (unit == .deg) a * degrees else a;
            if (node.tag == .tan and unit == .deg) {
                const turn = @mod(a, 360);
                if (turn == 90) break :blk inf;
                if (turn == 270) break :blk -inf;
            }
            break :blk switch (node.tag) {
                .sin => @sin(radians),
                .cos => @cos(radians),
                else => @tan(radians),
            };
        },
        .asin => if (a < -1 or a > 1) nan else std.math.asin(a) / degrees,
        .acos => if (a < -1 or a > 1) nan else if (a == 1) 0 else std.math.acos(a) / degrees,
        .atan => std.math.atan(a) / degrees,
        .atan2 => if (any_nan) nan else std.math.atan2(a, b) / degrees,
        .pow => raise(a, b),
        .sqrt => @sqrt(a),
        .log => blk: {
            if (any_nan) break :blk nan;
            const base = if (count > 1) b else std.math.e;
            if (base == 1 or base < 0 or a < 0) break :blk nan;
            if (a == 0) break :blk -inf;
            if (a == 1) break :blk 0;
            if (std.math.isPositiveInf(a)) break :blk inf;
            break :blk @log(a) / @log(base);
        },
        .exp => @exp(a),
        .abs => @abs(a),
        .sign => if (std.math.isNan(a)) nan else if (a > 0) 1 else if (a < 0) -1 else a,
        .progress => maximum(0, minimum(progress(a, b, args[2]) orelse 0, 1)),
        .progress_unclamped => progress(a, b, args[2]) orelse if (a < b) -inf else if (a > b) inf else 0,
        else => unreachable,
    };
    const result_unit: Unit = switch (node.tag) {
        .min, .max, .clamp, .hypot, .round, .mod, .rem, .abs => unit,
        .asin, .acos, .atan, .atan2 => .deg,
        else => .number,
    };
    return .init(if (any_nan) nan else value, result_unit);
}

/// How far `at` is from `start` to `end`, or null where the two are the same
/// (css-values-5 §progress).
fn progress(at: f64, start: f64, end: f64) ?f64 {
    return if (start == end) null else (at - start) / (end - start);
}

/// `round(strategy, A, B)` by §round-func and §round-infinities.
fn roundStep(rounding: Rounding, a: f64, b: f64, has_step: bool, device_pixel: f64) f64 {
    if (rounding == .line_width and !has_step) return snapLineWidth(a, device_pixel);
    if (b == 0 or (std.math.isInf(a) and std.math.isInf(b))) return nan;
    if (std.math.isInf(a)) return a;
    const negative = std.math.signbit(a);
    if (std.math.isInf(b)) return switch (rounding) {
        .nearest, .to_zero, .line_width => if (negative) -0.0 else 0.0,
        .up => if (a > 0) inf else if (!negative) 0.0 else -0.0,
        .down => if (a < 0) -inf else if (negative) -0.0 else 0.0,
    };
    const step = @abs(b);
    var lower = @floor(a / step) * step;
    if (lower == a) return a;
    var upper = lower + step;
    if (lower == 0) lower = 0.0;
    if (upper == 0) upper = -0.0;
    const chosen = switch (rounding) {
        .up => upper,
        .down => lower,
        .to_zero => if (@abs(lower) < @abs(upper)) lower else upper,
        .nearest, .line_width => near: {
            if (rounding == .line_width) {
                if (lower == 0) break :near upper;
                if (upper == 0) break :near lower;
            }
            break :near if (a - lower < upper - a) lower else upper;
        },
    };
    return if (rounding == .line_width) snapLineWidth(chosen, device_pixel) else chosen;
}

/// "Snap a length as a line width" (§lengths): a whole number of device
/// pixels, and at least one unless it is zero.
fn snapLineWidth(len: f64, device_pixel: f64) f64 {
    const pixels = len / device_pixel;
    if (pixels == @trunc(pixels)) return len;
    if (@abs(pixels) < 1) return std.math.copysign(device_pixel, len);
    return @trunc(pixels) * device_pixel;
}

/// `mod(A, B)` (§round-func): the result shares B's sign.
fn modulo(a: f64, b: f64) f64 {
    if (b == 0 or std.math.isInf(a)) return nan;
    if (std.math.isInf(b)) {
        if (std.math.signbit(a) != std.math.signbit(b)) return nan;
        return a;
    }
    var r = @rem(a, @abs(b));
    if (r == 0) return std.math.copysign(@as(f64, 0), b);
    if ((r < 0) != (b < 0)) r += b;
    return r;
}

/// `rem(A, B)`: the result shares A's sign.
fn remainder(a: f64, b: f64) f64 {
    if (b == 0 or std.math.isInf(a)) return nan;
    if (std.math.isInf(b)) return a;
    return @rem(a, @abs(b));
}

/// `pow(A, B)` by §exponent-infinities, which std's `pow` follows but for
/// NaN, which stays NaN in every case here, and for 1 and -1 to an infinite
/// power, which are NaN.
fn raise(a: f64, b: f64) f64 {
    if (std.math.isNan(a) or std.math.isNan(b)) return nan;
    if (std.math.isInf(b) and @abs(a) == 1) return nan;
    return std.math.pow(f64, a, b);
}

/// One custom property of an element: its name as written, and the tokens
/// of its value as the cascade left it, or null when that depends on where
/// the element sits, which a caller compiling a sheet alone cannot know.
pub const Custom = struct {
    name: []const u8,
    value: ?[]const Token,
};

/// Puts the computed value of a custom property in the place of each
/// `var()` (css-variables-1 §using-variables), by "substitute arbitrary
/// substitution functions" of css-values-5 §substitution, the value of the
/// branch that holds in the place of each `if()` (§if), and that of the
/// environment variable in the place of each `env()` (css-env-1
/// §env-function). A custom property whose value takes part in a cycle is
/// guaranteed-invalid, found by guarding the substitution contexts as
/// css-values-5 says, and so is a value longer than `buffer` holds, as
/// §long-substitution allows, and one that nests deeper than a sheet may.
///
/// Each custom property's computed value is kept once found, so a chain of
/// references costs its length and not its count of paths. A failed
/// substitution leaves tokens behind in `buffer` that nothing refers to.
pub const Substitution = struct {
    source: []const u8,
    /// The element's custom properties. Of two of a name, the later wins.
    properties: []const Custom,
    /// Whether no two of the properties have one name, however each is written.
    has_unique_names: bool = false,
    /// One for each property, all `.{}`, which the substitution fills.
    memo: []Memo,
    buffer: []Token,
    /// Whether each `media()` and `supports()` test of `if()` holds, which
    /// only the window and what zui supports decide, sorted by where each
    /// is written. A test it does not hold is false.
    tests: []const Test = &.{},
    /// The same for the tests of the values written past the sheet's
    /// source, such as a custom property an app declared, which the
    /// window's customs read when they keep each value.
    declared_tests: []const Test = &.{},
    /// Whose registrations give the values of a `style()` test their syntax
    /// and a property that `properties` lack its initial value, and whose text
    /// holds what an `env()` gives. With none, the tokens are compared, and an
    /// `env()` waits.
    customs: ?*const Customs = null,
    len: u32 = 0,
    stack: [max_stack]u16 = undefined,
    depth: u16 = 0,
    /// How many functions the value being replaced stands in, those of the
    /// properties on `stack` among them.
    nesting: u16 = 0,

    pub const Memo = struct {
        state: State = .unvisited,
        start: u32 = 0,
        len: u32 = 0,
        /// The property took part in a cycle, so its value is
        /// guaranteed-invalid whatever its substitution returns.
        cyclic: bool = false,

        pub const State = enum(u3) { unvisited, visiting, done, invalid, context };
    };

    pub const Result = union(enum) {
        /// The value with every `var()`, `if()` and `env()` replaced, in
        /// `buffer`.
        tokens: []const Token,
        /// The guaranteed-invalid value, which makes a property invalid at
        /// computed-value time.
        invalid,
        /// The value depends on a custom property that `properties` does
        /// not know, or on an environment variable whose value no text holds.
        context,
    };

    /// References deeper than this make the value invalid, and so do functions
    /// in each other.
    const max_stack = 256;
    /// `var()` in one value at most.
    const max_references = 64;

    /// Substitutes every `var()`, `if()` and `env()` in `tokens`, a
    /// property's value.
    pub fn substitute(s: *Substitution, tokens: []const Token) Result {
        return s.resultOf(s.expand(tokens));
    }

    /// The computed value of the custom property `name`, or what keeps it
    /// from having one.
    pub fn computed(s: *Substitution, name: []const u8) Result {
        return s.resultOf(s.property(name));
    }

    inline fn resultOf(s: *const Substitution, found: Error!Range) Result {
        const range = found catch |err| return switch (err) {
            error.Invalid => .invalid,
            error.Context => .context,
        };
        const tokens = s.buffer[range.start..][0..range.len];
        // Values that nest little may nest deep in each other.
        if (tokens.len > Brackets.max_depth and Brackets.nestTooDeep(tokens)) return .invalid;
        return .{ .tokens = tokens };
    }

    const Range = struct { start: u32, len: u32 };
    const Error = error{ Invalid, Context };

    /// The tokens with each `var()`, `if()` and `env()` that no other holds
    /// replaced, written to the end of `buffer` in one run after everything
    /// they need, so that the run has no holes.
    fn expand(s: *Substitution, tokens: []const Token) Error!Range {
        const Replacement = struct { start: usize, end: usize, range: Range };
        var replacements: [max_references]Replacement = undefined;
        var count: usize = 0;
        var failure: ?Error = null;
        var i: usize = 0;
        while (i < tokens.len) : (i += 1) {
            const token = tokens[i];
            if (token.tag != .function) continue;
            const function = substitutionOf(token.loc.slice(s.source)) orelse continue;
            const end = closing(tokens, i);
            const arguments = tokens[i + 1 .. end];
            const replaced = switch (function) {
                .@"var" => s.replaceVar(arguments),
                .@"if", .attr, .env => s.replaceOther(function, arguments),
            };
            const range = replaced catch |err| {
                // The guaranteed-invalid value wins over a value unknown here.
                if (err == error.Invalid or failure == null) failure = err;
                i = end;
                continue;
            };
            if (count == max_references) return error.Invalid;
            replacements[count] = .{ .start = i, .end = end + 1, .range = range };
            count += 1;
            i = end;
        }
        if (failure) |err| return err;
        const start = s.len;
        var from: usize = 0;
        for (replacements[0..count]) |replacement| {
            try s.append(tokens[from..replacement.start]);
            try s.appendRange(replacement.range);
            from = replacement.end;
        }
        try s.append(tokens[from..]);
        return .{ .start = start, .len = s.len - start };
    }

    /// `expand` for what stands in the arguments of a function.
    fn expandInside(s: *Substitution, tokens: []const Token) Error!Range {
        if (s.nesting == max_stack) return error.Invalid;
        s.nesting += 1;
        defer s.nesting -= 1;
        return s.expand(tokens);
    }

    /// Replaces a function that is no `var()`, given its arguments. Out of
    /// line, since few values hold one.
    noinline fn replaceOther(s: *Substitution, function: SubstitutionFunction, arguments: []const Token) Error!Range {
        return switch (function) {
            .@"var" => unreachable,
            .@"if" => s.replaceIf(arguments),
            .env => s.replaceEnv(arguments),
            .attr => error.Context,
        };
    }

    /// "Replace a var() function", given its arguments: the name, and the
    /// fallback after the first comma. Whether each is a `freeForm` was asked
    /// when the value was parsed, so only one in braces is read for it here.
    fn replaceVar(s: *Substitution, arguments: []const Token) Error!Range {
        var comma: ?usize = null;
        var depth: usize = 0;
        var is_braced = false;
        for (arguments, 0..) |token, i| switch (token.tag) {
            .function, .l_paren, .l_bracket => depth += 1,
            .l_brace => {
                is_braced = true;
                depth += 1;
            },
            .r_paren, .r_bracket, .r_brace => depth -|= 1,
            .comma => if (depth == 0) {
                comma = i;
                break;
            },
            else => {},
        };
        const first = arguments[0 .. comma orelse arguments.len];
        const failure: Error = failed: {
            // Fast path. Most names are one token, which holds no function.
            const named = if (first.len == 1) first else named: {
                const range = s.expandInside(if (is_braced) freeForm(first) orelse return error.Invalid else first) catch |err| break :failed err;
                break :named s.buffer[range.start..][0..range.len];
            };
            // Anything but a name, `--` among it, refers to the
            // guaranteed-invalid value, which the fallback stands in for.
            const name = customName(named, s.source) orelse break :failed error.Invalid;
            if (s.property(name)) |range| return range else |err| break :failed err;
        };
        if (failure == error.Context) return failure;
        return s.expandInside(fallbackOf(arguments[(comma orelse return failure) + 1 ..]));
    }

    /// "Substitute an env()" (css-env-1 §env-function), given its arguments:
    /// the value of the environment variable that the first one names, or
    /// the fallback after the first comma. Every variable zui knows is a
    /// scalar, so an index after the name is of none.
    fn replaceEnv(s: *Substitution, arguments: []const Token) Error!Range {
        const comma = atTop(arguments, .comma);
        const first = freeForm(arguments[0 .. comma orelse arguments.len]) orelse return error.Invalid;
        const is_known = if (s.expandInside(first)) |range| isSafeAreaInset(s.buffer[range.start..][0..range.len], s.source) else |err| switch (err) {
            error.Invalid => false,
            error.Context => return err,
        };
        if (!is_known) return if (comma) |c| s.expandInside(fallbackOf(arguments[c + 1 ..])) else error.Invalid;
        const value = (s.customs orelse return error.Context).zeroLength() orelse return error.Context;
        const start = s.len;
        try s.append(&.{value});
        return .{ .start = start, .len = 1 };
    }

    fn fallbackOf(argument: []const Token) []const Token {
        const all = trimmed(argument);
        return if (all.len != 0 and all[0].tag == .l_brace) freeForm(all) orelse &.{} else all;
    }

    /// "Replace an if() function" (§if), given its arguments: the value of
    /// the first branch whose condition holds, with what it holds
    /// substituted, or nothing when none holds. A branch's condition is
    /// substituted and read only once those before it did not hold, so a
    /// branch not taken reads no custom property. A condition that does not
    /// read as an `<if-condition>` makes the function guaranteed-invalid.
    fn replaceIf(s: *Substitution, arguments: []const Token) Error!Range {
        var rest = arguments;
        while (trimmed(rest).len != 0) {
            const end = atTop(rest, .semicolon) orelse rest.len;
            const branch = rest[0..end];
            rest = rest[@min(end + 1, rest.len)..];
            const colon = atTop(branch, .colon) orelse return error.Invalid;
            const condition = try s.expandInside(branch[0..colon]);
            const truth = try s.ifCondition(s.buffer[condition.start..][0..condition.len]);
            if (truth == .true) return s.expandInside(trimmed(branch[colon + 1 ..]));
        }
        return .{ .start = s.len, .len = 0 };
    }

    /// The truth of `tokens`, a substituted `<if-condition>`: `else`, or a
    /// `<boolean-expr[ <if-test> ]>` of §boolean-expr, whose unknown truth
    /// is false.
    fn ifCondition(s: *Substitution, tokens: []const Token) Error!Truth {
        const condition = trimmed(tokens);
        if (condition.len == 1 and condition[0].tag == .ident and tokenizer.eqlKeyword(condition[0].loc.slice(s.source), "else")) return .true;
        var reader: Condition = .{ .s = s, .tokens = condition, .grammar = .if_test };
        const truth = try reader.expression() orelse return error.Invalid;
        return if (reader.isAtEnd()) truth else error.Invalid;
    }

    /// The truth of the `<style-query>` of a `style()` test inside `if()`
    /// (css-conditional-5 §style-container), which asks of the element's own
    /// custom properties. One that does not read as a query is a
    /// `<general-enclosed>`, whose truth is unknown.
    fn styleQuery(s: *Substitution, tokens: []const Token) Error!Truth {
        if (try s.styleFeature(tokens)) |truth| return truth;
        var reader: Condition = .{ .s = s, .tokens = trimmed(tokens), .grammar = .style_feature };
        const truth = try reader.expression() orelse return .unknown;
        return if (reader.isAtEnd()) truth else .unknown;
    }

    /// The truth of `tokens` as a `<style-feature>`: `--name`, true where
    /// the custom property has a value, or `--name: value`, true where its
    /// computed value is the value. A feature of a property that is not
    /// custom is unknown, and null says the tokens are no feature.
    fn styleFeature(s: *Substitution, tokens: []const Token) Error!?Truth {
        const feature = trimmed(tokens);
        if (feature.len == 0 or feature[0].tag != .ident) return null;
        const after = trimmed(feature[1..]);
        if (after.len != 0 and after[0].tag != .colon) return null;
        const name = customName(feature[0..1], s.source) orelse return .unknown;
        const wanted: ?[]const Token = if (after.len == 0) null else trimmed(after[1..]);
        const held: ?[]const Token = if (s.property(name)) |range| s.buffer[range.start..][0..range.len] else |err| switch (err) {
            // The guaranteed-invalid value, the initial value of a custom
            // property that is not registered.
            error.Invalid => null,
            error.Context => return err,
        };
        if (s.customs) |customs| return .of(customs.answersStyle(s.source, name, held, wanted));
        const value = held orelse return .false;
        return .of(if (wanted) |asked| eqlTokens(s.source, value, asked) else true);
    }

    /// Whether the `media()` or `supports()` test whose function token
    /// starts at `at` in the source holds.
    fn holds(s: *const Substitution, at: usize) bool {
        const found = std.sort.binarySearch(Test, s.tests, at, Test.order) orelse {
            const declared = std.sort.binarySearch(Test, s.declared_tests, at, Test.order) orelse return false;
            return s.declared_tests[declared].is_true;
        };
        return s.tests[found].is_true;
    }

    /// The computed value of a custom property: its value with each
    /// `var()` substituted, guarded against cycles.
    fn property(s: *Substitution, name: []const u8) Error!Range {
        const index = s.find(name) orelse return s.initialOf(name);
        const tokens = s.properties[index].value orelse return error.Context;
        const memo = &s.memo[index];
        switch (memo.state) {
            .done => return .{ .start = memo.start, .len = memo.len },
            .invalid => return error.Invalid,
            .context => return error.Context,
            .visiting => {
                // Guarding a context already on the stack marks every one
                // from it to the top as cyclic.
                var level = s.depth;
                while (level > 0) {
                    level -= 1;
                    s.memo[s.stack[level]].cyclic = true;
                    if (s.stack[level] == index) break;
                }
                return error.Invalid;
            },
            .unvisited => {},
        }
        if (s.depth == max_stack) return error.Invalid;
        memo.state = .visiting;
        s.stack[s.depth] = @intCast(index);
        s.depth += 1;
        const result = s.expand(trimmed(tokens));
        s.depth -= 1;
        if (memo.cyclic) {
            memo.state = .invalid;
            return error.Invalid;
        }
        const range = result catch |err| {
            memo.state = if (err == error.Invalid) .invalid else .context;
            return err;
        };
        memo.* = .{ .state = .done, .start = range.start, .len = range.len };
        return range;
    }

    /// The initial value of the registered property `name`, which holds nothing
    /// to substitute.
    noinline fn initialOf(s: *Substitution, name: []const u8) Error!Range {
        const customs = s.customs orelse return error.Invalid;
        const registration = customs.registrationOf(name) orelse return error.Invalid;
        const start = s.len;
        try s.append(customs.tokensOf(registration.initial orelse return error.Invalid));
        return .{ .start = start, .len = s.len - start };
    }

    /// The last property of `name`, compared code point by code point, as
    /// custom property names are (css-variables-1 §defining-variables).
    fn find(s: *const Substitution, name: []const u8) ?usize {
        if (s.has_unique_names) for (s.properties, 0..) |candidate, index| {
            if (std.mem.eql(u8, candidate.name, name)) return index;
        };
        var i = s.properties.len;
        while (i > 0) {
            i -= 1;
            if (eqlCustomName(s.properties[i].name, name)) return i;
        }
        return null;
    }

    fn append(s: *Substitution, tokens: []const Token) Error!void {
        if (s.len + tokens.len > s.buffer.len) return error.Invalid;
        @memcpy(s.buffer[s.len..][0..tokens.len], tokens);
        s.len += @intCast(tokens.len);
    }

    fn appendRange(s: *Substitution, range: Range) Error!void {
        if (s.len + range.len > s.buffer.len) return error.Invalid;
        for (0..range.len) |i| s.buffer[s.len + i] = s.buffer[range.start + i];
        s.len += range.len;
    }
};

/// A `media()` or `supports()` test of `if()` that a sheet holds: where
/// its function token starts in the sheet's source, and whether it holds.
pub const Test = struct {
    at: u32,
    is_true: bool,

    fn order(at: usize, item: Test) std.math.Order {
        return std.math.order(at, item.at);
    }
};

/// The arbitrary substitution functions of css-values-5 §substitution
/// that a value may hold. `Substitution` replaces all but `attr()`, which
/// the cascade has replaced where it knows the element.
const SubstitutionFunction = enum { @"var", @"if", attr, env };

/// Whether a function token `raw`, its name and `(`, opens a `var()`, an
/// `attr()` or an `env()`, whose arguments are a `<declaration-value>` and
/// another to fall back on.
pub fn takesFallback(raw: []const u8) bool {
    return switch (substitutionOf(raw) orelse return false) {
        .@"var", .attr, .env => true,
        .@"if" => false,
    };
}

/// The substitution function a function token `raw`, its name and `(`,
/// opens, or null for any other function.
fn substitutionOf(raw: []const u8) ?SubstitutionFunction {
    // Fast paths. Most of them are a `var()`, and most other functions start
    // with a letter that no substitution function does.
    if (raw.len == 4 and int32(raw[0..4]) == int32("var(")) return .@"var";
    return switch (raw[0]) {
        'A', 'a', 'E', 'e', 'I', 'i', 'V', 'v', '\\' => lookupSubstitution(raw),
        else => null,
    };
}

inline fn int32(array: *const [4]u8) u32 {
    return @bitCast(array.*);
}

noinline fn lookupSubstitution(raw: []const u8) ?SubstitutionFunction {
    const name = raw[0 .. raw.len - 1];
    if (std.mem.findScalar(u8, name, '\\') == null) return substitution_functions.get(name);
    if (tokenizer.eqlKeyword(name, "var")) return .@"var";
    if (tokenizer.eqlKeyword(name, "if")) return .@"if";
    if (tokenizer.eqlKeyword(name, "attr")) return .attr;
    if (tokenizer.eqlKeyword(name, "env")) return .env;
    return null;
}

const substitution_functions = std.StaticStringMapWithEql(SubstitutionFunction, std.static_string_map.eqlAsciiIgnoreCase).initEnum();

/// The words of the tests of `if()` (§if).
const IfTest = enum { style, media, supports };

const if_tests = std.StaticStringMapWithEql(IfTest, std.static_string_map.eqlAsciiIgnoreCase).initEnum();

/// Reads a `<boolean-expr[ T ]>` of css-values-5 §boolean-expr over tokens
/// that `Substitution` substituted: `not` before a group, or groups joined
/// all by `and` or all by `or`. A group is a test, a condition in
/// parentheses, or a `<general-enclosed>` of css-conditional-3, whose truth
/// is unknown. The tests are the `<if-test>` functions of §if, or the
/// `<style-feature>` in parentheses of a `<style-condition>`
/// (css-conditional-5 §style-container).
///
/// A recursive descent, as std/zig/Parse.zig is, that evaluates as it reads
/// with the three-valued `Truth`, since a condition here is read once.
const Condition = struct {
    s: *Substitution,
    tokens: []const Token,
    at: usize = 0,
    grammar: enum { if_test, style_feature },

    /// The truth of the expression that starts here, or null when no
    /// expression starts here.
    fn expression(c: *Condition) Error!?Truth {
        if (c.eatIdent("not")) return if (try c.group()) |truth| truth.negate() else null;
        var truth = try c.group() orelse return null;
        const joiner: enum { @"and", @"or" } = if (c.isIdent("and")) .@"and" else if (c.isIdent("or")) .@"or" else return truth;
        while (c.eatIdent(@tagName(joiner))) {
            const next = try c.group() orelse return null;
            truth = switch (joiner) {
                .@"and" => truth.andWith(next),
                .@"or" => truth.orWith(next),
            };
        }
        return truth;
    }

    fn group(c: *Condition) Error!?Truth {
        c.skip();
        if (c.at == c.tokens.len) return null;
        const token = c.tokens[c.at];
        if (token.tag != .function and token.tag != .l_paren) return null;
        const end = closing(c.tokens, c.at);
        const inside = c.tokens[c.at + 1 .. end];
        c.at = end + 1;
        if (token.tag == .function) {
            if (c.grammar != .if_test) return .unknown;
            const raw = token.loc.slice(c.s.source);
            return switch (if_tests.get(raw[0 .. raw.len - 1]) orelse return .unknown) {
                .style => try c.s.styleQuery(inside),
                .media, .supports => .of(c.s.holds(token.loc.start)),
            };
        }
        var nested: Condition = .{ .s = c.s, .tokens = inside, .grammar = c.grammar };
        if (try nested.expression()) |truth| if (nested.isAtEnd()) return truth;
        if (c.grammar == .style_feature) if (try c.s.styleFeature(inside)) |truth| return truth;
        return .unknown;
    }

    fn skip(c: *Condition) void {
        while (c.at < c.tokens.len and c.tokens[c.at].tag == .whitespace) c.at += 1;
    }

    fn isAtEnd(c: *Condition) bool {
        c.skip();
        return c.at == c.tokens.len;
    }

    fn isIdent(c: *Condition, word: []const u8) bool {
        c.skip();
        return c.at < c.tokens.len and c.tokens[c.at].tag == .ident and tokenizer.eqlKeyword(c.tokens[c.at].loc.slice(c.s.source), word);
    }

    fn eatIdent(c: *Condition, word: []const u8) bool {
        if (!c.isIdent(word)) return false;
        c.at += 1;
        return true;
    }

    const Error = Substitution.Error;
};

/// The index of the first `tag` in `tokens` outside every function and
/// block, or null.
pub fn atTop(tokens: []const Token, tag: Token.Tag) ?usize {
    var depth: usize = 0;
    for (tokens, 0..) |token, i| switch (token.tag) {
        .function, .l_paren, .l_bracket, .l_brace => depth += 1,
        .r_paren, .r_bracket, .r_brace => depth -|= 1,
        else => if (depth == 0 and token.tag == tag) return i,
    };
    return null;
}

/// Whether two values of tokens that point into `source` are the same,
/// a run of whitespace being the same as any other.
fn eqlTokens(source: []const u8, a: []const Token, b: []const Token) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| {
        if (x.tag != y.tag) return false;
        if (x.tag != .whitespace and !std.mem.eql(u8, x.loc.slice(source), y.loc.slice(source))) return false;
    }
    return true;
}

/// The index of the token that closes the function or block that opens at
/// `open`.
pub fn closing(tokens: []const Token, open: usize) usize {
    var depth: usize = 0;
    var i = open;
    while (i < tokens.len) : (i += 1) switch (tokens[i].tag) {
        .function, .l_paren, .l_bracket, .l_brace => depth += 1,
        .r_paren, .r_bracket, .r_brace => {
            depth -= 1;
            if (depth == 0) return i;
        },
        else => {},
    };
    return tokens.len - 1;
}

/// `tokens` without the whitespace around them.
pub fn trimmed(tokens: []const Token) []const Token {
    var start: usize = 0;
    var end = tokens.len;
    while (start < end and tokens[start].tag == .whitespace) start += 1;
    while (end > start and tokens[end - 1].tag == .whitespace) end -= 1;
    return tokens[start..end];
}

/// What an argument that takes any value holds, which may be nothing: the
/// contents of the `{}` block that is all of it, or all of it. Null for a
/// block beside something else (css-values-5 §component-function-commas).
pub fn freeForm(argument: []const Token) ?[]const Token {
    const all = trimmed(argument);
    if (all.len != 0 and all[0].tag == .l_brace) {
        return if (closing(all, 0) == all.len - 1) trimmed(all[1 .. all.len - 1]) else null;
    }
    var i: usize = 0;
    while (i < all.len) : (i += 1) switch (all[i].tag) {
        .l_brace => return null,
        .function, .l_paren, .l_bracket => i = closing(all, i),
        else => {},
    };
    return all;
}

/// The name a substituted first argument of `var()` gives: one ident that
/// starts with two dashes and is not `--` alone, as `<custom-property-name>`
/// is, or null.
fn customName(tokens: []const Token, source: []const u8) ?[]const u8 {
    const t = trimmed(tokens);
    if (t.len != 1 or t[0].tag != .ident) return null;
    const raw = t[0].loc.slice(source);
    var it: tokenizer.CodePoints = .{ .raw = raw };
    if (it.next() != '-' or it.next() != '-') return null;
    if (it.next() == null) return null;
    return raw;
}

/// Whether a substituted first argument of `env()` names one of the
/// `safe-area-inset-*` variables and no index (css-env-1 §safe-area-insets).
/// A window has no cutout, so each is 0px.
fn isSafeAreaInset(tokens: []const Token, source: []const u8) bool {
    const t = trimmed(tokens);
    if (t.len != 1 or t[0].tag != .ident) return false;
    for ([_][]const u8{ "safe-area-inset-top", "safe-area-inset-right", "safe-area-inset-bottom", "safe-area-inset-left" }) |name| {
        if (eqlCustomName(t[0].loc.slice(source), name)) return true;
    }
    return false;
}

/// Whether two custom property names as written are identical once their
/// escapes are decoded, which neither is when their bytes are the same or
/// neither holds an escape, a NUL or a byte past ASCII.
pub fn eqlCustomName(a: []const u8, b: []const u8) bool {
    if (std.mem.eql(u8, a, b)) return true;
    if (isPlainName(a) and isPlainName(b)) return false;
    var ia: tokenizer.CodePoints = .{ .raw = a };
    var ib: tokenizer.CodePoints = .{ .raw = b };
    while (true) {
        const ca = ia.next();
        if (ca != ib.next()) return false;
        if (ca == null) return true;
    }
}

fn isPlainName(name: []const u8) bool {
    for (name) |c| {
        if (c == '\\' or c == 0 or c >= 0x80) return false;
    }
    return true;
}

/// Whether a value's tokens hold a `var()`, an `if()`, an `attr()` or an
/// `env()`, an arbitrary substitution function, which makes its grammar valid
/// at parse time whatever it is (css-values-5 §resolve-property).
pub fn hasVar(tokens: []const Token, source: []const u8) bool {
    for (tokens) |token| {
        if (token.tag == .function and substitutionOf(token.loc.slice(source)) != null) return true;
    }
    return false;
}

/// A test of `if()` that only the window and what zui supports decide,
/// which `tests` of a `Substitution` hold.
pub const WindowTest = enum { media, supports };

/// The window test that `raw`, the text of a function token, opens, or
/// null for any other function.
pub fn windowTestOf(raw: []const u8) ?WindowTest {
    return switch (if_tests.get(raw[0 .. raw.len - 1]) orelse return null) {
        .style => null,
        .media => .media,
        .supports => .supports,
    };
}

/// The tokens of `source` without its end.
fn tokenize(source: [:0]const u8, buffer: []Token) []const Token {
    var t: tokenizer.Tokenizer = .init(source);
    var len: usize = 0;
    while (true) {
        const token = t.next();
        if (token.tag == .eof) break;
        buffer[len] = token;
        len += 1;
    }
    return buffer[0..len];
}

/// Parses all of `source` as one value, or returns null.
fn testParse(source: [:0]const u8, accepts: Accepts, table: *Table) ?Value {
    var buffer: [256]Token = undefined;
    var reader: Reader = .{ .tokens = tokenize(source, &buffer), .source = source };
    const value = parse(&reader, accepts, table) orelse return null;
    if (!reader.isEnd()) return null;
    return value;
}

fn expectNumeric(expected: f64, unit: Unit, source: [:0]const u8, accepts: Accepts) !void {
    var nodes: [64]Node = undefined;
    var table: Table = .{ .nodes = &nodes };
    const value = testParse(source, accepts, &table) orelse {
        std.debug.print("'{s}' did not parse\n", .{source});
        return error.TestUnexpectedResult;
    };
    if (value != .numeric) {
        std.debug.print("'{s}' kept a calculation\n", .{source});
        return error.TestUnexpectedResult;
    }
    try std.testing.expectEqual(unit, value.numeric.unit);
    try std.testing.expectApproxEqAbs(expected, value.numeric.value, 1e-9 * @max(1, @abs(expected)));
}

fn expectInvalid(source: [:0]const u8, accepts: Accepts) !void {
    var nodes: [64]Node = undefined;
    var table: Table = .{ .nodes = &nodes };
    if (testParse(source, accepts, &table)) |_| {
        std.debug.print("'{s}' parsed\n", .{source});
        return error.TestUnexpectedResult;
    }
}

/// Parses `source`, which keeps a calculation, and resolves it in `context`.
fn expectResolved(expected: f64, unit: Unit, source: [:0]const u8, accepts: Accepts, context: Context) !void {
    var nodes: [64]Node = undefined;
    var table: Table = .{ .nodes = &nodes };
    const value = testParse(source, accepts, &table) orelse return error.TestUnexpectedResult;
    const resolved = value.resolve(table.nodes[0..table.len], context, accepts) orelse {
        std.debug.print("'{s}' did not resolve\n", .{source});
        return error.TestUnexpectedResult;
    };
    try std.testing.expectEqual(unit, resolved.unit);
    try std.testing.expectApproxEqAbs(expected, resolved.value, 1e-9 * @max(1, @abs(expected)));
}

test "absolute lengths follow the table of §absolute-lengths" {
    const one_inch = [_][:0]const u8{ "1in", "96px", "2.54cm", "25.4mm", "101.6Q", "72pt", "6pc", "1IN", "1\\69n" };
    for (one_inch) |source| try expectNumeric(96, .px, source, .length);
    try expectNumeric(0, .px, "0", .length);
    try expectInvalid("1", .length);
    try expectInvalid("1em2", .length);
    try expectInvalid("1px", .angle);
}

test "a length past the longest is as long as that (§numeric-ranges)" {
    for ([_][:0]const u8{ "99999999999px", "1e30in", "calc(infinity * 1px)", "calc(1e10px * 2)" }) |source| {
        try expectNumeric(Numeric.longest, .px, source, .length);
    }
    try expectNumeric(-Numeric.longest, .px, "-1e10px", .length);
    try std.testing.expectEqual(Numeric.init(-Numeric.longest, .px), Numeric.init(-1e12, .em).resolve(.{ .font = .{ .size = 16 } }));
}

test "angles, times, frequencies, resolutions and flex follow §other-units" {
    for ([_][:0]const u8{ "90deg", "100grad", "0.25turn" }) |source| try expectNumeric(90, .deg, source, .angle);
    try expectNumeric(std.math.pi / 2.0 * 180.0 / std.math.pi, .deg, "1.5707963267948966rad", .angle);
    try expectNumeric(0.25, .s, "250ms", .time);
    try expectNumeric(6000, .hz, "6kHz", .{ .dimension = .frequency });
    try expectNumeric(2, .dppx, "192dpi", .resolution);
    try expectNumeric(1, .dppx, "1x", .resolution);
    try expectNumeric(1, .dppx, "37.79527559055118dpcm", .resolution);
    try expectInvalid("-1dppx", .resolution);
    try expectNumeric(2, .fr, "2fr", .flex);
}

test "relative lengths keep their unit until the context resolves them" {
    try expectNumeric(1.5, .em, "1.5em", .length);
    try expectNumeric(50, .vw, "50vw", .length);
    try expectNumeric(10, .cqi, "10cqi", .length);
    const context: Context = .{
        .font = .{ .size = 20, .x_height = 9, .cap_height = 14, .zero_advance = 11, .water_advance = 20, .line_height = 30 },
        .root = .fallback(16, 12, 24),
        .viewport = .{ .small = .{ .width = 400, .height = 600 }, .large = .{ .width = 400, .height = 700 }, .dynamic = .{ .width = 400, .height = 650 } },
    };
    const cases = [_]struct { Unit, f64 }{
        .{ .em, 20 },  .{ .ex, 9 },  .{ .cap, 14 },  .{ .ch, 11 },   .{ .ic, 20 },   .{ .lh, 30 },
        .{ .rem, 16 }, .{ .rex, 8 }, .{ .rcap, 12 }, .{ .rch, 8 },   .{ .ric, 16 },  .{ .rlh, 24 },
        .{ .vw, 4 },   .{ .vh, 7 },  .{ .vi, 4 },    .{ .vb, 7 },    .{ .vmin, 4 },  .{ .vmax, 7 },
        .{ .svh, 6 },  .{ .lvh, 7 }, .{ .dvh, 6.5 }, .{ .svmax, 6 }, .{ .dvmin, 4 }, .{ .lvb, 7 },
        .{ .cqw, 4 },  .{ .cqh, 6 }, .{ .cqmin, 4 }, .{ .cqmax, 6 }, .{ .cqi, 4 },   .{ .cqb, 6 },
    };
    for (cases) |case| {
        const resolved = Numeric.init(1, case[0]).resolve(context).?;
        try std.testing.expectEqual(Unit.px, resolved.unit);
        try std.testing.expectApproxEqAbs(case[1], resolved.value, 1e-12);
    }
    // A query container, when there is one, sizes the container units.
    var inside = context;
    inside.container = .{ .width = 300, .height = 100 };
    try std.testing.expectEqual(Numeric.init(30, .px), Numeric.init(10, .cqw).resolve(inside).?);
    try std.testing.expectEqual(null, Numeric.init(1, .em).resolve(.{}));
    try std.testing.expectEqual(Stage.restyle, Unit.rem.stage());
    try std.testing.expectEqual(Stage.layout, Unit.cqw.stage());
    try std.testing.expectEqual(Stage.parse, Unit.pc.stage());
}

test "types add and multiply as CSS Typed OM says" {
    const length = Type.of(.px);
    const time = Type.of(.s);
    try std.testing.expectEqual(null, length.add(time));
    try std.testing.expectEqual(length, length.add(length).?);
    // `1px * 1em` is a length squared, and `1px / 1px` a number.
    const squared = length.multiply(length).?;
    try std.testing.expectEqual(2, squared.powers[@backingInt(BaseType.length)]);
    try std.testing.expect(length.multiply(length.invert()).?.isNumber());
    // A percentage that resolves to a length adds to one.
    const percent: Type = .{ .powers = Type.of(.percent).powers };
    const sum = length.add(percent).?;
    try std.testing.expectEqual(BaseType.length, sum.hint.?);
    try std.testing.expectEqual(Unit.px, sum.match(.length_percentage).?);
    try std.testing.expectEqual(null, sum.match(.length));
}

test "calc() follows the precedence and examples of §calc-func" {
    try expectNumeric(14, .number, "calc(2 + 3 * 4)", .number);
    try expectNumeric(20, .number, "calc((2 + 3) * 4)", .number);
    try expectNumeric(20, .number, "calc(calc(2 + 3) * 4)", .number);
    try expectNumeric(35.5, .px, "calc(2pc + 3pt * 0.125 * 4 + 1.5px - 8px + .5in / 6)", .length);
    try expectNumeric(32, .px, "calc(2pc)", .length);
    try expectNumeric(-1, .px, "calc(1px - 2px)", .length);
    try expectNumeric(0.5, .number, "calc(1px / 2px)", .number);
    try expectNumeric(5, .px, "calc(10px/2)", .length);
    try expectNumeric(5, .px, "CALC(10px*.5)", .length);
}

test "+ and - need whitespace around them" {
    try expectInvalid("calc(1px+2px)", .length);
    try expectInvalid("calc(1px -2px)", .length);
    try expectInvalid("calc(1px- 2px)", .length);
    try expectInvalid("calc((1px)- 2px)", .length);
    try expectInvalid("calc(1px -(2px))", .length);
    try expectNumeric(3, .px, "calc( 1px + 2px )", .length);
    try expectNumeric(-1, .px, "calc((1px) - (2px))", .length);
}

test "type checking follows §calc-type-checking" {
    try expectInvalid("calc(5px - 5px + 10s)", .length);
    try expectInvalid("calc(0 * 5px + 10s)", .length);
    try expectInvalid("calc(.25 + 25%)", .number_percentage);
    try expectNumeric(100.0 / 3.0, .percent, "calc(100% / 3)", .number_percentage);
    try expectInvalid("calc(0 + 5px)", .length);
    try expectInvalid("calc(1px * 1em)", .length);
    try expectInvalid("calc(5px)", .number);
    try expectInvalid("calc(10%)", .length);
    try expectNumeric(2, .number, "calc(5px / 2.5px)", .{ .numbers = true, .integer = true });
    try expectNumeric(3, .number, "calc(2.5)", .{ .numbers = true, .integer = true });
    try expectNumeric(-2, .number, "calc(-2.5)", .{ .numbers = true, .integer = true });
    try expectInvalid("2.5", .{ .numbers = true, .integer = true });
    // The hue of a color takes a number or an angle.
    try expectNumeric(90, .deg, "calc(0.25turn)", .hue);
    try expectNumeric(90, .number, "calc(45 * 2)", .hue);
}

test "math functions clamp to the range of where they are used" {
    try expectNumeric(0, .px, "calc(5px - 10px)", Accepts.length.nonNegative());
    try expectNumeric(0, .px, "calc(-5px)", Accepts.length.nonNegative());
    try expectInvalid("-5px", Accepts.length.nonNegative());
    try expectNumeric(Numeric.longest, .px, "calc(infinity * 1px)", .length);
    try expectNumeric(-Numeric.longest, .px, "calc(-infinity * 1px)", .length);
    try expectNumeric(0, .number, "calc(NaN)", .number);
    try expectNumeric(0, .number, "calc(InFiNiTy - infinity)", .number);
}

test "signed zeros and infinities stay inside a calculation (§calc-ieee)" {
    try expectNumeric(0, .number, "calc(-5 * 0)", .number);
    try std.testing.expect(!std.math.signbit(@as(f64, 0)));
    try expectNumeric(-std.math.floatMax(f32), .number, "calc(1 / calc(-5 * 0))", .number);
    try expectNumeric(-std.math.floatMax(f32), .number, "calc(1 / (-5 * 0))", .number);
    try expectNumeric(std.math.floatMax(f32), .number, "calc(1 / 0)", .number);
    try expectNumeric(0, .number, "calc(0 / 0)", .number);
    // Of any basis, a percentage of NaN is zero.
    try expectNumeric(0, .percent, "calc(infinity * 0%)", .length_percentage);
    try expectNumeric(1e9, .percent, "calc(infinity * 1%)", .length_percentage);
    try expectNumeric(0, .percent, "calc(infinity * -1%)", Accepts.length_percentage.nonNegative());
}

test "NaN takes a function over beside a percentage too (§calc-ieee)" {
    for ([_][:0]const u8{ "min(50%, NaN * 1px)", "max(NaN * 1px, 50%)", "clamp(10px, 50%, NaN * 1px)", "calc(min(50%, NaN * 1px) + 10px)" }) |source| {
        var nodes: [8]Node = undefined;
        var table: Table = .{ .nodes = &nodes };
        const calculation = testParse(source, .length_percentage, &table).?.calc;
        try std.testing.expectEqual(0, inLayout(calculation.nodes(&nodes), 200, 0));
    }
}

test "min(), max() and clamp() follow §comp-func" {
    try expectNumeric(2, .px, "min(2px, 3px, 1in)", .length);
    try expectNumeric(96, .px, "max(2px, 3px, 1in)", .length);
    try expectNumeric(100, .px, "clamp(100px, 70px, 50px)", .length);
    try expectNumeric(60, .px, "clamp(50px, 60px, 100px)", .length);
    try expectNumeric(50, .px, "clamp(50px, 40px, none)", .length);
    try expectNumeric(40, .px, "clamp(none, 40px, 50px)", .length);
    try expectNumeric(40, .px, "clamp(none, 40px, none)", .length);
    try expectInvalid("clamp(1px, 2px)", .length);
    try expectInvalid("min(1px, 2s)", .length);
    const context: Context = .{ .viewport = .init(.{ .width = 400, .height = 200 }) };
    try expectResolved(30, .px, "max(10 * (1vw + 1vh) / 2, 12px)", .length, context);
    try expectResolved(12, .px, "clamp(12px, 10 * (1vw + 1vh) / 2, 100px)", .length, .{ .viewport = .init(.{ .width = 100, .height = 100 }) });
}

test "progress() is how far a value is between two others (css-values-5 §progress)" {
    try expectNumeric(0.25, .number, "progress(25px, 0px, 100px)", .number);
    try expectNumeric(0.4, .number, "progress(50em, 10em, 110em)", .number);
    try expectNumeric(15, .px, "calc(10px + 20px * progress(3, 2, 6))", .length);
    try expectNumeric(0.5, .number, "progress(abs(5%), 0%, hypot(6%, 8%))", .number_percentage);
    // It stays between 0 and 1 unless it says otherwise.
    try expectNumeric(1, .number, "progress(300px, 0px, 100px)", .number);
    try expectNumeric(0, .number, "progress(-1px, 0px, 100px)", .number);
    try expectNumeric(3, .number, "progress(no-clamp 300px, 0px, 100px)", .number);
    try expectNumeric(-0.8, .number, "progress(no-clamp 10em, 50em, 100em)", .number);
    // From a value to the same one.
    try expectNumeric(0, .number, "progress(3px, 2px, 2px)", .number);
    try expectNumeric(0, .number, "progress(no-clamp 2px, 2px, 2px)", .number);
    try expectNumeric(-std.math.floatMax(f32), .number, "progress(no-clamp 1px, 2px, 2px)", .number);
    try expectNumeric(std.math.floatMax(f32), .number, "progress(no-clamp 3px, 2px, 2px)", .number);
    try expectResolved(0.5, .number, "progress(10em, 0px, 20rem)", .number, .{ .font = .{ .size = 16 }, .root = .{ .size = 16 } });
    try expectResolved(5, .px, "calc(progress(50%, 0px, 100px) * 10px)", .length_percentage, .{ .percent_basis = 100 });
    for ([_][:0]const u8{ "progress()", "progress(1)", "progress(1, 0)", "progress(0, 1,)", "progress(1, 0, 1, 2)", "progress(no-clamp)", "progress(no-clamp, 1, 0, 1)", "progress(1 no-clamp, 0, 1)", "progress(5, 0deg, 8deg)", "progress(5%, 0px, 10px)", "progress(1px * 1px, 1px * 1px, 1px * 1px)" }) |source| try expectInvalid(source, .number);
}

test "round(), mod() and rem() follow the examples of §round-func" {
    try expectNumeric(3, .px, "mod(18px, 5px)", .length);
    try expectNumeric(-50, .deg, "mod(-140deg, -90deg)", .angle);
    try expectNumeric(3, .px, "rem(18px, 5px)", .length);
    try expectNumeric(-50, .deg, "rem(-140deg, -90deg)", .angle);
    try expectNumeric(2, .px, "mod(-18px, 5px)", .length);
    try expectNumeric(-3, .px, "rem(-18px, 5px)", .length);
    try expectNumeric(-40, .deg, "mod(140deg, -90deg)", .angle);
    try expectNumeric(50, .deg, "rem(140deg, -90deg)", .angle);
    try expectNumeric(150, .px, "round(140px, 50px)", .length);
    try expectNumeric(100, .px, "round(down, 140px, 50px)", .length);
    try expectNumeric(150, .px, "round(up, 101px, 50px)", .length);
    try expectNumeric(-100, .px, "round(to-zero, -140px, 50px)", .length);
    try expectNumeric(150, .px, "round(nearest, 125px, 50px)", .length);
    try expectNumeric(3, .number, "round(2.5)", .number);
    try expectNumeric(-2, .number, "round(-2.5)", .number);
    try expectInvalid("round(2.5px)", .length);
    // §round-infinities.
    try expectNumeric(0, .number, "round(1, 0)", .number);
    try expectNumeric(std.math.floatMax(f32), .number, "round(infinity, 5)", .number);
    try expectNumeric(std.math.floatMax(f32), .number, "round(up, 1, infinity)", .number);
    try expectNumeric(-std.math.floatMax(f32), .number, "round(down, -1, infinity)", .number);
    try expectNumeric(0, .number, "round(up, -1, infinity)", .number);
    try expectNumeric(0, .number, "mod(infinity, 2)", .number);
    try expectNumeric(-5, .number, "rem(-5, infinity)", .number);
    try expectNumeric(0, .number, "mod(-5, infinity)", .number);
    try expectNumeric(5, .number, "mod(5, infinity)", .number);
    // line-width rounds away from zero below one device pixel and toward it above.
    try expectResolved(1, .px, "round(line-width, 0.3px)", .length, .{ .device_pixel = 1 });
    try expectResolved(2, .px, "round(line-width, 2.7px)", .length, .{ .device_pixel = 1 });
    try expectResolved(1.5, .px, "round(line-width, 1.7px)", .length, .{ .device_pixel = 0.5 });
}

test "trigonometric functions follow §trig-funcs" {
    for ([_][:0]const u8{ "sin(45deg)", "sin(.125turn)", "sin(3.14159265358979 / 4)" }) |source| {
        try expectNumeric(@sqrt(0.5), .number, source, .number);
    }
    try expectNumeric(135, .deg, "atan2(1, -1)", .angle);
    try expectNumeric(-45, .deg, "atan2(-1, 1)", .angle);
    try expectNumeric(-45, .deg, "atan(1 / -1)", .angle);
    try expectNumeric(-45, .deg, "atan(-1 / 1)", .angle);
    try expectNumeric(90, .deg, "asin(1)", .angle);
    try expectNumeric(0, .deg, "acos(1)", .angle);
    try expectNumeric(0, .deg, "asin(2)", .angle);
    try expectNumeric(90, .deg, "atan(infinity)", .angle);
    try expectNumeric(std.math.floatMax(f32), .number, "tan(90deg)", .number);
    try expectNumeric(-std.math.floatMax(f32), .number, "tan(-90deg)", .number);
    try expectNumeric(180, .deg, "atan2(0, -1)", .angle);
    try expectNumeric(45, .deg, "atan2(infinity, infinity)", .angle);
    try expectNumeric(-135, .deg, "atan2(-infinity, -infinity)", .angle);
    try expectNumeric(-90, .deg, "atan2(-1px, 0px)", .angle);
    try expectInvalid("sin(1px)", .number);
    try expectInvalid("asin(1deg)", .angle);
    try expectInvalid("cos(30deg)", .angle);
}

test "exponential functions follow §exponent-funcs" {
    try expectNumeric(50, .px, "hypot(30px, 40px)", .length);
    try expectNumeric(2, .em, "hypot(2em)", .length);
    try expectNumeric(5.0625, .rem, "calc(1rem * pow(1.5, 4))", .length);
    try expectNumeric(2.0 / 3.0, .rem, "calc(1rem * pow(1.5, -1))", .length);
    try expectNumeric(3, .number, "log(1000, 10)", .number);
    try expectNumeric(1, .number, "log(e)", .number);
    try expectNumeric(std.math.e, .number, "exp(1)", .number);
    try expectNumeric(3, .number, "sqrt(9)", .number);
    try expectNumeric(0, .number, "sqrt(-1)", .number);
    try expectNumeric(30, .number, "calc(pow(pow(30px / 1px, 3), 1/3))", .number);
    try expectNumeric(std.math.pow(f64, std.math.e, std.math.pi) - std.math.pi, .number, "calc(pow(e, pi) - pi)", .number);
    try expectNumeric(std.math.e, .number, "min(pi, 5, e)", .number);
    try expectInvalid("pow(30px, 2)", .length);
    try expectInvalid("sqrt(4px)", .length);
    // NaN wins in every function, and 1 to an infinite power is NaN.
    try expectNumeric(0, .number, "pow(NaN, 0)", .number);
    try expectNumeric(0, .number, "pow(1, infinity)", .number);
    try expectNumeric(0, .number, "hypot(infinity, NaN)", .number);
    try expectNumeric(std.math.floatMax(f32), .number, "hypot(infinity, 1)", .number);
    try expectNumeric(-std.math.floatMax(f32), .number, "log(0)", .number);
    try expectNumeric(0, .number, "log(-1)", .number);
    try expectNumeric(0, .number, "log(2, 1)", .number);
}

test "abs() and sign() follow §sign-funcs" {
    try expectNumeric(5, .px, "abs(-5px)", .length);
    try expectNumeric(-1, .number, "sign(-5px)", .number);
    try expectNumeric(1, .number, "sign(2s)", .number);
    try expectNumeric(0, .number, "sign(0)", .number);
}

test "the sign of a length waits for what it is" {
    for ([_]struct { f32, f64 }{ .{ 16, 1 }, .{ 0, 0 } }) |case| {
        const context: Context = .{ .font = .fallback(case[0], case[0], case[0]) };
        try expectResolved(case[1], .number, "sign(2em)", .number, context);
        try expectResolved(-case[1], .number, "sign(-2em)", .number, context);
    }
}

test "a calculation that needs context keeps its tree, simplified" {
    // §calc-func: a third of the width, less two ems and two pixels.
    const context: Context = .{ .font = .fallback(16, 12, 20), .percent_basis = 600 };
    try expectResolved(166, .px, "calc(100% / 3 - 2 * 1em - 2 * 1px)", .length_percentage, context);
    // §calc-computed-value: 100% - 100% stays a percentage until layout.
    var nodes: [64]Node = undefined;
    var table: Table = .{ .nodes = &nodes };
    const value = testParse("calc(100% - 100% + 1px)", .length_percentage, &table) orelse return error.TestUnexpectedResult;
    try std.testing.expect(value == .calc);
    try std.testing.expectEqual(Node.Tag.sum, value.calc.nodes(table.nodes)[0].tag);
    try std.testing.expectEqual(null, value.resolve(table.nodes[0..table.len], .{}, .length_percentage));
    try std.testing.expectEqual(Numeric.init(1, .px), value.resolve(table.nodes[0..table.len], .{ .percent_basis = 500 }, .length_percentage).?);
    try expectNumeric(100.0 / 35.0, .vw, "calc(100vw / 35)", .length);
    // A negative one keeps its tree, so that its range clamps it once known.
    try expectResolved(0, .px, "calc(-1em)", Accepts.length.nonNegative(), context);
    var more: [8]Node = undefined;
    var more_table: Table = .{ .nodes = &more };
    const negative = testParse("calc(-1em)", Accepts.length.nonNegative(), &more_table).?;
    try std.testing.expectEqual(null, negative.resolve(more_table.nodes[0..more_table.len], .{}, Accepts.length.nonNegative()));
    try expectResolved(12, .px, "calc(0.5em + 0.25em)", Accepts.length.nonNegative(), context);
}

test "a calculation of areas over lengths is a length in layout (§calc-type-checking)" {
    var nodes: [32]Node = undefined;
    var table: Table = .{ .nodes = &nodes };
    const value = testParse("calc((1px * 1px - 2px * 3px) / 1px + 50%)", .length_percentage, &table) orelse return error.TestUnexpectedResult;
    var before: [32]Node = undefined;
    var before_table: Table = .{ .nodes = &before };
    const kept = beforeLayout(value, nodes[0..table.len], .{}, &before_table) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(95, inLayout(kept.nodes(&before), 200, 0));
}

test "a calculation parses alike at run time and in the compiler" {
    const sources = [_][:0]const u8{ "calc(1in - 2px)", "min(10px, 2pc)", "hypot(3px, 4px)", "round(up, 7.2px, 2px)", "atan2(1, 1)" };
    const at_compile_time = comptime results: {
        @setEvalBranchQuota(200_000);
        var results: [sources.len]Numeric = undefined;
        for (sources, &results) |source, *result| {
            var nodes: [16]Node = undefined;
            var table: Table = .{ .nodes = &nodes };
            const accepts: Accepts = if (std.mem.startsWith(u8, source, "atan2")) .angle else .length;
            result.* = testParse(source, accepts, &table).?.numeric;
        }
        break :results results;
    };
    for (sources, at_compile_time) |source, expected| {
        var nodes: [16]Node = undefined;
        var table: Table = .{ .nodes = &nodes };
        const accepts: Accepts = if (std.mem.startsWith(u8, source, "atan2")) .angle else .length;
        try std.testing.expectEqual(expected, testParse(source, accepts, &table).?.numeric);
    }
    try std.testing.expectEqual(Numeric.init(94, .px), at_compile_time[0]);
}

/// The declarations of `source`, `--name: value;` each, as custom
/// properties, with the value of the last, which is not custom.
const TestProperties = struct {
    tokens: [2048]Token = undefined,
    properties: [16]Custom = undefined,
    len: usize = 0,
    value: []const Token = &.{},

    fn init(t: *TestProperties, source: [:0]const u8) void {
        const all = tokenize(source, &t.tokens);
        var i: usize = 0;
        while (i < all.len) {
            while (i < all.len and all[i].tag == .whitespace) i += 1;
            if (i == all.len) break;
            const name = all[i].loc.slice(source);
            i += 2;
            const start = i;
            i = start + (atTop(all[start..], .semicolon) orelse (all.len - start));
            const value = trimmed(all[start..i]);
            i += 1;
            if (std.mem.startsWith(u8, name, "--")) {
                t.properties[t.len] = .{ .name = name, .value = value };
                t.len += 1;
            } else t.value = value;
        }
    }
};

/// The text of substituted tokens, with whitespace as one space.
fn joined(tokens: []const Token, source: []const u8, buffer: []u8) []const u8 {
    var len: usize = 0;
    for (tokens) |token| {
        const text = if (token.tag == .whitespace) " " else token.loc.slice(source);
        @memcpy(buffer[len..][0..text.len], text);
        len += text.len;
    }
    return buffer[0..len];
}

fn expectSubstituted(expected: []const u8, source: [:0]const u8) !void {
    var t: TestProperties = .{};
    t.init(source);
    var memo: [16]Substitution.Memo = @splat(.{});
    var buffer: [256]Token = undefined;
    var s: Substitution = .{ .source = source, .properties = t.properties[0..t.len], .memo = memo[0..t.len], .buffer = &buffer };
    const result = s.substitute(t.value);
    if (result != .tokens) {
        std.debug.print("'{s}' gave {t}\n", .{ source, result });
        return error.TestUnexpectedResult;
    }
    var text: [256]u8 = undefined;
    try std.testing.expectEqualStrings(expected, joined(result.tokens, source, &text));
}

fn expectSubstitution(expected: std.meta.Tag(Substitution.Result), source: [:0]const u8) !void {
    var t: TestProperties = .{};
    t.init(source);
    var memo: [16]Substitution.Memo = @splat(.{});
    var buffer: [256]Token = undefined;
    var s: Substitution = .{ .source = source, .properties = t.properties[0..t.len], .memo = memo[0..t.len], .buffer = &buffer };
    try std.testing.expectEqual(expected, std.meta.activeTag(s.substitute(t.value)));
}

test "var() substitutes as css-variables-1 §using-variables says" {
    try expectSubstituted("#06c", "--main-color: #06c; --accent-color: #006; color: var(--main-color);");
    try expectSubstituted("blue", "color: var(--header-color, blue);");
    try expectSubstituted("#080", "--text-color: #080; color: var(--text-color, black);");
    try expectSubstituted("", "color: var(--a,);");
    try expectSubstituted("red, blue", "color: var(--foo, red, blue);");
    try expectSubstituted("calc(10px * 2)", "--w: 10px; width: calc(var(--w) * 2);");
    // The function's name has no case and may hold escapes.
    try expectSubstituted("10px 10px 10px", "--w: 10px; margin: VAR(--w) Var(--w) v\\61r(--w);");
    try expectSubstituted("1px", "--w: 10px; width: \\76 ar(--none, 1px);");
    // An empty custom property is a value, not the guaranteed-invalid one.
    try expectSubstituted("a  b", "--empty:; content: a var(--empty) b;");
    // Names are compared exactly, and the later of two wins.
    try expectSubstituted("2", "--foo: 1; --FOO: 2; --foo: 3; width: var(--FOO);");
    try expectSubstituted("3", "--foo: 1; --FOO: 2; --foo: 3; width: var(--foo);");
    try expectSubstitution(.invalid, "width: var(--missing);");
    try expectSubstitution(.invalid, "width: var(foo);");
    try expectSubstitution(.invalid, "width: var(--);");
    try expectSubstituted("30px", "width: var(var(--missing), 30px);");
    // css-values-5 §substitution: tokens join as tokens, not as text.
    var t: TestProperties = .{};
    const source = "--gap: 20; margin-top: var(--gap)px;";
    t.init(source);
    var memo: [16]Substitution.Memo = @splat(.{});
    var buffer: [64]Token = undefined;
    var s: Substitution = .{ .source = source, .properties = t.properties[0..t.len], .memo = memo[0..t.len], .buffer = &buffer };
    const tokens = s.substitute(t.value).tokens;
    try std.testing.expectEqual(2, tokens.len);
    try std.testing.expectEqual(Token.Tag.number, tokens[0].tag);
    try std.testing.expectEqual(Token.Tag.ident, tokens[1].tag);
}

test "if() takes the value of the first branch whose condition holds (css-values-5 §if)" {
    try expectSubstituted("10px", "--x: 1; width: if(style(--x: 1): 10px; else: 20px);");
    try expectSubstituted("20px", "--x: 2; width: if(style(--x: 1): 10px; else: 20px);");
    try expectSubstituted("1px 2px 3px", "--x: 1; margin: 1px if(style(--x: 1): 2px) 3px;");
    try expectSubstituted("a", "--x: 1; content: if(style(--x: 1): a;);");
    // No branch holds: nothing, which a custom property may hold.
    try expectSubstituted("", "--x: 2; width: if(style(--x: 1): 10px);");
    // A condition joins tests with `not`, `and` and `or`, and a
    // `style()` query joins features in parentheses.
    try expectSubstituted("b", "--x: 1; content: if(not style(--x: 1): a; else: b);");
    try expectSubstituted("yes", "--x: 1; --y: 2; content: if(style(--x: 1) and style(--y: 2): yes; else: no);");
    try expectSubstituted("no", "--x: 1; --y: 3; content: if(style(--x: 1) and style(--y: 2): yes; else: no);");
    try expectSubstituted("yes", "--y: 3; content: if(style((--x: 1) or (--y: 3)): yes; else: no);");
    try expectSubstituted("yes", "--x: 1; content: if((style(--x: 2)) or (style(--x: 1)): yes);");
    // `style(--x)` holds where the property has a value.
    try expectSubstituted("set", "--x: 0; content: if(style(--x): set; else: unset);");
    try expectSubstituted("unset", "content: if(style(--x): set; else: unset);");
    // A condition and a value are substituted first.
    try expectSubstituted("4px", "--name: --x; --x: on; --w: 4px; width: if(style(var(--name): on): var(--w));");
    try expectSubstituted("on", "--x: on; --v: if(style(--x: on): on; else: off); content: var(--v);");
}

test "a test if() does not know is unknown, and a condition that does not read is invalid (css-values-5 §if)" {
    // A `<general-enclosed>` is unknown, which `not` leaves unknown and
    // `or` decides only with a test that holds.
    try expectSubstituted("b", "content: if(foo(bar): a; else: b);");
    try expectSubstituted("b", "content: if(not (unknown): a; else: b);");
    try expectSubstituted("a", "--x: 1; content: if((unknown) or style(--x: 1): a);");
    try expectSubstituted("b", "content: if(style(color: red): a; else: b);");
    try expectSubstitution(.invalid, "content: if(bogus: a);");
    try expectSubstitution(.invalid, "content: if(style(--x: 1) a);");
    try expectSubstitution(.invalid, "content: if(style(--x: 1) and style(--x: 2) or style(--x: 3): a);");
    // A branch after the one that holds is never read, so a cycle in it
    // breaks nothing, and a cycle through the function's own property
    // makes it invalid.
    try expectSubstituted("ok", "--x: 1; --c: var(--c); content: if(style(--x: 1): ok; style(--c: 1): no);");
    try expectSubstitution(.invalid, "--x: if(style(--x: 1): 2); width: var(--x);");
}

test "media() and supports() in if() hold where the window's tests say" {
    const source = "content: if(media(width > 600px): wide; supports(display: grid): grid; else: none);";
    const media = std.mem.find(u8, source, "media(").?;
    const supports = std.mem.find(u8, source, "supports(").?;
    var t: TestProperties = .{};
    t.init(source);
    var buffer: [64]Token = undefined;
    var text: [64]u8 = undefined;
    for ([_]struct { bool, bool, []const u8 }{ .{ true, true, "wide" }, .{ false, true, "grid" }, .{ false, false, "none" } }) |case| {
        const tests = [_]Test{ .{ .at = @intCast(media), .is_true = case[0] }, .{ .at = @intCast(supports), .is_true = case[1] } };
        var s: Substitution = .{ .source = source, .properties = &.{}, .memo = &.{}, .buffer = &buffer, .tests = &tests };
        const result = s.substitute(t.value);
        try std.testing.expectEqualStrings(case[2], joined(result.tokens, source, &text));
    }
    try std.testing.expect(hasVar(t.value, source));
    try std.testing.expectEqual(WindowTest.media, windowTestOf("MEDIA("));
    try std.testing.expectEqual(null, windowTestOf("style("));
}

test "env() falls back where it names no variable of zui's (css-env-1 §env-function)" {
    try expectSubstituted("50px", "width: env(unknown, 50px);");
    try expectSubstituted("50px", "width: ENV( unknown 0 1 , 50px );");
    try expectSubstituted("a, b", "content: env(unknown, a, b);");
    try expectSubstituted("a, b", "content: env(unknown, {a, b});");
    try expectSubstituted("", "content: env(unknown,);");
    try expectSubstituted("", "content: env(unknown, {});");
    // A scalar takes no index, and a name keeps its case.
    try expectSubstituted("50px", "width: env(safe-area-inset-top 0, 50px);");
    try expectSubstituted("50px", "width: env(SAFE-AREA-INSET-TOP, 50px);");
    // Both arguments are substituted first.
    try expectSubstituted("1px", "--a: 1px; width: env(unknown, var(--a));");
    try expectSubstituted("2px", "width: env(unknown, env(other, 2px));");
    try expectSubstituted("3px", "width: env(env(unknown), 3px);");
    try expectSubstituted("4px", "--a: env(unknown, 4px); width: var(--a);");
    try expectSubstituted("5px", "--a: env(unknown); width: var(--a, 5px);");
    for ([_][:0]const u8{ "width: env(unknown);", "width: env(10px);", "width: env(safe-area-inset-top 0);", "width: env(env(unknown));", "width: env(unknown, env(other));" }) |source| {
        try expectSubstitution(.invalid, source);
    }
    // No text holds what a variable gives, so the value waits.
    try expectSubstitution(.context, "width: calc(1px + env(safe-area-inset-top, 50px));");
    try expectSubstitution(.context, "--name: safe-area-inset-left; --a: env(var(--name)); width: var(--a, 1px);");
}

test "a name may come from var() itself" {
    try expectSubstituted("10px", "--other: 10px; --myvar: --other; --result: var(var(--myvar)); width: var(--result);");
}

test "custom properties in a cycle are guaranteed-invalid" {
    // The examples of css-variables-1 §using-variables and css-values-5
    // §substitution: every participant is invalid, with a fallback or not.
    const cycles = [_][:0]const u8{
        "--one: calc(var(--two) + 20px); --two: calc(var(--one) - 20px); width: var(--one);",
        "--one: calc(var(--two) + 20px); --two: calc(var(--one) - 20px); width: var(--two);",
        "--one: var(--two); --two: var(--three, baz); --three: var(--one); width: var(--one);",
        "--one: var(--two); --two: var(--three, baz); --three: var(--one); width: var(--two);",
        "--one: var(--two); --two: var(--three, baz); --three: var(--one); width: var(--three);",
        "--self: var(--self); width: var(--self);",
    };
    for (cycles) |source| try expectSubstitution(.invalid, source);
    // A fallback replaces a property that is invalid, so a reference
    // outside the cycle may still have a value.
    try expectSubstituted("ok", "--one: var(--two); --two: var(--one); width: var(--one, ok);");
}

test "a value too long for the buffer is invalid (css-values-5 §long-substitution)" {
    try expectSubstituted("lol lol lol lol lol lol lol lol", "--prop1: lol; --prop2: var(--prop1) var(--prop1); --prop3: var(--prop2) var(--prop2); --prop4: var(--prop3) var(--prop3); x: var(--prop4);");
    try expectSubstitution(.invalid, "--p1: lol; --p2: var(--p1) var(--p1); --p3: var(--p2) var(--p2); --p4: var(--p3) var(--p3); --p5: var(--p4) var(--p4); --p6: var(--p5) var(--p5); --p7: var(--p6) var(--p6); --p8: var(--p7) var(--p7); x: var(--p8);");
}

test "custom properties that nest in each other deeper than a sheet may are invalid" {
    const levels = Brackets.max_depth / 8;
    for ([_][2][]const u8{ .{ "calc(", ")" }, .{ "var(--none,", ")" }, .{ "env(none,", ")" }, .{ "if(else:", ")" } }) |function| {
        for ([_]u32{ 0, 1 }) |more| {
            errdefer std.debug.print("{s} and {d} more\n", .{ function[0], more });
            var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
            defer out.deinit();
            for (0..8) |i| {
                try out.writer.print("--p{d}: ", .{i});
                const count = if (i == 0) levels + more else levels;
                for (0..count) |_| try out.writer.writeAll(function[0]);
                if (i == 7) try out.writer.writeAll("1px") else try out.writer.print("var(--p{d})", .{i + 1});
                for (0..count) |_| try out.writer.writeAll(function[1]);
                try out.writer.writeAll("; ");
            }
            try out.writer.writeAll("x: var(--p0);");
            const source = try out.toOwnedSliceSentinel(0);
            defer std.testing.allocator.free(source);
            var t: TestProperties = .{};
            t.init(source);
            var memo: [16]Substitution.Memo = @splat(.{});
            var buffer: [4096]Token = undefined;
            var s: Substitution = .{ .source = source, .properties = t.properties[0..t.len], .memo = memo[0..t.len], .buffer = &buffer };
            const expected: std.meta.Tag(Substitution.Result) = if (more == 0) .tokens else .invalid;
            try std.testing.expectEqual(expected, std.meta.activeTag(s.substitute(t.value)));
        }
    }
}

test "a custom property the caller does not know makes the value wait" {
    var t: TestProperties = .{};
    const source = "--known: 1px; --theme: var(--unknown); x: var(--known) var(--theme);";
    t.init(source);
    t.properties[t.len] = .{ .name = "--unknown", .value = null };
    t.len += 1;
    var memo: [16]Substitution.Memo = @splat(.{});
    var buffer: [64]Token = undefined;
    var s: Substitution = .{ .source = source, .properties = t.properties[0..t.len], .memo = memo[0..t.len], .buffer = &buffer };
    try std.testing.expectEqual(Substitution.Result.context, s.substitute(t.value));
    // The guaranteed-invalid value wins over a value unknown here.
    try expectSubstitution(.invalid, "--a: var(--nope); y: var(--a);");
}
