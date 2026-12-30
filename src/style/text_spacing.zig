//! The spacing and the case of the texts inside an element, which they
//! inherit: `letter-spacing`, `word-spacing`, `text-indent`, `tab-size`,
//! `text-transform`, the font's `text.Variant` and the `text-box` edges.
//! Few elements set any, so a text holds them as an `Id`, two bytes that
//! name a value of the window's `Table`, where 0 is `TextSpacing.none`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const paint = @import("paint.zig");
const AnyDistance = paint.AnyDistance;
const Calculation = @import("calculation.zig").Calculation;
const deep = @import("deep.zig");
const Vacancies = @import("../Vacancies.zig");
pub const Fit = @import("text_fit.zig").Fit;
const text = @import("../text.zig");
const Wrapping = @import("../text/wrapping.zig").Wrapping;
const Hyphenation = @import("../text/wrapping.zig").Hyphenation;
const text_overflow = @import("../text/wrapping.zig").text_overflow;
pub const Emphasis = @import("../text/emphasis.zig").Emphasis;
const Writing = @import("writing_mode.zig").Writing;
pub const Autospace = @import("../text/autospace.zig").Autospace;
pub const Hanging = @import("../text/hanging.zig").Hanging;
pub const Ruby = @import("../layout/ruby.zig").Ruby;
const TextAlign = @import("../layout/inline.zig").TextAlign;

/// The spacing and the case of a text. Every field at its default is CSS's
/// initial value, and a text with `none` is laid out and shaped as it is
/// with none of these properties.
pub const TextSpacing = struct {
    /// The room added after each typographic character unit, in logical
    /// pixels, which may be negative: CSS's `letter-spacing`, with 0 for
    /// `normal`. A text that sets it shapes with no optional ligatures, as
    /// css-text-4 §8.2 asks.
    letter_spacing: f32 = 0,
    /// The share of the font size that the letter spacing adds to that,
    /// CSS's percentage.
    letter_share: f32 = 0,
    /// What gives the letter spacing in place of the two, or null. A value
    /// from the window's table points into the table, which keeps it.
    letter_calculation: ?*const Calculation = null,
    /// The room added to each word separator, in logical pixels and as a
    /// share of the font size: CSS's `word-spacing` (css-text-4 §8.1).
    word_spacing: AnyDistance = .{},
    /// Where the text opens room between an ideograph and a letter or a
    /// numeral, and that room as a share of the advance of an ideograph:
    /// CSS's `text-autospace`, whose initial value opens it, and its
    /// `text-autospace-size`.
    autospace: Autospace = .none,
    autospace_size: f32 = 0.125,
    /// The marks that hang outside a line: CSS's `hanging-punctuation`.
    hanging: Hanging = .none,
    /// Where the annotations of the text stand, and how they and their bases
    /// fill the wider of the two and hang over the text beside them: CSS's
    /// `ruby-position`, `ruby-align` and `ruby-overhang`.
    ruby: Ruby = .initial,
    /// How far the first line of a paragraph starts in from its start edge,
    /// as `Indent` says, or of a text that is none, which takes no share and
    /// no `hanging`.
    text_indent: Indent = .{},
    /// How far apart the stops of a tab character are.
    tab_size: TabSize = .{},
    /// The case the text shows in, and its width.
    text_transform: Transform = .{},
    /// What the text's font asks of a face and of its shaping past its
    /// family, weight and slant.
    variant: text.Variant = .{},
    /// How the text wraps, as a sheet's `white-space` and its kin say.
    wrapping: Wrapping = .none,
    /// What `hyphens: auto` breaks the text's words by, and the string a
    /// line shows where a word breaks: the language of the patterns, as
    /// `text_wrap.hyphenation.Language.of` finds it for a tag, and
    /// css-text-4's `hyphenate-limit-chars` and `hyphenate-character`.
    hyphenation: Hyphenation = .none,
    /// Which edges of the block around the text are cut to the text, and
    /// to which of its font's metrics.
    text_box: TextBox = .{},
    /// The strings that `text-overflow` shows, where the wrapping's
    /// `overflow` is `strings`, and that of `block-ellipsis`. A value from
    /// the window's table points into the table, good until its next `intern`.
    overflow_strings: ?*const text_overflow.Sides = null,
    /// The emphasis marks of the text, or null for CSS's initial values of
    /// `text-emphasis` and its kin. A value from the window's table points into
    /// the table, as `overflow_strings` does.
    emphasis: ?*const Emphasis = null,
    /// Which way the text's lines run and how its glyphs stand in them: CSS's
    /// `writing-mode`, `text-orientation` and `text-combine-upright`.
    writing: Writing = .{},
    /// The baseline that the glyphs and the boxes in the text's box stand on:
    /// CSS's `dominant-baseline`.
    dominant_baseline: text.Baseline = .auto,
    /// How the lines of a paragraph that a sheet styles scale to its width:
    /// CSS's `text-fit`.
    fit: Fit = .none,
    /// Where the rows of a text that stands in no paragraph go in its box:
    /// CSS's `text-align`, which a sheet sets for such a text. `justify`
    /// opens no room in them.
    text_align: TextAlign = .start,

    pub const none: TextSpacing = .{};

    /// What a line that reads right to left where `is_right_to_left` shows
    /// at its end edge where its content does not fit.
    pub fn overflowAtEnd(spacing: *const TextSpacing, is_right_to_left: bool) text_overflow.Mark {
        return switch (spacing.wrapping.overflow.atEnd(is_right_to_left)) {
            .unset => .unset,
            .clip => .clip,
            .ellipsis => .ellipsis,
            .ellipsis_left, .ellipsis_right => unreachable,
            .strings => spacing.overflow_strings.?.atEnd(is_right_to_left).mark(),
        };
    }

    /// The string that ends the last line of a clamp in place of an ellipsis,
    /// or null for none.
    pub fn blockString(spacing: *const TextSpacing) ?*const text_overflow.Side {
        const strings = spacing.overflow_strings orelse return null;
        return if (strings.block.kind == .string) &strings.block else null;
    }

    /// The wrapping with its `overflow` as a line's end edge takes it, as
    /// `overflowAtEnd` has it, where a string cuts a line as an ellipsis
    /// does.
    pub fn wrappingAtEnd(spacing: *const TextSpacing, is_right_to_left: bool) Wrapping {
        var result = spacing.wrapping;
        result.overflow = switch (spacing.overflowAtEnd(is_right_to_left)) {
            .unset => .unset,
            .clip => .clip,
            .ellipsis, .string => .ellipsis,
        };
        return result;
    }

    /// The letter spacing as one distance, whose share is of the font size.
    pub fn letterSpacing(spacing: TextSpacing) AnyDistance {
        return .{ .distance = .{ .px = spacing.letter_spacing, .percent = spacing.letter_share }, .calculation = spacing.letter_calculation };
    }

    /// `spacing` with the letter spacing `letter`.
    pub fn withLetterSpacing(spacing: TextSpacing, letter: AnyDistance) TextSpacing {
        var result = spacing;
        result.letter_spacing = letter.distance.px;
        result.letter_share = letter.distance.percent;
        result.letter_calculation = letter.calculation;
        return result;
    }

    /// Where a text in the variant's language opens room, since only French
    /// opens any around punctuation (css-text-4 §8.4).
    pub fn autospaceIn(spacing: *const TextSpacing) Autospace {
        var autospace = spacing.autospace;
        autospace.punctuation = autospace.punctuation and std.mem.eql(u8, &spacing.variant.language.code, "fr\x00");
        return autospace;
    }

    /// Whether a calculation gives one of its lengths.
    pub fn isCalculated(spacing: TextSpacing) bool {
        return spacing.letter_calculation != null or spacing.word_spacing.calculation != null or spacing.text_indent.length.calculation != null;
    }

    /// Whether it moves a glyph from where shaping put it: whether its
    /// letter spacing, its word spacing or its tab size is not the initial
    /// one. A transform changes the text itself, and an indent the line.
    pub fn movesGlyphs(spacing: TextSpacing) bool {
        return !spacing.letterSpacing().isNothing() or !spacing.word_spacing.isNothing() or !std.meta.eql(spacing.tab_size, TabSize{});
    }
};

