//! Color math over `geometry.Color`: other spaces to work in, and the
//! operations a component derives its looks with. Every function is pure and
//! runs at compile time, so a constant palette costs nothing in a frame. The
//! conversions raise the branch quota enough for a constant of two hundred
//! colors. Alpha is straight in every space, from 0 to 1.

const std = @import("std");
const geometry = @import("geometry.zig");
const Color = geometry.Color;

pub const black: Color = .rgb(0x000000);
pub const white: Color = .rgb(0xffffff);

/// Light in proportion to its physical intensity, in the sRGB primaries.
pub const Linear = struct {
    r: f32,
    g: f32,
    b: f32,
    alpha: f32,

    /// An opaque color from its three channels, each from 0 to 1.
    pub fn init(r: f32, g: f32, b: f32) Linear {
        return .{ .r = r, .g = g, .b = b, .alpha = 1 };
    }

    pub fn fromColor(color: Color) Linear {
        return .{
            .r = linear_from_byte[color.r],
            .g = linear_from_byte[color.g],
            .b = linear_from_byte[color.b],
            .alpha = unitFromByte(color.a),
        };
    }

    /// A channel outside 0 to 1 takes the nearest end.
    pub fn toColor(self: Linear) Color {
        return .{
            .r = byteFromUnit(encode(self.r)),
            .g = byteFromUnit(encode(self.g)),
            .b = byteFromUnit(encode(self.b)),
            .a = byteFromUnit(self.alpha),
        };
    }
};

/// Hue, saturation and lightness of the sRGB bytes as they are, which is
/// the HSL of CSS.
pub const Hsl = struct {
    /// In degrees, from 0 up to 360. A gray has hue 0.
    h: f32,
    /// From 0 to 1.
    s: f32,
    /// From 0 to 1.
    l: f32,
    alpha: f32,

    /// An opaque color. `h` is in degrees and may be any angle.
    pub fn init(h: f32, s: f32, l: f32) Hsl {
        return .{ .h = h, .s = s, .l = l, .alpha = 1 };
    }

    pub fn fromColor(color: Color) Hsl {
        const r = unitFromByte(color.r);
        const g = unitFromByte(color.g);
        const b = unitFromByte(color.b);
        const largest = @max(r, g, b);
        const range = largest - @min(r, g, b);
        const l = largest - range / 2;
        var hsl: Hsl = .{ .h = 0, .s = 0, .l = l, .alpha = unitFromByte(color.a) };
        if (range == 0) return hsl;
        hsl.s = range / (1 - @abs(2 * l - 1));
        hsl.h = 60 * if (largest == r)
            @mod((g - b) / range, 6)
        else if (largest == g)
            (b - r) / range + 2
        else
            (r - g) / range + 4;
        return hsl;
    }

    pub fn toColor(self: Hsl) Color {
        return .{
            .r = byteFromUnit(self.channel(0)),
            .g = byteFromUnit(self.channel(8)),
            .b = byteFromUnit(self.channel(4)),
            .a = byteFromUnit(self.alpha),
        };
    }

    fn channel(self: Hsl, offset: f32) f32 {
        const amplitude = self.s * @min(self.l, 1 - self.l);
        const k = @mod(offset + self.h / 30, 12);
        return self.l - amplitude * @max(-1, @min(k - 3, 9 - k, 1));
    }
};

