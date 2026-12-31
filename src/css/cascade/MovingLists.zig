//! The lists of filters and of shadows and the clip paths that values take
//! from custom properties a motion moves. Each frame may make others, so each
//! is held apart from the sheet until a sweep finds no element that has it,
//! and the next takes its room.

const std = @import("std");
const Allocator = std.mem.Allocator;
const style = @import("../../style.zig");
const text_shadow = @import("../../scene/text_shadow.zig");
const Tape = @import("../../Tape.zig");
const Interned = @import("interned.zig").Interned;
const Style = @import("Style.zig");
const MovingLists = @This();

filters: Interned([]const style.Filter) = .{},
shadows: Interned([]const style.Shadow) = .{},
text_shadows: Interned([]const text_shadow.Shadow) = .{},
clips: Interned(style.ClipPath) = .{},

pub fn deinit(lists: *MovingLists, gpa: Allocator) void {
    inline for (@typeInfo(MovingLists).@"struct".field_names) |field| @field(lists, field).deinit(gpa);
    lists.* = undefined;
}

/// `value` with its list among those held, or null where it holds none of
/// their kinds.
pub fn intern(lists: *MovingLists, gpa: Allocator, value: Style.Value) Allocator.Error!?Style.Value {
    return switch (value) {
        .filters => |filters| .{ .filters = (try lists.filters.internCopy(gpa, filters)).* },
        .shadows => |shadows| .{ .shadows = (try lists.shadows.internCopy(gpa, shadows)).* },
        .text_shadows => |shadows| .{ .text_shadows = if (shadows) |list| (try lists.text_shadows.internCopy(gpa, list)).* else null },
        .clip_path => |clip| .{ .clip_path = if (clip) |shape| try lists.clips.internCopy(gpa, shape.*) else null },
        else => null,
    };
}

/// Whether so many lists of a kind are held that a sweep may find some that
/// no element has any more.
pub fn isFull(lists: *const MovingLists) bool {
    return inline for (@typeInfo(MovingLists).@"struct".field_names) |field| {
        if (@field(lists, field).isFull()) break true;
    } else false;
}

/// Starts a sweep. The caller then calls `name` for each tape of the window
/// and `nameEffect` for what else may hold a list, and ends it with
/// `forgetUnnamed`.
pub fn beginSweep(lists: *MovingLists) void {
    inline for (@typeInfo(MovingLists).@"struct".field_names) |field| @field(lists, field).beginSweep();
}

/// Says that the elements of `tape` have their lists.
pub fn name(lists: *MovingLists, tape: *const Tape) void {
    for (tape.decors.items) |*decor| lists.nameEffect(&decor.effect);
    const declared = tape.text_shadows orelse return;
    if (lists.text_shadows.held.items.len == 0) return;
    for ([_][]const text_shadow.Declared.Entry{ declared.entries.items, declared.last.items, &.{ declared.handed, declared.last_handed } }) |entries| {
        for (entries) |*entry| if (entry.shadows) |shadows| lists.text_shadows.nameList(shadows);
    }
}

/// Says that an element has the lists of `effect`.
pub fn nameEffect(lists: *MovingLists, effect: *const Tape.Effect) void {
    lists.filters.nameList(effect.filter);
    lists.filters.nameList(effect.backdrop_filter);
    lists.shadows.nameList(effect.moreShadows());
    if (effect.clip_path) |clip| lists.clips.name(clip);
}

/// Ends a sweep: lets go of each list that no element has.
pub fn forgetUnnamed(lists: *MovingLists, gpa: Allocator) void {
    inline for (@typeInfo(MovingLists).@"struct".field_names) |field| @field(lists, field).forgetUnnamed(gpa);
}
