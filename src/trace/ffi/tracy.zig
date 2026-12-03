//! Tracy's C client behind typed calls. Only this directory names the
//! translated header, as std/dynamic_library.zig keeps `dlopen` behind
//! `DlDynLib`. `src/trace.zig` imports this file only in a build with
//! `-Dtracy`, which links the client.

const std = @import("std");
const c = @import("tracy_c");

/// A zone that has begun and not ended.
pub const ZoneContext = struct { raw: c.TracyCZoneCtx };

/// Makes the location of a zone at compile time, so that it lives in the
/// binary for the whole run, as Tracy keeps it by its address.
pub fn location(comptime name: ?[:0]const u8, comptime src: std.lang.SourceLocation, comptime color: u24) *const c.___tracy_source_location_data {
    return comptime &c.___tracy_source_location_data{
        .name = if (name) |each| each.ptr else null,
        .function = src.fn_name.ptr,
        .file = src.file.ptr,
        .line = src.line,
        .color = color,
    };
}

pub inline fn zoneBegin(at: *const c.___tracy_source_location_data) ZoneContext {
    return .{ .raw = c.___tracy_emit_zone_begin(at, 1) };
}

/// A zone whose name is known only as the program runs. Tracy copies the
/// name and the location.
pub inline fn zoneBeginNamed(src: std.lang.SourceLocation, name: []const u8, color: u24) ZoneContext {
    const at = c.___tracy_alloc_srcloc_name(src.line, src.file.ptr, src.file.len, src.fn_name.ptr, src.fn_name.len, name.ptr, name.len, color);
    return .{ .raw = c.___tracy_emit_zone_begin_alloc(at, 1) };
}

pub inline fn zoneEnd(context: ZoneContext) void {
    c.___tracy_emit_zone_end(context.raw);
}

pub inline fn zoneValue(context: ZoneContext, number: u64) void {
    c.___tracy_emit_zone_value(context.raw, number);
}

pub inline fn zoneText(context: ZoneContext, words: []const u8) void {
    c.___tracy_emit_zone_text(context.raw, words.ptr, words.len);
}

pub inline fn frameMark() void {
    c.___tracy_emit_frame_mark(null);
}

pub inline fn plotInt(name: [:0]const u8, number: i64) void {
    c.___tracy_emit_plot_int(name.ptr, number);
}

pub inline fn plotFloat(name: [:0]const u8, number: f64) void {
    c.___tracy_emit_plot(name.ptr, number);
}

pub inline fn plotConfig(name: [:0]const u8, format: i32, step: bool, fill: bool, color: u24) void {
    c.___tracy_emit_plot_config(name.ptr, format, @intFromBool(step), @intFromBool(fill), color);
}

pub inline fn message(words: []const u8) void {
    c.___tracy_emit_message(words.ptr, words.len, 0);
}

pub inline fn appInfo(words: []const u8) void {
    c.___tracy_emit_message_appinfo(words.ptr, words.len);
}

/// Names the calling thread in the viewer. Tracy copies the name.
pub inline fn setThreadName(name: [:0]const u8) void {
    c.___tracy_set_thread_name(name.ptr);
}