/// What css-inline-3 §5 asks of the first and the last line of a block:
/// `text-box-trim` cuts the block's start edge to the over edge of its
/// first formatted line and its end edge to the under edge of its last,
/// and `text-box-edge` says which metric of the font each edge is. Unlike
/// CSS, zui hands the trim down, each side marked with the element that set
/// it, since the line it trims may stand in any block inside that element.
pub const TextBox = struct {
    /// Whether an element around the text trims its start edge, and its
    /// end edge.
    trims_start: bool = false,
    trims_end: bool = false,
    over: Over = .text,
    under: Under = .text,
    /// The low bits of the index of the element that trims each edge.
    /// Meaningless for an edge that none trims. A spacing that an element
    /// declares with `Ui.styleText` names element 0, the root of its
    /// tape.
    start_owner: u16 = 0,
    end_owner: u16 = 0,

    /// The metric a start edge is cut to. `auto` is `text`, as css-inline-3
    /// §5.2 reads the initial `line-fit-edge` for a trim. zui reads no
    /// ideographic baseline from a font, and takes `ideographic` and
    /// `ideographic-ink` as `text`.
    pub const Over = enum(u2) {
        /// The font's ascent.
        text,
        /// The height of its capitals.
        cap,
        /// Its x-height.
        ex,
    };

    /// The metric an end edge is cut to.
    pub const Under = enum(u1) {
        /// The font's descent.
        text,
        /// The baseline.
        alphabetic,
    };

    /// The value of `text-box-trim`.
    pub const Trim = struct {
        start: bool = false,
        end: bool = false,
    };

    /// The value of `text-box-edge`.
    pub const Edge = struct {
        over: Over = .text,
        under: Under = .text,
    };

    /// Whether an element around the text trims an edge.
    pub fn isTrimmed(box: TextBox) bool {
        return box.trims_start or box.trims_end;
    }

    /// `owner` for the element at `node`.
    pub fn ownerOf(node: u32) u16 {
        return @truncate(node);
    }
};

