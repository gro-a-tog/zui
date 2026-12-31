//! A text stack and the caches the core keeps in front of it. `System(Stack)`
//! owns the stack: `line` finds or shapes a text, `measure` sizes it, and
//! `emit` paints it. A line is shaped once, its rows are cut once for a width,
//! and its records are made once and then copied. The stack, `line` and
//! `measure` speak device pixels, and `emit` takes the scale.

const builtin = @import("builtin");
const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.safety.assert;
const geometry = @import("../geometry.zig");
const scene = @import("../scene.zig");
const text = @import("../text.zig");
const Atlas = @import("Atlas.zig");
const LineCache = @import("LineCache.zig");
const LineMarks = @import("line_marks.zig").LineMarks;
const SelectionRows = @import("element.zig").SelectionRows;
const bidi = @import("bidi.zig");
const line_break = @import("line_break.zig");
const spacing = @import("spacing.zig");
const wrap = @import("wrap.zig");
const Character = @import("hyphenation.zig").Character;
const Side = @import("text_overflow.zig").Side;
const autospace = @import("autospace.zig");
const emphasis = @import("emphasis.zig");
const vertical = @import("vertical.zig");
const grapheme = @import("../edit/grapheme.zig");
const Writing = @import("../style/writing_mode.zig").Writing;
const WritingMode = @import("../style/writing_mode.zig").WritingMode;

