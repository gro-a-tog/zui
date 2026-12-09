//! The build steps of the Unicode data that text needs.
//!
//! The data comes from uucode, which parses the Unicode Character Database
//! while zui is built and makes the table that `build_config` asks for. The
//! core reads it through its `uucode` import.

const std = @import("std");

/// The file that tells uucode what to build, in the form its own build
/// script writes for a list of fields. `src/edit/grapheme.zig` reads the
/// first three fields of table "0", and `src/edit/word.zig` reads the last.
/// `src/text/bidi.zig` reads table "1".
///
/// uucode would give the four fields of table "0" a table of two stages,
/// which keeps four bytes for each code point of every distinct block and
/// made a small release program 156 KB larger than zui's own table had.
/// With a third stage each distinct row is kept once. That costs 18 KB over
/// the old table, and the walks over a megabyte of text took about the same
/// time.
///
/// The bidirectional properties have a table of their own, so that a row of
/// table "0" stays as small as it was, and a text that is all left to right
/// never reads table "1" past its first byte at or over 0x80.
///
/// `src/text/transform.zig` reads table "2", the case mappings that
/// `text-transform` needs, which only a text with a transform reads.
///
/// `src/text.zig` reads table "3", whether a character has an emoji
/// variation sequence and shows as emoji by default, which only a text
/// with `font-variant-emoji` reads.
const build_config =
    \\const config = @import("config.zig");
    \\
    \\pub const fields = config.fields;
    \\pub const build_components = config.build_components;
    \\pub const get_components = config.get_components;
    \\
    \\pub const tables: []const config.Table = &.{ .{
    \\    .stages = .three,
    \\    .fields = &.{
    \\        "original_grapheme_break",
    \\        "is_extended_pictographic",
    \\        "indic_conjunct_break",
    \\        "general_category",
    \\    },
    \\}, .{
    \\    .stages = .three,
    \\    .fields = &.{
    \\        "bidi_class",
    \\        "bidi_paired_bracket",
    \\        "bidi_mirroring",
    \\    },
    \\}, .{
    \\    .stages = .three,
    \\    .fields = &.{
    \\        "uppercase_mapping",
    \\        "lowercase_mapping",
    \\        "titlecase_mapping",
    \\        "special_casing_condition",
    \\        "special_uppercase_mapping_conditional",
    \\        "special_lowercase_mapping_conditional",
    \\        "special_titlecase_mapping_conditional",
    \\        "is_cased",
    \\        "is_case_ignorable",
    \\    },
    \\}, .{
    \\    .stages = .three,
    \\    .fields = &.{
    \\        "is_emoji_vs_base",
    \\        "is_emoji_presentation",
    \\    },
    \\} };
    \\
;

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    // The tests of the code that reads the data are tests of the core, which
    // the shared step already runs.
    _ = b;
    _ = zui;
    _ = test_step;
}

/// Gives `zui`, a copy of the core module, its `uucode` import. `core.zig`
/// calls this for every copy.
pub fn import(b: *std.Build, zui: *std.Build.Module) void {
    const uucode = b.dependency("uucode", .{
        .target = zui.resolved_target.?,
        .optimize = zui.optimize.?,
        .@"build_config.zig" = @as([]const u8, build_config),
    });
    zui.addImport("uucode", uucode.module("uucode"));
}