/// CSS's `text-indent`: a length and a share of the width of the paragraph,
/// which may be negative, with its two keywords.
pub const Indent = struct {
    length: AnyDistance = .{},
    /// Every line but the first is indented in its place: `hanging`.
    hanging: bool = false,
    /// The first line after each forced break is indented too, and not
    /// only the paragraph's first: `each-line`.
    each_line: bool = false,

    /// Whether it moves no line.
    pub fn isZero(indent: Indent) bool {
        return indent.length.isNothing();
    }

    /// Whether a motion between `a` and `b` goes through lengths, and not from
    /// one to the other half way.
    pub fn isMovable(a: Indent, b: Indent) bool {
        return a.hanging == b.hanging and a.each_line == b.each_line and a.length.isMovable() and b.length.isMovable();
    }

    /// `a` and `b`, which `isMovable` says move into each other, each times its
    /// weight, together. What it adds lies in `arena`.
    pub fn sum(arena: Allocator, a: Indent, a_weight: f32, b: Indent, b_weight: f32) Allocator.Error!Indent {
        var result = a;
        result.length = try Calculation.sum(arena, &.{ .{ .of = a.length, .weight = a_weight }, .{ .of = b.length, .weight = b_weight } });
        return result;
    }

    /// How far it moves the line that `is_first` says is first, or follows
    /// a forced break, which `is_after_break` says, in a paragraph `width`
    /// wide, in the unit of `width`.
    pub fn of(indent: Indent, width: f32, is_first: bool, is_after_break: bool) f32 {
        const starts = is_first or (indent.each_line and is_after_break);
        if (starts == indent.hanging) return 0;
        return indent.length.resolve(if (std.math.isInf(width)) 0 else width);
    }
};

/// CSS's `tab-size`: a number of spaces, the advance of the space with its
/// letter and word spacing, or a length in logical pixels.
pub const TabSize = struct {
    amount: f32 = 8,
    is_length: bool = false,
};

/// The case `text-transform` gives a text.
pub const Case = enum(u8) {
    none,
    /// Every letter in its uppercase form, by Unicode's full case mappings.
    uppercase,
    /// Every letter in its lowercase form.
    lowercase,
    /// The first letter of each word in its titlecase form.
    capitalize,
};

/// A language whose case mappings differ from Unicode's default ones. As
/// SpecialCasing.txt gives them, in Turkish and Azeri the dotted and the
/// dotless i, and in Lithuanian the dot above an i with an accent. As
/// css-text-3 §2.1.2 asks besides, a Dutch word that starts with "ij"
/// capitalizes both letters, and Greek capitals take no accent.
pub const Language = enum(u8) {
    other,
    turkic,
    lithuanian,
    dutch,
    greek,

    /// The language of a BCP 47 tag, as an HTML `lang` attribute gives it,
    /// from its primary subtag. A tag whose script is not the language's own
    /// has the default mappings, since a text in it writes other letters.
    pub fn ofTag(tag: []const u8) Language {
        const parts: text.Language = .of(tag);
        const languages = [_]struct { []const u8, []const u8, Language }{
            .{ "tr", "Latn", .turkic }, .{ "az", "Latn", .turkic }, .{ "lt", "Latn", .lithuanian },
            .{ "nl", "Latn", .dutch },  .{ "el", "Grek", .greek },
        };
        for (languages) |language| {
            if (!std.mem.eql(u8, parts.codeSlice(), language[0])) continue;
            return if (parts.script[0] == 0 or std.mem.eql(u8, parts.scriptSlice(), language[1])) language[2] else .other;
        }
        return .other;
    }
};

/// CSS's `text-transform`: a case, `full-width`, which shows each character
/// that has one in its full-width form, `full-size-kana`, which shows a small
/// kana as the full-size one, and `math-auto`, which shows a text of one
/// character in italics. The language is that of the element that set the
/// transform, whose rules of case it follows.
pub const Transform = struct {
    case: Case = .none,
    full_width: bool = false,
    full_size_kana: bool = false,
    math_auto: bool = false,
    language: Language = .other,

    pub fn isNone(transform: Transform) bool {
        return transform.case == .none and !transform.full_width and !transform.full_size_kana and !transform.math_auto;
    }
};

/// A spacing of a window's `Table`, by its index, with `none` for
/// `TextSpacing.none`, which no entry keeps.
pub const Id = enum(u16) {
    none = 0,
    _,
};

