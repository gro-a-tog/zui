//! The build of the native text stack: the headers of Fontconfig, FreeType
//! and HarfBuzz translated to the module `text_c`, the Inter typeface the
//! stack carries, the module that wraps them, and its tests.

const std = @import("std");

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    // These tests need the three libraries and the fonts of the machine they
    // run on, so they stay out of the shared step.
    _ = test_step;

    const tests = b.addTest(.{ .name = "text-stack", .root_module = module(b, zui) });
    const step = b.step("test-text-stack", "Run the text stack's tests, which need Fontconfig, FreeType, HarfBuzz and installed fonts");

    const run = b.addRunArtifact(tests);
    // One test writes a picture of drawn text to the file that
    // `ZUI_TEXT_SPECIMEN` names, and a cached run would write nothing. The
    // build keeps its configuration from one invocation to the next, so
    // asking here whether the variable is set would answer for the
    // invocation that configured. The run is never cached instead.
    run.has_side_effects = true;
    step.dependOn(&run.step);

    // The same tests as a machine with no font installed runs them, where
    // the typeface the stack carries must serve every request. Fontconfig
    // reads `fonts.conf` from the directories `FONTCONFIG_PATH` lists, and
    // a run step can name a generated directory only as the one it runs in.
    const no_fonts = b.addWriteFiles();
    _ = no_fonts.add("fonts.conf",
        \\<?xml version="1.0"?>
        \\<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
        \\<fontconfig>
        \\  <cachedir prefix="xdg">fontconfig</cachedir>
        \\</fontconfig>
        \\
    );
    const bare = b.addRunArtifact(tests);
    bare.setName("run test text-stack with no font installed");
    bare.setCwd(no_fonts.getDirectory());
    bare.setEnvironmentVariable("FONTCONFIG_PATH", ".");
    for ([_][]const u8{ "FONTCONFIG_FILE", "FONTCONFIG_SYSROOT", "ZUI_TEXT_SPECIMEN" }) |name| {
        bare.removeEnvironmentVariable(name);
    }
    step.dependOn(&bare.step);
}

/// Returns a new module whose root is `Text.zig`, the text stack of a
/// native backend. It imports the core as `zui`, and a compilation that
/// includes it links libc, Fontconfig, FreeType and HarfBuzz and holds the
/// two font files of Inter.
pub fn module(b: *std.Build, zui: *std.Build.Module) *std.Build.Module {
    const target = zui.resolved_target orelse b.graph.host;
    const optimize = zui.optimize orelse .debug;

    // One translation for the three libraries, so that a FreeType type means
    // the same thing to every wrapper.
    const translate_c = b.addTranslateC(.{
        .root_source_file = b.path("src/backend/freetype/ffi/text_c.h"),
        .target = target,
        .optimize = optimize,
    });
    for ([_][]const u8{ "fontconfig", "freetype2", "harfbuzz" }) |library| {
        translate_c.linkSystemLibrary(library, .{});
    }

    const text = b.createModule(.{
        .root_source_file = b.path("src/backend/freetype/Text.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "zui", .module = zui },
            .{ .name = "text_c", .module = translate_c.createModule() },
        },
    });
    // The stack embeds each file under its own name.
    const inter = b.dependency("inter", .{});
    for ([_][]const u8{ "InterVariable.ttf", "InterVariable-Italic.ttf" }) |file| {
        text.addAnonymousImport(file, .{ .root_source_file = inter.path(file) });
    }
    return text;
}
