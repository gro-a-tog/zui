//! The options of zui's checks of itself: `-Dstale-check`, which compiles
//! in the check that every view a frame skipped would declare what the
//! window shows, and `-Dhang-monitor`, which turns the monitor of a main
//! loop that hangs on or off. `src/debug/root.zig` says what each does.
//!
//! The options reach the core through its `debug_options` import, made
//! once and shared by every copy of the core, as `build/tracy.zig` shares
//! `trace_options`.

const std = @import("std");

/// Gives `zui`, a copy of the core module, its `debug_options`. `core.zig`
/// calls this for every copy.
pub fn import(b: *std.Build, zui: *std.Build.Module) void {
    zui.addImport("debug_options", optionsModule(b));
}

/// Returns the module of the options, which the first call declares.
fn optionsModule(b: *std.Build) *std.Build.Module {
    if (b.package.modules.get("debug_options")) |made| return made;
    const stale_check = b.option(bool, "stale-check", "Compile in the check that runs, after each frame, the body of every view the frame skipped, and reports one that would declare other than the window shows (see src/debug/stale.zig)") orelse false;
    const hang_monitor = b.option(bool, "hang-monitor", "Watch the main loop from a thread of its own and report a frame that takes too long. On by default in debug builds only (see src/debug/hang.zig)");
    const options = b.addOptions();
    options.addOption(bool, "stale_check", stale_check);
    options.addOption(?bool, "hang_monitor", hang_monitor);
    const module = options.createModule();
    b.package.modules.put(b.graph.arena, "debug_options", module) catch @panic("OOM");
    return module;
}