/// The spacings a window has met, each kept once. An index it hands out
/// names its value until a sweep finds that nothing names it, so that a text
/// keeps it across frames and two texts with equal spacing hold equal ids.
/// While more values than an id counts are in use, each new one is `none`.
pub const Table = struct {
    /// Each with whether a text came to it from a value that shapes alike.
    values: std.array_hash_map.Auto(Key, bool) = .empty,
    /// The strings of the values that have some, each pair kept once.
    strings: std.array_hash_map.Auto(text_overflow.Sides, void) = .empty,
    /// The emphasis marks of the values that have some, each kept once.
    emphases: std.array_hash_map.Auto(Emphasis, void) = .empty,
    /// The fits of the values that have one, each kept once.
    fits: std.ArrayList(Fit) = .empty,
    /// The calculations of the values that have some, each kept once.
    calculations: std.ArrayList(Calculated) = .empty,
    /// The entries of each that no value in use has.
    vacancies: Vacant = .{},
    /// Whether a value it met opens room between characters, and whether one
    /// opens any around punctuation.
    has_autospace: bool = false,
    has_autospaced_punctuation: bool = false,
    /// Whether a value it met hangs a mark.
    has_hanging: bool = false,
    /// Whether a value it met has emphasis marks, a vertical writing mode or
    /// an alignment, or a first line or first letter draws lines, whose texts
    /// `scene.paintLinedText` paints.
    has_lined: bool = false,
    /// Whether a value has a vertical writing mode.
    has_modes: bool = false,
    /// Whether a value has a dominant baseline of its own.
    has_baselines: bool = false,

    pub const empty: Table = .{};

    const Vacant = struct {
        values: Vacancies = .none,
        strings: Vacancies = .none,
        emphases: Vacancies = .none,
        fits: Vacancies = .none,
        calculations: Vacancies = .none,
    };

    /// A calculation with all that it points at in `arena`.
    const Calculated = struct {
        value: *const Calculation,
        arena: std.heap.ArenaAllocator.State,

        fn init(gpa: Allocator, value: *const Calculation) Allocator.Error!Calculated {
            var arena: std.heap.ArenaAllocator = .init(gpa);
            errdefer arena.deinit();
            const copy = try deep.dupe(arena.allocator(), value);
            return .{ .value = copy, .arena = arena.state };
        }

        fn deinit(calculated: Calculated, gpa: Allocator) void {
            calculated.arena.promote(gpa).deinit();
        }
    };

    pub fn deinit(table: *Table, gpa: Allocator) void {
        table.values.deinit(gpa);
        table.strings.deinit(gpa);
        table.emphases.deinit(gpa);
        table.fits.deinit(gpa);
        for (table.calculations.items) |calculated| calculated.deinit(gpa);
        table.calculations.deinit(gpa);
        inline for (@typeInfo(Vacant).@"struct".field_names) |name| @field(table.vacancies, name).deinit(gpa);
        table.* = undefined;
    }

    /// The value that `id` names.
    pub fn get(table: *const Table, id: Id) TextSpacing {
        if (id == .none) return .none;
        const key = &table.values.keys()[@backingInt(id) - 1];
        var result = key.value();
        if (key.strings | key.emphasis | key.fit != 0) {
            if (key.strings != 0) result.overflow_strings = &table.strings.keys()[key.strings - 1];
            if (key.emphasis != 0) result.emphasis = &table.emphases.keys()[key.emphasis - 1];
            if (key.fit != 0) result.fit = table.fits.items[key.fit - 1];
        }
        if (key.flags & Key.is_calculated != 0) {
            @branchHint(.unlikely);
            inline for (Key.lengths) |name| {
                if (@field(key, name[1]) == Key.calculated) Key.setLength(&result, name[0], .{ .calculation = table.calculations.items[@field(key, name[0])].value });
            }
        }
        return result;
    }

    /// Notes that a text goes from the value `from` to the value `to`. Out of
    /// line, as few texts change their spacing.
    pub noinline fn noteRespaced(table: *Table, from: Id, to: Id) void {
        if (to != .none and std.meta.eql(table.variantOf(from), table.variantOf(to))) table.values.values()[@backingInt(to) - 1] = true;
    }

    /// Whether a text came to the value `id` from another that asks the same of
    /// a font, so that it shaped alike in both but for the ligatures, and may
    /// go on to a next.
    pub fn isRespaced(table: *const Table, id: Id) bool {
        return id != .none and table.values.values()[@backingInt(id) - 1];
    }

    fn variantOf(table: *const Table, id: Id) text.Variant {
        return if (id == .none) .none else table.values.keys()[@backingInt(id) - 1].variant;
    }

    /// The writing of the value that `id` names.
    pub fn writingOf(table: *const Table, id: Id) Writing {
        return if (id == .none) .{} else @bitCast(table.values.keys()[@backingInt(id) - 1].writing);
    }

    /// The alignment of the value that `id` names.
    pub fn alignOf(table: *const Table, id: Id) TextAlign {
        return if (id == .none) .start else @fromBackingInt(table.values.keys()[@backingInt(id) - 1].case >> 4);
    }

    /// The id of `value`, which the table keeps when it is new.
    pub fn intern(table: *Table, gpa: Allocator, value: TextSpacing) Allocator.Error!Id {
        var key: Key = .of(value);
        if (value.wrapping.overflow == .strings or value.blockString() != null) {
            const strings = try keep(gpa, &table.strings, &table.vacancies.strings, value.overflow_strings.?.*, {}) + 1;
            // Past as many pairs as an id counts, a text shows an ellipsis.
            if (std.math.cast(u16, strings)) |index| key.strings = index else key.wrapping = @bitCast(asEllipsis(value.wrapping));
        }
        if (value.emphasis) |emphasis| {
            const index = try keep(gpa, &table.emphases, &table.vacancies.emphases, emphasis.*, {}) + 1;
            // Past as many as an id counts, a text shows no marks.
            key.emphasis = std.math.cast(u16, index) orelse 0;
        }
        if (value.fit.kind != .none) key.fit = try table.keyFit(gpa, value.fit);
        if (value.isCalculated()) try table.keyCalculations(gpa, &key, value);
        if (std.meta.eql(key, Key.of(.none))) return .none;
        if (value.autospace != Autospace.none) {
            table.has_autospace = true;
            if (value.autospaceIn().punctuation) table.has_autospaced_punctuation = true;
        }
        if (value.hanging != Hanging.none) table.has_hanging = true;
        if (value.emphasis != null or value.writing.mode.isVertical() or value.text_align != .start) table.has_lined = true;
        if (value.writing.mode.isVertical()) table.has_modes = true;
        if (value.dominant_baseline != .auto) table.has_baselines = true;
        if (table.values.count() >= std.math.maxInt(u16) - 1 and table.vacancies.values.count == 0 and !table.values.contains(key)) {
            @branchHint(.unlikely);
            return .none;
        }
        return @fromBackingInt(@as(u16, @intCast(try keep(gpa, &table.values, &table.vacancies.values, key, false) + 1)));
    }

    /// The index of `key` in `entries`, which takes the place of a vacant one
    /// when it is new, with the value `initial`.
    fn keep(gpa: Allocator, entries: anytype, vacancies: *Vacancies, key: anytype, initial: anytype) Allocator.Error!usize {
        if (entries.getIndex(key)) |index| {
            vacancies.restore(index);
            return index;
        }
        if (vacancies.take()) |index| {
            entries.setKey(index, key);
            entries.values()[index] = initial;
            return index;
        }
        try entries.put(gpa, key, initial);
        return entries.count() - 1;
    }

    /// Starts a sweep. The caller then calls `mark` for each id that something
    /// holds, and ends it with `forgetUnmarked`.
    pub fn beginSweep(table: *Table, gpa: Allocator) Allocator.Error!void {
        try table.vacancies.values.beginSweep(gpa, table.values.count());
        try table.vacancies.strings.beginSweep(gpa, table.strings.count());
        try table.vacancies.emphases.beginSweep(gpa, table.emphases.count());
        try table.vacancies.fits.beginSweep(gpa, table.fits.items.len);
        try table.vacancies.calculations.beginSweep(gpa, table.calculations.items.len);
    }

    /// Says that something holds `id`.
    pub fn mark(table: *Table, id: Id) void {
        if (id != .none) table.vacancies.values.name(@backingInt(id) - 1);
    }

    /// Ends a sweep: each value whose id nothing holds gives it to the next
    /// new one.
    pub fn forgetUnmarked(table: *Table) void {
        const vacancies = &table.vacancies;
        for (table.values.keys(), 0..) |*key, index| {
            if (vacancies.values.isVacant(index)) continue;
            if (key.strings != 0) vacancies.strings.name(key.strings - 1);
            if (key.emphasis != 0) vacancies.emphases.name(key.emphasis - 1);
            if (key.fit != 0) vacancies.fits.name(key.fit - 1);
            if (key.flags & Key.is_calculated == 0) continue;
            inline for (Key.lengths) |length| {
                if (@field(key, length[1]) == Key.calculated) vacancies.calculations.name(@field(key, length[0]));
            }
        }
        inline for (@typeInfo(Vacant).@"struct".field_names) |field| @field(vacancies, field).endSweep();
    }

    /// Puts into `key` the index of each calculation of `value`, which the
    /// table keeps when it is new. Out of line, as few values have one.
    noinline fn keyCalculations(table: *Table, gpa: Allocator, key: *Key, value: TextSpacing) Allocator.Error!void {
        const all = [_]?*const Calculation{ value.letter_calculation, value.word_spacing.calculation, value.text_indent.length.calculation };
        inline for (Key.lengths, all) |name, any| if (any) |calculation| {
            const index = try table.keepCalculation(gpa, calculation);
            @field(key, name[0]) = @intCast(index);
            @field(key, name[1]) = Key.calculated;
            key.flags |= Key.is_calculated;
        };
    }

    fn keepCalculation(table: *Table, gpa: Allocator, calculation: *const Calculation) Allocator.Error!usize {
        const vacancies = &table.vacancies.calculations;
        for (table.calculations.items, 0..) |held, index| {
            if (!deep.eql(held.value.*, calculation.*)) continue;
            vacancies.restore(index);
            return index;
        }
        try table.calculations.ensureUnusedCapacity(gpa, 1);
        const made: Calculated = try .init(gpa, calculation);
        const index = vacancies.take() orelse {
            table.calculations.appendAssumeCapacity(made);
            return table.calculations.items.len - 1;
        };
        table.calculations.items[index].deinit(gpa);
        table.calculations.items[index] = made;
        return index;
    }

    /// The index of `fit` plus one, which the table keeps when it is new, or 0
    /// past as many as an index counts. Out of line, as few values have one.
    noinline fn keyFit(table: *Table, gpa: Allocator, fit: Fit) Allocator.Error!u8 {
        const vacancies = &table.vacancies.fits;
        for (table.fits.items, 0..) |held, index| {
            if (!std.meta.eql(held, fit)) continue;
            vacancies.restore(index);
            return @intCast(index + 1);
        }
        if (vacancies.take()) |index| {
            table.fits.items[index] = fit;
            return @intCast(index + 1);
        }
        if (table.fits.items.len == std.math.maxInt(u8)) return 0;
        try table.fits.append(gpa, fit);
        return @intCast(table.fits.items.len);
    }

    fn asEllipsis(wrapping: Wrapping) Wrapping {
        var result = wrapping;
        if (result.overflow == .strings) result.overflow = .ellipsis;
        return result;
    }
};

