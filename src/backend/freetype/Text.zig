//! The native text stack: Fontconfig finds the installed face closest to a
//! request, HarfBuzz shapes a line with it, and FreeType rasterizes a glyph. A
//! font's families, listed as css-fonts-4 `font-family` lists them, give the
//! face of a run and then of each character it lacks, before Fontconfig's own
//! order. The stack carries Inter, which serves any request nothing else can.

const Text = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const text = zui.text;
const FontId = text.FontId;
const fontconfig = @import("ffi/fontconfig.zig");
const freetype = @import("ffi/freetype.zig");
const harfbuzz = @import("ffi/harfbuzz.zig");
const Icons = @import("Icons.zig");
const Paths = @import("Paths.zig");
const select = @import("select.zig");

const log = std.log.scoped(.text);

/// Allocates what the stack keeps. The allocator a call takes is only for
/// the list that call appends to.
gpa: Allocator,
/// Null when the options turned the installed fonts off.
config: ?fontconfig.Config,
library: freetype.Library,
/// Shapes a line with the font asked for.
buffer: harfbuzz.Buffer,
/// Shapes a run with another face while `buffer` still holds the line.
fallback_buffer: harfbuzz.Buffer,
/// How many runs `shape` has drawn in a face other than the one asked for,
/// which `fallbacks` gives, so that a caller tells a line that fell back
/// by one comparison.
fallback_runs: u32 = 0,
/// The language of the process's locale, as `Options.locale` gives it.
locale: text.Language,
/// The forms of Han that the reader of the window reads, from the first
/// of the window's languages that asks for some, which `setLanguages`
/// gives, or else from `locale`, or null when neither says. A text with no
/// language of its own draws its Han in them.
reader_forms: ?text.Language.Han,
/// The forms of Han that `guessFor` found for the run being shaped, when
/// the reader's say none.
guess: ?text.Language.Han = null,
/// HarfBuzz's language for each forms of Han, which a run whose forms
/// the stack guessed is shaped in.
han_languages: std.EnumArray(text.Language.Han, harfbuzz.Language),
/// The entries of each family list the stack was told, by the hash that
/// `text.Family.list` gives it.
families: std.hash_map.Auto(text.Family, []const Entry),
/// The face each request got, so that asking again touches no library.
matches: std.hash_map.Auto(text.Font, FontId),
/// The face each request whose variant chooses a face of its own got.
variant_matches: std.hash_map.Auto(VariantKey, FontId),
/// The orders of the installed fonts, each null once no face takes its
/// fallbacks from it, which a new one then takes the place of.
preferences: std.ArrayList(?Preference),
/// The orders that Fontconfig sorted, which preferences share.
sorted: std.ArrayList(*Sorted) = .empty,
/// The preference that each preference sorted again for a language is, as
/// a fallback for a text in that language takes its fonts.
language_preferences: std.hash_map.Auto(LanguagePreference, u32) = .empty,
/// Indexed by `FontId`.
faces: std.ArrayList(Face),
/// How many of `faces` are closed, whose ids new faces take.
closed_count: usize = 0,
/// What the closed faces held. Each face that opens closes two of these, since
/// FreeType takes about as long to close one as to open three.
closing: std.ArrayList(Handles) = .empty,
/// How many faces may be open. A test lowers it.
face_limit: usize = FontId.max_count,
/// How many faces are open before `isCrowded` asks for `closeFaces`.
crowd: usize = least_crowd,
/// Whether a request was given a face that does not serve it, which is logged
/// once.
has_stood_in: bool = false,
/// The face of the bundled typeface for each weight, slant and file,
/// once a request loaded it.
bundled: std.hash_map.Auto(BundledKey, FontId),
/// The font files the app handed over.
files: std.ArrayList(File),
/// The faces that a sheet's `@font-face` rules offer.
rules: std.ArrayList(Rule),
/// What Fontconfig listed for each name of a `local()` source, which the paths
/// of the faces loaded from it point into.
named: std.array_hash_map.String(fontconfig.FontSet),
/// The families `familyNames` listed last, whose names it handed out.
listed: ?fontconfig.FontSet = null,
/// The faces of one family that `select` chooses among, and where each
/// comes from: a rule's index, or a file's and its face's. Kept between
/// requests, so that a family of any size costs a request no allocation
/// once one as large has been seen.
candidates: std.ArrayList(select.Face) = .empty,
places: std.ArrayList([2]u32) = .empty,
/// The faces of a list's later families, as `match` gathers them.
later: std.ArrayList(FontId) = .empty,
/// Every face of a list in the order a cluster tries them, as `match`
/// gathers them for a list one of whose faces has a range.
members: std.ArrayList(Member) = .empty,
/// The features a run is shaped with, as `collectFeatures` lists them.
features: std.ArrayList(harfbuzz.Feature) = .empty,
/// The axes a face is opened with, as `collectVariations` lists them.
variations: std.ArrayList(harfbuzz.Font.Variation) = .empty,
/// A copy of a line whose letters the stack makes up as small capitals,
/// with those letters uppercase, and the stretches of the line it makes up
/// or not, as `shapeCaps` finds them.
cased: std.ArrayList(u8) = .empty,
/// For each byte of `cased`, the byte of the line that it stands for.
cased_from: std.ArrayList(u32) = .empty,
segments: std.ArrayList(Segment) = .empty,
/// The stretches of one script that `shapeScripts` cuts a line into.
stretches: std.ArrayList(Stretch) = .empty,
/// The entries of each list of features the stack was told, by the hash
/// that `text.FeatureList.of` gives it, with the stack's own copy of each
/// name.
feature_lists: std.hash_map.Auto(text.FeatureList, []const text.FeatureList.Entry) = .empty,
/// Those of `feature_lists` and `palette_mixes` that no sheet names, but a value
/// that was computed, which `retainNames` may forget.
computed: text.Names = .empty,
/// How many `computed` holds before `hasManyNames` asks for `retainNames`.
computed_crowd: usize = least_crowd,
/// The palettes that a sheet defines, in order, whose memory `palettes_arena`
/// holds, and each `palette-mix()`, whose parts the stack owns.
palettes: []const text.PaletteValues = &.{},
palettes_arena: std.heap.ArenaAllocator.State = .init,
palette_mixes: std.ArrayList(text.PaletteMix) = .empty,
/// The colors of each palette but a font's first that a face was opened with,
/// by one less than `Settings.palette`. Empty where no face has it any more.
palette_colors: std.ArrayList([]const [4]u8) = .empty,
/// What each name of a sheet's `@font-feature-values` gives, with the
/// stack's own copies.
feature_values: std.ArrayList(text.FeatureValues) = .empty,
/// Rasterizes icons with the same FreeType.
icons: Icons = .{},
/// Rasterizes the paths a view's code builds with the same FreeType.
paths: Paths = .{},
/// Whether FreeType darkens stems, as `Options.stem_darkening` asked.
is_darkened: bool,
/// Whether a face that was opened puts its alphabetic baseline off the zero of
/// its glyphs, so that a box in it may stand off its parent's.
raises_alphabetic: bool = false,

pub const Options = struct {
    /// The names that `text.Family.named` may ask for. `Inter` needs no
    /// entry: the stack carries that family. A list of several names
    /// reaches the stack through `addFamily`.
    families: []const []const u8 = &.{},
    /// Font files the app hands over from the start, as `addFile` takes
    /// them later.
    files: []const text.File = &.{},
    /// Whether Fontconfig finds faces among the fonts installed on the
    /// machine. Without them every family resolves to Inter, listed here or
    /// not, unless a file the app handed over holds it, and the fonts of
    /// the machine change nothing about the text.
    system_fonts: bool = true,
    /// Whether FreeType darkens the stems of small glyphs, and a renderer
    /// corrects a glyph's coverage by the luminance of its color, which
    /// darkening assumes. Off, a glyph is FreeType's plain coverage,
    /// blended as every other record is.
    stem_darkening: bool = true,
    /// The language of the process's locale, whose forms of Han a text
    /// that says no language draws its Han in when the window's languages
    /// say none. Null takes it from `LC_ALL`, `LC_CTYPE` or `LANG` in the
    /// environment, as libc does, and `.none` gives none.
    locale: ?text.Language = null,
};

/// How much FreeType darkens a stem of each width: FreeType's own values,
/// which with the coverage correction make dark-on-light and light-on-dark
/// text equally heavy.
pub const darkening: freetype.Library.Darkening = .freetype;

/// The size, in sixty-fourths of a pixel, from which a darkening stack renders
/// outlines undarkened. From there FreeType darkens no stem of 75 thousandths
/// of an em, the width its auto-hinter assumes, while the hinter would still
/// shrink each darkened outline by 8 units of its em
/// (`af_loader_embolden_glyph_in_slot`): a 100-pixel square of Ahem drew 99.2.
const undarkened_size: u32 = std.math.divCeil(u32, @as(u32, darkening.points[3].width) * 64, 75) catch unreachable;

/// The typeface the stack carries. The build takes the two files from the
/// `inter` package.
const inter = struct {
    const family: text.Family = .named("Inter");
    const upright = @embedFile("InterVariable.ttf");
    const italic = @embedFile("InterVariable-Italic.ttf");
    /// The names of the two files, which a sheet's `src: url()` gives.
    const upright_name = "InterVariable.ttf";
    const italic_name = "InterVariable-Italic.ttf";
    /// The weights that the axis `wght` of both files spans.
    const weights: [2]f32 = .{ 100, 900 };
};

/// How far a slant the stack makes up leans, as Skia skews a glyph that
/// WebKit asks to be oblique: a quarter of its height, whatever angle an
/// `oblique` names.
const made_slant = 0.25;

/// How much a bold the stack makes up widens an outline at `size`, in
/// sixty-fourths of a pixel, as Skia's fake bold strokes it for WebKit:
/// a 24th of the size at 9 pixels and under, a 32nd at 36 and over, and
/// between them on the line from one to the other.
fn madeBoldStrength(size: u32) i64 {
    const px = @as(f32, @floatFromInt(size)) / 64;
    const at = std.math.clamp((px - 9) / (36 - 9), 0, 1);
    const ratio = std.math.lerp(@as(f32, 1.0 / 24.0), 1.0 / 32.0, at);
    return @round(@as(f32, @floatFromInt(size)) * ratio);
}

comptime {
    text.check(Text);
}

/// One entry of a family list, as the stack keeps it.
const Entry = union(enum) {
    name: [:0]const u8,
    generic: text.Family,
};

/// A request whose variant chooses a face, as `matchVariant` keys it. Of
/// the language it keeps only the forms of Han it asks for, the one thing
/// of it that chooses a face.
const VariantKey = struct {
    font: text.Font,
    stretch: text.Stretch,
    oblique: i8,
    synthesis: u8,
    variations: text.FeatureList,
    size_adjust: text.SizeAdjust,
    palette: text.Palette,
    forms: ?text.Language.Han,

    fn of(font: text.Font, variant: *const text.Variant) VariantKey {
        return .{
            .font = font,
            .stretch = variant.stretch,
            .oblique = variant.oblique,
            .synthesis = @bitCast(variant.synthesis),
            .variations = variant.variations,
            .size_adjust = variant.size_adjust,
            .palette = variant.palette,
            .forms = variant.language.han(),
        };
    }
};

/// What a request asks of a face past its `text.Font`.
const Choice = struct {
    stretch: text.Stretch = .normal,
    oblique: i8 = 0,
    synthesis: text.Synthesis = .{},
    /// The axes that `font-variation-settings` sets, or none.
    variations: text.FeatureList = .none,
    /// The aspect that `font-size-adjust` gives every face, or none.
    size_adjust: text.SizeAdjust = .none,
    /// The palette that `font-palette` asks a color font for.
    palette: text.Palette = .normal,
    /// The forms of Han the text's language asks for, which the installed fonts
    /// are sorted for, so that a generic family suits the language (css-fonts-4
    /// §2.1.3). `matchVariant` then finds only faces that draw the text's Han.
    forms: ?text.Language.Han = null,

    fn of(variant: *const text.Variant) Choice {
        return .{
            .stretch = variant.stretch,
            .oblique = variant.oblique,
            .synthesis = variant.synthesis,
            .variations = variant.variations,
            .size_adjust = variant.size_adjust,
            .palette = variant.palette,
            .forms = variant.language.han(),
        };
    }
};

/// A preference sorted again for a language, as `preferenceFor` keys it.
const LanguagePreference = struct {
    preference: u32,
    language: text.Language,
};

/// A face of the bundled typeface, as `bundled` keys it.
const BundledKey = struct {
    italic: bool,
    weight: text.Font.Weight,
    variations: text.FeatureList,
    size_adjust: text.SizeAdjust,
};

/// Every installed font, in the order Fontconfig prefers for the requests that
/// agree in all it sorts by.
const Sorted = struct {
    set: fontconfig.FontSet,
    family: [:0]const u8,
    weight: fontconfig.Weight,
    slant: fontconfig.Slant,
    width: i32,
    /// None for the process's locale.
    language: text.Language,
    /// Whether the call of `closeFaces` under way found a preference that has
    /// it.
    is_named: bool = false,

    fn destroy(sorted: *Sorted, gpa: Allocator) void {
        sorted.set.deinit();
        gpa.free(sorted.family);
        gpa.destroy(sorted);
    }
};

/// What became of each installed font for one request.
const Preference = struct {
    sorted: *Sorted,
    /// By the place of each font in the order.
    slots: []Slot,
    /// The request, which a face loaded for it is set up for.
    font: text.Font,
    choice: Choice,

    const Slot = union(enum) {
        untried,
        /// The stack cannot read the font.
        unusable,
        loaded: FontId,
    };

    fn deinit(preference: *Preference, gpa: Allocator) void {
        gpa.free(preference.slots);
        preference.* = undefined;
    }
};

/// What the stack draws that a face's font lacks.
const Made = struct {
    /// A bolder weight: the outline widened, and each advance a pixel
    /// longer, as WebKit's `syntheticBoldOffset` makes it.
    bold: bool = false,
    /// A slant, as how far it leans right for each unit up, or 0 for none.
    slant: f32 = 0,
};

/// What the libraries hold of a font that is open.
const Handles = struct {
    blob: harfbuzz.Blob,
    font: harfbuzz.Font,
    raster: freetype.Face,

    fn close(handles: *Handles) void {
        handles.raster.close();
        handles.font.deinit();
        handles.blob.close();
    }
};

const Face = struct {
    source: Source,
    blob: harfbuzz.Blob,
    font: harfbuzz.Font,
    raster: freetype.Face,
    /// The preference to search for a character this face lacks: the one
    /// the face was first loaded for. Null when the installed fonts are
    /// off, and then nothing is searched.
    preference: ?u32,
    /// The size `raster` was last set for, and the size of the bitmaps it
    /// renders at that setting, both in sixty-fourths of a pixel.
    raster_size: ?u32 = null,
    rendered_size: u32 = 0,
    /// Whether `raster` renders with stem darkening off, which a stack
    /// that darkens turns off from `undarkened_size` on.
    is_undarkened: bool = false,
    /// What the face was opened as, which tells two faces of one file apart.
    settings: Settings = .{},
    /// The share of the size asked for that the face's glyphs and metrics
    /// are at, as `size-adjust` or `font-size-adjust` makes it.
    adjust: f32 = 1,
    /// The face whose handles this one shares and whose id its glyphs
    /// carry, for the face of a family list, which is its first family's
    /// face with the faces of the later ones. Null for a face of its own.
    owner: ?FontId = null,
    /// The face whose handles this one shares while its glyphs carry its own id:
    /// one opened alike but for its `font-size-adjust`, which so costs no handles
    /// at each step of a value that moves. Null for any other face.
    lender: ?FontId = null,
    /// The faces of the later families of a list, which a run tries in
    /// order for a character this face lacks, before `preference`.
    fallbacks: []const FontId = &.{},
    /// The faces of a list one of which a `unicode-range` limits, which a
    /// run tries in order for each cluster, in place of `fallbacks`. Null
    /// for every other face, and the list face owns it.
    ranged: ?*Ranged = null,
    /// The features the face's rule gives every run in it through
    /// `font-feature-settings` (css-fonts-4 §4.8), or none. Such a face shares the
    /// handles of its font's face, as a list's face does, so that two rules of one
    /// file each shape as their own rule says.
    features: text.FeatureList = .none,
    /// The share of the size asked for that the face draws its glyphs at,
    /// in percent: under 100 for a face that `scaledFace` made, whose
    /// glyphs are small capitals or superscripts the stack makes up. 0 for one
    /// that is closed, which draws nothing.
    percent: u8 = 100,
    /// The family the face serves, whose `@font-feature-values` give the names of
    /// `font-variant-alternates` their values. A rule, a file, a preference or the
    /// binary owns the name.
    family: []const u8 = "",
    /// Whether the font has Han, by its glyph for U+4E00, so that a run in
    /// a face without Han never looks for Han to guess the forms of.
    has_han: bool = false,
    /// The face that this face's request finds for the forms of Han its language
    /// asks for, which draws the CJK of a run in this face. Null for every other
    /// face.
    han: ?FontId = null,

    /// Where the font of a face comes from.
    const Source = union(enum) {
        /// A font file, and which face of it this is. Together they
        /// identify the face. The path is Fontconfig's and lives as long as
        /// `config`.
        file: struct { path: [:0]const u8, index: u32 },
        /// The typeface the stack carries, upright or italic.
        bundled: bool,
        /// A file the app handed over, by its place in `files`, and which
        /// face of it this is.
        app: struct { file: u32, index: u32 },

        fn eql(a: Source, b: Source) bool {
            return switch (a) {
                .file => |file| b == .file and b.file.index == file.index and std.mem.eql(u8, b.file.path, file.path),
                .bundled => |italic| b == .bundled and b.bundled == italic,
                .app => |app| b == .app and b.app.file == app.file and b.app.index == app.index,
            };
        }
    };

    /// Frees what the face owns but its handles, which `handles` gives.
    fn deinit(face: *Face, gpa: Allocator) void {
        gpa.free(face.fallbacks);
        if (face.ranged) |list| {
            gpa.free(list.members);
            gpa.destroy(list);
        }
        face.* = undefined;
    }

    /// The handles that are the face's to close, or null for one that shares those
    /// of another or that is closed.
    fn handles(face: *const Face) ?Handles {
        if (face.owner != null or face.lender != null or face.isClosed()) return null;
        return .{ .blob = face.blob, .font = face.font, .raster = face.raster };
    }

    fn isClosed(face: *const Face) bool {
        return face.percent == 0;
    }

    /// The size the face is drawn at where a run asks for `size`, both in
    /// sixty-fourths of a pixel.
    fn drawnSize(face: *const Face, size: u32) u32 {
        if (face.adjust == 1) return size;
        return @min(std.math.lossyCast(u32, @round(@as(f64, @floatFromInt(size)) * face.adjust)), text.GlyphKey.max_size);
    }

    /// Sets the size FreeType renders at and returns the size its bitmaps
    /// will have. The two differ for a face that has only bitmaps, which
    /// come in the sizes the file carries. In a stack that darkens stems,
    /// `is_darkened`, an outline renders darkened below `undarkened_size`.
    fn setRasterSize(face: *Face, size: u32, is_darkened: bool) error{ OutOfMemory, GlyphNotRendered }!u32 {
        if (face.raster_size == size) return face.rendered_size;

        const rendered_size = if (face.raster.isScalable()) scalable: {
            face.raster.setSize(size) catch |err| return switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                error.InvalidSize => error.GlyphNotRendered,
            };
            const is_undarkened = is_darkened and size >= undarkened_size;
            if (is_undarkened != face.is_undarkened) {
                face.raster.setStemDarkening(!is_undarkened) catch |err| log.debug("a face keeps its stem darkening: {t}", .{err});
                face.is_undarkened = is_undarkened;
            }
            break :scalable size;
        } else fixed: {
            // The smallest strike that is large enough, so that resizing
            // drops only detail the size has no room for. Failing that, the
            // largest.
            var best: ?u32 = null;
            var best_size: u32 = 0;
            for (0..face.raster.strikeCount()) |i| {
                const strike: u32 = @intCast(i);
                const strike_size = face.raster.strikeSize(strike);
                const is_better = if (best_size >= size)
                    strike_size >= size and strike_size < best_size
                else
                    strike_size > best_size;
                if (is_better) {
                    best = strike;
                    best_size = strike_size;
                }
            }
            face.raster.selectStrike(best orelse return error.GlyphNotRendered) catch |err| return switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                error.InvalidSize => error.GlyphNotRendered,
            };
            break :fixed best_size;
        };

        face.raster_size = size;
        face.rendered_size = rendered_size;
        return rendered_size;
    }
};

/// A font file the app handed over, and what each face of it serves.
const File = struct {
    /// Both the stack's own: the name, and the OpenType font, which is a
    /// copy of the file or what FreeType unwrapped from it.
    name: []const u8,
    bytes: []const u8,
    /// The stack's copy of the file where the font came wrapped in it, as
    /// in a WOFF, and else empty.
    wrapped: []const u8 = &.{},
    faces: []Described,

    /// One face of a file: its family name, the stack's own copy, which is
    /// empty where the file gives none, and what it serves.
    const Described = struct {
        index: u32,
        family: []const u8,
        serves: select.Face,
    };

    /// The bytes the app handed over, which a rule's `integrity()` names
    /// the digest of.
    fn handed(file: *const File) []const u8 {
        return if (file.wrapped.len != 0) file.wrapped else file.bytes;
    }

    fn deinit(file: *File, gpa: Allocator) void {
        for (file.faces) |described| gpa.free(described.family);
        gpa.free(file.faces);
        gpa.free(file.wrapped);
        gpa.free(file.bytes);
        gpa.free(file.name);
        file.* = undefined;
    }
};

/// A sheet's `@font-face` rule, with the stack's own copies of its names.
const Rule = struct {
    family: []const u8,
    sources: []const text.FaceRule.Source,
    serves: select.Face,
    /// The characters its face may draw, as `Range.normalize` leaves
    /// them: sorted and apart, and none for every character.
    ranges: []const Range,
    /// The features of its descriptor `font-feature-settings`, or none.
    features: text.FeatureList = .none,
    /// The axes of its descriptor `font-variation-settings`, or none.
    variations: text.FeatureList = .none,
    /// What its descriptors `size-adjust`, `ascent-override`,
    /// `descent-override` and `line-gap-override` say.
    size_adjust: f32 = 1,
    overrides: text.FaceRule.Overrides = .{},
    /// Whether a font may match it. A rule that `withdrawFaceRule` took
    /// back stays in its place, so that the faces it opened and the lists
    /// that name it by its place stay good, and offers nothing.
    is_offered: bool = true,

    /// Whether the rule is what `rule` asks for, with `serves` and `ranges`
    /// as `addFaceRule` makes them of it.
    fn isSame(held: Rule, rule: text.FaceRule, serves: select.Face, ranges: []const Range) bool {
        if (held.size_adjust != rule.size_adjust or !std.meta.eql(held.overrides, rule.overrides)) return false;
        if (held.features != rule.features or held.variations != rule.variations or !std.meta.eql(held.serves, serves) or !std.ascii.eqlIgnoreCase(held.family, rule.family)) return false;
        if (held.sources.len != rule.sources.len or !std.mem.eql(u8, std.mem.sliceAsBytes(held.ranges), std.mem.sliceAsBytes(ranges))) return false;
        for (held.sources, rule.sources) |a, b| {
            if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
            const is_same = switch (a) {
                .local => |name| std.mem.eql(u8, name, b.local),
                .url => |url| std.mem.eql(u8, url.name, b.url.name) and std.mem.eql(u8, url.integrity, b.url.integrity),
            };
            if (!is_same) return false;
        }
        return true;
    }

    fn deinit(rule: *Rule, gpa: Allocator) void {
        for (rule.sources) |source| freeSource(gpa, source);
        gpa.free(rule.sources);
        gpa.free(rule.family);
        gpa.free(rule.ranges);
        rule.* = undefined;
    }
};

const Range = text.FaceRule.Range;

/// One face of a list one of whose faces a `unicode-range` limits. A
/// cluster tries the members in order, and takes the first whose ranges
/// hold its characters and whose font has them.
const Member = struct {
    /// The characters the face may draw, which are its rule's, or none for
    /// every character.
    ranges: []const Range = &.{},
    /// The `@font-face` rule that offers the face, by its place in
    /// `rules`, which opens it on first use. Null for a face of a file, an
    /// installed family or a generic one, which is open.
    rule: ?u32 = null,
    slot: Slot,

    /// What became of the face, as `Preference.Slot` says of a font.
    const Slot = union(enum) {
        /// No cluster had a character in its ranges yet, so nothing of
        /// its sources was opened.
        untried,
        /// None of its rule's sources loads.
        unusable,
        loaded: FontId,
    };

    /// Whether two members are the same face of the same ranges, opened
    /// or not.
    fn eql(a: Member, b: Member) bool {
        if (a.rule != b.rule or a.ranges.ptr != b.ranges.ptr or a.ranges.len != b.ranges.len) return false;
        return a.rule != null or a.slot.loaded == b.slot.loaded;
    }
};

/// The faces of the list of one font, one of which a `unicode-range`
/// limits, as the list's face keeps them.
const Ranged = struct {
    /// What the list was matched for, which a member opened later is set
    /// up for.
    font: text.Font,
    choice: Choice,
    members: []Member,
    /// The place among `members` of the first available font of
    /// css-fonts-4 §2.1: the face a run is shaped in, whose handles the
    /// list's face shares.
    primary: u32,
};

/// Frees the stack's own copies of the names of a rule's source.
fn freeSource(gpa: Allocator, source: text.FaceRule.Source) void {
    switch (source) {
        .local => |name| gpa.free(name),
        .url => |url| {
            gpa.free(url.integrity);
            gpa.free(url.name);
        },
    }
}

pub const InitError = Allocator.Error || fontconfig.Config.InitError || freetype.Library.InitError || AddFileError;

/// Reads this machine's font configuration, unless the options turn the
/// installed fonts off. `io` goes unused: the three libraries open and read
/// font files themselves.
pub fn init(gpa: Allocator, io: std.Io, options: Options) InitError!Text {
    _ = io;
    var stack: Text = try .initLibraries(gpa, options);
    errdefer stack.deinit();
    for (options.families) |name| _ = try stack.addFamily(.named(name), &.{.{ .name = name }});
    for (options.files) |file| try stack.addFile(file);
    return stack;
}

/// Opens the three libraries for a stack of `options`, which holds no
/// family and no file yet.
fn initLibraries(gpa: Allocator, options: Options) (Allocator.Error || fontconfig.Config.InitError || freetype.Library.InitError)!Text {
    var config: ?fontconfig.Config = if (options.system_fonts) try .init() else null;
    zui.trace.mark("fc-init");
    errdefer if (config) |*installed| installed.deinit();
    var library: freetype.Library = try .init();
    errdefer library.deinit();
    if (options.stem_darkening) darkenStems(library);
    var buffer: harfbuzz.Buffer = try .init();
    errdefer buffer.deinit();
    var fallback_buffer: harfbuzz.Buffer = try .init();
    errdefer fallback_buffer.deinit();
    const locale = options.locale orelse localeFromEnvironment();
    var han_languages: std.EnumArray(text.Language.Han, harfbuzz.Language) = undefined;
    for (std.enums.values(text.Language.Han)) |forms| {
        var tag: [16]u8 = undefined;
        han_languages.set(forms, .of(std.mem.print(&tag, "{f}", .{forms.language()}) catch unreachable));
    }

    return .{
        .gpa = gpa,
        .config = config,
        .library = library,
        .buffer = buffer,
        .fallback_buffer = fallback_buffer,
        .families = .empty,
        .matches = .empty,
        .variant_matches = .empty,
        .preferences = .empty,
        .faces = .empty,
        .bundled = .empty,
        .files = .empty,
        .rules = .empty,
        .named = .empty,
        .is_darkened = options.stem_darkening,
        .locale = locale,
        .reader_forms = locale.han(),
        .han_languages = han_languages,
    };
}

/// The language of the process's locale, from the first of `LC_ALL`,
/// `LC_CTYPE` and `LANG` that is set, as libc reads them, or none for `C`,
/// `POSIX` and no locale.
fn localeFromEnvironment() text.Language {
    for ([_][*:0]const u8{ "LC_ALL", "LC_CTYPE", "LANG" }) |name| {
        const value = std.mem.span(std.c.getenv(name) orelse continue);
        if (value.len > 0) return .of(value);
    }
    return .none;
}

/// Gives the stack the languages the window's reader reads, best first. The
/// first that asks for forms of Han, or else the process's locale, gives the
/// forms of Han of a text with no language of its own. Returns whether those
/// forms changed, after which a line shaped before may shape otherwise.
pub fn setLanguages(stack: *Text, languages: []const text.Language) bool {
    var forms = stack.locale.han();
    for (languages) |language| {
        if (language.han()) |asked| {
            forms = asked;
            break;
        }
    }
    if (forms == stack.reader_forms) return false;
    stack.reader_forms = forms;
    return true;
}

/// Turns on stem darkening in each module of `library` that has it. A
/// FreeType built without a module, or too old for its darkening, draws
/// that module's glyphs as they are.
fn darkenStems(library: freetype.Library) void {
    for (std.enums.values(freetype.Library.Module)) |module| {
        library.setStemDarkening(module, darkening) catch |err| log.debug("FreeType's {t} keeps its stems: {t}", .{ module, err });
    }
}

/// Whether a renderer corrects the coverage of this stack's glyphs by the
/// luminance of their color, as darkened stems assume. `text.System` then marks
/// each glyph record with `scene.Record.corrected_flag`.
pub fn isCoverageCorrected(stack: *const Text) bool {
    return stack.is_darkened;
}

pub fn deinit(stack: *Text) void {
    const gpa = stack.gpa;
    // Faces go first. FreeType reads the bytes a face's blob holds, and a
    // face's path belongs to the configuration or to a listing of it.
    for (stack.faces.items) |*face| {
        var handles = face.handles();
        if (handles) |*held| held.close();
        face.deinit(gpa);
    }
    stack.faces.deinit(gpa);
    for (stack.closing.items) |*handles| handles.close();
    stack.closing.deinit(gpa);
    for (stack.preferences.items) |*slot| if (slot.*) |*preference| preference.deinit(gpa);
    stack.preferences.deinit(gpa);
    stack.language_preferences.deinit(gpa);
    for (stack.sorted.items) |sorted| sorted.destroy(gpa);
    stack.sorted.deinit(gpa);
    for (stack.named.keys(), stack.named.values()) |name, *set| {
        gpa.free(name);
        set.deinit();
    }
    stack.named.deinit(gpa);
    if (stack.listed) |*set| set.deinit();
    for (stack.files.items) |*file| file.deinit(gpa);
    stack.files.deinit(gpa);
    for (stack.rules.items) |*rule| rule.deinit(gpa);
    stack.rules.deinit(gpa);
    stack.matches.deinit(gpa);
    stack.variant_matches.deinit(gpa);
    stack.bundled.deinit(gpa);
    deinitFamilies(&stack.families, gpa);
    stack.candidates.deinit(gpa);
    stack.places.deinit(gpa);
    stack.later.deinit(gpa);
    stack.members.deinit(gpa);
    stack.features.deinit(gpa);
    stack.variations.deinit(gpa);
    stack.cased.deinit(gpa);
    stack.cased_from.deinit(gpa);
    stack.segments.deinit(gpa);
    stack.stretches.deinit(gpa);
    var lists = stack.feature_lists.valueIterator();
    while (lists.next()) |entries| freeFeatureEntries(gpa, entries.*);
    stack.feature_lists.deinit(gpa);
    stack.computed.deinit(gpa);
    for (stack.feature_values.items) |values| freeFeatureValues(gpa, values);
    stack.feature_values.deinit(gpa);
    stack.palettes_arena.promote(gpa).deinit();
    for (stack.palette_mixes.items) |mix| gpa.free(mix.parts);
    stack.palette_mixes.deinit(gpa);
    for (stack.palette_colors.items) |colors| gpa.free(colors);
    stack.palette_colors.deinit(gpa);
    stack.fallback_buffer.deinit();
    stack.buffer.deinit();
    stack.icons.deinit(gpa);
    stack.paths.deinit(gpa);
    stack.library.deinit();
    if (stack.config) |*config| config.deinit();
    stack.* = undefined;
}

fn deinitFamilies(families: *std.hash_map.Auto(text.Family, []const Entry), gpa: Allocator) void {
    var lists = families.valueIterator();
    while (lists.next()) |entries| freeEntries(gpa, entries.*);
    families.deinit(gpa);
}

fn freeEntries(gpa: Allocator, entries: []const Entry) void {
    for (entries) |entry| switch (entry) {
        .name => |name| gpa.free(name),
        .generic => {},
    };
    gpa.free(entries);
}

/// Tells the stack the families of the list `family`, which is
/// `text.Family.list(entries)`, and returns whether it learned something. The
/// stack keeps a copy and forgets the faces it found for the family before.
pub fn addFamily(stack: *Text, family: text.Family, entries: []const text.Family.Entry) Allocator.Error!bool {
    if (!family.isList() or stack.families.contains(family)) return false;
    try stack.families.ensureUnusedCapacity(stack.gpa, 1);
    const kept = try stack.gpa.alloc(Entry, entries.len);
    var made: usize = 0;
    errdefer freeEntries(stack.gpa, kept[0..made]);
    for (entries, kept) |entry, *copy| {
        copy.* = switch (entry) {
            .name => |name| .{ .name = try stack.gpa.dupeSentinel(u8, name, 0) },
            .generic => |generic| .{ .generic = generic },
        };
        made += 1;
    }
    stack.families.putAssumeCapacityNoClobber(family, kept);
    stack.forgetMatches();
    return true;
}

/// Forgets the face each font found, which a family, a file or a rule the
/// stack learned may change. The faces stay, so every id handed out still
/// draws.
fn forgetMatches(stack: *Text) void {
    stack.matches.clearRetainingCapacity();
    stack.variant_matches.clearRetainingCapacity();
}

pub const AddFileError = Allocator.Error || error{
    /// HarfBuzz reads no face in the file.
    UnsupportedFont,
};

/// Gives the stack a copy of a font file the app holds. Each face serves the
/// family its name table gives, and one that names none serves a sheet's
/// `@font-face` alone, which finds the file by `file.name`. A WOFF or WOFF2 is unwrapped once here. A font asked for before
/// takes the file's faces only when asked anew, so add files before drawing.
pub fn addFile(stack: *Text, file: text.File) AddFileError!void {
    const gpa = stack.gpa;
    try stack.files.ensureUnusedCapacity(gpa, 1);
    const copy = try gpa.dupe(u8, file.bytes);
    errdefer gpa.free(copy);
    const unwrapped = try stack.unwrap(copy);
    errdefer if (unwrapped) |font| gpa.free(font);
    const bytes: []const u8 = unwrapped orelse copy;
    const wrapped: []const u8 = if (unwrapped != null) copy else &.{};
    const name = try gpa.dupe(u8, file.name);
    errdefer gpa.free(name);

    var blob: harfbuzz.Blob = try .fixed(bytes);
    defer blob.close();
    var described: std.ArrayList(File.Described) = .empty;
    errdefer {
        for (described.items) |face| gpa.free(face.family);
        described.deinit(gpa);
    }
    for (0..blob.faceCount()) |position| {
        const index: u32 = @intCast(position);
        var font = harfbuzz.Font.init(blob, index, null) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.UnsupportedFont => continue,
        };
        defer font.deinit();
        var name_buffer: [256]u8 = undefined;
        const family = font.familyName(&name_buffer);
        try described.ensureUnusedCapacity(gpa, 1);
        described.appendAssumeCapacity(.{ .index = index, .family = try gpa.dupe(u8, family), .serves = servesOf(font, bytes, index) });
    }
    if (described.items.len == 0) return error.UnsupportedFont;
    stack.files.appendAssumeCapacity(.{ .name = name, .bytes = bytes, .wrapped = wrapped, .faces = try described.toOwnedSlice(gpa) });
    stack.forgetMatches();
}

/// The OpenType font inside `bytes` when they are a WOFF or WOFF2, which
/// HarfBuzz does not read, as bytes the stack owns. Null for any other file,
/// and for one FreeType cannot unwrap, as one built without zlib or Brotli.
fn unwrap(stack: *Text, bytes: []const u8) Allocator.Error!?[]u8 {
    // The signatures of WOFF 1.0 §3 and WOFF 2.0 §4.
    if (!std.mem.startsWith(u8, bytes, "wOFF") and !std.mem.startsWith(u8, bytes, "wOF2")) return null;
    var face = stack.library.openFace(bytes, 0) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.UnsupportedFont => return null,
    };
    defer face.close();
    return face.sfnt(stack.gpa) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.UnsupportedFont => null,
    };
}

/// What a face serves by its own account: its weight and width, or their
/// ranges, and its style. A face oblique by its OS/2 table, or slanted and not
/// italic, is oblique at its slant, 14deg where it gives none, as WebKit does.
/// An upright one with an axis for its slant serves any slant the axis has.
fn servesOf(font: harfbuzz.Font, bytes: []const u8, index: u32) select.Face {
    // HarfBuzz gives the slant counterclockwise, and CSS clockwise.
    const slant = -font.style("slnt".*);
    const is_italic = font.style("ital".*) > 0;
    var serves: select.Face = .{};
    if (sfnt.isOblique(bytes, index) or (!is_italic and slant != 0)) {
        const angle = if (slant != 0) slant else select.default_oblique;
        serves.style = .{ .oblique = .{ angle, angle } };
    } else if (is_italic) {
        serves.style = .italic;
    } else {
        serves.auto.style = font.axis("slnt".*) != null or font.axis("ital".*) != null;
    }
    const weight = font.style("wght".*);
    serves.weight = if (font.axis("wght".*)) |axis| .{ axis.min, axis.max } else .{ weight, weight };
    const width = font.style("wdth".*);
    serves.stretch = if (font.axis("wdth".*)) |axis| .{ axis.min, axis.max } else .{ width, width };
    return serves;
}

/// Gives the stack a copy of a face a sheet's `@font-face` rule offers, and
/// returns whether it learned something. A rule's family hides an installed one
/// of the same name (css-fonts-4 §4), and a later rule with the same
/// descriptors is tried before an earlier one (§4.5).
pub fn addFaceRule(stack: *Text, rule: text.FaceRule) Allocator.Error!bool {
    const gpa = stack.gpa;
    const serves = servesOfRule(rule);
    // Sorted in a copy, and kept at the length that sorting left.
    const sorted = try gpa.dupe(Range, rule.ranges);
    defer gpa.free(sorted);
    const ranges = try gpa.dupe(Range, Range.normalize(sorted));
    errdefer gpa.free(ranges);
    for (stack.rules.items) |*held| {
        if (!held.isSame(rule, serves, ranges)) continue;
        gpa.free(ranges);
        if (held.is_offered) return false;
        held.is_offered = true;
        stack.forgetMatches();
        return true;
    }
    try stack.rules.ensureUnusedCapacity(gpa, 1);
    const family = try gpa.dupe(u8, rule.family);
    errdefer gpa.free(family);
    const sources = try gpa.alloc(text.FaceRule.Source, rule.sources.len);
    var made: usize = 0;
    errdefer {
        for (sources[0..made]) |source| freeSource(gpa, source);
        gpa.free(sources);
    }
    for (rule.sources, sources) |source, *copy| {
        copy.* = switch (source) {
            .local => |name| .{ .local = try gpa.dupe(u8, name) },
            .url => |url| url: {
                const name = try gpa.dupe(u8, url.name);
                errdefer gpa.free(name);
                break :url .{ .url = .{ .name = name, .integrity = try gpa.dupe(u8, url.integrity) } };
            },
        };
        made += 1;
    }
    stack.rules.appendAssumeCapacity(.{
        .family = family,
        .sources = sources,
        .serves = serves,
        .ranges = ranges,
        .features = rule.features,
        .variations = rule.variations,
        .size_adjust = rule.size_adjust,
        .overrides = rule.overrides,
    });
    stack.forgetMatches();
    return true;
}

/// Takes back a face `addFaceRule` gave, when the condition around its rule
/// stops holding: no font matches it, and lists that drew with it match again.
/// Its faces stay open for when it comes back. Returns whether it changed
/// something.
pub fn withdrawFaceRule(stack: *Text, rule: text.FaceRule) Allocator.Error!bool {
    const gpa = stack.gpa;
    const serves = servesOfRule(rule);
    const sorted = try gpa.dupe(Range, rule.ranges);
    defer gpa.free(sorted);
    const ranges = Range.normalize(sorted);
    for (stack.rules.items) |*held| {
        if (!held.is_offered or !held.isSame(rule, serves, ranges)) continue;
        held.is_offered = false;
        stack.forgetMatches();
        return true;
    }
    return false;
}

/// What a rule's descriptors say its face serves.
fn servesOfRule(rule: text.FaceRule) select.Face {
    const weight = rule.weight orelse [2]text.Font.Weight{ .regular, .regular };
    const stretch = rule.stretch orelse [2]text.Stretch{ .normal, .normal };
    return .{
        .weight = .{ weight[0].number(), weight[1].number() },
        .style = switch (rule.style) {
            .auto, .normal => .normal,
            .italic => .italic,
            .oblique => |range| .{ .oblique = .{ @floatFromInt(range[0]), @floatFromInt(range[1]) } },
        },
        .stretch = .{ stretch[0].percent(), stretch[1].percent() },
        .auto = .{ .weight = rule.weight == null, .style = rule.style == .auto, .stretch = rule.stretch == null },
    };
}

/// Tells the stack the entries of the list of features `list`, which is
/// `text.FeatureList.of(entries)`, so that a run whose variant names the
/// list is shaped with them, and returns whether it learned something. The
/// stack keeps a copy. Telling it a list it knows changes nothing.
pub fn addFeatures(stack: *Text, list: text.FeatureList, entries: []const text.FeatureList.Entry) Allocator.Error!bool {
    _ = stack.computed.features.swapRemove(list);
    return stack.keepFeatures(list, entries);
}

/// Tells the stack the entries of a list as `addFeatures` does, which it keeps
/// until a `retainNames` whose `used` lacks it.
pub fn nameFeatures(stack: *Text, list: text.FeatureList, entries: []const text.FeatureList.Entry) Allocator.Error!void {
    try stack.computed.features.ensureUnusedCapacity(stack.gpa, 1);
    if (try stack.keepFeatures(list, entries)) stack.computed.features.putAssumeCapacityNoClobber(list, {});
}

fn keepFeatures(stack: *Text, list: text.FeatureList, entries: []const text.FeatureList.Entry) Allocator.Error!bool {
    if (list == .none or stack.feature_lists.contains(list)) return false;
    const gpa = stack.gpa;
    try stack.feature_lists.ensureUnusedCapacity(gpa, 1);
    const kept = try gpa.alloc(text.FeatureList.Entry, entries.len);
    var made: usize = 0;
    errdefer {
        for (kept[0..made]) |entry| freeFeatureName(gpa, entry);
        gpa.free(kept);
    }
    for (entries, kept) |entry, *copy| {
        copy.* = switch (entry) {
            .setting, .variation => entry,
            .alternate => |alternate| .{ .alternate = .{ .kind = alternate.kind, .name = try gpa.dupe(u8, alternate.name) } },
        };
        made += 1;
    }
    stack.feature_lists.putAssumeCapacityNoClobber(list, kept);
    return true;
}

fn freeFeatureName(gpa: Allocator, entry: text.FeatureList.Entry) void {
    switch (entry) {
        .setting, .variation => {},
        .alternate => |alternate| gpa.free(alternate.name),
    }
}

fn freeFeatureEntries(gpa: Allocator, entries: []const text.FeatureList.Entry) void {
    for (entries) |entry| freeFeatureName(gpa, entry);
    gpa.free(entries);
}

/// Gives the stack a copy of what a sheet's `@font-feature-values` says of one
/// name, and returns whether it learned something. A later rule's values for a
/// held name win (css-fonts-4 §6.9). Families match in any case, and names
/// only in the same case, as in Firefox's gfxFontFeatureValueSet.
pub fn addFeatureValues(stack: *Text, values: text.FeatureValues) Allocator.Error!bool {
    const gpa = stack.gpa;
    for (stack.feature_values.items) |*held| {
        if (held.kind != values.kind or !std.mem.eql(u8, held.name, values.name) or !std.ascii.eqlIgnoreCase(held.family, values.family)) continue;
        if (std.mem.eql(u32, held.values, values.values)) return false;
        const numbers = try gpa.dupe(u32, values.values);
        gpa.free(held.values);
        held.values = numbers;
        return true;
    }
    try stack.feature_values.ensureUnusedCapacity(gpa, 1);
    const family = try gpa.dupe(u8, values.family);
    errdefer gpa.free(family);
    const name = try gpa.dupe(u8, values.name);
    errdefer gpa.free(name);
    const numbers = try gpa.dupe(u32, values.values);
    stack.feature_values.appendAssumeCapacity(.{ .family = family, .kind = values.kind, .name = name, .values = numbers });
    return true;
}

fn freeFeatureValues(gpa: Allocator, values: text.FeatureValues) void {
    gpa.free(values.values);
    gpa.free(values.name);
    gpa.free(values.family);
}

/// The values the family `family`'s `@font-feature-values` gives the name
/// of `alternate`, or null when it gives none.
fn valuesOf(stack: *const Text, family: []const u8, alternate: text.Alternate) ?[]const u32 {
    for (stack.feature_values.items) |values| {
        if (values.kind == alternate.kind and std.mem.eql(u8, values.name, alternate.name) and std.ascii.eqlIgnoreCase(values.family, family)) return values.values;
    }
    return null;
}

/// Gives the stack a copy of the palettes that a sheet defines, in order, in
/// place of those before, and returns whether they differ, after which it
/// finds its faces anew.
pub fn setPalettes(stack: *Text, palettes: []const text.PaletteValues) Allocator.Error!bool {
    if (stack.palettes.len == palettes.len) {
        for (stack.palettes, palettes) |held, given| {
            if (!held.eql(given)) break;
        } else return false;
    }
    var arena: std.heap.ArenaAllocator = .init(stack.gpa);
    errdefer arena.deinit();
    const kept = try arena.allocator().dupe(text.PaletteValues, palettes);
    for (kept) |*values| {
        values.family = try arena.allocator().dupe(u8, values.family);
        values.overrides = try arena.allocator().dupe(text.PaletteValues.Override, values.overrides);
    }
    stack.palettes_arena.promote(stack.gpa).deinit();
    stack.palettes_arena = arena.state;
    stack.palettes = kept;
    stack.forgetPalettes();
    return true;
}

/// Gives the stack a copy of a `palette-mix()`, and returns whether it learned
/// something, after which it finds its faces anew.
pub fn addPaletteMix(stack: *Text, mix: text.PaletteMix) Allocator.Error!bool {
    _ = stack.computed.palettes.swapRemove(mix.palette());
    if (!try stack.keepPaletteMix(mix)) return false;
    stack.forgetPalettes();
    return true;
}

/// Gives the stack a copy of a `palette-mix()` that no text has had, which it
/// keeps until a `retainNames` whose `used` lacks it.
pub fn namePaletteMix(stack: *Text, mix: text.PaletteMix) Allocator.Error!void {
    try stack.computed.palettes.ensureUnusedCapacity(stack.gpa, 1);
    if (try stack.keepPaletteMix(mix)) stack.computed.palettes.putAssumeCapacityNoClobber(mix.palette(), {});
}

fn keepPaletteMix(stack: *Text, mix: text.PaletteMix) Allocator.Error!bool {
    const palette = mix.palette();
    for (stack.palette_mixes.items) |held| if (held.palette() == palette) return false;
    try stack.palette_mixes.ensureUnusedCapacity(stack.gpa, 1);
    stack.palette_mixes.appendAssumeCapacity(.{ .method = mix.method, .parts = try stack.gpa.dupe(text.PaletteMix.Part, mix.parts) });
    return true;
}

/// Whether so many lists and mixes were told by `nameFeatures` and
/// `namePaletteMix` that a caller which knows those in use should call
/// `retainNames`: twice as many as it kept last, and 128 at least.
pub fn hasManyNames(stack: *const Text) bool {
    return stack.computed.count() >= stack.computed_crowd;
}

/// Forgets each list and each mix that no sheet names and that is not in `used`,
/// to which it adds the palettes that the mixes it keeps are made of.
pub fn retainNames(stack: *Text, gpa: Allocator, used: *text.Names) Allocator.Error!void {
    // A mix was told after those it is made of.
    var at = stack.palette_mixes.items.len;
    while (at != 0) {
        at -= 1;
        const mix = stack.palette_mixes.items[at];
        const palette = mix.palette();
        if (stack.computed.palettes.contains(palette) and !used.palettes.contains(palette)) {
            stack.gpa.free(mix.parts);
            _ = stack.palette_mixes.orderedRemove(at);
            _ = stack.computed.palettes.swapRemove(palette);
            continue;
        }
        for (mix.parts) |part| try used.palettes.put(gpa, part.palette, {});
    }
    const features = &stack.computed.features;
    const len = features.count();
    at = len;
    while (at != 0) {
        at -= 1;
        const list = features.keys()[at];
        if (used.features.contains(list)) continue;
        freeFeatureEntries(stack.gpa, stack.feature_lists.fetchRemove(list).?.value);
        features.swapRemoveAt(at);
    }
    // std's map leaves a tombstone for each removal, which lookups walk over.
    if (features.count() != len) stack.feature_lists.rehash();
    stack.computed_crowd = @max(least_crowd, 2 * stack.computed.count());
}

/// Forgets the faces found for requests, with those of the installed fonts
/// that a palette of a sheet opened. The faces stay open.
fn forgetPalettes(stack: *Text) void {
    stack.forgetMatches();
    for (stack.preferences.items) |slot| if (slot) |preference| switch (preference.choice.palette) {
        .normal, .light, .dark => {},
        _ => @memset(preference.slots, .untried),
    };
}

/// The palette that a face of `font`, a font of `family`, draws in for a
/// request of `palette`, as `Settings.palette` holds it.
fn paletteOf(stack: *Text, font: harfbuzz.Font, family: []const u8, palette: text.Palette) Allocator.Error!u32 {
    if (palette == .normal) return 0;
    const len = font.paletteLen();
    if (len == 0) return 0;
    const gpa = stack.gpa;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const first = try arena.allocator().alloc([4]u8, len);
    if (!font.palette(0, first)) return 0;
    const colors = try gpa.alloc([4]u8, len);
    errdefer gpa.free(colors);
    try stack.writePalette(arena.allocator(), font, family, palette, colors);
    const is_first = std.mem.eql(u8, std.mem.sliceAsBytes(first), std.mem.sliceAsBytes(colors));
    var vacant: ?usize = null;
    const held: ?usize = if (is_first) 0 else for (stack.palette_colors.items, 1..) |known, place| {
        if (std.mem.eql(u8, std.mem.sliceAsBytes(known), std.mem.sliceAsBytes(colors))) break place;
        if (known.len == 0) vacant = place;
    } else null;
    if (held) |place| {
        gpa.free(colors);
        return @intCast(place);
    }
    if (vacant) |place| {
        stack.palette_colors.items[place - 1] = colors;
        return @intCast(place);
    }
    try stack.palette_colors.append(gpa, colors);
    return @intCast(stack.palette_colors.items.len);
}

/// Writes the colors of `palette` for `font`, a font of `family` with a
/// palette of as many colors as `out` (css-fonts-4 §9.1), the font's first
/// where nothing defines it.
fn writePalette(stack: *const Text, arena: Allocator, font: harfbuzz.Font, family: []const u8, palette: text.Palette, out: [][4]u8) Allocator.Error!void {
    var base: ?u32 = null;
    var overrides: []const text.PaletteValues.Override = &.{};
    switch (palette) {
        .normal => {},
        .light => base = font.paletteFor(.light),
        .dark => base = font.paletteFor(.dark),
        _ => {
            for (stack.palette_mixes.items) |mix| if (mix.palette() == palette) return stack.mixPalettes(arena, font, family, mix, out);
            var at = stack.palettes.len;
            while (at != 0) {
                at -= 1;
                const values = stack.palettes[at];
                if (values.palette != palette or !std.ascii.eqlIgnoreCase(values.family, family)) continue;
                base = switch (values.base) {
                    .light => font.paletteFor(.light),
                    .dark => font.paletteFor(.dark),
                    .index => |index| index,
                };
                overrides = values.overrides;
                break;
            }
        },
    }
    if (!font.palette(base orelse 0, out)) std.safety.assert(font.palette(0, out));
    for (overrides) |override| {
        if (override.index < out.len) out[override.index] = .{ override.color.r, override.color.g, override.color.b, override.color.a };
    }
}

/// Writes into `out` the colors of `mix`, each mixed from those of the same
/// index in its parts.
fn mixPalettes(stack: *const Text, arena: Allocator, font: harfbuzz.Font, family: []const u8, mix: text.PaletteMix, out: [][4]u8) Allocator.Error!void {
    const css_color = zui.css.color;
    const items = try arena.alloc(css_color.Item, out.len * mix.parts.len);
    for (mix.parts, 0..) |part, at| {
        try stack.writePalette(arena, font, family, part.palette, out);
        for (out, 0..) |color, index| {
            items[index * mix.parts.len + at] = .{
                .color = .fromColor(.{ .r = color[0], .g = color[1], .b = color[2], .a = color[3] }),
                .percentage = part.percentage,
            };
        }
    }
    for (out, 0..) |*color, index| {
        const mixed = css_color.mixColors(items[index * mix.parts.len ..][0..mix.parts.len], mix.method).toColor();
        color.* = .{ mixed.r, mixed.g, mixed.b, mixed.a };
    }
}

/// The family the font of face `id` names itself, whatever family a rule
/// serves with it, as for the `font` of a glyph. The name is the stack's and
/// lasts as long as the face.
pub fn familyOf(stack: *const Text, id: FontId) []const u8 {
    const face = &stack.faces.items[@backingInt(id)];
    switch (face.source) {
        .bundled => return "Inter",
        .app => |app| for (stack.files.items[app.file].faces) |described| {
            if (described.index == app.index) return described.family;
        },
        .file => {},
    }
    return face.family;
}

/// Appends to `out` the name of each family a font may name: those of the
/// installed fonts, of the files the app handed over, and Inter. The names
/// are the stack's and last until the next call. A family may come more
/// than once.
pub fn familyNames(stack: *Text, gpa: Allocator, out: *std.ArrayList([]const u8)) Allocator.Error!void {
    if (stack.listed) |*set| set.deinit();
    stack.listed = null;
    try out.append(gpa, "Inter");
    for (stack.files.items) |file| {
        for (file.faces) |face| if (face.family.len != 0) try out.append(gpa, face.family);
    }
    const config = stack.config orelse return;
    stack.listed = try config.families();
    const set = stack.listed.?;
    try out.ensureUnusedCapacity(gpa, set.len());
    for (0..set.len()) |index| {
        if (set.pattern(index).family(0)) |name| out.appendAssumeCapacity(name);
    }
}

pub const MatchError = Allocator.Error || error{
    /// No installed font serves the request, and the libraries cannot read
    /// Inter either, as a FreeType built without variable fonts cannot.
    FontNotFound,
};

/// Returns the face for `font`: that of the first family of its list that is
/// here, with the later ones to fall back on, or that of its generic family. A
/// family the stack was not told is the list's generic one. Inter comes from
/// the binary when nothing else serves. The same face always has the same id.
pub fn matchFont(stack: *Text, font: text.Font) MatchError!FontId {
    if (stack.matches.get(font)) |id| return id;
    try stack.matches.ensureUnusedCapacity(stack.gpa, 1);
    zui.trace.mark("match-start");
    const id = try stack.match(font, .{});
    zui.trace.mark("match-end");
    stack.matches.putAssumeCapacityNoClobber(font, id);
    return id;
}

/// Returns the face for `font` as `matchFont` does, of the width, oblique and
/// synthesis that `variant` asks for. A language with forms of Han keeps the
/// face a text with no language finds, and draws only its CJK in the faces
/// found for those forms, as browsers choose a list's families.
pub fn matchVariant(stack: *Text, font: text.Font, variant: *const text.Variant) MatchError!FontId {
    if (!variant.choosesFace()) return stack.matchFont(font);
    const key: VariantKey = .of(font, variant);
    if (stack.variant_matches.get(key)) |id| return id;
    try stack.variant_matches.ensureUnusedCapacity(stack.gpa, 1);
    var choice: Choice = .of(variant);
    const forms = choice.forms;
    choice.forms = null;
    const plain = if (std.meta.eql(choice, Choice{})) try stack.matchFont(font) else try stack.match(font, choice);
    const id = if (forms) |asked| han: {
        choice.forms = asked;
        break :han try stack.hanFace(plain, try stack.match(font, choice));
    } else plain;
    stack.variant_matches.putAssumeCapacityNoClobber(key, id);
    return id;
}

/// The face `plain` with `han`, the face found for its language's forms of
/// Han, to draw the CJK of its runs: a face sharing all of `plain` but
/// `Face.han`. `plain` itself when the two are the same or `plain` is a ranged
/// list. Two requests of the same two faces share it.
fn hanFace(stack: *Text, plain: FontId, han: FontId) Allocator.Error!FontId {
    if (plain == han) return plain;
    const served = stack.faces.items[@backingInt(plain)];
    if (served.ranged != null) return plain;
    const owner = stack.ownerOf(plain);
    for (stack.faces.items, 0..) |face, id| {
        if (face.han != han or face.owner != owner or face.percent != 100 or face.preference != served.preference) continue;
        if (!std.mem.eql(FontId, face.fallbacks, served.fallbacks) or face.features != served.features) continue;
        if (std.ascii.eqlIgnoreCase(face.family, served.family)) return @fromBackingInt(@intCast(id));
    }
    const id = try stack.newId() orelse return plain;
    var face = served;
    face.owner = owner;
    face.fallbacks = try stack.gpa.dupe(FontId, served.fallbacks);
    face.han = han;
    stack.putFace(id, face);
    return id;
}

/// Finds the face for a request that the matches do not hold.
fn match(stack: *Text, font: text.Font, choice: Choice) MatchError!FontId {
    var one: [1]Entry = undefined;
    const entries = stack.entriesOf(font.family, &one);
    var primary: ?FontId = null;
    var generic_face: ?FontId = null;
    stack.later.clearRetainingCapacity();
    stack.members.clearRetainingCapacity();
    var is_ranged = false;
    for (entries) |entry| {
        if (entry == .name and try stack.addComposite(entry.name, font, choice)) {
            is_ranged = true;
            continue;
        }
        const id = try stack.matchEntry(entry, font, choice) orelse continue;
        if (entry == .generic and generic_face == null) generic_face = id;
        try stack.members.append(stack.gpa, .{ .slot = .{ .loaded = id } });
        if (primary == null) {
            primary = id;
        } else if (id != primary.? and std.mem.findScalar(FontId, stack.later.items, id) == null) {
            try stack.later.append(stack.gpa, id);
        }
    }
    if (is_ranged) return stack.matchRanged(font, choice, generic_face);
    // A list none of whose families is here takes its generic family, as
    // css-fonts-4 §5 takes the default font then.
    const first = primary orelse (try stack.matchEntry(.{ .generic = font.family.generic() }, font, choice)).?;
    // After the list's families comes the system's fallback, css-fonts-4 §5's
    // last step, from the installed fonts of the list's generic family.
    var system: ?FontId = null;
    if (generic_face == null and stack.faces.items[@backingInt(first)].preference == null) {
        const generic = (try stack.matchEntry(.{ .generic = font.family.generic() }, font, choice)).?;
        if (stack.faces.items[@backingInt(generic)].preference != null) system = generic;
    }
    if (stack.later.items.len == 0 and system == null) return first;
    return stack.listFace(first, stack.later.items, system orelse generic_face);
}

/// Adds to `stack.members` the faces the `@font-face` rules of the family
/// `name` offer `font` as one composite face (css-fonts-4 §5.2), the last
/// declared first (§4.5), none opened. Returns false for a family with no rule,
/// and for one whose chosen rule stands alone with no range.
fn addComposite(stack: *Text, name: []const u8, font: text.Font, choice: Choice) Allocator.Error!bool {
    stack.candidates.clearRetainingCapacity();
    stack.places.clearRetainingCapacity();
    for (stack.rules.items, 0..) |rule, index| {
        if (!rule.is_offered or !std.ascii.eqlIgnoreCase(rule.family, name)) continue;
        try stack.candidates.append(stack.gpa, rule.serves);
        try stack.places.append(stack.gpa, .{ @intCast(index), 0 });
    }
    const candidates = stack.candidates.items;
    const chosen = select.best(candidates, requestOf(font, choice)) orelse return false;
    var count: usize = 0;
    var has_range = false;
    for (candidates, stack.places.items) |serves, place| {
        if (!select.isSame(serves, candidates[chosen])) continue;
        count += 1;
        if (stack.rules.items[place[0]].ranges.len != 0) has_range = true;
    }
    if (count == 1 and !has_range) return false;
    try stack.members.ensureUnusedCapacity(stack.gpa, count);
    var index = candidates.len;
    while (index != 0) {
        index -= 1;
        if (!select.isSame(candidates[index], candidates[chosen])) continue;
        const place = stack.places.items[index][0];
        stack.members.appendAssumeCapacity(.{ .ranges = stack.rules.items[place].ranges, .rule = place, .slot = .untried });
    }
    return true;
}

/// The face of a list whose faces are in `stack.members`, one limited by a
/// `unicode-range`: one sharing the handles of the first member whose ranges
/// hold a space and whose font loads (css-fonts-4 §2.1), or else of `generic`.
fn matchRanged(stack: *Text, font: text.Font, choice: Choice, generic: ?FontId) MatchError!FontId {
    var generic_face = generic;
    var first: ?FontId = null;
    var primary: u32 = 0;
    for (stack.members.items, 0..) |*member, index| {
        if (!Range.holds(member.ranges, ' ')) continue;
        first = try stack.memberFace(member, font, choice) orelse continue;
        primary = @intCast(index);
        break;
    }
    const shaped = first orelse none: {
        const id = (try stack.matchEntry(.{ .generic = font.family.generic() }, font, choice)).?;
        primary = @intCast(stack.members.items.len);
        try stack.members.append(stack.gpa, .{ .slot = .{ .loaded = id } });
        if (generic_face == null) generic_face = id;
        break :none id;
    };
    // The system's fallback, as in `match`.
    var system: ?FontId = null;
    if (generic_face == null and stack.faces.items[@backingInt(shaped)].preference == null) {
        const id = (try stack.matchEntry(.{ .generic = font.family.generic() }, font, choice)).?;
        if (stack.faces.items[@backingInt(id)].preference != null) system = id;
    }
    return stack.rangedFace(shaped, primary, font, choice, system orelse generic_face);
}

/// The face of `member` for `font`, opened from the first source of its
/// rule that loads the first time it is asked for, or null when none
/// loads.
fn memberFace(stack: *Text, member: *Member, font: text.Font, choice: Choice) Allocator.Error!?FontId {
    switch (member.slot) {
        .untried => {},
        .unusable => return null,
        .loaded => |id| return id,
    }
    const place = member.rule.?;
    const rule = stack.rules.items[place];
    for (rule.sources) |source| {
        const opened = try stack.loadSource(source, font, choice, place) orelse continue;
        const id = try stack.servedFace(opened, rule);
        member.slot = .{ .loaded = id };
        return id;
    }
    log.debug("no source of a @font-face rule of {s} loads", .{rule.family});
    if (!stack.isFull()) member.slot = .unusable;
    return null;
}

/// The face of a list whose members are in `stack.members`, of which
/// that at `primary` has the face `first`: a face that shares the handles
/// of `first`, keeps the members, and falls back on the installed fonts in
/// the order of `generic_face`, or of `first`. Two requests of the same
/// font for the same members share it.
fn rangedFace(stack: *Text, first: FontId, primary: u32, font: text.Font, choice: Choice, generic_face: ?FontId) MatchError!FontId {
    const members = stack.members.items;
    const preference = stack.faces.items[@backingInt(generic_face orelse first)].preference;
    const owner = stack.ownerOf(first);
    for (stack.faces.items, 0..) |face, id| {
        const held = face.ranged orelse continue;
        if (face.owner != owner or face.preference != preference or held.primary != primary or held.members.len != members.len) continue;
        if (!std.meta.eql(held.font, font) or !std.meta.eql(held.choice, choice)) continue;
        const same = for (held.members, members) |a, b| {
            if (!a.eql(b)) break false;
        } else true;
        if (same) return @fromBackingInt(@intCast(id));
    }
    const id = try stack.newId() orelse return first;
    const list = try stack.gpa.create(Ranged);
    errdefer stack.gpa.destroy(list);
    list.* = .{ .font = font, .choice = choice, .members = try stack.gpa.dupe(Member, members), .primary = primary };
    var face = stack.faces.items[@backingInt(first)];
    face.owner = owner;
    face.ranged = list;
    face.preference = preference;
    stack.putFace(id, face);
    return id;
}

/// The entries of the list `family`: those the stack was told, the one
/// generic family a family that is no list is, or the list's generic
/// family when the stack was told nothing of it.
fn entriesOf(stack: *const Text, family: text.Family, one: *[1]Entry) []const Entry {
    if (!family.isList()) {
        one[0] = .{ .generic = family };
        return one;
    }
    if (stack.families.get(family)) |entries| return entries;
    one[0] = if (family == inter.family) .{ .name = "Inter" } else .{ .generic = family.generic() };
    return one;
}

/// The face of one entry of a list for `font`, or null when the family is
/// not here. A generic family is always here.
fn matchEntry(stack: *Text, entry: Entry, font: text.Font, choice: Choice) MatchError!?FontId {
    switch (entry) {
        .generic => |generic| {
            const config = stack.config orelse return try stack.bundledFace(font, choice, null);
            const name: [:0]const u8 = switch (generic) {
                .serif => "serif",
                .mono => "monospace",
                else => "sans-serif",
            };
            return try stack.matchInstalled(config, name, font, choice, .substitute);
        },
        .name => |name| {
            if (try stack.matchRule(name, font, choice)) |id| return id;
            if (try stack.matchFile(name, font, choice)) |id| return id;
            if (std.ascii.eqlIgnoreCase(name, "Inter")) {
                // Inter is the same everywhere, so an installed copy never stands in for
                // the bundled one. The installed fonts still serve what Inter lacks.
                const config = stack.config orelse return try stack.bundledFace(font, choice, null);
                const preference = try stack.sort(config, "Inter", font, choice);
                return try stack.bundledFace(font, choice, preference);
            }
            const config = stack.config orelse return null;
            return try stack.matchInstalled(config, name, font, choice, .exact);
        },
    }
}

/// Whether Fontconfig may answer a family with a face of another, as it
/// does for a generic family, or must find one of that family.
const Strictness = enum { substitute, exact };

/// The installed face Fontconfig ranks closest to `font` in the family
/// `name`. A generic family that no installed font serves gets Inter. A
/// family by name that is not installed is not here, and gives null.
fn matchInstalled(stack: *Text, config: fontconfig.Config, name: [:0]const u8, font: text.Font, choice: Choice, strictness: Strictness) MatchError!?FontId {
    const preference = try stack.sort(config, name, font, choice);
    const set = stack.preferences.items[preference].?.sorted.set;
    const family: ?[]const u8 = switch (strictness) {
        .substitute => null,
        .exact => try acceptedFamily(config, set, name) orelse {
            // Nothing refers to a preference that gave no face, so it can go.
            stack.dropUnused(preference);
            return null;
        },
    };
    // Of the faces of the family, css-fonts-4 §5.2 chooses in its own
    // order, which Fontconfig's nearest weight is not: a weight above 500
    // looks at heavier faces first, so 501 takes a bold face before a
    // regular one. Of faces that tie, Fontconfig's order decides. A
    // generic family takes the family of the font Fontconfig puts first.
    if (family orelse if (set.len() != 0) set.pattern(0).family(0) else null) |accepted| {
        stack.candidates.clearRetainingCapacity();
        stack.places.clearRetainingCapacity();
        for (0..set.len()) |index| {
            const pattern = set.pattern(index);
            if (!pattern.isOfFamily(accepted)) continue;
            try stack.candidates.append(stack.gpa, servesOfPattern(pattern));
            try stack.places.append(stack.gpa, .{ @intCast(index), 0 });
        }
        while (select.best(stack.candidates.items, mappedRequestOf(font, choice))) |chosen| {
            const index = stack.places.items[chosen][0];
            _ = stack.candidates.orderedRemove(chosen);
            _ = stack.places.orderedRemove(chosen);
            if (try stack.candidate(preference, index)) |id| return id;
        }
    }
    // A generic family whose family loads no face takes any that loads.
    if (strictness == .substitute) {
        for (0..set.len()) |index| {
            if (try stack.candidate(preference, index)) |id| return id;
        }
    }
    if (strictness == .exact) {
        stack.dropUnused(preference);
        return null;
    }
    return try stack.bundledFace(font, choice, preference);
}

/// The family whose faces may serve a request of `name`, with `set` in
/// Fontconfig's order, or null when it is not here. As WebKit's
/// FontCacheFreeType.cpp, it takes the first font's family when that is
/// `name`, when `name` is a generic name, or when it is a strong alias.
fn acceptedFamily(config: fontconfig.Config, set: fontconfig.FontSet, name: [:0]const u8) Allocator.Error!?[]const u8 {
    if (set.len() == 0) return null;
    const first = set.pattern(0);
    if (first.isOfFamily(name)) return name;
    const family = first.family(0) orelse return null;
    const generic_names = [_][]const u8{ "sans", "sans-serif", "serif", "monospace", "fantasy", "cursive" };
    for (generic_names) |generic| {
        if (std.ascii.eqlIgnoreCase(name, generic)) return family;
    }
    if (try config.isStrongAlias(name, family)) return family;
    return null;
}

/// Forgets the preference `preference` when no face was loaded for it.
fn dropUnused(stack: *Text, preference: u32) void {
    const slot = &stack.preferences.items[preference];
    for (slot.*.?.slots) |font| if (font == .loaded) return;
    slot.*.?.deinit(stack.gpa);
    slot.* = null;
}

/// Sorts every installed font for `font` in the family `name`, and for the
/// language whose forms of Han `choice` asks for, and returns the index of
/// the preference that keeps the order.
fn sort(stack: *Text, config: fontconfig.Config, name: [:0]const u8, font: text.Font, choice: Choice) Allocator.Error!u32 {
    const language: text.Language = if (choice.forms) |forms| forms.language() else .none;
    return stack.sortFor(config, name, font, choice, language);
}

/// Sorts every installed font as `sort` does, for `language`, or for the
/// process's locale when it is none. For a language that asks for forms
/// of Han, a face of a collection that draws other forms gives its place to
/// the face of the same collection that draws them (`preferForms`).
fn sortFor(stack: *Text, config: fontconfig.Config, name: [:0]const u8, font: text.Font, choice: Choice, language: text.Language) Allocator.Error!u32 {
    const sorted = try stack.sortedFor(config, name, font, choice, language);
    const index = for (stack.preferences.items, 0..) |held, index| {
        if (held == null) break index;
    } else added: {
        try stack.preferences.append(stack.gpa, null);
        break :added stack.preferences.items.len - 1;
    };
    const slots = try stack.gpa.alloc(Preference.Slot, sorted.set.len());
    @memset(slots, .untried);
    stack.preferences.items[index] = .{ .sorted = sorted, .slots = slots, .font = font, .choice = choice };
    return @intCast(index);
}

/// The order of the installed fonts for a request, which Fontconfig sorts for
/// the first that asks for the same family, weight, slant, width and language.
fn sortedFor(stack: *Text, config: fontconfig.Config, name: [:0]const u8, font: text.Font, choice: Choice, language: text.Language) Allocator.Error!*Sorted {
    const gpa = stack.gpa;
    const weight: fontconfig.Weight = .ofCss(font.weight.number());
    const slant: fontconfig.Slant = if (!font.italic) .roman else if (choice.oblique != 0) .oblique else .italic;
    const width: i32 = @round(choice.stretch.percent());
    for (stack.sorted.items) |held| {
        if (held.weight != weight or held.slant != slant or held.width != width or !std.meta.eql(held.language, language)) continue;
        if (std.mem.eql(u8, held.family, name)) return held;
    }
    try stack.sorted.ensureUnusedCapacity(gpa, 1);
    var buffer: [fontconfig_language_len + 1]u8 = undefined;
    var set = try config.sort(.{ .family = name, .weight = weight, .slant = slant, .width = width, .language = fontconfigLanguage(language, &buffer) });
    errdefer set.deinit();
    if (language.han()) |forms| preferForms(set, forms);
    const family = try gpa.dupeSentinel(u8, name, 0);
    errdefer gpa.free(family);
    const made = try gpa.create(Sorted);
    made.* = .{ .set = set, .family = family, .weight = weight, .slant = slant, .width = width, .language = language };
    stack.sorted.appendAssumeCapacity(made);
    return made;
}

/// The longest language `fontconfigLanguage` writes: a code of three
/// letters, a hyphen and a region of three digits.
const fontconfig_language_len = 7;

/// `language` as Fontconfig names the languages its fonts cover, which is
/// the form of RFC 3066 in lowercase, or null for none. Fontconfig knows
/// the Chinese of each region by the region alone, so Han's forms give
/// `zh-cn`, `zh-tw` and `zh-hk`, and a script, which it reads in no tag,
/// is dropped from any other.
fn fontconfigLanguage(language: text.Language, buffer: *[fontconfig_language_len + 1]u8) ?[:0]const u8 {
    if (language.isNone()) return null;
    if (language.han()) |forms| return switch (forms) {
        .japanese => "ja",
        .korean => "ko",
        .simplified_chinese => "zh-cn",
        .traditional_chinese => "zh-tw",
        .hong_kong_chinese => "zh-hk",
    };
    var w: std.Io.Writer = .fixed(buffer);
    w.writeAll(language.codeSlice()) catch unreachable;
    const region = language.regionSlice();
    if (region.len != 0) {
        w.writeByte('-') catch unreachable;
        for (region) |letter| w.writeByte(std.ascii.toLower(letter)) catch unreachable;
    }
    w.writeByte(0) catch unreachable;
    const written = w.buffered();
    return written[0 .. written.len - 1 :0];
}

/// Moves to the front of `set` each face of a collection that draws `forms` of
/// Han by default, in place of the first face of the same file and style that
/// draws others, as Noto Sans CJK's regional faces need. A face's forms come
/// from its `name` table, and a face that names none keeps its place.
fn preferForms(set: fontconfig.FontSet, forms: text.Language.Han) void {
    var file: ?harfbuzz.Blob = null;
    var file_path: [:0]const u8 = "";
    defer if (file) |*open_file| open_file.close();
    var index: usize = 0;
    while (index < set.len()) : (index += 1) {
        const pattern = set.pattern(index);
        if (!pattern.hasChar(first_han)) continue;
        const path = pattern.file() orelse continue;
        const bytes = bytesOf(&file, &file_path, path) orelse continue;
        const own = sfnt.hanForms(bytes, pattern.index() & 0xffff) orelse continue;
        if (own == forms) continue;
        for (index + 1..set.len()) |later| {
            const other = set.pattern(later);
            const other_path = other.file() orelse continue;
            if (!std.mem.eql(u8, other_path, path) or !isSameStyle(pattern, other)) continue;
            if (sfnt.hanForms(bytes, other.index() & 0xffff) != forms) continue;
            set.swap(index, later);
            break;
        }
    }
}

/// U+4E00, the first character of the block of CJK Unified Ideographs,
/// which every font that has Han has.
const first_han = 0x4E00;

/// The bytes of the font file at `path`, which `file` holds open from one
/// call to the next while the path is the same, or null when it cannot be
/// read.
fn bytesOf(file: *?harfbuzz.Blob, file_path: *[:0]const u8, path: [:0]const u8) ?[]const u8 {
    if (file.*) |open_file| {
        if (std.mem.eql(u8, file_path.*, path)) return open_file.bytes();
        file.*.?.close();
        file.* = null;
    }
    file.* = harfbuzz.Blob.openFile(path) catch return null;
    file_path.* = path;
    return file.*.?.bytes();
}

/// Whether two installed fonts are alike in weight, slant, width and
/// spacing, so that one may stand for the other.
fn isSameStyle(a: fontconfig.Pattern, b: fontconfig.Pattern) bool {
    return a.weight() == b.weight() and a.slant() == b.slant() and std.meta.eql(a.width(), b.width()) and a.spacing() == b.spacing() and a.isVariable() == b.isVariable();
}

/// The preference that sorts the fonts of `preference` for `language`,
/// sorted on first use, and `preference` itself when it was sorted for
/// that language or the installed fonts are off. A fallback for a text in
/// `language` takes its fonts in this order.
fn preferenceFor(stack: *Text, preference: u32, language: text.Language) Allocator.Error!u32 {
    const kept = stack.preferences.items[preference].?;
    if (std.meta.eql(kept.sorted.language, language)) return preference;
    const config = stack.config orelse return preference;
    const key: LanguagePreference = .{ .preference = preference, .language = language };
    if (stack.language_preferences.get(key)) |found| return found;
    try stack.language_preferences.ensureUnusedCapacity(stack.gpa, 1);
    const sorted = try stack.sortFor(config, kept.sorted.family, kept.font, kept.choice, language);
    stack.language_preferences.putAssumeCapacityNoClobber(key, sorted);
    return sorted;
}

/// Returns the face of Inter at the weight and slant of `font`, loading it on
/// first use with `preference` to fall back on. An oblique takes the italic
/// file (css-fonts-4 §5.2). When Inter does not open, or as many faces are open
/// as may be, a face that is open stands in for it.
fn bundledFace(stack: *Text, font: text.Font, choice: Choice, preference: ?u32) MatchError!FontId {
    const key: BundledKey = .{ .italic = font.italic, .weight = font.weight, .variations = choice.variations, .size_adjust = choice.size_adjust };
    if (stack.bundled.get(key)) |id| return id;
    try stack.bundled.ensureUnusedCapacity(stack.gpa, 1);
    const file = if (font.italic) inter.italic else inter.upright;
    const id = stack.open(.{ .bundled = font.italic }, file, 0, null, preference, .{
        .weight = std.math.clamp(font.weight.number(), inter.weights[0], inter.weights[1]),
        .variations = choice.variations,
        .size_adjust = choice.size_adjust,
    }) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Unusable => stack.standIn(font.italic) orelse error.FontNotFound,
    };
    stack.bundled.putAssumeCapacityNoClobber(key, id);
    stack.nameFace(id, "Inter");
    return id;
}

/// The open face that draws a text whose own does not open: one of Inter of the
/// slant `italic`, or else any, or null when none is open.
fn standIn(stack: *Text, italic: bool) ?FontId {
    var found: ?FontId = null;
    for (stack.faces.items, 0..) |face, id| {
        if (face.isClosed() or face.owner != null) continue;
        const is_alike = face.source.eql(.{ .bundled = italic });
        if (found == null or is_alike) found = @fromBackingInt(@intCast(id));
        if (is_alike) break;
    }
    if (found != null and !stack.has_stood_in) {
        stack.has_stood_in = true;
        log.warn("a font does not open, with {d} faces open, and another draws its texts", .{stack.openCount()});
    }
    return found;
}

fn openCount(stack: *const Text) usize {
    return stack.faces.items.len - stack.closed_count;
}

/// Whether as many faces are open as may be.
fn isFull(stack: *const Text) bool {
    return stack.openCount() >= stack.face_limit;
}

/// The id that a new face takes, which `putFace` then puts there, or null when
/// as many are open as may be.
fn newId(stack: *Text) Allocator.Error!?FontId {
    if (stack.isFull()) return null;
    if (stack.closed_count != 0) for (stack.faces.items, 0..) |*face, index| {
        if (face.isClosed()) return @fromBackingInt(@intCast(index));
    };
    try stack.faces.ensureUnusedCapacity(stack.gpa, 1);
    return FontId.fromIndex(stack.faces.items.len);
}

/// Closes at most two of the faces that wait in `closing`.
fn closeWaiting(stack: *Text) void {
    for (0..2) |_| {
        var handles = stack.closing.pop() orelse return;
        handles.close();
    }
}

/// Puts `face` at `id`, which `newId` gave last.
fn putFace(stack: *Text, id: FontId, face: Face) void {
    const index = @backingInt(id);
    if (index == stack.faces.items.len) return stack.faces.appendAssumeCapacity(face);
    stack.faces.items[index] = face;
    stack.closed_count -= 1;
}

/// The least faces that are open before the stack asks for `closeFaces`, and the
/// least names it was told before it asks for `retainNames`.
const least_crowd = 128;

/// How many requests the stack keeps the faces of before it asks for
/// `closeFaces`, since a font that has no axis that moves draws each step in one
/// face.
const max_matches = 4096;

/// Whether so many faces are open that a caller which knows those in use should
/// call `closeFaces`: twice as many as it left open last, and 128 at least. A
/// font whose axes or whose `font-size-adjust` move leaves a face behind at each
/// step.
pub fn isCrowded(stack: *const Text) bool {
    return stack.openCount() >= stack.crowd or stack.variant_matches.count() >= max_matches or stack.bundled.count() >= max_matches;
}

/// The face that `matchFont` or `matchVariant` found for a request, or null for
/// one that neither was asked, or whose face `closeFaces` closed.
pub fn matched(stack: *const Text, font: text.Font, variant: *const text.Variant) ?FontId {
    return if (variant.choosesFace()) stack.variant_matches.get(.of(font, variant)) else stack.matches.get(font);
}

/// Closes each face that no face in `used` needs, and adds those that one needs
/// to `used`. A new face takes the id of a closed one, so the caller keeps no id
/// and no glyph of a face that is not in `used` after the call.
pub fn closeFaces(stack: *Text, used: *text.FaceSet) Allocator.Error!void {
    const gpa = stack.gpa;
    const faces = stack.faces.items;
    var is_kept: std.bit_set.Dynamic = try .initEmpty(gpa, stack.preferences.items.len);
    defer is_kept.deinit(gpa);
    try stack.closing.ensureUnusedCapacity(gpa, stack.openCount());
    for (0..faces.len) |index| if (used.isSet(index)) stack.useNeeded(used, @fromBackingInt(@intCast(index)));
    for (faces, 0..) |*face, index| {
        if (used.isSet(index)) {
            if (face.preference) |preference| is_kept.set(preference);
        } else if (!face.isClosed()) {
            if (face.handles()) |handles| stack.closing.appendAssumeCapacity(handles);
            face.deinit(gpa);
            face.* = .{ .source = .{ .bundled = false }, .blob = undefined, .font = undefined, .raster = undefined, .preference = null, .percent = 0 };
            stack.closed_count += 1;
        }
    }
    dropClosed(&stack.matches, used);
    dropClosed(&stack.variant_matches, used);
    dropClosed(&stack.bundled, used);
    if (stack.variant_matches.count() >= max_matches / 2) stack.variant_matches.clearRetainingCapacity();
    if (stack.bundled.count() >= max_matches / 2) stack.bundled.clearRetainingCapacity();
    for (stack.palette_colors.items, 1..) |*colors, place| {
        const is_used = for (faces) |*face| {
            if (face.settings.palette == place) break true;
        } else false;
        if (is_used) continue;
        gpa.free(colors.*);
        colors.* = &.{};
    }

    // A preference that a language sorted anew stays with the one it came from.
    var orders = stack.language_preferences.iterator();
    while (orders.next()) |order| {
        if (is_kept.isSet(order.key_ptr.preference)) is_kept.set(order.value_ptr.*);
    }
    orders = stack.language_preferences.iterator();
    while (orders.next()) |order| {
        if (!is_kept.isSet(order.key_ptr.preference) or !is_kept.isSet(order.value_ptr.*)) stack.language_preferences.removeByPtr(order.key_ptr);
    }
    for (stack.sorted.items) |sorted| sorted.is_named = false;
    for (stack.preferences.items, 0..) |*held, index| if (held.*) |*preference| {
        if (is_kept.isSet(index)) {
            preference.sorted.is_named = true;
            for (preference.slots) |*slot| switch (slot.*) {
                .loaded => |id| if (!used.isSet(@backingInt(id))) {
                    slot.* = .untried;
                },
                .untried, .unusable => {},
            };
        } else {
            preference.deinit(gpa);
            held.* = null;
        }
    };
    var at = stack.sorted.items.len;
    while (at != 0) {
        at -= 1;
        if (!stack.sorted.items[at].is_named) stack.sorted.swapRemove(at).destroy(gpa);
    }
    stack.crowd = @min(stack.face_limit, @max(least_crowd, 2 * stack.openCount()));
}

/// Adds to `used` the faces that face `id`, which is in it, needs.
fn useNeeded(stack: *const Text, used: *text.FaceSet, id: FontId) void {
    const face = &stack.faces.items[@backingInt(id)];
    for ([_]?FontId{ face.owner, face.lender, face.han }) |needed| {
        if (needed) |other| stack.use(used, other);
    }
    for (face.fallbacks) |other| stack.use(used, other);
    const list = face.ranged orelse return;
    for (list.members) |member| switch (member.slot) {
        .loaded => |other| stack.use(used, other),
        .untried, .unusable => {},
    };
}

fn use(stack: *const Text, used: *text.FaceSet, id: FontId) void {
    if (used.isSet(@backingInt(id))) return;
    used.set(@backingInt(id));
    stack.useNeeded(used, id);
}

/// Removes from `map`, whose values are faces, each entry of one that is not in
/// `used`.
fn dropClosed(map: anytype, used: *const text.FaceSet) void {
    const len = map.count();
    var entries = map.iterator();
    while (entries.next()) |entry| {
        if (!used.isSet(@backingInt(entry.value_ptr.*))) map.removeByPtr(entry.key_ptr);
    }
    // std's map leaves a tombstone for each removal, which lookups walk over.
    if (map.count() != len) map.rehash();
}

/// Gives the face `id` the family `family`, unless it has one. A face that
/// serves several families, as a file that a sheet's rule offers under a
/// name of its own and the app under its own, keeps the first it served.
fn nameFace(stack: *Text, id: FontId, family: []const u8) void {
    const face = &stack.faces.items[@backingInt(id)];
    if (face.family.len == 0) face.family = family;
}

/// What a face is opened as: the settings of its axes, and what the stack
/// makes up for it.
const Settings = struct {
    /// The settings of the `wght` and `wdth` axes, or 0 for an axis the font
    /// lacks or that stays at its default.
    weight: f32 = 0,
    width: f32 = 0,
    /// The settings of the `slnt` and `ital` axes, or null for an axis the
    /// font lacks.
    slant: ?f32 = null,
    italic: ?f32 = null,
    /// The axes that the descriptor and the property
    /// `font-variation-settings` set over these, each none for a font that
    /// has no axis of the list.
    ruled: text.FeatureList = .none,
    variations: text.FeatureList = .none,
    /// What `font-size-adjust` asks of the face, over the `size-adjust` of
    /// its rule.
    size_adjust: text.SizeAdjust = .none,
    /// The rule whose `size-adjust` or metrics the face has, by its place in
    /// `rules`, or null where it has its font's own.
    measured: ?u32 = null,
    /// The palette its glyphs draw in: 0 for the font's first, and else one
    /// more than the place of its colors in `palette_colors`.
    palette: u32 = 0,
    made: Made = .{},
};

/// The axes of a font that CSS sets by name, each null in a font without it.
const Axes = struct {
    weight: ?harfbuzz.Font.Axis = null,
    width: ?harfbuzz.Font.Axis = null,
    slant: ?harfbuzz.Font.Axis = null,
    italic: ?harfbuzz.Font.Axis = null,

    fn of(font: harfbuzz.Font) Axes {
        return .{ .weight = font.axis("wght".*), .width = font.axis("wdth".*), .slant = font.axis("slnt".*), .italic = font.axis("ital".*) };
    }
};

/// Opens face `index` of the font in `bytes`, whose source is `source`,
/// with `settings`, unless a face of the same source and settings is open,
/// whose id it returns. One that differs from an open face only in what
/// `font-size-adjust` asks shares its handles. `instance` is a named instance of
/// a variable font, counted from zero.
fn open(stack: *Text, source: Face.Source, bytes: []const u8, index: u32, instance: ?u32, preference: ?u32, settings: Settings) (Allocator.Error || error{Unusable})!FontId {
    var lender: ?FontId = null;
    for (stack.faces.items, 0..) |face, place| {
        if (face.isClosed() or face.owner != null or !face.source.eql(source)) continue;
        if (std.meta.eql(face.settings, settings)) return @fromBackingInt(@intCast(place));
        var alike = face.settings;
        alike.size_adjust = settings.size_adjust;
        if (lender == null and std.meta.eql(alike, settings)) lender = face.lender orelse @fromBackingInt(@intCast(place));
    }
    stack.closeWaiting();
    const id = try stack.newId() orelse return error.Unusable;
    if (lender) |lending| {
        var face = stack.faces.items[@backingInt(lending)];
        face.lender = lending;
        face.preference = preference;
        face.settings = settings;
        face.fallbacks = &.{};
        face.family = "";
        face.adjust = 1;
        if (!settings.size_adjust.isNone() or settings.measured != null) stack.setAdjust(&face);
        stack.putFace(id, face);
        return id;
    }

    var blob: harfbuzz.Blob = switch (source) {
        .file => |file| harfbuzz.Blob.openFile(file.path) catch {
            log.debug("passing over {s}: the file cannot be read", .{file.path});
            return error.Unusable;
        },
        .bundled, .app => try .fixed(bytes),
    };
    errdefer blob.close();
    const font_bytes = blob.bytes();
    var font = harfbuzz.Font.init(blob, index & 0xffff, instance) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.UnsupportedFont => {
            log.debug("passing over a font in which HarfBuzz reads no OpenType face", .{});
            return error.Unusable;
        },
    };
    errdefer font.deinit();
    var raster = stack.library.openFace(font_bytes, index) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.UnsupportedFont => {
            log.debug("passing over a font that FreeType cannot open", .{});
            return error.Unusable;
        },
    };
    errdefer raster.close();

    // The two libraries must agree on each axis, or glyphs would be drawn
    // narrower than they are spaced.
    try stack.collectVariations(settings);
    if (stack.variations.items.len != 0) {
        font.setVariations(stack.variations.items);
        raster.setVariations(stack.variations.items) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.AxisNotFound => return error.Unusable,
        };
    }
    if (settings.palette != 0) raster.setPalette(stack.palette_colors.items[settings.palette - 1]) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        // A FreeType built without colors draws in none.
        error.PaletteNotFound => {},
    };

    var face: Face = .{
        .source = source,
        .blob = blob,
        .font = font,
        .raster = raster,
        .preference = preference,
        .settings = settings,
        .has_han = font.glyph(first_han) != null,
    };
    if ((font.baseline(.roman) orelse 0) != 0) stack.raises_alphabetic = true;
    if (!settings.size_adjust.isNone() or settings.measured != null) stack.setAdjust(&face);
    stack.putFace(id, face);
    return id;
}

/// Puts into `stack.variations` the axes that a face of `settings` sets, in
/// the order of css-fonts-4 §7.2, where a later one of the same axis wins:
/// the weight, width and style, then the descriptor
/// `font-variation-settings`, then the property.
fn collectVariations(stack: *Text, settings: Settings) Allocator.Error!void {
    const gpa = stack.gpa;
    const variations = &stack.variations;
    variations.clearRetainingCapacity();
    if (settings.weight != 0) try variations.append(gpa, .of("wght".*, settings.weight));
    if (settings.width != 0) try variations.append(gpa, .of("wdth".*, settings.width));
    if (settings.slant) |slant| try variations.append(gpa, .of("slnt".*, slant));
    if (settings.italic) |italic| try variations.append(gpa, .of("ital".*, italic));
    for ([_]text.FeatureList{ settings.ruled, settings.variations }) |list| {
        for (stack.feature_lists.get(list) orelse &.{}) |entry| switch (entry) {
            .variation => |variation| try variations.append(gpa, .of(variation.tag, variation.value)),
            .setting, .alternate => {},
        };
    }
}

/// `list` when `font` has an axis that it sets, else none, so that a font
/// that no setting moves is opened once.
fn variationsIn(stack: *const Text, list: text.FeatureList, font: harfbuzz.Font) text.FeatureList {
    for (stack.feature_lists.get(list) orelse &.{}) |entry| switch (entry) {
        .variation => |variation| if (font.axis(variation.tag) != null) return list,
        .setting, .alternate => {},
    };
    return .none;
}

/// What the stack opens `font` with, a font read to look at its axes, for a
/// request of `asked` and `choice` for `family`: what `settingsFor` gives, the
/// axes and the palette that the properties set, and what the rule at `place`,
/// or no rule, sets.
fn settingsOf(stack: *Text, font: harfbuzz.Font, family: []const u8, asked: text.Font, choice: Choice, serves: select.Face, place: ?u32) Allocator.Error!Settings {
    var settings = settingsFor(asked, choice, serves, .of(font));
    settings.variations = stack.variationsIn(choice.variations, font);
    if (place) |rule| {
        settings.ruled = stack.variationsIn(stack.rules.items[rule].variations, font);
        settings.measured = stack.measuredBy(rule);
    }
    settings.palette = try stack.paletteOf(font, family, choice.palette);
    return settings;
}

/// `place` when the rule there gives its face a size or a metric past its
/// font's, else null, so that the faces of all other rules share handles.
fn measuredBy(stack: *const Text, place: u32) ?u32 {
    const rule = &stack.rules.items[place];
    return if (rule.size_adjust != 1 or !std.meta.eql(rule.overrides, .{})) place else null;
}

/// Sets the share of a size that `face`, just opened, is drawn at: the one
/// that brings its metric to the aspect of `font-size-adjust` (css-fonts-5
/// §3.4), which `size-adjust` changes nothing of (§4.4), or its rule's.
fn setAdjust(stack: *const Text, face: *Face) void {
    const asked = face.settings.size_adjust;
    if (asked.isNone()) {
        face.adjust = stack.rules.items[face.settings.measured.?].size_adjust;
        return;
    }
    const own = aspectOf(face, asked.metric);
    if (own > 0) face.adjust = asked.aspect() / own;
}

/// The share of its size that `metric` of `face` is, before any adjustment.
/// One that the font lacks is what css-values-4 §6.1.1 takes it to be.
fn aspectOf(face: *const Face, metric: text.SizeAdjust.Metric) f32 {
    const em = 2048 * 64;
    face.font.setSize(em);
    const units: i64 = switch (metric) {
        .none => unreachable,
        .ex_height => return xHeightShare(face) orelse 0.5,
        .cap_height => if (capHeightShare(face)) |share| return share else face.font.extents().ascender,
        .ch_width => face.font.advance(face.font.glyph('0') orelse return 0.5),
        .ic_width => face.font.advance(face.font.glyph(water) orelse return 1),
        .ic_height => height: {
            const glyph = face.font.glyph(water) orelse return 1;
            if (!sfnt.isVertical(face.blob.bytes(), faceIndex(face))) return 1;
            break :height face.font.verticalAdvance(glyph);
        },
    };
    return @as(f32, @floatFromInt(units)) / em;
}

/// "水", whose advance is `1ic` (css-values-4 §6.1.1).
const water = 0x6C34;

/// What the stack opens a face that serves `serves` with, for `font` and
/// `choice`: the setting of each of `axes` nearest the request within what
/// the face serves, and a bold or a slant where the face lacks what is asked
/// for and the request lets them be made up. An axis that a rule leaves to
/// the font by `auto` takes any value it has, and then nothing is made up.
fn settingsFor(font: text.Font, choice: Choice, serves: select.Face, axes: Axes) Settings {
    var settings: Settings = .{ .size_adjust = choice.size_adjust };
    var is_bold_served = serves.weight[1] >= text.Font.Weight.semibold.number();
    if (axes.weight) |axis| {
        const range = if (serves.auto.weight) [2]f32{ axis.min, axis.max } else within(axis, serves.weight);
        settings.weight = std.math.clamp(font.weight.number(), range[0], range[1]);
        is_bold_served = serves.auto.weight or range[1] >= text.Font.Weight.semibold.number();
    }
    if (axes.width) |axis| {
        const range = if (serves.auto.stretch) [2]f32{ axis.min, axis.max } else within(axis, serves.stretch);
        const width = std.math.clamp(choice.stretch.percent(), range[0], range[1]);
        if (choice.stretch != .normal or axis.default != width) settings.width = width;
    }
    const has_slant = axes.slant != null or axes.italic != null;
    if (has_slant) setSlant(&settings, font, choice, serves, axes);
    if (font.weight.isBold() and !choice.synthesis.no_weight and !is_bold_served) settings.made.bold = true;
    if (font.italic and !choice.synthesis.no_style and !refusesOblique(choice) and !serves.style.isSlanted() and !(serves.auto.style and has_slant)) settings.made.slant = made_slant;
    return settings;
}

/// Whether `choice` is of an italic that no oblique may stand for
/// (`font-synthesis-style: oblique-only`, css-fonts-4 §2.8.2).
fn refusesOblique(choice: Choice) bool {
    return choice.synthesis.oblique_only and choice.oblique == 0;
}

/// Sets the `slnt` and `ital` axes that `axes` has for the style that `font`
/// and `choice` ask for, within what the face serves. An italic is `ital` at
/// 1, or an oblique of `select.default_oblique` in a font with `slnt` alone.
fn setSlant(settings: *Settings, font: text.Font, choice: Choice, serves: select.Face, axes: Axes) void {
    const is_italic = if (serves.style == .italic) true else font.italic and choice.oblique == 0;
    if (axes.italic) |axis| settings.italic = std.math.clamp(@as(f32, if (is_italic) 1 else 0), axis.min, axis.max);
    const axis = axes.slant orelse return;
    var angle: f32 = 0;
    if (is_italic) {
        if (axes.italic == null and !refusesOblique(choice)) angle = select.default_oblique;
    } else if (font.italic) angle = @floatFromInt(choice.oblique);
    if (serves.style == .oblique and !serves.auto.style) angle = std.math.clamp(angle, serves.style.oblique[0], serves.style.oblique[1]);
    // CSS turns clockwise, and the axis counterclockwise.
    settings.slant = std.math.clamp(-angle, axis.min, axis.max);
}

/// The part of `axis` that `served` leaves, or the end of the axis nearest
/// to it where they do not meet.
fn within(axis: harfbuzz.Font.Axis, served: [2]f32) [2]f32 {
    const low = @max(axis.min, served[0]);
    return .{ low, @max(low, @min(axis.max, served[1])) };
}

/// Returns the face of one font of a preference, loading it on first use,
/// or null when the stack cannot read that font.
fn candidate(stack: *Text, preference: u32, index: usize) Allocator.Error!?FontId {
    const entry = stack.preferences.items[preference].?;
    const slot = &entry.slots[index];
    switch (slot.*) {
        .untried => {},
        .unusable => return null,
        .loaded => |id| return id,
    }
    const pattern = entry.sorted.set.pattern(index);
    const id = stack.load(pattern, preference, entry.font, entry.choice) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Unusable => {
            // The font may open once another face closed.
            if (!stack.isFull()) slot.* = .unusable;
            return null;
        },
    };
    stack.nameFace(id, pattern.family(0) orelse "");
    slot.* = .{ .loaded = id };
    return id;
}

/// Returns the face for a font that Fontconfig lists, for `font`. A
/// variable font is set on its axes to the weight and width asked for.
/// Loads the face unless one of the same file, index and settings is open.
fn load(stack: *Text, pattern: fontconfig.Pattern, preference: u32, font: text.Font, choice: Choice) (Allocator.Error || error{Unusable})!FontId {
    const path = pattern.file() orelse return error.Unusable;
    var index = pattern.index();
    // Fontconfig packs the face and a named instance into one number.
    // HarfBuzz takes them apart and counts instances from zero. A pattern
    // that stands for every weight of a variable font at once opens at
    // its default and is set on its axes.
    const instance = index >> 16;
    const serves = servesOfPattern(pattern);
    if (pattern.isVariable()) index &= 0xffff;
    var settings = settingsFor(font, choice, serves, .{});
    if (pattern.isVariable() or choice.variations != .none or choice.palette != .normal) {
        var blob = harfbuzz.Blob.openFile(path) catch return error.Unusable;
        defer blob.close();
        var probe = harfbuzz.Font.init(blob, index & 0xffff, null) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.UnsupportedFont => return error.Unusable,
        };
        defer probe.deinit();
        if (pattern.isVariable()) settings = settingsFor(font, choice, serves, .of(probe));
        settings.variations = stack.variationsIn(choice.variations, probe);
        settings.palette = try stack.paletteOf(probe, pattern.family(0) orelse "", choice.palette);
    }
    return stack.open(.{ .file = .{ .path = path, .index = index } }, &.{}, index, if (instance == 0) null else instance - 1, preference, settings);
}

/// What an installed font serves by Fontconfig's record of it: a pattern
/// that stands for every instance of a variable font serves every weight
/// and width, on which `load` sets it.
fn servesOfPattern(pattern: fontconfig.Pattern) select.Face {
    var serves: select.Face = .{ .style = switch (pattern.slant()) {
        .roman => .normal,
        .oblique => .{ .oblique = .{ select.default_oblique, select.default_oblique } },
        else => .italic,
    } };
    if (pattern.isVariable()) {
        serves.weight = .{ 1, 1000 };
        serves.stretch = .{ 50, 200 };
        serves.auto.style = serves.style == .oblique;
    } else {
        const weight = pattern.weight().css();
        serves.weight = .{ weight, weight };
        const width = pattern.width() orelse 100;
        serves.stretch = .{ width, width };
    }
    return serves;
}

/// What `select` matches a face against for `font` and `choice`.
fn requestOf(font: text.Font, choice: Choice) select.Request {
    return .{
        .weight = font.weight.number(),
        .style = if (!font.italic) .normal else if (choice.oblique != 0) .{ .oblique = @floatFromInt(choice.oblique) } else .italic,
        .stretch = choice.stretch.percent(),
        .oblique_only = choice.synthesis.oblique_only,
    };
}

/// What `select` matches a face of a family of no `@font-face` against.
fn mappedRequestOf(font: text.Font, choice: Choice) select.Request {
    var request = requestOf(font, choice);
    request.is_mapped = true;
    return request;
}

/// The face that a sheet's `@font-face` rules offer for `font` under the
/// family `name`, or null when none does or none of the chosen rule's
/// sources loads.
fn matchRule(stack: *Text, name: []const u8, font: text.Font, choice: Choice) MatchError!?FontId {
    stack.candidates.clearRetainingCapacity();
    stack.places.clearRetainingCapacity();
    for (stack.rules.items, 0..) |rule, index| {
        if (!rule.is_offered or !std.ascii.eqlIgnoreCase(rule.family, name)) continue;
        try stack.candidates.append(stack.gpa, rule.serves);
        try stack.places.append(stack.gpa, .{ @intCast(index), 0 });
    }
    const chosen = select.best(stack.candidates.items, requestOf(font, choice)) orelse return null;
    const place = stack.places.items[chosen][0];
    const rule = stack.rules.items[place];
    for (rule.sources) |source| {
        const opened = try stack.loadSource(source, font, choice, place) orelse continue;
        return try stack.servedFace(opened, rule);
    }
    log.debug("no source of a @font-face rule of {s} loads", .{name});
    return null;
}

/// The face that draws as `opened`, a source of `rule`, and shapes as the rule
/// says: `opened` itself when it has the rule's family and no features, else a
/// face that shares its handles with the rule's family and features.
fn servedFace(stack: *Text, opened: FontId, rule: Rule) Allocator.Error!FontId {
    if (rule.features == .none) {
        stack.nameFace(opened, rule.family);
        if (std.ascii.eqlIgnoreCase(stack.faces.items[@backingInt(opened)].family, rule.family)) return opened;
    }
    for (stack.faces.items, 0..) |face, id| {
        if (face.owner != opened or face.percent != 100 or face.ranged != null or face.han != null or face.fallbacks.len != 0) continue;
        if (face.features == rule.features and std.ascii.eqlIgnoreCase(face.family, rule.family)) return @fromBackingInt(@intCast(id));
    }
    const id = try stack.newId() orelse return opened;
    var face = stack.faces.items[@backingInt(opened)];
    face.owner = opened;
    face.family = rule.family;
    face.features = rule.features;
    stack.putFace(id, face);
    return id;
}

/// The face of `source`, one of those of the rule at `place` in `rules`, or
/// null when it does not load.
fn loadSource(stack: *Text, source: text.FaceRule.Source, font: text.Font, choice: Choice, place: u32) Allocator.Error!?FontId {
    const serves = stack.rules.items[place].serves;
    const family = stack.rules.items[place].family;
    switch (source) {
        .url => |url| {
            const name = url.name;
            if (std.mem.eql(u8, name, inter.upright_name) or std.mem.eql(u8, name, inter.italic_name)) {
                const italic = std.mem.eql(u8, name, inter.italic_name);
                const bytes = if (italic) inter.italic else inter.upright;
                if (!url.matches(bytes)) return null;
                const axis: harfbuzz.Font.Axis = .{ .min = inter.weights[0], .default = 400, .max = inter.weights[1] };
                var settings = settingsFor(font, choice, serves, .{ .weight = axis });
                settings.ruled = stack.rules.items[place].variations;
                settings.variations = choice.variations;
                settings.measured = stack.measuredBy(place);
                return stack.openFace(.{ .bundled = italic }, bytes, 0, settings);
            }
            for (stack.files.items, 0..) |file, index| {
                if (!std.mem.eql(u8, file.name, name)) continue;
                // A file whose digest is not the one `integrity()` names
                // fails as a network error does (Subresource Integrity
                // §3.7), and the next source serves.
                if (!url.matches(file.handed())) return null;
                const face_index = file.faces[0].index;
                return try stack.openFile(@intCast(index), face_index, family, font, choice, serves, place);
            }
            return null;
        },
        .local => |name| {
            const config = stack.config orelse return null;
            const set = stack.named.get(name) orelse listed: {
                try stack.named.ensureUnusedCapacity(stack.gpa, 1);
                const name_z = try stack.gpa.dupeSentinel(u8, name, 0);
                defer stack.gpa.free(name_z);
                const kept = try stack.gpa.dupe(u8, name);
                errdefer stack.gpa.free(kept);
                const set = try config.findNamed(name_z);
                stack.named.putAssumeCapacityNoClobber(kept, set);
                break :listed set;
            };
            if (set.len() == 0) return null;
            const pattern = set.pattern(0);
            const path = pattern.file() orelse return null;
            const index = pattern.index() & 0xffff;
            var blob = harfbuzz.Blob.openFile(path) catch return null;
            defer blob.close();
            var probe = harfbuzz.Font.init(blob, index, null) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.UnsupportedFont => return null,
            };
            defer probe.deinit();
            return stack.openFace(.{ .file = .{ .path = path, .index = index } }, &.{}, index, try stack.settingsOf(probe, family, font, choice, serves, place));
        },
    }
}

/// Opens a face as `open` does, with no preference, or null when the
/// stack cannot read it.
fn openFace(stack: *Text, source: Face.Source, bytes: []const u8, index: u32, settings: Settings) Allocator.Error!?FontId {
    return stack.open(source, bytes, index, null, null, settings) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.Unusable => null,
    };
}

/// The face of a file the app handed over for `font` under the family
/// `name`, or null when no file holds that family.
fn matchFile(stack: *Text, name: []const u8, font: text.Font, choice: Choice) MatchError!?FontId {
    stack.candidates.clearRetainingCapacity();
    stack.places.clearRetainingCapacity();
    for (stack.files.items, 0..) |file, file_index| {
        for (file.faces) |face| {
            if (!std.ascii.eqlIgnoreCase(face.family, name)) continue;
            try stack.candidates.append(stack.gpa, face.serves);
            try stack.places.append(stack.gpa, .{ @intCast(file_index), face.index });
        }
    }
    const chosen = select.best(stack.candidates.items, mappedRequestOf(font, choice)) orelse return null;
    const place = stack.places.items[chosen];
    const id = try stack.openFile(place[0], place[1], name, font, choice, stack.candidates.items[chosen], null) orelse return null;
    for (stack.files.items[place[0]].faces) |face| {
        if (face.index == place[1]) stack.nameFace(id, face.family);
    }
    return id;
}

/// Opens face `index` of the app's file `file` for `font` of `family`, as one
/// that serves `serves`, with what the descriptors of the rule at `place` set.
fn openFile(stack: *Text, file: u32, index: u32, family: []const u8, font: text.Font, choice: Choice, serves: select.Face, place: ?u32) Allocator.Error!?FontId {
    const bytes = stack.files.items[file].bytes;
    var blob: harfbuzz.Blob = try .fixed(bytes);
    defer blob.close();
    var probe = harfbuzz.Font.init(blob, index, null) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.UnsupportedFont => return null,
    };
    defer probe.deinit();
    return stack.openFace(.{ .app = .{ .file = file, .index = index } }, bytes, index, try stack.settingsOf(probe, family, font, choice, serves, place));
}

/// The face of a family list whose first family that is here has the
/// face `first` and whose later ones have the faces `later`: a face that
/// shares the handles of `first` and falls back on `later`, then on the
/// installed fonts in the order of `generic_face`, or of `first`. Two
/// lists of the same faces and the same order share it.
fn listFace(stack: *Text, first: FontId, later: []const FontId, generic_face: ?FontId) MatchError!FontId {
    const preference = stack.faces.items[@backingInt(generic_face orelse first)].preference;
    // `first` may be a face that a rule serves with another face's
    // handles, whose family and features the list's face takes.
    const owner = stack.ownerOf(first);
    const served = stack.faces.items[@backingInt(first)];
    for (stack.faces.items, 0..) |face, id| {
        if (face.owner != owner or face.percent != 100 or face.ranged != null or face.han != null or face.preference != preference or !std.mem.eql(FontId, face.fallbacks, later)) continue;
        if (face.features == served.features and std.ascii.eqlIgnoreCase(face.family, served.family)) return @fromBackingInt(@intCast(id));
    }
    const id = try stack.newId() orelse return first;
    var face = served;
    face.owner = owner;
    face.fallbacks = try stack.gpa.dupe(FontId, later);
    face.preference = preference;
    stack.putFace(id, face);
    return id;
}

/// The face that draws the glyphs of `font`: the face itself, or the
/// face whose handles a list's face shares.
fn ownerOf(stack: *const Text, font: FontId) FontId {
    return stack.faces.items[@backingInt(font)].owner orelse font;
}

/// Whether `drawn`, the face of a glyph of a run in `font`, is of the family
/// list of `font`, and no installed font that the run fell back on.
pub fn isListed(stack: *const Text, font: FontId, drawn: FontId) bool {
    if (stack.ownerOf(font) == drawn) return true;
    const face = stack.faces.items[@backingInt(font)];
    for (face.fallbacks) |id| if (stack.ownerOf(id) == drawn) return true;
    const list = face.ranged orelse return false;
    for (list.members) |member| switch (member.slot) {
        .untried, .unusable => {},
        .loaded => |id| if (stack.ownerOf(id) == drawn) return true,
    };
    return false;
}

/// How many runs `shape` drew in a face other than the one asked for, which
/// wraps around. A line shaped between two equal counts drew every glyph in
/// the face asked for, or in one scaled from it.
pub fn fallbacks(stack: *const Text) u32 {
    return stack.fallback_runs;
}

/// Returns the line metrics of `font` at `px` device pixels.
pub fn metrics(stack: *Text, font: FontId, px: f32) text.Metrics {
    const face = &stack.faces.items[@backingInt(font)];
    const size = face.drawnSize(text.GlyphKey.sizeFromPixels(px));
    face.font.setSize(size);
    const extents = face.font.extents();
    var result: text.Metrics = .{
        .ascent = @max(0, pixels(extents.ascender)),
        .descent = @max(0, pixels(-@as(i64, extents.descender))),
        .line_gap = @max(0, pixels(extents.line_gap)),
    };
    if (face.settings.measured) |rule| {
        @branchHint(.unlikely);
        const own = stack.rules.items[rule].overrides;
        if (own.ascent) |share| result.ascent = share * pixels(size);
        if (own.descent) |share| result.descent = share * pixels(size);
        if (own.line_gap) |share| result.line_gap = share * pixels(size);
    }
    return result;
}

/// The x-height of `font` at `px` device pixels: the `sxHeight` of the
/// face's OS/2 table, as WebKit and Skia read it, or half the size for a
/// face whose table has none, as css-values-4 takes `1ex` then.
pub fn xHeight(stack: *Text, font: FontId, px: f32) f32 {
    const face = &stack.faces.items[@backingInt(font)];
    return px * face.adjust * (xHeightShare(face) orelse 0.5);
}

/// The x-height of `face` as a share of its size, or null when its font
/// gives none.
fn xHeightShare(face: *const Face) ?f32 {
    const units = sfnt.xHeight(face.blob.bytes(), faceIndex(face)) orelse return null;
    return (units[0] + face.font.metricVariation("xhgt".*)) / units[1];
}

/// The advance of "0" in `font` at `px` device pixels, which css-values-4
/// takes as `1ch`, or null for a face that draws no "0": its font has none,
/// or its `unicode-range` leaves it to another face of the list.
pub fn zeroAdvance(stack: *Text, font: FontId, px: f32) ?f32 {
    const face = &stack.faces.items[@backingInt(font)];
    if (face.ranged) |list| if (!Range.holds(list.members[list.primary].ranges, '0')) return null;
    const zero = face.font.glyph('0') orelse return null;
    face.font.setSize(face.drawnSize(text.GlyphKey.sizeFromPixels(px)));
    return pixels(face.font.advance(zero));
}

/// The height of the capitals of `font` at `px` device pixels: the
/// `sCapHeight` of the face's OS/2 table, as Skia reads it for css-values-4's
/// `cap` unit, or null for a face whose table has none.
pub fn capHeight(stack: *Text, font: FontId, px: f32) ?f32 {
    const face = &stack.faces.items[@backingInt(font)];
    return px * face.adjust * (capHeightShare(face) orelse return null);
}

/// The cap height of `face` as a share of its size, or null when its font
/// gives none.
fn capHeightShare(face: *const Face) ?f32 {
    const units = sfnt.capHeight(face.blob.bytes(), faceIndex(face)) orelse return null;
    return (units[0] + face.font.metricVariation("cpht".*)) / units[1];
}

/// The baselines of `font` at `px` device pixels: those of its `BASE` table,
/// and for one that has none, the mathematical and the hanging baseline as
/// css-inline-3's appendix A.2 has them measured.
pub fn baselines(stack: *Text, font: FontId, px: f32) text.Baselines {
    const face = &stack.faces.items[@backingInt(font)];
    face.font.setSize(face.drawnSize(text.GlyphKey.sizeFromPixels(px)));
    return .{
        .alphabetic = pixels(face.font.baseline(.roman) orelse 0),
        .mathematical = pixels(face.font.workedBaseline(.math)),
        .hanging = pixels(face.font.workedBaseline(.hanging)),
        .ideographic = square: {
            const under = face.font.baseline(.ideographic_under);
            const over = face.font.baseline(.ideographic_over);
            if (under == null and over == null) break :square null;
            const em = px * face.adjust;
            break :square .{
                if (under) |height| pixels(height) else pixels(over.?) - em,
                if (over) |height| pixels(height) else pixels(under.?) + em,
            };
        },
    };
}

/// Where the underline and the strikeout of `font` go at `px` device
/// pixels, and how thick each is: the `post` table's underline and the OS/2
/// table's strikeout, each left at 0 where the face lacks its table, and
/// moved as the `MVAR` table of a variable font says.
pub fn decorationMetrics(stack: *Text, font: FontId, px: f32) text.DecorationMetrics {
    const face = &stack.faces.items[@backingInt(font)];
    var units = sfnt.decoration(face.blob.bytes(), faceIndex(face)) orelse return .{};
    units.underline_position += face.font.metricVariation("undo".*);
    units.underline_thickness += face.font.metricVariation("unds".*);
    units.strikeout_position += face.font.metricVariation("stro".*);
    units.strikeout_thickness += face.font.metricVariation("strs".*);
    const scale = px * face.adjust / units.per_em;
    var lines: text.DecorationMetrics = .{};
    if (units.underline_thickness > 0) {
        lines.underline_position = -units.underline_position * scale;
        lines.underline_thickness = units.underline_thickness * scale;
    }
    if (units.strikeout_thickness > 0) {
        lines.strikeout_position = units.strikeout_position * scale;
        lines.strikeout_thickness = units.strikeout_thickness * scale;
    }
    return lines;
}

fn faceIndex(face: *const Face) u32 {
    return switch (face.source) {
        .file => |file| file.index & 0xffff,
        .bundled => 0,
        .app => |app| app.index,
    };
}

/// What `xHeight` reads of an OpenType font: one face's table directory, its
/// `head` table and its OS/2 table, read with `std.mem.readInt` at the
/// specification's offsets.
const sfnt = struct {
    /// The x-height and the units per em of face `index` of `bytes`, or
    /// null when the font has no OS/2 table of version 2 or later.
    fn xHeight(bytes: []const u8, index: u32) ?[2]f32 {
        var directory: usize = 0;
        if (std.mem.eql(u8, slice(bytes, 0, 4) orelse return null, "ttcf")) {
            const count = read(u32, bytes, 8) orelse return null;
            if (index >= count) return null;
            directory = read(u32, bytes, 12 + 4 * @as(usize, index)) orelse return null;
        }
        const head = table(bytes, directory, "head") orelse return null;
        const os2 = table(bytes, directory, "OS/2") orelse return null;
        const per_em = read(u16, head, 18) orelse return null;
        const version = read(u16, os2, 0) orelse return null;
        if (version < 2 or per_em == 0) return null;
        const height = read(i16, os2, 86) orelse return null;
        if (height <= 0) return null;
        return .{ @floatFromInt(height), @floatFromInt(per_em) };
    }

    /// The cap height and the units per em of face `index` of `bytes`, or
    /// null when the font has no OS/2 table of version 2 or later.
    fn capHeight(bytes: []const u8, index: u32) ?[2]f32 {
        const directory = directoryOf(bytes, index) orelse return null;
        const head = table(bytes, directory, "head") orelse return null;
        const os2 = table(bytes, directory, "OS/2") orelse return null;
        const per_em = read(u16, head, 18) orelse return null;
        const version = read(u16, os2, 0) orelse return null;
        if (version < 2 or per_em == 0) return null;
        const height = read(i16, os2, 88) orelse return null;
        if (height <= 0) return null;
        return .{ @floatFromInt(height), @floatFromInt(per_em) };
    }

    /// The lines a face gives in its own units, up from the baseline.
    const Decoration = struct {
        per_em: f32,
        underline_position: f32 = 0,
        underline_thickness: f32 = 0,
        strikeout_position: f32 = 0,
        strikeout_thickness: f32 = 0,
    };

    /// Whether face `index` of `bytes` has metrics for vertical text.
    fn isVertical(bytes: []const u8, index: u32) bool {
        const directory = directoryOf(bytes, index) orelse return false;
        return table(bytes, directory, "vmtx") != null;
    }

    /// The underline of the `post` table and the strikeout of the OS/2
    /// table of face `index` of `bytes`, or null when it has neither.
    fn decoration(bytes: []const u8, index: u32) ?Decoration {
        const directory = directoryOf(bytes, index) orelse return null;
        const head = table(bytes, directory, "head") orelse return null;
        const per_em = read(u16, head, 18) orelse return null;
        if (per_em == 0) return null;
        var units: Decoration = .{ .per_em = @floatFromInt(per_em) };
        if (table(bytes, directory, "post")) |post| {
            units.underline_position = @floatFromInt(read(i16, post, 8) orelse 0);
            units.underline_thickness = @floatFromInt(read(i16, post, 10) orelse 0);
        }
        if (table(bytes, directory, "OS/2")) |os2| {
            units.strikeout_thickness = @floatFromInt(read(i16, os2, 26) orelse 0);
            units.strikeout_position = @floatFromInt(read(i16, os2, 28) orelse 0);
        }
        return units;
    }

    /// Whether the OS/2 table of face `index` of `bytes` says the face is
    /// oblique: bit 9 of `fsSelection`, which version 4 of the table
    /// added.
    fn isOblique(bytes: []const u8, index: u32) bool {
        const directory = directoryOf(bytes, index) orelse return false;
        const os2 = table(bytes, directory, "OS/2") orelse return false;
        const version = read(u16, os2, 0) orelse return false;
        const selection = read(u16, os2, 62) orelse return false;
        return version >= 4 and selection & (1 << 9) != 0;
    }

    /// Whether the `GSUB` table of face `index` of `bytes` lists the
    /// feature `tag` in its feature list, for any script.
    fn hasSubstitution(bytes: []const u8, index: u32, tag: *const [4]u8) bool {
        const directory = directoryOf(bytes, index) orelse return false;
        const gsub = table(bytes, directory, "GSUB") orelse return false;
        const list = read(u16, gsub, 6) orelse return false;
        const count = read(u16, gsub, list) orelse return false;
        for (0..count) |i| {
            const name = slice(gsub, list + 2 + 6 * i, 4) orelse return false;
            if (std.mem.eql(u8, name, tag)) return true;
        }
        return false;
    }

    /// The forms of Han that face `index` of `bytes` draws by default, by the
    /// Windows language ID of its family name in the `name` table, as each face of
    /// Noto Sans CJK names its region, or null for a face that names none.
    fn hanForms(bytes: []const u8, index: u32) ?text.Language.Han {
        const directory = directoryOf(bytes, index) orelse return null;
        const names = table(bytes, directory, "name") orelse return null;
        const count = read(u16, names, 2) orelse return null;
        for (0..count) |i| {
            const record = 6 + 12 * i;
            const platform = read(u16, names, record) orelse return null;
            const language = read(u16, names, record + 4) orelse return null;
            const name_id = read(u16, names, record + 6) orelse return null;
            // Windows, and the family or the typographic family.
            if (platform != 3 or (name_id != 1 and name_id != 16)) continue;
            switch (language) {
                0x0411 => return .japanese,
                0x0412, 0x0812 => return .korean,
                0x0804, 0x1004 => return .simplified_chinese,
                0x0404 => return .traditional_chinese,
                0x0C04, 0x1404 => return .hong_kong_chinese,
                else => {},
            }
        }
        return null;
    }

    /// Where the table directory of face `index` of `bytes` starts.
    fn directoryOf(bytes: []const u8, index: u32) ?usize {
        if (!std.mem.eql(u8, slice(bytes, 0, 4) orelse return null, "ttcf")) return 0;
        const count = read(u32, bytes, 8) orelse return null;
        if (index >= count) return null;
        return read(u32, bytes, 12 + 4 * @as(usize, index)) orelse null;
    }

    /// The bytes of the table `tag` of the face whose directory starts at
    /// `directory`.
    fn table(bytes: []const u8, directory: usize, tag: *const [4]u8) ?[]const u8 {
        const count = read(u16, bytes, directory + 4) orelse return null;
        for (0..count) |i| {
            const record = directory + 12 + 16 * i;
            const name = slice(bytes, record, 4) orelse return null;
            if (!std.mem.eql(u8, name, tag)) continue;
            const offset = read(u32, bytes, record + 8) orelse return null;
            const length = read(u32, bytes, record + 12) orelse return null;
            return slice(bytes, offset, length);
        }
        return null;
    }

    fn slice(bytes: []const u8, offset: usize, length: usize) ?[]const u8 {
        if (offset > bytes.len or length > bytes.len - offset) return null;
        return bytes[offset..][0..length];
    }

    fn read(comptime T: type, bytes: []const u8, offset: usize) ?T {
        const at = slice(bytes, offset, @sizeOf(T)) orelse return null;
        return std.mem.readInt(T, at[0..@sizeOf(T)], .big);
    }
};

test "the lines and the cap height of Inter are its post and OS/2 tables'" {
    // InterVariable.ttf puts its underline 348 units below the baseline,
    // 140 thick, and its strikeout 671 above, 140 thick, with capitals
    // 1490 high, of 2048 per em.
    const units = sfnt.decoration(inter.upright, 0).?;
    try std.testing.expectEqual(2048, units.per_em);
    try std.testing.expectEqual(-348, units.underline_position);
    try std.testing.expectEqual(140, units.underline_thickness);
    try std.testing.expectEqual(671, units.strikeout_position);
    try std.testing.expectEqual(140, units.strikeout_thickness);
    try std.testing.expectEqual([2]f32{ 1490, 2048 }, sfnt.capHeight(inter.upright, 0).?);
    try std.testing.expectEqual(null, sfnt.decoration("not a font", 0));
}

test "the advance of 0 is that of the face's glyph for it" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    // Roboto's "0" is 1151 units wide, of 2048 per em.
    const face = try stack.matchFont(.{ .family = .named("Roboto") });
    try testing.expectEqual(1151, stack.zeroAdvance(face, 2048).?);
    // At 16 pixels it comes in sixty-fourths of one.
    try testing.expectApproxEqAbs(1151.0 / 2048.0 * 16.0, stack.zeroAdvance(face, 16).?, 1.0 / 64.0);
}

test "the x-height of Inter is its OS/2 table's" {
    // InterVariable.ttf has 2048 units per em and an x-height of 1118.
    try std.testing.expectEqual([2]f32{ 1118, 2048 }, sfnt.xHeight(inter.upright, 0).?);
    try std.testing.expectEqual(null, sfnt.xHeight("not a font", 0));
}

pub const ShapeError = Allocator.Error;

/// Appends the glyphs of `line`, a run that reads in `direction`, to `out`,
/// in visual order, shaped with `font` at `px` device pixels, as
/// `shapeWith` shapes it with no variant.
pub fn shape(stack: *Text, gpa: Allocator, line: []const u8, font: FontId, px: f32, way: text.Direction, out: *std.ArrayList(text.ShapedGlyph)) ShapeError!void {
    return stack.shapeWith(gpa, line, font, px, way, .{}, out);
}

/// Appends the glyphs of `line`, a run that reads in `direction`, to `out` in
/// visual order, shaped with `font` at `px` device pixels and `options`. A
/// character `font` lacks takes the first face that has it, of the list's later
/// families and then Fontconfig's preference; one no face has keeps glyph 0.
/// Emoji presentation (css-fonts-4 §9.3) picks a color or plain face, and the
/// small capitals, superscripts and subscripts `font` lacks are made up.
pub fn shapeWith(stack: *Text, gpa: Allocator, line: []const u8, font: FontId, px: f32, way: text.Direction, options: text.ShapeOptions, out: *std.ArrayList(text.ShapedGlyph)) ShapeError!void {
    const primary = stack.faces.items[@backingInt(stack.ownerOf(font))];
    var run: Run = .{
        .font = font,
        .size = text.GlyphKey.sizeFromPixels(px),
        .direction = switch (way) {
            .left_to_right => if (options.is_upright) .top_to_bottom else .left_to_right,
            .right_to_left => if (options.is_upright) .bottom_to_top else .right_to_left,
        },
        .options = options,
        .plan = .of(&primary, options.variant),
        .language = languageOf(options.variant),
        .rare = .of(line),
    };
    stack.guess = null;
    // A run that says no forms of Han, in a face that has Han, draws the
    // Han, kana, Hangul and punctuation of CJK it holds in the forms the
    // stack guesses. A face without Han costs a run this one test.
    if (primary.has_han and !options.variant.overridesLanguage() and options.variant.language.han() == null and hasForms(line)) {
        run.language = stack.han_languages.get(stack.guessFor(line));
    }
    if (run.plan.position != null and !options.variant.synthesis.no_position and !try stack.hasPosition(line, primary, &run)) {
        run.plan.position = null;
        run.plan.shifted = options.variant.features.position;
    }
    const first_glyph = out.items.len;
    var pen: Pen = .{ .is_down = options.is_upright };
    if (run.plan.shifted != .normal) run.percent = percentOf(positionScale(px));
    if (run.plan.lower or run.plan.upper) {
        try stack.shapeCaps(gpa, &run, line, &pen, out);
    } else {
        try stack.shapeRange(gpa, &run, line, 0, line.len, run.percent, &pen, out);
    }
    const shift: f32 = switch (run.plan.shifted) {
        .normal => return,
        .super => -superscript_rise * px,
        .sub => subscript_drop * px,
    };
    for (out.items[first_glyph..]) |*glyph| glyph.y += shift;
}

/// What one call of `shapeWith` shapes with.
const Run = struct {
    font: FontId,
    /// The size asked for, in sixty-fourths of a pixel.
    size: u32,
    direction: harfbuzz.Direction,
    options: text.ShapeOptions,
    plan: Plan,
    /// The share of `size` the run draws at, in percent, which is under
    /// 100 for a superscript or a subscript the stack makes up.
    percent: u8 = 100,
    /// The language the run is shaped in, as `languageOf` finds it.
    language: harfbuzz.Language,
    rare: Rare,
};

/// The characters a run may hold that few runs do, found in one pass, since
/// every run is looked through for them. A run of ASCII holds none.
const Rare = struct {
    /// Whether it holds a variation selector of U+FE00 to U+FE0F.
    has_selector: bool = false,
    /// Whether it holds U+00A0 or another character with the same first byte.
    has_no_break_space: bool = false,
    /// Whether it may hold a letter of a script other than Latin.
    has_scripts: bool = false,

    fn of(line: []const u8) Rare {
        var all: u8 = 0;
        for (line) |b| all |= b;
        return if (std.ascii.isAscii(all)) .{} else .ofUnicode(line);
    }

    noinline fn ofUnicode(line: []const u8) Rare {
        var starts_selector: u8 = 0;
        var starts_space: u8 = 0;
        var starts_script: u8 = 0;
        for (line) |b| {
            starts_selector |= @intFromBool(b == 0xef);
            starts_space |= @intFromBool(b == 0xc2);
            // Greek is the first script after Latin and its marks. The byte
            // 0xe2 starts the quotes, dashes and signs that Latin text holds.
            starts_script |= @intFromBool(b >= 0xcd) & @intFromBool(b != 0xe2);
        }
        return .{
            // UTF-8 starts every selector with these two bytes.
            .has_selector = starts_selector != 0 and std.mem.find(u8, line, "\xEF\xB8") != null,
            .has_no_break_space = starts_space != 0,
            .has_scripts = starts_script != 0,
        };
    }
};

/// The language HarfBuzz shapes a run of `variant` in: the OpenType system
/// `font-language-override` names, as Firefox and Chromium give it, else the
/// run's language, or none. Allocates only for a tag HarfBuzz never met.
fn languageOf(variant: *const text.Variant) harfbuzz.Language {
    if (variant.overridesLanguage()) return .ofSystem(variant.language_override.tag);
    if (variant.language.isNone()) return .none;
    var buffer: [16]u8 = undefined;
    const tag = std.mem.print(&buffer, "{f}", .{variant.language}) catch unreachable;
    return .of(tag);
}

/// How a run shows the capitals and the position its variant asks for in
/// the face of its font: by the features the face has, or by glyphs the
/// stack makes up where the face lacks them and `font-synthesis` lets it,
/// as css-fonts-4 §6.6 and §6.5 make them up.
const Plan = struct {
    /// The features of `font-variant-caps` that the face has.
    caps: [2]?*const [4]u8 = .{ null, null },
    /// Whether lowercase letters show as uppercase ones at
    /// `small_caps_percent` of the size, and whether uppercase ones do.
    lower: bool = false,
    upper: bool = false,
    /// The feature of `font-variant-position` the run is shaped with.
    position: ?*const [4]u8 = null,
    /// The position the stack makes up, by shrinking every glyph of the
    /// run and moving it off the baseline.
    shifted: text.Features.Position = .normal,

    /// The plan for a run of `variant` in `face`. Petite capitals the face lacks
    /// fall back on its small capitals (§6.6), and unicase makes up only uppercase.
    /// `shapeWith` finds whether the face has a run's position glyphs.
    fn of(face: *const Face, variant: *const text.Variant) Plan {
        var plan: Plan = .{};
        const font: Sfnt = .{ .bytes = face.blob.bytes(), .index = faceIndex(face) };
        const may_make = !variant.synthesis.no_small_caps;
        switch (variant.features.caps) {
            .normal => {},
            .small_caps => plan.addSmallCaps(font, false, may_make),
            .all_small_caps => plan.addSmallCaps(font, true, may_make),
            .petite_caps => if (font.hasSubstitution("pcap")) {
                plan.caps[0] = "pcap";
            } else plan.addSmallCaps(font, false, may_make),
            .all_petite_caps => if (font.hasSubstitution("pcap") and font.hasSubstitution("c2pc")) {
                plan.caps = .{ "pcap", "c2pc" };
            } else plan.addSmallCaps(font, true, may_make),
            .unicase => if (font.hasSubstitution("unic")) {
                plan.caps[0] = "unic";
            } else {
                plan.upper = may_make;
            },
            .titling_caps => plan.caps[0] = "titl",
        }
        plan.position = switch (variant.features.position) {
            .normal => null,
            .sub => "subs",
            .super => "sups",
        };
        if (plan.position) |tag| {
            if (!font.hasSubstitution(tag) and !variant.synthesis.no_position) {
                plan.position = null;
                plan.shifted = variant.features.position;
            }
        }
        return plan;
    }

    fn addSmallCaps(plan: *Plan, font: Sfnt, is_all: bool, may_make: bool) void {
        if (font.hasSubstitution("smcp")) plan.caps[0] = "smcp" else plan.lower = may_make;
        if (!is_all) return;
        if (font.hasSubstitution("c2sc")) plan.caps[1] = "c2sc" else plan.upper = may_make;
    }
};

/// One face of a font file, whose tables `sfnt` reads.
const Sfnt = struct {
    bytes: []const u8,
    index: u32,

    fn hasSubstitution(font: Sfnt, tag: *const [4]u8) bool {
        return sfnt.hasSubstitution(font.bytes, font.index, tag);
    }
};

/// The share of the size a small capital that the stack makes up is drawn
/// at, in percent, as WebKit's `smallCapsFontSizeMultiplier` draws it.
const small_caps_percent = 70;

/// How far a superscript that the stack makes up rises and a subscript
/// drops, in ems of the size asked for, as Firefox's gfxFont.h places
/// them.
const superscript_rise = 0.34;
const subscript_drop = 0.20;

/// The share of the size a superscript or a subscript that the stack makes
/// up is drawn at for a font of `px` pixels, as Firefox's gfxFont.h sizes
/// them: 0.82 at 20 pixels and under, 0.667 at 45 and over, and between
/// them on the line from one to the other.
fn positionScale(px: f32) f32 {
    const at = std.math.clamp((px - 20) / (45 - 20), 0, 1);
    return std.math.lerp(@as(f32, 0.82), 0.667, at);
}

fn percentOf(scale: f32) u8 {
    return @intFromFloat(@round(std.math.clamp(scale, 0, 1) * 100));
}

/// `size` at `percent` of itself, rounded to the nearest unit.
fn scaledSize(size: u32, percent: u8) u32 {
    return @intCast((@as(u64, size) * percent + 50) / 100);
}

/// Whether `face` has a glyph of `run`'s position for every character of
/// `line`, by shaping with and without the feature. Spaces and missing
/// characters prove nothing. If not, §6.5 makes up the whole run's position.
fn hasPosition(stack: *Text, line: []const u8, face: Face, run: *const Run) Allocator.Error!bool {
    face.font.setSize(face.drawnSize(run.size) * shape_units);
    const served: Served = .of(stack.faces.items[@backingInt(run.font)]);
    try stack.collectFeatures(run.options, served, run.plan);
    try stack.buffer.shapeWith(face.font, line, 0, line.len, run.direction, run.language, stack.features.items, run.rare.has_no_break_space);
    var plain = run.plan;
    plain.position = null;
    try stack.collectFeatures(run.options, served, plain);
    try stack.fallback_buffer.shapeWith(face.font, line, 0, line.len, run.direction, run.language, stack.features.items, run.rare.has_no_break_space);
    const shifted = stack.buffer.glyphs();
    const unshifted = stack.fallback_buffer.glyphs();
    if (shifted.len != unshifted.len) return true;
    for (shifted, unshifted) |a, b| {
        if (a.codepoint != b.codepoint or a.codepoint == 0) continue;
        if (line[a.cluster] == ' ' or line[a.cluster] == '\t') continue;
        return false;
    }
    return true;
}

/// A stretch of a line whose letters the stack makes up as small capitals,
/// or leaves as they are, as `shapeCaps` finds them.
const Segment = struct {
    start: u32,
    end: u32,
    /// Its bytes in the uppercase copy of the line.
    cased_start: u32,
    cased_end: u32,
    is_made: bool,
};

/// Shapes `line` with the small capitals `run`'s plan makes up: each such
/// letter uppercase by `text-transform`'s mappings at `small_caps_percent` of
/// the size, from an uppercase copy of the line, whose clusters then take the
/// bytes of `line` they stand for. Caseless characters are never made up
/// (§6.6), and a combining mark joins its letter.
fn shapeCaps(stack: *Text, gpa: Allocator, run: *const Run, line: []const u8, pen: *Pen, out: *std.ArrayList(text.ShapedGlyph)) ShapeError!void {
    stack.cased.clearRetainingCapacity();
    stack.cased_from.clearRetainingCapacity();
    stack.segments.clearRetainingCapacity();
    var upper: text.transform.Iterator = .init(line, .{ .case = .uppercase });
    var lower: text.transform.Iterator = .init(line, .{ .case = .lowercase });
    while (upper.next()) |up| {
        const down = lower.next().?;
        const is_lower = !isUnchanged(&up, line);
        const is_upper = !is_lower and !isUnchanged(&down, line);
        var is_made = (run.plan.lower and is_lower) or (run.plan.upper and is_upper);
        if (!is_lower and !is_upper and isCombining(up.code_points[0]) and stack.segments.items.len != 0) {
            is_made = stack.segments.items[stack.segments.items.len - 1].is_made;
        }
        const start: u32 = @intCast(up.start);
        const end: u32 = @intCast(up.start + up.len);
        const cased_start: u32 = @intCast(stack.cased.items.len);
        if (is_made and is_lower) {
            const cased = try stack.cased.addManyAsSlice(stack.gpa, up.encodedLen());
            var at: usize = 0;
            for (up.slice()) |shown| at += std.unicode.utf8Encode(shown, cased[at..]) catch unreachable;
            try stack.cased_from.appendNTimes(stack.gpa, start, cased.len);
        } else {
            try stack.cased.appendSlice(stack.gpa, line[start..end]);
            for (try stack.cased_from.addManyAsSlice(stack.gpa, up.len), start..) |*from, at| from.* = @intCast(at);
        }
        const cased_end: u32 = @intCast(stack.cased.items.len);
        if (stack.segments.items.len != 0 and stack.segments.items[stack.segments.items.len - 1].is_made == is_made) {
            const last = &stack.segments.items[stack.segments.items.len - 1];
            last.end = end;
            last.cased_end = cased_end;
        } else {
            try stack.segments.append(stack.gpa, .{ .start = start, .end = end, .cased_start = cased_start, .cased_end = cased_end, .is_made = is_made });
        }
    }
    const segments = stack.segments.items;
    for (0..segments.len) |position| {
        // Glyphs go out in visual order.
        const segment = segments[if (run.direction.isBackward()) segments.len - 1 - position else position];
        if (!segment.is_made) {
            try stack.shapeRange(gpa, run, line, segment.start, segment.end, run.percent, pen, out);
            continue;
        }
        const percent: u8 = @intCast(@as(u32, run.percent) * small_caps_percent / 100);
        const first = out.items.len;
        try stack.shapeRange(gpa, run, stack.cased.items, segment.cased_start, segment.cased_end, percent, pen, out);
        for (out.items[first..]) |*glyph| glyph.cluster = stack.cased_from.items[glyph.cluster];
    }
}

/// Whether a code point of `line` maps to itself and nothing else.
fn isUnchanged(mapped: *const text.transform.Mapped, line: []const u8) bool {
    if (mapped.count != 1) return false;
    var encoded: [4]u8 = undefined;
    const len = std.unicode.utf8Encode(mapped.code_points[0], &encoded) catch return false;
    return std.mem.eql(u8, encoded[0..len], line[mapped.start..][0..mapped.len]);
}

/// Whether `code_point` is in one of the blocks of combining diacritical
/// marks, which attach to the character before.
fn isCombining(code_point: u21) bool {
    return switch (code_point) {
        0x0300...0x036F, 0x1AB0...0x1AFF, 0x1DC0...0x1DFF, 0x20D0...0x20FF, 0xFE20...0xFE2F => true,
        else => false,
    };
}

/// Appends the glyphs of bytes `start` to `end` of `line`, shaped for
/// `run` with the rest of the line as their context, at `percent` of the
/// run's size, as `shapeWith` describes. Each glyph names the face that
/// draws it, or one that draws its glyphs at `percent` of the size.
fn shapeRange(stack: *Text, gpa: Allocator, run: *const Run, line: []const u8, start: usize, end: usize, percent: u8, pen: *Pen, out: *std.ArrayList(text.ShapedGlyph)) ShapeError!void {
    if (run.rare.has_scripts) return stack.shapeScripts(gpa, run, line, start, end, percent, pen, out);
    return stack.shapeStretch(gpa, run, line, start, end, percent, pen, out);
}

/// A stretch of a line whose letters are of one script, in bytes.
const Stretch = struct { start: u32, end: u32 };

/// Shapes a range as `shapeRange` does, each stretch of one script by itself,
/// since a font keeps its features by script and HarfBuzz picks a shaper by it.
noinline fn shapeScripts(stack: *Text, gpa: Allocator, run: *const Run, line: []const u8, start: usize, end: usize, percent: u8, pen: *Pen, out: *std.ArrayList(text.ShapedGlyph)) ShapeError!void {
    stack.stretches.clearRetainingCapacity();
    try appendStretches(stack.gpa, line, start, end, &stack.stretches);
    const stretches = stack.stretches.items;
    for (0..stretches.len) |position| {
        // Glyphs go out in visual order.
        const stretch = stretches[if (run.direction.isBackward()) stretches.len - 1 - position else position];
        try stack.shapeStretch(gpa, run, line, stretch.start, stretch.end, percent, pen, out);
    }
}

/// Appends the stretches of one script in `line[start..end]`, which together
/// cover it. A space, a digit or a mark goes with the letters before it, or
/// with the first ones after it at the start (UAX #24 §5.2).
fn appendStretches(gpa: Allocator, line: []const u8, start: usize, end: usize, out: *std.ArrayList(Stretch)) Allocator.Error!void {
    var first = start;
    if (std.unicode.Utf8View.init(line[start..end])) |view| {
        var characters = view.iterator();
        var current: ?harfbuzz.Script = null;
        var at = start;
        while (characters.nextCodepoint()) |code_point| : (at = start + characters.i) {
            const script = harfbuzz.Script.of(code_point) orelse continue;
            if (current != null and current != script) {
                try out.append(gpa, .{ .start = @intCast(first), .end = @intCast(at) });
                first = at;
            }
            current = script;
        }
    } else |_| {}
    try out.append(gpa, .{ .start = @intCast(first), .end = @intCast(end) });
}

/// Shapes a range as `shapeRange` does, all of it in the script that HarfBuzz
/// finds in its first letter.
fn shapeStretch(stack: *Text, gpa: Allocator, run: *const Run, line: []const u8, start: usize, end: usize, percent: u8, pen: *Pen, out: *std.ArrayList(text.ShapedGlyph)) ShapeError!void {
    const size = scaledSize(run.size, percent);
    const owner = stack.ownerOf(run.font);
    const primary = stack.faces.items[@backingInt(owner)];
    // The face asked for says the family and the features, which a face
    // that a rule serves has of its own.
    var served: Served = .of(stack.faces.items[@backingInt(run.font)]);
    try stack.collectFeatures(run.options, served, run.plan);
    primary.font.setSize(primary.drawnSize(size) * shape_units);
    try stack.buffer.shapeWith(primary.font, line, start, end, run.direction, run.language, stack.features.items, run.rare.has_no_break_space);
    const glyphs = stack.buffer.glyphs();
    const positions = stack.buffer.positions();
    const drawn = try stack.scaledFace(owner, percent);
    // A run with no variation selector and no `font-variant-emoji` looks at
    // no cluster's presentation.
    const emoji = run.options.variant.features.emoji;
    const presentations: ?text.Features.Emoji = if (emoji != .normal or run.rare.has_selector) emoji else null;
    const is_color = primary.raster.hasColor();
    if (stack.faces.items[@backingInt(run.font)].ranged) |list| {
        @branchHint(.unlikely);
        return stack.placeMembers(gpa, run, list, line, end, percent, presentations, pen, out);
    }
    // A run whose language asks for forms of Han draws its CJK in the faces found
    // for those forms, and every other cluster as a text with no language does.
    // Where those faces start with the run's own, a cluster it draws stays.
    const han = stack.faces.items[@backingInt(run.font)].han;
    const is_han_apart = if (han) |id| stack.ownerOf(id) != owner else false;

    var first: usize = 0;
    while (first < glyphs.len) {
        const cluster: Cluster = .at(glyphs, first, end, run.direction);
        const bytes = line[cluster.start..cluster.end];
        const need: Need = .of(glyphs[first..cluster.glyph_end], bytes, presentations);
        const takes_han = han != null and (is_han_apart or need.callsForOther(is_color)) and writingIn(bytes) != .other;
        const calls_for_other = takes_han or need.callsForOther(is_color);
        const language: FallbackLanguage = if (calls_for_other) stack.fallbackLanguage(run, line, bytes) else undefined;
        const from_han: ?FontId = if (takes_han) try stack.hanFor(han.?, bytes, need.presentation, language.request) else null;
        const fallback = if (!calls_for_other)
            null
        else if (from_han) |id|
            id
        else if (!need.callsForOther(is_color))
            // No face found for the forms draws it, and the run's own does.
            null
        else if (try stack.fallbackFor(run.font, bytes, need.presentation, language.request)) |id|
            id
        else if (need.is_missing and need.presentation != null)
            // No face shows it as asked, and one that shows it at all
            // beats glyph 0.
            try stack.fallbackFor(run.font, bytes, null, language.request)
        else
            null;
        const id = fallback orelse {
            try pen.append(gpa, out, drawn, glyphs[first..cluster.glyph_end], positions[first..cluster.glyph_end]);
            first = cluster.glyph_end;
            continue;
        };

        // The run takes in each following cluster that calls for another
        // face as this one does and that the other face has, so that the
        // face shapes them together: one that the faces for the forms of
        // Han draw after one they drew, and else one the run's face lacks.
        const face = stack.faces.items[@backingInt(id)];
        var from = cluster.start;
        var to = cluster.end;
        var glyph_end = cluster.glyph_end;
        while (glyph_end < glyphs.len) {
            const next: Cluster = .at(glyphs, glyph_end, end, run.direction);
            const next_bytes = line[next.start..next.end];
            const next_need: Need = .of(glyphs[glyph_end..next.glyph_end], next_bytes, presentations);
            const next_takes_han = han != null and (is_han_apart or next_need.callsForOther(is_color)) and writingIn(next_bytes) != .other;
            if (next_takes_han != (from_han != null)) break;
            if (!next_takes_han and !next_need.callsForOther(is_color)) break;
            if (next_need.presentation != need.presentation) break;
            if (!hasEvery(face.font, next_bytes)) break;
            from = @min(from, next.start);
            to = @max(to, next.end);
            glyph_end = next.glyph_end;
        }

        // The names of `font-variant-alternates` take the values of the
        // face's own family, and its rule's descriptor gives its features.
        if (served.differs(.of(face), run.options)) {
            served = .of(face);
            try stack.collectFeatures(run.options, served, run.plan);
        }
        face.font.setSize(face.drawnSize(size) * shape_units);
        try stack.fallback_buffer.shapeWith(face.font, line, from, to, run.direction, language.shaping, stack.features.items, run.rare.has_no_break_space);
        try pen.append(gpa, out, try stack.scaledFace(id, percent), stack.fallback_buffer.glyphs(), stack.fallback_buffer.positions());
        stack.fallback_runs +%= 1;
        first = glyph_end;
    }
}

/// The language a cluster that a run's face does not draw falls back in,
/// which picks the installed fonts it comes from, and is shaped in.
const FallbackLanguage = struct {
    request: text.Language,
    shaping: harfbuzz.Language,
};

/// The language `cluster` of the run `line` falls back in: none when the
/// cluster holds no CJK, so a language picks only CJK faces; the run's own when
/// it gives forms of Han; else the reader's forms, else Japanese for kana,
/// Korean for Hangul and the guessed forms for Han and punctuation, so that a
/// text's Han, kana and marks share a face, as in Firefox. A run whose
/// `font-language-override` names a system is shaped in that system.
fn fallbackLanguage(stack: *Text, run: *const Run, line: []const u8, cluster: []const u8) FallbackLanguage {
    const writing = writingIn(cluster);
    if (writing == .other) return .{ .request = .none, .shaping = run.language };
    const own: FallbackLanguage = .{ .request = run.options.variant.language, .shaping = run.language };
    if (own.request.han() != null) return own;
    const forms: text.Language.Han = stack.reader_forms orelse switch (writing) {
        .other => unreachable,
        .kana => .japanese,
        .hangul => .korean,
        .han, .punctuation => stack.guessFor(line),
    };
    return .{
        .request = forms.language(),
        .shaping = if (run.options.variant.overridesLanguage()) run.language else stack.han_languages.get(forms),
    };
}

/// The forms of Han that the run `line`, which says none, draws its Han in,
/// found once a run: the reader's, from the window's languages or else the
/// locale; then kana around the Han says Japanese and Hangul says Korean; else
/// Japanese, so that Han a span cuts from a Japanese sentence matches it.
/// Chinese has no script of its own to tell it.
fn guessFor(stack: *Text, line: []const u8) text.Language.Han {
    if (stack.reader_forms) |forms| return forms;
    if (stack.guess) |forms| return forms;
    const forms: text.Language.Han = around: {
        var characters: Characters = .init(line);
        while (characters.next()) |code_point| switch (writingOf(code_point)) {
            .kana => break :around .japanese,
            .hangul => break :around .korean,
            .han, .punctuation, .other => {},
        };
        break :around .japanese;
    };
    stack.guess = forms;
    return forms;
}

/// The scripts whose characters say or take the forms of Han: Han, kana,
/// Hangul, and CJK punctuation, whose forms differ by region too.
const Writing = enum { han, kana, hangul, punctuation, other };

/// Which script that tells the forms of Han `code_point` is in, by Unicode
/// block: CJK ideographs, radicals and ideographic marks for Han, Hiragana and
/// Katakana for kana, Hangul Jamo and syllables, and the CJK punctuation forms.
fn writingOf(code_point: u21) Writing {
    return switch (code_point) {
        0x2E80...0x2FDF, 0x3005...0x3007, 0x3021...0x3029, 0x3038...0x303B, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF => .han,
        0x3041...0x30FF, 0x31F0...0x31FF, 0xFF66...0xFF9F, 0x1AFF0...0x1B16F => .kana,
        0x1100...0x11FF, 0x3131...0x318E, 0xA960...0xA97F, 0xAC00...0xD7FF, 0xFFA1...0xFFDC => .hangul,
        0x3000...0x3004, 0x3008...0x3020, 0x302A...0x3037, 0x303C...0x303F, 0xFE10...0xFE1F, 0xFE30...0xFE4F, 0xFF01...0xFF65, 0xFFE0...0xFFEE => .punctuation,
        else => .other,
    };
}

/// The first script of `bytes` that tells forms of Han, or `.other`.
fn writingIn(bytes: []const u8) Writing {
    var characters: Characters = .init(bytes);
    while (characters.next()) |code_point| {
        const writing = writingOf(code_point);
        if (writing != .other) return writing;
    }
    return .other;
}

/// Whether `bytes` hold a character whose forms differ by region: Han,
/// kana, Hangul or the punctuation of CJK.
fn hasForms(bytes: []const u8) bool {
    var characters: Characters = .init(bytes);
    while (characters.next()) |code_point| {
        if (writingOf(code_point) != .other) return true;
    }
    return false;
}

/// Appends the glyphs of a range of `line` up to `end` that `shapeRange`
/// shaped in `list`'s first available font, in `stack.buffer`: each cluster as
/// shaped when that font serves it first, else shaped again in the member or
/// installed font that does. Out of line, since few fonts have a ranged face.
noinline fn placeMembers(
    stack: *Text,
    gpa: Allocator,
    run: *const Run,
    list: *Ranged,
    line: []const u8,
    end: usize,
    percent: u8,
    presentations: ?text.Features.Emoji,
    pen: *Pen,
    out: *std.ArrayList(text.ShapedGlyph),
) ShapeError!void {
    const size = scaledSize(run.size, percent);
    const owner = stack.ownerOf(run.font);
    const primary = stack.faces.items[@backingInt(owner)];
    var served: Served = .of(stack.faces.items[@backingInt(run.font)]);
    const glyphs = stack.buffer.glyphs();
    const positions = stack.buffer.positions();
    const drawn = try stack.scaledFace(owner, percent);
    const is_color = primary.raster.hasColor();

    var first: usize = 0;
    // What the cluster at `first` takes, when the cluster before asked.
    var known: ?Pick = null;
    while (first < glyphs.len) {
        const cluster: Cluster = .at(glyphs, first, end, run.direction);
        const bytes = line[cluster.start..cluster.end];
        const need: Need = .of(glyphs[first..cluster.glyph_end], bytes, presentations);
        const taken = known orelse try stack.pick(list, run, line, bytes, need, is_color, null);
        known = null;
        const id = switch (taken) {
            .primary => {
                try pen.append(gpa, out, drawn, glyphs[first..cluster.glyph_end], positions[first..cluster.glyph_end]);
                first = cluster.glyph_end;
                continue;
            },
            .missing => {
                try pen.appendMissing(gpa, out, drawn, glyphs[first].cluster, if (pen.is_down) primary.font.verticalAdvance(0) else primary.font.advance(0));
                first = cluster.glyph_end;
                continue;
            },
            .member, .installed => |id| id,
        };

        // The run takes in each following cluster that takes the same
        // face, so that the face shapes them together.
        var from = cluster.start;
        var to = cluster.end;
        var glyph_end = cluster.glyph_end;
        while (glyph_end < glyphs.len) {
            const next: Cluster = .at(glyphs, glyph_end, end, run.direction);
            const next_bytes = line[next.start..next.end];
            const next_need: Need = .of(glyphs[glyph_end..next.glyph_end], next_bytes, presentations);
            // An installed font that serves the next cluster too keeps it,
            // as it does for a list with no range.
            const next_taken = try stack.pick(list, run, line, next_bytes, next_need, is_color, if (taken == .installed) id else null);
            if (!std.meta.eql(next_taken, taken) or next_need.presentation != need.presentation) {
                known = next_taken;
                break;
            }
            from = @min(from, next.start);
            to = @max(to, next.end);
            glyph_end = next.glyph_end;
        }

        const face = stack.faces.items[@backingInt(id)];
        if (served.differs(.of(face), run.options)) {
            served = .of(face);
            try stack.collectFeatures(run.options, served, run.plan);
        }
        face.font.setSize(face.drawnSize(size) * shape_units);
        try stack.fallback_buffer.shapeWith(face.font, line, from, to, run.direction, stack.fallbackLanguage(run, line, bytes).shaping, stack.features.items, run.rare.has_no_break_space);
        try pen.append(gpa, out, try stack.scaledFace(id, percent), stack.fallback_buffer.glyphs(), stack.fallback_buffer.positions());
        stack.fallback_runs +%= 1;
        first = glyph_end;
    }
}

/// The face that draws one cluster of a run in a list with a range.
const Pick = union(enum) {
    /// The first available font, in the glyphs the run was shaped to.
    primary,
    /// Another member of the list.
    member: FontId,
    /// An installed font, after every member.
    installed: FontId,
    /// No face: no other has it, and the range of the first available font
    /// leaves it out, so that font may not draw the glyph it has for it
    /// (css-fonts-4 §4.5).
    missing,
};

/// What draws `cluster` of the run `line` in the ranged `list`: the first
/// member whose ranges and font hold all of it and show it as
/// `need.presentation` asks, opened now if needed, then the installed fonts for
/// its fallback language, `last` first. Else the first face that shows it.
fn pick(stack: *Text, list: *Ranged, run: *const Run, line: []const u8, cluster: []const u8, need: Need, is_color: bool, last: ?FontId) Allocator.Error!Pick {
    const font = run.font;
    var characters: Characters = .init(cluster);
    if (characters.next() == null) return .primary;
    const owner = stack.ownerOf(font);
    var presentation = need.presentation;
    while (true) {
        for (list.members, 0..) |*member, index| {
            if (!holdsEvery(member.ranges, cluster)) continue;
            const id = try stack.memberFace(member, list.font, list.choice) orelse continue;
            if (index == list.primary or id == owner) {
                // The glyphs it shaped say what it has.
                if (need.is_missing) continue;
                if (presentation) |wanted| if (is_color != (wanted == .emoji)) continue;
                return .primary;
            }
            if (stack.servesCluster(id, cluster, presentation)) return .{ .member = id };
        }
        if (last) |id| if (stack.servesCluster(id, cluster, presentation)) return .{ .installed = id };
        if (try stack.installedFor(font, cluster, presentation, stack.fallbackLanguage(run, line, cluster).request)) |id| return .{ .installed = id };
        if (presentation == null) break;
        presentation = null;
    }
    const is_held = holdsEvery(list.members[list.primary].ranges, cluster);
    return if (need.is_missing or is_held) .primary else .missing;
}

/// Whether `ranges` hold every character of `cluster` that a face needs a
/// glyph for.
fn holdsEvery(ranges: []const Range, cluster: []const u8) bool {
    if (ranges.len == 0) return true;
    var characters: Characters = .init(cluster);
    while (characters.next()) |code_point| {
        if (!Range.holds(ranges, code_point)) return false;
    }
    return true;
}

/// The face that draws the glyphs of `font` at `percent` of the size asked
/// for: `font` itself at 100, and else a face that shares its handles,
/// made on first use, as a small capital or a superscript that the stack
/// makes up asks for.
fn scaledFace(stack: *Text, font: FontId, percent: u8) Allocator.Error!FontId {
    const owner = stack.ownerOf(font);
    if (percent == 100) return owner;
    for (stack.faces.items, 0..) |face, id| {
        if (face.owner == owner and face.percent == percent) return @fromBackingInt(@intCast(id));
    }
    const id = try stack.newId() orelse return owner;
    var face = stack.faces.items[@backingInt(owner)];
    face.owner = owner;
    face.fallbacks = &.{};
    face.percent = percent;
    stack.putFace(id, face);
    return id;
}

/// What one cluster of a shaped line calls for of the face that draws it.
const Need = struct {
    /// Whether the line's face had no glyph for a character of it.
    is_missing: bool,
    /// How it must show, where its variation selector or
    /// `font-variant-emoji` says, as `presentationOf` finds it.
    presentation: ?text.Presentation,

    /// What the cluster of `glyphs`, shaped from `bytes`, calls for under the
    /// line's `emoji`, or null when no cluster can call for a presentation. A
    /// missing cluster with no stated presentation takes Unicode's default, so an
    /// emoji prefers a face in color.
    fn of(glyphs: []const harfbuzz.Glyph, bytes: []const u8, emoji: ?text.Features.Emoji) Need {
        var need: Need = .{
            .is_missing = isMissing(glyphs),
            .presentation = if (emoji) |keyword| presentationOf(bytes, keyword) else null,
        };
        if (need.is_missing and need.presentation == null) need.presentation = defaultPresentation(bytes);
        return need;
    }

    /// Whether the cluster needs a face other than the line's, whose
    /// glyphs are in color when `is_color`.
    fn callsForOther(need: Need, is_color: bool) bool {
        const presentation = need.presentation orelse return need.is_missing;
        return need.is_missing or is_color != (presentation == .emoji);
    }
};

/// How a cluster must show, as css-fonts-4 §9.3 has it: as its variation
/// selector says, U+FE0F emoji and U+FE0E text, whatever `emoji` says;
/// else, under `text`, `emoji` and `unicode`, as that says of a character
/// that has an emoji variation sequence. Null where nothing says, and the
/// face shows it as it draws it.
fn presentationOf(cluster: []const u8, emoji: text.Features.Emoji) ?text.Presentation {
    if (std.mem.find(u8, cluster, "\u{FE0F}") != null) return .emoji;
    if (std.mem.find(u8, cluster, "\u{FE0E}") != null) return .text;
    if (emoji == .normal) return null;
    const view = std.unicode.Utf8View.init(cluster) catch return null;
    var code_points = view.iterator();
    const code_point = code_points.nextCodepoint() orelse return null;
    const default = text.emojiDefault(code_point) orelse return null;
    return switch (emoji) {
        .normal => null,
        .text => .text,
        .emoji => .emoji,
        .unicode => default,
    };
}

/// How a cluster with no stated presentation shows when its face must be
/// found: as emoji when its first character has Emoji_Presentation or it is a
/// keycap sequence, as WebKit's `characterSequenceIsEmoji` takes them, else null.
fn defaultPresentation(cluster: []const u8) ?text.Presentation {
    if (cluster.len < 3) return null;
    if (std.mem.endsWith(u8, cluster, "\u{20E3}")) return .emoji;
    const view = std.unicode.Utf8View.init(cluster) catch return null;
    var code_points = view.iterator();
    const code_point = code_points.nextCodepoint() orelse return null;
    return if (text.isEmojiByDefault(code_point)) .emoji else null;
}

/// Lists in `stack.features` the OpenType features of a run in a face of
/// `family`, in css-fonts-4 §7.2's order, where a later tag wins: kerning, the
/// ligatures letter spacing turns off, `font-variant-*`, the family's
/// alternates, and `font-feature-settings`. Allocates nothing once warm.
fn collectFeatures(stack: *Text, options: text.ShapeOptions, face: Served, plan: Plan) Allocator.Error!void {
    const family = face.family;
    const features: Features = .{ .list = &stack.features, .gpa = stack.gpa };
    features.list.clearRetainingCapacity();
    // The descriptor of the face's rule comes first, so that each property
    // goes over it, as §7.2 ranks the descriptor under `font-variant`,
    // the ligatures of letter spacing and `font-feature-settings`.
    if (face.features != .none) {
        for (stack.feature_lists.get(face.features) orelse &.{}) |entry| switch (entry) {
            .setting => |setting| try features.add(&setting.tag, setting.value),
            .alternate, .variation => {},
        };
    }
    const variant = options.variant;
    const keywords = variant.features;
    // HarfBuzz kerns a horizontal run by itself and a vertical one when asked.
    const kerning = if (options.is_upright) "vkrn" else "kern";
    switch (keywords.kerning) {
        .auto => if (options.is_upright) try features.add(kerning, 1),
        .normal => try features.add(kerning, 1),
        .none => try features.add(kerning, 0),
    }
    switch (options.width) {
        .proportional => {},
        .half => try features.add("hwid", 1),
        .third => try features.add("twid", 1),
        .quarter => try features.add("qwid", 1),
    }
    try features.toggle(keywords.common_ligatures, &.{ "liga", "clig" });
    try features.toggle(keywords.discretionary_ligatures, &.{"dlig"});
    try features.toggle(keywords.historical_ligatures, &.{"hlig"});
    try features.toggle(keywords.contextual, &.{"calt"});
    // css-text-3 §8.2 asks that spaced letters take no optional ligature, and
    // WebKit turns off these five. Before the settings, which an author writes
    // to have a feature whatever else holds.
    if (options.is_letter_spaced) {
        for ([_]*const [4]u8{ "liga", "clig", "dlig", "hlig", "calt" }) |tag| try features.add(tag, 0);
    }
    for (plan.caps) |tag| try features.add(tag orelse continue, 1);
    switch (keywords.figures) {
        .normal => {},
        .lining => try features.add("lnum", 1),
        .oldstyle => try features.add("onum", 1),
    }
    switch (keywords.figure_spacing) {
        .normal => {},
        .proportional => try features.add("pnum", 1),
        .tabular => try features.add("tnum", 1),
    }
    switch (keywords.fractions) {
        .normal => {},
        .diagonal => try features.add("frac", 1),
        .stacked => try features.add("afrc", 1),
    }
    if (keywords.ordinal) try features.add("ordn", 1);
    if (keywords.slashed_zero) try features.add("zero", 1);
    switch (keywords.east_asian) {
        .normal => {},
        .jis78 => try features.add("jp78", 1),
        .jis83 => try features.add("jp83", 1),
        .jis90 => try features.add("jp90", 1),
        .jis04 => try features.add("jp04", 1),
        .simplified => try features.add("smpl", 1),
        .traditional => try features.add("trad", 1),
    }
    switch (keywords.east_asian_width) {
        .normal => {},
        .full_width => try features.add("fwid", 1),
        .proportional_width => try features.add("pwid", 1),
    }
    if (keywords.ruby) try features.add("ruby", 1);
    if (plan.position) |tag| try features.add(tag, 1);
    if (keywords.historical_forms) try features.add("hist", 1);
    if (variant.alternates != .none) {
        for (stack.feature_lists.get(variant.alternates) orelse &.{}) |entry| switch (entry) {
            .setting, .variation => {},
            .alternate => |alternate| try features.addAlternate(alternate, stack.valuesOf(family, alternate) orelse continue),
        };
    }
    if (variant.settings != .none) {
        for (stack.feature_lists.get(variant.settings) orelse &.{}) |entry| switch (entry) {
            .setting => |setting| try features.add(&setting.tag, setting.value),
            .alternate, .variation => {},
        };
    }
}

/// What a face gives `collectFeatures`: the family whose
/// `@font-feature-values` name its alternates, and the features of its
/// rule's descriptor.
const Served = struct {
    family: []const u8,
    features: text.FeatureList,

    fn of(face: Face) Served {
        return .{ .family = face.family, .features = face.features };
    }

    /// Whether a run of `options` is shaped with other features in
    /// `other` than in `served`.
    fn differs(served: Served, other: Served, options: text.ShapeOptions) bool {
        if (served.features != other.features) return true;
        return options.variant.alternates != .none and !std.ascii.eqlIgnoreCase(served.family, other.family);
    }
};

/// The list `collectFeatures` fills, and the allocator it grows with.
const Features = struct {
    list: *std.ArrayList(harfbuzz.Feature),
    gpa: Allocator,

    fn add(features: Features, tag: *const [4]u8, value: u32) Allocator.Error!void {
        try features.list.append(features.gpa, .of(tag.*, value));
    }

    fn toggle(features: Features, toggled: text.Features.Toggle, tags: []const *const [4]u8) Allocator.Error!void {
        if (toggled == .normal) return;
        for (tags) |tag| try features.add(tag, @intFromBool(toggled == .on));
    }

    /// Adds the features of one name of `font-variant-alternates`, to which
    /// `@font-feature-values` gives `values`, as css-fonts-4 §6.8 maps each
    /// function to features.
    fn addAlternate(features: Features, alternate: text.Alternate, values: []const u32) Allocator.Error!void {
        if (values.len == 0) return;
        switch (alternate.kind) {
            .stylistic => try features.add("salt", values[0]),
            .styleset => for (values) |value| {
                if (numbered("ss", value)) |tag| try features.add(&tag, 1);
            },
            .character_variant => if (numbered("cv", values[0])) |tag| {
                try features.add(&tag, if (values.len > 1) values[1] else 1);
            },
            .swash => {
                try features.add("swsh", values[0]);
                try features.add("cswh", values[0]);
            },
            .ornaments => try features.add("ornm", values[0]),
            .annotation => try features.add("nalt", values[0]),
        }
    }
};

/// The tag of `prefix` and `number` in two digits, as `ss07` or `cv12`, or
/// null for a number that two digits cannot hold or that is 0.
fn numbered(prefix: *const [2]u8, number: u32) ?[4]u8 {
    if (number < 1 or number > 99) return null;
    const digits: u8 = @intCast(number);
    return .{ prefix[0], prefix[1], '0' + digits / 10, '0' + digits % 10 };
}

/// The face of the list `han`, found for its language's forms of Han, that
/// draws `cluster` as `presentation` asks: the list's own face, a later
/// family's, then an installed font, as `fallbackFor` finds them, or null.
fn hanFor(stack: *Text, han: FontId, cluster: []const u8, presentation: ?text.Presentation, language: text.Language) Allocator.Error!?FontId {
    if (stack.servesCluster(han, cluster, presentation)) return han;
    return stack.fallbackFor(han, cluster, presentation, language);
}

/// Finds a face for a cluster that `font` cannot draw, or not as
/// `presentation` asks: the first later family of its list that has every
/// character of `cluster`, or else the first Fontconfig prefers for
/// `language`. Only a color face serves `emoji`, and only a plain one `text`.
/// Each font gives a private character a meaning of its own, so one that no
/// family of the list has takes no installed font (css-fonts-4 §5.3).
fn fallbackFor(stack: *Text, font: FontId, cluster: []const u8, presentation: ?text.Presentation, language: text.Language) Allocator.Error!?FontId {
    var characters: Characters = .init(cluster);
    const first = characters.next() orelse return null;

    const requested = stack.faces.items[@backingInt(font)];
    for (requested.fallbacks) |id| {
        if (stack.servesCluster(id, cluster, presentation)) return id;
    }
    if (isPrivate(first)) return null;
    return stack.installedFor(font, cluster, presentation, language);
}

/// Whether Unicode leaves `code_point` to private use (General_Category Co).
fn isPrivate(code_point: u21) bool {
    return switch (code_point) {
        0xE000...0xF8FF, 0xF0000...0xFFFFD, 0x100000...0x10FFFD => true,
        else => false,
    };
}

/// The first installed font that Fontconfig prefers for `font` and
/// `language`, after the face of `font` itself, that has every character
/// of `cluster` and shows it as `presentation` asks, or null when none does
/// or the installed fonts are off. A language of none takes the order the
/// face was found in.
fn installedFor(stack: *Text, font: FontId, cluster: []const u8, presentation: ?text.Presentation, language: text.Language) Allocator.Error!?FontId {
    const owner = stack.ownerOf(font);
    const found = stack.faces.items[@backingInt(font)].preference orelse return null;
    const preference = if (language.isNone()) found else try stack.preferenceFor(found, language);
    const set = stack.preferences.items[preference].?.sorted.set;
    for (0..set.len()) |index| {
        // Fontconfig's record of the file answers first, so that a font
        // loads only when it is likely to serve.
        if (!recordHasEvery(set.pattern(index), cluster)) continue;
        const id = try stack.candidate(preference, index) orelse continue;
        if (id == owner) continue;
        if (stack.servesCluster(id, cluster, presentation)) return id;
    }
    return null;
}

/// Whether the face `id` has every character of `cluster`, and shows it as
/// `presentation` asks.
fn servesCluster(stack: *const Text, id: FontId, cluster: []const u8, presentation: ?text.Presentation) bool {
    const face = stack.faces.items[@backingInt(id)];
    if (presentation) |wanted| {
        if (face.raster.hasColor() != (wanted == .emoji)) return false;
    }
    return hasEvery(face.font, cluster);
}

fn hasEvery(font: harfbuzz.Font, bytes: []const u8) bool {
    var characters: Characters = .init(bytes);
    while (characters.next()) |code_point| {
        if (font.glyph(code_point) == null) return false;
    }
    return true;
}

fn recordHasEvery(pattern: fontconfig.Pattern, bytes: []const u8) bool {
    var characters: Characters = .init(bytes);
    while (characters.next()) |code_point| {
        if (!pattern.hasChar(code_point)) return false;
    }
    return true;
}

/// Whether a font had no glyph for some character of a cluster.
fn isMissing(glyphs: []const harfbuzz.Glyph) bool {
    for (glyphs) |glyph| {
        if (glyph.codepoint == 0) return true;
    }
    return false;
}

/// The glyphs of one cluster of a shaped line, and the bytes they came
/// from.
const Cluster = struct {
    /// One past the cluster's last glyph.
    glyph_end: usize,
    start: usize,
    end: usize,

    /// The cluster whose first glyph is `glyphs[first]`.
    fn at(glyphs: []const harfbuzz.Glyph, first: usize, line_len: usize, direction: harfbuzz.Direction) Cluster {
        const start = glyphs[first].cluster;
        var glyph_end = first + 1;
        while (glyph_end < glyphs.len and glyphs[glyph_end].cluster == start) glyph_end += 1;
        // The cluster's text ends where the text of the next one starts.
        // Glyphs are in visual order, so in a line that runs right to left
        // the next cluster of the text is the one drawn before.
        const end = if (direction.isBackward())
            (if (first > 0) glyphs[first - 1].cluster else line_len)
        else
            (if (glyph_end < glyphs.len) glyphs[glyph_end].cluster else line_len);
        return .{ .glyph_end = glyph_end, .start = start, .end = end };
    }
};

/// The characters of some text that a face must have a glyph for.
const Characters = struct {
    code_points: std.unicode.Utf8Iterator,
    /// HarfBuzz shapes bytes that are not UTF-8 as the replacement
    /// character, so that is the one a face needs for them.
    replaced: bool,

    fn init(bytes: []const u8) Characters {
        const view = std.unicode.Utf8View.init(bytes) catch return .{
            .code_points = std.unicode.Utf8View.initUnchecked("").iterator(),
            .replaced = true,
        };
        return .{ .code_points = view.iterator(), .replaced = false };
    }

    fn next(characters: *Characters) ?u21 {
        if (characters.replaced) {
            characters.replaced = false;
            return std.unicode.replacement_character;
        }
        while (characters.code_points.nextCodepoint()) |code_point| {
            if (!isDefaultIgnorable(code_point)) return code_point;
        }
        return null;
    }

    /// Whether Unicode gives the character the Default_Ignorable_Code_Point
    /// property: joiners, variation selectors and the like. A font that has
    /// no glyph for one draws nothing for it, so it never calls for
    /// another face.
    fn isDefaultIgnorable(code_point: u21) bool {
        return switch (code_point) {
            0x00AD,
            0x034F,
            0x061C,
            0x115F...0x1160,
            0x17B4...0x17B5,
            0x180B...0x180F,
            0x200B...0x200F,
            0x202A...0x202E,
            0x2060...0x206F,
            0x3164,
            0xFE00...0xFE0F,
            0xFEFF,
            0xFFA0,
            0xFFF0...0xFFF8,
            0x1BCA0...0x1BCA3,
            0x1D173...0x1D17A,
            0xE0000...0xE0FFF,
            => true,
            else => false,
        };
    }
};

/// Where the next glyph goes, in sixty-fourths of a pixel with y growing
/// upward, as HarfBuzz reports advances.
const Pen = struct {
    x: i64 = 0,
    y: i64 = 0,
    /// Whether the glyphs stand below each other, so that `x` runs down.
    is_down: bool = false,

    fn append(
        pen: *Pen,
        gpa: Allocator,
        out: *std.ArrayList(text.ShapedGlyph),
        font: FontId,
        glyphs: []const harfbuzz.Glyph,
        positions: []const harfbuzz.Position,
    ) Allocator.Error!void {
        try out.ensureUnusedCapacity(gpa, glyphs.len);
        if (pen.is_down) return pen.appendDown(out, font, glyphs, positions);
        for (glyphs, positions) |glyph, position| {
            out.appendAssumeCapacity(.{
                .glyph = glyph.codepoint,
                .font = font,
                .x = shapedPixels(pen.x + position.x_offset),
                .y = -shapedPixels(pen.y + position.y_offset),
                .advance = shapedPixels(position.x_advance),
                .cluster = glyph.cluster,
                .drop = undefined,
            });
            pen.x += position.x_advance;
            pen.y += position.y_advance;
        }
    }

    /// `append` for glyphs that stand upright below each other, as
    /// `text.ShapeOptions.is_upright` says. Out of line, as few runs do.
    noinline fn appendDown(pen: *Pen, out: *std.ArrayList(text.ShapedGlyph), font: FontId, glyphs: []const harfbuzz.Glyph, positions: []const harfbuzz.Position) void {
        for (glyphs, positions) |glyph, position| {
            out.appendAssumeCapacity(.{
                .glyph = glyph.codepoint,
                .font = font,
                .x = shapedPixels(pen.x),
                .drop = @floatCast(shapedPixels(-@as(i64, position.y_offset))),
                .y = -shapedPixels(pen.y + position.x_offset),
                .advance = shapedPixels(-@as(i64, position.y_advance)),
                .cluster = glyph.cluster,
            });
            pen.x -= position.y_advance;
            pen.y += position.x_advance;
        }
    }

    /// Appends glyph 0 of `font`, the one a font draws for a character it
    /// lacks, `advance` units wide, for the cluster at byte `cluster`.
    fn appendMissing(pen: *Pen, gpa: Allocator, out: *std.ArrayList(text.ShapedGlyph), font: FontId, cluster: u32, advance: i64) Allocator.Error!void {
        try out.append(gpa, .{
            .glyph = 0,
            .font = font,
            .x = shapedPixels(pen.x),
            .y = -shapedPixels(pen.y),
            .advance = shapedPixels(advance),
            .cluster = cluster,
        });
        pen.x += advance;
    }
};

/// Device pixels from sixty-fourths of one.
fn pixels(units: i64) f32 {
    return @as(f32, @floatFromInt(units)) / 64;
}

/// How many parts of a sixty-fourth of a pixel HarfBuzz positions glyphs in.
/// At sixty-fourths alone each advance rounds, and the error passes half a
/// pixel across a line: "Some text before " in Inter at 14 pixels sums to
/// 117.484 where WebKit's advances make 117.503.
const shape_units = 64;

/// Device pixels from the units shaping positions glyphs in.
fn shapedPixels(units: i64) f32 {
    return @as(f32, @floatFromInt(units)) / (64 * shape_units);
}

/// Appends the bitmap of one glyph to `out`, row by row, and returns its
/// size and where it sits. An outline renders to coverage, as `a8`. A color
/// bitmap comes out as `rgba8` with its alpha multiplied in, resized to the key's
/// size when the face carries it at another, and one of layers that all draw
/// in the color of the text as the coverage they make. A glyph with no ink has an
/// empty image, and so has any glyph at size zero, one that FreeType does not
/// render at the size and one larger than a page of the atlas.
pub fn rasterize(stack: *Text, gpa: Allocator, key: text.GlyphKey, out: *std.ArrayList(u8)) Allocator.Error!text.GlyphImage {
    return stack.render(gpa, key, out) catch |err| switch (err) {
        error.OutOfMemory => |e| e,
        error.GlyphNotRendered, error.GlyphTooLarge => .{ .width = 0, .height = 0, .bearing_x = 0, .bearing_y = 0, .format = .a8 },
    };
}

/// `rasterize`, which appends nothing where it fails. A glyph is too large
/// where its size or its bearing does not fit a `GlyphImage` either.
fn render(stack: *Text, gpa: Allocator, key: text.GlyphKey, out: *std.ArrayList(u8)) freetype.Face.RenderError!text.GlyphImage {
    // A face that `scaledFace` made draws at its share of the key's size.
    const font = key.font.face();
    const turn: freetype.Face.Turn = switch (key.font.turn()) {
        .none, .upright => .none,
        .clockwise => .clockwise,
        .counterclockwise => .counterclockwise,
    };
    const narrow: ?text.NarrowGlyph = if (key.font.turn() == .upright) @bitCast(key.glyph) else null;
    const glyph: u32 = if (narrow) |held| held.glyph else key.glyph;
    const width: f32 = if (narrow) |held| held.width() else 1;
    const face = &stack.faces.items[@backingInt(stack.ownerOf(font))];
    const size = face.drawnSize(scaledSize(key.size, stack.faces.items[@backingInt(font)].percent));
    // FreeType renders nothing smaller than one pixel and would draw this
    // at that size.
    if (size == 0) return .{ .width = 0, .height = 0, .bearing_x = 0, .bearing_y = 0, .format = .a8 };
    // The raster keeps the size it was last set for beside the handles.
    const lender = if (face.lender) |id| &stack.faces.items[@backingInt(id)] else face;
    const rendered_size = try lender.setRasterSize(size, stack.is_darkened);
    const bitmap = try face.raster.render(glyph, .{
        // The start of a glyph turned counterclockwise is its lowest point,
        // so a quarter further down is one back along its line.
        .offset_x = @as(i8, key.subpixel_x) * @as(i8, if (turn == .counterclockwise) -64 / 4 else 64 / 4),
        .turn = turn,
        // A face with outlines and no color draws from its outlines alone,
        // so that every size of it looks alike.
        .embedded_bitmaps = face.raster.hasColor() or !face.raster.isScalable(),
        .embolden = if (face.settings.made.bold) madeBoldStrength(size) else 0,
        .slant = face.settings.made.slant,
        .width = width,
        .max_side = zui.scene.atlas_page_size,
    });
    const is_colored = bitmap.format == .bgra and !face.font.isInTextColor(glyph);
    const format: zui.scene.AtlasFormat = if (is_colored) .rgba8 else .a8;
    if (bitmap.width == 0 or bitmap.height == 0) {
        return .{ .width = 0, .height = 0, .bearing_x = 0, .bearing_y = 0, .format = format };
    }

    const scale = @as(f32, @floatFromInt(size)) / @as(f32, @floatFromInt(rendered_size));
    // A bitmap the face carries is narrowed as it is resized.
    const scale_x = if (bitmap.is_outline) scale else scale * width;
    const longest: f32 = @floatFromInt(@max(bitmap.width, bitmap.height));
    if (longest * scale > zui.scene.atlas_page_size) return error.GlyphTooLarge;
    const image: text.GlyphImage = .{
        .width = try pixelCount(u16, @max(1, @as(f32, @floatFromInt(bitmap.width)) * scale_x)),
        .height = try pixelCount(u16, @max(1, @as(f32, @floatFromInt(bitmap.height)) * scale)),
        .bearing_x = try pixelCount(i16, @as(f32, @floatFromInt(bitmap.left)) * scale_x),
        .bearing_y = try pixelCount(i16, -@as(f32, @floatFromInt(bitmap.top)) * scale),
        .format = format,
    };

    const channels: usize = if (format == .rgba8) 4 else 1;
    try out.ensureUnusedCapacity(gpa, @as(usize, image.width) * image.height * channels);
    if (bitmap.format == .gray and scale_x == 1) {
        for (0..bitmap.height) |y| out.appendSliceAssumeCapacity(bitmap.row(y)[0..bitmap.width]);
    } else {
        appendResized(out, bitmap, format, image.width, image.height);
    }
    if (turn != .none and !bitmap.is_outline) return turnImage(gpa, out, image, turn);
    return image;
}

/// Turns the texels of `image`, which end `out`, a quarter about the glyph's
/// origin, and returns the image they then make. Out of line, as few glyphs
/// come as a bitmap and fewer turn.
noinline fn turnImage(gpa: Allocator, out: *std.ArrayList(u8), image: text.GlyphImage, turn: freetype.Face.Turn) Allocator.Error!text.GlyphImage {
    const channels: usize = if (image.format == .rgba8) 4 else 1;
    const width: usize = image.width;
    const height: usize = image.height;
    const len = width * height * channels;
    try out.ensureUnusedCapacity(gpa, len);
    const from = out.items[out.items.len - len ..];
    const to = out.addManyAsSliceAssumeCapacity(len);
    for (0..height) |y| for (0..width) |x| {
        const column = if (turn == .clockwise) height - 1 - y else y;
        const row = if (turn == .clockwise) x else width - 1 - x;
        @memcpy(to[(row * height + column) * channels ..][0..channels], from[(y * width + x) * channels ..][0..channels]);
    };
    @memcpy(from, to);
    out.shrinkRetainingCapacity(out.items.len - len);
    const bearing_x = if (turn == .clockwise) -(@as(i32, image.bearing_y) + image.height) else image.bearing_y;
    const bearing_y = if (turn == .clockwise) image.bearing_x else -(@as(i32, image.bearing_x) + image.width);
    return .{
        .width = image.height,
        .height = image.width,
        .bearing_x = std.math.lossyCast(i16, bearing_x),
        .bearing_y = std.math.lossyCast(i16, bearing_y),
        .format = image.format,
    };
}

pub const RasterizeIconError = Icons.Error;

/// Appends the coverage of `icon` drawn `width` by `height` pixels to
/// `out`, row by row from the top, as `zui.icon.record` asks of a backend.
pub fn rasterizeIcon(stack: *Text, gpa: Allocator, icon: zui.icon.Icon, width: u16, height: u16, out: *std.ArrayList(u8)) RasterizeIconError!void {
    return stack.icons.rasterize(stack.library, stack.gpa, gpa, icon, width, height, out);
}

pub const RasterizePathError = Paths.Error;

/// Appends the coverage of `drawn`, filled or stroked as `paint` says, in a
/// raster `width` by `height` pixels, to `out`, row by row from the top, as
/// `zui.path.element` asks of a stack.
pub fn rasterizePath(stack: *Text, gpa: Allocator, drawn: zui.path.Path, paint: zui.path.Paint, width: u16, height: u16, out: *std.ArrayList(u8)) RasterizePathError!void {
    return stack.paths.rasterize(stack.library, stack.gpa, gpa, drawn, paint, width, height, out);
}

/// Rounds a length in pixels to a field of a `GlyphImage`.
fn pixelCount(comptime T: type, length: f32) error{GlyphTooLarge}!T {
    const rounded = @round(length);
    if (rounded >= std.math.minInt(T) and rounded <= std.math.maxInt(T)) return @trunc(rounded);
    return error.GlyphTooLarge;
}

/// Appends `bitmap` at `width` by `height` texels, in the atlas's format.
/// Each texel averages the part of the bitmap it covers. The caller has
/// made room.
fn appendResized(out: *std.ArrayList(u8), bitmap: freetype.Bitmap, format: zui.scene.AtlasFormat, width: u16, height: u16) void {
    const Sum = @Vector(4, f32);
    const step_x = @as(f32, @floatFromInt(bitmap.width)) / @as(f32, width);
    const step_y = @as(f32, @floatFromInt(bitmap.height)) / @as(f32, height);
    for (0..height) |y| {
        const top = @as(f32, @floatFromInt(y)) * step_y;
        const bottom = top + step_y;
        for (0..width) |x| {
            const left = @as(f32, @floatFromInt(x)) * step_x;
            const right = left + step_x;

            var sum: Sum = @splat(0);
            var row: u32 = @floor(top);
            while (row < bitmap.height and @as(f32, @floatFromInt(row)) < bottom) : (row += 1) {
                const row_top: f32 = @floatFromInt(row);
                const covered_y = @min(bottom, row_top + 1) - @max(top, row_top);
                var column: u32 = @floor(left);
                while (column < bitmap.width and @as(f32, @floatFromInt(column)) < right) : (column += 1) {
                    const column_left: f32 = @floatFromInt(column);
                    const covered = covered_y * (@min(right, column_left + 1) - @max(left, column_left));
                    sum += texel(bitmap, column, row) * @as(Sum, @splat(covered));
                }
            }
            appendTexel(out, format, sum / @as(Sum, @splat(step_x * step_y)));
        }
    }
}

/// One texel of a bitmap as red, green, blue and alpha from 0 to 255, with
/// the colors multiplied by alpha. Coverage fills all four.
fn texel(bitmap: freetype.Bitmap, x: u32, y: u32) @Vector(4, f32) {
    const row = bitmap.row(y);
    switch (bitmap.format) {
        .mono => {
            const is_set = (row[x / 8] & (@as(u8, 0x80) >> @intCast(x % 8))) != 0;
            return @splat(if (is_set) 255 else 0);
        },
        .gray => return @splat(@as(f32, row[x])),
        .bgra => {
            const bgra = row[x * 4 ..][0..4];
            return .{ bgra[2], bgra[1], bgra[0], bgra[3] };
        },
    }
}

fn appendTexel(out: *std.ArrayList(u8), format: zui.scene.AtlasFormat, premultiplied: @Vector(4, f32)) void {
    switch (format) {
        .a8 => out.appendAssumeCapacity(byte(premultiplied[3])),
        .rgba8 => out.appendSliceAssumeCapacity(&.{
            byte(premultiplied[0]),
            byte(premultiplied[1]),
            byte(premultiplied[2]),
            byte(premultiplied[3]),
        }),
    }
}

fn byte(value: f32) u8 {
    return @round(std.math.clamp(value, 0, 255));
}

const testing = std.testing;

const hello = "Hello";

test {
    _ = Icons;
    _ = Paths;
    _ = fontconfig;
    _ = @import("faces_test.zig");
}

test "sans, serif and mono each match a face" {
    var stack: Text = try .init(testing.allocator, testing.io, .{});
    defer stack.deinit();

    for ([_]text.Family{ .sans, .serif, .mono }) |family| {
        _ = try stack.matchFont(.{ .family = family });
    }
}

test "a second matchFont for the same font returns the same id" {
    var stack: Text = try .init(testing.allocator, testing.io, .{});
    defer stack.deinit();

    const font: text.Font = .{ .family = .sans, .weight = .bold, .italic = true };
    const first = try stack.matchFont(font);
    try testing.expectEqual(first, try stack.matchFont(font));
    try testing.expectEqual(try stack.matchFont(.{}), try stack.matchFont(.{}));
}

test "a quoted generic name finds the face of its generic family, and an untold name the list's generic" {
    var stack: Text = try .init(testing.allocator, testing.io, .{ .families = &.{"monospace"} });
    defer stack.deinit();

    // Fontconfig knows `monospace` on every machine, so the name must find
    // the face that the generic family finds.
    try testing.expectEqual(try stack.matchFont(.{ .family = .mono }), try stack.matchFont(.{ .family = .named("monospace") }));
    // The stack was never told this name, so the family is the generic
    // that `text.Family.named` gives it.
    try testing.expectEqual(try stack.matchFont(.{ .family = text.Family.named("serif").generic() }), try stack.matchFont(.{ .family = .named("serif") }));
}

test "a family that is not installed gets a substitute" {
    var stack: Text = try .init(testing.allocator, testing.io, .{ .families = &.{"No Such Family 7f3a"} });
    defer stack.deinit();

    _ = try stack.matchFont(.{ .family = .named("No Such Family 7f3a") });
}

test "metrics at 16 pixels are positive and plausible" {
    var stack: Text = try .init(testing.allocator, testing.io, .{});
    defer stack.deinit();
    const font = try stack.matchFont(.{});

    const at_16 = stack.metrics(font, 16);
    try testing.expect(at_16.ascent > 8);
    try testing.expect(at_16.ascent < 24);
    try testing.expect(at_16.descent > 1);
    try testing.expect(at_16.descent < 10);
    try testing.expect(at_16.line_gap >= 0);
    try testing.expect(at_16.line_gap < 8);

    // Nothing is hinted to the pixel grid, so metrics grow with the size.
    const at_32 = stack.metrics(font, 32);
    try testing.expectApproxEqAbs(at_16.ascent * 2, at_32.ascent, 1.0 / 16.0);
    try testing.expectApproxEqAbs(at_16.descent * 2, at_32.descent, 1.0 / 16.0);
}

test "shaping Hello gives five glyphs with positive advances and rising clusters" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{});
    defer stack.deinit();
    const font = try stack.matchFont(.{});

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, hello, font, 16, .left_to_right, &glyphs);

    try testing.expectEqual(hello.len, glyphs.items.len);
    var pen: f32 = 0;
    for (glyphs.items, 0..) |glyph, index| {
        try testing.expect(glyph.glyph != 0);
        try testing.expectEqual(font, glyph.font);
        try testing.expectEqual(index, glyph.cluster);
        try testing.expect(glyph.advance > 0);
        try testing.expectApproxEqAbs(pen, glyph.x, 1.0 / 64.0);
        try testing.expectEqual(0, glyph.y);
        pen += glyph.advance;
    }
    // Five letters of a 16 pixel font are between two and five ems wide.
    try testing.expect(pen > 32);
    try testing.expect(pen < 80);

    // Advances come unhinted, so the line is twice as wide at twice the
    // size.
    var doubled: std.ArrayList(text.ShapedGlyph) = .empty;
    defer doubled.deinit(gpa);
    try stack.shape(gpa, hello, font, 32, .left_to_right, &doubled);
    try testing.expectApproxEqAbs(pen * 2, lineWidth(doubled.items), 1.0 / 8.0);
}

test "shape appends to what the list holds" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{});
    defer stack.deinit();
    const font = try stack.matchFont(.{});

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, "", font, 16, .left_to_right, &glyphs);
    try testing.expectEqual(0, glyphs.items.len);
    try stack.shape(gpa, "ab", font, 16, .left_to_right, &glyphs);
    try stack.shape(gpa, "c", font, 16, .left_to_right, &glyphs);
    try testing.expectEqual(3, glyphs.items.len);
    try testing.expectEqual(0, glyphs.items[2].cluster);
    try testing.expectEqual(0, glyphs.items[2].x);
}

test "a line with a Latin letter, an accented letter and a CJK character has no missing glyph" {
    const gpa = testing.allocator;
    const line = "A\u{e9}\u{4e2d}";
    try skipUnlessInstalled(line);

    var stack: Text = try .init(gpa, testing.io, .{});
    defer stack.deinit();
    const font = try stack.matchFont(.{});

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, line, font, 16, .left_to_right, &glyphs);

    var bitmap: std.ArrayList(u8) = .empty;
    defer bitmap.deinit(gpa);
    // The three characters start at bytes 0, 1 and 3.
    var seen: [line.len]bool = @splat(false);
    var pen: f32 = 0;
    for (glyphs.items) |glyph| {
        try testing.expect(glyph.glyph != 0);
        try testing.expect(glyph.advance > 0);
        try testing.expectApproxEqAbs(pen, glyph.x, 1.0);
        pen += glyph.advance;
        seen[glyph.cluster] = true;

        // The glyph names a face that draws it, whichever face that is.
        bitmap.clearRetainingCapacity();
        const image = try stack.rasterize(gpa, .{
            .font = glyph.font,
            .glyph = glyph.glyph,
            .size = text.GlyphKey.sizeFromPixels(16),
            .subpixel_x = 0,
        }, &bitmap);
        try testing.expect(image.width > 0);
        try testing.expect(image.height > 0);
    }
    try testing.expectEqualSlices(bool, &.{ true, true, false, true, false, false }, &seen);
}

test "a character no installed face has keeps the missing glyph of the font" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{});
    defer stack.deinit();
    const font = try stack.matchFont(.{});

    // U+10FFFF is a noncharacter, which no font maps.
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, "a\u{10ffff}b", font, 16, .left_to_right, &glyphs);

    try testing.expectEqual(3, glyphs.items.len);
    try testing.expectEqual(0, glyphs.items[1].glyph);
    try testing.expectEqual(font, glyphs.items[1].font);
    try testing.expectEqual(1, glyphs.items[1].cluster);
    try testing.expect(glyphs.items[2].glyph != 0);
    try testing.expectEqual(5, glyphs.items[2].cluster);
}

test "bytes that are not UTF-8 shape without a crash" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{});
    defer stack.deinit();
    const font = try stack.matchFont(.{});

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, "a\xff\xfeb\xc3", font, 16, .left_to_right, &glyphs);

    try testing.expect(glyphs.items.len >= 2);
    try testing.expectEqual(0, glyphs.items[0].cluster);
    for (glyphs.items) |glyph| try testing.expect(glyph.cluster < 5);
}

test "a right-to-left run comes in visual order with falling clusters" {
    const gpa = testing.allocator;
    const line = "\u{5e9}\u{5dc}\u{5d5}\u{5dd}";
    try skipUnlessInstalled(line);

    var stack: Text = try .init(gpa, testing.io, .{});
    defer stack.deinit();
    const font = try stack.matchFont(.{});

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, line, font, 16, .right_to_left, &glyphs);

    try testing.expectEqual(4, glyphs.items.len);
    var pen: f32 = 0;
    for (glyphs.items, 0..) |glyph, index| {
        try testing.expect(glyph.glyph != 0);
        // Each letter is two bytes, and the last of the text is drawn
        // first.
        try testing.expectEqual((3 - index) * 2, glyph.cluster);
        try testing.expectApproxEqAbs(pen, glyph.x, 1.0);
        pen += glyph.advance;
    }
}

test "a right-to-left run that the font lacks keeps its order" {
    const gpa = testing.allocator;
    const line = "\u{5e9}\u{5dc}\u{5d5}\u{5dd}";
    try skipUnlessInstalled(line);

    // An emoji face has no Hebrew, so another face shapes the whole line.
    var stack: Text = try .init(gpa, testing.io, .{ .families = &.{"emoji"} });
    defer stack.deinit();
    const font = try stack.matchFont(.{ .family = .named("emoji") });

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, line, font, 16, .right_to_left, &glyphs);

    try testing.expectEqual(4, glyphs.items.len);
    var pen: f32 = 0;
    for (glyphs.items, 0..) |glyph, index| {
        try testing.expect(glyph.glyph != 0);
        try testing.expectEqual(glyphs.items[0].font, glyph.font);
        try testing.expectEqual((3 - index) * 2, glyph.cluster);
        try testing.expectApproxEqAbs(pen, glyph.x, 1.0);
        pen += glyph.advance;
    }
}

test "a bracket in a run that reads right to left draws as its mirror" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{ .system_fonts = false });
    defer stack.deinit();
    const font = try stack.matchFont(.{});

    var opening: std.ArrayList(text.ShapedGlyph) = .empty;
    defer opening.deinit(gpa);
    var closing: std.ArrayList(text.ShapedGlyph) = .empty;
    defer closing.deinit(gpa);
    try stack.shape(gpa, "(", font, 16, .right_to_left, &opening);
    try stack.shape(gpa, ")", font, 16, .left_to_right, &closing);
    try testing.expectEqual(closing.items[0].glyph, opening.items[0].glyph);

    closing.clearRetainingCapacity();
    try stack.shape(gpa, "(", font, 16, .left_to_right, &closing);
    try testing.expect(closing.items[0].glyph != opening.items[0].glyph);
}

test "a bold face shapes wider than a regular one" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{});
    defer stack.deinit();
    const regular = try stack.matchFont(.{ .weight = .regular });
    const bold = try stack.matchFont(.{ .weight = .bold });
    if (regular == bold) {
        std.debug.print("skipped: the sans family has no bold face installed\n", .{});
        return error.SkipZigTest;
    }

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, hello, regular, 16, .left_to_right, &glyphs);
    const regular_width = lineWidth(glyphs.items);
    glyphs.clearRetainingCapacity();
    try stack.shape(gpa, hello, bold, 16, .left_to_right, &glyphs);
    try testing.expect(lineWidth(glyphs.items) > regular_width);
}

test "rasterizing A at 16 pixels gives a bitmap that is neither empty nor solid" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{});
    defer stack.deinit();
    const font = try stack.matchFont(.{});

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, "A", font, 16, .left_to_right, &glyphs);
    try testing.expectEqual(1, glyphs.items.len);
    const key: text.GlyphKey = .{
        .font = font,
        .glyph = glyphs.items[0].glyph,
        .size = text.GlyphKey.sizeFromPixels(16),
        .subpixel_x = 0,
    };

    var bitmap: std.ArrayList(u8) = .empty;
    defer bitmap.deinit(gpa);
    const image = try stack.rasterize(gpa, key, &bitmap);

    try testing.expectEqual(.a8, image.format);
    // A capital at 16 pixels is about 11 pixels tall and as wide, and it
    // stands on the baseline.
    try testing.expect(image.width >= 6);
    try testing.expect(image.width <= 16);
    try testing.expect(image.height >= 8);
    try testing.expect(image.height <= 16);
    try testing.expectEqual(@as(usize, image.width) * image.height, bitmap.items.len);
    try testing.expect(@abs(image.bearing_x) <= 2);
    try testing.expectEqual(-@as(i32, image.height), image.bearing_y);
    try testing.expect(std.mem.max(u8, bitmap.items) > 192);
    try testing.expect(std.mem.min(u8, bitmap.items) < 64);

    // Half a pixel to the right is another bitmap of the same glyph.
    var shifted_key = key;
    shifted_key.subpixel_x = 2;
    var shifted: std.ArrayList(u8) = .empty;
    defer shifted.deinit(gpa);
    const shifted_image = try stack.rasterize(gpa, shifted_key, &shifted);
    try testing.expectEqual(image.height, shifted_image.height);
    try testing.expect(!std.mem.eql(u8, bitmap.items, shifted.items));

    // The bitmap follows what the list held.
    try testing.expectEqual(shifted_image, try stack.rasterize(gpa, shifted_key, &shifted));
    try testing.expectEqual(@as(usize, shifted_image.width) * shifted_image.height * 2, shifted.items.len);
}

test "a glyph with no ink has an empty image" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{});
    defer stack.deinit();
    const font = try stack.matchFont(.{});

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, " ", font, 16, .left_to_right, &glyphs);
    try testing.expectEqual(1, glyphs.items.len);
    try testing.expect(glyphs.items[0].advance > 0);

    var bitmap: std.ArrayList(u8) = .empty;
    defer bitmap.deinit(gpa);
    const image = try stack.rasterize(gpa, .{
        .font = font,
        .glyph = glyphs.items[0].glyph,
        .size = text.GlyphKey.sizeFromPixels(16),
        .subpixel_x = 0,
    }, &bitmap);
    try testing.expectEqual(0, image.width);
    try testing.expectEqual(0, image.height);
    try testing.expectEqual(0, bitmap.items.len);
}

test "a glyph at size zero and one that the face lacks have an empty image" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{});
    defer stack.deinit();
    const font = try stack.matchFont(.{});

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, "A", font, 0, .left_to_right, &glyphs);
    try testing.expectEqual(1, glyphs.items.len);
    try testing.expectEqual(0, glyphs.items[0].advance);

    var bitmap: std.ArrayList(u8) = .empty;
    defer bitmap.deinit(gpa);
    const image = try stack.rasterize(gpa, .{ .font = font, .glyph = glyphs.items[0].glyph, .size = 0, .subpixel_x = 0 }, &bitmap);
    try testing.expectEqual(0, image.width);
    try testing.expectEqual(0, bitmap.items.len);

    const past_the_last: text.GlyphKey = .{ .font = font, .glyph = std.math.maxInt(u32), .size = text.GlyphKey.sizeFromPixels(16), .subpixel_x = 0 };
    try testing.expectError(error.GlyphNotRendered, stack.render(gpa, past_the_last, &bitmap));
    try testing.expectEqual(0, (try stack.rasterize(gpa, past_the_last, &bitmap)).width);
    try testing.expectEqual(0, bitmap.items.len);
}

test "a letter larger than a page of the atlas takes no memory and draws nothing" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{});
    defer stack.deinit();
    const font = try stack.matchFont(.{});
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    var bitmap: std.ArrayList(u8) = .empty;
    defer bitmap.deinit(gpa);
    for ([_]f32{ 5_000, 30_000, 1e6, 1e30, std.math.inf(f32) }) |px| {
        glyphs.clearRetainingCapacity();
        try stack.shape(gpa, "M", font, px, .left_to_right, &glyphs);
        try testing.expect(glyphs.items[0].advance > 2_000);
        const key: text.GlyphKey = .{ .font = font, .glyph = glyphs.items[0].glyph, .size = text.GlyphKey.sizeFromPixels(px), .subpixel_x = 0 };
        try testing.expectError(error.GlyphTooLarge, stack.render(gpa, key, &bitmap));
        try testing.expectEqual(0, (try stack.rasterize(gpa, key, &bitmap)).width);
        try testing.expectEqual(0, bitmap.capacity);
    }
}

test "a color glyph rasterizes at the key's size with its alpha multiplied in" {
    const gpa = testing.allocator;
    const line = "\u{1f642}";
    try skipUnlessInstalled(line);

    // Fontconfig's `emoji` family is the color font of a machine that has
    // one. A sans line may find the character in a face without color
    // first.
    var stack: Text = try .init(gpa, testing.io, .{ .families = &.{"emoji"} });
    defer stack.deinit();
    const font = try stack.matchFont(.{ .family = .named("emoji") });

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, line, font, 16, .left_to_right, &glyphs);
    try testing.expectEqual(1, glyphs.items.len);
    try testing.expect(glyphs.items[0].glyph != 0);

    var bitmap: std.ArrayList(u8) = .empty;
    defer bitmap.deinit(gpa);
    const image = try stack.rasterize(gpa, .{
        .font = glyphs.items[0].font,
        .glyph = glyphs.items[0].glyph,
        .size = text.GlyphKey.sizeFromPixels(16),
        .subpixel_x = 0,
    }, &bitmap);
    if (image.format != .rgba8) {
        std.debug.print("skipped: the face Fontconfig prefers for the emoji family has no color\n", .{});
        return error.SkipZigTest;
    }

    // An emoji fills about an em, whatever size the font carries it at.
    try testing.expect(image.width >= 12);
    try testing.expect(image.width <= 24);
    try testing.expect(image.height >= 12);
    try testing.expect(image.height <= 24);
    try testing.expectEqual(@as(usize, image.width) * image.height * 4, bitmap.items.len);

    var has_opaque = false;
    var has_clear = false;
    var has_edge = false;
    var texels = std.mem.window(u8, bitmap.items, 4, 4);
    while (texels.next()) |rgba| {
        const alpha = rgba[3];
        if (alpha == 255) has_opaque = true;
        if (alpha == 0) has_clear = true;
        if (alpha > 0 and alpha < 255) has_edge = true;
        try testing.expect(@max(rgba[0], rgba[1], rgba[2]) <= alpha);
    }
    try testing.expect(has_opaque);
    try testing.expect(has_clear);
    try testing.expect(has_edge);

    bitmap.clearRetainingCapacity();
    const large = try stack.rasterize(gpa, .{
        .font = glyphs.items[0].font,
        .glyph = glyphs.items[0].glyph,
        .size = text.GlyphKey.sizeFromPixels(300),
        .subpixel_x = 0,
    }, &bitmap);
    try testing.expectEqual(.rgba8, large.format);
    try testing.expect(large.height >= 225);
    try testing.expect(large.height <= 450);
    try testing.expectEqual(@as(usize, large.width) * large.height * 4, bitmap.items.len);
}

test "warm requests allocate nothing" {
    try expectWarmRequestsAllocateNothing(.{}, .{ .weight = .medium });
}

test "warm requests for Inter allocate nothing" {
    try expectWarmRequestsAllocateNothing(.{ .system_fonts = false }, .{ .weight = .medium });
    // Here the character Inter lacks comes from an installed face.
    try expectWarmRequestsAllocateNothing(.{}, .{ .family = .named("Inter"), .weight = .medium });
}

/// Asks a new stack twice for the face, the metrics, the glyphs and the
/// bitmaps of one line, and fails unless the second time allocates nothing.
fn expectWarmRequestsAllocateNothing(options: Options, request: text.Font) !void {
    var counting: testing.FailingAllocator = .init(testing.allocator, .{});
    const gpa = counting.allocator();
    var stack: Text = try .init(gpa, testing.io, options);
    defer stack.deinit();

    // The line needs a second face on any machine whose sans face has no
    // CJK, which exercises the faces found while shaping too.
    const line = "Hello, A\u{e9}\u{4e2d}";
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    var bitmap: std.ArrayList(u8) = .empty;
    defer bitmap.deinit(gpa);

    var allocations: [2]usize = undefined;
    var bytes: [2]usize = undefined;
    for (&allocations, &bytes) |*allocation_count, *byte_count| {
        glyphs.clearRetainingCapacity();
        const font = try stack.matchFont(request);
        _ = stack.metrics(font, 16);
        try stack.shape(gpa, line, font, 16, .left_to_right, &glyphs);
        for (glyphs.items) |glyph| {
            bitmap.clearRetainingCapacity();
            _ = try stack.rasterize(gpa, .{
                .font = glyph.font,
                .glyph = glyph.glyph,
                .size = text.GlyphKey.sizeFromPixels(16),
                .subpixel_x = 1,
            }, &bitmap);
        }
        allocation_count.* = counting.allocations;
        byte_count.* = counting.allocated_bytes;
    }
    try testing.expect(allocations[0] > 0);
    try testing.expectEqual(allocations[0], allocations[1]);
    try testing.expectEqual(bytes[0], bytes[1]);
}

test "without the installed fonts every family resolves to Inter" {
    var stack: Text = try .init(testing.allocator, testing.io, .{ .system_fonts = false });
    defer stack.deinit();

    const regular = try stack.matchFont(.{});
    // The options listed neither name.
    for ([_]text.Family{ .sans, .serif, .mono, .named("Inter"), .named("No Such Family 7f3a") }) |family| {
        try testing.expectEqual(regular, try stack.matchFont(.{ .family = family }));
    }
    const bold = try stack.matchFont(.{ .weight = .bold });
    try testing.expect(regular != bold);
    try testing.expectEqual(bold, try stack.matchFont(.{ .family = .mono, .weight = .bold }));
    try testing.expect(regular != try stack.matchFont(.{ .italic = true }));

    // Inter's own line metrics: 1984 up and 494 down of 2048 units an em,
    // and no gap.
    const metrics_at_16 = stack.metrics(regular, 16);
    try testing.expectApproxEqAbs(15.5, metrics_at_16.ascent, 1.0 / 64.0);
    try testing.expectApproxEqAbs(3.859375, metrics_at_16.descent, 1.0 / 64.0);
    try testing.expectEqual(0, metrics_at_16.line_gap);
}

test "a no-break space takes the glyph of a space, but not under a mark" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{ .system_fonts = false });
    defer stack.deinit();
    const font = try stack.matchFont(.{});

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, "A T\u{a0}\u{a9}\u{a0}\u{301}", font, 16, .left_to_right, &glyphs);
    const space = glyphs.items[1].glyph;
    try testing.expectEqual(space, glyphs.items[3].glyph);
    try testing.expectEqual(3, glyphs.items[3].cluster);
    try testing.expect(glyphs.items[5].glyph != space);
}

test "Latin text shapes and rasterizes from Inter without the installed fonts" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{ .system_fonts = false });
    defer stack.deinit();
    const font = try stack.matchFont(.{});

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, hello, font, 16, .left_to_right, &glyphs);
    try testing.expectEqual(hello.len, glyphs.items.len);
    // The font is the same bytes on every machine, so the line is as wide
    // on every machine.
    try testing.expectApproxEqAbs(38.5625, lineWidth(glyphs.items), 1.0 / 16.0);

    var bitmap: std.ArrayList(u8) = .empty;
    defer bitmap.deinit(gpa);
    for (glyphs.items, 0..) |glyph, index| {
        try testing.expect(glyph.glyph != 0);
        try testing.expectEqual(font, glyph.font);
        try testing.expectEqual(index, glyph.cluster);

        bitmap.clearRetainingCapacity();
        const image = try stack.rasterize(gpa, .{
            .font = glyph.font,
            .glyph = glyph.glyph,
            .size = text.GlyphKey.sizeFromPixels(16),
            .subpixel_x = 0,
        }, &bitmap);
        try testing.expectEqual(.a8, image.format);
        try testing.expectEqual(@as(usize, image.width) * image.height, bitmap.items.len);
        try testing.expect(std.mem.max(u8, bitmap.items) > 192);
    }
}

test "each heavier weight of Inter shapes wider and draws darker" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{ .system_fonts = false });
    defer stack.deinit();

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    var bitmap: std.ArrayList(u8) = .empty;
    defer bitmap.deinit(gpa);
    var lighter_width: f32 = 0;
    var lighter_ink: usize = 0;
    for ([_]text.Font.Weight{ .regular, .medium, .semibold, .bold }) |weight| {
        const font = try stack.matchFont(.{ .weight = weight });
        glyphs.clearRetainingCapacity();
        try stack.shape(gpa, hello, font, 32, .left_to_right, &glyphs);
        const width = lineWidth(glyphs.items);
        try testing.expect(width > lighter_width);
        lighter_width = width;

        bitmap.clearRetainingCapacity();
        _ = try stack.rasterize(gpa, .{
            .font = font,
            .glyph = glyphs.items[0].glyph,
            .size = text.GlyphKey.sizeFromPixels(32),
            .subpixel_x = 0,
        }, &bitmap);
        var ink: usize = 0;
        for (bitmap.items) |coverage| ink += coverage;
        // The stems of a weight are at least a tenth heavier than those of
        // the weight before it.
        try testing.expect(ink * 10 > lighter_ink * 11);
        lighter_ink = ink;
    }
}

test "stem darkening is on in each module of FreeType that has it, unless the options turn it off" {
    const gpa = testing.allocator;
    var darkened: Text = try .init(gpa, testing.io, .{ .system_fonts = false });
    defer darkened.deinit();
    var plain: Text = try .init(gpa, testing.io, .{ .system_fonts = false, .stem_darkening = false });
    defer plain.deinit();

    try testing.expect(darkened.isCoverageCorrected());
    try testing.expect(!plain.isCoverageCorrected());
    var modules: usize = 0;
    for (std.enums.values(freetype.Library.Module)) |module| {
        const got = darkened.library.getStemDarkening(module) catch |err| switch (err) {
            // A FreeType built without the module.
            error.ModuleMissing => continue,
            else => return err,
        };
        try testing.expectEqual(@as(?freetype.Library.Darkening, darkening), got);
        try testing.expectEqual(null, try plain.library.getStemDarkening(module));
        modules += 1;
    }
    // Every FreeType has the auto-hinter and the CFF driver.
    try testing.expect(modules >= 2);
}

test "a darkened glyph covers more than a plain one at 12 pixels, and is the plain one at 48" {
    const gpa = testing.allocator;
    var darkened: Text = try .init(gpa, testing.io, .{ .system_fonts = false });
    defer darkened.deinit();
    var plain: Text = try .init(gpa, testing.io, .{ .system_fonts = false, .stem_darkening = false });
    defer plain.deinit();

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    var darkened_bitmap: std.ArrayList(u8) = .empty;
    defer darkened_bitmap.deinit(gpa);
    var plain_bitmap: std.ArrayList(u8) = .empty;
    defer plain_bitmap.deinit(gpa);
    for ([_]f32{ 12, 48 }) |px| {
        // Both stacks load Inter alike, so a glyph has one id in both.
        const font = try darkened.matchFont(.{});
        try testing.expectEqual(font, try plain.matchFont(.{}));
        glyphs.clearRetainingCapacity();
        try darkened.shape(gpa, "Hamburg", font, px, .left_to_right, &glyphs);
        var darkened_ink: usize = 0;
        var plain_ink: usize = 0;
        for (glyphs.items) |glyph| {
            const key: text.GlyphKey = .{ .font = font, .glyph = glyph.glyph, .size = text.GlyphKey.sizeFromPixels(px), .subpixel_x = 0 };
            darkened_bitmap.clearRetainingCapacity();
            _ = try darkened.rasterize(gpa, key, &darkened_bitmap);
            plain_bitmap.clearRetainingCapacity();
            _ = try plain.rasterize(gpa, key, &plain_bitmap);
            for (darkened_bitmap.items) |coverage| darkened_ink += coverage;
            for (plain_bitmap.items) |coverage| plain_ink += coverage;
            if (px == 48) try testing.expectEqualSlices(u8, plain_bitmap.items, darkened_bitmap.items);
        }
        // At 12 pixels Inter's stems are about a pixel wide; FreeType grows them by
        // about a quarter of a pixel and the ink by about a tenth. At 48 they are past
        // the widest stem it darkens, and render undarkened.
        switch (@as(u8, @intFromFloat(px))) {
            12 => try testing.expect(darkened_ink * 100 > plain_ink * 105),
            else => try testing.expectEqual(plain_ink, darkened_ink),
        }
    }
}

test "italic Inter leans" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{ .system_fonts = false });
    defer stack.deinit();

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    var bitmap: std.ArrayList(u8) = .empty;
    defer bitmap.deinit(gpa);
    var widths: [2]u16 = undefined;
    for (&widths, [_]bool{ false, true }) |*width, italic| {
        const font = try stack.matchFont(.{ .italic = italic });
        glyphs.clearRetainingCapacity();
        try stack.shape(gpa, "l", font, 32, .left_to_right, &glyphs);
        bitmap.clearRetainingCapacity();
        const image = try stack.rasterize(gpa, .{
            .font = font,
            .glyph = glyphs.items[0].glyph,
            .size = text.GlyphKey.sizeFromPixels(32),
            .subpixel_x = 0,
        }, &bitmap);
        try testing.expectEqual(24, image.height);
        width.* = image.width;
    }
    // An upright stem covers its own width. A stem that leans covers more.
    try testing.expect(widths[1] >= widths[0] + 2);
}

test "a character Inter lacks draws the missing glyph without the installed fonts" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{ .system_fonts = false });
    defer stack.deinit();
    const font = try stack.matchFont(.{});

    // Inter has no CJK.
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, "a\u{4e2d}b", font, 16, .left_to_right, &glyphs);

    try testing.expectEqual(3, glyphs.items.len);
    try testing.expectEqual(0, glyphs.items[1].glyph);
    try testing.expectEqual(font, glyphs.items[1].font);
    try testing.expectEqual(1, glyphs.items[1].cluster);
    try testing.expect(glyphs.items[1].advance > 0);
    try testing.expect(glyphs.items[2].glyph != 0);
    try testing.expectEqual(4, glyphs.items[2].cluster);

    // The glyph is a box that stands on the baseline: ink around a hollow.
    var bitmap: std.ArrayList(u8) = .empty;
    defer bitmap.deinit(gpa);
    const image = try stack.rasterize(gpa, .{
        .font = font,
        .glyph = 0,
        .size = text.GlyphKey.sizeFromPixels(16),
        .subpixel_x = 0,
    }, &bitmap);
    try testing.expectEqual(.a8, image.format);
    try testing.expect(image.width >= 4);
    try testing.expect(image.height >= 12);
    try testing.expect(std.mem.max(u8, bitmap.items) > 192);
    try testing.expect(std.mem.min(u8, bitmap.items) < 64);
}

test "the family named Inter comes from the binary, listed or not" {
    const gpa = testing.allocator;
    // Neither stack was told the name, and only the first asks Fontconfig.
    var stacks: [2]Text = .{
        try .init(gpa, testing.io, .{}),
        try .init(gpa, testing.io, .{ .system_fonts = false }),
    };
    defer for (&stacks) |*stack| stack.deinit();

    var lines: [2]std.ArrayList(text.ShapedGlyph) = @splat(.empty);
    defer for (&lines) |*line| line.deinit(gpa);
    for (&stacks, &lines) |*stack, *line| {
        const font = try stack.matchFont(.{ .family = .named("Inter"), .weight = .semibold });
        try stack.shape(gpa, hello, font, 16, .left_to_right, line);
    }
    try testing.expectEqual(hello.len, lines[0].items.len);
    for (lines[0].items, lines[1].items) |installed, bundled| {
        try testing.expect(installed.glyph != 0);
        try testing.expectEqual(bundled.glyph, installed.glyph);
        try testing.expectEqual(bundled.advance, installed.advance);
    }
}

test "Inter takes a character it lacks from an installed face" {
    const gpa = testing.allocator;
    const line = "a\u{4e2d}";
    try skipUnlessInstalled(line);

    var stack: Text = try .init(gpa, testing.io, .{});
    defer stack.deinit();
    const font = try stack.matchFont(.{ .family = .named("Inter") });

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, line, font, 16, .left_to_right, &glyphs);
    try testing.expectEqual(2, glyphs.items.len);
    try testing.expectEqual(font, glyphs.items[0].font);
    try testing.expect(glyphs.items[1].glyph != 0);
    try testing.expect(glyphs.items[1].font != font);
}

test "a request that no installed font serves gets Inter" {
    // Only a machine with no font installed has such a request. The build
    // runs these tests a second time as one.
    {
        var config: fontconfig.Config = try .init();
        defer config.deinit();
        var set = try config.sort(.{ .family = "sans-serif" });
        defer set.deinit();
        if (set.len() != 0) return;
    }

    const gpa = testing.allocator;
    var stacks: [2]Text = .{
        try .init(gpa, testing.io, .{ .families = &.{"No Such Family 7f3a"} }),
        try .init(gpa, testing.io, .{ .system_fonts = false }),
    };
    defer for (&stacks) |*stack| stack.deinit();

    const requests = [_]text.Font{
        .{},
        .{ .family = .serif, .weight = .bold },
        .{ .family = .mono, .italic = true },
        .{ .family = .named("No Such Family 7f3a") },
    };
    var lines: [2]std.ArrayList(text.ShapedGlyph) = @splat(.empty);
    defer for (&lines) |*line| line.deinit(gpa);
    for (requests) |request| {
        for (&stacks, &lines) |*stack, *line| {
            line.clearRetainingCapacity();
            try stack.shape(gpa, hello, try stack.matchFont(request), 16, .left_to_right, line);
        }
        try testing.expectEqual(hello.len, lines[0].items.len);
        for (lines[0].items, lines[1].items) |fallen, bundled| {
            try testing.expect(fallen.glyph != 0);
            try testing.expectEqual(bundled.glyph, fallen.glyph);
            try testing.expectEqual(bundled.advance, fallen.advance);
        }
    }
}

test "the ink of a drawn line sits on its baseline" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{});
    defer stack.deinit();
    const font = try stack.matchFont(.{});

    const px = 32;
    const margin = 8;
    const line_metrics = stack.metrics(font, px);
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    // A capital reaches up, and three of the letters hang below the line.
    try stack.shape(gpa, "Hxgjy", font, px, .left_to_right, &glyphs);

    const baseline: usize = @ceil(margin + line_metrics.ascent);
    const line_width: usize = @ceil(lineWidth(glyphs.items));
    var canvas: Canvas = try .init(gpa, line_width + (2 * margin), baseline + @as(usize, @ceil(line_metrics.descent)) + margin);
    defer canvas.deinit(gpa);
    try canvas.draw(gpa, &stack, glyphs.items, px, margin, @floatFromInt(baseline));

    const ink = canvas.ink() orelse return error.TestExpectedInk;
    const origin: f32 = @floatFromInt(baseline);
    try testing.expect(@as(f32, @floatFromInt(ink.top)) >= origin - line_metrics.ascent - 1);
    try testing.expect(@as(f32, @floatFromInt(ink.top)) <= origin - (px / 2));
    try testing.expect(@as(f32, @floatFromInt(ink.bottom)) >= origin + (px / 10));
    try testing.expect(@as(f32, @floatFromInt(ink.bottom)) <= origin + line_metrics.descent + 1);
    try testing.expect(ink.left >= margin - 2);
    try testing.expect(ink.right <= margin + line_width + 2);
}

test "a specimen of drawn lines, written when ZUI_TEXT_SPECIMEN names a file" {
    const path = testing.environ.getPosix("ZUI_TEXT_SPECIMEN") orelse return;
    const gpa = testing.allocator;
    var installed: Text = try .init(gpa, testing.io, .{ .families = &.{"emoji"} });
    defer installed.deinit();
    var bundled: Text = try .init(gpa, testing.io, .{ .system_fonts = false });
    defer bundled.deinit();

    const Line = struct { font: text.Font, px: f32, string: []const u8, stack: enum { installed, bundled } = .installed };
    const inter_family: text.Family = .named("Inter");
    const lines = [_]Line{
        .{ .font = .{}, .px = 32, .string = "Hxgjy Hello, zui! 0123456789" },
        .{ .font = .{}, .px = 13, .string = "The quick brown fox jumps over the lazy dog. office waffle AVATAR" },
        .{ .font = .{ .weight = .bold }, .px = 20, .string = "Bold sans, " },
        .{ .font = .{ .italic = true }, .px = 20, .string = "italic sans, " },
        .{ .font = .{ .family = .serif }, .px = 20, .string = "serif, " },
        .{ .font = .{ .family = .mono }, .px = 20, .string = "mono fn main() !void {}" },
        .{ .font = .{}, .px = 24, .string = "A\u{e9}\u{4e2d}\u{6587} \u{304b}\u{306a} \u{d55c}\u{ad6d}\u{c5b4} \u{3a9}\u{43c}\u{435}\u{433}\u{430}" },
        .{ .font = .{}, .px = 24, .string = "\u{1f642}\u{1f44d}\u{1f3fd}\u{1f469}\u{200d}\u{1f680} 1\u{fe0f}\u{20e3} \u{2764}\u{fe0f}" },
        .{ .font = .{ .family = .named("emoji") }, .px = 24, .string = "\u{1f642}\u{1f44d}\u{1f3fd}\u{1f469}\u{200d}\u{1f680} 1\u{fe0f}\u{20e3} \u{2764}\u{fe0f}" },
        .{ .font = .{ .family = .named("emoji") }, .px = 40, .string = "\u{1f642}\u{1f1ef}\u{1f1f5}" },
        .{ .font = .{}, .px = 24, .string = "\u{5e9}\u{5dc}\u{5d5}\u{5dd} \u{5e2}\u{5d5}\u{5dc}\u{5dd}" },
        .{ .font = .{}, .px = 24, .string = "\u{645}\u{631}\u{62d}\u{628}\u{627}" },
        // Inter from the binary. These rows look the same on every machine.
        .{ .font = .{}, .px = 32, .string = "Hxgjy Hello, zui! 0123456789", .stack = .bundled },
        .{ .font = .{}, .px = 13, .string = "The quick brown fox jumps over the lazy dog. office waffle AVATAR", .stack = .bundled },
        .{ .font = .{ .weight = .medium }, .px = 20, .string = "Inter medium 500,", .stack = .bundled },
        .{ .font = .{ .weight = .semibold }, .px = 20, .string = "semibold 600,", .stack = .bundled },
        .{ .font = .{ .weight = .bold }, .px = 20, .string = "bold 700,", .stack = .bundled },
        .{ .font = .{ .italic = true }, .px = 20, .string = "italic, ", .stack = .bundled },
        .{ .font = .{ .weight = .bold, .italic = true }, .px = 20, .string = "bold italic.", .stack = .bundled },
        // The same line twice: with no installed font to turn to, then
        // with them.
        .{ .font = .{ .family = inter_family }, .px = 24, .string = "A\u{e9}\u{4e2d}\u{6587} \u{3a9}\u{43c}\u{435}\u{433}\u{430} \u{1f642}", .stack = .bundled },
        .{ .font = .{ .family = inter_family }, .px = 24, .string = "A\u{e9}\u{4e2d}\u{6587} \u{3a9}\u{43c}\u{435}\u{433}\u{430} \u{1f642}" },
    };

    const margin = 12;
    const row_height = 48;
    var canvas: Canvas = try .init(gpa, 900, (lines.len * row_height) + margin);
    defer canvas.deinit(gpa);
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    for (lines, 0..) |line, row| {
        const stack = switch (line.stack) {
            .installed => &installed,
            .bundled => &bundled,
        };
        const font = try stack.matchFont(line.font);
        glyphs.clearRetainingCapacity();
        try stack.shape(gpa, line.string, font, line.px, .left_to_right, &glyphs);
        const baseline: f32 = @floatFromInt(((row + 1) * row_height) - 8);
        try canvas.draw(gpa, stack, glyphs.items, line.px, margin, baseline);
    }
    try canvas.write(testing.io, path);
}

/// Roboto cut to printable ASCII less `&` and `@`, with its ligatures,
/// small capitals and figures, as `testdata/fonts/OFL.txt` says.
const roboto: text.File = .{ .name = "Roboto-Subset.ttf", .bytes = @embedFile("testdata/fonts/Roboto-Subset.ttf") };

/// A stack with the installed fonts off and Roboto handed over, told the
/// family of that name.
fn robotoStack(gpa: Allocator) !Text {
    var stack: Text = try .init(gpa, testing.io, .{ .system_fonts = false, .files = &.{roboto} });
    errdefer stack.deinit();
    _ = try stack.addFamily(.named("Roboto"), &.{.{ .name = "Roboto" }});
    return stack;
}

test "a list takes the first family that is here, and a character it lacks from the next" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    const entries = [_]text.Family.Entry{ .{ .name = "No Such Family 7f3a" }, .{ .name = "Roboto" }, .{ .name = "Inter" } };
    const family: text.Family = .list(&entries);
    try testing.expect(try stack.addFamily(family, &entries));
    try testing.expect(!try stack.addFamily(family, &entries));

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    // The cut of Roboto has no `@`, which Inter has.
    try stack.shape(gpa, "a@", try stack.matchFont(.{ .family = family }), 16, .left_to_right, &glyphs);
    try testing.expectEqual(2, glyphs.items.len);
    try testing.expectEqual(try stack.matchFont(.{ .family = .named("Roboto") }), glyphs.items[0].font);
    try testing.expectEqual(try stack.matchFont(.{ .family = .named("Inter") }), glyphs.items[1].font);
    try testing.expect(glyphs.items[1].glyph != 0);
}

test "a list none of whose families is here takes its generic family" {
    var stack: Text = try .init(testing.allocator, testing.io, .{ .system_fonts = false });
    defer stack.deinit();
    const entries = [_]text.Family.Entry{ .{ .name = "No Such Family 7f3a" }, .{ .generic = .mono } };
    const family: text.Family = .list(&entries);
    _ = try stack.addFamily(family, &entries);
    try testing.expectEqual(text.Family.mono, family.generic());
    try testing.expectEqual(try stack.matchFont(.{ .family = .mono }), try stack.matchFont(.{ .family = family }));
}

test "a weight heavier than every face of a family is made bold, and an italic slanted" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    const family: text.Family = .named("Roboto");
    const regular = try stack.matchFont(.{ .family = family });
    const bold = try stack.matchFont(.{ .family = family, .weight = .bold });
    const italic = try stack.matchFont(.{ .family = family, .italic = true });
    try testing.expect(regular != bold and regular != italic);
    // A weight under 600 asks for no bold, and `font-synthesis: none`
    // keeps the face as it is.
    try testing.expectEqual(regular, try stack.matchFont(.{ .family = family, .weight = .medium }));
    const no_synthesis: text.Variant = .{ .synthesis = .{ .no_weight = true, .no_style = true } };
    try testing.expectEqual(regular, try stack.matchVariant(.{ .family = family, .weight = .bold, .italic = true }, &no_synthesis));
    // `oblique-only` keeps it for an italic, and slants it for an oblique.
    const oblique_only: text.Synthesis = .{ .oblique_only = true };
    try testing.expectEqual(regular, try stack.matchVariant(.{ .family = family, .italic = true }, &.{ .synthesis = oblique_only }));
    try testing.expectEqual(italic, try stack.matchVariant(.{ .family = family, .italic = true }, &.{ .synthesis = oblique_only, .oblique = 14 }));

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    var bitmap: std.ArrayList(u8) = .empty;
    defer bitmap.deinit(gpa);
    var advances: [3]f32 = undefined;
    var widths: [3]u16 = undefined;
    for (&advances, &widths, [_]FontId{ regular, bold, italic }) |*advance, *width, font| {
        glyphs.clearRetainingCapacity();
        try stack.shape(gpa, "l", font, 32, .left_to_right, &glyphs);
        advance.* = glyphs.items[0].advance;
        bitmap.clearRetainingCapacity();
        width.* = (try stack.rasterize(gpa, .{ .font = glyphs.items[0].font, .glyph = glyphs.items[0].glyph, .size = text.GlyphKey.sizeFromPixels(32), .subpixel_x = 0 }, &bitmap)).width;
    }
    try testing.expectEqual(advances[0], advances[1]);
    try testing.expect(widths[1] > widths[0]);
    try testing.expectEqual(advances[0], advances[2]);
    try testing.expect(widths[2] >= widths[0] + 4);
}

test "a variant's features reach HarfBuzz, and letter spacing turns off ligatures" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    const font = try stack.matchFont(.{ .family = .named("Roboto") });

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    const Case = struct { line: []const u8, options: text.ShapeOptions };
    const no_ligatures: text.Variant = .{ .features = .{ .common_ligatures = .off } };
    const liga: []const text.FeatureList.Entry = &.{.{ .setting = .{ .tag = "liga".*, .value = 1 } }};
    const forced: text.Variant = .{ .settings = .of(liga) };
    const small_caps: text.Variant = .{ .features = .{ .caps = .small_caps } };
    const oldstyle: text.Variant = .{ .features = .{ .figures = .oldstyle } };
    const cases = [_]struct { Case, usize }{
        // Roboto joins f and i into one glyph unless something stops it.
        .{ .{ .line = "fi", .options = .{} }, 1 },
        .{ .{ .line = "fi", .options = .{ .is_letter_spaced = true } }, 2 },
        .{ .{ .line = "fi", .options = .{ .variant = &no_ligatures } }, 2 },
        // A setting is an author's last word, over the spacing too.
        .{ .{ .line = "fi", .options = .{ .variant = &forced, .is_letter_spaced = true } }, 1 },
    };
    glyphs.clearRetainingCapacity();
    try stack.shapeWith(gpa, "fi", font, 16, .left_to_right, .{ .variant = &forced, .is_letter_spaced = true }, &glyphs);
    try testing.expectEqual(2, glyphs.items.len);
    try testing.expect(try stack.addFeatures(forced.settings, liga));
    try testing.expect(!try stack.addFeatures(forced.settings, liga));
    for (cases) |case| {
        glyphs.clearRetainingCapacity();
        try stack.shapeWith(gpa, case[0].line, font, 16, .left_to_right, case[0].options, &glyphs);
        try testing.expectEqual(case[1], glyphs.items.len);
    }
    // Small capitals and old-style figures are glyphs of their own.
    for ([_]struct { []const u8, *const text.Variant }{ .{ "a", &small_caps }, .{ "1", &oldstyle } }) |case| {
        glyphs.clearRetainingCapacity();
        try stack.shape(gpa, case[0], font, 16, .left_to_right, &glyphs);
        try stack.shapeWith(gpa, case[0], font, 16, .left_to_right, .{ .variant = case[1] }, &glyphs);
        try testing.expect(glyphs.items[0].glyph != glyphs.items[1].glyph);
    }
}

test "the names of font-variant-alternates take the values of the face's own family" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    const inter_font = try stack.matchFont(.{ .family = .named("Inter") });
    const roboto_font = try stack.matchFont(.{ .family = .named("Roboto") });

    // Inter's first style set opens the 4, 6 and 9, and its eleventh
    // character variant gives the a one storey.
    const entries: []const text.FeatureList.Entry = &.{
        .{ .alternate = .{ .kind = .styleset, .name = "open-digits" } },
        .{ .alternate = .{ .kind = .character_variant, .name = "single-a" } },
    };
    const variant: text.Variant = .{ .alternates = .of(entries) };
    try testing.expect(try stack.addFeatures(variant.alternates, entries));

    var plain: std.ArrayList(text.ShapedGlyph) = .empty;
    defer plain.deinit(gpa);
    var varied: std.ArrayList(text.ShapedGlyph) = .empty;
    defer varied.deinit(gpa);
    try stack.shape(gpa, "a6", inter_font, 16, .left_to_right, &plain);
    try stack.shapeWith(gpa, "a6", inter_font, 16, .left_to_right, .{ .variant = &variant }, &varied);
    try testing.expectEqual(plain.items[0].glyph, varied.items[0].glyph);
    try testing.expectEqual(plain.items[1].glyph, varied.items[1].glyph);

    try testing.expect(try stack.addFeatureValues(.{ .family = "inter", .kind = .styleset, .name = "open-digits", .values = &.{1} }));
    try testing.expect(try stack.addFeatureValues(.{ .family = "Inter", .kind = .character_variant, .name = "Single-A", .values = &.{11} }));
    try testing.expect(!try stack.addFeatureValues(.{ .family = "Inter", .kind = .styleset, .name = "open-digits", .values = &.{1} }));
    varied.clearRetainingCapacity();
    try stack.shapeWith(gpa, "a6", inter_font, 16, .left_to_right, .{ .variant = &variant }, &varied);
    try testing.expectEqual(plain.items[0].glyph, varied.items[0].glyph);
    try testing.expect(plain.items[1].glyph != varied.items[1].glyph);

    try testing.expect(try stack.addFeatureValues(.{ .family = "Inter", .kind = .character_variant, .name = "single-a", .values = &.{11} }));
    varied.clearRetainingCapacity();
    try stack.shapeWith(gpa, "a6", inter_font, 16, .left_to_right, .{ .variant = &variant }, &varied);
    try testing.expect(plain.items[0].glyph != varied.items[0].glyph);

    plain.clearRetainingCapacity();
    varied.clearRetainingCapacity();
    try stack.shape(gpa, "a6", roboto_font, 16, .left_to_right, &plain);
    try stack.shapeWith(gpa, "a6", roboto_font, 16, .left_to_right, .{ .variant = &variant }, &varied);
    try testing.expectEqual(plain.items[0].glyph, varied.items[0].glyph);
    try testing.expectEqual(plain.items[1].glyph, varied.items[1].glyph);
}

test "a variation selector or font-variant-emoji picks a face in color or not" {
    const gpa = testing.allocator;
    // U+263A, a smiling face, shows as text by default, and U+231B, an
    // hourglass, as emoji. Both have both presentations.
    try skipUnlessInstalled("\u{263A}\u{231B}");
    var stack: Text = try .init(gpa, testing.io, .{});
    defer stack.deinit();
    const font = try stack.matchFont(.{ .family = .sans });
    try skipUnlessBoth(&stack, font, "\u{263A}");
    try skipUnlessBoth(&stack, font, "\u{231B}");

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    const Case = struct { []const u8, text.Features.Emoji, bool };
    for ([_]Case{
        .{ "\u{263A}", .emoji, true },
        .{ "\u{263A}", .text, false },
        .{ "\u{263A}", .unicode, false },
        .{ "\u{231B}", .unicode, true },
        .{ "\u{231B}", .text, false },
        .{ "\u{263A}\u{FE0F}", .text, true },
        .{ "\u{231B}\u{FE0E}", .emoji, false },
        .{ "\u{263A}\u{FE0F}", .normal, true },
        .{ "\u{231B}\u{FE0E}", .normal, false },
    }) |case| {
        const variant: text.Variant = .{ .features = .{ .emoji = case[1] } };
        glyphs.clearRetainingCapacity();
        try stack.shapeWith(gpa, case[0], font, 16, .left_to_right, .{ .variant = &variant }, &glyphs);
        const drawn = stack.faces.items[@backingInt(stack.ownerOf(glyphs.items[0].font))];
        testing.expectEqual(case[2], drawn.raster.hasColor()) catch |err| {
            std.debug.print("{s} under {t}: drawn in {s}\n", .{ case[0], case[1], drawn.family });
            return err;
        };
    }
}

/// Skips a test unless the installed fonts that `font` falls back on have
/// `cluster` both in color and not.
fn skipUnlessBoth(stack: *Text, font: FontId, cluster: []const u8) !void {
    const preference = stack.faces.items[@backingInt(font)].preference.?;
    var has = [2]bool{ false, false };
    for (0..stack.preferences.items[preference].?.sorted.set.len()) |index| {
        const id = try stack.candidate(preference, index) orelse continue;
        const face = stack.faces.items[@backingInt(id)];
        if (hasEvery(face.font, cluster)) has[@intFromBool(face.raster.hasColor())] = true;
    }
    if (!has[0] or !has[1]) {
        std.debug.print("skipped: no installed font has {s} in {s}\n", .{ cluster, if (has[0]) "color" else "black" });
        return error.SkipZigTest;
    }
}

test "a line is cut where the script of its letters changes" {
    var stretches: std.ArrayList(Stretch) = .empty;
    defer stretches.deinit(testing.allocator);
    // Greek and Latin, Latin around Devanagari with a mark of its own, and
    // Japanese, which is never cut within itself.
    for ([_]struct { []const u8, []const []const u8 }{
        .{ "αβ fi", &.{ "αβ ", "fi" } },
        .{ "1. naïve हिन्दी, 2", &.{ "1. naïve ", "हिन्दी, 2" } },
        .{ "日本語のテキスト。", &.{"日本語のテキスト。"} },
        .{ "“ — ” 12", &.{"“ — ” 12"} },
        .{ "", &.{""} },
    }) |example| {
        const line, const expected = example;
        stretches.clearRetainingCapacity();
        try appendStretches(testing.allocator, line, 0, line.len, &stretches);
        try testing.expectEqual(expected.len, stretches.items.len);
        for (expected, stretches.items) |part, stretch| try testing.expectEqualStrings(part, line[stretch.start..stretch.end]);
    }
    try testing.expect(!Rare.of("plain").has_scripts);
    try testing.expect(!Rare.of("“naïve” — €5").has_scripts);
    try testing.expect(Rare.of("αβ fi").has_scripts);
}

test "small capitals that a face lacks are its capitals at 70 percent of the size" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{ .system_fonts = false });
    defer stack.deinit();
    // Inter has no feature for small capitals.
    const font = try stack.matchFont(.{ .family = .named("Inter") });
    var capitals: std.ArrayList(text.ShapedGlyph) = .empty;
    defer capitals.deinit(gpa);
    var plain: std.ArrayList(text.ShapedGlyph) = .empty;
    defer plain.deinit(gpa);
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, "AB1", font, 20, .left_to_right, &capitals);
    try stack.shape(gpa, "Ab1", font, 20, .left_to_right, &plain);

    const Case = struct { text.Features.Caps, text.Synthesis, [3]u8 };
    // For each of A, b and 1: 70 where it is a capital at 70 percent, 100
    // where it is the capital, and 0 where it is as it was.
    for ([_]Case{
        .{ .small_caps, .{}, .{ 100, 70, 0 } },
        .{ .all_small_caps, .{}, .{ 70, 70, 0 } },
        .{ .petite_caps, .{}, .{ 100, 70, 0 } },
        .{ .all_petite_caps, .{}, .{ 70, 70, 0 } },
        .{ .unicase, .{}, .{ 70, 0, 0 } },
        .{ .all_small_caps, .{ .no_small_caps = true }, .{ 100, 0, 0 } },
    }) |case| {
        const variant: text.Variant = .{ .features = .{ .caps = case[0] }, .synthesis = case[1] };
        glyphs.clearRetainingCapacity();
        try stack.shapeWith(gpa, "Ab1", font, 20, .left_to_right, .{ .variant = &variant }, &glyphs);
        errdefer std.debug.print("under {t}\n", .{case[0]});
        try testing.expectEqual(3, glyphs.items.len);
        for (glyphs.items, capitals.items, plain.items, case[2]) |glyph, capital, was, expected| {
            const percent = stack.faces.items[@backingInt(glyph.font)].percent;
            if (expected == 0) {
                try testing.expectEqual(was.glyph, glyph.glyph);
                try testing.expectEqual(100, percent);
                continue;
            }
            try testing.expectEqual(capital.glyph, glyph.glyph);
            try testing.expectEqual(expected, percent);
            try testing.expectApproxEqAbs(capital.advance * @as(f32, @floatFromInt(expected)) / 100, glyph.advance, 0.1);
        }
    }

    // The two capitals of ß stand for the one letter.
    const small_caps: text.Variant = .{ .features = .{ .caps = .small_caps } };
    glyphs.clearRetainingCapacity();
    try stack.shapeWith(gpa, "a\u{DF}", font, 20, .left_to_right, .{ .variant = &small_caps }, &glyphs);
    try testing.expectEqual(3, glyphs.items.len);
    try testing.expectEqual(0, glyphs.items[0].cluster);
    try testing.expectEqual(1, glyphs.items[1].cluster);
    try testing.expectEqual(1, glyphs.items[2].cluster);
    try testing.expectEqual(glyphs.items[1].glyph, glyphs.items[2].glyph);

    // Those of \u{149}, an apostrophe and an N, take a byte more than it does.
    glyphs.clearRetainingCapacity();
    try stack.shapeWith(gpa, "\u{149}b", font, 20, .left_to_right, .{ .variant = &small_caps }, &glyphs);
    try testing.expectEqual(3, glyphs.items.len);
    for (glyphs.items, [_]u32{ 0, 0, 2 }) |glyph, cluster| {
        try testing.expectEqual(cluster, glyph.cluster);
        try testing.expectEqual(70, stack.faces.items[@backingInt(glyph.font)].percent);
    }
}

test "a face with small capitals of its own shows them, and petite capitals fall back on them" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    const font = try stack.matchFont(.{ .family = .named("Roboto") });
    var small: std.ArrayList(text.ShapedGlyph) = .empty;
    defer small.deinit(gpa);
    var petite: std.ArrayList(text.ShapedGlyph) = .empty;
    defer petite.deinit(gpa);
    // Roboto-Subset.ttf has `smcp` and no `pcap`.
    const small_caps: text.Variant = .{ .features = .{ .caps = .small_caps } };
    const petite_caps: text.Variant = .{ .features = .{ .caps = .petite_caps } };
    try stack.shapeWith(gpa, "ab", font, 16, .left_to_right, .{ .variant = &small_caps }, &small);
    try stack.shapeWith(gpa, "ab", font, 16, .left_to_right, .{ .variant = &petite_caps }, &petite);
    for (small.items, petite.items) |a, b| {
        try testing.expectEqual(a.glyph, b.glyph);
        try testing.expectEqual(font, b.font);
    }
}

test "a superscript or a subscript that a face lacks for any character of a run is made up for the run" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    // Roboto-Subset.ttf has a superscript and a subscript of 1 and of no
    // letter, and Inter has them of a and of 1.
    const roboto_font = try stack.matchFont(.{ .family = .named("Roboto") });
    const inter_font = try stack.matchFont(.{ .family = .named("Inter") });
    var plain: std.ArrayList(text.ShapedGlyph) = .empty;
    defer plain.deinit(gpa);
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);

    const Case = struct { FontId, []const u8, text.Features.Position, text.Synthesis, bool };
    for ([_]Case{
        .{ roboto_font, "1", .super, .{}, false },
        .{ roboto_font, "a1", .super, .{}, true },
        .{ roboto_font, "a1", .sub, .{}, true },
        .{ roboto_font, "a1", .super, .{ .no_position = true }, false },
        .{ inter_font, "a1", .super, .{}, false },
        .{ inter_font, "a1", .sub, .{}, false },
    }) |case| {
        const font, const line, const position, const synthesis, const is_made = case;
        const variant: text.Variant = .{ .features = .{ .position = position }, .synthesis = synthesis };
        plain.clearRetainingCapacity();
        glyphs.clearRetainingCapacity();
        try stack.shape(gpa, line, font, 16, .left_to_right, &plain);
        try stack.shapeWith(gpa, line, font, 16, .left_to_right, .{ .variant = &variant }, &glyphs);
        errdefer std.debug.print("{s} {t}\n", .{ line, position });
        try testing.expectEqual(plain.items.len, glyphs.items.len);
        // A made-up one is the plain glyph at 82 percent of 16 pixels,
        // 0.34em up or 0.2em down. The face's own is another glyph.
        const shift: f32 = if (position == .super) -0.34 * 16 else 0.2 * 16;
        for (plain.items, glyphs.items) |was, glyph| {
            const percent = stack.faces.items[@backingInt(glyph.font)].percent;
            if (is_made) {
                try testing.expectEqual(was.glyph, glyph.glyph);
                try testing.expectEqual(82, percent);
                try testing.expectApproxEqAbs(was.y + shift, glyph.y, 0.01);
            } else {
                try testing.expectEqual(100, percent);
                try testing.expectEqual(was.y, glyph.y);
            }
        }
        if (!is_made and synthesis.no_position == false) {
            for (plain.items, glyphs.items) |was, glyph| try testing.expect(was.glyph != glyph.glyph);
        }
    }
}

test "a list of features of any length reaches HarfBuzz" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    const font = try stack.matchFont(.{ .family = .named("Roboto") });
    var entries: [40]text.FeatureList.Entry = @splat(.{ .setting = .{ .tag = "kern".*, .value = 1 } });
    entries[39] = .{ .setting = .{ .tag = "liga".*, .value = 0 } };
    const variant: text.Variant = .{ .settings = .of(&entries) };
    try testing.expect(try stack.addFeatures(variant.settings, &entries));
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shapeWith(gpa, "fi", font, 16, .left_to_right, .{ .variant = &variant }, &glyphs);
    try testing.expectEqual(2, glyphs.items.len);
}

test "a weight of 800 draws Inter at 800, where lane paint-layers saw the regular face" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    const inter_face = stack.faces.items[@backingInt(stack.ownerOf(try stack.matchFont(.{ .family = .named("Inter"), .weight = .of(800) })))];
    try testing.expectEqual(800, inter_face.settings.weight);
    try testing.expect(!inter_face.settings.made.bold);
    // Roboto here has only a regular face, which takes a bold made up.
    const roboto_face = stack.faces.items[@backingInt(stack.ownerOf(try stack.matchFont(.{ .family = .named("Roboto"), .weight = .of(800) })))];
    try testing.expect(roboto_face.settings.made.bold);
}

test "a @font-face rule serves by its descriptors, from a file or the bundled Inter" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    try testing.expect(try stack.addFaceRule(.{ .family = "Face Test", .sources = &.{ .{ .local = "No Such Face" }, .{ .url = .{ .name = "Roboto-Subset.ttf" } } } }));
    try testing.expect(try stack.addFaceRule(.{ .family = "Face Test", .sources = &.{.{ .url = .{ .name = "InterVariable.ttf" } }}, .weight = .{ .bold, .bold } }));
    try testing.expect(!try stack.addFaceRule(.{ .family = "Face Test", .sources = &.{.{ .url = .{ .name = "InterVariable.ttf" } }}, .weight = .{ .bold, .bold } }));
    try testing.expectEqual(2, stack.rules.items.len);
    const family: text.Family = .named("Face Test");
    _ = try stack.addFamily(family, &.{.{ .name = "Face Test" }});

    const regular = try stack.matchFont(.{ .family = family });
    try testing.expectEqual(try stack.matchFont(.{ .family = .named("Roboto") }), stack.ownerOf(regular));
    try testing.expectEqualStrings("Face Test", stack.faces.items[@backingInt(regular)].family);
    const bold = try stack.matchFont(.{ .family = family, .weight = .bold });
    try testing.expectEqual(Face.Source{ .bundled = false }, stack.faces.items[@backingInt(bold)].source);
    try testing.expectEqual(700, stack.faces.items[@backingInt(bold)].settings.weight);
    try testing.expect(!stack.faces.items[@backingInt(bold)].settings.made.bold);
    try testing.expectEqual(bold, try stack.matchFont(.{ .family = family, .weight = .black }));
    try testing.expectEqual(try stack.matchFont(.{ .family = family }), try stack.matchFont(.{ .family = family, .weight = .light }));
}

test "a rule that leaves its weight and style to the font takes any value of a variable font's axes, and makes up none" {
    const axes: Axes = .{ .weight = .{ .min = 400, .default = 400, .max = 500 }, .slant = .{ .min = -10, .default = 0, .max = 0 } };
    const own = servesOfRule(.{ .family = "", .sources = &.{} });
    const said = servesOfRule(.{ .family = "", .sources = &.{}, .weight = .{ .regular, .regular }, .style = .normal });
    // Both are matched as `normal`.
    try testing.expect(select.isSame(own, said));
    const heavy: text.Font = .{ .weight = .black, .italic = true };
    try testing.expectEqual(Settings{ .weight = 500, .slant = -10 }, settingsFor(heavy, .{}, own, axes));
    try testing.expectEqual(Settings{ .weight = 400, .slant = 0, .made = .{ .bold = true, .slant = made_slant } }, settingsFor(heavy, .{}, said, axes));
    // An angle within the axis is the angle asked for, and an upright font
    // leaves the axis at 0.
    try testing.expectEqual(-5, settingsFor(.{ .italic = true }, .{ .oblique = 5 }, own, axes).slant.?);
    try testing.expectEqual(0, settingsFor(.{}, .{}, own, axes).slant.?);
    // The range of a rule holds the angle back.
    const ranged = servesOfRule(.{ .family = "", .sources = &.{}, .style = .{ .oblique = .{ 0, 8 } } });
    try testing.expectEqual(-8, settingsFor(.{ .italic = true }, .{}, ranged, axes).slant.?);
    // A font with an axis for its italic turns that one alone.
    const italic: Axes = .{ .slant = axes.slant, .italic = .{ .min = 0, .default = 0, .max = 1 } };
    try testing.expectEqual(Settings{ .slant = 0, .italic = 1 }, settingsFor(.{ .italic = true }, .{}, own, italic));
    // A static font is made bold and slanted, whatever its rule leaves open.
    try testing.expectEqual(Made{ .bold = true, .slant = made_slant }, settingsFor(heavy, .{}, own, .{}).made);
}

test "the width of a face stays within what its rule serves, for a text of normal width too" {
    const axes: Axes = .{ .width = .{ .min = 50, .default = 100, .max = 200 } };
    const narrow: select.Face = .{ .stretch = .{ 62.5, 75 } };
    try testing.expectEqual(75, settingsFor(.{}, .{}, narrow, axes).width);
    try testing.expectEqual(62.5, settingsFor(.{}, .{ .stretch = .ultra_condensed }, narrow, axes).width);
    try testing.expectEqual(0, settingsFor(.{}, .{}, .{ .stretch = .{ 50, 200 } }, axes).width);
}

test "font-variation-settings moves the axes of a face past its weight, over its rule's descriptor" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    const Of = struct {
        fn list(of: *Text, entries: []const text.FeatureList.Entry) !text.FeatureList {
            const made: text.FeatureList = .of(entries);
            _ = try of.addFeatures(made, entries);
            return made;
        }

        fn width(of: *Text, font: text.Font, variations: text.FeatureList) !f32 {
            return of.zeroAdvance(try of.matchVariant(font, &.{ .variations = variations }), 2048).?;
        }
    };
    const black = try Of.list(&stack, &.{.{ .variation = .{ .tag = "wght".*, .value = 900 } }});
    const past = try Of.list(&stack, &.{ .{ .variation = .{ .tag = "NONE".*, .value = 1 } }, .{ .variation = .{ .tag = "wght".*, .value = 2000 } } });
    const light = try Of.list(&stack, &.{ .{ .variation = .{ .tag = "wght".*, .value = 900 } }, .{ .variation = .{ .tag = "wght".*, .value = 300 } } });
    const none = try Of.list(&stack, &.{.{ .variation = .{ .tag = "NONE".*, .value = 1 } }});

    const url: text.FaceRule.Source = .{ .url = .{ .name = "InterVariable.ttf" } };
    _ = try stack.addFaceRule(.{ .family = "Rule", .sources = &.{url}, .variations = black });
    const inter_font: text.Font = .{ .family = .named("Inter") };
    const ruled: text.Font = .{ .family = .named("Rule") };
    _ = try stack.addFamily(ruled.family, &.{.{ .name = "Rule" }});
    const regular = try Of.width(&stack, inter_font, .none);
    const heaviest = try Of.width(&stack, .{ .family = inter_font.family, .weight = .black }, .none);
    try testing.expect(regular != heaviest);
    try testing.expectEqual(heaviest, try Of.width(&stack, inter_font, black));
    // A value past the axis is its end, and the last of two wins.
    try testing.expectEqual(heaviest, try Of.width(&stack, inter_font, past));
    try testing.expectEqual(try Of.width(&stack, .{ .family = inter_font.family, .weight = .light }, .none), try Of.width(&stack, inter_font, light));
    try testing.expectEqual(regular, try Of.width(&stack, inter_font, none));
    try testing.expectEqual(heaviest, try Of.width(&stack, ruled, .none));
    try testing.expectEqual(try Of.width(&stack, inter_font, light), try Of.width(&stack, ruled, light));
    // A font without the axis opens no second face.
    const plain: text.Font = .{ .family = .named("Roboto") };
    try testing.expectEqual(try stack.matchFont(plain), try stack.matchVariant(plain, &.{ .variations = black }));
}

test "size-adjust scales the glyphs and the metrics of a rule's face, and its overrides are shares of that size" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    const sources: []const text.FaceRule.Source = &.{.{ .url = .{ .name = "Roboto-Subset.ttf" } }};
    const Rules = struct {
        fn face(of: *Text, name: []const u8, rule: text.FaceRule) !FontId {
            try testing.expect(try of.addFaceRule(rule));
            try testing.expect(!try of.addFaceRule(rule));
            const family: text.Family = .named(name);
            _ = try of.addFamily(family, &.{.{ .name = name }});
            return of.matchFont(.{ .family = family });
        }
    };
    const plain = try Rules.face(&stack, "Plain", .{ .family = "Plain", .sources = sources });
    const half = try Rules.face(&stack, "Half", .{ .family = "Half", .sources = sources, .size_adjust = 0.5 });
    const over = try Rules.face(&stack, "Over", .{ .family = "Over", .sources = sources, .size_adjust = 0.5, .overrides = .{ .ascent = 1, .line_gap = 0.25 } });
    const nothing = try Rules.face(&stack, "Nothing", .{ .family = "Nothing", .sources = sources, .size_adjust = 0 });

    try testing.expectEqual(stack.metrics(plain, 100), stack.metrics(half, 200));
    try testing.expectEqual(stack.xHeight(plain, 100), stack.xHeight(half, 200));
    try testing.expectEqual(stack.capHeight(plain, 100), stack.capHeight(half, 200));
    try testing.expectEqual(stack.zeroAdvance(plain, 100), stack.zeroAdvance(half, 200));
    try testing.expectEqual(stack.decorationMetrics(plain, 100), stack.decorationMetrics(half, 200));
    // A metric the rule leaves is the font's.
    try testing.expectEqual(text.Metrics{ .ascent = 100, .descent = stack.metrics(plain, 100).descent, .line_gap = 25 }, stack.metrics(over, 200));

    var expected: std.ArrayList(text.ShapedGlyph) = .empty;
    defer expected.deinit(gpa);
    try stack.shape(gpa, "Hamburg", plain, 40, .left_to_right, &expected);
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, "Hamburg", half, 80, .left_to_right, &glyphs);
    for (expected.items, glyphs.items) |a, b| {
        try testing.expectEqual(a.x, b.x);
        try testing.expectEqual(a.advance, b.advance);
    }
    var pixels_of: [2]std.ArrayList(u8) = @splat(.empty);
    defer for (&pixels_of) |*list| list.deinit(gpa);
    const glyph = expected.items[0];
    const image = try stack.rasterize(gpa, .{ .font = glyph.font, .glyph = glyph.glyph, .size = 40 * 64, .subpixel_x = 0 }, &pixels_of[0]);
    try testing.expectEqual(image, try stack.rasterize(gpa, .{ .font = glyphs.items[0].font, .glyph = glyph.glyph, .size = 80 * 64, .subpixel_x = 0 }, &pixels_of[1]));
    try testing.expectEqualSlices(u8, pixels_of[0].items, pixels_of[1].items);
    try testing.expectEqual(0, stack.metrics(nothing, 100).ascent);
    try testing.expectEqual(0, stack.zeroAdvance(nothing, 100).?);
}

test "font-size-adjust brings a metric of every face of a list to its aspect, over the size-adjust of a rule" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    const sources: []const text.FaceRule.Source = &.{.{ .url = .{ .name = "Roboto-Subset.ttf" } }};
    _ = try stack.addFaceRule(.{ .family = "Twice", .sources = sources, .size_adjust = 2, .overrides = .{ .ascent = 1 } });
    _ = try stack.addFamily(.named("Twice"), &.{.{ .name = "Twice" }});
    _ = try stack.addFamily(.named("Roboto"), &.{.{ .name = "Roboto" }});
    for ([_]text.Font{ .{ .family = .named("Inter") }, .{ .family = .named("Roboto") }, .{ .family = .named("Twice") } }) |font| {
        const ex = try stack.matchVariant(font, &.{ .size_adjust = .of(.ex_height, 0.75) });
        try testing.expectApproxEqAbs(75, stack.xHeight(ex, 100), 0.001);
        const cap = try stack.matchVariant(font, &.{ .size_adjust = .of(.cap_height, 0.5) });
        try testing.expectApproxEqAbs(50, stack.capHeight(cap, 100).?, 0.001);
        const ch = try stack.matchVariant(font, &.{ .size_adjust = .of(.ch_width, 1) });
        try testing.expectApproxEqAbs(100, stack.zeroAdvance(ch, 100).?, 0.02);
        // A font with no "水" is taken to have one as wide as its size.
        const ic = try stack.matchVariant(font, &.{ .size_adjust = .of(.ic_width, 1) });
        const plain: text.Font = if (font.family == text.Family.named("Twice")) .{ .family = .named("Roboto") } else font;
        try testing.expectEqual(stack.xHeight(try stack.matchFont(plain), 100), stack.xHeight(ic, 100));
        const nothing = try stack.matchVariant(font, &.{ .size_adjust = .of(.ex_height, 0) });
        try testing.expectEqual(0, stack.zeroAdvance(nothing, 100).?);
    }
    // The rule's ascent is a share of the size that the aspect gives.
    const twice: text.Font = .{ .family = .named("Twice") };
    const share = stack.xHeight(try stack.matchFont(.{ .family = .named("Roboto") }), 1);
    const doubled = try stack.matchVariant(twice, &.{ .size_adjust = .of(.ex_height, 3 * share) });
    try testing.expectApproxEqAbs(300, stack.metrics(doubled, 100).ascent, 0.02);

    // A character the first family lacks comes from the next one, at the
    // size that brings the next one to the aspect.
    const list: []const text.Family.Entry = &.{ .{ .name = "Roboto" }, .{ .name = "Inter" } };
    _ = try stack.addFamily(.list(list), list);
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    const id = try stack.matchVariant(.{ .family = .list(list) }, &.{ .size_adjust = .of(.ex_height, 0.75) });
    try stack.shape(gpa, "x\u{2192}", id, 100, .left_to_right, &glyphs);
    try testing.expect(glyphs.items[0].font != glyphs.items[1].font);
    for (glyphs.items) |glyph| try testing.expectApproxEqAbs(75, stack.xHeight(glyph.font, 100), 0.001);
}

/// `file`, a font, with a `COLR` and a `CPAL` table, whose bytes the caller
/// owns: each of `glyphs`, in the order of their indices, is one layer of
/// itself in a color of a palette, by its index, and each palette of
/// `palettes` has as many colors, as red, green, blue and alpha, and the flags
/// of `marks`.
fn withPalettes(gpa: Allocator, file: []const u8, glyphs: []const [2]u16, palettes: []const [2][4]u8, marks: []const u32) ![]u8 {
    var made: std.Io.Writer.Allocating = .init(gpa);
    defer made.deinit();
    const w = &made.writer;
    const count = std.mem.readInt(u16, file[4..6], .big);
    const colr_len: u32 = @intCast(14 + 10 * glyphs.len);
    const cpal_len: u32 = @intCast(24 + 14 * palettes.len);
    const tables = 12 + 16 * (@as(u32, count) + 2);
    const pad = std.mem.alignForward(u32, colr_len, 4) - colr_len;
    const start = std.mem.alignForward(u32, tables + colr_len + pad + cpal_len, 4);
    try w.writeAll(file[0..4]);
    try w.writeInt(u16, count + 2, .big);
    try w.writeAll(file[6..12]);
    try w.writeAll("COLR");
    for ([_]u32{ 0, tables, colr_len }) |field| try w.writeInt(u32, field, .big);
    try w.writeAll("CPAL");
    for ([_]u32{ 0, tables + colr_len + pad, cpal_len }) |field| try w.writeInt(u32, field, .big);
    for (0..count) |at| {
        const record = file[12 + 16 * at ..][0..16];
        try w.writeAll(record[0..8]);
        try w.writeInt(u32, std.mem.readInt(u32, record[8..12], .big) + start, .big);
        try w.writeAll(record[12..16]);
    }

    for ([_]u16{ 0, @intCast(glyphs.len) }) |field| try w.writeInt(u16, field, .big);
    for ([_]u32{ 14, @intCast(14 + 6 * glyphs.len) }) |field| try w.writeInt(u32, field, .big);
    try w.writeInt(u16, @intCast(glyphs.len), .big);
    for (glyphs, 0..) |glyph, at| for ([_]u16{ glyph[0], @intCast(at), 1 }) |field| try w.writeInt(u16, field, .big);
    for (glyphs) |glyph| for (glyph) |field| try w.writeInt(u16, field, .big);
    try w.splatByteAll(0, pad);

    const colors: u32 = @intCast(24 + 2 * palettes.len);
    for ([_]u16{ 1, 2, @intCast(palettes.len), @intCast(2 * palettes.len) }) |field| try w.writeInt(u16, field, .big);
    try w.writeInt(u32, colors, .big);
    for (0..palettes.len) |at| try w.writeInt(u16, @intCast(2 * at), .big);
    for ([_]u32{ @intCast(colors + 8 * palettes.len), 0, 0 }) |field| try w.writeInt(u32, field, .big);
    for (palettes) |palette| for (palette) |color| try w.writeAll(&.{ color[2], color[1], color[0], color[3] });
    for (marks) |mark| try w.writeInt(u32, mark, .big);
    try w.splatByteAll(0, start - w.end);
    try w.writeAll(file);
    return made.toOwnedSlice();
}

/// The font of `file` with a table `BASE`, which puts the roman baseline 100 of
/// 2048 units over the zero of the glyphs, the hanging one 1400, the mathematical
/// one 800 and the edge of an ideograph 300 below it. The caller owns it.
fn withBaselines(gpa: Allocator, file: []const u8) ![]u8 {
    const base = "\x00\x01\x00\x00\x00\x08\x00\x00" ++
        // The list of the tags, and that of the scripts after it.
        "\x00\x04\x00\x16" ++ "\x00\x04hangideomathromn" ++ "\x00\x01DFLT\x00\x08" ++
        // The script, with the first of its values after it, and those.
        "\x00\x06\x00\x00\x00\x00" ++ "\x00\x03\x00\x04\x00\x0c\x00\x10\x00\x14\x00\x18" ++
        "\x00\x01\x05\x78" ++ "\x00\x01\xfe\xd4" ++ "\x00\x01\x03\x20" ++ "\x00\x01\x00\x64";
    var made: std.Io.Writer.Allocating = .init(gpa);
    defer made.deinit();
    const w = &made.writer;
    const count = std.mem.readInt(u16, file[4..6], .big);
    const tables = 12 + 16 * (@as(u32, count) + 1);
    const start = std.mem.alignForward(u32, tables + @as(u32, base.len), 4);
    try w.writeAll(file[0..4]);
    try w.writeInt(u16, count + 1, .big);
    try w.writeAll(file[6..12]);
    try w.writeAll("BASE");
    for ([_]u32{ 0, tables, @intCast(base.len) }) |field| try w.writeInt(u32, field, .big);
    for (0..count) |at| {
        const record = file[12 + 16 * at ..][0..16];
        try w.writeAll(record[0..8]);
        try w.writeInt(u32, std.mem.readInt(u32, record[8..12], .big) + start, .big);
        try w.writeAll(record[12..16]);
    }
    try w.writeAll(base);
    try w.splatByteAll(0, start - w.end);
    try w.writeAll(file);
    return made.toOwnedSlice();
}

test "the baselines of a face are those of its BASE table, and a letter of another face shares the dominant one (css-inline-3 §4.1, §A.2)" {
    const gpa = testing.allocator;
    const bytes = try withBaselines(gpa, roboto.bytes);
    defer gpa.free(bytes);
    var system: text.System(Text) = try .init(gpa, testing.io, .{ .stack = .{ .system_fonts = false, .files = &.{ roboto, .{ .name = "based.ttf", .bytes = bytes } } } });
    defer system.deinit(gpa);
    const stack = &system.stack;
    _ = try stack.addFamily(.named("Roboto"), &.{.{ .name = "Roboto" }});
    const plain = try stack.matchFont(.{ .family = .named("Roboto") });
    const worked = stack.baselines(plain, 512);
    try testing.expectEqual(0, worked.alphabetic);
    try testing.expectEqual(null, worked.ideographic);
    try testing.expect(worked.mathematical > 0 and worked.hanging > worked.mathematical and worked.hanging < 512);
    try testing.expect(!stack.raises_alphabetic);

    // The last rule draws "A", and the one before it "B".
    _ = try stack.addFaceRule(.{ .family = "Based", .sources = &.{.{ .url = .{ .name = "Roboto-Subset.ttf" } }}, .ranges = &.{ascii} });
    _ = try stack.addFaceRule(.{ .family = "Based", .sources = &.{.{ .url = .{ .name = "based.ttf" } }}, .ranges = &.{.{ .first = 'A', .last = 'A' }} });
    _ = try stack.addFamily(.named("Based"), &.{.{ .name = "Based" }});
    const font: text.Font = .{ .family = .named("Based") };
    var found: [2]text.FontId = undefined;
    for ([_]struct { text.Baseline, f32 }{
        .{ .auto, 0 },
        .{ .alphabetic, 25 },
        .{ .hanging, 350 - worked.hanging },
        .{ .mathematical, 200 - worked.mathematical },
    }) |case| {
        errdefer std.log.err("{t}", .{case[0]});
        const ref = try system.spacedItem(gpa, "AB", font, 512, &.{}, 0, &.{}, .{ .dominant_baseline = case[0] });
        const glyphs = system.lines.at(ref).glyphs;
        try testing.expectEqual(2, glyphs.len);
        for (glyphs, &found) |glyph, *face| face.* = glyph.font;
        // How far under the zero of "B" that of "A" is.
        try testing.expectApproxEqAbs(case[1], glyphs[0].y - glyphs[1].y, 1.0 / 32.0);
    }
    try testing.expect(stack.raises_alphabetic);
    const based = stack.baselines(found[0], 512);
    try testing.expectEqual(text.Baselines{ .alphabetic = 25, .mathematical = 200, .hanging = 350, .ideographic = .{ -75, 437 } }, based);
}

test "font-palette draws a color font in a palette of its own or of a sheet, and a glyph in the text's color as coverage" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    const plain = stack.faces.items[@backingInt(try stack.matchFont(.{ .family = .named("Roboto") }))].font;
    const letters = [_]u16{ @intCast(plain.glyph('H').?), @intCast(plain.glyph('a').?), @intCast(plain.glyph('x').?) };
    const red: [4]u8 = .{ 255, 0, 0, 255 };
    const green: [4]u8 = .{ 0, 255, 0, 255 };
    const blue: [4]u8 = .{ 0, 0, 255, 255 };
    const white: [4]u8 = @splat(255);
    // The second palette is for a dark background, and the third for a light.
    const bytes = try withPalettes(gpa, roboto.bytes, &.{ .{ letters[0], 0 }, .{ letters[1], 1 }, .{ letters[2], 0xffff } }, &.{ .{ red, green }, .{ blue, white }, .{ green, blue } }, &.{ 0, 2, 1 });
    defer gpa.free(bytes);
    try stack.addFile(.{ .name = "colors.ttf", .bytes = bytes });
    const families = [_][]const u8{ "Color", "Other" };
    for (families) |name| {
        _ = try stack.addFaceRule(.{ .family = name, .sources = &.{.{ .url = .{ .name = "colors.ttf" } }} });
        _ = try stack.addFamily(.named(name), &.{.{ .name = name }});
    }

    const Drawn = struct {
        fn colors(of: *Text, name: []const u8, palette: text.Palette, glyphs: [3]u16) ![2][4]u8 {
            const id = try of.matchVariant(.{ .family = .named(name) }, &.{ .palette = palette });
            var made: [2][4]u8 = undefined;
            for (&made, glyphs[0..2]) |*color, glyph| {
                var out: std.ArrayList(u8) = .empty;
                defer out.deinit(testing.allocator);
                const image = try of.rasterize(testing.allocator, .{ .font = id, .glyph = glyph, .size = 100 * 64, .subpixel_x = 0 }, &out);
                try testing.expectEqual(zui.scene.AtlasFormat.rgba8, image.format);
                color.* = for (0..out.items.len / 4) |at| {
                    const pixel = out.items[4 * at ..][0..4].*;
                    if (pixel[3] == 255) break pixel;
                } else return error.TestUnexpectedResult;
            }
            return made;
        }
    };
    const own: text.Palette = .named("--own");
    const mix: text.PaletteMix = .{ .method = .{ .space = .srgb }, .parts = &.{ .{ .palette = .normal, .percentage = 25 }, .{ .palette = own } } };
    try testing.expectEqual([2][4]u8{ red, green }, try Drawn.colors(&stack, "Color", .normal, letters));
    try testing.expectEqual([2][4]u8{ green, blue }, try Drawn.colors(&stack, "Color", .light, letters));
    try testing.expectEqual([2][4]u8{ blue, white }, try Drawn.colors(&stack, "Color", .dark, letters));
    // Nothing defines either yet, and then a palette shares the font's face.
    try testing.expectEqual([2][4]u8{ red, green }, try Drawn.colors(&stack, "Color", own, letters));
    try testing.expectEqual(try stack.matchFont(.{ .family = .named("Color") }), try stack.matchVariant(.{ .family = .named("Color") }, &.{ .palette = mix.palette() }));

    const palettes = [_]text.PaletteValues{
        .{ .palette = own, .family = "Color", .base = .{ .index = 2 } },
        .{ .palette = own, .family = "color", .base = .dark, .overrides = &.{ .{ .index = 1, .color = .rgb(0x000000) }, .{ .index = 1, .color = .rgb(0xff0000) }, .{ .index = 9, .color = .rgb(0) } } },
        .{ .palette = own, .family = "Other", .base = .{ .index = 7 }, .overrides = &.{.{ .index = 0, .color = .rgb(0xffffff) }} },
    };
    try testing.expect(try stack.setPalettes(&palettes));
    try testing.expect(!try stack.setPalettes(&palettes));
    try testing.expect(try stack.addPaletteMix(mix));
    try testing.expect(!try stack.addPaletteMix(mix));
    try testing.expectEqual([2][4]u8{ blue, red }, try Drawn.colors(&stack, "Color", own, letters));
    try testing.expectEqual([2][4]u8{ white, green }, try Drawn.colors(&stack, "Other", own, letters));
    try testing.expectEqual([2][4]u8{ .{ 64, 0, 191, 255 }, .{ 191, 64, 0, 255 } }, try Drawn.colors(&stack, "Color", mix.palette(), letters));
    try testing.expect(try stack.setPalettes(&.{}));
    try testing.expectEqual([2][4]u8{ red, green }, try Drawn.colors(&stack, "Color", own, letters));

    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    const id = try stack.matchVariant(.{ .family = .named("Color") }, &.{ .palette = .dark });
    const covered = try stack.rasterize(gpa, .{ .font = id, .glyph = letters[2], .size = 100 * 64, .subpixel_x = 0 }, &out);
    try testing.expectEqual(zui.scene.AtlasFormat.a8, covered.format);
    try testing.expectEqual(@as(usize, covered.width) * covered.height, out.items.len);
    try testing.expect(std.mem.findScalar(u8, out.items, 255) != null);
}

test "a file whose name table gives no family serves a @font-face rule, and no family of its own" {
    const gpa = testing.allocator;
    // HarfBuzz finds no name in a font whose table has another tag.
    const bytes = try gpa.dupe(u8, roboto.bytes);
    defer gpa.free(bytes);
    @memcpy(bytes[std.mem.find(u8, bytes, "name").?..][0..4], "none");
    var stack: Text = try .init(gpa, testing.io, .{ .system_fonts = false, .files = &.{.{ .name = "Nameless.ttf", .bytes = bytes }} });
    defer stack.deinit();
    try testing.expect(try stack.addFaceRule(.{ .family = "Named Here", .sources = &.{.{ .url = .{ .name = "Nameless.ttf" } }} }));
    const family: text.Family = .named("Named Here");
    _ = try stack.addFamily(family, &.{.{ .name = "Named Here" }});
    const id = try stack.matchFont(.{ .family = family });
    try testing.expectEqual(Face.Source{ .app = .{ .file = 0, .index = 0 } }, stack.faces.items[@backingInt(stack.ownerOf(id))].source);
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(gpa);
    try stack.familyNames(gpa, &names);
    for (names.items) |name| try testing.expect(name.len != 0);
}

test "the features of a @font-face rule shape its face, and each property of the text goes over them" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    const off: []const text.FeatureList.Entry = &.{.{ .setting = .{ .tag = "liga".*, .value = 0 } }};
    const on: []const text.FeatureList.Entry = &.{.{ .setting = .{ .tag = "liga".*, .value = 1 } }};
    const sources: []const text.FaceRule.Source = &.{.{ .url = .{ .name = "Roboto-Subset.ttf" } }};
    try testing.expect(try stack.addFeatures(.of(off), off));
    try testing.expect(try stack.addFeatures(.of(on), on));
    try testing.expect(try stack.addFaceRule(.{ .family = "Joined", .sources = sources }));
    try testing.expect(try stack.addFaceRule(.{ .family = "Apart", .sources = sources, .features = .of(off) }));
    try testing.expect(!try stack.addFaceRule(.{ .family = "Apart", .sources = sources, .features = .of(off) }));
    _ = try stack.addFamily(.named("Joined"), &.{.{ .name = "Joined" }});
    _ = try stack.addFamily(.named("Apart"), &.{.{ .name = "Apart" }});

    const joined = try stack.matchFont(.{ .family = .named("Joined") });
    const apart = try stack.matchFont(.{ .family = .named("Apart") });
    try testing.expect(joined != apart);
    try testing.expectEqual(stack.ownerOf(joined), stack.ownerOf(apart));
    try testing.expectEqual(apart, try stack.matchFont(.{ .family = .named("Apart") }));

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    const ligatures: text.Variant = .{ .features = .{ .common_ligatures = .on } };
    const forced: text.Variant = .{ .settings = .of(on) };
    const cases = [_]struct { text.FontId, text.ShapeOptions, usize }{
        // Roboto joins f and i into one glyph, and the descriptor of the
        // second rule parts them (css-fonts-4 §4.8).
        .{ joined, .{}, 1 },
        .{ apart, .{}, 2 },
        // `font-variant-ligatures` and `font-feature-settings` of the text
        // come later in the order of §7.2, and join them again.
        .{ apart, .{ .variant = &ligatures }, 1 },
        .{ apart, .{ .variant = &forced }, 1 },
    };
    for (cases) |case| {
        glyphs.clearRetainingCapacity();
        try stack.shapeWith(gpa, "fi", case[0], 16, .left_to_right, case[1], &glyphs);
        try testing.expectEqual(case[2], glyphs.items.len);
        try testing.expectEqual(stack.ownerOf(joined), glyphs.items[0].font);
    }

    const entries = [_]text.Family.Entry{ .{ .name = "Apart" }, .{ .name = "Inter" } };
    try testing.expect(try stack.addFamily(.list(&entries), &entries));
    glyphs.clearRetainingCapacity();
    try stack.shape(gpa, "fi@", try stack.matchFont(.{ .family = .list(&entries) }), 16, .left_to_right, &glyphs);
    try testing.expectEqual(3, glyphs.items.len);
}

test "two rules of one file each take the values that @font-feature-values gives their own family" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    const sources: []const text.FaceRule.Source = &.{.{ .url = .{ .name = "InterVariable.ttf" } }};
    try testing.expect(try stack.addFaceRule(.{ .family = "Open", .sources = sources }));
    try testing.expect(try stack.addFaceRule(.{ .family = "Shut", .sources = sources }));
    _ = try stack.addFamily(.named("Open"), &.{.{ .name = "Open" }});
    _ = try stack.addFamily(.named("Shut"), &.{.{ .name = "Shut" }});
    // Inter's first style set opens the 6, and only one family names it.
    const entries: []const text.FeatureList.Entry = &.{.{ .alternate = .{ .kind = .styleset, .name = "open-digits" } }};
    const variant: text.Variant = .{ .alternates = .of(entries) };
    try testing.expect(try stack.addFeatures(variant.alternates, entries));
    try testing.expect(try stack.addFeatureValues(.{ .family = "Open", .kind = .styleset, .name = "open-digits", .values = &.{1} }));

    const inter_font = try stack.matchFont(.{ .family = .named("Inter") });
    const open_font = try stack.matchFont(.{ .family = .named("Open") });
    const shut_font = try stack.matchFont(.{ .family = .named("Shut") });
    try testing.expectEqual(inter_font, stack.ownerOf(open_font));
    try testing.expectEqual(inter_font, stack.ownerOf(shut_font));
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    for ([_]text.FontId{ inter_font, shut_font, open_font }) |font| {
        try stack.shapeWith(gpa, "6", font, 16, .left_to_right, .{ .variant = &variant }, &glyphs);
    }
    try testing.expectEqual(glyphs.items[0].glyph, glyphs.items[1].glyph);
    try testing.expect(glyphs.items[0].glyph != glyphs.items[2].glyph);
}

test "a rule taken back offers no face until it is given again" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    const rule: text.FaceRule = .{ .family = "Gated", .sources = &.{.{ .url = .{ .name = "Roboto-Subset.ttf" } }} };
    const entries = [_]text.Family.Entry{ .{ .name = "Gated" }, .{ .name = "Inter" } };
    const family: text.Family = .list(&entries);
    _ = try stack.addFamily(family, &entries);
    const roboto_font = try stack.matchFont(.{ .family = .named("Roboto") });
    const inter_font = try stack.matchFont(.{ .family = .named("Inter") });

    try testing.expect(!try stack.withdrawFaceRule(rule));
    try testing.expect(try stack.addFaceRule(rule));
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    const with = try stack.matchFont(.{ .family = family });
    try stack.shape(gpa, "a", with, 16, .left_to_right, &glyphs);
    try testing.expectEqual(roboto_font, glyphs.items[0].font);

    try testing.expect(try stack.withdrawFaceRule(rule));
    try testing.expect(!try stack.withdrawFaceRule(rule));
    const without = try stack.matchFont(.{ .family = family });
    try testing.expect(with != without);
    try stack.shape(gpa, "a", without, 16, .left_to_right, &glyphs);
    try testing.expectEqual(inter_font, glyphs.items[1].font);

    const faces = stack.faces.items.len;
    try testing.expect(try stack.addFaceRule(rule));
    try testing.expect(!try stack.addFaceRule(rule));
    try testing.expectEqual(1, stack.rules.items.len);
    try testing.expectEqual(with, try stack.matchFont(.{ .family = family }));
    try testing.expectEqual(faces, stack.faces.items.len);
}

test "a file whose digest is not the one its integrity() names does not serve, and the next source does" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    // The sha256 of Roboto-Subset.ttf, and a value of the same length that
    // is not.
    const digest = "sha256-hQIhB6BWo55aIJbBhNIHYmxAlQgLFKyETH7okhgZ8M0=";
    const wrong = "sha256-AQIhB6BWo55aIJbBhNIHYmxAlQgLFKyETH7okhgZ8M0=";
    _ = try stack.addFaceRule(.{ .family = "Kept", .sources = &.{ .{ .url = .{ .name = "Roboto-Subset.ttf", .integrity = digest } }, .{ .url = .{ .name = "InterVariable.ttf" } } } });
    _ = try stack.addFaceRule(.{ .family = "Refused", .sources = &.{ .{ .url = .{ .name = "Roboto-Subset.ttf", .integrity = wrong } }, .{ .url = .{ .name = "InterVariable.ttf" } } } });
    _ = try stack.addFaceRule(.{ .family = "Bundled", .sources = &.{ .{ .url = .{ .name = "InterVariable.ttf", .integrity = wrong } }, .{ .url = .{ .name = "Roboto-Subset.ttf" } } } });
    // Two rules alike but for the metadata are two rules, of which a text
    // tries the later first, as css-fonts-4 §4.5 orders them.
    try testing.expect(try stack.addFaceRule(.{ .family = "Twice", .sources = &.{ .{ .url = .{ .name = "Roboto-Subset.ttf", .integrity = wrong } }, .{ .url = .{ .name = "InterVariable.ttf" } } } }));
    try testing.expect(try stack.addFaceRule(.{ .family = "Twice", .sources = &.{ .{ .url = .{ .name = "Roboto-Subset.ttf", .integrity = digest } }, .{ .url = .{ .name = "InterVariable.ttf" } } } }));
    try testing.expect(!try stack.addFaceRule(.{ .family = "Twice", .sources = &.{ .{ .url = .{ .name = "Roboto-Subset.ttf", .integrity = digest } }, .{ .url = .{ .name = "InterVariable.ttf" } } } }));
    inline for (.{ "Kept", "Refused", "Bundled", "Twice" }) |name| _ = try stack.addFamily(.named(name), &.{.{ .name = name }});

    const roboto_font = try stack.matchFont(.{ .family = .named("Roboto") });
    try testing.expectEqual(roboto_font, stack.ownerOf(try stack.matchFont(.{ .family = .named("Kept") })));
    try testing.expectEqual(roboto_font, stack.ownerOf(try stack.matchFont(.{ .family = .named("Twice") })));
    const refused = try stack.matchFont(.{ .family = .named("Refused") });
    try testing.expectEqual(Face.Source{ .bundled = false }, stack.faces.items[@backingInt(refused)].source);
    try testing.expectEqual(roboto_font, stack.ownerOf(try stack.matchFont(.{ .family = .named("Bundled") })));
}

/// Printable ASCII, which the cut of Roboto has but for `&` and `@`.
const ascii: Range = .{ .first = 0x20, .last = 0x7E };
const capital_letters: Range = .{ .first = 'A', .last = 'Z' };

/// A stack with the installed fonts off, Roboto handed over, and the
/// family Split of two rules: Inter for every character but the capitals,
/// declared first, and Roboto for the capitals.
fn splitStack(gpa: Allocator) !Text {
    var stack = try robotoStack(gpa);
    errdefer stack.deinit();
    _ = try stack.addFaceRule(.{ .family = "Split", .sources = &.{.{ .url = .{ .name = "InterVariable.ttf" } }}, .ranges = &.{ .{ .first = 0, .last = 'A' - 1 }, .{ .first = 'Z' + 1, .last = Range.max } } });
    _ = try stack.addFaceRule(.{ .family = "Split", .sources = &.{.{ .url = .{ .name = "Roboto-Subset.ttf" } }}, .ranges = &.{capital_letters} });
    _ = try stack.addFamily(.named("Split"), &.{.{ .name = "Split" }});
    return stack;
}

/// Whether the stack has opened a face of a file the app handed over.
fn hasOpenedFile(stack: *const Text) bool {
    for (stack.faces.items) |face| {
        if (face.source == .app) return true;
    }
    return false;
}

test "a family of two faces by unicode-range draws each character from the face whose range holds it" {
    const gpa = testing.allocator;
    var stack = try splitStack(gpa);
    defer stack.deinit();
    const split = try stack.matchFont(.{ .family = .named("Split") });
    const inter_face = try stack.matchFont(.{ .family = .named("Inter") });
    const roboto_face = try stack.matchFont(.{ .family = .named("Roboto") });

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, "aBC d", split, 16, .left_to_right, &glyphs);
    try testing.expectEqual(5, glyphs.items.len);
    for (glyphs.items, [_]FontId{ inter_face, roboto_face, roboto_face, inter_face, inter_face }) |glyph, face| {
        try testing.expectEqual(face, glyph.font);
        try testing.expect(glyph.glyph != 0);
    }
    try testing.expectEqualStrings("Inter", stack.familyOf(glyphs.items[0].font));
    try testing.expectEqualStrings("Roboto", stack.familyOf(glyphs.items[1].font));
    for (glyphs.items, 0..) |glyph, index| try testing.expectEqual(index, glyph.cluster);
    var alone: std.ArrayList(text.ShapedGlyph) = .empty;
    defer alone.deinit(gpa);
    try stack.shape(gpa, "BC", roboto_face, 16, .left_to_right, &alone);
    try testing.expectEqual(alone.items[0].glyph, glyphs.items[1].glyph);
    try testing.expectEqual(alone.items[1].advance, glyphs.items[2].advance);
    try testing.expectEqual(glyphs.items[1].x + glyphs.items[1].advance, glyphs.items[2].x);

    glyphs.clearRetainingCapacity();
    try stack.shape(gpa, "aBC", split, 16, .right_to_left, &glyphs);
    try testing.expectEqual(3, glyphs.items.len);
    try testing.expectEqual(roboto_face, glyphs.items[0].font);
    try testing.expectEqual(2, glyphs.items[0].cluster);
    try testing.expectEqual(inter_face, glyphs.items[2].font);

    stack.forgetMatches();
    try testing.expectEqual(split, try stack.matchFont(.{ .family = .named("Split") }));
}

test "the first available font is the first face whose range holds a space, and gives the list its metrics" {
    const gpa = testing.allocator;
    var stack = try splitStack(gpa);
    defer stack.deinit();
    // Roboto comes first for Split and has no space in its range, so
    // Inter's metrics are the list's.
    const split = try stack.matchFont(.{ .family = .named("Split") });
    const inter_face = try stack.matchFont(.{ .family = .named("Inter") });
    const roboto_face = try stack.matchFont(.{ .family = .named("Roboto") });
    try testing.expectEqual(inter_face, stack.ownerOf(split));
    try testing.expectEqual(stack.metrics(inter_face, 20), stack.metrics(split, 20));
    try testing.expectEqual(stack.zeroAdvance(inter_face, 20), stack.zeroAdvance(split, 20));
    try testing.expect(stack.zeroAdvance(roboto_face, 20).? != stack.zeroAdvance(split, 20).?);

    // A family whose one face has no space in its range, before Roboto:
    // Roboto is the first available font, though the family comes first.
    _ = try stack.addFaceRule(.{ .family = "Letter A", .sources = &.{.{ .url = .{ .name = "InterVariable.ttf" } }}, .ranges = &.{.{ .first = 'a', .last = 'a' }} });
    const entries = [_]text.Family.Entry{ .{ .name = "Letter A" }, .{ .name = "Roboto" }, .{ .generic = .mono } };
    _ = try stack.addFamily(.list(&entries), &entries);
    const list = try stack.matchFont(.{ .family = .list(&entries) });
    try testing.expectEqual(roboto_face, stack.ownerOf(list));
    try testing.expectEqual(stack.zeroAdvance(roboto_face, 20), stack.zeroAdvance(list, 20));
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, "ab", list, 16, .left_to_right, &glyphs);
    try testing.expectEqual(inter_face, glyphs.items[0].font);
    try testing.expectEqual(roboto_face, glyphs.items[1].font);

    _ = try stack.addFamily(.named("Letter A"), &.{.{ .name = "Letter A" }});
    const lone = try stack.matchFont(.{ .family = .named("Letter A") });
    try testing.expectEqual(try stack.matchFont(.{ .family = .sans }), stack.ownerOf(lone));
}

test "1ch measures the face that draws the 0 where the first available font's range leaves it out (css-values-4 §ch)" {
    const gpa = testing.allocator;
    var system: text.System(Text) = try .init(gpa, testing.io, .{ .stack = .{ .system_fonts = false, .files = &.{roboto} } });
    defer system.deinit(gpa);
    const stack = &system.stack;
    _ = try stack.addFamily(.named("Roboto"), &.{.{ .name = "Roboto" }});
    _ = try stack.addFaceRule(.{ .family = "Digitless", .sources = &.{.{ .url = .{ .name = "InterVariable.ttf" } }}, .ranges = &.{ .{ .first = 0, .last = '0' - 1 }, .{ .first = '9' + 1, .last = Range.max } } });
    const entries = [_]text.Family.Entry{ .{ .name = "Digitless" }, .{ .name = "Roboto" }, .{ .generic = .mono } };
    _ = try stack.addFamily(.list(&entries), &entries);
    const list: text.Font = .{ .family = .list(&entries) };
    const roboto_face = try stack.matchFont(.{ .family = .named("Roboto") });
    try testing.expectEqual(null, stack.zeroAdvance(try stack.matchFont(list), 20));
    try testing.expectApproxEqAbs(stack.zeroAdvance(roboto_face, 20).?, try system.zeroAdvance(gpa, try system.matchFont(gpa, list), 20), 1.0 / 64.0);

    try testing.expect(stack.isListed(try stack.matchFont(list), roboto_face));

    // No face of this list has a 0, so 1ch is half the size, or the size where a
    // 0 would stand upright.
    _ = try stack.addFamily(.named("Digitless"), &.{.{ .name = "Digitless" }});
    const digitless = try system.matchFont(gpa, .{ .family = .named("Digitless") });
    try testing.expect(!stack.isListed(digitless, roboto_face));
    try testing.expectEqual(10, try system.zeroAdvance(gpa, digitless, 20));
    try testing.expectEqual(20, try system.uprightZeroAdvance(gpa, digitless, 20));
}

test "where the ranges of a family's faces overlap, the last declared draws" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    const a_to_m: Range = .{ .first = 'A', .last = 'M' };
    _ = try stack.addFaceRule(.{ .family = "Roboto Last", .sources = &.{.{ .url = .{ .name = "InterVariable.ttf" } }}, .ranges = &.{ascii} });
    _ = try stack.addFaceRule(.{ .family = "Roboto Last", .sources = &.{.{ .url = .{ .name = "Roboto-Subset.ttf" } }}, .ranges = &.{a_to_m} });
    _ = try stack.addFaceRule(.{ .family = "Inter Last", .sources = &.{.{ .url = .{ .name = "Roboto-Subset.ttf" } }}, .ranges = &.{a_to_m} });
    _ = try stack.addFaceRule(.{ .family = "Inter Last", .sources = &.{.{ .url = .{ .name = "InterVariable.ttf" } }}, .ranges = &.{ascii} });
    inline for (.{ "Roboto Last", "Inter Last" }) |name| _ = try stack.addFamily(.named(name), &.{.{ .name = name }});
    const inter_face = try stack.matchFont(.{ .family = .named("Inter") });
    const roboto_face = try stack.matchFont(.{ .family = .named("Roboto") });

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, "AZ", try stack.matchFont(.{ .family = .named("Roboto Last") }), 16, .left_to_right, &glyphs);
    try testing.expectEqual(roboto_face, glyphs.items[0].font);
    try testing.expectEqual(inter_face, glyphs.items[1].font);
    glyphs.clearRetainingCapacity();
    try stack.shape(gpa, "AZ", try stack.matchFont(.{ .family = .named("Inter Last") }), 16, .left_to_right, &glyphs);
    try testing.expectEqual(inter_face, glyphs.items[0].font);
    try testing.expectEqual(inter_face, glyphs.items[1].font);
    try testing.expectEqual(roboto_face, stack.ownerOf(roboto_face));
}

test "a character outside every range of a family takes the next family, though the family's file has it" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    _ = try stack.addFaceRule(.{ .family = "Caps", .sources = &.{.{ .url = .{ .name = "Roboto-Subset.ttf" } }}, .ranges = &.{capital_letters} });
    // A face of the family at another weight lends it nothing, as the
    // faces of one composite share their descriptors (css-fonts-4 §5.2).
    _ = try stack.addFaceRule(.{ .family = "Caps", .sources = &.{.{ .url = .{ .name = "Roboto-Subset.ttf" } }}, .weight = .{ .bold, .bold }, .ranges = &.{.{ .first = 'b', .last = 'b' }} });
    const entries = [_]text.Family.Entry{ .{ .name = "Caps" }, .{ .name = "Inter" } };
    _ = try stack.addFamily(.list(&entries), &entries);
    const list = try stack.matchFont(.{ .family = .list(&entries) });
    const inter_face = try stack.matchFont(.{ .family = .named("Inter") });
    const roboto_face = try stack.matchFont(.{ .family = .named("Roboto") });

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, "Ab&", list, 16, .left_to_right, &glyphs);
    try testing.expectEqual(3, glyphs.items.len);
    try testing.expectEqual(roboto_face, glyphs.items[0].font);
    try testing.expectEqual(inter_face, glyphs.items[1].font);
    try testing.expectEqual(inter_face, glyphs.items[2].font);
    for (glyphs.items) |glyph| try testing.expect(glyph.glyph != 0);
}

test "a cluster stays in one face: a base whose mark its face's range leaves out takes the next face whole" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    // Inter in italics for ASCII alone, then upright Inter, which has the
    // combining acute accent too.
    _ = try stack.addFaceRule(.{ .family = "Plain", .sources = &.{.{ .url = .{ .name = "InterVariable-Italic.ttf" } }}, .ranges = &.{ascii} });
    const entries = [_]text.Family.Entry{ .{ .name = "Plain" }, .{ .name = "Inter" } };
    _ = try stack.addFamily(.list(&entries), &entries);
    const list = try stack.matchFont(.{ .family = .list(&entries) });
    const upright = try stack.matchFont(.{ .family = .named("Inter") });
    const slanted = stack.ownerOf(list);
    try testing.expectEqual(Face.Source{ .bundled = true }, stack.faces.items[@backingInt(slanted)].source);

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, "ee\u{301}e", list, 16, .left_to_right, &glyphs);
    try testing.expectEqual(slanted, glyphs.items[0].font);
    try testing.expectEqual(slanted, glyphs.items[glyphs.items.len - 1].font);
    var accented: usize = 0;
    for (glyphs.items) |glyph| {
        if (glyph.cluster != 1) continue;
        try testing.expectEqual(upright, glyph.font);
        try testing.expect(glyph.glyph != 0);
        accented += 1;
    }
    try testing.expect(accented != 0);
}

test "a character its only face has outside its range draws the missing glyph" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    _ = try stack.addFaceRule(.{ .family = "To A", .sources = &.{.{ .url = .{ .name = "Roboto-Subset.ttf" } }}, .ranges = &.{.{ .first = ' ', .last = 'A' }} });
    _ = try stack.addFamily(.named("To A"), &.{.{ .name = "To A" }});
    const face = try stack.matchFont(.{ .family = .named("To A") });
    const roboto_face = try stack.matchFont(.{ .family = .named("Roboto") });
    try testing.expectEqual(roboto_face, stack.ownerOf(face));

    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, "AB", face, 16, .left_to_right, &glyphs);
    try testing.expectEqual(2, glyphs.items.len);
    try testing.expect(glyphs.items[0].glyph != 0);
    try testing.expectEqual(0, glyphs.items[1].glyph);
    try testing.expectEqual(roboto_face, glyphs.items[1].font);
    try testing.expectEqual(1, glyphs.items[1].cluster);
    try testing.expect(glyphs.items[1].advance > 0);
    try testing.expectEqual(glyphs.items[0].x + glyphs.items[0].advance, glyphs.items[1].x);
}

test "a face whose range no text touches is never opened" {
    const gpa = testing.allocator;
    var stack = try splitStack(gpa);
    defer stack.deinit();
    const split = try stack.matchFont(.{ .family = .named("Split") });
    _ = stack.metrics(split, 16);
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, "no capital, 123 & more", split, 16, .left_to_right, &glyphs);
    for (glyphs.items) |glyph| try testing.expect(glyph.glyph != 0);
    try testing.expect(!hasOpenedFile(&stack));
    try stack.shape(gpa, "A", split, 16, .left_to_right, &glyphs);
    try testing.expect(hasOpenedFile(&stack));
}

test "the same ranges written another way are the same rule" {
    var stack = try robotoStack(testing.allocator);
    defer stack.deinit();
    const source: []const text.FaceRule.Source = &.{.{ .url = .{ .name = "Roboto-Subset.ttf" } }};
    try testing.expect(try stack.addFaceRule(.{ .family = "Again", .sources = source, .ranges = &.{ .{ .first = 'A', .last = 'M' }, .{ .first = 'N', .last = 'Z' } } }));
    try testing.expect(!try stack.addFaceRule(.{ .family = "Again", .sources = source, .ranges = &.{capital_letters} }));
    try testing.expect(!try stack.addFaceRule(.{ .family = "Again", .sources = source, .ranges = &.{ .{ .first = 'L', .last = 'Z' }, .{ .first = 'A', .last = 'P' } } }));
    try testing.expect(try stack.addFaceRule(.{ .family = "Again", .sources = source, .ranges = &.{.{ .first = 'A', .last = 'Y' }} }));
    try testing.expect(try stack.addFaceRule(.{ .family = "Again", .sources = source }));
    try testing.expect(!try stack.addFaceRule(.{ .family = "Again", .sources = source, .ranges = &.{.{ .first = 0, .last = Range.max }} }));
}

test "warm requests for a family of faces by unicode-range allocate nothing" {
    var counting: testing.FailingAllocator = .init(testing.allocator, .{});
    const gpa = counting.allocator();
    var stack = try splitStack(gpa);
    defer stack.deinit();
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    var bitmap: std.ArrayList(u8) = .empty;
    defer bitmap.deinit(gpa);

    var allocations: [2]usize = undefined;
    var bytes: [2]usize = undefined;
    for (&allocations, &bytes) |*allocation_count, *byte_count| {
        glyphs.clearRetainingCapacity();
        const font = try stack.matchFont(.{ .family = .named("Split") });
        _ = stack.metrics(font, 16);
        try stack.shape(gpa, "Each Word Has A Capital, e\u{301}", font, 16, .left_to_right, &glyphs);
        for (glyphs.items) |glyph| {
            bitmap.clearRetainingCapacity();
            _ = try stack.rasterize(gpa, .{ .font = glyph.font, .glyph = glyph.glyph, .size = text.GlyphKey.sizeFromPixels(16), .subpixel_x = 1 }, &bitmap);
        }
        allocation_count.* = counting.allocations;
        byte_count.* = counting.allocated_bytes;
    }
    try testing.expect(allocations[0] > 0);
    try testing.expectEqual(allocations[0], allocations[1]);
    try testing.expectEqual(bytes[0], bytes[1]);
}

test "a private character that no family of the list has takes no installed font" {
    // The arrow of the prompts that Powerline draws.
    const arrow = "\u{E0B0}";
    try skipUnlessInstalled(arrow);
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{ .files = &.{roboto} });
    defer stack.deinit();
    const font = try stack.matchFont(.{ .family = .named("Roboto") });
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, arrow, font, 16, .left_to_right, &glyphs);
    try testing.expectEqual(1, glyphs.items.len);
    try testing.expectEqual(0, glyphs.items[0].glyph);
    try testing.expectEqual(font, glyphs.items[0].font);
}

test "a text of several scripts and emoji takes each cluster whole from one face" {
    try skipUnlessInstalled("\u{1F469}\u{1F4BB}\u{4E2D}");
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{ .files = &.{roboto} });
    defer stack.deinit();
    _ = try stack.addFaceRule(.{ .family = "Chat", .sources = &.{.{ .url = .{ .name = "Roboto-Subset.ttf" } }}, .ranges = &.{ascii} });
    const entries = [_]text.Family.Entry{ .{ .name = "Chat" }, .{ .generic = .sans } };
    _ = try stack.addFamily(.list(&entries), &entries);
    const chat = try stack.matchFont(.{ .family = .list(&entries) });
    const roboto_face = stack.ownerOf(chat);

    // A woman, a joiner and a computer, a flag of two regional indicators,
    // a hand with a skin tone, and a heart with the emoji selector.
    const line = "ok \u{1F469}\u{200D}\u{1F4BB} \u{1F1E9}\u{1F1EA} \u{1F44B}\u{1F3FD} \u{2764}\u{FE0F} \u{4E2D}";
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, line, chat, 16, .left_to_right, &glyphs);
    var last_cluster: ?u32 = null;
    var last_font: FontId = roboto_face;
    for (glyphs.items) |glyph| {
        try testing.expect(glyph.glyph != 0);
        try testing.expectEqual(line[glyph.cluster] < 0x80, glyph.font == roboto_face);
        if (last_cluster == glyph.cluster) try testing.expectEqual(last_font, glyph.font);
        last_cluster = glyph.cluster;
        last_font = glyph.font;
    }
    inline for (.{ "\u{1F469}", "\u{1F1E9}", "\u{1F44B}", "\u{2764}" }) |start| {
        const at = std.mem.find(u8, line, start).?;
        var count: usize = 0;
        for (glyphs.items) |glyph| {
            if (glyph.cluster != at) continue;
            count += 1;
            try testing.expect(stack.faces.items[@backingInt(glyph.font)].raster.hasColor());
        }
        try testing.expectEqual(1, count);
    }
}

test "an installed family serves 501 with its bold face and 500 with its regular one, as css-fonts-4 5.2 orders the weights" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{});
    defer stack.deinit();
    const regular = try stack.matchFont(.{ .family = .serif });
    const bold = try stack.matchFont(.{ .family = .serif, .weight = .bold });
    // The serif family must be installed, with a bold face of its own:
    // not a variable font, whose instances serve each weight, and not a
    // regular face made bold.
    const regular_face = stack.faces.items[@backingInt(regular)];
    const bold_face = stack.faces.items[@backingInt(bold)];
    if (regular_face.source != .file or bold_face.source != .file or regular_face.settings.weight != 0 or bold_face.settings.made.bold or std.meta.eql(regular_face.source, bold_face.source)) {
        std.debug.print("skipped: the installed serif family has no bold face of its own\n", .{});
        return error.SkipZigTest;
    }
    // Fontconfig's nearest weight to 501 is the regular face.
    try testing.expectEqual(bold, try stack.matchFont(.{ .family = .serif, .weight = .of(501) }));
    try testing.expectEqual(bold, try stack.matchFont(.{ .family = .serif, .weight = .of(600) }));
    try testing.expectEqual(regular, try stack.matchFont(.{ .family = .serif, .weight = .of(500) }));
    try testing.expectEqual(regular, try stack.matchFont(.{ .family = .serif, .weight = .of(399) }));
}

test "an oblique request takes a family's oblique face before its italic one" {
    const gpa = testing.allocator;
    var stack = try robotoStack(gpa);
    defer stack.deinit();
    // The italic rule comes first, so a request that told the two styles
    // apart only by a slant would take it.
    _ = try stack.addFaceRule(.{ .family = "Slant", .sources = &.{.{ .url = .{ .name = "InterVariable-Italic.ttf" } }}, .style = .italic });
    _ = try stack.addFaceRule(.{ .family = "Slant", .sources = &.{.{ .url = .{ .name = "Roboto-Subset.ttf" } }}, .style = .{ .oblique = .{ 10, 16 } } });
    _ = try stack.addFaceRule(.{ .family = "Slant", .sources = &.{.{ .url = .{ .name = "InterVariable.ttf" } }} });
    const family: text.Family = .named("Slant");
    _ = try stack.addFamily(family, &.{.{ .name = "Slant" }});

    const roboto_face = try stack.matchFont(.{ .family = .named("Roboto") });
    const oblique = try stack.matchVariant(.{ .family = family, .italic = true }, &.{ .oblique = 12 });
    try testing.expectEqual(Face.Source{ .app = .{ .file = 0, .index = 0 } }, stack.faces.items[@backingInt(oblique)].source);
    try testing.expectEqual(0, stack.faces.items[@backingInt(oblique)].settings.made.slant);
    try testing.expectEqual(roboto_face, stack.ownerOf(oblique));
    const italic = try stack.matchFont(.{ .family = family, .italic = true });
    try testing.expectEqual(Face.Source{ .bundled = true }, stack.faces.items[@backingInt(italic)].source);
    const upright = try stack.matchFont(.{ .family = family });
    try testing.expectEqual(Face.Source{ .bundled = false }, stack.faces.items[@backingInt(upright)].source);
}

test "a family of files falls back on the installed fonts for a character no file has" {
    try skipUnlessInstalled("@");
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{ .files = &.{roboto} });
    defer stack.deinit();
    _ = try stack.addFamily(.named("Roboto"), &.{.{ .name = "Roboto" }});
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    // The cut of Roboto has no `@`, which the system's fallback of
    // css-fonts-4 §5 finds among the installed fonts.
    try stack.shape(gpa, "a@", try stack.matchFont(.{ .family = .named("Roboto") }), 16, .left_to_right, &glyphs);
    try testing.expectEqual(2, glyphs.items.len);
    try testing.expect(glyphs.items[1].glyph != 0);
    try testing.expect(glyphs.items[1].font != glyphs.items[0].font);
    try testing.expectEqual(stack.ownerOf(glyphs.items[0].font), stack.ownerOf(try stack.matchFont(.{ .family = .named("Roboto") })));
}

test "the families a font may name are Inter's, the files' and the installed ones" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{ .files = &.{roboto} });
    defer stack.deinit();
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(gpa);
    try stack.familyNames(gpa, &names);
    try testing.expectEqualStrings("Inter", names.items[0]);
    try testing.expectEqualStrings("Roboto", names.items[1]);
}

test "a font handed over in a WOFF or a WOFF2 serves as the font itself does" {
    const gpa = testing.allocator;
    var plain = try robotoStack(gpa);
    defer plain.deinit();
    var expected: std.ArrayList(text.ShapedGlyph) = .empty;
    defer expected.deinit(gpa);
    try plain.shape(gpa, "Wrapped fi", try plain.matchFont(.{ .family = .named("Roboto") }), 16, .left_to_right, &expected);

    const wrapped = [_]text.File{
        .{ .name = "Roboto-Subset.woff", .bytes = @embedFile("testdata/fonts/Roboto-Subset.woff") },
        .{ .name = "Roboto-Subset.woff2", .bytes = @embedFile("testdata/fonts/Roboto-Subset.woff2") },
    };
    for (wrapped) |file| {
        var stack: Text = try .init(gpa, testing.io, .{ .system_fonts = false });
        defer stack.deinit();
        stack.addFile(file) catch |err| switch (err) {
            error.OutOfMemory => return err,
            error.UnsupportedFont => {
                std.debug.print("skipped: FreeType does not unwrap {s}\n", .{file.name});
                return error.SkipZigTest;
            },
        };
        _ = try stack.addFamily(.named("Roboto"), &.{.{ .name = "Roboto" }});
        const face = try stack.matchFont(.{ .family = .named("Roboto") });
        try testing.expectEqual(Face.Source{ .app = .{ .file = 0, .index = 0 } }, stack.faces.items[@backingInt(face)].source);
        var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(file.bytes, &digest, .{});
        var encoded: [std.base64.standard.Encoder.calcSize(digest.len)]u8 = undefined;
        var integrity: [64]u8 = undefined;
        const metadata = try std.mem.print(&integrity, "sha256-{s}", .{std.base64.standard.Encoder.encode(&encoded, &digest)});
        _ = try stack.addFaceRule(.{ .family = "By Rule", .sources = &.{.{ .url = .{ .name = file.name, .integrity = metadata } }} });
        _ = try stack.addFamily(.named("By Rule"), &.{.{ .name = "By Rule" }});
        try testing.expectEqual(face, stack.ownerOf(try stack.matchFont(.{ .family = .named("By Rule") })));

        var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
        defer glyphs.deinit(gpa);
        try stack.shape(gpa, "Wrapped fi", face, 16, .left_to_right, &glyphs);
        try testing.expectEqual(expected.items.len, glyphs.items.len);
        for (expected.items, glyphs.items) |a, b| {
            try testing.expectEqual(a.glyph, b.glyph);
            try testing.expectEqual(a.advance, b.advance);
        }
        var bitmap: std.ArrayList(u8) = .empty;
        defer bitmap.deinit(gpa);
        const image = try stack.rasterize(gpa, .{ .font = face, .glyph = glyphs.items[0].glyph, .size = text.GlyphKey.sizeFromPixels(16), .subpixel_x = 0 }, &bitmap);
        try testing.expect(image.width > 0 and image.height > 0);
    }
    var stack: Text = try .init(gpa, testing.io, .{ .system_fonts = false });
    defer stack.deinit();
    try testing.expectError(error.UnsupportedFont, stack.addFile(.{ .name = "cut.woff", .bytes = "wOFF and no more" }));
}

test "a file in which HarfBuzz reads no face is refused" {
    var stack: Text = try .init(testing.allocator, testing.io, .{ .system_fonts = false });
    defer stack.deinit();
    try testing.expectError(error.UnsupportedFont, stack.addFile(.{ .name = "notes.txt", .bytes = "not a font" }));
}

fn lineWidth(glyphs: []const text.ShapedGlyph) f32 {
    var sum: f32 = 0;
    for (glyphs) |glyph| sum += glyph.advance;
    return sum;
}

/// Skips the test, and says why, unless some installed font has each
/// character of `line`, by Fontconfig's own record.
fn skipUnlessInstalled(line: []const u8) !void {
    var config: fontconfig.Config = try .init();
    defer config.deinit();
    var set = try config.sort(.{ .family = "sans-serif" });
    defer set.deinit();

    var code_points = (try std.unicode.Utf8View.init(line)).iterator();
    while (code_points.nextCodepoint()) |code_point| {
        const is_installed = for (0..set.len()) |index| {
            if (set.pattern(index).hasChar(code_point)) break true;
        } else false;
        if (!is_installed) {
            std.debug.print("skipped: no installed font has U+{X:0>4}\n", .{code_point});
            return error.SkipZigTest;
        }
    }
}

/// A picture that glyphs are drawn into the way a renderer draws them, so
/// that a test can see where the ink falls.
const Canvas = struct {
    width: usize,
    height: usize,
    /// Three bytes a pixel: red, green and blue, on white.
    rgb: []u8,

    const Ink = struct { left: usize, top: usize, right: usize, bottom: usize };

    fn init(gpa: Allocator, canvas_width: usize, canvas_height: usize) Allocator.Error!Canvas {
        const rgb = try gpa.alloc(u8, canvas_width * canvas_height * 3);
        @memset(rgb, 255);
        return .{ .width = canvas_width, .height = canvas_height, .rgb = rgb };
    }

    fn deinit(canvas: *Canvas, gpa: Allocator) void {
        gpa.free(canvas.rgb);
        canvas.* = undefined;
    }

    /// Draws shaped glyphs with the line's origin at `x` on `baseline`.
    fn draw(canvas: *Canvas, gpa: Allocator, stack: *Text, glyphs: []const text.ShapedGlyph, px: f32, x: f32, baseline: f32) !void {
        var bitmap: std.ArrayList(u8) = .empty;
        defer bitmap.deinit(gpa);
        for (glyphs) |glyph| {
            // A renderer snaps a glyph to a quarter of a pixel and asks for
            // the bitmap of that offset.
            const pen = x + glyph.x;
            const whole = @floor(pen);
            const quarter: u2 = @min(3, @as(u8, @floor((pen - whole) * 4)));
            bitmap.clearRetainingCapacity();
            const image = try stack.rasterize(gpa, .{
                .font = glyph.font,
                .glyph = glyph.glyph,
                .size = text.GlyphKey.sizeFromPixels(px),
                .subpixel_x = quarter,
            }, &bitmap);

            const left = @as(i32, @trunc(whole)) + image.bearing_x;
            const top = @as(i32, @round(baseline + glyph.y)) + image.bearing_y;
            for (0..image.height) |row| {
                for (0..image.width) |column| {
                    const index = (row * image.width) + column;
                    const rgba: [4]u8 = switch (image.format) {
                        .a8 => .{ 0, 0, 0, bitmap.items[index] },
                        .rgba8 => bitmap.items[index * 4 ..][0..4].*,
                    };
                    canvas.blend(left + @as(i32, @intCast(column)), top + @as(i32, @intCast(row)), rgba);
                }
            }
        }
    }

    /// Lays one texel, with its alpha multiplied in, over a pixel. A texel off
    /// the canvas is dropped.
    fn blend(canvas: *Canvas, x: i32, y: i32, rgba: [4]u8) void {
        if (x < 0 or y < 0 or x >= canvas.width or y >= canvas.height) return;
        const pixel = canvas.rgb[((@as(usize, @intCast(y)) * canvas.width) + @as(usize, @intCast(x))) * 3 ..][0..3];
        const alpha: u32 = rgba[3];
        for (pixel, rgba[0..3]) |*under, over| {
            under.* = @intCast(over + ((under.* * (255 - alpha)) + 127) / 255);
        }
    }

    /// The smallest rectangle that holds every pixel that is not white, or
    /// null when the canvas is blank.
    fn ink(canvas: Canvas) ?Ink {
        var bounds: ?Ink = null;
        for (0..canvas.height) |y| {
            for (0..canvas.width) |x| {
                const pixel = canvas.rgb[((y * canvas.width) + x) * 3 ..][0..3];
                if (std.mem.allEqual(u8, pixel, 255)) continue;
                const b = bounds orelse Ink{ .left = x, .top = y, .right = x, .bottom = y };
                bounds = .{ .left = @min(b.left, x), .top = @min(b.top, y), .right = @max(b.right, x), .bottom = @max(b.bottom, y) };
            }
        }
        return bounds;
    }

    /// Writes the canvas as a binary PPM.
    fn write(canvas: Canvas, io: std.Io, path: []const u8) !void {
        var header: [64]u8 = undefined;
        var file = try std.Io.Dir.cwd().createFile(io, path, .{});
        defer file.close(io);
        try file.writeStreamingAll(io, try std.mem.print(&header, "P6\n{d} {d}\n255\n", .{ canvas.width, canvas.height }));
        try file.writeStreamingAll(io, canvas.rgb);
    }
};

/// Noto Sans CJK JP cut to a few characters, with every region's forms of
/// Han behind `locl`, as `testdata/fonts/OFL.txt` says.
const cjk: text.File = .{ .name = "NotoSansCJK-Subset.otf", .bytes = @embedFile("testdata/fonts/NotoSansCJK-Subset.otf") };

/// The glyphs of 直, 骨 and 化 in `cjk`, which differ from one region to
/// another, as `hb-shape --language=<tag> NotoSansCJK-Subset.otf 直骨化`
/// prints them: the face's own forms are Japanese.
const cjk_forms = struct {
    const japanese = [3]u32{ 24, 29, 18 };
    const korean = [3]u32{ 24, 29, 37 };
    const simplified_chinese = [3]u32{ 25, 30, 19 };
    const traditional_chinese = [3]u32{ 25, 31, 20 };
    const hong_kong_chinese = [3]u32{ 26, 29, 18 };
};

/// The glyphs of `line` shaped in `font` with `variant`.
fn expectGlyphs(stack: *Text, font: FontId, line: []const u8, variant: text.Variant, expected: []const u32) !void {
    const gpa = testing.allocator;
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shapeWith(gpa, line, font, 16, .left_to_right, .{ .variant = &variant }, &glyphs);
    var found: [8]u32 = undefined;
    for (glyphs.items, 0..) |glyph, at| found[at] = glyph.glyph;
    try testing.expectEqualSlices(u32, expected, found[0..glyphs.items.len]);
}

test "a run's language reaches the shaper, whose locl picks its region's forms of Han" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{ .system_fonts = false, .files = &.{cjk}, .locale = .none });
    defer stack.deinit();
    const family: text.Family = .named("Noto Sans CJK JP");
    _ = try stack.addFamily(family, &.{.{ .name = "Noto Sans CJK JP" }});
    const font = try stack.matchFont(.{ .family = family });
    try expectGlyphs(&stack, font, "直骨化", .{ .language = .of("ja") }, &cjk_forms.japanese);
    try expectGlyphs(&stack, font, "直骨化", .{ .language = .of("ko-KR") }, &cjk_forms.korean);
    try expectGlyphs(&stack, font, "直骨化", .{ .language = .of("zh-Hans") }, &cjk_forms.simplified_chinese);
    try expectGlyphs(&stack, font, "直骨化", .{ .language = .of("zh-CN") }, &cjk_forms.simplified_chinese);
    try expectGlyphs(&stack, font, "直骨化", .{ .language = .of("zh-Hant") }, &cjk_forms.traditional_chinese);
    try expectGlyphs(&stack, font, "直骨化", .{ .language = .of("zh-TW") }, &cjk_forms.traditional_chinese);
    try expectGlyphs(&stack, font, "直骨化", .{ .language = .of("zh-HK") }, &cjk_forms.hong_kong_chinese);
}

test "an upright run stands by the font's vertical metrics and forms, as hb-shape places it" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{ .system_fonts = false, .files = &.{cjk}, .locale = .none });
    defer stack.deinit();
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);

    // `hb-shape --direction=ttb NotoSansCJK-Subset.otf 直骨。`, which gives the
    // full stop glyph 35 and not the 1 of a horizontal line.
    const family: text.Family = .named("Noto Sans CJK JP");
    _ = try stack.addFamily(family, &.{.{ .name = "Noto Sans CJK JP" }});
    const han = try stack.matchFont(.{ .family = family });
    // At a second size too, since HarfBuzz keeps an origin of the first.
    for ([_]f32{ 1, 0.25 }) |share| {
        glyphs.clearRetainingCapacity();
        try stack.shapeWith(gpa, "直骨。", han, 1000 * share, .left_to_right, .{ .is_upright = true }, &glyphs);
        const drop: f16 = @floatCast(880 * share);
        try testing.expectEqualSlices(text.ShapedGlyph, &.{
            .{ .glyph = 24, .font = han, .x = 0, .drop = drop, .y = 500 * share, .advance = 1000 * share, .cluster = 0 },
            .{ .glyph = 29, .font = han, .x = 1000 * share, .drop = drop, .y = 500 * share, .advance = 1000 * share, .cluster = 3 },
            .{ .glyph = 35, .font = han, .x = 2000 * share, .drop = drop, .y = 500 * share, .advance = 1000 * share, .cluster = 6 },
        }, glyphs.items);
    }
}

test "a narrowed glyph is as high as the plain one, at its share of the width" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{ .system_fonts = false });
    defer stack.deinit();
    const font = try stack.matchFont(.{});
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, "H", font, 64, .left_to_right, &glyphs);
    var texels: std.ArrayList(u8) = .empty;
    defer texels.deinit(gpa);
    const plain = try stack.rasterize(gpa, .{ .font = font, .glyph = glyphs.items[0].glyph, .size = 64 * 64, .subpixel_x = 0 }, &texels);
    texels.clearRetainingCapacity();
    const narrow = text.NarrowGlyph.of(glyphs.items[0].glyph, 0.5).?;
    const image = try stack.rasterize(gpa, .{ .font = font.narrowed(), .glyph = @bitCast(narrow), .size = 64 * 64, .subpixel_x = 0 }, &texels);
    try testing.expectEqual(plain.height, image.height);
    try testing.expectEqual(plain.bearing_y, image.bearing_y);
    try testing.expect(@abs(@as(i32, plain.width) - 2 * @as(i32, image.width)) <= 3);
    try testing.expectEqual(@as(usize, image.width) * image.height, texels.items.len);
}

test "a turned glyph is the horizontal one a quarter around its origin, at each quarter of a pixel" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{ .system_fonts = false });
    defer stack.deinit();
    const font = try stack.matchFont(.{});
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, "R", font, 16, .left_to_right, &glyphs);
    var flat: std.ArrayList(u8) = .empty;
    defer flat.deinit(gpa);
    var turned: std.ArrayList(u8) = .empty;
    defer turned.deinit(gpa);
    for ([_]text.GlyphKey{
        .{ .font = font.turned(.clockwise), .glyph = glyphs.items[0].glyph, .size = 16 * 64, .subpixel_x = 0 },
        .{ .font = font.turned(.clockwise), .glyph = glyphs.items[0].glyph, .size = 16 * 64, .subpixel_x = 3 },
        .{ .font = font.turned(.counterclockwise), .glyph = glyphs.items[0].glyph, .size = 16 * 64, .subpixel_x = 0 },
        .{ .font = font.turned(.counterclockwise), .glyph = glyphs.items[0].glyph, .size = 16 * 64, .subpixel_x = 1 },
    }) |key| {
        const is_clockwise = key.font.turn() == .clockwise;
        flat.clearRetainingCapacity();
        turned.clearRetainingCapacity();
        // A quarter down the screen is three along a line that runs up it, from
        // the pixel before.
        const along = if (is_clockwise) key.subpixel_x else (4 - @as(u3, key.subpixel_x)) % 4;
        const before = @intFromBool(!is_clockwise and key.subpixel_x != 0);
        const image = try stack.rasterize(gpa, .{ .font = font, .glyph = key.glyph, .size = key.size, .subpixel_x = @intCast(along) }, &flat);
        const other = try stack.rasterize(gpa, key, &turned);
        try testing.expectEqual(image.width, other.height);
        try testing.expectEqual(image.height, other.width);
        const left = @as(i32, image.bearing_x) - before;
        const top: i32 = image.bearing_y;
        try testing.expectEqual(if (is_clockwise) -top - image.height else top, other.bearing_x);
        try testing.expectEqual(if (is_clockwise) left else -left - image.width, other.bearing_y);
        for (0..image.height) |y| for (0..image.width) |x| {
            const at = if (is_clockwise) x * other.width + image.height - 1 - y else (image.width - 1 - x) * other.width + y;
            // The rasterizer cuts a curve at other points once it is turned.
            try testing.expectApproxEqAbs(@as(f32, @floatFromInt(flat.items[y * image.width + x])), @as(f32, @floatFromInt(turned.items[at])), 4);
        };
    }
}

test "font-language-override shapes in the language system it names, over the language" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{ .system_fonts = false, .files = &.{cjk}, .locale = .none });
    defer stack.deinit();
    const family: text.Family = .named("Noto Sans CJK JP");
    _ = try stack.addFamily(family, &.{.{ .name = "Noto Sans CJK JP" }});
    const font = try stack.matchFont(.{ .family = family });
    try expectGlyphs(&stack, font, "直骨化", .{ .language_override = text.LanguageSystem.of("KOR").? }, &cjk_forms.korean);
    try expectGlyphs(&stack, font, "直骨化", .{ .language = .of("ja"), .language_override = text.LanguageSystem.of("ZHT").? }, &cjk_forms.traditional_chinese);
    try expectGlyphs(&stack, font, "直骨化", .{ .language = .of("zh-Hant"), .language_override = text.LanguageSystem.of("ZHH").? }, &cjk_forms.hong_kong_chinese);
    try expectGlyphs(&stack, font, "直骨化", .{ .language = .of("zh-Hant"), .language_override = text.LanguageSystem.of("TRK").? }, &cjk_forms.japanese);
}

test "a face says the forms of Han it draws by the language of its name" {
    try testing.expectEqual(text.Language.Han.japanese, sfnt.hanForms(cjk.bytes, 0).?);
    try testing.expectEqual(null, sfnt.hanForms(inter.upright, 0));
    try testing.expectEqual(null, sfnt.hanForms("not a font", 0));
}

test "a language reaches Fontconfig in its own form" {
    var buffer: [fontconfig_language_len + 1]u8 = undefined;
    const cases = [_]struct { []const u8, ?[]const u8 }{
        .{ "ja-JP", "ja" },      .{ "ko", "ko" },
        .{ "zh", "zh-cn" },      .{ "zh-Hans-SG", "zh-cn" },
        .{ "zh-Hant", "zh-tw" }, .{ "yue", "zh-hk" },
        .{ "pt-BR", "pt-br" },   .{ "sr-Latn-RS", "sr-rs" },
        .{ "es-419", "es-419" }, .{ "en", "en" },
        .{ "", null },
    };
    for (cases) |case| {
        const written = fontconfigLanguage(.of(case[0]), &buffer);
        if (case[1]) |expected| {
            try testing.expectEqualStrings(expected, written.?);
        } else try testing.expectEqual(null, written);
    }
}

/// Whether the installed face `id` is one face of a collection, whose
/// faces may draw the forms of Han of several regions.
fn isOfCollection(stack: *const Text, id: FontId) bool {
    const face = stack.faces.items[@backingInt(stack.ownerOf(id))];
    return std.mem.startsWith(u8, face.blob.bytes(), "ttcf");
}

/// The forms of Han the face `id` draws by default.
fn formsOf(stack: *const Text, id: FontId) ?text.Language.Han {
    const face = stack.faces.items[@backingInt(stack.ownerOf(id))];
    return sfnt.hanForms(face.blob.bytes(), faceIndex(&face));
}

/// The languages of each region of Han, and the forms each asks for.
const region_languages = [_]struct { []const u8, text.Language.Han }{
    .{ "ja", .japanese },
    .{ "ko", .korean },
    .{ "zh-Hans", .simplified_chinese },
    .{ "zh-TW", .traditional_chinese },
    .{ "zh-HK", .hong_kong_chinese },
};

/// Whether an installed font has U+4E00, as the fallback of `sans-serif`
/// with no language finds one.
fn hasInstalledHan(stack: *Text) !bool {
    const gpa = testing.allocator;
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shape(gpa, "\u{4e00}", try stack.matchFont(.{ .family = .sans }), 16, .left_to_right, &glyphs);
    return glyphs.items[0].glyph != 0;
}

test "a generic family with a language draws its Han in a face of its region, and the rest as with no language" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{});
    defer stack.deinit();
    if (!try hasInstalledHan(&stack)) {
        std.debug.print("skipped: no installed font has U+4E00\n", .{});
        return error.SkipZigTest;
    }
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    const plain = try stack.matchFont(.{ .family = .sans });
    try stack.shapeWith(gpa, "A", plain, 16, .left_to_right, .{}, &glyphs);
    const latin = glyphs.items[0].font;
    for (region_languages) |case| {
        const variant: text.Variant = .{ .language = .of(case[0]) };
        const id = try stack.matchVariant(.{ .family = .sans }, &variant);
        try testing.expectEqual(stack.ownerOf(plain), stack.ownerOf(id));
        glyphs.clearRetainingCapacity();
        try stack.shapeWith(gpa, "A\u{4e00}", id, 16, .left_to_right, .{ .variant = &variant }, &glyphs);
        try testing.expectEqual(latin, glyphs.items[0].font);
        const han = glyphs.items[1].font;
        try testing.expect(glyphs.items[1].glyph != 0);
        if (!isOfCollection(&stack, han)) {
            std.debug.print("skipped: the installed font of Han is no collection of regions\n", .{});
            return error.SkipZigTest;
        }
        try testing.expectEqual(case[1], formsOf(&stack, han).?);
    }
}

test "a character the face lacks falls back to an installed face of the text's language, shaped in it" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{});
    defer stack.deinit();
    const font = try stack.matchFont(.{ .family = .named("Inter") });
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    const sorted = stack.preferences.items.len;
    try stack.shapeWith(gpa, "ש", font, 16, .left_to_right, .{}, &glyphs);
    try testing.expectEqual(sorted, stack.preferences.items.len);
    glyphs.clearRetainingCapacity();
    try stack.shapeWith(gpa, "骨", font, 16, .left_to_right, .{}, &glyphs);
    if (glyphs.items[0].glyph == 0) {
        std.debug.print("skipped: no installed font has U+9AA8\n", .{});
        return error.SkipZigTest;
    }
    var seen: [region_languages.len]u32 = undefined;
    for (region_languages, &seen) |case, *glyph| {
        const variant: text.Variant = .{ .language = .of(case[0]) };
        glyphs.clearRetainingCapacity();
        try stack.shapeWith(gpa, "骨", font, 16, .left_to_right, .{ .variant = &variant }, &glyphs);
        const drawn = glyphs.items[0].font;
        try testing.expect(stack.ownerOf(drawn) != stack.ownerOf(font));
        glyph.* = glyphs.items[0].glyph;
        if (!isOfCollection(&stack, drawn)) continue;
        try testing.expectEqual(case[1], formsOf(&stack, drawn).?);
    }
    // 骨 has a form of its own in Japanese, in Simplified Chinese and in
    // Traditional Chinese.
    try testing.expect(seen[0] != seen[2] and seen[2] != seen[3] and seen[0] != seen[3]);
}

test "a character outside CJK falls back as with no language, whatever the text's language" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{});
    defer stack.deinit();
    const font = try stack.matchFont(.{ .family = .named("Inter") });
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shapeWith(gpa, "ש", font, 16, .left_to_right, .{}, &glyphs);
    if (glyphs.items[0].glyph == 0) {
        std.debug.print("skipped: no installed font has U+05E9\n", .{});
        return error.SkipZigTest;
    }
    const drawn = glyphs.items[0].font;
    const sorted = stack.preferences.items.len;
    for ([_][]const u8{ "ja", "zh-Hant", "ko", "ar", "he" }) |tag| {
        const variant: text.Variant = .{ .language = .of(tag) };
        glyphs.clearRetainingCapacity();
        try stack.shapeWith(gpa, "ש", font, 16, .left_to_right, .{ .variant = &variant }, &glyphs);
        try testing.expectEqual(drawn, glyphs.items[0].font);
        try testing.expectEqual(sorted, stack.preferences.items.len);
    }
}

/// The glyphs of the first characters of `line` shaped in `font` with
/// `variant`, one for each of `expected`.
fn expectFirstGlyphs(stack: *Text, font: FontId, line: []const u8, variant: text.Variant, expected: []const u32) !void {
    const gpa = testing.allocator;
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try stack.shapeWith(gpa, line, font, 16, .left_to_right, .{ .variant = &variant }, &glyphs);
    var found: [16]u32 = undefined;
    for (glyphs.items[0..expected.len], 0..) |glyph, at| found[at] = glyph.glyph;
    try testing.expectEqualSlices(u32, expected, found[0..expected.len]);
}

/// A stack that draws `cjk` by its family, with no installed font and the
/// locale `locale`, and the face of that family.
fn cjkStack(locale: text.Language) !struct { Text, FontId } {
    var stack: Text = try .init(testing.allocator, testing.io, .{ .system_fonts = false, .files = &.{cjk}, .locale = locale });
    errdefer stack.deinit();
    const family: text.Family = .named("Noto Sans CJK JP");
    _ = try stack.addFamily(family, &.{.{ .name = "Noto Sans CJK JP" }});
    const font = try stack.matchFont(.{ .family = family });
    return .{ stack, font };
}

test "a run that says no forms of Han draws its Han in the reader's, else those the script around says, else Japanese" {
    var stack, const font = try cjkStack(.none);
    defer stack.deinit();
    try expectFirstGlyphs(&stack, font, "直骨化", .{}, &cjk_forms.japanese);
    try testing.expectEqual(text.Language.Han.japanese, stack.guess.?);
    try expectFirstGlyphs(&stack, font, "直骨化こんにちは", .{}, &cjk_forms.japanese);
    try expectFirstGlyphs(&stack, font, "直骨化 한", .{}, &cjk_forms.korean);
    try expectFirstGlyphs(&stack, font, "直骨化こ", .{ .language = .of("en") }, &cjk_forms.japanese);
    try testing.expect(stack.setLanguages(&.{ .of("en-US"), .of("zh-TW") }));
    try testing.expect(!stack.setLanguages(&.{.of("zh-Hant")}));
    try expectFirstGlyphs(&stack, font, "直骨化こんにちは", .{}, &cjk_forms.traditional_chinese);
    try expectFirstGlyphs(&stack, font, "直骨化", .{ .language = .of("ko") }, &cjk_forms.korean);
    try expectFirstGlyphs(&stack, font, "直骨化", .{ .language_override = text.LanguageSystem.of("ZHH").? }, &cjk_forms.hong_kong_chinese);
    try testing.expect(stack.setLanguages(&.{.of("de")}));
    try expectFirstGlyphs(&stack, font, "直骨化 한", .{}, &cjk_forms.korean);
    try expectFirstGlyphs(&stack, font, "直骨化", .{}, &cjk_forms.japanese);
}

test "the process's locale gives the forms of Han that the window's languages do not" {
    var stack, const font = try cjkStack(.of("ko_KR.UTF-8"));
    defer stack.deinit();
    try expectFirstGlyphs(&stack, font, "直骨化こ", .{}, &cjk_forms.korean);
    try testing.expect(stack.setLanguages(&.{.of("ja")}));
    try expectFirstGlyphs(&stack, font, "直骨化", .{}, &cjk_forms.japanese);
    try testing.expect(stack.setLanguages(&.{}));
    try expectFirstGlyphs(&stack, font, "直骨化", .{}, &cjk_forms.korean);
}

test "a run with nothing of CJK, or in a face without Han, guesses no forms" {
    const gpa = testing.allocator;
    var stack, const font = try cjkStack(.none);
    defer stack.deinit();
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    try testing.expect(stack.faces.items[@backingInt(font)].has_han);
    try stack.shape(gpa, "Hello", font, 16, .left_to_right, &glyphs);
    try testing.expectEqual(null, stack.guess);
    try stack.shape(gpa, "、", font, 16, .left_to_right, &glyphs);
    try testing.expectEqual(text.Language.Han.japanese, stack.guess.?);
    const latin = try stack.matchFont(.{ .family = .named("Inter") });
    try testing.expect(!stack.faces.items[@backingInt(latin)].has_han);
    try stack.shape(gpa, "Hello", latin, 16, .left_to_right, &glyphs);
    try testing.expectEqual(null, stack.guess);
    try stack.shape(gpa, "Hello 直", latin, 16, .left_to_right, &glyphs);
    try testing.expectEqual(text.Language.Han.japanese, stack.guess.?);
}

test "Han that the face lacks falls back to a face of the forms the stack guesses, shaped in them" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{ .locale = .none });
    defer stack.deinit();
    const font = try stack.matchFont(.{ .family = .named("Inter") });
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);
    const cases = [_]struct { []const u8, []const text.Language, text.Language.Han }{
        .{ "骨", &.{}, .japanese },
        .{ "骨 한", &.{}, .korean },
        .{ "骨", &.{.of("zh-Hans")}, .simplified_chinese },
        .{ "こ骨", &.{.of("zh-Hans")}, .simplified_chinese },
    };
    var seen: [cases.len]u32 = undefined;
    for (cases, &seen) |case, *glyph| {
        _ = stack.setLanguages(case[1]);
        glyphs.clearRetainingCapacity();
        try stack.shape(gpa, case[0], font, 16, .left_to_right, &glyphs);
        if (glyphs.items[0].glyph == 0) {
            std.debug.print("skipped: no installed font has U+9AA8\n", .{});
            return error.SkipZigTest;
        }
        glyph.* = glyphs.items[0].glyph;
        const drawn = glyphs.items[0].font;
        if (!isOfCollection(&stack, drawn)) continue;
        try testing.expectEqual(case[2], formsOf(&stack, drawn).?);
    }
    // 骨 has a form of its own in Simplified Chinese.
    try testing.expect(seen[0] != seen[2]);
}

test "a mark of CJK punctuation that a span cuts from its Han falls back to the face the Han takes" {
    const gpa = testing.allocator;
    var stack: Text = try .init(gpa, testing.io, .{ .locale = .none });
    defer stack.deinit();
    const font = try stack.matchFont(.{ .family = .named("Inter") });
    var beside: std.ArrayList(text.ShapedGlyph) = .empty;
    defer beside.deinit(gpa);
    var alone: std.ArrayList(text.ShapedGlyph) = .empty;
    defer alone.deinit(gpa);
    try stack.shape(gpa, "骨，", font, 16, .left_to_right, &beside);
    if (beside.items[0].glyph == 0) {
        std.debug.print("skipped: no installed font has U+9AA8\n", .{});
        return error.SkipZigTest;
    }
    try stack.shape(gpa, "，", font, 16, .left_to_right, &alone);
    try testing.expectEqual(stack.ownerOf(beside.items[1].font), stack.ownerOf(alone.items[0].font));
    try testing.expectEqual(beside.items[1].glyph, alone.items[0].glyph);
}

test "warm requests for Han by its language and by the guess allocate nothing" {
    var counting: testing.FailingAllocator = .init(testing.allocator, .{});
    const gpa = counting.allocator();
    var stack: Text = try .init(gpa, testing.io, .{ .files = &.{cjk}, .locale = .none });
    defer stack.deinit();
    const cjk_family: text.Family = .named("Noto Sans CJK JP");
    _ = try stack.addFamily(cjk_family, &.{.{ .name = "Noto Sans CJK JP" }});
    // Inter has no Han, so each line falls back by its language or by the
    // guess, and `sans-serif` takes a face by the language.
    const lines = [_]struct { []const u8, text.Variant }{
        .{ "直骨化こ", .{} },
        .{ "直骨化 한", .{} },
        .{ "直骨化", .{ .language = .of("ja") } },
        .{ "直骨化", .{ .language = .of("zh-Hant") } },
        .{ "直骨化", .{ .language_override = text.LanguageSystem.of("ZHH").? } },
    };
    const families = [_]text.Family{ .named("Inter"), cjk_family, .sans };
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);

    var allocations: [2]usize = undefined;
    var bytes: [2]usize = undefined;
    for (&allocations, &bytes) |*allocation_count, *byte_count| {
        for (lines) |line| for (families) |family| {
            glyphs.clearRetainingCapacity();
            const font = try stack.matchVariant(.{ .family = family }, &line[1]);
            try stack.shapeWith(gpa, line[0], font, 16, .left_to_right, .{ .variant = &line[1] }, &glyphs);
        };
        allocation_count.* = counting.allocations;
        byte_count.* = counting.allocated_bytes;
    }
    try testing.expect(allocations[0] > 0);
    try testing.expectEqual(allocations[0], allocations[1]);
    try testing.expectEqual(bytes[0], bytes[1]);
}