pub fn System(comptime Stack: type) type {
    text.check(Stack);
    return struct {
        stack: Stack,
        /// What the stack matched for each font that was asked for.
        fonts: std.hash_map.Custom(text.Font, Matched, FontContext, std.hash_map.default_max_load_percentage) = .empty,
        lines: LineCache,
        /// One atlas feeds one renderer: see `Atlas`.
        atlas: Atlas = .empty,
        /// What the last miss shaped, until the line cache copied it.
        glyphs: std.ArrayList(text.ShapedGlyph) = .empty,
        opportunities: std.ArrayList(line_break.Break) = .empty,
        breaks: std.ArrayList(wrap.Break) = .empty,
        /// The embedding level of each glyph the last miss shaped, or
        /// nothing when all are 0, and the level of its paragraph.
        glyph_levels: std.ArrayList(bidi.Level) = .empty,
        /// The farthest that the glyphs of a text it made records of for a scene
        /// that keeps damage reach out of the text's rectangle, in whole logical
        /// pixels.
        overhang: f32 = 0,
        base_level: bidi.Level = 0,
        /// Whether `shapeKept` found a run that the stack drew in a face other
        /// than the one asked for since `spacedLine` or `spacedItem` began.
        has_kept_fallback: bool = false,
        /// Where UAX #9 works, and the level of each byte of the segment it
        /// resolved last.
        bidi: bidi.Scratch = .empty,
        byte_levels: std.ArrayList(bidi.Level) = .empty,
        /// The glyphs of a line where they stand on screen, for a caret.
        placed: std.ArrayList(text.ShapedGlyph) = .empty,
        /// Room for one row in visual order: its glyphs' levels, starts and
        /// advances.
        row_levels: std.ArrayList(bidi.Level) = .empty,
        row_xs: std.ArrayList(f32) = .empty,
        row_advances: std.ArrayList(f32) = .empty,
        /// Room for the stretches of a line that the stack drew in another
        /// face, which `insertFallback` hands to the cache.
        fallback_runs: std.ArrayList(LineCache.Fallback) = .empty,
        /// The ellipsis of each font at each size that a cut asked for, whose
        /// glyphs are the system's, as those of `emphases` are.
        ellipses: std.hash_map.Auto(EllipsisKey, wrap.Ellipsis) = .empty,
        /// The hyphen of each font at each size, for each string of
        /// `hyphenate-character`, that a line whose rows show one at a
        /// soft hyphen or at a break by the patterns asked for. A line
        /// names its own by its index here, `LineCache.Line.hyphen_mark`.
        hyphens: LineMarks(HyphenKey, "hyphen_mark") = .empty,
        /// Each string of `text-overflow` in each font at each size, that a
        /// cut asked for in place of the ellipsis. A line names its own by
        /// its index here, `LineCache.Line.string_mark`.
        strings: LineMarks(StringKey, "string_mark") = .empty,
        /// Each emphasis mark beside texts of each font at each size.
        emphases: std.array_hash_map.Auto(EmphasisKey, emphasis.Shaped) = .empty,
        /// Room for the stretches of a vertical run that stand one way.
        stretches: std.ArrayList(vertical.Stretch) = .empty,
        /// Room for characters that share the room of one, as they show there.
        combined: std.ArrayList(u8) = .empty,
        /// Room for the glyphs of one row that paint marks for emphasis.
        mark_rows: SelectionRows = .empty,
        /// The last number `nextOwn` gave.
        owns: u32 = 0,
        /// The text a transform shows, for the text being shaped.
        transformed: std.ArrayList(u8) = .empty,
        /// How much larger the user asked text to be, which multiplies
        /// every size and line height a text is shaped and measured at, as
        /// the desktop's `text-scaling-factor` asks. A window that changes
        /// it with `setTextScale` forgets its lines and lays out again.
        text_scale: f32 = 1,
        /// Whether the window's sheet has an `@font-face` inside a `@media`
        /// rule, whose face comes and goes with the query. The window sets
        /// it when it tells the system a sheet's fonts.
        has_gated_faces: bool = false,
        /// The size a line's key holds for each pixel of a size before the text
        /// scale: 64 times `text_scale`, so that a line's size takes one
        /// multiplication, as it did before there was a text scale.
        key_scale: f32 = 64,

        const Self = @This();

        const Matched = struct {
            face: text.FontId,
            /// Whether a font asked for before has the same face, `first`, which
            /// is the font itself otherwise.
            is_shared: bool,
            first: text.Font,
        };

        const EllipsisKey = struct { font: text.Font, size: u32 };
        /// `letter` is the bits of the letter spacing.
        const HyphenKey = struct { font: text.Font, size: u32, letter: u32, character: Character, writing: Writing };
        const EmphasisKey = struct { font: text.Font, size: u32, mark: emphasis.Mark, writing: Writing };
        const StringKey = struct { font: text.Font, size: u32, direction: bidi.Direction, string: Side, writing: Writing };

        /// What `line` and `emit` fail with: the allocator, an atlas too
        /// small for one line, and whatever the stack fails with. It is
        /// named so that a caller which recurses, as layout does, can state
        /// its own errors.
        pub const Error = Allocator.Error || error{AtlasFull} ||
            ErrorSet(Stack.matchFont) || ErrorSet(Stack.shape) || ErrorSet(Stack.rasterize) ||
            OptionalErrorSet(Stack, "matchVariant") || OptionalErrorSet(Stack, "shapeWith");

        pub const Options = struct {
            stack: Stack.Options = .{},
            /// The bytes of shaped lines to keep. Past it, the lines used
            /// longest ago are evicted.
            line_budget: usize = 32 * 1024 * 1024,
        };

        pub fn init(gpa: Allocator, io: std.Io, options: Options) !Self {
            return .{
                .stack = try Stack.init(gpa, io, options.stack),
                .lines = .init(options.line_budget),
            };
        }

        pub fn deinit(system: *Self, gpa: Allocator) void {
            system.stack.deinit();
            system.fonts.deinit(gpa);
            system.lines.deinit(gpa);
            system.atlas.deinit(gpa);
            system.glyphs.deinit(gpa);
            system.opportunities.deinit(gpa);
            system.breaks.deinit(gpa);
            system.glyph_levels.deinit(gpa);
            system.bidi.deinit(gpa);
            system.byte_levels.deinit(gpa);
            system.row_levels.deinit(gpa);
            system.row_xs.deinit(gpa);
            system.row_advances.deinit(gpa);
            system.placed.deinit(gpa);
            system.fallback_runs.deinit(gpa);
            system.forgetMarks(gpa);
            system.ellipses.deinit(gpa);
            system.hyphens.deinit(gpa);
            system.strings.deinit(gpa);
            system.emphases.deinit(gpa);
            system.mark_rows.deinit(gpa);
            system.stretches.deinit(gpa);
            system.combined.deinit(gpa);
            system.transformed.deinit(gpa);
            system.* = undefined;
        }

        /// Sets the text scale. The lines kept at the old scale stay until
        /// the caller forgets them.
        pub fn setTextScale(system: *Self, scale: f32) void {
            system.text_scale = scale;
            system.key_scale = 64 * scale;
        }

        /// The size a line's or a glyph's key holds for a size of `px` device
        /// pixels before the text scale: `text.GlyphKey.sizeFromPixels` at the
        /// scale, the same to the bit, since 64 multiplies exactly.
        pub fn keySize(system: *const Self, px: f32) u32 {
            const size = px * system.key_scale;
            return @round(if (size < text.GlyphKey.max_size) size else text.GlyphKey.max_size);
        }

        /// Finds or shapes a text in a font at `px` device pixels, its rows
        /// `line_height` device pixels apart, or as the font's metrics put them when
        /// null, read by UAX #9 as a block with `properties` reads it. Each stretch
        /// between hard line breaks is a paragraph of its own and starts a row.
        ///
        /// `ref` is `.none` or what an earlier call returned for the same bytes,
        /// font, size and line height: while that line is cached the lookup reads
        /// nothing of the text. Otherwise one hash and one comparison find the line,
        /// and a miss shapes it and may evict the lines used longest ago. The
        /// reference is good for `measure` and `emit` until the next call that misses.
        ///
        /// The size is kept to a 64th of a pixel and a line height to a whole pixel.
        /// Asserts that `bytes.len` fits a `u32`, and in safe builds that `ref` is to
        /// a line of these bytes, font, size and line height.
        pub fn line(
            system: *Self,
            gpa: Allocator,
            ref: text.LineRef,
            bytes: []const u8,
            font: text.Font,
            px: f32,
            line_height: ?f32,
            properties: bidi.Properties,
        ) Error!text.LineRef {
            const size = system.keySize(px);
            const row_distance = system.rowDistance(line_height);
            if (system.lines.touch(ref)) {
                if (builtin.mode.runtimeSafety()) assert(system.lines.at(ref).isFor(bytes, if (system.fonts.get(font)) |matched| matched.first else font, size, row_distance, @as(u8, @bitCast(properties))));
                return ref;
            }
            const reading: u64 = @as(u8, @bitCast(properties));
            const key: LineCache.Key = .init(bytes, font, size, row_distance, reading);
            return system.lines.find(key, bytes) orelse system.shapeLine(gpa, key, bytes, properties);
        }

        /// Shapes the text of `key`, which has no line. Out of line, so that a text
        /// whose line is kept saves no register for it.
        noinline fn shapeLine(system: *Self, gpa: Allocator, key: LineCache.Key, bytes: []const u8, properties: bidi.Properties) Error!text.LineRef {
            const matched = system.fonts.getPtr(key.font) orelse try system.matchNew(gpa, key.font);
            if (matched.is_shared) return system.lineOfFirst(gpa, key, bytes, matched.first, properties);
            const face = matched.face;
            // Two sizes that share a key must shape alike.
            const shaped_px = @as(f32, @floatFromInt(key.size)) / 64;
            const fallbacks_before = system.fallbacks();
            const has_after_solidus = try system.shape(gpa, bytes, face, shaped_px, properties);
            const breaking: wrap.Breaking = if (has_after_solidus) (wrap.Breaking{}).withAfterSolidus() else .{};
            if (key.line_height == LineCache.font_line_height and system.fallbacks() != fallbacks_before) return system.insertFallback(gpa, key, bytes, face, shaped_px, breaking, .{}, true);
            const inserted = try system.lines.insert(gpa, key, bytes, .{
                .glyphs = system.glyphs.items,
                .breaks = system.breaks.items,
                .metrics = system.stack.metrics(face, shaped_px),
                .levels = system.glyph_levels.items,
                .base_level = system.base_level,
            });
            // Set after, so that `insert` stores only constants into the
            // way the line breaks, as `spacedLine` sets its flags.
            if (has_after_solidus) system.lines.at(inserted).breaking = breaking;
            return inserted;
        }

        /// Finds or shapes the text of `asked` under `first`, the font whose face
        /// that of the key shares. Out of line, as few fonts share a face.
        noinline fn lineOfFirst(system: *Self, gpa: Allocator, asked: LineCache.Key, bytes: []const u8, first: text.Font, properties: bidi.Properties) Error!text.LineRef {
            const key: LineCache.Key = .init(bytes, first, asked.size, asked.line_height, asked.reading);
            return system.lines.find(key, bytes) orelse system.shapeLine(gpa, key, bytes, properties);
        }

        /// Finds or shapes a text as `line` does, with its glyphs moved apart by
        /// `device` as `spacing.apply` moves them. The caller looks for a line it
        /// kept with `lines.touch` first. The key holds a hash of the spacing, so the
        /// same bytes with another spacing are another line. Out of line, as few
        /// texts set a spacing.
        pub noinline fn spacedLine(
            system: *Self,
            gpa: Allocator,
            bytes: []const u8,
            font: text.Font,
            px: f32,
            line_height: ?f32,
            properties: bidi.Properties,
            device: spacing.Device,
        ) Error!text.LineRef {
            const size = system.keySize(px);
            const reading: u64 = @as(u8, @bitCast(properties)) | (device.hash() << 8);
            const key: LineCache.Key = .init(bytes, font, size, system.rowDistance(line_height), reading);
            if (system.lines.find(key, bytes)) |found| return found;

            const face = try system.matchVariant(gpa, font, &device.variant);
            const first = try system.firstFont(gpa, font, face, &device.variant);
            if (!std.meta.eql(first, font)) return system.spacedLine(gpa, bytes, first, px, line_height, properties, device);
            const shaped_px = @as(f32, @floatFromInt(size)) / 64;
            const space: spacing.Space = if (spacing.needsSpace(bytes)) try system.spaceOf(gpa, face, shaped_px) else .{};
            const rooms = if (device.autospace != autospace.Autospace.none)
                try autospace.roomsOf(system, gpa, bytes, device.autospace, device.autospace_size, font, px)
            else
                null;
            system.opportunities.clearRetainingCapacity();
            const has_after_solidus = try line_break.opportunitiesUnder(gpa, bytes, device.breaks, &system.opportunities);
            const language = device.hyphenation.language;
            const has_patterns = language != .none and !device.breaks.is_nowrap and
                try line_break.hyphenate(gpa, bytes, 0, @intCast(bytes.len), language, device.hyphenation.limits, &system.opportunities, 0);
            if (vertical.combines(device.writing)) vertical.dropBreaksInside(device.writing, bytes, 0, @intCast(bytes.len), .{}, &system.opportunities);
            const fallbacks_before = system.fallbacks();
            system.has_kept_fallback = false;
            const levels: Levels = if (vertical.isUpright(device.writing)) .left_to_right else .{ .resolve = properties };
            try system.shapeSegments(gpa, bytes, face, shaped_px, levels, .{ .device = device, .space = space, .font = font, .has_patterns = has_patterns, .has_after_solidus = has_after_solidus });
            if (rooms) |found| try autospace.openLine(gpa, bytes, device.autospace, found, device.writing.mode.isVertical(), system.glyphs.items, system.breaks.items);
            if (device.indent != 0) spacing.indentLines(device, system.base_level & 1 == 1, system.glyphs.items, system.glyph_levels.items, system.breaks.items);
            var breaking: wrap.Breaking = .{ .emergency = device.breaks.emergency, .style = device.style };
            if (has_patterns) breaking = breaking.withPatterns();
            if (has_after_solidus) breaking = breaking.withAfterSolidus();
            const inserted = if (key.line_height == LineCache.font_line_height and (system.has_kept_fallback or system.fallbacks() != fallbacks_before))
                try system.insertFallback(gpa, key, bytes, face, shaped_px, breaking, device.writing, true)
            else
                try system.lines.insert(gpa, key, bytes, .{
                    .glyphs = system.glyphs.items,
                    .breaks = system.breaks.items,
                    .metrics = system.metricsFrom(face, shaped_px, device.writing),
                    .is_central = vertical.isCentral(device.writing),
                    .levels = system.glyph_levels.items,
                    .base_level = system.base_level,
                    .breaking = breaking,
                });
            // Set after, so that `insert` stores only constants into the
            // flags, as it did before there were any.
            system.lines.at(inserted).is_own = device.own != 0;
            system.lines.at(inserted).is_nowrap = device.breaks.is_nowrap;
            return inserted;
        }

        /// Keeps the glyphs just shaped as the line of `bytes` under `key`, for a text
        /// the stack drew partly in faces other than `face`, with metrics at `px` that
        /// hold every face, marked as `has_fallback`. A line that `cuts_rows` keeps
        /// each stretch in another face too, so that only the rows holding one grow.
        /// Out of line, as few lines need it.
        noinline fn insertFallback(system: *Self, gpa: Allocator, key: LineCache.Key, bytes: []const u8, face: text.FontId, px: f32, breaking: wrap.Breaking, writing: Writing, comptime cuts_rows: bool) Error!text.LineRef {
            const inserted = try system.lines.insert(gpa, key, bytes, .{
                .glyphs = system.glyphs.items,
                .breaks = system.breaks.items,
                .metrics = system.fallbackMetrics(face, px, writing),
                .is_central = vertical.isCentral(writing),
                .levels = system.glyph_levels.items,
                .base_level = system.base_level,
                .breaking = breaking,
            });
            system.lines.at(inserted).has_fallback = true;
            if (cuts_rows) try system.lines.growRows(gpa, system.lines.at(inserted), .{
                .own = system.metricsFrom(face, px, writing),
                .is_central = vertical.isCentral(writing),
                .fallbacks = try system.fallbackRuns(gpa, face, px, writing),
            });
            return inserted;
        }

        /// Whether the stack counts the runs it draws in a face other than
        /// the one asked for, which a line whose height is the font's grows
        /// to (CSS 2.2 §10.8). A stack that counts none compiles none of it.
        pub const counts_fallbacks = @hasDecl(Stack, "fallbacks");

        /// The stack's count of the runs it drew in a face other than the
        /// one asked for, or 0 for a stack that counts none.
        fn fallbacks(system: *Self) u32 {
            if (comptime !counts_fallbacks) return 0;
            return system.stack.fallbacks();
        }

        /// The metrics of `face` at `px` for the line whose glyphs are in
        /// `glyphs`, part of which the stack drew in other faces, grown so
        /// that the line holds each face's ascent and descent with half its
        /// line gap above and below, as WebKitGTK builds a line box of
        /// `line-height: normal` from every font that draws in it (CSS 2.2
        /// §10.8, css-inline-3 §4.2). The gap stays that of `face`.
        fn fallbackMetrics(system: *Self, face: text.FontId, px: f32, writing: Writing) text.Metrics {
            const own = system.metricsFrom(face, px, writing);
            const is_central = vertical.isCentral(writing);
            var grown = vertical.grown(own, own, is_central);
            var last = face;
            for (system.glyphs.items) |glyph| {
                if (glyph.font == last or glyph.font == face) continue;
                last = glyph.font;
                const reach = vertical.grown(own, system.metricsFrom(glyph.font, px, writing), is_central);
                grown = .{ @max(grown[0], reach[0]), @max(grown[1], reach[1]) };
            }
            return .{ .ascent = grown[0], .descent = grown[1], .line_gap = own.line_gap };
        }

        /// Each stretch of the glyphs just shaped that the stack drew in a
        /// face other than `face`, with the ascent and the descent that a
        /// row holding it takes at `px`, as `fallbackMetrics` grows a line
        /// for every face. The stretches are the system's until the next
        /// call.
        fn fallbackRuns(system: *Self, gpa: Allocator, face: text.FontId, px: f32, writing: Writing) Allocator.Error![]const LineCache.Fallback {
            const own = system.metricsFrom(face, px, writing);
            const is_central = vertical.isCentral(writing);
            system.fallback_runs.clearRetainingCapacity();
            const glyphs = system.glyphs.items;
            var at: usize = 0;
            while (at < glyphs.len) {
                const font = glyphs[at].font;
                if (font.face() == face) {
                    at += 1;
                    continue;
                }
                var end = at + 1;
                while (end < glyphs.len and glyphs[end].font == font) end += 1;
                const ascent, const descent = vertical.grown(own, system.metricsFrom(font, px, writing), is_central);
                try system.fallback_runs.append(gpa, .{ .first = @intCast(at), .end = @intCast(end), .ascent = ascent, .descent = descent });
                at = end;
            }
            return system.fallback_runs.items;
        }

        /// The top and the bottom, from its baseline in device pixels, of a
        /// line of `line-height: normal` in `face` at `px` that `other` draws
        /// part of, as `fallbackMetrics` grows one, in a text of `writing`. Null
        /// where `other` has the metrics of `face`, as the first face of a list
        /// has the list's.
        pub fn fallbackBounds(system: *Self, face: text.FontId, other: text.FontId, px: f32, writing: Writing) ?[2]f32 {
            if (face == other.face()) return null;
            const shaped_px = @as(f32, @floatFromInt(system.keySize(px))) / 64;
            const own = system.metricsFrom(face, shaped_px, writing);
            const found = system.metricsFrom(other, shaped_px, writing);
            if (std.meta.eql(own, found)) return null;
            const is_central = vertical.isCentral(writing);
            const ascent, const descent = vertical.grown(own, found, is_central);
            const gap = @round(own.line_gap);
            const above = vertical.halfGap(gap, is_central);
            return .{ -ascent - above, descent + (gap - above) };
        }

        /// A number for `spacing.Device.own` that no line had before.
        pub fn nextOwn(system: *Self) u32 {
            system.owns +%= 1;
            if (system.owns == 0) system.owns = 1;
            return system.owns;
        }

        /// A space in `face` at `px` device pixels, which a tab and a word
        /// spacing's share read: its advance, and the glyph a tab shows.
        fn spaceOf(system: *Self, gpa: Allocator, face: text.FontId, px: f32) Error!spacing.Space {
            system.glyphs.clearRetainingCapacity();
            try system.stack.shape(gpa, " ", face, px, .left_to_right, &system.glyphs);
            var space: spacing.Space = .{ .font = face };
            for (system.glyphs.items) |glyph| space.advance += glyph.advance;
            if (system.glyphs.items.len != 0) {
                space.glyph = system.glyphs.items[0].glyph;
                space.font = system.glyphs.items[0].font;
            }
            return space;
        }

        /// Finds or shapes a stretch of a paragraph's text, `bytes`, in a font at `px`
        /// device pixels, as `line` does a text. `opportunities` are what
        /// `line_break.opportunities` gave for the whole paragraph, in which the
        /// stretch starts at byte `start`, and the line keeps only the mandatory
        /// breaks. Its key is its own, so a text with the same bytes finds its own line.
        ///
        /// `levels` are the UAX #9 levels of each byte of the stretch, or empty when
        /// all of the paragraph's are 0. The stretch is shaped in a run for each
        /// level, and its key holds a hash of them.
        pub fn item(
            system: *Self,
            gpa: Allocator,
            bytes: []const u8,
            font: text.Font,
            px: f32,
            opportunities: []const line_break.Break,
            start: u32,
            levels: []const bidi.Level,
        ) Error!text.LineRef {
            return system.shapeItem(gpa, bytes, font, px, opportunities, start, levels, null);
        }

        /// Finds or shapes a stretch of a paragraph's text as `item` does,
        /// with its glyphs moved apart by `device`, as `spacedLine` moves a
        /// text's. Its key holds a hash of the spacing beside that of the
        /// levels. A tab's stops count from the start of the stretch. Out of
        /// line, as few runs set a spacing.
        pub noinline fn spacedItem(
            system: *Self,
            gpa: Allocator,
            bytes: []const u8,
            font: text.Font,
            px: f32,
            opportunities: []const line_break.Break,
            start: u32,
            levels: []const bidi.Level,
            device: spacing.Device,
        ) Error!text.LineRef {
            return system.shapeItem(gpa, bytes, font, px, opportunities, start, levels, device);
        }

        /// `item` and `spacedItem`, the first with no spacing, which the
        /// compiler knows, so that `item` compiles as it did before a
        /// spacing could move its glyphs.
        inline fn shapeItem(
            system: *Self,
            gpa: Allocator,
            bytes: []const u8,
            font: text.Font,
            px: f32,
            opportunities: []const line_break.Break,
            start: u32,
            levels: []const bidi.Level,
            device: ?spacing.Device,
        ) Error!text.LineRef {
            const size = system.keySize(px);
            const levels_hash: u64 = if (levels.len == 0) 0 else std.hash.Wyhash.hash(1, levels);
            const reading = if (device) |found| levels_hash ^ found.hash() else levels_hash;
            const key: LineCache.Key = .init(bytes, font, size, LineCache.paragraph_item, reading);
            if (system.lines.find(key, bytes)) |found| return found;

            const face = if (device) |found| spaced: {
                const face = try system.matchVariant(gpa, font, &found.variant);
                const first = try system.firstFont(gpa, font, face, &found.variant);
                if (!std.meta.eql(first, font)) return system.spacedItem(gpa, bytes, first, px, opportunities, start, levels, found);
                break :spaced face;
            } else plain: {
                const matched = try system.matchKept(gpa, font);
                if (matched.is_shared) return system.item(gpa, bytes, matched.first, px, opportunities, start, levels);
                break :plain matched.face;
            };
            const shaped_px = @as(f32, @floatFromInt(size)) / 64;
            const spaced: ?Spaced = if (device) |found| .{
                .device = found,
                .space = if (spacing.needsSpace(bytes)) try system.spaceOf(gpa, face, shaped_px) else .{},
                .font = font,
            } else null;
            system.opportunities.clearRetainingCapacity();
            const end = start + @as(u32, @intCast(bytes.len));
            const first = std.sort.lowerBound(line_break.Break, opportunities, start + 1, orderBreak);
            for (opportunities[first..]) |opportunity| {
                if (opportunity.offset > end) break;
                if (!opportunity.mandatory) continue;
                try system.opportunities.append(gpa, .{ .offset = opportunity.offset - start, .mandatory = true });
            }
            const fallbacks_before = system.fallbacks();
            if (device != null) system.has_kept_fallback = false;
            if (levels.len == 0) {
                try system.shapeSegments(gpa, bytes, face, shaped_px, .left_to_right, spaced);
            } else {
                try system.shapeSegments(gpa, bytes, face, shaped_px, .{ .given = levels }, spaced);
            }
            if (system.fallbacks() != fallbacks_before or (device != null and system.has_kept_fallback)) return system.insertFallback(gpa, key, bytes, face, shaped_px, .{}, if (device) |found| found.writing else .{}, false);
            return system.lines.insert(gpa, key, bytes, .{
                .glyphs = system.glyphs.items,
                .breaks = system.breaks.items,
                .metrics = system.stack.metrics(face, shaped_px),
                .levels = system.glyph_levels.items,
                .base_level = system.base_level,
            });
        }

        fn orderBreak(offset: u32, opportunity: line_break.Break) std.math.Order {
            return std.math.order(offset, opportunity.offset);
        }

        /// Gives a line the ellipsis of its font at its size, which a cut
        /// with `ellipsis` needs. The first line of a font and a size shapes
        /// it, and every later one copies what that shaped.
        ///
        /// The ellipsis is U+2026, or "..." when the font has no glyph for
        /// it.
        pub fn shapeEllipsis(system: *Self, gpa: Allocator, ref: text.LineRef) Error!void {
            const cached = system.lines.at(ref);
            if (cached.ellipsis_width != null) {
                // Once a line has its ellipsis, every text that finds it
                // returns here, which LLVM otherwise laid out a jump longer
                // in `element.find`.
                @branchHint(.likely);
                return;
            }
            cached.ellipsis_width = (try system.shapeMark(gpa, &system.ellipses, cached.key, &.{ "\u{2026}", "..." })).width;
        }

        /// Gives a line of `writing` `string`, a string of `text-overflow`, in its
        /// font at its size, in place of the ellipsis that `shapeEllipsis` gives
        /// one.
        pub noinline fn shapeOverflow(system: *Self, gpa: Allocator, ref: text.LineRef, string: *const Side, writing: Writing) Error!void {
            const line_key = system.lines.at(ref).key;
            const direction: bidi.Direction = .ofLevel(system.lines.at(ref).base_level);
            const key: StringKey = .{ .font = line_key.font, .size = line_key.size, .direction = direction, .string = string.*, .writing = writing };
            const index = system.strings.find(key) orelse shaped: {
                try system.strings.ensureUnusedCapacity(gpa, &system.lines);
                const px = @as(f32, @floatFromInt(key.size)) / system.key_scale;
                const mark = try system.shapeString(gpa, string.mark().string, key.font, px, direction, writing);
                break :shaped system.strings.putAssumeCapacity(gpa, key, .{ .glyphs = try gpa.dupe(text.ShapedGlyph, mark.glyphs), .width = mark.width });
            };
            // Shaping the string may have moved the line.
            const cached = system.lines.at(ref);
            cached.string_mark = @intCast(index + 1);
            cached.ellipsis_width = system.strings.at(index).width;
        }

        /// The glyphs of `string` in `font` at `px` device pixels, as a
        /// paragraph of its own of `writing` that reads in `direction`, each
        /// where it stands along the line from the string's left. They are the
        /// system's until the next call that shapes or places.
        pub noinline fn shapeString(system: *Self, gpa: Allocator, string: []const u8, font: text.Font, px: f32, direction: bidi.Direction, writing: Writing) Error!wrap.Ellipsis {
            if (string.len == 0) return .empty;
            const cached = system.lines.at(try system.stringLine(gpa, string, font, px, direction, writing));
            if (cached.levels.len == 0) return .{ .glyphs = cached.glyphs, .width = cached.whole.w };
            const len = cached.glyphs.len;
            try system.placed.resize(gpa, len);
            @memcpy(system.placed.items, cached.glyphs);
            try system.row_levels.resize(gpa, len);
            LineCache.lineLevels(cached.text, cached.glyphs, cached.levels, cached.base_level, system.row_levels.items);
            const order = try gpa.alloc(u32, len);
            defer gpa.free(order);
            bidi.reorder(system.row_levels.items, order);
            // Each glyph keeps its offset from its pen, as a paragraph's
            // `Lines.placeReordered` places them, whose pens sum alike.
            var pen: f32 = 0;
            for (cached.glyphs, system.placed.items, cached.levels) |glyph, *placed, level| {
                placed.x = if (level & 1 == 1) pen - glyph.x else glyph.x - pen;
                pen += glyph.advance;
            }
            pen = 0;
            for (order) |g| {
                system.placed.items[g].x += pen;
                pen += cached.glyphs[g].advance;
            }
            return .{ .glyphs = system.placed.items, .width = cached.whole.w };
        }

        /// `mark` as it stands beside a text in `font` at `px` device pixels: in
        /// that font at half the size, or in the face that has its glyph, with
        /// that face's ascent and descent (css-text-decor-4 §3.1). The glyphs are
        /// the system's until it forgets its fonts. May move the cached lines.
        pub noinline fn shapeEmphasis(system: *Self, gpa: Allocator, mark: *const emphasis.Mark, font: text.Font, px: f32, around: Writing) Error!emphasis.Shaped {
            if (mark.len == 0) return .{};
            const half = px / 2;
            const writing = emphasis.writingOf(around);
            const key: EmphasisKey = .{ .font = font, .size = system.keySize(half), .mark = mark.*, .writing = writing };
            if (system.emphases.get(key)) |shaped| return shaped;
            try system.emphases.ensureUnusedCapacity(gpa, 1);
            const drawn = try system.shapeString(gpa, mark.slice(), font, half, .left_to_right, writing);
            const glyphs = try gpa.dupe(text.ShapedGlyph, drawn.glyphs);
            errdefer gpa.free(glyphs);
            const cached = system.lines.at(try system.stringLine(gpa, mark.slice(), font, half, .left_to_right, writing));
            const ascent = cached.rowBaseline(0);
            const shaped: emphasis.Shaped = .{
                .glyphs = glyphs,
                .size = key.size,
                .width = drawn.width,
                .ascent = ascent,
                .descent = cached.whole.h - ascent,
            };
            system.emphases.putAssumeCapacity(key, shaped);
            return shaped;
        }

        /// The ellipsis that `shapeEllipsis` gave `cached`, or the string that
        /// `shapeOverflow` did, or a mark of no glyph for a line it gave none.
        inline fn ellipsisOf(system: *const Self, cached: *const LineCache.Line) wrap.Ellipsis {
            if (cached.string_mark != 0) return system.strings.at(cached.string_mark - 1);
            return system.ellipses.get(.{ .font = cached.key.font, .size = cached.key.size }) orelse .empty;
        }

        /// Gives a line whose rows show a hyphen the hyphen of its font at its size,
        /// as `shapeEllipsis` gives one its ellipsis: the string of `character`, or
        /// for `auto` U+2010, or "-" when the font has no glyph for it, with its
        /// characters `letter` device pixels apart. The line is of `writing`.
        pub fn shapeHyphen(system: *Self, gpa: Allocator, ref: text.LineRef, character: Character, letter: f32, writing: Writing) Error!void {
            const line_key = system.lines.at(ref).key;
            if (system.lines.at(ref).hyphen_mark != 0) return;
            const key: HyphenKey = .{ .font = line_key.font, .size = line_key.size, .letter = @bitCast(letter), .character = character, .writing = writing };
            const index = system.hyphens.find(key) orelse shaped: {
                try system.hyphens.ensureUnusedCapacity(gpa, &system.lines);
                const mark = if (writing.mode.isVertical())
                    try system.turnedMarkOf(gpa, key.font, key.size, character.slice() orelse "\u{2010}", letter, writing)
                else if (character.slice()) |string|
                    try system.markOf(gpa, key.font, key.size, &.{string}, letter)
                else
                    try system.markOf(gpa, key.font, key.size, &.{ "\u{2010}", "-" }, letter);
                break :shaped system.hyphens.putAssumeCapacity(gpa, key, mark);
            };
            // Shaping the hyphen may have moved the line.
            const cached = system.lines.at(ref);
            cached.hyphen_mark = @intCast(index + 1);
            cached.hyphen_width = system.hyphens.at(index).width;
            // A row ends at a soft hyphen only where the hyphen fits after
            // it, as at a break by the patterns, which `wrap.cutRows`
            // checks for a line that holds such a break.
            if (wrap.markSoftHyphens(cached.text, cached.glyphs, cached.breaks)) cached.breaking = cached.breaking.withPatterns();
        }

        /// The hyphen that `shapeHyphen` gave `cached`, or one of no glyph
        /// for a line it gave none.
        pub fn hyphenOf(system: *const Self, cached: *const LineCache.Line) wrap.Ellipsis {
            if (cached.hyphen_mark == 0) return .empty;
            return system.hyphens.at(cached.hyphen_mark - 1);
        }

        /// The mark of `marks` for the font and the size of `line_key`,
        /// shaped from the first of `candidates` whose glyphs the font has
        /// the first time it is asked for.
        fn shapeMark(
            system: *Self,
            gpa: Allocator,
            marks: *std.hash_map.Auto(EllipsisKey, wrap.Ellipsis),
            line_key: LineCache.Key,
            candidates: []const []const u8,
        ) Error!wrap.Ellipsis {
            const key: EllipsisKey = .{ .font = line_key.font, .size = line_key.size };
            if (marks.get(key)) |mark| return mark;
            try marks.ensureUnusedCapacity(gpa, 1);
            const mark = try system.markOf(gpa, key.font, key.size, candidates, 0);
            marks.putAssumeCapacity(key, mark);
            return mark;
        }

        /// The line that `string` makes as a paragraph of its own of `writing` that
        /// reads in `direction`.
        fn stringLine(system: *Self, gpa: Allocator, string: []const u8, font: text.Font, px: f32, direction: bidi.Direction, writing: Writing) Error!text.LineRef {
            if (!writing.mode.isVertical()) return system.line(gpa, .none, string, font, px, null, .{ .direction = direction });
            return system.spacedLine(gpa, string, font, px, null, .{ .direction = direction }, .{ .writing = .{ .mode = writing.mode, .orientation = writing.orientation } });
        }

        /// `markOf` for `string` in a line of `writing`, which is vertical.
        noinline fn turnedMarkOf(system: *Self, gpa: Allocator, font: text.Font, size: u32, string: []const u8, letter: f32, writing: Writing) Error!wrap.Ellipsis {
            const shaped = try system.shapeString(gpa, string, font, @as(f32, @floatFromInt(size)) / system.key_scale, .left_to_right, writing);
            const glyphs = try gpa.dupe(text.ShapedGlyph, shaped.glyphs);
            if (letter != 0) wrap.spaceMark(glyphs, letter);
            return .fromGlyphs(glyphs);
        }

        /// The glyphs of the first of `candidates` that `font` has every
        /// glyph for, at the size `size` in 64ths of a device pixel, or of
        /// the last, which the caller owns. Its characters stand `letter`
        /// device pixels apart.
        fn markOf(system: *Self, gpa: Allocator, font: text.Font, size: u32, candidates: []const []const u8, letter: f32) Error!wrap.Ellipsis {
            const face = try system.matchFont(gpa, font);
            const px = @as(f32, @floatFromInt(size)) / 64;
            system.glyphs.clearRetainingCapacity();
            for (candidates) |candidate| {
                if (candidate.len == 0) continue;
                system.glyphs.clearRetainingCapacity();
                try system.stack.shape(gpa, candidate, face, px, .left_to_right, &system.glyphs);
                // Glyph 0 is the one a font draws for a code point it lacks.
                for (system.glyphs.items) |glyph| {
                    if (glyph.glyph == 0) break;
                } else break;
            }
            if (letter != 0) wrap.spaceMark(system.glyphs.items, letter);
            return .fromGlyphs(try gpa.dupe(text.ShapedGlyph, system.glyphs.items));
        }

        /// The size of a line in device pixels, its rows cut by `cut` for a box
        /// `width` device pixels wide, or only at hard breaks and `cut.max_rows` when
        /// null. Cutting never shapes, and the rows for the last width and cut are
        /// kept. The width is whole pixels, without the white space at a wrapped
        /// row's end. Asserts that a cut with an ellipsis comes after `shapeEllipsis`.
        pub fn measure(system: *Self, ref: text.LineRef, width: ?f32, cut: wrap.Cut) geometry.Size {
            return system.lines.at(ref).measure(width, cut);
        }

        /// Appends the glyphs of a line to `out` as glyph and image records, with the
        /// rows cut by `cut` for `options.width` as `measure` cuts them. The first
        /// emit asks the atlas for each glyph, which queues new texels in `target`,
        /// and keeps the records, and a later one copies them until the rows, the
        /// scale or the atlas's generation change. When `atlas.generation` changed
        /// across the call, every glyph record emitted before is stale. Fails with
        /// `error.AtlasFull` when the line alone needs more room than the atlas has.
        pub fn emit(
            system: *Self,
            gpa: Allocator,
            ref: text.LineRef,
            options: text.EmitOptions,
            target: *scene.Scene,
            out: *std.ArrayList(scene.Record),
        ) Error!void {
            assert(options.scale > 0);
            const cached = system.lines.at(ref);
            cached.cut(options.width, options.cut);
            if (cached.records_scale != options.scale or cached.records_generation != system.atlas.generation or !cached.records_corner.eql(options.corner)) {
                try system.makeRecords(gpa, cached, options.scale, options.corner, target, .horizontal_tb, false);
            }
            const records = cached.records[0..cached.record_count];
            try scene.ensureUnusedRecords(out, gpa, records.len);
            placeRecords(out.addManyAsSliceAssumeCapacity(records.len), records, options.origin, options.color);
        }

        /// `emit` for a line of a text of `mode`, which is vertical.
        /// `options.origin` is the corner where the flow of its box starts, as
        /// `vertical.cornerOf` finds it, and `options.width` the length of the
        /// line. Out of line, as few texts are vertical.
        pub noinline fn emitVertical(
            system: *Self,
            gpa: Allocator,
            ref: text.LineRef,
            mode: WritingMode,
            options: text.EmitOptions,
            target: *scene.Scene,
            out: *std.ArrayList(scene.Record),
        ) Error!void {
            assert(options.scale > 0);
            assert(mode.isVertical());
            const cached = system.lines.at(ref);
            cached.cut(options.width, options.cut);
            if (cached.records_scale != options.scale or cached.records_generation != system.atlas.generation or !cached.records_corner.eql(options.corner)) {
                try system.makeRecords(gpa, cached, options.scale, options.corner, target, mode, true);
            }
            const records = cached.records[0..cached.record_count];
            try scene.ensureUnusedRecords(out, gpa, records.len);
            placeRecords(out.addManyAsSliceAssumeCapacity(records.len), records, options.origin, options.color);
        }

        /// A line height in device pixels as a line's key holds it, at the
        /// text scale.
        fn rowDistance(system: *const Self, line_height: ?f32) u32 {
            const distance = (line_height orelse return LineCache.font_line_height) * system.key_scale;
            const max_distance = 1 << 31;
            return @round(if (distance < max_distance) distance else max_distance);
        }

        /// The metrics of `face` at `px` from the baseline of a line of
        /// `writing`. The size is as the stack takes it, after the text scale.
        fn metricsFrom(system: *Self, face: text.FontId, px: f32, writing: Writing) text.Metrics {
            const metrics = system.stack.metrics(face.face(), px);
            return if (vertical.isCentral(writing)) vertical.centered(metrics) else metrics;
        }

        /// The vertical metrics of `face`, which `matchFont` or `matchVariant`
        /// found, at `px` device pixels, as the stack reports them.
        pub fn fontMetrics(system: *Self, face: text.FontId, px: f32) text.Metrics {
            return system.stack.metrics(face, px * system.text_scale);
        }

        /// The x-height of `face` at `px` device pixels: what a stack that
        /// declares `xHeight` reports, or half the size, as css-values-4
        /// takes `1ex` to be when a font gives no x-height.
        pub fn xHeight(system: *Self, face: text.FontId, px: f32) f32 {
            if (comptime !@hasDecl(Stack, "xHeight")) return px * system.text_scale / 2;
            return system.stack.xHeight(face, px * system.text_scale);
        }

        /// How far above the zero of the glyphs of `face` its `baseline` is, at
        /// `px` device pixels: as a stack that declares `baselines` reports it, or
        /// as css-inline-3's appendix A.2 makes it up. Asserts that it is not
        /// `auto`.
        pub fn baselineHeight(system: *Self, face: text.FontId, px: f32, baseline: text.Baseline) f32 {
            return system.stackBaselineHeight(face, px * system.text_scale, baseline);
        }

        /// `baselineHeight` with the size as the stack takes it, after the text
        /// scale.
        fn stackBaselineHeight(system: *Self, face: text.FontId, px: f32, baseline: text.Baseline) f32 {
            const metrics = system.stack.metrics(face, px);
            const x_height = if (comptime @hasDecl(Stack, "xHeight")) system.stack.xHeight(face, px) else px / 2;
            const own: text.Baselines = if (comptime @hasDecl(Stack, "baselines"))
                system.stack.baselines(face, px)
            else
                .{ .mathematical = x_height / 2, .hanging = 0.6 * px };
            // The ascent and the descent stand in for the square of an ideograph.
            const square = own.ideographic orelse .{ -@round(metrics.descent), @round(metrics.ascent) };
            return switch (baseline) {
                .auto => unreachable,
                .alphabetic => own.alphabetic,
                .ideographic => square[0],
                .central => (square[0] + square[1]) / 2,
                .mathematical => own.mathematical,
                .hanging => own.hanging,
                .middle => (own.alphabetic + x_height) / 2,
                .text_top => @round(metrics.ascent),
                .text_bottom => -@round(metrics.descent),
            };
        }

        /// Whether a face puts its alphabetic baseline off the zero of its
        /// glyphs, as a stack with the field `raises_alphabetic` says.
        pub fn raisesAlphabetic(system: *const Self) bool {
            return if (comptime @hasField(Stack, "raises_alphabetic")) system.stack.raises_alphabetic else false;
        }

        /// The advance of "0" in `face` at `px` device pixels: what a stack
        /// that declares `zeroAdvance` reports, or what the face of its family
        /// list that draws it gives, or half the size, as css-values-4 takes
        /// `1ch` to be when none has the character.
        pub fn zeroAdvance(system: *Self, gpa: Allocator, face: text.FontId, px: f32) Error!f32 {
            const scaled = px * system.text_scale;
            if (comptime !@hasDecl(Stack, "zeroAdvance")) return scaled / 2;
            if (system.stack.zeroAdvance(face, scaled)) |advance| return advance;
            return try system.listedZeroAdvance(gpa, face, scaled, .{}) orelse (scaled / 2);
        }

        /// `zeroAdvance` down a line in which "0" stands upright, or the size
        /// when no face of the list has the character.
        pub fn uprightZeroAdvance(system: *Self, gpa: Allocator, face: text.FontId, px: f32) Error!f32 {
            const scaled = px * system.text_scale;
            return try system.listedZeroAdvance(gpa, face, scaled, .{ .is_upright = true }) orelse scaled;
        }

        /// The advance of "0" at `px` device pixels in the face that draws it for
        /// a run in `face` shaped with `options`, or null when that is an
        /// installed font outside the family list, or none.
        fn listedZeroAdvance(system: *Self, gpa: Allocator, face: text.FontId, px: f32, options: text.ShapeOptions) Error!?f32 {
            const advance = try system.drawnAdvance(gpa, "0", face, px, options) orelse return null;
            if (comptime @hasDecl(Stack, "isListed")) {
                if (!system.stack.isListed(face, system.glyphs.items[0].font.face())) return null;
            }
            return advance;
        }

        /// The advance of "水" in `face` at `px` device pixels, from the
        /// face that draws it, down the line when it stands upright, or the
        /// size, as css-values-4 takes `1ic` to be when no face has the
        /// character.
        pub fn waterAdvance(system: *Self, gpa: Allocator, face: text.FontId, px: f32, is_upright: bool) Error!f32 {
            const scaled = px * system.text_scale;
            return try system.drawnAdvance(gpa, "水", face, scaled, .{ .is_upright = is_upright }) orelse scaled;
        }

        /// The advance of `character` at `px` device pixels in the face that
        /// draws it for a run in `face` shaped with `options`, or null when
        /// none has it.
        fn drawnAdvance(system: *Self, gpa: Allocator, character: []const u8, face: text.FontId, px: f32, options: text.ShapeOptions) Error!?f32 {
            system.glyphs.clearRetainingCapacity();
            if (comptime @hasDecl(Stack, "shapeWith")) {
                try system.stack.shapeWith(gpa, character, face, px, .left_to_right, options, &system.glyphs);
            } else {
                if (options.is_upright) return null;
                try system.stack.shape(gpa, character, face, px, .left_to_right, &system.glyphs);
            }
            if (system.glyphs.items.len != 1 or system.glyphs.items[0].glyph == 0) return null;
            return system.glyphs.items[0].advance;
        }

        /// The height of the capitals of `face` at `px` device pixels: what
        /// a stack that declares `capHeight` reports, or the ascent, as
        /// css-values-4 takes `1cap` to be when a font gives none.
        pub fn capHeight(system: *Self, face: text.FontId, px: f32) f32 {
            const scaled = px * system.text_scale;
            if (comptime @hasDecl(Stack, "capHeight")) {
                if (system.stack.capHeight(face, scaled)) |height| return height;
            }
            return system.stack.metrics(face, scaled).ascent;
        }

        /// Where the underline and the strikeout of `face` go at `px` device
        /// pixels, as a stack that declares `decorationMetrics` reports
        /// them, or none, which leaves the lines where the font size puts
        /// them.
        pub fn decorationMetrics(system: *Self, face: text.FontId, px: f32) text.DecorationMetrics {
            if (comptime !@hasDecl(Stack, "decorationMetrics")) return .{};
            return system.stack.decorationMetrics(face, px * system.text_scale);
        }

        /// The face for `font`, which the system keeps once the stack found it.
        pub fn matchFont(system: *Self, gpa: Allocator, font: text.Font) Error!text.FontId {
            return (try system.matchKept(gpa, font)).face;
        }

        /// What `matchFont` keeps of `font`, valid until it matches another font.
        fn matchKept(system: *Self, gpa: Allocator, font: text.Font) Error!*const Matched {
            return system.fonts.getPtr(font) orelse system.matchNew(gpa, font);
        }

        /// Asks the stack for `font`, and keeps what it matched. Out of line, as a
        /// font asks once.
        noinline fn matchNew(system: *Self, gpa: Allocator, font: text.Font) Error!*const Matched {
            try system.fonts.ensureUnusedCapacity(gpa, 1);
            const face = try system.stack.matchFont(font);
            var others = system.fonts.valueIterator();
            const matched: Matched = while (others.next()) |other| {
                if (other.face == face) break .{ .face = face, .is_shared = true, .first = other.first };
            } else .{ .face = face, .is_shared = false, .first = font };
            const kept = system.fonts.getOrPutAssumeCapacity(font);
            kept.value_ptr.* = matched;
            return kept.value_ptr;
        }

        /// The font that keeps the lines of `font` under `variant`, which gave it
        /// `face`: the first of those with one face, where the variant gives that
        /// one `face` too.
        noinline fn firstFont(system: *Self, gpa: Allocator, font: text.Font, face: text.FontId, variant: *const text.Variant) Error!text.Font {
            if (!variant.choosesFace()) return (try system.matchKept(gpa, font)).first;
            if (comptime !@hasDecl(Stack, "matched")) return font;
            // The marks of a line are in the face that its font has with no
            // variant, which the stack may never have opened.
            if (system.stack.matched(font, &.{}) == null) return font;
            const first = (try system.matchKept(gpa, font)).first;
            return if (system.stack.matched(first, variant) == face) first else font;
        }

        /// The face for `font` and a variant, which a stack that declares
        /// `matchVariant` chooses and caches. A variant that chooses no face
        /// of its own, and a stack without it, take the font's face.
        pub fn matchVariant(system: *Self, gpa: Allocator, font: text.Font, variant: *const text.Variant) Error!text.FontId {
            if (comptime @hasDecl(Stack, "matchVariant")) {
                if (variant.choosesFace()) return system.stack.matchVariant(font, variant);
            }
            return system.matchFont(gpa, font);
        }

        /// Whether so many faces are open that `closeFaces` may find some of no
        /// use, which a stack that declares it says.
        pub inline fn isCrowded(system: *const Self) bool {
            return if (comptime @hasDecl(Stack, "closeFaces")) system.stack.isCrowded() else false;
        }

        /// Adds to `faces` the face that a text in `font` and `variant` asks for,
        /// where it is open.
        pub fn noteMatched(system: *const Self, faces: *text.FaceSet, font: text.Font, variant: *const text.Variant) void {
            if (comptime !@hasDecl(Stack, "matched")) return;
            if (system.stack.matched(font, variant)) |face| faces.set(@backingInt(face));
        }

        /// Adds to `faces` the face of each glyph of a line and of the marks that its
        /// rows show.
        pub fn noteLine(system: *const Self, faces: *text.FaceSet, cached: *const LineCache.Line) void {
            for (system.shownBy(cached)) |glyphs| text.noteFaces(faces, glyphs);
        }

        /// Adds to `faces` those of the emphasis marks beside the texts in `font`.
        pub fn noteEmphases(system: *const Self, faces: *text.FaceSet, font: text.Font) void {
            for (system.emphases.keys(), system.emphases.values()) |key, mark| {
                if (std.meta.eql(key.font, font)) text.noteFaces(faces, mark.glyphs);
            }
        }

        fn shownBy(system: *const Self, cached: *const LineCache.Line) [3][]const text.ShapedGlyph {
            const ellipsis: wrap.Ellipsis = if (cached.ellipsis_width != null) system.ellipsisOf(cached) else .empty;
            return .{ cached.glyphs, ellipsis.glyphs, system.hyphenOf(cached).glyphs };
        }

        /// The lines that show nothing of a face outside `faces`.
        const Open = struct {
            system: *const Self,
            faces: *const text.FaceSet,

            fn keeps(open: Open, cached: *const LineCache.Line) bool {
                for (open.system.shownBy(cached)) |glyphs| if (!text.hasFaces(open.faces, glyphs)) return false;
                return true;
            }
        };

        /// Closes the faces that nothing in `faces` and no face that stays needs, and
        /// lets go of the lines, the marks and the glyphs drawn in one. A text whose
        /// line went is shaped again when it is next drawn.
        pub fn closeFaces(system: *Self, gpa: Allocator, faces: *text.FaceSet) Allocator.Error!void {
            if (comptime !@hasDecl(Stack, "closeFaces")) return;
            try system.stack.closeFaces(faces);
            // A line names its marks, so it goes before them.
            system.lines.retain(gpa, @as(Open, .{ .system = system, .faces = faces }), Open.keeps);
            system.hyphens.retainFaces(gpa, faces);
            system.strings.retainFaces(gpa, faces);
            const ellipsis_count = system.ellipses.count();
            var ellipses = system.ellipses.iterator();
            while (ellipses.next()) |entry| {
                if (text.hasFaces(faces, entry.value_ptr.glyphs)) continue;
                gpa.free(entry.value_ptr.glyphs);
                system.ellipses.removeByPtr(entry.key_ptr);
            }
            if (system.ellipses.count() != ellipsis_count) system.ellipses.rehash();
            var i = system.emphases.count();
            while (i > 0) {
                i -= 1;
                const mark = system.emphases.values()[i];
                if (text.hasFaces(faces, mark.glyphs)) continue;
                gpa.free(mark.glyphs);
                system.emphases.swapRemoveAt(i);
            }
            system.atlas.retainFaces(faces);
            const len = system.fonts.count();
            var fonts = system.fonts.iterator();
            while (fonts.next()) |entry| {
                if (!faces.isSet(@backingInt(entry.value_ptr.face))) system.fonts.removeByPtr(entry.key_ptr);
            }
            if (system.fonts.count() != len) system.fonts.rehash();
        }

        /// Shapes one run into `glyphs`, as `shapeAnew` does. Inline, so that a
        /// run with nothing spaced compiles to the stack's `shape` alone.
        inline fn shapeRun(system: *Self, gpa: Allocator, content: []const u8, face: text.FontId, px: f32, direction: text.Direction, spaced: ?Spaced) !void {
            if (spaced) |*found| if (found.device.is_respaced) return system.shapeKept(gpa, content, face, px, direction, found);
            return system.shapeAnew(gpa, content, face, px, direction, spaced);
        }

        /// Appends to `glyphs` those of a run whose spacing changes, before
        /// `spacing.apply` moves them: the ones kept among the lines where the
        /// stack shaped the run before, and else what `shapeAnew` gives, which it
        /// keeps. Out of line, as few texts have a spacing that changes.
        noinline fn shapeKept(system: *Self, gpa: Allocator, content: []const u8, face: text.FontId, px: f32, direction: text.Direction, spaced: *const Spaced) !void {
            const device = &spaced.device;
            // All that `shapeAnew` reads of the spacing.
            const reads = [_]u8{ @backingInt(direction), @intFromBool(optionsOf(device).is_letter_spaced), @bitCast(device.writing), @backingInt(device.dominant_baseline) };
            var hasher: std.hash.Wyhash = .init(3);
            hasher.update(&reads);
            if (!device.variant.isNone()) hasher.update(std.mem.asBytes(&device.variant));
            const key: LineCache.Key = .init(content, spaced.font, text.GlyphKey.sizeFromPixels(px), LineCache.unspaced_run, hasher.final());
            if (system.lines.find(key, content)) |ref| {
                const kept = system.lines.at(ref);
                if (kept.has_fallback) system.has_kept_fallback = true;
                return system.glyphs.appendSlice(gpa, kept.glyphs);
            }
            const first = system.glyphs.items.len;
            const fallbacks_before = system.fallbacks();
            try system.shapeAnew(gpa, content, face, px, direction, spaced.*);
            const glyphs = system.glyphs.items[first..];
            const inserted = try system.lines.insert(gpa, key, content, .{
                .glyphs = glyphs,
                .breaks = &.{.{ .glyph = @intCast(glyphs.len), .x = 0, .content_end = 0, .mandatory = true }},
                .metrics = .{ .ascent = 0, .descent = 0, .line_gap = 0 },
            });
            system.lines.at(inserted).has_fallback = system.fallbacks() != fallbacks_before;
        }

        /// Shapes one run into `glyphs`: with the variant of `spaced` and
        /// whether it is letter spaced, where the stack declares
        /// `shapeWith`, and as the stack shapes any run otherwise.
        inline fn shapeAnew(system: *Self, gpa: Allocator, content: []const u8, face: text.FontId, px: f32, direction: text.Direction, spaced: ?Spaced) !void {
            if (comptime @hasDecl(Stack, "shapeWith")) {
                if (spaced) |*found| {
                    if (found.device.writing.mode.isVertical()) return system.shapeVertical(gpa, content, face, px, direction, &found.device);
                    if (found.device.dominant_baseline != .auto) return system.shapeStanding(gpa, content, face, px, direction, &found.device);
                    return system.stack.shapeWith(gpa, content, face, px, direction, optionsOf(&found.device), &system.glyphs);
                }
            }
            return system.stack.shape(gpa, content, face, px, direction, &system.glyphs);
        }

        fn optionsOf(device: *const spacing.Device) text.ShapeOptions {
            return .{ .variant = &device.variant, .is_letter_spaced = device.letter != 0 or device.is_spread };
        }

        /// Shapes one run of a horizontal text into `glyphs`, those of another font
        /// than `face` where the dominant baseline of `device` stands on that of
        /// `face` (css-inline-3 §4). Out of line, as few texts set one.
        noinline fn shapeStanding(system: *Self, gpa: Allocator, content: []const u8, face: text.FontId, px: f32, direction: text.Direction, device: *const spacing.Device) !void {
            const first = system.glyphs.items.len;
            try system.stack.shapeWith(gpa, content, face, px, direction, optionsOf(device), &system.glyphs);
            for (system.glyphs.items[first..]) |*glyph| glyph.y += system.zeroUnder(glyph.font, face, px, device);
        }

        /// How far under the baseline that a line of `face` stands on the zero of
        /// the glyphs of `other` is, where a baseline of the two is one: the
        /// dominant one of `device`, or that of its writing.
        fn zeroUnder(system: *Self, other: text.FontId, face: text.FontId, px: f32, device: *const spacing.Device) f32 {
            const is_central = vertical.isCentral(device.writing);
            const shared: text.Baseline = if (device.dominant_baseline != .auto) device.dominant_baseline else if (is_central) .central else .alphabetic;
            const own = if (is_central) vertical.alphabeticDrop(system.stack.metrics(face, px)) else 0;
            if (other == face) return own;
            return own + system.stackBaselineHeight(other, px, shared) - system.stackBaselineHeight(face, px, shared);
        }

        /// Shapes one run of a vertical text into `glyphs`, in visual order,
        /// each stretch that stands one way by itself: upright glyphs below each
        /// other, and the others as in a horizontal line, in a face that turns
        /// them, from the baseline that `vertical.isCentral` gives the line. Out
        /// of line, as few texts are vertical.
        noinline fn shapeVertical(system: *Self, gpa: Allocator, content: []const u8, face: text.FontId, px: f32, direction: text.Direction, device: *const spacing.Device) !void {
            const writing = device.writing;
            system.stretches.clearRetainingCapacity();
            var combined: vertical.CombinedIterator = .init(content, writing, .{});
            var start: u32 = 0;
            while (combined.next()) |stretch| : (start = stretch[1]) {
                try system.splitStretches(gpa, content, start, stretch[0], face, px, device);
                try system.stretches.append(gpa, .{ .start = stretch[0], .end = stretch[1], .turn = .upright, .is_combined = true });
            }
            try system.splitStretches(gpa, content, start, @intCast(content.len), face, px, device);
            const stretches = system.stretches.items;
            var pen: f32 = 0;
            for (0..stretches.len) |position| {
                const stretch = stretches[if (direction == .right_to_left) stretches.len - 1 - position else position];
                const first = system.glyphs.items.len;
                const part = content[stretch.start..stretch.end];
                if (stretch.is_combined) {
                    try system.shapeCombined(gpa, part, face, px, direction, device);
                } else {
                    var options = optionsOf(device);
                    options.is_upright = stretch.turn == .upright;
                    try system.stack.shapeWith(gpa, part, face, px, direction, options, &system.glyphs);
                }
                var width: f32 = 0;
                for (system.glyphs.items[first..]) |*glyph| {
                    glyph.x += pen;
                    glyph.cluster += stretch.start;
                    width += glyph.advance;
                    if (stretch.turn == .upright) continue;
                    glyph.y += system.zeroUnder(glyph.font, face, px, device);
                    glyph.font = glyph.font.turned(stretch.turn);
                    glyph.drop = 0;
                }
                pen += width;
            }
        }

        /// Appends to `stretches` those of bytes `start` to `end` of `content`, none
        /// of which share the room of one character.
        fn splitStretches(system: *Self, gpa: Allocator, content: []const u8, start: u32, end: u32, face: text.FontId, px: f32, device: *const spacing.Device) !void {
            if (start == end) return;
            const writing = device.writing;
            if (vertical.isUniform(writing)) return system.stretches.append(gpa, .{ .start = start, .end = end, .turn = writing.mode.turnOf(writing.orientation, true) });
            var clusters = grapheme.iterator(content[start..end]);
            var at = start;
            while (clusters.next()) |cluster| : (at += @intCast(cluster.len)) {
                const orientation = vertical.orientationOf(cluster);
                const is_upright = orientation != .rotated and
                    (orientation != .transformed_rotated or try system.hasUprightForm(gpa, cluster, face, px, device));
                try vertical.appendCluster(gpa, &system.stretches, at, cluster, writing.mode.turnOf(writing.orientation, is_upright));
            }
        }

        /// Shapes `content` along a horizontal line and stands it as one upright
        /// character: in the middle of a square of an em, in the middle of the
        /// line, and narrowed where it is wider (css-writing-modes-4 §9.1.2 and
        /// §9.1.3). Its glyphs share one cluster, and the first has the advance.
        fn shapeCombined(system: *Self, gpa: Allocator, content: []const u8, face: text.FontId, px: f32, direction: text.Direction, device: *const spacing.Device) !void {
            system.combined.clearRetainingCapacity();
            const count = try vertical.appendCombined(gpa, &system.combined, content);
            // Characters that show nothing take the room too.
            const shown = if (count == 0) " " else system.combined.items;
            const first = system.glyphs.items.len;
            var options = optionsOf(device);
            try system.stack.shapeWith(gpa, shown, face, px, direction, options, &system.glyphs);
            var width = widthOf(system.glyphs.items[first..]);
            if (count > 1 and count <= 4 and width > px) {
                const plain_end = system.glyphs.items.len;
                options.width = switch (count) {
                    2 => .half,
                    3 => .third,
                    else => .quarter,
                };
                try system.stack.shapeWith(gpa, shown, face, px, direction, options, &system.glyphs);
                const plain = system.glyphs.items[first..plain_end];
                const narrow = system.glyphs.items[plain_end..];
                if (haveOwnForms(plain, narrow)) {
                    width = widthOf(narrow);
                    @memcpy(plain, narrow);
                }
                system.glyphs.shrinkRetainingCapacity(plain_end);
            }
            const share = @min(px / width, 1);
            const metrics = system.stack.metrics(face, px);
            // From the top of the square to the baseline of its text.
            const drop = (px + metrics.ascent - metrics.descent) / 2;
            const middle = if (vertical.isCentral(device.writing)) 0 else vertical.alphabeticDrop(metrics);
            for (system.glyphs.items[first..], 0..) |*placed, index| {
                const glyph = placed.*;
                const narrow: ?text.NarrowGlyph = if (share < 1) .of(glyph.glyph, share) else null;
                placed.* = .{
                    .glyph = if (narrow) |made| @bitCast(made) else glyph.glyph,
                    .font = if (narrow != null) glyph.font.narrowed() else glyph.font,
                    .x = 0,
                    .drop = @floatCast(drop + glyph.y),
                    .y = (width / 2 - glyph.x) * share - middle,
                    .advance = if (index == 0) px else 0,
                    .cluster = 0,
                };
            }
        }

        fn widthOf(glyphs: []const text.ShapedGlyph) f32 {
            var width: f32 = 0;
            for (glyphs) |glyph| width += glyph.advance;
            return width;
        }

        /// Whether each of the glyphs `narrow` is another than the one of `plain` in
        /// its place, as a font has them that draws each character of a run at the
        /// width asked for.
        fn haveOwnForms(plain: []const text.ShapedGlyph, narrow: []const text.ShapedGlyph) bool {
            if (plain.len != narrow.len) return false;
            for (plain, narrow) |a, b| {
                if (a.glyph == b.glyph and a.font == b.font) return false;
            }
            return true;
        }

        /// Whether the face that draws `cluster` has a glyph of its own for it in
        /// a vertical line, without which a character of the orientation `Tr`
        /// lies on its side (UAX #50 §3.1).
        fn hasUprightForm(system: *Self, gpa: Allocator, cluster: []const u8, face: text.FontId, px: f32, device: *const spacing.Device) !bool {
            const first = system.glyphs.items.len;
            defer system.glyphs.shrinkRetainingCapacity(first);
            var options = optionsOf(device);
            try system.stack.shapeWith(gpa, cluster, face, px, .left_to_right, options, &system.glyphs);
            const lying = system.glyphs.items.len;
            options.is_upright = true;
            try system.stack.shapeWith(gpa, cluster, face, px, .left_to_right, options, &system.glyphs);
            const glyphs = system.glyphs.items;
            if (lying == first or glyphs.len == lying) return true;
            return glyphs[first].glyph != glyphs[lying].glyph or glyphs[first].font != glyphs[lying].font;
        }

        /// Tells the stack the names of the family list `family`, which is
        /// `text.Family.list(entries)`, where it declares `addFamily`.
        /// Returns whether it learned something, after which the window
        /// forgets the lines it shaped, since a font of that family may now
        /// find another face.
        pub fn addFamily(system: *Self, gpa: Allocator, family: text.Family, entries: []const text.Family.Entry) !bool {
            if (comptime !@hasDecl(Stack, "addFamily")) return false;
            if (!try system.stack.addFamily(family, entries)) return false;
            system.forgetFonts(gpa);
            return true;
        }

        /// Gives the stack a font file the app holds, where it declares
        /// `addFile`. Returns whether it took it, after which the window
        /// forgets the lines it shaped.
        pub fn addFile(system: *Self, gpa: Allocator, file: text.File) !bool {
            if (comptime !@hasDecl(Stack, "addFile")) return false;
            try system.stack.addFile(file);
            system.forgetFonts(gpa);
            return true;
        }

        /// Gives the stack a face of a sheet's `@font-face`, where it
        /// declares `addFaceRule`. Returns whether it learned something,
        /// after which the window forgets the lines it shaped.
        pub fn addFaceRule(system: *Self, gpa: Allocator, rule: text.FaceRule) !bool {
            if (comptime !@hasDecl(Stack, "addFaceRule")) return false;
            if (!try system.stack.addFaceRule(rule)) return false;
            system.forgetFonts(gpa);
            return true;
        }

        /// Takes back from the stack a face that `addFaceRule` gave, where
        /// it declares `withdrawFaceRule`, when the condition around its
        /// `@font-face` stops holding. Returns whether it changed
        /// something, after which the window forgets the lines it shaped.
        pub fn withdrawFaceRule(system: *Self, gpa: Allocator, rule: text.FaceRule) !bool {
            if (comptime !@hasDecl(Stack, "withdrawFaceRule")) return false;
            if (!try system.stack.withdrawFaceRule(rule)) return false;
            system.forgetFonts(gpa);
            return true;
        }

        /// Tells the stack the entries of the list of features `list`,
        /// which is `text.FeatureList.of(entries)`, where it declares
        /// `addFeatures`. Returns whether it learned something, after which
        /// the window forgets the lines it shaped, since a line shaped with
        /// the list before took none of its features.
        pub fn addFeatures(system: *Self, gpa: Allocator, list: text.FeatureList, entries: []const text.FeatureList.Entry) !bool {
            if (comptime !@hasDecl(Stack, "addFeatures")) return false;
            if (!try system.stack.addFeatures(list, entries)) return false;
            system.forgetFonts(gpa);
            return true;
        }

        /// Tells the stack the entries of a list of features that a value computed
        /// to, before a text is shaped with it, so that no line is forgotten.
        pub fn nameFeatures(system: *Self, list: text.FeatureList, entries: []const text.FeatureList.Entry) !void {
            if (comptime @hasDecl(Stack, "nameFeatures")) try system.stack.nameFeatures(list, entries);
        }

        /// Tells the stack the parts of a `palette-mix()` that a value computed to,
        /// before a text has it.
        pub fn namePaletteMix(system: *Self, mix: text.PaletteMix) !void {
            if (comptime @hasDecl(Stack, "namePaletteMix")) try system.stack.namePaletteMix(mix);
        }

        /// Whether `nameFeatures` and `namePaletteMix` told so much that
        /// `retainNames` may find some of no use.
        pub fn hasManyNames(system: *const Self) bool {
            return if (comptime @hasDecl(Stack, "retainNames")) system.stack.hasManyNames() else false;
        }

        /// Has the stack forget what those two told it and `used` lacks.
        pub fn retainNames(system: *Self, gpa: Allocator, used: *text.Names) !void {
            if (comptime @hasDecl(Stack, "retainNames")) try system.stack.retainNames(gpa, used);
        }

        /// Gives the stack one name of a sheet's `@font-feature-values`,
        /// where it declares `addFeatureValues`. Returns whether it learned
        /// something, after which the window forgets the lines it shaped.
        pub fn addFeatureValues(system: *Self, gpa: Allocator, values: text.FeatureValues) !bool {
            if (comptime !@hasDecl(Stack, "addFeatureValues")) return false;
            if (!try system.stack.addFeatureValues(values)) return false;
            system.forgetFonts(gpa);
            return true;
        }

        /// Gives the stack the palettes of a sheet's `@font-palette-values`, in
        /// order, in place of those before, where it declares `setPalettes`.
        /// Returns whether they differ, after which the window forgets the lines
        /// it shaped.
        pub fn setPalettes(system: *Self, gpa: Allocator, palettes: []const text.PaletteValues) !bool {
            if (comptime !@hasDecl(Stack, "setPalettes")) return false;
            if (!try system.stack.setPalettes(palettes)) return false;
            system.forgetFonts(gpa);
            return true;
        }

        /// Tells the stack the parts of a `palette-mix()`, where it declares
        /// `addPaletteMix`. Returns whether it learned something, after which
        /// the window forgets the lines it shaped.
        pub fn addPaletteMix(system: *Self, gpa: Allocator, mix: text.PaletteMix) !bool {
            if (comptime !@hasDecl(Stack, "addPaletteMix")) return false;
            if (!try system.stack.addPaletteMix(mix)) return false;
            system.forgetFonts(gpa);
            return true;
        }

        /// Gives the stack the languages the reader of the window reads,
        /// where it declares `setLanguages`. Returns whether that changed
        /// how a text that says no language of its own shapes, after which
        /// the window forgets the lines it shaped.
        pub fn setLanguages(system: *Self, gpa: Allocator, languages: []const text.Language) bool {
            if (comptime !@hasDecl(Stack, "setLanguages")) return false;
            if (!system.stack.setLanguages(languages)) return false;
            system.forgetFonts(gpa);
            return true;
        }

        /// Appends the name of each family a font may name, where the
        /// stack declares `familyNames`, and none otherwise. The names are
        /// the stack's until the next call.
        pub fn familyNames(system: *Self, gpa: Allocator, out: *std.ArrayList([]const u8)) !void {
            if (comptime !@hasDecl(Stack, "familyNames")) return;
            try system.stack.familyNames(gpa, out);
        }

        /// Forgets the face of each font, the ellipsis of each and every
        /// line shaped with one, which the stack may now match anew.
        fn forgetFonts(system: *Self, gpa: Allocator) void {
            system.fonts.clearRetainingCapacity();
            system.forgetMarks(gpa);
            system.lines.clearRetainingCapacity(gpa);
        }

        /// Frees the glyphs of every mark and forgets them.
        fn forgetMarks(system: *Self, gpa: Allocator) void {
            var ellipses = system.ellipses.valueIterator();
            while (ellipses.next()) |mark| gpa.free(mark.glyphs);
            system.ellipses.clearRetainingCapacity();
            system.hyphens.clearRetainingCapacity(gpa);
            system.strings.clearRetainingCapacity(gpa);
            for (system.emphases.values()) |mark| gpa.free(mark.glyphs);
            system.emphases.clearRetainingCapacity();
        }

        /// Shapes a text into `glyphs`, `breaks` and `glyph_levels`, and
        /// returns whether a break follows a solidus, which it marks as
        /// `wrap.markAfterSolidus` does.
        fn shape(system: *Self, gpa: Allocator, bytes: []const u8, face: text.FontId, px: f32, properties: bidi.Properties) !bool {
            system.opportunities.clearRetainingCapacity();
            const has_after_solidus = try line_break.opportunities(gpa, bytes, &system.opportunities);
            try system.shapeSegments(gpa, bytes, face, px, .{ .resolve = properties }, null);
            if (!has_after_solidus) return false;
            return wrap.markAfterSolidus(system.opportunities.items, system.glyphs.items, system.breaks.items);
        }

        /// Where the levels of a text's bytes come from: UAX #9 over each of
        /// its segments, which a block container with these properties
        /// reads, or a paragraph that resolved them already.
        const Levels = union(enum) {
            resolve: bidi.Properties,
            given: []const bidi.Level,
            /// Every level is 0.
            left_to_right,
        };

        /// What moves the glyphs of a spaced text apart: its spacing, and
        /// a space in its font, as `spacing.apply` takes them.
        const Spaced = struct {
            device: spacing.Device,
            space: spacing.Space,
            /// The font that the text's face was matched for.
            font: text.Font,
            /// Whether `opportunities` holds a place that the patterns of
            /// the text's language gave, as `line_break.hyphenate` says.
            has_patterns: bool = false,
            /// Whether `opportunities` holds a place after a solidus that
            /// keeps its rank, as `line_break.opportunitiesUnder` says.
            has_after_solidus: bool = false,
        };

        /// Shapes a text into `glyphs`, `breaks` and `glyph_levels`, with the places a
        /// line may break that `opportunities` holds. The glyphs of a segment are in
        /// text order, so wrapping cuts the logical text and a row is put in visual
        /// order only when painted. Inline: out of line, the benchmark's text scene
        /// cost 4,000 instructions more a frame.
        inline fn shapeSegments(system: *Self, gpa: Allocator, bytes: []const u8, face: text.FontId, px: f32, levels: Levels, spaced: ?Spaced) !void {
            system.glyphs.clearRetainingCapacity();
            system.breaks.clearRetainingCapacity();
            system.glyph_levels.clearRetainingCapacity();
            system.base_level = 0;
            var segments: wrap.SegmentIterator = .{ .bytes = bytes, .opportunities = system.opportunities.items };
            var pen: f32 = 0;
            var is_first = true;
            while (segments.next()) |segment| {
                const first = system.glyphs.items.len;
                if (segment.end > segment.start) {
                    const content = bytes[segment.start..segment.end];
                    const segment_levels = switch (levels) {
                        .resolve => |properties| resolved: {
                            var controls: [2]bidi.Control = undefined;
                            const level = try bidi.resolve(gpa, &system.bidi, content, properties.base(), properties.blockControls(0, @intCast(content.len), &controls), &system.byte_levels);
                            if (is_first) system.base_level = level;
                            break :resolved system.byte_levels.items;
                        },
                        .given => |given| given[segment.start..segment.end],
                        .left_to_right => &.{},
                    };
                    if (segment_levels.len == 0) {
                        try system.shapeRun(gpa, content, face, px, .left_to_right, spaced);
                        if (system.glyph_levels.items.len != 0) try system.glyph_levels.appendNTimes(gpa, 0, system.glyphs.items.len - first);
                    } else {
                        try system.shapeRuns(gpa, content, face, px, segment_levels, spaced);
                    }
                    if (spaced) |found| spacing.apply(content, system.glyphs.items[first..], if (system.glyph_levels.items.len == 0) &.{} else system.glyph_levels.items[first..], found.device, found.space);
                }
                is_first = false;
                const breaks_before = system.breaks.items.len;
                pen = try wrap.place(gpa, bytes, segment, system.glyphs.items[first..], @intCast(first), pen, &system.breaks);
                if (spaced) |found| {
                    if (found.device.breaks.emergency != .none) wrap.markEmergency(segment.opportunities, system.glyphs.items, system.breaks.items[breaks_before..]);
                    if (found.has_patterns) _ = wrap.markHyphenated(segment.opportunities, system.glyphs.items, system.breaks.items[breaks_before..]);
                    if (found.has_after_solidus) _ = wrap.markAfterSolidus(segment.opportunities, system.glyphs.items, system.breaks.items[breaks_before..]);
                }
            }
        }

        /// Shapes one segment, `content`, in a run for each stretch of
        /// `levels`, one for each of its bytes, in its direction, and keeps
        /// each glyph's level. A run that reads right to left comes from the
        /// stack in visual order and goes into `glyphs` in the order of the
        /// text, each glyph at its pen less the offset the stack gave it, so
        /// that mirroring the run's room puts every glyph where the stack
        /// put it.
        fn shapeRuns(system: *Self, gpa: Allocator, content: []const u8, face: text.FontId, px: f32, levels: []const bidi.Level, spaced: ?Spaced) !void {
            const segment_first = system.glyphs.items.len;
            if (system.glyph_levels.items.len < segment_first) try system.glyph_levels.appendNTimes(gpa, 0, segment_first - system.glyph_levels.items.len);
            var run_pen: f32 = 0;
            var start: usize = 0;
            while (start < content.len) {
                const level = levels[start];
                var end = start + 1;
                while (end < content.len and levels[end] == level) end += 1;
                const first = system.glyphs.items.len;
                const direction: bidi.Direction = .ofLevel(level);
                try system.shapeRun(gpa, content[start..end], face, px, direction, spaced);
                const run = system.glyphs.items[first..];
                var width: f32 = 0;
                switch (direction) {
                    .left_to_right => for (run) |*glyph| {
                        glyph.x += run_pen;
                        width += glyph.advance;
                    },
                    .right_to_left => {
                        for (run) |*glyph| {
                            glyph.x -= width;
                            width += glyph.advance;
                        }
                        std.mem.reverse(text.ShapedGlyph, run);
                        var pen: f32 = 0;
                        for (run) |*glyph| {
                            glyph.x = run_pen + pen - glyph.x;
                            pen += glyph.advance;
                        }
                    },
                }
                for (run) |*glyph| glyph.cluster += @intCast(start);
                try system.glyph_levels.appendNTimes(gpa, level, run.len);
                run_pen += width;
                start = end;
            }
        }

        /// Makes the records of a line for its rows, relative to the device
        /// pixel that the top-left corner of the first row stands `corner`
        /// from, so that each glyph rounds once from where it stands. The line is
        /// of a text of `mode`, which `is_vertical` where it is vertical: the
        /// records are then relative to the corner where the flow starts.
        noinline fn makeRecords(system: *Self, gpa: Allocator, cached: *LineCache.Line, scale: f32, corner: LineCache.Corner, target: *scene.Scene, mode: WritingMode, comptime is_vertical: bool) !void {
            const ellipsis = system.ellipsisOf(cached);
            const hyphen = system.hyphenOf(cached);
            try system.lines.reserveRecords(gpa, cached, cached.recordsNeeded(ellipsis.glyphs.len, hyphen.glyphs.len));
            cached.records_scale = 0;
            const at = corner.offset();
            const place: if (is_vertical) WritingMode else void = if (is_vertical) mode else {};
            // When the atlas starts over under this line, the records made
            // so far point at cleared pages. A second pass over an atlas
            // that holds nothing else must fit, or the line never will.
            var attempts: u2 = 0;
            attempt: while (attempts < 2) : (attempts += 1) {
                const generation = system.atlas.generation;
                var count: u32 = 0;
                for (cached.rowSlice(), 0..) |row, row_index| {
                    const baseline = (if (is_vertical and mode.hasFlippedLines()) cached.flippedBaseline(row_index) else cached.rowBaseline(row_index)) + at.y;
                    if (row.keepsEnd()) {
                        count = try system.appendElided(gpa, cached, row, ellipsis, at.x, baseline, scale, target, count, place) orelse continue :attempt;
                        continue;
                    }
                    var hyphen_at: ?f32 = null;
                    if (cached.levels.len != 0) {
                        const placed = try system.placeRow(gpa, cached, row, if (row.ellipsis != .none) ellipsis.width else if (row.hyphen) hyphen.width else 0);
                        if (row.hyphen) hyphen_at = cached.hyphenWithin(row, hyphen.width, placed);
                        for (cached.glyphs[row.first..row.end], placed) |shaped, x| {
                            const record = try system.placedRecord(place, gpa, cached.key.size, shaped, x + at.x, baseline, scale, target);
                            if (system.atlas.generation != generation) continue :attempt;
                            cached.records[count] = record orelse continue;
                            count += 1;
                        }
                    } else for (cached.glyphs[row.first..row.end]) |shaped| {
                        const record = try system.placedRecord(place, gpa, cached.key.size, shaped, shaped.x - row.x + at.x, baseline, scale, target);
                        if (system.atlas.generation != generation) continue :attempt;
                        cached.records[count] = record orelse continue;
                        count += 1;
                    }
                    const mark = if (row.ellipsis != .none) ellipsis else if (row.hyphen) hyphen else continue;
                    const start = hyphen_at orelse (cached.rowOffset(row) + if (cached.isRightToLeft()) 0 else row.width - mark.width);
                    for (mark.glyphs) |shaped| {
                        const record = try system.placedRecord(place, gpa, cached.key.size, shaped, start + shaped.x + at.x, baseline, scale, target);
                        if (system.atlas.generation != generation) continue :attempt;
                        cached.records[count] = record orelse continue;
                        count += 1;
                    }
                }
                cached.record_count = count;
                cached.records_scale = scale;
                cached.records_corner = corner;
                cached.records_generation = generation;
                if (target.has_damage) system.noteOverhang(cached.records[0..count], rect: {
                    const rect: geometry.Rect = .{ .w = cached.wrapped.w / scale, .h = cached.wrapped.h / scale };
                    break :rect if (is_vertical) vertical.rectOf(mode, rect) else rect;
                });
                return;
            }
            return error.AtlasFull;
        }

        /// Takes how far `records`, the glyphs of a text, reach out of `rect`, which
        /// its paint reports, into `overhang`.
        pub noinline fn noteOverhang(system: *Self, records: []const scene.Record, rect: geometry.Rect) void {
            system.overhang = @max(system.overhang, @ceil(scene.overhangOf(records, rect)));
        }

        /// Puts in the records of `cached` from `count` on those of `row`, which shows
        /// `ellipsis` at its start or middle, with the glyphs it keeps where
        /// `LineCache.Line.placeElided` puts them. Returns the count after them, or
        /// null when the atlas started over. Out of line, as few rows leave out their
        /// start.
        noinline fn appendElided(
            system: *Self,
            gpa: Allocator,
            cached: *LineCache.Line,
            row: wrap.Row,
            ellipsis: wrap.Ellipsis,
            left: f32,
            baseline: f32,
            scale: f32,
            target: *scene.Scene,
            count: u32,
            place: anytype,
        ) !?u32 {
            const generation = system.atlas.generation;
            const len = row.end - row.first;
            try system.row_levels.resize(gpa, len);
            try system.row_xs.resize(gpa, len);
            try system.row_advances.resize(gpa, len);
            const xs = system.row_xs.items;
            const ellipsis_x = cached.placeElided(row, ellipsis.width, system.row_levels.items, xs, system.row_advances.items);
            var next = count;
            const head = row.headEnd() - row.first;
            const tail = row.tailStart() - row.first;
            for ([_][]const f32{ xs[0..head], xs[tail..] }, [_]u32{ row.first, row.first + tail }) |part, first| {
                for (cached.glyphs[first..][0..part.len], part) |shaped, x| {
                    const record = try system.placedRecord(place, gpa, cached.key.size, shaped, x + left, baseline, scale, target);
                    if (system.atlas.generation != generation) return null;
                    cached.records[next] = record orelse continue;
                    next += 1;
                }
            }
            for (ellipsis.glyphs) |shaped| {
                const record = try system.placedRecord(place, gpa, cached.key.size, shaped, ellipsis_x + shaped.x + left, baseline, scale, target);
                if (system.atlas.generation != generation) return null;
                cached.records[next] = record orelse continue;
                next += 1;
            }
            return next;
        }

        /// The glyphs of a line that has levels, each where it stands on screen with
        /// each stretch between hard line breaks on one row, as a caret reads them:
        /// in text order, x from the rows' left. In text that reads right to left,
        /// each stretch ends where the widest ends, whatever width the line was last
        /// cut at. The glyphs are the system's until the next call.
        pub fn visualGlyphs(system: *Self, gpa: Allocator, ref: text.LineRef) Allocator.Error![]const text.ShapedGlyph {
            const cached = system.lines.at(ref);
            try system.placed.resize(gpa, cached.glyphs.len);
            @memcpy(system.placed.items, cached.glyphs);
            const offset = if (cached.isRightToLeft() and cached.standing == .start) cached.whole.w - cached.wrapped.w else 0;
            var first: u32 = 0;
            var x: f32 = 0;
            for (cached.breaks) |b| {
                if (!b.mandatory) continue;
                const row: wrap.Row = .{ .first = first, .end = b.glyph, .x = x, .width = b.x - x };
                const placed = try system.placeRow(gpa, cached, row, 0);
                for (system.placed.items[row.first..row.end], placed) |*glyph, at| glyph.x = at + offset;
                first = b.glyph;
                x = b.x;
            }
            return system.placed.items;
        }

        /// Where each glyph of `row` of a line that has levels stands from the
        /// left of the line's rows once the row is in visual order, as
        /// `LineCache.Line.placeRow` puts it, in room the system keeps.
        /// `ellipsis_width` is the width of the ellipsis that ends the row,
        /// or 0.
        fn placeRow(system: *Self, gpa: Allocator, cached: *const LineCache.Line, row: wrap.Row, ellipsis_width: f32) Allocator.Error![]const f32 {
            const len = row.end - row.first;
            try system.row_levels.resize(gpa, len);
            try system.row_xs.resize(gpa, len);
            try system.row_advances.resize(gpa, len);
            cached.placeRow(row, ellipsis_width, system.row_levels.items, system.row_xs.items, system.row_advances.items);
            return system.row_xs.items;
        }

        /// The record of one glyph whose pen stands `x` from the start of
        /// its row and whose row's baseline stands `baseline` down, from the
        /// device pixel its record is relative to, or null for a glyph with
        /// no bitmap. The record is stale when the atlas's generation
        /// changed in the call.
        pub fn glyphRecord(
            system: *Self,
            gpa: Allocator,
            size: u32,
            shaped: text.ShapedGlyph,
            x: f32,
            baseline: f32,
            scale: f32,
            target: *scene.Scene,
        ) !?scene.Record {
            // The pen lands on a quarter of a pixel: the whole part places
            // the bitmap and the rest picks it.
            const quarters = quartersOf(x);
            const glyph = try system.atlas.get(gpa, &system.stack, .{
                .font = shaped.font,
                .glyph = shaped.glyph,
                .size = size,
                .subpixel_x = subpixelOf(quarters),
            }, target);
            if (glyph.isEmpty()) return null;
            return recordOf(glyph, quarters, baseline + shaped.y, scale, system.coverageFlags());
        }

        /// `glyphRecord`, or `verticalRecord` where `place` is the mode of a
        /// vertical line and not `void`.
        inline fn placedRecord(system: *Self, place: anytype, gpa: Allocator, size: u32, shaped: text.ShapedGlyph, x: f32, baseline: f32, scale: f32, target: *scene.Scene) !?scene.Record {
            if (@TypeOf(place) == WritingMode) return system.verticalRecord(place, gpa, size, shaped, x, baseline, scale, target);
            return system.glyphRecord(gpa, size, shaped, x, baseline, scale, target);
        }

        /// The record of one glyph of a vertical line, relative to the device
        /// pixel of the corner where its flow starts, whose pen stands `x` along
        /// the line and whose baseline stands `baseline` across the lines, or null
        /// for a glyph with no bitmap. A turned glyph stands on a quarter of a
        /// pixel down the screen and an upright one across it, and each on a whole
        /// pixel the other way, where its hints put its baseline. The record is
        /// stale when the atlas's generation changed in the call.
        pub fn verticalRecord(
            system: *Self,
            mode: WritingMode,
            gpa: Allocator,
            size: u32,
            shaped: text.ShapedGlyph,
            x: f32,
            baseline: f32,
            scale: f32,
            target: *scene.Scene,
        ) !?scene.Record {
            const at = vertical.penOf(mode, x + shaped.drop, baseline, shaped.y);
            const is_turned = switch (shaped.font.turn()) {
                .none, .upright => false,
                .clockwise, .counterclockwise => true,
            };
            const quarters = quartersOf(if (is_turned) at.y else at.x);
            const glyph = try system.atlas.get(gpa, &system.stack, .{
                .font = shaped.font,
                .glyph = shaped.glyph,
                .size = size,
                .subpixel_x = subpixelOf(quarters),
            }, target);
            if (glyph.isEmpty()) return null;
            if (!is_turned) return recordOf(glyph, quarters, at.y, scale, system.coverageFlags());
            const left = @floor(std.math.clamp(at.x, -max_pen, max_pen) + 0.5) + @as(f32, @floatFromInt(glyph.bearing_x));
            const top: f32 = @floatFromInt((quarters >> 2) + glyph.bearing_y);
            return recordAt(glyph, left, top, scale, system.coverageFlags());
        }

        /// `appendGlyphRecords` for glyphs of a vertical paragraph, each pen a
        /// point of the flow from the corner where it starts. Out of line, as few
        /// paragraphs are vertical.
        pub noinline fn appendVerticalRecords(
            system: *Self,
            mode: WritingMode,
            gpa: Allocator,
            size: u32,
            glyphs: []const text.ShapedGlyph,
            pens: []const geometry.Point,
            firsts: []u32,
            scale: f32,
            target: *scene.Scene,
            out: *std.ArrayList(scene.Record),
        ) Error!bool {
            const generation = system.atlas.generation;
            for (glyphs, pens, firsts) |shaped, pen, *first| {
                first.* = @intCast(out.items.len);
                const record = try system.verticalRecord(mode, gpa, size, shaped, pen.x, pen.y, scale, target);
                if (system.atlas.generation != generation) return false;
                out.appendAssumeCapacity(record orelse continue);
            }
            return true;
        }

        /// Appends to `out` the record of each of `glyphs` that has a bitmap, at size
        /// `size`, each pen at the point of `pens` beside it, in device pixels, and
        /// sets each glyph's element of `firsts` to where its record goes in `out`.
        /// Returns false, with what it appended stale, when the atlas started over.
        /// Asserts that `out` has room for a record for each glyph.
        pub fn appendGlyphRecords(
            system: *Self,
            gpa: Allocator,
            size: u32,
            glyphs: []const text.ShapedGlyph,
            pens: []const geometry.Point,
            firsts: []u32,
            scale: f32,
            target: *scene.Scene,
            out: *std.ArrayList(scene.Record),
        ) Error!bool {
            assert(out.unusedCapacitySlice().len >= glyphs.len);
            const generation = system.atlas.generation;
            // The records go into the list's room and `out` takes them at the end:
            // appending each one reloaded the list's length and pointer after every
            // record, 14 instructions a glyph. They are counted from the list's start,
            // so where a record goes is what its glyph notes.
            const records = out.allocatedSlice();
            var end: u32 = @intCast(out.items.len);
            defer out.items.len = end;
            const flags = system.coverageFlags();
            for (glyphs, pens, firsts) |*shaped, *pen, *first| {
                first.* = end;
                const quarters = quartersOf(pen.x);
                const glyph = try system.atlas.get(gpa, &system.stack, .{
                    .font = shaped.font,
                    .glyph = shaped.glyph,
                    .size = size,
                    .subpixel_x = subpixelOf(quarters),
                }, target);
                if (system.atlas.generation != generation) return false;
                if (glyph.isEmpty()) continue;
                records[end] = recordOf(glyph, quarters, pen.y + shaped.y, scale, flags);
                end += 1;
            }
            return true;
        }

        /// The `padding` of a glyph record of coverage: the stack's
        /// `scene.Record.corrected_flag` when it declares
        /// `isCoverageCorrected` and that says so.
        fn coverageFlags(system: *const Self) u8 {
            if (comptime !@hasDecl(Stack, "isCoverageCorrected")) return 0;
            return if (system.stack.isCoverageCorrected()) scene.Record.corrected_flag else 0;
        }
    };
}

