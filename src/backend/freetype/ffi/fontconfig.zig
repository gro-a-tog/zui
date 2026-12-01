//! Fontconfig behind typed handles: the installed fonts, ranked for a
//! request. Only this directory names the translated C, as
//! std/dynamic_library.zig keeps `dlopen` behind `DlDynLib`.

const std = @import("std");
const c = @import("text_c");

/// How heavy a face should be, in Fontconfig's numbers.
pub const Weight = enum(c_int) {
    regular = c.FC_WEIGHT_REGULAR,
    medium = c.FC_WEIGHT_MEDIUM,
    semibold = c.FC_WEIGHT_SEMIBOLD,
    bold = c.FC_WEIGHT_BOLD,
};

/// What to ask Fontconfig for.
pub const Request = struct {
    /// A family name, or one of Fontconfig's generic names such as
    /// `sans-serif`.
    family: [:0]const u8,
    weight: Weight = .regular,
    italic: bool = false,
};

/// The installed fonts and the rules that rank them.
pub const Config = struct {
    handle: *c.FcConfig,

    pub const InitError = error{FontconfigUnavailable};

    /// Reads the configuration files and the font caches of this machine
    /// into a configuration of its own, so that nothing here touches the
    /// one the process shares.
    pub fn init() InitError!Config {
        return .{ .handle = c.FcInitLoadConfigAndFonts() orelse return error.FontconfigUnavailable };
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

        const slant = if (request.italic) c.FC_SLANT_ITALIC else c.FC_SLANT_ROMAN;
        if (c.FcPatternAddString(pattern, c.FC_FAMILY, request.family.ptr) == 0) return error.OutOfMemory;
        if (c.FcPatternAddInteger(pattern, c.FC_WEIGHT, @backingInt(request.weight)) == 0) return error.OutOfMemory;
        if (c.FcPatternAddInteger(pattern, c.FC_SLANT, slant) == 0) return error.OutOfMemory;
        if (c.FcConfigSubstitute(config.handle, pattern, c.FcMatchPattern) == 0) return error.OutOfMemory;
        c.FcDefaultSubstitute(pattern);

        // Untrimmed, because a caller that looks for one character tests
        // each font itself, and trimming costs a pass over every character
        // set.
        var result: c.FcResult = undefined;
        const set: ?*c.FcFontSet = c.FcFontSort(config.handle, pattern, 0, null, &result);
        return .{ .handle = set orelse return error.OutOfMemory };
    }
};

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
        std.debug.assert(index < set.len());
        return .{ .handle = set.handle.fonts[index].? };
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

    /// Whether the font has a glyph for `code_point`, by Fontconfig's
    /// record of the file.
    pub fn hasChar(pattern: Pattern, code_point: u21) bool {
        var charset: ?*c.FcCharSet = null;
        if (c.FcPatternGetCharSet(pattern.handle, c.FC_CHARSET, 0, &charset) != c.FcResultMatch) return false;
        return c.FcCharSetHasChar(charset, code_point) != 0;
    }
};