/// Oklab, a space where equal distances look like equal differences. See
/// https://bottosson.github.io/posts/oklab/.
pub const Oklab = struct {
    /// Lightness, from 0 for black to 1 for white.
    l: f32,
    /// From green, below zero, to red.
    a: f32,
    /// From blue, below zero, to yellow.
    b: f32,
    alpha: f32,

    /// An opaque color from its three coordinates.
    pub fn init(l: f32, a: f32, b: f32) Oklab {
        return .{ .l = l, .a = a, .b = b, .alpha = 1 };
    }

    pub fn fromColor(color: Color) Oklab {
        return fromLinear(.fromColor(color));
    }

    pub fn fromLinear(linear: Linear) Oklab {
        const l = std.math.cbrt(0.4122214708 * linear.r + 0.5363325363 * linear.g + 0.0514459929 * linear.b);
        const m = std.math.cbrt(0.2119034982 * linear.r + 0.6806995451 * linear.g + 0.1073969566 * linear.b);
        const s = std.math.cbrt(0.0883024619 * linear.r + 0.2817188376 * linear.g + 0.6299787005 * linear.b);
        return .{
            .l = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
            .a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
            .b = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
            .alpha = linear.alpha,
        };
    }

    /// The same color in linear light. Its channels leave 0 to 1 when sRGB
    /// cannot show the color.
    pub fn toLinear(self: Oklab) Linear {
        const l = cube(self.l + 0.3963377774 * self.a + 0.2158037573 * self.b);
        const m = cube(self.l - 0.1055613458 * self.a - 0.0638541728 * self.b);
        const s = cube(self.l - 0.0894841775 * self.a - 1.2914855480 * self.b);
        return .{
            .r = 4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
            .g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
            .b = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s,
            .alpha = self.alpha,
        };
    }

    /// The nearest color sRGB can show, by the gamut mapping of CSS Color 4:
    /// lightness and hue stay, and the color moves toward gray until cutting its
    /// channels off is a change too small to see. Cutting them off at once would
    /// change the hue.
    pub fn toColor(self: Oklab) Color {
        @setEvalBranchQuota(compile_time_branches);
        if (!(self.l > 0)) return withAlpha(black, self.alpha);
        if (self.l >= 1) return withAlpha(white, self.alpha);
        // White is the one color at full lightness, so near it a cut may move
        // the color no further than white is.
        const tolerance = @min(clip_tolerance, 1 - self.l);
        if (self.clipDistance() <= tolerance) return self.toLinear().toColor();

        // The gray at this lightness always fits, so the largest share of
        // the chroma that fits lies between none and all of it.
        var fits: f32 = 0;
        var overshoots: f32 = 1;
        for (0..gamut_search_steps) |_| {
            const share = (fits + overshoots) / 2;
            if (self.scaleChroma(share).clipDistance() <= tolerance) fits = share else overshoots = share;
        }
        return self.scaleChroma(fits).toLinear().toColor();
    }

    pub fn toOklch(self: Oklab) Oklch {
        const degrees = std.math.radiansToDegrees(std.math.atan2(self.b, self.a));
        return .{
            .l = self.l,
            .c = @sqrt(self.a * self.a + self.b * self.b),
            .h = if (degrees < 0) degrees + 360 else degrees,
            .alpha = self.alpha,
        };
    }

    fn scaleChroma(self: Oklab, share: f32) Oklab {
        return .{ .l = self.l, .a = self.a * share, .b = self.b * share, .alpha = self.alpha };
    }

    /// How far the color moves, as a distance in Oklab, when its linear
    /// channels are cut off at 0 and 1. A color sRGB can show does not move.
    fn clipDistance(self: Oklab) f32 {
        const linear = self.toLinear();
        const clipped: Oklab = .fromLinear(.{
            .r = std.math.clamp(linear.r, 0, 1),
            .g = std.math.clamp(linear.g, 0, 1),
            .b = std.math.clamp(linear.b, 0, 1),
            .alpha = linear.alpha,
        });
        const l = clipped.l - self.l;
        const a = clipped.a - self.a;
        const b = clipped.b - self.b;
        return @sqrt(l * l + a * a + b * b);
    }

    /// The Oklab distance a color may move when its channels are cut off, half
    /// of what CSS Color 4 takes for the smallest difference an eye notices.
    /// Near the blue corner the gamut's edge runs almost along the line to gray,
    /// and below 0.005 a mix that starts at blue jumps by tens of 8-bit steps. A
    /// larger tolerance only costs lightness and hue.
    const clip_tolerance = 0.01;

    /// Halving the share of the chroma this many times places it more
    /// finely than 8 bits can show.
    const gamut_search_steps = 12;
};

