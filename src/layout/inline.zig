//! Inline formatting contexts: a paragraph of runs, inline boxes and atomic
//! inlines, cut into line boxes by CSS 2.2 §10.8 and css-inline-3. Shaping
//! leaves a paragraph on one long line as a `Content`, and `Lines.layOut`
//! cuts it at a width into line boxes that it stacks, aligns and places.
//! Lengths are in device pixels, as the text stack reports them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.safety.assert;
const css_baseline = @import("baseline.zig");
const css_position = @import("position.zig");
const block_item = @import("block_item.zig");
const float = @import("float.zig");
const flows = @import("flows.zig");
const geometry = @import("../geometry.zig");
const bidi = @import("../text/bidi.zig");
const justify = @import("../text/justify.zig");
const line_break = @import("../text/line_break.zig");
const ruby = @import("ruby.zig");
const run_spacing = @import("../text/spacing.zig");
const utf8 = @import("../edit/utf8.zig");
const LineCache = @import("../text/LineCache.zig");
const scene = @import("../scene.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const text = @import("../text.zig");
const text_element = @import("../text/element.zig");
const text_fit = @import("text_fit.zig");
const autospace = @import("../text/autospace.zig");
const text_vertical = @import("../text/vertical.zig");
const hanging = @import("../text/hanging.zig");
const wrap = @import("../text/wrap.zig");
const text_wrap = @import("../text/wrapping.zig");
const white_space = @import("../text/white_space.zig");

/// How a box sits on the line, as CSS's `vertical-align` says with its three
/// longhands (CSS 2.2 §10.8.1, css-inline-3 §4.2). It is four bytes, so that
/// what holds one, as the cascade's `Style` does, keeps its size.
pub const VerticalAlign = bitpack struct(u32) {
    /// The baseline of the box that stands on the same one of its parent.
    alignment: text.Baseline = .auto,
    shift: Shift = .length,
    /// Which line of an atomic inline gives its baseline.
    source: Source = .auto,
    /// For a shift of `length`, the raise in 64ths of a logical pixel, and for
    /// `percent`, in 64ths of a percent of the box's line height. Below 0 it
    /// lowers the box.
    amount: i23 = 0,

    /// What moves the box once its baseline stands: CSS's `baseline-shift`.
    pub const Shift = enum(u3) {
        length,
        percent,
        sub,
        super,
        // The edges of the line box, and its middle.
        top,
        center,
        bottom,
    };

    /// CSS's `baseline-source`. `auto` is the last line of an inline block and
    /// the first of anything else.
    pub const Source = enum(u2) { auto, first, last };

    pub const baseline: VerticalAlign = .{};
    pub const middle: VerticalAlign = .{ .alignment = .middle };
    pub const top: VerticalAlign = .{ .shift = .top };
    pub const center: VerticalAlign = .{ .shift = .center };
    pub const bottom: VerticalAlign = .{ .shift = .bottom };
    pub const sub: VerticalAlign = .{ .shift = .sub };
    pub const super: VerticalAlign = .{ .shift = .super };
    pub const text_top: VerticalAlign = .{ .alignment = .text_top };
    pub const text_bottom: VerticalAlign = .{ .alignment = .text_bottom };

    /// What each of its longhands sets.
    pub const Part = enum { alignment, shift, source };

    /// The most a length raises or lowers a box, in logical pixels.
    pub const max_length = @as(f32, std.math.maxInt(i23)) / steps;
    /// As fine as WebKit and Blink lay out.
    const steps = 64;

    /// A raise of `pixels` logical pixels, to the nearest 64th and no
    /// further than `max_length` either way.
    pub fn length(pixels: f32) VerticalAlign {
        return .{ .amount = amountOf(pixels) };
    }

    /// A raise of `percents` percent of the box's line height, to the
    /// nearest 64th of one.
    pub fn percent(percents: f32) VerticalAlign {
        return .{ .shift = .percent, .amount = amountOf(percents) };
    }

    fn amountOf(value: f32) i23 {
        return @intFromFloat(std.math.clamp(@round(value * steps), -max_length * steps, max_length * steps));
    }

    /// `vertical_align` with each length in it times `factor`.
    pub fn scaled(vertical_align: VerticalAlign, factor: f32) VerticalAlign {
        if (vertical_align.shift != .length) return vertical_align;
        var result = vertical_align;
        result.amount = amountOf(vertical_align.raise() * factor);
        return result;
    }

    /// Whether a motion between `a` and `b` goes through raises of their kind:
    /// lengths, or shares of the line height.
    pub fn isMovable(a: VerticalAlign, b: VerticalAlign) bool {
        return a.shift == b.shift and (a.shift == .length or a.shift == .percent) and a.alignment == b.alignment and a.source == b.source;
    }

    /// `a` and `b`, which `isMovable` says move into each other, each times its
    /// weight, together.
    pub fn sum(a: VerticalAlign, a_weight: f32, b: VerticalAlign, b_weight: f32) VerticalAlign {
        var result = a;
        result.amount = amountOf(a.raise() * a_weight + b.raise() * b_weight);
        return result;
    }

    /// `vertical_align` with `part` of `over`.
    pub fn with(vertical_align: VerticalAlign, part: Part, over: VerticalAlign) VerticalAlign {
        var result = vertical_align;
        switch (part) {
            .alignment => result.alignment = over.alignment,
            .shift => {
                result.shift = over.shift;
                result.amount = over.amount;
            },
            .source => result.source = over.source,
        }
        return result;
    }

    fn raise(vertical_align: VerticalAlign) f32 {
        return @as(f32, @floatFromInt(vertical_align.amount)) / steps;
    }

    /// Whether it takes the box off its parent's baseline.
    pub fn isMoving(vertical_align: VerticalAlign) bool {
        var placed = vertical_align;
        placed.source = .auto;
        return placed != baseline;
    }

    /// Whether it puts the box against an edge or the middle of the line box,
    /// rather than against its parent's baseline.
    pub fn isLineEdge(vertical_align: VerticalAlign) bool {
        return @backingInt(vertical_align.shift) >= @backingInt(Shift.top);
    }

    /// Whether the baseline it aligns is one that only the font gives, which
    /// `text/baselines.zig` turns into a length.
    pub fn isOfFont(vertical_align: VerticalAlign) bool {
        return switch (vertical_align.alignment) {
            .auto, .middle, .text_top, .text_bottom => false,
            .alphabetic, .ideographic, .central, .mathematical, .hanging => true,
        };
    }

    /// How far below its parent's baseline it puts the baseline of a box
    /// whose layout bounds reach `own` from that baseline, with y growing
    /// downward, in device pixels at `scale`. `line_height` is the box's
    /// line height, which a percentage is of. `sub` and `super` move it by
    /// a fifth and a third of its parent's font size and a pixel more, as
    /// WebKit moves them. `middle`, `text_top` and `text_bottom` take the
    /// middle and the edges of those bounds, as CSS 2.2 has them. Asserts that
    /// it puts the box against its parent's baseline.
    pub fn shiftIn(vertical_align: VerticalAlign, parent: Box, own: [2]f32, line_height: f32, scale: f32) f32 {
        return vertical_align.dropIn(parent, line_height, scale) + switch (vertical_align.alignment) {
            .auto, .alphabetic, .ideographic, .central, .mathematical, .hanging => 0,
            .middle => -(parent.x_height / 2 + (own[0] + own[1]) / 2),
            .text_top => -parent.ascent - own[0],
            .text_bottom => parent.descent - own[1],
        };
    }

    /// How far its shift alone lowers a box.
    fn dropIn(vertical_align: VerticalAlign, parent: Box, line_height: f32, scale: f32) f32 {
        return switch (vertical_align.shift) {
            .length => -vertical_align.raise() * scale,
            .percent => -vertical_align.raise() / 100 * line_height,
            .sub => parent.size / 5 + scale,
            .super => -(parent.size / 3 + scale),
            .top, .center, .bottom => unreachable,
        };
    }

    /// `vertical_align` for a box of `line_height` that stands `drop` device
    /// pixels lower in `parent`, to a 64th of a logical pixel. Asserts that it
    /// puts the box against its parent's baseline.
    pub fn lowered(vertical_align: VerticalAlign, drop: f32, parent: Box, line_height: f32, scale: f32) VerticalAlign {
        if (drop == 0) return vertical_align;
        var result = vertical_align;
        result.shift = .length;
        result.amount = amountOf(-(vertical_align.dropIn(parent, line_height, scale) + drop) / scale);
        return result;
    }
};

/// How far below the baseline of the box of element `outer` the baseline
/// of box `inner` of `boxes` stands, in device pixels at `scale`, as
/// `Lines.stack` adds the shifts of the boxes between. `outer` is an offset
/// from the paragraph's element, as `Box.element` is. Null where one of the
/// boxes stands against the top or the bottom of its line.
pub fn shiftWithin(boxes: []const Box, inner: u32, outer: u32, scale: f32) ?f32 {
    var shift: f32 = 0;
    var b = inner;
    while (b != 0 and boxes[b].element != outer) : (b = boxes[b].parent) {
        const box = boxes[b];
        if (box.vertical_align == VerticalAlign.baseline) continue;
        if (box.vertical_align.isLineEdge()) return null;
        shift += box.vertical_align.shiftIn(boxes[box.parent], box.bounds(), box.line_height, scale);
    }
    return shift;
}

/// Where a line goes within the paragraph's width, as CSS's `text-align`
/// says. `start` is the left in a paragraph that reads left to right and
/// the right in one that reads right to left, and `end` the other side.
pub const TextAlign = enum(u8) {
    start,
    end,
    center,
    justify,
    left,
    right,

    /// The side a line goes to in a paragraph that reads right to left or
    /// not: `left`, `right`, `center` or `justify`.
    pub fn physical(text_align: TextAlign, is_rtl: bool) TextAlign {
        return switch (text_align) {
            .start => if (is_rtl) .right else .left,
            .end => if (is_rtl) .left else .right,
            else => text_align,
        };
    }
};

/// How an inline box or a paragraph takes part in the reordering of UAX #9,
/// as CSS's `unicode-bidi` says.
pub const UnicodeBidi = text.bidi.UnicodeBidi;

/// What a paragraph declares beside its box.
pub const Look = struct {
    text_align: TextAlign = .start,
    /// The `unicode-bidi` of the paragraph as a block: `plaintext` gives
    /// each of its paragraphs the direction of its first strong character,
    /// and `bidi-override` and `isolate-override` read every character in
    /// the paragraph's direction (css-writing-modes-4 §2.2).
    unicode_bidi: UnicodeBidi = .normal,
    /// Whether the paragraph stands for the anonymous box around text among
    /// blocks, so that a percent height inside it is of the element around it
    /// (CSS 2.2 §9.2.1.1).
    is_anonymous: bool = false,
};

/// What a typographic pseudo-element of css-pseudo-4 §2 puts over the text
/// it reaches: each field null where the text keeps what it takes from the
/// elements around it.
pub const FirstLook = struct {
    /// The font size in logical pixels.
    size: ?f32 = null,
    weight: ?text.Font.Weight = null,
    /// The distance from one baseline to the next in logical pixels, or 0
    /// for what the font's metrics give.
    line_height: ?f32 = null,
    color: ?geometry.Color = null,
    family: ?text.Family = null,
    italic: ?bool = null,
    /// What the font asks of a face and of its shaping past those, whole.
    variant: ?text.Variant = null,
    /// The spacing and the case of the text, in logical pixels, as
    /// `style.TextSpacing` holds them.
    letter_spacing: ?style.paint.AnyDistance = null,
    word_spacing: ?style.paint.AnyDistance = null,
    text_transform: ?style.text_spacing.Transform = null,
    ruby_position: ?ruby.Ruby.Position = null,
    dominant_baseline: ?text.Baseline = null,

    /// Whether it changes where a glyph goes, and not only its color.
    pub fn isSized(look: FirstLook) bool {
        var colored: FirstLook = .{};
        colored.color = look.color;
        return !std.meta.eql(look, colored);
    }

    /// Whether it changes the case of the text.
    pub fn isTransforming(look: FirstLook) bool {
        return look.text_transform != null;
    }

    /// `look` with what `over` sets put over it.
    pub fn with(look: FirstLook, over: FirstLook) FirstLook {
        var made = look;
        inline for (@typeInfo(FirstLook).@"struct".field_names) |name| {
            if (@field(over, name)) |value| @field(made, name) = value;
        }
        return made;
    }

    /// The font, size and line height of `run` with the look put over it.
    /// The spacing goes over the run's with `spacingOver`.
    pub fn apply(look: FirstLook, run: Tape.Text) Tape.Text {
        var made = run;
        if (look.size) |size| made.size = size;
        if (look.weight) |weight| made.font.weight = weight;
        if (look.line_height) |line_height| made.line_height = line_height;
        if (look.color) |color| made.color = color;
        if (look.family) |family| made.font.family = family;
        if (look.italic) |italic| made.font.italic = italic;
        return made;
    }

    /// `spacing` with the spacing and the case of the look put over it.
    pub fn spacingOver(look: FirstLook, spacing: style.TextSpacing) style.TextSpacing {
        var made = spacing;
        if (look.letter_spacing) |letter| made = made.withLetterSpacing(letter);
        if (look.word_spacing) |word| made.word_spacing = word;
        if (look.text_transform) |transform| made.text_transform = transform;
        if (look.variant) |variant| made.variant = variant;
        if (look.ruby_position) |position| made.ruby.position = position;
        if (look.dominant_baseline) |baseline| made.dominant_baseline = baseline;
        return made;
    }
};

/// What a sheet gives the first formatted line of a paragraph with
/// `::first-line` (css-pseudo-4 §2.3): the properties of a font, a color
/// and a background. The font and the color reach each run on the line
/// that takes them from the paragraph, and a run inside an inline box that
/// sets its own keeps it.
pub const FirstLine = struct {
    look: FirstLook = .{},
    /// Painted behind the content of the line, as tall as the paragraph's
    /// font, as WebKit paints the root inline box of a first line.
    background: geometry.Color = .transparent,
    /// Over that color, the top one first. The sheet keeps them.
    backgrounds: []const style.Background = &.{},
    /// The lines it draws across its text, or null for none.
    decoration: ?style.TextDecoration = null,

    /// Whether it paints anything behind its line.
    pub fn hasBackground(line: *const FirstLine) bool {
        return line.background.a != 0 or line.backgrounds.len != 0;
    }
};

/// What a sheet gives the first letter of a paragraph with
/// `::first-letter` (css-pseudo-4 §2.4): a box of its own around the first
/// typographic letter unit and the punctuation beside it, with a font, a
/// color, a background, a border, padding and margins, which floats where
/// `float` says.
pub const FirstLetter = struct {
    look: FirstLook = .{},
    background: geometry.Color = .transparent,
    /// Over that color, the top one first. The sheet keeps them.
    backgrounds: []const style.Background = &.{},
    /// The lines it draws across the letter, or null for none.
    decoration: ?style.TextDecoration = null,
    border_color: geometry.Color = .transparent,
    border_widths: geometry.Edges = .{},
    radius: geometry.Corners = .{},
    padding: geometry.Edges = .{},
    /// In logical pixels. A margin that is `auto` or a fraction takes no
    /// room, as an inline box's takes none.
    margin: geometry.Edges = .{},
    float: style.Float = .none,
    vertical_align: VerticalAlign = .baseline,
    opacity: f32 = 1,
    /// Whether the letters I and J are one letter, as in Dutch
    /// (css-pseudo-4 §2.2.1).
    has_digraph: bool = false,

    /// Whether it paints a box behind its letter.
    pub fn hasBox(letter: FirstLetter) bool {
        const widths = letter.border_widths;
        const has_border = letter.border_color.a != 0 and (widths.top > 0 or widths.right > 0 or widths.bottom > 0 or widths.left > 0);
        return letter.background.a != 0 or letter.backgrounds.len != 0 or has_border;
    }
};

/// The triangle WebKitGTK 2.54 draws for a disclosure marker: the glyph of
/// `disclosure-closed` (U+25B6, from DejaVu Sans) or `disclosure-open`
/// (U+25BC, from Liberation Sans) and a space, in `system-ui`, which is
/// Liberation Sans where the reference pages run. The numbers are those
/// glyphs' outlines and advances in units of `Disclosure.em` of the font
/// size, from the start of the marker's text on its baseline, y upward.
pub const Disclosure = struct {
    advance: f32,
    left: f32,
    right: f32,
    top: f32,
    bottom: f32,
    /// Whether the triangle points down, its top edge flat. A closed one
    /// points along the line, its left edge flat.
    is_open: bool,

    pub const em: f32 = 2048;
    /// The advance of Liberation Sans's space, which follows the glyph.
    pub const space: f32 = 569;

    pub const closed: Disclosure = .{ .advance = 1575, .left = 6, .right = 1569, .top = 1316, .bottom = -252, .is_open = false };
    pub const open: Disclosure = .{ .advance = 2027, .left = 414, .right = 1612, .top = 1171, .bottom = -27, .is_open = true };

    pub fn of(shape: Tape.Bullet.Shape) ?Disclosure {
        return switch (shape) {
            .disclosure_open => open,
            .disclosure_closed => closed,
            .disc, .circle, .square => null,
        };
    }

    /// How far the marker's text, the glyph and the space, advances its
    /// line, for a font of `size`, in the units of `size`.
    pub fn width(disclosure: Disclosure, size: f32) f32 {
        return (disclosure.advance + space) * size / em;
    }
};

/// The glyphs of an inside marker of `shape`, as `shaped` gives its text,
/// with the advances of what WebKitGTK 2.54 draws in their place, written to
/// `buffer`, or `shaped` when it has more glyphs than `buffer` holds. A
/// bullet advances the font's ascent in whole pixels, `ascent`, as WebKit's
/// `RenderListMarker` sizes it. `size` and `ascent` are in device pixels.
pub fn markerGlyphs(buffer: []text.ShapedGlyph, shaped: []const text.ShapedGlyph, shape: Tape.Bullet.Shape, size: f32, ascent: f32) []const text.ShapedGlyph {
    if (shaped.len == 0 or shaped.len > buffer.len) return shaped;
    const glyphs = buffer[0..shaped.len];
    @memcpy(glyphs, shaped);
    for (glyphs) |*glyph| glyph.advance = 0;
    if (Disclosure.of(shape)) |disclosure| {
        glyphs[0].advance = disclosure.advance * size / Disclosure.em;
        glyphs[glyphs.len - 1].advance += Disclosure.space * size / Disclosure.em;
    } else {
        glyphs[0].advance = ascent;
    }
    var pen: f32 = 0;
    for (glyphs) |*glyph| {
        glyph.x = pen;
        glyph.y = 0;
        pen += glyph.advance;
    }
    return glyphs;
}

/// The shape of the bullet whose text is element `n`, when `bullets` has
/// one.
pub fn bulletOf(bullets: []const Tape.Bullet, n: u32) ?Tape.Bullet.Shape {
    for (bullets) |bullet| {
        if (bullet.node == n) return bullet.shape;
    }
    return null;
}

/// What a sheet gives the first line and the first letter of one paragraph,
/// as the cascade computed them.
pub const Firsts = struct {
    /// The paragraph, as an index into the tape's `nodes`.
    node: u32,
    line: ?FirstLine = null,
    letter: ?FirstLetter = null,

    /// Whether paint draws a box behind the line or the letter.
    pub fn hasBox(firsts: Firsts) bool {
        if (firsts.line) |line| if (line.hasBackground()) return true;
        return if (firsts.letter) |letter| letter.hasBox() else false;
    }

    /// Whether the line or the letter draws lines of its own across its text.
    pub fn hasLines(firsts: Firsts) bool {
        if (firsts.line) |line| if (line.decoration) |own| if (!own.line.isNone()) return true;
        const letter = firsts.letter orelse return false;
        return if (letter.decoration) |own| !own.line.isNone() else false;
    }

    /// Whether the line or the letter names a baseline that only the font gives.
    pub fn isAligning(firsts: Firsts) bool {
        if (firsts.line) |line| if (line.look.dominant_baseline != null) return true;
        const letter = firsts.letter orelse return false;
        return letter.vertical_align.isOfFont() or letter.look.dominant_baseline != null;
    }
};

/// A run of text or an atomic inline, in the order the paragraph declares
/// them.
pub const Unit = struct {
    /// The element, as its offset from the paragraph's element.
    element: u32,
    /// The innermost inline box around it, as an index into `boxes`. The
    /// paragraph's root inline box is 0.
    box: u32,
    /// Its glyphs: the first, and one past the last. An atomic inline is
    /// one glyph as wide as its box.
    first: u32,
    end: u32,
    /// The height of an atomic inline's box, and 0 for a run.
    height: f32 = 0,
    /// The size a run's glyphs rasterize at, as `text.GlyphKey.sizeFromPixels`
    /// gives it.
    size: u32 = 0,
    /// Where it is in the paragraph's text: the first byte, and one past
    /// the last.
    text_start: u32 = 0,
    text_end: u32 = 0,
    /// The ascent and the descent of a run's font, which bound the area its
    /// glyphs paint in, and its line height. A run whose font differs from
    /// its box's is an anonymous inline box of its own, whose layout bounds
    /// a line holds too. Of an atomic inline, `ascent` is how far below the
    /// top of its box its baseline lies, which is its height where it has
    /// none.
    ascent: f32 = 0,
    descent: f32 = 0,
    line_height: f32 = 0,
    /// Whether its line height is `normal`, as `Box.is_normal` says of a box.
    is_normal: bool = false,
    is_atomic: bool = false,
    /// Whether a space or a tab of the run takes room at the end of a
    /// line, as `text_wrap.Wrapping.keepsSpaces` says of the run's
    /// wrapping, where those of any other run hang there.
    keeps_spaces: bool = false,
    /// Whether the spaces and the tabs of the run at the end of a line
    /// that a forced break or the paragraph's end ends take the room that
    /// is left there, as `text_wrap.Wrapping.holdsSpaces` says of the
    /// run's wrapping, and hang only past it.
    holds_spaces: bool = false,
    /// Whether the run starts with a collapsible space that went after one
    /// before it, and left its soft wrap opportunity (css-text-3 §4.1.1).
    has_lost_space: bool = false,
    vertical_align: VerticalAlign = .baseline,
    /// The side a float declared among the runs floats to, which leaves the
    /// line (CSS 2.2 §9.5): its unit is an atomic inline of no width and no
    /// height that marks its place, and `Lines` places the float. `none`
    /// for any other unit.
    float: style.Float = .none,
    /// The typographic pseudo-element whose look the unit's run takes, as
    /// `text/typographic.zig` splits a run at the end of a first line whose
    /// look moves glyphs and around a first letter. A first letter that
    /// floats is a float of its own whose glyphs `Typographic` keeps.
    pseudo: Pseudo = .none,
    /// The ends at which digits of the run go on past the edge of a box.
    cut: text_vertical.Cut = .{},
    /// The width of an outside marker (css-lists-3 §3.4), an atomic inline
    /// whose glyph has no advance, so that it takes no room on its line,
    /// and which `Kept.hangMarker` places. 0 for any other unit.
    hang: f32 = 0,

    pub const Pseudo = enum(u8) {
        none,
        first_line,
        first_letter,
        /// None, in a unit that `text-fit` scales with its line, as it scales
        /// those of the others.
        fitted,
    };

    /// The layout bounds of a run, as `Box.bounds` gives a box's.
    pub inline fn bounds(unit: Unit) [2]f32 {
        return (Box{ .element = 0, .parent = 0, .ascent = unit.ascent, .descent = unit.descent, .line_height = unit.line_height, .is_normal = unit.is_normal, .x_height = 0, .first = 0, .end = 0, .start_x = 0, .end_x = 0 }).bounds();
    }
};

/// An inline box, or the paragraph's root inline box at index 0.
pub const Box = struct {
    /// The element, as its offset from the paragraph's element: 0 for the
    /// root.
    element: u32,
    /// The box around it, as an index into `boxes`. The root is its own.
    parent: u32,
    vertical_align: VerticalAlign = .baseline,
    /// The metrics of its font, rounded to whole pixels as a line's are:
    /// the content area is `ascent` above the baseline and `descent` below.
    ascent: f32,
    descent: f32,
    line_height: f32,
    /// Whether that is `normal`, which adds the line gap of the font in whole
    /// pixels, on a line that no central baseline shares.
    is_normal: bool = false,
    x_height: f32,
    /// Its font size, which `sub` and `super` move the boxes inside it by.
    size: f32 = 0,
    /// Its border and padding on each side, which the content area grows by
    /// to make a fragment's border box.
    padding: geometry.Edges = .{},
    /// Which way it reads, which says on which side of a fragment its start
    /// edge goes in a line that is reordered.
    direction: bidi.Direction = .left_to_right,
    margin_left: f32 = 0,
    margin_right: f32 = 0,
    /// The glyphs of the units inside it: the first, and one past the last.
    first: u32,
    end: u32,
    /// The pen on the long line before its start edge and after its end
    /// edge, margins included.
    start_x: f32,
    end_x: f32,

    /// The top and the bottom of its layout bounds, from its baseline,
    /// with y growing downward. Half the leading goes above and half below,
    /// unrounded, as WebKit's inline layout keeps them, so that an odd
    /// leading puts the baseline on a half pixel, which paint rounds. The odd
    /// pixel of a font's line gap goes below, as `vertical.halfGap` has it.
    pub fn bounds(box: Box) [2]f32 {
        const leading = box.line_height - box.ascent - box.descent;
        const half = if (box.is_normal) text_vertical.halfGap(leading, false) else leading / 2;
        return .{ -(box.ascent + half), box.descent + (leading - half) };
    }

    /// Whether its start edge takes room along its line.
    pub fn hasStartRoom(box: Box) bool {
        return startEdgeOf(box) != 0;
    }

    /// Whether its end edge takes room along its line.
    pub fn hasEndRoom(box: Box) bool {
        return switch (box.direction) {
            .left_to_right => box.margin_right != 0 or box.padding.right != 0,
            .right_to_left => box.margin_left != 0 or box.padding.left != 0,
        };
    }

    /// Whether glyph `g` is inside it.
    fn holds(box: Box, g: u32) bool {
        return g >= box.first and g < box.end;
    }
};

/// Whether box `outer` is box `b` or around it.
pub fn isAround(boxes: []const Box, outer: u32, b: u32) bool {
    var at = b;
    while (at > outer) at = boxes[at].parent;
    return at == outer;
}

/// The innermost inline box around both box `a` and box `b`, as an index into
/// `boxes`.
pub fn commonBox(boxes: []const Box, a: u32, b: u32) u32 {
    // A box comes after the box around it.
    var inner = @max(a, b);
    var other = @min(a, b);
    while (inner != other) {
        const outer = boxes[inner].parent;
        inner = @max(outer, other);
        other = @min(outer, other);
    }
    return inner;
}

/// Whether a fragment of an inline box that reads in `direction` has the left
/// and the right edge of the box: its start edge goes where the box `starts`,
/// on the side it reads from, and its end edge where the box `ends` (CSS 2.2
/// §8.6).
pub fn sidesOf(direction: bidi.Direction, starts: bool, ends: bool) [2]bool {
    return switch (direction) {
        .left_to_right => .{ starts, ends },
        .right_to_left => .{ ends, starts },
    };
}

/// The room that the start edge of `box` takes along its line, its margin
/// included.
fn startEdgeOf(box: Box) f32 {
    return switch (box.direction) {
        .left_to_right => box.margin_left + box.padding.left,
        .right_to_left => box.margin_right + box.padding.right,
    };
}

/// The room of the edge of `box` where it ends in its direction, its margin
/// included.
fn endEdgeOf(box: Box) f32 {
    return switch (box.direction) {
        .left_to_right => box.margin_right + box.padding.right,
        .right_to_left => box.margin_left + box.padding.left,
    };
}

/// A stretch of a run's glyphs that the stack drew in a face other than
/// the run's, in a run of `line-height: normal`. A line that holds it grows
/// to its face's ascent and descent with half its line gap above and below,
/// as to the layout bounds of an inline box of its own, since CSS 2.2
/// §10.8 builds a line box from every font in it, as WebKitGTK does. A
/// forced break of an inline box, which shapes no glyph, is one too, and so is
/// the one that ends the line of an inline box with no glyph.
pub const Fallback = struct {
    /// Its glyphs: the first, and one past the last. Both are the glyph
    /// after a forced break.
    first: u32,
    end: u32,
    /// Whether it is a forced break, and how many of them stand before it
    /// with no glyph between.
    is_break: bool = false,
    breaks_before: u32 = 0,
    /// The inline box of its run, as an index into `boxes`.
    box: u32,
    /// The top and the bottom of its layout bounds, from its baseline,
    /// with y growing downward, as `Box.bounds` gives a box's.
    bounds: [2]f32,
};

/// The level of a bidi paragraph that a forced break starts, which
/// `unicode-bidi: plaintext` finds for each alone (css-writing-modes-4
/// §2.2).
pub const LevelAfter = struct {
    /// The byte offset of its first character in the paragraph's text.
    start: u32,
    level: bidi.Level,

    fn startsBy(offset: u32, after: LevelAfter) bool {
        return after.start <= offset;
    }
};

/// A tab that a sheet preserves, whose advance reaches the next of the stops
/// that stand `interval` apart from the start edge of its paragraph's
/// content box (css-text-3 §4.2). With an interval of 0 it takes no room.
pub const Tab = struct {
    glyph: u32,
    interval: f32,
    /// The least room it takes: a stop closer than this is passed over.
    least: f32,

    const rounding = 1.0 / 64.0;

    /// The advance of the tab where its pen stands `pen` from the edge. A pen
    /// that rounding left just short of a stop stands on it.
    pub fn advanceFrom(tab: Tab, pen: f32) f32 {
        if (tab.interval <= 0) return 0;
        const stop = (@floor((pen + rounding) / tab.interval) + 1) * tab.interval;
        return if (stop - pen < tab.least) stop + tab.interval - pen else stop - pen;
    }
};

/// A paragraph on one long line, as shaping left it.
pub const Content = struct {
    /// The paragraph's text: its runs end to end, with U+FFFC for each
    /// atomic inline.
    text: []const u8,
    /// Every glyph in logical order, with its pen position on the long
    /// line. A glyph's cluster is its offset in `text`.
    glyphs: []const text.ShapedGlyph,
    /// For each glyph, the unit it comes from.
    owners: []const u32,
    units: []const Unit,
    boxes: []const Box,
    /// Where a line may end. The last is the end of the paragraph.
    breaks: []const wrap.Break,
    /// The embedding level of each glyph, by UAX #9, or nothing when every
    /// level is 0 and a line reads as it stands on the long line.
    levels: []const bidi.Level = &.{},
    /// The paragraph's level: odd when it reads right to left.
    base_level: bidi.Level = 0,
    /// The level of the text after each forced break, where any differs
    /// from `base_level`, in the order of the text.
    levels_after: []const LevelAfter = &.{},
    /// The isolate controls that `unicode-bidi` places in the text, in the
    /// order they stand there.
    isolates: []const bidi.Isolate = &.{},
    /// For each glyph when the paragraph has levels, or nothing: how far
    /// it stands off its pen, its `x` less the pen. The stack's offset of a
    /// glyph shaped right to left counts against its pen.
    offsets: []const f32 = &.{},
    /// Device pixels for each logical pixel, which a `vertical-align` of a
    /// length is given in.
    scale: f32 = 1,
    /// The stretches of glyphs that the stack drew in a face other than
    /// their run's, which most paragraphs have none of.
    fallbacks: []const Fallback = &.{},

    /// The level of the bidi paragraph that holds glyph `first`, which
    /// starts a line.
    fn levelAt(content: Content, first: u32) bidi.Level {
        if (content.levels_after.len == 0 or first >= content.glyphs.len) return content.base_level;
        const at = std.sort.partitionPoint(LevelAfter, content.levels_after, content.glyphs[first].cluster, LevelAfter.startsBy);
        return if (at == 0) content.base_level else content.levels_after[at - 1].level;
    }

    /// Whether box `b`, which holds no glyph, holds a forced break.
    fn isAroundBreak(content: Content, b: u32) bool {
        for (content.fallbacks) |fallback| {
            if (!fallback.is_break or fallback.first != content.boxes[b].first) continue;
            if (isAround(content.boxes, b, fallback.box)) return true;
        }
        return false;
    }

    /// The byte that glyph `glyph` starts at, or the end of the text past the
    /// last glyph.
    fn clusterAt(content: Content, glyph: u32) u32 {
        return if (glyph < content.glyphs.len) content.glyphs[glyph].cluster else @intCast(content.text.len);
    }

    /// Whether the line that starts at glyph `first` reads right to left.
    pub fn isRightToLeft(content: Content, first: u32) bool {
        return content.levelAt(first) & 1 == 1;
    }

    /// Whether glyph `g` is a space that leaves no room at the end of a line,
    /// in the inline boxes around it either, as a collapsible one and an ogham
    /// space mark beside it go there (css-text-3 §4.1.2), or the placeholder of
    /// a float or of a forced break.
    inline fn isRemovable(content: Content, g: u32) bool {
        const cluster = content.glyphs[g].cluster;
        if (cluster >= content.text.len) return false;
        if (content.text[cluster] != ' ') {
            // The first bytes of the two others start few characters.
            if (content.text[cluster] < white_space.ogham[0]) return content.text[cluster] == '\n';
            if (!content.isOgham(g)) return isFloat(content.text, content.glyphs, content.units, content.owners, g);
        }
        const unit = content.units[content.owners[g]];
        return !unit.keeps_spaces and !unit.holds_spaces;
    }

    fn isOgham(content: Content, g: u32) bool {
        return std.mem.startsWith(u8, content.text[content.glyphs[g].cluster..], white_space.ogham);
    }

    /// The first of the glyphs right before `glyph` that `isRemovable` holds
    /// for, and none before `first`, or `glyph` where there is none.
    inline fn removableFrom(content: Content, first: u32, glyph: u32) u32 {
        var from = glyph;
        while (from > first and content.isRemovable(from - 1)) from -= 1;
        return from;
    }

    /// Whether glyph `g` stands for a word separator, where `justify` adds
    /// room, as css-text-3 §7.3 names them.
    inline fn isSeparator(content: Content, g: usize) bool {
        return startsSeparator(content.text, content.glyphs[g].cluster);
    }
};

/// One line box.
pub const Line = struct {
    /// Its glyphs: the first, and one past the last.
    first: u32,
    end: u32,
    /// The pen on the long line where the line starts.
    x: f32,
    /// The width of its content, the white space that hangs at its end
    /// left out.
    width: f32,
    /// Whether wrapping ended it, where a forced break or the paragraph's
    /// end did not.
    is_soft: bool,
    /// The mark it ends in, which `width` counts.
    mark: Marks.Kind = .none,
    /// Whether the mark takes the place of glyphs from `first` up to `end`,
    /// which `Lines.isHidden` tells. Otherwise `end` comes before those it
    /// takes the place of.
    hides_glyphs: bool = false,
    /// Its top, from the top of the paragraph's content box, and its
    /// height.
    top: f32,
    height: f32,
    /// The root inline box's baseline, from the line's top.
    baseline: f32,
    /// How far `text-align` moved the line from the start.
    offset: f32,
    /// What `justify` adds after each word separator.
    stretch: f32,

    /// Its width with what `justify` added after each word separator on
    /// it, which is where its content ends and its mark stands after it.
    pub fn stretchedWidth(line: Line, content: Content) f32 {
        if (line.stretch == 0) return line.width;
        var separators: u32 = 0;
        for (line.first..contentEnd(content, line)) |g| separators += @intFromBool(content.isSeparator(g));
        return line.width + line.stretch * @as(f32, @floatFromInt(separators));
    }

    /// Whether `a` and `b` put the same glyphs at the same places: the
    /// same glyphs, moved by as much, on a baseline at the same height.
    /// The boxes on a line follow from its glyphs, so they stand alike too.
    pub fn isPlacedAlike(a: Line, b: Line) bool {
        return a.first == b.first and a.end == b.end and a.x == b.x and a.offset == b.offset and
            a.stretch == b.stretch and a.top == b.top and a.baseline == b.baseline;
    }

    /// Whether two lines that `isPlacedAlike` holds for show the same glyphs
    /// too, in a paragraph with marks. A line that hides some is like none.
    pub fn isMarkedAlike(a: Line, b: Line) bool {
        return a.mark == b.mark and !a.hides_glyphs and !b.hides_glyphs;
    }
};

/// One part of an inline box on a line: its border box, from the corner of
/// the paragraph's content box. The text of the box that stands together on a
/// line is one part (css-writing-modes-4 §2.4.5).
pub const Fragment = struct {
    /// The box, as an index into `boxes`.
    box: u32,
    /// How many parts of the box come before it on its line, from the side
    /// that the box's direction starts.
    index: u32 = 0,
    rect: geometry.Rect,
    /// Whether it has the left and the right edge of the box.
    has_left: bool = true,
    has_right: bool = true,
    /// The leftmost and the rightmost glyph of a part that has others beside
    /// it, from the first glyph of the line.
    glyphs: ?[2]u32 = null,
};

/// What `text-box-trim` leaves of a paragraph's line boxes (css-inline-3
/// §5.3): how far before the baseline of its first line the content box
/// starts, and how far after the baseline of its last line it ends, in
/// device pixels, each `none` for an edge that is not cut. `text-box-edge`
/// chooses the metric of the font that each is (§5.2).
pub const Trim = struct {
    over: Distance = .none,
    under: Distance = .none,
    /// The same edges for a line that starts or ends a column, where an
    /// element around the text trims that side.
    column_over: Distance = .none,
    column_under: Distance = .none,

    /// A distance from a baseline in the four bytes of its `f32`. Every
    /// paragraph copies a `Trim`, which fits one vector register so.
    pub const Distance = enum(u32) {
        /// The bits of a NaN, which no distance has.
        none = std.math.maxInt(u32),
        _,

        pub fn unwrap(distance: Distance) ?f32 {
            return if (distance == .none) null else @bitCast(@backingInt(distance));
        }

        pub fn fromPixels(pixels: f32) Distance {
            return @fromBackingInt(@as(u32, @bitCast(pixels)));
        }
    };

    pub fn isNone(trim: Trim) bool {
        return trim.over == .none and trim.under == .none;
    }
};

pub const Lines = struct {
    lines: std.ArrayList(Line) = .empty,
    /// For each glyph, its pen on its baseline, from the corner of the
    /// content box. An atomic inline's is the top-left corner of its box.
    positions: std.ArrayList(geometry.Point) = .empty,
    /// Every fragment of every inline box, by line and then by box.
    fragments: std.ArrayList(Fragment) = .empty,
    /// For each unit, the rectangle that holds it on every line it reaches.
    unit_rects: std.ArrayList(geometry.Rect) = .empty,
    /// For each inline box, its first fragment.
    box_rects: std.ArrayList(geometry.Rect) = .empty,
    /// The size of the line boxes: the widest line's content, and their
    /// heights summed.
    size: geometry.Size = .{},
    /// Scratch for each line, by box: where it stands from the root's
    /// baseline, the box whose subtree it aligns with, and that subtree's
    /// top and bottom.
    shifts: std.ArrayList(f32) = .empty,
    roots: std.ArrayList(u32) = .empty,
    extents: std.ArrayList([2]f32) = .empty,
    is_present: std.ArrayList(bool) = .empty,
    /// The boxes on the line in hand but the root, in their order, and those
    /// of the content that hold no glyph, in the order of the glyph they stand
    /// before. Every path but that of a plain paragraph goes over these, so
    /// that a line asks nothing of the boxes on the other lines.
    on_line: std.ArrayList(u32) = .empty,
    empties: std.ArrayList(u32) = .empty,
    /// The margin boxes of the floats that the lines go around, from the
    /// corner of the content box, which layout sets before it asks for the
    /// paragraph's size. Empty for a paragraph with no float beside it.
    around: std.ArrayList(float.Area) = .empty,
    /// Whether the walk of a block formatting context with a float set
    /// `around` in the layout running now.
    is_asked: bool = false,
    /// Whether lines that `text-wrap-style` balances wait for the clamp point.
    is_unbalanced: bool = false,
    /// The height of the line boxes of a paragraph that places floats of its
    /// own, which `size` holds too unless a walk `is_asked`.
    flow_height: f32 = 0,
    /// Room for one line in visual order: its glyphs' levels, pens and
    /// advances, the glyphs from left to right, the place of each in that
    /// order, and the room on the left and on the right of each.
    row_levels: std.ArrayList(bidi.Level) = .empty,
    row_xs: std.ArrayList(f32) = .empty,
    row_advances: std.ArrayList(f32) = .empty,
    row_order: std.ArrayList(u32) = .empty,
    /// Room for the levels and the order of a line's glyphs and the isolate
    /// controls between them, and for the glyph each is, if any.
    isolate_levels: std.ArrayList(bidi.Level) = .empty,
    isolate_order: std.ArrayList(u32) = .empty,
    isolate_glyphs: std.ArrayList(?u32) = .empty,
    row_ranks: std.ArrayList(u32) = .empty,
    row_gaps: std.ArrayList([2]f32) = .empty,
    /// The room that `text-autospace` opens between the glyphs, and that ruby
    /// closes where an annotation hangs over the text beside it, in the order
    /// of the text, which `text/element.zig` finds as it builds the content.
    gaps: std.ArrayList(autospace.Gap) = .empty,
    /// The boxes of the content with their metrics in the look of a first
    /// line that changes them, or none, which `text/typographic.zig` sets.
    /// The paragraph then takes the rare path.
    first_boxes: std.ArrayList(Box) = .empty,
    /// How the lines scale to the paragraph's width, which `text/typographic.zig`
    /// opens as it builds the content, or null where `text-fit` never scaled any.
    fits: ?*text_fit.Fits = null,
    /// The margin box of each float the paragraph declares among its runs,
    /// in device pixels, in the order of their units, which layout sets
    /// before it asks for the paragraph's size, and where `layOut` placed
    /// each, from the corner of the content box. `own` is what the last
    /// layout with floats left, which only a paragraph with floats reads.
    float_sizes: std.ArrayList(PartSize) = .empty,
    own: std.ArrayList(float.Area) = .empty,
    /// How much further down each of those goes than the flow puts it, where
    /// the columns around take it over a break. Empty where none does.
    float_drops: std.ArrayList(f32) = .empty,
    /// How many of `own` come before the place where a clamp cut the lines.
    shown_floats: u32 = 0,
    /// Scratch of `layOutFloating`: the floats of `around` and of `own`.
    areas: std.ArrayList(float.Area) = .empty,
    /// How far the paragraph's lines start in from its start edge, in
    /// device pixels and as a share of its width, as `text-indent` gives
    /// it, which `text/element.zig` sets before it asks for the size. Most
    /// paragraphs indent no line.
    indent: style.text_spacing.Indent = .{},
    /// How the paragraph wraps, as its anchor's `TextSpacing` holds it,
    /// which `text/element.zig` sets as it sets `indent`, with the widths
    /// of the paragraph's hyphen, of the ellipsis of its clamp and of what
    /// `text-overflow` shows. Most paragraphs set none of it, and their
    /// layout reads one comparison of it.
    wrapping: text_wrap.Wrapping = .none,
    hyphen_width: f32 = 0,
    /// The hyphens of the units that have another, in the paragraph's `Marks`.
    own_hyphens: []const OwnHyphen = &.{},
    /// The marks that `hanging-punctuation` hangs at the start of the first
    /// line, by its width, and at each break where one may (css-text-3 §8.2).
    start_hang: f32 = 0,
    hangs: std.ArrayList(hanging.Hang) = .empty,
    /// The inline boxes inside which no line ends that has another place to
    /// end (css-text-4 §5.2).
    avoids: std.ArrayList(Avoid) = .empty,
    /// Its inline boxes whose edges each line repeats, in the order of the
    /// boxes.
    clones: std.ArrayList(Clone) = .empty,
    ellipsis_width: f32 = 0,
    overflow_width: f32 = 0,
    /// The room before the string of `text-overflow` beside each class of
    /// character, which `text-autospace` opens.
    overflow_room: autospace.BeforeString = .none,
    /// The glyphs that the mark of a line in two directions takes the place of,
    /// in rising order.
    hidden: std.ArrayList(u32) = .empty,
    /// Whether the breaks hold one of the kind `hyphen`, as `Shaped.tailored`
    /// says, which `text/element.zig` sets with `wrapping`, so that a line
    /// that ends at a soft hyphen looks for no break by the patterns in a
    /// paragraph that has none.
    has_patterns: bool = false,
    /// Whether the breaks hold one of the kind `after_solidus`, as
    /// `Shaped.tailored` says, which `noteRare` keeps, since only
    /// `cutWrapped` and `Cutter.nextWrapped` rank it below the others.
    has_after_solidus: bool = false,
    /// Whether the content needs `is_rare` at any width, as `noteRare` says.
    is_content_rare: bool = false,
    /// Whether `indent` or `wrapping` asks anything, a fallback face drew
    /// in the content, or a break follows a solidus, which
    /// `text/element.zig` sets with them, so that `layOut` tells a plain
    /// paragraph from one that needs any of them by one load.
    is_rare: bool = false,
    /// Whether the line that `endLine` ended last was too wide for its room.
    is_too_wide: bool = false,
    /// The most lines the clamp of a block around the paragraph leaves it
    /// once the texts before it took theirs, and whether that block goes on
    /// past them, so that the last line kept ends in the clamp's ellipsis,
    /// which `text/element.zig` sets for a paragraph that `wrapping`
    /// clamps.
    max_lines: u32 = std.math.maxInt(u32),
    goes_on: bool = false,
    /// Whether the content holds ideographs and `justify` spreads it, which
    /// `text-justify: auto` does beside each of them.
    has_ideographs: bool = false,
    /// Whether `justify` spreads content that holds a preserved tab, whose
    /// stop no room before it may move.
    has_tabs: bool = false,
    /// Whether the content holds an ogham space mark.
    has_ogham: bool = false,
    /// Whether `justify.spread` moved glyphs, of which their line says nothing.
    is_spread: bool = false,
    /// For each unit and then each inline box, which places its `text-justify`
    /// spreads, where one of a paragraph that `justify` spreads differs from
    /// the paragraph's own, or nothing.
    reaches: std.ArrayList(justify.Reach) = .empty,
    /// The edges that `text-box-trim` cuts the line boxes to, which
    /// `text/element.zig` sets for a paragraph that holds the first or the
    /// last line of an element that trims, with `is_rare`. Most paragraphs
    /// are cut at neither edge.
    trim: Trim = .{},
    /// Whether the paragraph holds nothing that makes a line box, as
    /// `Shaped.is_phantom` says, which `text/element.zig` sets with `is_rare`.
    is_phantom: bool = false,
    /// Whether the last line holds floats alone, as `Shaped.ends_in_floats`
    /// says.
    ends_in_floats: bool = false,
    /// Whether the ascenders of the lines point to the block's end, as
    /// `WritingMode.hasFlippedLines` says, which `text/element.zig` sets with
    /// `is_rare`.
    is_flipped: bool = false,
    /// The bases of the paragraph with their annotations, and what the last two
    /// lines that `ruby.makeRoom` grew have below them.
    rubies: std.ArrayList(ruby.Column) = .empty,
    /// The block-level boxes among the runs, in order, and their margins.
    blocks: std.ArrayList(block_item.Item) = .empty,
    block_flow: block_item.Flow = .{},
    ruby_below: [2]ruby.Below = @splat(.{}),
    /// How many lines the paragraph had before a clamp cut them, which the
    /// texts after it inside a clamped block count against the clamp.
    natural_count: u32 = 0,

    pub const empty: Lines = .{};

    /// Keeps what of the content just shaped, whose breaks are `tailored`,
    /// takes the lines down the rare path at any width: a break after a
    /// solidus, a first line whose look changes the metrics of its boxes, a
    /// mark that hangs, a box that avoids a break inside, one whose edges every
    /// line repeats, a block-level box, an ogham space mark, lines that
    /// `text-fit` scales, and more than `most_plain_boxes` of its `box_count`.
    pub fn noteRare(lines: *Lines, tailored: Tailored, box_count: usize) void {
        lines.has_after_solidus = tailored.after_solidus;
        lines.is_content_rare = tailored.after_solidus or lines.first_boxes.items.len != 0 or lines.hangs.items.len != 0 or
            lines.start_hang != 0 or lines.avoids.items.len != 0 or lines.clones.items.len != 0 or lines.has_ogham or
            lines.blocks.items.len != 0 or lines.fitsOf().state != .off or box_count > most_plain_boxes;
    }

    /// The most boxes of a plain paragraph. Each of its lines asks every box
    /// whether it is there, which costs less than a list of those that are up to
    /// about this many.
    const most_plain_boxes = 32;

    pub fn deinit(lines: *Lines, gpa: Allocator) void {
        lines.lines.deinit(gpa);
        lines.hidden.deinit(gpa);
        lines.isolate_levels.deinit(gpa);
        lines.isolate_order.deinit(gpa);
        lines.isolate_glyphs.deinit(gpa);
        lines.positions.deinit(gpa);
        lines.fragments.deinit(gpa);
        lines.unit_rects.deinit(gpa);
        lines.box_rects.deinit(gpa);
        lines.shifts.deinit(gpa);
        lines.roots.deinit(gpa);
        lines.extents.deinit(gpa);
        lines.is_present.deinit(gpa);
        lines.on_line.deinit(gpa);
        lines.empties.deinit(gpa);
        lines.around.deinit(gpa);
        lines.row_levels.deinit(gpa);
        lines.row_xs.deinit(gpa);
        lines.reaches.deinit(gpa);
        lines.row_advances.deinit(gpa);
        lines.row_order.deinit(gpa);
        lines.row_ranks.deinit(gpa);
        lines.row_gaps.deinit(gpa);
        lines.gaps.deinit(gpa);
        lines.hangs.deinit(gpa);
        lines.avoids.deinit(gpa);
        lines.clones.deinit(gpa);
        lines.rubies.deinit(gpa);
        lines.blocks.deinit(gpa);
        lines.first_boxes.deinit(gpa);
        if (lines.fits) |fits| {
            fits.deinit(gpa);
            gpa.destroy(fits);
        }
        lines.float_sizes.deinit(gpa);
        lines.float_drops.deinit(gpa);
        lines.own.deinit(gpa);
        lines.areas.deinit(gpa);
        lines.* = undefined;
    }

    /// Cuts `content` into line boxes no wider than `limit` where it can,
    /// and aligns each as `text_align` says within `limit`. An infinite
    /// limit cuts only at forced breaks and aligns every line to the start.
    ///
    /// Asserts that `content` has a box at index 0 and ends in a mandatory
    /// break.
    pub fn layOut(lines: *Lines, gpa: Allocator, content: Content, limit: f32, text_align: TextAlign) Allocator.Error!void {
        assert(content.boxes.len != 0);
        assert(content.breaks[content.breaks.len - 1].mandatory);
        const box_count = content.boxes.len;
        try lines.positions.resize(gpa, content.glyphs.len);
        try lines.unit_rects.resize(gpa, content.units.len);
        try lines.box_rects.resize(gpa, box_count);
        // Atomic inlines may align with their own subtree, so the scratch
        // has a place after the boxes for each unit.
        const places = box_count + content.units.len;
        try lines.shifts.resize(gpa, places);
        try lines.roots.resize(gpa, places);
        try lines.extents.resize(gpa, places);
        try lines.is_present.resize(gpa, box_count);
        @memset(lines.unit_rects.items, empty_rect);
        @memset(lines.box_rects.items, empty_rect);
        lines.fragments.clearRetainingCapacity();
        const side = text_align.physical(content.isRightToLeft(0));
        if (lines.around.items.len != 0 or lines.float_sizes.items.len != 0 or lines.is_rare) return @call(.never_inline, layOutRare, .{ lines, gpa, content, limit, text_align });
        if (content.levels.len != 0) return @call(.never_inline, layOutReordered, .{ lines, gpa, content, limit, side });
        try cut(gpa, content.breaks, limit, &lines.lines);

        var top: f32 = 0;
        var widest: f32 = 0;
        const last = lines.lines.items.len - 1;
        var on: OnLine = .start;
        // Forced in line, since `layOutAround` calls them too: out of line they
        // cost the benchmark's warm paragraph 1% more instructions a frame.
        for (lines.lines.items, 0..) |*line, index| {
            line.top = top;
            on.advance(content.units, line.*);
            @call(.always_inline, stack, .{ lines, content, line, lines.lines.items[0..index], index == last, on, false });
            @call(.always_inline, alignLine, .{ content, line, limit, side, index == last });
            try @call(.always_inline, place, .{ lines, gpa, content, line.*, {}, index == last, on, false });
            top += line.height;
            widest = @max(widest, line.width);
        }
        lines.size = .{ .w = widest, .h = top };
    }

    /// `layOut` for a paragraph whose lines go around floats, are
    /// indented, or wrap as its anchor's wrapping says.
    fn layOutRare(lines: *Lines, gpa: Allocator, content: Content, limit: f32, text_align: TextAlign) Allocator.Error!void {
        lines.is_spread = false;
        try lines.listBoxes(gpa, content.boxes);
        if (lines.around.items.len != 0 or lines.float_sizes.items.len != 0) {
            try lines.layOutAround(gpa, content, limit, text_align);
        } else if (lines.fitsOf().isActive() and lines.canFit(limit)) {
            if (lines.fits.?.state == .finding) return lines.noteFits(gpa, content, limit);
            try lines.layOutFitted(gpa, content, limit, text_align);
        } else {
            try lines.layOutWrapped(gpa, content, limit, text_align);
        }
        // `text-overflow` changes no line's width for the least one (css-overflow-4 §4.1).
        const is_least = limit <= 0 and lines.wrapping.overflow == .ellipsis;
        if (is_least or ((limit <= 0 or std.math.isInf(limit)) and (lines.startOf(limit, true, false) < 0 or lines.startOf(limit, false, false) < 0))) {
            lines.size.w = @max(lines.size.w, lines.widestPiece(content, limit));
        }
        if (lines.rubies.items.len != 0) ruby.growLast(lines, content.boxes);
        if (lines.blocks.items.len != 0) {
            block_item.finish(lines);
            block_item.coverBoxes(lines, content);
        }
        // A line clamp can leave a paragraph no line.
        if (lines.first_boxes.items.len != 0 and lines.lines.items.len != 0) lines.fitFirst(content.boxes);
        if (lines.is_flipped) lines.flipUnits(content);
        if (@abs(lines.indent.length.distance.px) > farthest) lines.holdRects();
        if (lines.has_ogham) try lines.hideOgham(gpa, content);
        if (!lines.trim.isNone()) lines.trimEdges();
        if (lines.is_phantom) lines.flatten(content.boxes[0]);
    }

    /// Starts `on_line` with no box, and finds the `empties` among `boxes`.
    fn listBoxes(lines: *Lines, gpa: Allocator, boxes: []const Box) Allocator.Error!void {
        @memset(lines.is_present.items, false);
        lines.on_line.clearRetainingCapacity();
        try lines.on_line.ensureTotalCapacity(gpa, boxes.len);
        lines.empties.clearRetainingCapacity();
        for (boxes[1..], 1..) |box, b| {
            if (box.first == box.end) try lines.empties.append(gpa, @intCast(b));
        }
        // They come in the order of the text, but for the box of a
        // `::first-letter`.
        std.sort.insertion(u32, lines.empties.items, boxes, startsEarlier);
    }

    fn startsEarlier(boxes: []const Box, a: u32, b: u32) bool {
        return boxes[a].first < boxes[b].first;
    }

    /// Puts box `b` and the boxes around it on the line, and in `on_line`.
    fn putOn(lines: *Lines, boxes: []const Box, b: u32) void {
        var at = b;
        while (!lines.is_present.items[at]) : (at = boxes[at].parent) {
            lines.is_present.items[at] = true;
            lines.on_line.appendAssumeCapacity(at);
        }
    }

    /// Hides the ogham space marks that go at the end of a line, the one space
    /// with a stroke to draw (css-text-3 §4.1.2).
    noinline fn hideOgham(lines: *Lines, gpa: Allocator, content: Content) Allocator.Error!void {
        for (lines.lines.items) |*line| {
            for (removedFrom(content, line.*)..line.end) |g| {
                if (!content.isOgham(@intCast(g)) or lines.isHidden(@intCast(g))) continue;
                line.hides_glyphs = true;
                const at = std.sort.lowerBound(u32, lines.hidden.items, @as(u32, @intCast(g)), orderGlyph);
                try lines.hidden.insert(gpa, at, @intCast(g));
            }
        }
    }

    /// Makes the lines phantoms, with no height (css-inline-3 §2.3) and none of
    /// the leading of `root`. Their inline boxes stand at the top, with no
    /// height either.
    noinline fn flatten(lines: *Lines, root: Box) void {
        for (lines.lines.items) |*line| {
            const leading = line.baseline - root.ascent;
            for (lines.fragments.items) |*fragment| {
                fragment.rect.y = line.top;
                fragment.rect.h = 0;
            }
            for (lines.box_rects.items) |*rect| {
                rect.y = line.top;
                rect.h = 0;
            }
            line.baseline -= leading;
            line.height = 0;
        }
        lines.flow_height = 0;
        lines.settleHeight();
    }

    /// Holds the rectangles that a far indent moved to `farthest`, past the
    /// edge of any window, where the rectangle around them and the texts
    /// beside them keeps its near edge.
    noinline fn holdRects(lines: *Lines) void {
        for ([_][]geometry.Rect{ lines.unit_rects.items, lines.box_rects.items }) |rects| {
            for (rects) |*rect| rect.x = std.math.clamp(rect.x, -farthest, farthest);
        }
    }

    /// The farthest an f32 holds with half a pixel to spare.
    const farthest: f32 = 1 << 22;

    /// Fits the fragments of `boxes` on the first line, which `place` made
    /// from the boxes' own metrics, to their metrics in its look.
    noinline fn fitFirst(lines: *Lines, boxes: []const Box) void {
        const end = lines.lines.items[0].end;
        var last: u32 = 0;
        for (lines.fragments.items) |*fragment| {
            const b = fragment.box;
            // The fragments of a line go by their boxes, and a box that
            // starts on another line has none here.
            if (b < last or (b == last and fragment.index == 0) or boxes[b].first > end) return;
            last = b;
            const in_look = lines.first_boxes.items[b];
            fragment.rect.y += if (lines.is_flipped) boxes[b].descent - in_look.descent else boxes[b].ascent - in_look.ascent;
            fragment.rect.y += boxes[b].padding.top - in_look.padding.top;
            fragment.rect.h += in_look.ascent + in_look.descent - boxes[b].ascent - boxes[b].descent;
            fragment.rect.h += in_look.padding.top + in_look.padding.bottom - boxes[b].padding.top - boxes[b].padding.bottom;
            if (fragment.index == 0) lines.box_rects.items[b] = fragment.rect;
        }
    }

    /// Cuts the line boxes to `trim`, as css-inline-3 §5.3 trims a block
    /// container: the lines move up so that the first line's over edge is the
    /// content box's top, and the height ends at the last line's under edge.
    /// The floats the paragraph placed among its lines move with them, and those
    /// that end it alone with its end. Out of line, as few paragraphs trim.
    noinline fn trimEdges(lines: *Lines) void {
        const items = lines.lines.items;
        const boxes = lines.lineBoxes();
        if (boxes.len == 0) return;
        const last = boxes[boxes.len - 1];
        const start = if (lines.trim.over.unwrap()) |over| items[0].top + items[0].baseline - over else 0;
        const end = if (lines.trim.under.unwrap()) |under| last.height - last.baseline - under else 0;
        lines.size.h -= start + end;
        lines.flow_height -= start + end;
        defer if (lines.float_sizes.items.len != 0) lines.settleHeight();
        if (boxes.len != items.len) {
            const after = &items[boxes.len];
            for (lines.own.items) |*area| {
                if (area.top < after.top) continue;
                area.top -= end;
                area.bottom -= end;
            }
            after.top -= end;
        }
        if (start == 0) return;
        for (items) |*line| line.top -= start;
        for (lines.positions.items) |*position| position.y -= start;
        for (lines.fragments.items) |*fragment| fragment.rect.y -= start;
        for (lines.unit_rects.items) |*rect| rect.y -= start;
        for (lines.box_rects.items) |*rect| rect.y -= start;
        for (lines.own.items) |*area| {
            area.top -= start;
            area.bottom -= start;
        }
    }

    /// `layOut` for a paragraph with no float beside it whose anchor sets how
    /// it wraps or indents it: `text-indent`, `overflow-wrap`, `text-wrap-style`,
    /// `hyphens`, `line-clamp`, `text-overflow`, `text-align-last` and
    /// `text-justify`.
    fn layOutWrapped(lines: *Lines, gpa: Allocator, content: Content, limit: f32, text_align: TextAlign) Allocator.Error!void {
        const wrapping = lines.wrapping;
        lines.hidden.clearRetainingCapacity();
        const uses_emergency = usesEmergency(wrapping, limit);
        const rooms: Rooms = .{ .limit = limit, .indent = lines.indent, .width = limit, .start_hang = lines.start_hang };
        const hyphen: Hyphen = .of(lines, content);
        try cutWrapped(gpa, content.breaks, rooms, uses_emergency, hyphen, .{}, &lines.lines);
        if (wrapping.style == .pretty) prettyLines(content.breaks, rooms.of(false, false), hyphen, lines.lines.items);
        const intrinsic = if (wrapping.isClamped() and (limit <= 0 or std.math.isInf(limit))) lines.widestCut() else null;
        const is_clamped = lines.clamp();
        if (wrapping.style == .balance and !lines.is_unbalanced) try lines.balance(gpa, content, rooms, uses_emergency, hyphen, is_clamped);
        if (lines.lines.items.len == 0) {
            lines.size = .{};
            return;
        }
        const last = lines.lines.items.len - 1;
        var top: f32 = 0;
        var widest: f32 = 0;
        var on: OnLine = .start;
        var is_after_break = false;
        for (lines.lines.items, 0..) |*line, index| {
            const is_block = lines.isBlockAt(content, line.first);
            const by = if (is_block) 0 else lines.startOf(limit, index == 0, is_after_break);
            const room = limit - by;
            is_after_break = !line.is_soft;
            const is_last = index == last;
            hyphen.mark(line, room);
            if (!line.is_soft) holdEndSpaces(content, line, line.end, room, hyphen.clones);
            const end = line.end;
            if (!is_block) try lines.endLine(gpa, content, line, room, is_last and (is_clamped or lines.goes_on));
            line.top = top;
            on.advance(content.units, line.*);
            lines.stack(content, line, lines.lines.items[0..index], is_last and !is_clamped, on, true);
            if (line.mark == .overflow) lines.stackHidden(content, line, lines.lines.items[0..index], end, is_last and !is_clamped, on);
            // A clamped paragraph's last line shown is no last line of the
            // paragraph, which goes on past it.
            try lines.alignAndPlace(gpa, content, line, if (content.isRightToLeft(line.first)) 0 else by, room, text_align, end, is_last, is_last and !is_clamped, on);
            top += line.height;
            widest = @max(widest, by + line.width);
        }
        lines.size = .{ .w = intrinsic orelse widest, .h = top };
    }

    /// How the lines scale, for a paragraph that scales none too.
    pub fn fitsOf(lines: *const Lines) *const text_fit.Fits {
        return lines.fits orelse &text_fit.Fits.none;
    }

    /// Whether `text-fit` scales the lines of the paragraph where it is `limit`
    /// wide: not while its lines size it, nor beside a float, which may give a
    /// line another room as the lines before it grow (css-text-5 §1.1).
    fn canFit(lines: *const Lines, limit: f32) bool {
        return limit > 0 and !std.math.isInf(limit) and lines.around.items.len == 0;
    }

    /// Goes on with the factors of `text-fit` from the lines just laid out
    /// `limit` wide from content `contents`, and returns whether the paragraph
    /// is to be laid out again.
    pub fn stepFits(lines: *Lines, contents: u32, limit: f32) bool {
        const fits = lines.fits orelse return false;
        return fits.step(.{
            .contents = contents,
            .limit = limit,
            .can_fit = lines.canFit(limit),
            .max_lines = lines.max_lines,
            .goes_on = lines.goes_on,
            .is_unbalanced = lines.is_unbalanced,
        });
    }

    /// Cuts the lines of a paragraph that `text-fit` scales as `layOutWrapped`
    /// does, places none, and notes where each ends, its room and its width.
    noinline fn noteFits(lines: *Lines, gpa: Allocator, content: Content, limit: f32) Allocator.Error!void {
        const wrapping = lines.wrapping;
        const fits = lines.fits.?;
        lines.size = .{};
        lines.hidden.clearRetainingCapacity();
        const uses_emergency = usesEmergency(wrapping, limit);
        const rooms: Rooms = .{ .limit = limit, .indent = lines.indent, .width = limit, .start_hang = lines.start_hang };
        const hyphen: Hyphen = .of(lines, content);
        try cutWrapped(gpa, content.breaks, rooms, uses_emergency, hyphen, .{}, &lines.lines);
        if (wrapping.style == .pretty) prettyLines(content.breaks, rooms.of(false, false), hyphen, lines.lines.items);
        fits.is_clamped = lines.clamp();
        if (wrapping.style == .balance and !lines.is_unbalanced) try lines.balance(gpa, content, rooms, uses_emergency, hyphen, fits.is_clamped);
        const count = lines.lines.items.len;
        fits.lines.clearRetainingCapacity();
        try fits.lines.ensureTotalCapacity(gpa, count);
        var is_after_break = false;
        for (lines.lines.items, 0..) |*line, index| {
            const room = limit - lines.startOf(limit, index == 0, is_after_break);
            is_after_break = !line.is_soft;
            const end = content.clusterAt(line.end);
            hyphen.mark(line, room);
            const ends_clamp = index + 1 == count and (fits.is_clamped or lines.goes_on) and wrapping.clamp.has_ellipsis;
            const shown: ?wrap.Break = if (ends_clamp) lines.blockEllipsisEnd(content, line.*, room) else null;
            if (shown) |at| lines.endAt(content, line, at, .ellipsis);
            const width = fittedWidth(content, line.*);
            fits.lines.appendAssumeCapacity(.{
                .end = end,
                .shown_end = if (shown) |at| content.clusterAt(at.glyph) else text_fit.Fits.whole,
                .is_soft = line.is_soft or (index == 0 and end == fits.first_end),
                .holds_text = holdsText(content, line.*),
                .room = room,
                .own_width = width,
                .width = width,
            });
        }
    }

    /// `layOutWrapped` for lines that `noteFits` cut and whose content was
    /// built at their factors: it ends each where that did, whatever its width.
    noinline fn layOutFitted(lines: *Lines, gpa: Allocator, content: Content, limit: f32, text_align: TextAlign) Allocator.Error!void {
        const fits = lines.fits.?;
        lines.hidden.clearRetainingCapacity();
        const hyphen: Hyphen = .of(lines, content);
        try cutAtFits(gpa, content, hyphen, fits.lines.items, &lines.lines);
        const last = lines.lines.items.len - 1;
        var top: f32 = 0;
        var widest: f32 = 0;
        var on: OnLine = .start;
        var is_after_break = false;
        for (lines.lines.items, fits.lines.items, 0..) |*line, *fit, index| {
            var own = content;
            own.boxes = fits.boxesOf(index, content.boxes);
            const is_block = lines.isBlockAt(content, line.first);
            const by = if (is_block) 0 else lines.startOf(limit, index == 0, is_after_break);
            const room = limit - by;
            is_after_break = !line.is_soft;
            const is_last = index == last;
            const is_end = is_last and !fits.is_clamped;
            hyphen.mark(line, room);
            const end = line.end;
            if (fit.shown_end != text_fit.Fits.whole) {
                lines.endAt(content, line, lines.shownEnd(content, line.*, fit.shown_end), .ellipsis);
                fit.width = fittedWidth(content, line.*);
            } else {
                fit.width = fittedWidth(content, line.*);
                if (!line.is_soft) holdEndSpaces(content, line, end, room, hyphen.clones);
                if (!is_block) try lines.endLine(gpa, content, line, room, is_last and (fits.is_clamped or lines.goes_on));
            }
            line.top = top;
            on.advance(content.units, line.*);
            lines.stack(own, line, lines.lines.items[0..index], is_end, on, true);
            if (line.mark == .overflow) lines.stackHidden(own, line, lines.lines.items[0..index], end, is_end, on);
            try lines.alignAndPlace(gpa, own, line, if (content.isRightToLeft(line.first)) 0 else by, room, text_align, end, is_last, is_end, on);
            top += line.height;
            widest = @max(widest, by + line.width);
        }
        lines.size = .{ .w = widest, .h = top };
    }

    /// Where the ellipsis of a clamp goes on `line`, which `noteFits` put before
    /// the glyph of byte `offset`.
    fn shownEnd(lines: *const Lines, content: Content, line: Line, offset: u32) wrap.Break {
        if (offset >= content.clusterAt(line.end)) return lines.blockEllipsisEnd(content, line, std.math.inf(f32));
        for (content.breaks[std.sort.partitionPoint(wrap.Break, content.breaks, line.first, isBreakBefore)..]) |b| {
            if (content.clusterAt(b.glyph) > offset) break;
            if (content.clusterAt(b.glyph) == offset and b.kind != .emergency) return b;
        }
        var glyph = line.first;
        while (glyph < line.end and content.glyphs[glyph].cluster < offset) glyph += 1;
        const right = lastRight(content, line.first, glyph);
        return .{ .glyph = glyph, .x = right, .content_end = right, .mandatory = true };
    }

    /// The width of the widest line that the cut made, before a clamp drops any
    /// or an ellipsis joins one, which change no intrinsic size of the block
    /// (css-overflow-4 §4.2, §5.3.2).
    noinline fn widestCut(lines: *const Lines) f32 {
        var widest: f32 = 0;
        for (lines.lines.items) |line| widest = @max(widest, line.width);
        return widest;
    }

    /// The width of the widest piece of `content` that no line breaks inside,
    /// with the indent of a line that it starts. A negative indent lets pieces
    /// share a line of no width, where the least width of a paragraph takes
    /// every break (css-sizing-3 §2.1).
    noinline fn widestPiece(lines: *const Lines, content: Content, limit: f32) f32 {
        const uses_emergency = usesEmergency(lines.wrapping, 0);
        const hyphen: Hyphen = .of(lines, content);
        var widest: f32 = 0;
        var first: u32 = 0;
        var x: f32 = 0;
        var is_after_break = false;
        for (content.breaks) |b| {
            if (b.kind == .emergency and !uses_emergency) continue;
            const start = if (lines.isBlockAt(content, first)) 0 else lines.startOf(limit, first == 0, is_after_break);
            widest = @max(widest, start + b.content_end + hyphen.after(b) - x);
            first = b.glyph;
            x = hyphen.startAfter(b);
            is_after_break = b.mandatory;
        }
        return widest;
    }

    /// Shortens `line` to end in what `text-overflow` shows within `room`
    /// where it is too wide, or in the ellipsis of `line-clamp` or of
    /// `text-overflow` where it is the last line shown of a clamp, which
    /// `ends_clamp` says.
    fn endLine(lines: *Lines, gpa: Allocator, content: Content, line: *Line, room: f32, ends_clamp: bool) Allocator.Error!void {
        const wrapping = lines.wrapping;
        lines.is_too_wide = false;
        if (ends_clamp and wrapping.clamp.has_ellipsis) return lines.endAt(content, line, lines.blockEllipsisEnd(content, line.*, room), .ellipsis);
        lines.is_too_wide = wrapping.overflow == .ellipsis and line.width > room + wrap.tolerance;
        if (lines.is_too_wide or (ends_clamp and wrapping.overflow == .ellipsis)) try lines.endInOverflow(gpa, content, line, room);
    }

    /// Aligns `line` within `room` as `text-align` and the paragraph's
    /// `text-align-last` and `text-justify` say, moves it `left` from the
    /// start of the content box, and places it. It ended at glyph `end` before a
    /// mark cut it. `is_end` says whether it ends the paragraph, which the last
    /// line a clamp keeps does not.
    fn alignAndPlace(lines: *Lines, gpa: Allocator, content: Content, line: *Line, left: f32, room: f32, text_align: TextAlign, end: u32, is_last: bool, is_end: bool, on: OnLine) Allocator.Error!void {
        const wrapping = lines.wrapping;
        const is_last_like = is_end or !line.is_soft;
        const side = lineAlign(text_align, wrapping, is_last_like).physical(content.isRightToLeft(line.first));
        if (is_last_like and side == .justify and wrapping.align_last == .justify) {
            // `text-align-last: justify` justifies the lines that
            // `justify` alone leaves at the start.
            const was_soft = line.is_soft;
            line.is_soft = true;
            alignLine(content, line, room, side, false);
            line.is_soft = was_soft;
        } else {
            alignLine(content, line, room, side, is_end);
        }
        line.offset += left;
        const reach: justify.Reach = if (side != .justify or (is_last_like and wrapping.align_last != .justify)) .separators else switch (wrapping.justify) {
            .inter_character => .all,
            .auto => if (lines.has_ideographs) .ideographs else .separators,
            .none, .inter_word => .separators,
        };
        const spreads = reach != .separators or (side == .justify and (lines.has_tabs or lines.reaches.items.len != 0) and (!is_last_like or wrapping.align_last == .justify));
        if (spreads) line.stretch = 0;
        const first_fragment = lines.fragments.items.len;
        const is_cut = lines.isCut(line.*);
        if (is_cut) {
            try lines.placeCut(gpa, content, line, left, room, end, is_last, on);
        } else if (content.levels.len != 0) {
            try lines.placeReordered(gpa, content, line.*, is_last, on, .all);
        } else {
            try lines.place(gpa, content, line.*, {}, is_last, on, true);
        }
        if (lines.clones.items.len != 0 and !is_cut) lines.placeClones(content, line.*, first_fragment);
        if (spreads and !(is_cut and lines.is_too_wide) and room - line.width >= 1) try justify.spread(lines, gpa, &content, line.*, lines.spreadEnd(content, line.*), room, line.offset - left, reach, first_fragment);
        if (lines.is_flipped) lines.flipLine(content, line, first_fragment);
    }

    /// Whether the boxes on `line` go on under the mark it ends in: that of
    /// `text-overflow`, which leaves the layout as it was (css-overflow-4 §4.1), and
    /// of `-webkit-line-clamp`, as browsers have it.
    pub fn isCut(lines: *const Lines, line: Line) bool {
        return line.mark == .overflow or (lines.wrapping.clamp.is_legacy and line.mark.hasEllipsis());
    }

    /// Places `line`, which ended at glyph `end` before a mark cut it. A line
    /// that was too wide starts where it did, and the boxes on it reach as far as
    /// they did.
    noinline fn placeCut(lines: *Lines, gpa: Allocator, content: Content, line: *Line, left: f32, room: f32, end: u32, is_last: bool, on: OnLine) Allocator.Error!void {
        if (lines.is_too_wide) {
            line.offset = left + if (content.isRightToLeft(line.first)) room - line.width else 0;
            line.stretch = 0;
        }
        var whole = line.*;
        whole.end = end;
        whole.mark = .none;
        whole.hides_glyphs = false;
        if (content.levels.len == 0) {
            const first_fragment = lines.fragments.items.len;
            try lines.place(gpa, content, line.*, whole, is_last, on, true);
            if (lines.clones.items.len == 0) return;
            whole.width = lastRight(content, line.first, contentEnd(content, whole)) - line.x + Clone.after(lines.clones.items, end);
            return lines.placeClones(content, whole, first_fragment);
        }
        try lines.placeReordered(gpa, content, whole, is_last, on, .boxes);
        lines.hideBoxes(content, line.end);
        try lines.placeReordered(gpa, content, line.*, is_last, on, .glyphs);
    }

    /// Takes the boxes that start at glyph `end` or after it from the line.
    fn hideBoxes(lines: *Lines, content: Content, end: u32) void {
        for (lines.on_line.items) |b| {
            if (content.boxes[b].first >= end) lines.is_present.items[b] = false;
        }
    }

    /// Mirrors about its middle what stands on `line`, whose ascenders point to
    /// the block's end, with its fragments from `first_fragment` on: `stack`
    /// and `place` put the line as though they pointed to its start.
    noinline fn flipLine(lines: *Lines, content: Content, line: *Line, first_fragment: usize) void {
        const sum = 2 * line.top + line.height;
        for (lines.positions.items[line.first..line.end], content.owners[line.first..line.end]) |*position, owner| {
            const unit = content.units[owner];
            position.y = sum - position.y - if (unit.is_atomic) unit.height else 0;
        }
        for (lines.fragments.items[first_fragment..]) |*fragment| {
            const first = &lines.box_rects.items[fragment.box];
            const is_first = std.meta.eql(first.*, fragment.rect);
            const padding = content.boxes[fragment.box].padding;
            fragment.rect.y = sum - fragment.rect.y - fragment.rect.h + padding.bottom - padding.top;
            if (is_first) first.* = fragment.rect;
        }
        line.baseline = line.height - line.baseline;
    }

    /// Puts the rectangle of each unit where `flipLine` left its glyphs.
    noinline fn flipUnits(lines: *Lines, content: Content) void {
        const rects = lines.unit_rects.items;
        // One of a negative height holds no line yet.
        for (rects) |*rect| rect.h = -1;
        var on: OnLine = .start;
        for (lines.lines.items) |line| {
            on.advance(content.units, line);
            for (content.units[on.first..on.end], rects[on.first..on.end]) |unit, *rect| {
                const first = @max(unit.first, line.first);
                if (first >= @min(unit.end, line.end)) continue;
                const pen = lines.positions.items[first].y;
                const top, const height = if (unit.is_atomic) .{ pen, unit.height } else .{ pen - unit.descent, unit.ascent + unit.descent };
                const bottom = if (rect.h < 0) top + height else @max(rect.y + rect.h, top + height);
                rect.y = if (rect.h < 0) top else @min(rect.y, top);
                rect.h = bottom - rect.y;
            }
        }
    }

    /// The lines that are line boxes, which one that holds nothing or floats
    /// alone is not (CSS 2.2 §9.4.2).
    pub fn lineBoxes(lines: *const Lines) []const Line {
        if (lines.is_phantom) return &.{};
        const all = lines.lines.items;
        return all[0 .. all.len - @intFromBool(lines.ends_in_floats and all.len != 0)];
    }

    /// The most lines that `line-clamp` and `max_lines` leave the
    /// paragraph.
    fn mostLines(lines: *const Lines) u32 {
        const own: u32 = if (lines.wrapping.isClamped()) lines.wrapping.clamp.most() else std.math.maxInt(u32);
        return @min(own, lines.max_lines);
    }

    /// Keeps no more lines than `mostLines`, noting how many it had first,
    /// and returns whether it dropped any.
    fn clamp(lines: *Lines) bool {
        const count = lines.lines.items.len;
        lines.natural_count = @intCast(count);
        const most = lines.mostLines();
        if (count <= most) return false;
        lines.lines.items.len = most;
        return true;
    }

    /// Cuts the lines again at the narrowest width that keeps their number, as
    /// `text-wrap-style: balance` asks, for a paragraph of no more than
    /// `wrap.max_balanced_rows` lines. Where a clamp ends at the last line, only
    /// the content the clamp leaves is balanced, with room for its ellipsis
    /// (css-overflow-4 §5.3). Where that would cut the word that starts the
    /// line, the content before the word fills the lines, if it can.
    fn balance(lines: *Lines, gpa: Allocator, content: Content, rooms: Rooms, uses_emergency: bool, hyphen: Hyphen, is_clamped: bool) Allocator.Error!void {
        const count = lines.lines.items.len;
        if (count < 2 or count > wrap.max_balanced_rows or std.math.isInf(rooms.limit)) return;
        const last = lines.lines.items[count - 1];
        if (!is_clamped and !lines.goes_on) return lines.balanceTo(gpa, content.breaks, .{}, rooms, uses_emergency, hyphen, last.is_soft);
        const has_ellipsis = lines.wrapping.clamp.has_ellipsis;
        const is_after_soft = lines.lines.items[count - 2].is_soft;
        const end = if (has_ellipsis) lines.blockEllipsisEnd(content, last, rooms.of(false, !is_after_soft)) else breakAt(content, last.end);
        const cuts_word = has_ellipsis and end.mandatory and end.glyph < last.end;
        if (cuts_word and is_after_soft) {
            try lines.balanceUpTo(gpa, content, breakAt(content, last.first), rooms, uses_emergency, hyphen, true);
            if (lines.lines.items.len == count) return;
            try lines.lines.resize(gpa, count);
        }
        try lines.balanceUpTo(gpa, content, end, rooms, uses_emergency, hyphen, last.is_soft);
    }

    /// `balanceTo` for the content of a clamped paragraph that ends at `end`,
    /// before the block ellipsis where the clamp has one.
    fn balanceUpTo(lines: *Lines, gpa: Allocator, content: Content, end: wrap.Break, rooms: Rooms, uses_emergency: bool, hyphen: Hyphen, is_soft: bool) Allocator.Error!void {
        const mark = if (lines.wrapping.clamp.has_ellipsis) lines.ellipsis_width + hyphen.after(end) else 0;
        var last = end;
        last.mandatory = true;
        last.kind = .soft;
        const breaks = content.breaks[0 .. std.sort.partitionPoint(wrap.Break, content.breaks, end.glyph, isBreakBefore) + 1];
        return lines.balanceTo(gpa, breaks, .{ .last = last, .room = mark }, rooms, uses_emergency, hyphen, is_soft);
    }

    /// Cuts the lines again at `breaks` up to `ending`, at the narrowest width
    /// that gives no more of them than there are. The last one is `is_soft`,
    /// though a clamp cut the paragraph after it.
    fn balanceTo(lines: *Lines, gpa: Allocator, breaks: []const wrap.Break, ending: Ending, rooms: Rooms, uses_emergency: bool, hyphen: Hyphen, is_soft: bool) Allocator.Error!void {
        const count = lines.lines.items.len;
        var low: f32 = 0;
        var high: f32 = rooms.limit;
        var narrower = rooms;
        if (uses_emergency) {
            // A line grows no narrower than a word that fits the room, which
            // only an overflow breaks.
            narrower.limit = 0;
            try cutWrapped(gpa, breaks, narrower, false, hyphen, ending, &lines.lines);
            for (lines.lines.items) |line| low = @max(low, line.width);
            low = @min(low, high);
        }
        for (0..16) |_| {
            narrower.limit = (low + high) / 2;
            try cutWrapped(gpa, breaks, narrower, uses_emergency, hyphen, ending, &lines.lines);
            if (lines.lines.items.len <= count) high = narrower.limit else low = narrower.limit;
        }
        narrower.limit = high;
        try cutWrapped(gpa, breaks, narrower, uses_emergency, hyphen, ending, &lines.lines);
        lines.lines.items[lines.lines.items.len - 1].is_soft = is_soft;
    }

    /// Shortens `line` to the glyphs that leave room for what
    /// `text-overflow` shows within `limit`, in whole clusters, but no shorter
    /// than its first one, which css-overflow-4 §4.1 has clipped.
    noinline fn endInOverflow(lines: *Lines, gpa: Allocator, content: Content, line: *Line, limit: f32) Allocator.Error!void {
        const room = limit - lines.overflow_width;
        const base = content.levelAt(line.first);
        for (content.levels[@min(line.first, content.levels.len)..@min(line.end, content.levels.len)]) |level| {
            if (level != base) return lines.hidePastEnd(gpa, content, line, room);
        }
        var at = clusterEnd(content, line.*, room, true);
        var beside = lines.roomBeforeOverflow(content, line.first, at.glyph);
        if (beside != 0) {
            at = clusterEnd(content, line.*, room - beside, true);
            beside = lines.roomBeforeOverflow(content, line.first, at.glyph);
        }
        if (at.glyph == line.first and line.end > line.first) at = firstClusterEnd(content, line.*);
        lines.endAt(content, line, at, .overflow);
        line.width += beside;
    }

    /// The room that `text-autospace` opens between glyph `end` of a line that
    /// starts at glyph `first`, where the line's content ends, and the string
    /// after it.
    fn roomBeforeOverflow(lines: *const Lines, content: Content, first: u32, end: u32) f32 {
        if (std.meta.eql(lines.overflow_room, .none) or end == first) return 0;
        const cluster = content.glyphs[end - 1].cluster;
        const after = if (end < content.glyphs.len) content.glyphs[end].cluster else content.text.len;
        return if (after > cluster) lines.overflow_room.after(content.text[cluster..after]) else 0;
    }

    /// Fills `row_order` with the glyphs of `line` in visual order, by rules L1
    /// and L2 of UAX #9, each as its index from the line's first.
    fn orderGlyphs(lines: *Lines, gpa: Allocator, content: Content, line: Line) Allocator.Error!void {
        const glyphs = content.glyphs[line.first..line.end];
        try lines.row_levels.resize(gpa, glyphs.len);
        try lines.row_order.resize(gpa, glyphs.len);
        LineCache.lineLevels(content.text, glyphs, content.levels[line.first..line.end], content.levelAt(line.first), lines.row_levels.items);
        if (content.isolates.len != 0) return lines.orderAmongIsolates(gpa, content, glyphs);
        bidi.reorder(lines.row_levels.items, lines.row_order.items);
    }

    /// The order of `glyphs`, whose levels `row_levels` holds, with each isolate
    /// control in its place among them, since L2 reverses no stretch across one
    /// of a lower level.
    noinline fn orderAmongIsolates(lines: *Lines, gpa: Allocator, content: Content, glyphs: []const text.ShapedGlyph) Allocator.Error!void {
        const levels = &lines.isolate_levels;
        const shown = &lines.isolate_glyphs;
        levels.clearRetainingCapacity();
        shown.clearRetainingCapacity();
        const most = glyphs.len + content.isolates.len;
        try levels.ensureTotalCapacity(gpa, most);
        try shown.ensureTotalCapacity(gpa, most);
        const first: u32 = if (glyphs.len == 0) 0 else glyphs[0].cluster;
        var left = content.isolates[std.sort.partitionPoint(bidi.Isolate, content.isolates, first, isIsolateBefore)..];
        for (glyphs, lines.row_levels.items, 0..) |glyph, level, g| {
            while (left.len != 0 and left[0].offset <= glyph.cluster) : (left = left[1..]) {
                levels.appendAssumeCapacity(left[0].level);
                shown.appendAssumeCapacity(null);
            }
            levels.appendAssumeCapacity(level);
            shown.appendAssumeCapacity(@intCast(g));
        }
        const order = &lines.isolate_order;
        try order.resize(gpa, levels.items.len);
        bidi.reorder(levels.items, order.items);
        var count: usize = 0;
        for (order.items) |index| {
            const g = shown.items[index] orelse continue;
            lines.row_order.items[count] = g;
            count += 1;
        }
    }

    fn isIsolateBefore(offset: u32, isolate: bidi.Isolate) bool {
        return isolate.offset < offset;
    }

    /// `endInOverflow` for a line in two directions, whose glyphs beside its
    /// end edge are those css-overflow-4 §4.1 hides, wherever they stand in the
    /// text.
    fn hidePastEnd(lines: *Lines, gpa: Allocator, content: Content, line: *Line, room: f32) Allocator.Error!void {
        const glyphs = content.glyphs[line.first..line.end];
        try lines.orderGlyphs(gpa, content, line.*);
        const order = lines.row_order.items;
        // From the end edge.
        if (!content.isRightToLeft(line.first)) std.mem.reverse(u32, order);
        const taken = try lines.roomByGlyph(gpa, content, line.*);
        const hidden_before = lines.hidden.items.len;
        var width = line.width - if (line.mark == .hyphen) lines.hyphenWidth(line.end) else 0;
        var i: usize = 0;
        while (i < order.len) {
            const cluster = glyphs[order[i]].cluster;
            if (width <= room + wrap.tolerance) break;
            var next = i + 1;
            while (next < order.len and glyphs[order[next]].cluster == cluster) next += 1;
            if (next == order.len) break;
            for (order[i..next]) |g| {
                width -= taken[g];
                try lines.hidden.append(gpa, line.first + @as(u32, @intCast(g)));
            }
            i = next;
        }
        std.mem.sortUnstable(u32, lines.hidden.items[hidden_before..], {}, std.sort.asc(u32));
        line.width = width + lines.overflow_width;
        line.mark = .overflow;
        line.hides_glyphs = i != 0;
    }

    /// The room that each glyph of `line` takes on it, with the edges of the
    /// boxes that start and end beside the glyph, in `row_advances`.
    fn roomByGlyph(lines: *Lines, gpa: Allocator, content: Content, line: Line) Allocator.Error![]const f32 {
        const glyphs = content.glyphs[line.first..line.end];
        try lines.row_advances.resize(gpa, glyphs.len);
        const taken = lines.row_advances.items;
        const shown = contentEnd(content, line);
        for (taken, glyphs, line.first..) |*room, glyph, g| room.* = if (g < shown) glyph.advance else 0;
        if (glyphs.len == 0) return taken;
        // The boxes that go on from the line before.
        var b = content.units[content.owners[line.first]].box;
        while (b != 0) : (b = content.boxes[b].parent) {
            const box = content.boxes[b];
            if (box.first < line.first and box.end <= line.end) taken[box.end - 1 - line.first] += endEdgeOf(box);
        }
        // A box starts no earlier than the one before it, but for that of a
        // `::first-letter`, which comes last.
        const last = content.boxes.len - 1;
        const boxes = content.boxes[1..@max(last, 1)];
        for (boxes[std.sort.partitionPoint(Box, boxes, line.first, isBoxBefore)..]) |box| {
            if (box.first >= line.end) break;
            addEdges(taken, line, box);
        }
        if (last != 0) addEdges(taken, line, content.boxes[last]);
        return taken;
    }

    /// Adds the edges of `box`, where it starts on `line`, to the room that the
    /// glyphs of the line take.
    fn addEdges(taken: []f32, line: Line, box: Box) void {
        if (box.first < line.first or box.first >= line.end) return;
        taken[box.first - line.first] += startEdgeOf(box);
        if (box.end <= line.end) taken[@max(box.end, box.first + 1) - 1 - line.first] += endEdgeOf(box);
    }

    fn isBoxBefore(glyph: u32, box: Box) bool {
        return box.first < glyph;
    }

    /// Whether the mark of its line takes the place of glyph `g`, on a line
    /// that hides glyphs.
    pub fn isHidden(lines: *const Lines, g: u32) bool {
        return std.sort.binarySearch(u32, lines.hidden.items, g, orderGlyph) != null;
    }

    fn orderGlyph(g: u32, hidden: u32) std.math.Order {
        return std.math.order(g, hidden);
    }

    /// Ends `line` where `at` ends the content before it, and in `mark` after
    /// it.
    fn endAt(lines: *const Lines, content: Content, line: *Line, at: wrap.Break, asked: Marks.Kind) void {
        const shows_hyphen = asked == .ellipsis and Hyphen.of(lines, content).widthAt(at) != 0;
        const mark: Marks.Kind = if (shows_hyphen) .hyphen_ellipsis else asked;
        var shown = line.*;
        shown.end = at.glyph;
        line.end = if (mark == .overflow) at.glyph else contentEnd(content, shown);
        line.width = @max(0, at.content_end - line.x) + lines.markWidth(mark, at.glyph) + if (mark == .overflow) 0 else Clone.after(lines.clones.items, at.glyph);
        line.mark = mark;
    }

    /// How far the mark at the end of `line` hangs past the line's width.
    fn hungBy(lines: *const Lines, content: Content, line: Line) f32 {
        if (lines.hangs.items.len == 0) return 0;
        const hang = hanging.Hang.find(lines.hangs.items, line.end) orelse return 0;
        const glyph = content.glyphs[hang.glyph];
        return if (glyph.x + glyph.advance > line.x + line.width + wrap.tolerance) hang.width else 0;
    }

    /// The glyph after the last that `justify` spreads `line` to: a mark that
    /// hangs is past its edge.
    fn spreadEnd(lines: *const Lines, content: Content, line: Line) u32 {
        if (lines.hungBy(content, line) != 0) return hanging.Hang.find(lines.hangs.items, line.end).?.glyph;
        return contentEnd(content, line);
    }

    /// How far in from the start edge a line starts, as `Indent.of` says for
    /// a paragraph `width` wide, less the mark that hangs before the first.
    fn startOf(lines: *const Lines, width: f32, is_first: bool, is_after_break: bool) f32 {
        return lines.indent.of(width, is_first, is_after_break) - if (is_first) lines.start_hang else 0;
    }

    /// Whether the line that starts at glyph `first` holds a block-level box,
    /// which takes no indent and no ellipsis.
    fn isBlockAt(lines: *const Lines, content: Content, first: u32) bool {
        return lines.blocks.items.len != 0 and block_item.startsAt(lines, content, first);
    }

    /// The width of `mark` at the end of a line that ends before glyph `end`.
    fn markWidth(lines: *const Lines, mark: Marks.Kind, end: u32) f32 {
        return switch (mark) {
            .none => 0,
            .hyphen => lines.hyphenWidth(end),
            .ellipsis => lines.ellipsis_width,
            .hyphen_ellipsis => lines.hyphenWidth(end) + lines.ellipsis_width,
            .overflow => lines.overflow_width,
        };
    }

    /// The width of the hyphen that a line ending before glyph `end` shows.
    fn hyphenWidth(lines: *const Lines, end: u32) f32 {
        return OwnHyphen.widthBefore(lines.own_hyphens, end) orelse lines.hyphen_width;
    }

    /// Where `line`, the last that a clamp shows, ends before the block ellipsis
    /// of `line-clamp` within `limit` (css-overflow-4 §4.2): at its own end where
    /// the ellipsis fits, else at its last soft wrap opportunity that leaves
    /// room, for the hyphen of the word it breaks too, not counting those only
    /// `overflow-wrap` gives, else at the clusters that leave room.
    /// `-webkit-line-clamp` ends it at a cluster wherever it breaks, but no
    /// sooner than after the first, as browsers do.
    fn blockEllipsisEnd(lines: *const Lines, content: Content, line: Line, limit: f32) wrap.Break {
        const room = limit - lines.ellipsis_width;
        const hyphen: Hyphen = .of(lines, content);
        const has_hyphen = line.mark == .hyphen;
        const edges = Clone.after(lines.clones.items, line.end);
        // A mark before the ellipsis is no longer at the line's end.
        const width = line.width - edges - if (has_hyphen) lines.hyphenWidth(line.end) else -lines.hungBy(content, line);
        if (width + edges + (if (has_hyphen) lines.hyphenWidth(line.end) else 0) <= room + wrap.tolerance) return .{ .glyph = line.end, .x = line.x + width, .content_end = line.x + width, .mandatory = !has_hyphen, .kind = if (has_hyphen) .hyphen else .soft };
        const is_legacy = lines.wrapping.clamp.is_legacy;
        const from = std.sort.partitionPoint(wrap.Break, content.breaks, line.first, isBreakBefore);
        var kept: ?wrap.Break = null;
        if (!is_legacy) for (content.breaks[from..]) |b| {
            if (b.glyph >= line.end or b.content_end - line.x > room + wrap.tolerance) break;
            if (b.mandatory or b.kind == .emergency or b.glyph == line.first) continue;
            if (b.content_end - line.x + hyphen.after(b) <= room + wrap.tolerance) kept = b;
        };
        if (kept) |found| return found;
        // A word cut at a cluster shows no hyphen.
        var end = clusterEnd(content, line, room - Clone.after(lines.clones.items, line.first + 1), false);
        if (is_legacy and end.glyph == line.first and line.end > line.first) end = firstClusterEnd(content, line);
        end.mandatory = true;
        return end;
    }

    /// `layOut` for a paragraph with levels, whose lines go into visual order
    /// once they are cut. A loop of its own, since a branch to `placeReordered`
    /// in the common loop costs the benchmark's warm paragraph 0.2% more
    /// instructions a frame.
    fn layOutReordered(lines: *Lines, gpa: Allocator, content: Content, limit: f32, side: TextAlign) Allocator.Error!void {
        try lines.listBoxes(gpa, content.boxes);
        try cut(gpa, content.breaks, limit, &lines.lines);
        var top: f32 = 0;
        var widest: f32 = 0;
        const last = lines.lines.items.len - 1;
        var on: OnLine = .start;
        for (lines.lines.items, 0..) |*line, index| {
            line.top = top;
            on.advance(content.units, line.*);
            lines.stack(content, line, lines.lines.items[0..index], index == last, on, true);
            alignLine(content, line, limit, side, index == last);
            try lines.placeReordered(gpa, content, line.*, index == last, on, .all);
            top += line.height;
            widest = @max(widest, line.width);
        }
        lines.size = .{ .w = widest, .h = top };
    }

    /// `layOut` for a paragraph beside floats: each line is cut to the room
    /// that the floats of `around` and its indent leave beside its top, and a
    /// line that does not fit moves down to where the next float beside it ends
    /// (CSS 2.2 §9.5). A line taller than the strut is cut again in the room
    /// beside its whole height. `text-wrap-style: pretty` does not apply beside a
    /// float.
    fn layOutAround(lines: *Lines, gpa: Allocator, content: Content, limit: f32, text_align: TextAlign) Allocator.Error!void {
        const is_balanced = lines.wrapping.style == .balance and !lines.is_unbalanced;
        const end = try lines.cutAround(gpa, content, limit, text_align, .none);
        if (is_balanced) try lines.balanceAround(gpa, content, limit, text_align, end);
    }

    /// Cuts the lines that `cutAround` gave again, as narrow as keeps their
    /// number and the glyph `end` that they reach, as `text-wrap-style: balance`
    /// asks: in the way of `Narrowing` whose lines deviate least in the room
    /// they leave (css-text-4 §text-wrap-style).
    noinline fn balanceAround(lines: *Lines, gpa: Allocator, content: Content, limit: f32, text_align: TextAlign, end: u32) Allocator.Error!void {
        const count = lines.lines.items.len;
        if (count < 2 or count > wrap.max_balanced_rows or std.math.isInf(limit)) return;
        var best: Narrowing = .none;
        var least = std.math.inf(f32);
        for ([_]std.meta.Tag(Narrowing){ .less, .capped }) |way| {
            var low: f32 = 0;
            var high: f32 = limit;
            for (0..16) |_| {
                const middle = (low + high) / 2;
                const reached = try lines.cutAround(gpa, content, limit, text_align, .by(way, middle, limit));
                if (reached == end and lines.lines.items.len <= count) low = middle else high = middle;
            }
            const narrowing: Narrowing = .by(way, low, limit);
            _ = try lines.cutAround(gpa, content, limit, text_align, narrowing);
            const deviation = lines.deviationOfRoom(content, limit);
            if (deviation < least) {
                least = deviation;
                best = narrowing;
            }
        }
        _ = try lines.cutAround(gpa, content, limit, text_align, best);
    }

    /// The variance of the room that the lines leave beside the floats.
    fn deviationOfRoom(lines: *const Lines, content: Content, limit: f32) f32 {
        const areas = if (lines.float_sizes.items.len != 0) lines.areas.items else lines.outside(limit);
        const count: f32 = @floatFromInt(lines.lines.items.len);
        var sum: f32 = 0;
        var squares: f32 = 0;
        for (lines.lines.items, 0..) |line, index| {
            const is_after_break = index != 0 and !lines.lines.items[index - 1].is_soft;
            const indent: LineIndent = .{ .by = lines.startOf(limit, index == 0, is_after_break), .is_right_to_left = content.isRightToLeft(line.first) };
            const left = indent.of(float.room(areas, line.top, line.top + line.height, 0, limit)).width() - line.width;
            sum += left;
            squares += left * left;
        }
        return squares / count - (sum / count) * (sum / count);
    }

    /// The floats from outside the paragraph that its lines go around. None
    /// counts in its max-content width (CSS 2.2 §10.3.5).
    fn outside(lines: *const Lines, limit: f32) []const float.Area {
        return if (std.math.isInf(limit)) &.{} else lines.around.items;
    }

    /// `layOutAround` with each line cut as `narrowing` has it, and aligned in
    /// all of its room. Returns the glyph that the lines end before.
    fn cutAround(lines: *Lines, gpa: Allocator, content: Content, limit: f32, text_align: TextAlign, narrowing: Narrowing) Allocator.Error!u32 {
        lines.hidden.clearRetainingCapacity();
        if (lines.float_sizes.items.len != 0) return lines.layOutFloating(gpa, content, limit, text_align, narrowing);
        lines.lines.clearRetainingCapacity();
        try lines.lines.ensureTotalCapacity(gpa, content.breaks.len);
        const around = lines.outside(limit);
        const strut = content.boxes[0].line_height;
        var wraps: Wraps = .of(lines, content, limit);
        wraps.narrowing = narrowing;
        var cutter: Cutter = .{ .breaks = content.breaks };
        var top: f32 = 0;
        var widest: f32 = 0;
        var on: OnLine = .start;
        var height = strut;
        // Where the line may start, and whether it was cut again as short as it
        // came out.
        var from = top;
        var is_shortened = false;
        while (lines.lines.items.len < wraps.most) {
            const before = cutter;
            const on_before = on;
            const is_block = lines.isBlockAt(content, cutter.first);
            const indent: LineIndent = if (is_block) .{ .by = 0, .is_right_to_left = false } else lines.nextIndent(limit, content.isRightToLeft(cutter.first));
            // A block stands under the floats, and what is in it beside them.
            var band: float.Room = if (is_block) .{ .left = 0, .right = limit, .has_beside = false } else indent.of(float.room(around, top, top + height, 0, limit));
            var made = wraps.next(&cutter, band.width()) orelse break;
            while (made.width > band.width() + wrap.tolerance and band.has_beside and wraps.moves) {
                top = float.below(around, top, top + height) orelse break;
                cutter = before;
                band = indent.of(float.room(around, top, top + height, 0, limit));
                made = wraps.next(&cutter, band.width()).?;
            }
            const is_last = cutter.isDone();
            if (!made.is_soft) holdEndSpaces(content, &made, made.end, band.width(), wraps.hyphen.clones);
            const end = made.end;
            if (wraps.is_wrapped and !is_block) try lines.endLine(gpa, content, &made, band.width(), lines.endsClamp(is_last, wraps.most));
            lines.lines.appendAssumeCapacity(made);
            const above = lines.lines.items[0 .. lines.lines.items.len - 1];
            const line = &lines.lines.items[above.len];
            line.top = top;
            on.advance(content.units, line.*);
            lines.stack(content, line, above, is_last, on, true);
            if (line.mark == .overflow) lines.stackHidden(content, line, above, end, is_last, on);
            const tall = if (lines.rubies.items.len == 0) line.height else ruby.heightBeside(lines, above.len, line.height);
            const is_longer = !is_block and isNarrowerBelow(around, band, top, height, tall, limit);
            if (is_longer or (!is_block and height > strut and !is_shortened and isWiderAbove(around, band, indent, from, height, tall, limit))) {
                if (!is_longer) {
                    is_shortened = true;
                    top = from;
                }
                lines.lines.items.len -= 1;
                cutter = before;
                on = on_before;
                height = tall;
                continue;
            }
            height = strut;
            is_shortened = false;
            try lines.alignAndPlace(gpa, content, line, band.left, band.width(), text_align, end, is_last, is_last, on);
            top += line.height;
            from = top;
            widest = @max(widest, line.offset + line.width);
        }
        lines.natural_count = @intCast(lines.lines.items.len + @intFromBool(!cutter.isDone()));
        lines.size = .{ .w = widest, .h = top };
        return cutter.first;
    }

    /// Whether the line that comes next, which `is_last` says ends the
    /// paragraph, is the last line shown of a clamp that keeps `most`
    /// lines: the last it keeps of a paragraph that goes on, or the last
    /// line of a paragraph inside a clamped block that goes on past it.
    fn endsClamp(lines: *const Lines, is_last: bool, most: u32) bool {
        if (is_last) return lines.goes_on;
        return lines.lines.items.len + 1 == most;
    }

    /// `layOutAround` for a paragraph that declares floats among its runs, which
    /// it places as it cuts the lines that hold them (CSS 2.2 §9.5.1): a float
    /// goes to the top of its line where the room there holds it beside the
    /// content before it, and to the top of the next line otherwise. The height
    /// holds the floats unless the walk of the block formatting context asked
    /// for it or a clamp counts the lines, whose floats make no box taller
    /// (css-overflow-4 §5). Floats past the lines a clamp keeps go below.
    fn layOutFloating(lines: *Lines, gpa: Allocator, content: Content, limit: f32, text_align: TextAlign, narrowing: Narrowing) Allocator.Error!u32 {
        lines.lines.clearRetainingCapacity();
        try lines.lines.ensureTotalCapacity(gpa, content.breaks.len);
        lines.own.clearRetainingCapacity();
        try lines.own.ensureTotalCapacity(gpa, lines.float_sizes.items.len);
        lines.areas.clearRetainingCapacity();
        const around = lines.outside(limit);
        try lines.areas.ensureTotalCapacity(gpa, around.len + lines.float_sizes.items.len);
        lines.areas.appendSliceAssumeCapacity(around);
        const strut = content.boxes[0].line_height;
        var wraps: Wraps = .of(lines, content, limit);
        wraps.narrowing = narrowing;
        var cutter: Cutter = .{ .breaks = content.breaks };
        var floats: FloatCursor = .{ .units = content.units };
        var top: f32 = 0;
        var widest: f32 = 0;
        // The max-content width, and the floats of the lines before this one,
        // which stand beside those lines alone in it.
        var most: f32 = 0;
        var own_count: usize = 0;
        var on: OnLine = .start;
        var height = strut;
        // Where the line may start, and whether it was cut again as short as it
        // came out.
        var from = top;
        var is_shortened = false;
        while (lines.lines.items.len < wraps.most) {
            const before = cutter;
            const on_before = on;
            const is_block = lines.isBlockAt(content, cutter.first);
            const indent: LineIndent = if (is_block) .{ .by = 0, .is_right_to_left = false } else lines.nextIndent(limit, content.isRightToLeft(cutter.first));
            var band: float.Room = if (is_block) .{ .left = 0, .right = limit, .has_beside = false } else indent.of(float.room(lines.areas.items, top, top + height, 0, limit));
            var made = wraps.next(&cutter, band.width()) orelse break;
            while (made.width > band.width() + wrap.tolerance and band.has_beside and wraps.moves) {
                top = float.below(lines.areas.items, top, top + height) orelse break;
                cutter = before;
                band = indent.of(float.room(lines.areas.items, top, top + height, 0, limit));
                made = wraps.next(&cutter, band.width()).?;
            }
            // The floats on the line that fit beside the content before
            // them go to its top, and the line is cut again beside them.
            var is_placed = false;
            while (floats.peek()) |unit| {
                if (unit.first >= made.end) break;
                const size = lines.float_sizes.items[floats.placed];
                const spaces = advancesIn(content.glyphs, content.removableFrom(made.first, unit.first), unit.first);
                const ahead = content.glyphs[unit.first].x - made.x - spaces;
                if (ahead > wrap.tolerance and ahead + size.w > band.width() + wrap.tolerance) break;
                lines.placeFloat(unit.float, size, top, limit);
                floats.advance();
                is_placed = true;
                // The next one has the room that this one leaves.
                band = indent.of(float.room(lines.areas.items, top, top + height, 0, limit));
            }
            if (is_placed) {
                cutter = before;
                continue;
            }
            const is_last = cutter.isDone();
            const end = made.end;
            if (!made.is_soft) holdEndSpaces(content, &made, flowEnd(content, made), band.width(), wraps.hyphen.clones);
            if (wraps.is_wrapped and !is_block) try lines.endLine(gpa, content, &made, band.width(), lines.endsClamp(is_last, wraps.most));
            lines.lines.appendAssumeCapacity(made);
            const above = lines.lines.items[0 .. lines.lines.items.len - 1];
            const line = &lines.lines.items[above.len];
            line.top = top;
            @call(.always_inline, OnLine.advance, .{ &on, content.units, line.* });
            @call(.always_inline, stack, .{ lines, content, line, above, is_last, on, true });
            if (line.mark == .overflow) lines.stackHidden(content, line, above, end, is_last, on);
            const tall = if (lines.rubies.items.len == 0) line.height else ruby.heightBeside(lines, above.len, line.height);
            const is_longer = !is_block and isNarrowerBelow(lines.areas.items, band, top, height, tall, limit);
            if (is_longer or (!is_block and height > strut and !is_shortened and isWiderAbove(lines.areas.items, band, indent, from, height, tall, limit))) {
                if (!is_longer) {
                    is_shortened = true;
                    top = from;
                }
                lines.lines.items.len -= 1;
                cutter = before;
                on = on_before;
                height = tall;
                continue;
            }
            height = strut;
            is_shortened = false;
            try lines.alignAndPlace(gpa, content, line, band.left, band.width(), text_align, end, is_last, is_last, on);
            widest = @max(widest, line.offset + line.width);
            if (std.math.isInf(limit)) {
                most = @max(most, line.offset - band.left + indent.by + line.width + lines.floatsBeside(own_count, top, top + line.height));
                own_count = lines.own.items.len;
            }
            top += line.height;
            from = top;
            // The floats left on the line go to the top of the next one.
            while (floats.peek()) |unit| {
                if (unit.first >= end) break;
                lines.placeFloat(unit.float, lines.float_sizes.items[floats.placed], top, limit);
                floats.advance();
            }
        }
        lines.natural_count = @intCast(lines.lines.items.len + @intFromBool(!cutter.isDone()));
        if (lines.ends_in_floats and cutter.isDone()) {
            const last = &lines.lines.items[lines.lines.items.len - 1];
            last.height = 0;
            top = last.top;
        }
        lines.flow_height = top;
        lines.shown_floats = @intCast(floats.placed);
        while (floats.peek()) |unit| {
            lines.placeFloat(unit.float, lines.float_sizes.items[floats.placed], top, limit);
            floats.advance();
        }
        lines.size.w = if (std.math.isInf(limit)) most else widest;
        lines.settleHeight();
        return cutter.first;
    }

    /// Sets whether the walk of a block formatting context asked for the
    /// paragraph's height.
    pub fn setAsked(lines: *Lines, is_asked: bool) void {
        lines.is_asked = is_asked;
        if (lines.float_sizes.items.len != 0) lines.settleHeight();
    }

    /// Sets the height of a paragraph that places floats of its own. It grows
    /// to hold them where it starts a formatting context (CSS 2.2 §10.6.7),
    /// but for a line-clamp container (css-overflow-4 §5.3.1).
    pub noinline fn settleHeight(lines: *Lines) void {
        const is_flow = lines.is_asked or lines.wrapping.clamp.is_container;
        lines.size.h = if (is_flow) lines.flow_height else @max(lines.flow_height, float.lowest(lines.own.items));
    }

    /// The width of the paragraph's floats from the one at `first` on that
    /// stand beside the line from `top` down to `bottom`, or of the widest of
    /// them alone, which a box that shrinks to fit makes room for
    /// (CSS 2.2 §10.3.5).
    noinline fn floatsBeside(lines: *const Lines, first: usize, top: f32, bottom: f32) f32 {
        var width: f32 = 0;
        var widest: f32 = 0;
        for (lines.own.items[first..], lines.float_sizes.items[first..lines.own.items.len]) |area, size| {
            widest = @max(widest, size.w);
            // An edge of an area may be infinite.
            const stood: float.Area = .{ .left = 0, .right = size.w, .top = area.top, .bottom = area.bottom, .side = area.side };
            if (stood.isBeside(top, bottom)) width += size.w;
        }
        return @max(width, widest);
    }

    /// The indent of the line that comes next, as `text-indent` gives the
    /// first line of a paragraph `limit` wide, the lines after it with
    /// `hanging`, and with `each-line` each line after a forced break
    /// (css-text-3 §9.1), from the start edge of a paragraph that reads
    /// right to left where `is_right_to_left`.
    fn nextIndent(lines: *const Lines, limit: f32, is_right_to_left: bool) LineIndent {
        const count = lines.lines.items.len;
        const is_after_break = count != 0 and !lines.lines.items[count - 1].is_soft;
        return .{ .by = lines.startOf(limit, count == 0, is_after_break), .is_right_to_left = is_right_to_left };
    }

    /// Places a float of the paragraph whose margin box is `size`, where the
    /// flow puts its top at `top`, among the floats placed before it, as
    /// `float.place` does, and has the lines after it go around it.
    fn placeFloat(lines: *Lines, side: style.Float, size: PartSize, top: f32, limit: f32) void {
        const drop = if (lines.own.items.len < lines.float_drops.items.len) lines.float_drops.items[lines.own.items.len] else 0;
        var area = float.placeLower(lines.areas.items, .{ .side = side, .width = size.w, .height = size.h, .top = top, .clear = size.clear }, 0, limit, drop);
        area.shape = size.shape;
        lines.own.appendAssumeCapacity(area);
        lines.areas.appendAssumeCapacity(area);
    }

    /// Sets the height and the baseline of `line` from the boxes on it, as
    /// CSS 2.2 §10.8.1 stacks them. It comes after the lines `above`, and `on`
    /// holds every unit on it. A line that `is_rare` grows to the `fallbacks` of
    /// `content`, and the first one takes `first_boxes`, which only the paths a
    /// paragraph with either takes look at.
    fn stack(lines: *Lines, content: Content, line: *Line, above: []const Line, is_last: bool, on: OnLine, comptime is_rare: bool) void {
        if (is_rare and lines.blocks.items.len != 0 and block_item.stack(lines, content, line, above, on)) return;
        const boxes = if (is_rare and above.len == 0 and lines.first_boxes.items.len != 0) lines.first_boxes.items else content.boxes;
        const units = content.units[on.first..on.end];
        const shifts = lines.shifts.items;
        const roots = lines.roots.items;
        const extents = lines.extents.items;
        const is_present = lines.is_present.items;
        if (is_rare) {
            for (lines.on_line.items) |b| is_present[b] = false;
            lines.on_line.clearRetainingCapacity();
        } else {
            @memset(is_present, false);
        }
        is_present[0] = true;
        for (units) |unit| {
            if (!touches(unit.first, unit.end, line.*)) continue;
            if (is_rare) {
                lines.putOn(boxes, unit.box);
                continue;
            }
            var b = unit.box;
            while (!is_present[b]) : (b = boxes[b].parent) is_present[b] = true;
        }
        if (is_rare) {
            for (content.fallbacks) |fallback| {
                if (isEndedBy(above, line.*, fallback)) lines.putOn(boxes, fallback.box);
            }
            const empties = lines.empties.items;
            for (empties[std.sort.partitionPoint(u32, empties, Before{ .boxes = boxes, .glyph = line.first }, Before.holds)..]) |b| {
                if (boxes[b].first > line.end) break;
                if (holdsEmpty(boxes, b, line.*, above, is_last) and !content.isAroundBreak(b)) lines.putOn(boxes, b);
            }
            const on_line = lines.on_line.items;
            if (!std.sort.isSorted(u32, on_line, {}, std.sort.asc(u32))) std.mem.sortUnstable(u32, on_line, {}, std.sort.asc(u32));
        } else for (boxes, 0..) |box, b| {
            if (box.first == box.end and box.first >= line.first and box.first <= line.end and holdsEmpty(boxes, b, line.*, above, is_last)) {
                var at: u32 = @intCast(b);
                while (!is_present[at]) : (at = boxes[at].parent) is_present[at] = true;
            }
        }

        // Each box's baseline from the baseline of the subtree it aligns
        // with, and the extent of that subtree.
        shifts[0] = 0;
        roots[0] = 0;
        extents[0] = boxes[0].bounds();
        for (if (is_rare) lines.on_line.items else boxes[1..], 1..) |entry, index| {
            const b: usize = if (is_rare) entry else index;
            const box = if (is_rare) boxes[entry] else entry;
            if (!is_present[b]) continue;
            const parent = boxes[box.parent];
            const own = box.bounds();
            if (box.vertical_align.isLineEdge()) {
                shifts[b] = 0;
                roots[b] = @intCast(b);
                extents[b] = own;
            } else {
                shifts[b] = shifts[box.parent];
                if (box.vertical_align != VerticalAlign.baseline) shifts[b] += box.vertical_align.shiftIn(parent, own, box.line_height, content.scale);
                roots[b] = roots[box.parent];
            }
            grow(&extents[roots[b]], shifts[b] + own[0], shifts[b] + own[1]);
        }
        for (units, boxes.len + on.first..) |unit, at| {
            if (!touches(unit.first, unit.end, line.*)) continue;
            if (!unit.is_atomic) {
                const own = unit.bounds();
                grow(&extents[roots[unit.box]], shifts[unit.box] + own[0], shifts[unit.box] + own[1]);
                continue;
            }
            const parent = boxes[unit.box];
            const base = shifts[unit.box];
            const own: [2]f32 = .{ -unit.ascent, unit.height - unit.ascent };
            // The shift of an atomic inline is that of its own baseline. It
            // takes the line height of the box it is in.
            if (unit.vertical_align.isLineEdge()) {
                shifts[at] = 0;
                roots[at] = @intCast(at);
                extents[at] = own;
            } else {
                shifts[at] = base;
                if (unit.vertical_align != VerticalAlign.baseline) shifts[at] += unit.vertical_align.shiftIn(parent, own, parent.line_height, content.scale);
                roots[at] = roots[unit.box];
            }
            // A float is out of the flow, and leaves the line's height alone.
            if (is_rare and unit.float != .none) continue;
            grow(&extents[roots[at]], shifts[at] + own[0], shifts[at] + own[1]);
        }
        if (is_rare) for (content.fallbacks) |fallback| {
            if (!touches(fallback.first, fallback.end, line.*) and !isEndedBy(above, line.*, fallback)) continue;
            grow(&extents[roots[fallback.box]], shifts[fallback.box] + fallback.bounds[0], shifts[fallback.box] + fallback.bounds[1]);
        };

        // The subtrees aligned with the top or the bottom grow the line box
        // when they are taller, as WebKit's `adjustMaxAscentAndDescent` grows
        // it: one at the top below, one at the bottom above, and one in the
        // middle on both sides.
        var high = extents[0][0];
        var low = extents[0][1];
        var places = if (is_rare) on.placesAmong(lines.on_line.items, boxes.len) else on.places(boxes.len);
        while (places.next()) |r| {
            if (!lines.isAlignRoot(content, r, line.*)) continue;
            const height = extents[r][1] - extents[r][0];
            if (low - high >= height) continue;
            switch (alignOf(content, r).shift) {
                .top => low = high + height,
                .center => {
                    high -= (height - (low - high)) / 2;
                    low = high + height;
                },
                else => high = low - height,
            }
        }
        line.height = low - high;
        line.baseline = -high;
        // The offset of each such subtree from the root's baseline, which
        // takes the place of its extent from here on: see `shiftOf`.
        places = if (is_rare) on.placesAmong(lines.on_line.items, boxes.len) else on.places(boxes.len);
        while (places.next()) |r| {
            if (!lines.isAlignRoot(content, r, line.*)) continue;
            const offset = switch (alignOf(content, r).shift) {
                .top => high - extents[r][0],
                .center => (high + low - extents[r][0] - extents[r][1]) / 2,
                else => low - extents[r][1],
            };
            extents[r] = .{ offset, offset };
        }
        if (is_rare and lines.rubies.items.len != 0) ruby.makeRoom(lines, content, line, above.len);
        // A box whose first glyph comes after its break has its edges there.
        if (is_rare) for (content.fallbacks) |fallback| {
            if (!isEndedBy(above, line.*, fallback)) continue;
            var b = fallback.box;
            while (b != 0) : (b = boxes[b].parent) is_present[b] = is_present[b] and (boxes[b].first < line.end or boxes[b].first == boxes[b].end);
        };
    }

    /// Whether a box starts before a glyph.
    const Before = struct {
        boxes: []const Box,
        glyph: u32,

        fn holds(before: Before, b: u32) bool {
            return before.boxes[b].first < before.glyph;
        }
    };

    /// Whether box `b`, which holds no glyph and stands on `line` or at its end,
    /// is on it and not on the one before or after. Where a line wraps at its
    /// place the box stays on that line, as browsers have it, unless a box
    /// around it starts there and goes on.
    noinline fn holdsEmpty(boxes: []const Box, b: usize, line: Line, above: []const Line, is_last: bool) bool {
        const glyph = boxes[b].first;
        const is_at_end = glyph == line.end;
        if (is_at_end and is_last) return true;
        const is_at_wrap = if (is_at_end) line.is_soft else glyph == line.first and above.len != 0 and above[above.len - 1].is_soft;
        if (!is_at_wrap) return !is_at_end;
        var at = boxes[b].parent;
        while (at != 0 and boxes[at].first == glyph) : (at = boxes[at].parent) {
            if (boxes[at].end != glyph) return !is_at_end;
        }
        return is_at_end;
    }

    /// Whether `fallback` is the forced break that ends `line`, which comes
    /// after the lines `above`.
    fn isEndedBy(above: []const Line, line: Line, fallback: Fallback) bool {
        if (!fallback.is_break or line.is_soft or line.end != fallback.first) return false;
        var count: u32 = 0;
        while (count < above.len) : (count += 1) {
            const before = above[above.len - 1 - count];
            if (before.is_soft or before.end != line.end) break;
        }
        return count == fallback.breaks_before;
    }

    /// `stack` for a line that ended at glyph `end` before `text-overflow` cut
    /// it, which shows less of the line and leaves its layout as it was
    /// (css-overflow-4 §4.1). `on` holds every unit left on it.
    noinline fn stackHidden(lines: *Lines, content: Content, line: *Line, above: []const Line, end: u32, is_last: bool, on: OnLine) void {
        var whole = line.*;
        whole.end = end;
        var on_whole = on;
        on_whole.advance(content.units, whole);
        lines.stack(content, &whole, above, is_last, on_whole, true);
        line.height = whole.height;
        line.baseline = whole.baseline;
        // The annotation of a base that the mark takes the place of does not show.
        if (lines.rubies.items.len != 0) lines.hideBoxes(content, line.end);
    }

    /// Whether place `r` of the scratch is a box or an atomic inline on
    /// `line` that aligns with the line box's top or bottom.
    fn isAlignRoot(lines: *const Lines, content: Content, r: usize, line: Line) bool {
        const boxes = content.boxes.len;
        if (r < boxes) return lines.is_present.items[r] and lines.roots.items[r] == r;
        const unit = content.units[r - boxes];
        return unit.is_atomic and touches(unit.first, unit.end, line) and lines.roots.items[r] == r;
    }

    fn alignOf(content: Content, r: usize) VerticalAlign {
        const boxes = content.boxes.len;
        return if (r < boxes) content.boxes[r].vertical_align else content.units[r - boxes].vertical_align;
    }

    /// Where place `p` of the scratch stands from the root's baseline, once
    /// `stack` has placed the subtrees aligned with the line's edges and
    /// left each one's offset in its extent.
    pub fn shiftOf(lines: *const Lines, p: usize) f32 {
        const root = lines.roots.items[p];
        const offset = if (root == 0) 0 else lines.extents.items[root][0];
        return lines.shifts.items[p] + offset;
    }

    /// Sets how far `text-align` moves `line` within `limit`, with
    /// `text_align` as `TextAlign.physical` gives it.
    fn alignLine(content: Content, line: *Line, limit: f32, text_align: TextAlign, is_last: bool) void {
        line.offset = 0;
        line.stretch = 0;
        if (std.math.isInf(limit)) return;
        const free = limit - line.width;
        // The start of a line too long for its width is at the right in a
        // paragraph that reads right to left.
        if (free <= 0) {
            if (content.isRightToLeft(line.first)) line.offset = free;
            return;
        }
        // A width that layout rounded up from the line's own leaves less than
        // a pixel, which is no space.
        const is_full = free < 1;
        switch (text_align) {
            .left, .start => {},
            .right, .end => line.offset = if (is_full) 0 else free,
            .center => line.offset = if (is_full) 0 else free / 2,
            .justify => {
                if (is_full) return;
                if (content.isRightToLeft(line.first)) line.offset = free;
                if (is_last or !line.is_soft) return;
                var separators: u32 = 0;
                const end = contentEnd(content, line.*);
                for (line.first..end) |g| separators += @intFromBool(content.isSeparator(g));
                if (separators == 0) return;
                line.offset = 0;
                line.stretch = free / @as(f32, @floatFromInt(separators));
            },
        }
    }

    /// Writes where each glyph of `line` goes, grows the rectangles of the
    /// units and boxes on it, and appends the fragments of its boxes, which
    /// stand as they do on `uncut`, the line before a mark cut it, or `{}`.
    /// `on` holds every unit on the line.
    fn place(lines: *Lines, gpa: Allocator, content: Content, line: Line, uncut: anytype, is_last: bool, on: OnLine, comptime is_listed: bool) Allocator.Error!void {
        const glyphs = content.glyphs;
        const baseline = line.top + line.baseline;
        const boxes = content.boxes.len;
        const positions = lines.positions.items;
        // The pen of each glyph: where it stands on the long line, moved to
        // the line's start and by what the separators before it added. A
        // unit's glyphs on the line share a baseline, and its rectangle on
        // the line holds them all, so each is worked out once for the unit.
        var added: f32 = 0;
        for (content.units[on.first..on.end], on.first..) |unit, unit_index| {
            const first = @max(unit.first, line.first);
            const end = @min(unit.end, line.end);
            if (first >= end) continue;
            if (unit.is_atomic) {
                const g = first;
                const x = glyphs[g].x - line.x + line.offset + added;
                const top = baseline + lines.shiftOf(boxes + unit_index) - unit.ascent;
                positions[g] = .{ .x = x, .y = top };
                cover(&lines.unit_rects.items[unit_index], .{ .x = x, .y = top, .w = @max(0, glyphs[g].advance), .h = unit.height });
                if (content.isSeparator(g)) added += line.stretch;
                continue;
            }
            const y = baseline + lines.shiftOf(unit.box);
            // Compared and not by `@min` and `@max`, which take two more
            // instructions each on x86 for a NaN.
            var left = std.math.inf(f32);
            var right = -std.math.inf(f32);
            if (line.stretch == 0) {
                for (glyphs[first..end], positions[first..end]) |glyph, *position| {
                    const x = glyph.x - line.x + line.offset + added;
                    position.* = .{ .x = x, .y = y };
                    const edge = x + glyph.advance;
                    left = if (x < left) x else left;
                    right = if (edge > right) edge else right;
                }
            } else {
                const stretch_end = contentEnd(content, line);
                for (first..end) |g| {
                    const x = glyphs[g].x - line.x + line.offset + added;
                    positions[g] = .{ .x = x, .y = y };
                    const edge = x + glyphs[g].advance;
                    left = if (x < left) x else left;
                    right = if (edge > right) edge else right;
                    if (g < stretch_end and content.isSeparator(g)) added += line.stretch;
                }
            }
            cover(&lines.unit_rects.items[unit_index], .{ .x = left, .y = y - unit.ascent, .w = right - left, .h = unit.ascent + unit.descent });
        }

        // A fragment of each box on the line, from its start edge when it
        // starts here and from the line's first glyph otherwise, to its end
        // edge when it ends here and to the line's content otherwise.
        for (if (is_listed) lines.on_line.items else content.boxes[1..], 1..) |entry, index| {
            const b: usize = if (is_listed) entry else index;
            const box = if (is_listed) content.boxes[entry] else entry;
            if (!lines.is_present.items[b]) continue;
            const whole = if (@TypeOf(uncut) == void) &line else &uncut;
            // Found here, since few lines hold a box.
            const end = removedFrom(content, whole.*);
            const starts = box.first >= whole.first and (box.first < whole.end or (box.first == whole.end and (is_last or box.first == box.end)));
            const ends = box.end <= whole.end and (box.end > whole.first or box.first == box.end);
            const left = if (starts)
                penAt(content, whole.*, box.first, box.start_x) + box.margin_left - advancesIn(content.glyphs, end, box.first)
            else
                penAt(content, whole.*, whole.first, if (whole.first < glyphs.len) glyphs[whole.first].x else whole.x);
            const right = if (ends)
                penAt(content, whole.*, box.end, box.end_x) - box.margin_right - advancesIn(content.glyphs, end, box.end)
            else
                // Past the edges that stand after the line's content.
                penAt(content, whole.*, end, lastRight(content, whole.first, whole.end)) - advancesIn(content.glyphs, end, whole.end);
            const y = baseline + lines.shiftOf(b);
            const rect: geometry.Rect = .{
                .x = left,
                .y = y - box.ascent - box.padding.top,
                .w = @max(right - left, 0),
                .h = box.ascent + box.descent + box.padding.top + box.padding.bottom,
            };
            try lines.fragments.append(gpa, .{ .box = @intCast(b), .rect = rect, .has_left = starts, .has_right = ends });
            if (lines.box_rects.items[b].w < 0) lines.box_rects.items[b] = rect;
            if (box.first == whole.end and box.start_x != box.end_x) lines.reachPast(content.boxes, b, rect.x + rect.w + box.margin_right);
        }
    }

    /// Has the fragments of the boxes around box `b` that go on after the line
    /// reach `right`, where `b`, which stands after the line's last glyph, ends.
    noinline fn reachPast(lines: *Lines, boxes: []const Box, b: usize, right: f32) void {
        var around = boxes[b].parent;
        var fragments = std.mem.reverseIterator(lines.fragments.items);
        while (around != 0) {
            const fragment = fragments.nextPtr() orelse return;
            if (fragment.box != around) continue;
            if (!fragment.has_right) {
                const is_first = std.meta.eql(lines.box_rects.items[around], fragment.rect);
                fragment.rect.w = @max(fragment.rect.w, right - fragment.rect.x);
                if (is_first) lines.box_rects.items[around] = fragment.rect;
            }
            around = boxes[around].parent;
        }
    }

    /// `place` for a line of a paragraph with levels: the glyphs stand in
    /// visual order by rules L1 and L2, with the edges of each inline box
    /// beside its leftmost and its rightmost glyph on the line
    /// (css-writing-modes-4 §2.4.5), and the white space that hangs at the end
    /// of a line that reads right to left stands past its start on the left.
    /// `what` of it goes into the lists of the paragraph.
    fn placeReordered(lines: *Lines, gpa: Allocator, content: Content, line: Line, is_last: bool, on: OnLine, what: enum { all, glyphs, boxes }) Allocator.Error!void {
        const glyphs = content.glyphs[line.first..line.end];
        const levels = content.levels[line.first..line.end];
        const boxes = content.boxes.len;
        const baseline = line.top + line.baseline;
        const positions = lines.positions.items;
        const shown = removedFrom(content, line);
        const stretch_end = stretchEnd(content, line);
        try lines.row_xs.resize(gpa, glyphs.len);
        try lines.row_advances.resize(gpa, glyphs.len);
        try lines.row_ranks.resize(gpa, glyphs.len);
        try lines.row_gaps.resize(gpa, glyphs.len);
        try lines.orderGlyphs(gpa, content, line);
        const pens = lines.row_xs.items;
        const advances = lines.row_advances.items;
        const order = lines.row_order.items;
        const gaps = lines.row_gaps.items;
        for (advances, glyphs, line.first..) |*advance, glyph, g| {
            advance.* = if (g < shown) glyph.advance else 0;
            if (line.stretch != 0 and g < stretch_end and content.isSeparator(g)) advance.* += line.stretch;
            if (line.hides_glyphs and lines.isHidden(@intCast(g))) advance.* = 0;
        }
        for (order, 0..) |g, rank| lines.row_ranks.items[g] = @intCast(rank);

        // The room on the left and on the right of each glyph for the edges
        // of the boxes that end beside it.
        @memset(gaps, .{ 0, 0 });
        for (lines.on_line.items) |b| {
            if (!lines.is_present.items[b]) continue;
            const part = lines.partOf(content.boxes, b, line, shown, is_last);
            if (part.left) |beside| if (!line.hides_glyphs or !lines.isHidden(line.first + beside.glyph)) {
                gaps[beside.glyph][beside.side] += part.edges[0];
            };
            if (part.right) |beside| if (!line.hides_glyphs or !lines.isHidden(line.first + beside.glyph)) {
                gaps[beside.glyph][beside.side] += part.edges[1];
            };
        }
        if (lines.gaps.items.len != 0) autospace.openRow(lines.gaps.items, line.first, line.end, levels, gaps);
        const broken = if (line.mark.hasHyphen()) brokenAgainst(content, line) else null;
        if (broken) |g| gaps[g - line.first][if (content.isRightToLeft(line.first)) 1 else 0] += lines.hyphenWidth(line.end);
        // The white space that hangs at the end of a line that reads right to
        // left goes past its left, and the line's mark stands at its left.
        var pen = line.offset;
        if (content.isRightToLeft(line.first)) {
            pen += lines.markWidth(line.mark, line.end) - if (broken != null) lines.hyphenWidth(line.end) else 0;
            if (!line.hides_glyphs) pen -= hangOf(content, line) - advancesIn(content.glyphs, shown, line.end);
            pen -= lines.hungBy(content, line);
            if (what == .boxes) {
                // Every glyph takes its room, and the line's start stays.
                pen = line.offset + line.width;
                for (advances, gaps) |advance, gap| pen -= advance + gap[0] + gap[1];
            }
        }
        for (order) |g| {
            pen += gaps[g][0];
            pens[g] = pen;
            pen += advances[g] + gaps[g][1];
            // The stack's offset of a glyph shaped right to left counts
            // against its pen.
            const offset = content.offsets[line.first + g];
            positions[line.first + g].x = pens[g] + if (levels[g] & 1 == 1) -offset else offset;
        }

        if (what != .boxes) for (content.units[on.first..on.end], on.first..) |unit, unit_index| {
            const first = @max(unit.first, line.first);
            const end = @min(unit.end, line.end);
            if (first >= end) continue;
            if (unit.is_atomic) {
                const y = baseline + lines.shiftOf(boxes + unit_index) - unit.ascent;
                positions[first].y = y;
                cover(&lines.unit_rects.items[unit_index], .{ .x = positions[first].x, .y = y, .w = @max(0, content.glyphs[first].advance), .h = unit.height });
                continue;
            }
            const y = baseline + lines.shiftOf(unit.box);
            for (positions[first..end]) |*position| position.y = y;
            const left, const right = extentOf(content.glyphs, positions, first, end);
            cover(&lines.unit_rects.items[unit_index], .{ .x = left, .y = y - unit.ascent, .w = right - left, .h = unit.ascent + unit.descent });
        };
        if (what == .glyphs) return;

        // The fragments, from the innermost box out, since the edges of the
        // boxes inside one stand between its edges and its glyphs.
        @memset(gaps, .{ 0, 0 });
        const first_fragment = lines.fragments.items.len;
        var has_ended = false;
        var from_inside = std.mem.reverseIterator(lines.on_line.items);
        while (from_inside.next()) |b| {
            if (!lines.is_present.items[b]) continue;
            if (has_ended) lines.placeEnded(content, line, shown, is_last, b, first_fragment);
            const box = content.boxes[b];
            const part = lines.partOf(content.boxes, b, line, shown, is_last);
            if (part.is_ended) {
                has_ended = true;
                try lines.fragments.append(gpa, .{ .box = @intCast(b), .rect = .{} });
                continue;
            }
            const whole = lines.fragmentOf(content, line, b, part);
            if (part.gaps != 0) try lines.split(gpa, whole, part, box, line) else try lines.fragments.append(gpa, whole);
            if (lines.box_rects.items[b].w < 0) lines.box_rects.items[b] = lines.fragments.getLast().rect;
        }
        if (has_ended) lines.placeEnded(content, line, shown, is_last, 0, first_fragment);
        std.mem.reverse(Fragment, lines.fragments.items[first_fragment..]);
    }

    /// The last glyph of `line`, which ends in a hyphen, where the word that the
    /// hyphen breaks reads against the line. The hyphen is a letter of the word,
    /// and stands after it and not at the line's edge (css-text-4 §5.3).
    fn brokenAgainst(content: Content, line: Line) ?u32 {
        if (content.levels.len == 0) return null;
        var end = removedFrom(content, line);
        while (end > line.first and std.mem.startsWith(u8, content.text[content.glyphs[end - 1].cluster..], soft_hyphen)) end -= 1;
        if (end == line.first) return null;
        const is_right_to_left = content.levels[end - 1] & 1 == 1;
        return if (is_right_to_left != content.isRightToLeft(line.first)) end - 1 else null;
    }

    /// Where the pen of the hyphen that `line` ends in stands where
    /// `brokenAgainst` finds its word, once the glyphs are placed.
    pub fn hyphenWithin(lines: *const Lines, content: Content, line: Line) ?f32 {
        const g = brokenAgainst(content, line) orelse return null;
        const x = lines.positions.items[g].x;
        if (content.isRightToLeft(line.first)) return x - content.offsets[g] + content.glyphs[g].advance;
        return x + content.offsets[g] - lines.hyphenWidth(line.end);
    }

    /// Returns the fragment of box `b`, which is `part` of `line`, and gives
    /// its edges their room in `row_gaps`.
    inline fn fragmentOf(lines: *Lines, content: Content, line: Line, b: usize, part: Part) Fragment {
        const box = content.boxes[b];
        const gaps = lines.row_gaps.items;
        const left, const right = lines.extentWithin(part, line);
        if (part.left) |beside| gaps[beside.glyph][beside.side] += part.edges[0];
        if (part.right) |beside| gaps[beside.glyph][beside.side] += part.edges[1];
        return .{
            .box = @intCast(b),
            .rect = .{
                .x = left,
                .y = line.top + line.baseline + lines.shiftOf(b) - box.ascent - box.padding.top,
                .w = @max(right - left, 0),
                .h = box.ascent + box.descent + box.padding.top + box.padding.bottom,
            },
            .has_left = part.has_left,
            .has_right = part.has_right,
        };
    }

    /// Fills in the fragments of `line`, those from `first_fragment` on, of the
    /// boxes right inside box `parent` that hold no glyph and stand after one.
    /// It goes in the boxes' order, since each is past those before it.
    noinline fn placeEnded(lines: *Lines, content: Content, line: Line, shown: u32, is_last: bool, parent: usize, first_fragment: usize) void {
        var fragments = std.mem.reverseIterator(lines.fragments.items[first_fragment..]);
        while (fragments.nextPtr()) |fragment| {
            const b = fragment.box;
            var around = content.boxes[b].parent;
            // A box that starts after a forced break in it has no part before it.
            while (around != 0 and !lines.is_present.items[around]) around = content.boxes[around].parent;
            if (around != parent) continue;
            const part = lines.partOf(content.boxes, b, line, shown, is_last);
            if (!part.is_ended) continue;
            lines.placeEnded(content, line, shown, is_last, b, first_fragment);
            fragment.* = lines.fragmentOf(content, line, b, part);
            if (lines.box_rects.items[b].w < 0) lines.box_rects.items[b] = fragment.rect;
        }
    }

    /// Appends the parts of `whole`, a fragment of `box` that glyphs from
    /// outside the box stand between, from the side where the box's direction
    /// ends (css-writing-modes-4 §2.4.5).
    noinline fn split(lines: *Lines, gpa: Allocator, whole: Fragment, part: Part, box: Box, line: Line) Allocator.Error!void {
        const order = lines.row_order.items;
        const last_rank = lines.row_ranks.items[part.right.?.glyph];
        const first_part = lines.fragments.items.len;
        const is_cloned = lines.isCloned(whole.box);
        var rank = lines.row_ranks.items[part.left.?.glyph];
        while (rank <= last_rank) : (rank += 1) {
            if (!box.holds(line.first + order[rank])) continue;
            const left = order[rank];
            while (rank < last_rank and box.holds(line.first + order[rank + 1])) rank += 1;
            var piece = whole;
            piece.glyphs = .{ left, order[rank] };
            piece.has_left = if (left == part.left.?.glyph) whole.has_left else is_cloned;
            piece.has_right = if (rank == last_rank) whole.has_right else is_cloned;
            if (left != part.left.?.glyph) piece.rect.x = lines.penBeside(.{ .glyph = left, .side = 0 });
            const end = if (rank == last_rank) whole.rect.x + whole.rect.w else lines.penBeside(.{ .glyph = order[rank], .side = 1 });
            piece.rect.w = @max(end - piece.rect.x, 0);
            try lines.fragments.append(gpa, piece);
        }
        const parts = lines.fragments.items[first_part..];
        if (box.direction == .left_to_right) std.mem.reverse(Fragment, parts);
        for (parts, 1..) |*piece, count| piece.index = @intCast(parts.len - count);
    }

    /// The room that the end edges take which `line` repeats at its end.
    pub fn repeatedAfter(lines: *const Lines, line: Line) f32 {
        return if (line.mark == .overflow) 0 else Clone.after(lines.clones.items, line.end);
    }

    /// Whether every line that box `b` reaches repeats its edges.
    pub fn isCloned(lines: *const Lines, b: usize) bool {
        for (lines.clones.items) |clone| {
            if (clone.box == b) return true;
        }
        return false;
    }

    /// Grows the fragments of `line`, those from `first` on, whose boxes go on
    /// from the line before or to the next one by the edges that the line
    /// repeats: their own but for the margin, and those of the boxes inside
    /// them.
    noinline fn placeClones(lines: *Lines, content: Content, line: Line, first: usize) void {
        if (content.levels.len != 0) return;
        // An ellipsis stands after the boxes that it ends.
        const right_edge = line.offset + line.stretchedWidth(content) - if (line.mark.hasEllipsis()) lines.ellipsis_width else 0;
        for (lines.fragments.items[first..]) |*fragment| {
            const box = content.boxes[fragment.box];
            var left = fragment.rect.x;
            var right = left + fragment.rect.w;
            if (lines.isCloned(fragment.box)) {
                fragment.has_left = true;
                fragment.has_right = true;
            }
            if (box.first < line.first) {
                left = line.offset;
                for (lines.clones.items) |clone| {
                    if (!clone.isOpen(line.first) or !isAround(content.boxes, clone.box, fragment.box)) continue;
                    left += if (clone.box == fragment.box) box.margin_left else clone.start_edge;
                }
            }
            if (box.end > line.end) {
                right = right_edge;
                for (lines.clones.items) |clone| {
                    if (!clone.isOpen(line.end) or !isAround(content.boxes, clone.box, fragment.box)) continue;
                    right -= if (clone.box == fragment.box) box.margin_right else clone.end_edge;
                }
            }
            fragment.rect.x = left;
            fragment.rect.w = @max(right - left, 0);
            if (box.first >= line.first) lines.box_rects.items[fragment.box] = fragment.rect;
        }
    }

    /// The part of an inline box on a reordered line.
    const Part = struct {
        /// The glyphs its left and its right edge stand beside, from the
        /// line's first, or null on a line with no glyph.
        left: ?Beside,
        right: ?Beside,
        /// The room its left and its right edge take, margins included, and
        /// the margins alone, 0 for an edge on another line.
        edges: [2]f32,
        margins: [2]f32,
        /// Whether the box holds no glyph and stands after one.
        is_ended: bool = false,
        /// Whether its left and its right edge are on the line.
        has_left: bool,
        has_right: bool,
        /// How many glyphs from outside the box stand between its own.
        gaps: u32 = 0,

        const Beside = struct {
            glyph: u32,
            /// 0 for the glyph's left, and 1 for its right.
            side: u1,
        };
    };

    /// The part of `box`, the paragraph's box `b`, on `line`, whose glyphs
    /// stand as `row_ranks` has them, but for those from `shown` on, which take
    /// no room.
    fn partOf(lines: *const Lines, boxes: []const Box, b: usize, line: Line, shown: u32, is_last: bool) Part {
        const box = boxes[b];
        const starts = box.first >= line.first and (box.first < line.end or (box.first == line.end and (is_last or box.first == box.end)));
        const ends = box.end <= line.end and (box.end > line.first or box.first == box.end);
        const is_cloned = lines.isCloned(b);
        const has_left, const has_right = sidesOf(box.direction, starts or is_cloned, ends or (is_cloned and line.mark != .overflow));
        var part: Part = .{
            .left = null,
            .right = null,
            .edges = .{
                if (has_left) box.margin_left + box.padding.left else 0,
                if (has_right) box.padding.right + box.margin_right else 0,
            },
            .margins = .{ if (has_left) box.margin_left else 0, if (has_right) box.margin_right else 0 },
            .has_left = has_left,
            .has_right = has_right,
        };
        if (line.first == line.end) return part;
        const first = @max(box.first, line.first);
        const end = if (shown < line.end and box.end > shown) lines.edgesEnd(boxes, @intCast(b), line, shown) else @min(box.end, shown);
        if (first < end) {
            const ranks = lines.row_ranks.items[first - line.first .. end - line.first];
            const least, const most = std.mem.minMax(u32, ranks);
            part.left = .{ .glyph = lines.row_order.items[least], .side = 0 };
            part.right = .{ .glyph = lines.row_order.items[most], .side = 1 };
            part.gaps = most + 1 - least - (end - first);
            return part;
        }
        // A box with no glyph stands before the glyph after it, or after the
        // last one on the line or in the box around it, as that glyph reads.
        const is_after = box.first >= line.end or (box.first > line.first and endsAround(boxes, b));
        const glyph = if (is_after) @min(box.first, line.end) - 1 - line.first else @max(box.first, line.first) - line.first;
        const reads_left = lines.row_levels.items[glyph] & 1 == 1;
        const beside: Part.Beside = .{ .glyph = glyph, .side = @intFromBool(is_after != reads_left) };
        part.left = beside;
        part.right = beside;
        part.is_ended = is_after;
        return part;
    }

    /// One past the last glyph of `line` that box `b` covers, where those from
    /// `shown` on take no room and count only up to the last one that the start
    /// edge of a box inside it, or a box inside it with no glyph, stands beside.
    noinline fn edgesEnd(lines: *const Lines, boxes: []const Box, b: u32, line: Line, shown: u32) u32 {
        const end = @min(boxes[b].end, line.end);
        var result = shown;
        for (boxes[b + 1 ..], b + 1..) |inner, n| {
            if (inner.first > end) break;
            if (inner.first < end) {
                if (inner.first >= shown and startEdgeOf(inner) != 0) result = inner.first + 1;
            } else if (inner.end == end and inner.start_x != inner.end_x and lines.is_present.items[n] and isAround(boxes, b, @intCast(n))) return end;
        }
        return result;
    }

    /// Whether box `b`, which holds no glyph, stands after the last glyph of
    /// the innermost box around it that holds one.
    fn endsAround(boxes: []const Box, b: usize) bool {
        var at = boxes[b].parent;
        while (at != 0 and boxes[at].first == boxes[at].end) at = boxes[at].parent;
        return at != 0 and boxes[at].end == boxes[b].first;
    }

    /// The left and the right side of the border box of `part`, with the
    /// edges of the boxes inside it in `row_gaps`.
    fn extentWithin(lines: *const Lines, part: Part, line: Line) [2]f32 {
        const padding: [2]f32 = .{ part.edges[0] - part.margins[0], part.edges[1] - part.margins[1] };
        const left = part.left orelse return .{ line.offset + part.margins[0], line.offset + part.margins[0] + padding[0] + padding[1] };
        const right = part.right.?;
        const near = lines.penBeside(left);
        if (left.side == right.side) {
            const start = if (left.side == 0) near - part.edges[1] - padding[0] else near + part.margins[0];
            return .{ start, start + padding[0] + padding[1] };
        }
        return .{ near - padding[0], lines.penBeside(right) + padding[1] };
    }

    /// The pen `beside` a glyph, past the edges that `row_gaps` has there.
    fn penBeside(lines: *const Lines, beside: Part.Beside) f32 {
        const pen = lines.row_xs.items[beside.glyph];
        const gap = lines.row_gaps.items[beside.glyph][beside.side];
        return if (beside.side == 0) pen - gap else pen + lines.row_advances.items[beside.glyph] + gap;
    }

    /// Whether a fragment of a box in `boxes` reaches above the top of its
    /// line into the line before, where the order paint takes the lines in
    /// shows, and paint then draws the paragraph line by line (CSS 2.2
    /// Appendix E, step 7.2). Each line's fragments come before the next
    /// line's, and a fragment's content area lies within its line box. Paint
    /// asks it, where layout would pay for it on every line it places.
    pub fn isOverlapping(lines: *const Lines, boxes: []const Box) bool {
        const fragments = lines.fragments.items;
        var f: usize = 0;
        for (lines.lines.items) |line| {
            while (f < fragments.len) : (f += 1) {
                const fragment = fragments[f];
                if (fragment.rect.y + boxes[fragment.box].padding.top >= line.top + line.height) break;
                if (line.top > 0 and fragment.rect.y < line.top - wrap.tolerance) return true;
            }
        }
        return false;
    }

    /// Where the pen at glyph `g` of `line`, which stood at `x` on the long
    /// line, ends up: moved to the line's start and by the separators
    /// before `g`.
    inline fn penAt(content: Content, line: Line, g: u32, x: f32) f32 {
        const pen = x - line.x + line.offset;
        return if (line.stretch == 0) pen else pen + line.stretch * separatorsBefore(content.text, content.glyphs, content.units, content.owners, line, g);
    }

    /// How many separators that `justify` adds room after `line` has before
    /// glyph `g`.
    fn separatorsBefore(bytes: []const u8, glyphs: []const text.ShapedGlyph, units: []const Unit, owners: []const u32, line: Line, g: u32) f32 {
        var separators: u32 = 0;
        for (line.first..@min(g, hangStart(bytes, glyphs, units, owners, line.first, line.end))) |s| separators += @intFromBool(startsSeparator(bytes, glyphs[s].cluster));
        return @floatFromInt(separators);
    }
};

const empty_rect: geometry.Rect = .{ .x = 0, .y = 0, .w = -1, .h = -1 };

/// Whether a line `line_height` tall at `top`, cut in `band`, the room the
/// floats of `areas` leave beside a stretch `height` tall, reaches floats
/// past that stretch that leave it less room, as a line taller than the
/// strut does: CSS 2.2 §9.5 shortens a line box beside every float its
/// height reaches.
fn isNarrowerBelow(areas: []const float.Area, band: float.Room, top: f32, height: f32, line_height: f32, limit: f32) bool {
    if (line_height <= height + wrap.tolerance) return false;
    const tall = float.room(areas, top, top + line_height, 0, limit);
    return tall.left > band.left + wrap.tolerance or tall.right < band.right - wrap.tolerance;
}

/// Whether a line `line_height` tall, cut in `band` for a taller one of
/// `height`, has more room where it may start, at `from`: a box that made it
/// tall went to the next line, and the floats that the box reached no longer
/// stand beside it.
noinline fn isWiderAbove(areas: []const float.Area, band: float.Room, indent: LineIndent, from: f32, height: f32, line_height: f32, limit: f32) bool {
    if (line_height >= height - wrap.tolerance) return false;
    const own = indent.of(float.room(areas, from, from + line_height, 0, limit));
    return own.left < band.left - wrap.tolerance or own.right > band.right + wrap.tolerance;
}

/// The leftmost and the rightmost edge of the glyphs from `first` up to
/// `end` where they are placed.
fn extentOf(glyphs: []const text.ShapedGlyph, positions: []const geometry.Point, first: usize, end: usize) [2]f32 {
    var left = std.math.inf(f32);
    var right = -std.math.inf(f32);
    for (glyphs[first..end], positions[first..end]) |glyph, position| {
        left = @min(left, position.x);
        right = @max(right, position.x + glyph.advance);
    }
    return .{ left, right };
}

/// The units that may be on a line: those from `first` up to `end`, which
/// hold every unit with a glyph on it, and between them only units with no
/// glyph, which `touches` passes over. Units come in the order of their
/// glyphs, so the units of each line start where those of the line before
/// it do or later, and the range moves forward line by line.
pub const OnLine = struct {
    first: usize,
    end: usize,

    pub const start: OnLine = .{ .first = 0, .end = 0 };

    /// Moves the range from the line before to `line`.
    pub fn advance(on: *OnLine, units: []const Unit, line: Line) void {
        while (on.first < units.len and units[on.first].end <= line.first) on.first += 1;
        on.end = @max(on.end, on.first);
        while (on.end < units.len and units[on.end].first < line.end) on.end += 1;
    }

    /// The places of the scratch of `Lines` that a box or a unit on the
    /// line can take: every box but the root, then the unit's own place
    /// after the boxes.
    fn places(on: OnLine, boxes: usize) Places {
        return .{ .next_place = 1, .boxes = boxes, .end = boxes + on.end, .unit_start = boxes + on.first };
    }

    /// `places` for a line whose boxes are `listed`.
    fn placesAmong(on: OnLine, listed: []const u32, boxes: usize) PlacesAmong {
        return .{ .listed = listed, .unit_start = boxes + on.first, .end = boxes + on.end };
    }

    const PlacesAmong = struct {
        listed: []const u32,
        unit_start: usize,
        end: usize,
        at: usize = 0,

        fn next(it: *PlacesAmong) ?usize {
            defer it.at += 1;
            if (it.at < it.listed.len) return it.listed[it.at];
            const unit = it.unit_start + it.at - it.listed.len;
            return if (unit < it.end) unit else null;
        }
    };

    const Places = struct {
        next_place: usize,
        boxes: usize,
        end: usize,
        unit_start: usize,

        fn next(it: *Places) ?usize {
            if (it.next_place == it.boxes) it.next_place = @max(it.boxes, it.unit_start);
            if (it.next_place >= it.end) return null;
            defer it.next_place += 1;
            return it.next_place;
        }
    };
};

/// Whether a unit with glyphs from `first` up to `end` has any on `line`.
fn touches(first: u32, end: u32, line: Line) bool {
    return first < line.end and end > line.first;
}

fn grow(extent: *[2]f32, high: f32, low: f32) void {
    extent[0] = @min(extent[0], high);
    extent[1] = @max(extent[1], low);
}

/// Grows `into` to hold `rect`. A rectangle of negative width holds
/// nothing yet.
pub fn cover(into: *geometry.Rect, rect: geometry.Rect) void {
    if (into.w < 0) {
        into.* = rect;
        return;
    }
    // Read before the write: the literal is built in place.
    const x = @min(into.x, rect.x);
    const y = @min(into.y, rect.y);
    const right = @max(into.x + into.w, rect.x + rect.w);
    const bottom = @max(into.y + into.h, rect.y + rect.h);
    into.* = .{ .x = x, .y = y, .w = right - x, .h = bottom - y };
}

/// Widens `line`, which a forced break or the paragraph's end ends, by the
/// white space before glyph `end` that fits in `room`, where its run holds it: a
/// space that a sheet preserves and lets a line wrap after hangs there
/// only as far as it does not fit, so what fits counts in the line's
/// width, in its alignment and in a max-content size (css-text-4 §4.3.2,
/// phase II).
fn holdEndSpaces(content: Content, line: *Line, end: u32, room: f32, clones: []const Clone) void {
    if (end == line.first or !content.units[content.owners[end - 1]].holds_spaces) return;
    const last = content.glyphs[end - 1];
    line.width = @max(line.width, @min(last.x + last.advance - line.x + Clone.after(clones, line.end), room));
}

/// How far the white space at the end of `line` hangs past its width.
fn hangOf(content: Content, line: Line) f32 {
    var hang: f32 = 0;
    for (content.glyphs[contentEnd(content, line)..line.end]) |glyph| hang += glyph.advance;
    if (hang == 0 or line.is_soft) return hang;
    const end = flowEnd(content, line);
    if (!content.units[content.owners[end - 1]].holds_spaces) return hang;
    const last = content.glyphs[end - 1];
    return @max(last.x + last.advance - line.x - line.width, 0);
}

/// Whether the character at byte `at` of `bytes` is a word separator, where
/// `justify` adds room. False past the end.
pub fn startsSeparator(bytes: []const u8, at: u32) bool {
    if (at >= bytes.len) return false;
    // Few letters but those of ASCII start with a lower byte than the rest.
    return bytes[at] == ' ' or (bytes[at] >= 0xc2 and run_spacing.isWordSeparator(utf8.decodeFirst(bytes[at..]).value));
}

/// The glyph after the last one of `line` that is not white space that
/// hangs.
inline fn contentEnd(content: Content, line: Line) u32 {
    return hangStart(content.text, content.glyphs, content.units, content.owners, line.first, line.end);
}

/// `contentEnd` of the line from glyph `first` to `last`. It takes no
/// `Content`, whose address would have each line of `Lines.layOut` copy it.
pub fn hangStart(bytes: []const u8, glyphs: []const text.ShapedGlyph, units: []const Unit, owners: []const u32, first: u32, last: u32) u32 {
    var end = last;
    while (end > first and (white_space.isHanging(bytes, glyphs[end - 1].cluster) or isFloat(bytes, glyphs, units, owners, end - 1))) end -= 1;
    return end;
}

/// Whether glyph `g` is the placeholder of a float, which is on no line
/// (CSS 2.2 §9.5).
inline fn isFloat(bytes: []const u8, glyphs: []const text.ShapedGlyph, units: []const Unit, owners: []const u32, g: u32) bool {
    const cluster = glyphs[g].cluster;
    // The first byte of the placeholder starts few other characters.
    if (cluster >= bytes.len or bytes[cluster] != object_replacement[0]) return false;
    return units[owners[g]].float != .none;
}

/// The glyph after the last one of `line` that is not the placeholder of a
/// float.
inline fn flowEnd(content: Content, line: Line) u32 {
    var end = line.end;
    while (end > line.first and isFloat(content.text, content.glyphs, content.units, content.owners, end - 1)) end -= 1;
    return end;
}

/// Where the separators of `line` that `justify` adds room after end: before
/// the white space that hangs (css-text-3 §4.1.2).
inline fn stretchEnd(content: Content, line: Line) u32 {
    return if (line.stretch == 0) line.end else contentEnd(content, line);
}

/// The first of the collapsible spaces that go at the end of `line`, or its
/// end where none does.
inline fn removedFrom(content: Content, line: Line) u32 {
    return content.removableFrom(line.first, line.end);
}

/// The advances of the glyphs of `glyphs` from `from` up to `end`.
fn advancesIn(glyphs: []const text.ShapedGlyph, from: u32, end: u32) f32 {
    if (end <= from) return 0;
    var sum: f32 = 0;
    for (glyphs[from..end]) |glyph| sum += glyph.advance;
    return sum;
}

/// The width of what `line` holds without the white space at its end, which
/// `text-fit` scales with no line (css-text-5 §1.1.1).
fn fittedWidth(content: Content, line: Line) f32 {
    const end = contentEnd(content, line);
    if (end == line.end or !content.units[content.owners[line.end - 1]].keeps_spaces) return line.width;
    return line.width - advancesIn(content.glyphs, end, line.end);
}

/// Whether a glyph of a text stands on `line` before the white space at its
/// end.
fn holdsText(content: Content, line: Line) bool {
    for (content.owners[line.first..contentEnd(content, line)]) |owner| {
        if (!content.units[owner].is_atomic) return true;
    }
    return false;
}

/// Where `line` ends when it keeps only the glyphs within `room` of its
/// start, whole clusters with no white space at the end unless it
/// `keeps_space`, as a break that ends a line there.
fn clusterEnd(content: Content, line: Line, room: f32, keeps_space: bool) wrap.Break {
    var end = line.first;
    var width: f32 = 0;
    var g = line.first;
    while (g < line.end) {
        const cluster = content.glyphs[g].cluster;
        var next = g + 1;
        var right = content.glyphs[g].x + content.glyphs[g].advance;
        while (next < line.end and content.glyphs[next].cluster == cluster) : (next += 1) {
            right = @max(right, content.glyphs[next].x + content.glyphs[next].advance);
        }
        if (right - line.x > room + wrap.tolerance) break;
        if (keeps_space or !(white_space.isHanging(content.text, cluster) or isFloat(content.text, content.glyphs, content.units, content.owners, g))) {
            end = next;
            width = right - line.x;
        }
        g = next;
    }
    return .{ .glyph = end, .x = line.x + width, .content_end = line.x + width, .mandatory = true };
}

/// Where the first cluster of `line`, which holds a glyph, ends, as a break
/// that ends a line there.
fn firstClusterEnd(content: Content, line: Line) wrap.Break {
    const cluster = content.glyphs[line.first].cluster;
    var end = line.first;
    var right = line.x;
    while (end < line.end and content.glyphs[end].cluster == cluster) : (end += 1) {
        right = @max(right, content.glyphs[end].x + content.glyphs[end].advance);
    }
    return .{ .glyph = end, .x = right, .content_end = right, .mandatory = true };
}

/// The break of `content` before glyph `glyph`, which a line ends at.
fn breakAt(content: Content, glyph: u32) wrap.Break {
    return content.breaks[std.sort.partitionPoint(wrap.Break, content.breaks, glyph, isBreakBefore)];
}

/// Whether `b` comes before glyph `glyph`, which orders a paragraph's
/// breaks for `std.sort.partitionPoint`.
fn isBreakBefore(glyph: u32, b: wrap.Break) bool {
    return b.glyph < glyph;
}

/// The pen after the last of the glyphs from `first` up to `end`, or at
/// `first` when there are none.
inline fn lastRight(content: Content, first: u32, end: u32) f32 {
    if (end == first) return if (first < content.glyphs.len) content.glyphs[first].x else 0;
    const glyph = content.glyphs[end - 1];
    return glyph.x + glyph.advance;
}

/// Cuts a long line into lines no wider than `limit` where it can, as
/// `wrap.rows` does, and keeps where each one's content ends. Only `first`,
/// `end`, `x`, `width` and `is_soft` are set.
fn cut(gpa: Allocator, breaks: []const wrap.Break, limit: f32, out: *std.ArrayList(Line)) Allocator.Error!void {
    out.clearRetainingCapacity();
    try out.ensureTotalCapacity(gpa, breaks.len);
    var first: u32 = 0;
    var x: f32 = 0;
    var candidate: ?wrap.Break = null;
    for (breaks) |b| {
        if (candidate) |at| {
            if (b.content_end - x > limit + wrap.tolerance) {
                out.appendAssumeCapacity(started(first, at.glyph, x, @max(0, at.content_end - x), true));
                first = at.glyph;
                x = at.x;
                candidate = null;
            }
        }
        if (b.mandatory) {
            out.appendAssumeCapacity(started(first, b.glyph, x, @max(0, b.content_end - x), false));
            first = b.glyph;
            x = b.x;
            candidate = null;
        } else {
            candidate = b;
        }
    }
}

/// The room each line of a paragraph has: `limit`, less the indent that
/// `text-indent` gives the line in a paragraph `width` wide.
const Rooms = struct {
    limit: f32,
    indent: style.text_spacing.Indent = .{},
    width: f32 = 0,
    start_hang: f32 = 0,

    /// The room of the line that `is_first` says is first, or follows a
    /// forced break, which `is_after_break` says.
    fn of(rooms: Rooms, is_first: bool, is_after_break: bool) f32 {
        return rooms.limit - rooms.indent.of(rooms.width, is_first, is_after_break) + if (is_first) rooms.start_hang else 0;
    }
};

/// How a paragraph beside floats cuts its lines one at a time: at the
/// emergency breaks its wrapping allows, no more of them than its clamp
/// keeps, and moving a line too wide for the room beside a float down
/// below it. As browsers do, it keeps a line of a block that does not wrap
/// beside the float, and so one that ends in an ellipsis in a paragraph with
/// nowhere to break but its forced breaks.
const Wraps = struct {
    /// Whether lines go to `Cutter.nextWrapped`: where the wrapping is
    /// set, or a break follows a solidus, which only it ranks.
    is_wrapped: bool,
    uses_emergency: bool,
    moves: bool,
    most: u32,
    hyphen: Hyphen,
    /// An emergency break ends a narrower line only where it would not fit the
    /// whole room.
    narrowing: Narrowing = .none,

    fn of(lines: *const Lines, content: Content, limit: f32) Wraps {
        const wrapping = lines.wrapping;
        return .{
            .is_wrapped = !wrapping.isNone() or lines.has_after_solidus or lines.hangs.items.len != 0 or lines.avoids.items.len != 0 or lines.clones.items.len != 0,
            .uses_emergency = usesEmergency(wrapping, limit),
            .moves = wrapping.mode != .nowrap and (wrapping.overflow != .ellipsis or hasSoftBreak(content.breaks)),
            .most = lines.mostLines(),
            .hyphen = .of(lines, content),
        };
    }

    /// The next line that `cutter` cuts to `room`, ended in its hyphen
    /// where a soft hyphen ends it, so that a line too wide for the room
    /// beside a float with its hyphen moves below the float.
    fn next(wraps: Wraps, cutter: *Cutter, room: f32) ?Line {
        if (!wraps.is_wrapped) return cutter.next(room);
        const before = cutter.*;
        const is_whole = wraps.narrowing == .none;
        var line = cutter.nextWrapped(wraps.narrowing.of(room), wraps.uses_emergency and is_whole, wraps.hyphen) orelse return null;
        if (!is_whole and wraps.uses_emergency and line.width > room + wrap.tolerance) {
            cutter.* = before;
            line = cutter.nextWrapped(room, true, wraps.hyphen).?;
        }
        wraps.hyphen.mark(&line, room);
        return line;
    }
};

/// How a balanced paragraph cuts the lines beside its floats narrower.
const Narrowing = union(enum) {
    none,
    /// Each line this much narrower than its room.
    less: f32,
    /// Each line no wider than this.
    capped: f32,

    /// The narrowing that takes `amount` from the lines of a paragraph `limit`
    /// wide that no float is beside.
    fn by(way: std.meta.Tag(Narrowing), amount: f32, limit: f32) Narrowing {
        return switch (way) {
            .none => .none,
            .less => .{ .less = amount },
            .capped => .{ .capped = limit - amount },
        };
    }

    fn of(narrowing: Narrowing, room: f32) f32 {
        return switch (narrowing) {
            .none => room,
            .less => |less| room - less,
            .capped => |cap| if (room > cap) cap else room,
        };
    }
};

/// Whether `breaks` let a line end anywhere but at a forced break.
fn hasSoftBreak(breaks: []const wrap.Break) bool {
    for (breaks) |b| {
        if (!b.mandatory) return true;
    }
    return false;
}

/// Whether a paragraph `limit` wide that wraps as `wrapping` says may end
/// a line at an emergency break: under `overflow-wrap: anywhere` and
/// `word-break: break-word`, and under `overflow-wrap: break-word` but
/// where the minimum content width is asked, which it leaves alone.
fn usesEmergency(wrapping: text_wrap.Wrapping, limit: f32) bool {
    return wrapping.overflow_wrap == .anywhere or wrapping.word_break == .break_word or
        (wrapping.overflow_wrap == .break_word and limit > wrap.tolerance);
}

/// The hyphen that a line shows where it ends at a soft hyphen, as
/// `hyphens: manual` and `auto` ask, or inside a word where the patterns
/// of its language break it, as `auto` asks. It takes room at the line's
/// end (css-text-3 §5.4), so a line ends at either only where the hyphen
/// fits after it too, unless the line has nowhere else to end.
const Hyphen = struct {
    /// 0 for a paragraph that shows none.
    width: f32 = 0,
    /// As `Lines.own_hyphens`.
    own: []const OwnHyphen = &.{},
    text: []const u8 = "",
    glyphs: []const text.ShapedGlyph = &.{},
    /// The paragraph's breaks, where one is by the patterns.
    breaks: []const wrap.Break = &.{},
    /// The marks that hang at a break in its place.
    hangs: []const hanging.Hang = &.{},
    avoids: []const Avoid = &.{},
    clones: []const Clone = &.{},

    fn of(lines: *const Lines, content: Content) Hyphen {
        const hangs = lines.hangs.items;
        if (!lines.wrapping.hyphens.showsHyphen() or lines.hyphen_width == 0) return .{ .glyphs = content.glyphs, .hangs = hangs, .avoids = lines.avoids.items, .clones = lines.clones.items };
        return .{ .width = lines.hyphen_width, .own = lines.own_hyphens, .text = content.text, .glyphs = content.glyphs, .breaks = if (lines.has_patterns) content.breaks else &.{}, .hangs = hangs, .avoids = lines.avoids.items, .clones = lines.clones.items };
    }

    /// The room that a line ending at `b` takes past its content: for its
    /// hyphen, and for the edges that it repeats.
    fn after(hyphen: Hyphen, b: wrap.Break) f32 {
        const width = hyphen.widthAt(b);
        return if (hyphen.clones.len == 0) width else width + Clone.after(hyphen.clones, b.glyph);
    }

    /// The pen that a line starting after `b` starts at, which leaves room for
    /// the edges that it repeats.
    fn startAfter(hyphen: Hyphen, b: wrap.Break) f32 {
        return if (hyphen.clones.len == 0) b.x else b.x - Clone.before(hyphen.clones, b.glyph);
    }

    /// The room the hyphen takes at the end of a line that `b` ends: its
    /// width where `b` follows a soft hyphen or is a break by the
    /// patterns, and forces no break, or 0. A mark that hangs there gives
    /// its room back.
    fn widthAt(hyphen: Hyphen, b: wrap.Break) f32 {
        if (hyphen.hangs.len != 0) if (hanging.Hang.find(hyphen.hangs, b.glyph)) |hang| return -hang.width;
        if (hyphen.width == 0 or b.mandatory or b.glyph >= hyphen.glyphs.len) return 0;
        if (b.kind != .hyphen and !std.mem.endsWith(u8, hyphen.text[0..hyphen.glyphs[b.glyph].cluster], soft_hyphen)) return 0;
        return OwnHyphen.widthBefore(hyphen.own, b.glyph) orelse hyphen.width;
    }

    /// The break of `breaks` before `end` that ends a line from glyph `first`
    /// and pen `x`, in place of `at`, where a box avoids a break inside it: one
    /// inside the fewest such boxes that leaves the line within `room`, and of
    /// those the one that ranks first and stands last. Out of line, as few
    /// lines hold such a box.
    noinline fn outermost(hyphen: Hyphen, breaks: []const wrap.Break, first: u32, end: usize, x: f32, room: f32, at: usize) usize {
        if (breaks[at].kind == .emergency) return at;
        var best = at;
        var least = Avoid.countAround(hyphen.avoids, breaks[at].glyph);
        var i = end;
        while (i > 0 and breaks[i - 1].glyph > first) {
            i -= 1;
            const b = breaks[i];
            if (b.kind == .emergency or b.content_end + hyphen.after(b) - x > room + wrap.tolerance) continue;
            const count = Avoid.countAround(hyphen.avoids, b.glyph);
            if (count > least or (count == least and !(breaks[best].kind == .after_solidus and b.kind != .after_solidus))) continue;
            best = i;
            least = count;
        }
        return best;
    }

    /// Whether the break that a line ending before glyph `end` ends at is
    /// one by the patterns.
    fn isPattern(hyphen: Hyphen, end: u32) bool {
        const at = std.sort.binarySearch(wrap.Break, hyphen.breaks, end, orderBreak) orelse return false;
        return hyphen.breaks[at].kind == .hyphen;
    }

    fn orderBreak(glyph: u32, b: wrap.Break) std.math.Order {
        return std.math.order(glyph, b.glyph);
    }

    /// Ends `line`, cut to `room`, in the hyphen where a soft hyphen or a
    /// break by the patterns ends it, or hangs the mark at its end, and gives it
    /// the end edges that it repeats.
    fn mark(hyphen: Hyphen, line: *Line, room: f32) void {
        if (hyphen.clones.len != 0) line.width += Clone.after(hyphen.clones, line.end);
        if (hyphen.hangs.len != 0) if (hanging.Hang.find(hyphen.hangs, line.end)) |hang| {
            if (hang.is_forced or line.width > room + wrap.tolerance) line.width = @max(0, line.width - hang.width);
            return;
        };
        if (!line.is_soft or hyphen.width == 0) return;
        const width = hyphen.widthAt(.{ .glyph = line.end, .x = 0, .content_end = 0, .mandatory = false, .kind = if (hyphen.isPattern(line.end)) .hyphen else .soft });
        if (width == 0) return;
        line.mark = .hyphen;
        line.width += width;
    }
};

/// The hyphen of a unit whose text has another font or size than the
/// paragraph's, or asks for another string.
pub const OwnHyphen = struct {
    /// The unit's glyphs, the first of them and one past the last.
    first: u32,
    end: u32,
    /// As `Marks.size`.
    size: u32,
    mark: Marks.Mark,

    /// That of `hyphens`, which stand in the order of their glyphs, in which a
    /// line that ends before glyph `end` ends, or null for the paragraph's.
    pub fn before(hyphens: []const OwnHyphen, end: u32) ?*const OwnHyphen {
        if (hyphens.len == 0) return null;
        return &hyphens[std.sort.binarySearch(OwnHyphen, hyphens, end, orderEnd) orelse return null];
    }

    fn widthBefore(hyphens: []const OwnHyphen, end: u32) ?f32 {
        return (before(hyphens, end) orelse return null).mark.width;
    }

    fn orderEnd(end: u32, hyphen: OwnHyphen) std.math.Order {
        if (end <= hyphen.first) return .lt;
        return if (end > hyphen.end) .gt else .eq;
    }
};

/// An inline box whose start edge and end edge every line it reaches repeats,
/// as `box-decoration-break: clone` asks (css-break-3 §5.4).
pub const Clone = struct {
    /// The box, as an index into the paragraph's boxes.
    box: u32,
    /// Its glyphs: the first, and one past the last.
    first: u32,
    end: u32,
    /// The room each edge takes, margin, border and padding.
    start_edge: f32,
    end_edge: f32,

    /// Whether a break before `glyph` is inside the box.
    fn isOpen(clone: Clone, glyph: u32) bool {
        return clone.first < glyph and glyph < clone.end;
    }

    /// The room that the start edges take on a line that starts at `glyph`.
    fn before(clones: []const Clone, glyph: u32) f32 {
        var room: f32 = 0;
        for (clones) |clone| room += if (clone.isOpen(glyph)) clone.start_edge else 0;
        return room;
    }

    /// The room that the end edges take on a line that ends before `glyph`.
    fn after(clones: []const Clone, glyph: u32) f32 {
        var room: f32 = 0;
        for (clones) |clone| room += if (clone.isOpen(glyph)) clone.end_edge else 0;
        return room;
    }
};

/// The glyphs of an inline box that avoids a break inside it.
pub const Avoid = struct {
    first: u32,
    end: u32,

    /// How many of `avoids` a break before `glyph` is inside.
    fn countAround(avoids: []const Avoid, glyph: u32) u32 {
        var count: u32 = 0;
        for (avoids) |box| count += @intFromBool(box.first < glyph and glyph < box.end);
        return count;
    }
};

/// Where the content that `cutWrapped` cuts ends: at the last of its
/// breaks, or at `last` in its place, where a clamp cuts the paragraph,
/// with `room` kept after it for the clamp's ellipsis.
const Ending = struct {
    last: ?wrap.Break = null,
    room: f32 = 0,
};

/// Cuts a long line into lines as `cut` does, each to its room in `rooms`,
/// taking a break after a solidus only when no break of higher rank keeps
/// the line within its room, an emergency break, where `uses_emergency`,
/// only when no other break does, and a soft hyphen only where `hyphen` fits
/// after it or the line has nowhere else to end.
fn cutWrapped(gpa: Allocator, breaks: []const wrap.Break, rooms: Rooms, uses_emergency: bool, hyphen: Hyphen, ending: Ending, out: *std.ArrayList(Line)) Allocator.Error!void {
    out.clearRetainingCapacity();
    try out.ensureTotalCapacity(gpa, breaks.len);
    var first: u32 = 0;
    var x: f32 = 0;
    var room = rooms.of(true, false);
    var candidate: ?usize = null;
    var after_solidus: ?usize = null;
    var emergency: ?usize = null;
    var i: usize = 0;
    while (i < breaks.len) : (i += 1) {
        const is_end = i + 1 == breaks.len;
        const b = if (is_end) ending.last orelse breaks[i] else breaks[i];
        if (b.kind == .emergency and !uses_emergency) continue;
        const mark = if (is_end and ending.last != null) ending.room else hyphen.after(b);
        if (b.content_end + mark - x > room + wrap.tolerance) {
            if (candidate orelse after_solidus orelse emergency) |last| {
                // The content after a soft hyphen may fit where the
                // hyphen does not.
                if (!is_end and mark != 0 and b.content_end - x <= room + wrap.tolerance) continue;
                const at = if (hyphen.avoids.len == 0) last else hyphen.outermost(breaks, first, i, x, room, last);
                const found = breaks[at];
                out.appendAssumeCapacity(started(first, found.glyph, x, @max(0, found.content_end - x), true));
                first = found.glyph;
                x = hyphen.startAfter(found);
                room = rooms.of(false, false);
                candidate = null;
                after_solidus = null;
                emergency = null;
                i = at;
                continue;
            }
        }
        if (b.mandatory) {
            out.appendAssumeCapacity(started(first, b.glyph, x, @max(0, b.content_end - x), false));
            first = b.glyph;
            x = hyphen.startAfter(b);
            room = rooms.of(false, true);
            candidate = null;
            after_solidus = null;
            emergency = null;
        } else if (b.kind == .emergency) {
            emergency = i;
        } else if (b.kind == .after_solidus) {
            after_solidus = i;
        } else {
            candidate = i;
        }
    }
}

/// Cuts a long line where the lines of `fits` end, at other breaks only where
/// the content has none there. `out` takes a line for each.
fn cutAtFits(gpa: Allocator, content: Content, hyphen: Hyphen, fits: []const text_fit.Fits.Line, out: *std.ArrayList(Line)) Allocator.Error!void {
    out.clearRetainingCapacity();
    try out.ensureTotalCapacity(gpa, fits.len);
    var first: u32 = 0;
    var x: f32 = 0;
    var i: usize = 0;
    for (fits) |fit| {
        while (i + 1 < content.breaks.len and content.clusterAt(content.breaks[i].glyph) < fit.end) i += 1;
        const b = content.breaks[i];
        out.appendAssumeCapacity(started(first, b.glyph, x, @max(0, b.content_end - x), fit.is_soft));
        first = b.glyph;
        x = hyphen.startAfter(b);
        i = @min(i + 1, content.breaks.len - 1);
    }
}

/// `cut_lines` with a last line that a soft break started and that holds
/// one word given the last word of the line before it too, where the two
/// fit `limit`, as `text-wrap-style: pretty` asks.
fn prettyLines(breaks: []const wrap.Break, limit: f32, hyphen: Hyphen, cut_lines: []Line) void {
    if (cut_lines.len < 2) return;
    const last = &cut_lines[cut_lines.len - 1];
    const before = &cut_lines[cut_lines.len - 2];
    if (!before.is_soft) return;
    var start: ?usize = null;
    var end: ?usize = null;
    for (breaks, 0..) |b, i| {
        if (b.glyph == last.first and !b.mandatory and start == null) start = i;
        if (b.glyph == last.end and b.mandatory) end = i;
        // A break after a solidus is inside a word, as `wrap.prettyRows`
        // takes it.
        if (b.glyph > last.first and b.glyph < last.end and !b.mandatory and b.kind != .emergency and b.kind != .after_solidus) return;
    }
    const at_start = start orelse return;
    const at_end = end orelse return;
    var at = at_start;
    while (at > 0) {
        at -= 1;
        const b = breaks[at];
        if (b.glyph <= before.first or b.mandatory) return;
        if (b.kind == .emergency or b.kind == .after_solidus) continue;
        const x = hyphen.startAfter(b);
        if (breaks[at_end].content_end + hyphen.after(breaks[at_end]) - x > limit + wrap.tolerance) return;
        before.end = b.glyph;
        before.width = @max(0, b.content_end - before.x);
        last.first = b.glyph;
        last.x = x;
        last.width = @max(0, breaks[at_end].content_end - x);
        return;
    }
}

/// The alignment of a line as `text-align` and the paragraph's
/// `text-align-last` and `text-justify` give it: the last line and a line
/// that a forced break ends take `text-align-last` where it is not
/// `auto`, and `justify` under `text-justify: none` aligns to the start.
fn lineAlign(text_align: TextAlign, wrapping: text_wrap.Wrapping, is_last: bool) TextAlign {
    const own: TextAlign = if (!is_last) text_align else switch (wrapping.align_last) {
        .auto => text_align,
        .start => .start,
        .end => .end,
        .left => .left,
        .right => .right,
        .center => .center,
        .justify => .justify,
    };
    if (own == .justify and wrapping.justify == .none) return .start;
    return own;
}

/// U+00AD, after which a line may break and show a hyphen.
const soft_hyphen = "\u{ad}";

/// The text that stands for a float or an atomic inline among the runs of a
/// paragraph.
pub const object_replacement = "\u{fffc}";

/// How far a line starts in from its paragraph's start edge.
const LineIndent = struct {
    by: f32,
    is_right_to_left: bool,

    /// `band` with the indent taken from its start edge.
    fn of(indent: LineIndent, band: float.Room) float.Room {
        var result = band;
        if (indent.is_right_to_left) result.right -= indent.by else result.left += indent.by;
        return result;
    }
};

/// Cuts a long line into lines one at a time, each no wider than the limit
/// it is asked with where it can, as `cut` cuts them all at one limit. It is
/// a value, so a copy cuts again from where the copy was made. Modelled on
/// `std.mem.TokenIterator`.
const Cutter = struct {
    breaks: []const wrap.Break,
    /// The next break to look at.
    index: usize = 0,
    /// The first glyph of the next line, and the pen where it starts.
    first: u32 = 0,
    x: f32 = 0,
    /// The last break before the limit since the line started.
    candidate: ?wrap.Break = null,
    /// For `nextWrapped`, where `candidate` is, and the last break after a
    /// solidus and the last emergency break since the line started.
    candidate_index: usize = 0,
    after_solidus: ?usize = null,
    emergency: ?usize = null,

    /// The next line, no wider than `limit` where a break allows it, with
    /// only `first`, `end`, `x`, `width` and `is_soft` set, or null after
    /// the last.
    fn next(cutter: *Cutter, limit: f32) ?Line {
        while (cutter.index < cutter.breaks.len) {
            const b = cutter.breaks[cutter.index];
            if (cutter.candidate) |at| {
                if (b.content_end - cutter.x > limit + wrap.tolerance) {
                    const line = started(cutter.first, at.glyph, cutter.x, @max(0, at.content_end - cutter.x), true);
                    cutter.first = at.glyph;
                    cutter.x = at.x;
                    cutter.candidate = null;
                    return line;
                }
            }
            cutter.index += 1;
            if (b.mandatory) {
                const line = started(cutter.first, b.glyph, cutter.x, @max(0, b.content_end - cutter.x), false);
                cutter.first = b.glyph;
                cutter.x = b.x;
                cutter.candidate = null;
                return line;
            }
            cutter.candidate = b;
        }
        return null;
    }

    /// `next` for a paragraph whose wrapping may end a line at an emergency
    /// break, or whose breaks hold one after a solidus, which ranks them as
    /// `cutWrapped` does.
    fn nextWrapped(cutter: *Cutter, limit: f32, uses_emergency: bool, hyphen: Hyphen) ?Line {
        while (cutter.index < cutter.breaks.len) {
            const b = cutter.breaks[cutter.index];
            if (b.kind == .emergency and !uses_emergency) {
                cutter.index += 1;
                continue;
            }
            const mark = hyphen.after(b);
            if (b.content_end + mark - cutter.x > limit + wrap.tolerance) {
                const found: ?usize = if (cutter.candidate != null) cutter.candidate_index else cutter.after_solidus orelse cutter.emergency;
                if (found) |last| {
                    if (mark != 0 and b.content_end - cutter.x <= limit + wrap.tolerance) {
                        cutter.index += 1;
                        continue;
                    }
                    const at = if (hyphen.avoids.len == 0) last else hyphen.outermost(cutter.breaks, cutter.first, cutter.index, cutter.x, limit, last);
                    const end = cutter.breaks[at];
                    const line = started(cutter.first, end.glyph, cutter.x, @max(0, end.content_end - cutter.x), true);
                    cutter.first = end.glyph;
                    cutter.x = hyphen.startAfter(end);
                    cutter.candidate = null;
                    cutter.after_solidus = null;
                    cutter.emergency = null;
                    cutter.index = at + 1;
                    return line;
                }
            }
            cutter.index += 1;
            if (b.mandatory) {
                const line = started(cutter.first, b.glyph, cutter.x, @max(0, b.content_end - cutter.x), false);
                cutter.first = b.glyph;
                cutter.x = hyphen.startAfter(b);
                cutter.candidate = null;
                cutter.after_solidus = null;
                cutter.emergency = null;
                return line;
            } else if (b.kind == .emergency) {
                cutter.emergency = cutter.index - 1;
            } else if (b.kind == .after_solidus) {
                cutter.after_solidus = cutter.index - 1;
            } else {
                cutter.candidate = b;
                cutter.candidate_index = cutter.index - 1;
            }
        }
        return null;
    }

    /// Whether the line returned last was the last.
    fn isDone(cutter: *const Cutter) bool {
        return cutter.index == cutter.breaks.len and cutter.candidate == null;
    }
};

/// The size of the margin box of a float or an atomic inline among a
/// paragraph's runs, with the side a float goes to and the floats it clears.
pub const PartSize = struct {
    w: f32 = 0,
    h: f32 = 0,
    float: style.Float = .none,
    clear: style.Clear = .none,
    /// What lines wrap around where that is not the margin box.
    shape: float.Shape.Ref = .none,
    /// Whether its width is what the paragraph's width made it: less than its
    /// content, or a share.
    is_held: bool = false,

    pub fn of(extent: geometry.Size) PartSize {
        return .{ .w = extent.w, .h = extent.h };
    }

    pub fn size(part: PartSize) geometry.Size {
        return .{ .w = part.w, .h = part.h };
    }

    pub fn scaled(part: PartSize, scale: f32) PartSize {
        return .{ .w = part.w * scale, .h = part.h * scale, .float = part.float, .clear = part.clear, .shape = part.shape };
    }
};

/// The floats among a paragraph's units that are not placed yet, in order.
const FloatCursor = struct {
    units: []const Unit,
    /// The next unit to look at.
    index: usize = 0,
    /// How many floats were placed.
    placed: usize = 0,

    /// The next float not placed, or null.
    fn peek(cursor: *FloatCursor) ?Unit {
        while (cursor.index < cursor.units.len) : (cursor.index += 1) {
            const unit = cursor.units[cursor.index];
            if (unit.float != .none) return unit;
        }
        return null;
    }

    /// Notes that the float `peek` returned is placed.
    fn advance(cursor: *FloatCursor) void {
        cursor.index += 1;
        cursor.placed += 1;
    }
};

fn started(first: u32, end: u32, x: f32, width: f32, is_soft: bool) Line {
    return .{ .first = first, .end = end, .x = x, .width = width, .is_soft = is_soft, .top = 0, .height = 0, .baseline = 0, .offset = 0, .stretch = 0 };
}

/// What the wrapping of a paragraph's runs put among the places a line
/// may break, which the paragraph then marks on the breaks it places. One
/// byte, so that a paragraph with neither, as most are, tests both at
/// once. Modelled on the `Metadata` of `std.HashMap` in std/hash_map.zig.
pub const Tailored = bitpack struct(u8) {
    /// Whether a break is one that only a word too long for a line takes,
    /// which a line cut by `Lines.layOut` alone would take as any other.
    emergency: bool = false,
    /// Whether the patterns of a run's language put a break inside a word,
    /// as `hyphens: auto` asks, where a line that ends shows a hyphen as it
    /// does at a soft hyphen.
    patterns: bool = false,
    /// Whether a break follows a solidus and ranks below the others, as
    /// `line_break.Break.is_after_solidus` marks it, which a line cut by
    /// `Lines.layOut` alone would take as any other.
    after_solidus: bool = false,
    _: u5 = 0,

    pub const none: Tailored = .{};

    pub fn isNone(tailored: Tailored) bool {
        return @as(u8, @bitCast(tailored)) == 0;
    }
};

/// A paragraph's content and the lists it lives in, which a paragraph keeps
/// across renders so that a warm layout allocates nothing.
pub const Shaped = struct {
    text: std.ArrayList(u8) = .empty,
    glyphs: std.ArrayList(text.ShapedGlyph) = .empty,
    owners: std.ArrayList(u32) = .empty,
    units: std.ArrayList(Unit) = .empty,
    boxes: std.ArrayList(Box) = .empty,
    breaks: std.ArrayList(wrap.Break) = .empty,
    /// The level of each glyph, or nothing when all are 0, and the
    /// paragraph's level.
    levels: std.ArrayList(bidi.Level) = .empty,
    base_level: bidi.Level = 0,
    /// As `Content.levels_after`.
    levels_after: std.ArrayList(LevelAfter) = .empty,
    isolates: std.ArrayList(bidi.Isolate) = .empty,
    /// As `Content.offsets`, which the builder keeps when it is asked to.
    offsets: std.ArrayList(f32) = .empty,
    /// As `Content.fallbacks`.
    fallbacks: std.ArrayList(Fallback) = .empty,
    /// Device pixels for each logical pixel, as `Content.scale`.
    scale: f32 = 1,
    /// What a run's wrapping put among the places a line may break
    /// besides the soft wrap opportunities.
    tailored: Tailored = .none,
    /// The tabs that `settleTabs` advances, in the order of the text.
    tabs: std.ArrayList(Tab) = .empty,
    /// Whether it holds nothing that makes a line box, as
    /// `phantom.isPhantom` finds of a paragraph under a sheet.
    is_phantom: bool = false,
    /// Whether its last line holds floats alone, as `phantom.endsInFloats`
    /// finds of a paragraph under a sheet.
    ends_in_floats: bool = false,

    pub const empty: Shaped = .{};

    pub fn deinit(shaped: *Shaped, gpa: Allocator) void {
        shaped.text.deinit(gpa);
        shaped.glyphs.deinit(gpa);
        shaped.owners.deinit(gpa);
        shaped.units.deinit(gpa);
        shaped.boxes.deinit(gpa);
        shaped.breaks.deinit(gpa);
        shaped.levels.deinit(gpa);
        shaped.offsets.deinit(gpa);
        shaped.fallbacks.deinit(gpa);
        shaped.levels_after.deinit(gpa);
        shaped.isolates.deinit(gpa);
        shaped.tabs.deinit(gpa);
        shaped.* = undefined;
    }

    /// Where the text after element `element` of the paragraph starts in
    /// `text`.
    fn textAfter(shaped: *const Shaped, element: u32) usize {
        const units = shaped.units.items;
        const next = std.sort.upperBound(Unit, units, element, orderUnit);
        return if (next < units.len) units[next].text_start else shaped.text.items.len;
    }

    /// Empties every list and keeps its room.
    pub fn clearRetainingCapacity(shaped: *Shaped) void {
        shaped.text.clearRetainingCapacity();
        shaped.glyphs.clearRetainingCapacity();
        shaped.owners.clearRetainingCapacity();
        shaped.units.clearRetainingCapacity();
        shaped.boxes.clearRetainingCapacity();
        shaped.breaks.clearRetainingCapacity();
        shaped.levels.clearRetainingCapacity();
        shaped.offsets.clearRetainingCapacity();
        shaped.fallbacks.clearRetainingCapacity();
        shaped.levels_after.clearRetainingCapacity();
        shaped.isolates.clearRetainingCapacity();
        shaped.tabs.clearRetainingCapacity();
        shaped.base_level = 0;
        shaped.is_phantom = false;
        shaped.ends_in_floats = false;
    }

    /// Advances each tab to its stop on the line that `lines` cuts it to
    /// within `limit`, and moves what follows it on the long line. A line
    /// is cut again once a tab on it is set, since what fits may change.
    /// Out of line, as few paragraphs preserve a tab.
    pub noinline fn settleTabs(shaped: *Shaped, lines: *const Lines, limit: f32) void {
        for (shaped.tabs.items) |tab| shaped.advanceGlyph(tab.glyph, 0);
        if (lines.fitsOf().is_scaled) return shaped.settleFitted(lines, limit);
        const wraps: Wraps = .of(lines, shaped.content(), limit);
        var cutter: Cutter = .{ .breaks = shaped.breaks.items };
        var next_tab: usize = 0;
        var is_first = true;
        var is_after_break = false;
        while (next_tab < shaped.tabs.items.len) {
            const before = cutter;
            const indent = lines.startOf(limit, is_first, is_after_break);
            const line = wraps.next(&cutter, limit - indent) orelse return;
            const tab = shaped.tabs.items[next_tab];
            if (tab.glyph >= line.end) {
                is_first = false;
                is_after_break = !line.is_soft;
                continue;
            }
            const glyph = shaped.glyphs.items[tab.glyph];
            shaped.advanceGlyph(tab.glyph, tab.advanceFrom(glyph.x - line.x + indent));
            cutter = before;
            const again = wraps.next(&cutter, limit - indent).?;
            if (tab.glyph >= again.end) {
                // It goes to the next line, and to a stop of that one.
                shaped.advanceGlyph(tab.glyph, 0);
                is_first = false;
                is_after_break = !again.is_soft;
                continue;
            }
            next_tab += 1;
            cutter = before;
        }
    }

    /// `settleTabs` for lines that end where `Fits` has them, whatever a tab on
    /// them takes.
    fn settleFitted(shaped: *Shaped, lines: *const Lines, limit: f32) void {
        const fits = lines.fitsOf();
        const hyphen: Hyphen = .of(lines, shaped.content());
        for (shaped.tabs.items) |tab| {
            const glyph = shaped.glyphs.items[tab.glyph];
            const index = fits.lineAt(glyph.cluster);
            var start: f32 = 0;
            if (index != 0) for (shaped.breaks.items) |b| {
                if (shaped.content().clusterAt(b.glyph) < fits.lines.items[index - 1].end) continue;
                start = hyphen.startAfter(b);
                break;
            };
            const indent = lines.startOf(limit, index == 0, index != 0 and !fits.lines.items[index - 1].is_soft);
            shaped.advanceGlyph(tab.glyph, tab.advanceFrom(glyph.x - start + indent));
        }
    }

    /// Gives glyph `g` the advance `advance`, and moves the glyphs, the
    /// breaks and the edges after it.
    pub fn advanceGlyph(shaped: *Shaped, g: u32, advance: f32) void {
        const glyph = &shaped.glyphs.items[g];
        const by = advance - glyph.advance;
        if (by == 0) return;
        const is_content = shaped.units.items[shaped.owners.items[g]].keeps_spaces;
        glyph.advance = advance;
        for (shaped.glyphs.items[g + 1 ..]) |*after| after.x += by;
        for (shaped.breaks.items) |*b| {
            if (b.glyph <= g) continue;
            b.x += by;
            if (b.content_end > glyph.x or is_content) b.content_end += by;
        }
        for (shaped.boxes.items) |*box| {
            if (box.first > g) box.start_x += by;
            if (box.end > g) box.end_x += by;
        }
    }

    pub fn content(shaped: *const Shaped) Content {
        return .{
            .text = shaped.text.items,
            .glyphs = shaped.glyphs.items,
            .owners = shaped.owners.items,
            .units = shaped.units.items,
            .boxes = shaped.boxes.items,
            .breaks = shaped.breaks.items,
            .levels = shaped.levels.items,
            .base_level = shaped.base_level,
            .levels_after = shaped.levels_after.items,
            .isolates = shaped.isolates.items,
            .offsets = shaped.offsets.items,
            .scale = shaped.scale,
            .fallbacks = shaped.fallbacks.items,
        };
    }
};

/// Where an inline box starts or ends in a paragraph's text.
pub const Edge = struct {
    /// The byte offset in the paragraph's text.
    offset: u32,
    /// The box, as an index into `boxes`.
    box: u32,
    is_start: bool,
};

/// Puts the glyphs of a paragraph on one long line, item by item, and keeps
/// the places a line may end.
///
/// The text, the units and the boxes are in `shaped` before the first item.
/// An item is a stretch of the text that one font shaped, with clusters
/// from its start, and comes in the order of the text. Between items stand
/// the edges of the inline boxes, each moving the pen by its margin, border
/// and padding. A line that ends at an opportunity keeps the end edges
/// before it, and the next line takes the start edges after it.
pub const Builder = struct {
    shaped: *Shaped,
    /// In the order of the text, and at one offset, in the order of the
    /// elements.
    edges: []const Edge,
    /// What `line_break.opportunities` gave for the text.
    opportunities: []const line_break.Break,
    next_edge: usize = 0,
    /// The edges up to this one come before the next opportunity, though they
    /// stand at it: see `closedEnd`.
    closed_end: usize = 0,
    next_opportunity: usize = 0,
    next_unit: u32 = 0,
    pen: f32 = 0,
    /// The pen after the last glyph that is not white space that hangs,
    /// and after the end edges with room that followed it.
    content_end: f32 = 0,
    /// The pen before the start edges since the last glyph, where a line
    /// that ends before the next glyph has its end.
    open_pen: ?f32 = null,
    /// Whether to keep each glyph's offset in `Shaped.offsets`, which a
    /// paragraph with levels needs to reorder its lines.
    keeps_offsets: bool = false,
    /// Whether a forced break that the text ends in ends its last line,
    /// as it does under a sheet: the line box after it would hold nothing,
    /// and CSS 2.2 §9.4.2 gives such a line no height. zui's own text
    /// keeps the empty line after a line feed, as an editor shows it.
    ends_at_break: bool = false,

    /// Appends the glyphs of an item that starts at byte `offset` of the
    /// text, as the stack shaped them.
    pub fn addItem(builder: *Builder, gpa: Allocator, offset: u32, glyphs: []const text.ShapedGlyph) Allocator.Error!void {
        const shaped = builder.shaped;
        const first: u32 = @intCast(shaped.glyphs.items.len);
        const placed = try shaped.glyphs.addManyAsSlice(gpa, glyphs.len);
        const owners = try shaped.owners.addManyAsSlice(gpa, glyphs.len);
        const units = shaped.units.items;
        const bytes = shaped.text.items;
        // `reach` and the walk over the units do nothing for a glyph before
        // the next edge, opportunity or end of a unit, which most glyphs
        // are, so each glyph compares its cluster with the nearest of them,
        // and the pens live in locals that `reach` sees only when it runs.
        var stop = builder.nextStop();
        var unit_end = builder.unitEnd();
        var next = @min(stop, unit_end);
        var keeps_spaces = units[builder.next_unit].keeps_spaces;
        var unit_first = first;
        var start = builder.pen;
        var item_pen: f32 = 0;
        var pen = builder.pen;
        var content_end = builder.content_end;
        var open_pen = builder.open_pen;
        for (glyphs, placed, owners, first..) |glyph, *to, *owner, index| {
            const cluster = offset + glyph.cluster;
            if (cluster >= next) {
                // The white space of a run that keeps its spaces is
                // content, which nothing reads before here.
                if (keeps_spaces) content_end = pen;
                if (cluster >= stop) {
                    const before = builder.next_edge;
                    builder.pen = pen;
                    builder.content_end = content_end;
                    builder.open_pen = open_pen;
                    try builder.reach(gpa, cluster, @intCast(index));
                    pen = builder.pen;
                    content_end = builder.content_end;
                    open_pen = builder.open_pen;
                    // An edge inside an item moves what follows it.
                    if (builder.next_edge != before) {
                        start = pen - item_pen;
                    }
                    stop = builder.nextStop();
                }
                if (cluster >= unit_end) {
                    claim(&units[builder.next_unit], unit_first, @intCast(index));
                    unit_first = @intCast(index);
                    while (builder.next_unit + 1 < units.len and units[builder.next_unit].text_end <= cluster) builder.next_unit += 1;
                    unit_end = builder.unitEnd();
                    keeps_spaces = units[builder.next_unit].keeps_spaces;
                }
                next = @min(stop, unit_end);
            }
            to.* = glyph;
            to.cluster = cluster;
            to.x = start + glyph.x;
            owner.* = builder.next_unit;
            item_pen += glyph.advance;
            pen = start + item_pen;
            open_pen = null;
            const is_blank = white_space.isHanging(bytes, cluster);
            if (!is_blank) content_end = pen;
        }
        claim(&units[builder.next_unit], unit_first, first + @as(u32, @intCast(glyphs.len)));
        if (keeps_spaces) content_end = pen;
        builder.pen = pen;
        builder.content_end = content_end;
        builder.open_pen = open_pen;
        if (builder.keeps_offsets) try keepOffsets(shaped, gpa, glyphs);
    }

    /// Appends the placeholder of a float at byte `offset`. It is no content of
    /// a line, so the white space before it hangs where the line ends after it.
    pub fn addFloat(builder: *Builder, gpa: Allocator, offset: u32, placeholder: text.ShapedGlyph) Allocator.Error!void {
        // The edges and the opportunities before the float may add content.
        try builder.reach(gpa, offset, @intCast(builder.shaped.glyphs.items.len));
        const content_end = builder.content_end;
        try builder.addItem(gpa, offset, &.{placeholder});
        builder.content_end = content_end;
    }

    /// Whether the forced break at byte `offset` of the text, in inline box
    /// `innermost`, comes right after a start edge that takes room. The edge
    /// stays on the line that the break ends (css-break-3 §5.4), so the break
    /// then takes a glyph to hold it there, a placeholder with no advance that
    /// `addItem` appends.
    pub noinline fn endsAtEdge(builder: *Builder, gpa: Allocator, offset: u32, innermost: u32) Allocator.Error!bool {
        const glyph: u32 = @intCast(builder.shaped.glyphs.items.len);
        try builder.reach(gpa, offset, glyph);
        const boxes = builder.shaped.boxes.items;
        var b = innermost;
        while (b != 0 and boxes[b].first == glyph) : (b = boxes[b].parent) if (startEdgeOf(boxes[b]) != 0) return true;
        return false;
    }

    /// Appends how far each of `glyphs`, an item as the stack shaped it,
    /// stands off its pen. An edge moves the pen and the glyph alike.
    fn keepOffsets(shaped: *Shaped, gpa: Allocator, glyphs: []const text.ShapedGlyph) Allocator.Error!void {
        const offsets = try shaped.offsets.addManyAsSlice(gpa, glyphs.len);
        var pen: f32 = 0;
        for (glyphs, offsets) |glyph, *offset| {
            offset.* = glyph.x - pen;
            pen += glyph.advance;
        }
    }

    /// Gives `unit` the glyphs from `glyph_first` to `glyph_end`, which
    /// follow any it has.
    fn claim(unit: *Unit, glyph_first: u32, glyph_end: u32) void {
        if (glyph_first == glyph_end) return;
        if (unit.first == unit.end) unit.first = glyph_first;
        unit.end = glyph_end;
    }

    /// The offset of the next edge or opportunity, whichever comes first,
    /// which is where `reach` next has work.
    fn nextStop(builder: *const Builder) u32 {
        const edge_offset = if (builder.next_edge < builder.edges.len) builder.edges[builder.next_edge].offset else std.math.maxInt(u32);
        const opportunity_offset = if (builder.next_opportunity < builder.opportunities.len) builder.opportunities[builder.next_opportunity].offset else std.math.maxInt(u32);
        return @min(edge_offset, opportunity_offset);
    }

    /// The offset at which a glyph belongs to a unit after the current one,
    /// which the last unit has none of.
    fn unitEnd(builder: *const Builder) u32 {
        const units = builder.shaped.units.items;
        return if (builder.next_unit + 1 < units.len) units[builder.next_unit].text_end else std.math.maxInt(u32);
    }

    /// Takes the edges and the opportunities up to the end of the text, and
    /// appends the break that ends it.
    pub fn finish(builder: *Builder, gpa: Allocator) Allocator.Error!void {
        const shaped = builder.shaped;
        try builder.reach(gpa, @intCast(shaped.text.items.len), @intCast(shaped.glyphs.items.len));
        if (builder.ends_at_break and shaped.breaks.items.len != 0) {
            const last = shaped.breaks.items[shaped.breaks.items.len - 1];
            if (last.mandatory and last.glyph == shaped.glyphs.items.len) return;
        }
        try shaped.breaks.append(gpa, .{
            .glyph = @intCast(shaped.glyphs.items.len),
            .x = builder.pen,
            .content_end = builder.content_end,
            .mandatory = true,
        });
    }

    /// The room of the collapsible spaces right before glyph `glyph`, which
    /// go at the end of a line whatever edges stand after them (css-text-3
    /// §4.1.2).
    fn removableBefore(builder: *const Builder, glyph: u32) f32 {
        const view = builder.shaped.content();
        return advancesIn(view.glyphs, view.removableFrom(0, glyph), glyph);
    }

    /// Where the line after a forced break before glyph `glyph` starts: before
    /// the edges of the boxes still open that hold no glyph yet. The edges of a
    /// box that ends before the break stay on the line it ends.
    noinline fn penAfterBreak(builder: *const Builder, glyph: u32) f32 {
        var pen = builder.pen;
        var closed: usize = 0;
        var edges = std.mem.reverseIterator(builder.edges[0..builder.next_edge]);
        while (edges.next()) |edge| {
            if (!edge.is_start) {
                closed += 1;
                continue;
            }
            const box = builder.shaped.boxes.items[edge.box];
            if (box.first != glyph) break;
            if (closed > 0) closed -= 1 else pen = box.start_x;
        }
        return pen;
    }

    /// One past the last edge at the offset of the next one, a start edge, up to
    /// which each box that starts there also ends there. A line that wraps
    /// there keeps those boxes, as browsers do, and the next line takes the
    /// first box that holds what comes after.
    noinline fn closedEnd(builder: *const Builder) usize {
        const first = builder.next_edge;
        var result = first;
        var open: usize = 0;
        for (builder.edges[first..], first + 1..) |edge, end| {
            if (edge.offset != builder.edges[first].offset or (open == 0 and !edge.is_start)) break;
            if (edge.is_start) open += 1 else open -= 1;
            if (open == 0) result = end;
        }
        return result;
    }

    /// Takes every edge and opportunity before byte `offset`, and those at
    /// it: the end edges, then the boxes that hold nothing before a soft wrap,
    /// then the opportunity, then the start edges, at glyph `glyph`, the one
    /// that starts there.
    fn reach(builder: *Builder, gpa: Allocator, offset: u32, glyph: u32) Allocator.Error!void {
        const shaped = builder.shaped;
        while (true) {
            const edge_offset = if (builder.next_edge < builder.edges.len) builder.edges[builder.next_edge].offset else std.math.maxInt(u32);
            const opportunity_offset = if (builder.next_opportunity < builder.opportunities.len) builder.opportunities[builder.next_opportunity].offset else std.math.maxInt(u32);
            if (@min(edge_offset, opportunity_offset) > offset) return;
            var is_opportunity_first = opportunity_offset < edge_offset;
            if (opportunity_offset == edge_offset and builder.edges[builder.next_edge].is_start) {
                if (builder.next_edge >= builder.closed_end and !builder.opportunities[builder.next_opportunity].mandatory) builder.closed_end = builder.closedEnd();
                is_opportunity_first = builder.next_edge >= builder.closed_end;
            }
            if (is_opportunity_first) {
                const opportunity = builder.opportunities[builder.next_opportunity];
                builder.next_opportunity += 1;
                // A line can end only where a glyph starts, or at the end.
                // A forced break before that still ends a line, at this
                // glyph: a preserved line feed has no glyph, so the line
                // between two of them holds none, and css-text-3 §3 makes
                // each a forced break.
                // A joiner after a space shares its glyph, and disrupts no
                // break after it.
                if (opportunity.offset != offset) {
                    @branchHint(.unlikely);
                    if (!opportunity.mandatory and shaped.text.items[opportunity.offset - 1] != ' ') continue;
                }
                try shaped.breaks.append(gpa, .{
                    .glyph = glyph,
                    .x = builder.open_pen orelse builder.pen,
                    .content_end = builder.content_end,
                    .mandatory = opportunity.mandatory,
                });
                if (opportunity.mandatory and builder.open_pen != null) shaped.breaks.items[shaped.breaks.items.len - 1].x = builder.penAfterBreak(glyph);
                continue;
            }
            const edge = builder.edges[builder.next_edge];
            builder.next_edge += 1;
            const box = &shaped.boxes.items[edge.box];
            // css-inline-3 §3.1: the start edge takes the margin, border and
            // padding of the side the box's direction starts on, which a
            // line that reorders it puts on that side.
            const start_edge, const end_edge = switch (box.direction) {
                .left_to_right => [2]f32{ box.margin_left + box.padding.left, box.padding.right + box.margin_right },
                .right_to_left => [2]f32{ box.margin_right + box.padding.right, box.padding.left + box.margin_left },
            };
            if (edge.is_start) {
                if (builder.open_pen == null and builder.next_edge > builder.closed_end) builder.open_pen = builder.pen;
                box.start_x = builder.pen;
                box.first = glyph;
                box.end = glyph;
                builder.pen += start_edge;
                // The edge is content of a line that ends at the white space
                // after it.
                if (start_edge != 0 and white_space.isHanging(shaped.text.items, edge.offset)) builder.content_end = builder.pen - builder.removableBefore(glyph);
            } else {
                builder.pen += end_edge;
                box.end_x = builder.pen;
                box.end = glyph;
                // The edge of a box with glyphs stays on their line, and with
                // it an empty box inside it.
                if (end_edge != 0 and box.first != glyph) builder.open_pen = null;
                // The white space before an edge that takes no room still
                // hangs at the end of a line (css-text-4 §4.3.2), where an
                // edge with room, or a box of edges alone, is content.
                if (end_edge != 0 or (box.first == glyph and builder.pen != box.start_x)) builder.content_end = builder.pen - builder.removableBefore(glyph);
            }
        }
    }
};

/// The marks a paragraph's lines may end in, in the font and at the size of
/// its anchor, each null where the paragraph shows none.
pub const Marks = struct {
    /// The size their glyphs rasterize at, as `Unit.size`.
    size: u32 = 0,
    glyphs: std.ArrayList(text.ShapedGlyph) = .empty,
    hyphen: ?Mark = null,
    /// The hyphens of the units that have another, in the order of their glyphs.
    own_hyphens: std.ArrayList(OwnHyphen) = .empty,
    ellipsis: ?Mark = null,
    overflow: ?Mark = null,
    /// The room before `overflow` where it is a string.
    overflow_room: autospace.BeforeString = .none,
    /// How far the end of `ellipsis` hangs past the line.
    ellipsis_hang: f32 = 0,

    pub const empty: Marks = .{};

    /// Which mark a line ends in.
    pub const Kind = enum(u8) {
        none,
        /// The hyphen shown where a word breaks.
        hyphen,
        /// The ellipsis of `line-clamp`.
        ellipsis,
        /// That ellipsis after the hyphen of the word it cuts.
        hyphen_ellipsis,
        /// The ellipsis or the string of `text-overflow`.
        overflow,

        pub fn hasHyphen(kind: Kind) bool {
            return kind == .hyphen or kind == .hyphen_ellipsis;
        }

        pub fn hasEllipsis(kind: Kind) bool {
            return kind == .ellipsis or kind == .hyphen_ellipsis;
        }
    };

    /// The glyphs of a mark in `glyphs`, and the sum of their advances.
    pub const Mark = struct {
        first: u32,
        end: u32,
        width: f32,
    };

    pub fn deinit(marks: *Marks, gpa: Allocator) void {
        marks.glyphs.deinit(gpa);
        marks.own_hyphens.deinit(gpa);
        marks.* = undefined;
    }

    pub fn clearRetainingCapacity(marks: *Marks) void {
        marks.glyphs.clearRetainingCapacity();
        marks.own_hyphens.clearRetainingCapacity();
        marks.* = .{ .glyphs = marks.glyphs, .own_hyphens = marks.own_hyphens };
    }

    /// Keeps a copy of the glyphs of `mark`.
    pub fn append(marks: *Marks, gpa: Allocator, mark: wrap.Ellipsis) Allocator.Error!Mark {
        const first: u32 = @intCast(marks.glyphs.items.len);
        try marks.glyphs.appendSlice(gpa, mark.glyphs);
        return .{ .first = first, .end = @intCast(marks.glyphs.items.len), .width = mark.width };
    }

    pub fn of(marks: *const Marks, kind: Kind) ?Mark {
        return switch (kind) {
            .none => null,
            .hyphen => marks.hyphen,
            .ellipsis, .hyphen_ellipsis => marks.ellipsis,
            .overflow => marks.overflow,
        };
    }

    pub fn widthOf(marks: *const Marks, kind: Kind) f32 {
        return if (marks.of(kind)) |mark| mark.width else 0;
    }

    pub fn hasAny(marks: *const Marks) bool {
        return marks.glyphs.items.len != 0;
    }

    /// Whether a line may end in a mark for what the block cuts off, which
    /// takes the look of the block, where a hyphen takes that of its run.
    pub fn cutsOff(marks: *const Marks) bool {
        return marks.overflow != null or marks.ellipsis != null;
    }

    /// The most glyphs one of them has.
    pub fn longest(marks: *const Marks) usize {
        var most: usize = 0;
        for ([_]?Mark{ marks.hyphen, marks.ellipsis, marks.overflow }) |mark| {
            if (mark) |found| most = @max(most, found.end - found.first);
        }
        for (marks.own_hyphens.items) |own| most = @max(most, own.mark.end - own.mark.first);
        return most;
    }
};

/// Which width of its content an element is measured at: the least that holds
/// it, or all that it takes, its min-content and its max-content width
/// (css-sizing-3 §2.1).
pub const Extreme = enum {
    least,
    largest,

    /// The width that a leaf is asked its size at.
    pub fn room(extreme: Extreme) ?f32 {
        return switch (extreme) {
            .least => 0,
            .largest => null,
        };
    }

    /// Where the size measured at it is: `minContent` of layout.zig leaves it
    /// in the position of the element, and the pass going up in its extent.
    pub fn of(extreme: Extreme, rect: *const geometry.Rect) f32 {
        return switch (extreme) {
            .least => rect.x,
            .largest => rect.w,
        };
    }
};

pub const Extremes = std.enums.EnumArray(Extreme, f32);

/// What layout keeps for one paragraph across renders, by the paragraph's
/// place among those its tape declares, so that a paragraph whose content
/// and width did not change is neither shaped nor cut again.
pub const Kept = struct {
    /// Everything that building the content read, as `text/element.zig`
    /// notes it, which a render compares with what it declares to tell
    /// whether the content stands.
    inputs: std.ArrayList(u8) = .empty,
    /// The marks a line of the paragraph may end in, which its anchor's
    /// wrapping shows, as building its content shapes them.
    marks: Marks = .empty,
    /// How many times the content was built, which tells lines and records
    /// made from it that they are stale.
    contents: u32 = 0,
    is_shaped: bool = false,
    shaped: Shaped = .empty,
    lines: Lines = .empty,
    /// What `lines` was laid out for: a content, a limit, an alignment and
    /// a spacing.
    laid_contents: u32 = 0,
    limit: f32 = std.math.nan(f32),
    /// The width of the paragraph's content box in device pixels, with its
    /// edges on them, and the width layout computed before it put them
    /// there, which its lines are cut and aligned in.
    box_width: f32 = std.math.nan(f32),
    exact_width: f32 = std.math.nan(f32),
    text_align: TextAlign = .start,
    /// The spacing of the paragraph's anchor, whose indent `lines` took.
    spacing: style.text_spacing.Id = .none,
    /// How many times `lines` changed, which tells records made from it
    /// that they are stale.
    layouts: u32 = 0,
    /// For each element inside the paragraph, by its offset less one: the
    /// size layout gave a view mounted in it, in logical pixels, and the
    /// rectangle it takes from the corner of the paragraph's content box,
    /// in logical pixels too.
    sizes: std.ArrayList(geometry.Size) = .empty,
    placed: std.ArrayList(geometry.Rect) = .empty,
    /// How far the corner of the paragraph's content box stood from the
    /// device pixel that layout put it on, as the last layout found it.
    /// The rectangles of `placed`, the fragments and the glyphs round from
    /// it, as WebKit rounds each from its place on the page.
    corner: LineCache.Corner = .{},
    /// That device pixel from the corner of the paragraph's border box, in
    /// logical pixels: the borders and the padding, but for the part of a
    /// pixel that `corner` counts.
    inset: geometry.Point = .{},
    /// The corner the rectangles of `placed` were made for.
    placed_corner: LineCache.Corner = .{},
    /// The glyph records of the lines, in the order of the glyphs, from
    /// the corner of the content box, and each unit's part of them.
    records: std.ArrayList(scene.Record) = .empty,
    unit_records: std.ArrayList([2]u32) = .empty,
    /// The unit after the one whose records paint took last, where it
    /// looks first for the next run's.
    painted_unit: u32 = 0,
    /// For each glyph, and for the end, where its records start in
    /// `records`: the glyphs from `g` up to `h` have the records from
    /// `glyph_records[g]` up to `glyph_records[h]`. A glyph with no bitmap
    /// has none.
    glyph_records: std.ArrayList(u32) = .empty,
    /// The lines the records were made for. A line of a later layout that
    /// holds the same glyphs at the same place takes its records from
    /// these.
    records_lines: std.ArrayList(Line) = .empty,
    /// The lists that the next records are made in, from those above.
    spare_records: std.ArrayList(scene.Record) = .empty,
    spare_glyph_records: std.ArrayList(u32) = .empty,
    /// What the records were made for: a layout, a content, a scale and an
    /// atlas's generation.
    records_layouts: u32 = 0,
    records_contents: u32 = 0,
    records_scale: f32 = 0,
    records_generation: u32 = 0,
    /// The corner the records were made for.
    records_corner: LineCache.Corner = .{},
    /// Whether they were made for lines that `Lines.is_spread` was true of.
    has_spread_records: bool = false,
    /// For a paragraph inside a float or an atomic inline among the runs
    /// of another: how far the corner of that box's margin box stands from
    /// the device pixel its paragraph's lines put it on, which `corner`
    /// counts, so that the glyphs inside round from where they stand on
    /// the page as those of the line around the box do.
    shift: LineCache.Corner = .{},
    /// The shift that the last layout of that box put its elements with, which
    /// a line placed since may have changed.
    laid_shift: LineCache.Corner = .{},
    /// The pens of the glyphs moved by `corner`, while the records of a
    /// paragraph that stands off a device pixel are made.
    corner_pens: std.ArrayList(geometry.Point) = .empty,
    /// The floats among the paragraph's runs, as offsets from its element,
    /// in order, which building its content notes.
    floats: std.ArrayList(u32) = .empty,
    /// The boxes among the paragraph's runs that are atomic inlines or
    /// block-level, as offsets from its element, in order, which building its
    /// content notes.
    atomics: std.ArrayList(u32) = .empty,
    /// The boxes out of flow among the paragraph's runs, as offsets from
    /// its element, in order, which building its content notes. Each is a
    /// block container of its own, and nothing inside it is on the
    /// paragraph's lines.
    outs: std.ArrayList(u32) = .empty,
    /// Whether the last paint put the paragraph's records in the order of
    /// its lines, as it does when `Lines.isOverlapping`. For each fragment
    /// of `lines.fragments`, where its quad is among the records of the
    /// paragraph's segment, which paint notes and that order moves.
    line_paint: LinePaint = .none,
    fragment_records: std.ArrayList(u32) = .empty,
    /// For each box, where its fragments start and end among those of the
    /// lines, as `fragmentsOf` found them for the layout it names.
    fragment_ranges: std.ArrayList([2]u32) = .empty,
    ranges_layouts: u32 = 0,
    /// The box that `boxOf` found last.
    found_box: u32 = 0,
    /// The run before whose glyphs paint draws the marks of the lines again,
    /// as an element of the tape, or `Typographic.none`. Once it has, where the
    /// records after the marks as they were first drawn start.
    raising_run: u32 = Typographic.none,
    raised_from: u32 = Typographic.none,
    /// For each element inside the paragraph, by its offset less one: for
    /// an element inside a float or a box that is an atomic inline, the
    /// rectangle layout gave it from the corner of that box's margin box, and
    /// for such a box, the size of its margin box. The height of a table cell inside one is
    /// what its padding and its border take below its content. Zero elsewhere.
    float_rects: std.ArrayList(geometry.Rect) = .empty,
    /// The rectangles of `float_rects` before their edges moved to device
    /// pixels. Zero also for an element inside a paragraph there, which places
    /// it, and for every one on a tape whose boxes differ in writing mode.
    exact_rects: std.ArrayList(geometry.Rect) = .empty,
    float_extents: std.ArrayList(PartSize) = .empty,
    /// The floats that each block-level box among the runs was laid out around,
    /// and by the box's offset less one, where it stands in its part.
    beside: block_item.Beside = .{},
    block_places: std.ArrayList(block_item.Place) = .empty,
    /// For each element inside the paragraph, by its offset less one: how much
    /// further from its device pixel the lines put an element of a float or an
    /// atomic inline than the layout of that box did. Zero elsewhere.
    shifts: std.ArrayList(LineCache.Corner) = .empty,
    /// Whether layout met a float of the paragraph as it sized floats in
    /// the layout running now.
    is_float_met: bool = false,
    /// The width of the paragraph's content box, in logical pixels, that
    /// its floats and atomic inlines were last sized in, which a width that
    /// shrinks to fit and a percent are of, or infinity before layout knew
    /// it.
    part_limit: f32 = std.math.inf(f32),
    /// The least and the most width of each of `atomics`, for a paragraph that
    /// layout asks for its least width, which `is_least_asked` tells, or none.
    atomic_extremes: std.ArrayList(Extremes) = .empty,
    /// The least width that holds each of `floats` there, or null.
    floats_least: ?f32 = null,
    is_least_asked: bool = false,
    /// Whether layout asked the paragraph for its widest line while one of its
    /// parts was held to `part_limit`, which that width is not of.
    is_widest_held: bool = false,
    /// How far down a cell of a table holds its lines, for its
    /// `vertical-align`.
    fall: f32 = 0,
    /// How far down from its nearest device pixel the element's rectangle stands,
    /// in device pixels, where a cut into columns moves it there. `corner` counts it
    /// too.
    cut_top: f32 = 0,
    /// The border and the padding of a paragraph with floats or atomic
    /// inlines, in logical pixels, which its outside marker stands past.
    padding: geometry.Edges = .{},
    /// The definite height of the paragraph's content box, which a percent
    /// height of one of them is of, or infinity for one that has none.
    part_height: f32 = std.math.inf(f32),
    /// Whether one of them has a height, or a limit of it, that is a percent.
    has_height_share: bool = false,
    /// Whether one with such a height is no picture.
    has_box_share: bool = false,
    /// How high the lines were with each of those percents as `auto`, where
    /// `part_height` is of a box whose height only layout made definite, or
    /// null.
    held_height: ?f32 = null,
    /// What building and laying out the content of a paragraph with a
    /// first line or a first letter keeps, which nothing else reads.
    typographic: Typographic = .{},

    /// The order of a paragraph's records: each inline box's fragments
    /// together before its runs, or by line.
    pub const LinePaint = enum(u8) { none, done };

    /// Whether the paragraph was asked for its least width and does not know
    /// that of its atomic inlines and its floats.
    pub fn lacksExtremes(kept: *const Kept) bool {
        if (!kept.is_least_asked) return false;
        return kept.atomic_extremes.items.len != kept.atomics.items.len or (kept.floats.items.len != 0 and kept.floats_least == null);
    }

    /// Drops what `noteExtremes` keeps.
    pub fn forgetExtremes(kept: *Kept) void {
        kept.atomic_extremes.clearRetainingCapacity();
        kept.floats_least = null;
    }

    /// Keeps the least and the most width of the next of `atomics`, or of one
    /// of `floats`.
    pub fn noteExtremes(kept: *Kept, gpa: std.mem.Allocator, is_float: bool, extremes: Extremes) std.mem.Allocator.Error!void {
        if (!is_float) return kept.atomic_extremes.append(gpa, extremes);
        kept.floats_least = @max(kept.floats_least orelse 0, extremes.get(.least));
    }

    /// Whether the width of a float or an atomic inline of the paragraph is what
    /// `part_limit` made it.
    pub fn hasHeldPart(kept: *const Kept) bool {
        for ([_][]const u32{ kept.atomics.items, kept.floats.items }) |offsets| {
            for (offsets) |offset| if (kept.float_extents.items[offset - 1].is_held) return true;
        }
        return false;
    }

    /// The width of the lines, in logical pixels, with each atomic inline on
    /// them as wide as `extreme` has it, or null where the paragraph does not
    /// have `atomic_extremes`. The least is no narrower than `floats_least`,
    /// which it needs too.
    pub fn extremeWidth(kept: *const Kept, extreme: Extreme) ?f32 {
        const extremes = kept.atomic_extremes.items;
        if (extremes.len != kept.atomics.items.len) return null;
        const floats = if (extreme == .least and kept.floats.items.len != 0) kept.floats_least orelse return null else 0;
        const scale = kept.shaped.scale;
        const units = kept.shaped.units.items;
        var widest: f32 = 0;
        var widest_changed: f32 = 0;
        var next: usize = 0;
        for (kept.lines.lines.items) |line| {
            var change: f32 = 0;
            while (next < extremes.len) : (next += 1) {
                const offset = kept.atomics.items[next];
                const u = unitOf(units, offset) orelse continue;
                if (units[u].first >= line.end) break;
                change += extremes[next].get(extreme) - kept.sizes.items[offset - 1].w;
            }
            widest = @max(widest, line.width);
            widest_changed = @max(widest_changed, line.width + change * scale);
        }
        return @max(floats, (kept.lines.size.w + widest_changed - widest) / scale);
    }

    /// The width to cut the lines at for a content box `width` wide, in
    /// device pixels.
    pub fn limitFor(kept: *const Kept, width: f32) f32 {
        return if (@abs(width - kept.box_width) <= wrap.tolerance) kept.exact_width else width;
    }

    /// The width to cut the lines at in the content box that layout gave the
    /// paragraph, `width` device pixels wide with its edges on them. An atomic
    /// inline or a float around it that layout placed at another fraction of a
    /// pixel may have moved an edge since layout noted `box_width`.
    pub fn placedLimit(kept: *const Kept, width: f32) f32 {
        return if (@abs(width - kept.exact_width) < 1) kept.exact_width else width;
    }

    /// Puts each element of each atomic inline among the runs where the
    /// lines placed the atomic inline's margin box, from the corner of the
    /// content box, in logical pixels on device pixels: layout laid each
    /// out from the corner of its margin box, as it lays out a float. The
    /// content box stands `at` from its device pixel, which each rounds
    /// from.
    pub fn placeAtomics(kept: *Kept, tape: *const Tape, paragraph: u32, scale: f32, at: geometry.Point) void {
        const units = kept.shaped.units.items;
        for (kept.atomics.items) |offset| {
            const u = unitOf(units, offset) orelse continue;
            const corner = kept.lines.unit_rects.items[u];
            if (corner.w < 0) continue;
            kept.placePart(tape, paragraph, offset, scale, .{ .x = corner.x + at.x, .y = corner.y + at.y });
        }
    }

    /// The device pixel that the elements inside the float or the atomic
    /// inline at `offset` stand from, whose margin box starts at `x` on its
    /// line: the one that keeps them where they were in the box, whose left
    /// border edge layout had moved to a device pixel.
    pub fn partLeft(kept: *const Kept, offset: u32, scale: f32, x: f32) f32 {
        const margin = kept.exactOf(offset, scale).x * scale;
        return @floor(x + margin + 0.5) - @floor(margin + 0.5);
    }

    /// Puts each element of the float or the atomic inline at `offset` from
    /// the paragraph's element where its margin box's corner stands `corner`
    /// device pixels from the device pixel of the content box's corner. The
    /// box's own border box may end between device pixels, as one that
    /// shrinks to fit its text does, and each of its sides rounds from
    /// where it stands on the page.
    pub fn placePart(kept: *Kept, tape: *const Tape, paragraph: u32, offset: u32, scale: f32, corner: geometry.Point) void {
        const ends = tape.nodes.items(.end);
        const kinds = tape.nodes.items(.kind);
        if (offset - 1 >= kept.float_rects.items.len) return;
        const box = kept.exactOf(offset, scale);
        const spot = kept.spotOf(tape, offset, scale, corner);
        const left = @floor(corner.x + box.x * scale + 0.5);
        const top = if (spot.cut) |down| down + box.y * scale else @floor(corner.y + box.y * scale + 0.5);
        const x = spot.pixel.x / scale;
        const y = (spot.cut orelse spot.pixel.y) / scale;
        kept.placed.items[offset - 1] = .{
            .x = left / scale,
            .y = top / scale,
            .w = (@floor(corner.x + (box.x + box.w) * scale + 0.5) - left) / scale,
            .h = if (spot.cut != null) box.h else (@floor(corner.y + (box.y + box.h) * scale + 0.5) - top) / scale,
        };
        for (offset + 1..ends[paragraph + offset] - paragraph) |e| {
            if (e - 1 >= kept.float_rects.items.len) break;
            const rect = kept.float_rects.items[e - 1];
            var steps = kept.stepsOf(@intCast(e), scale, spot);
            // A text is cut again at the width that its layout gave it.
            if (kinds[paragraph + e] == .text) steps[2..].* = steps[0..2].*;
            kept.placed.items[e - 1] = .{
                .x = x + rect.x + steps[0] / scale,
                .y = y + rect.y + steps[1] / scale,
                .w = rect.w + (steps[2] - steps[0]) / scale,
                .h = rect.h + (steps[3] - steps[1]) / scale,
            };
        }
    }

    /// The rectangle of `float_rects` for the element at `offset` before its edges
    /// moved to device pixels, as far as `exact_rects` has it.
    pub fn exactOf(kept: *const Kept, offset: u32, scale: f32) geometry.Rect {
        return css_position.unsnapped(kept.float_rects.items[offset - 1], kept.exact_rects.items[offset - 1], scale);
    }

    /// Where the lines put a float or an atomic inline, in device pixels.
    pub const Spot = struct {
        /// The corner of its margin box.
        corner: geometry.Point,
        /// The device pixel that it stands on.
        pixel: geometry.Point,
        /// Where columns cut the tape, whose cut moves the edges down to device pixels,
        /// how far down the corner is from what `Kept.cut_top` says. Null in any other.
        cut: ?f32,
    };

    /// The spot of the float or the atomic inline at `offset` in `tape`, whose
    /// margin box's corner is at `corner`.
    pub fn spotOf(kept: *const Kept, tape: *const Tape, offset: u32, scale: f32, corner: geometry.Point) Spot {
        return .{
            .corner = corner,
            .pixel = .{ .x = kept.partLeft(offset, scale, corner.x), .y = @floor(corner.y + 0.5) },
            .cut = if (tape.layout_scratch.?.columns_use == .running) corner.y - kept.cut_top else null,
        };
    }

    /// How many device pixels further than the box around it each edge of the
    /// element at `offset` moves, its left and top one first, where layout moved
    /// them to pixels in a float or an atomic inline that stands at `spot`. Zero for
    /// one that `exact_rects` does not have.
    pub fn stepsOf(kept: *const Kept, offset: u32, scale: f32, spot: Spot) [4]f32 {
        const Edges = @Vector(4, f32);
        const rect = kept.exact_rects.items[offset - 1];
        const edges = Edges{ rect.x, rect.y, rect.x + rect.w, rect.y + rect.h } * @as(Edges, @splat(scale));
        if (@reduce(.And, edges == @as(Edges, @splat(0)))) return @splat(0);
        const half: Edges = @splat(0.5);
        const from: Edges = .{ spot.corner.x, spot.corner.y, spot.corner.x, spot.corner.y };
        const to: Edges = .{ spot.pixel.x, spot.pixel.y, spot.pixel.x, spot.pixel.y };
        const steps: [4]f32 = @floor(edges + from + half) - @floor(edges + half) - to;
        return if (spot.cut == null) steps else .{ steps[0], 0, steps[2], 0 };
    }

    /// Stands the outside marker of the paragraph, if it has one, before the
    /// border box around the room of the first line, so that the padding, as
    /// `text-align` and `text-indent` do, moves the text alone. A paragraph
    /// that reads right to left has it on its right. The floats inside a
    /// paragraph that `is_context`, a block formatting context, do not move the
    /// marker, which stands outside of it.
    pub noinline fn hangMarker(kept: *Kept, limit: f32, scale: f32, is_context: bool) void {
        const lines = &kept.lines;
        if (lines.lines.items.len == 0) return;
        const line = lines.lines.items[0];
        for (kept.shaped.units.items, lines.unit_rects.items) |unit, *rect| {
            if (unit.hang == 0) {
                if (unit.end == 0) continue;
                return;
            }
            const areas = if (lines.float_sizes.items.len != 0 and !is_context) lines.areas.items else lines.around.items;
            const band = float.room(areas, line.top, line.top + line.height, 0, if (std.math.isInf(limit)) lines.size.w else limit);
            rect.x = if (kept.shaped.base_level & 1 == 1) band.right + kept.padding.right * scale else band.left - kept.padding.left * scale - unit.hang;
            rect.w = unit.hang;
            return;
        }
    }

    /// The index of the line at whose end box `b`, which holds no glyph, stands
    /// though the glyph after it starts the next line. A line wraps right
    /// before a word, as WebKit has it, and leaves a box before the word on the
    /// line, unless an inline box that starts with the word holds the box or has
    /// an edge there, or the line is too long to hold it. Null for a box that
    /// stands anywhere else.
    fn lineEndedBy(kept: *const Kept, b: u32) ?usize {
        const content = kept.shaped.content();
        const box = content.boxes[b];
        const lines = kept.lines.lines.items;
        if (box.first != box.end or box.first == content.glyphs.len) return null;
        const next = std.sort.partitionPoint(Line, lines, box.first, startsBefore);
        if (next == 0 or next == lines.len or lines[next].first != box.first) return null;
        const line = lines[next - 1];
        if (!line.is_soft or line.width > kept.exact_width + wrap.tolerance or Scratch.hasEdgeBefore(content.boxes, b)) return null;
        // White space collapsed after the box keeps the boxes around it there.
        const is_held = box.parent != 0 and content.boxes[box.parent].first == box.first;
        if (is_held and !content.units[content.owners[box.first]].has_lost_space) return null;
        return next - 1;
    }

    /// Whether box `b`, which `lineEndedBy` found at a line's end, stands
    /// between the space the line wraps at and the word after it. In flow, its
    /// content and that word would have gone to the next line as one, since
    /// the space holds the soft wrap opportunity (css-text-3 §5.1).
    fn goesOn(kept: *const Kept, b: u32) bool {
        const content = kept.shaped.content();
        const glyph = content.boxes[b].first;
        if (content.units[content.owners[glyph]].has_lost_space) return false;
        return white_space.isHanging(content.text, content.glyphs[glyph - 1].cluster);
    }

    /// The pen at the end of line `index`, in device pixels from the corner of
    /// the content box: where its content ends, on the left for a paragraph
    /// that reads right to left where `is_reversed`.
    pub fn penAtEnd(kept: *const Kept, index: usize, is_reversed: bool) f32 {
        const line = kept.lines.lines.items[index];
        return line.offset + if (is_reversed) 0 else line.stretchedWidth(kept.shaped.content());
    }

    /// The fragment of no width that inline box `b` starts with at the end of
    /// a line, where a box with no glyph inside it stays there or a block-level
    /// box ends it, and the glyphs of `b` start on the next line, or null for
    /// any other box.
    pub fn startAtLineEnd(kept: *const Kept, b: u32, is_reversed: bool) ?Fragment {
        const boxes = kept.shaped.boxes.items;
        if (boxes[b].first == boxes[b].end) return null;
        if (kept.lines.blocks.items.len != 0) if (block_item.startBefore(kept, b, is_reversed)) |fragment| return fragment;
        for (boxes[b + 1 ..], b + 1..) |box, at| {
            if (box.first != boxes[b].first) return null;
            if (box.first != box.end or !isAround(boxes, b, @intCast(at))) continue;
            const index = kept.lineEndedBy(@intCast(at)) orelse return null;
            const line = kept.lines.lines.items[index];
            const next = kept.lines.lines.items[index + 1];
            const rect = kept.lines.box_rects.items[b];
            const y = rect.y - next.top - next.baseline + line.top + line.baseline;
            return .{ .box = b, .rect = .{ .x = kept.penAtEnd(index, is_reversed), .y = y, .w = 0, .h = rect.h } };
        }
        return null;
    }

    /// The inline box of element `element` of the paragraph. Paint takes the
    /// boxes in the order of the elements, so it looks first after the one it
    /// found last.
    pub fn boxOf(kept: *Kept, element: u32) ?u32 {
        const boxes = kept.shaped.boxes.items;
        const next = @min(kept.found_box + 1, boxes.len);
        const found: usize = for (boxes[next..], next..) |box, b| {
            if (box.element == element) break b;
        } else for (boxes[1..next], 1..) |box, b| {
            if (box.element == element) break b;
        } else return null;
        kept.found_box = @intCast(found);
        return kept.found_box;
    }

    /// Where the fragments of box `b` start and end among those of the lines.
    /// Between them stand those of other boxes on the same lines.
    pub fn fragmentsOf(kept: *Kept, gpa: Allocator, b: u32) Allocator.Error![2]u32 {
        if (kept.ranges_layouts != kept.layouts) try kept.indexFragments(gpa);
        return kept.fragment_ranges.items[b];
    }

    noinline fn indexFragments(kept: *Kept, gpa: Allocator) Allocator.Error!void {
        try kept.fragment_ranges.resize(gpa, kept.shaped.boxes.items.len);
        const ranges = kept.fragment_ranges.items;
        @memset(ranges, .{ 0, 0 });
        for (kept.lines.fragments.items, 0..) |fragment, f| {
            const range = &ranges[fragment.box];
            if (range[1] == 0) range[0] = @intCast(f);
            range[1] = @intCast(f + 1);
        }
        kept.ranges_layouts = kept.layouts;
    }

    /// Whether `box` holds more than white space past the end of the last line.
    pub fn isOpen(kept: *const Kept, box: Box) bool {
        const last = kept.lines.lines.getLastOrNull() orelse return false;
        if (box.end <= last.end) return false;
        const shaped = &kept.shaped;
        return hangStart(shaped.text.items, shaped.glyphs.items, shaped.units.items, shaped.owners.items, last.first, box.end) > last.end;
    }

    /// How far below the top of the first line the middle of the letters of
    /// `fragment` lies, in device pixels, which is on its own line however far
    /// its padding reaches.
    pub fn middleOf(kept: *const Kept, fragment: Fragment) f32 {
        const box = &kept.shaped.boxes.items[fragment.box];
        return fragment.rect.y + box.padding.top + (box.ascent + box.descent) / 2;
    }

    pub fn deinit(kept: *Kept, gpa: Allocator) void {
        kept.inputs.deinit(gpa);
        kept.marks.deinit(gpa);
        kept.shaped.deinit(gpa);
        kept.lines.deinit(gpa);
        kept.sizes.deinit(gpa);
        kept.placed.deinit(gpa);
        kept.floats.deinit(gpa);
        kept.atomics.deinit(gpa);
        kept.atomic_extremes.deinit(gpa);
        kept.outs.deinit(gpa);
        kept.fragment_records.deinit(gpa);
        kept.fragment_ranges.deinit(gpa);
        kept.float_rects.deinit(gpa);
        kept.exact_rects.deinit(gpa);
        kept.float_extents.deinit(gpa);
        kept.beside.deinit(gpa);
        kept.block_places.deinit(gpa);
        kept.shifts.deinit(gpa);
        kept.records.deinit(gpa);
        kept.unit_records.deinit(gpa);
        kept.glyph_records.deinit(gpa);
        kept.records_lines.deinit(gpa);
        kept.spare_records.deinit(gpa);
        kept.spare_glyph_records.deinit(gpa);
        kept.corner_pens.deinit(gpa);
        kept.typographic.deinit(gpa);
        kept.* = undefined;
    }
};

/// What a paragraph whose first line or first letter a sheet styles keeps
/// of its content and its lines, in device pixels, from the corner of its
/// content box.
pub const Typographic = struct {
    /// The byte of the text where a first line whose look moves glyphs
    /// ends, where its break is forced: where it ended when every run was
    /// laid out in its look, as the first line's style lays it out
    /// (css-pseudo-4 §2.3.2). `whole` while that layout is to come, which
    /// gives every run the look.
    line_end: u32 = whole,
    /// How far finding `line_end` has come, which `text/typographic.zig`'s
    /// `isLineEndMoved` steps once each time the lines are laid out.
    line_state: LineState = .finding,
    /// The content and the limit the lines had when `line_end` was found.
    line_contents: u32 = 0,
    line_limit: f32 = std.math.nan(f32),
    /// The ascent and the descent of the first line's root inline box,
    /// whose content area its background fills.
    line_ascent: f32 = 0,
    line_descent: f32 = 0,
    /// The unit of the first letter, as an index into the units, or `none`.
    letter_unit: u32 = none,
    /// Of a first letter that floats: its glyphs, shaped apart from the
    /// lines with their clusters from its first byte, the size they
    /// rasterize at, their pens once laid out, the margin box of its float
    /// and its border box, and its records among the paragraph's records.
    letter_glyphs: std.ArrayList(text.ShapedGlyph) = .empty,
    letter_size: u32 = 0,
    letter_pens: std.ArrayList(geometry.Point) = .empty,
    letter_extent: geometry.Size = .{},
    letter_rect: geometry.Rect = .{},
    letter_records: [2]u32 = .{ 0, 0 },
    /// How many records of the marks that end lines are in the color of the
    /// first line. They come before the others.
    mark_records: u32 = 0,
    /// By unit, how many records its marks of emphasis have.
    emphasis_records: std.ArrayList(u32) = .empty,
    /// The metrics of the floating letter's font, rounded, and what its one
    /// line has above them.
    letter_ascent: f32 = 0,
    letter_descent: f32 = 0,
    letter_leading: f32 = 0,
    /// How many floats among the runs come before the floating letter,
    /// which is where its float is among `Lines.float_sizes` and
    /// `Lines.own`.
    letter_float: u32 = 0,
    /// For each glyph of the letter, where its records start, which making
    /// them writes.
    letter_firsts: std.ArrayList(u32) = .empty,
    /// The letter's pens moved by the paragraph's corner, while its records
    /// are made.
    letter_moved: std.ArrayList(geometry.Point) = .empty,

    pub const whole = std.math.maxInt(u32);
    pub const none = std.math.maxInt(u32);

    pub const LineState = enum(u8) {
        /// The lines were laid out with every run in the first line's
        /// look, and `line_end` is to be read from them.
        finding,
        /// The content was split at `line_end`, and the lines laid out
        /// from it are the first line's.
        splitting,
        /// `line_end` stands while the content and the limit stand.
        found,
    };

    pub fn deinit(typographic: *Typographic, gpa: Allocator) void {
        typographic.letter_glyphs.deinit(gpa);
        typographic.emphasis_records.deinit(gpa);
        typographic.letter_pens.deinit(gpa);
        typographic.letter_firsts.deinit(gpa);
        typographic.letter_moved.deinit(gpa);
        typographic.* = undefined;
    }

    /// Whether the first letter floats.
    pub fn isLetterFloating(typographic: *const Typographic) bool {
        return typographic.letter_glyphs.items.len != 0;
    }
};

/// What a tape keeps for its paragraphs.
pub const Scratch = struct {
    gpa: Allocator,
    /// The paragraphs the tape declares, in declaration order.
    declared: std.ArrayList(Tape.Paragraph) = .empty,
    /// Whether a paragraph's anchor may come before that of one declared
    /// before it, as that of the line of pictures in an `::after` box does.
    has_early_anchors: bool = false,
    /// The elements inside paragraphs that declared a vertical alignment,
    /// in declaration order.
    alignments: std.ArrayList(Tape.InlineAlign) = .empty,
    /// Whether one of `alignments` ever had a `white-space-trim`, and what
    /// each text of the paragraph being built keeps then.
    is_trimming: bool = false,
    cuts: std.ArrayList(text.white_space_trim.Cut) = .empty,
    /// Whether one of `alignments` ever had a `wrap-inside` of `avoid`.
    has_avoids: bool = false,
    /// Whether one repeats its edges on every line.
    has_clones: bool = false,
    /// Whether one aligns a baseline that only the font gives, or says which
    /// line of an atomic inline gives its own.
    has_baselines: bool = false,
    /// Whether a paragraph ever had an annotation of `ruby.zig`, whose white
    /// space `cuts` holds too, so that `is_trimming` then holds.
    has_rubies: bool = false,
    /// The elements of the paragraph being built whose forced breaks are spaces.
    unbroken: std.ArrayList(ruby.Unbroken) = .empty,
    /// Whether a paragraph ever had one of `firsts`, or a mark for what its
    /// block cuts off, either of which its anchor paints.
    paints_anchors: bool = false,
    /// What a sheet gives the first lines and the first letters of the
    /// paragraphs, by paragraph in declaration order, which the cascade
    /// writes after each restyle of the tape's view and layout and paint
    /// read. Empty when the sheet styles neither.
    firsts: std.ArrayList(Firsts) = .empty,
    /// One for each paragraph any render declared, never shorter.
    kept: std.ArrayList(Kept) = .empty,
    /// Layout's copy of the tape with the insides of the paragraphs left
    /// out, which element of the tape each of its elements is, and how
    /// many of the tape's elements come before each in the copy.
    copy: Tape = .empty,
    copy_nodes: std.ArrayList(u32) = .empty,
    before: std.ArrayList(u32) = .empty,
    /// The paragraphs layout found in the tape it lays out, which is the
    /// tape or a part of it.
    found: std.ArrayList(Found) = .empty,
    /// Whether one of them has a float on its lines.
    has_floats: bool = false,
    /// Whether one of them holds a block-level box.
    has_blocks: bool = false,
    /// What building a paragraph's content works in.
    opportunities: std.ArrayList(line_break.Break) = .empty,
    edges: std.ArrayList(Edge) = .empty,
    open_boxes: std.ArrayList(u32) = .empty,
    /// Where UAX #9 works for the paragraph being built, the controls its
    /// boxes put into its text, and the level of each byte.
    bidi: bidi.Scratch = .empty,
    controls: std.ArrayList(bidi.Control) = .empty,
    byte_levels: std.ArrayList(bidi.Level) = .empty,
    /// The glyphs of a run whose letters join with the runs beside it.
    joined: std.ArrayList(text.ShapedGlyph) = .empty,
    /// Layout's tape of the elements of one float inside a paragraph, and
    /// which element of the tape each of its elements is.
    float_part: Tape = .empty,
    float_part_nodes: std.ArrayList(u32) = .empty,
    /// For each element of `float_part`, its rectangle before its edges moved
    /// to device pixels, or zero for one the passes did not place.
    float_exact: std.ArrayList(geometry.Rect) = .empty,
    /// What layout sets aside while it lays out a float or an atomic inline
    /// that holds paragraphs of its own: one for each such box around the
    /// one being laid out, the outermost first, and those a deeper layout
    /// left, whose lists keep their capacity.
    levels: std.ArrayList(*Level) = .empty,
    /// How many of `levels` are in use.
    depth: u32 = 0,

    /// What layout was gathering when it came to a float or an atomic
    /// inline that holds paragraphs of its own, set aside while that box
    /// lays out its paragraphs through the same lists, as a block
    /// container of its own does (CSS 2.2 §9.2.4).
    pub const Level = struct {
        /// The elements of the box, as `float_part` holds those of a box
        /// with no paragraph.
        part: Tape = .empty,
        exact: std.ArrayList(geometry.Rect) = .empty,
        /// The `copy`, `copy_nodes`, `before` and `found` of the tape
        /// around the box.
        copy: Tape = .empty,
        copy_nodes: std.ArrayList(u32) = .empty,
        before: std.ArrayList(u32) = .empty,
        found: std.ArrayList(Found) = .empty,
        has_floats: bool = false,
        has_blocks: bool = false,

        /// Exchanges what the level holds with what `scratch` gathers in,
        /// as `std.mem.swap` exchanges two values.
        fn exchange(level: *Level, scratch: *Scratch) void {
            std.mem.swap(Tape, &level.part, &scratch.float_part);
            std.mem.swap(std.ArrayList(geometry.Rect), &level.exact, &scratch.float_exact);
            std.mem.swap(Tape, &level.copy, &scratch.copy);
            std.mem.swap(std.ArrayList(u32), &level.copy_nodes, &scratch.copy_nodes);
            std.mem.swap(std.ArrayList(u32), &level.before, &scratch.before);
            std.mem.swap(std.ArrayList(Found), &level.found, &scratch.found);
            std.mem.swap(bool, &level.has_floats, &scratch.has_floats);
            std.mem.swap(bool, &level.has_blocks, &scratch.has_blocks);
        }

        fn deinit(level: *Level, gpa: Allocator) void {
            assert(level.part.layout_scratch == null);
            assert(level.copy.layout_scratch == null);
            level.part.deinit(gpa);
            level.exact.deinit(gpa);
            level.copy.deinit(gpa);
            level.copy_nodes.deinit(gpa);
            level.before.deinit(gpa);
            level.found.deinit(gpa);
            level.* = undefined;
        }
    };

    /// Sets aside what layout gathered of the tape it lays out, and the
    /// part in `float_part`, which the level returned holds as `part`
    /// until `leave`, so that the part lays out its own paragraphs, and
    /// the parts inside them theirs, through the lists of the scratch.
    pub fn enter(scratch: *Scratch) Allocator.Error!*Level {
        if (scratch.depth == scratch.levels.items.len) {
            const made = try scratch.gpa.create(Level);
            errdefer scratch.gpa.destroy(made);
            made.* = .{};
            try scratch.levels.append(scratch.gpa, made);
        }
        const level = scratch.levels.items[scratch.depth];
        scratch.depth += 1;
        level.exchange(scratch);
        return level;
    }

    /// Puts back what `enter` set aside, and the part in `float_part`.
    pub fn leave(scratch: *Scratch, level: *Level) void {
        assert(scratch.levels.items[scratch.depth - 1] == level);
        level.exchange(scratch);
        scratch.depth -= 1;
    }

    pub fn deinit(scratch: *Scratch) void {
        const gpa = scratch.gpa;
        scratch.declared.deinit(gpa);
        scratch.alignments.deinit(gpa);
        scratch.cuts.deinit(gpa);
        scratch.unbroken.deinit(gpa);
        scratch.firsts.deinit(gpa);
        for (scratch.kept.items) |*kept| kept.deinit(gpa);
        scratch.kept.deinit(gpa);
        scratch.copy.deinit(gpa);
        scratch.copy_nodes.deinit(gpa);
        scratch.before.deinit(gpa);
        scratch.found.deinit(gpa);
        // The part borrows the scratch of the tape it is made from while it
        // is laid out, and holds none of its own.
        assert(scratch.float_part.layout_scratch == null);
        scratch.float_part.deinit(gpa);
        scratch.float_part_nodes.deinit(gpa);
        scratch.float_exact.deinit(gpa);
        assert(scratch.depth == 0);
        for (scratch.levels.items) |level| {
            level.deinit(gpa);
            gpa.destroy(level);
        }
        scratch.levels.deinit(gpa);
        scratch.opportunities.deinit(gpa);
        scratch.edges.deinit(gpa);
        scratch.open_boxes.deinit(gpa);
        scratch.bidi.deinit(gpa);
        scratch.controls.deinit(gpa);
        scratch.byte_levels.deinit(gpa);
        scratch.joined.deinit(gpa);
        scratch.* = undefined;
    }

    /// The paragraph at element `node` of the tape, as an index into
    /// `declared`, or null.
    pub fn paragraphOfNode(scratch: *const Scratch, node: u32) ?u32 {
        const found = std.sort.binarySearch(Tape.Paragraph, scratch.declared.items, node, orderNode) orelse return null;
        return @intCast(found);
    }

    /// An inline box of a paragraph, as `declared` and the boxes of its
    /// content index them.
    pub const Standing = struct {
        paragraph: u32,
        box: u32,
    };

    /// The inline box that element `n` of `tape` is in the nearest
    /// paragraph around it: one of its inline boxes, or the empty box that
    /// stands for a box out of flow among its runs. Null for an element
    /// that is no inline box of that paragraph, as one inside a float or
    /// an atomic inline there is not, and for one that no paragraph holds.
    pub fn standingOf(scratch: *const Scratch, tape: *const Tape, n: u32) ?Standing {
        const parents = tape.nodes.items(.parent);
        var at = n;
        while (at != 0) {
            at = parents[at];
            const p = scratch.paragraphOfNode(at) orelse continue;
            const kept = &scratch.kept.items[p];
            if (!kept.is_shaped) return null;
            for (kept.shaped.boxes.items, 0..) |box, b| {
                if (box.element == n - at) return .{ .paragraph = p, .box = @intCast(b) };
            }
            return null;
        }
        return null;
    }

    /// Whether the clamp of a block left the inline box `standing` on no
    /// line: the lines that would hold it are past the clamp's last
    /// (css-overflow-4 §5).
    pub fn isCut(scratch: *const Scratch, standing: Standing) bool {
        const lines = &scratch.kept.items[standing.paragraph].lines;
        if (standing.box >= lines.box_rects.items.len) return false;
        return lines.box_rects.items[standing.box].w < 0 and lines.natural_count > lines.lines.items.len;
    }

    /// Adds to `hidden`, the elements that paint passes over, each atomic
    /// inline that the clamp of a block or its `text-overflow` left on no line
    /// (css-overflow-4 §4.1, §5), and each float after the place the clamp cut.
    pub fn hideCutAtomics(scratch: *const Scratch, tape: *const Tape, gpa: Allocator, hidden: *std.ArrayList(u32)) Allocator.Error!void {
        const ends = tape.nodes.items(.end);
        for (scratch.declared.items, 0..) |declared, p| {
            const kept = &scratch.kept.items[p];
            const lines = &kept.lines;
            const floats = kept.floats.items;
            if (floats.len != 0 and kept.is_shaped and lines.natural_count > lines.lines.items.len) {
                for (floats[@min(lines.shown_floats, floats.len)..]) |offset| try hide(hidden, gpa, ends, declared.node + offset);
            }
            if (kept.atomics.items.len == 0) continue;
            const is_cut = lines.natural_count > lines.lines.items.len or kept.marks.overflow != null;
            if (!kept.is_shaped or (!is_cut and lines.rubies.items.len == 0)) continue;
            const units = kept.shaped.units.items;
            for (kept.atomics.items) |offset| {
                const u = unitOf(units, offset) orelse {
                    if (!ruby.isShown(kept, offset)) try hide(hidden, gpa, ends, declared.node + offset);
                    continue;
                };
                if (!is_cut or u >= lines.unit_rects.items.len) continue;
                if (lines.unit_rects.items[u].w < 0 or lines.isHidden(units[u].first)) try hide(hidden, gpa, ends, declared.node + offset);
            }
        }
    }

    /// Whether the clamp of a block left paragraph `p` no line at all.
    pub fn isCutWhole(scratch: *const Scratch, p: u32) bool {
        const lines = &scratch.kept.items[p].lines;
        return lines.lines.items.len == 0 and lines.max_lines == 0;
    }

    /// The corner at the start of a box out of flow among a paragraph's
    /// lines, in device pixels from the corner of the paragraph's content
    /// box, and the height of the line it is on. `x` is null at the start of
    /// the content box, for one that is on no line.
    pub const Static = struct {
        x: ?f32 = null,
        y: f32,
        height: f32 = 0,
    };

    /// The static position of the box out of flow that `standing` stands for
    /// (CSS 2.2 §10.3.7 and §10.6.4): the pen's place on its line, or the start
    /// of a line of its own for a block. Null where the lines do not have it, as
    /// for one a clamp cut.
    pub fn staticOf(scratch: *const Scratch, standing: Standing, is_block: bool, is_reversed: bool) ?Static {
        const kept = &scratch.kept.items[standing.paragraph];
        const lines = &kept.lines;
        if (standing.box >= lines.box_rects.items.len) return null;
        const rect = lines.box_rects.items[standing.box];
        const box = kept.shaped.boxes.items[standing.box];
        const words = kept.shaped.text.items;
        const at = kept.shaped.textAfter(box.element);
        // No glyph stands for a forced break, so the breaks before the box
        // say how many lines it is past the one of the glyph before it.
        const breaks: u32 = @intCast(at - std.mem.trimEnd(u8, words[0..at], "\n").len);
        if (std.mem.startsWith(u8, words[at..], "\n") or ((rect.w < 0 or breaks > 0) and box.first == kept.shaped.glyphs.items.len)) {
            const above = std.sort.partitionPoint(Line, lines.lines.items, box.first, startsBefore);
            const index = (above -| 1) + breaks;
            if (index >= lines.lines.items.len) return if (lines.natural_count > lines.lines.items.len) null else .{ .y = lines.size.h };
            const line = lines.lines.items[index];
            const is_first = breaks > 0 or above == 0;
            if (is_block) return .{ .y = if (is_first) line.top else line.top + line.height };
            return .{ .x = line.offset + if (is_first == is_reversed) line.width else 0, .y = line.top, .height = line.height };
        }
        if (rect.w < 0) return null;
        if (!is_block) if (kept.lineEndedBy(standing.box)) |index| {
            if (kept.goesOn(standing.box)) {
                const line = lines.lines.items[index + 1];
                return .{ .x = line.offset + if (is_reversed) line.width else 0, .y = line.top, .height = line.height };
            }
            const line = lines.lines.items[index];
            return .{ .x = kept.penAtEnd(index, is_reversed), .y = line.top, .height = line.height };
        };
        const middle = rect.y + rect.h / 2;
        // A line with nothing on it, or with spaces alone that collapse, has no
        // height that holds the middle (CSS 2.2 §9.4.2).
        const is_bare = lines.is_phantom or kept.shaped.glyphs.items.len == 0;
        for (lines.lines.items, 0..) |line, index| {
            if (middle >= line.top + line.height and !is_bare) continue;
            const is_first = box.first == line.first;
            if (is_block) return .{ .y = if (is_first and !hasEdgeBefore(kept.shaped.boxes.items, standing.box)) line.top else line.top + line.height };
            // A run that reads the other way starts at its far side, and ends
            // at the end of its line.
            const levels = kept.shaped.levels.items;
            const is_last = box.first == levels.len;
            const is_far = is_reversed and is_first and !is_last and levels.len > 0 and levels[box.first] % 2 == 0;
            const is_past = is_last and !is_first and levels[box.first - 1] % 2 != @intFromBool(is_reversed);
            return .{ .x = if (is_far) line.offset + line.width else if (is_past) kept.penAtEnd(index, is_reversed) else rect.x, .y = line.top, .height = line.height };
        }
        return null;
    }

    /// Whether an inline box that starts before box `b`, with no glyph
    /// between, has an edge there with a margin, a border or a padding, which
    /// makes a line that a block goes below.
    fn hasEdgeBefore(boxes: []const Box, b: u32) bool {
        for (boxes[1..b], 1..) |box, at| {
            if (box.first != boxes[b].first) continue;
            const left = box.margin_left != 0 or box.padding.left != 0;
            const right = box.margin_right != 0 or box.padding.right != 0;
            const has_start, const has_end = if (box.direction == .left_to_right) .{ left, right } else .{ right, left };
            if (has_start or (has_end and !isAround(boxes, @intCast(at), b))) return true;
        }
        return false;
    }

    /// The paragraph whose anchor is text `anchor` of the tape, as an index
    /// into `declared`, or null.
    pub fn paragraphOfAnchor(scratch: *const Scratch, anchor: u32) ?u32 {
        const declared = scratch.declared.items;
        if (std.sort.binarySearch(Tape.Paragraph, declared, anchor, orderAnchor)) |found| return @intCast(found);
        if (!scratch.has_early_anchors) return null;
        for (declared, 0..) |paragraph, p| if (paragraph.anchor == anchor) return @intCast(p);
        return null;
    }

    /// What a sheet gives the first line and the first letter of the
    /// paragraph at element `node`, or null for neither.
    pub fn firstsOf(scratch: *const Scratch, node: u32) ?Firsts {
        if (scratch.firsts.items.len == 0) return null;
        const found = std.sort.binarySearch(Firsts, scratch.firsts.items, node, orderFirsts) orelse return null;
        return scratch.firsts.items[found];
    }

    /// The vertical alignment element `node` declared.
    pub fn alignmentOf(scratch: *const Scratch, node: u32) VerticalAlign {
        const found = std.sort.binarySearch(Tape.InlineAlign, scratch.alignments.items, node, orderAlignment) orelse return .baseline;
        return scratch.alignments.items[found].vertical_align;
    }

    /// The embedding or isolate element `node` declared.
    pub fn embeddingOf(scratch: *const Scratch, node: u32) UnicodeBidi {
        const found = std.sort.binarySearch(Tape.InlineAlign, scratch.alignments.items, node, orderAlignment) orelse return .normal;
        return scratch.alignments.items[found].unicode_bidi;
    }

    /// The `line-clamp` of the block at `node`, or none.
    pub fn clampOf(scratch: *const Scratch, node: u32) text_wrap.Clamp {
        const found = std.sort.binarySearch(Tape.InlineAlign, scratch.alignments.items, node, orderAlignment) orelse return .unset;
        return scratch.alignments.items[found].clamp;
    }

    /// Notes which rare properties `record`, one of `alignments`, sets.
    pub fn noteAlignment(scratch: *Scratch, record: Tape.InlineAlign) void {
        if (record.white_space_trim != text.white_space_trim.Trim.none) scratch.is_trimming = true;
        if (record.wrap_inside == .avoid) scratch.has_avoids = true;
        if (record.decoration_break == .clone) scratch.has_clones = true;
        if (record.vertical_align.isOfFont() or record.vertical_align.source != .auto) scratch.has_baselines = true;
    }

    /// Notes that a paragraph has a ruby, whose white space trims.
    pub fn noteRuby(scratch: *Scratch) void {
        scratch.has_rubies = true;
        scratch.is_trimming = true;
    }

    /// Keeps in the lines of paragraph `p` the glyphs of each of its inline
    /// boxes that avoids a break inside. Out of line, as few boxes do.
    pub noinline fn gatherAvoids(scratch: *Scratch, p: u32) Allocator.Error!void {
        const kept = &scratch.kept.items[p];
        const node = scratch.declared.items[p].node;
        for (kept.shaped.boxes.items[1..]) |box| {
            const found = std.sort.binarySearch(Tape.InlineAlign, scratch.alignments.items, node + box.element, orderAlignment) orelse continue;
            if (scratch.alignments.items[found].wrap_inside == .avoid) try kept.lines.avoids.append(scratch.gpa, .{ .first = box.first, .end = box.end });
        }
    }

    /// Keeps in the lines of paragraph `p` its inline boxes whose edges every
    /// line repeats, in the order of its boxes, and drops the marks that would
    /// hang inside one. Out of line, as few do.
    pub noinline fn gatherClones(scratch: *Scratch, p: u32) Allocator.Error!void {
        const kept = &scratch.kept.items[p];
        const node = scratch.declared.items[p].node;
        for (kept.shaped.boxes.items[1..], 1..) |box, b| {
            if (!scratch.isCloned(node + box.element)) continue;
            try kept.lines.clones.append(scratch.gpa, .{
                .box = @intCast(b),
                .first = box.first,
                .end = box.end,
                .start_edge = startEdgeOf(box),
                .end_edge = if (box.direction == .right_to_left) box.margin_left + box.padding.left else box.margin_right + box.padding.right,
            });
        }
        // A mark hangs past no edge (css-text-3 §8.2).
        const hangs = &kept.lines.hangs;
        var count: usize = 0;
        for (hangs.items) |hang| {
            if (Clone.after(kept.lines.clones.items, hang.end) != 0) continue;
            hangs.items[count] = hang;
            count += 1;
        }
        hangs.shrinkRetainingCapacity(count);
    }

    /// Whether every line that element `node` reaches repeats its edges, as
    /// `box-decoration-break: clone` asks.
    pub fn isCloned(scratch: *const Scratch, node: u32) bool {
        const found = std.sort.binarySearch(Tape.InlineAlign, scratch.alignments.items, node, orderAlignment) orelse return false;
        return scratch.alignments.items[found].decoration_break == .clone;
    }

    /// The `white-space-trim` of element `node`.
    pub fn trimOf(scratch: *const Scratch, node: u32) text.white_space_trim.Trim {
        const found = std.sort.binarySearch(Tape.InlineAlign, scratch.alignments.items, node, orderAlignment) orelse return .none;
        return scratch.alignments.items[found].white_space_trim;
    }

    /// What element `node` declared of its place on its line, its vertical
    /// alignment, its embedding, its trim, its `wrap-inside` and its
    /// `box-decoration-break`, as one number for a paragraph's inputs, 0 when it
    /// declared none. The vertical alignment is the lower half.
    pub fn placeOf(scratch: *const Scratch, node: u32) u64 {
        const found = std.sort.binarySearch(Tape.InlineAlign, scratch.alignments.items, node, orderAlignment) orelse return 0;
        const record = scratch.alignments.items[found];
        const rest = @backingInt(record.unicode_bidi) | (@as(u32, @backingInt(record.decoration_break)) << 7) | (@as(u32, @as(u8, @bitCast(record.white_space_trim))) << 8) | (@as(u32, @backingInt(record.wrap_inside)) << 15);
        return @backingInt(record.vertical_align) | (@as(u64, rest) << 32);
    }

    /// The paragraph whose lines hold element `n` of `tape`, which is inside
    /// paragraph `p`, as an index into `declared`: `p`, or the paragraph inside
    /// the float or atomic inline of `p` that holds it, and so on down (CSS 2.2
    /// §9.2.4). Null for such a box, and for an element inside one that no
    /// paragraph there holds.
    pub fn holderOf(scratch: *const Scratch, tape: *const Tape, p: u32, n: usize) ?u32 {
        const ends = tape.nodes.items(.end);
        const declared = scratch.declared.items;
        var holder = p;
        while (true) {
            const part = scratch.partAround(tape, holder, n) orelse return holder;
            if (part == n) return null;
            // The outermost paragraph of the part around `n` is the first
            // one declared from the part's element on that holds it.
            var q = holder + 1;
            while (q < declared.len and declared[q].node < n) : (q += 1) {
                if (declared[q].node >= part and ends[declared[q].node] > n) break;
            } else return null;
            holder = q;
        }
    }

    /// The float, the atomic inline or the box out of flow among the runs
    /// of paragraph `p` that element `n` of `tape` is, or is inside, or
    /// null.
    fn partAround(scratch: *const Scratch, tape: *const Tape, p: u32, n: usize) ?u32 {
        const kept = &scratch.kept.items[p];
        const paragraph = scratch.declared.items[p].node;
        const ends = tape.nodes.items(.end);
        for (kept.floats.items) |offset| {
            const element = paragraph + offset;
            if (n >= element and n < ends[element]) return element;
        }
        for (kept.atomics.items) |offset| {
            const element = paragraph + offset;
            if (n >= element and n < ends[element]) return element;
        }
        for (kept.outs.items) |offset| {
            const element = paragraph + offset;
            if (n >= element and n < ends[element]) return element;
        }
        return null;
    }

    /// The last of `declared`, all before element `n`, that `n` is inside, or null.
    /// What holds one that ended before `n` and `n` itself comes next, since a
    /// paragraph around `n` is around both, which passes over every sibling.
    noinline fn paragraphPast(tape: *const Tape, declared: []const Tape.Paragraph, n: u32) ?usize {
        const ends = tape.nodes.items(.end);
        const parents = tape.nodes.items(.parent);
        var p = declared.len;
        while (p != 0) {
            p -= 1;
            var around = declared[p].node;
            if (n < ends[around]) return p;
            while (n >= ends[around]) around = parents[around];
            p = std.sort.upperBound(Tape.Paragraph, declared[0..p], around, orderNode);
        }
        return null;
    }

    /// The fragments of element `n` of `tape`, an inline box of a paragraph
    /// the tape declares, as the paragraph's last layout cut them, or null
    /// for any other element.
    pub fn fragmentsOf(scratch: *const Scratch, tape: *const Tape, n: u32) ?Fragments {
        const declared = scratch.declared.items;
        const ends = tape.nodes.items(.end);
        var p = std.sort.lowerBound(Tape.Paragraph, declared, n, orderNode);
        // The paragraph is most often one of the few declared last before `n`.
        inline for (0..4) |_| {
            if (p == 0) return null;
            p -= 1;
            if (n < ends[declared[p].node]) break;
        } else p = paragraphPast(tape, declared[0..p], n) orelse return null;
        const paragraph = declared[p].node;
        if (n == paragraph + 1) return null;
        const kept = &scratch.kept.items[p];
        if (!kept.is_shaped) return null;
        const element = n - paragraph;
        for (kept.shaped.boxes.items[1..], 1..) |box, b| {
            if (box.element != element) continue;
            // The empty box where a box out of flow would have stood.
            if (isOutOfFlow(tape, n)) return null;
            const records: []const u32 = if (kept.line_paint == .done) kept.fragment_records.items else &.{};
            return .{
                .all = kept.lines.fragments.items,
                .box = @intCast(b),
                .direction = box.direction,
                .paragraph = paragraph,
                .inset = kept.inset,
                .at = kept.corner.offset(),
                .records = records,
                .is_open = kept.isOpen(box),
                .lines = &kept.lines,
            };
        }
        return null;
    }
};

/// The side element `n` of `tape`, inside a paragraph, floats to: what its
/// box declares, or `none` for an element that makes no box. A float is a
/// block container of its own (CSS 2.2 §9.5), which layout sizes on its
/// own with the paragraphs it holds.
pub fn floatOf(tape: *const Tape, n: u32) style.Float {
    if (tape.nodes.items(.kind)[n] != .box) return .none;
    const rare_layouts = tape.rare_layouts.items;
    const found = std.sort.binarySearch(Tape.RareLayout, rare_layouts, n, orderRareLayout) orelse return .none;
    return if (rare_layouts[found].display == .contents or rare_layouts[found].display == .none) .none else rare_layouts[found].float;
}

/// Adds element `n`, whose subtree ends before `ends[n]`, to `hidden`, a
/// list in order of elements that paint passes over with what is inside
/// them, none inside another: an element inside one of them is hidden
/// already, and those inside `n` leave the list.
pub fn hide(hidden: *std.ArrayList(u32), gpa: Allocator, ends: []const u32, n: u32) Allocator.Error!void {
    const at = std.sort.upperBound(u32, hidden.items, n, orderU32);
    if (at != 0 and n < ends[hidden.items[at - 1]]) return;
    var end = at;
    while (end < hidden.items.len and hidden.items[end] < ends[n]) end += 1;
    try hidden.replaceRange(gpa, at, end - at, &.{n});
}

fn orderU32(a: u32, b: u32) std.math.Order {
    return std.math.order(a, b);
}

/// Whether box `n` of `tape` makes a box, which one whose `display` is
/// `none` does not (css-display-3 §2.5).
pub fn isDisplayed(tape: *const Tape, n: u32) bool {
    const rare_layouts = tape.rare_layouts.items;
    const found = std.sort.binarySearch(Tape.RareLayout, rare_layouts, n, orderRareLayout) orelse return true;
    return rare_layouts[found].display != .none;
}

/// Whether element `n` of `tape` is a box out of flow, which its parent
/// lays out as though it were not there (CSS 2.2 section 9.6).
pub fn isOutOfFlow(tape: *const Tape, n: u32) bool {
    const positions = tape.declaredPositions();
    if (positions.len == 0) return false;
    const found = std.sort.binarySearch(Tape.Position, positions, n, orderPosition) orelse return false;
    return positions[found].position.isOutOfFlow() and !isContents(tape, n);
}

/// Whether element `n` of `tape` makes no box, and the elements inside it do
/// (css-display-3 §2.5).
pub fn isContents(tape: *const Tape, n: u32) bool {
    const rare_layouts = tape.rare_layouts.items;
    const found = std.sort.binarySearch(Tape.RareLayout, rare_layouts, n, orderRareLayout) orelse return false;
    return rare_layouts[found].display == .contents;
}

fn orderPosition(n: u32, record: Tape.Position) std.math.Order {
    return std.math.order(n, record.node);
}

/// Whether the lines of a paragraph that holds element `n` of `tape` hold it
/// whole, as a part that layout sized: an atomic inline or a block-level box.
pub fn isWhole(tape: *const Tape, n: u32) bool {
    if (tape.nodes.items(.kind)[n] != .box) return false;
    return switch (levelOf(tape, n)) {
        .atomic, .block => true,
        else => false,
    };
}

/// Whether element `n` of `tape` is an atomic inline where a paragraph's
/// lines hold it: a box whose `display` is `inline_block`, `inline_flex` or
/// `inline_table`, which floats nowhere (css-display-3 §2.1) and is in flow,
/// since a box out of flow is a block (CSS 2.2 §9.7). An `inline_block` is a
/// block container of its own (CSS 2.2 §9.2.4), which layout sizes on its own
/// with the paragraphs it holds, as it sizes a float.
pub fn isAtomic(tape: *const Tape, n: u32) bool {
    return tape.nodes.items(.kind)[n] == .box and levelOf(tape, n) == .atomic;
}

/// `isWhole` for the part of a tape that layout gathered, whose record of a
/// box out of flow says that it makes no box. The positions a part reaches
/// are the whole tape's, where `n` is another element.
pub fn isWholeInPart(part: *const Tape, n: u32) bool {
    if (part.nodes.items(.kind)[n] != .box) return false;
    const rare_layouts = part.rare_layouts.items;
    const found = std.sort.binarySearch(Tape.RareLayout, rare_layouts, n, orderRareLayout) orelse return false;
    const display = rare_layouts[found].display;
    return (display.isAtomicInline() or block_item.isBlockLevel(display)) and rare_layouts[found].float == .none;
}

/// What box `n` of `tape`, which a paragraph holds, is on its lines.
pub fn levelOf(tape: *const Tape, n: u32) enum {
    /// An inline box.
    box,
    /// An inline box of a ruby.
    ruby,
    atomic,
    /// A block-level box, on a line of its own (CSS 2.2 §9.2.1.1).
    block,
    /// Nothing, and what is inside it belongs to the box around it:
    /// `display: contents`.
    none,
    /// Nothing, as what is inside it: `display: none`.
    hidden,
} {
    const rare_layouts = tape.rare_layouts.items;
    const found = std.sort.binarySearch(Tape.RareLayout, rare_layouts, n, orderRareLayout) orelse return .box;
    const record = rare_layouts[found];
    if (record.display == .contents) return .none;
    if (record.display == .none) return .hidden;
    if (record.display.isAtomicInline()) return if (record.float == .none and !isOutOfFlow(tape, n)) .atomic else .box;
    if (block_item.isBlockLevel(record.display)) {
        if (record.float != .none or isOutOfFlow(tape, n)) return .box;
        return if (ruby.isInlinized(tape, n)) .atomic else .block;
    }
    return if (record.display != .@"inline" and record.display.isInlineBox()) .ruby else .box;
}

/// Whether atomic inline `n` of `tape` is a block container.
pub fn isInlineBlock(tape: *const Tape, n: u32) bool {
    const rare_layouts = tape.rare_layouts.items;
    const found = std.sort.binarySearch(Tape.RareLayout, rare_layouts, n, orderRareLayout) orelse return false;
    return isBlockContainer(tape, &rare_layouts[found]);
}

/// Whether the atomic inline or block-level box with `record` is an inline
/// block, as a block in a ruby is.
fn isBlockContainer(tape: *const Tape, record: *const Tape.RareLayout) bool {
    return switch (record.display) {
        .inline_block => true,
        .block, .flow_root => ruby.isInlinized(tape, record.node),
        else => false,
    };
}

/// Where the baseline of an atomic inline stands, and what gives it.
pub const Stand = struct {
    /// How far below the top of its margin box, in device pixels.
    y: f32,
    /// The text, the paragraph or the container of columns whose line gives it, or
    /// what `is_box` says stands in for a line: an item, a cell or a scroller.
    node: u32,
    is_box: bool = false,
};

/// How far below the top of the margin box of atomic inline `n` of `tape`
/// its baseline lies, in device pixels: that of its last line box in flow
/// for an `inline_block` (CSS 2.2 §10.8.1), of its first for an
/// `inline_flex` and an `inline_table` (css-flexbox-1 §8.5, CSS 2.2
/// §17.5.1), and of the one that `baseline-source` names. Null for one that
/// stands on its bottom margin edge, as it has none or scrolls. `system` is the
/// text system, which gives a font's metrics.
pub fn atomicBaseline(system: anytype, gpa: Allocator, tape: *const Tape, scratch: *const Scratch, kept: *const Kept, paragraph: u32, n: u32, scale: f32) @TypeOf(system.*).Error!?Stand {
    const nodes = tape.nodes.slice();
    const layouts = nodes.items(.layout);
    if (scratch.has_baselines) if (try sourcedBaseline(system, gpa, tape, scratch, kept, paragraph, n, scale)) |baseline| return baseline;
    if (layouts[n].scroll != .none) return null;
    const rare_layouts = tape.rare_layouts.items;
    const found = std.sort.binarySearch(Tape.RareLayout, rare_layouts, n, orderRareLayout) orelse return null;
    const takes_last = isBlockContainer(tape, &rare_layouts[found]);
    // An inline block whose `overflow` is not `visible` stands on its
    // bottom margin edge, one that clips and does not scroll too (CSS 2.2
    // section 10.8.1). A flex or a grid container takes its baseline from
    // what it holds all the same (css-align-3 section 9.1).
    // Paint containment clips and leaves the baseline (css-contain-2
    // §containment-paint).
    const is_contained = rare_layouts[found].contain.paint and rare_layouts[found].context != .scroll_container;
    if (takes_last and !is_contained and tape.clipOf(n) != null) return null;
    if (rare_layouts[found].display == .inline_table and !hasNoBaseline(tape, paragraph, n)) if (try tableBaseline(system, gpa, tape, scratch, kept, paragraph, n, .first, scale)) |baseline| return baseline;
    return baselineWithin(system, gpa, tape, scratch, kept, paragraph, n, if (takes_last) .auto else .first, takes_last and hasTables(tape), scale);
}

/// `atomicBaseline` for an atomic inline that declares a `baseline-source`, or
/// null for any other. One that scrolls keeps the baseline of its line inside its
/// border edges (css-align-3 §9.1). Out of line, as few declare one.
noinline fn sourcedBaseline(system: anytype, gpa: Allocator, tape: *const Tape, scratch: *const Scratch, kept: *const Kept, paragraph: u32, n: u32, scale: f32) @TypeOf(system.*).Error!?Stand {
    const source = scratch.alignmentOf(n).source;
    if (source == .auto) return null;
    const is_table = css_position.rareLayoutOf(tape, n).display == .inline_table and !hasNoBaseline(tape, paragraph, n);
    var stand = (if (is_table) try tableBaseline(system, gpa, tape, scratch, kept, paragraph, n, source, scale) else null) orelse
        (try baselineWithin(system, gpa, tape, scratch, kept, paragraph, n, source, isInlineBlock(tape, n) and hasTables(tape), scale)) orelse return null;
    if (css_baseline.isScroller(tape, n)) stand.y = heldInside(kept.exactOf(n - paragraph, scale), scale, stand.y);
    return stand;
}

/// Whether atomic inline `n` of `tape` takes its baseline from its last line, as
/// its `baseline-source` says or as an inline block does (css-inline-3 §4.2.1).
pub fn takesLastLine(tape: *const Tape, scratch: *const Scratch, n: u32) bool {
    return switch (scratch.alignmentOf(n).source) {
        .auto => isInlineBlock(tape, n),
        .first => false,
        .last => true,
    };
}

/// The baseline of table `n`, as `atomicBaseline` measures it: that of its first
/// row, or of its last where `source` is not `first` (CSS 2.2 §17.5.1,
/// css-align-3 §9.1), or null where it has no cell.
noinline fn tableBaseline(system: anytype, gpa: Allocator, tape: *const Tape, scratch: *const Scratch, kept: *const Kept, paragraph: u32, n: u32, source: VerticalAlign.Source, scale: f32) @TypeOf(system.*).Error!?Stand {
    var cells: css_baseline.EdgeRow = .init(tape, kept.float_rects.items, kept.float_extents.items, paragraph + 1, n, source == .first);
    while (cells.nextAligned()) |cell| {
        if (try baselineWithin(system, gpa, tape, scratch, kept, paragraph, cell, .first, false, scale)) |line| return line;
        if (cells.contentBottom(cell)) |bottom| return .{ .y = bottom * scale, .node = cell, .is_box = true };
    }
    return .{ .y = (cells.contentEdge() orelse return null) * scale, .node = cells.shortest.?, .is_box = true };
}

fn hasTables(tape: *const Tape) bool {
    return if (tape.layout_scratch) |scratch| scratch.has_tables else false;
}

/// The first baseline inside element `n` of an atomic inline, or the last where
/// `source` is not `first`, as `atomicBaseline` measures it. For `auto`, what
/// scrolls inside it stands on its bottom margin edge. An inline block
/// `skips_tables`, which give it no baseline (css-align-3 §9.1).
fn baselineWithin(system: anytype, gpa: Allocator, tape: *const Tape, scratch: *const Scratch, kept: *const Kept, paragraph: u32, n: u32, source: VerticalAlign.Source, skips_tables: bool, scale: f32) @TypeOf(system.*).Error!?Stand {
    const takes_last = source != .first;
    if (hasNoBaseline(tape, paragraph, n)) return null;
    const nodes = tape.nodes.slice();
    const kinds = nodes.items(.kind);
    const ends = nodes.items(.end);
    const layouts = nodes.items(.layout);
    const has_tables = hasTables(tape);
    var stand: ?Stand = null;
    var c = n;
    while (c < ends[n]) {
        if (c - paragraph - 1 >= kept.float_rects.items.len) break;
        const rect = kept.exactOf(c - paragraph, scale);
        switch (kinds[c]) {
            .box => {
                // A float inside is out of flow, and so is a positioned
                // box that its parent lays out as though it were not
                // there, and so are their lines. A box with layout
                // containment has no baseline (css-contain-2 section 3.2).
                // A marker out of flow still gives its item a line
                // (css-lists-3 §3.4).
                if (c != n and (floatOf(tape, c) != .none or ((isOutOfFlow(tape, c) or hasNoBaseline(tape, paragraph, c)) and Tape.generatedOf(nodes, c) != .marker))) {
                    c = ends[c];
                    continue;
                }
                if (has_tables and c != n) {
                    // A table has its baseline from a row, never from a caption.
                    const display = css_position.rareLayoutOf(tape, c).display;
                    if (display == .table_caption or (skips_tables and display.isTableKind())) {
                        c = ends[c];
                        continue;
                    }
                }
                // A block container in flow that scrolls or clips has its
                // last baseline on its bottom margin edge, whatever lines
                // it holds (css-align-3 section 9.1).
                if (source == .auto and c != n and (layouts[c].scroll != .none or tape.clipOf(c) != null)) {
                    if (marginBelowBlock(tape, kept, paragraph, c)) |below| {
                        stand = .{ .y = (rect.y + rect.h + below) * scale, .node = c, .is_box = true };
                        c = ends[c];
                        continue;
                    }
                }
                if (source != .auto and c != n and css_baseline.isScroller(tape, c)) {
                    if (try baselineWithin(system, gpa, tape, scratch, kept, paragraph, c, source, skips_tables, scale)) |held| {
                        stand = held;
                        stand.?.y = heldInside(rect, scale, held.y);
                        if (!takes_last) break;
                    }
                    c = ends[c];
                    continue;
                }
                if (columnBaseline(tape, c, !takes_last)) |held| {
                    stand = .{ .y = (rect.y + layouts[c].padding.top + held) * scale, .node = c };
                    if (!takes_last) break;
                    c = ends[c];
                    continue;
                }
                if (has_tables and css_position.rareLayoutOf(tape, c).display == .table) {
                    if (try tableBaseline(system, gpa, tape, scratch, kept, paragraph, c, source, scale)) |held| {
                        stand = held;
                        if (!takes_last) break;
                        c = ends[c];
                        continue;
                    }
                }
                const q = scratch.paragraphOfNode(c) orelse {
                    if (!css_baseline.hasItems(tape, c)) {
                        c += 1;
                        continue;
                    }
                    // A flex or a grid container has the baseline of one
                    // item (css-align-3 section 9.1). Browsers take its first
                    // one for an inline block, whose own is its last.
                    if (css_baseline.edgeItem(tape, kept.float_rects.items, paragraph + 1, c, source != .last)) |item| {
                        const own = kept.exactOf(item.node - paragraph, scale);
                        var held = try baselineWithin(system, gpa, tape, scratch, kept, paragraph, item.node, if (item.takes_first) .first else if (source == .last) .last else .auto, false, scale) orelse
                            Stand{ .y = standInBaseline(tape, scratch, paragraph, own) * scale, .node = item.node, .is_box = true };
                        if (css_baseline.isScroller(tape, c)) held.y = heldInside(rect, scale, held.y);
                        stand = held;
                        if (!takes_last) break;
                    }
                    c = ends[c];
                    continue;
                };
                const inside = &scratch.kept.items[q];
                const lines = inside.lines.lineBoxes();
                if (lines.len != 0) {
                    const line = if (takes_last) lines[lines.len - 1] else lines[0];
                    // The anchor stands on the device pixel of the content box,
                    // which layout found for a box that stood `shift` from one.
                    const anchor = c - paragraph;
                    const top = if (anchor < kept.float_rects.items.len) kept.float_rects.items[anchor].y * scale + inside.corner.offset().y - inside.shift.offset().y else (rect.y + layouts[c].padding.top) * scale;
                    stand = .{ .y = top + line.top + line.baseline, .node = c };
                    if (!takes_last) break;
                }
                c = ends[c];
            },
            .text => {
                const run = tape.texts.items[nodes.items(.payload)[c]];
                const up = nodes.items(.parent)[c];
                const generated = Tape.generatedOf(nodes, up);
                // The empty text of a generated box makes no line, but beside
                // the pictures of a marker.
                if (run.max_lines == 0 and generated != null and (generated != .marker or ends[up] == c + 1)) {
                    c += 1;
                    continue;
                }
                // Layout has yet to place a marker out of flow, whose line is
                // the first of its item.
                const hangs = generated == .marker and up != n;
                const item = nodes.items(.parent)[up];
                const top = if (hangs) kept.exactOf(item - paragraph, scale).y + layouts[item].padding.top else rect.y;
                const px = run.size * scale;
                const metrics = system.fontMetrics(try text_element.faceOf(system, gpa, tape, run), px);
                const ascent = @round(metrics.ascent);
                const descent = @round(metrics.descent);
                const is_normal = style.line_height.of(run.line_height, run.size) <= 0;
                const line_height = text_element.lineHeightOf(run, scale * system.text_scale, ascent + descent + @round(metrics.line_gap));
                const writing = text_element.writingOf(tape, run);
                const is_central = text_vertical.isCentral(writing);
                const over = if (is_central) text_vertical.centered(metrics).ascent else ascent;
                const leading = line_height - ascent - descent;
                const above = (if (is_normal) text_vertical.halfGap(leading, is_central) else leading / 2) + if (writing.mode.hasFlippedLines()) ascent + descent - over else over;
                // Its rectangle ends on a device pixel, and its last line where
                // the ones before it leave it.
                const height = if (is_normal) rect.h * scale else @round(rect.h * scale / @max(line_height, 1.0 / 64.0)) * line_height;
                stand = .{ .y = top * scale + (if (takes_last and !hangs) height - line_height else 0) + above, .node = c };
                if (!takes_last) break;
                c += 1;
            },
            .icon, .slot => c += 1,
        }
    }
    return stand;
}

/// Where the columns of element `n` put its first baseline, or its last, from the
/// top of its content box, or null for one without columns. Layout runs again once
/// it has cut them.
fn columnBaseline(tape: *const Tape, n: u32, is_first: bool) ?f32 {
    const columns = tape.layout_scratch.?.columns orelse return null;
    if (!columns.is_running) return null;
    const rare_layouts = tape.rare_layouts.items;
    const found = std.sort.binarySearch(Tape.RareLayout, rare_layouts, n, orderRareLayout) orelse return null;
    return columns.baselineOf(&rare_layouts[found], is_first);
}

/// The baseline of an item at `rect` that has none, for the line of the
/// paragraph at node `paragraph`: the edge under the line, which is the top
/// one where lines are flipped, or its middle where the baseline of the line
/// is the central one (css-align-3 §9.1).
fn standInBaseline(tape: *const Tape, scratch: *const Scratch, paragraph: u32, rect: geometry.Rect) f32 {
    const q = scratch.paragraphOfNode(paragraph) orelse return rect.y + rect.h;
    const run = tape.texts.items[scratch.declared.items[q].anchor];
    const writing = text_element.writingOf(tape, run);
    if (text_vertical.isCentral(writing)) return rect.y + rect.h / 2;
    return if (writing.mode.hasFlippedLines()) rect.y else rect.y + rect.h;
}

/// `baseline`, in device pixels, no farther up or down than the border edges
/// of a scroll container at `rect`, as css-align-3 §9.1 keeps it.
fn heldInside(rect: geometry.Rect, scale: f32, baseline: f32) f32 {
    return std.math.clamp(baseline, rect.y * scale, (rect.y + rect.h) * scale);
}

/// Whether element `n`, in the paragraph at element `paragraph`, has no baseline
/// for its line: one with layout containment, one that makes no box, or one
/// in another writing mode than the paragraph. css-align-3 §9.1 says so of one
/// whose lines run across, and browsers take every other mode for one too.
fn hasNoBaseline(tape: *const Tape, paragraph: u32, n: u32) bool {
    if (flows.hasRegions(tape.layout_scratch.?) and tape.modeOf(n) != tape.modeOf(paragraph)) return true;
    const rare_layouts = tape.rare_layouts.items;
    const found = std.sort.binarySearch(Tape.RareLayout, rare_layouts, n, orderRareLayout) orelse return false;
    return rare_layouts[found].contain.layout or rare_layouts[found].display == .none;
}

/// The bottom margin of element `c` inside an atomic inline of the
/// paragraph at element `paragraph`, when it is a block container, and
/// null when it is none. A percent is of the width of its parent's content
/// box, which `kept` holds as layout gave it.
fn marginBelowBlock(tape: *const Tape, kept: *const Kept, paragraph: u32, c: u32) ?f32 {
    const rare_layouts = tape.rare_layouts.items;
    const found = std.sort.binarySearch(Tape.RareLayout, rare_layouts, c, orderRareLayout) orelse return null;
    const record = &rare_layouts[found];
    if (!record.display.isBlockContainer()) return null;
    return switch (record.margin.bottom) {
        .fixed => |value| value,
        .percent => |fraction| percent: {
            const nodes = tape.nodes.slice();
            const parent = nodes.items(.parent)[c];
            const lengths = tape.lengthsOf(record);
            if (parent <= paragraph or parent - paragraph - 1 >= kept.float_rects.items.len) break :percent if (lengths) |found_lengths| found_lengths.margin.bottom else 0;
            const padding = nodes.items(.layout)[parent].padding;
            const width = @max(kept.float_rects.items[parent - paragraph - 1].w - padding.left - padding.right, 0);
            break :percent fraction * width + if (lengths) |found_lengths| found_lengths.marginIn(width).bottom else 0;
        },
        .auto, .min_content, .max_content, .fit_content => 0,
    };
}

fn orderRareLayout(node: u32, flexbox: Tape.RareLayout) std.math.Order {
    return std.math.order(node, flexbox.node);
}

/// The first of `units` that is of the element at offset `element`, or null.
pub fn unitOf(units: []const Unit, element: u32) ?usize {
    const at = std.sort.lowerBound(Unit, units, element, orderUnit);
    return if (at < units.len and units[at].element == element) at else null;
}

fn orderUnit(element: u32, unit: Unit) std.math.Order {
    return std.math.order(element, unit.element);
}

/// Whether `line` starts before glyph `first`.
pub fn startsBefore(first: u32, line: Line) bool {
    return line.first < first;
}

/// The fragments of one inline box, among those of its paragraph.
pub const Fragments = struct {
    /// Every fragment of the paragraph, by line and then by box.
    all: []const Fragment,
    /// The box, as an index into the paragraph's boxes.
    box: u32,
    /// Which way the box reads.
    direction: bidi.Direction,
    /// The paragraph's element.
    paragraph: u32,
    /// `Kept.inset` of the paragraph.
    inset: geometry.Point = .{},
    /// How far the corner of the paragraph's content box stood from its
    /// device pixel, in device pixels, which `rectOf` rounds each edge
    /// from.
    at: geometry.Point = .{},
    /// For each fragment of `all`, where its quad is among the records of
    /// the paragraph's segment, when the last paint drew the paragraph line
    /// by line and the box's quads are apart. Empty when paint drew them
    /// one after another from the record of the box's look.
    records: []const u32 = &.{},
    /// Whether the box goes on past the last line, where a clamp cut it or a
    /// mark took its end, so that no fragment has its end edge.
    is_open: bool = false,
    /// The lines of the paragraph.
    lines: *const Lines,

    /// The record of the box's first fragment when the last paint drew the
    /// paragraph line by line, or null.
    pub fn firstRecord(fragments: Fragments) ?u32 {
        if (fragments.records.len == 0) return null;
        for (fragments.all, fragments.records) |fragment, record| {
            if (fragment.box == fragments.box) return record;
        }
        return null;
    }

    /// How many fragments the box has: for each line it reaches, one for each
    /// part of its text that stands together.
    pub fn count(fragments: Fragments) usize {
        var result: usize = 0;
        for (fragments.all) |fragment| result += @intFromBool(fragment.box == fragments.box);
        return result;
    }

    /// The rectangle where paint draws `fragment` of a paragraph whose content
    /// box has its corner at `origin`, in logical pixels. `origin` is on a
    /// device pixel and the content box stood `at` device pixels from it, and
    /// each edge rounds a half up from where it stands on the page, as WebKit's
    /// `snapRectToDevicePixels` does, not from the paragraph's corner.
    pub fn rectOf(fragment: Fragment, origin: geometry.Point, at: geometry.Point, scale: f32) geometry.Rect {
        const rect = fragment.rect;
        const left = @floor(rect.x + at.x + 0.5);
        const top = @floor(rect.y + at.y + 0.5);
        return .{
            .x = origin.x + left / scale,
            .y = origin.y + top / scale,
            .w = (@floor(rect.x + rect.w + at.x + 0.5) - left) / scale,
            .h = (@floor(rect.y + rect.h + at.y + 0.5) - top) / scale,
        };
    }

    /// `rectOf` for lines that lie as `lines` says in the flow of the tape,
    /// which `origin` is in.
    pub fn rectIn(lines: flows.Lines, fragment: Fragment, origin: geometry.Point, at: geometry.Point, scale: f32) geometry.Rect {
        if (lines.isPlain()) return rectOf(fragment, origin, at, scale);
        const rect = lines.toTape(rectOf(fragment, .{}, at, scale));
        return .{ .x = origin.x + rect.x, .y = origin.y + rect.y, .w = rect.w, .h = rect.h };
    }

    /// Whether `point`, in the coordinates of the paragraph's `tape`, is on a
    /// fragment of the box, whose paragraph has its content box's corner at
    /// `origin`. A box split across lines takes the pointer on each line,
    /// where its element's rectangle is its first fragment alone.
    pub fn holds(fragments: Fragments, tape: *const Tape, origin: geometry.Point, scale: f32, point: geometry.Point) bool {
        const lines: flows.Lines = .of(tape, fragments.paragraph);
        for (fragments.all) |fragment| {
            if (fragment.box != fragments.box) continue;
            const rect = rectIn(lines, fragment, origin, fragments.at, scale);
            if (point.x >= rect.x and point.x < rect.x + rect.w and point.y >= rect.y and point.y < rect.y + rect.h) return true;
        }
        return false;
    }
};

fn orderNode(node: u32, paragraph: Tape.Paragraph) std.math.Order {
    return std.math.order(node, paragraph.node);
}

/// A paragraph in a tape that layout lays out.
pub const Found = struct {
    /// The paragraph's element in that tape.
    node: u32,
    /// The paragraph, as an index into `declared`.
    paragraph: u32,
    /// Whether the element is a cell or a caption of a table, which the copy
    /// holds as a box around a leaf for its lines.
    is_table_part: bool = false,
};

fn orderFirsts(node: u32, firsts: Firsts) std.math.Order {
    return std.math.order(node, firsts.node);
}

fn orderAnchor(anchor: u32, paragraph: Tape.Paragraph) std.math.Order {
    return std.math.order(anchor, paragraph.anchor);
}

fn orderAlignment(node: u32, record: Tape.InlineAlign) std.math.Order {
    return std.math.order(node, record.node);
}

const testing = std.testing;
const accessibility = @import("../accessibility.zig");
const FallbackBackend = @import("../testing.zig").FallbackBackend;
const TestWindow = @import("../testing.zig").Window;
const Ui = @import("../Ui.zig");
const Core = @import("../Window.zig");
const hit = @import("../hit.zig");
const Point = geometry.Point;
const Rect = geometry.Rect;

/// A view whose root holds one paragraph `width` logical pixels wide, in a
/// 16 pixel font, whose glyphs the testing stack makes 8 wide, 12 above the
/// baseline and 4 below, and whose content `declare` writes.
fn Paragraph(comptime declare: fn (ui: *Ui, props: TestProps) void) type {
    return struct {
        pub const Props = TestProps;

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const root = ui.open(.{ .width = .fill });
            defer ui.close(root);
            const p = ui.openParagraph(.{ .width = .{ .fixed = props.width } }, .{ .text_align = props.text_align });
            defer ui.closeParagraph(p);
            ui.styleText(.{ .size = 16 });
            declare(ui, props);
        }
    };
}

/// What the views of the tests take: the paragraph's width and alignment,
/// and what each test's content reads.
const TestProps = struct {
    width: f32 = 80,
    text_align: TextAlign = .start,
    second: text.Font.Weight = .regular,
    middle: ?*const []const u8 = null,
    icon_size: f32 = 10,
    vertical_align: VerticalAlign = .baseline,
};

fn rectsOf(window: *TestWindow) []const Rect {
    return window.core.tapeOf(Core.root).nodes.items(.rect);
}

fn glyphRects(window: *TestWindow, gpa: Allocator) ![]Rect {
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    var rects: std.ArrayList(Rect) = .empty;
    errdefer rects.deinit(gpa);
    for (records) |record| {
        if (record.kind == .glyph) try rects.append(gpa, record.rect);
    }
    return rects.toOwnedSlice(gpa);
}

fn declareThreeRuns(ui: *Ui, _: TestProps) void {
    ui.write("aaa ", .{});
    ui.write("bbb", .{ .weight = .bold, .color = .rgb(0xff0000) });
    ui.write(" ccc ddd", .{});
}

test "runs in several styles wrap as one paragraph, and each run takes its part of the lines" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareThreeRuns), .{}, .{});
    defer window.deinit();
    try window.frame();

    // "aaa bbb ccc" is 88 wide, past 80, so the first line ends after
    // "bbb " and its space hangs: css-text-3 §4.1.3.
    const tape = window.core.tapeOf(Core.root);
    try testing.expectEqualSlices(Tape.Kind, &.{ .box, .box, .text, .text, .text, .text }, tape.nodes.items(.kind));
    try testing.expectEqualSlices(Rect, &.{
        .{ .w = 80, .h = 32 },
        .{ .w = 80, .h = 32 },
        .{ .w = 32, .h = 16 },
        .{ .x = 32, .w = 24, .h = 16 },
        .{ .w = 64, .h = 32 },
    }, rectsOf(&window)[1..]);

    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    const expected = [_][2]f32{ .{ 0, 0 }, .{ 8, 0 }, .{ 16, 0 }, .{ 32, 0 }, .{ 40, 0 }, .{ 48, 0 }, .{ 0, 16 }, .{ 8, 16 }, .{ 16, 16 }, .{ 32, 16 }, .{ 40, 16 }, .{ 48, 16 } };
    try testing.expectEqual(expected.len, glyphs.len);
    for (glyphs, expected) |glyph, at| try testing.expectEqual(Rect{ .x = at[0], .y = at[1], .w = 8, .h = 12 }, glyph);
}

fn declareHardBreak(ui: *Ui, _: TestProps) void {
    ui.write("aa\nbb", .{});
}

test "a hard line break in a run ends its line, and shapes no glyph of its own" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareHardBreak), .{ .width = 200 }, .{});
    defer window.deinit();
    try window.frame();

    // The run stands on two lines, each two glyphs wide.
    try testing.expectEqual(Rect{ .w = 16, .h = 32 }, rectsOf(&window)[3]);
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    const expected = [_][2]f32{ .{ 0, 0 }, .{ 8, 0 }, .{ 0, 16 }, .{ 8, 16 } };
    try testing.expectEqual(expected.len, glyphs.len);
    for (glyphs, expected) |glyph, at| try testing.expectEqual(Rect{ .x = at[0], .y = at[1], .w = 8, .h = 12 }, glyph);
}

const red: geometry.Color = .rgb(0xff0000);
const blue: geometry.Color = .rgb(0x0000ff);

fn glyphRecords(window: *TestWindow, gpa: Allocator) ![]scene.Record {
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    var glyphs: std.ArrayList(scene.Record) = .empty;
    errdefer glyphs.deinit(gpa);
    for (records) |record| {
        if (record.kind == .glyph) try glyphs.append(gpa, record);
    }
    return glyphs.toOwnedSlice(gpa);
}

fn declareSplitLigature(ui: *Ui, props: TestProps) void {
    ui.write("a<", .{ .color = red });
    ui.write("=b", .{ .color = blue, .weight = props.second });
}

test "runs of one font shape across their boundary, and runs of two fonts shape apart" {
    // The testing stack makes "<=" one glyph, as a font ligates two
    // characters. No line may break between them, so a run boundary there
    // shapes as one text where the font allows: css-text-3 §2.1.
    for ([_]text.Font.Weight{ .regular, .bold }, [_]usize{ 3, 4 }) |weight, count| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareSplitLigature), .{ .width = 200, .second = weight }, .{});
        defer window.deinit();
        try window.frame();
        const glyphs = try glyphRecords(&window, testing.allocator);
        defer testing.allocator.free(glyphs);
        try testing.expectEqual(count, glyphs.len);
        try testing.expectEqual(count - 2, window.text.stack.shape_calls);
        // The ligature comes from the first run's "<", and takes its color.
        try testing.expectEqual(red, glyphs[1].color);
        try testing.expectEqual(blue, glyphs[glyphs.len - 1].color);
    }
}

fn declareSpaced(ui: *Ui, _: TestProps) void {
    ui.write("aaa ", .{ .color = red });
    ui.write("bbb", .{ .color = blue });
}

test "runs of one font shape as one text where a line may break between them, so a space kerns with the letter after it (css-text-3 §7.3)" {
    for ([_]f32{ 200, 40 }, [_]geometry.Point{ .{ .x = 32 }, .{ .y = 16 } }) |width, at| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareSpaced), .{ .width = width }, .{});
        defer window.deinit();
        try window.frame();
        try testing.expectEqual(1, window.text.stack.shape_calls);
        const glyphs = try glyphRecords(&window, testing.allocator);
        defer testing.allocator.free(glyphs);
        try testing.expectEqual(at.x, glyphs[3].rect.x);
        try testing.expectEqual(at.y, glyphs[3].rect.y);
        try testing.expectEqual(blue, glyphs[3].color);
    }
}

fn declareRaisedLigature(ui: *Ui, _: TestProps) void {
    ui.write("a<", .{});
    const raised = ui.open(.{});
    ui.alignInline(.super);
    ui.write("=b", .{});
    ui.close(raised);
}

test "a run in a box that stands off the baseline shapes apart from the run before it (css-text-3 §7.3)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareRaisedLigature), .{ .width = 200 }, .{});
    defer window.deinit();
    try window.frame();
    const glyphs = try glyphRecords(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    // "<" and "=" would be one glyph in one item, as the testing stack
    // ligates them.
    try testing.expectEqual(4, glyphs.len);
}

fn declareChanging(ui: *Ui, props: TestProps) void {
    ui.write("aaa ", .{});
    ui.write(props.middle.?.*, .{ .weight = .bold });
    ui.write(" ccc ddd", .{});
}

test "a paragraph whose runs and width did not change is neither shaped nor cut again, and a changed run shapes only its item" {
    var middle: []const u8 = "bbb";
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareChanging), .{ .middle = &middle }, .{});
    defer window.deinit();
    try window.frame();
    const kept = &window.core.tapeOf(Core.root).paragraphScratch().?.kept.items[0];
    try testing.expectEqual(3, window.text.stack.shape_calls);
    const layouts = kept.layouts;

    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, window.core.stats.views_rendered);
    try testing.expectEqual(3, window.text.stack.shape_calls);
    try testing.expectEqual(layouts, kept.layouts);

    // The bold run is an item of its own: the others hit the line cache.
    // Its bytes change and its length does not, so the key must hold them.
    middle = "zzz";
    window.invalidate();
    try window.frame();
    try testing.expectEqual(4, window.text.stack.shape_calls);
    try testing.expectEqual(layouts + 1, kept.layouts);

    middle = "bbbb";
    window.invalidate();
    try window.frame();
    try testing.expectEqual(5, window.text.stack.shape_calls);
    try testing.expectEqual(layouts + 2, kept.layouts);
    try testing.expectEqual(Rect{ .x = 32, .w = 32, .h = 16 }, rectsOf(&window)[4]);
}

/// A paragraph around a box that a tool reads by a name, whose bytes the tape
/// keeps between those of the texts.
const Named = struct {
    pub const Props = struct { name: *const []const u8, last: *const []const u8 };

    pub fn render(_: *Named, ui: *Ui, props: Props) !void {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 200 } }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 16 });
        ui.write("aaa ", .{});
        const box = ui.open(.{});
        ui.describe(box, .{ .role = .link, .name = props.name.* });
        ui.write("bbb ", .{});
        ui.close(box);
        ui.write(props.last.*, .{});
    }
};

test "a paragraph with other bytes between its texts is cut again when a text changes, and not when those do" {
    var name: []const u8 = "one";
    var last: []const u8 = "ccc";
    var window: TestWindow = try .init(testing.allocator, testing.io, Named, .{ .name = &name, .last = &last }, .{});
    defer window.deinit();
    // The name of a box stays in the tape only while a tool listens.
    accessibility.setListening(&window.core, true);
    try window.frame();
    const tape = window.core.tapeOf(Core.root);
    const kept = &tape.paragraphScratch().?.kept.items[0];
    const layouts = kept.layouts;
    try testing.expectEqualStrings("aaa onebbb ccc", tape.bytes.items);

    name = "another";
    window.invalidate();
    try window.frame();
    try testing.expectEqual(layouts, kept.layouts);

    last = "zzz";
    window.invalidate();
    try window.frame();
    try testing.expectEqual(layouts + 1, kept.layouts);
}

fn declareSplitBox(ui: *Ui, _: TestProps) void {
    ui.write("aaa ", .{});
    const span = ui.open(.{ .padding = .symmetric(4, 2), .background = blue });
    ui.write("bbb ccc", .{});
    ui.close(span);
    ui.write(" ddd", .{});
}

test "an inline box across two lines has a fragment on each, with its start edge on the first and its end edge on the last" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareSplitBox), .{}, .{});
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var quads: std.ArrayList(Rect) = .empty;
    defer quads.deinit(testing.allocator);
    for (records) |record| {
        if (record.kind == .quad) try quads.append(testing.allocator, record.rect);
    }
    // "aaa " is 32 wide and the box's padding 4 more, so "bbb ccc" would
    // end at 92, past 80. The first fragment runs from the box's border to
    // "bbb", and the second from "ccc" to the box's end edge, each over the
    // content area and the vertical padding: css-break-3 §5.4, CSS 2.2
    // §10.6.1.
    try testing.expectEqualSlices(Rect, &.{
        .{ .x = 32, .y = -2, .w = 28, .h = 20 },
        .{ .x = 0, .y = 14, .w = 28, .h = 20 },
    }, quads.items);
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    // "ddd" follows the end edge and a space on the second line.
    try testing.expectEqual(36, glyphs[glyphs.len - 3].x);
    try testing.expectEqual(16, glyphs[glyphs.len - 3].y);
}

fn declareUnderlinedSplitBox(ui: *Ui, _: TestProps) void {
    ui.write("aaa ", .{});
    const span = ui.open(.{ .padding = .symmetric(4, 2), .background = blue });
    ui.decorateText(.underline);
    ui.write("bbb ccc", .{});
    ui.close(span);
    ui.write(" ddd", .{});
}

/// `Paragraph`, with a box after the paragraph whose transform moves it
/// toward the viewer and gives the view a plane, so that its tape paints in
/// declaration order through `paintPlanes` of src/scene.zig.
fn PlanedParagraph(comptime declare: fn (ui: *Ui, props: TestProps) void) type {
    return struct {
        pub const Props = TestProps;

        pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
            const root = ui.open(.{ .width = .fill });
            defer ui.close(root);
            {
                const p = ui.openParagraph(.{ .width = .{ .fixed = props.width } }, .{ .text_align = props.text_align });
                defer ui.closeParagraph(p);
                ui.styleText(.{ .size = 16 });
                declare(ui, props);
            }
            ui.close(ui.open(.{ .width = .{ .fixed = 4 }, .height = .{ .fixed = 4 }, .transform = .translation(.{ .x = 0, .y = 0, .z = 1 }) }));
        }
    };
}

/// A record of a frame as a test compares it: its kind and its rectangle.
const Shown = struct { kind: scene.Record.Kind, rect: Rect };

/// The records of `window`'s last frame but the one that stands for a 3D
/// context. The caller frees the result.
fn shownRecords(window: *TestWindow, gpa: Allocator) ![]Shown {
    const records = try window.renderer.records(gpa);
    defer gpa.free(records);
    var shown: std.ArrayList(Shown) = .empty;
    errdefer shown.deinit(gpa);
    for (records) |record| {
        if (record.contextIndex() != null) continue;
        try shown.append(gpa, .{ .kind = record.kind, .rect = record.rect });
    }
    return shown.toOwnedSlice(gpa);
}

test "an inline box across two lines in a view with a plane paints a fragment and its glyphs on each line, as it does in a view with none" {
    inline for (.{ declareSplitBox, declareUnderlinedSplitBox }) |declare| {
        var flat: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declare), .{}, .{});
        defer flat.deinit();
        try flat.frame();
        var planed: TestWindow = try .init(testing.allocator, testing.io, PlanedParagraph(declare), .{}, .{});
        defer planed.deinit();
        try planed.frame();
        const expected = try shownRecords(&flat, testing.allocator);
        defer testing.allocator.free(expected);
        const found = try shownRecords(&planed, testing.allocator);
        defer testing.allocator.free(found);
        try testing.expectEqualDeep(expected, found);
    }
}

test "an inline box across two lines paints line by line, so its second fragment covers the first line's glyphs (CSS 2.2 Appendix E, step 7.2)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareSplitBox), .{}, .{});
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    // The second fragment starts at 14, above its line's top at 16, so it
    // reaches the first line, whose glyphs paint before it, and the second
    // line's after it.
    var second: ?usize = null;
    for (records, 0..) |record, i| {
        if (record.kind == .quad and record.rect.y == 14) second = i;
    }
    for (records, 0..) |record, i| {
        if (record.kind != .glyph) continue;
        try testing.expect((record.rect.y < 16) == (i < second.?));
    }
}

/// `declareSplitBox` with an outline and a border around the box.
fn declareOutlinedSplitBox(ui: *Ui, _: TestProps) void {
    ui.write("aaa ", .{});
    const span = ui.open(.{
        .padding = .symmetric(4, 2),
        .background = blue,
        .border = .{ .widths = .all(1), .color = .rgb(0x111111) },
        .outline = &.{ .width = 2 },
    });
    ui.write("bbb ccc", .{});
    ui.close(span);
    ui.write(" ddd", .{});
}

test "an inline box across two lines paints its outline around each fragment, and its border sliced between them (css-break-3 §5.4, css-ui-4 §3.1)" {
    inline for (.{ Paragraph(declareOutlinedSplitBox), PlanedParagraph(declareOutlinedSplitBox) }) |Page| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Page, .{}, .{});
        defer window.deinit();
        try window.frame();
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        var quads: std.ArrayList(scene.Record) = .empty;
        defer quads.deinit(testing.allocator);
        for (records) |record| {
            if (record.kind == .quad and record.contextIndex() == null) try quads.append(testing.allocator, record);
        }
        // Each fragment shows its part of the box drawn whole, 58 wide, with
        // every side.
        try testing.expectEqual(4, quads.items.len);
        for (quads.items, [_]Rect{
            .{ .x = 32, .y = -3, .w = 58, .h = 22 },
            .{ .x = -29, .y = 13, .w = 58, .h = 22 },
            .{ .x = 30, .y = -5, .w = 33, .h = 26 },
            .{ .x = -2, .y = 11, .w = 33, .h = 26 },
        }) |quad, rect| {
            try testing.expectEqual(rect, quad.rect);
            for (quad.b) |width| try testing.expect(width != 0);
        }
    }
}

/// An icon as wide as it is tall. The testing stack draws any icon as solid
/// coverage.
const square_icon: @import("../icon.zig").Icon = .{ .tvg = "", .width = 24, .height = 24, .id = 0x5a };

fn declareIcon(ui: *Ui, props: TestProps) void {
    ui.write("ab", .{});
    ui.icon(square_icon, .{ .size = props.icon_size });
    ui.alignInline(props.vertical_align);
    ui.write("cd", .{});
}

test "an icon is an atomic inline whose box stands on the baseline, and a taller one makes its line taller" {
    // The strut is 12 above the baseline and 4 below, CSS 2.2 §10.8.1.
    for ([_]f32{ 10, 20 }, [_]Rect{ .{ .x = 16, .y = 2, .w = 10, .h = 10 }, .{ .x = 16, .y = 0, .w = 20, .h = 20 } }, [_]f32{ 16, 24 }) |size, icon, height| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareIcon), .{ .width = 200, .icon_size = size }, .{});
        defer window.deinit();
        try window.frame();
        const rects = rectsOf(&window);
        try testing.expectEqual(icon, rects[4]);
        try testing.expectEqual(height, rects[1].h);
        // "cd" follows the icon on the same baseline.
        try testing.expectEqual(Rect{ .x = 16 + size, .y = height - 16, .w = 16, .h = 16 }, rects[5]);
    }
}

/// A paragraph with an icon that `raise` moves on its line.
const Raised = struct {
    pub const Props = struct { raise: *const f32 };

    pub fn render(_: *Raised, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill });
        defer ui.close(root);
        const p = ui.openParagraph(.{ .width = .{ .fixed = 200 } }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 16 });
        ui.write("ab", .{});
        ui.icon(square_icon, .{ .size = 10 });
        ui.alignInline(.length(props.raise.*));
    }
};

test "a body that only moves a box on its line lays its paragraph out again" {
    var raise: f32 = 0;
    var window: TestWindow = try .init(testing.allocator, testing.io, Raised, .{ .raise = &raise }, .{});
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(2, rectsOf(&window)[4].y);
    raise = 2;
    // As an event pass does before a body that it runs.
    window.core.allowKeep(0);
    window.invalidate();
    try window.frame();
    try testing.expectEqual(0, rectsOf(&window)[4].y);
}

test "a lowered box stands as far under where vertical-align puts it, to a 64th of a pixel" {
    const parent: Box = .{ .element = 0, .parent = 0, .ascent = 11, .descent = 4, .line_height = 15, .x_height = 7, .size = 14, .first = 0, .end = 0, .start_x = 0, .end_x = 0 };
    for ([_]f32{ 1, 1.5, 2 }) |scale| {
        for ([_]VerticalAlign{ .baseline, .middle, .sub, .super, .length(-3), .percent(20) }) |vertical_align| {
            const lowered = vertical_align.lowered(3.5, parent, 30, scale);
            const expected = vertical_align.shiftIn(parent, .{ -9, 2 }, 30, scale) + 3.5;
            try std.testing.expectApproxEqAbs(expected, lowered.shiftIn(parent, .{ -9, 2 }, 30, scale), scale / 128);
        }
    }
    try std.testing.expectEqual(VerticalAlign.percent(20), VerticalAlign.percent(20).lowered(0, parent, 30, 1));
}

test "a longhand of vertical-align leaves what the others set (css-inline-3 4.2)" {
    var held: VerticalAlign = .percent(-20.5);
    held = held.with(.alignment, .middle).with(.source, .{ .source = .last });
    try std.testing.expectEqual(VerticalAlign{ .alignment = .middle, .shift = .percent, .source = .last, .amount = -1312 }, held);
    try std.testing.expectEqual(VerticalAlign{ .alignment = .middle, .shift = .top, .source = .last }, held.with(.shift, .top));
    try std.testing.expect(held.with(.shift, .top).isLineEdge() and !held.isLineEdge());
    // A source moves nothing by itself.
    try std.testing.expect(!VerticalAlign.baseline.with(.source, held).isMoving() and held.isMoving());
    try std.testing.expectEqual(VerticalAlign.length(-7), VerticalAlign.length(-3.5).scaled(2));
    try std.testing.expectEqual(held, held.scaled(2));
}

test "vertical-align places an icon by its middle, by the line's top and by the line's bottom" {
    const Case = struct { size: f32, value: VerticalAlign, icon_y: f32, height: f32 };
    // A 10 pixel icon: `middle` puts its middle 4 above the baseline, half
    // the x-height of 8, so its bottom is 1 below. A 24 pixel one at `top`
    // hangs from the line's top and grows the line below, and one at
    // `bottom` stands on its bottom and grows it above: CSS 2.2 §10.8.1.
    const cases = [_]Case{
        .{ .size = 10, .value = .middle, .icon_y = 3, .height = 16 },
        .{ .size = 10, .value = .top, .icon_y = 0, .height = 16 },
        .{ .size = 10, .value = .bottom, .icon_y = 6, .height = 16 },
        .{ .size = 24, .value = .top, .icon_y = 0, .height = 24 },
        .{ .size = 24, .value = .bottom, .icon_y = 0, .height = 24 },
    };
    for (cases) |case| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareIcon), .{ .width = 200, .icon_size = case.size, .vertical_align = case.value }, .{});
        defer window.deinit();
        try window.frame();
        const rects = rectsOf(&window);
        try testing.expectEqual(case.icon_y, rects[4].y);
        try testing.expectEqual(case.height, rects[1].h);
    }
    // At `bottom` the line grows above the strut, so the text moves down.
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareIcon), .{ .width = 200, .icon_size = 24, .vertical_align = .bottom }, .{});
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(8, rectsOf(&window)[3].y);
}

fn declareTwoSizes(ui: *Ui, _: TestProps) void {
    ui.write("aa ", .{});
    ui.write("BB", .{ .size = 32 });
    ui.write(" cc", .{});
}

test "the odd pixel of a font's line gap goes below the text, and a line height that the text states has half on each side (css-inline-3 §5.3)" {
    var box: Box = .{ .element = 0, .parent = 0, .ascent = 12, .descent = 3, .line_height = 18, .is_normal = true, .x_height = 8, .first = 0, .end = 0, .start_x = 0, .end_x = 0 };
    try testing.expectEqual([2]f32{ -13, 5 }, box.bounds());
    box.is_normal = false;
    try testing.expectEqual([2]f32{ -13.5, 4.5 }, box.bounds());
}

test "a run in a larger font makes its line as tall as its layout bounds, and the runs share one baseline" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareTwoSizes), .{ .width = 400 }, .{});
    defer window.deinit();
    try window.frame();
    // At 32 pixels the ascent is 24 and the descent 8, so the line runs from
    // 24 above the baseline to 8 below.
    const rects = rectsOf(&window);
    try testing.expectEqual(32, rects[1].h);
    try testing.expectEqual(Rect{ .x = 0, .y = 12, .w = 24, .h = 16 }, rects[3]);
    try testing.expectEqual(Rect{ .x = 24, .y = 0, .w = 32, .h = 32 }, rects[4]);
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    // Every glyph's bottom is the baseline, 24 down.
    for (glyphs) |glyph| try testing.expectEqual(24, glyph.y + glyph.h);
}

/// A view whose root holds one text of one row, which `FallbackText`
/// draws partly in its fallback face.
const FallbackLeaf = struct {
    pub const Props = struct {};

    pub fn render(_: *FallbackLeaf, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill });
        defer ui.close(root);
        ui.styleText(.{ .size = 16 });
        ui.write("aaa W", .{});
    }
};

fn declareFallback(ui: *Ui, _: TestProps) void {
    ui.write("aaa W aaa aaa", .{});
}

test "a row that a fallback face draws part of is as tall as that face's layout bounds, and the other rows keep the font's (CSS 2.2 §10.8)" {
    var window: Core.Window(FallbackBackend) = try .init(testing.allocator, testing.io, Paragraph(declareFallback), .{ .width = 64 }, .{});
    defer window.deinit();
    try window.frame();
    // The rows are "aaa W" and "aaa aaa". The face of "W" reaches 16 above
    // the baseline and 8 below, so the first row is 24 tall, and the
    // second keeps the font's 16.
    try testing.expectEqual(40, window.core.tapeOf(Core.root).nodes.items(.rect)[1].h);

    // A text that is no paragraph grows its row as well.
    var leaf: Core.Window(FallbackBackend) = try .init(testing.allocator, testing.io, FallbackLeaf, .{}, .{});
    defer leaf.deinit();
    try leaf.frame();
    try testing.expectEqual(24, leaf.core.tapeOf(Core.root).nodes.items(.rect)[1].h);
}

fn declareTwin(ui: *Ui, _: TestProps) void {
    ui.write("aaa V aaa W", .{});
}

test "a row keeps the height of its font where another face has the same metrics, though the next row grows" {
    var window: Core.Window(FallbackBackend) = try .init(testing.allocator, testing.io, Paragraph(declareTwin), .{ .width = 40 }, .{});
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(16 + 24, window.core.tapeOf(Core.root).nodes.items(.rect)[1].h);
}

fn declareShort(ui: *Ui, _: TestProps) void {
    ui.write("aaa ", .{});
    ui.write("bb", .{ .weight = .bold });
}

test "text-align moves a line to the end or to the middle of its width" {
    for ([_]TextAlign{ .start, .end, .center }, [_]f32{ 0, 32, 16 }) |value, offset| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareShort), .{ .text_align = value }, .{});
        defer window.deinit();
        try window.frame();
        const glyphs = try glyphRects(&window, testing.allocator);
        defer testing.allocator.free(glyphs);
        try testing.expectEqual(offset, glyphs[0].x);
        try testing.expectEqual(offset + 32, glyphs[3].x);
    }
}

/// The left edge of each glyph record of `window`, in paint order.
fn glyphLefts(window: *TestWindow, gpa: Allocator) ![]f32 {
    const rects = try glyphRects(window, gpa);
    defer gpa.free(rects);
    const lefts = try gpa.alloc(f32, rects.len);
    for (lefts, rects) |*left, rect| left.* = rect.x;
    return lefts;
}

fn declareHebrew(ui: *Ui, _: TestProps) void {
    ui.styleDirection(.right_to_left);
    ui.write("\u{5d0}\u{5d1}\u{5d2} ", .{});
    ui.write("\u{5d3}\u{5d4}", .{ .weight = .bold });
}

test "a paragraph that reads right to left starts each line at the right, and its runs read right to left" {
    // Six glyphs 8 wide in 80: text-align start leaves 32 on the left, and
    // the first letter of the text stands at the right.
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareHebrew), .{}, .{});
    defer window.deinit();
    try window.frame();
    const lefts = try glyphLefts(&window, testing.allocator);
    defer testing.allocator.free(lefts);
    try testing.expectEqualSlices(f32, &.{ 72, 64, 56, 40, 32 }, lefts);

    // `end` and `left` put the line at the left.
    for ([_]TextAlign{ .end, .left }) |value| {
        var left_window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareHebrew), .{ .text_align = value }, .{});
        defer left_window.deinit();
        try left_window.frame();
        const moved = try glyphLefts(&left_window, testing.allocator);
        defer testing.allocator.free(moved);
        try testing.expectEqualSlices(f32, &.{ 40, 32, 24, 8, 0 }, moved);
    }
}

fn declareMixed(ui: *Ui, _: TestProps) void {
    ui.write("ab ", .{});
    ui.write("\u{5d0}\u{5d1}", .{ .weight = .bold });
    ui.write(" cd", .{});
}

test "a Hebrew run in a paragraph that reads left to right stands reversed in its place" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareMixed), .{}, .{});
    defer window.deinit();
    try window.frame();
    const lefts = try glyphLefts(&window, testing.allocator);
    defer testing.allocator.free(lefts);
    try testing.expectEqualSlices(f32, &.{ 0, 8, 32, 24, 48, 56 }, lefts);
}

fn declareIsolated(ui: *Ui, props: TestProps) void {
    ui.write("x", .{});
    const span = ui.open(.{});
    if (props.second == .bold) ui.embedInline(.isolate);
    ui.styleDirection(.right_to_left);
    ui.write("\u{5d0}", .{});
    ui.close(span);
    ui.write(" 3", .{});
}

test "an inline box with unicode-bidi isolate keeps a number after it out of its right-to-left text" {
    // Without the isolate the number after the Hebrew letter joins its
    // run and reads before it: "x 3 א".
    var plain: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareIsolated), .{}, .{});
    defer plain.deinit();
    try plain.frame();
    const joined = try glyphLefts(&plain, testing.allocator);
    defer testing.allocator.free(joined);
    try testing.expectEqualSlices(f32, &.{ 0, 24, 8 }, joined);

    // Isolated, the number reads after the letter, at level 0: "x א 3".
    var isolated: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareIsolated), .{ .second = .bold }, .{});
    defer isolated.deinit();
    try isolated.frame();
    const apart = try glyphLefts(&isolated, testing.allocator);
    defer testing.allocator.free(apart);
    try testing.expectEqualSlices(f32, &.{ 0, 8, 24 }, apart);
}

fn declareIsolates(ui: *Ui, _: TestProps) void {
    ui.write("x", .{});
    for ([_][]const u8{ "\u{5d0}", "\u{5d1}" }) |letter| {
        const span = ui.open(.{});
        defer ui.close(span);
        ui.embedInline(.isolate);
        ui.styleDirection(.right_to_left);
        ui.write(letter, .{});
    }
}

test "two isolates side by side stand in the order of the text around them, though both read right to left" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareIsolates), .{}, .{});
    defer window.deinit();
    try window.frame();
    const lefts = try glyphLefts(&window, testing.allocator);
    defer testing.allocator.free(lefts);
    try testing.expectEqualSlices(f32, &.{ 0, 8, 16 }, lefts);
}

fn declareUnequalEdges(ui: *Ui, _: TestProps) void {
    ui.write("\u{5d0}", .{});
    const span = ui.open(.{ .padding = .{ .left = 2, .right = 10 }, .background = blue });
    ui.styleDirection(.right_to_left);
    ui.write("\u{5d1}", .{});
    ui.close(span);
    ui.write("\u{5d2}", .{});
}

test "an inline box that reads right to left takes its right padding at its start edge, inside a reordered stretch (css-inline-3 §3.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareUnequalEdges), .{ .width = 200 }, .{});
    defer window.deinit();
    try window.frame();
    // The three letters read right to left: gimel at the left, then the
    // box with its left padding of 2, bet, and its right padding of 10,
    // then alef. Each edge keeps its own side's padding.
    const lefts = try glyphLefts(&window, testing.allocator);
    defer testing.allocator.free(lefts);
    try testing.expectEqualSlices(f32, &.{ 28, 10, 0 }, lefts);
    try testing.expectEqual(Rect{ .x = 8, .y = 0, .w = 20, .h = 16 }, rectsOf(&window)[4]);
}

/// An inline box of "a" and alef, before bet and "b", whose Hebrew reads
/// right to left, so that bet stands between the two letters of the box. It
/// reads right to left itself when `second` is bold.
fn declareReorderedBox(ui: *Ui, props: TestProps) void {
    const box = ui.open(.{
        .padding = .{ .left = 2, .right = 10 },
        .background = blue,
        .border = .{ .widths = .all(1), .color = .rgb(0x111111) },
    });
    if (props.second == .bold) ui.styleDirection(.right_to_left);
    ui.write("a\u{5d0}", .{});
    ui.close(box);
    ui.write("\u{5d1}b", .{});
}

test "bidi reordering cuts an inline box into the parts of its text that stand together, with the edges of the box on the outer ones (css-writing-modes-4 §2.4.5)" {
    for ([_]text.Font.Weight{ .regular, .bold }) |second| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareReorderedBox), .{ .width = 200, .second = second }, .{});
        defer window.deinit();
        try window.frame();
        const lefts = try glyphLefts(&window, testing.allocator);
        defer testing.allocator.free(lefts);
        try testing.expectEqualSlices(f32, &.{ 3, 19, 11, 38 }, lefts);
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        const parts = [_]struct { rect: Rect, sides: [4]bool }{
            .{ .rect = .{ .x = 0, .y = -1, .w = 11, .h = 18 }, .sides = .{ true, false, true, true } },
            .{ .rect = .{ .x = 19, .y = -1, .w = 19, .h = 18 }, .sides = .{ true, true, true, false } },
        };
        var count: usize = 0;
        for (records) |record| {
            if (record.kind != .quad) continue;
            // The first is the one on the side that the box starts at.
            const part = parts[if (second == .bold) 1 - count else count];
            try testing.expectEqual(part.rect, record.rect);
            for (record.b, part.sides) |width, has_border| try testing.expectEqual(has_border, width != 0);
            count += 1;
        }
        try testing.expectEqual(2, count);
        try testing.expectEqual(parts[@intFromBool(second == .bold)].rect, rectsOf(&window)[3]);
    }
}

/// A paragraph of boxes in boxes and words, all drawn from a seed.
const Drawn = struct {
    pub const Props = struct { seed: u64, reads_both_ways: bool, breaks_inside: bool };

    pub fn render(_: *@This(), ui: *Ui, props: Props) !void {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 160 } }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 16 });
        var prng: std.Random.DefaultPrng = .init(props.seed);
        for (0..12) |_| draw(ui, prng.random(), props, 0);
    }

    fn draw(ui: *Ui, random: std.Random, props: Props, depth: u32) void {
        switch (random.uintLessThan(u32, if (depth < 4) 10 else 5)) {
            0 => ui.write(if (depth == 0 or props.breaks_inside) "\n" else " ", .{}),
            1 => ui.write(if (props.reads_both_ways) "\u{5d0}\u{5d1} \u{5d2}" else "a", .{}),
            2 => ui.write(if (props.reads_both_ways) " \u{5d3}\u{5d4}" else " ", .{}),
            3 => ui.write("bbb cc ", .{ .size = 20 }),
            4 => ui.write("dd eeee", .{}),
            else => |kind| {
                const box = ui.open(.{
                    .display = if (kind == 5) .inline_block else .@"inline",
                    .background = blue,
                    .padding = .symmetric(@floatFromInt(random.uintLessThan(u32, 4)), 2),
                });
                defer ui.close(box);
                ui.alignInline(switch (random.uintLessThan(u32, 8)) {
                    0 => .top,
                    1 => .bottom,
                    2 => .middle,
                    3 => .super,
                    else => .baseline,
                });
                if (kind == 5) return ui.write("f", .{});
                for (0..random.uintLessThan(u32, 4)) |_| draw(ui, random, props, depth + 1);
            },
        }
    }
};

/// Marks the boxes on line `index` of `lines` in `is_present`, by a look at
/// every unit, forced break and box of the content.
fn searchBoxes(content: Content, lines: []const Line, index: usize, is_present: []bool) void {
    const line = lines[index];
    @memset(is_present, false);
    is_present[0] = true;
    for (content.units) |unit| {
        if (!touches(unit.first, unit.end, line)) continue;
        var b = unit.box;
        while (!is_present[b]) : (b = content.boxes[b].parent) is_present[b] = true;
    }
    for (content.fallbacks) |fallback| {
        if (!Lines.isEndedBy(lines[0..index], line, fallback)) continue;
        var b = fallback.box;
        while (!is_present[b]) : (b = content.boxes[b].parent) is_present[b] = true;
    }
    for (content.boxes, 0..) |box, empty| {
        if (box.first != box.end or box.first < line.first or box.first > line.end or content.isAroundBreak(@intCast(empty))) continue;
        if (!Lines.holdsEmpty(content.boxes, empty, line, lines[0..index], index + 1 == lines.len)) continue;
        var b = empty;
        while (!is_present[b]) : (b = content.boxes[b].parent) is_present[b] = true;
    }
    // The boxes that start at the break start on the line after it.
    for (content.fallbacks) |fallback| {
        if (!Lines.isEndedBy(lines[0..index], line, fallback)) continue;
        for (content.boxes[1..], 1..) |box, b| {
            if (box.first == line.end and box.end != box.first and isAround(content.boxes, @intCast(b), fallback.box)) is_present[b] = false;
        }
    }
}

test "the lines that list their boxes hold those that a search of every box finds, and stand as the plain ones do" {
    var is_present: std.ArrayList(bool) = .empty;
    defer is_present.deinit(testing.allocator);
    var fragment_count: usize = 0;
    var plain_count: usize = 0;
    for (0..400) |seed| {
        const props: Drawn.Props = .{ .seed = seed, .reads_both_ways = seed & 1 != 0, .breaks_inside = seed & 2 != 0 };
        errdefer std.debug.print("{}\n", .{props});
        var window: TestWindow = try .init(testing.allocator, testing.io, Drawn, props, .{});
        defer window.deinit();
        try window.frame();
        const kept = &window.core.tapeOf(Core.root).paragraphScratch().?.kept.items[0];
        const content = kept.shaped.content();
        try is_present.resize(testing.allocator, content.boxes.len);

        var listed: Lines = .empty;
        defer listed.deinit(testing.allocator);
        listed.is_rare = true;
        try listed.layOut(testing.allocator, content, 160, .start);
        var left: []const Fragment = listed.fragments.items;
        for (0..listed.lines.items.len) |index| {
            searchBoxes(content, listed.lines.items, index, is_present.items);
            for (is_present.items[1..], 1..) |is_on, b| {
                if (!is_on) continue;
                try testing.expect(left.len != 0);
                try testing.expectEqual(b, left[0].box);
                left = left[1..];
                // The other parts of the box on the line.
                while (left.len != 0 and left[0].box == b and left[0].index != 0) left = left[1..];
            }
        }
        try testing.expectEqual(0, left.len);
        fragment_count += listed.fragments.items.len;

        // A plain paragraph has no such break, and its lines search every box.
        if (content.fallbacks.len != 0) continue;
        var one_way = content;
        one_way.levels = &.{};
        var plain: Lines = .empty;
        defer plain.deinit(testing.allocator);
        try plain.layOut(testing.allocator, one_way, 160, .start);
        try testing.expectEqual(plain.lines.items.len, listed.lines.items.len);
        for (plain.lines.items, listed.lines.items) |expected, line| {
            try testing.expectEqual([_]u32{ expected.first, expected.end }, [_]u32{ line.first, line.end });
            try testing.expectEqual([_]f32{ expected.top, expected.height, expected.baseline }, [_]f32{ line.top, line.height, line.baseline });
        }
        plain_count += plain.fragments.items.len;
        if (content.levels.len != 0) continue;
        try testing.expectEqualSlices(Fragment, plain.fragments.items, listed.fragments.items);
        try testing.expectEqualSlices(Rect, plain.box_rects.items, listed.box_rects.items);
        try testing.expectEqualSlices(Rect, plain.unit_rects.items, listed.unit_rects.items);
        try testing.expectEqualSlices(Point, plain.positions.items, listed.positions.items);
    }
    try testing.expect(fragment_count > 5000 and plain_count > 2000);
}

test "the boxes of a paragraph are painted alike in a frame that lays nothing out" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Drawn, .{ .seed = 1, .reads_both_ways = true, .breaks_inside = true }, .{});
    defer window.deinit();
    try window.frame();
    const first = try shownRecords(&window, testing.allocator);
    defer testing.allocator.free(first);
    window.invalidate();
    try window.frame();
    const second = try shownRecords(&window, testing.allocator);
    defer testing.allocator.free(second);
    try testing.expect(first.len > 40);
    try testing.expectEqualSlices(Shown, first, second);
}

fn declareAtomic(ui: *Ui, props: TestProps) void {
    ui.write("ab", .{});
    const atomic = ui.open(.{ .display = if (props.second == .bold) .inline_flex else .inline_block, .padding = .all(2), .background = blue });
    ui.write("cd", .{});
    ui.close(atomic);
    ui.write("ef", .{});
}

test "an inline-block and an inline-flex are atomic inlines that stand on the baseline of their text (css-display-3 §2.1, CSS 2.2 §10.8.1)" {
    for ([_]text.Font.Weight{ .regular, .bold }) |second| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareAtomic), .{ .width = 200, .second = second }, .{});
        defer window.deinit();
        try window.frame();
        const rects = rectsOf(&window);
        // The box is "cd" with a padding of 2: 20 by 20, its baseline 14
        // below its top, 2 below the strut's ascent of 12. The line is 20
        // high and its baseline 14 down, where "ab" and "cd" both stand.
        try testing.expectEqual(Rect{ .x = 16, .y = 0, .w = 20, .h = 20 }, rects[4]);
        try testing.expectEqual(Rect{ .x = 18, .y = 2, .w = 16, .h = 16 }, rects[5]);
        try testing.expectEqual(Rect{ .x = 0, .y = 2, .w = 16, .h = 16 }, rects[3]);
        try testing.expectEqual(Rect{ .x = 36, .y = 2, .w = 16, .h = 16 }, rects[6]);
        try testing.expectEqual(20, rects[1].h);
        // The box paints one quad, and "cd" paints its glyphs inside it.
        const glyphs = try glyphRects(&window, testing.allocator);
        defer testing.allocator.free(glyphs);
        try testing.expectEqual(6, glyphs.len);
        try testing.expectEqual(glyphs[0].y, glyphs[2].y);
        try testing.expectEqual(18, glyphs[2].x);
    }
}

fn declareFlexOrder(ui: *Ui, _: TestProps) void {
    ui.write("ab", .{});
    const flex = ui.open(.{ .display = .inline_flex, .direction = .row });
    const late = ui.open(.{ .order = 1 });
    ui.write("cd", .{});
    ui.close(late);
    const tall = ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 40 } });
    ui.close(tall);
    ui.close(flex);
}

test "an inline-flex stands on the baseline of its first item in order, whose bottom edge is one where it holds no line (css-flexbox-1 §8.5)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareFlexOrder), .{ .width = 200 }, .{});
    defer window.deinit();
    try window.frame();
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    try testing.expectEqual(4, glyphs.len);
    // "ab" stands on the bottom edge of the box 40 high, 12 above it, and
    // "cd" at the top of its item.
    try testing.expectEqual(28, glyphs[0].y);
    try testing.expectEqual(0, glyphs[2].y);
}

/// Declares a table of two rows on a line of text, whose first row is 20 high
/// and holds nothing, and whose second holds what `held` says.
fn declareEmptyRow(comptime held: []const u8) fn (ui: *Ui, _: TestProps) void {
    return struct {
        fn declare(ui: *Ui, _: TestProps) void {
            const table = ui.open(.{ .display = .inline_table, .padding = .{ .top = 3 } });
            for ([_]f32{ 20, 50 }, 0..) |height, r| {
                const row = ui.open(.{ .display = .table_row });
                const cell = ui.open(.{ .display = .table_cell, .width = .{ .fixed = 20 }, .height = .{ .fixed = height } });
                if (r == 1 and held.len != 0) ui.write(held, .{});
                ui.close(cell);
                if (r == 0) ui.close(ui.open(.{ .display = .table_cell, .row_span = 2 }));
                ui.close(row);
            }
            ui.close(table);
            ui.write("ab", .{});
        }
    }.declare;
}

test "an inline table stands on the bottom of its first row where that holds no line (css-align-3 §9.1)" {
    inline for (.{ "", "c" }) |held| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareEmptyRow(held)), .{ .width = 200 }, .{});
        defer window.deinit();
        try window.frame();
        const glyphs = try glyphRects(&window, testing.allocator);
        defer testing.allocator.free(glyphs);
        try testing.expectEqual(held.len + 2, glyphs.len);
        // The row ends 3 + 20 down, and the text starts 12 above its baseline.
        for (glyphs[held.len..]) |glyph| try testing.expectEqual(23 - 12, glyph.y);
    }
}

fn declareMargins(ui: *Ui, _: TestProps) void {
    for ([_]f32{ 10, 50 }) |width| {
        const part = ui.openParagraph(.{ .display = .inline_block, .width = .{ .fixed = width }, .margin = .{ .left = .{ .fixed = 46.625 } } }, .{});
        defer ui.closeParagraph(part);
        ui.write("a", .{});
    }
}

test "an inline block and its text round once, from where its margin puts it on the line (CSS 2.2 §10.3.9)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareMargins), .{ .width = 200 }, .{});
    defer window.deinit();
    try window.frame();
    // The second starts at 46.625 + 10 + 46.625.
    var starts: std.ArrayList(f32) = .empty;
    defer starts.deinit(testing.allocator);
    for (window.core.tapeOf(Core.root).nodes.items(.rect)) |rect| if (rect.w == 10 or rect.w == 50) try starts.append(testing.allocator, rect.x);
    // Each is a node with its text.
    try testing.expectEqualSlices(f32, &.{ 47, 47, 103, 103 }, starts.items);
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    try testing.expectEqual(2, glyphs.len);
    try testing.expectEqual(46, glyphs[0].x);
    try testing.expectEqual(103, glyphs[1].x);
}

fn declarePulled(ui: *Ui, _: TestProps) void {
    ui.write("ab", .{});
    const part = ui.openParagraph(.{ .display = .inline_block, .width = .{ .fixed = 10 }, .margin = .{ .left = .{ .fixed = -14 } } }, .{});
    ui.write("c", .{});
    ui.closeParagraph(part);
    ui.write("d", .{});
}

test "an inline block whose negative margin is wider than it stands left of its place, and pulls the text after it (CSS 2.2 §10.3.9)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declarePulled), .{ .width = 200 }, .{});
    defer window.deinit();
    try window.frame();
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    try testing.expectEqual(4, glyphs.len);
    // The box is 10 wide after a margin of -14, so it takes -4 on its line.
    try testing.expectEqual(16 - 14, glyphs[2].x);
    try testing.expectEqual(16 - 4, glyphs[3].x);
}

fn declareLeastChild(ui: *Ui, _: TestProps) void {
    const part = ui.open(.{ .display = .inline_block });
    const child = ui.open(.{ .display = .block, .min_width = .min_content });
    ui.close(ui.open(.{ .width = .{ .fixed = 20 }, .height = .{ .fixed = 10 } }));
    ui.close(child);
    ui.close(part);
    ui.write("a", .{});
}

test "an inline block whose child is held to its min-content width is as wide as its content (css-sizing-3 §5.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareLeastChild), .{}, .{});
    defer window.deinit();
    try window.frame();
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    try testing.expectEqual(1, glyphs.len);
    try testing.expectEqual(20, glyphs[0].x);
}

/// Two paragraphs of glyphs 7.5 wide in a block that reads from right to
/// left, one in the flow and one out of it.
const Turned = struct {
    pub const Props = struct {};

    pub fn render(_: *Turned, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .{ .fixed = 100 } });
        defer ui.close(root);
        ui.styleDirection(.right_to_left);
        ui.styleText(.{ .size = 15, .line_height = 16 });
        for ([_]style.Position{ .static, .absolute }) |position| {
            const p = ui.openParagraph(.{ .position = position }, .{});
            defer ui.closeParagraph(p);
            ui.write("abc", .{});
        }
    }
};

test "a text out of flow at its static position draws its glyphs where one in flow does (CSS 2.2 §10.3.7)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Turned, .{}, .{});
    defer window.deinit();
    try window.frame();
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    try testing.expectEqual(6, glyphs.len);
    for (glyphs[0..3], glyphs[3..]) |in_flow, out| try testing.expectEqual(in_flow.x, out.x);
}

fn declareSharedBaseline(ui: *Ui, _: TestProps) void {
    for ([_][2]f32{ .{ 20, 10 }, .{ 10, 20 } }) |sizes| {
        const flex = ui.open(.{ .display = .inline_flex, .direction = .row, .align_cross = .baseline });
        defer ui.close(flex);
        for (sizes) |size| {
            const item = ui.open(.{});
            defer ui.close(item);
            ui.write("a", .{ .size = size, .line_height = size });
        }
    }
}

test "an inline-flex whose items share a baseline between device pixels stands on it in any order of them (css-flexbox-1 §8.5)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareSharedBaseline), .{ .width = 200 }, .{});
    defer window.deinit();
    try window.frame();
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    try testing.expectEqual(4, glyphs.len);
    // The ascents are 15 and 7.5, so the small item starts at 7.5, which
    // its edge leaves for the device pixel below.
    try testing.expectEqual(glyphs[0].y, glyphs[3].y);
    try testing.expectEqual(glyphs[1].y, glyphs[2].y);
}

fn declareFlexColumns(ui: *Ui, props: TestProps) void {
    ui.write("ab", .{});
    const flex = ui.open(.{ .display = .inline_flex, .direction = .column, .height = .{ .fixed = 40 }, .wrap = if (props.second == .bold) .wrap_reverse else .wrap });
    for ([_]f32{ 30, 20, 20 }) |height| {
        const item = ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = height } });
        ui.close(item);
    }
    ui.close(flex);
}

test "an inline-flex column that wraps stands on the baseline of its line at the start, which wrap-reverse makes its last (css-flexbox-1 §8.5)" {
    for ([_]f32{ 30, 20 }, [_]text.Font.Weight{ .regular, .bold }) |bottom, second| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareFlexColumns), .{ .width = 200, .second = second }, .{});
        defer window.deinit();
        try window.frame();
        const glyphs = try glyphRects(&window, testing.allocator);
        defer testing.allocator.free(glyphs);
        // "ab" stands on the bottom edge of the item, 12 above it.
        try testing.expectEqual(bottom - 12, glyphs[0].y);
    }
}

fn declareInlineGrid(ui: *Ui, props: TestProps) void {
    const template = &@import("grid.zig").Template{ .columns = &.{ .{ .track = .auto }, .{ .track = .auto } }, .align_items = .start };
    ui.write("ab", .{});
    const grid = ui.open(.{ .display = .inline_flex, .grid = template, .scroll = if (props.second == .bold) .both else .none, .height = if (props.second == .bold) .{ .fixed = 25 } else .auto });
    defer ui.close(grid);
    for ([_]f32{ 20, 30, 40 }, 0..) |height, index| {
        ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = height }, .align_self = if (index == 1) .baseline else .auto }));
    }
}

test "an inline grid stands on the baseline that an item of its first row shares, and one that scrolls on none past its edges (css-grid-2 §10.7, css-align-3 §9.1)" {
    for ([_]f32{ 30, 25 }, [_]text.Font.Weight{ .regular, .bold }) |bottom, second| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareInlineGrid), .{ .width = 200, .second = second }, .{});
        defer window.deinit();
        try window.frame();
        const glyphs = try glyphRects(&window, testing.allocator);
        defer testing.allocator.free(glyphs);
        // "ab" stands on the bottom edge of the item, 12 above it.
        try testing.expectEqual(bottom - 12, glyphs[0].y);
    }
}

fn declareMarginGrid(ui: *Ui, _: TestProps) void {
    const template = &@import("grid.zig").Template{ .columns = &.{ .{ .track = .auto }, .{ .track = .auto } }, .align_items = .start };
    ui.write("ab", .{});
    const grid = ui.open(.{ .display = .inline_flex, .grid = template });
    defer ui.close(grid);
    ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 40 } }));
    ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 20 }, .align_self = .baseline, .margin = .{ .bottom = .auto } }));
}

test "an inline grid stands on the baseline of an item that an auto margin moves (css-grid-2 §10.7)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareMarginGrid), .{ .width = 200 }, .{});
    defer window.deinit();
    try window.frame();
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    // "ab" stands on the bottom edge of the item of 20, and not on that of
    // the first item, which is 40 high.
    try testing.expectEqual(20 - 12, glyphs[0].y);
}

/// Declares a text and a paragraph whose lines their `align-content` moves,
/// after a paragraph that holds one as an inline block and padding that is
/// a share.
const Aligned = struct {
    pub const Props = struct { is_positioned: bool = false };

    pub fn render(_: *Aligned, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .{ .fixed = 200 } });
        defer ui.close(root);
        ui.styleText(.{ .size = 16 });
        {
            const p = ui.openParagraph(.{}, .{});
            defer ui.closeParagraph(p);
            ui.write("ab", .{});
            const end = ui.openParagraph(.{ .display = .inline_block, .height = .{ .fixed = 56 }, .align_content = .end_auto }, .{});
            ui.write("cd", .{});
            ui.closeParagraph(end);
            const share = ui.openParagraph(.{ .display = .inline_block, .lengths = &.{ .padding = .{ .top = 0.1 } } }, .{});
            ui.write("ef", .{});
            ui.closeParagraph(share);
        }
        {
            const block = ui.open(.{ .display = .block, .height = .{ .fixed = 36 }, .align_content = .center_auto });
            defer ui.close(block);
            ui.write("gh", .{});
        }
        const p = ui.openParagraph(.{ .height = .{ .fixed = 36 }, .padding = .{ .top = 4 }, .align_content = .end_auto }, .{});
        defer ui.closeParagraph(p);
        ui.write("ij", .{});
        if (props.is_positioned) ui.close(ui.open(.{ .position = .absolute, .width = .{ .fixed = 5 }, .height = .{ .fixed = 5 } }));
    }
};

test "align-content moves the lines of a text, of a paragraph and of an inline block, whose baseline goes with them (css-align-3 §5.1.1)" {
    for ([_]bool{ false, true }) |is_positioned| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Aligned, .{ .is_positioned = is_positioned }, .{});
        defer window.deinit();
        for (0..2) |_| {
            try window.frame();
            const glyphs = try glyphRects(&window, testing.allocator);
            defer testing.allocator.free(glyphs);
            // A line is 16 high. The share is a tenth of 200, and the line
            // of the first paragraph is as high as the box of 56.
            for ([_]f32{ 40, 40, 40, 66, 112 }, 0..) |y, i| try testing.expectEqual(y, glyphs[i * 2].y);
            window.invalidate();
        }
    }
}

fn declareNestedAtomic(ui: *Ui, _: TestProps) void {
    ui.write("ab", .{});
    const inner = ui.openParagraph(.{ .display = .inline_block }, .{});
    const atomic = ui.open(.{ .display = .inline_block, .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 }, .background = blue });
    ui.close(atomic);
    ui.closeParagraph(inner);
}

test "an atomic inline inside a paragraph inside another takes its size on the outer paragraph's line, whose content holds it (css-display-3 §2.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareNestedAtomic), .{ .width = 200 }, .{});
    defer window.deinit();
    try window.frame();
    // The inner paragraph is an inline block, an atomic inline of the
    // outer one, and the atomic inline on its line stands after "ab" at
    // its size.
    const rects = rectsOf(&window);
    // The line of the inner one holds the box on its baseline, above the
    // strut's descent of 4 (CSS 2.2 §10.8.1).
    try testing.expectEqual(Rect{ .x = 16, .y = 0, .w = 20, .h = 24 }, rects[4]);
    try testing.expectEqual(Rect{ .x = 16, .y = 0, .w = 20, .h = 20 }, rects[6]);
}

fn declareInlineBlockLines(ui: *Ui, props: TestProps) void {
    ui.write("ab", .{});
    const block = ui.openParagraph(.{ .display = .inline_block, .width = if (props.icon_size == 0) .{ .fit = .{} } else .{ .fixed = 40 }, .background = blue }, .{});
    if (props.second == .bold) ui.styleText(.{ .line_height = 24 });
    ui.write(if (props.middle) |middle| middle.* else "cd ef gh", .{});
    ui.closeParagraph(block);
    ui.write("ij", .{});
}

test "an inline block that holds text breaks its own lines, and stands on the baseline of its last line (CSS 2.2 §9.2.4, §10.8.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareInlineBlockLines), .{ .width = 200 }, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    // The box is 40 wide, which holds "cd ef" and then "gh", on two lines
    // of 16. Its last baseline is 28 down, where "ab" and "ij" stand.
    try testing.expectEqual(Rect{ .x = 16, .y = 0, .w = 40, .h = 32 }, rects[4]);
    try testing.expectEqual(Rect{ .x = 0, .y = 16, .w = 16, .h = 16 }, rects[3]);
    try testing.expectEqual(Rect{ .x = 56, .y = 16, .w = 16, .h = 16 }, rects[7]);
    try testing.expectEqual(32, rects[1].h);
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    try testing.expectEqual(10, glyphs.len);
    // "cd ef" on the box's first line, "gh" on its second, beside "ab".
    try testing.expectEqual(Rect{ .x = 16, .y = 0, .w = 8, .h = 12 }, glyphs[2]);
    try testing.expectEqual(Rect{ .x = 48, .y = 0, .w = 8, .h = 12 }, glyphs[5]);
    try testing.expectEqual(Rect{ .x = 16, .y = 16, .w = 8, .h = 12 }, glyphs[6]);
    try testing.expectEqual(glyphs[0].y, glyphs[6].y);
}

test "an inline block's own line height sets the height of its lines (CSS 2.2 §10.8.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareInlineBlockLines), .{ .width = 200, .second = .bold }, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    // Two lines of 24. The last baseline is 4 of leading and 12 of ascent
    // below the second line's top, 40 down.
    try testing.expectEqual(Rect{ .x = 16, .y = 0, .w = 40, .h = 48 }, rects[4]);
    try testing.expectEqual(Rect{ .x = 0, .y = 28, .w = 16, .h = 16 }, rects[3]);
    try testing.expectEqual(48, rects[1].h);
}

test "an inline block breaks a line at a preserved line feed (css-text-3 §4.1.2)" {
    const broken: []const u8 = "cd\nef";
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareInlineBlockLines), .{ .width = 200, .middle = &broken }, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    try testing.expectEqual(Rect{ .x = 16, .y = 0, .w = 40, .h = 32 }, rects[4]);
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    try testing.expectEqual(8, glyphs.len);
    try testing.expectEqual(Rect{ .x = 16, .y = 0, .w = 8, .h = 12 }, glyphs[2]);
    try testing.expectEqual(Rect{ .x = 16, .y = 16, .w = 8, .h = 12 }, glyphs[4]);
}

test "an inline block with no width shrinks to fit its paragraph's width, and no further than its longest word (CSS 2.2 §10.3.9)" {
    // In 200 it is as wide as its text, 64, on one line.
    var wide: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareInlineBlockLines), .{ .width = 200, .icon_size = 0 }, .{});
    defer wide.deinit();
    try wide.frame();
    try testing.expectEqual(Rect{ .x = 16, .y = 0, .w = 64, .h = 16 }, rectsOf(&wide)[4]);
    // In 48 it takes the 48, which holds "cd ef", on a line of its own
    // after "ab", and "gh" goes to its second line.
    var narrow: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareInlineBlockLines), .{ .width = 48, .icon_size = 0 }, .{});
    defer narrow.deinit();
    try narrow.frame();
    try testing.expectEqual(Rect{ .x = 0, .y = 16, .w = 48, .h = 32 }, rectsOf(&narrow)[4]);
    // In 8 it is as wide as "cd", its longest word.
    var least: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareInlineBlockLines), .{ .width = 8, .icon_size = 0 }, .{});
    defer least.deinit();
    try least.frame();
    try testing.expectEqual(16, rectsOf(&least)[4].w);
    try testing.expectEqual(48, rectsOf(&least)[4].h);
}

fn declareDeepInlineBlocks(ui: *Ui, _: TestProps) void {
    ui.write("ab", .{});
    const outer = ui.openParagraph(.{ .display = .inline_block, .padding = .all(2), .background = blue }, .{});
    ui.write("cd", .{});
    const inner = ui.openParagraph(.{ .display = .inline_block, .width = .{ .fixed = 16 }, .background = red }, .{});
    ui.write("ef gh", .{});
    ui.closeParagraph(inner);
    ui.closeParagraph(outer);
}

test "an inline block inside an inline block lays out its own lines, each a block container of its own (CSS 2.2 §9.2.4)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareDeepInlineBlocks), .{ .width = 200 }, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    // The inner box is 16 wide and two lines high, the outer one "cd" and
    // the inner box with a padding of 2, and all three texts stand on the
    // baseline of the inner box's last line.
    try testing.expectEqual(Rect{ .x = 34, .y = 2, .w = 16, .h = 32 }, rects[7]);
    try testing.expectEqual(Rect{ .x = 16, .y = 0, .w = 36, .h = 36 }, rects[4]);
    try testing.expectEqual(Rect{ .x = 18, .y = 18, .w = 16, .h = 16 }, rects[6]);
    try testing.expectEqual(Rect{ .x = 0, .y = 18, .w = 16, .h = 16 }, rects[3]);
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    try testing.expectEqual(8, glyphs.len);
    try testing.expectEqual(Rect{ .x = 34, .y = 2, .w = 8, .h = 12 }, glyphs[4]);
    try testing.expectEqual(Rect{ .x = 34, .y = 18, .w = 8, .h = 12 }, glyphs[6]);
}

fn declareFloatLines(ui: *Ui, _: TestProps) void {
    const floated = ui.openParagraph(.{ .float = .left, .width = .{ .fixed = 24 }, .background = blue }, .{});
    ui.write("ab cd", .{});
    ui.closeParagraph(floated);
    ui.write("ef gh ij kl", .{});
}

test "a float among a paragraph's runs that holds text lays out its own lines, and the paragraph's lines go beside it (CSS 2.2 §9.5)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareFloatLines), .{ .width = 80 }, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    // The float is 24 wide and holds "ab" and "cd" on two lines. Beside it
    // the lines are 56 wide, which hold "ef gh" and "ij kl".
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 24, .h = 32 }, rects[3]);
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    try testing.expectEqual(12, glyphs.len);
    var lefts: [12]f32 = undefined;
    var tops: [12]f32 = undefined;
    for (glyphs, &lefts, &tops) |glyph, *left, *top| {
        left.* = glyph.x;
        top.* = glyph.y;
    }
    std.mem.sort(f32, &lefts, {}, std.sort.asc(f32));
    try testing.expectEqualSlices(f32, &.{ 0, 0, 8, 8, 24, 24, 32, 32, 48, 48, 56, 56 }, &lefts);
    std.mem.sort(f32, &tops, {}, std.sort.asc(f32));
    try testing.expectEqualSlices(f32, &.{ 0, 0, 0, 0, 0, 0, 16, 16, 16, 16, 16, 16 }, &tops);
}

/// Paragraphs side by side, one with a float, an atomic inline and an inline
/// box after them, and an inline box in the last and a box in none.
const ParagraphsAround = struct {
    pub const Props = struct {};

    pub fn render(_: *ParagraphsAround, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .display = .block });
        defer ui.close(root);
        for (0..3) |i| {
            const whole = ui.openParagraph(.{ .display = .block }, .{});
            defer ui.closeParagraph(whole);
            ui.write("ab", .{});
            if (i != 1) continue;
            for (0..3) |_| for ([_]style.Box{ .{ .float = .left }, .{ .display = .inline_block } }) |inner| {
                const part = ui.openParagraph(inner, .{});
                defer ui.closeParagraph(part);
                span(ui);
            };
            span(ui);
        }
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 4 } }));
        const last = ui.openParagraph(.{ .display = .block }, .{});
        defer ui.closeParagraph(last);
        span(ui);
    }

    fn span(ui: *Ui) void {
        const inlined = ui.open(.{ .display = .@"inline", .background = blue });
        defer ui.close(inlined);
        ui.write("cd", .{});
    }
};

test "an inline box has the fragments of the nearest paragraph around it, whatever paragraphs ended before it" {
    var window: TestWindow = try .init(testing.allocator, testing.io, ParagraphsAround, .{}, .{});
    defer window.deinit();
    try window.frame();
    const tape = window.core.tapeOf(Core.root);
    const paragraphs = tape.paragraphScratch().?;
    var found: usize = 0;
    for (tape.nodes.items(.parent), tape.nodes.items(.paint), 0..) |parent, paint, n| {
        const fragments = paragraphs.fragmentsOf(tape, @intCast(n));
        if (paint.background.a == 0) {
            try testing.expectEqual(null, fragments);
            continue;
        }
        try testing.expectEqual(parent, fragments.?.paragraph);
        found += 1;
    }
    try testing.expectEqual(8, found);
}

fn declareBlocksInInlineBlock(ui: *Ui, _: TestProps) void {
    ui.write("ab", .{});
    const block = ui.open(.{ .display = .inline_block, .width = .{ .fixed = 40 }, .background = blue });
    ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 }, .margin = .{ .bottom = .{ .fixed = 6 } } }));
    ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 10 }, .margin = .{ .top = .{ .fixed = 4 } } }));
    ui.close(block);
}

test "the children of an inline block stack as the blocks of its own block formatting context (CSS 2.2 §9.4.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareBlocksInInlineBlock), .{ .width = 200 }, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    // Each child is as wide as the box, and the margins between the two,
    // 6 and 4, collapse to 6, so the box is 26 high.
    try testing.expectEqual(Rect{ .x = 16, .y = 0, .w = 40, .h = 26 }, rects[4]);
    try testing.expectEqual(Rect{ .x = 16, .y = 0, .w = 40, .h = 10 }, rects[5]);
    try testing.expectEqual(Rect{ .x = 16, .y = 16, .w = 40, .h = 10 }, rects[6]);
}

fn declareOutOfFlow(ui: *Ui, _: TestProps) void {
    ui.write("ab", .{});
    const placed = ui.openParagraph(.{ .position = .absolute, .inset = &.{ .top = .{ .fixed = 40 }, .left = .{ .fixed = 8 } }, .width = .{ .fixed = 16 }, .background = blue }, .{});
    ui.write("cd ef", .{});
    ui.closeParagraph(placed);
    ui.write("gh", .{});
}

test "a box out of flow among a paragraph's runs takes no room on its lines, and lays out its own (CSS 2.2 §9.6, §10.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareOutOfFlow), .{ .width = 200 }, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    // "gh" follows "ab" on the line, which is 16 high, and the box stands
    // where its insets put it, 16 wide, with "cd" and "ef" on two lines.
    try testing.expectEqual(Rect{ .x = 16, .y = 0, .w = 16, .h = 16 }, rects[7]);
    try testing.expectEqual(16, rects[1].h);
    try testing.expectEqual(Rect{ .x = 8, .y = 40, .w = 16, .h = 32 }, rects[4]);
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    try testing.expectEqual(8, glyphs.len);
    try testing.expectEqual(Rect{ .x = 16, .y = 0, .w = 8, .h = 12 }, glyphs[2]);
    try testing.expectEqual(Rect{ .x = 8, .y = 40, .w = 8, .h = 12 }, glyphs[4]);
    try testing.expectEqual(Rect{ .x = 8, .y = 56, .w = 8, .h = 12 }, glyphs[6]);
}

fn declareTallOutOfFlow(ui: *Ui, props: TestProps) void {
    ui.write("ab", .{});
    const placed = ui.openParagraph(.{ .position = .absolute, .inset = &.{ .top = .{ .fixed = 40 } } }, .{});
    ui.styleText(.{ .size = 40 });
    ui.write("cd", .{});
    ui.closeParagraph(placed);
    if (props.icon_size != 0) ui.write("gh", .{});
}

test "a box out of flow leaves the height of the line it is on alone, in the line and at its end (CSS 2.2 §9.6)" {
    for ([_]f32{ 0, 10 }) |icon_size| {
        var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareTallOutOfFlow), .{ .width = 200, .icon_size = icon_size }, .{});
        defer window.deinit();
        try window.frame();
        try testing.expectEqual(16, rectsOf(&window)[1].h);
    }
}

fn declareAtomicsInOut(ui: *Ui, _: TestProps) void {
    ui.write("ab", .{});
    const placed = ui.openParagraph(.{ .position = .absolute, .inset = &.{ .top = .{ .fixed = 40 }, .left = .{ .fixed = 8 } }, .width = .{ .fixed = 80 } }, .{});
    for ([_]f32{ 8, 16, 24 }) |width| ui.close(ui.open(.{ .display = .inline_block, .width = .{ .fixed = width }, .height = .{ .fixed = 8 }, .background = blue }));
    ui.closeParagraph(placed);
}

test "each atomic inline of a box out of flow is sized, whatever its place in the box (CSS 2.2 §9.2.4)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareAtomicsInOut), .{ .width = 200 }, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    // The third is the fifth element of the box, as the box is of the page.
    try testing.expectEqual(Rect{ .x = 8, .y = 44, .w = 8, .h = 8 }, rects[6]);
    try testing.expectEqual(Rect{ .x = 16, .y = 44, .w = 16, .h = 8 }, rects[7]);
    try testing.expectEqual(Rect{ .x = 32, .y = 44, .w = 24, .h = 8 }, rects[8]);
}

fn declareEmptyEnd(ui: *Ui, _: TestProps) void {
    const around = ui.open(.{ .background = blue });
    ui.write("a\n", .{});
    const inner = ui.open(.{});
    ui.write("\n", .{});
    ui.close(inner);
    ui.close(around);
}

/// Boxes 10 before their content and 6 after it: one that a forced break
/// starts, one that starts with the space a line ends at, inside another, and
/// one that a break starts in text from right to left.
fn declareStartsAtBreak(ui: *Ui, _: TestProps) void {
    const edges: style.Box = .{ .padding = .{ .left = 10, .right = 6 }, .background = blue };
    ui.write("a ", .{});
    const forced = ui.open(edges);
    ui.write("\nbb", .{});
    ui.close(forced);
    ui.write("\n", .{});
    const around = ui.open(.{ .background = red });
    ui.write("cc", .{});
    const soft = ui.open(edges);
    ui.write(" dddddd", .{});
    ui.close(soft);
    ui.close(around);
    ui.write("\ne", .{});
    const turned = ui.open(.{ .padding = .{ .left = 6, .right = 10 }, .background = blue });
    ui.styleDirection(.right_to_left);
    ui.write("\n\u{5d0}\u{5d1}", .{});
    ui.close(turned);
}

test "the start edge of an inline box stays on the line that a break right after it ends (css-break-3 §5.4)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareStartsAtBreak), .{ .width = 60 }, .{});
    defer window.deinit();
    try window.frame();
    const kept = &window.core.views.items(.tape)[0].paragraphScratch().?.kept.items[0];
    // The space before the box, or in it, goes at the end of the line.
    var widths: [6]f32 = undefined;
    for (kept.lines.lines.items, &widths) |line, *width| width.* = line.width;
    try testing.expectEqualSlices(f32, &.{ 18, 22, 26, 54, 18, 22 }, &widths);
    const expected = [_]struct { u32, Rect, [2]bool }{
        .{ 1, .{ .x = 8, .y = 0, .w = 10, .h = 16 }, .{ true, false } },
        .{ 1, .{ .x = 0, .y = 16, .w = 22, .h = 16 }, .{ false, true } },
        .{ 2, .{ .x = 0, .y = 32, .w = 26, .h = 16 }, .{ true, false } },
        .{ 3, .{ .x = 16, .y = 32, .w = 10, .h = 16 }, .{ true, false } },
        .{ 2, .{ .x = 0, .y = 48, .w = 54, .h = 16 }, .{ false, true } },
        .{ 3, .{ .x = 0, .y = 48, .w = 54, .h = 16 }, .{ false, true } },
        .{ 4, .{ .x = 8, .y = 64, .w = 10, .h = 16 }, .{ false, true } },
        .{ 4, .{ .x = 0, .y = 80, .w = 22, .h = 16 }, .{ true, false } },
    };
    try testing.expectEqual(expected.len, kept.lines.fragments.items.len);
    for (expected, kept.lines.fragments.items) |want, fragment| {
        try testing.expectEqual(want, .{ fragment.box, fragment.rect, [2]bool{ fragment.has_left, fragment.has_right } });
    }
}

test "a tab that starts at a stop goes to the next one, though rounding left it just short" {
    const tab: Tab = .{ .glyph = 0, .interval = 6.4, .least = 8 };
    try std.testing.expectApproxEqAbs(12.8, tab.advanceFrom(0), 0.001);
    try std.testing.expectApproxEqAbs(12.8, tab.advanceFrom(12.8), 0.001);
    try std.testing.expectApproxEqAbs(12.8, tab.advanceFrom(12.7999), 0.001);
    try std.testing.expectApproxEqAbs(12.4, tab.advanceFrom(6.8), 0.001);
}

test "an inline box that ends in a forced break stands on the line the break ends" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareEmptyEnd), .{ .width = 200 }, .{});
    defer window.deinit();
    try window.frame();
    const paragraphs = window.core.views.items(.tape)[0].paragraphScratch().?;
    const lines = paragraphs.kept.items[0].lines;
    try testing.expectEqual(3, lines.lines.items.len);
    const fragments = lines.fragments.items;
    for (fragments[fragments.len - 2 ..], [_]u32{ 1, 2 }) |fragment, box| {
        try testing.expectEqual(box, fragment.box);
        try testing.expectEqual(Rect{ .x = 0, .y = 16, .w = 0, .h = 16 }, fragment.rect);
    }
}

fn declareStaticOuts(ui: *Ui, _: TestProps) void {
    ui.write("ab cd ef gh", .{});
    ui.close(ui.open(.{ .position = .absolute, .width = .{ .fixed = 4 }, .height = .{ .fixed = 4 }, .background = blue }));
    ui.write(" ij", .{});
    ui.close(ui.open(.{ .display = .block, .position = .absolute, .width = .{ .fixed = 4 }, .height = .{ .fixed = 4 }, .background = red }));
    ui.write("kl", .{});
}

test "a box out of flow with no insets stands where its paragraph's lines would have put it (CSS 2.2 §10.3.7, §10.6.4)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareStaticOuts), .{ .width = 80 }, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    // The second line is "gh ij kl". The first box is inline-level and
    // stands after "gh", at the top of that line. The second is
    // block-level and comes after " ij", so it would start a line of its
    // own below.
    try testing.expectEqual(Rect{ .x = 16, .y = 16, .w = 4, .h = 4 }, rects[4]);
    try testing.expectEqual(Rect{ .x = 0, .y = 32, .w = 4, .h = 4 }, rects[6]);
}

fn declareTrailingOuts(ui: *Ui, _: TestProps) void {
    ui.write("ab cd", .{});
    ui.close(ui.open(.{ .position = .absolute, .width = .{ .fixed = 4 }, .height = .{ .fixed = 4 }, .background = blue }));
    ui.close(ui.open(.{ .display = .block, .position = .absolute, .width = .{ .fixed = 4 }, .height = .{ .fixed = 4 }, .background = red }));
    ui.close(ui.open(.{ .position = .absolute, .width = .{ .fixed = 4 }, .height = .{ .fixed = 4 }, .grid = comptime &.{ .columns = &.{.{ .track = .fixed(4) }} } }));
}

fn declareLoneOut(ui: *Ui, _: TestProps) void {
    const span = ui.open(.{ .position = .relative });
    ui.close(ui.open(.{ .display = .block, .position = .absolute, .width = .{ .fixed = 4 }, .height = .{ .fixed = 4 }, .background = red }));
    ui.close(span);
}

test "a box out of flow after a paragraph's last glyph stands at the end of its last line (CSS 2.2 §10.3.7, §10.6.4)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareTrailingOuts), .{ .width = 200 }, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    // The inline-level box stands after "ab cd" at the top of its line,
    // and the block-level one would start a line below it.
    try testing.expectEqual(Rect{ .x = 40, .y = 0, .w = 4, .h = 4 }, rects[4]);
    try testing.expectEqual(Rect{ .x = 0, .y = 16, .w = 4, .h = 4 }, rects[5]);
    // A grid container is block-level under zui's default `display` too.
    try testing.expectEqual(Rect{ .x = 0, .y = 16, .w = 4, .h = 4 }, rects[6]);

    // A block-level box with nothing before it on its line stands at the
    // line's top, though the line has a height.
    var lone: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareLoneOut), .{ .width = 200 }, .{});
    defer lone.deinit();
    try lone.frame();
    try testing.expectEqual(0, rectsOf(&lone)[4].y);
}

/// A paragraph that a sheet clamps to two lines of three, with a box out
/// of flow in an inline box on its second line and one in an inline box on
/// its third, each placed against the inline box around it.
const ClampedOuts = struct {
    pub const Props = struct {};

    pub fn render(_: *ClampedOuts, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill });
        defer ui.close(page);
        const p = ui.openParagraph(.{ .classes = comptime &.{.fromName("clamp")} }, .{});
        defer ui.closeParagraph(p);
        ui.write("ab cd ", .{});
        inline for (.{ .{ "ef", blue }, .{ "kl", red } }) |each| {
            const span = ui.open(.{ .position = .relative });
            ui.write(each[0], .{});
            ui.close(ui.open(.{ .position = .absolute, .inset = &.{ .top = .{ .fixed = 0 }, .left = .{ .fixed = 0 } }, .width = .{ .fixed = 4 }, .height = .{ .fixed = 4 }, .background = each[1] }));
            ui.close(span);
            ui.write(" gh ij ", .{});
        }
    }
};

test "a clamp hides a box out of flow whose containing block is on a line it cut (css-overflow-4 §5)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, ClampedOuts, .{}, .{ .size = .{ .w = 400, .h = 400 }, .sheet =
        \\.clamp { font-size: 16px; width: 48px; line-clamp: 2 }
    });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var shown: u32 = 0;
    for (records) |record| {
        if (record.kind != .quad) continue;
        // The box on the third line would stand at the paragraph's corner.
        try testing.expect(!std.meta.eql(record.color, red));
        if (std.meta.eql(record.color, blue)) {
            try testing.expectEqual(Rect{ .x = 0, .y = 16, .w = 4, .h = 4 }, record.rect);
            shown += 1;
        }
    }
    try testing.expectEqual(1, shown);
}

/// A paragraph that a sheet clamps to two lines, with an inline block that
/// holds text on its third.
const ClampedAtomic = struct {
    pub const Props = struct {};

    pub fn render(_: *ClampedAtomic, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill });
        defer ui.close(page);
        const p = ui.openParagraph(.{ .classes = comptime &.{.fromName("clamp")} }, .{});
        defer ui.closeParagraph(p);
        ui.write("ab cd ef gh ij kl ", .{});
        const block = ui.openParagraph(.{ .display = .inline_block, .background = blue }, .{});
        ui.write("mn", .{});
        ui.closeParagraph(block);
    }
};

test "a clamp hides an atomic inline on a line it cut, with the text inside it (css-overflow-4 §5)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, ClampedAtomic, .{}, .{ .size = .{ .w = 400, .h = 400 }, .sheet =
        \\.clamp { font-size: 16px; width: 48px; line-clamp: 2 }
    });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    for (records) |record| {
        // The lines are "ab cd", "ef gh" and "ij kl" with the box, and the
        // box's own text would stand at the paragraph's corner.
        if (record.kind == .quad) try testing.expect(!std.meta.eql(record.color, blue));
        if (record.kind == .glyph) try testing.expect(record.rect.y < 32);
    }
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    // Four glyphs on the first line, and four and an ellipsis on the second.
    try testing.expectEqual(9, glyphs.len);
}

/// A paragraph that a sheet clamps to two lines, with a tall float on its
/// first line.
const ClampedFloat = struct {
    pub const Props = struct {};

    pub fn render(_: *ClampedFloat, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .display = .block, .width = .fill });
        defer ui.close(page);
        const p = ui.openParagraph(.{ .display = .block, .classes = comptime &.{.fromName("clamp")} }, .{});
        defer ui.closeParagraph(p);
        ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = 200 }, .float = .left }));
        ui.write("ab cd ef gh ij kl", .{});
    }
};

test "a float on the lines of a clamped paragraph makes it no taller (css-overflow-4 §5)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, ClampedFloat, .{}, .{ .size = .{ .w = 400, .h = 400 }, .sheet =
        \\.clamp { font-size: 16px; width: 58px; line-clamp: 2 }
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(32, window.core.tapeOf(Core.root).nodes.items(.rect)[1].h);
}

fn declareClipped(ui: *Ui, props: TestProps) void {
    ui.write("ab", .{});
    const block = ui.openParagraph(.{ .display = .inline_block, .clip = props.second == .bold, .padding = .all(2), .background = blue }, .{});
    ui.write("cd", .{});
    ui.closeParagraph(block);
}

test "an inline block that clips what it holds stands on its bottom margin edge (CSS 2.2 §10.8.1)" {
    var shown: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareClipped), .{ .width = 200 }, .{});
    defer shown.deinit();
    try shown.frame();
    // The box that shows what overflows stands on the baseline of "cd",
    // 2 below where "ab" starts.
    try testing.expectEqual(Rect{ .x = 16, .y = 0, .w = 20, .h = 20 }, rectsOf(&shown)[4]);
    try testing.expectEqual(Rect{ .x = 0, .y = 2, .w = 16, .h = 16 }, rectsOf(&shown)[3]);
    var clipped: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareClipped), .{ .width = 200, .second = .bold }, .{});
    defer clipped.deinit();
    try clipped.frame();
    // The one that clips has its bottom edge, 20 down, on the baseline of
    // "ab", which is 12 below that text's top.
    try testing.expectEqual(Rect{ .x = 16, .y = 0, .w = 20, .h = 20 }, rectsOf(&clipped)[4]);
    try testing.expectEqual(Rect{ .x = 0, .y = 8, .w = 16, .h = 16 }, rectsOf(&clipped)[3]);
}

fn declareHalfPixelBlocks(ui: *Ui, _: TestProps) void {
    inline for (0..2) |_| {
        ui.close(ui.open(.{ .display = .inline_block, .width = .{ .fixed = 20.5 }, .height = .{ .fixed = 10 }, .background = blue }));
    }
}

test "two inline blocks whose widths end between device pixels fill a line as wide as both (CSS 2.2 §10.3.9)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareHalfPixelBlocks), .{ .width = 41 }, .{});
    defer window.deinit();
    try window.frame();
    // Each box is 20.5 wide, and the second starts where the first ends.
    // Boxes of 21 would not fit the line of 41, and the second would
    // stand on a line of its own.
    const rects = rectsOf(&window);
    try testing.expectEqual(rects[rects.len - 2].y, rects[rects.len - 1].y);
    try testing.expectEqual(21, rects[rects.len - 1].x);
    try testing.expectEqual(20, rects[rects.len - 1].w);
    try testing.expectEqual(21, rects[rects.len - 2].w);
}

fn declareBlocksBetweenRows(ui: *Ui, _: TestProps) void {
    inline for (0..3) |_| {
        ui.close(ui.open(.{ .display = .inline_block, .width = .{ .fixed = 20 }, .height = .{ .fixed = 19.25 }, .background = blue }));
    }
}

test "an inline block whose height ends between device pixels makes a line as high, and each of its edges rounds (CSS 2.2 §10.8.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareBlocksBetweenRows), .{ .width = 20 }, .{});
    defer window.deinit();
    try window.frame();
    // A line is 19.25 and the 4 of its text below the baseline.
    const rects = rectsOf(&window);
    for (rects[rects.len - 3 ..], [_]f32{ 0, 23, 47 }, [_]f32{ 19, 20, 19 }) |rect, y, h| {
        try testing.expectEqual(y, rect.y);
        try testing.expectEqual(h, rect.h);
    }
}

fn declareBetweenPixels(ui: *Ui, _: TestProps) void {
    ui.styleText(.{ .size = 15.5 });
    ui.write("abc", .{});
    const block = ui.openParagraph(.{ .display = .inline_block, .background = blue }, .{});
    ui.write("de", .{});
    ui.closeParagraph(block);
    ui.write("f", .{});
}

fn declareFlexBetweenPixels(ui: *Ui, _: TestProps) void {
    ui.styleText(.{ .size = 15.5 });
    ui.write("abc", .{});
    const flex = ui.open(.{ .display = .inline_flex, .background = blue });
    const item = ui.openParagraph(.{}, .{});
    ui.write("de", .{});
    ui.closeParagraph(item);
    ui.close(flex);
    ui.write("f", .{});
}

test "an atomic inline that shrinks to fit the one paragraph inside it is as wide as its lines (CSS 2.2 §10.3.9)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareFlexBetweenPixels), .{ .width = 200 }, .{});
    defer window.deinit();
    try window.frame();
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    try testing.expectEqual(6, glyphs.len);
    // The box starts at 23.25 and its text is 15.5 wide, so "f" starts at
    // 38.75. After a box of 16 it would start at 39.25.
    try testing.expectEqual(38, glyphs[5].x);
}

fn declareClippedInside(ui: *Ui, _: TestProps) void {
    ui.write("ab", .{});
    const block = ui.open(.{ .display = .inline_block });
    const inner = ui.openParagraph(.{ .display = .block, .clip = true, .margin = .{ .bottom = .{ .fixed = 4 } } }, .{});
    ui.write("cd", .{});
    ui.closeParagraph(inner);
    ui.close(block);
}

test "an inline block stands on the bottom margin edge of the block that clips inside it (css-align-3 §9.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareClippedInside), .{ .width = 200 }, .{});
    defer window.deinit();
    try window.frame();
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    try testing.expectEqual(4, glyphs.len);
    // The block is 16 high over a margin of 4, so the line's baseline is
    // 20 below the inline block's top, and "ab" stands 12 above that. On
    // the baseline of "cd" it would stand at the top, beside it.
    try testing.expectEqual(8, glyphs[0].y);
    try testing.expectEqual(0, glyphs[2].y);
}

fn declareOutBetweenPixels(ui: *Ui, _: TestProps) void {
    ui.styleText(.{ .size = 15.5 });
    ui.write("abc", .{});
    const block = ui.open(.{ .display = .inline_block, .width = .{ .fixed = 40 }, .height = .{ .fixed = 20 }, .background = blue });
    const out = ui.openParagraph(.{ .position = .absolute }, .{});
    ui.write("de", .{});
    ui.closeParagraph(out);
    ui.close(block);
}

test "a box out of flow at its static position in an inline block between two device pixels draws its text from there (CSS 2.2 §10.3.7)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareOutBetweenPixels), .{ .width = 200 }, .{});
    defer window.deinit();
    try window.frame();
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    try testing.expectEqual(5, glyphs.len);
    // The inline block starts after "abc" at 23.25, and the box out of
    // flow would stand at its corner, so its pens stand at 23.25 and 31.
    // From the pixel the block's rectangle is on, 23, the second would
    // stand at 30.75.
    try testing.expectEqual(23, glyphs[3].x);
    try testing.expectEqual(31, glyphs[4].x);
}

/// A paragraph whose second text is in an inline block, or out of flow while
/// `is_out`.
const Leaving = struct {
    pub const Props = struct { is_out: *const bool };

    pub fn render(_: *Leaving, ui: *Ui, props: Props) !void {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 200 } }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 15.5 });
        ui.write("abc", .{});
        const block = ui.openParagraph(.{ .display = .inline_block, .position = if (props.is_out.*) .absolute else .static }, .{});
        defer ui.closeParagraph(block);
        ui.write("def", .{});
    }
};

test "a box that leaves a line for its static position draws its text as one that never was on it (CSS 2.2 §10.3.7)" {
    var is_out = false;
    var window: TestWindow = try .init(testing.allocator, testing.io, Leaving, .{ .is_out = &is_out }, .{});
    defer window.deinit();
    try window.frame();
    is_out = true;
    window.invalidate();
    try window.frame();
    var renewed: TestWindow = try .init(testing.allocator, testing.io, Leaving, .{ .is_out = &is_out }, .{});
    defer renewed.deinit();
    try renewed.frame();
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    const expected = try glyphRects(&renewed, testing.allocator);
    defer testing.allocator.free(expected);
    try testing.expectEqualSlices(Rect, expected, glyphs);
}

test "an inline block that starts between two device pixels draws its text from there, and the line goes on from its exact width (CSS 2.2 §10.3.9)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareBetweenPixels), .{ .width = 200 }, .{});
    defer window.deinit();
    try window.frame();
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    try testing.expectEqual(6, glyphs.len);
    // At 15.5 pixels a glyph advances 7.75. The box starts after "abc" at
    // 23.25, so its pens stand at 23.25 and 31, and "f" starts where the
    // box ends, at 38.75. From a box put on pixel 23 the second pen would
    // stand at 30.75, and after a box 16 wide "f" would start at 39.25.
    try testing.expectEqual(23, glyphs[3].x);
    try testing.expectEqual(31, glyphs[4].x);
    try testing.expectEqual(38, glyphs[5].x);
}

fn declarePlainBetweenPixels(ui: *Ui, _: TestProps) void {
    ui.styleText(.{ .size = 15.5 });
    ui.write("abc", .{});
    const block = ui.open(.{ .display = .inline_block });
    ui.write("de", .{});
    ui.close(block);
    ui.write("f", .{});
}

test "a text that is no paragraph draws from where its inline block starts, between two device pixels, in each layout (CSS 2.2 §10.3.9)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declarePlainBetweenPixels), .{ .width = 200 }, .{});
    defer window.deinit();
    for (0..3) |_| {
        window.invalidate();
        try window.frame();
        const glyphs = try glyphRects(&window, testing.allocator);
        defer testing.allocator.free(glyphs);
        try testing.expectEqual(6, glyphs.len);
        // From a box put on pixel 23 the second pen would stand at 30.75.
        try testing.expectEqual(23, glyphs[3].x);
        try testing.expectEqual(31, glyphs[4].x);
        try testing.expectEqual(38, glyphs[5].x);
    }
}

/// A paragraph whose padding ends between two device pixels.
const PaddedBetweenPixels = struct {
    pub const Props = struct {};

    pub fn render(_: *PaddedBetweenPixels, ui: *Ui, _: Props) !void {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 200 }, .padding = .{ .left = 3.25, .top = 2.5 } }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 15.5 });
        ui.write("ab", .{});
        const box = ui.open(.{ .background = blue });
        ui.write("cd", .{});
        ui.close(box);
    }
};

test "a paragraph whose padding ends between two device pixels draws its glyphs and its boxes on whole ones" {
    var window: TestWindow = try .init(testing.allocator, testing.io, PaddedBetweenPixels, .{}, .{});
    defer window.deinit();
    for (0..2) |_| {
        window.invalidate();
        try window.frame();
        const glyphs = try glyphRects(&window, testing.allocator);
        defer testing.allocator.free(glyphs);
        try testing.expectEqual(4, glyphs.len);
        // The pens stand at 3.25, 11, 18.75 and 26.5. From the pixel the
        // content box is on, 3, the second would stand at 10.75.
        for ([_]f32{ 3, 11, 18, 26 }, glyphs) |x, glyph| try testing.expectEqual(x, glyph.x);
        for (glyphs) |glyph| try testing.expectEqual(@round(glyph.y), glyph.y);
        // The box runs from 18.75 to 34.25.
        const box = rectsOf(&window)[3];
        try testing.expectEqual(19, box.x);
        try testing.expectEqual(15, box.w);
        try testing.expectEqual(@round(box.y), box.y);
    }
}

fn declareStackBetweenPixels(ui: *Ui, _: TestProps) void {
    ui.styleText(.{ .size = 15.5 });
    ui.write("abc", .{});
    const stack = ui.open(.{ .display = .inline_block });
    for ([_][]const u8{ "d", "de" }) |label| {
        const block = ui.openParagraph(.{ .display = .block }, .{});
        ui.write(label, .{});
        ui.closeParagraph(block);
    }
    ui.close(stack);
    ui.write("f", .{});
}

test "an inline block is as wide as the widest of the texts it stacks, between device pixels (CSS 2.2 §10.3.9)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareStackBetweenPixels), .{ .width = 200 }, .{});
    defer window.deinit();
    try window.frame();
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    try testing.expectEqual(7, glyphs.len);
    // "f" starts at 38.75, two glyphs of 7.75 after the box starts, and
    // not at 39.25.
    try testing.expectEqual(38, glyphs[6].x);
}

test "a warm frame with an inline block that holds text inside another allocates nothing" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, Paragraph(declareDeepInlineBlocks), .{ .width = 200 }, .{});
    defer window.deinit();
    try window.frame();
    window.invalidate();
    try window.frame();
    const before = failing;
    for (0..8) |_| {
        window.invalidate();
        try window.frame();
        try testing.expectEqual(1, window.core.stats.views_rendered);
    }
    try testing.expectEqual(before.allocations, failing.allocations);
    try testing.expectEqual(before.deallocations, failing.deallocations);
    try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
}

fn declareOverride(ui: *Ui, _: TestProps) void {
    const span = ui.open(.{});
    ui.embedInline(.bidi_override);
    ui.styleDirection(.right_to_left);
    ui.write("abc", .{});
    ui.close(span);
}

test "an inline box with bidi-override reads Latin letters right to left" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareOverride), .{}, .{});
    defer window.deinit();
    try window.frame();
    const lefts = try glyphLefts(&window, testing.allocator);
    defer testing.allocator.free(lefts);
    try testing.expectEqualSlices(f32, &.{ 16, 8, 0 }, lefts);
}

test "justify shares a line's room among its word separators, and leaves the last line at the start" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareThreeRuns), .{ .text_align = .justify }, .{});
    defer window.deinit();
    try window.frame();
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    // "aaa bbb" is 56 of 80, and its one separator takes the 24 left:
    // css-text-3 §7.4. Its last line is "ccc ddd", which stays.
    try testing.expectEqual(0, glyphs[0].x);
    try testing.expectEqual(56, glyphs[3].x);
    try testing.expectEqual(72, glyphs[5].x);
    try testing.expectEqual(32, glyphs[9].x);
}

const Badge = struct {
    pub const Props = struct {};

    pub fn render(_: *Badge, ui: *Ui, _: Props) !void {
        const box = ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 10 }, .background = red });
        ui.close(box);
    }
};

fn declareView(ui: *Ui, _: TestProps) void {
    ui.write("ab ", .{});
    _ = ui.mount(Badge, .{}, .{});
    ui.write(" cd", .{});
}

test "a view mounted in a paragraph is an atomic inline of its content's size, on the baseline" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareView), .{ .width = 400 }, .{});
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    try testing.expectEqual(Rect{ .x = 24, .y = 2, .w = 30, .h = 10 }, rects[4]);
    try testing.expectEqual(54, rects[5].x);
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var found = false;
    for (records) |record| {
        if (record.kind == .quad and std.meta.eql(record.color, red)) {
            try testing.expectEqual(Rect{ .x = 24, .y = 2, .w = 30, .h = 10 }, record.rect);
            found = true;
        }
    }
    try testing.expect(found);
}

test "a warm frame with a paragraph allocates nothing" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, Paragraph(declareSplitBox), .{}, .{});
    defer window.deinit();
    try window.frame();
    window.invalidate();
    try window.frame();
    const before = failing;
    for (0..8) |_| {
        window.invalidate();
        try window.frame();
        try testing.expectEqual(1, window.core.stats.views_rendered);
    }
    try testing.expectEqual(before.allocations, failing.allocations);
    try testing.expectEqual(before.deallocations, failing.deallocations);
    try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
}

test "a warm frame with floats among a paragraph's runs allocates nothing" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var window: TestWindow = try .init(failing.allocator(), testing.io, Paragraph(declareLateFloat), .{}, .{});
    defer window.deinit();
    try window.frame();
    window.invalidate();
    try window.frame();
    const before = failing;
    for (0..8) |_| {
        window.invalidate();
        try window.frame();
        try testing.expectEqual(1, window.core.stats.views_rendered);
    }
    try testing.expectEqual(before.allocations, failing.allocations);
    try testing.expectEqual(before.deallocations, failing.deallocations);
    try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
}

/// A view whose root holds one paragraph as wide as `width` points at, in
/// a 16 pixel font whose glyphs the testing stack makes 8 wide: runs of
/// 31 letters and spaces, which a width of 80 cuts into four lines and one
/// of 120 into two.
const Resized = struct {
    pub const Props = struct { width: *const f32 };

    pub fn render(_: *Resized, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill });
        defer ui.close(root);
        const p = ui.openParagraph(.{ .width = .{ .fixed = props.width.* } }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 16 });
        ui.write("aaa bbb ccc ", .{});
        ui.write("ddd eee", .{ .weight = .bold });
        ui.write(" fff ggg hhh", .{});
    }
};

test "a paragraph keeps its glyph records while its lines stand, and makes them again for the lines that move" {
    var width: f32 = 80;
    var window: TestWindow = try .init(testing.allocator, testing.io, Resized, .{ .width = &width }, .{});
    defer window.deinit();
    try window.frame();
    const kept = &window.core.tapeOf(Core.root).paragraphScratch().?.kept.items[0];
    try testing.expectEqual(4, kept.lines.lines.items.len);
    const lookups = window.text.atlas.lookups;
    const layouts = kept.layouts;

    // The body runs again and declares the same paragraph: nothing is laid
    // out again and no record is made again.
    window.invalidate();
    try window.frame();
    try testing.expectEqual(1, window.core.stats.views_rendered);
    try testing.expectEqual(layouts, kept.layouts);
    try testing.expectEqual(lookups, window.text.atlas.lookups);

    // A width that cuts the same lines lays the paragraph out again, and
    // every line keeps its records.
    width = 84;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(layouts + 1, kept.layouts);
    try testing.expectEqual(4, kept.lines.lines.items.len);
    try testing.expectEqual(lookups, window.text.atlas.lookups);

    // A width that moves the lines makes the records of each line again:
    // 24 glyphs that are not spaces, on two lines.
    width = 120;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(2, kept.lines.lines.items.len);
    try testing.expect(window.text.atlas.lookups > lookups);
    const rects = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(rects);
    try testing.expectEqual(24, rects.len);
    // "eee" starts the second line, 16 pixels down: the fourth run's glyphs
    // come after the twelve of "aaa bbb ccc ddd".
    try testing.expectEqual(0, rects[12].x);
    try testing.expectEqual(rects[0].y + 16, rects[12].y);
}

test "a warm frame that cuts a paragraph into other lines allocates nothing" {
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    var width: f32 = 80;
    var window: TestWindow = try .init(failing.allocator(), testing.io, Resized, .{ .width = &width }, .{});
    defer window.deinit();
    // Records are made in a spare list and swapped in, so each of the two
    // lists grows once before the frames settle.
    for ([_]f32{ 120, 80, 120 }) |next| {
        width = next;
        window.invalidate();
        try window.frame();
    }
    const before = failing;
    const lookups = window.text.atlas.lookups;
    for (0..8) |frame| {
        width = if (frame % 2 == 0) 80 else 120;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(1, window.core.stats.views_rendered);
    }
    try testing.expect(window.text.atlas.lookups > lookups);
    try testing.expectEqual(before.allocations, failing.allocations);
    try testing.expectEqual(before.deallocations, failing.deallocations);
    try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
}

const Harness = @import("../testing.zig").Harness;

fn declareLink(ui: *Ui, _: TestProps) void {
    ui.write("see the ", .{});
    const link = ui.open(.{ .id = .named("link"), .hover = .{ .color = red, .background = .rgb(0xdddddd) } });
    ui.write("link", .{ .id = .named("words") });
    ui.close(link);
    ui.write(" now", .{});
}

test "hovering a link in a paragraph gives its runs the color of its look and its box the look's background" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Paragraph(declareLink), .{ .width = 200 }, .{});
    try driver.hover(.{ .id = .named("link") });
    const records = try driver.window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var reds: usize = 0;
    var background = false;
    for (records) |record| {
        if (record.kind == .glyph and std.meta.eql(record.color, red)) reds += 1;
        if (record.kind == .quad and std.meta.eql(record.color, geometry.Color.rgb(0xdddddd))) {
            try testing.expectEqual(Rect{ .x = 64, .y = 0, .w = 32, .h = 16 }, record.rect);
            background = true;
        }
    }
    try testing.expectEqual(4, reds);
    try testing.expect(background);
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
}

fn declareFloat(ui: *Ui, _: TestProps) void {
    ui.write("aaa ", .{});
    ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 16 }, .height = .{ .fixed = 20 }, .background = red }));
    ui.write("bbb ccc ddd", .{});
}

fn declareLateFloat(ui: *Ui, _: TestProps) void {
    ui.write("aaa bbb ", .{});
    ui.close(ui.open(.{ .float = .right, .width = .{ .fixed = 30 }, .height = .{ .fixed = 20 }, .background = red }));
    ui.write("ccc ddd eee", .{});
}

test "a float among a paragraph's runs leaves the line and goes to the top of its line, and the lines beside it are shortened (CSS 2.2 9.5.1)" {
    {
        var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareFloat), .{}, .{});
        defer window.deinit();
        try window.frame();
        // "aaa " and the float fit on the first line, 32 and 16 of the 80,
        // so the float goes to the top of that line and its left side, and
        // the line starts after it. The second line, at 16, is beside it
        // too, and the paragraph holds it.
        const rects = rectsOf(&window);
        try testing.expectEqual(Rect{ .w = 16, .h = 20 }, rects[4]);
        try testing.expectEqual(Rect{ .w = 80, .h = 32 }, rects[1]);
        const glyphs = try glyphRects(&window, testing.allocator);
        defer testing.allocator.free(glyphs);
        try testing.expectEqual(12, glyphs.len);
        try testing.expectEqual(16, glyphs[0].x);
        try testing.expectEqual(48, glyphs[3].x);
        try testing.expectEqual(Rect{ .x = 16, .y = 16, .w = 8, .h = 12 }, glyphs[6]);
        // It paints as a box does, where it stands.
        const records = try window.renderer.records(testing.allocator);
        defer testing.allocator.free(records);
        var floated: ?Rect = null;
        for (records) |record| {
            if (record.kind == .quad and std.meta.eql(record.color, red)) floated = record.rect;
        }
        try testing.expectEqual(Rect{ .w = 16, .h = 20 }, floated.?);
    }
    {
        var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareLateFloat), .{}, .{});
        defer window.deinit();
        try window.frame();
        // "aaa bbb " takes 56 of the first line, which leaves no room for
        // the float's 30, so it goes to the top of the second line, at 16,
        // and the lines beside it end at 50.
        const rects = rectsOf(&window);
        try testing.expectEqual(Rect{ .x = 50, .y = 16, .w = 30, .h = 20 }, rects[4]);
        const glyphs = try glyphRects(&window, testing.allocator);
        defer testing.allocator.free(glyphs);
        // "ccc" fits beside it, "ddd" goes to the third line, still beside
        // it, and "eee" to the fourth, below it.
        try testing.expectEqual(Rect{ .y = 16, .w = 8, .h = 12 }, glyphs[6]);
        try testing.expectEqual(Rect{ .y = 32, .w = 8, .h = 12 }, glyphs[9]);
        try testing.expectEqual(Rect{ .y = 48, .w = 8, .h = 12 }, glyphs[12]);
    }
}

test "a float after a forced break goes to the top of the line that the break starts (CSS 2.2 §9.5.1)" {
    // The text before the float and the text after it, and where the float
    // and the glyph after it stand.
    const Case = struct { before: []const u8, after: []const u8, y: f32, next: ?Rect };
    inline for ([_]Case{
        .{ .before = "aaa\n", .after = "bbb", .y = 16, .next = .{ .x = 16, .y = 16, .w = 8, .h = 12 } },
        .{ .before = "aaa\n", .after = "", .y = 16, .next = null },
        .{ .before = "aaa\n\n", .after = "bbb", .y = 32, .next = .{ .x = 16, .y = 32, .w = 8, .h = 12 } },
        .{ .before = "aaa\nb", .after = "bb", .y = 16, .next = .{ .x = 24, .y = 16, .w = 8, .h = 12 } },
    }) |case| {
        const declare = struct {
            fn declare(ui: *Ui, _: TestProps) void {
                ui.write(case.before, .{});
                ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 16 }, .height = .{ .fixed = 20 }, .background = red }));
                if (case.after.len != 0) ui.write(case.after, .{});
            }
        }.declare;
        var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declare), .{}, .{});
        defer window.deinit();
        try window.frame();
        const rects = rectsOf(&window);
        try testing.expectEqual(Rect{ .y = case.y, .w = 16, .h = 20 }, rects[4]);
        const glyphs = try glyphRects(&window, testing.allocator);
        defer testing.allocator.free(glyphs);
        // No glyph stands for the line feed.
        const count = comptime case.before.len - std.mem.countScalar(u8, case.before, '\n') + case.after.len;
        try testing.expectEqual(count, glyphs.len);
        if (case.next) |next| try testing.expectEqual(next, glyphs[count - case.after.len]);
    }
}

/// A paragraph whose float the test changes between frames.
const Changing = struct {
    pub const Props = struct { side: *const style.Float, width: *const f32 };

    pub fn render(_: *Changing, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill });
        defer ui.close(root);
        const p = ui.openParagraph(.{ .width = .{ .fixed = 80 } }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 16 });
        ui.close(ui.open(.{ .float = props.side.*, .width = .{ .fixed = props.width.* }, .height = .{ .fixed = 20 }, .background = red }));
        ui.write("aaa bbb", .{});
    }
};

test "a float among a paragraph's runs that changes its size or goes lays the lines out again" {
    var side: style.Float = .left;
    var width: f32 = 16;
    var window: TestWindow = try .init(testing.allocator, testing.io, Changing, .{ .side = &side, .width = &width }, .{});
    defer window.deinit();
    try window.frame();
    const first_x = struct {
        fn x(w: *TestWindow) !f32 {
            const glyphs = try glyphRects(w, testing.allocator);
            defer testing.allocator.free(glyphs);
            return glyphs[0].x;
        }
    }.x;
    try testing.expectEqual(16, try first_x(&window));
    width = 24;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(24, try first_x(&window));
    // With no float, the empty box is an inline box again, of no width.
    side = .none;
    window.invalidate();
    try window.frame();
    try testing.expectEqual(0, try first_x(&window));
}

/// A paragraph whose width the test changes, around an inline box whose
/// margin and padding are shares of it, one of them with a length beside.
const Shared = struct {
    pub const Props = struct { width: *const ?f32 };

    pub fn render(_: *Shared, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill });
        defer ui.close(root);
        const p = ui.openParagraph(.{ .width = if (props.width.*) |width| .{ .fixed = width } else .{ .fit = .{} } }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 16 });
        ui.write("a", .{});
        const box = ui.open(.{
            .margin = .{ .left = .{ .percent = 0.1 } },
            .lengths = &.{ .margin = .{ .left = 6 }, .padding = .{ .left = 0.2, .right = 0.1 } },
            .background = blue,
        });
        ui.write("b", .{});
        ui.close(box);
        ui.write("c", .{});
    }
};

test "a percent margin and padding of an inline box are of the paragraph's width, and nothing while its content sizes it (CSS 2.2 §8.3, §8.4, css-sizing-3 §5.2.1)" {
    var width: ?f32 = 80;
    var window: TestWindow = try .init(testing.allocator, testing.io, Shared, .{ .width = &width }, .{});
    defer window.deinit();
    const Case = struct { width: ?f32, box: f32, b: f32, c: f32, whole: f32 };
    for ([_]Case{
        .{ .width = 80, .box = 22, .b = 38, .c = 54, .whole = 80 },
        .{ .width = 120, .box = 26, .b = 50, .c = 70, .whole = 120 },
        .{ .width = 80, .box = 22, .b = 38, .c = 54, .whole = 80 },
        // The letters and the length, and then shares of the 30px they make.
        .{ .width = null, .box = 17, .b = 23, .c = 34, .whole = 30 },
    }) |case| {
        width = case.width;
        window.invalidate();
        try window.frame();
        const glyphs = try glyphRects(&window, testing.allocator);
        defer testing.allocator.free(glyphs);
        try testing.expectEqual(case.b, glyphs[1].x);
        try testing.expectEqual(case.c, glyphs[2].x);
        try testing.expectEqual(case.whole, rectsOf(&window)[1].w);
        try testing.expectEqual(case.box, rectsOf(&window)[4].x);
    }
}

/// A line around an inline block of one size whose text the test moves down.
const Dropping = struct {
    pub const Props = struct { drop: *const f32 };

    pub fn render(_: *Dropping, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill });
        defer ui.close(root);
        const p = ui.openParagraph(.{ .width = .fill }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 16 });
        ui.write("aaa", .{});
        const block = ui.open(.{ .display = .inline_block, .width = .{ .fixed = 40 }, .height = .{ .fixed = 60 } });
        defer ui.close(block);
        ui.close(ui.open(.{ .width = .{ .fixed = 10 }, .height = .{ .fixed = props.drop.* } }));
        ui.write("b", .{});
    }
};

test "an inline block of one size whose baseline moves moves the line it stands on (CSS 2.2 §10.8.1)" {
    var drop: f32 = 4;
    var window: TestWindow = try .init(testing.allocator, testing.io, Dropping, .{ .drop = &drop }, .{});
    defer window.deinit();
    const topOf = struct {
        fn topOf(w: *TestWindow) !f32 {
            try w.frame();
            const glyphs = try glyphRects(w, testing.allocator);
            defer testing.allocator.free(glyphs);
            try testing.expectEqual(glyphs[0].y, glyphs[3].y);
            return glyphs[0].y;
        }
    }.topOf;
    const before = try topOf(&window);
    drop = 24;
    window.invalidate();
    try testing.expectEqual(before + 20, try topOf(&window));
}

fn declareSplitLink(ui: *Ui, _: TestProps) void {
    ui.write("aaa ", .{});
    const link = ui.open(.{ .id = .named("link"), .padding = .symmetric(4, 2), .background = blue, .clickable = true, .hover = .{ .background = .rgb(0xdddddd) } });
    ui.write("bbb ccc", .{});
    ui.close(link);
    ui.write(" ddd", .{});
}

test "an inline box split across lines takes the pointer on its second line, and its look shows on every fragment" {
    var harness: Harness = .init(testing.allocator, testing.io, .{});
    defer harness.deinit();
    const driver = try harness.openWindow(Paragraph(declareSplitLink), .{}, .{});
    // Its fragments are 32 to 60 across on the first line and 0 to 28 on
    // the second, as the test of fragments above finds them, and the point
    // is on the second alone.
    const at: Point = .{ .x = 10, .y = 26 };
    const found = hit.find(&driver.window.core, at, .pointer) orelse return error.TestExpectedHit;
    try testing.expectEqual((try driver.find(.{ .id = .named("link") })).key, hit.keyOf(&driver.window.core, found));
    try driver.act(&.{.{ .pointer_move = at }});
    const records = try driver.window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var looked: std.ArrayList(Rect) = .empty;
    defer looked.deinit(testing.allocator);
    for (records) |record| {
        if (record.kind == .quad and std.meta.eql(record.color, geometry.Color.rgb(0xdddddd))) try looked.append(testing.allocator, record.rect);
    }
    try testing.expectEqualSlices(Rect, &.{
        .{ .x = 32, .y = -2, .w = 28, .h = 20 },
        .{ .x = 0, .y = 14, .w = 28, .h = 20 },
    }, looked.items);
    try testing.expectEqual(0, driver.lastFrame().stats.views_rendered);
}

const Positioned = struct {
    pub const Props = struct {};

    pub fn render(_: *Positioned, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .position = .relative });
        defer ui.close(root);
        const badge = ui.open(.{
            .position = .absolute,
            .inset = &.{ .top = .{ .fixed = 0 }, .right = .{ .fixed = 0 } },
            .width = .{ .fixed = 10 },
            .height = .{ .fixed = 10 },
            .background = red,
        });
        ui.close(badge);
        const p = ui.openParagraph(.{ .width = .{ .fixed = 80 } }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 16 });
        declareThreeRuns(ui, .{});
    }
};

test "a paragraph in a view that positions an element lays out and paints its runs on their lines" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Positioned, .{}, .{});
    defer window.deinit();
    try window.frame();
    try testing.expectEqualSlices(Rect, &.{
        .{ .w = 80, .h = 32 },
        .{ .w = 32, .h = 16 },
        .{ .x = 32, .w = 24, .h = 16 },
        .{ .w = 64, .h = 32 },
    }, rectsOf(&window)[3..]);
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    try testing.expectEqual(12, glyphs.len);
    try testing.expectEqual(Rect{ .x = 0, .y = 16, .w = 8, .h = 12 }, glyphs[6]);
    try testing.expectEqual(Rect{ .x = 48, .y = 16, .w = 8, .h = 12 }, glyphs[11]);
}

/// A paragraph placed relatively that holds a float with text of its own
/// and then a word, which the walk that orders positioned elements enters
/// by itself. The float before it, a block's, makes that walk the one of
/// CSS 2.2 Appendix E.
const PositionedFloat = struct {
    pub const Props = struct {};

    pub fn render(_: *PositionedFloat, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block, .width = .fill });
        defer ui.close(root);
        ui.close(ui.open(.{ .float = .right, .width = .{ .fixed = 4 }, .height = .{ .fixed = 4 } }));
        const p = ui.openParagraph(.{ .width = .{ .fixed = 80 }, .position = .relative }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 16 });
        const floated = ui.openParagraph(.{ .float = .left, .background = red }, .{});
        ui.write("ab", .{});
        ui.closeParagraph(floated);
        ui.write("cd", .{});
    }
};

test "a positioned paragraph paints the floats among its runs (CSS 2.2 Appendix E, step 5)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, PositionedFloat, .{}, .{});
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var floats: usize = 0;
    for (records) |record| {
        if (record.kind != .quad) continue;
        try testing.expectEqual(Rect{ .w = 16, .h = 16 }, record.rect);
        floats += 1;
    }
    try testing.expectEqual(1, floats);
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    // "ab" in the float, and "cd" beside it.
    try testing.expectEqual(4, glyphs.len);
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 8, .h = 12 }, glyphs[0]);
    try testing.expectEqual(Rect{ .x = 24, .y = 0, .w = 8, .h = 12 }, glyphs[3]);
}

/// A paragraph whose atomic inline holds a box placed absolutely, which
/// lays out as a tape of its own that holds none of the paragraphs.
const PositionedInAtomic = struct {
    pub const Props = struct {};

    pub fn render(_: *PositionedInAtomic, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill });
        defer ui.close(root);
        const p = ui.openParagraph(.{ .width = .{ .fixed = 80 } }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 16 });
        ui.write("ab", .{});
        const block = ui.open(.{ .display = .inline_block, .width = .{ .fixed = 20 }, .height = .{ .fixed = 20 } });
        ui.close(ui.open(.{ .position = .absolute, .width = .{ .fixed = 10 }, .height = .{ .fixed = 10 }, .background = red }));
        ui.close(block);
        ui.write("cd", .{});
    }
};

test "the layout of a box out of flow inside an atomic inline leaves the paragraph around it shaped" {
    var window: TestWindow = try .init(testing.allocator, testing.io, PositionedInAtomic, .{}, .{});
    defer window.deinit();
    try window.frame();
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    try testing.expectEqual(4, glyphs.len);
    try testing.expectEqual(Rect{ .x = 0, .y = 8, .w = 8, .h = 12 }, glyphs[0]);
    try testing.expectEqual(Rect{ .x = 36, .y = 8, .w = 8, .h = 12 }, glyphs[2]);
}

/// Five paragraphs of two lines 32 apart in a 16 pixel font, whose glyphs
/// stand 12 above the baseline and 4 below: one that trims both edges, one
/// that trims its start, one that trims to the x-height and the baseline,
/// and two in an element that trims both edges, the second of them with a
/// padding.
const Trimmed = struct {
    pub const Props = struct {};

    pub fn render(_: *Trimmed, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill });
        defer ui.close(page);
        inline for (.{ "both", "start", "ex" }) |name| {
            const p = ui.openParagraph(.{ .classes = comptime &.{ .fromName("line"), .fromName(name) } }, .{});
            defer ui.closeParagraph(p);
            ui.write("ab cd", .{});
        }
        const outer = ui.open(.{ .classes = comptime &.{.fromName("both")} });
        defer ui.close(outer);
        inline for (.{ "first", "padded" }) |name| {
            const p = ui.openParagraph(.{ .classes = comptime &.{ .fromName("line"), .fromName(name) } }, .{});
            defer ui.closeParagraph(p);
            ui.write("ab cd", .{});
        }
    }
};

test "text-box-trim cuts a block to the edges of its first and last lines that text-box-edge names (css-inline-3 §5.2, §5.3)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Trimmed, .{}, .{ .size = .{ .w = 400, .h = 400 }, .sheet =
        \\.line { font-size: 16px; line-height: 32px; width: 24px }
        \\.both { text-box-trim: trim-both }
        \\.start { text-box: trim-start text }
        \\.ex { text-box: ex alphabetic }
        \\.padded { padding-bottom: 2px }
    });
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    try testing.expectEqual(20, glyphs.len);
    // Two lines of 32 hold 8 of leading above the glyphs and 8 below. Cut
    // at both edges the block is 48 high, and its first glyph stands at
    // its top.
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 24, .h = 48 }, rects[1]);
    try testing.expectEqual(0, glyphs[0].y);
    try testing.expectEqual(32, glyphs[2].y);
    // Cut at the start alone it keeps the 8 below its last line.
    try testing.expectEqual(Rect{ .x = 0, .y = 48, .w = 24, .h = 56 }, rects[4]);
    try testing.expectEqual(48, glyphs[4].y);
    // The x-height is 8 above the baseline, so the block starts 12 below
    // the line's top and its glyphs rise 4 above it, and it ends on the
    // baseline of the last line, 12 above that line's bottom.
    try testing.expectEqual(Rect{ .x = 0, .y = 104, .w = 24, .h = 40 }, rects[7]);
    try testing.expectEqual(100, glyphs[8].y);
    // The first line of the element that trims is in its first block,
    // whose start is cut, and its last line is in its second, behind a
    // padding, which leaves the end as it is.
    try testing.expectEqual(Rect{ .x = 0, .y = 144, .w = 24, .h = 56 }, rects[11]);
    try testing.expectEqual(144, glyphs[12].y);
    try testing.expectEqual(Rect{ .x = 0, .y = 200, .w = 24, .h = 66 }, rects[14]);
    try testing.expectEqual(208, glyphs[16].y);
}

/// A paragraph of two lines with a float beside the first and one after the
/// break that ends the second.
const TrimmedAround = struct {
    pub const Props = struct {};

    pub fn render(_: *TrimmedAround, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .display = .block });
        defer ui.close(root);
        const p = ui.openParagraph(.{ .classes = comptime &.{ .fromName("line"), .fromName("both") }, .display = .flow_root }, .{});
        defer ui.closeParagraph(p);
        ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 4 }, .height = .{ .fixed = 10 } }));
        ui.write("a\nb\n", .{});
        ui.close(ui.open(.{ .float = .right, .width = .{ .fixed = 4 }, .height = .{ .fixed = 10 } }));
    }
};

test "text-box-trim cuts the last line of text, and a float after its break stands under the cut edge (css-inline-3 §5.3, CSS 2.2 §9.4.2)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, TrimmedAround, .{}, .{ .size = .{ .w = 100, .h = 200 }, .sheet =
        \\.line { font-size: 16px; line-height: 32px; width: 24px; white-space: pre-line }
        \\.both { text-box-trim: trim-both }
    });
    defer window.deinit();
    try window.frame();
    const rects = rectsOf(&window);
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 24, .h = 58 }, rects[1]);
    try testing.expectEqual(Rect{ .x = 0, .y = -8, .w = 4, .h = 10 }, rects[3]);
    try testing.expectEqual(Rect{ .x = 20, .y = 48, .w = 4, .h = 10 }, rects[5]);
}

/// A paragraph with a box at the top of its line, one on its baseline and
/// one at its bottom.
const Tight = struct {
    pub const Props = struct {};

    pub fn render(_: *Tight, ui: *Ui, _: Props) !void {
        const p = ui.openParagraph(.{ .classes = comptime &.{.fromName("line")} }, .{});
        defer ui.closeParagraph(p);
        inline for (.{ "top", "low", "bottom" }) |name| {
            const span = ui.open(.{ .classes = comptime &.{.fromName(name)}, .background = blue });
            defer ui.close(span);
            ui.write("a", .{});
        }
    }
};

test "a box at the top or the bottom of a line with negative leading makes the line no higher than its line height (CSS 2.2 §10.8.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Tight, .{}, .{ .sheet =
        \\.line { font-size: 32px; line-height: 8px }
        \\.top { vertical-align: top }
        \\.bottom { vertical-align: bottom }
    });
    defer window.deinit();
    try window.frame();
    try testing.expectEqual(8, rectsOf(&window)[0].h);
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    for (records) |record| if (record.kind == .quad) try testing.expectEqual(-12, record.rect.y);
}

fn declareTrimmedBox(ui: *Ui, _: TestProps) void {
    ui.write("aaa ", .{});
    inline for (.{ "both", "end" }) |name| {
        const span = ui.open(.{ .classes = comptime &.{.fromName(name)}, .background = blue });
        ui.write("bbb", .{});
        ui.close(span);
    }
}

test "text-box-trim on an inline box cuts its content area to the edges that text-box-edge names, and no line (css-inline-3 §6.2)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Paragraph(declareTrimmedBox), .{ .width = 200 }, .{ .sheet =
        \\.both { text-box: trim-both ex alphabetic; padding-top: 1px }
        \\.end { text-box: trim-end text alphabetic }
    });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    // The line is 16 high with its baseline 12 down, and the x-height is 8.
    for (records) |record| {
        if (record.kind != .quad) continue;
        const expected: Rect = if (record.rect.x == 32) .{ .x = 32, .y = 3, .w = 24, .h = 9 } else .{ .x = 56, .y = 0, .w = 24, .h = 12 };
        try testing.expectEqual(expected, record.rect);
    }
    try testing.expectEqual(16, rectsOf(&window)[0].h);
}

/// A paragraph of two lines between two blocks that hold nothing, in an
/// element that trims both edges.
const TrimBlocked = struct {
    pub const Props = struct {};

    pub fn render(_: *TrimBlocked, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill });
        defer ui.close(page);
        const outer = ui.open(.{ .classes = comptime &.{.fromName("both")} });
        defer ui.close(outer);
        ui.close(ui.open(.{}));
        {
            const p = ui.openParagraph(.{ .classes = comptime &.{.fromName("line")} }, .{});
            defer ui.closeParagraph(p);
            ui.write("ab cd", .{});
        }
        ui.close(ui.open(.{}));
    }
};

test "a block with no line before an element's first line, or after its last, leaves text-box-trim none to cut (css-inline-3 §5.3, CSS 2.2 §5.12.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, TrimBlocked, .{}, .{ .size = .{ .w = 400, .h = 400 }, .sheet =
        \\.line { font-size: 16px; line-height: 32px; width: 24px }
        \\.both { text-box-trim: trim-both }
    });
    defer window.deinit();
    try window.frame();
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    try testing.expectEqual(4, glyphs.len);
    // Both lines keep their 8 of leading above the glyphs and below.
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 24, .h = 64 }, rectsOf(&window)[3]);
    try testing.expectEqual(8, glyphs[0].y);
}

/// An inline block whose text ends in a space, which a sheet has keep its
/// spaces and wrap, and a text after it.
const HeldSpace = struct {
    pub const Props = struct {};

    pub fn render(_: *HeldSpace, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill });
        defer ui.close(page);
        const p = ui.openParagraph(.{ .classes = comptime &.{.fromName("page")} }, .{});
        defer ui.closeParagraph(p);
        const block = ui.openParagraph(.{ .display = .inline_block, .classes = comptime &.{.fromName("kept")} }, .{});
        ui.write("ab ", .{});
        ui.closeParagraph(block);
        ui.write("cd", .{});
    }
};

test "a preserved space before the end of a paragraph that wraps counts in its width and its alignment where it fits (css-text-4 §4.3.2)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, HeldSpace, .{}, .{ .sheet =
        \\.page { font-size: 16px }
        \\.kept { white-space: pre-wrap; text-align: right }
    });
    defer window.deinit();
    try window.frame();
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    // The inline block is as wide as "ab " at its max-content size, 24,
    // and the space fits there, so "ab" stays at the start, where a space
    // that hung would let it go right by 8, and "cd" follows at 24, where
    // a block as wide as "ab" would end at 16.
    var xs: [4]f32 = undefined;
    var count: usize = 0;
    for (glyphs) |glyph| {
        if (glyph.w == 0 or count == xs.len) continue;
        xs[count] = glyph.x;
        count += 1;
    }
    try testing.expectEqual(4, count);
    try testing.expectEqual([4]f32{ 0, 8, 24, 32 }, xs);
}

test "the space that collapses at the end of a paragraph goes before a font shapes the letter ahead of it (css-text-3 §4.1.2)" {
    const Trailing = struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const p = ui.openParagraph(.{ .classes = comptime &.{.fromName("shown")} }, .{});
            defer ui.closeParagraph(p);
            ui.write("ab ", .{});
            const box = ui.open(.{ .padding = .symmetric(2, 0) });
            ui.write("cd ", .{});
            ui.close(box);
        }
    };
    var window: TestWindow = try .init(testing.allocator, testing.io, Trailing, .{}, .{ .sheet = ".shown { white-space: normal }" });
    defer window.deinit();
    try window.frame();
    const kept = &window.core.tapeOf(Core.root).paragraphScratch().?.kept.items[0];
    try testing.expectEqualStrings("ab cd", kept.shaped.text.items);
}

/// A paragraph that ends in a line feed, which a sheet has keep its line
/// feeds where `Props` names a class for it.
const EndsInBreak = struct {
    pub const Props = struct { is_styled: bool, text: []const u8 = "ab\ncd\n" };

    pub fn render(_: *EndsInBreak, ui: *Ui, props: Props) !void {
        const page = ui.open(.{ .width = .fill });
        defer ui.close(page);
        const p = ui.openParagraph(.{ .classes = if (props.is_styled) comptime &.{.fromName("kept")} else &.{} }, .{});
        defer ui.closeParagraph(p);
        ui.styleText(.{ .size = 16 });
        ui.write(props.text, .{});
    }
};

test "a forced break at the end of a sheet's paragraph ends its last line and starts no other (CSS 2.2 §9.4.2)" {
    const sheet = ".kept { white-space: pre }";
    var styled: TestWindow = try .init(testing.allocator, testing.io, EndsInBreak, .{ .is_styled = true }, .{ .sheet = sheet });
    defer styled.deinit();
    try styled.frame();
    try testing.expectEqual(32, rectsOf(&styled)[1].h);
    // zui's own text keeps the empty line after a line feed.
    var plain: TestWindow = try .init(testing.allocator, testing.io, EndsInBreak, .{ .is_styled = false }, .{ .sheet = sheet });
    defer plain.deinit();
    try plain.frame();
    try testing.expectEqual(48, rectsOf(&plain)[1].h);
}

test "each of two forced breaks with no glyph between them ends a line (css-text-3 §3)" {
    const sheet = ".kept { white-space: pre }";
    // "ab", an empty line, and "cd".
    var between: TestWindow = try .init(testing.allocator, testing.io, EndsInBreak, .{ .is_styled = true, .text = "ab\n\ncd" }, .{ .sheet = sheet });
    defer between.deinit();
    try between.frame();
    try testing.expectEqual(48, rectsOf(&between)[1].h);
    // Three lines that hold nothing but their break.
    var alone: TestWindow = try .init(testing.allocator, testing.io, EndsInBreak, .{ .is_styled = true, .text = "\n\n\n" }, .{ .sheet = sheet });
    defer alone.deinit();
    try alone.frame();
    try testing.expectEqual(48, rectsOf(&alone)[1].h);
}

/// Three list items whose markers stand inside them, a disc, a closed
/// disclosure triangle and an open one.
const InsideMarkers = struct {
    pub const Props = struct {};

    pub fn render(_: *InsideMarkers, ui: *Ui, _: Props) !void {
        const page = ui.open(.{ .width = .fill });
        defer ui.close(page);
        inline for (.{ "disc", "closed", "open" }) |name| {
            const p = ui.openParagraph(.{ .id = .named(name), .classes = comptime &.{ .fromName("li"), .fromName(name) } }, .{});
            defer ui.closeParagraph(p);
            ui.write("item", .{});
        }
    }
};

test "an inside marker drawn as a shape takes the width WebKit gives it, and a disclosure marker draws its triangle (css-counter-styles-3 §6.1)" {
    var window: TestWindow = try .init(testing.allocator, testing.io, InsideMarkers, .{}, .{ .size = .{ .w = 400, .h = 300 }, .sheet =
        \\.li { display: list-item; list-style-position: inside; font-size: 16px; color: #102030 }
        \\.disc { list-style-type: disc }
        \\.closed { list-style-type: disclosure-closed }
        \\.open { list-style-type: disclosure-open }
    });
    defer window.deinit();
    try window.frame();
    // The test font's ascent is 12 pixels at 16px, and each of its glyphs
    // advances 8, so the text of each marker, a glyph and a space, would
    // take 16. A box's edges stand on whole pixels.
    const widths: [3]f32 = .{ 12, Disclosure.closed.width(16), Disclosure.open.width(16) };
    const nodes = window.core.views.items(.tape)[Core.root].nodes.slice();
    var item: usize = 0;
    for (0..nodes.len) |n| {
        if (Tape.generatedOf(nodes, @intCast(n)) != .marker) continue;
        try testing.expectEqual(@round(widths[item]), nodes.items(.rect)[n].w);
        item += 1;
    }
    try testing.expectEqual(3, item);
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    // The marker's own glyphs give way to its shape, so each item shows
    // the four glyphs of its word, after the marker, in whole pixels.
    try testing.expectEqual(12, glyphs.len);
    for (widths, 0..) |width, at| try testing.expectEqual(@floor(width), glyphs[4 * at].x);
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var triangles: std.ArrayList(scene.Record) = .empty;
    defer triangles.deinit(testing.allocator);
    for (records) |record| {
        if (record.kind == .quad and record.page != 0) try triangles.append(testing.allocator, record);
    }
    try testing.expectEqual(2, triangles.items.len);
    const unit: f32 = 16 / Disclosure.em;
    // The closed one stands at the start of the second line, whose
    // baseline is 12 below its top at 16, and its box reaches as far
    // again past its point.
    const closed = triangles.items[0];
    try testing.expectEqual(0b1001_1001, closed.padding);
    try testing.expectEqual(geometry.Color.rgb(0x102030), closed.border_color);
    try testing.expectApproxEqAbs(6 * unit, closed.rect.x, 0.01);
    try testing.expectApproxEqAbs(28 - 1316 * unit, closed.rect.y, 0.01);
    try testing.expectApproxEqAbs(2 * 1563 * unit, closed.rect.w, 0.01);
    try testing.expectApproxEqAbs(1568 * unit, closed.rect.h, 0.01);
    const open = triangles.items[1];
    try testing.expectEqual(0b0011, open.padding);
    try testing.expectApproxEqAbs(414 * unit, open.rect.x, 0.01);
    try testing.expectApproxEqAbs(44 - 1171 * unit, open.rect.y, 0.01);
    try testing.expectApproxEqAbs(1198 * unit, open.rect.w, 0.01);
    try testing.expectApproxEqAbs(2 * 1198 * unit, open.rect.h, 0.01);
}

/// A text a quarter of a pixel down, and below it a paragraph a quarter of
/// a pixel down and half a pixel across, in a 16 pixel font on lines 18.5
/// apart: each row's baseline is 13.25 below its top.
const Fractional = struct {
    pub const Props = struct {};

    pub fn render(_: *Fractional, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill });
        defer ui.close(root);
        ui.styleText(.{ .size = 16, .line_height = 18.5 });
        ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 3.25 } }));
        ui.write("aaa", .{});
        ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 0.5 } }));
        const row = ui.open(.{ .direction = .row });
        defer ui.close(row);
        ui.close(ui.open(.{ .width = .{ .fixed = 12.5 }, .height = .{ .fixed = 6 } }));
        const p = ui.openParagraph(.{ .width = .{ .fixed = 80 } }, .{});
        defer ui.closeParagraph(p);
        ui.write("aaa ", .{});
        const span = ui.open(.{ .padding = .symmetric(4, 2), .background = blue });
        ui.write("bbb", .{});
        ui.close(span);
    }
};

test "a text and a paragraph whose corners stand at a fraction of a pixel round each baseline, pen and edge from the page" {
    var window: TestWindow = try .init(testing.allocator, testing.io, Fractional, .{}, .{});
    defer window.deinit();
    try window.frame();
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    // The text's top is at 3.25 and its baseline at 16.5, which goes a half
    // up to 17: a top rounded to 3 and a baseline rounded to 13 would make
    // 16.
    try testing.expectEqual(Rect{ .x = 0, .y = 5, .w = 8, .h = 12 }, glyphs[0]);
    // The paragraph's corner is at 12.5 and 22.25. Its baseline at 35.5
    // goes to 36, where a top at 22 and a baseline at 13 would make 35, and
    // its first pen at 12.5 draws from pixel 12 the bitmap of half a
    // pixel, where a corner rounded to 13 would draw from there.
    try testing.expectEqual(Rect{ .x = 12, .y = 24, .w = 8, .h = 12 }, glyphs[3]);
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    // The inline box starts 32 after the corner, 2 above the content area
    // that starts 1.25 below the line's top: at 44.5 and 21.5, and it ends
    // at 76.5 and 41.5. Each edge goes a half up from there. From the
    // paragraph's corner the top would go from -0.75 to -1, to pixel 21.
    for (records) |record| {
        if (record.kind != .quad) continue;
        try testing.expectEqual(Rect{ .x = 45, .y = 22, .w = 32, .h = 20 }, record.rect);
        break;
    } else return error.TestExpectedEqual;
}

/// A text a quarter of a pixel down, and below it a text half a pixel
/// across, in a tape with no paragraph, no grid and no flexbox, which lays
/// out by the plain passes.
const FractionalPlain = struct {
    pub const Props = struct {};

    pub fn render(_: *FractionalPlain, ui: *Ui, _: Props) !void {
        const root = ui.open(.{});
        defer ui.close(root);
        ui.styleText(.{ .size = 16, .line_height = 18.5 });
        ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 3.25 } }));
        ui.write("aaa", .{});
        const row = ui.open(.{ .direction = .row });
        defer ui.close(row);
        ui.close(ui.open(.{ .width = .{ .fixed = 12.5 }, .height = .{ .fixed = 6 } }));
        ui.write("bbb", .{});
    }
};

test "a text whose corner stands at a fraction of a pixel in a tape of rows and columns rounds its baseline and its pens from the page" {
    var window: TestWindow = try .init(testing.allocator, testing.io, FractionalPlain, .{}, .{});
    defer window.deinit();
    try window.frame();
    try testing.expect(window.core.tapeOf(0).declaredParagraphs().len == 0);
    const glyphs = try glyphRects(&window, testing.allocator);
    defer testing.allocator.free(glyphs);
    // The first text's top is at 3.25 and its baseline at 16.5, which goes
    // a half up to 17, where a top at 3 and a baseline at 13 would make 16.
    try testing.expectEqual(Rect{ .x = 0, .y = 5, .w = 8, .h = 12 }, glyphs[0]);
    // The second's corner is at 12.5 and 21.75, so its baseline is at 35,
    // where a top at 22 and a baseline at 13 would make 35 too, and its
    // first pen at 12.5 draws from pixel 12, where a corner rounded to 13
    // would draw from there.
    try testing.expectEqual(Rect{ .x = 12, .y = 23, .w = 8, .h = 12 }, glyphs[3]);
}

test "a fragment's edges round from where they stand on the page, a half up" {
    const fragment: Fragment = .{ .box = 0, .rect = .{ .x = 3, .y = -6.5, .w = 10.5, .h = 21 } };
    // Above a paragraph on a whole pixel, the top at -6.5 goes up to -6,
    // and the bottom at 14.5 to 15.
    try testing.expectEqual(Rect{ .x = 13, .y = 94, .w = 11, .h = 21 }, Fragments.rectOf(fragment, .{ .x = 10, .y = 100 }, .{}, 1));
    // A paragraph that stood a quarter of a pixel above and to the right of
    // the pixel layout put it on has the edges at -6.75, 14.25, 3.25 and
    // 13.75.
    try testing.expectEqual(Rect{ .x = 13, .y = 93, .w = 11, .h = 21 }, Fragments.rectOf(fragment, .{ .x = 10, .y = 100 }, .{ .x = 0.25, .y = -0.25 }, 1));
    // At a scale of two the edges are in device pixels, and the rectangle
    // in logical ones.
    try testing.expectEqual(Rect{ .x = 11.5, .y = 97, .w = 5.5, .h = 10.5 }, Fragments.rectOf(fragment, .{ .x = 10, .y = 100 }, .{}, 2));
}

/// A view of an element of class `p` that holds `words`, whose web address
/// starts at byte `address`: as one text, as a paragraph that holds the
/// address in a run of its own, or as one that holds it in an inline box of
/// class `link`, as a chat client shows a link in a message.
const AddressPage = struct {
    pub const Props = struct {
        words: []const u8,
        address: usize,
        holder: Holder,
    };

    /// Where the words go: a block's text, a paragraph's run, an inline
    /// box after a run, or that inline box in a paragraph whose lines
    /// stand beside a float 16 wide at their left.
    pub const Holder = enum { text, run, box, beside };

    pub fn render(_: *AddressPage, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill });
        defer ui.close(root);
        const box: style.Box = .{ .classes = comptime &.{.named("p")} };
        if (props.holder == .text) {
            const p = ui.open(box);
            defer ui.close(p);
            return ui.write(props.words, .{});
        }
        const p = ui.openParagraph(box, .{});
        defer ui.closeParagraph(p);
        if (props.holder == .beside) ui.close(ui.open(.{ .float = .left, .width = .{ .fixed = 16 }, .height = .{ .fixed = 48 } }));
        ui.write(props.words[0..props.address], .{});
        if (props.holder == .run) return ui.write(props.words[props.address..], .{});
        const link = ui.open(.{ .classes = comptime &.{.named("link")} });
        defer ui.close(link);
        ui.write(props.words[props.address..], .{});
    }
};

/// What every page of `AddressPage` sets first: a block in the 16 pixel
/// font, with no `white-space`, so a sheet that adds nothing takes the path
/// of a paragraph that sets no wrapping.
const address_block = ".p { display: block; font-size: 16px }\n";

/// A chat message's words, shortened: 22 characters before the address,
/// which is 31 long, with soft wrap opportunities after "https://",
/// "example.org/" and "patches/".
const address_words = "Could you look at it? https://example.org/patches/412";
const address_start = 22;

/// Where the glyphs of each row of `AddressPage` with `props`, styled by
/// `address_block` and `sheet`, end across, from the first row down, as the
/// renderer's records place them, and the width layout gave the element
/// that holds them.
fn addressRows(props: AddressPage.Props, comptime sheet: []const u8, buffer: *[64]f32) !struct { []const f32, f32 } {
    var window: TestWindow = try .init(testing.allocator, testing.io, AddressPage, props, .{ .sheet = address_block ++ sheet });
    defer window.deinit();
    try window.frame();
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var tops: [64]f32 = undefined;
    var count: usize = 0;
    for (records) |record| {
        if (record.kind != .glyph) continue;
        const row = for (tops[0..count], 0..) |top, index| {
            if (top == record.rect.y) break index;
        } else new: {
            tops[count] = record.rect.y;
            buffer[count] = 0;
            count += 1;
            break :new count - 1;
        };
        buffer[row] = @max(buffer[row], record.rect.x + record.rect.w);
    }
    for (tops[1..count], tops[0 .. count - 1]) |top, above| try testing.expect(top > above);
    return .{ buffer[0..count], rectsOf(&window)[1].w };
}

/// Expects the rows of `address_words` styled by `sheet` to end at `ends`,
/// in a text, in a paragraph's run and in an inline box alike.
fn expectAddressRows(comptime sheet: []const u8, ends: []const f32) !void {
    var buffer: [64]f32 = undefined;
    inline for (.{ AddressPage.Holder.text, .run, .box }) |holder| {
        const rows, _ = try addressRows(.{ .words = address_words, .address = address_start, .holder = holder }, sheet, &buffer);
        testing.expectEqualSlices(f32, ends, rows) catch |err| {
            std.debug.print("in the holder {t}\n", .{holder});
            return err;
        };
    }
}

test "a web address that fits a line of its own moves to the next line whole, and does not break after a slash (css-text-3 §5.1)" {
    // In 256, "Could you look at it? https://" ends at 240, and a line
    // that ends there leaves "example.org/patches/412" to the next. The
    // break after the slash ranks below the space before the address, so
    // the line ends at the space, after "it?" at 168, and the address,
    // 248 wide, fits the next line whole.
    inline for (.{ "", "overflow-wrap: anywhere", "overflow-wrap: break-word", "word-break: break-word" }) |wrapping| {
        try expectAddressRows(".p { width: 256px; " ++ wrapping ++ " }", &.{ 168, 248 });
    }
    // An address wider than the room left after the words before it but
    // as wide as a line moves down too.
    try expectAddressRows(".p { width: 248px }", &.{ 168, 248 });
}

test "a web address beside a float moves to the next line whole too (css-text-3 §5.1)" {
    // Beside the float the lines are 256 wide and start at 16, so they
    // end 16 further than in a paragraph 256 wide alone.
    var buffer: [64]f32 = undefined;
    inline for (.{ "", "overflow-wrap: anywhere" }) |wrapping| {
        const rows, _ = try addressRows(.{ .words = address_words, .address = address_start, .holder = .beside }, ".p { width: 272px; " ++ wrapping ++ " }", &buffer);
        try testing.expectEqualSlices(f32, &.{ 184, 264 }, rows);
    }
}

test "a web address wider than a line breaks after its slashes before it breaks inside a word (css-text-3 §5.5)" {
    // In 200 the address moves to a line of its own and breaks after
    // "example.org/", at 160, and "patches/412" ends at 88, under each
    // value of overflow-wrap: the breaks after its slashes are soft wrap
    // opportunities, so `anywhere` finds acceptable break points before it
    // breaks inside a word.
    inline for (.{ "", "overflow-wrap: anywhere", "overflow-wrap: break-word" }) |wrapping| {
        try expectAddressRows(".p { width: 200px; " ++ wrapping ++ " }", &.{ 168, 160, 88 });
    }
}

test "a web address that starts a line breaks after its slashes, and inside a word only where no slash fits (css-text-3 §5.5)" {
    var buffer: [64]f32 = undefined;
    inline for (.{ AddressPage.Holder.text, .run, .box }) |holder| {
        const props: AddressPage.Props = .{ .words = address_words[address_start..], .address = 0, .holder = holder };
        // In 120, "https://" ends the first line at 64, and
        // "example.org/" the second at 96.
        const slashes, _ = try addressRows(props, ".p { width: 120px; overflow-wrap: anywhere }", &buffer);
        try testing.expectEqualSlices(f32, &.{ 64, 96, 88 }, slashes);
        // In 80, "example.org/" is wider than a line. `anywhere` breaks
        // it after "example.or", the most that fits, and the line after
        // ends at the slash after "patches", 80 from its start.
        const inside, _ = try addressRows(props, ".p { width: 80px; overflow-wrap: anywhere }", &buffer);
        try testing.expectEqualSlices(f32, &.{ 64, 80, 80, 24 }, inside);
        // `normal` lets "example.org/" run past the line, and breaks
        // "patches/412", 88 wide, after its slash.
        const past, _ = try addressRows(props, ".p { width: 80px }", &buffer);
        try testing.expectEqualSlices(f32, &.{ 64, 96, 64, 24 }, past);
    }
}

test "under word-break: break-all a line breaks between letters and ranks no break below another (css-text-3 §5.1, §5.2)" {
    // The first line fills its 256 to "https://ex".
    try expectAddressRows(".p { width: 256px; word-break: break-all }", &.{ 256, 168 });
}

test "the min-content width of a paragraph that holds a web address counts the breaks after its slashes, and those of anywhere (css-text-3 §5.5)" {
    var buffer: [64]f32 = undefined;
    inline for (.{ AddressPage.Holder.text, .run, .box }) |holder| {
        const props: AddressPage.Props = .{ .words = address_words, .address = address_start, .holder = holder };
        // "example.org/" is the widest stretch between two soft wrap
        // opportunities, 96 wide.
        _, const normal = try addressRows(props, ".p { width: min-content }", &buffer);
        try testing.expectEqual(96, normal);
        _, const break_word = try addressRows(props, ".p { width: min-content; overflow-wrap: break-word }", &buffer);
        try testing.expectEqual(96, break_word);
        // `anywhere` breaks between every two characters, 8 wide.
        _, const anywhere = try addressRows(props, ".p { width: min-content; overflow-wrap: anywhere }", &buffer);
        try testing.expectEqual(8, anywhere);
    }
}
