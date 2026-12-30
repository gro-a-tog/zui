//! Every color of CSS Color Level 4, with `color-mix()`, relative colors,
//! `light-dark()` and `contrast-color()` of Level 5, and the spaces of
//! `color()` that css-color-hdr adds, converted to sRGB in f64 by the
//! matrices of css-color-4's sample code. Sections cited are css-color-4's
//! unless css-color-5 is named. A color that needs the element
//! parses as `Parsed.context` until a `Context` gives it.

const std = @import("std");
const geometry = @import("../geometry.zig");
const spaces = @import("../color.zig");
const tokenizer = @import("tokenizer.zig");
const values = @import("values.zig");
const Color = geometry.Color;
const Reader = values.Reader;

/// The color spaces CSS names: those of `color()` (§predefined), and those
/// of the color functions.
pub const Space = enum(u8) {
    srgb,
    srgb_linear,
    display_p3,
    display_p3_linear,
    a98_rgb,
    prophoto_rgb,
    rec2020,
    rec2100_pq,
    rec2100_hlg,
    rec2100_linear,
    xyz_d50,
    xyz_d65,
    lab,
    lch,
    oklab,
    oklch,
    hsl,
    hwb,

    /// The space an ident of `color()` or of `<color-space>` names, with
    /// `xyz` for `xyz-d65`.
    pub fn parse(raw: []const u8) ?Space {
        var buffer: [24]u8 = undefined;
        var len: usize = 0;
        var it: tokenizer.CodePoints = .{ .raw = raw };
        while (it.next()) |c| {
            if (len == buffer.len or c > 0x7f) return null;
            buffer[len] = if (c == '-') '_' else std.ascii.toLower(@intCast(c));
            len += 1;
        }
        const name = buffer[0..len];
        if (std.mem.eql(u8, name, "xyz")) return .xyz_d65;
        return std.meta.stringToEnum(Space, name);
    }

    /// Whether it gives a color by a hue angle (§color-type).
    pub fn isPolar(space: Space) bool {
        return switch (space) {
            .hsl, .hwb, .lch, .oklch => true,
            else => false,
        };
    }

    /// The index of its hue, for a polar space.
    fn hueIndex(space: Space) ?usize {
        return switch (space) {
            .hsl, .hwb => 0,
            .lch, .oklch => 2,
            else => null,
        };
    }

    /// What each component is, for carrying missing components forward
    /// (§interpolation-missing).
    fn categories(space: Space) [3]Category {
        return switch (space) {
            .lab, .oklab => .{ .lightness, .opponent_a, .opponent_b },
            .lch, .oklch => .{ .lightness, .colorfulness, .hue },
            .hsl => .{ .hue, .colorfulness, .lightness },
            .hwb => .{ .hue, .whiteness, .blackness },
            else => .{ .reds, .greens, .blues },
        };
    }
};

/// The analogous components of §interpolation-missing. HWB's whiteness and
/// blackness have no analog, so each is a category of its own.
const Category = enum { reds, greens, blues, lightness, colorfulness, hue, opponent_a, opponent_b, whiteness, blackness };

/// A color whose value has a colorimetric meaning: three components in a
/// color space and an alpha, any of which may be missing (§missing). A
/// missing component counts as zero, except where colors interpolate.
pub const Absolute = struct {
    space: Space,
    components: [3]f64,
    alpha: f64 = 1,
    /// Which of the three components and the alpha are `none`.
    missing: [4]bool = @splat(false),

    pub fn init(space: Space, c0: f64, c1: f64, c2: f64, alpha: f64) Absolute {
        return .{ .space = space, .components = .{ c0, c1, c2 }, .alpha = alpha };
    }

    /// An sRGB color from zui's bytes.
    pub fn fromColor(color: Color) Absolute {
        return .init(.srgb, unit(color.r), unit(color.g), unit(color.b), unit(color.a));
    }

    /// The color in zui's 8-bit sRGB, mapped into the gamut if sRGB cannot
    /// show it. A missing component counts as zero.
    pub fn toColor(color: Absolute) Color {
        const alpha = if (color.missing[3]) 0 else std.math.clamp(color.alpha, 0, 1);
        const c = color.present();
        const gamma: [3]f64 = switch (color.space) {
            .srgb => c,
            .hsl => hslToRgb(c),
            .hwb => hwbToRgb(c),
            else => gamma: {
                const xyz = toXyz(color.space, c);
                const linear = multiply(xyz_to_linear_srgb, xyz);
                if (!inUnitRange(linear)) {
                    const lab = xyzToOklab(xyz);
                    const mapped: spaces.Oklab = .{ .l = @floatCast(lab[0]), .a = @floatCast(lab[1]), .b = @floatCast(lab[2]), .alpha = @floatCast(alpha) };
                    return mapped.toColor();
                }
                break :gamma .{ srgbEncode(linear[0]), srgbEncode(linear[1]), srgbEncode(linear[2]) };
            },
        };
        if (!inUnitRange(gamma)) {
            // An sRGB color with a channel out of range, from `color(srgb)`,
            // or from an HSL lightness past 100%.
            return Absolute.init(.srgb, gamma[0], gamma[1], gamma[2], alpha).convert(.oklab).toColorMapped();
        }
        return .{ .r = byte(gamma[0]), .g = byte(gamma[1]), .b = byte(gamma[2]), .a = byte(alpha) };
    }

    fn toColorMapped(color: Absolute) Color {
        const mapped: spaces.Oklab = .{
            .l = @floatCast(color.components[0]),
            .a = @floatCast(color.components[1]),
            .b = @floatCast(color.components[2]),
            .alpha = @floatCast(std.math.clamp(color.alpha, 0, 1)),
        };
        return mapped.toColor();
    }

    /// One of the three components, or the alpha at 3.
    fn channel(color: Absolute, i: usize) f64 {
        return if (i == 3) color.alpha else color.components[i];
    }

    fn setChannel(color: *Absolute, i: usize, value: f64) void {
        if (i == 3) color.alpha = value else color.components[i] = value;
    }

    /// The components, with zero for a missing one.
    fn present(color: Absolute) [3]f64 {
        var c = color.components;
        for (&c, color.missing[0..3]) |*value, is_missing| {
            if (is_missing) value.* = 0;
        }
        return c;
    }

    /// The same color in another space (§color-conversion). A conversion
    /// into a polar space makes a powerless hue missing (§powerless), and one
    /// out of it starts from a gray where the hue was; a color already in
    /// `space` is returned as it is.
    pub fn convert(color: Absolute, space: Space) Absolute {
        if (color.space == space) return color;
        const xyz = toXyz(color.space, color.present());
        var result: Absolute = .{ .space = space, .components = fromXyz(space, xyz), .alpha = color.alpha };
        result.missing[3] = color.missing[3];
        result.markPowerless();
        return result;
    }

    /// Changes powerless components to missing, with the epsilons of each
    /// polar space and the steps §powerless gives, as its sample code does.
    fn markPowerless(color: *Absolute) void {
        const c = &color.components;
        switch (color.space) {
            .hsl => if (c[1] <= 0.001) {
                color.missing[0] = true;
                if (c[1] > 0) c[1] = 0;
            },
            .hwb => if (c[1] + c[2] >= 99.999) {
                color.missing[0] = true;
                if (c[1] + c[2] < 100) c[2] = 100 - c[1];
            },
            .lch => if (c[1] <= 0.0015) {
                color.missing[2] = true;
                if (c[1] > 0) c[1] = 0;
            },
            .oklch => if (c[1] <= 0.000004) {
                color.missing[2] = true;
                if (c[1] > 0) c[1] = 0;
            },
            else => {},
        }
        if (color.space.hueIndex()) |h| {
            if (std.math.isNan(c[h])) {
                c[h] = 0;
                color.missing[h] = true;
            }
        }
    }
};

/// What a color that is not absolute needs: the element's `color` for
/// `currentcolor`, the colors of the scheme for the system colors, and the
/// scheme itself for `light-dark()`.
pub const Context = struct {
    /// The used value of the element's `color` property.
    current: ?Absolute = null,
    system: ?*const System = null,
    /// The element's used color scheme (css-color-adjust-1
    /// §color-scheme-prop).
    scheme: ?Scheme = null,
};

/// The color schemes that `light-dark()` and the system colors choose
/// between.
pub const Scheme = enum(u1) { light, dark };

/// The colors of a color scheme's system colors.
pub const System = std.EnumArray(SystemColor, Color);

/// The system colors of §css-system-colors.
pub const SystemColor = enum(u8) {
    accent_color,
    accent_color_text,
    active_text,
    button_border,
    button_face,
    button_text,
    canvas,
    canvas_text,
    field,
    field_text,
    gray_text,
    highlight,
    highlight_text,
    link_text,
    mark,
    mark_text,
    selected_item,
    selected_item_text,
    visited_text,
};

/// A color as it is read.
pub const Parsed = union(enum) {
    /// A color with a colorimetric meaning, or one the context resolved.
    absolute: Absolute,
    /// `currentcolor` alone, which the context did not resolve. In the
    /// `color` property it is the inherited color (§resolving-other-colors).
    current,
    /// A system color, or a color that holds `currentcolor` or one, which
    /// the context did not resolve.
    context,
};

/// Whether the value `tokens` holds a color for which `isModern` is true.
pub fn holdsModern(tokens: []const tokenizer.Token, source: []const u8) bool {
    return for (0..tokens.len) |i| {
        if (isModern(tokens[i..], source)) break true;
    } else false;
}

/// Whether `tokens` begins with a color in a syntax past the legacy ones of
/// sRGB: hex, a name, `rgb()`, `hsl()` and `hwb()`, none of them relative to
/// another color (css-color-4 §12.1). It mixes with any other in Oklab where
/// nothing names a space.
pub fn isModern(tokens: []const tokenizer.Token, source: []const u8) bool {
    if (tokens.len == 0 or tokens[0].tag != .function) return false;
    const name = tokens[0].loc.slice(source);
    switch (colorFunction(name[0 .. name.len - 1]) orelse return false) {
        .lab, .lch, .oklab, .oklch, .color, .color_mix => return true,
        else => {},
    }
    const first = for (tokens[1..]) |token| {
        if (token.tag != .whitespace) break token;
    } else return false;
    return first.tag == .ident and tokenizer.eqlKeyword(first.loc.slice(source), "from");
}

/// Reads one `<color>`. Returns null when the tokens are not one, having
/// read what it looked at.
pub fn parse(r: *Reader, context: Context) ?Parsed {
    const token = r.next() orelse return null;
    switch (token.tag) {
        .hash => return .{ .absolute = hex(r.text(token)[1..]) orelse return null },
        .ident => {
            const name = r.text(token);
            if (tokenizer.eqlKeyword(name, "currentcolor")) return if (context.current) |current| .{ .absolute = current } else .current;
            if (tokenizer.eqlKeyword(name, "transparent")) return .{ .absolute = .init(.srgb, 0, 0, 0, 0) };
            if (named(name)) |value| return .{ .absolute = .fromColor(.rgb(value)) };
            const system = systemColor(name) orelse return null;
            const palette = context.system orelse return .context;
            return .{ .absolute = .fromColor(palette.get(system)) };
        },
        .function => {
            const name = r.functionName(token);
            const function = colorFunction(name) orelse return null;
            const is_relative = function.isRelative() and r.isKeyword("from");
            const found: ?Parsed = if (is_relative) relative(r, function, context) else switch (function) {
                .rgb, .rgba => .{ .absolute = rgb(r) orelse return null },
                .hsl, .hsla => .{ .absolute = hsl(r) orelse return null },
                .hwb => .{ .absolute = cylindrical(r, .hwb) orelse return null },
                .lab => .{ .absolute = rectangular(r, .lab) orelse return null },
                .lch => .{ .absolute = cylindrical(r, .lch) orelse return null },
                .oklab => .{ .absolute = rectangular(r, .oklab) orelse return null },
                .oklch => .{ .absolute = cylindrical(r, .oklch) orelse return null },
                .color => .{ .absolute = predefined(r) orelse return null },
                .alpha => withAlpha(r, context),
                .color_mix => mix(r, context),
                .light_dark => lightDark(r, context),
                .contrast_color => contrastColor(r, context),
            };
            return if (r.is_waiting and found != null) .context else found;
        },
        else => return null,
    }
}

/// Reads a color and resolves it with `context` to zui's `Color`, or
/// returns null when the tokens are no color or the context does not
/// resolve it.
pub fn parseColor(r: *Reader, context: Context) ?Color {
    return switch (parse(r, context) orelse return null) {
        .absolute => |absolute| absolute.toColor(),
        .current, .context => null,
    };
}

