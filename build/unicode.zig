//! The build steps of the Unicode data that text needs, from uucode, which
//! parses the Unicode Character Database while zui is built. The core reads
//! it through its `uucode` import.

const std = @import("std");

/// The file that tells uucode what to build, in the form its own build
/// script writes for a list of fields. `src/edit/grapheme.zig` reads the
/// first three fields of table "0" and `src/edit/word.zig` the last,
/// `src/text/bidi.zig` table "1", `src/text/transform.zig` table "2",
/// `src/text.zig` table "3", `src/text/segment_break.zig` table "4",
/// `src/text/cursive.zig` table "5" and `src/text/vertical.zig` table "6".
/// Table "0" has three stages, since two keep four bytes for each code point of
/// every distinct block, which made a small release program about 156 KB larger.
/// Each other table serves one feature, so a text that uses none of them leaves
/// those tables alone.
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
    \\        "special_lowercase_mapping",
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
    \\}, .{
    \\    .stages = .three,
    \\    .fields = &.{
    \\        "east_asian_width",
    \\    },
    \\}, .{
    \\    .stages = .three,
    \\    .fields = &.{
    \\        "joining_type",
    \\    },
    \\}, .{
    \\    .stages = .three,
    \\    .fields = &.{
    \\        "vertical_orientation",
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