/// Writes `records` into `placed` moved by `origin`, each glyph in `color`
/// and each image tinted by its alpha, in one pass of three vectors to a
/// record. A copy and then a pass that writes the fields reads and writes
/// each record twice: it took two thirds of the frame of a paragraph that
/// did not change, and in `System.emit` 120 instructions of each text of
/// the grid's `text` scene, where this takes 50.
pub fn placeRecords(placed: []scene.Record, records: []const scene.Record, origin: geometry.Point, color: geometry.Color) void {
    const Lanes = @Vector(4, u32);
    const Floats = @Vector(4, f32);
    const glyph_color = std.mem.bytesToValue(u32, std.mem.asBytes(&color));
    const tint: geometry.Color = .{ .r = 255, .g = 255, .b = 255, .a = color.a };
    const image_tint = std.mem.bytesToValue(u32, std.mem.asBytes(&tint));
    const moved: Floats = .{ origin.x, origin.y, 0, 0 };
    const glyph_kind: u32 = @backingInt(scene.Record.Kind.glyph);
    for (placed, records) |*to, *from| {
        const parts = std.mem.bytesToValue([3]Lanes, std.mem.asBytes(from));
        const rect: Floats = @bitCast(parts[0]);
        var rest = parts[2];
        rest[0] = if (rest[2] & 0xff == glyph_kind) glyph_color else image_tint;
        const written: [3]Lanes = .{ @bitCast(rect + moved), parts[1], rest };
        to.* = std.mem.bytesToValue(scene.Record, std.mem.asBytes(&written));
    }
}