const ColorFunction = enum {
    rgb,
    rgba,
    hsl,
    hsla,
    hwb,
    lab,
    lch,
    oklab,
    oklch,
    color,
    alpha,
    color_mix,
    light_dark,
    contrast_color,

    /// Whether it takes the relative syntax of css-color-5 §relative-colors.
    fn isRelative(function: ColorFunction) bool {
        return switch (function) {
            .alpha, .color_mix, .light_dark, .contrast_color => false,
            else => true,
        };
    }

    /// The space whose components it writes, or null for `color()`, which
    /// names its space.
    fn space(function: ColorFunction) ?Space {
        return switch (function) {
            .rgb, .rgba => .srgb,
            .hsl, .hsla => .hsl,
            .hwb => .hwb,
            .lab => .lab,
            .lch => .lch,
            .oklab => .oklab,
            .oklch => .oklch,
            .color, .alpha, .color_mix, .light_dark, .contrast_color => null,
        };
    }
};

fn colorFunction(raw: []const u8) ?ColorFunction {
    inline for (@typeInfo(ColorFunction).@"enum".field_names) |field| {
        if (tokenizer.eqlKeyword(raw, comptime cssName(field, '-'))) return @field(ColorFunction, field);
    }
    return null;
}

/// A field's name as CSS writes it: each `_` replaced by `with`, or left
/// out when `with` is 0.
fn cssName(comptime field: []const u8, comptime with: u8) []const u8 {
    comptime {
        var name: [field.len]u8 = undefined;
        var len: usize = 0;
        for (field) |c| {
            if (c == '_' and with == 0) continue;
            name[len] = if (c == '_') with else c;
            len += 1;
        }
        const final = name[0..len].*;
        return &final;
    }
}

/// A color of 3, 4, 6 or 8 hexadecimal digits (§hex-notation).
fn hex(raw: []const u8) ?Absolute {
    var digits: [8]u8 = undefined;
    var len: usize = 0;
    var it: tokenizer.CodePoints = .{ .raw = raw };
    while (it.next()) |c| {
        if (len == digits.len or c > 0x7f or !std.ascii.isHex(@intCast(c))) return null;
        digits[len] = std.fmt.charToDigit(@intCast(c), 16) catch unreachable;
        len += 1;
    }
    var channels: [4]u8 = .{ 0, 0, 0, 255 };
    switch (len) {
        3, 4 => for (digits[0..len], 0..) |d, i| {
            channels[i] = d * 0x11;
        },
        6, 8 => for (0..len / 2) |i| {
            channels[i] = digits[2 * i] * 16 + digits[2 * i + 1];
        },
        else => return null,
    }
    return .fromColor(.{ .r = channels[0], .g = channels[1], .b = channels[2], .a = channels[3] });
}

/// The named colors of §named-colors, from its table.
const named_colors = std.StaticStringMap(u24).initComptime(.{
    .{ "aliceblue", 0xf0f8ff },
    .{ "antiquewhite", 0xfaebd7 },
    .{ "aqua", 0x00ffff },
    .{ "aquamarine", 0x7fffd4 },
    .{ "azure", 0xf0ffff },
    .{ "beige", 0xf5f5dc },
    .{ "bisque", 0xffe4c4 },
    .{ "black", 0x000000 },
    .{ "blanchedalmond", 0xffebcd },
    .{ "blue", 0x0000ff },
    .{ "blueviolet", 0x8a2be2 },
    .{ "brown", 0xa52a2a },
    .{ "burlywood", 0xdeb887 },
    .{ "cadetblue", 0x5f9ea0 },
    .{ "chartreuse", 0x7fff00 },
    .{ "chocolate", 0xd2691e },
    .{ "coral", 0xff7f50 },
    .{ "cornflowerblue", 0x6495ed },
    .{ "cornsilk", 0xfff8dc },
    .{ "crimson", 0xdc143c },
    .{ "cyan", 0x00ffff },
    .{ "darkblue", 0x00008b },
    .{ "darkcyan", 0x008b8b },
    .{ "darkgoldenrod", 0xb8860b },
    .{ "darkgray", 0xa9a9a9 },
    .{ "darkgreen", 0x006400 },
    .{ "darkgrey", 0xa9a9a9 },
    .{ "darkkhaki", 0xbdb76b },
    .{ "darkmagenta", 0x8b008b },
    .{ "darkolivegreen", 0x556b2f },
    .{ "darkorange", 0xff8c00 },
    .{ "darkorchid", 0x9932cc },
    .{ "darkred", 0x8b0000 },
    .{ "darksalmon", 0xe9967a },
    .{ "darkseagreen", 0x8fbc8f },
    .{ "darkslateblue", 0x483d8b },
    .{ "darkslategray", 0x2f4f4f },
    .{ "darkslategrey", 0x2f4f4f },
    .{ "darkturquoise", 0x00ced1 },
    .{ "darkviolet", 0x9400d3 },
    .{ "deeppink", 0xff1493 },
    .{ "deepskyblue", 0x00bfff },
    .{ "dimgray", 0x696969 },
    .{ "dimgrey", 0x696969 },
    .{ "dodgerblue", 0x1e90ff },
    .{ "firebrick", 0xb22222 },
    .{ "floralwhite", 0xfffaf0 },
    .{ "forestgreen", 0x228b22 },
    .{ "fuchsia", 0xff00ff },
    .{ "gainsboro", 0xdcdcdc },
    .{ "ghostwhite", 0xf8f8ff },
    .{ "gold", 0xffd700 },
    .{ "goldenrod", 0xdaa520 },
    .{ "gray", 0x808080 },
    .{ "green", 0x008000 },
    .{ "greenyellow", 0xadff2f },
    .{ "grey", 0x808080 },
    .{ "honeydew", 0xf0fff0 },
    .{ "hotpink", 0xff69b4 },
    .{ "indianred", 0xcd5c5c },
    .{ "indigo", 0x4b0082 },
    .{ "ivory", 0xfffff0 },
    .{ "khaki", 0xf0e68c },
    .{ "lavender", 0xe6e6fa },
    .{ "lavenderblush", 0xfff0f5 },
    .{ "lawngreen", 0x7cfc00 },
    .{ "lemonchiffon", 0xfffacd },
    .{ "lightblue", 0xadd8e6 },
    .{ "lightcoral", 0xf08080 },
    .{ "lightcyan", 0xe0ffff },
    .{ "lightgoldenrodyellow", 0xfafad2 },
    .{ "lightgray", 0xd3d3d3 },
    .{ "lightgreen", 0x90ee90 },
    .{ "lightgrey", 0xd3d3d3 },
    .{ "lightpink", 0xffb6c1 },
    .{ "lightsalmon", 0xffa07a },
    .{ "lightseagreen", 0x20b2aa },
    .{ "lightskyblue", 0x87cefa },
    .{ "lightslategray", 0x778899 },
    .{ "lightslategrey", 0x778899 },
    .{ "lightsteelblue", 0xb0c4de },
    .{ "lightyellow", 0xffffe0 },
    .{ "lime", 0x00ff00 },
    .{ "limegreen", 0x32cd32 },
    .{ "linen", 0xfaf0e6 },
    .{ "magenta", 0xff00ff },
    .{ "maroon", 0x800000 },
    .{ "mediumaquamarine", 0x66cdaa },
    .{ "mediumblue", 0x0000cd },
    .{ "mediumorchid", 0xba55d3 },
    .{ "mediumpurple", 0x9370db },
    .{ "mediumseagreen", 0x3cb371 },
    .{ "mediumslateblue", 0x7b68ee },
    .{ "mediumspringgreen", 0x00fa9a },
    .{ "mediumturquoise", 0x48d1cc },
    .{ "mediumvioletred", 0xc71585 },
    .{ "midnightblue", 0x191970 },
    .{ "mintcream", 0xf5fffa },
    .{ "mistyrose", 0xffe4e1 },
    .{ "moccasin", 0xffe4b5 },
    .{ "navajowhite", 0xffdead },
    .{ "navy", 0x000080 },
    .{ "oldlace", 0xfdf5e6 },
    .{ "olive", 0x808000 },
    .{ "olivedrab", 0x6b8e23 },
    .{ "orange", 0xffa500 },
    .{ "orangered", 0xff4500 },
    .{ "orchid", 0xda70d6 },
    .{ "palegoldenrod", 0xeee8aa },
    .{ "palegreen", 0x98fb98 },
    .{ "paleturquoise", 0xafeeee },
    .{ "palevioletred", 0xdb7093 },
    .{ "papayawhip", 0xffefd5 },
    .{ "peachpuff", 0xffdab9 },
    .{ "peru", 0xcd853f },
    .{ "pink", 0xffc0cb },
    .{ "plum", 0xdda0dd },
    .{ "powderblue", 0xb0e0e6 },
    .{ "purple", 0x800080 },
    .{ "rebeccapurple", 0x663399 },
    .{ "red", 0xff0000 },
    .{ "rosybrown", 0xbc8f8f },
    .{ "royalblue", 0x4169e1 },
    .{ "saddlebrown", 0x8b4513 },
    .{ "salmon", 0xfa8072 },
    .{ "sandybrown", 0xf4a460 },
    .{ "seagreen", 0x2e8b57 },
    .{ "seashell", 0xfff5ee },
    .{ "sienna", 0xa0522d },
    .{ "silver", 0xc0c0c0 },
    .{ "skyblue", 0x87ceeb },
    .{ "slateblue", 0x6a5acd },
    .{ "slategray", 0x708090 },
    .{ "slategrey", 0x708090 },
    .{ "snow", 0xfffafa },
    .{ "springgreen", 0x00ff7f },
    .{ "steelblue", 0x4682b4 },
    .{ "tan", 0xd2b48c },
    .{ "teal", 0x008080 },
    .{ "thistle", 0xd8bfd8 },
    .{ "tomato", 0xff6347 },
    .{ "turquoise", 0x40e0d0 },
    .{ "violet", 0xee82ee },
    .{ "wheat", 0xf5deb3 },
    .{ "white", 0xffffff },
    .{ "whitesmoke", 0xf5f5f5 },
    .{ "yellow", 0xffff00 },
    .{ "yellowgreen", 0x9acd32 },
});

/// The sRGB value of a named color, compared ASCII case-insensitively with
/// escapes decoded.
fn named(raw: []const u8) ?u24 {
    var buffer: [20]u8 = undefined;
    const name = lowercase(raw, &buffer) orelse return null;
    return named_colors.get(name);
}

/// The system color a keyword names, with each deprecated system color as
/// the system color §deprecated-system-colors maps it to.
pub fn systemColor(raw: []const u8) ?SystemColor {
    if (std.mem.findScalar(u8, raw, '\\') == null) return system_names.get(raw);
    var buffer: [20]u8 = undefined;
    return system_names.get(lowercase(raw, &buffer) orelse return null);
}

/// The keywords of the system colors and of the deprecated ones, compared
/// as CSS compares keywords.
const system_names = std.StaticStringMapWithEql(SystemColor, std.static_string_map.eqlAsciiIgnoreCase).initComptime(names: {
    const deprecated = .{
        .{ "activeborder", SystemColor.button_border },      .{ "activecaption", SystemColor.canvas },         .{ "appworkspace", SystemColor.canvas },
        .{ "background", SystemColor.canvas },               .{ "buttonhighlight", SystemColor.button_face },  .{ "buttonshadow", SystemColor.button_face },
        .{ "captiontext", SystemColor.canvas_text },         .{ "inactiveborder", SystemColor.button_border }, .{ "inactivecaption", SystemColor.canvas },
        .{ "inactivecaptiontext", SystemColor.gray_text },   .{ "infobackground", SystemColor.canvas },        .{ "infotext", SystemColor.canvas_text },
        .{ "menu", SystemColor.canvas },                     .{ "menutext", SystemColor.canvas_text },         .{ "scrollbar", SystemColor.canvas },
        .{ "threeddarkshadow", SystemColor.button_border },  .{ "threedface", SystemColor.button_face },       .{ "threedhighlight", SystemColor.button_border },
        .{ "threedlightshadow", SystemColor.button_border }, .{ "threedshadow", SystemColor.button_border },   .{ "window", SystemColor.canvas },
        .{ "windowframe", SystemColor.button_border },       .{ "windowtext", SystemColor.canvas_text },
    };
    const fields = @typeInfo(SystemColor).@"enum".field_names;
    var list: [deprecated.len + fields.len]struct { []const u8, SystemColor } = undefined;
    for (deprecated, 0..) |entry, i| list[i] = .{ entry[0], entry[1] };
    for (fields, deprecated.len..) |field, i| list[i] = .{ cssName(field, 0), @field(SystemColor, field) };
    break :names list;
});

