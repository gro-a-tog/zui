//! The native text stack: Fontconfig finds the installed face closest to a
//! request, HarfBuzz shapes a line with it, and FreeType rasterizes a glyph.
//!
//! A request is ranked once. Fontconfig sorts every installed font for it,
//! and the stack keeps that order. The first font it can read is the face
//! the request gets. The rest is where shaping looks, in order, for a face
//! that has the characters the first one lacks. A font file is mapped into
//! memory once, and both HarfBuzz and FreeType read it there.
//!
//! The stack carries the Inter typeface, so a request always gets a face.
//! Inter serves the family of that name, any request that no installed font
//! can serve, and every request when the options turn the installed fonts
//! off. Each weight is one setting of the `wght` axis of a variable font
//! that the binary holds, upright and italic.
//!
//! The stack reads fonts in an OpenType container and no others, as HarfBuzz
//! does. A run is shaped in the direction the core found for it by UAX #9,
//! and HarfBuzz mirrors the brackets of a run that reads right to left and
//! guesses its script. The core breaks a paragraph into such runs and puts
//! them in order on each line.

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
/// The name of each family that `text.Family.named` may ask for.
families: std.AutoHashMapUnmanaged(text.Family, [:0]const u8),
/// The face each request got, so that asking again touches no library.
matches: std.AutoHashMapUnmanaged(text.Font, FontId),
preferences: std.ArrayList(Preference),
/// Indexed by `FontId`.
faces: std.ArrayList(Face),
/// The face of the bundled typeface at each weight, upright and then
/// italic, once a request loaded it.
bundled: [2]std.EnumArray(text.Font.Weight, ?FontId),
/// Rasterizes icons with the same FreeType.
icons: Icons = .{},
/// Rasterizes the paths a view's code builds with the same FreeType.
paths: Paths = .{},
/// Whether FreeType darkens stems, as `Options.stem_darkening` asked.
is_darkened: bool,

pub const Options = struct {
    /// The names that `text.Family.named` may ask for. `Inter` needs no
    /// entry: the stack carries that family.
    families: []const []const u8 = &.{},
    /// Whether Fontconfig finds faces among the fonts installed on the
    /// machine. Without them every family resolves to Inter, listed here or
    /// not, and the fonts of the machine change nothing about the text.
    system_fonts: bool = true,
    /// Whether FreeType darkens the stems of small glyphs, and a renderer
    /// corrects a glyph's coverage by the luminance of its color, which
    /// darkening assumes. Off, a glyph is FreeType's plain coverage,
    /// blended as every other record is.
    stem_darkening: bool = true,
};

/// How much the stack darkens a stem of each width, for every module of
/// FreeType that darkens. `.audit/probes/stem-darkening/README.md` says why
/// these values.
pub const darkening: freetype.Library.Darkening = .freetype;

/// The typeface the stack carries. The build takes the two files from the
/// `inter` package.
const inter = struct {
    const family: text.Family = .named("Inter");
    const upright = @embedFile("InterVariable.ttf");
    const italic = @embedFile("InterVariable-Italic.ttf");
    /// The axis of both files that a weight is a setting of.
    const weight_axis = "wght".*;
};

comptime {
    text.check(Text);
}

