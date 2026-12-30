//! How a text wraps, as a sheet says it: css-text-4's `white-space-collapse`
//! and `text-wrap-*`, css-text-3's `overflow-wrap`, `word-break`,
//! `line-break`, `hyphens`, `text-align-last` and `text-justify`, and
//! css-overflow's `text-overflow` and `line-clamp`, in eight bytes. Each
//! default is how zui lays out a text no sheet styles; `initial` holds CSS's.

const std = @import("std");
const line_break = @import("line_break.zig");
const text = @import("../text.zig");
const Wrap = @import("../style.zig").Wrap;

/// The patterns of `hyphens: auto` and what a text holds of them.
pub const hyphenation = @import("hyphenation.zig");
/// What a text holds of hyphenation beside its `Wrapping`: the language
/// whose patterns break its words, and css-text-4's `hyphenate-limit-chars`
/// and `hyphenate-character`.
pub const Hyphenation = hyphenation.Hyphenation;

/// The strings of `text-overflow`.
pub const text_overflow = @import("text_overflow.zig");

/// css-text-4's `white-space-collapse`.
pub const Collapse = enum(u3) {
    /// Spaces, tabs and segment breaks stay as the text has them, and a
    /// segment break ends the line.
    preserve,
    /// A run of spaces and tabs is one space, a segment break is a space,
    /// and the spaces around a segment break go, as css-text-3 §4.1.1 has
    /// them.
    collapse,
    /// Spaces and tabs collapse, and a segment break stays and ends the
    /// line.
    preserve_breaks,
    /// Spaces and tabs stay, and a segment break is a space.
    preserve_spaces,
    /// As `preserve`, and a space takes room at the end of a line rather
    /// than hang, with a place to break after each one.
    break_spaces,

    /// Whether a run of spaces and tabs is one space.
    pub fn isCollapsing(collapse: Collapse) bool {
        return collapse == .collapse or collapse == .preserve_breaks;
    }

    /// Whether a segment break ends the line.
    pub fn keepsBreaks(collapse: Collapse) bool {
        return switch (collapse) {
            .preserve, .preserve_breaks, .break_spaces => true,
            .collapse, .preserve_spaces => false,
        };
    }
};

/// css-text-4's `text-wrap-mode`.
pub const Mode = enum(u2) {
    /// As the text declares: `style.Text.wrap` for a text, which wraps by
    /// default, and wrapping for the runs of a paragraph.
    auto,
    wrap,
    nowrap,
};

/// css-text-4's `text-wrap-style`, which chooses among the places a
/// paragraph may break.
pub const Style = enum(u2) {
    /// Each line takes as much as fits.
    auto,
    /// The lines of a paragraph of a few lines are as even as the places
    /// to break allow: the narrowest width that keeps their number.
    balance,
    /// As `auto`. css-text-4 asks only that a line not move as the text
    /// after it is edited, which greedy breaking gives.
    stable,
    /// As `auto`, but a last line that would hold one word takes the last
    /// word of the line before it too.
    pretty,
};

/// css-text-3's `overflow-wrap`.
pub const OverflowWrap = enum(u2) {
    normal,
    /// A word that does not fit a line alone breaks where it must, and
    /// min-content takes no break from it.
    break_word,
    /// As `break_word`, and min-content takes the breaks it makes.
    anywhere,
};

/// css-text-4's `word-break`. `auto-phrase` reads as `normal`.
pub const WordBreak = enum(u3) {
    normal,
    /// A line may break between any two letters.
    break_all,
    /// A line may not break between two letters, in CJK either.
    keep_all,
    /// `normal` with `overflow-wrap: anywhere`.
    break_word,
    /// `normal`, but a line may not break between two letters of a script
    /// that puts no space between words, such as Thai.
    manual,
};

/// css-text-3's `line-break`.
pub const LineBreak = enum(u3) {
    auto,
    loose,
    normal,
    strict,
    /// A line may break around every typographic character unit.
    anywhere,
};

/// css-text-4's `wrap-inside`, for an inline box.
pub const Inside = enum(u1) {
    auto,
    /// A line ends inside the box only where it has no other place to end.
    avoid,
};

/// css-text-3's `hyphens`.
pub const Hyphens = enum(u2) {
    /// How zui breaks with no sheet: after a soft hyphen, with no hyphen
    /// shown.
    unset,
    /// No break after a soft hyphen.
    none,
    /// A break after a soft hyphen, which shows a hyphen there.
    manual,
    /// As `manual`, and a word with no soft hyphen and no hyphen in it breaks
    /// where the patterns of `Hyphenation.language` allow, with a hyphen shown.
    /// A text with no patterns breaks as `manual`, which §5.4 allows.
    auto,

    /// Whether a line ending at a soft hyphen shows a hyphen.
    pub fn showsHyphen(hyphens: Hyphens) bool {
        return hyphens == .manual or hyphens == .auto;
    }
};