/// An ident lowercased into `buffer`, or null when it is longer or not
/// ASCII.
fn lowercase(raw: []const u8, buffer: []u8) ?[]const u8 {
    var len: usize = 0;
    var it: tokenizer.CodePoints = .{ .raw = raw };
    while (it.next()) |c| {
        if (len == buffer.len or c > 0x7f) return null;
        buffer[len] = std.ascii.toLower(@intCast(c));
        len += 1;
    }
    return buffer[0..len];
}

/// One component of a color function: `none`, a number, or a percentage.
const Component = union(enum) {
    none,
    number: f64,
    percent: f64,

    /// Its number, with a percentage scaled by the percent reference range
    /// where 100% is `hundred`, and zero for `none`.
    fn scaled(c: Component, hundred: f64) f64 {
        return switch (c) {
            .none => 0,
            .number => |n| n,
            .percent => |p| p / 100 * hundred,
        };
    }
};

/// Reads one component that `accepts` takes, or `none` when `allow_none`.
fn component(r: *Reader, accepts: values.Accepts, allow_none: bool) ?Component {
    if (allow_none and r.isKeyword("none")) return .none;
    const start = r.index;
    var table: values.Table = .{ .nodes = &.{} };
    const value = values.parse(r, accepts, &table) orelse return null;
    const numeric = switch (value) {
        .numeric => |n| n,
        // The sign of a length that needs context, say. Whether it is a
        // number is known.
        .calc => {
            r.is_waiting = true;
            const end = r.index;
            defer r.index = end;
            r.index = start;
            var numbers = accepts;
            numbers.percentages = .none;
            return if (values.parse(r, numbers, &table) == null) .{ .percent = 0 } else .{ .number = 0 };
        },
    };
    return switch (numeric.unit) {
        .percent => .{ .percent = numeric.value },
        else => .{ .number = numeric.value },
    };
}

/// A hue in degrees, normalized to [0, 360) (§hue-syntax).
fn hue(c: Component) f64 {
    const degrees = c.scaled(0);
    if (std.math.isInf(degrees) or std.math.isNan(degrees)) return 0;
    return @mod(degrees, 360);
}

/// `/ <alpha-value>` in the modern syntax, or nothing.
fn modernAlpha(r: *Reader) ?Component {
    if (!r.isDelim('/')) return .{ .number = 1 };
    return component(r, .number_percentage, true);
}

fn alphaOf(c: Component) f64 {
    return std.math.clamp(c.scaled(1), 0, 1);
}

/// `rgb()` and `rgba()` (§rgb-functions), in the legacy syntax with commas
/// and all numbers or all percentages, or in the modern one.
fn rgb(r: *Reader) ?Absolute {
    const first = component(r, .number_percentage, true) orelse return null;
    var channels: [3]Component = .{ first, undefined, undefined };
    var alpha: Component = .{ .number = 1 };
    if (r.isComma()) {
        if (first == .none) return null;
        channels[1] = component(r, .number_percentage, false) orelse return null;
        if (!r.isComma()) return null;
        channels[2] = component(r, .number_percentage, false) orelse return null;
        for (channels[1..]) |c| {
            if (std.meta.activeTag(c) != std.meta.activeTag(first)) return null;
        }
        if (r.isComma()) alpha = component(r, .number_percentage, false) orelse return null;
    } else {
        for (channels[1..]) |*c| c.* = component(r, .number_percentage, true) orelse return null;
        alpha = modernAlpha(r) orelse return null;
    }
    if (!r.isClose()) return null;
    return build(.srgb, false, channels, alpha);
}

/// `hsl()` and `hsla()` (§the-hsl-notation): the legacy syntax takes
/// percentages for saturation and lightness, the modern one numbers too.
fn hsl(r: *Reader) ?Absolute {
    const h = component(r, .hue, true) orelse return null;
    var s: Component = undefined;
    var l: Component = undefined;
    var alpha: Component = .{ .number = 1 };
    const percentage: values.Accepts = .{ .percentages = .raw };
    if (r.isComma()) {
        if (h == .none) return null;
        s = component(r, percentage, false) orelse return null;
        if (!r.isComma()) return null;
        l = component(r, percentage, false) orelse return null;
        if (r.isComma()) alpha = component(r, .number_percentage, false) orelse return null;
    } else {
        s = component(r, .number_percentage, true) orelse return null;
        l = component(r, .number_percentage, true) orelse return null;
        alpha = modernAlpha(r) orelse return null;
    }
    if (!r.isClose()) return null;
    return build(.hsl, false, .{ h, s, l }, alpha);
}

/// `hwb()`, `lch()` and `oklch()`: a hue, and two components whose
/// percentages are of the ranges §the-hwb-notation and §specifying-lab-lch
/// give.
fn cylindrical(r: *Reader, space: Space) ?Absolute {
    var c: [3]Component = undefined;
    for (&c, 0..) |*slot, i| slot.* = component(r, if (space.hueIndex() == i) .hue else .number_percentage, true) orelse return null;
    const alpha = modernAlpha(r) orelse return null;
    if (!r.isClose()) return null;
    return build(space, false, c, alpha);
}

/// `lab()` and `oklab()` (§specifying-lab-lch, §specifying-oklab-oklch).
fn rectangular(r: *Reader, space: Space) ?Absolute {
    var c: [3]Component = undefined;
    for (&c) |*slot| slot.* = component(r, .number_percentage, true) orelse return null;
    const alpha = modernAlpha(r) orelse return null;
    if (!r.isClose()) return null;
    return build(space, false, c, alpha);
}

/// `color()` (§color-function): a predefined space and its three
/// components, where 100% is 1. A component out of range is kept, and the
/// color mapped into the gamut when it is shown. A space CSS does not
/// define makes the function invalid, as its grammar has it.
fn predefined(r: *Reader) ?Absolute {
    const space = predefinedSpace(r) orelse return null;
    var c: [3]Component = undefined;
    for (&c) |*slot| slot.* = component(r, .number_percentage, true) orelse return null;
    const alpha = modernAlpha(r) orelse return null;
    if (!r.isClose()) return null;
    return build(space, true, c, alpha);
}

/// The space `color()` names next: one of §predefined, since a space CSS
/// does not define there makes the function invalid, as its grammar has it.
fn predefinedSpace(r: *Reader) ?Space {
    const token = r.next() orelse return null;
    if (token.tag != .ident) return null;
    const space = Space.parse(r.text(token)) orelse return null;
    return switch (space) {
        .lab, .lch, .oklab, .oklch, .hsl, .hwb => null,
        else => space,
    };
}

/// The color a function of `space` makes of its three components and its
/// alpha, each scaled by the percent reference range of its place and
/// clamped where that function clamps it: `rgb()`'s channels, where 100% is
/// 255, to 0 to 255, a saturation, a chroma and a lightness to their
/// ranges. `in_color` says that `color()` wrote them, whose components are
/// 1 at 100% and never clamp.
fn build(space: Space, in_color: bool, c: [3]Component, alpha: Component) Absolute {
    var color: Absolute = switch (space) {
        .hsl => .init(.hsl, hue(c[0]), @max(0, c[1].scaled(100)), c[2].scaled(100), alphaOf(alpha)),
        .hwb => .init(.hwb, hue(c[0]), c[1].scaled(100), c[2].scaled(100), alphaOf(alpha)),
        .lab, .oklab => rectangular: {
            const full_l: f64 = if (space == .lab) 100 else 1;
            const full_ab: f64 = if (space == .lab) 125 else 0.4;
            break :rectangular .init(space, std.math.clamp(c[0].scaled(full_l), 0, full_l), c[1].scaled(full_ab), c[2].scaled(full_ab), alphaOf(alpha));
        },
        .lch, .oklch => cylindrical: {
            const full_l: f64 = if (space == .lch) 100 else 1;
            const full_c: f64 = if (space == .lch) 150 else 0.4;
            break :cylindrical .init(space, std.math.clamp(c[0].scaled(full_l), 0, full_l), @max(0, c[1].scaled(full_c)), hue(c[2]), alphaOf(alpha));
        },
        else => if (in_color)
            .init(space, c[0].scaled(1), c[1].scaled(1), c[2].scaled(1), alphaOf(alpha))
        else
            .init(.srgb, rgbChannel(c[0]), rgbChannel(c[1]), rgbChannel(c[2]), alphaOf(alpha)),
    };
    color.missing = .{ c[0] == .none, c[1] == .none, c[2] == .none, alpha == .none };
    return color;
}

/// A channel of `rgb()`, from 0 to 1.
fn rgbChannel(c: Component) f64 {
    return std.math.clamp(c.scaled(255), 0, 255) / 255;
}

/// A color in the relative syntax of css-color-5 §relative-colors, after
/// `from`: the origin color converted to the function's space, whose
/// channels and alpha the components name by keyword, alone or in a math
/// function, and with the origin's alpha where the function gives none. A
/// channel that the origin is missing is missing where its keyword stands
/// alone, and zero in a math function. A channel of `rgb()` keeps what lies
/// outside its range. An origin that needs context makes the color need it
/// too, once its components have parsed.
fn relative(r: *Reader, function: ColorFunction, context: Context) ?Parsed {
    const origin = parse(r, context) orelse return null;
    const space = function.space() orelse predefinedSpace(r) orelse return null;
    const in_color = function == .color;
    const known: ?Absolute = switch (origin) {
        .absolute => |absolute| absolute,
        .current, .context => null,
    };
    const from = withCarried(known orelse .init(.srgb, 0, 0, 0, 0), space);
    const channels = from.present();
    const scale: f64 = if (space == .srgb and !in_color) 255 else 1;
    var keywords: [4]Reader.Keyword = undefined;
    for (channelNames(space), channels, keywords[0..3]) |name, value, *keyword| keyword.* = .{ .name = name, .value = value * scale };
    keywords[3] = .{ .name = "alpha", .value = if (from.missing[3]) 0 else from.alpha };
    const outer = r.keywords;
    r.keywords = &keywords;
    defer r.keywords = outer;
    var c: [3]Component = undefined;
    for (&c, 0..) |*slot, i| slot.* = relativeComponent(r, if (space.hueIndex() == i) .hue else .number_percentage, &from.missing) orelse return null;
    const alpha: Component = if (r.isDelim('/'))
        relativeComponent(r, .number_percentage, &from.missing) orelse return null
    else if (from.missing[3]) .none else .{ .number = from.alpha };
    if (!r.isClose()) return null;
    if (known == null) return .context;
    if (space == .srgb and !in_color) for (&c) |*slot| {
        const channel = slot.scaled(255) / 255;
        if (slot.* != .none) slot.* = .{ .number = channel };
    };
    return .{ .absolute = build(space, in_color or space == .srgb, c, alpha) };
}

/// The channel keywords of `space`, in the order of its components
/// (css-color-5 §relative-colors).
fn channelNames(space: Space) [3][]const u8 {
    return switch (space) {
        .hsl => .{ "h", "s", "l" },
        .hwb => .{ "h", "w", "b" },
        .lab, .oklab => .{ "l", "a", "b" },
        .lch, .oklch => .{ "l", "c", "h" },
        .xyz_d50, .xyz_d65 => .{ "x", "y", "z" },
        else => .{ "r", "g", "b" },
    };
}

/// One component of a relative color: a channel keyword alone, or what
/// `component` reads, in which a math function reads the keywords. `missing`
/// says which channels of the origin are, in the order of the keywords.
fn relativeComponent(r: *Reader, accepts: values.Accepts, missing: []const bool) ?Component {
    if (r.peek()) |token| if (token.tag == .ident) for (r.keywords, missing) |keyword, is_missing| {
        if (!tokenizer.eqlKeyword(r.text(token), keyword.name)) continue;
        r.index += 1;
        return if (is_missing) .none else .{ .number = keyword.value };
    };
    return component(r, accepts, true);
}

/// `alpha()` (css-color-5 §relative-alpha): the origin color in its own space,
/// with another alpha, in which `alpha` names the origin's.
fn withAlpha(r: *Reader, context: Context) ?Parsed {
    if (!r.isKeyword("from")) return null;
    const origin = parse(r, context) orelse return null;
    if (!r.isDelim('/')) return null;
    const known: ?Absolute = switch (origin) {
        .absolute => |absolute| absolute,
        .current, .context => null,
    };
    var color = known orelse Absolute.init(.srgb, 0, 0, 0, 0);
    const outer = r.keywords;
    r.keywords = &.{.{ .name = "alpha", .value = if (color.missing[3]) 0 else color.alpha }};
    defer r.keywords = outer;
    const alpha = relativeComponent(r, .number_percentage, color.missing[3..]) orelse return null;
    if (!r.isClose()) return null;
    if (known == null) return .context;
    color.alpha = alphaOf(alpha);
    color.missing[3] = alpha == .none;
    return .{ .absolute = color };
}