/// Oklab by lightness, chroma and hue, which is the `oklch()` of CSS.
pub const Oklch = struct {
    /// Lightness, from 0 for black to 1 for white.
    l: f32,
    /// Chroma, from 0 for a gray. The most vivid sRGB colors reach about 0.32.
    c: f32,
    /// In degrees, from 0 up to 360. The hue of a gray means nothing.
    h: f32,
    alpha: f32,

    /// An opaque color. `h` is in degrees and may be any angle.
    pub fn init(l: f32, c: f32, h: f32) Oklch {
        return .{ .l = l, .c = c, .h = h, .alpha = 1 };
    }

    pub fn fromColor(color: Color) Oklch {
        return Oklab.fromColor(color).toOklch();
    }

    /// The nearest color sRGB can show, found as `Oklab.toColor` finds it.
    pub fn toColor(self: Oklch) Color {
        return self.toOklab().toColor();
    }

    pub fn toOklab(self: Oklch) Oklab {
        const radians = std.math.degreesToRadians(self.h);
        return .{ .l = self.l, .a = self.c * @cos(radians), .b = self.c * @sin(radians), .alpha = self.alpha };
    }
};

/// The color `t` of the way from `a` to `b`, along a straight line in Oklab,
/// so the steps between look even and the middle keeps its lightness. `t`
/// is held between 0 and 1, where the result is `a` and `b` themselves.
///
/// Each end counts by its alpha, as in `color-mix()` of CSS, so the color of
/// a transparent end does not tint the result.
pub fn mix(a: Color, b: Color, t: f32) Color {
    if (!(t > 0)) return a;
    if (t >= 1) return b;
    const from: Oklab = .fromColor(a);
    const to: Oklab = .fromColor(b);
    const alpha = std.math.lerp(from.alpha, to.alpha, t);
    if (alpha == 0) return .transparent;
    const from_weight = from.alpha * (1 - t) / alpha;
    const to_weight = to.alpha * t / alpha;
    const mixed: Oklab = .{
        .l = from.l * from_weight + to.l * to_weight,
        .a = from.a * from_weight + to.a * to_weight,
        .b = from.b * from_weight + to.b * to_weight,
        .alpha = alpha,
    };
    return mixed.toColor();
}

/// `color` with `amount` added to its Oklab lightness, which runs from 0 for
/// black to 1 for white. Hue and alpha stay. The same amount looks like the
/// same step on any color, so one amount serves a whole palette.
pub fn lighten(color: Color, amount: f32) Color {
    var oklab: Oklab = .fromColor(color);
    oklab.l += amount;
    return oklab.toColor();
}

/// `color` with `amount` taken from its Oklab lightness. See `lighten`.
pub fn darken(color: Color, amount: f32) Color {
    return lighten(color, -amount);
}

/// Whether a side of a border sinks into the page or rises from it.
pub const Relief = enum { sunk, raised };

/// The color an inset, outset, groove or ridge border shows for `color` on a
/// side with `relief`, as WebKit's `calculateBorderStyleColor` makes it: a
/// dark color is lightened even where it sinks, and a very light one kept
/// where it rises.
pub fn borderShade(color: Color, relief: Relief) Color {
    const light = luminance(color);
    if (light <= 0.014443844) {
        const once = movedPeak(color, 0.33);
        return if (relief == .sunk) once else movedPeak(once, 0.33);
    }
    return switch (relief) {
        .sunk => movedPeak(color, -0.33),
        .raised => if (light > 0.83077) color else movedPeak(color, 0.33),
    };
}

/// `color` with its channels in the same proportion and the largest of them
/// moved `by`. Black and white, which have no proportion or no room, move as
/// WebKit's `Color::lightened` and `Color::darkened` move them.
fn movedPeak(color: Color, by: f32) Color {
    if (by > 0 and color.r == 0 and color.g == 0 and color.b == 0) return .{ .r = 84, .g = 84, .b = 84, .a = color.a };
    if (by < 0 and std.meta.eql(color, white)) return .{ .r = 171, .g = 171, .b = 171, .a = 255 };
    const largest = unitFromByte(@max(color.r, color.g, color.b));
    const factor = std.math.clamp(largest + by, 0, 1) / largest;
    return .{
        .r = byteFromUnit(unitFromByte(color.r) * factor),
        .g = byteFromUnit(unitFromByte(color.g) * factor),
        .b = byteFromUnit(unitFromByte(color.b) * factor),
        .a = color.a,
    };
}

