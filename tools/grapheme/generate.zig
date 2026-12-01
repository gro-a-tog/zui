//! Makes `src/edit/properties.zig`, the table of the code point properties
//! that editing reads, from the Unicode Character Database.
//!
//! To get started, run this tool with no arguments and read the help message.

const std = @import("std");
const Io = std.Io;
const mem = std.mem;
const fatal = std.process.fatal;

/// One more than the last code point.
const code_point_count = 0x110000;

const Break = enum(u4) {
    other,
    cr,
    lf,
    control,
    extend,
    zwj,
    regional_indicator,
    prepend,
    spacing_mark,
    l,
    v,
    t,
    lv,
    lvt,
    extended_pictographic,

    /// The values as `GraphemeBreakProperty.txt` spells them.
    const names: std.StaticStringMap(Break) = .initComptime(.{
        .{ "CR", .cr },
        .{ "LF", .lf },
        .{ "Control", .control },
        .{ "Extend", .extend },
        .{ "ZWJ", .zwj },
        .{ "Regional_Indicator", .regional_indicator },
        .{ "Prepend", .prepend },
        .{ "SpacingMark", .spacing_mark },
        .{ "L", .l },
        .{ "V", .v },
        .{ "T", .t },
        .{ "LV", .lv },
        .{ "LVT", .lvt },
    });
};

const Conjunct = enum(u2) {
    none,
    consonant,
    extend,
    linker,

    /// The values as `DerivedCoreProperties.txt` spells them.
    const names: std.StaticStringMap(Conjunct) = .initComptime(.{
        .{ "Consonant", .consonant },
        .{ "Extend", .extend },
        .{ "Linker", .linker },
    });
};

const Kind = enum(u2) {
    word,
    space,
    punctuation,
};

const Properties = bitpack struct(u8) {
    grapheme_break: Break = .other,
    conjunct: Conjunct = .none,
    kind: Kind = .word,
};

/// The data files the table is made from, as paths under a version's `ucd`
/// directory on unicode.org. The tool reads each by its last component.
const sources = [_][]const u8{
    "auxiliary/GraphemeBreakProperty.txt",
    "emoji/emoji-data.txt",
    "DerivedCoreProperties.txt",
    "extracted/DerivedGeneralCategory.txt",
    "PropList.txt",
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;

    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 2 or mem.eql(u8, args[1], "--help")) {
        const stderr = std.debug.lockStderr(&.{});
        const w = &stderr.file_writer.interface;
        usage(w, args[0]) catch std.process.exit(2);
        std.process.exit(1);
    }

    var ucd_dir = try Io.Dir.cwd().openDir(io, args[1], .{});
    defer ucd_dir.close(io);

    var files: [sources.len][]const u8 = undefined;
    for (&files, sources) |*file, source| {
        const name = Io.Dir.path.basename(source);
        file.* = ucd_dir.readFileAlloc(io, name, arena, .unlimited) catch |err|
            fatal("unable to read {s}: {t}", .{ name, err });
    }

    const version = try versionOf(files[0]);
    for (files[1..], sources[1..]) |file, source| {
        const other = try versionOf(file);
        if (version.order(other) != .eq)
            fatal("{s} is of Unicode {f}, and {s} is of {f}", .{ sources[0], version, source, other });
    }

    const table = try arena.alloc(Properties, code_point_count);
    @memset(table, .{});

    var records: RecordIterator = .init(files[0]);
    while (try records.next()) |record| {
        const value = Break.names.get(record.fields[0]) orelse
            fatal("unknown Grapheme_Cluster_Break value '{s}'", .{record.fields[0]});
        for (table[record.first .. record.last + 1]) |*properties| properties.grapheme_break = value;
    }

    // The boundary rules treat Extended_Pictographic as one more break value,
    // which holds only while no such code point has a break value of its own.
    records = .init(files[1]);
    while (try records.next()) |record| {
        if (!mem.eql(u8, record.fields[0], "Extended_Pictographic")) continue;
        for (table[record.first .. record.last + 1], record.first..) |*properties, code_point| {
            if (properties.grapheme_break != .other)
                fatal("U+{X:0>4} is Extended_Pictographic and has the break value {t}", .{ code_point, properties.grapheme_break });
            properties.grapheme_break = .extended_pictographic;
        }
    }

    records = .init(files[2]);
    while (try records.next()) |record| {
        if (!mem.eql(u8, record.fields[0], "InCB")) continue;
        const value = Conjunct.names.get(record.fields[1]) orelse
            fatal("unknown Indic_Conjunct_Break value '{s}'", .{record.fields[1]});
        for (table[record.first .. record.last + 1]) |*properties| properties.conjunct = value;
    }

    records = .init(files[3]);
    while (try records.next()) |record| {
        const category = record.fields[0];
        const is_punctuation = switch (category[0]) {
            'P' => !mem.eql(u8, category, "Pc"),
            'S' => true,
            else => false,
        };
        if (!is_punctuation) continue;
        for (table[record.first .. record.last + 1]) |*properties| properties.kind = .punctuation;
    }

    records = .init(files[4]);
    while (try records.next()) |record| {
        if (!mem.eql(u8, record.fields[0], "White_Space")) continue;
        for (table[record.first .. record.last + 1]) |*properties| properties.kind = .space;
    }

    const stages = try Stages.init(arena, table);

    var stdout_buffer: [4096]u8 = undefined;
    var stdout_writer = Io.File.stdout().writerStreaming(io, &stdout_buffer);
    const stdout = &stdout_writer.interface;
    try render(stdout, version, stages);
    try stdout.flush();
}