/// Every installed font, in the order Fontconfig prefers for one request.
const Preference = struct {
    set: fontconfig.FontSet,
    /// What became of each font in `set`.
    slots: []Slot,

    const Slot = union(enum) {
        untried,
        /// The stack cannot read the font.
        unusable,
        loaded: FontId,
    };

    fn deinit(preference: *Preference, gpa: Allocator) void {
        gpa.free(preference.slots);
        preference.set.deinit();
        preference.* = undefined;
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

    /// Where the font of a face comes from.
    const Source = union(enum) {
        /// A font file, and which face of it this is. Together they
        /// identify the face. The path is Fontconfig's and lives as long as
        /// `config`.
        file: struct { path: [:0]const u8, index: u32 },
        /// The typeface the stack carries. `bundled` tells these faces
        /// apart.
        bundled,
    };

    fn deinit(face: *Face) void {
        face.raster.close();
        face.font.deinit();
        face.blob.close();
        face.* = undefined;
    }

    /// Sets the size FreeType renders at and returns the size its bitmaps
    /// will have. The two differ for a face that has only bitmaps, which
    /// come in the sizes the file carries.
    fn setRasterSize(face: *Face, size: u32) error{ OutOfMemory, GlyphNotRendered }!u32 {
        if (face.raster_size == size) return face.rendered_size;

        const rendered_size = if (face.raster.isScalable()) scalable: {
            face.raster.setSize(size) catch |err| return switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                error.InvalidSize => error.GlyphNotRendered,
            };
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

pub const InitError = Allocator.Error || fontconfig.Config.InitError || freetype.Library.InitError;

/// Reads this machine's font configuration, unless the options turn the
/// installed fonts off. `io` goes unused: the three libraries open and read
/// font files themselves.
pub fn init(gpa: Allocator, io: std.Io, options: Options) InitError!Text {
    _ = io;

    var families: std.AutoHashMapUnmanaged(text.Family, [:0]const u8) = .empty;
    errdefer deinitFamilies(&families, gpa);
    try families.ensureTotalCapacity(gpa, @intCast(options.families.len));
    for (options.families) |name| {
        const family: text.Family = .named(name);
        if (families.contains(family)) continue;
        families.putAssumeCapacityNoClobber(family, try gpa.dupeSentinel(u8, name, 0));
    }

    var config: ?fontconfig.Config = if (options.system_fonts) try .init() else null;
    zui.trace.mark("fc-init");
    errdefer if (config) |*installed| installed.deinit();
    var library: freetype.Library = try .init();
    errdefer library.deinit();
    if (options.stem_darkening) darkenStems(library);
    var buffer: harfbuzz.Buffer = try .init();
    errdefer buffer.deinit();
    const fallback_buffer: harfbuzz.Buffer = try .init();

    return .{
        .gpa = gpa,
        .config = config,
        .library = library,
        .buffer = buffer,
        .fallback_buffer = fallback_buffer,
        .families = families,
        .matches = .empty,
        .preferences = .empty,
        .faces = .empty,
        .bundled = @splat(.initFill(null)),
        .is_darkened = options.stem_darkening,
    };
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
/// luminance of their color, the gamma-correct blending that darkened stems
/// assume. `text.System` asks, and marks each glyph record it makes with
/// `scene.Record.corrected_flag` when it does.
pub fn isCoverageCorrected(stack: *const Text) bool {
    return stack.is_darkened;
}

pub fn deinit(stack: *Text) void {
    const gpa = stack.gpa;
    // Faces go first. FreeType reads the bytes a face's blob holds, and a
    // face's path belongs to the configuration.
    for (stack.faces.items) |*face| face.deinit();
    stack.faces.deinit(gpa);
    for (stack.preferences.items) |*preference| preference.deinit(gpa);
    stack.preferences.deinit(gpa);
    stack.matches.deinit(gpa);
    deinitFamilies(&stack.families, gpa);
    stack.fallback_buffer.deinit();
    stack.buffer.deinit();
    stack.icons.deinit(gpa);
    stack.paths.deinit(gpa);
    stack.library.deinit();
    if (stack.config) |*config| config.deinit();
    stack.* = undefined;
}

fn deinitFamilies(families: *std.AutoHashMapUnmanaged(text.Family, [:0]const u8), gpa: Allocator) void {
    var names = families.valueIterator();
    while (names.next()) |name| gpa.free(name.*);
    families.deinit(gpa);
}

pub const MatchError = Allocator.Error || error{
    /// The font names a family that the options did not list.
    UnknownFamily,
    /// No installed font serves the request, and the libraries cannot read
    /// Inter either, as a FreeType built without variable fonts cannot.
    FontNotFound,
};

/// Returns the installed face that Fontconfig ranks closest to `font`. A
/// family that is not installed gets the face Fontconfig substitutes for
/// it. Inter comes from the binary: for the family of that name, when no
/// installed font can be read, and for every family when the options
/// turned the installed fonts off. The same face always has the same id,
/// whatever request finds it.
pub fn matchFont(stack: *Text, font: text.Font) MatchError!FontId {
    if (stack.matches.get(font)) |id| return id;
    try stack.matches.ensureUnusedCapacity(stack.gpa, 1);
    zui.trace.mark("match-start");
    const id = try stack.match(font);
    zui.trace.mark("match-end");
    stack.matches.putAssumeCapacityNoClobber(font, id);
    return id;
}

/// Finds the face for a request that `matches` does not hold.
fn match(stack: *Text, font: text.Font) MatchError!FontId {
    const config = stack.config orelse return stack.bundledFace(font, null);
    const family: [:0]const u8 = switch (font.family) {
        .sans => "sans-serif",
        .serif => "serif",
        .mono => "monospace",
        inter.family => "Inter",
        _ => stack.families.get(font.family) orelse return error.UnknownFamily,
    };
    try stack.preferences.ensureUnusedCapacity(stack.gpa, 1);

    var set = try config.sort(.{
        .family = family,
        .weight = switch (font.weight) {
            .regular => .regular,
            .medium => .medium,
            .semibold => .semibold,
            .bold => .bold,
        },
        .italic = font.italic,
    });
    errdefer set.deinit();
    const slots = try stack.gpa.alloc(Preference.Slot, set.len());
    errdefer stack.gpa.free(slots);
    @memset(slots, .untried);

    const preference: u32 = @intCast(stack.preferences.items.len);
    stack.preferences.appendAssumeCapacity(.{ .set = set, .slots = slots });
    // Nothing refers to a preference that gave no face, so it can go.
    errdefer _ = stack.preferences.pop();

    // Inter is the same on every machine, so an installed copy of it never
    // stands in for the one in the binary. The preference still says where
    // to look for the characters Inter lacks.
    if (font.family != inter.family) {
        for (0..slots.len) |index| {
            if (try stack.candidate(preference, index)) |id| return id;
        }
    }
    return stack.bundledFace(font, preference);
}

/// Returns the face of Inter at the weight and slant of `font`, loading it
/// on first use. `preference` is where shaping looks for a character the
/// face lacks, when this call loads it.
fn bundledFace(stack: *Text, font: text.Font, preference: ?u32) MatchError!FontId {
    const slot = stack.bundled[@intFromBool(font.italic)].getPtr(font.weight);
    if (slot.*) |id| return id;

    const id = std.math.cast(@typeInfo(FontId).@"enum".tag_type, stack.faces.items.len) orelse return error.FontNotFound;
    try stack.faces.ensureUnusedCapacity(stack.gpa, 1);

    const file = if (font.italic) inter.italic else inter.upright;
    const weight: f32 = switch (font.weight) {
        .regular => 400,
        .medium => 500,
        .semibold => 600,
        .bold => 700,
    };
    var blob: harfbuzz.Blob = try .fixed(file);
    errdefer blob.close();
    var shaper = harfbuzz.Font.init(blob, 0, null) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.UnsupportedFont => error.FontNotFound,
    };
    errdefer shaper.deinit();
    shaper.setVariation(inter.weight_axis, weight);
    var raster = stack.library.openFace(file, 0) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.UnsupportedFont => error.FontNotFound,
    };
    errdefer raster.close();
    // The two libraries must agree on the weight, or glyphs would be drawn
    // narrower than they are spaced.
    raster.setVariation(inter.weight_axis, weight) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.AxisNotFound => error.FontNotFound,
    };

    stack.faces.appendAssumeCapacity(.{
        .source = .bundled,
        .blob = blob,
        .font = shaper,
        .raster = raster,
        .preference = preference,
    });
    slot.* = @fromBackingInt(id);
    return @fromBackingInt(id);
}

/// Returns the face of one font of a preference, loading it on first use,
/// or null when the stack cannot read that font.
fn candidate(stack: *Text, preference: u32, index: usize) Allocator.Error!?FontId {
    const entry = &stack.preferences.items[preference];
    const slot = &entry.slots[index];
    switch (slot.*) {
        .untried => {},
        .unusable => return null,
        .loaded => |id| return id,
    }
    const id = stack.load(entry.set.pattern(index), preference) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Unusable => {
            slot.* = .unusable;
            return null;
        },
    };
    slot.* = .{ .loaded = id };
    return id;
}