/// A value as the table keys it: integers, so that a length hashes and
/// compares by its bits.
const Key = extern struct {
    wrapping: u64,
    hyphenation: Hyphenation,
    letter_spacing: u32,
    letter_share: u32,
    word_px: u32,
    word_percent: u32,
    indent_px: u32,
    indent_percent: u32,
    tab_amount: u32,
    /// The case, and the alignment in the upper four bits.
    case: u8,
    language: u8,
    /// One bit each: `full-width`, a tab size that is a length, `hanging`,
    /// `each-line`, `full-size-kana`, `math-auto`, `ruby-overhang: spaces` and
    /// `is_calculated`.
    flags: u8,
    /// One bit each for a trimmed start and a trimmed end, then two bits
    /// of the over edge and one of the under edge, then `ruby`'s position and
    /// alignment.
    text_box: u8,
    autospace: u8,
    /// The marks that hang, and the dominant baseline in the upper four bits.
    hanging: u8,
    writing: u8,
    /// The index of its `text-fit` in the table, plus one, or 0 for none.
    fit: u8 = 0,
    autospace_size: u32,
    start_owner: u16,
    end_owner: u16,
    /// The index of the strings of `text-overflow` in the table, plus one,
    /// or 0 for none.
    strings: u16 = 0,
    /// The index of its emphasis marks in the table, plus one, or 0 for none.
    emphasis: u16 = 0,
    variant: text.Variant,

    /// The flag of a value that has a calculation.
    const is_calculated: u8 = 1 << 7;
    /// The share of a length that a calculation gives, whose index in the
    /// table its pixels then are. It is the bits of no number.
    const calculated = std.math.maxInt(u32);
    /// The pixels and the share of each length that may have one.
    const lengths = [_][2][]const u8{ .{ "letter_spacing", "letter_share" }, .{ "word_px", "word_percent" }, .{ "indent_px", "indent_percent" } };

    fn setLength(spacing: *TextSpacing, comptime name: []const u8, length: AnyDistance) void {
        if (comptime std.mem.eql(u8, name, "letter_spacing")) {
            spacing.* = spacing.withLetterSpacing(length);
        } else if (comptime std.mem.eql(u8, name, "word_px")) {
            spacing.word_spacing = length;
        } else {
            spacing.text_indent.length = length;
        }
    }

    fn of(spacing: TextSpacing) Key {
        const indent = spacing.text_indent;
        const transform = spacing.text_transform;
        const box = spacing.text_box;
        return .{
            .wrapping = @bitCast(spacing.wrapping),
            .hyphenation = spacing.hyphenation,
            .letter_spacing = bits(spacing.letter_spacing),
            .letter_share = bits(spacing.letter_share),
            .word_px = bits(spacing.word_spacing.distance.px),
            .word_percent = bits(spacing.word_spacing.distance.percent),
            .indent_px = bits(indent.length.distance.px),
            .indent_percent = bits(indent.length.distance.percent),
            .tab_amount = bits(spacing.tab_size.amount),
            .case = @backingInt(transform.case) | (@backingInt(spacing.text_align) << 4),
            .language = @backingInt(transform.language),
            .flags = @as(u8, @intFromBool(transform.full_width)) | (@as(u8, @intFromBool(spacing.tab_size.is_length)) << 1) |
                (@as(u8, @intFromBool(indent.hanging)) << 2) | (@as(u8, @intFromBool(indent.each_line)) << 3) |
                (@as(u8, @intFromBool(transform.full_size_kana)) << 4) | (@as(u8, @intFromBool(transform.math_auto)) << 5) |
                (@as(u8, @backingInt(spacing.ruby.overhang)) << 6),
            .text_box = @as(u8, @intFromBool(box.trims_start)) | (@as(u8, @intFromBool(box.trims_end)) << 1) |
                (@as(u8, @backingInt(box.over)) << 2) | (@as(u8, @backingInt(box.under)) << 4) | (@as(u8, @backingInt(spacing.ruby.position)) << 5) | (@as(u8, @backingInt(spacing.ruby.alignment)) << 6),
            .autospace = @bitCast(spacing.autospace),
            .hanging = @as(u8, @bitCast(spacing.hanging)) | (@as(u8, @backingInt(spacing.dominant_baseline)) << 4),
            .writing = @bitCast(spacing.writing),
            .autospace_size = bits(spacing.autospace_size),
            // An edge that none trims has no owner, so that two values
            // that differ only there are one.
            .start_owner = if (box.trims_start) box.start_owner else 0,
            .end_owner = if (box.trims_end) box.end_owner else 0,
            .variant = spacing.variant,
        };
    }

    fn value(key: Key) TextSpacing {
        return .{
            .letter_spacing = @bitCast(key.letter_spacing),
            .letter_share = @bitCast(key.letter_share),
            .word_spacing = .{ .distance = .{ .px = @bitCast(key.word_px), .percent = @bitCast(key.word_percent) } },
            .text_indent = .{
                .length = .{ .distance = .{ .px = @bitCast(key.indent_px), .percent = @bitCast(key.indent_percent) } },
                .hanging = key.flags & 4 != 0,
                .each_line = key.flags & 8 != 0,
            },
            .tab_size = .{ .amount = @bitCast(key.tab_amount), .is_length = key.flags & 2 != 0 },
            .text_transform = .{
                .case = @fromBackingInt(key.case & 0xf),
                .full_width = key.flags & 1 != 0,
                .full_size_kana = key.flags & 16 != 0,
                .math_auto = key.flags & 32 != 0,
                .language = @fromBackingInt(key.language),
            },
            .text_align = @fromBackingInt(key.case >> 4),
            .autospace = @bitCast(key.autospace),
            .hanging = @bitCast(key.hanging & 0xf),
            .dominant_baseline = @fromBackingInt(@as(u4, @truncate(key.hanging >> 4))),
            .writing = @bitCast(key.writing),
            .ruby = .{
                .position = @fromBackingInt(@as(u1, @truncate(key.text_box >> 5))),
                .alignment = @fromBackingInt(@as(u2, @truncate(key.text_box >> 6))),
                .overhang = @fromBackingInt(@as(u1, @truncate(key.flags >> 6))),
            },
            .autospace_size = @bitCast(key.autospace_size),
            .variant = key.variant,
            .wrapping = @bitCast(key.wrapping),
            .hyphenation = key.hyphenation,
            .text_box = .{
                .trims_start = key.text_box & 1 != 0,
                .trims_end = key.text_box & 2 != 0,
                .over = @fromBackingInt(@as(u2, @truncate(key.text_box >> 2))),
                .under = @fromBackingInt(@as(u1, @truncate(key.text_box >> 4))),
                .start_owner = key.start_owner,
                .end_owner = key.end_owner,
            },
        };
    }

    /// The bits of a length, with -0 as 0, so that the two are one value.
    fn bits(length: f32) u32 {
        return @bitCast(if (length == 0) 0 else length);
    }
};