/// The farthest a pen stands from the corner it is measured from, in device
/// pixels, either way: four times it is the largest power of two that an
/// `i32` of quarters holds.
const max_pen: f32 = 1 << 28;

/// Pen `x`, in device pixels, in whole quarters of a device pixel: the whole
/// part places the bitmap and the rest picks it. A pen past `max_pen` stands
/// at it, as css-values-4 §5 clamps a value an implementation cannot hold. A
/// pen halfway between two quarters goes up, as Skia's
/// `SkGlyphPositionRoundingSpec` rounds it.
inline fn quartersOf(x: f32) i32 {
    return @floor(std.math.clamp(x, -max_pen, max_pen) * 4 + 0.5);
}

/// Which of the four bitmaps of a glyph a pen of `quarters` picks: what is
/// left of them past a whole device pixel, counted from the pixel's left
/// whichever side of the corner the pen stands on. The mask is `@mod` by
/// four, which LLVM made of eight instructions a glyph with `@divFloor`
/// beside it, where the mask and the shift of `recordOf` are two.
inline fn subpixelOf(quarters: i32) u2 {
    return @truncate(@as(u32, @bitCast(quarters)));
}

/// The record of `glyph` with its pen `quarters` quarters of a device pixel
/// from the left and its baseline at `baseline`, in logical pixels at
/// `scale`: a glyph record for coverage with `flags` in its `padding`, an
/// image record for color. Built in one literal, so it is stored once. The
/// baseline rounds a half up, as WebKit's `roundToDevicePixel` rounds it.
inline fn recordOf(glyph: Atlas.Glyph, quarters: i32, baseline: f32, scale: f32, flags: u8) scene.Record {
    // The shift of a signed integer rounds toward negative infinity, as
    // `@divFloor` by four does.
    const left: f32 = @floatFromInt((quarters >> 2) + glyph.bearing_x);
    const top = @floor(baseline + 0.5) + @as(f32, @floatFromInt(glyph.bearing_y));
    return recordAt(glyph, left, top, scale, flags);
}