/// Returns the face for a font that Fontconfig lists. Loads the face unless
/// an earlier font named the same file and index.
fn load(stack: *Text, pattern: fontconfig.Pattern, preference: u32) (Allocator.Error || error{Unusable})!FontId {
    // Such a pattern stands for every weight of a variable font at once.
    // Its named instances are listed beside it and load as they are.
    if (pattern.isVariable()) return error.Unusable;
    const path = pattern.file() orelse return error.Unusable;
    const index = pattern.index();
    for (stack.faces.items, 0..) |face, id| switch (face.source) {
        .file => |file| if (file.index == index and std.mem.eql(u8, file.path, path)) return @fromBackingInt(@intCast(id)),
        .bundled => {},
    };

    const id = std.math.cast(@typeInfo(FontId).@"enum".tag_type, stack.faces.items.len) orelse return error.Unusable;
    try stack.faces.ensureUnusedCapacity(stack.gpa, 1);

    var blob = harfbuzz.Blob.openFile(path) catch {
        log.debug("passing over {s}: the file cannot be read", .{path});
        return error.Unusable;
    };
    errdefer blob.close();
    // Fontconfig packs the face and a named instance into one number.
    // HarfBuzz takes them apart and counts instances from zero.
    const instance = index >> 16;
    var font = harfbuzz.Font.init(blob, index & 0xffff, if (instance == 0) null else instance - 1) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.UnsupportedFont => {
            log.debug("passing over {s}: HarfBuzz reads no OpenType font in it", .{path});
            return error.Unusable;
        },
    };
    errdefer font.deinit();
    const raster = stack.library.openFace(blob.bytes(), index) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.UnsupportedFont => {
            log.debug("passing over {s}: FreeType cannot open it", .{path});
            return error.Unusable;
        },
    };

    stack.faces.appendAssumeCapacity(.{
        .source = .{ .file = .{ .path = path, .index = index } },
        .blob = blob,
        .font = font,
        .raster = raster,
        .preference = preference,
    });
    return @fromBackingInt(id);
}