const testing = std.testing;

test Table {
    var table: Table = .empty;
    defer table.deinit(testing.allocator);
    try testing.expectEqual(Id.none, try table.intern(testing.allocator, .none));
    const spaced: TextSpacing = .{ .letter_spacing = 2, .text_transform = .{ .case = .uppercase } };
    const id = try table.intern(testing.allocator, spaced);
    try testing.expect(id != .none);
    try testing.expectEqual(id, try table.intern(testing.allocator, spaced));
    try testing.expectEqual(spaced, table.get(id));
    const indented: TextSpacing = .{ .text_indent = .{ .length = .share(0.1), .hanging = true }, .tab_size = .{ .amount = 20, .is_length = true } };
    try testing.expectEqual(indented, table.get(try table.intern(testing.allocator, indented)));
    const aligned: TextSpacing = .{ .text_transform = .{ .case = .capitalize }, .text_align = .right };
    const aligned_id = try table.intern(testing.allocator, aligned);
    try testing.expectEqual(aligned, table.get(aligned_id));
    try testing.expectEqual(.right, table.alignOf(aligned_id));
    const small_caps: TextSpacing = .{ .variant = .{ .features = .{ .caps = .small_caps } } };
    const small_caps_id = try table.intern(testing.allocator, small_caps);
    try testing.expect(small_caps_id != .none and small_caps_id != id);
    try testing.expectEqual(small_caps, table.get(small_caps_id));
    try testing.expectEqual(TextSpacing.none, table.get(.none));
    const hyphenated: TextSpacing = .{ .wrapping = .{ .hyphens = .auto }, .hyphenation = .{ .limits = .{ .word = 6 }, .character = .of("=") } };
    const hyphenated_id = try table.intern(testing.allocator, hyphenated);
    try testing.expect(hyphenated_id != .none and hyphenated_id != id);
    try testing.expectEqual(hyphenated, table.get(hyphenated_id));
    try testing.expect(hyphenated_id != try table.intern(testing.allocator, .{ .wrapping = .{ .hyphens = .auto } }));
    const trimmed: TextSpacing = .{ .text_box = .{ .trims_start = true, .over = .cap, .under = .alphabetic, .start_owner = 7 } };
    const trimmed_id = try table.intern(testing.allocator, trimmed);
    try testing.expect(trimmed_id != .none and trimmed_id != id);
    try testing.expectEqual(trimmed, table.get(trimmed_id));
    const strings: [2]text_overflow.Sides = .{
        .{ .left = .of(">"), .right = .of(">") },
        .{ .left = .clip, .right = .of("[...]") },
    };
    var ids: [2]Id = undefined;
    for (&strings, &ids) |*sides, *found| found.* = try table.intern(testing.allocator, .{ .wrapping = .{ .overflow = .strings }, .overflow_strings = sides });
    try testing.expect(ids[0] != ids[1]);
    try testing.expectEqual(ids[0], try table.intern(testing.allocator, table.get(ids[0])));
    try testing.expectEqualStrings(">", table.get(ids[0]).overflowAtEnd(true).string);
    try testing.expectEqualStrings("[...]", table.get(ids[1]).overflowAtEnd(false).string);
    try testing.expectEqual(.clip, table.get(ids[1]).overflowAtEnd(true));
}

