//! Generates what `src/text/line_break.zig` needs from the Unicode Character
//! Database: the table of line break properties, and the conformance test
//! without the comment after each test.
//!
//! Fetch the data files of one Unicode version into a scratch directory
//! outside the repository, laid out as unicode.org lays them out under
//! `https://www.unicode.org/Public/<version>/ucd/`:
//!
//!     LineBreak.txt
//!     EastAsianWidth.txt
//!     extracted/DerivedGeneralCategory.txt
//!     emoji/emoji-data.txt
//!     auxiliary/LineBreakTest.txt
//!
//! Then run this tool with no arguments and read the help message.

const std = @import("std");
const Io = std.Io;
const mem = std.mem;
const Allocator = mem.Allocator;
const fatal = std.process.fatal;

const code_point_count: usize = 0x110000;

/// A value of the Line_Break property, as `LineBreak.txt` spells it but in
/// lower case.
const Raw = enum {
    ai,
    ak,
    al,
    ap,
    as,
    b2,
    ba,
    bb,
    bk,
    cb,
    cj,
    cl,
    cm,
    cp,
    cr,
    eb,
    em,
    ex,
    gl,
    h2,
    h3,
    hh,
    hl,
    hy,
    id,
    in,
    is,
    jl,
    jt,
    jv,
    lf,
    nl,
    ns,
    nu,
    op,
    po,
    pr,
    qu,
    ri,
    sa,
    sg,
    sp,
    sy,
    vf,
    vi,
    wj,
    xx,
    zw,
    zwj,
};

/// A class of the generated table: the Line_Break values that are left once
/// rule LB1 of UAX #14 has resolved AI, CJ, SA, SG and XX, with AL and QU
/// split by the other properties that single rules ask for.
const Class = enum(u6) {
    ak,
    al,
    al_dotted_circle,
    ap,
    as,
    b2,
    ba,
    bb,
    bk,
    cb,
    cl,
    cm,
    cp,
    cr,
    eb,
    em,
    ex,
    gl,
    h2,
    h3,
    hh,
    hl,
    hy,
    id,
    in,
    is,
    jl,
    jt,
    jv,
    lf,
    nl,
    ns,
    nu,
    op,
    po,
    pr,
    qu,
    qu_pf,
    qu_pi,
    ri,
    sp,
    sy,
    vf,
    vi,
    wj,
    zw,
    zwj,

    /// The doc comment of the class in the generated table.
    fn description(class: Class) []const u8 {
        return switch (class) {
            .ak => "Aksara.",
            .al => "Ordinary alphabetic and symbol characters. Also AI, SG and XX, and SA\n    /// outside the general categories Mn and Mc.",
            .al_dotted_circle => "U+25CC DOTTED CIRCLE, which is AL and which rule LB28a names.",
            .ap => "Aksara pre-base.",
            .as => "Aksara start.",
            .b2 => "Break opportunity before and after.",
            .ba => "Break after.",
            .bb => "Break before.",
            .bk => "Mandatory break.",
            .cb => "Contingent break opportunity.",
            .cl => "Close punctuation.",
            .cm => "Combining mark. Also SA in the general categories Mn and Mc.",
            .cp => "Close parenthesis.",
            .cr => "Carriage return.",
            .eb => "Emoji base.",
            .em => "Emoji modifier.",
            .ex => "Exclamation or interrogation.",
            .gl => "Non-breaking glue.",
            .h2 => "Hangul LV syllable.",
            .h3 => "Hangul LVT syllable.",
            .hh => "Unambiguous hyphen.",
            .hl => "Hebrew letter.",
            .hy => "Hyphen.",
            .id => "Ideographic.",
            .in => "Inseparable.",
            .is => "Infix numeric separator.",
            .jl => "Hangul L jamo.",
            .jt => "Hangul T jamo.",
            .jv => "Hangul V jamo.",
            .lf => "Line feed.",
            .nl => "Next line.",
            .ns => "Nonstarter. Also CJ.",
            .nu => "Numeric.",
            .op => "Open punctuation.",
            .po => "Postfix numeric.",
            .pr => "Prefix numeric.",
            .qu => "Quotation, in a general category other than Pi and Pf.",
            .qu_pf => "Quotation in the general category Pf, final punctuation.",
            .qu_pi => "Quotation in the general category Pi, initial punctuation.",
            .ri => "Regional indicator.",
            .sp => "Space.",
            .sy => "Symbols allowing break after.",
            .vf => "Virama final.",
            .vi => "Virama.",
            .wj => "Word joiner.",
            .zw => "Zero width space.",
            .zwj => "Zero width joiner.",
        };
    }
};

