//! The build steps of the Unicode data that text needs.
//!
//! The data comes from uucode, which parses the Unicode Character Database
//! while zui is built and makes the table that `build_config` asks for. The
//! core reads it through its `uucode` import.

const std = @import("std");
const Step = std.Build.Step;

/// The file that tells uucode what to build, in the form its own build
/// script writes for a list of fields. `src/edit/grapheme.zig` reads the
/// first three fields, and `src/edit/word.zig` reads the last.
///
/// uucode would give these four fields a table of two stages, which keeps
/// four bytes for each code point of every distinct block and made a small
/// release program 156 KB larger than zui's own table had. With a third
/// stage each distinct row is kept once. That costs 18 KB over the old
/// table, and the walks over a megabyte of text took the same time.
const build_config =
    \\const config = @import("config.zig");
    \\
    \\pub const fields = config.fields;
    \\pub const build_components = config.build_components;
    \\pub const get_components = config.get_components;
    \\
    \\pub const tables: []const config.Table = &.{.{
    \\    .stages = .three,
    \\    .fields = &.{
    \\        "original_grapheme_break",
    \\        "is_extended_pictographic",
    \\        "indic_conjunct_break",
    \\        "general_category",
    \\    },
    \\}};
    \\
;

/// The root file of the core, as a path under the build root.
const core_root = "src/root.zig";

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *Step) void {
    _ = test_step;
    addImport(b, zui);
    addImportToCopies(b, zui);
}

/// Gives `core`, a module whose root is `src/root.zig`, the `uucode` import
/// that it reads Unicode data through. The table is built for the target of
/// `core` and compiled in its mode.
pub fn addImport(b: *std.Build, core: *std.Build.Module) void {
    const uucode = b.dependency("uucode", .{
        .target = core.resolved_target orelse b.graph.host,
        .optimize = core.optimize orelse .debug,
        .@"build_config.zig" = @as([]const u8, build_config),
    });
    core.addImport("uucode", uucode.module("uucode"));
}

/// Gives the import to every other module that has the core's root file,
/// among the modules that the steps made so far compile.
///
/// A build file that compiles the core a second time, as `build/bench.zig`
/// does for a release build, makes that module from the root file alone and
/// cannot know which imports the core takes. This finds such copies, so that
/// they keep compiling. It misses a copy made after it runs, and that build
/// file has to call `addImport` itself.
fn addImportToCopies(b: *std.Build, zui: *std.Build.Module) void {
    const arena = b.graph.arena;

    var steps: std.array_hash_map.Auto(*Step, void) = .empty;
    for (b.top_level_steps.values()) |top_level| {
        steps.put(arena, &top_level.step, {}) catch @panic("OOM");
    }
    var modules: std.array_hash_map.Auto(*std.Build.Module, void) = .empty;

    var next_step: usize = 0;
    while (next_step < steps.count()) : (next_step += 1) {
        const step = steps.keys()[next_step];
        steps.ensureUnusedCapacity(arena, step.dependencies.items.len) catch @panic("OOM");
        for (step.dependencies.items) |dependency| steps.putAssumeCapacity(dependency, {});

        // These two reach the program they install or run without a
        // dependency on its step.
        if (step.cast(Step.InstallArtifact)) |install| {
            steps.put(arena, &install.artifact.step, {}) catch @panic("OOM");
        }
        if (step.cast(Step.Run)) |run| {
            for (run.argv.items) |arg| switch (arg) {
                .artifact => |decorated| steps.put(arena, &decorated.artifact.step, {}) catch @panic("OOM"),
                else => {},
            };
        }

        const compile = step.cast(Step.Compile) orelse continue;
        modules.put(arena, compile.root_module, {}) catch @panic("OOM");
    }

    // `Module.getGraph` would do this walk, and it would also keep its
    // result, which the imports added here make stale.
    var next_module: usize = 0;
    while (next_module < modules.count()) : (next_module += 1) {
        const module = modules.keys()[next_module];
        modules.ensureUnusedCapacity(arena, module.import_table.count()) catch @panic("OOM");
        for (module.import_table.values()) |imported| modules.putAssumeCapacity(imported, {});

        if (module == zui or module.owner != b) continue;
        const root = module.root_source_file orelse continue;
        switch (root) {
            .src_path => |path| if (path.owner != b or !std.mem.eql(u8, path.sub_path, core_root)) continue,
            else => continue,
        }
        if (!module.import_table.contains("uucode")) addImport(b, module);
    }
}