/// `light-dark()` (css-color-5 §light-dark): the first color where the
/// element's used color scheme is light and the second where it is dark,
/// which waits for the context's scheme.
fn lightDark(r: *Reader, context: Context) ?Parsed {
    const light = parse(r, context) orelse return null;
    if (!r.isComma()) return null;
    const dark = parse(r, context) orelse return null;
    if (!r.isClose()) return null;
    const scheme = context.scheme orelse return .context;
    return if (scheme == .light) light else dark;
}

/// `contrast-color()` (css-color-5 §contrast-color): white or black,
/// whichever contrasts more with the color by the contrast ratio of WCAG
/// 2.1, as `color.contrast` measures it, and white where they tie.
fn contrastColor(r: *Reader, context: Context) ?Parsed {
    const background = parse(r, context) orelse return null;
    if (!r.isClose()) return null;
    const known = switch (background) {
        .absolute => |absolute| absolute.toColor(),
        .current, .context => return .context,
    };
    const is_white = spaces.contrast(spaces.white, known) >= spaces.contrast(spaces.black, known);
    return .{ .absolute = .fromColor(if (is_white) spaces.white else spaces.black) };
}

/// How `color-mix()` mixes: in a space, and for a polar one along which arc
/// of the hue circle (§interpolation-space).
pub const Method = struct {
    space: Space = .oklab,
    hue: HueMethod = .shorter,
};

/// The `<hue-interpolation-method>` of §hue-interpolation.
pub const HueMethod = enum(u2) { shorter, longer, increasing, decreasing };

/// The `<color-interpolation-method>` that opens a mix, with the comma after
/// it, or the initial method where no `in` comes next.
pub fn readMethod(r: *Reader) ?Method {
    var method: Method = .{};
    if (!r.isKeyword("in")) return method;
    const token = r.next() orelse return null;
    if (token.tag != .ident) return null;
    method.space = Space.parse(r.text(token)) orelse return null;
    if (method.space.isPolar()) {
        const hue_methods = .{ .{ "shorter", HueMethod.shorter }, .{ "longer", HueMethod.longer }, .{ "increasing", HueMethod.increasing }, .{ "decreasing", HueMethod.decreasing } };
        inline for (hue_methods) |entry| {
            if (r.isKeyword(entry[0])) {
                if (!r.isKeyword("hue")) return null;
                method.hue = entry[1];
                break;
            }
        }
    }
    return if (r.isComma()) method else null;
}

/// `color-mix()` (css-color-5 §color-mix): the colors, each with an optional
/// percentage, mixed in order in the method's space.
fn mix(r: *Reader, context: Context) ?Parsed {
    const method = readMethod(r) orelse return null;
    var items: [max_mix_items]Item = undefined;
    var len: usize = 0;
    var needs_context = false;
    while (true) {
        if (len == items.len) return null;
        var percentage = mixPercentage(r);
        const parsed = parse(r, context) orelse return null;
        if (percentage == null) percentage = mixPercentage(r);
        switch (parsed) {
            .absolute => |color| items[len] = .{ .color = color, .percentage = percentage },
            .current, .context => {
                needs_context = true;
                items[len] = .{ .color = .init(.srgb, 0, 0, 0, 0), .percentage = percentage };
            },
        }
        len += 1;
        if (!r.isComma()) break;
    }
    if (!r.isClose()) return null;
    for (items[0..len]) |item| {
        if (item.percentage) |p| if (p == invalid_percentage) return null;
    }
    if (needs_context) return .context;
    return .{ .absolute = mixColors(items[0..len], method) };
}

/// The colors one `color-mix()` takes at most.
pub const max_mix_items = 32;
/// Marks a percentage outside 0% to 100%, which makes the mix invalid.
const invalid_percentage = -1;

/// One color of a mix and its percentage, from 0 to 100.
pub const Item = struct {
    color: Absolute,
    percentage: ?f64 = null,
};

/// A `<percentage [0,100]>` if one is next.
fn mixPercentage(r: *Reader) ?f64 {
    const token = r.peek() orelse return null;
    const is_math = values.isMathFunction(r, token);
    if (token.tag != .percentage and !is_math) return null;
    const start = r.index;
    var table: values.Table = .{ .nodes = &.{} };
    const accepts: values.Accepts = .{ .percentages = .raw, .min = 0, .max = 100 };
    const value = values.parse(r, accepts, &table) orelse {
        if (is_math) {
            r.index = start;
            return null;
        }
        return invalid_percentage;
    };
    return switch (value) {
        .numeric => |n| n.value,
        .calc => {
            r.is_waiting = true;
            return 0;
        },
    };
}

/// The percentage of each of the `omitted` items of a mix that name none, where
/// the others name `specified` together (css-values-5
/// §mix-percentage-normalization).
pub fn shareOfRest(specified: f64, omitted: usize) f64 {
    return if (omitted == 0) 0 else (100 - @min(specified, 100)) / @as(f64, @floatFromInt(omitted));
}

/// "Calculate a color-mix()" (css-color-5 §color-mix-result), with the
/// percentages normalized as css-values-5 §mix-percentage-normalization
/// says, the leftover becoming transparency.
pub fn mixColors(items: []const Item, method: Method) Absolute {
    var percentages: [max_mix_items]f64 = undefined;
    var specified: f64 = 0;
    var omitted: usize = 0;
    for (items) |item| {
        if (item.percentage) |p| specified += p else omitted += 1;
    }
    const rest = shareOfRest(specified, omitted);
    var total: f64 = 0;
    for (items, percentages[0..items.len]) |item, *p| {
        p.* = item.percentage orelse rest;
        total += p.*;
    }
    if (total > 0) {
        for (percentages[0..items.len]) |*p| p.* *= 100 / total;
    }
    const leftover = if (total < 100) 100 - total else 0;
    var result = items[0].color;
    var weight = percentages[0];
    if (items.len == 1) {
        result = withCarried(result, method.space);
    } else for (items[1..], percentages[1..items.len]) |item, p| {
        const combined = weight + p;
        const progress = if (combined > 0) p / combined else 0.5;
        result = interpolate(result, item.color, method, progress);
        weight = combined;
    }
    result.alpha *= 1 - leftover / 100;
    return result;
}

/// `color` in `space` with its missing components carried forward to the
/// analogous ones (§interpolation-missing).
fn withCarried(color: Absolute, space: Space) Absolute {
    var converted = color.convert(space);
    const carried = carry(color, space);
    for (&converted.missing, carried) |*is_missing, carry_it| {
        if (carry_it) is_missing.* = true;
    }
    return converted;
}

/// Which components of `space` a color's missing components carry
/// forward to: the analogous ones, and the whole analogous set when every
/// component of the color's set is missing. Alpha carries to alpha.
fn carry(color: Absolute, space: Space) [4]bool {
    var result: [4]bool = .{ false, false, false, color.missing[3] };
    if (color.space == space) {
        @memcpy(result[0..3], color.missing[0..3]);
        return result;
    }
    const from = color.space.categories();
    const to = space.categories();
    var from_in_set: [3]bool = @splat(true);
    var to_in_set: [3]bool = @splat(true);
    for (from, 0..) |category, i| {
        for (to, 0..) |other, j| {
            if (category != other) continue;
            from_in_set[i] = false;
            to_in_set[j] = false;
            if (color.missing[i]) result[j] = true;
        }
    }
    var set_missing = false;
    for (from_in_set, color.missing[0..3]) |in_set, is_missing| {
        if (!in_set) continue;
        if (!is_missing) break;
        set_missing = true;
    } else if (set_missing) {
        for (to_in_set, result[0..3]) |in_set, *r| {
            if (in_set) r.* = true;
        }
    }
    return result;
}

/// Interpolates two colors in the method's space, the progress being how
/// much of `b` there is (§interpolation): with missing components carried
/// forward and filled from the other color, hues fixed up, and the
/// components premultiplied by alpha.
pub fn interpolate(a: Absolute, b: Absolute, method: Method, progress: f64) Absolute {
    var ca = withCarried(a, method.space);
    var cb = withCarried(b, method.space);
    for (0..4) |i| {
        if (ca.missing[i] and !cb.missing[i]) {
            ca.setChannel(i, cb.channel(i));
            ca.missing[i] = false;
        } else if (cb.missing[i] and !ca.missing[i]) {
            cb.setChannel(i, ca.channel(i));
            cb.missing[i] = false;
        }
    }
    const hue_index = method.space.hueIndex();
    if (hue_index) |h| if (!ca.missing[h]) fixHues(&ca.components[h], &cb.components[h], method.hue);
    const alpha_a = if (ca.missing[3]) 1 else ca.alpha;
    const alpha_b = if (cb.missing[3]) 1 else cb.alpha;
    var result: Absolute = .{ .space = method.space, .components = undefined };
    result.missing = ca.missing;
    for (0..3) |i| result.missing[i] = ca.missing[i] and cb.missing[i];
    result.missing[3] = ca.missing[3] and cb.missing[3];
    const alpha = lerp(alpha_a, alpha_b, progress);
    result.alpha = if (result.missing[3]) 0 else alpha;
    for (0..3) |i| {
        if (result.missing[i]) {
            result.components[i] = 0;
            continue;
        }
        const premultiplied = hue_index != i;
        const va = if (premultiplied) ca.components[i] * alpha_a else ca.components[i];
        const vb = if (premultiplied) cb.components[i] * alpha_b else cb.components[i];
        var v = lerp(va, vb, progress);
        if (premultiplied and alpha != 0) v /= alpha;
        if (hue_index == i) v = @mod(v, 360);
        result.components[i] = v;
    }
    return result;
}

fn lerp(a: f64, b: f64, t: f64) f64 {
    return a * (1 - t) + b * t;
}

/// Fixes up two hues so that interpolating between them takes the arc the
/// method asks for (§hue-interpolation), both first in [0, 360).
fn fixHues(a: *f64, b: *f64, method: HueMethod) void {
    a.* = @mod(a.*, 360);
    b.* = @mod(b.*, 360);
    const delta = b.* - a.*;
    switch (method) {
        .shorter => if (delta > 180) {
            a.* += 360;
        } else if (delta < -180) {
            b.* += 360;
        },
        .longer => if (delta > 0 and delta < 180) {
            a.* += 360;
        } else if (delta > -180 and delta <= 0) {
            b.* += 360;
        },
        .increasing => if (delta < 0) {
            b.* += 360;
        },
        .decreasing => if (delta > 0) {
            a.* += 360;
        },
    }
}

fn unit(byte_value: u8) f64 {
    return @as(f64, @floatFromInt(byte_value)) / 255;
}

/// A channel from 0 to 1 as a byte, rounded to nearest with halves up,
/// which css-color-4 asks of an sRGB component (§rgb-functions).
fn byte(channel: f64) u8 {
    if (!(channel > 0)) return 0;
    return @intFromFloat(@floor(@min(channel, 1) * 255 + 0.5));
}

/// Whether each channel is within 0 to 1, up to the error a conversion
/// leaves in a color that is inside the gamut.
fn inUnitRange(c: [3]f64) bool {
    const epsilon = 0.000075;
    for (c) |v| {
        if (!(v >= -epsilon and v <= 1 + epsilon)) return false;
    }
    return true;
}

const Matrix = [3][3]f64;

fn multiply(m: Matrix, v: [3]f64) [3]f64 {
    var result: [3]f64 = undefined;
    for (&result, m) |*r, row| r.* = row[0] * v[0] + row[1] * v[1] + row[2] * v[2];
    return result;
}

/// The white points of §predefined, as XYZ with Y at 1.
const d50: [3]f64 = .{ 0.3457 / 0.3585, 1.0, (1.0 - 0.3457 - 0.3585) / 0.3585 };