/// `color` with its alpha replaced. `alpha` runs from 0 to 1.
pub fn withAlpha(color: Color, alpha: f32) Color {
    return .{ .r = color.r, .g = color.g, .b = color.b, .a = byteFromUnit(alpha) };
}

/// What shows where `top` is painted over `bottom`. The channels blend as
/// sRGB bytes, which is how zui's renderers blend, so the result is the
/// color on screen.
pub fn over(top: Color, bottom: Color) Color {
    const top_alpha = unitFromByte(top.a);
    const bottom_share = unitFromByte(bottom.a) * (1 - top_alpha);
    const alpha = top_alpha + bottom_share;
    if (alpha == 0) return .transparent;
    return .{
        .r = byteFromUnit((unitFromByte(top.r) * top_alpha + unitFromByte(bottom.r) * bottom_share) / alpha),
        .g = byteFromUnit((unitFromByte(top.g) * top_alpha + unitFromByte(bottom.g) * bottom_share) / alpha),
        .b = byteFromUnit((unitFromByte(top.b) * top_alpha + unitFromByte(bottom.b) * bottom_share) / alpha),
        .a = byteFromUnit(alpha),
    };
}

/// The relative luminance of WCAG 2, from 0 for black to 1 for white. Alpha
/// is ignored.
pub fn luminance(color: Color) f32 {
    // WCAG 2 writes the sRGB threshold as 0.03928 where the standard has
    // 0.04045. No 8-bit value lies between the two, so the table serves.
    return 0.2126 * linear_from_byte[color.r] + 0.7152 * linear_from_byte[color.g] + 0.0722 * linear_from_byte[color.b];
}

/// The contrast ratio of WCAG 2 between two colors, from 1 for equal
/// luminance to 21 for black and white. The order of the two does not
/// matter. WCAG 2 asks 4.5 of body text and 3 of large text.
///
/// Alpha is ignored. Put a translucent color `over` what is behind it first.
pub fn contrast(a: Color, b: Color) f32 {
    const first = luminance(a);
    const second = luminance(b);
    return (@max(first, second) + 0.05) / (@min(first, second) + 0.05);
}

/// Black or white, whichever contrasts more with `background`. The ratio is
/// never below 4.58, the square root of 21.
pub fn pickText(background: Color) Color {
    return if (contrast(black, background) >= contrast(white, background)) black else white;
}

/// The backward branches one compile-time evaluation may take. Mapping one
/// color into the gamut takes between 400 and 500, and the default of 1000
/// would stop a palette at its third color.
const compile_time_branches = 100_000;

/// The linear value of each sRGB byte. Decoding is the common direction,
/// and a lookup is exact where a power is slow.
const linear_from_byte: [256]f32 = table: {
    @setEvalBranchQuota(compile_time_branches);
    var table: [256]f32 = undefined;
    for (&table, 0..) |*linear, byte| linear.* = decode(@as(f32, @floatFromInt(byte)) / 255);
    break :table table;
};

/// The sRGB transfer function, from an encoded channel to a linear one.
fn decode(encoded: f32) f32 {
    if (encoded <= 0.04045) return encoded / 12.92;
    return std.math.pow(f32, (encoded + 0.055) / 1.055, 2.4);
}

/// The sRGB transfer function, from a linear channel to an encoded one.
fn encode(linear: f32) f32 {
    if (linear <= 0.0031308) return linear * 12.92;
    return 1.055 * std.math.pow(f32, linear, 1.0 / 2.4) - 0.055;
}

fn unitFromByte(byte: u8) f32 {
    return @as(f32, @floatFromInt(byte)) / 255;
}

/// Rounds to the nearest byte. A value outside 0 to 1 takes the nearest end,
/// and a NaN becomes 0.
fn byteFromUnit(unit: f32) u8 {
    if (!(unit > 0)) return 0;
    return @round(@min(unit, 1) * 255);
}

fn cube(x: f32) f32 {
    return x * x * x;
}

