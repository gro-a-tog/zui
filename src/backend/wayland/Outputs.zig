//! The displays: each `wl_output` the compositor offers, with the
//! `zxdg_output_v1` that says where it sits in logical pixels, gathered into
//! the list that `displays` hands an app.
//!
//! What a display says comes in groups that `wl_output.done` ends, from
//! version 2 of `wl_output` on, and `zxdg_output_v1` of version 3 sends its
//! own events inside the same group. An older `zxdg_output_v1` ends its
//! events with a `done` of its own. Each output gathers a group's events in
//! `pending`, and at its end the list is made again and its generation
//! moves, so an app that compares generations knows to read it again. A
//! display's name and description wait in buffers of their own until the
//! group ends, so that the list never points at bytes a later event moved.
//!
//! The list holds one record by value for each output, rebuilt as a whole,
//! as `std.ArrayList` holds values. Each output lives at one address from
//! `add` to `remove`, because its listeners hold a pointer to it, as a
//! window does.

const Outputs = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;

const protocols = @import("wayland_protocols");
const wl = protocols.client.wl;
const zxdg = protocols.client.zxdg;
const zui = @import("zui");
const windowing = zui.windowing;

const listen = @import("listen.zig").listen;

gpa: Allocator,
/// Makes the `zxdg_output_v1` of each output, or null when the compositor
/// has no xdg-output. A display then sits where `wl_output.geometry` puts
/// it, as large as its mode over its scale.
manager: ?*zxdg.OutputManagerV1 = null,
outputs: std.ArrayList(*Output) = .empty,
/// One record for each output that has ended a group, in the order of
/// `outputs`.
list: std.ArrayList(windowing.Display) = .empty,
generation: u32 = 0,
/// Where the first allocation that failed in a listener goes: the
/// connection's own, which its next `wait` returns.
failure: *?Allocator.Error,

/// One display.
pub const Output = struct {
    outputs: *Outputs,
    /// Its name in the registry, which is its `DisplayId`.
    name: u32,
    wl_output: *wl.Output,
    xdg_output: ?*zxdg.OutputV1 = null,
    /// What the group of events under way said.
    pending: Facts = .{},
    /// What the last group that ended said, or null before one has.
    current: ?Facts = null,
    display_name: std.ArrayList(u8) = .empty,
    description: std.ArrayList(u8) = .empty,
    pending_name: std.ArrayList(u8) = .empty,
    pending_description: std.ArrayList(u8) = .empty,
    has_pending_name: bool = false,
    has_pending_description: bool = false,

    fn deinit(output: *Output, gpa: Allocator) void {
        if (output.xdg_output) |object| object.destroy();
        // `release` came in version 3 and tells the compositor. An older
        // output can only be forgotten.
        if (output.wl_output.getVersion() >= 3) output.wl_output.release() else output.wl_output.destroy();
        output.display_name.deinit(gpa);
        output.description.deinit(gpa);
        output.pending_name.deinit(gpa);
        output.pending_description.deinit(gpa);
    }

    /// The display as the last group that ended described it.
    fn display(output: *const Output) windowing.Display {
        const facts = output.current.?;
        const factor: f32 = @floatFromInt(@max(1, facts.scale_factor));
        const pixel_width: f32 = @floatFromInt(facts.pixel_width);
        const pixel_height: f32 = @floatFromInt(facts.pixel_height);
        const bounds: zui.geometry.Rect = facts.logical orelse .{
            .x = @floatFromInt(facts.x),
            .y = @floatFromInt(facts.y),
            .w = pixel_width / factor,
            .h = pixel_height / factor,
        };
        return .{
            .id = @fromBackingInt(output.name),
            .name = output.display_name.items,
            .description = output.description.items,
            .bounds = bounds,
            .pixel_width = facts.pixel_width,
            .pixel_height = facts.pixel_height,
            // A logical size says a scale that need not be whole, which an
            // integer factor cannot.
            .scale = if (facts.logical != null and bounds.w > 0 and facts.pixel_width != 0) pixel_width / bounds.w else factor,
            .refresh_millihertz = facts.refresh_millihertz,
        };
    }
};

/// What one group of events says of a display, apart from its texts.
const Facts = struct {
    /// Where `wl_output.geometry` puts it, in the compositor's space.
    x: i32 = 0,
    y: i32 = 0,
    pixel_width: u32 = 0,
    pixel_height: u32 = 0,
    refresh_millihertz: u32 = 0,
    scale_factor: i32 = 1,
    /// Where `zxdg_output_v1` puts it, in logical pixels.
    logical: ?zui.geometry.Rect = null,
};

pub fn init(gpa: Allocator, failure: *?Allocator.Error) Outputs {
    return .{ .gpa = gpa, .failure = failure };
}