/// css-text-3's `text-align-last`. `match-parent` reads as `auto`.
pub const AlignLast = enum(u3) { auto, start, end, left, right, center, justify };

/// css-text-3's `text-justify`. `distribute` reads as `inter-character`,
/// as §7.4 maps it.
pub const Justify = enum(u2) {
    /// Room goes to the word separators.
    auto,
    /// A paragraph that justifies aligns to the start.
    none,
    inter_word,
    /// Room goes between each two typographic character units.
    inter_character,
};

/// css-overflow-4's `text-overflow`: one value for a line's end edge, or
/// two for its line-left and line-right edges (§4.1), of which a pair
/// whose two differ keeps its own value here, and a pair of two alike is
/// the one.
pub const Overflow = enum(u3) {
    /// As the text declares: `style.Text.overflow`.
    unset,
    clip,
    ellipsis,
    /// `ellipsis clip`: an ellipsis at the left edge.
    ellipsis_left,
    /// `clip ellipsis`: an ellipsis at the right edge.
    ellipsis_right,
    /// A string at an edge or at both, which `TextSpacing.overflow_strings`
    /// holds.
    strings,

    /// The value at the end edge of a line that reads right to left where
    /// `is_right_to_left`, which is the edge content that does not fit
    /// passes, since css-text-3 §7.1 aligns it to the start, and which no
    /// value of two names: its left where it reads right to left, and its
    /// right otherwise. Each value of one is its own.
    pub fn atEnd(overflow: Overflow, is_right_to_left: bool) Overflow {
        return switch (overflow) {
            .unset, .clip, .ellipsis, .strings => overflow,
            .ellipsis_left => if (is_right_to_left) .ellipsis else .clip,
            .ellipsis_right => if (is_right_to_left) .clip else .ellipsis,
        };
    }
};

/// css-overflow-4's `line-clamp`: the most lines a block shows, whether its
/// height limits them, and whether the last one shown ends in an ellipsis.
pub const Clamp = bitpack struct(u22) {
    /// The most lines, when `is_set` and above 0. Zero with `is_set` is
    /// `none`.
    lines: u16 = 0,
    /// Whether a sheet set it. Unset, a text keeps its own `max_lines`.
    is_set: bool = false,
    /// Whether the last line shown ends in an ellipsis, which
    /// `line-clamp` with a number asks for and `max-lines` does not.
    has_ellipsis: bool = false,
    /// Whether an important declaration set it, which ranks it over a
    /// text's own `max_lines`, as the cascade ranks an important
    /// declaration over an element's own fields. A normal one ranks under
    /// them.
    is_important: bool = false,
    /// Whether `-webkit-line-clamp` set it, which clamps only a box whose
    /// `display` is `-webkit-box` (css-overflow-4 §webkit-line-clamp). Its
    /// ellipsis may stand inside a word, as browsers have it.
    is_legacy: bool = false,
    /// Whether the block shows no more than its height holds, as the `auto` of
    /// `max-lines` asks.
    is_auto: bool = false,
    /// Whether the block hides all that follows the last line shown, as
    /// `line-clamp` makes it a line-clamp container (css-overflow-4 §5.3.1),
    /// which `max-lines` alone does not.
    is_container: bool = false,

    pub const unset: Clamp = .{};
    pub const none: Clamp = .{ .is_set = true };

    /// A clamp of `count` lines, to at most `max_lines`: that of `line-clamp`,
    /// or where it has no ellipsis, that of `max-lines`.
    pub fn of(count: u32, has_ellipsis: bool) Clamp {
        return .{ .lines = @intCast(@min(count, max_lines)), .is_set = true, .has_ellipsis = has_ellipsis, .is_container = has_ellipsis };
    }

    /// Whether it cuts the lines of its block.
    pub fn isCutting(clamp: Clamp) bool {
        return clamp.is_set and (clamp.lines != 0 or clamp.is_auto);
    }

    /// The most lines it leaves its block before layout knows how many the
    /// block's height holds.
    pub fn most(clamp: Clamp) u32 {
        return if (clamp.lines == 0) std.math.maxInt(u32) else clamp.lines;
    }

    /// The most lines a clamp holds.
    pub const max_lines = std.math.maxInt(u16);
};

/// css-overflow-4's `continue`: what a block does with the content past its
/// clamp point (§5.3).
pub const Continue = enum(u8) {
    normal,
    /// It hides that content, as `discard` does here too.
    collapse,
    /// `collapse` for a vertical `-webkit-box` alone (§5.1.1).
    legacy,
};