/// The record of `glyph` with the corner of its bitmap at `left` and `top`, in
/// device pixels.
inline fn recordAt(glyph: Atlas.Glyph, left: f32, top: f32, scale: f32, flags: u8) scene.Record {
    const source = glyph.rect;
    return .{
        .rect = .{
            .x = left / scale,
            .y = top / scale,
            .w = @as(f32, @floatFromInt(source.w)) / scale,
            .h = @as(f32, @floatFromInt(source.h)) / scale,
        },
        .a = .{ source.x, source.y, source.w, source.h },
        .color = .transparent,
        .kind = switch (glyph.format) {
            .a8 => .glyph,
            .rgba8 => .image,
        },
        .padding = switch (glyph.format) {
            .a8 => flags,
            .rgba8 => 0,
        },
        .page = glyph.page,
    };
}

/// Hashes a font as one integer, as `Atlas.GlyphContext` hashes a glyph's
/// key, since the font's padding leaves it no unique bytes. A paragraph asks
/// for each run's face three times as it is built, and `AutoContext`'s hash
/// of each field cost 200 instructions an ask.
const FontContext = struct {
    pub fn hash(_: FontContext, font: text.Font) u64 {
        return std.hash.int(@as(u64, @backingInt(font.family)) | (@as(u64, @backingInt(font.weight)) << 32) | (@as(u64, @intFromBool(font.italic)) << 40));
    }

    pub fn eql(_: FontContext, a: text.Font, b: text.Font) bool {
        return a.family == b.family and a.weight == b.weight and a.italic == b.italic;
    }
};

