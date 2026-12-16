//! The build steps of zui's icons: SVG turned into TinyVG at build time.
//!
//! The build converts every SVG file of `assets/icons/` with the forge's
//! svg2tvg into a module whose declarations are `zui.icon.Icon` values, one
//! for each file, named after it. The core reaches it as `zui.icon.set`.
//! The step `icons` does the same for any directory and installs the Zig
//! file it makes. `Icons`, which zui's `build.zig` hands a package that
//! depends on zui, does it for a directory of that package's own.
//!
//! A converter warning fails the build. svg2tvg logs an element it does not
//! know, such as `clipPath`, and goes on without it, so an icon would ship
//! looking unlike its SVG.
//!
//! This file is also the converter: the build compiles it as a program for
//! the machine that builds, and `main` runs only there. The build runner
//! never reaches `main`, so it never meets the `svg2tvg` import.

const std = @import("std");

/// zui's own icons, from the build root.
const own_directory = "assets/icons";

/// The name zui installs the converter under, by which a dependent finds it
/// with `std.Build.Dependency.artifact`.
const converter_name = "icon-converter";

/// The icons of a directory of SVG files that a package depending on zui
/// keeps, converted as zui converts its own. That package's `build.zig`
/// makes them with zui's build, which it imports as `@import("zui")`:
///
///     const zui_dependency = b.dependency("zui", .{ .target = target, .optimize = optimize });
///     const icons: @import("zui").Icons = .init(b, zui_dependency, "src/icons");
///     exe.root_module.addImport("icons", icons.module);
///
/// A converter warning fails that build and names the file, as it fails
/// zui's own.
pub const Icons = struct {
    /// The Zig file of the icons: for each file `<name>.svg`, a
    /// `zui.icon.Icon` named `<name>` with each `-` made `_`.
    output_file: std.Build.LazyPath,
    /// A module rooted at `output_file` that imports the `zui` module of the
    /// dependency, so that its icons are of the `zui.icon.Icon` type of the
    /// zui the dependent imports. It is built for that module's target and
    /// mode.
    module: *std.Build.Module,

    /// Converts each SVG file of `directory`, a path from the build root of
    /// `b`, with the converter that `dependency` installs. `dependency` is
    /// zui as `b.dependency` gives it.
    pub fn init(b: *std.Build, dependency: *std.Build.Dependency, directory: []const u8) Icons {
        const zui = dependency.module("zui");
        const output_file = generate(b, dependency.artifact(converter_name), directory);
        return .{
            .output_file = output_file,
            .module = b.createModule(.{
                .root_source_file = output_file,
                .target = zui.resolved_target,
                .optimize = zui.optimize,
                .imports = &.{.{ .name = "zui", .module = zui }},
            }),
        };
    }
};

pub fn add(b: *std.Build, zui: *std.Build.Module, test_step: *std.Build.Step) void {
    // `build/core.zig` gives every copy of the core its icons with `import`.
    _ = zui;
    // The tests of `zui.icon` read every header back with svg2tvg's parser.
    // They are tests of the core, which the shared step already runs.
    _ = test_step;

    const directory = b.option(
        []const u8,
        "icons-dir",
        "The directory of SVG files that the step `icons` converts, from the build root (default: " ++ own_directory ++ ")",
    ) orelse own_directory;
    const generated = if (std.mem.eql(u8, directory, own_directory)) ownSet(b) else generate(b, converterExe(b), directory);
    const icons_step = b.step("icons", "Convert a directory of SVG icons to TinyVG and write the Zig file of them to zig-out/icons, failing on any converter warning");
    icons_step.dependOn(&b.addInstallFileWithDir(generated, .prefix, "icons/icons.zig").step);
}

/// Gives `zui`, a copy of the core module, what `zui.icon` imports: the
/// forge's `svg2tvg`, which reads an icon's TinyVG, and `icon_set`, zui's
/// own icons. Each copy gets an `icon_set` that imports that copy, so that
/// its icons are of the copy's own `Icon` type. Its svg2tvg comes from a
/// namespace below the copy's, beside the converter's, since a namespace
/// sees the packages of those above it and the two differ in target and
/// mode.
pub fn import(b: *std.Build, zui: *std.Build.Module) void {
    const svg2tvg = b.createNamespace().dependency("svg2tvg", .{ .target = zui.resolved_target.?, .optimize = zui.optimize.? });
    zui.addImport("svg2tvg", svg2tvg.module("svg2tvg"));
    zui.addImport("icon_set", b.createModule(.{
        .root_source_file = ownSet(b),
        .target = zui.resolved_target,
        .optimize = zui.optimize,
        .imports = &.{.{ .name = "zui", .module = zui }},
    }));
}

/// The Zig file of the icons in `assets/icons/`. It is made once for the
/// whole build, however many copies of the core import it, and kept under
/// a name as std/Build.zig keeps a path that a package hands to others.
fn ownSet(b: *std.Build) std.Build.LazyPath {
    const name = "icon_set";
    if (b.package.named_lazy_paths.get(name)) |path| return path;
    const path = generate(b, converterExe(b), own_directory);
    b.addNamedLazyPath(name, path);
    return path;
}