test "a table keeps the calculations of its values, each once" {
    var table: Table = .empty;
    defer table.deinit(testing.allocator);
    const Node = @import("../css/values.zig").Node;
    var ids: [3]Id = undefined;
    for (&ids, [_]f32{ 20, 20, 30 }) |*id, most| {
        const nodes = [_]Node{ .{ .tag = .min, .first = @fromBackingInt(1) }, .{ .tag = .value, .value = .init(50, .percent), .next = @fromBackingInt(2) }, .{ .tag = .value, .value = .init(most, .px) } };
        const least: Calculation = .{ .nodes = &nodes };
        id.* = try table.intern(testing.allocator, .{ .letter_calculation = &least, .word_spacing = .{ .calculation = &least }, .text_indent = .{ .length = .{ .calculation = &least }, .hanging = true } });
    }
    try testing.expect(ids[0] == ids[1] and ids[0] != ids[2]);
    try testing.expectEqual(2, table.calculations.items.len);
    const kept = table.get(ids[2]);
    try testing.expect(kept.isCalculated() and kept.movesGlyphs() and kept.text_indent.hanging);
    try testing.expectEqual([3]f32{ 25, 30, 30 }, .{ kept.letterSpacing().resolve(50), kept.word_spacing.resolve(70), kept.text_indent.length.resolve(90) });
}