pub fn deinit(outputs: *Outputs) void {
    const gpa = outputs.gpa;
    for (outputs.outputs.items) |output| {
        output.deinit(gpa);
        gpa.destroy(output);
    }
    outputs.outputs.deinit(gpa);
    outputs.list.deinit(gpa);
    if (outputs.manager) |manager| manager.destroy();
    outputs.* = undefined;
}

/// The displays as their last groups described them, and the generation
/// of the list.
pub fn displays(outputs: *const Outputs) windowing.Displays {
    return .{ .list = outputs.list.items, .generation = outputs.generation };
}

/// Binds the output that the registry names `name`.
pub fn add(outputs: *Outputs, registry: *wl.Registry, name: u32, version: u32) Allocator.Error!void {
    const gpa = outputs.gpa;
    try outputs.outputs.ensureUnusedCapacity(gpa, 1);
    const output = try gpa.create(Output);
    errdefer gpa.destroy(output);
    const wl_output = try registry.bind(name, wl.Output, version);
    output.* = .{ .outputs = outputs, .name = name, .wl_output = wl_output };
    listen(wl_output, output, onOutput);
    outputs.outputs.appendAssumeCapacity(output);
    if (outputs.manager) |manager| try attach(manager, output);
}

/// Binds the xdg-output manager, and makes the `zxdg_output_v1` of every
/// output bound before it.
pub fn bindManager(outputs: *Outputs, registry: *wl.Registry, name: u32, version: u32) Allocator.Error!void {
    if (outputs.manager != null) return;
    const manager = try registry.bind(name, zxdg.OutputManagerV1, version);
    outputs.manager = manager;
    for (outputs.outputs.items) |output| try attach(manager, output);
}

fn attach(manager: *zxdg.OutputManagerV1, output: *Output) Allocator.Error!void {
    if (output.xdg_output != null) return;
    const object = try manager.getXdgOutput(output.wl_output);
    listen(object, output, onXdgOutput);
    output.xdg_output = object;
}

/// Forgets the output that the registry names `name`, and returns its id,
/// or null when no output has that name.
pub fn remove(outputs: *Outputs, name: u32) ?windowing.DisplayId {
    for (outputs.outputs.items, 0..) |output, i| {
        if (output.name != name) continue;
        _ = outputs.outputs.orderedRemove(i);
        output.deinit(outputs.gpa);
        outputs.gpa.destroy(output);
        outputs.rebuild();
        return @fromBackingInt(name);
    }
    return null;
}

/// The id of the display that `wl_output` shows, if it is one of these.
pub fn idOf(outputs: *const Outputs, wl_output: ?*wl.Output) ?windowing.DisplayId {
    const wanted = wl_output orelse return null;
    for (outputs.outputs.items) |output| {
        if (output.wl_output == wanted) return @fromBackingInt(output.name);
    }
    return null;
}

/// Makes the list again from every output that has ended a group, and
/// moves its generation.
fn rebuild(outputs: *Outputs) void {
    outputs.generation +%= 1;
    outputs.list.clearRetainingCapacity();
    outputs.list.ensureTotalCapacity(outputs.gpa, outputs.outputs.items.len) catch |err| {
        if (outputs.failure.* == null) outputs.failure.* = err;
        return;
    };
    for (outputs.outputs.items) |output| {
        if (output.current != null) outputs.list.appendAssumeCapacity(output.display());
    }
}

/// Takes on what the group of events that just ended said.
fn finish(output: *Output) void {
    const outputs = output.outputs;
    if (output.has_pending_name) std.mem.swap(std.ArrayList(u8), &output.display_name, &output.pending_name);
    if (output.has_pending_description) std.mem.swap(std.ArrayList(u8), &output.description, &output.pending_description);
    output.has_pending_name = false;
    output.has_pending_description = false;
    output.current = output.pending;
    outputs.rebuild();
}

/// Keeps a copy of `text` in `buffer`.
fn keep(output: *Output, buffer: *std.ArrayList(u8), text: [*:0]const u8) void {
    const outputs = output.outputs;
    buffer.clearRetainingCapacity();
    buffer.appendSlice(outputs.gpa, std.mem.span(text)) catch |err| {
        if (outputs.failure.* == null) outputs.failure.* = err;
    };
}

fn onOutput(output: *Output, event: wl.Output.Event) void {
    switch (event) {
        .geometry => |geometry| {
            output.pending.x = geometry.x;
            output.pending.y = geometry.y;
        },
        .mode => |mode| if (mode.flags.current) {
            output.pending.pixel_width = std.math.lossyCast(u32, mode.width);
            output.pending.pixel_height = std.math.lossyCast(u32, mode.height);
            output.pending.refresh_millihertz = std.math.lossyCast(u32, mode.refresh);
        },
        .scale => |scale| output.pending.scale_factor = scale.factor,
        .name => |named| {
            keep(output, &output.pending_name, named.name);
            output.has_pending_name = true;
        },
        .description => |described| {
            keep(output, &output.pending_description, described.description);
            output.has_pending_description = true;
        },
        .done => finish(output),
    }
}