fn usage(w: *Io.Writer, arg0: []const u8) Io.Writer.Error!void {
    try w.print(
        \\Usage: {s} /path/to/ucd > src/edit/properties.zig
        \\Alternative Usage: zig run tools/grapheme/generate.zig -- /path/to/ucd > src/edit/properties.zig
        \\
        \\Generates the table of code point properties that zui's text editing reads.
        \\Prints to stdout Zig code which you can use to replace the file src/edit/properties.zig.
        \\
        \\/path/to/ucd is a directory, outside the repository, that holds these files of one
        \\Unicode version, each fetched from https://www.unicode.org/Public/<version>/ucd/
        \\and stored by its last component:
        \\
        \\
    , .{arg0});
    for (sources) |source| try w.print("  {s}\n", .{source});
    try w.writeAll(
        \\
        \\The tests of src/edit/grapheme.zig read src/edit/GraphemeBreakTest.txt, which is
        \\auxiliary/GraphemeBreakTest.txt of the same version. Replace it together with the table.
        \\
    );
}

/// Returns the Unicode version a data file says it is of. Most files carry it
/// in their name on the first line, as in `# PropList-18.0.0.txt`, and
/// `emoji-data.txt` has a `# Version: 18.0.0` line.
fn versionOf(file: []const u8) !std.SemanticVersion {
    var lines = mem.tokenizeScalar(u8, file, '\n');
    while (lines.next()) |line| {
        if (line[0] != '#') break;
        if (mem.cutPrefix(u8, line, "# Version: ")) |text|
            return .parse(mem.trim(u8, text, " \r"));
        // `# emoji-data.txt` has a hyphen and no version, so a name whose
        // last part does not parse is passed over.
        const name = mem.cutSuffix(u8, line, ".txt") orelse continue;
        _, const text = mem.cutScalarLast(u8, name, '-') orelse continue;
        return std.SemanticVersion.parse(text) catch continue;
    }
    fatal("found a data file that does not say which Unicode version it is of", .{});
}

/// A line of a data file: a range of code points, and the fields that follow
/// it up to the comment.
const Record = struct {
    first: u21,
    last: u21,
    fields: [2][]const u8,
};

const RecordIterator = struct {
    lines: mem.TokenIterator(u8, .scalar),

    fn init(file: []const u8) RecordIterator {
        return .{ .lines = mem.tokenizeScalar(u8, file, '\n') };
    }

    fn next(it: *RecordIterator) !?Record {
        while (it.lines.next()) |line| {
            const data, _ = mem.cutScalar(u8, line, '#') orelse .{ line, "" };
            var parts = mem.splitScalar(u8, data, ';');
            const range = mem.trim(u8, parts.first(), " \t\r");
            if (range.len == 0) continue;

            var record: Record = .{ .first = undefined, .last = undefined, .fields = @splat("") };
            if (mem.cut(u8, range, "..")) |ends| {
                record.first = try std.fmt.parseInt(u21, ends[0], 16);
                record.last = try std.fmt.parseInt(u21, ends[1], 16);
            } else {
                record.first = try std.fmt.parseInt(u21, range, 16);
                record.last = record.first;
            }
            if (record.last < record.first or record.last >= code_point_count)
                fatal("bad code point range '{s}'", .{range});

            for (&record.fields) |*field| {
                field.* = mem.trim(u8, parts.next() orelse break, " \t\r");
            }
            return record;
        }
        return null;
    }
};

/// A two-stage table: `stage1` maps the high bits of a code point to a block,
/// and `stage2` holds each distinct block of properties once.
const Stages = struct {
    block_bits: u5,
    stage1: []const u16,
    stage2: []const Properties,

    /// The block sizes to try, as powers of two.
    const candidates = [_]u5{ 5, 6, 7, 8, 9 };

    fn init(arena: mem.Allocator, table: []const Properties) !Stages {
        var best: ?Stages = null;
        for (candidates) |block_bits| {
            const stages = try initBits(arena, table, block_bits);
            if (best == null or stages.byteSize() < best.?.byteSize()) best = stages;
        }
        return best.?;
    }

    fn initBits(arena: mem.Allocator, table: []const Properties, block_bits: u5) !Stages {
        const block_len = @as(usize, 1) << block_bits;
        var blocks: std.StringArrayHashMapUnmanaged(void) = .empty;
        const stage1 = try arena.alloc(u16, table.len >> block_bits);
        for (stage1, 0..) |*index, i| {
            const block = table[i << block_bits ..][0..block_len];
            const entry = try blocks.getOrPut(arena, mem.sliceAsBytes(block));
            index.* = @intCast(entry.index);
        }
        const stage2 = try arena.alloc(Properties, blocks.count() << block_bits);
        for (blocks.keys(), 0..) |block, i| {
            @memcpy(mem.sliceAsBytes(stage2[i << block_bits ..][0..block_len]), block);
        }
        return .{ .block_bits = block_bits, .stage1 = stage1, .stage2 = stage2 };
    }

    /// Whether a block index fits in a byte.
    fn hasNarrowIndex(stages: Stages) bool {
        return (stages.stage2.len >> stages.block_bits) <= 256;
    }

    fn byteSize(stages: Stages) usize {
        const index_size: usize = if (stages.hasNarrowIndex()) 1 else 2;
        return stages.stage1.len * index_size + stages.stage2.len;
    }
};