// The matrices of §color-conversion-code, written as its sample code
// writes them.
const linear_srgb_to_xyz: Matrix = .{
    .{ 506752.0 / 1228815.0, 87881.0 / 245763.0, 12673.0 / 70218.0 },
    .{ 87098.0 / 409605.0, 175762.0 / 245763.0, 12673.0 / 175545.0 },
    .{ 7918.0 / 409605.0, 87881.0 / 737289.0, 1001167.0 / 1053270.0 },
};
const xyz_to_linear_srgb: Matrix = .{
    .{ 12831.0 / 3959.0, -329.0 / 214.0, -1974.0 / 3959.0 },
    .{ -851781.0 / 878810.0, 1648619.0 / 878810.0, 36519.0 / 878810.0 },
    .{ 705.0 / 12673.0, -2585.0 / 12673.0, 705.0 / 667.0 },
};
const linear_p3_to_xyz: Matrix = .{
    .{ 608311.0 / 1250200.0, 189793.0 / 714400.0, 198249.0 / 1000160.0 },
    .{ 35783.0 / 156275.0, 247089.0 / 357200.0, 198249.0 / 2500400.0 },
    .{ 0.0, 32229.0 / 714400.0, 5220557.0 / 5000800.0 },
};
const xyz_to_linear_p3: Matrix = .{
    .{ 446124.0 / 178915.0, -333277.0 / 357830.0, -72051.0 / 178915.0 },
    .{ -14852.0 / 17905.0, 63121.0 / 35810.0, 423.0 / 17905.0 },
    .{ 11844.0 / 330415.0, -50337.0 / 660830.0, 316169.0 / 330415.0 },
};
const linear_prophoto_to_xyz_d50: Matrix = .{
    .{ 0.79776664490064230, 0.13518129740053308, 0.03134773412839220 },
    .{ 0.28807482881940130, 0.71183523424187300, 0.00008993693872564 },
    .{ 0.00000000000000000, 0.00000000000000000, 0.82510460251046020 },
};
const xyz_d50_to_linear_prophoto: Matrix = .{
    .{ 1.34578688164715830, -0.25557208737979464, -0.05110186497554526 },
    .{ -0.54463070512490190, 1.50824774284514680, 0.02052744743642139 },
    .{ 0.00000000000000000, 0.00000000000000000, 1.21196754563894520 },
};
const linear_a98_to_xyz: Matrix = .{
    .{ 573536.0 / 994567.0, 263643.0 / 1420810.0, 187206.0 / 994567.0 },
    .{ 591459.0 / 1989134.0, 6239551.0 / 9945670.0, 374412.0 / 4972835.0 },
    .{ 53769.0 / 1989134.0, 351524.0 / 4972835.0, 4929758.0 / 4972835.0 },
};
const xyz_to_linear_a98: Matrix = .{
    .{ 1829569.0 / 896150.0, -506331.0 / 896150.0, -308931.0 / 896150.0 },
    .{ -851781.0 / 878810.0, 1648619.0 / 878810.0, 36519.0 / 878810.0 },
    .{ 16779.0 / 1248040.0, -147721.0 / 1248040.0, 1266979.0 / 1248040.0 },
};
const linear_rec2020_to_xyz: Matrix = .{
    .{ 63426534.0 / 99577255.0, 20160776.0 / 139408157.0, 47086771.0 / 278816314.0 },
    .{ 26158966.0 / 99577255.0, 472592308.0 / 697040785.0, 8267143.0 / 139408157.0 },
    .{ 0.0, 19567812.0 / 697040785.0, 295819943.0 / 278816314.0 },
};
const xyz_to_linear_rec2020: Matrix = .{
    .{ 30757411.0 / 17917100.0, -6372589.0 / 17917100.0, -4539589.0 / 17917100.0 },
    .{ -19765991.0 / 29648200.0, 47925759.0 / 29648200.0, 467509.0 / 29648200.0 },
    .{ 792561.0 / 44930125.0, -1921689.0 / 44930125.0, 42328811.0 / 44930125.0 },
};
const d65_to_d50: Matrix = .{
    .{ 1.0479297925449969, 0.022946870601609652, -0.05019226628920524 },
    .{ 0.02962780877005599, 0.9904344267538799, -0.017073799063418826 },
    .{ -0.009243040646204504, 0.015055191490298152, 0.7518742814281371 },
};
const d50_to_d65: Matrix = .{
    .{ 0.955473421488075, -0.02309845494876471, 0.06325924320057072 },
    .{ -0.0283697093338637, 1.0099953980813041, 0.021041441191917323 },
    .{ 0.012314014864481998, -0.020507649298898964, 1.330365926242124 },
};
const xyz_to_lms: Matrix = .{
    .{ 0.8190224379967030, 0.3619062600528904, -0.1288737815209879 },
    .{ 0.0329836539323885, 0.9292868615863434, 0.0361446663506424 },
    .{ 0.0481771893596242, 0.2642395317527308, 0.6335478284694309 },
};
const lms_to_oklab: Matrix = .{
    .{ 0.2104542683093140, 0.7936177747023054, -0.0040720430116193 },
    .{ 1.9779985324311684, -2.4285922420485799, 0.4505937096174110 },
    .{ 0.0259040424655478, 0.7827717124575296, -0.8086757549230774 },
};
const lms_to_xyz: Matrix = .{
    .{ 1.2268798758459243, -0.5578149944602171, 0.2813910456659647 },
    .{ -0.0405757452148008, 1.1122868032803170, -0.0717110580655164 },
    .{ -0.0763729366746601, -0.4214933324022432, 1.5869240198367816 },
};
const oklab_to_lms: Matrix = .{
    .{ 1.0, 0.3963377773761749, 0.2158037573099136 },
    .{ 1.0, -0.1055613458156586, -0.0638541728258133 },
    .{ 1.0, -0.0894841775298119, -1.2914855480194092 },
};

/// The sRGB transfer function, extended to negative values by symmetry as
/// `lin_sRGB` of the sample code does.
fn srgbDecode(v: f64) f64 {
    const a = @abs(v);
    if (a <= 0.04045) return v / 12.92;
    return std.math.copysign(std.math.pow(f64, (a + 0.055) / 1.055, 2.4), v);
}

fn srgbEncode(v: f64) f64 {
    const a = @abs(v);
    if (a > 0.0031308) return std.math.copysign(1.055 * std.math.pow(f64, a, 1.0 / 2.4) - 0.055, v);
    return 12.92 * v;
}

fn gammaDecode(v: f64, gamma: f64) f64 {
    return std.math.copysign(std.math.pow(f64, @abs(v), gamma), v);
}

fn prophotoDecode(v: f64) f64 {
    const a = @abs(v);
    if (a <= 16.0 / 512.0) return v / 16;
    return std.math.copysign(std.math.pow(f64, a, 1.8), v);
}

fn prophotoEncode(v: f64) f64 {
    const a = @abs(v);
    if (a >= 1.0 / 512.0) return std.math.copysign(std.math.pow(f64, a, 1.0 / 1.8), v);
    return 16 * v;
}

fn map3(c: [3]f64, f: fn (f64) f64) [3]f64 {
    return .{ f(c[0]), f(c[1]), f(c[2]) };
}

fn decodeA98(v: f64) f64 {
    return gammaDecode(v, 563.0 / 256.0);
}

fn encodeA98(v: f64) f64 {
    return gammaDecode(v, 256.0 / 563.0);
}

fn decode2020(v: f64) f64 {
    return gammaDecode(v, 2.4);
}

fn encode2020(v: f64) f64 {
    return gammaDecode(v, 1.0 / 2.4);
}

/// The luminance of white in the high dynamic range spaces, which
/// css-color-hdr §hdr-color takes from ITU-R BT.2408: 203 cd/m², at three
/// quarters of the HLG signal.
const pq_white = 203.0 / 10000.0;
const hlg_white = 0.26496256042100724;

/// The constants of SMPTE ST 2084, the perceptual quantizer.
const pq = struct {
    const m1 = 2610.0 / 16384.0;
    const m2 = 2523.0 / 32.0;
    const c1 = 3424.0 / 4096.0;
    const c2 = 2413.0 / 128.0;
    const c3 = 2392.0 / 128.0;
};

/// From a signal of the perceptual quantizer to linear light in which white
/// is 1. A signal past 1 stands for no light, and counts as 1.
fn decodePq(v: f64) f64 {
    const powered = std.math.pow(f64, @min(@abs(v), 1), 1.0 / pq.m2);
    const linear = std.math.pow(f64, @max(powered - pq.c1, 0) / (pq.c2 - pq.c3 * powered), 1.0 / pq.m1);
    return std.math.copysign(linear / pq_white, v);
}

fn encodePq(v: f64) f64 {
    const powered = std.math.pow(f64, @abs(v) * pq_white, pq.m1);
    return std.math.copysign(std.math.pow(f64, (pq.c1 + pq.c2 * powered) / (1 + pq.c3 * powered), pq.m2), v);
}

/// The constants of the hybrid log-gamma of ITU-R BT.2100.
const hlg = struct {
    const a = 0.17883277;
    const b = 1 - 4 * a;
    const c = 0.55991072952956202;
};

/// From a signal of the hybrid log-gamma to linear light in which white is 1.
fn decodeHlg(v: f64) f64 {
    const signal = @abs(v);
    const linear = if (signal <= 0.5) signal * signal / 3 else (@exp((signal - hlg.c) / hlg.a) + hlg.b) / 12;
    return std.math.copysign(linear / hlg_white, v);
}

fn encodeHlg(v: f64) f64 {
    const linear = @abs(v) * hlg_white;
    return std.math.copysign(if (linear <= 1.0 / 12.0) @sqrt(3 * linear) else hlg.a * @log(12 * linear - hlg.b) + hlg.c, v);
}

/// A color's components in CIE XYZ with the D65 white point. One whose hue is
/// powerless is a gray, with the epsilons that `markPowerless` has.
fn toXyz(space: Space, c: [3]f64) [3]f64 {
    return switch (space) {
        .srgb => multiply(linear_srgb_to_xyz, map3(c, srgbDecode)),
        .srgb_linear => multiply(linear_srgb_to_xyz, c),
        .display_p3 => multiply(linear_p3_to_xyz, map3(c, srgbDecode)),
        .display_p3_linear => multiply(linear_p3_to_xyz, c),
        .a98_rgb => multiply(linear_a98_to_xyz, map3(c, decodeA98)),
        .prophoto_rgb => multiply(d50_to_d65, multiply(linear_prophoto_to_xyz_d50, map3(c, prophotoDecode))),
        .rec2020 => multiply(linear_rec2020_to_xyz, map3(c, decode2020)),
        .rec2100_pq => multiply(linear_rec2020_to_xyz, map3(c, decodePq)),
        .rec2100_hlg => multiply(linear_rec2020_to_xyz, map3(c, decodeHlg)),
        .rec2100_linear => multiply(linear_rec2020_to_xyz, c),
        .xyz_d50 => multiply(d50_to_d65, c),
        .xyz_d65 => c,
        .lab => multiply(d50_to_d65, labToXyz(c)),
        .lch => multiply(d50_to_d65, labToXyz(polarToRectangular(c, 0.0015))),
        .oklab => oklabToXyz(c),
        .oklch => oklabToXyz(polarToRectangular(c, 0.000004)),
        .hsl => multiply(linear_srgb_to_xyz, map3(hslToRgb(c), srgbDecode)),
        .hwb => multiply(linear_srgb_to_xyz, map3(hwbToRgb(c), srgbDecode)),
    };
}

/// The components in `space` of a color in CIE XYZ with the D65 white
/// point. A polar space's hue is NaN where it is powerless.
fn fromXyz(space: Space, xyz: [3]f64) [3]f64 {
    return switch (space) {
        .srgb => map3(multiply(xyz_to_linear_srgb, xyz), srgbEncode),
        .srgb_linear => multiply(xyz_to_linear_srgb, xyz),
        .display_p3 => map3(multiply(xyz_to_linear_p3, xyz), srgbEncode),
        .display_p3_linear => multiply(xyz_to_linear_p3, xyz),
        .a98_rgb => map3(multiply(xyz_to_linear_a98, xyz), encodeA98),
        .prophoto_rgb => map3(multiply(xyz_d50_to_linear_prophoto, multiply(d65_to_d50, xyz)), prophotoEncode),
        .rec2020 => map3(multiply(xyz_to_linear_rec2020, xyz), encode2020),
        .rec2100_pq => map3(multiply(xyz_to_linear_rec2020, xyz), encodePq),
        .rec2100_hlg => map3(multiply(xyz_to_linear_rec2020, xyz), encodeHlg),
        .rec2100_linear => multiply(xyz_to_linear_rec2020, xyz),
        .xyz_d50 => multiply(d65_to_d50, xyz),
        .xyz_d65 => xyz,
        .lab => xyzToLab(multiply(d65_to_d50, xyz)),
        .lch => rectangularToPolar(xyzToLab(multiply(d65_to_d50, xyz)), 0.0015),
        .oklab => xyzToOklab(xyz),
        .oklch => rectangularToPolar(xyzToOklab(xyz), 0.000004),
        .hsl => rgbToHsl(map3(multiply(xyz_to_linear_srgb, xyz), srgbEncode)),
        .hwb => rgbToHwb(map3(multiply(xyz_to_linear_srgb, xyz), srgbEncode)),
    };
}

