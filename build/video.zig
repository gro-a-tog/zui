//! The build steps of video: `-Dvideo`, which gives zui the Zig bindings of
//! FFmpeg that `zui.video` decodes with and the output through PipeWire
//! that plays a file's sound, the shaders that draw a picture on the
//! Vulkan renderer, and the tests that decode the sample files.
//!
//! The bindings are a lazy dependency that only `-Dvideo` fetches, as
//! `tracy.zig` fetches Tracy only with `-Dtracy`, so a project that fetches
//! zui and plays no video fetches, builds and links nothing of FFmpeg. A
//! project that plays one passes `.video = true` where it names zui in
//! `b.dependency`.
//!
//! The output is `src/backend/pipewire/`, which links the system's
//! libpipewire-0.3 as `wayland.zig` links `wayland-client`, and whose
//! headers the package translate-c translates, as `vulkan.zig` has Vulkan's
//! translated. Only `-Dvideo` on Linux gives it to the core, so a program
//! that plays no video links nothing of PipeWire. `-Dvideo-sound=false`
//! leaves it out of a program that plays video, which then plays in
//! silence and runs on a machine without the library.
//!
//! FFmpeg and its bindings are built in the fast mode whatever mode zui is
//! built in. A decoder is the inner loop of a player, and FFmpeg built for
//! debugging decodes several times slower than the pictures of a file come
//! due, so a debug build of a program would show a video that stutters and
//! say nothing about the program.

const std = @import("std");
const Translator = @import("translate_c").Translator;

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    // The tests of `zui.video` are tests of the core, which the shared step
    // runs: with a source of made-up pictures when video is off, and with
    // the sample files as well when it is on.
    _ = test_step;
    _ = optionsModule(b, zui);

    // The output's tests play into a daemon, so they have a step of their
    // own. The output needs nothing of the core, and so no `-Dvideo`.
    const sound_tests = b.addTest(.{ .name = "pipewire", .root_module = pipewire(b, zui) });
    const pipewire_step = b.step("test-pipewire", "Run the tests of the sound output, which play into the PipeWire daemon whose socket ZUI_TEST_PIPEWIRE names");
    pipewire_step.dependOn(&@import("tests.zig").run(b, sound_tests).step);
}

/// Gives `zui`, a copy of the core module, its `video_options`, and with
/// `-Dvideo` the bindings of FFmpeg under the name `ffmpeg`, which link
/// FFmpeg and libc into whatever includes the core. `core.zig` calls this
/// for every copy.
pub fn import(b: *std.Build, zui: *std.Build.Module) void {
    zui.addImport("video_options", optionsModule(b, zui));
    if (b.package.modules.get("ffmpeg")) |ffmpeg| zui.addImport("ffmpeg", ffmpeg);
    if (b.package.modules.get("pipewire")) |output| zui.addImport("pipewire", output);
}

/// Returns a module whose root is `src/backend/pipewire/pipewire.zig`, the
/// output of a video's sound, built for the target and in the mode of
/// `zui`, with raw PipeWire under the name `pipewire_c`, for
/// `src/backend/pipewire/ffi/` only. A compilation that includes it links
/// libc and libpipewire-0.3. It imports nothing of the core.
fn pipewire(b: *std.Build, zui: *std.Build.Module) *std.Build.Module {
    const target = zui.resolved_target orelse b.graph.host;
    const optimize = zui.optimize orelse .debug;
    const translated: Translator = .init(b, b.dependency("translate_c", .{}), .{
        .c_source_file = b.path("src/backend/pipewire/ffi/pipewire.h"),
        .target = target,
        .optimize = optimize,
        // Fields start from zero, as Zig's own translation had them.
        .default_init = true,
        .link_system_libs = &.{.{ .name = "libpipewire-0.3" }},
    });
    return b.createModule(.{
        .root_source_file = b.path("src/backend/pipewire/pipewire.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .imports = &.{.{ .name = "pipewire_c", .module = translated.mod }},
    });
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
    const video = b.option(bool, "video", "Play video files with zui.video, which fetches and links FFmpeg and links PipeWire (see src/video.zig)") orelse false;
    const sound = b.option(bool, "video-sound", "Play the sound of a video through PipeWire (default: with -Dvideo on Linux)") orelse true;
    const target = zui.resolved_target orelse b.graph.host;
    const plays_sound = video and sound and target.result.os.tag == .linux;
    const options = b.addOptions();
    options.addOption(bool, "enabled", video);
    options.addOption(bool, "sound", plays_sound);
    const module = options.createModule();
    b.package.modules.put(b.graph.arena, "video_options", module) catch @panic("OOM");
    if (!video) return module;
    if (plays_sound) b.package.modules.put(b.graph.arena, "pipewire", pipewire(b, zui)) catch @panic("OOM");
    // Without the package yet, the build runner fetches it and configures
    // again.
    const ffmpeg = b.dependencyLazy("ffmpeg", .{
        .target = target,
        .optimize = .fast,
    }) catch return module;
    b.package.modules.put(b.graph.arena, "ffmpeg", ffmpeg.module("ffmpeg")) catch @panic("OOM");
    return module;
}