/// One entry of the generated table. The generated file declares the same
/// type, and `writeTable` holds its text.
const Properties = bitpack struct(u8) {
    class: Class,
    is_east_asian: bool,
    is_unassigned_pictographic: bool,
};

/// The general categories that the rules of UAX #14 tell apart.
const Category = enum { other, mn, mc, pi, pf, cn };

const dotted_circle = 0x25CC;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;

    const args = try init.minimal.args.toSlice(arena);
    const Output = enum { table, @"test" };
    const output = if (args.len == 3) std.meta.stringToEnum(Output, args[1]) else null;
    if (output == null) {
        const stderr = std.debug.lockStderr(&.{});
        const w = &stderr.file_writer.interface;
        usage(w, args[0]) catch std.process.exit(2);
        std.process.exit(1);
    }

    var ucd = Io.Dir.cwd().openDir(io, args[2], .{}) catch |err|
        fatal("unable to open '{s}': {t}", .{ args[2], err });
    defer ucd.close(io);

    var stdout_buffer: [4096]u8 = undefined;
    var stdout_writer = Io.File.stdout().writerStreaming(io, &stdout_buffer);
    const stdout = &stdout_writer.interface;

    switch (output.?) {
        .table => try writeTable(arena, io, ucd, stdout),
        .@"test" => try writeTest(arena, io, ucd, stdout),
    }

    try stdout.flush();
}

fn usage(w: *Io.Writer, arg0: []const u8) Io.Writer.Error!void {
    try w.print(
        \\Usage: {s} table /path/to/ucd
        \\       {s} test /path/to/ucd
        \\Alternative Usage: zig run tools/unicode/generate_line_break.zig -- table /path/to/ucd
        \\
        \\Generates the line break data of zui from the data files of the Unicode Character Database.
        \\
        \\  table  Prints Zig code which you can use to replace the file src/text/line_break/table.zig.
        \\  test   Prints LineBreakTest.txt without the comment after each test, which you can use
        \\         to replace the file src/text/line_break/LineBreakTest.txt.
        \\
    , .{ arg0, arg0 });
}