fn onXdgOutput(output: *Output, event: zxdg.OutputV1.Event) void {
    switch (event) {
        .logical_position => |position| {
            var logical = output.pending.logical orelse zui.geometry.Rect{};
            logical.x = @floatFromInt(position.x);
            logical.y = @floatFromInt(position.y);
            output.pending.logical = logical;
        },
        .logical_size => |size| {
            var logical = output.pending.logical orelse zui.geometry.Rect{};
            logical.w = @floatFromInt(size.width);
            logical.h = @floatFromInt(size.height);
            output.pending.logical = logical;
        },
        // From version 3 on, `wl_output.done` ends the group, and this is
        // not sent.
        .done => finish(output),
        // `wl_output` says them too from its version 4 on, which comes
        // first.
        .name => |named| if (output.wl_output.getVersion() < 4) {
            keep(output, &output.pending_name, named.name);
            output.has_pending_name = true;
        },
        .description => |described| if (output.wl_output.getVersion() < 4) {
            keep(output, &output.pending_description, described.description);
            output.has_pending_description = true;
        },
    }
}

test "a display's group of events makes its record, and the record holds until the next group ends" {
    var failure: ?Allocator.Error = null;
    var outputs: Outputs = .init(std.testing.allocator, &failure);
    defer outputs.list.deinit(std.testing.allocator);
    var output: Output = .{ .outputs = &outputs, .name = 26, .wl_output = undefined };
    defer {
        output.display_name.deinit(std.testing.allocator);
        output.description.deinit(std.testing.allocator);
        output.pending_name.deinit(std.testing.allocator);
        output.pending_description.deinit(std.testing.allocator);
    }
    var items: [1]*Output = undefined;
    outputs.outputs = .initBuffer(&items);
    outputs.outputs.appendAssumeCapacity(&output);

    // What a compositor of `zxdg_output_v1` version 3 sends of a display at
    // one and a half, which a `wl_output` of version 4 names.
    keep(&output, &output.pending_name, "DP-1");
    output.has_pending_name = true;
    keep(&output, &output.pending_description, "Maker Model");
    output.has_pending_description = true;
    output.pending.pixel_width = 2880;
    output.pending.pixel_height = 1620;
    output.pending.refresh_millihertz = 60000;
    output.pending.scale_factor = 2;
    output.pending.logical = .{ .x = 1280, .y = 0, .w = 1920, .h = 1080 };
    try std.testing.expectEqual(0, outputs.displays().list.len);
    finish(&output);

    const known = outputs.displays();
    try std.testing.expectEqual(1, known.generation);
    try std.testing.expectEqual(1, known.list.len);
    const display = known.list[0];
    try std.testing.expectEqual(@as(windowing.DisplayId, @fromBackingInt(26)), display.id);
    try std.testing.expectEqualStrings("DP-1", display.name);
    try std.testing.expectEqualStrings("Maker Model", display.description);
    try std.testing.expectEqual(zui.geometry.Rect{ .x = 1280, .y = 0, .w = 1920, .h = 1080 }, display.bounds);
    try std.testing.expectEqual(1.5, display.scale);
    try std.testing.expectEqual(60000, display.refresh_millihertz);

    // A new name waits for the end of its group.
    keep(&output, &output.pending_name, "DP-2 with a much longer name than before");
    output.has_pending_name = true;
    try std.testing.expectEqualStrings("DP-1", outputs.displays().list[0].name);
    finish(&output);
    try std.testing.expectEqualStrings("DP-2 with a much longer name than before", outputs.displays().list[0].name);
    try std.testing.expectEqual(2, outputs.displays().generation);
    try std.testing.expectEqual(null, failure);
    outputs.outputs = .empty;
}

test "a display with no xdg-output is as large as its mode over its scale" {
    var failure: ?Allocator.Error = null;
    var outputs: Outputs = .init(std.testing.allocator, &failure);
    var output: Output = .{ .outputs = &outputs, .name = 7, .wl_output = undefined };
    output.current = .{ .x = 100, .y = 50, .pixel_width = 2560, .pixel_height = 1440, .scale_factor = 2 };
    const display = output.display();
    try std.testing.expectEqual(zui.geometry.Rect{ .x = 100, .y = 50, .w = 1280, .h = 720 }, display.bounds);
    try std.testing.expectEqual(2, display.scale);
}
