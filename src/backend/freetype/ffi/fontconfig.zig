//! Fontconfig behind typed handles: the installed fonts, ranked for a
//! request.

const std = @import("std");
const c = @import("text_c");

/// How heavy a face is, in Fontconfig's numbers, where 80 is regular and
/// 200 bold.
pub const Weight = enum(c_int) {
    thin = c.FC_WEIGHT_THIN,
    extra_light = c.FC_WEIGHT_EXTRALIGHT,
    light = c.FC_WEIGHT_LIGHT,
    regular = c.FC_WEIGHT_REGULAR,
    medium = c.FC_WEIGHT_MEDIUM,
    semibold = c.FC_WEIGHT_SEMIBOLD,
    bold = c.FC_WEIGHT_BOLD,
    extra_bold = c.FC_WEIGHT_EXTRABOLD,
    black = c.FC_WEIGHT_BLACK,
    extra_black = c.FC_WEIGHT_EXTRABLACK,
    _,

    /// The weight Fontconfig is asked for to find a face of the CSS weight
    /// `number`, by the bands of `fontWeightToFontconfigWeight` in WebKit's
    /// FontCacheFreeType.cpp, so that both choose the same face.
    pub fn ofCss(number: f32) Weight {
        if (number < 150) return .thin;
        if (number < 250) return .extra_light;
        if (number < 350) return .light;
        if (number < 450) return .regular;
        if (number < 550) return .medium;
        if (number < 650) return .semibold;
        if (number < 750) return .bold;
        if (number < 850) return .extra_bold;
        return .extra_black;
    }

    /// The CSS weight from 1 to 1000 of a face of this weight, as
    /// `FcWeightToOpenTypeDouble` gives it.
    pub fn css(weight: Weight) f32 {
        return @floatCast(c.FcWeightToOpenTypeDouble(@floatFromInt(@backingInt(weight))));
    }
};

/// How a face slants, in Fontconfig's numbers.
pub const Slant = enum(c_int) {
    roman = c.FC_SLANT_ROMAN,
    italic = c.FC_SLANT_ITALIC,
    oblique = c.FC_SLANT_OBLIQUE,
    _,
};

/// How a font spaces its glyphs.
pub const Spacing = enum(c_int) {
    proportional = c.FC_PROPORTIONAL,
    /// Monospaced, with some glyphs twice as wide, as a font of East Asian
    /// scripts is.
    dual = c.FC_DUAL,
    mono = c.FC_MONO,
    charcell = c.FC_CHARCELL,
    _,
};

/// What to ask Fontconfig for.
pub const Request = struct {
    /// A family name, or one of Fontconfig's generic names such as
    /// `sans-serif`.
    family: [:0]const u8,
    weight: Weight = .regular,
    slant: Slant = .roman,
    /// The width in percent of the normal width.
    width: c_int = c.FC_WIDTH_NORMAL,
    /// The language the fonts are for, in Fontconfig's form, such as `ja`
    /// or `zh-tw`, which ranks first the fonts that cover it and the
    /// families the configuration prefers for it. Null takes the process's
    /// locale, as `FcDefaultSubstitute` adds it.
    language: ?[:0]const u8 = null,
};