fn xyzToLab(xyz: [3]f64) [3]f64 {
    const epsilon = 216.0 / 24389.0;
    const kappa = 24389.0 / 27.0;
    var f: [3]f64 = undefined;
    for (&f, xyz, d50) |*fi, v, white| {
        const scaled = v / white;
        fi.* = if (scaled > epsilon) std.math.cbrt(scaled) else (kappa * scaled + 16) / 116;
    }
    return .{ 116 * f[1] - 16, 500 * (f[0] - f[1]), 200 * (f[1] - f[2]) };
}

fn labToXyz(lab: [3]f64) [3]f64 {
    const kappa = 24389.0 / 27.0;
    const epsilon = 216.0 / 24389.0;
    const f1 = (lab[0] + 16) / 116;
    const f0 = f1 + lab[1] / 500;
    const f2 = f1 - lab[2] / 200;
    const xyz: [3]f64 = .{
        if (f0 * f0 * f0 > epsilon) f0 * f0 * f0 else (116 * f0 - 16) / kappa,
        if (lab[0] > kappa * epsilon) f1 * f1 * f1 else lab[0] / kappa,
        if (f2 * f2 * f2 > epsilon) f2 * f2 * f2 else (116 * f2 - 16) / kappa,
    };
    return .{ xyz[0] * d50[0], xyz[1] * d50[1], xyz[2] * d50[2] };
}

fn xyzToOklab(xyz: [3]f64) [3]f64 {
    const lms = multiply(xyz_to_lms, xyz);
    return multiply(lms_to_oklab, map3(lms, cbrt));
}

fn oklabToXyz(lab: [3]f64) [3]f64 {
    const lms = multiply(oklab_to_lms, lab);
    return multiply(lms_to_xyz, map3(lms, cube));
}

fn cbrt(v: f64) f64 {
    return std.math.cbrt(v);
}

fn cube(v: f64) f64 {
    return v * v * v;
}

/// L, C and H from L, a and b (§lab-to-lch). The hue is NaN when the chroma
/// is at most `epsilon`.
fn rectangularToPolar(lab: [3]f64, epsilon: f64) [3]f64 {
    const chroma = @sqrt(lab[1] * lab[1] + lab[2] * lab[2]);
    var h = std.math.radiansToDegrees(std.math.atan2(lab[2], lab[1]));
    if (h < 0) h += 360;
    if (chroma <= epsilon) h = std.math.nan(f64);
    return .{ lab[0], chroma, h };
}

/// L, a and b from L, C and H (§lch-to-lab).
fn polarToRectangular(lch: [3]f64, epsilon: f64) [3]f64 {
    if (@abs(lch[1]) <= epsilon) return .{ lch[0], 0, 0 };
    const radians = std.math.degreesToRadians(lch[2]);
    return .{ lch[0], lch[1] * @cos(radians), lch[1] * @sin(radians) };
}

/// §hsl-to-rgb, with saturation and lightness from 0 to 100.
fn hslToRgb(c: [3]f64) [3]f64 {
    const s = if (@abs(c[1]) <= 0.001) 0 else c[1] / 100;
    const l = c[2] / 100;
    var result: [3]f64 = undefined;
    for (&result, [3]f64{ 0, 8, 4 }) |*channel, n| {
        const k = @mod(n + c[0] / 30, 12);
        const a = s * @min(l, 1 - l);
        channel.* = l - a * @max(-1, @min(k - 3, 9 - k, 1));
    }
    return result;
}

/// §rgb-to-hsl, which turns a negative saturation into a hue a half turn
/// on. The hue is NaN for a gray.
fn rgbToHsl(c: [3]f64) [3]f64 {
    const largest = @max(c[0], c[1], c[2]);
    const smallest = @min(c[0], c[1], c[2]);
    var h = rgbToHue(c);
    var s: f64 = 0;
    const l = (smallest + largest) / 2;
    const epsilon = 1.0 / 100000.0;
    if (largest != smallest) s = if (@abs(l) <= epsilon or @abs(1 - l) < epsilon) 0 else (largest - l) / @min(l, 1 - l);
    if (s < 0) {
        h += 180;
        s = @abs(s);
    }
    if (h >= 360) h -= 360;
    if (s <= epsilon) h = std.math.nan(f64);
    return .{ h, s * 100, l * 100 };
}

/// The hue of §rgb-to-hwb, NaN for a gray.
fn rgbToHue(c: [3]f64) f64 {
    const largest = @max(c[0], c[1], c[2]);
    const d = largest - @min(c[0], c[1], c[2]);
    if (d == 0) return std.math.nan(f64);
    return @mod(60 * if (largest == c[0])
        (c[1] - c[2]) / d
    else if (largest == c[1])
        (c[2] - c[0]) / d + 2
    else
        (c[0] - c[1]) / d + 4, 360);
}

/// §hwb-to-rgb, with whiteness and blackness from 0 to 100.
fn hwbToRgb(c: [3]f64) [3]f64 {
    const w = c[1] / 100;
    const b = c[2] / 100;
    if (c[1] + c[2] >= 99.999) {
        const gray = w / (w + b);
        return .{ gray, gray, gray };
    }
    var result = hslToRgb(.{ c[0], 100, 50 });
    for (&result) |*channel| channel.* = channel.* * (1 - w - b) + w;
    return result;
}

/// §rgb-to-hwb. The hue is NaN for a gray.
fn rgbToHwb(c: [3]f64) [3]f64 {
    const epsilon = 1.0 / 100000.0;
    var h = rgbToHue(c);
    const white = @min(c[0], c[1], c[2]);
    const black = 1 - @max(c[0], c[1], c[2]);
    if (white + black >= 1 - epsilon) h = std.math.nan(f64);
    return .{ h, white * 100, black * 100 };
}

/// Reads all of `source` as one color with `context`.
fn testParse(source: [:0]const u8, context: Context) ?Parsed {
    var buffer: [128]tokenizer.Token = undefined;
    var t: tokenizer.Tokenizer = .init(source);
    var len: usize = 0;
    while (true) {
        const token = t.next();
        if (token.tag == .eof) break;
        buffer[len] = token;
        len += 1;
    }
    var reader: Reader = .{ .tokens = buffer[0..len], .source = source };
    const parsed = parse(&reader, context) orelse return null;
    if (!reader.isEnd()) return null;
    return parsed;
}

fn testColor(source: [:0]const u8) !Color {
    const parsed = testParse(source, .{}) orelse {
        std.debug.print("'{s}' is no color\n", .{source});
        return error.TestUnexpectedResult;
    };
    return parsed.absolute.toColor();
}

/// Expects `source` to show as the sRGB color with channels in percent, to
/// within one step of 8 bits.
fn expectPercent(source: [:0]const u8, r: f64, g: f64, b: f64, alpha: f64) !void {
    return expectPercentWithin(source, r, g, b, alpha, 1);
}

fn expectPercentWithin(source: [:0]const u8, r: f64, g: f64, b: f64, alpha: f64, steps: f64) !void {
    const color = try testColor(source);
    const expected: [4]f64 = .{ r / 100 * 255, g / 100 * 255, b / 100 * 255, alpha * 255 };
    const actual: [4]f64 = .{ @floatFromInt(color.r), @floatFromInt(color.g), @floatFromInt(color.b), @floatFromInt(color.a) };
    for (expected, actual) |e, a| {
        if (@abs(e - a) > steps) {
            std.debug.print("'{s}' shows as {d} {d} {d} {d}, not {d:.1} {d:.1} {d:.1} {d:.1}\n", .{ source, actual[0], actual[1], actual[2], actual[3], expected[0], expected[1], expected[2], expected[3] });
            return error.TestUnexpectedResult;
        }
    }
}

fn expectInvalid(source: [:0]const u8) !void {
    if (testParse(source, .{})) |_| {
        std.debug.print("'{s}' parsed as a color\n", .{source});
        return error.TestUnexpectedResult;
    }
}

test {
    _ = @import("color_scheme.zig");
    _ = @import("system_colors.zig");
}

test "hex colors follow §hex-notation" {
    try std.testing.expectEqual(Color.rgb(0x00ff00), try testColor("#00ff00"));
    try std.testing.expectEqual(Color.rgb(0x00ff00), try testColor("#00FF00"));
    try std.testing.expectEqual(Color.rgba(0x0000ffcc), try testColor("#0000ffcc"));
    try std.testing.expectEqual(Color.rgb(0x112233), try testColor("#123"));
    try std.testing.expectEqual(Color.rgba(0x112233cc), try testColor("#123c"));
    for ([_][:0]const u8{ "#12", "#12345", "#1234567", "#123456789", "#12g", "#a_b" }) |source| try expectInvalid(source);
}

test "the named colors are those of §named-colors" {
    try std.testing.expectEqual(148, named_colors.kvs.len);
    try std.testing.expectEqual(Color.rgb(0xf0f8ff), try testColor("aliceblue"));
    try std.testing.expectEqual(Color.rgb(0x663399), try testColor("RebeccaPurple"));
    try std.testing.expectEqual(Color.rgb(0xfafad2), try testColor("lightgoldenrodyellow"));
    try std.testing.expectEqual(Color.rgb(0x9acd32), try testColor("yellowgreen"));
    try std.testing.expectEqual(Color.rgb(0xff0000), try testColor("r\\65 d"));
    try std.testing.expectEqual(Color.transparent, try testColor("transparent"));
    try expectInvalid("colour");
}

test "rgb() follows §rgb-functions" {
    try expectPercent("rgb(100% 0% 0% / 50%)", 100, 0, 0, 0.5);
    try expectPercent("rgba(100%, 0%, 0%, 0.5)", 100, 0, 0, 0.5);
    try std.testing.expectEqual(Color.rgb(0x80807f), try testColor("rgb(128 128 127.4)"));
    try expectInvalid("rgb(127.5 * 2 128 0)");
    // Values out of range clamp, and the modern syntax mixes numbers and percentages.
    try std.testing.expectEqual(Color.rgb(0xff0000), try testColor("rgb(300 -20 0)"));
    try std.testing.expectEqual(Color.rgb(0xff0000), try testColor("rgb(100% 0 0)"));
    try std.testing.expectEqual(Color.rgba(0xff000000), try testColor("rgb(255 0 0 / -1)"));
    try std.testing.expectEqual(Color.rgb(0x000000), try testColor("rgb(none none none)"));
    // The examples of §resolving-sRGB-values: calc() in a channel, clamped.
    try std.testing.expectEqual(Color.rgb(0x807fff), try testColor("rgb(calc(64 * 2) 127 255)"));
    try std.testing.expectEqual(Color.rgb(0xff7f00), try testColor("rgb(calc(100 * 4) 127 calc(20 - 35))"));
    // The legacy syntax takes all numbers or all percentages, and no `none`.
    for ([_][:0]const u8{ "rgb(100%, 0, 0)", "rgb(255, 0 0)", "rgb(none, 0, 0)", "rgb(1 2 3, 4)", "rgb(1 2)", "rgb(1 2 3 4)", "rgb(1px 2 3)" }) |source| try expectInvalid(source);
}

test "hsl() follows §the-hsl-notation" {
    try std.testing.expectEqual(Color.rgb(0xff0000), try testColor("hsl(0deg 100% 50%)"));
    try std.testing.expectEqual(Color.rgb(0x00ff00), try testColor("hsl(120deg 100% 50%)"));
    try std.testing.expectEqual(Color.rgb(0x008000), try testColor("hsl(120deg 100% 25%)"));
    try std.testing.expectEqual(Color.rgb(0x80ff80), try testColor("hsl(120deg 100% 75%)"));
    try std.testing.expectEqual(Color.rgb(0xbcf5bc), try testColor("hsl(120deg 75% 85%)"));
    try std.testing.expectEqual(Color.rgb(0xffa500), try testColor("hsl(38.824 100% 50%)"));
    try std.testing.expectEqual(Color.rgb(0xffa500), try testColor("hsl(38.82 calc(2 * 50%) 50%)"));
    try std.testing.expectEqual(Color.rgb(0x00ff00), try testColor("hsl(120, 100%, 50%)"));
    try std.testing.expectEqual(Color.rgb(0x00ff00), try testColor("hsla(0.3333turn, 100%, 50%, 1)"));
    try std.testing.expectEqual(Color.rgb(0x000000), try testColor("hsl(-540 0 0)"));
    // A negative saturation clamps to zero, which makes a gray.
    try std.testing.expectEqual(Color.rgb(0x808080), try testColor("hsl(30 -50% 50.2%)"));
    try expectInvalid("hsl(120, 100, 50)");
    try expectInvalid("hsl(120 100% 50% 1)");
}

