//! Builds the linters and runs them over zui, one directory up: zlinter
//! with tako's rules, and ziglint with the rules of its that std follows.
//!
//! The linters are a package of their own so that zui's build never
//! compiles their build scripts: a dependency listed in zui's
//! `build.zig.zon` has its `build` function compiled into every `zig build`,
//! in zui and in every project that depends on zui. Here a linter that lags
//! a newer Zig fails `zig build lint` and nothing else.
//!
//! A built-in rule is in the set when std's own code follows it. README.md
//! in this directory has the numbers for each rule, on and off.

const std = @import("std");
const zlinter = @import("zlinter");

/// The directories no linter reads, from zui's root. This is the only list:
/// everything else that holds Zig is linted.
const unlinted: []const []const u8 = &.{
    // The decision trail: design candidates and prototypes kept as evidence,
    // which were never meant to compile.
    ".audit",
    // Packages fetched for zui and for this lint package.
    "zig-pkg",
    "lint/zig-pkg",
    // The gpui side of the benchmark, which is Rust with a large build tree.
    "bench/gpui",
};

pub fn build(b: *std.Build) void {
    const test_step = b.step("test", "Test the project's own rules");
    const zlinter_module = b.dependency("zlinter", .{}).module("zlinter");
    for ([_][]const u8{ "no_name_prefix", "no_c_outside_ffi", "no_unapproved_vtable" }) |name| {
        const rule_tests = b.addTest(.{
            .name = name,
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("rules/{s}.zig", .{name})),
                .target = b.graph.host,
                .imports = &.{.{ .name = "zlinter", .module = zlinter_module }},
            }),
        });
        test_step.dependOn(&b.addRunArtifact(rule_tests).step);
    }

    var builder = zlinter.builder(b, .{});

    // Names. std has no limit on the length of a name, so those checks are off.
    builder.addRule(.{ .builtin = .declaration_naming }, .{
        // The rule takes every struct with no fields for a namespace. In zui
        // such a struct is as often a type: a view that keeps no state, props
        // or options with nothing to set, a hash context. std names those in
        // TitleCase, as `std.hash_map.StringContext`, so the rule does not
        // judge the name of a struct with no fields.
        .decl_that_is_namespace = .off,
        .decl_name_min_len = .off,
        .decl_name_max_len = .off,
    });
    builder.addRule(.{ .builtin = .field_naming }, .{
        // std names a field that holds a type like any other field: `child: type`.
        .struct_field_that_is_type = .{ .@"error" = .snake_case },
        .error_field_min_len = .off,
        .error_field_max_len = .off,
        .enum_field_min_len = .off,
        .enum_field_max_len = .off,
        .struct_field_min_len = .off,
        .struct_field_max_len = .off,
        .union_field_min_len = .off,
        .union_field_max_len = .off,
    });
    builder.addRule(.{ .builtin = .function_naming }, .{});
    builder.addRule(.{ .builtin = .file_naming }, .{});

    // Dead and outdated code.
    builder.addRule(.{ .builtin = .no_unused }, .{ .container_declaration = .@"error" });
    builder.addRule(.{ .builtin = .no_deprecated }, .{ .severity = .@"error" });
    builder.addRule(.{ .builtin = .no_comment_out_code }, .{ .severity = .@"error" });

    // Idioms std keeps to.
    builder.addRule(.{ .builtin = .require_fmt }, .{ .severity = .@"error" });
    builder.addRule(.{ .builtin = .no_hidden_allocations }, .{ .severity = .@"error" });
    builder.addRule(.{ .builtin = .no_orelse_unreachable }, .{ .severity = .@"error" });
    builder.addRule(.{ .builtin = .no_literal_only_bool_expression }, .{});
    builder.addRule(.{ .builtin = .switch_case_ordering }, .{ .else_is_last = .@"error" });

    // The project's own rules.
    builder.addRule(.{ .custom = .{ .name = "no_name_prefix", .path = "rules/no_name_prefix.zig" } }, .{
        .prefixes = &[_][]const u8{ "zig", "zui" },
    });
    builder.addRule(.{ .custom = .{ .name = "no_c_outside_ffi", .path = "rules/no_c_outside_ffi.zig" } }, .{
        // The modules that hold translated C headers. Only a directory whose
        // `zlinter.zon` turns this rule off may import one.
        .c_modules = &[_][]const u8{ "c", "vulkan_c", "wayland_c", "xkb_c", "text_c" },
    });
    builder.addRule(.{ .custom = .{ .name = "no_unapproved_vtable", .path = "rules/no_unapproved_vtable.zig" } }, .{});

    // Both linters read every Zig file in the repository, so that a new
    // directory is linted without anyone adding it to a list. zlinter leaves
    // out `.zig-cache` and `zig-out` by itself.
    builder.addPaths(.{ .include_dirs = &.{b.path("..")} });
    for (unlinted) |directory| {
        builder.addPaths(.{ .exclude_dirs = &.{b.path(b.fmt("../{s}", .{directory}))} });
    }

    // Run from zui's root, so the linter reports paths relative to it.
    const run_linter = builder.build();
    run_linter.cast(std.Build.Step.Run).?.setCwd(b.path(".."));
    // A rule that fails its own tests has no business judging the code.
    run_linter.dependOn(test_step);

    // ziglint reads `.ziglint.zon` in zui's root, which turns off the rules
    // std does not follow. It cannot exclude a path, so `ziglint.sh` hands
    // it the files.
    const ziglint = b.dependency("ziglint", .{ .optimize = .ReleaseFast }).artifact("ziglint");
    const run_ziglint = b.addSystemCommand(&.{"sh"});
    run_ziglint.addFileArg(b.path("ziglint.sh"));
    run_ziglint.addArtifactArg(ziglint);
    run_ziglint.addArgs(unlinted);
    run_ziglint.setCwd(b.path(".."));
    run_ziglint.has_side_effects = true;
    run_ziglint.expectExitCode(0);

    const lint_step = b.step("lint", "Lint zui, after testing the project's own rules");
    lint_step.dependOn(run_linter);
    lint_step.dependOn(&run_ziglint.step);
}