/// The installed fonts and the rules that rank them.
pub const Config = struct {
    handle: *c.FcConfig,
    /// `FcConfigSetDefaultSubstitute`, or null in a Fontconfig before 2.17.
    setDefaults: ?SetDefaults,

    const SetDefaults = *const fn (?*c.FcConfig, ?*c.FcPattern) callconv(.c) void;

    pub const InitError = error{FontconfigUnavailable};

    /// Reads the configuration files and the font caches of this machine
    /// into a configuration of its own, so that nothing here touches the
    /// one the process shares.
    pub fn init() InitError!Config {
        // Looked up as `std.DynLib.lookup` does, in every library that the
        // process has, so that a program starts beside an older Fontconfig.
        const set_defaults = @call(.never_tail, std.c.dlsym, .{ null, "FcConfigSetDefaultSubstitute" });
        return .{
            .handle = c.FcInitLoadConfigAndFonts() orelse return error.FontconfigUnavailable,
            .setDefaults = if (set_defaults) |call| @ptrCast(@alignCast(call)) else null,
        };
    }

    pub fn deinit(config: *Config) void {
        c.FcConfigDestroy(config.handle);
        config.* = undefined;
    }

    /// Returns every installed font, the closest to `request` first. The
    /// caller owns the set.
    pub fn sort(config: Config, request: Request) error{OutOfMemory}!FontSet {
        const pattern = c.FcPatternCreate() orelse return error.OutOfMemory;
        defer c.FcPatternDestroy(pattern);

        if (c.FcPatternAddString(pattern, c.FC_FAMILY, request.family.ptr) == 0) return error.OutOfMemory;
        if (c.FcPatternAddInteger(pattern, c.FC_WEIGHT, @backingInt(request.weight)) == 0) return error.OutOfMemory;
        if (c.FcPatternAddInteger(pattern, c.FC_SLANT, @backingInt(request.slant)) == 0) return error.OutOfMemory;
        if (request.width != c.FC_WIDTH_NORMAL and c.FcPatternAddInteger(pattern, c.FC_WIDTH, request.width) == 0) return error.OutOfMemory;
        if (request.language) |language| {
            if (c.FcPatternAddString(pattern, c.FC_LANG, language.ptr) == 0) return error.OutOfMemory;
        }
        if (c.FcConfigSubstitute(config.handle, pattern, c.FcMatchPattern) == 0) return error.OutOfMemory;
        config.fillDefaults(pattern);

        // Untrimmed, because a caller that looks for one character tests
        // each font itself, and trimming costs a pass over every character
        // set.
        var result: c.FcResult = undefined;
        const set: ?*c.FcFontSet = c.FcFontSort(config.handle, pattern, 0, null, &result);
        return .{ .handle = set orelse return error.OutOfMemory };
    }

    /// Fills in what `pattern` leaves open. `FcDefaultSubstitute` does it by
    /// the configuration that the process shares, whose files and caches it
    /// reads first.
    fn fillDefaults(config: Config, pattern: *c.FcPattern) void {
        if (config.setDefaults) |setDefaults| return setDefaults(config.handle, pattern);
        c.FcDefaultSubstitute(pattern);
    }

    /// Returns every installed font whose full name or PostScript name is
    /// `name`, as css-fonts-4 §4.3 finds the face of `local()`. The caller
    /// owns the set.
    pub fn findNamed(config: Config, name: [:0]const u8) error{OutOfMemory}!FontSet {
        var found: FontSet = try config.list(c.FC_FULLNAME, name);
        if (found.len() != 0) return found;
        found.deinit();
        return config.list(c.FC_POSTSCRIPT_NAME, name);
    }

    fn list(config: Config, property: [*:0]const u8, value: [:0]const u8) error{OutOfMemory}!FontSet {
        const pattern = c.FcPatternCreate() orelse return error.OutOfMemory;
        defer c.FcPatternDestroy(pattern);
        if (c.FcPatternAddString(pattern, property, value.ptr) == 0) return error.OutOfMemory;
        const objects = try objectSet(&.{ c.FC_FILE, c.FC_INDEX, c.FC_FAMILY, c.FC_WEIGHT, c.FC_SLANT, c.FC_WIDTH, c.FC_VARIABLE, c.FC_CHARSET });
        defer c.FcObjectSetDestroy(objects);
        return .{ .handle = c.FcFontList(config.handle, pattern, objects) orelse return error.OutOfMemory };
    }

    /// Whether Fontconfig's rules make `family` a strong alias of `name`: one of
    /// the families a request of `name` prefers, up to the last the rules bind
    /// strongly, such as a face with the same metrics as a missing family. As
    /// `strongAliasesForFamily` in WebKit's FontCacheFreeType.cpp.
    pub fn isStrongAlias(config: Config, name: [:0]const u8, family: []const u8) error{OutOfMemory}!bool {
        const pattern = c.FcPatternCreate() orelse return error.OutOfMemory;
        defer c.FcPatternDestroy(pattern);
        if (c.FcPatternAddString(pattern, c.FC_FAMILY, name.ptr) == 0) return error.OutOfMemory;
        if (c.FcConfigSubstitute(config.handle, pattern, c.FcMatchPattern) == 0) return error.OutOfMemory;
        config.fillDefaults(pattern);

        var last_strong: ?c_int = null;
        var id: c_int = 0;
        var value: c.FcValue = undefined;
        var binding: c.FcValueBinding = undefined;
        while (c.FcPatternGetWithBinding(pattern, c.FC_FAMILY, id, &value, &binding) == c.FcResultMatch) : (id += 1) {
            if (binding == c.FcValueBindingStrong) last_strong = id;
        }
        const last = last_strong orelse return false;
        id = 0;
        while (id <= last) : (id += 1) {
            var alias: [*c]c.FcChar8 = null;
            if (c.FcPatternGetString(pattern, c.FC_FAMILY, id, &alias) != c.FcResultMatch or alias == null) continue;
            if (std.ascii.eqlIgnoreCase(std.mem.span(alias), family)) return true;
        }
        return false;
    }

    /// Returns one font of every installed family, whose patterns hold the
    /// family names alone. The caller owns the set.
    pub fn families(config: Config) error{OutOfMemory}!FontSet {
        const pattern = c.FcPatternCreate() orelse return error.OutOfMemory;
        defer c.FcPatternDestroy(pattern);
        const objects = try objectSet(&.{c.FC_FAMILY});
        defer c.FcObjectSetDestroy(objects);
        return .{ .handle = c.FcFontList(config.handle, pattern, objects) orelse return error.OutOfMemory };
    }
};