/// The largest difference between two colors in any one channel.
fn largestStep(a: Color, b: Color) u8 {
    return @max(
        @max(a.r, b.r) - @min(a.r, b.r),
        @max(a.g, b.g) - @min(a.g, b.g),
        @max(a.b, b.b) - @min(a.b, b.b),
        @max(a.a, b.a) - @min(a.a, b.a),
    );
}

/// Every color of the RGB cube whose channels are multiples of `sweep_step`,
/// which reaches both ends of each channel.
const Sweep = struct {
    index: u32 = 0,

    const sweep_step = 5;
    const per_channel = 255 / sweep_step + 1;

    fn next(sweep: *Sweep) ?Color {
        if (sweep.index == per_channel * per_channel * per_channel) return null;
        defer sweep.index += 1;
        return .{
            .r = @intCast((sweep.index % per_channel) * sweep_step),
            .g = @intCast(((sweep.index / per_channel) % per_channel) * sweep_step),
            .b = @intCast(sweep.index / (per_channel * per_channel) * sweep_step),
            .a = 255,
        };
    }
};

test Linear {
    try std.testing.expectEqual(Linear.init(0, 0, 0), Linear.fromColor(black));
    try std.testing.expectEqual(Linear.init(1, 1, 1), Linear.fromColor(white));
    // IEC 61966-2-1 gives 0.21586 for the byte 128 and 0.00304 for 10.
    const gray: Linear = .fromColor(.rgba(0x800a0080));
    try std.testing.expectApproxEqAbs(0.21586, gray.r, 1e-5);
    try std.testing.expectApproxEqAbs(0.00304, gray.g, 1e-5);
    try std.testing.expectApproxEqAbs(0.50196, gray.alpha, 1e-5);

    try std.testing.expectEqual(Color.rgb(0xff0000), (Linear{ .r = 7, .g = -1, .b = std.math.nan(f32), .alpha = 2 }).toColor());
}

test Hsl {
    const steel: Hsl = .fromColor(.rgb(0x336699));
    try std.testing.expectApproxEqAbs(210, steel.h, 1e-3);
    try std.testing.expectApproxEqAbs(0.5, steel.s, 1e-5);
    try std.testing.expectApproxEqAbs(0.4, steel.l, 1e-5);

    try std.testing.expectEqual(Hsl.init(0, 0, 0.2), Hsl.fromColor(.rgb(0x333333)));
    try std.testing.expectEqual(Color.rgb(0x008000), Hsl.init(120, 1, 0.25).toColor());
    try std.testing.expectEqual(Color.rgb(0xff00ff), Hsl.init(300 - 720, 1, 0.5).toColor());
    try std.testing.expectEqual(Color.rgb(0x4d4d4d), Hsl.init(77, 0, 0.3).toColor());
}

test Oklch {
    // The values CSS Color 4 and colorjs.io give for the corners of sRGB.
    const references = [_]struct { color: Color, l: f32, c: f32, h: f32 }{
        .{ .color = .rgb(0xff0000), .l = 0.62796, .c = 0.25768, .h = 29.234 },
        .{ .color = .rgb(0x00ff00), .l = 0.86644, .c = 0.29483, .h = 142.495 },
        .{ .color = .rgb(0x0000ff), .l = 0.45201, .c = 0.31321, .h = 264.052 },
        .{ .color = .rgb(0xffff00), .l = 0.96798, .c = 0.21101, .h = 109.769 },
        .{ .color = .rgb(0x00ffff), .l = 0.90540, .c = 0.15455, .h = 194.769 },
        .{ .color = .rgb(0xff00ff), .l = 0.70167, .c = 0.32249, .h = 328.363 },
    };
    for (references) |reference| {
        const oklch: Oklch = .fromColor(reference.color);
        try std.testing.expectApproxEqAbs(reference.l, oklch.l, 1e-4);
        try std.testing.expectApproxEqAbs(reference.c, oklch.c, 1e-4);
        try std.testing.expectApproxEqAbs(reference.h, oklch.h, 0.01);
        try std.testing.expectEqual(reference.color, Oklch.init(reference.l, reference.c, reference.h).toColor());
    }

    const white_oklch: Oklch = .fromColor(white);
    try std.testing.expectApproxEqAbs(1, white_oklch.l, 1e-5);
    try std.testing.expectApproxEqAbs(0, white_oklch.c, 1e-5);
    const black_oklch: Oklch = .fromColor(black);
    try std.testing.expectEqual(0, black_oklch.l);
    try std.testing.expectEqual(0, black_oklch.c);
}