/// The errors a function of a text stack returns.
fn ErrorSet(comptime function: anytype) type {
    return @typeInfo(@typeInfo(@TypeOf(function)).@"fn".return_type.?).error_union.error_set;
}

/// The errors of the function `name` of `Stack`, or none for a stack that
/// does not declare it.
fn OptionalErrorSet(comptime Stack: type, comptime name: []const u8) type {
    if (!@hasDecl(Stack, name)) return error{};
    return ErrorSet(@field(Stack, name));
}

const TestStack = @import("../testing/Text.zig");
const TestSystem = System(TestStack);

const red: geometry.Color = .rgb(0xff0000);

fn expectRects(expected: []const geometry.Rect, records: []const scene.Record) !void {
    try std.testing.expectEqual(expected.len, records.len);
    for (expected, records) |rect, record| try std.testing.expectEqual(rect, record.rect);
}

test "a line shapes once, and a second lookup hits" {
    const gpa = std.testing.allocator;
    var system: TestSystem = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);

    const first = try system.line(gpa, .none, "hello", .{}, 16, null, .{});
    try std.testing.expectEqual(1, system.stack.shape_calls);
    try std.testing.expectEqual(1, system.stack.match_calls);

    // Found by its hash, then by its reference.
    try std.testing.expectEqual(first, try system.line(gpa, .none, "hello", .{}, 16, null, .{}));
    try std.testing.expectEqual(first, try system.line(gpa, first, "hello", .{}, 16, null, .{}));
    try std.testing.expectEqual(1, system.stack.shape_calls);
    try std.testing.expectEqual(1, system.stack.match_calls);

    // Other bytes, another size and another font are other lines.
    const other_bytes = try system.line(gpa, .none, "hellp", .{}, 16, null, .{});
    const other_size = try system.line(gpa, .none, "hello", .{}, 18, null, .{});
    const other_font = try system.line(gpa, .none, "hello", .{ .weight = .bold }, 16, null, .{});
    try std.testing.expectEqual(4, system.stack.shape_calls);
    try std.testing.expectEqual(2, system.stack.match_calls);
    for ([_]text.LineRef{ other_bytes, other_size, other_font }) |other| {
        try std.testing.expect(other.index != first.index);
    }
    try std.testing.expectEqual(first, try system.line(gpa, .none, "hello", .{}, 16, null, .{}));
    try std.testing.expectEqual(4, system.stack.shape_calls);
}

test "each font shapes in the face the stack matched for it" {
    const gpa = std.testing.allocator;
    var system: TestSystem = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);

    // Fonts of one family that differ only in weight or slant must each
    // find their own face, however the system keeps the faces it matched.
    const fonts = [_]text.Font{ .{}, .{ .weight = .bold }, .{ .italic = true }, .{ .weight = .bold, .italic = true }, .{ .weight = .medium } };
    for (0..2) |_| {
        for (fonts) |font| {
            const ref = try system.line(gpa, .none, "a", font, 16, null, .{});
            try std.testing.expectEqual(try system.stack.matchFont(font), system.lines.at(ref).glyphs[0].font);
        }
    }
}

test "a stale reference misses and the line is shaped again" {
    const gpa = std.testing.allocator;
    // No two lines fit this budget, so each new line evicts the last.
    var system: TestSystem = try .init(gpa, std.testing.io, .{ .line_budget = 1 });
    defer system.deinit(gpa);

    const first = try system.line(gpa, .none, "first", .{}, 16, null, .{});
    try std.testing.expectEqual(first, try system.line(gpa, first, "first", .{}, 16, null, .{}));
    try std.testing.expectEqual(1, system.stack.shape_calls);

    _ = try system.line(gpa, .none, "second", .{}, 16, null, .{});
    try std.testing.expectEqual(2, system.stack.shape_calls);
    try std.testing.expectEqual(1, system.lines.count());

    const again = try system.line(gpa, first, "first", .{}, 16, null, .{});
    try std.testing.expectEqual(3, system.stack.shape_calls);
    try std.testing.expect(!std.meta.eql(first, again));
    try std.testing.expectEqual(geometry.Size{ .w = 40, .h = 16 }, system.measure(again, null, .{}));
}

test "wrapping to the width of seven glyphs gives two rows and shapes nothing" {
    const gpa = std.testing.allocator;
    var system: TestSystem = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);

    // At 16 pixels a glyph advances by 8 and a line is 16 tall.
    const ref = try system.line(gpa, .none, "aaa bbb ccc", .{}, 16, null, .{});
    try std.testing.expectEqual(geometry.Size{ .w = 11 * 8, .h = 16 }, system.measure(ref, null, .{}));

    // "aaa bbb" is seven glyphs, the space after it hangs, and "ccc" is three.
    try std.testing.expectEqual(geometry.Size{ .w = 7 * 8, .h = 2 * 16 }, system.measure(ref, 7 * 8, .{}));
    try std.testing.expectEqualSlices(wrap.Row, &.{
        .{ .first = 0, .end = 8, .x = 0, .width = 7 * 8 },
        .{ .first = 8, .end = 11, .x = 8 * 8, .width = 3 * 8 },
    }, system.lines.at(ref).rowSlice());

    try std.testing.expectEqual(geometry.Size{ .w = 3 * 8, .h = 3 * 16 }, system.measure(ref, 6 * 8, .{}));
    try std.testing.expectEqual(geometry.Size{ .w = 3 * 8, .h = 3 * 16 }, system.measure(ref, 0, .{}));
    try std.testing.expectEqual(geometry.Size{ .w = 11 * 8, .h = 16 }, system.measure(ref, 11 * 8, .{}));
    try std.testing.expectEqual(1, system.stack.shape_calls);
}

/// The left edge of each record, in the order `emit` appended them, which
/// is the order of the text.
fn expectLefts(expected: []const f32, records: []const scene.Record) !void {
    try std.testing.expectEqual(expected.len, records.len);
    for (expected, records) |x, record| try std.testing.expectEqual(x, record.rect.x);
}

const rtl: bidi.Properties = .{ .direction = .right_to_left };

test "a line of Hebrew reads right to left, and text that is all left to right keeps no levels" {
    const gpa = std.testing.allocator;
    var system: TestSystem = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var out: std.ArrayList(scene.Record) = .empty;
    defer out.deinit(gpa);

    // Three letters 8 wide: the first of the text stands at the right.
    const ref = try system.line(gpa, .none, "\u{5d0}\u{5d1}\u{5d2}", .{}, 16, null, rtl);
    try system.emit(gpa, ref, .{ .color = red }, &target, &out);
    try expectLefts(&.{ 16, 8, 0 }, out.items);
    try std.testing.expectEqual(geometry.Size{ .w = 24, .h = 16 }, system.measure(ref, null, .{}));

    const latin = try system.line(gpa, .none, "abc", .{}, 16, null, .{});
    try std.testing.expectEqual(0, system.lines.at(latin).levels.len);
    // The same bytes read right to left are another line.
    const latin_rtl = try system.line(gpa, .none, "abc", .{}, 16, null, rtl);
    try std.testing.expect(latin_rtl.index != latin.index);
}

test "a Hebrew word inside a Latin line stands reversed in its place" {
    const gpa = std.testing.allocator;
    var system: TestSystem = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var out: std.ArrayList(scene.Record) = .empty;
    defer out.deinit(gpa);

    // "ab " then two Hebrew letters, then " cd". White space has no record.
    const ref = try system.line(gpa, .none, "ab \u{5d0}\u{5d1} cd", .{}, 16, null, .{});
    try system.emit(gpa, ref, .{ .color = red }, &target, &out);
    try expectLefts(&.{ 0, 8, 32, 24, 48, 56 }, out.items);
}

test "a paragraph that reads right to left wraps on its logical text, and each row is reordered" {
    const gpa = std.testing.allocator;
    var system: TestSystem = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var out: std.ArrayList(scene.Record) = .empty;
    defer out.deinit(gpa);

    // Two words of two letters, three glyphs wide: the first word is the
    // first row, its space hangs past the row's start on the left, and each
    // row reads from the right.
    const ref = try system.line(gpa, .none, "\u{5d0}\u{5d1} \u{5d2}\u{5d3}", .{}, 16, null, rtl);
    try std.testing.expectEqual(geometry.Size{ .w = 16, .h = 32 }, system.measure(ref, 24, .{}));
    try system.emit(gpa, ref, .{ .color = red, .width = 24 }, &target, &out);
    try expectLefts(&.{ 8, 0, 8, 0 }, out.items);
    try std.testing.expectEqual(16, out.items[2].rect.y - out.items[0].rect.y);

    // A shorter last row stands at the right, where the first one ends.
    out.clearRetainingCapacity();
    const uneven = try system.line(gpa, .none, "\u{5d0}\u{5d1}\u{5d2} \u{5d3}", .{}, 16, null, rtl);
    try system.emit(gpa, uneven, .{ .color = red, .width = 32 }, &target, &out);
    try expectLefts(&.{ 16, 8, 0, 16 }, out.items);
}