/// The properties of a pattern that a listing keeps, which the caller
/// destroys.
fn objectSet(names: []const [*:0]const u8) error{OutOfMemory}!*c.FcObjectSet {
    const objects = c.FcObjectSetCreate() orelse return error.OutOfMemory;
    for (names) |name| {
        if (c.FcObjectSetAdd(objects, name) == 0) {
            c.FcObjectSetDestroy(objects);
            return error.OutOfMemory;
        }
    }
    return objects;
}

/// Fonts in the order `Config.sort` ranked them.
pub const FontSet = struct {
    handle: *c.FcFontSet,

    pub fn deinit(set: *FontSet) void {
        c.FcFontSetDestroy(set.handle);
        set.* = undefined;
    }

    pub fn len(set: FontSet) usize {
        return @intCast(set.handle.nfont);
    }

    /// The font at `index`. It lives as long as the configuration it was
    /// sorted from.
    pub fn pattern(set: FontSet, index: usize) Pattern {
        std.safety.assert(index < set.len());
        return .{ .handle = set.handle.fonts[index].? };
    }

    /// Puts the fonts at `a` and `b` in each other's place, for a caller
    /// that ranks them by what Fontconfig does not know.
    pub fn swap(set: FontSet, a: usize, b: usize) void {
        std.safety.assert(a < set.len());
        std.safety.assert(b < set.len());
        // As `std.mem.swap`, which takes no pointer into a C array.
        const fonts = set.handle.fonts;
        const kept = fonts[a];
        fonts[a] = fonts[b];
        fonts[b] = kept;
    }
};