test Oklab {
    // Red sits at a = 0.22486, b = 0.12585 in the same sources.
    const red: Oklab = .fromColor(.rgb(0xff0000));
    try std.testing.expectApproxEqAbs(0.62796, red.l, 1e-4);
    try std.testing.expectApproxEqAbs(0.22486, red.a, 1e-4);
    try std.testing.expectApproxEqAbs(0.12585, red.b, 1e-4);
}

test "every space returns the color it was given, over a sweep of the RGB cube" {
    var sweep: Sweep = .{};
    var count: u32 = 0;
    while (sweep.next()) |color| : (count += 1) {
        try std.testing.expectEqual(color, Linear.fromColor(color).toColor());
        try std.testing.expect(largestStep(color, Hsl.fromColor(color).toColor()) <= 1);
        try std.testing.expect(largestStep(color, Oklab.fromColor(color).toColor()) <= 1);
        try std.testing.expect(largestStep(color, Oklch.fromColor(color).toColor()) <= 1);
    }
    try std.testing.expectEqual(52 * 52 * 52, count);

    for (0..256) |alpha| {
        const color: Color = .{ .r = 10, .g = 200, .b = 90, .a = @intCast(alpha) };
        try std.testing.expectEqual(color.a, Linear.fromColor(color).toColor().a);
        try std.testing.expectEqual(color.a, Hsl.fromColor(color).toColor().a);
        try std.testing.expectEqual(color.a, Oklch.fromColor(color).toColor().a);
    }
}

test "a color sRGB cannot show keeps its hue and lightness and loses chroma" {
    const wanted: Oklch = .init(0.6, 0.6, 264);
    const shown: Oklch = .fromColor(wanted.toColor());
    try std.testing.expectApproxEqAbs(wanted.l, shown.l, 0.012);
    try std.testing.expectApproxEqAbs(wanted.h, shown.h, 3);
    try std.testing.expect(shown.c < wanted.c and shown.c > 0.15);

    try std.testing.expectEqual(white, Oklch.init(1.5, 0.3, 30).toColor());
    try std.testing.expectEqual(white, Oklch.init(1, 0.3, 30).toColor());
    try std.testing.expectEqual(black, Oklch.init(-0.5, 0.3, 30).toColor());
    try std.testing.expectEqual(black, Oklch.init(std.math.nan(f32), 0.3, 30).toColor());
    try std.testing.expectEqual(Color.rgba(0xffffff80), (Oklab{ .l = 2, .a = 0.1, .b = 0.1, .alpha = 0.5 }).toColor());
}

test "a color just short of full lightness is as white as one at it" {
    for ([_]Oklab{ .init(0.999999, 0.15, 0.15), .init(0.999999, -0.2, 0.1), .init(0.999999, 0.05, -0.3) }) |almost| {
        try std.testing.expectEqual(white, almost.toColor());
    }
    try std.testing.expectEqual(white, Oklch.init(0.999999, 0.2, 135).toColor());
}

test mix {
    const a: Color = .rgba(0x2563ebcc);
    const b: Color = .rgba(0xf59e0b40);
    try std.testing.expectEqual(a, mix(a, b, 0));
    try std.testing.expectEqual(b, mix(a, b, 1));
    try std.testing.expectEqual(a, mix(a, b, -3));
    try std.testing.expectEqual(b, mix(a, b, 3));
    try std.testing.expectEqual(a, mix(a, b, std.math.nan(f32)));

    try std.testing.expectEqual(Color.rgb(0x636363), mix(black, white, 0.5));
    try std.testing.expectEqual(mix(black, white, 0.25), mix(white, black, 0.75));

    try std.testing.expectEqual(Color.rgba(0xff000080), mix(.rgb(0xff0000), .rgba(0x00ff0000), 0.5));
    try std.testing.expectEqual(Color.transparent, mix(.rgba(0xff000000), .rgba(0x00ff0000), 0.5));
}

