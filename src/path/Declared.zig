//! The paths one tape declares, which `Ui.path` copies in and paint reads
//! back, so that a path need not outlive the call that declares it.
//!
//! A tape holds them behind a pointer made with its first path, as it holds
//! its transforms, so that a tape with none is no larger. A tape that
//! empties itself for the next render leaves them, which costs a tape with
//! none nothing, and the first path of the next render empties them, as
//! `forgetStale` finds. The lists follow
//! std/array_list.zig: the allocator on each call that grows one, and
//! capacity kept by `clearRetainingCapacity`, so that a body that declares
//! no more than the last time allocates nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const path = @import("../path.zig");
const Tape = @import("../Tape.zig");
const Declared = @This();

entries: std.ArrayList(Entry) = .empty,
verbs: std.ArrayList(path.Verb) = .empty,
points: std.ArrayList(geometry.Point) = .empty,
dashes: std.ArrayList(f32) = .empty,
/// The decor of the element that draws the last path, as an index into the
/// tape's decors, which tells this render's paths from an earlier one's.
last_decor: u32 = Tape.Decor.none,

/// One declared path: where its parts are in the lists, the hash of its
/// verbs and points, and its look with no dashes, which are in `dashes`.
pub const Entry = struct {
    first_verb: u32,
    verb_count: u32,
    first_point: u32,
    point_count: u32,
    first_dash: u32,
    dash_count: u32,
    hash: u64,
    look: path.Look,
};

/// A declared path as `get` hands it back.
pub const Drawn = struct {
    path: path.Path,
    hash: u64,
    look: path.Look,
};

pub fn deinit(declared: *Declared, gpa: Allocator) void {
    declared.entries.deinit(gpa);
    declared.verbs.deinit(gpa);
    declared.points.deinit(gpa);
    declared.dashes.deinit(gpa);
    declared.* = undefined;
}

pub fn clearRetainingCapacity(declared: *Declared) void {
    declared.entries.clearRetainingCapacity();
    declared.verbs.clearRetainingCapacity();
    declared.points.clearRetainingCapacity();
    declared.dashes.clearRetainingCapacity();
    declared.last_decor = Tape.Decor.none;
}

/// Empties the paths when they are an earlier render's, which `decors`, the
/// tape's, tells: this render's last path is the one its last path's decor
/// names, and before this render's first path no decor names one.
pub fn forgetStale(declared: *Declared, decors: []const Tape.Decor) void {
    const count = declared.entries.items.len;
    if (count == 0) return;
    const last = declared.last_decor;
    if (last < decors.len and decors[last].path == count - 1) return;
    declared.clearRetainingCapacity();
}

/// Whether a tape whose paths are `held`, as `Tape.paths` holds them, and
/// whose decors are `decors`, declared a path in its last render: paths an
/// earlier render left, which `forgetStale` would empty, are none.
pub fn drawsAny(held: ?*const Declared, decors: []const Tape.Decor) bool {
    const declared = held orelse return false;
    const count = declared.entries.items.len;
    if (count == 0) return false;
    const last = declared.last_decor;
    return last < decors.len and decors[last].path == count - 1;
}

/// Says that the decor at `decor` in the tape's decors draws the path that
/// `append` last returned.
pub fn drawnBy(declared: *Declared, decor: u32) void {
    declared.last_decor = decor;
}

/// The paths that `held`, a tape's field, points at, made the first time.
pub fn of(gpa: Allocator, held: *?*Declared) Allocator.Error!*Declared {
    if (held.*) |declared| return declared;
    const made = try gpa.create(Declared);
    made.* = .{};
    held.* = made;
    return made;
}

