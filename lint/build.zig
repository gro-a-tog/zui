//! Builds zlinter and runs it over zui, one directory up, with the rules
//! of its that std follows and the project's own rules in `rules/`.
//!
//! The linter is a package of its own so that zui's build never compiles
//! its build script: a dependency listed in zui's `build.zig.zon` has its
//! `build` function compiled into every `zig build`, in zui and in every
//! project that depends on zui. Here a linter that lags a newer Zig fails
//! `zig build lint` and nothing else.
//!
//! A built-in rule is in the set when std's own code follows it. README.md
//! in this directory has the numbers for each rule, on and off.

const std = @import("std");
const zlinter = @import("zlinter");

/// The directories no linter reads although git tracks them, from zui's
/// root. This is the only list: every other Zig file that git does not
/// ignore is linted.
const unlinted: []const []const u8 = &.{
    // The decision trail: design candidates, prototypes and probes kept as
    // evidence, which were never meant to compile.
    ".audit",
    // The gpui side of the benchmark, which is Rust.
    "bench/gpui",
};

/// The project's own rules, each in `rules/<name>.zig` with its tests. The
/// first three come from tako's lint package. The others were ziglint's,
/// whose number README.md gives beside each.
const own_rules = [_][]const u8{
    "no_name_prefix",
    "no_c_outside_ffi",
    "no_unapproved_vtable",
    "no_duplicate_import",
    "split_compound_assert",
    "this_alias",
    "no_redundant_catch",
    "prefer_write_all",
    "specific_testing_assertion",
    "no_instance_decl_access",
};

pub fn build(b: *std.Build) void {
    const test_step = b.step("test", "Test the project's own rules");
    const zlinter_dependency = b.dependency("zlinter", .{});
    const zlinter_module = zlinter_dependency.module("zlinter");
    for (own_rules) |name| {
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

    var builder = zlinter.builder(b, .{ .dependency = zlinter_dependency });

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
    builder.addRule(.{ .custom = .{ .name = "no_duplicate_import", .path = "rules/no_duplicate_import.zig" } }, .{});
    builder.addRule(.{ .custom = .{ .name = "split_compound_assert", .path = "rules/split_compound_assert.zig" } }, .{});
    builder.addRule(.{ .custom = .{ .name = "this_alias", .path = "rules/this_alias.zig" } }, .{});
    builder.addRule(.{ .custom = .{ .name = "no_redundant_catch", .path = "rules/no_redundant_catch.zig" } }, .{});
    builder.addRule(.{ .custom = .{ .name = "prefer_write_all", .path = "rules/prefer_write_all.zig" } }, .{});
    builder.addRule(.{ .custom = .{ .name = "specific_testing_assertion", .path = "rules/specific_testing_assertion.zig" } }, .{});
    builder.addRule(.{ .custom = .{ .name = "no_instance_decl_access", .path = "rules/no_instance_decl_access.zig" } }, .{});

    // The linter reads every Zig file in the repository that git does not
    // ignore, tracked or not. A new directory is linted without anyone
    // adding it to a list, and a directory git ignores, such as the evidence
    // of a proof run, never is.
    const root = std.mem.trimEnd(u8, b.run(&.{ "git", "rev-parse", "--show-toplevel" }), "\n");
    const listed = b.run(&.{ "git", "-C", root, "ls-files", "--cached", "--others", "--exclude-standard", "--", "*.zig" });
    var files = std.mem.tokenizeScalar(u8, listed, '\n');
    next_file: while (files.next()) |file| {
        for (unlinted) |directory| {
            if (isUnder(file, directory)) continue :next_file;
        }
        // A file that was deleted and not yet staged is still on git's list.
        std.Io.Dir.cwd().access(b.graph.io, b.pathJoin(&.{ root, file }), .{}) catch continue;
        builder.addPaths(.{ .include_files = &.{b.path(b.fmt("../{s}", .{file}))} });
    }

    // Run from zui's root, so the linter reports paths relative to it.
    const run_linter = builder.build();
    run_linter.cast(std.Build.Step.Run).?.setCwd(b.path(".."));
    // A rule that fails its own tests has no business judging the code.
    run_linter.dependOn(test_step);

    const lint_step = b.step("lint", "Lint zui, after testing the project's own rules");
    lint_step.dependOn(run_linter);
}

/// Whether `path` names something inside `directory`.
fn isUnder(path: []const u8, directory: []const u8) bool {
    return path.len > directory.len and path[directory.len] == '/' and std.mem.startsWith(u8, path, directory);
}