test "hwb() follows §the-hwb-notation" {
    try std.testing.expectEqual(Color.rgb(0xff0000), try testColor("hwb(0 0% 0%)"));
    try expectPercent("hwb(45 40% 80%)", 33.33, 33.33, 33.33, 1);
    try std.testing.expectEqual(Color.rgb(0x99cc99), try testColor("hwb(120 60% 20%)"));
    try expectInvalid("hwb(0, 0%, 0%)");
}

test "lab(), lch(), oklab() and oklch() show as the samples of §lab-colors" {
    const samples = [_]struct { [3][:0]const u8, [4][:0]const u8 }{
        .{ .{ "49.06", "13.87", "15.9" }, .{ "lab(29.2345% 39.3825 20.0664)", "lch(29.2345% 44.2 27)", "oklab(40.101% 0.1147 0.0453)", "oklch(40.101% 0.12332 21.555)" } },
        .{ .{ "77.61", "36.34", "2.45" }, .{ "lab(52.2345 40.1645 59.9971)", "lch(52.2345% 72.2 56.2)", "oklab(59.686% 0.1009 0.1192)", "oklch(59.686% 0.15619 49.7694)" } },
        .{ .{ "61.65", "57.51", "9.28" }, .{ "lab(60.2345 -5.3654 58.956)", "lch(60.2345 59.2 95.2)", "oklab(0.65125 -0.0320 0.1274)", "oklch(0.65125 0.13138 104.097)" } },
        .{ .{ "40.73", "65.12", "22.35" }, .{ "lab(62.2345% -34.9638 47.7721)", "lch(62.2345% 59.2 126.2)", "oklab(66.016% -0.1084 0.1114)", "oklch(0.66016 0.15546 134.231)" } },
        .{ .{ "38.29", "67.27", "93.85" }, .{ "lab(67.5345 -8.6911 -41.6019)", "lch(67.5345% 42.5 258.2)", "oklab(72.322% -0.0465 -0.1150)", "oklch(72.322% 0.12403 247.996)" } },
        .{ .{ "50.2", "0", "50.2" }, .{ "lab(29.69% 44.888% -29.04%)", "lch(29.69% 45.553% 327.1)", "oklab(42.1% 41% -25%)", "oklch(42.1% 48.25% 328.4)" } },
    };
    for (samples, 0..) |sample, row| {
        const r = try std.fmt.parseFloat(f64, sample[0][0]);
        const g = try std.fmt.parseFloat(f64, sample[0][1]);
        const b = try std.fmt.parseFloat(f64, sample[0][2]);
        // The last row writes its components as rounded percentages.
        const steps: f64 = if (row == samples.len - 1) 2 else 1;
        for (sample[1]) |source| try expectPercentWithin(source, r, g, b, 1, steps);
    }
    // Lightness past its range clamps, and gamut mapping makes it white or black.
    try std.testing.expectEqual(Color.rgb(0xffffff), try testColor("lab(120 0 0)"));
    try std.testing.expectEqual(Color.rgb(0x000000), try testColor("oklch(-0.5 0.2 30)"));
    try expectInvalid("lab(50, 0, 0)");
}

test "color() takes the predefined spaces of §predefined" {
    try std.testing.expectEqual(Color.rgb(0xff0000), try testColor("color(srgb 1 0 0)"));
    try std.testing.expectEqual(Color.rgb(0xff0000), try testColor("color(srgb 100% 0% 0%)"));
    try std.testing.expectEqual(Color.rgb(0xbcbcbc), try testColor("color(srgb-linear 0.5 0.5 0.5)"));
    try std.testing.expectEqual(Color.rgb(0xffffff), try testColor("color(xyz 0.9505 1 1.089)"));
    try std.testing.expectEqual(Color.rgb(0xffffff), try testColor("color(xyz-d50 0.9642956764295677 1 0.8251046025104602)"));
    // Each space's white is white, and its primaries inside sRGB convert exactly.
    for ([_][:0]const u8{ "color(display-p3 1 1 1)", "color(display-p3-linear 1 1 1)", "color(a98-rgb 1 1 1)", "color(prophoto-rgb 1 1 1)", "color(rec2020 1 1 1)" }) |source| {
        try std.testing.expectEqual(Color.rgb(0xffffff), try testColor(source));
    }
    // The same green in each space of css-color-hdr, and its white.
    for ([_][:0]const u8{ "color(rec2100-pq 0.329364 0.419966 0.229904)", "color(rec2100-hlg 0.237692 0.397205 0.122886)", "color(rec2100-linear 0.071079 0.198492 0.018999)" }) |source| {
        try std.testing.expectEqual(Color.rgb(0x008000), try testColor(source));
    }
    for ([_][:0]const u8{ "color(rec2100-pq 0.580689 0.580689 0.580689)", "color(rec2100-hlg 0.75 0.75 0.75)", "color(rec2100-linear 1 1 1)", "color(rec2100-pq 1 1 1)" }) |source| {
        try std.testing.expectEqual(Color.rgb(0xffffff), try testColor(source));
    }
    try std.testing.expectEqual(Color.rgb(0x008000), try testColor("color-mix(in rec2100-pq, #008000, #008000)"));
    try std.testing.expectEqual(Color.rgb(0x008000), try testColor("color-mix(in rec2100-hlg, #008000, #008000)"));
    // The examples of §resolving-color-function-values, which sRGB shows;
    // the percentages are those the sample code's matrices give.
    try expectPercent("color(display-p3 0.823 0.6554 0.2537)", 85.498, 64.708, 12.547, 1);
    try expectPercent("color(xyz 0.472 0.372 0.131)", 95.118, 53.295, 32.975, 1);
    // §color-function: a lime in rec2020 that sRGB cannot show keeps its hue
    // and lightness and loses chroma.
    const lime = try testColor("color(rec2020 0.42053 0.979780 0.00579)");
    const shown: spaces.Oklch = .fromColor(lime);
    const wanted = Absolute.init(.rec2020, 0.42053, 0.979780, 0.00579, 1).convert(.oklch);
    try std.testing.expectApproxEqAbs(wanted.components[0], shown.l, 0.02);
    try std.testing.expectApproxEqAbs(wanted.components[2], shown.h, 4);
    try std.testing.expect(shown.c < wanted.components[1]);
    try expectInvalid("color(profoto-rgb 0.4835 0.9167 0.2188)");
    try expectInvalid("color(lab 50 0 0)");
    try expectInvalid("color(srgb 1, 0, 0)");
}

test "color-mix() follows the examples of css-color-5" {
    // §color-mix-percent-norm: each of these is a 50-50 mix.
    const halves = [_][:0]const u8{
        "color-mix(in lch, purple 50%, plum 50%)", "color-mix(in lch, purple 50%, plum)", "color-mix(in lch, purple, plum 50%)",
        "color-mix(in lch, purple, plum)",         "color-mix(in lch, plum, purple)",     "color-mix(in lch, purple 80%, plum 80%)",
    };
    for (halves) |source| try expectPercent(source, 68.51, 36.01, 68.29, 1);
    try expectPercent("color-mix(in lch, purple 30%, plum 30%)", 68.51, 36.01, 68.29, 0.6);
    try expectPercent("color-mix(in lch, teal 65%, olive)", 7.7377, 52.5730, 37.3213, 1);
    try expectPercent("color-mix(in xyz-d50, rgb(82.02% 30.21% 35.02%) 75.23%, rgb(5.64% 55.94% 85.31%))", 72.300, 38.639, 53.557, 1);
    // §color-mix-result: peru and palegoldenrod in lch.
    const peru = testParse("color-mix(in lch, peru 40%, palegoldenrod)", .{}).?.absolute;
    try std.testing.expectApproxEqAbs(79.7256, peru.components[0], 0.01);
    try std.testing.expectApproxEqAbs(40.448, peru.components[1], 0.01);
    try std.testing.expectApproxEqAbs(84.771, peru.components[2], 0.01);
    // Percentages that add to zero leave the color transparent.
    try std.testing.expectEqual(0, (try testColor("color-mix(in oklch, teal 0%, olive 0%)")).a);
    // Three colors with no percentages each give a third.
    const three = testParse("color-mix(in oklab, teal, olive, blue)", .{}).?.absolute;
    try std.testing.expectApproxEqAbs(0.5253, three.components[0], 0.0005);
    try std.testing.expectApproxEqAbs(-0.0550, three.components[1], 0.0005);
    try std.testing.expectApproxEqAbs(-0.0720, three.components[2], 0.0005);
    // White and black mixed in three spaces (§color-mix-color-space-effect).
    const mixes = [_]struct { [:0]const u8, f64 }{ .{ "color-mix(in lch, white, black)", 50 }, .{ "color-mix(in xyz, white, black)", 76 }, .{ "color-mix(in srgb, white, black)", 53.4 } };
    for (mixes) |case| {
        const gray = testParse(case[0], .{}).?.absolute.convert(.lch);
        try std.testing.expectApproxEqAbs(case[1], gray.components[0], 0.2);
    }
    // Oklab is the space when none is named.
    try std.testing.expectEqual(try testColor("color-mix(in oklab, firebrick, goldenrod)"), try testColor("color-mix(firebrick, goldenrod)"));
    try expectInvalid("color-mix(in lch, red 120%, blue)");
    try expectInvalid("color-mix(in lch, red -5%, blue)");
    try expectInvalid("color-mix(in nowhere, red, blue)");
    try expectInvalid("color-mix(in srgb longer hue, red, blue)");
}

test "interpolation premultiplies alpha as §interpolation-alpha says" {
    try expectPercent("color-mix(in srgb, rgb(24% 12% 98% / 0.4), rgb(62% 26% 64% / 0.6))", 46.8, 20.4, 77.6, 0.5);
    const lab = testParse("color-mix(in lab, rgb(76% 62% 03% / 0.4), color(display-p3 0.84 0.19 0.72 / 0.6))", .{}).?.absolute;
    // The example rounds the colors it starts from to three decimals.
    try std.testing.expectApproxEqAbs(58.873, lab.components[0], 0.02);
    try std.testing.expectApproxEqAbs(51.552, lab.components[1], 0.02);
    try std.testing.expectApproxEqAbs(7.108, lab.components[2], 0.02);
    const lch = testParse("color-mix(in lch, rgb(76% 62% 03% / 0.4), color(display-p3 0.84 0.19 0.72 / 0.6))", .{}).?.absolute;
    try std.testing.expectApproxEqAbs(58.873, lch.components[0], 0.01);
    try std.testing.expectApproxEqAbs(81.126, lch.components[1], 0.02);
    try std.testing.expectApproxEqAbs(31.82, lch.components[2], 0.02);
}

test "missing components carry forward and take the other color's value" {
    // §interpolation-missing: a missing hue takes the other color's.
    const mixed = testParse("color-mix(in oklch, oklch(78.3% 0.108 326.5), oklch(39.2% 0.4 none))", .{}).?.absolute;
    try std.testing.expectApproxEqAbs(326.5, mixed.components[2], 1e-9);
    // `lab(50% none none)` in lch carries C and H forward as missing.
    const carried = withCarried(testParse("lab(50% none none)", .{}).?.absolute, .lch);
    try std.testing.expectEqual([4]bool{ false, true, true, false }, carried.missing);
    const all = withCarried(testParse("rgb(none none none / 50%)", .{}).?.absolute, .oklab);
    try std.testing.expectEqual([4]bool{ true, true, true, false }, all.missing);
    // White's hue is powerless in hsl, so a mix with green keeps green's hue.
    const pale = testParse("color-mix(in hsl, white 30%, green 70%)", .{}).?.absolute;
    try std.testing.expectApproxEqAbs(120, pale.components[0], 1e-6);
    // One that was powerless where it was written stays so, and one past the
    // epsilon of its space does not.
    for ([_]struct { []const u8, f64 }{ .{ "hwb(180 49.999% 50%)", 11 }, .{ "lch(20 0.0015 180)", 11 }, .{ "lch(20 0.00151 180)", 87.836 }, .{ "oklch(0.2 0.000004 180)", 11 }, .{ "oklch(0.2 0.0000041 180)", 88.062 } }) |case| {
        const gray = try std.testing.allocator.printSentinel("color-mix(in hsl, {s}, hsl(11 33 44))", .{case[0]}, 0);
        defer std.testing.allocator.free(gray);
        try std.testing.expectApproxEqAbs(case[1], testParse(gray, .{}).?.absolute.components[0], 0.01);
    }
    // A missing alpha takes the other's, before premultiplying.
    const alpha = testParse("color-mix(in oklch, oklch(0.783 0.108 326.5 / 0.5), oklch(0.392 0.4 0 / none))", .{}).?.absolute;
    try std.testing.expectApproxEqAbs(0.5, alpha.alpha, 1e-9);
}