/// Copies `drawn` and the dashes of `look` in, and returns the path's index.
pub fn append(declared: *Declared, gpa: Allocator, drawn: path.Path, look: path.Look) Allocator.Error!u32 {
    const dashes: []const f32 = if (look.stroke) |stroke| stroke.dashes else &.{};
    try declared.entries.ensureUnusedCapacity(gpa, 1);
    try declared.verbs.ensureUnusedCapacity(gpa, drawn.verbs.len);
    try declared.points.ensureUnusedCapacity(gpa, drawn.points.len);
    try declared.dashes.ensureUnusedCapacity(gpa, dashes.len);
    var kept = look;
    if (kept.stroke) |*stroke| stroke.dashes = &.{};
    const index: u32 = @intCast(declared.entries.items.len);
    declared.entries.appendAssumeCapacity(.{
        .first_verb = @intCast(declared.verbs.items.len),
        .verb_count = @intCast(drawn.verbs.len),
        .first_point = @intCast(declared.points.items.len),
        .point_count = @intCast(drawn.points.len),
        .first_dash = @intCast(declared.dashes.items.len),
        .dash_count = @intCast(dashes.len),
        .hash = drawn.hash(),
        .look = kept,
    });
    declared.verbs.appendSliceAssumeCapacity(drawn.verbs);
    declared.points.appendSliceAssumeCapacity(drawn.points);
    declared.dashes.appendSliceAssumeCapacity(dashes);
    return index;
}

/// Path `index` with its look, valid until the next `append`.
pub fn get(declared: *const Declared, index: u32) Drawn {
    const entry = declared.entries.items[index];
    var look = entry.look;
    if (look.stroke) |*stroke| stroke.dashes = declared.dashes.items[entry.first_dash..][0..entry.dash_count];
    return .{
        .path = .{
            .verbs = declared.verbs.items[entry.first_verb..][0..entry.verb_count],
            .points = declared.points.items[entry.first_point..][0..entry.point_count],
        },
        .hash = entry.hash,
        .look = look,
    };
}

test "a declared path and its dashes come back as they went in, after the source is gone" {
    const gpa = std.testing.allocator;
    var held: ?*Declared = null;
    const declared = try of(gpa, &held);
    defer {
        declared.deinit(gpa);
        gpa.destroy(declared);
    }
    try std.testing.expectEqual(declared, try of(gpa, &held));

    var builder: path.Builder = .empty;
    try builder.moveTo(gpa, .{ .x = 1, .y = 1 });
    try builder.lineTo(gpa, .{ .x = 5, .y = 1 });
    var pattern = [_]f32{ 3, 1 };
    const look: path.Look = .{ .stroke = .{ .color = .rgb(0x123456), .width = 2, .dashes = &pattern } };
    _ = try declared.append(gpa, .empty, .{ .fill = .rgb(0) });
    const index = try declared.append(gpa, builder.path(), look);
    const hash = builder.path().hash();
    builder.deinit(gpa);
    pattern = .{ 0, 0 };

    const drawn = declared.get(index);
    try std.testing.expectEqual(1, index);
    try std.testing.expectEqual(hash, drawn.hash);
    try std.testing.expectEqual(hash, drawn.path.hash());
    try std.testing.expectEqualSlices(path.Verb, &.{ .move, .line }, drawn.path.verbs);
    try std.testing.expectEqualSlices(f32, &.{ 3, 1 }, drawn.look.stroke.?.dashes);
    try std.testing.expectEqual(0, declared.get(0).path.verbs.len);

    declared.clearRetainingCapacity();
    try std.testing.expectEqual(0, declared.entries.items.len);
}

test "the paths of an earlier render are forgotten at the next render's first path" {
    const gpa = std.testing.allocator;
    var declared: Declared = .{};
    defer declared.deinit(gpa);
    var decors = [_]Tape.Decor{ .init(0, .{}), .init(1, .{}) };

    // A render declares two paths, drawn by the two decors.
    declared.forgetStale(&decors);
    decors[0].path = try declared.append(gpa, .empty, .{});
    declared.drawnBy(0);
    declared.forgetStale(&decors);
    decors[1].path = try declared.append(gpa, .empty, .{});
    declared.drawnBy(1);
    declared.forgetStale(&decors);
    try std.testing.expectEqual(2, declared.entries.items.len);

    // The next render's tape has its decors anew, which name no path.
    decors = .{ .init(0, .{}), .init(1, .{}) };
    declared.forgetStale(&decors);
    try std.testing.expectEqual(0, declared.entries.items.len);
    // And so does a render with fewer decors than the last path's index.
    decors[0].path = try declared.append(gpa, .empty, .{});
    declared.drawnBy(1);
    declared.forgetStale(decors[0..1]);
    try std.testing.expectEqual(0, declared.entries.items.len);
}
