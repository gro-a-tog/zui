//! The build steps of hyphenation: `-Dhyphenation`, which names the
//! languages whose patterns `hyphens: auto` breaks words by, and the
//! library hyphenz, which compiles those patterns into the program.
//!
//! The option is a list of hyphenz's tags, such as `-Dhyphenation=en-us
//! -Dhyphenation=de-1996`. Not given, it is American and British English,
//! which the owner chose on 2026-12-14. `all` is every language hyphenz
//! has, and an empty list, `-Dhyphenation=`, is none. A project that
//! fetches zui names its languages where it names zui in `b.dependency`,
//! as `.hyphenation = @as([]const []const u8, &.{ "en-us", "fr" })`.
//!
//! hyphenz is a lazy dependency that a build with a language fetches, as
//! `video.zig` fetches FFmpeg's bindings only with `-Dvideo`. A program
//! that names no language fetches and links nothing of it, and its texts
//! break under `hyphens: auto` as they do under `manual`. Each language's
//! patterns carry a license of their own, which hyphenz's `languages.zig`
//! names.

const std = @import("std");

/// The languages a program embeds when it names none.
const default_languages = [_][]const u8{ "en-us", "en-gb" };

const option_name = "hyphenation";

/// Gives `zui`, a copy of the core module, its `hyphenation_options`, and
/// with a language the library under the name `hyphenz`, built for that
/// copy's target and mode. `core.zig` calls this for every copy.
pub fn import(b: *std.Build, zui: *std.Build.Module) void {
    const languages = chosen(b);
    zui.addImport("hyphenation_options", optionsModule(b, languages.len != 0));
    if (languages.len == 0) return;
    // Without the package yet, the build runner fetches it and configures
    // again.
    const hyphenz = b.dependencyLazy("hyphenz", .{
        .target = zui.resolved_target orelse b.graph.host,
        .optimize = zui.optimize orelse .debug,
        .languages = languages,
    }) catch return;
    // hyphenz builds the program that compiles the patterns in the safe
    // mode, and Zig's own code generator builds it, as it builds every
    // program of the safe mode (build/wpt.zig says why).
    hyphenz.artifact("hyphenz-compile").use_llvm = false;
    zui.addImport("hyphenz", hyphenz.module("hyphenz"));
}

/// Returns the languages the build names, by hyphenz's tags. The first
/// call declares the option, and every call reads what the user gave from
/// the package, since each copy of the core asks and `std.Build.option`
/// takes one declaration of a name.
fn chosen(b: *std.Build) []const []const u8 {
    const package = b.package;
    if (!package.available_options_map.contains(option_name)) {
        _ = b.option([]const []const u8, option_name, "The languages whose hyphenation patterns zui embeds, by hyphenz's tags, or `all` (default: en-us and en-gb; empty for none)");
    }
    const given = package.user_input_options.get(option_name) orelse return &default_languages;
    const arena = b.graph.arena;
    var tags: std.ArrayList([]const u8) = .empty;
    switch (given) {
        .scalar => |tag| tags.append(arena, tag) catch @panic("OOM"),
        .list => |list| tags.appendSlice(arena, list.items) catch @panic("OOM"),
        // `option` has said what is wrong with it.
        else => return &default_languages,
    }
    // `-Dhyphenation=` gives the empty tag, which names no language, and a
    // project that hands its own option on to zui gives it in a list.
    var kept: usize = 0;
    for (tags.items) |tag| {
        if (tag.len == 0) continue;
        tags.items[kept] = tag;
        kept += 1;
    }
    return tags.items[0..kept];
}

/// Returns the module of the option, which every copy of the core shares,
/// as `video.zig` returns its options for every call.
fn optionsModule(b: *std.Build, is_enabled: bool) *std.Build.Module {
    if (b.package.modules.get("hyphenation_options")) |made| return made;
    const options = b.addOptions();
    options.addOption(bool, "enabled", is_enabled);
    const module = options.createModule();
    b.package.modules.put(b.graph.arena, "hyphenation_options", module) catch @panic("OOM");
    return module;
}