/// Every property with its value, as the texts inside an element take
/// them.
pub const Wrapping = bitpack struct(u64) {
    collapse: Collapse = .preserve,
    mode: Mode = .auto,
    style: Style = .auto,
    overflow_wrap: OverflowWrap = .normal,
    word_break: WordBreak = .normal,
    line_break: LineBreak = .auto,
    hyphens: Hyphens = .unset,
    align_last: AlignLast = .auto,
    justify: Justify = .auto,
    overflow: Overflow = .unset,
    clamp: Clamp = .{},
    /// The low bits of the index of the element that set `clamp`, so that
    /// the texts inside it find it and count their rows against it
    /// together, as css-overflow-4 counts the lines of a block across the
    /// blocks inside it. Meaningless while `clamp` holds no number.
    clamp_owner: u16 = 0,
    /// Whether `mode` comes from an important declaration of the element that
    /// holds the text, which ranks it over the text's own `style.Text.wrap`, as
    /// the cascade ranks an important declaration over an element's own fields.
    /// The cascade sets it, and does not hand it down.
    is_mode_important: bool = false,

    /// How zui lays a text out where no sheet speaks.
    pub const none: Wrapping = .{};

    /// Each property at its initial value, as its specification gives it.
    pub const initial: Wrapping = .{
        .collapse = .collapse,
        .mode = .wrap,
        .hyphens = .manual,
        .overflow = .clip,
        .clamp = .none,
    };

    /// Whether it holds no property that a sheet set.
    pub fn isNone(wrapping: Wrapping) bool {
        return wrapping == none;
    }

    /// What it asks of line breaking, past Unicode's rules.
    pub fn rules(wrapping: Wrapping) line_break.Rules {
        const emergency: line_break.Emergency = if (wrapping.word_break == .break_word or wrapping.overflow_wrap == .anywhere)
            .anywhere
        else if (wrapping.overflow_wrap == .break_word) .break_word else .none;
        return .{
            .word_break = switch (wrapping.word_break) {
                .normal, .break_word => .normal,
                .break_all => .break_all,
                .keep_all => .keep_all,
                .manual => .manual,
            },
            .is_any = wrapping.line_break == .anywhere,
            .is_soft_hyphen_off = wrapping.hyphens == .none,
            .emergency = emergency,
            .is_space_breaking = wrapping.collapse == .break_spaces,
            .is_nowrap = wrapping.mode == .nowrap,
            .strictness = switch (wrapping.line_break) {
                .auto, .anywhere => .auto,
                .strict => .strict,
                .normal => .normal,
                .loose => .loose,
            },
        };
    }

    /// `rules` for a text in `language`, whose writing system the values
    /// `normal` and `loose` of `line-break` read (css-text-3 §5.3).
    pub fn rulesIn(wrapping: Wrapping, language: text.Language) line_break.Rules {
        var result = wrapping.rules();
        if (result.strictness == .normal or result.strictness == .loose) {
            const writing = language.writing();
            result.is_cj = writing != null and writing != .korean;
        }
        return result;
    }

    /// Whether it changes the text that is shaped: its spaces collapse, or
    /// its segment breaks are spaces.
    pub fn changesText(wrapping: Wrapping) bool {
        return wrapping.collapse != .preserve and wrapping.collapse != .break_spaces;
    }

    /// Whether a space or a tab at the end of a line takes room there, as
    /// one does that a text keeps and cannot wrap after, and one that
    /// `break-spaces` lets a line break after. Any other is removed there
    /// or hangs (css-text-4 §4.3.2).
    pub fn keepsSpaces(wrapping: Wrapping) bool {
        return switch (wrapping.collapse) {
            .break_spaces => true,
            .preserve, .preserve_spaces => wrapping.mode == .nowrap,
            .collapse, .preserve_breaks => false,
        };
    }

    /// Whether a space or a tab at the end of a line that a forced break
    /// or the paragraph's end ends takes the room that is left there and
    /// hangs only past it, as one does that a sheet preserves and lets a
    /// line wrap after (css-text-4 §4.3.2). zui's own text, whose `mode`
    /// no sheet set, hangs it whole.
    pub fn holdsSpaces(wrapping: Wrapping) bool {
        return wrapping.mode == .wrap and (wrapping.collapse == .preserve or wrapping.collapse == .preserve_spaces);
    }

    /// Whether it changes how the rows of a text are cut past the breaks
    /// its line holds: whether they wrap, which breaks they choose, how a
    /// row that does not fit ends, or how many rows show.
    pub fn cutsRows(wrapping: Wrapping) bool {
        return wrapping.mode != .auto or wrapping.style != .auto or wrapping.overflow != .unset or
            wrapping.clamp.is_set or wrapping.rules().emergency != .none;
    }

    /// Whether `clamp` cuts the lines of the texts inside the element that set
    /// it, which count against it together.
    pub fn isClamped(wrapping: Wrapping) bool {
        return wrapping.clamp.isCutting();
    }

    /// `clamp_owner` for the element at `node`.
    pub fn ownerOf(node: u32) u16 {
        return @truncate(node);
    }

    /// Whether a text of `wrap` wraps under this: as `mode` says where it
    /// sets one and outranks the text's own, and as the text says
    /// otherwise.
    pub fn isWrapping(wrapping: Wrapping, wrap: Wrap) bool {
        const is_own = wrap != .auto and !wrapping.is_mode_important;
        if (wrapping.mode == .auto or is_own) return wrap.isWrapping();
        return wrapping.mode == .wrap;
    }

    /// Whether a row may end in an ellipsis: one that does not fit, or the
    /// last one a clamp shows. An ellipsis at an edge of two values counts,
    /// whichever edge the line ends at.
    pub fn hasEllipsis(wrapping: Wrapping) bool {
        return (wrapping.overflow != .unset and wrapping.overflow != .clip) or wrapping.clamp.has_ellipsis;
    }
};