test "mix moves steadily from one end to the other" {
    var sweep: Sweep = .{};
    while (sweep.next()) |color| {
        if (sweep.index % 97 != 0) continue;
        const other: Color = .{ .r = color.b, .g = 255 - color.r, .b = color.g, .a = 255 };
        try std.testing.expect(largestStep(color, mix(color, other, 0.001)) <= 6);
        try std.testing.expect(largestStep(other, mix(color, other, 0.999)) <= 6);
        try std.testing.expect(largestStep(color, mix(color, color, 0.5)) <= 1);

        var last = Oklab.fromColor(color).l;
        const end = Oklab.fromColor(other).l;
        for (1..9) |eighth| {
            const l = Oklab.fromColor(mix(color, other, @as(f32, @floatFromInt(eighth)) / 8)).l;
            try std.testing.expect(if (end >= last) l >= last - 0.01 else l <= last + 0.01);
            last = l;
        }
    }
}

test "a mix that starts at the blue corner moves evenly" {
    const blue: Color = .rgb(0x0000ff);
    for ([_]Color{ .rgb(0x00ffff), .rgb(0xffff00), white }) |end| {
        var last = blue;
        for (1..501) |part| {
            const mixed = mix(blue, end, @as(f32, @floatFromInt(part)) / 500);
            try std.testing.expect(largestStep(last, mixed) <= 12);
            last = mixed;
        }
        try std.testing.expectEqual(end, last);
    }
}

test lighten {
    try std.testing.expectEqual(white, lighten(black, 1));
    try std.testing.expectEqual(black, darken(white, 1));
    try std.testing.expectEqual(white, lighten(.rgb(0x2563eb), 5));
    try std.testing.expectEqual(Color.rgb(0x636363), lighten(black, 0.5));

    const accent: Color = .rgba(0x2563eb99);
    try std.testing.expectEqual(accent, lighten(accent, 0));
    try std.testing.expectEqual(accent.a, lighten(accent, 0.1).a);
    try std.testing.expectApproxEqAbs(Oklab.fromColor(accent).l + 0.1, Oklab.fromColor(lighten(accent, 0.1)).l, 0.012);
    try std.testing.expectApproxEqAbs(Oklab.fromColor(accent).l - 0.1, Oklab.fromColor(darken(accent, 0.1)).l, 0.012);

    const blue: Color = .rgb(0x0000ff);
    const lighter: Oklch = .fromColor(lighten(blue, 0.3));
    try std.testing.expectApproxEqAbs(Oklch.fromColor(blue).l + 0.3, lighter.l, 0.012);
    try std.testing.expectApproxEqAbs(Oklch.fromColor(blue).h, lighter.h, 3);
}

test withAlpha {
    try std.testing.expectEqual(Color.rgba(0x11223380), withAlpha(.rgb(0x112233), 0.5));
    try std.testing.expectEqual(Color.rgba(0x112233ff), withAlpha(.rgba(0x11223300), 1));
    try std.testing.expectEqual(Color.rgba(0x11223300), withAlpha(.rgb(0x112233), -1));
    try std.testing.expectEqual(Color.rgba(0x112233ff), withAlpha(.rgb(0x112233), 9));
}

test over {
    const bottom: Color = .rgba(0x10203040);
    try std.testing.expectEqual(Color.rgb(0xabcdef), over(.rgb(0xabcdef), bottom));
    try std.testing.expectEqual(bottom, over(.rgba(0xabcdef00), bottom));
    try std.testing.expectEqual(Color.transparent, over(.rgba(0xabcdef00), .rgba(0x10203000)));

    try std.testing.expectEqual(Color.rgb(0x7f7f7f), over(.rgba(0x00000080), white));
    try std.testing.expectEqual(Color.rgba(0xaa0055c0), over(.rgba(0xff000080), .rgba(0x0000ff80)));
}