test "the hue of hwb() turns for no color outside sRGB, as that of hsl() does (css-color-4 §rgb-to-hwb)" {
    const outside: [3]f64 = .{ -0.2, -0.1, -0.4 };
    try std.testing.expectApproxEqAbs(80, rgbToHwb(outside)[0], 1e-9);
    try std.testing.expectApproxEqAbs(260, rgbToHsl(outside)[0], 1e-9);
}

test "hues take the arc the method names" {
    var a: f64 = 30;
    var b: f64 = 300;
    fixHues(&a, &b, .shorter);
    try std.testing.expectEqual(390, a);
    a = 30;
    b = 90;
    fixHues(&a, &b, .longer);
    try std.testing.expectEqual(390, a);
    a = 300;
    b = 30;
    fixHues(&a, &b, .increasing);
    try std.testing.expectEqual(390, b);
    a = 30;
    b = 300;
    fixHues(&a, &b, .decreasing);
    try std.testing.expectEqual(390, a);
}

test "currentcolor and system colors need context, and transparent does not" {
    try std.testing.expectEqual(Parsed.current, testParse("currentColor", .{}).?);
    try std.testing.expectEqual(Parsed.context, testParse("Canvas", .{}).?);
    try std.testing.expectEqual(Parsed.context, testParse("InfoText", .{}).?);
    try std.testing.expectEqual(Parsed.context, testParse("color-mix(in srgb, currentcolor, red)", .{}).?);
    const red: Absolute = .fromColor(.rgb(0xff0000));
    try std.testing.expectEqual(Color.rgb(0xff0000), testParse("currentcolor", .{ .current = red }).?.absolute.toColor());
    try std.testing.expectEqual(Color.rgb(0xff8080), testParse("color-mix(in srgb, currentcolor, white)", .{ .current = red }).?.absolute.toColor());
    var palette: System = .initFill(.rgb(0x000000));
    palette.set(.canvas_text, .rgb(0x333333));
    // §deprecated-system-colors: InfoText computes to CanvasText.
    try std.testing.expectEqual(Color.rgb(0x333333), testParse("InfoText", .{ .system = &palette }).?.absolute.toColor());
}

test "relative colors take the origin's channels by keyword (css-color-5 §relative-colors)" {
    try std.testing.expectEqual(Color.rgb(0xff0000), try testColor("rgb(from red r g b)"));
    try std.testing.expectEqual(Color.rgb(0x800000), try testColor("rgb(from red calc(r / 2) g b)"));
    try std.testing.expectEqual(Color.rgb(0x00ff00), try testColor("hsl(from red calc(h + 120) s l)"));
    try std.testing.expectEqual(Color.rgb(0x0000ff), try testColor("RGB(FROM blue R G B)"));
    try std.testing.expectEqual(Color.rgba(0x0a141e80), try testColor("rgb(from rgb(10 20 30 / 0.5) r g b)"));
    try std.testing.expectEqual(Color.rgba(0x0a141e40), try testColor("rgb(from rgb(10 20 30 / 0.5) r g b / calc(alpha / 2))"));
    try std.testing.expectEqual(Color.rgb(0xff0000), try testColor("color(from red srgb r g b)"));
    try std.testing.expectEqual(Color.rgb(0xffffff), try testColor("lab(from white l 0 0)"));
    try std.testing.expectEqual(Color.rgb(0xff0000), try testColor("rgb(from hsl(0 100% 50%) r 0 0)"));
    // Example 21 of css-color-5: a color's complement by its hue in lch.
    const complement = testParse("lch(from lch(52.2345% 72.2 56.2) l c calc(h + 180))", .{}).?.absolute;
    try std.testing.expectApproxEqAbs(236.2, complement.components[2], 1e-9);
    try std.testing.expectEqual(Color.rgb(0x333399), try testColor("rgb(from rebeccapurple 20% g b)"));
    // A channel the origin is missing is missing, and zero in a sum.
    try std.testing.expectEqual(Color.rgb(0x000000), try testColor("rgb(from rgb(none 0 0) r g b)"));
    try std.testing.expectEqual([4]bool{ false, false, true, false }, testParse("oklch(from hsl(none 3% 50%) calc(l * 0.8) c h)", .{}).?.absolute.missing);
    try std.testing.expectEqual([4]bool{ false, false, false, true }, testParse("oklch(from rgb(1 2 3 / none) l c calc(h))", .{}).?.absolute.missing);
    // A channel outside sRGB stays there for the color made of it.
    const green = testParse("color(from rgb(from color(display-p3 0 1 0) r g b) display-p3 r g b)", .{}).?.absolute;
    for ([3]f64{ 0, 1, 0 }, green.components) |expected, actual| try std.testing.expectApproxEqAbs(expected, actual, 1e-6);
    try std.testing.expectEqual(Parsed.context, testParse("rgb(from currentcolor r g b)", .{}).?);
    const red: Absolute = .fromColor(.rgb(0xff0000));
    try std.testing.expectEqual(Color.rgb(0x00ffff), testParse("rgb(from currentcolor calc(255 - r) calc(255 - g) calc(255 - b))", .{ .current = red }).?.absolute.toColor());
    for ([_][:0]const u8{ "rgb(from red r g)", "rgb(from red r, g, b)", "rgb(from red x g b)", "color(from red lab l a b)", "rgb(from r g b)", "rgb(from red r g b / alpha 1)" }) |source| try expectInvalid(source);
}

test "alpha() changes nothing of a color but its alpha (css-color-5 §relative-alpha)" {
    try std.testing.expectEqual(Color.rgba(0xff000080), try testColor("alpha(from red / 0.5)"));
    try std.testing.expectEqual(Color.rgba(0xff000080), try testColor("ALPHA(FROM red / 50%)"));
    try std.testing.expectEqual(Color.rgb(0xff0000), try testColor("alpha(from rgb(255 0 0 / 0.3) / 2)"));
    try std.testing.expectEqual(Color.rgba(0x0a141e40), try testColor("alpha(from rgb(10 20 30 / 0.5) / calc(alpha / 2))"));
    try std.testing.expectEqual(Color.rgba(0xff0000bf), try testColor("alpha(from alpha(from red / 0.5) / calc(alpha + 0.25))"));
    try std.testing.expectEqual(Color.rgba(0xff000080), try testColor("rgb(from alpha(from red / 0.5) r g b)"));
    // It stays in the origin's space, and what is missing there stays missing.
    const wide = testParse("alpha(from color(display-p3 1 none 0) / 0.5)", .{}).?.absolute;
    try std.testing.expectEqual(Space.display_p3, wide.space);
    try std.testing.expectEqual([4]bool{ false, true, false, false }, wide.missing);
    try std.testing.expectEqual(0.5, wide.alpha);
    try std.testing.expect(testParse("alpha(from red / none)", .{}).?.absolute.missing[3]);
    try std.testing.expect(testParse("alpha(from rgb(1 2 3 / none) / alpha)", .{}).?.absolute.missing[3]);
    try std.testing.expectEqual(0.25, testParse("alpha(from rgb(1 2 3 / none) / calc(alpha + 0.25))", .{}).?.absolute.alpha);
    try std.testing.expectEqual(Parsed.context, testParse("alpha(from currentcolor / alpha)", .{}).?);
    try std.testing.expectEqual(Color.rgba(0xff000040), testParse("alpha(from currentcolor / calc(alpha / 4))", .{ .current = .fromColor(.rgb(0xff0000)) }).?.absolute.toColor());
    for ([_][:0]const u8{ "alpha(red / 0.5)", "alpha(from red)", "alpha(from currentcolor)", "alpha(from red 0.5)", "alpha(from red /)", "alpha(from red r g b / 0.5)", "alpha(from red / r)", "alpha(from red / calc(r * 0.5))", "alpha(from red / alpha alpha)", "alpha(from none / 0.5)", "alpha(from red, blue)" }) |source| try expectInvalid(source);
}

test "a color waits for what the numbers in it need" {
    for ([_][:0]const u8{
        "rgb(calc(50% + (sign(1em - 10px) * 10%)), 0%, 0%, 50%)",
        "rgb(calc(50 + (sign(1em - 10px) * 10)), 0, 0)",
        "hsl(calc(50deg + (sign(1em - 10px) * 10deg)) 100% 50%)",
        "color(srgb 0.5 0 0 / calc(50% + (sign(1em - 10px) * 10%)))",
        "alpha(from red / sign(1em - 1px))",
        "color-mix(in srgb, red calc(50% + (sign(1em - 10px) * 10%)), blue)",
        "contrast-color(rgb(calc(sign(1em - 1px) * 9) 0 0))",
    }) |source| try std.testing.expectEqual(Parsed.context, testParse(source, .{}).?);
    for ([_][:0]const u8{ "rgb(calc(50% + (sign(1em - 10px) * 10%)), 0, 0)", "rgb(sign(1em) 0)", "rgb(1em 0 0)" }) |source| try expectInvalid(source);
}

test "light-dark() picks by the scheme and waits without one" {
    try std.testing.expectEqual(Parsed.context, testParse("light-dark(white, black)", .{}).?);
    try std.testing.expectEqual(Color.rgb(0xffffff), testParse("light-dark(white, black)", .{ .scheme = .light }).?.absolute.toColor());
    try std.testing.expectEqual(Color.rgb(0x000000), testParse("light-dark(white, black)", .{ .scheme = .dark }).?.absolute.toColor());
    try std.testing.expectEqual(Color.rgb(0x808080), testParse("color-mix(in srgb, light-dark(white, red), black)", .{ .scheme = .light }).?.absolute.toColor());
    try std.testing.expectEqual(Parsed.current, testParse("light-dark(red, currentcolor)", .{ .scheme = .dark }).?);
    for ([_][:0]const u8{ "light-dark(white)", "light-dark(white, black, red)", "light-dark(white black)" }) |source| try expectInvalid(source);
}

test "contrast-color() gives white or black, whichever contrasts more" {
    try std.testing.expectEqual(Color.rgb(0x000000), try testColor("contrast-color(white)"));
    try std.testing.expectEqual(Color.rgb(0xffffff), try testColor("contrast-color(navy)"));
    try std.testing.expectEqual(Color.rgb(0x000000), try testColor("contrast-color(#007aff)"));
    try std.testing.expectEqual(Parsed.context, testParse("contrast-color(currentcolor)", .{}).?);
    try std.testing.expectEqual(Parsed.context, testParse("contrast-color(light-dark(white, black))", .{}).?);
    try expectInvalid("contrast-color(white, black)");
}

test "a color is modern past the legacy syntaxes of sRGB (css-color-4 §12.1)" {
    const Case = struct { [:0]const u8, bool };
    for ([_]Case{
        .{ "#f00", false },
        .{ "red", false },
        .{ "rgb(255 0 0 / 50%)", false },
        .{ "HSL(0 100% 50%)", false },
        .{ "var(from, red)", false },
        .{ "oklch(0.7 0.1 30)", true },
        .{ "Color(srgb 1 0 0)", true },
        .{ "color-mix(in srgb, red, blue)", true },
        .{ "rgb( from red r g b)", true },
        .{ "0 1px 2px oklab(0.5 0 0), 0 0 red", true },
        .{ "0 1px 2px #0003, 0 0 red", false },
    }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        var tokens: std.ArrayList(tokenizer.Token) = .empty;
        defer tokens.deinit(std.testing.allocator);
        var it: tokenizer.Tokenizer = .init(case[0]);
        while (true) {
            const token = it.next();
            if (token.tag == .eof) break;
            try tokens.append(std.testing.allocator, token);
        }
        try std.testing.expectEqual(case[1], holdsModern(tokens.items, case[0]));
    }
}

test "a color parses alike at run time and in the compiler" {
    const sources = [_][:0]const u8{ "#123", "rebeccapurple", "hsl(200 50% 40% / 0.5)", "oklch(60% 0.15 250)", "lab(50 40 -20)", "color(display-p3 0.2 0.4 0.6)", "color-mix(in lch, teal 65%, olive)", "color(rec2020 0.42053 0.979780 0.00579)" };
    const at_compile_time = comptime colors: {
        @setEvalBranchQuota(500_000);
        var colors: [sources.len]Color = undefined;
        for (sources, &colors) |source, *color| color.* = testParse(source, .{}).?.absolute.toColor();
        break :colors colors;
    };
    for (sources, at_compile_time) |source, expected| try std.testing.expectEqual(expected, try testColor(source));
}