/// Returns the line metrics of `font` at `px` device pixels.
pub fn metrics(stack: *Text, font: FontId, px: f32) text.Metrics {
    const face = stack.faces.items[@backingInt(font)].font;
    face.setSize(text.GlyphKey.sizeFromPixels(px));
    const extents = face.extents();
    return .{
        .ascent = @max(0, pixels(extents.ascender)),
        .descent = @max(0, pixels(-@as(i64, extents.descender))),
        .line_gap = @max(0, pixels(extents.line_gap)),
    };
}

/// The x-height of `font` at `px` device pixels: the `sxHeight` of the
/// face's OS/2 table, as WebKit and Skia read it, or half the size for a
/// face whose table has none, as css-values-4 takes `1ex` then.
pub fn xHeight(stack: *Text, font: FontId, px: f32) f32 {
    const face = &stack.faces.items[@backingInt(font)];
    const index: u32 = switch (face.source) {
        .file => |file| file.index & 0xffff,
        .bundled => 0,
    };
    const units = sfnt.xHeight(face.blob.bytes(), index) orelse return px / 2;
    return px * units[0] / units[1];
}

/// The height of the capitals of `font` at `px` device pixels: the
/// `sCapHeight` of the face's OS/2 table, as Skia reads it for css-values-4's
/// `cap` unit, or null for a face whose table has none.
pub fn capHeight(stack: *Text, font: FontId, px: f32) ?f32 {
    const face = &stack.faces.items[@backingInt(font)];
    const units = sfnt.capHeight(face.blob.bytes(), faceIndex(face)) orelse return null;
    return px * units[0] / units[1];
}