test "an ellipsis at the start or in the middle stands where the row reads it, in either direction" {
    const gpa = std.testing.allocator;
    var system: TestSystem = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var out: std.ArrayList(scene.Record) = .empty;
    defer out.deinit(gpa);
    const start: wrap.Cut = .{ .wrap = false, .ellipsis = .start };
    const middle: wrap.Cut = .{ .wrap = false, .ellipsis = .middle };

    // Ten letters 8 wide in 56. The glyphs come first, in the order of the
    // text, and then the ellipsis: "…efghij", and "abc…hij".
    const latin = try system.line(gpa, .none, "abcdefghij", .{}, 16, null, .{});
    try system.shapeEllipsis(gpa, latin);
    try std.testing.expectEqual(geometry.Size{ .w = 56, .h = 16 }, system.measure(latin, 56, start));
    try system.emit(gpa, latin, .{ .color = red, .width = 56, .cut = start }, &target, &out);
    try expectLefts(&.{ 8, 16, 24, 32, 40, 48, 0 }, out.items);
    out.clearRetainingCapacity();
    try system.emit(gpa, latin, .{ .color = red, .width = 56, .cut = middle }, &target, &out);
    try expectLefts(&.{ 0, 8, 16, 32, 40, 48, 24 }, out.items);

    // Six Hebrew letters in 40. The start of a row that reads right to
    // left is at its right, so the end it keeps stands at the left with
    // the ellipsis right of it, and in the middle the start it keeps
    // stands right of the ellipsis.
    const hebrew = try system.line(gpa, .none, "\u{5d0}\u{5d1}\u{5d2}\u{5d3}\u{5d4}\u{5d5}", .{}, 16, null, rtl);
    try system.shapeEllipsis(gpa, hebrew);
    out.clearRetainingCapacity();
    try system.emit(gpa, hebrew, .{ .color = red, .width = 40, .cut = start }, &target, &out);
    try expectLefts(&.{ 24, 16, 8, 0, 32 }, out.items);
    out.clearRetainingCapacity();
    try system.emit(gpa, hebrew, .{ .color = red, .width = 40, .cut = middle }, &target, &out);
    try expectLefts(&.{ 32, 24, 8, 0, 16 }, out.items);
    // At its end, as before, the ellipsis stands at the left.
    out.clearRetainingCapacity();
    try system.emit(gpa, hebrew, .{ .color = red, .width = 40, .cut = .{ .wrap = false, .ellipsis = .end } }, &target, &out);
    try expectLefts(&.{ 32, 24, 16, 8, 0 }, out.items);
    // In 44 the row keeps as much and is 40 wide. It ends at the right of
    // the 44, and the 4 it leaves stand at its left, after its end.
    try std.testing.expectEqual(geometry.Size{ .w = 44, .h = 16 }, system.measure(hebrew, 44, start));
    out.clearRetainingCapacity();
    try system.emit(gpa, hebrew, .{ .color = red, .width = 44, .cut = start }, &target, &out);
    try expectLefts(&.{ 28, 20, 12, 4, 36 }, out.items);
}

test "the hyphen of a Hebrew word stands left of it in a line that reads left to right" {
    const gpa = std.testing.allocator;
    var system: TestSystem = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var out: std.ArrayList(scene.Record) = .empty;
    defer out.deinit(gpa);

    // Three letters, the soft hyphen, whose glyph is 8 wide here, and the
    // hyphen in 40, and two letters on the second row.
    const ref = try system.line(gpa, .none, "\u{5d0}\u{5d1}\u{5d2}\u{ad}\u{5d3}\u{5d4}", .{}, 16, null, .{});
    try system.shapeHyphen(gpa, ref, .auto, 0, .{});
    try std.testing.expectEqual(geometry.Size{ .w = 40, .h = 32 }, system.measure(ref, 40, .{}));
    try system.emit(gpa, ref, .{ .color = red, .width = 40 }, &target, &out);
    try expectLefts(&.{ 24, 16, 8, 32, 0, 8, 0 }, out.items);
}

test "hyphens of a letter spacing that moves on go with the lines that show them" {
    const gpa = std.testing.allocator;
    var system: TestSystem = try .init(gpa, std.testing.io, .{ .line_budget = 1 << 16 });
    defer system.deinit(gpa);
    for (0..2000) |step| {
        const letter = @as(f32, @floatFromInt(step)) / 1000;
        const ref = try system.spacedLine(gpa, "ab\u{ad}cd", .{}, 16, null, .{}, .{ .letter = letter });
        try system.shapeHyphen(gpa, ref, .auto, letter, .{});
        try std.testing.expectEqual(8 + letter, system.hyphenOf(system.lines.at(ref)).width);
    }
    try std.testing.expect(system.lines.count() < 200);
    try std.testing.expect(system.hyphens.entries.count() < 400);
}

test "a text whose spacing changes again is not shaped again, and stands as one that is new does" {
    const gpa = std.testing.allocator;
    const FallbackSystem = System(@import("../testing/FallbackText.zig"));
    var moved: FallbackSystem = try .init(gpa, std.testing.io, .{});
    defer moved.deinit(gpa);
    // Two rows of runs that read both ways, one with a ligature that letter
    // spacing takes apart and one with a glyph of a taller face.
    const bytes = "ab <= \u{5d0}(\u{5d1}) c\nd W 12 \u{5d0}";
    const Step = struct { device: spacing.Device, shapes: bool };
    const steps = [_]Step{
        .{ .device = .{ .word = 1 }, .shapes = true },
        .{ .device = .{ .word = 2, .indent = 7 }, .shapes = false },
        .{ .device = .{ .word = 2, .letter = 1 }, .shapes = true },
        .{ .device = .{ .word = 9, .letter = 2.5 }, .shapes = false },
        .{ .device = .{ .word = 9 }, .shapes = false },
        .{ .device = .{ .word = 9, .variant = .{ .oblique = 5 } }, .shapes = true },
        .{ .device = .{ .word = 9, .writing = .{ .mode = .vertical_rl } }, .shapes = true },
        .{ .device = .{ .word = 9, .dominant_baseline = .hanging }, .shapes = true },
        .{ .device = .{ .word = 8, .dominant_baseline = .hanging }, .shapes = false },
    };
    for (steps) |step| {
        var fresh: FallbackSystem = try .init(gpa, std.testing.io, .{});
        defer fresh.deinit(gpa);
        var device = step.device;
        device.is_respaced = true;
        const calls = moved.stack.inner.shape_calls;
        for ([_]bool{ false, true }) |is_item| {
            const refs: [2]text.LineRef = if (is_item) .{
                try moved.spacedItem(gpa, bytes, .{}, 16, &.{}, 0, &.{}, device),
                try fresh.spacedItem(gpa, bytes, .{}, 16, &.{}, 0, &.{}, step.device),
            } else .{
                try moved.spacedLine(gpa, bytes, .{}, 16, null, .{}, device),
                try fresh.spacedLine(gpa, bytes, .{}, 16, null, .{}, step.device),
            };
            const line = moved.lines.at(refs[0]);
            const expected = fresh.lines.at(refs[1]);
            try std.testing.expectEqual(expected.glyphs.len, line.glyphs.len);
            for (expected.glyphs, line.glyphs) |a, b| {
                try std.testing.expectEqual(.{ a.glyph, a.font, a.x, a.y, a.advance, a.cluster }, .{ b.glyph, b.font, b.x, b.y, b.advance, b.cluster });
            }
            try std.testing.expectEqualSlices(wrap.Break, expected.breaks, line.breaks);
            try std.testing.expectEqualSlices(bidi.Level, expected.levels, line.levels);
            try std.testing.expectEqual(.{ true, true }, .{ expected.has_fallback, line.has_fallback });
            try std.testing.expectEqual(expected.wrapped, line.wrapped);
        }
        try std.testing.expectEqual(step.shapes, moved.stack.inner.shape_calls != calls);
    }
}

test "a number in right-to-left text keeps its digits in order" {
    const gpa = std.testing.allocator;
    var system: TestSystem = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var out: std.ArrayList(scene.Record) = .empty;
    defer out.deinit(gpa);

    // A letter, a space and "12": the number stands left of the letter and
    // reads left to right.
    const ref = try system.line(gpa, .none, "\u{5d0} 12", .{}, 16, null, rtl);
    try system.emit(gpa, ref, .{ .color = red }, &target, &out);
    try expectLefts(&.{ 24, 0, 8 }, out.items);
}

test "a bracket in right-to-left text is shaped as its mirror" {
    const gpa = std.testing.allocator;
    var system: TestSystem = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);

    // L4: at an odd level "(" draws as ")" and ")" as "(".
    const ref = try system.line(gpa, .none, "\u{5d0}(\u{5d1})", .{}, 16, null, rtl);
    const glyphs = system.lines.at(ref).glyphs;
    try std.testing.expectEqual(4, glyphs.len);
    try std.testing.expectEqual(')', glyphs[1].glyph);
    try std.testing.expectEqual('(', glyphs[3].glyph);

    // At an even level they stay.
    const latin = try system.line(gpa, .none, "a(b)", .{}, 16, null, .{});
    try std.testing.expectEqual('(', system.lines.at(latin).glyphs[1].glyph);
}

test "hard line breaks start rows, and the last one opens an empty row" {
    const gpa = std.testing.allocator;
    var system: TestSystem = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var out: std.ArrayList(scene.Record) = .empty;
    defer out.deinit(gpa);

    const ref = try system.line(gpa, .none, "ab\r\ncde\n", .{}, 16, null, .{});
    // One call for "ab" and one for "cde": a terminator is never shaped.
    try std.testing.expectEqual(2, system.stack.shape_calls);
    try std.testing.expectEqual(5, system.lines.at(ref).glyphs.len);
    try std.testing.expectEqual(geometry.Size{ .w = 3 * 8, .h = 3 * 16 }, system.measure(ref, null, .{}));

    try system.emit(gpa, ref, .{ .color = red }, &target, &out);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 8, .h = 12 },
        .{ .x = 8, .y = 0, .w = 8, .h = 12 },
        .{ .x = 0, .y = 16, .w = 8, .h = 12 },
        .{ .x = 8, .y = 16, .w = 8, .h = 12 },
        .{ .x = 16, .y = 16, .w = 8, .h = 12 },
    }, out.items);

    const empty = try system.line(gpa, .none, "", .{}, 16, null, .{});
    try std.testing.expectEqual(2, system.stack.shape_calls);
    try std.testing.expectEqual(geometry.Size{ .w = 0, .h = 16 }, system.measure(empty, null, .{}));
}

test "a stated line height sets the rows apart and puts the text in the middle of its row" {
    const gpa = std.testing.allocator;
    var system: TestSystem = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var out: std.ArrayList(scene.Record) = .empty;
    defer out.deinit(gpa);

    // At 16 pixels the ascent is 12 and the descent 4. A line of 24 has 8
    // more, of which 4 go above the text.
    const spaced = try system.line(gpa, .none, "a\nb", .{}, 16, 24, .{});
    try std.testing.expectEqual(geometry.Size{ .w = 8, .h = 2 * 24 }, system.measure(spaced, null, .{}));
    try system.emit(gpa, spaced, .{ .color = red }, &target, &out);
    try expectRects(&.{ .{ .x = 0, .y = 4, .w = 8, .h = 12 }, .{ .x = 0, .y = 28, .w = 8, .h = 12 } }, out.items);

    // The same text with the font's own line height is another line.
    const natural = try system.line(gpa, .none, "a\nb", .{}, 16, null, .{});
    try std.testing.expect(natural.index != spaced.index);
    try std.testing.expectEqual(geometry.Size{ .w = 8, .h = 2 * 16 }, system.measure(natural, null, .{}));
    try std.testing.expectEqual(spaced, try system.line(gpa, .none, "a\nb", .{}, 16, 24, .{}));
    try std.testing.expectEqual(spaced, try system.line(gpa, spaced, "a\nb", .{}, 16, 24, .{}));

    // A line height keeps its fraction, as WebKit keeps it, and one smaller
    // than the font lets the rows overlap: 10.5 is 5.5 less, of which 2.75
    // come off the top, and each row's baseline lands on the nearest pixel,
    // 9 and then 20.
    out.clearRetainingCapacity();
    const tight = try system.line(gpa, .none, "a\nb", .{}, 16, 10.5, .{});
    try std.testing.expectEqual(geometry.Size{ .w = 8, .h = 2 * 10.5 }, system.measure(tight, null, .{}));
    try system.emit(gpa, tight, .{ .color = red }, &target, &out);
    try expectRects(&.{ .{ .x = 0, .y = -3, .w = 8, .h = 12 }, .{ .x = 0, .y = 8, .w = 8, .h = 12 } }, out.items);
}

test "a second emit copies the records to its origin and asks the stack and the atlas nothing" {
    const gpa = std.testing.allocator;
    var system: TestSystem = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var out: std.ArrayList(scene.Record) = .empty;
    defer out.deinit(gpa);

    const ref = try system.line(gpa, .none, "ab a", .{}, 16, null, .{});
    try system.emit(gpa, ref, .{ .origin = .{ .x = 10, .y = 20 }, .color = red }, &target, &out);

    // A box is 8 by 12 and stands on the baseline, 12 below the top. The
    // space has no bitmap. Each bitmap sits one texel inside its cell, and
    // the second "a" is the first one's glyph.
    try std.testing.expectEqualSlices(scene.Record, &.{
        .glyph(.{ .x = 10, .y = 20, .w = 8, .h = 12 }, .{ .x = 1, .y = 1, .w = 8, .h = 12 }, 0, red),
        .glyph(.{ .x = 18, .y = 20, .w = 8, .h = 12 }, .{ .x = 11, .y = 1, .w = 8, .h = 12 }, 0, red),
        .glyph(.{ .x = 34, .y = 20, .w = 8, .h = 12 }, .{ .x = 1, .y = 1, .w = 8, .h = 12 }, 0, red),
    }, out.items);
    try std.testing.expectEqual(2, target.uploads.items.len);
    try std.testing.expectEqual(3, system.stack.rasterize_calls);
    try std.testing.expectEqual(4, system.atlas.lookups);

    const blue: geometry.Color = .rgba(0x0000ff80);
    try system.emit(gpa, ref, .{ .origin = .{ .x = 110, .y = 220 }, .color = blue }, &target, &out);

    try std.testing.expectEqual(1, system.stack.shape_calls);
    try std.testing.expectEqual(3, system.stack.rasterize_calls);
    try std.testing.expectEqual(4, system.atlas.lookups);
    try std.testing.expectEqual(2, target.uploads.items.len);
    try std.testing.expectEqual(6, out.items.len);
    for (out.items[0..3], out.items[3..6]) |first, second| {
        var moved = first;
        moved.rect.x += 100;
        moved.rect.y += 200;
        moved.color = blue;
        try std.testing.expectEqual(moved, second);
    }
}

test "a warm line, measure and emit allocate nothing" {
    var failing: std.testing.FailingAllocator = .init(std.testing.allocator, .{});
    const gpa = failing.allocator();
    var system: TestSystem = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var out: std.ArrayList(scene.Record) = .empty;
    defer out.deinit(gpa);

    const bytes = "the quick brown fox jumps over the lazy dog";
    const width = 20 * 8;
    var ref: text.LineRef = .none;
    var sizes: [2][2]geometry.Size = undefined;
    for (&sizes) |*frame| {
        out.clearRetainingCapacity();
        const before = failing;

        ref = try system.line(gpa, ref, bytes, .{}, 16, null, .{});
        try std.testing.expectEqual(ref, try system.line(gpa, .none, bytes, .{}, 16, null, .{}));
        frame.* = .{ system.measure(ref, null, .{}), system.measure(ref, width, .{}) };
        try system.emit(gpa, ref, .{ .color = red, .width = width }, &target, &out);

        if (frame == &sizes[0]) {
            try std.testing.expect(failing.allocations > before.allocations);
            continue;
        }
        try std.testing.expectEqual(before.allocations, failing.allocations);
        try std.testing.expectEqual(before.deallocations, failing.deallocations);
        try std.testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
        try std.testing.expectEqual(before.freed_bytes, failing.freed_bytes);
        try std.testing.expectEqual(before.resize_index, failing.resize_index);
    }
    try std.testing.expectEqual(sizes[0], sizes[1]);
    try std.testing.expectEqual(geometry.Size{ .w = 19 * 8, .h = 3 * 16 }, sizes[1][1]);
    try std.testing.expectEqual(35, out.items.len);
    try std.testing.expectEqual(1, system.stack.shape_calls);
}

test "wrapped rows are emitted one line height apart, each from the left" {
    const gpa = std.testing.allocator;
    var system: TestSystem = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var out: std.ArrayList(scene.Record) = .empty;
    defer out.deinit(gpa);

    const ref = try system.line(gpa, .none, "aa bb", .{}, 16, null, .{});
    try system.emit(gpa, ref, .{ .color = red, .width = 3 * 8 }, &target, &out);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 8, .h = 12 },
        .{ .x = 8, .y = 0, .w = 8, .h = 12 },
        .{ .x = 0, .y = 16, .w = 8, .h = 12 },
        .{ .x = 8, .y = 16, .w = 8, .h = 12 },
    }, out.items);
    try std.testing.expectEqual(5, system.atlas.lookups);

    // Rows cut another way make the records again, one lookup for each of
    // the five glyphs. Any width that holds the whole line is one way.
    out.clearRetainingCapacity();
    try system.emit(gpa, ref, .{ .color = red }, &target, &out);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 8, .h = 12 },
        .{ .x = 8, .y = 0, .w = 8, .h = 12 },
        .{ .x = 24, .y = 0, .w = 8, .h = 12 },
        .{ .x = 32, .y = 0, .w = 8, .h = 12 },
    }, out.items);
    try std.testing.expectEqual(10, system.atlas.lookups);
    try system.emit(gpa, ref, .{ .color = red, .width = 400 }, &target, &out);
    try std.testing.expectEqual(10, system.atlas.lookups);
    try std.testing.expectEqual(3, system.stack.rasterize_calls);
}