fn writeTable(arena: Allocator, io: Io, ucd: Io.Dir, w: *Io.Writer) !void {
    const line_break = try readFile(arena, io, ucd, "LineBreak.txt");
    const east_asian_width = try readFile(arena, io, ucd, "EastAsianWidth.txt");
    const general_category = try readFile(arena, io, ucd, "extracted/DerivedGeneralCategory.txt");
    const emoji_data = try readFile(arena, io, ucd, "emoji/emoji-data.txt");

    const version = try versionOf(line_break);
    inline for (.{ east_asian_width, general_category, emoji_data }, .{ "EastAsianWidth.txt", "DerivedGeneralCategory.txt", "emoji-data.txt" }) |bytes, name| {
        const other = try versionOf(bytes);
        if (version.order(other) != .eq)
            fatal("LineBreak.txt is of Unicode {f} and {s} is of Unicode {f}", .{ version, name, other });
    }

    const raws = try arena.create([code_point_count]Raw);
    @memset(raws, .xx);
    var assignments: Assignments = .init(line_break);
    while (try assignments.next()) |assignment| {
        var buffer: [3]u8 = undefined;
        if (assignment.value.len > buffer.len) fatal("unknown line break class '{s}'", .{assignment.value});
        const lowered = buffer[0..assignment.value.len];
        std.ascii.lowerString(lowered, assignment.value);
        const raw = std.meta.stringToEnum(Raw, lowered) orelse
            fatal("unknown line break class '{s}'", .{assignment.value});
        @memset(raws[assignment.first .. @as(usize, assignment.last) + 1], raw);
    }

    const categories = try arena.create([code_point_count]Category);
    @memset(categories, .cn);
    assignments = .init(general_category);
    while (try assignments.next()) |assignment| {
        const category: Category = if (mem.eql(u8, assignment.value, "Mn"))
            .mn
        else if (mem.eql(u8, assignment.value, "Mc"))
            .mc
        else if (mem.eql(u8, assignment.value, "Pi"))
            .pi
        else if (mem.eql(u8, assignment.value, "Pf"))
            .pf
        else if (mem.eql(u8, assignment.value, "Cn"))
            .cn
        else
            .other;
        @memset(categories[assignment.first .. @as(usize, assignment.last) + 1], category);
    }

    // The set that UAX #14 calls $EastAsian: Fullwidth, Wide and Halfwidth.
    const east_asian = try arena.create([code_point_count]bool);
    @memset(east_asian, false);
    assignments = .init(east_asian_width);
    while (try assignments.next()) |assignment| {
        const value = assignment.value;
        const is_east_asian = mem.eql(u8, value, "F") or mem.eql(u8, value, "W") or mem.eql(u8, value, "H");
        @memset(east_asian[assignment.first .. @as(usize, assignment.last) + 1], is_east_asian);
    }

    const pictographic = try arena.create([code_point_count]bool);
    @memset(pictographic, false);
    assignments = .init(emoji_data);
    while (try assignments.next()) |assignment| {
        if (!mem.eql(u8, assignment.value, "Extended_Pictographic")) continue;
        @memset(pictographic[assignment.first .. @as(usize, assignment.last) + 1], true);
    }

    if (raws[dotted_circle] != .al) fatal("U+25CC is {t}, and rule LB28a was written for AL", .{raws[dotted_circle]});

    const entries = try arena.create([code_point_count]u8);
    for (entries, raws, categories, east_asian, pictographic, 0..) |*entry, raw, category, is_east_asian, is_pictographic, code_point| {
        // Rule LB1, for an implementation that knows no more than the properties.
        const class: Class = switch (raw) {
            .ai, .sg, .xx => .al,
            .sa => switch (category) {
                .mn, .mc => .cm,
                else => .al,
            },
            .cj => .ns,
            .al => if (code_point == dotted_circle) .al_dotted_circle else .al,
            .qu => switch (category) {
                .pi => .qu_pi,
                .pf => .qu_pf,
                else => .qu,
            },
            inline else => |same| @field(Class, @tagName(same)),
        };
        const properties: Properties = .{
            .class = class,
            .is_east_asian = is_east_asian,
            .is_unassigned_pictographic = is_pictographic and category == .cn,
        };
        entry.* = @bitCast(properties);
    }

    // Blocks of every size from 16 to 4096 code points: keep the smallest table.
    var best: Stages = try .init(arena, entries, 4);
    for (5..13) |shift| {
        const stages: Stages = try .init(arena, entries, @intCast(shift));
        if (stages.size() < best.size()) best = stages;
    }

    try w.print(
        \\// This file is automatically generated by tools/unicode/generate_line_break.zig
        \\// from the Unicode Character Database, version {f}.
        \\
        \\//! The properties of every code point that the Unicode Line Breaking
        \\//! Algorithm reads, as a two-stage table: `stage1` maps the high bits of a
        \\//! code point to a block of `stage2`, and the low bits index the block.
        \\
        \\const std = @import("std");
        \\
        \\/// The version of the Unicode Character Database this table comes from.
        \\pub const unicode_version: std.SemanticVersion = .{{ .major = {d}, .minor = {d}, .patch = {d} }};
        \\
        \\/// A line break class of UAX #14, once rule LB1 has resolved AI, CJ, SA, SG
        \\/// and XX. AL and QU are split by the other properties that single rules
        \\/// ask for.
        \\pub const Class = enum(u6) {{
        \\
    , .{ version, version.major, version.minor, version.patch });
    for (std.enums.values(Class)) |class| {
        try w.print("    /// {s}\n    {t},\n", .{ class.description(), class });
    }
    try w.print(
        \\}};
        \\
        \\/// What the rules read of one code point. An entry of `stage2` is one of
        \\/// these, as a byte.
        \\pub const Properties = bitpack struct(u8) {{
        \\    class: Class,
        \\    /// East_Asian_Width is Fullwidth, Wide or Halfwidth.
        \\    is_east_asian: bool,
        \\    /// Extended_Pictographic, in the general category Cn.
        \\    is_unassigned_pictographic: bool,
        \\}};
        \\
        \\/// A block of `stage2` holds the entries of this many code points, as a
        \\/// power of two.
        \\pub const block_bits = {d};
        \\
        \\pub const stage1: [{d}]{s} = .{{
    , .{ best.shift, best.stage1.len, if (best.isWide()) "u16" else "u8" });
    for (best.stage1, 0..) |block, i| {
        try w.writeAll(if (i % 16 == 0) "\n   " else "");
        if (best.isWide()) try w.print(" 0x{x:0>4},", .{block}) else try w.print(" 0x{x:0>2},", .{block});
    }
    try w.print(
        \\
        \\}};
        \\
        \\pub const stage2: [{d}]u8 = .{{
    , .{best.stage2.len});
    for (best.stage2, 0..) |entry, i| {
        try w.writeAll(if (i % 16 == 0) "\n   " else "");
        try w.print(" 0x{x:0>2},", .{entry});
    }
    try w.writeAll(
        \\
        \\};
        \\
    );
}

/// A two-stage table over the entries of every code point, for one block
/// size.
const Stages = struct {
    shift: u4,
    /// For each block of code points, the index of its entries in `stage2`,
    /// in blocks.
    stage1: []const u16,
    /// The distinct blocks, end to end.
    stage2: []const u8,

    fn init(arena: Allocator, entries: *const [code_point_count]u8, shift: u4) Allocator.Error!Stages {
        const block_len = @as(usize, 1) << shift;
        const stage1 = try arena.alloc(u16, code_point_count >> shift);
        var stage2: std.ArrayList(u8) = .empty;
        var blocks: std.hash_map.String(u16) = .empty;
        for (stage1, 0..) |*index, i| {
            const block = entries[i << shift ..][0..block_len];
            const found = try blocks.getOrPut(arena, block);
            if (!found.found_existing) {
                found.value_ptr.* = @intCast(blocks.count() - 1);
                try stage2.appendSlice(arena, block);
            }
            index.* = found.value_ptr.*;
        }
        return .{ .shift = shift, .stage1 = stage1, .stage2 = stage2.items };
    }

    /// Whether a block index needs more than a byte.
    fn isWide(stages: Stages) bool {
        return (stages.stage2.len >> stages.shift) > 256;
    }

    /// The bytes the table takes in a program.
    fn size(stages: Stages) usize {
        return stages.stage1.len * @as(usize, if (stages.isWide()) 2 else 1) + stages.stage2.len;
    }
};

fn writeTest(arena: Allocator, io: Io, ucd: Io.Dir, w: *Io.Writer) !void {
    const bytes = try readFile(arena, io, ucd, "auxiliary/LineBreakTest.txt");
    var lines = mem.splitScalar(u8, mem.trimEnd(u8, bytes, "\n"), '\n');

    // The name, the date, the copyright and the terms come first, up to a
    // bare "#". The notice that this copy differs goes right below them.
    while (lines.next()) |line| {
        if (mem.eql(u8, line, "#")) break;
        try w.print("{s}\n", .{line});
    } else fatal("LineBreakTest.txt has no header", .{});
    try w.writeAll(
        \\#
        \\# This is a modified copy of the file that Unicode publishes. A tool of zui,
        \\# tools/unicode/generate_line_break.zig, removed the comment after each test.
        \\# The tests are unchanged.
        \\#
        \\
    );

    while (lines.next()) |line| {
        if (mem.startsWith(u8, line, "#")) {
            try w.print("{s}\n", .{line});
            continue;
        }
        const data, _ = mem.cutScalar(u8, line, '#') orelse .{ line, "" };
        try w.print("{s}\n", .{mem.trimEnd(u8, data, " \t\r")});
    }
}

fn readFile(arena: Allocator, io: Io, ucd: Io.Dir, sub_path: []const u8) ![]const u8 {
    return ucd.readFileAlloc(io, sub_path, arena, .unlimited) catch |err|
        fatal("unable to read '{s}': {t}", .{ sub_path, err });
}

/// The Unicode version a data file names in its header: in its first line
/// as `# LineBreak-18.0.0.txt`, or further down as `# Version: 18.0.0`,
/// which is where `emoji-data.txt` has it.
fn versionOf(bytes: []const u8) error{NoVersion}!std.SemanticVersion {
    var lines = mem.tokenizeScalar(u8, bytes, '\n');
    while (lines.next()) |line| {
        const comment = mem.trim(u8, mem.cutPrefix(u8, line, "#") orelse break, " \r");
        const version = mem.cutPrefix(u8, comment, "Version: ") orelse version: {
            const name = mem.cutSuffix(u8, comment, ".txt") orelse continue;
            _, const version = mem.cutScalarLast(u8, name, '-') orelse continue;
            break :version version;
        };
        return std.SemanticVersion.parse(version) catch continue;
    }
    return error.NoVersion;
}

/// Iterates over the lines of a data file of the Unicode Character Database
/// that give a property value to a code point or to a range of them. A
/// `@missing` line, which gives the default of a range, comes out like any
/// other, and comes before the lines it is the default for.
const Assignments = struct {
    lines: mem.TokenIterator(u8, .scalar),

    const Assignment = struct {
        first: u21,
        last: u21,
        value: []const u8,
    };

    fn init(bytes: []const u8) Assignments {
        return .{ .lines = mem.tokenizeScalar(u8, bytes, '\n') };
    }

    fn next(assignments: *Assignments) !?Assignment {
        while (assignments.lines.next()) |line| {
            const data = mem.cutPrefix(u8, line, "# @missing:") orelse data: {
                const data, _ = mem.cutScalar(u8, line, '#') orelse .{ line, "" };
                break :data data;
            };
            const range_text, const value_text = mem.cutScalar(u8, data, ';') orelse continue;
            const range = mem.trim(u8, range_text, " \t\r");
            const first, const last = mem.cut(u8, range, "..") orelse .{ range, range };
            return .{
                .first = try std.fmt.parseInt(u21, first, 16),
                .last = try std.fmt.parseInt(u21, last, 16),
                .value = mem.trim(u8, value_text, " \t\r"),
            };
        }
        return null;
    }
};