/// One installed font, as Fontconfig describes it.
pub const Pattern = struct {
    handle: *const c.FcPattern,

    /// The path of the font file, which the pattern owns.
    pub fn file(pattern: Pattern) ?[:0]const u8 {
        var path: [*c]c.FcChar8 = null;
        if (c.FcPatternGetString(pattern.handle, c.FC_FILE, 0, &path) != c.FcResultMatch) return null;
        if (path == null) return null;
        return std.mem.span(path);
    }

    /// Which face of the file the font is. The upper sixteen bits, when
    /// they are not zero, count the named instances of a variable font
    /// from one.
    pub fn index(pattern: Pattern) u32 {
        var value: c_int = 0;
        if (c.FcPatternGetInteger(pattern.handle, c.FC_INDEX, 0, &value) != c.FcResultMatch) return 0;
        return std.math.cast(u32, value) orelse 0;
    }

    /// Whether the pattern stands for every instance of a variable font at
    /// once, and so for none in particular.
    pub fn isVariable(pattern: Pattern) bool {
        var value: c.FcBool = 0;
        if (c.FcPatternGetBool(pattern.handle, c.FC_VARIABLE, 0, &value) != c.FcResultMatch) return false;
        return value != 0;
    }

    /// The font's family name at `position`, of the several a font may
    /// give, such as "DejaVu Sans" and "DejaVu Sans Condensed", or null
    /// past the last. The pattern owns it.
    pub fn family(pattern: Pattern, position: u32) ?[:0]const u8 {
        var name: [*c]c.FcChar8 = null;
        if (c.FcPatternGetString(pattern.handle, c.FC_FAMILY, @intCast(position), &name) != c.FcResultMatch) return null;
        if (name == null) return null;
        return std.mem.span(name);
    }

    /// Whether one of the font's family names is `name`, compared without
    /// regard to ASCII case, as WebKit's FontCacheFreeType.cpp accepts the
    /// face Fontconfig matched for a family only when it is of that family.
    pub fn isOfFamily(pattern: Pattern, name: []const u8) bool {
        var position: u32 = 0;
        while (pattern.family(position)) |found| : (position += 1) {
            if (std.ascii.eqlIgnoreCase(found, name)) return true;
        }
        return false;
    }

    /// How heavy the font is, or the heaviest it goes for a variable font,
    /// whose weight is a range.
    pub fn weight(pattern: Pattern) Weight {
        var value: c_int = 0;
        if (c.FcPatternGetInteger(pattern.handle, c.FC_WEIGHT, 0, &value) == c.FcResultMatch) return @fromBackingInt(value);
        var range: ?*c.FcRange = null;
        if (c.FcPatternGetRange(pattern.handle, c.FC_WEIGHT, 0, &range) == c.FcResultMatch) {
            var low: f64 = 0;
            var high: f64 = 0;
            if (c.FcRangeGetDouble(range, &low, &high) != 0) return @fromBackingInt(@intFromFloat(high));
        }
        return .regular;
    }

    /// How wide the font is, in percent of the normal width as CSS gives
    /// it, which Fontconfig's numbers are, or null for a variable font,
    /// whose width is a range, and for a font with no record of it.
    pub fn width(pattern: Pattern) ?f32 {
        var value: c_int = 0;
        if (c.FcPatternGetInteger(pattern.handle, c.FC_WIDTH, 0, &value) != c.FcResultMatch) return null;
        return @floatFromInt(value);
    }

    pub fn slant(pattern: Pattern) Slant {
        var value: c_int = 0;
        if (c.FcPatternGetInteger(pattern.handle, c.FC_SLANT, 0, &value) != c.FcResultMatch) return .roman;
        return @fromBackingInt(value);
    }

    pub fn spacing(pattern: Pattern) Spacing {
        var value: c_int = 0;
        if (c.FcPatternGetInteger(pattern.handle, c.FC_SPACING, 0, &value) != c.FcResultMatch) return .proportional;
        return @fromBackingInt(value);
    }

    /// Whether the font has a glyph for `code_point`, by Fontconfig's
    /// record of the file.
    pub fn hasChar(pattern: Pattern, code_point: u21) bool {
        var charset: ?*c.FcCharSet = null;
        if (c.FcPatternGetCharSet(pattern.handle, c.FC_CHARSET, 0, &charset) != c.FcResultMatch) return false;
        return c.FcCharSetHasChar(charset, code_point) != 0;
    }
};

test "an older Fontconfig ranks the fonts alike" {
    var config: Config = try .init();
    defer config.deinit();
    const older: Config = .{ .handle = config.handle, .setDefaults = null };
    for ([_]Request{
        .{ .family = "sans-serif" },
        .{ .family = "monospace", .weight = .bold, .slant = .italic },
        .{ .family = "DejaVu Sans", .width = 75 },
        .{ .family = "sans-serif", .language = "ja" },
    }) |request| {
        var set = try config.sort(request);
        defer set.deinit();
        var expected = try older.sort(request);
        defer expected.deinit();
        try std.testing.expectEqual(expected.len(), set.len());
        for (0..set.len()) |i| {
            try std.testing.expectEqualStrings(expected.pattern(i).file().?, set.pattern(i).file().?);
            try std.testing.expectEqual(expected.pattern(i).index(), set.pattern(i).index());
        }
        try std.testing.expectEqual(try older.isStrongAlias("Arial", "Liberation Sans"), try config.isStrongAlias("Arial", "Liberation Sans"));
    }
}