test Wrapping {
    try std.testing.expect(Wrapping.none.isNone());
    try std.testing.expect(!Wrapping.initial.isNone());
    try std.testing.expectEqual(line_break.Rules{}, Wrapping.none.rules());
    const anywhere: Wrapping = .{ .overflow_wrap = .anywhere, .word_break = .keep_all };
    try std.testing.expectEqual(line_break.Rules{ .word_break = .keep_all, .emergency = .anywhere }, anywhere.rules());
    const loose: Wrapping = .{ .line_break = .loose };
    try std.testing.expect(loose.rulesIn(.of("ja")).is_cj and loose.rulesIn(.of("zh-Hant")).is_cj);
    try std.testing.expect(!loose.rulesIn(.of("ko")).is_cj and !loose.rulesIn(.of("en")).is_cj);
    try std.testing.expect(!Wrapping.none.cutsRows());
    try std.testing.expect(!(Wrapping{ .collapse = .collapse, .hyphens = .manual }).cutsRows());
    try std.testing.expect(anywhere.cutsRows());
    const clamped: Wrapping = .{ .collapse = .collapse, .clamp = .of(3, true) };
    try std.testing.expect(clamped.cutsRows());
    try std.testing.expect(clamped.hasEllipsis());
    // `pre` and `break-spaces` keep a space at the end of a line, and
    // `pre-wrap`, `normal` and zui's own text let it hang or go.
    try std.testing.expect((Wrapping{ .mode = .nowrap }).keepsSpaces());
    try std.testing.expect((Wrapping{ .collapse = .break_spaces, .mode = .wrap }).keepsSpaces());
    try std.testing.expect(!(Wrapping{ .mode = .wrap }).keepsSpaces());
    try std.testing.expect(!(Wrapping{ .collapse = .collapse, .mode = .nowrap }).keepsSpaces());
    try std.testing.expect(!Wrapping.initial.keepsSpaces());
    try std.testing.expect(!Wrapping.none.keepsSpaces());
}

test "a line takes the value of two at its end edge" {
    // The end edge of a line that reads left to right is its right.
    try std.testing.expectEqual(Overflow.clip, Overflow.ellipsis_left.atEnd(false));
    try std.testing.expectEqual(Overflow.ellipsis, Overflow.ellipsis_right.atEnd(false));
    // And of one that reads right to left its left.
    try std.testing.expectEqual(Overflow.ellipsis, Overflow.ellipsis_left.atEnd(true));
    try std.testing.expectEqual(Overflow.clip, Overflow.ellipsis_right.atEnd(true));
    // A value of one is the end edge's in either direction.
    for ([_]bool{ false, true }) |is_right_to_left| {
        for ([_]Overflow{ .unset, .clip, .ellipsis }) |one| try std.testing.expectEqual(one, one.atEnd(is_right_to_left));
    }
}

test "a text's own wrap ranks over a normal mode and under an important one" {
    const nowrap: Wrapping = .{ .mode = .nowrap };
    const wrap: Wrapping = .{ .mode = .wrap };
    // A text that leaves its wrap at the default takes any mode.
    try std.testing.expect(Wrapping.none.isWrapping(.auto));
    try std.testing.expect(!nowrap.isWrapping(.auto));
    try std.testing.expect(wrap.isWrapping(.auto));
    // Its own wrap outranks a normal declaration.
    try std.testing.expect(nowrap.isWrapping(.words));
    try std.testing.expect(!wrap.isWrapping(.none));
    // An important one outranks its own.
    const important_nowrap: Wrapping = .{ .mode = .nowrap, .is_mode_important = true };
    const important_wrap: Wrapping = .{ .mode = .wrap, .is_mode_important = true };
    try std.testing.expect(!important_nowrap.isWrapping(.words));
    try std.testing.expect(important_wrap.isWrapping(.none));
}
