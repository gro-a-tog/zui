//! The build steps of video: `-Dvideo`, which gives zui the Zig bindings of
//! FFmpeg that `zui.video` decodes with, the shaders that draw a picture on
//! the Vulkan renderer, and the tests that decode the sample files.
//!
//! The bindings are a lazy dependency that only `-Dvideo` fetches, as
//! `tracy.zig` fetches Tracy only with `-Dtracy`, so a project that fetches
//! zui and plays no video fetches, builds and links nothing of FFmpeg. A
//! project that plays one passes `.video = true` where it names zui in
//! `b.dependency`.
//!
//! FFmpeg and its bindings are built in the fast mode whatever mode zui is
//! built in. A decoder is the inner loop of a player, and FFmpeg built for
//! debugging decodes several times slower than the pictures of a file come
//! due, so a debug build of a program would show a video that stutters and
//! say nothing about the program.

const std = @import("std");

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    // The tests of `zui.video` are tests of the core, which the shared step
    // runs: with a source of made-up pictures when video is off, and with
    // the sample files as well when it is on.
    _ = test_step;
    _ = optionsModule(b, zui);
}

/// Gives `zui`, a copy of the core module, its `video_options`, and with
/// `-Dvideo` the bindings of FFmpeg under the name `ffmpeg`, which link
/// FFmpeg and libc into whatever includes the core. `core.zig` calls this
/// for every copy.
pub fn import(b: *std.Build, zui: *std.Build.Module) void {
    zui.addImport("video_options", optionsModule(b, zui));
    if (b.package.modules.get("ffmpeg")) |ffmpeg| zui.addImport("ffmpeg", ffmpeg);
}

/// Gives `renderer`, the Vulkan renderer's module or its tests', the SPIR-V
/// of the shaders that draw a video's picture, under the names
/// `src/backend/vulkan/Video.zig` embeds. Without `-Dvideo` that file embeds
/// nothing, and no shader is compiled for it.
pub fn addShaders(b: *std.Build, renderer: *std.Build.Module) void {
    if (b.package.modules.get("ffmpeg") == null) return;
    for ([_][]const u8{ "video.vert", "video.frag" }) |name| {
        renderer.addAnonymousImport(b.fmt("{s}.spv", .{name}), .{
            .root_source_file = @import("shaders.zig").compileGlsl(b, name),
        });
    }
}

/// Returns the module of the option, which every copy of the core shares,
/// as `tracy.zig` returns its options for every call. The first call
/// declares the option, and with `-Dvideo` also takes the bindings of
/// FFmpeg, which a project that depends on zui then finds under the name
/// `ffmpeg`, as it finds the renderer under `vulkan`.
fn optionsModule(b: *std.Build, zui: *std.Build.Module) *std.Build.Module {
    if (b.package.modules.get("video_options")) |made| return made;
    const video = b.option(bool, "video", "Play video files with zui.video, which fetches and links FFmpeg (see src/video.zig)") orelse false;
    const options = b.addOptions();
    options.addOption(bool, "enabled", video);
    const module = options.createModule();
    b.package.modules.put(b.graph.arena, "video_options", module) catch @panic("OOM");
    if (!video) return module;
    // Without the package yet, the build runner fetches it and configures
    // again.
    const ffmpeg = b.dependencyLazy("ffmpeg", .{
        .target = zui.resolved_target orelse b.graph.host,
        .optimize = .fast,
    }) catch return module;
    b.package.modules.put(b.graph.arena, "ffmpeg", ffmpeg.module("ffmpeg")) catch @panic("OOM");
    return module;
}