fn render(w: *Io.Writer, version: std.SemanticVersion, stages: Stages) Io.Writer.Error!void {
    try w.print(
        \\//! The properties of code points that editing reads: how a code point
        \\//! joins its neighbors in a grapheme cluster, and what it is to a word.
        \\//!
        \\//! This file is generated by tools/grapheme/generate.zig from the Unicode
        \\//! Character Database, version {f}. Do not edit it. Change the generator
        \\//! and run it again, as its help message says.
        \\//!
        \\//! The data is © Unicode, Inc. and is used under the Unicode License V3,
        \\//! https://www.unicode.org/license.txt.
        \\
        \\const std = @import("std");
        \\
        \\/// The version of the Unicode Character Database that the table holds.
        \\pub const unicode_version: std.SemanticVersion = .{{ .major = {d}, .minor = {d}, .patch = {d} }};
        \\
        \\/// The Grapheme_Cluster_Break property. `extended_pictographic` is every
        \\/// code point whose Extended_Pictographic property is Yes. Each of them has
        \\/// the break value Other, so the two properties fit in one.
        \\pub const Break = enum(u4) {{
        \\
    , .{ version, version.major, version.minor, version.patch });
    try renderFields(w, Break);
    try w.writeAll(
        \\};
        \\
        \\/// The Indic_Conjunct_Break property.
        \\pub const Conjunct = enum(u2) {
        \\
    );
    try renderFields(w, Conjunct);
    try w.writeAll(
        \\};
        \\
        \\/// What a code point is to a word. `space` is the White_Space property,
        \\/// `punctuation` is a General_Category of P or S other than Pc, the
        \\/// connectors such as the underscore, and `word` is every other code point.
        \\pub const Kind = enum(u2) {
        \\
    );
    try renderFields(w, Kind);
    try w.print(
        \\}};
        \\
        \\pub const Properties = bitpack struct(u8) {{
        \\    grapheme_break: Break,
        \\    conjunct: Conjunct,
        \\    kind: Kind,
        \\}};
        \\
        \\/// Returns the properties of `code_point`. A value past the last code point
        \\/// has the properties of an unassigned one.
        \\pub fn get(code_point: u21) Properties {{
        \\    if (code_point >= stage1.len << block_bits) return unassigned;
        \\    const block: usize = stage1[code_point >> block_bits];
        \\    return @bitCast(stage2[(block << block_bits) | (code_point & block_mask)]);
        \\}}
        \\
        \\const unassigned: Properties = .{{ .grapheme_break = .other, .conjunct = .none, .kind = .word }};
        \\
        \\const block_bits = {d};
        \\const block_mask = (1 << block_bits) - 1;
        \\
        \\/// The block of `stage2` that holds a code point, by the code point's high
        \\/// bits.
        \\const stage1 = [{d}]u{d}{{
        \\
    , .{ stages.block_bits, stages.stage1.len, @as(u8, if (stages.hasNarrowIndex()) 8 else 16) });
    if (stages.hasNarrowIndex()) {
        try renderRows(w, u16, stages.stage1, "0x{x:0>2},");
    } else {
        try renderRows(w, u16, stages.stage1, "0x{x:0>4},");
    }
    try w.print(
        \\}};
        \\
        \\/// Each distinct block of properties, once, as the bits of `Properties`.
        \\const stage2 = [{d}]u8{{
        \\
    , .{stages.stage2.len});
    try renderRows(w, u8, mem.sliceAsBytes(stages.stage2), "0x{x:0>2},");
    try w.writeAll("};\n");
}

fn renderFields(w: *Io.Writer, comptime Enum: type) Io.Writer.Error!void {
    for (@typeInfo(Enum).@"enum".field_names) |name| try w.print("    {s},\n", .{name});
}

/// Writes array elements sixteen to a line, each as wide as the others, which
/// is the layout `zig fmt` leaves alone.
fn renderRows(w: *Io.Writer, comptime T: type, values: []const T, comptime fmt: []const u8) Io.Writer.Error!void {
    for (values, 0..) |value, i| {
        try w.writeAll(if (i % 16 == 0) "    " else " ");
        try w.print(fmt, .{value});
        if (i % 16 == 15 or i == values.len - 1) try w.writeByte('\n');
    }
}