/// Converts each SVG file of `directory`, a path from the build root of
/// `b`, to TinyVG, one step for each so that a warning names its file, and
/// returns the Zig file of them all: for each file `<name>.svg`, a
/// `zui.icon.Icon` named `<name>` with each `-` made `_`.
fn generate(b: *std.Build, converter: *std.Build.Step.Compile, directory: []const u8) std.Build.LazyPath {
    const write = b.addRunArtifact(converter);
    write.setName(b.fmt("write the icons of {s}", .{directory}));
    write.addArg("generate");
    const zig_file = write.addOutputFileArg("icons.zig");

    for (svgNames(b, directory)) |name| {
        const convert = b.addRunArtifact(converter);
        convert.setName(b.fmt("convert {s}/{s}", .{ directory, name }));
        convert.addArg("convert");
        convert.addFileArg(b.path(b.fmt("{s}/{s}", .{ directory, name })));
        const stem = std.Io.Dir.path.stem(name);
        const tvg = convert.addOutputFileArg(b.fmt("{s}.tvg", .{stem}));
        convert.expectStdErrEqual("");
        write.addArg(stem);
        write.addFileArg(tvg);
    }
    write.expectStdErrEqual("");
    return zig_file;
}

/// The names of the SVG files in `directory`, a path from the build root of
/// `b`, sorted, so that the generated file is the same on every machine.
fn svgNames(b: *std.Build, directory: []const u8) []const []const u8 {
    // A file added, removed or renamed there configures the build again.
    b.dependOnDirectoryMetadata(b.path(directory));
    const io = b.graph.io;
    var dir = b.package.root.openDir(io, directory, .{ .iterate = true }) catch |err|
        std.debug.panic("unable to open the icon directory {s}: {t}", .{ directory, err });
    defer dir.close(io);

    var names: std.ArrayList([]const u8) = .empty;
    var it = dir.iterate();
    while (it.next(io) catch |err| std.debug.panic("unable to list {s}: {t}", .{ directory, err })) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".svg")) continue;
        names.append(b.allocator, b.graph.dupeString(entry.name)) catch @panic("OOM");
    }
    std.mem.sort([]const u8, names.items, {}, lessThan);
    return names.items;
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// The converter, built for the machine that builds and in one mode,
/// whatever zui is built for, with its svg2tvg from a namespace of its own
/// as `import` takes each copy's. Zig's own code generator builds it, as it
/// builds every program of the safe mode.
///
/// The package makes it once and installs it, so that `Icons.init` in a
/// dependent's build finds it with `std.Build.Dependency.artifact`, which
/// looks among what the package installs. A later call looks there the
/// same way and returns the one it finds.
fn converterExe(b: *std.Build) *std.Build.Step.Compile {
    for (b.package.install_tls.step.dependencies.items) |step| {
        const install = step.cast(std.Build.Step.InstallArtifact) orelse continue;
        if (std.mem.eql(u8, install.artifact.name, converter_name)) return install.artifact;
    }
    const svg2tvg = b.createNamespace().dependency("svg2tvg", .{ .target = b.graph.host, .optimize = .safe });
    const exe = b.addExecutable(.{
        .name = converter_name,
        .root_module = b.createModule(.{
            .root_source_file = b.path("build/icons.zig"),
            .target = b.graph.host,
            .optimize = .safe,
            .imports = &.{.{ .name = "svg2tvg", .module = svg2tvg.module("svg2tvg") }},
        }),
        .use_llvm = false,
    });
    b.installArtifact(exe);
    return exe;
}

// The converter.

/// Warnings and errors reach stderr, which each step expects to be empty.
pub const std_options: std.Options = .{ .log_level = .warn };

/// `convert <svg> <tvg>` writes the TinyVG of one SVG file.
/// `generate <zig> (<name> <tvg>)...` writes the Zig file of the icons.
pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const cwd = std.Io.Dir.cwd();
    if (args.len == 4 and std.mem.eql(u8, args[1], "convert")) {
        const svg = try cwd.readFileAlloc(io, args[2], gpa, .limited(1 << 20));
        defer gpa.free(svg);
        const tvg = try @import("svg2tvg").tvg_from_svg(gpa, svg, .{});
        defer gpa.free(tvg);
        return cwd.writeFile(io, .{ .sub_path = args[3], .data = tvg });
    }
    if (args.len >= 3 and args.len % 2 == 1 and std.mem.eql(u8, args[1], "generate")) {
        var out: std.Io.Writer.Allocating = .init(gpa);
        defer out.deinit();
        try out.writer.writeAll(
            \\//! Icons made from SVG by `build/icons.zig`. Each is a TinyVG
            \\//! document and the size its header gives.
            \\
            \\const Icon = @import("zui").icon.Icon;
            \\
        );
        var pairs = std.mem.window([]const u8, args[3..], 2, 2);
        while (pairs.next()) |pair| {
            const tvg = try cwd.readFileAlloc(io, pair[1], gpa, .limited(1 << 20));
            defer gpa.free(tvg);
            const icon = try readHeader(gpa, tvg);
            try out.writer.writeAll("\npub const ");
            for (pair[0]) |byte| try out.writer.writeByte(if (byte == '-') '_' else byte);
            try out.writer.print(": Icon = .{{ .tvg = \"{f}\", .width = {d}, .height = {d}, .id = 0x{x} }};\n", .{
                std.zig.fmtString(tvg), icon.width, icon.height, std.hash.Wyhash.hash(0, tvg),
            });
        }
        return cwd.writeFile(io, .{ .sub_path = args[2], .data = out.written() });
    }
    std.log.err("usage: {s} convert <svg> <tvg> | generate <zig> (<name> <tvg>)...", .{args[0]});
    std.process.exit(1);
}

/// The size a TinyVG document's header gives, read with svg2tvg's parser.
fn readHeader(gpa: std.mem.Allocator, tvg: []const u8) !struct { width: u32, height: u32 } {
    var reader: std.Io.Reader = .fixed(tvg);
    var parser = try @import("svg2tvg").tvg.parse(gpa, &reader);
    defer parser.deinit();
    return .{ .width = parser.header.width, .height = parser.header.height };
}