test "a table gives the ids that nothing names to new values, with what those held" {
    const gpa = testing.allocator;
    var table: Table = .empty;
    defer table.deinit(gpa);
    const Node = @import("../css/values.zig").Node;
    const held = try table.intern(gpa, .{ .letter_spacing = 7 });
    for (0..1000) |i| {
        const length = @as(f32, @floatFromInt(i)) + 0.5;
        const nodes = [_]Node{ .{ .tag = .min, .first = @fromBackingInt(1) }, .{ .tag = .value, .value = .init(50, .percent), .next = @fromBackingInt(2) }, .{ .tag = .value, .value = .init(length, .px) } };
        const least: Calculation = .{ .nodes = &nodes };
        const letters = [_]u8{ @intCast('a' + i % 26), @intCast('a' + (i / 26) % 26), @intCast('a' + i / 676) };
        const sides: text_overflow.Sides = .{ .right = .of(&letters) };
        const emphasis: Emphasis = .{ .mark = .of(letters[0..1]) };
        const value: TextSpacing = .{
            .word_spacing = .{ .calculation = &least },
            .wrapping = .{ .overflow = .strings },
            .overflow_strings = &sides,
            .emphasis = &emphasis,
            .fit = .{ .kind = .grow, .limit = length },
        };
        const id = try table.intern(gpa, value);
        const kept = table.get(id);
        try testing.expectEqual(length, kept.word_spacing.resolve(1 << 20));
        try testing.expectEqual(sides, kept.overflow_strings.?.*);
        try testing.expectEqual(emphasis, kept.emphasis.?.*);
        try testing.expectEqual(value.fit, kept.fit);
        if (i % 10 != 9) continue;
        try table.beginSweep(gpa);
        for ([_]Id{ held, id, .none }) |named| table.mark(named);
        table.forgetUnmarked();
        // A value that nothing names finds its id until another takes it.
        try testing.expectEqual(id, try table.intern(gpa, table.get(id)));
        try testing.expectEqual(7, table.get(held).letter_spacing);
    }
    try testing.expect(table.values.count() <= 12);
    for ([_]usize{ table.strings.count(), table.emphases.count(), table.fits.items.len, table.calculations.items.len }) |len| try testing.expect(len <= 11);
}

test "a table keeps each fit once" {
    const gpa = testing.allocator;
    var table: Table = .empty;
    defer table.deinit(gpa);
    const grown: TextSpacing = .{ .fit = .{ .kind = .grow, .lines = .per_line, .limit = 1.5 } };
    const id = try table.intern(gpa, grown);
    try testing.expectEqual(grown, table.get(id));
    try testing.expectEqual(id, try table.intern(gpa, grown));
    const shrunk: TextSpacing = .{ .letter_spacing = 1, .fit = .{ .kind = .shrink } };
    try testing.expectEqual(shrunk, table.get(try table.intern(gpa, shrunk)));
    try testing.expectEqual(shrunk.fit, table.get(try table.intern(gpa, .{ .fit = shrunk.fit })).fit);
    try testing.expectEqual(2, table.fits.items.len);
}

test Indent {
    const first: Indent = .{ .length = .pixels(20) };
    try testing.expectEqual(20, first.of(300, true, false));
    try testing.expectEqual(0, first.of(300, false, true));
    const each: Indent = .{ .length = .share(0.1), .each_line = true };
    try testing.expectEqual(30, each.of(300, false, true));
    const hanging: Indent = .{ .length = .pixels(20), .hanging = true };
    try testing.expectEqual(0, hanging.of(300, true, false));
    try testing.expectEqual(20, hanging.of(300, false, false));
}

test "a language's case rules come from the primary subtag of its tag, and from its script" {
    try testing.expectEqual(Language.turkic, Language.ofTag("tr"));
    try testing.expectEqual(Language.turkic, Language.ofTag("az-Latn"));
    try testing.expectEqual(Language.lithuanian, Language.ofTag("LT"));
    try testing.expectEqual(Language.dutch, Language.ofTag("NL-be"));
    try testing.expectEqual(Language.greek, Language.ofTag("el"));
    try testing.expectEqual(Language.other, Language.ofTag("en-US"));
    try testing.expectEqual(Language.other, Language.ofTag("tr-Cyrl"));
    try testing.expectEqual(Language.other, Language.ofTag(""));
}

test "a table keeps the dominant baseline of a text beside its hanging marks" {
    const gpa = std.testing.allocator;
    var table: Table = .empty;
    defer table.deinit(gpa);
    const hung: TextSpacing = .{ .hanging = .{ .first = true, .end = .force } };
    _ = try table.intern(gpa, hung);
    try std.testing.expect(!table.has_baselines);
    var based = hung;
    based.dominant_baseline = .text_bottom;
    const id = try table.intern(gpa, based);
    try std.testing.expectEqual(based, table.get(id));
    try std.testing.expect(table.has_baselines);
}

test "a table keeps the writing of a text" {
    const gpa = std.testing.allocator;
    var table: Table = .empty;
    defer table.deinit(gpa);
    const upright: TextSpacing = .{ .writing = .{ .mode = .vertical_rl, .orientation = .upright, .combine = .digits_2 } };
    const id = try table.intern(gpa, upright);
    try std.testing.expectEqual(upright.writing, table.get(id).writing);
    try std.testing.expectEqual(upright.writing, table.writingOf(id));
    try std.testing.expect(table.has_lined);
    try std.testing.expect(id != try table.intern(gpa, .{ .writing = .{ .mode = .vertical_rl } }));
    try std.testing.expectEqual(.none, try table.intern(gpa, .none));
}