test "records are in logical pixels at any scale" {
    const gpa = std.testing.allocator;
    var system: TestSystem = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var out: std.ArrayList(scene.Record) = .empty;
    defer out.deinit(gpa);

    // A 16 pixel font on a display of scale 2 is shaped at 32 device pixels.
    const ref = try system.line(gpa, .none, "ab", .{}, 32, null, .{});
    try std.testing.expectEqual(geometry.Size{ .w = 32, .h = 32 }, system.measure(ref, null, .{}));
    try system.emit(gpa, ref, .{ .origin = .{ .x = 5, .y = 7 }, .color = red, .scale = 2 }, &target, &out);
    try std.testing.expectEqualSlices(scene.Record, &.{
        .glyph(.{ .x = 5, .y = 7, .w = 8, .h = 12 }, .{ .x = 1, .y = 1, .w = 16, .h = 24 }, 0, red),
        .glyph(.{ .x = 13, .y = 7, .w = 8, .h = 12 }, .{ .x = 19, .y = 1, .w = 16, .h = 24 }, 0, red),
    }, out.items);

    // The same line at another scale gets records of its own.
    out.clearRetainingCapacity();
    try system.emit(gpa, ref, .{ .color = red, .scale = 1 }, &target, &out);
    try expectRects(&.{ .{ .x = 0, .y = 0, .w = 16, .h = 24 }, .{ .x = 16, .y = 0, .w = 16, .h = 24 } }, out.items);
    try std.testing.expectEqual(2, system.stack.rasterize_calls);
}

test "a color glyph is an image record that takes only the alpha of the text color" {
    const gpa = std.testing.allocator;
    var system: TestSystem = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var out: std.ArrayList(scene.Record) = .empty;
    defer out.deinit(gpa);

    const ref = try system.line(gpa, .none, "a\u{1F600}", .{}, 16, null, .{});
    try system.emit(gpa, ref, .{ .color = .rgba(0xff000080) }, &target, &out);
    var face: scene.Record = .image(.{ .x = 8, .y = 0, .w = 8, .h = 12 }, .{ .x = 1, .y = 1, .w = 8, .h = 12 }, 0, .rgba(0xffffff80));
    face.padding = 0;
    try std.testing.expectEqualSlices(scene.Record, &.{ .glyph(.{ .x = 0, .y = 0, .w = 8, .h = 12 }, .{ .x = 1, .y = 1, .w = 8, .h = 12 }, 0, .rgba(0xff000080)), face }, out.items);
    try std.testing.expectEqual(scene.AtlasFormat.a8, target.uploads.items[0].format);
    try std.testing.expectEqual(scene.AtlasFormat.rgba8, target.uploads.items[1].format);
}

/// A stack whose glyphs advance by a pixel and a quarter.
const Quarters = struct {
    inner: TestStack,
    keys: [4]text.GlyphKey = undefined,
    key_count: usize = 0,

    pub const Options = TestStack.Options;

    pub fn init(gpa: Allocator, io: std.Io, options: Options) !Quarters {
        return .{ .inner = try .init(gpa, io, options) };
    }

    pub fn deinit(stack: *Quarters) void {
        stack.inner.deinit();
    }

    pub fn matchFont(stack: *Quarters, font: text.Font) !text.FontId {
        return stack.inner.matchFont(font);
    }

    pub fn metrics(stack: *Quarters, font: text.FontId, px: f32) text.Metrics {
        return stack.inner.metrics(font, px);
    }

    pub fn shape(stack: *Quarters, gpa: Allocator, bytes: []const u8, font: text.FontId, px: f32, direction: text.Direction, out: *std.ArrayList(text.ShapedGlyph)) !void {
        const first = out.items.len;
        try stack.inner.shape(gpa, bytes, font, px, direction, out);
        for (out.items[first..], 0..) |*glyph, index| {
            glyph.advance = 1.25;
            glyph.x = 1.25 * @as(f32, @floatFromInt(index));
        }
    }

    pub fn rasterize(stack: *Quarters, gpa: Allocator, key: text.GlyphKey, out: *std.ArrayList(u8)) !text.GlyphImage {
        stack.keys[stack.key_count] = key;
        stack.key_count += 1;
        return stack.inner.rasterize(gpa, key, out);
    }
};

/// A stack that keeps the first of the reader's languages, as the FreeType
/// stack keeps the forms of Han they ask for, and shapes as `TestStack`.
const Readers = struct {
    inner: TestStack,
    first: text.Language = .none,

    pub const Options = TestStack.Options;

    pub fn init(gpa: Allocator, io: std.Io, options: Options) !Readers {
        return .{ .inner = try .init(gpa, io, options) };
    }

    pub fn deinit(stack: *Readers) void {
        stack.inner.deinit();
    }

    pub fn matchFont(stack: *Readers, font: text.Font) !text.FontId {
        return stack.inner.matchFont(font);
    }

    pub fn metrics(stack: *Readers, font: text.FontId, px: f32) text.Metrics {
        return stack.inner.metrics(font, px);
    }

    pub fn shape(stack: *Readers, gpa: Allocator, bytes: []const u8, font: text.FontId, px: f32, direction: text.Direction, out: *std.ArrayList(text.ShapedGlyph)) !void {
        return stack.inner.shape(gpa, bytes, font, px, direction, out);
    }

    pub fn rasterize(stack: *Readers, gpa: Allocator, key: text.GlyphKey, out: *std.ArrayList(u8)) !text.GlyphImage {
        return stack.inner.rasterize(gpa, key, out);
    }

    pub fn setLanguages(stack: *Readers, languages: []const text.Language) bool {
        const first: text.Language = if (languages.len == 0) .none else languages[0];
        if (std.meta.eql(first, stack.first)) return false;
        stack.first = first;
        return true;
    }
};

test "a change of the reader's languages shapes each line again, and one that changes nothing keeps them" {
    const gpa = std.testing.allocator;
    var system: System(Readers) = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);
    _ = try system.line(gpa, .none, "hello", .{}, 16, null, .{});
    try std.testing.expectEqual(1, system.stack.inner.shape_calls);
    try std.testing.expect(!system.setLanguages(gpa, &.{}));
    _ = try system.line(gpa, .none, "hello", .{}, 16, null, .{});
    try std.testing.expectEqual(1, system.stack.inner.shape_calls);
    try std.testing.expect(system.setLanguages(gpa, &.{.of("ja")}));
    _ = try system.line(gpa, .none, "hello", .{}, 16, null, .{});
    try std.testing.expectEqual(2, system.stack.inner.shape_calls);
}

test "a pen between pixels picks the bitmap for its quarter" {
    const gpa = std.testing.allocator;
    var system: System(Quarters) = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var out: std.ArrayList(scene.Record) = .empty;
    defer out.deinit(gpa);

    const ref = try system.line(gpa, .none, "aaaaa", .{}, 16, null, .{});
    // Five advances of 1.25 keep their fraction.
    try std.testing.expectEqual(geometry.Size{ .w = 6.25, .h = 16 }, system.measure(ref, null, .{}));
    try system.emit(gpa, ref, .{ .color = red }, &target, &out);

    // Pens at 0, 1.25, 2.5, 3.75 and 5: the fifth shares the first's bitmap.
    const xs = [_]f32{ 0, 1, 2, 3, 5 };
    for (out.items, xs) |record, x| try std.testing.expectEqual(x, record.rect.x);
    try std.testing.expectEqual(4, system.stack.key_count);
    for (system.stack.keys, 0..) |key, quarter| {
        try std.testing.expectEqual(quarter, key.subpixel_x);
        try std.testing.expectEqual(text.GlyphKey.sizeFromPixels(16), key.size);
        try std.testing.expectEqual('a', key.glyph);
    }
}

test "a text whose corner stands at a fraction of a pixel rounds each row's baseline from the page" {
    const gpa = std.testing.allocator;
    var system: TestSystem = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var out: std.ArrayList(scene.Record) = .empty;
    defer out.deinit(gpa);

    // Rows 10.5 apart have their baselines at 9.25 and 19.75, 12 below the
    // top of each glyph. A corner a quarter of a pixel below its device
    // pixel puts them at 9.5 and 20: the first goes a half up to 10, where
    // the row alone goes to 9, and the second stays.
    const tight = try system.line(gpa, .none, "a\nb", .{}, 16, 10.5, .{});
    try system.emit(gpa, tight, .{ .color = red, .corner = .{ .y = 0.25 } }, &target, &out);
    try expectRects(&.{ .{ .x = 0, .y = -2, .w = 8, .h = 12 }, .{ .x = 0, .y = 8, .w = 8, .h = 12 } }, out.items);

    // Half a pixel above it, they stand at 8.75 and 19.25, and the second
    // goes down to 19.
    out.clearRetainingCapacity();
    try system.emit(gpa, tight, .{ .color = red, .corner = .{ .y = -0.5 } }, &target, &out);
    try expectRects(&.{ .{ .x = 0, .y = -3, .w = 8, .h = 12 }, .{ .x = 0, .y = 7, .w = 8, .h = 12 } }, out.items);

    // The same corner again copies the records, and asks the atlas nothing.
    const lookups = system.atlas.lookups;
    out.clearRetainingCapacity();
    try system.emit(gpa, tight, .{ .color = red, .corner = .{ .y = -0.5 }, .origin = .{ .x = 0, .y = 30 } }, &target, &out);
    try expectRects(&.{ .{ .x = 0, .y = 27, .w = 8, .h = 12 }, .{ .x = 0, .y = 37, .w = 8, .h = 12 } }, out.items);
    try std.testing.expectEqual(lookups, system.atlas.lookups);
}

test "a text whose corner stands at a fraction of a pixel picks each glyph's bitmap for its quarter on the page" {
    const gpa = std.testing.allocator;
    var system: System(Quarters) = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var out: std.ArrayList(scene.Record) = .empty;
    defer out.deinit(gpa);

    // Pens 1.25 apart from a corner half a pixel left of its device pixel
    // stand at -0.5, 0.75, 2, 3.25 and 4.5.
    const ref = try system.line(gpa, .none, "aaaaa", .{}, 16, null, .{});
    try system.emit(gpa, ref, .{ .color = red, .corner = .{ .x = -0.5 } }, &target, &out);
    const xs = [_]f32{ -1, 0, 2, 3, 4 };
    for (out.items, xs) |record, x| try std.testing.expectEqual(x, record.rect.x);
    const quarters = [_]u8{ 2, 3, 0, 1 };
    try std.testing.expectEqual(4, system.stack.key_count);
    for (system.stack.keys, quarters) |key, quarter| try std.testing.expectEqual(quarter, key.subpixel_x);
}

test "a line is painted again after the atlas starts over" {
    const gpa = std.testing.allocator;
    var system: TestSystem = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var out: std.ArrayList(scene.Record) = .empty;
    defer out.deinit(gpa);

    // At 2,000 pixels a box is 1,000 by 1,500, so a page holds two and the
    // atlas holds eight.
    const px = 2000;
    const eight = try system.line(gpa, .none, "abcdefgh", .{}, px, null, .{});
    try system.emit(gpa, eight, .{ .color = red }, &target, &out);
    try std.testing.expectEqual(0, system.atlas.generation);
    try std.testing.expectEqual(scene.atlas_max_pages - 1, out.items[7].page);

    out.clearRetainingCapacity();
    const two = try system.line(gpa, .none, "ab", .{}, px, null, .{});
    try system.emit(gpa, two, .{ .color = red }, &target, &out);
    try std.testing.expectEqual(0, system.atlas.generation);
    try std.testing.expectEqual([2]u16{ 0, 1 }, .{ out.items[0].page, out.items[0].a[0] });
    try std.testing.expectEqual([2]u16{ 0, 1003 }, .{ out.items[1].page, out.items[1].a[0] });

    // "x" finds no room. The atlas starts over with "x" in its first cell,
    // and the line is made again from its first glyph, so no record points
    // at a cleared page.
    out.clearRetainingCapacity();
    const four = try system.line(gpa, .none, "abxy", .{}, px, null, .{});
    try system.emit(gpa, four, .{ .color = red }, &target, &out);
    try std.testing.expectEqual(1, system.atlas.generation);
    try std.testing.expectEqual(4, out.items.len);
    const pages = [_]u16{ 0, 1, 0, 1 };
    const source_xs = [_]u16{ 1003, 1, 1, 1003 };
    for (out.items, pages, source_xs) |record, page, source_x| {
        try std.testing.expectEqual(page, record.page);
        try std.testing.expectEqual(source_x, record.a[0]);
    }

    // The records "ab" kept are stale. Its next emit sees the generation
    // and makes them anew, from glyphs the atlas now holds elsewhere.
    out.clearRetainingCapacity();
    const lookups = system.atlas.lookups;
    const rasterize_calls = system.stack.rasterize_calls;
    try system.emit(gpa, two, .{ .color = red }, &target, &out);
    try std.testing.expectEqual(lookups + 2, system.atlas.lookups);
    try std.testing.expectEqual(rasterize_calls, system.stack.rasterize_calls);
    try std.testing.expectEqual(1, system.atlas.generation);
    try std.testing.expectEqual([2]u16{ 0, 1003 }, .{ out.items[0].page, out.items[0].a[0] });
    try std.testing.expectEqual([2]u16{ 1, 1 }, .{ out.items[1].page, out.items[1].a[0] });

    target.uploads.clearRetainingCapacity();
    target.upload_bytes.clearRetainingCapacity();
    const nine = try system.line(gpa, .none, "abcdefghi", .{}, px, null, .{});
    try std.testing.expectError(error.AtlasFull, system.emit(gpa, nine, .{ .color = red }, &target, &out));
}

/// A stack whose font has no glyph for U+2026, which it shapes as glyph 0.
const NoEllipsis = struct {
    inner: TestStack,

    pub const Options = TestStack.Options;

    pub fn init(gpa: Allocator, io: std.Io, options: Options) !NoEllipsis {
        return .{ .inner = try .init(gpa, io, options) };
    }

    pub fn deinit(stack: *NoEllipsis) void {
        stack.inner.deinit();
    }

    pub fn matchFont(stack: *NoEllipsis, font: text.Font) !text.FontId {
        return stack.inner.matchFont(font);
    }

    pub fn metrics(stack: *NoEllipsis, font: text.FontId, px: f32) text.Metrics {
        return stack.inner.metrics(font, px);
    }

    pub fn shape(stack: *NoEllipsis, gpa: Allocator, bytes: []const u8, font: text.FontId, px: f32, direction: text.Direction, out: *std.ArrayList(text.ShapedGlyph)) !void {
        const first = out.items.len;
        try stack.inner.shape(gpa, bytes, font, px, direction, out);
        for (out.items[first..]) |*glyph| {
            if (glyph.glyph == 0x2026) glyph.glyph = 0;
        }
    }

    pub fn rasterize(stack: *NoEllipsis, gpa: Allocator, key: text.GlyphKey, out: *std.ArrayList(u8)) !text.GlyphImage {
        return stack.inner.rasterize(gpa, key, out);
    }
};

test "an ellipsis is shaped once for each font and size, and is three dots where the font lacks U+2026" {
    const gpa = std.testing.allocator;
    var system: System(NoEllipsis) = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);
    var target: scene.Scene = .empty;
    defer target.deinit(gpa);
    var out: std.ArrayList(scene.Record) = .empty;
    defer out.deinit(gpa);

    const ref = try system.line(gpa, .none, "aaaa bbbb", .{}, 16, null, .{});
    try system.shapeEllipsis(gpa, ref);
    // One line, then U+2026 and "...".
    try std.testing.expectEqual(3, system.stack.inner.shape_calls);
    try system.shapeEllipsis(gpa, ref);
    const other = try system.line(gpa, .none, "cccc dddd", .{}, 16, null, .{});
    try system.shapeEllipsis(gpa, other);
    try std.testing.expectEqual(4, system.stack.inner.shape_calls);

    // Three dots of 8 leave room for "aaa" in 48.
    const cut: wrap.Cut = .{ .wrap = false, .ellipsis = .end };
    try std.testing.expectEqual(geometry.Size{ .w = 48, .h = 16 }, system.measure(ref, 48, cut));
    try system.emit(gpa, ref, .{ .color = red, .width = 48, .cut = cut }, &target, &out);
    try expectRects(&.{
        .{ .x = 0, .y = 0, .w = 8, .h = 12 },
        .{ .x = 8, .y = 0, .w = 8, .h = 12 },
        .{ .x = 16, .y = 0, .w = 8, .h = 12 },
        .{ .x = 24, .y = 0, .w = 8, .h = 12 },
        .{ .x = 32, .y = 0, .w = 8, .h = 12 },
        .{ .x = 40, .y = 0, .w = 8, .h = 12 },
    }, out.items);

    // Another size is another ellipsis.
    const larger = try system.line(gpa, .none, "aaaa bbbb", .{}, 20, null, .{});
    try system.shapeEllipsis(gpa, larger);
    try std.testing.expectEqual(7, system.stack.inner.shape_calls);
}

test "one line cut two ways at one width gives each cut its own rows" {
    const gpa = std.testing.allocator;
    var system: TestSystem = try .init(gpa, std.testing.io, .{});
    defer system.deinit(gpa);

    const ref = try system.line(gpa, .none, "aaaa bbbb", .{}, 16, null, .{});
    try system.shapeEllipsis(gpa, ref);
    const ellipsis: wrap.Cut = .{ .wrap = false, .ellipsis = .end };
    try std.testing.expectEqual(geometry.Size{ .w = 48, .h = 16 }, system.measure(ref, 48, ellipsis));
    try std.testing.expectEqual(geometry.Size{ .w = 32, .h = 32 }, system.measure(ref, 48, .{}));
    try std.testing.expectEqual(geometry.Size{ .w = 48, .h = 16 }, system.measure(ref, 48, ellipsis));
    try std.testing.expectEqual(geometry.Size{ .w = 32, .h = 16 }, system.measure(ref, 48, .{ .max_rows = 1 }));
}