test contrast {
    try std.testing.expectApproxEqAbs(21, contrast(black, white), 1e-4);
    try std.testing.expectApproxEqAbs(21, contrast(white, black), 1e-4);
    try std.testing.expectEqual(1, contrast(.rgb(0x2563eb), .rgb(0x2563eb)));
    // WCAG's own example of the edge: #767676 on white passes 4.5 and
    // #777777 does not.
    try std.testing.expectApproxEqAbs(4.54, contrast(.rgb(0x767676), white), 0.005);
    try std.testing.expectApproxEqAbs(4.48, contrast(.rgb(0x777777), white), 0.005);
    try std.testing.expectEqual(contrast(.rgb(0x112233), white), contrast(.rgba(0x11223300), white));

    try std.testing.expectApproxEqAbs(0.2126, luminance(.rgb(0xff0000)), 1e-6);
    try std.testing.expectApproxEqAbs(0.7152, luminance(.rgb(0x00ff00)), 1e-6);
    try std.testing.expectApproxEqAbs(0.0722, luminance(.rgb(0x0000ff)), 1e-6);
}

test pickText {
    try std.testing.expectEqual(black, pickText(white));
    try std.testing.expectEqual(white, pickText(black));
    try std.testing.expectEqual(white, pickText(.rgb(0x2563eb)));
    try std.testing.expectEqual(black, pickText(.rgb(0xfacc15)));

    var sweep: Sweep = .{};
    while (sweep.next()) |background| {
        const text = pickText(background);
        try std.testing.expect(contrast(text, background) >= 4.58);
        try std.testing.expect(contrast(text, background) >= contrast(if (text.r == 0) white else black, background));
    }
}

/// A palette that goes through every operation here, as an app's would.
fn examplePalette(seed: Color) [10]Color {
    const hsl: Hsl = .fromColor(seed);
    const oklch: Oklch = .fromColor(seed);
    return .{
        Linear.fromColor(seed).toColor(),
        Hsl.init(hsl.h + 180, hsl.s, hsl.l).toColor(),
        Oklch.init(oklch.l, oklch.c, oklch.h + 120).toColor(),
        Oklch.init(0.9, 0.4, oklch.h).toColor(),
        lighten(seed, 0.07),
        darken(seed, 0.07),
        mix(seed, white, 0.35),
        withAlpha(seed, 0.4),
        over(withAlpha(seed, 0.4), black),
        pickText(seed),
    };
}

test "a palette computed at compile time equals the same one computed at run time" {
    const seeds = comptime [_]Color{ .rgb(0x2563eb), .rgb(0xf59e0b), .rgb(0x10b981), .rgb(0x18181b), .rgb(0xfafafa), .rgba(0xdb277780) };
    const at_compile_time = comptime palettes: {
        var palettes: [seeds.len][10]Color = undefined;
        for (&palettes, seeds) |*palette, seed| palette.* = examplePalette(seed);
        break :palettes palettes;
    };
    // The seeds reach the run-time call through a variable, so that nothing
    // can fold it into a constant.
    var runtime_seeds = seeds;
    _ = &runtime_seeds;
    for (at_compile_time, runtime_seeds) |palette, seed| {
        try std.testing.expectEqual(palette, examplePalette(seed));
    }
    try std.testing.expect(largestStep(at_compile_time[0][4], at_compile_time[0][5]) > 20);
}

test "a border's shades keep the proportion of its channels, and black is lightened where it sinks" {
    // WebKit scales #808080 by (0.502 - 0.33) / 0.502 and (0.502 + 0.33) / 0.502.
    try std.testing.expectEqual(Color.rgb(0x2c2c2c), borderShade(.rgb(0x808080), .sunk));
    try std.testing.expectEqual(Color.rgb(0xd4d4d4), borderShade(.rgb(0x808080), .raised));
    try std.testing.expectEqual(Color.rgb(0x002c00), borderShade(.rgb(0x008000), .sunk));
    try std.testing.expectEqual(Color.rgb(0x545454), borderShade(black, .sunk));
    try std.testing.expectEqual(Color.rgb(0xa8a8a8), borderShade(black, .raised));
    try std.testing.expectEqual(white, borderShade(white, .raised));
}