/// Where the underline and the strikeout of `font` go at `px` device
/// pixels, and how thick each is: the `post` table's underline and the OS/2
/// table's strikeout, each left at 0 where the face lacks its table.
pub fn decorationMetrics(stack: *Text, font: FontId, px: f32) text.DecorationMetrics {
    const face = &stack.faces.items[@backingInt(font)];
    const units = sfnt.decoration(face.blob.bytes(), faceIndex(face)) orelse return .{};
    const scale = px / units.per_em;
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

fn faceIndex(face: anytype) u32 {
    return switch (face.source) {
        .file => |file| file.index & 0xffff,
        .bundled => 0,
    };
}

/// What `xHeight` reads of an OpenType font: the table directory of one
/// face, its `head` table for the units per em, and its OS/2 table. Read as
/// std/elf.zig reads a header, with `std.mem.readInt` at the offsets the
/// OpenType specification gives.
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

test "the x-height of Inter is its OS/2 table's" {
    // InterVariable.ttf has 2048 units per em and an x-height of 1118.
    try std.testing.expectEqual([2]f32{ 1118, 2048 }, sfnt.xHeight(inter.upright, 0).?);
    try std.testing.expectEqual(null, sfnt.xHeight("not a font", 0));
}

pub const ShapeError = Allocator.Error;

/// Appends the glyphs of `line`, a run that reads in `direction`, to `out`,
/// in visual order, shaped with `font` at `px` device pixels. HarfBuzz
/// guesses the script from the text, and mirrors what rule L4 of UAX #9
/// mirrors in a run that reads right to left. Where `font` lacks a
/// character, the run is shaped with the first face Fontconfig prefers that
/// has it, and its glyphs name that face. A character no installed face has
/// keeps glyph 0 of `font`, and so does every character `font` lacks when
/// the installed fonts are off.
pub fn shape(stack: *Text, gpa: Allocator, line: []const u8, font: FontId, px: f32, way: text.Direction, out: *std.ArrayList(text.ShapedGlyph)) ShapeError!void {
    const size = text.GlyphKey.sizeFromPixels(px);
    const primary = stack.faces.items[@backingInt(font)].font;
    primary.setSize(size * shape_units);
    const direction: harfbuzz.Direction = switch (way) {
        .left_to_right => .left_to_right,
        .right_to_left => .right_to_left,
    };
    try stack.buffer.shape(primary, line, 0, line.len, direction);
    const glyphs = stack.buffer.glyphs();
    const positions = stack.buffer.positions();

    var pen: Pen = .{};
    var first: usize = 0;
    while (first < glyphs.len) {
        const cluster: Cluster = .at(glyphs, first, line.len, direction);
        const fallback = if (isMissing(glyphs[first..cluster.glyph_end]))
            try stack.fallbackFor(font, line[cluster.start..cluster.end])
        else
            null;
        const id = fallback orelse {
            try pen.append(gpa, out, font, glyphs[first..cluster.glyph_end], positions[first..cluster.glyph_end]);
            first = cluster.glyph_end;
            continue;
        };

        // The run takes in each following cluster that the font lacks and
        // the other face has, so that the face shapes them together.
        const face = stack.faces.items[@backingInt(id)].font;
        var start = cluster.start;
        var end = cluster.end;
        var glyph_end = cluster.glyph_end;
        while (glyph_end < glyphs.len) {
            const next: Cluster = .at(glyphs, glyph_end, line.len, direction);
            if (!isMissing(glyphs[glyph_end..next.glyph_end])) break;
            if (!hasEvery(face, line[next.start..next.end])) break;
            start = @min(start, next.start);
            end = @max(end, next.end);
            glyph_end = next.glyph_end;
        }

        face.setSize(size * shape_units);
        try stack.fallback_buffer.shape(face, line, start, end, direction);
        try pen.append(gpa, out, id, stack.fallback_buffer.glyphs(), stack.fallback_buffer.positions());
        first = glyph_end;
    }
}

/// Finds a face for a cluster that `font` cannot draw: the first that
/// Fontconfig prefers, after `font`, among those that have every character
/// of `cluster`.
fn fallbackFor(stack: *Text, font: FontId, cluster: []const u8) Allocator.Error!?FontId {
    var characters: Characters = .init(cluster);
    if (characters.next() == null) return null;

    const preference = stack.faces.items[@backingInt(font)].preference orelse return null;
    const set = stack.preferences.items[preference].set;
    for (0..set.len()) |index| {
        // Fontconfig's record of the file answers first, so that a font
        // loads only when it is likely to serve.
        if (!recordHasEvery(set.pattern(index), cluster)) continue;
        const id = try stack.candidate(preference, index) orelse continue;
        if (id == font) continue;
        if (hasEvery(stack.faces.items[@backingInt(id)].font, cluster)) return id;
    }
    return null;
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
        const end = switch (direction) {
            .left_to_right => if (glyph_end < glyphs.len) glyphs[glyph_end].cluster else line_len,
            .right_to_left => if (first > 0) glyphs[first - 1].cluster else line_len,
        };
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

    fn append(
        pen: *Pen,
        gpa: Allocator,
        out: *std.ArrayList(text.ShapedGlyph),
        font: FontId,
        glyphs: []const harfbuzz.Glyph,
        positions: []const harfbuzz.Position,
    ) Allocator.Error!void {
        try out.ensureUnusedCapacity(gpa, glyphs.len);
        for (glyphs, positions) |glyph, position| {
            out.appendAssumeCapacity(.{
                .glyph = glyph.codepoint,
                .font = font,
                .x = shapedPixels(pen.x + position.x_offset),
                .y = -shapedPixels(pen.y + position.y_offset),
                .advance = shapedPixels(position.x_advance),
                .cluster = glyph.cluster,
            });
            pen.x += position.x_advance;
            pen.y += position.y_advance;
        }
    }
};

/// Device pixels from sixty-fourths of one.
fn pixels(units: i64) f32 {
    return @as(f32, @floatFromInt(units)) / 64;
}

/// How many parts of a sixty-fourth of a pixel HarfBuzz positions glyphs
/// in. With a scale of sixty-fourths alone, each advance rounds to one, and
/// across a line of text the error passes half a pixel: "Some text before "
/// in Inter at 14 pixels sums to 117.484 where its advances make 117.503, as
/// WebKit keeps them, and an inline box after it starts a pixel sooner.
const shape_units = 64;

/// Device pixels from the units shaping positions glyphs in.
fn shapedPixels(units: i64) f32 {
    return @as(f32, @floatFromInt(units)) / (64 * shape_units);
}

pub const RasterizeError = Allocator.Error || error{
    /// FreeType could not render the glyph at the size.
    GlyphNotRendered,
    /// The bitmap's size or bearing does not fit a `GlyphImage`.
    GlyphTooLarge,
};

/// Appends the bitmap of one glyph to `out`, row by row, and returns its
/// size and where it sits. An outline renders to coverage, as `a8`. A color
/// bitmap comes out as `rgba8` with straight alpha, resized to the key's
/// size when the face carries it at another. A glyph with no ink has an
/// empty image, and so has any glyph at size zero.
pub fn rasterize(stack: *Text, gpa: Allocator, key: text.GlyphKey, out: *std.ArrayList(u8)) RasterizeError!text.GlyphImage {
    // FreeType renders nothing smaller than one pixel and would draw this
    // at that size.
    if (key.size == 0) return .{ .width = 0, .height = 0, .bearing_x = 0, .bearing_y = 0, .format = .a8 };
    const face = &stack.faces.items[@backingInt(key.font)];
    const rendered_size = try face.setRasterSize(key.size);
    const bitmap = try face.raster.render(key.glyph, .{
        .offset_x = @as(u8, key.subpixel_x) * (64 / 4),
        // A face with outlines and no color draws from its outlines alone,
        // so that every size of it looks alike.
        .embedded_bitmaps = face.raster.hasColor() or !face.raster.isScalable(),
    });
    const format: zui.scene.AtlasFormat = if (bitmap.format == .bgra) .rgba8 else .a8;
    if (bitmap.width == 0 or bitmap.height == 0) {
        return .{ .width = 0, .height = 0, .bearing_x = 0, .bearing_y = 0, .format = format };
    }

    const scale = @as(f32, @floatFromInt(key.size)) / @as(f32, @floatFromInt(rendered_size));
    const image: text.GlyphImage = .{
        .width = try pixelCount(u16, @max(1, @as(f32, @floatFromInt(bitmap.width)) * scale)),
        .height = try pixelCount(u16, @max(1, @as(f32, @floatFromInt(bitmap.height)) * scale)),
        .bearing_x = try pixelCount(i16, @as(f32, @floatFromInt(bitmap.left)) * scale),
        .bearing_y = try pixelCount(i16, -@as(f32, @floatFromInt(bitmap.top)) * scale),
        .format = format,
    };

    const channels: usize = if (format == .rgba8) 4 else 1;
    try out.ensureUnusedCapacity(gpa, @as(usize, image.width) * image.height * channels);
    if (bitmap.format == .gray and rendered_size == key.size) {
        for (0..bitmap.height) |y| out.appendSliceAssumeCapacity(bitmap.row(y)[0..bitmap.width]);
    } else {
        appendResized(out, bitmap, image.width, image.height);
    }
    return image;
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
fn appendResized(out: *std.ArrayList(u8), bitmap: freetype.Bitmap, width: u16, height: u16) void {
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
            appendTexel(out, bitmap.format, sum / @as(Sum, @splat(step_x * step_y)));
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

fn appendTexel(out: *std.ArrayList(u8), format: freetype.Bitmap.Format, premultiplied: @Vector(4, f32)) void {
    const alpha = premultiplied[3];
    switch (format) {
        .mono, .gray => out.appendAssumeCapacity(byte(alpha)),
        .bgra => {
            // The atlas holds straight alpha, and FreeType's colors come
            // multiplied by it.
            const unit: f32 = if (alpha > 0) 255 / alpha else 0;
            out.appendSliceAssumeCapacity(&.{
                byte(premultiplied[0] * unit),
                byte(premultiplied[1] * unit),
                byte(premultiplied[2] * unit),
                byte(alpha),
            });
        },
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

test "a named family reaches Fontconfig only when the options list it" {
    var stack: Text = try .init(testing.allocator, testing.io, .{ .families = &.{"monospace"} });
    defer stack.deinit();

    // Fontconfig knows `monospace` on every machine, so the name must find
    // the face that the generic family finds.
    try testing.expectEqual(try stack.matchFont(.{ .family = .mono }), try stack.matchFont(.{ .family = .named("monospace") }));
    try testing.expectError(error.UnknownFamily, stack.matchFont(.{ .family = .named("serif") }));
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

test "a glyph at size zero has an empty image, and a glyph the face lacks is an error" {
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
    try testing.expectError(error.GlyphNotRendered, stack.rasterize(gpa, past_the_last, &bitmap));
    try testing.expectEqual(0, bitmap.items.len);
}

test "a color glyph rasterizes at the key's size with straight alpha" {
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
    var has_straight_edge = false;
    var texels = std.mem.window(u8, bitmap.items, 4, 4);
    while (texels.next()) |rgba| {
        const alpha = rgba[3];
        if (alpha == 255) has_opaque = true;
        if (alpha == 0) has_clear = true;
        // A color multiplied by its alpha can never exceed the alpha.
        if (alpha > 0 and alpha < 255 and @max(rgba[0], rgba[1], rgba[2]) > alpha) has_straight_edge = true;
    }
    try testing.expect(has_opaque);
    try testing.expect(has_clear);
    try testing.expect(has_straight_edge);

    // A size above any the font carries still fills about an em.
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

test "a darkened glyph covers more than a plain one at 12 pixels, and the same at 48" {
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
        }
        // At 12 pixels Inter's stems are about a pixel wide, which FreeType
        // grows by about a quarter of a pixel, and the ink grows by about a
        // tenth. At 48 they are past the widest stem it darkens, and only
        // the auto-hinter's margin of 8 units of the em, by which it
        // shrinks every darkened outline's height, is left.
        switch (@as(u8, @intFromFloat(px))) {
            12 => try testing.expect(darkened_ink * 100 > plain_ink * 105),
            else => try testing.expect(@max(darkened_ink, plain_ink) * 1000 < @min(darkened_ink, plain_ink) * 1005),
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
    // The capital stands at least half an em above the baseline and stays
    // under the ascent.
    try testing.expect(@as(f32, @floatFromInt(ink.top)) >= origin - line_metrics.ascent - 1);
    try testing.expect(@as(f32, @floatFromInt(ink.top)) <= origin - (px / 2));
    // The descenders hang at least a tenth of an em below it and stay
    // above the descent.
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

/// The sum of the advances of a shaped line.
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

    /// Lays one straight-alpha texel over a pixel. A texel off the canvas
    /// is dropped.
    fn blend(canvas: *Canvas, x: i32, y: i32, rgba: [4]u8) void {
        if (x < 0 or y < 0 or x >= canvas.width or y >= canvas.height) return;
        const pixel = canvas.rgb[((@as(usize, @intCast(y)) * canvas.width) + @as(usize, @intCast(x))) * 3 ..][0..3];
        const alpha: u32 = rgba[3];
        for (pixel, rgba[0..3]) |*under, over| {
            under.* = @intCast(((over * alpha) + (under.* * (255 - alpha)) + 127) / 255);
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
