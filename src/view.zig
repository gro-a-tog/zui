//! Views: the unit zui keeps, skips, and runs again.
//!
//! A view type `V` is a struct whose fields all have defaults, which is the
//! state zui keeps for it. It declares `pub const Props`, what its parent
//! hands it, and `pub fn render(self: *V, ui: *Ui, props: Props) !void`,
//! whose errors coerce to `Allocator.Error`. It may declare
//! `pub fn deinit(self: *V, io: Io) void`. zui keeps one instance for each
//! mounted view, at a stable address, until a render of its parent stops
//! mounting it.
//!
//! Rendering is typed, because it happens at a `mount` call that names the
//! view type. Destroying a view its parent stopped mounting is not, so each
//! instance starts with a `Header` that holds two function pointers made for
//! its type. Each recovers the typed instance with `@fieldParentPtr`, as
//! `Allocating` does in std/Io/Writer.zig. The header's alignment is part of
//! the pointer type that names it, so no cast is needed.
//!
//! The header names its type by `type_tag.of`, and not by those function
//! pointers: a release build folds into one the functions whose code is the
//! same, such as the `free` of two view types of one size.
//!
//! A destroyed view is retired before it is freed: its `deinit` runs, and its
//! memory waits for the next view of the same type, which takes it over with
//! `Instance.reuse` and starts from the defaults. This is how
//! std/heap/memory_pool.zig keeps a destroyed item for the next `create`, and
//! it is why the rows that scroll into a virtual list allocate nothing.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const geometry = @import("geometry.zig");
const Tape = @import("Tape.zig");
const type_tag = @import("type_tag.zig");
const Ui = @import("Ui.zig");

/// The most alignment a view's state or props may need.
pub const max_align = 16;

/// The start of every instance: all that zui knows of a view whose type it
/// cannot name.
pub const Header = struct {
    retireFn: *const fn (header: *align(max_align) Header, io: Io) void,
    freeFn: *const fn (header: *align(max_align) Header, gpa: Allocator) void,
    /// The tag of the `Instance` or `Root` type the header starts.
    type_tag: type_tag.Tag,

    /// Runs the view's `deinit`, if it has one, and frees the instance.
    pub fn destroy(header: *align(max_align) Header, gpa: Allocator, io: Io) void {
        header.retire(io);
        header.free(gpa);
    }

    /// Runs the view's `deinit`, if it has one, and keeps the memory, which
    /// `Instance.reuse` hands to the next view of the same type.
    pub fn retire(header: *align(max_align) Header, io: Io) void {
        header.retireFn(header, io);
    }

    /// Frees an instance that was retired.
    pub fn free(header: *align(max_align) Header, gpa: Allocator) void {
        header.freeFn(header, gpa);
    }
};

/// One mounted view of type `V`: its header, then its state.
pub fn Instance(comptime V: type) type {
    return struct {
        header: Header align(max_align),
        state: V,

        const Self = @This();

        comptime {
            if (@alignOf(V) > max_align) @compileError(@typeName(V) ++ " needs more alignment than a view may have");
        }

        pub fn create(gpa: Allocator) Allocator.Error!*align(max_align) Header {
            const self = try gpa.create(Self);
            self.* = .{ .header = .{ .retireFn = retire, .freeFn = free, .type_tag = type_tag.of(Self) }, .state = .{} };
            return &self.header;
        }

        /// Takes over `retired`, an instance of this type that was retired,
        /// for a new view, whose state starts from the defaults.
        pub fn reuse(retired: *align(max_align) Header) void {
            stateOf(retired).* = .{};
        }

        /// Whether `header` starts an instance of this view type.
        pub fn owns(header: *align(max_align) const Header) bool {
            return header.type_tag == type_tag.of(Self);
        }

        /// The view's state. `header` must start an instance of this type.
        pub fn stateOf(header: *align(max_align) Header) *V {
            std.debug.assert(owns(header));
            const self: *Self = @fieldParentPtr("header", header);
            return &self.state;
        }

        fn retire(header: *align(max_align) Header, io: Io) void {
            const self: *Self = @fieldParentPtr("header", header);
            deinitState(V, &self.state, io);
        }

        fn free(header: *align(max_align) Header, gpa: Allocator) void {
            const self: *Self = @fieldParentPtr("header", header);
            gpa.destroy(self);
        }
    };
}

/// A window's root view of type `V`. It keeps its props, because no parent
/// hands them to it again. The app keeps whatever they point at alive for as
/// long as the window.
pub fn Root(comptime V: type) type {
    return struct {
        header: Header align(max_align),
        state: V,
        props: V.Props,

        const Self = @This();

        comptime {
            if (@max(@alignOf(V), @alignOf(V.Props)) > max_align) @compileError(@typeName(V) ++ " needs more alignment than a view may have");
        }

        pub fn create(gpa: Allocator, props: V.Props) Allocator.Error!*align(max_align) Header {
            const self = try gpa.create(Self);
            self.* = .{ .header = .{ .retireFn = retire, .freeFn = free, .type_tag = type_tag.of(Self) }, .state = .{}, .props = props };
            return &self.header;
        }

        /// Runs the root's body as view 0. A window keeps a pointer to this
        /// function, which is how a frame starts without naming `V`.
        pub fn render(header: *align(max_align) Header, ui: *Ui) Allocator.Error!void {
            const self: *Self = @fieldParentPtr("header", header);
            try ui.run(V, &self.state, 0, self.props);
        }

        fn retire(header: *align(max_align) Header, io: Io) void {
            const self: *Self = @fieldParentPtr("header", header);
            deinitState(V, &self.state, io);
        }

        fn free(header: *align(max_align) Header, gpa: Allocator) void {
            const self: *Self = @fieldParentPtr("header", header);
            gpa.destroy(self);
        }
    };
}

fn deinitState(comptime V: type, state: *V, io: Io) void {
    if (@hasDecl(V, "deinit")) state.deinit(io);
}

/// Why a view has work to do in the next frame, and which results of the
/// last one still hold. The reasons are separate bits because a new width
/// from the parent lays a view out again without running its body.
pub const Dirty = bitpack struct(u8) {
    /// The body runs: an invalidation named this view or a descendant.
    render: bool = false,
    /// The tape changed since it was laid out.
    layout: bool = false,
    /// The rectangles changed since they were painted.
    paint: bool = false,
    /// `Record.content` is the size of the tape as it is now.
    has_content: bool = false,
    /// `Record.measured` is the size of the tape as it is now.
    has_measured: bool = false,
    /// The first element sizes with `grow` or `percent` along this axis, so
    /// the view takes its size from the space it is laid out in.
    takes_width: bool = false,
    takes_height: bool = false,
    /// The body runs in the event pass that is under way: the event is for
    /// this view or for one under it.
    event: bool = false,
};

/// What a body asked about the last time it ran to render. A change of one
/// of these on an element of the view runs the body again, and a view that
/// asked about none is left alone, which is how a look costs no app code.
///
/// It stays one byte, since a wider column moves the others of a view's
/// row and costs every frame instructions where it reads them. So the
/// states of the whole window share a bit, which change too seldom for a
/// body that asked one to mind running for another.
pub const Watches = bitpack struct(u8) {
    /// It called `Ui.isHovered`.
    hover: bool = false,
    /// It called `Ui.isPressed`.
    press: bool = false,
    /// It called `Ui.isFocused`.
    focus: bool = false,
    /// It called `Ui.scrollOffset`.
    scroll: bool = false,
    /// It called `Ui.isDragging`.
    drag: bool = false,
    /// It called `Ui.wasFocused` or `Ui.wasBlurred`, so a move of the focus
    /// onto or off an element of the view runs the body in an event pass.
    focus_move: bool = false,
    /// It called `Ui.isWindowFocused`, `Ui.modifiers` or `Ui.preferences`,
    /// or read the window's state, title or displays through `windowing`,
    /// which share this bit, since each changes for the whole window and
    /// seldom, and a ninth bit would grow every view's watches.
    window: bool = false,
    /// It called `Ui.wasKeyReleased` or `Ui.releasedKey`, so the release of
    /// a key while an element of the view has the focus runs the body in an
    /// event pass.
    key_release: bool = false,

    /// Whether any state of `what` is watched.
    pub fn hasAny(watches: Watches, what: Watches) bool {
        return (@backingInt(watches) & @backingInt(what)) != 0;
    }

    /// The states of both.
    pub fn with(watches: Watches, what: Watches) Watches {
        return @fromBackingInt(@backingInt(watches) | @backingInt(what));
    }
};

/// The width and height a view was laid out in.
pub const Space = struct { width: f32 = 0, height: f32 = 0 };

/// What a window keeps for each mounted view, one row for each.
pub const Record = struct {
    header: *align(max_align) Header,
    /// What the last view destroyed in this row left of its instance, which
    /// the next view of the same type to take the row reuses. Only a row on
    /// the free list holds one.
    retired: ?*align(max_align) Header,
    /// The key of the slot that mounts this view.
    key: Tape.Key,
    /// The hash of the props the body last ran with.
    props_hash: u64,
    /// The view whose body mounts this one. The root is its own parent.
    parent: u32,
    /// The slot in the parent's tape.
    slot: u32,
    /// How many times the body has run.
    renders: u32,
    /// The parent's `renders` when it last mounted this view. A view whose
    /// number is behind was not mounted by the parent's last render.
    seen: u32,
    dirty: Dirty,
    watches: Watches,
    tape: Tape,
    /// The segment this view paints into.
    segment: u32,
    /// The views the last render mounted.
    children: std.ArrayList(u32),
    /// The space the tape was last laid out in, and the size that gave.
    space: Space,
    size: geometry.Size,
    /// The size the tape takes when nothing bounds it.
    content: geometry.Size,
    /// The size the tape takes in `measured_width` when nothing bounds its
    /// height.
    measured: geometry.Size,
    measured_width: f32,
};

/// A hash of `props` that changes when a view must run again.
///
/// Integers, enums, booleans and floats hash by value, and a float by its
/// bits. A pointer to one item hashes by address, so a write through it goes
/// unseen: a view that reads through a pointer takes a revision beside it. A
/// slice hashes by length and content, one level deep: a pointer or a slice
/// inside an element hashes by address.
///
/// Modelled on `std.hash.autoHashStrat` in std/hash/auto_hash.zig, whose
/// `.Deep` strategy has the same one level. It departs in two ways. A float
/// is allowed, by bits. The hash is a chain of one-shot `Wyhash.hash` calls
/// seeded with the hash so far, which costs less for a few small fields than
/// a streaming hasher does.
pub fn hashProps(props: anytype) u64 {
    return hashValue(0, props, .deep);
}

const Depth = enum { deep, shallow };

fn hashValue(seed: u64, value: anytype, comptime depth: Depth) u64 {
    const T = @TypeOf(value);
    if (comptime isPlain(T, depth)) return std.hash.Wyhash.hash(seed, std.mem.asBytes(&value));
    switch (@typeInfo(T)) {
        .void => return seed,
        .bool => return hashValue(seed, @intFromBool(value), depth),
        .int => |int| {
            // The bits past the value are undefined and stay out of the hash.
            const Padded = @Int(.unsigned, @sizeOf(T) * 8);
            return hashValue(seed, @as(Padded, @as(@Int(.unsigned, int.bits), @bitCast(value))), depth);
        },
        .float => |float| return hashValue(seed, @as(@Int(.unsigned, float.bits), @bitCast(value)), depth),
        .@"enum" => return hashValue(seed, @backingInt(value), depth),
        .pointer => |pointer| switch (pointer.size) {
            .one => return hashValue(seed, @intFromPtr(value), depth),
            .slice => {
                var hash = hashValue(seed, value.len, depth);
                if (depth == .shallow) return hashValue(hash, @intFromPtr(value.ptr), depth);
                if (comptime isPlain(pointer.child, .shallow)) return std.hash.Wyhash.hash(hash, std.mem.sliceAsBytes(value));
                for (value) |element| hash = hashValue(hash, element, .shallow);
                return hash;
            },
            .many, .c => @compileError("props cannot hold " ++ @typeName(T) ++ ", whose length zui cannot know"),
        },
        .optional => {
            const payload = value orelse return hashValue(seed, false, depth);
            return hashValue(hashValue(seed, true, depth), payload, depth);
        },
        .array => {
            var hash = seed;
            for (value) |element| hash = hashValue(hash, element, depth);
            return hash;
        },
        .@"struct" => |info| {
            var hash = seed;
            inline for (info.field_names) |name| hash = hashValue(hash, @field(value, name), depth);
            return hash;
        },
        .@"union" => |info| {
            if (info.tag_type == null) @compileError("props cannot hold the untagged union " ++ @typeName(T));
            const hash = hashValue(seed, std.meta.activeTag(value), depth);
            switch (value) {
                inline else => |payload| return hashValue(hash, payload, depth),
            }
        },
        else => @compileError("props cannot hold " ++ @typeName(T)),
    }
}

/// Whether hashing the bytes of a `T` is hashing its value: every bit
/// pattern is a different value, and nothing in it is followed.
fn isPlain(comptime T: type, comptime depth: Depth) bool {
    return switch (@typeInfo(T)) {
        .int, .@"enum" => std.meta.hasUniqueRepresentation(T),
        .float => |float| float.bits == @sizeOf(T) * 8,
        .pointer => |pointer| switch (pointer.size) {
            .one => true,
            .slice => depth == .shallow,
            .many, .c => false,
        },
        .array => |array| isPlain(array.child, depth),
        .@"struct" => |info| {
            if (info.layout == .@"bitpack") return std.meta.hasUniqueRepresentation(T);
            var bytes: usize = 0;
            for (info.field_types, info.field_attrs) |Field, attrs| {
                if (attrs.@"comptime") continue;
                if (!isPlain(Field, depth)) return false;
                bytes += @sizeOf(Field);
            }
            // Equal sums leave no room for padding.
            return bytes == @sizeOf(T);
        },
        else => false,
    };
}

test hashProps {
    const Item = struct { id: u32, title: []const u8 };
    const Props = struct { list: *const u32, item: Item, samples: []const f32, scale: ?f32, done: bool };

    const list: u32 = 0;
    var title: [4]u8 = "milk".*;
    const samples: [2]f32 = .{ 1, 2 };
    const props: Props = .{ .list = &list, .item = .{ .id = 1, .title = &title }, .samples = &samples, .scale = null, .done = false };
    const hash = hashProps(props);
    try std.testing.expectEqual(hash, hashProps(props));

    var changed = props;
    changed.item.id = 2;
    try std.testing.expect(hashProps(changed) != hash);

    changed = props;
    changed.scale = 0;
    try std.testing.expect(hashProps(changed) != hash);

    changed = props;
    changed.done = true;
    try std.testing.expect(hashProps(changed) != hash);

    const other_samples: [2]f32 = .{ 1, 3 };
    changed = props;
    changed.samples = &other_samples;
    try std.testing.expect(hashProps(changed) != hash);

    // The same content at another address is the same props.
    const copied_samples: [2]f32 = samples;
    changed = props;
    changed.samples = &copied_samples;
    try std.testing.expectEqual(hash, hashProps(changed));

    // A byte slice is followed where it stands, so its content counts.
    title[0] = 's';
    try std.testing.expect(hashProps(props) != hash);
}

test "a slice of structs hashes a slice inside each by address, not by content" {
    const Item = struct { id: u32, title: []const u8 };
    var title: [4]u8 = "milk".*;
    const items: [1]Item = .{.{ .id = 1, .title = &title }};
    const props: struct { items: []const Item } = .{ .items = &items };
    const hash = hashProps(props);
    title[0] = 's';
    try std.testing.expectEqual(hash, hashProps(props));
}

test "negative zero and zero are different props, and a float in a struct with padding hashes" {
    const Props = struct { x: f32, flag: bool };
    try std.testing.expect(hashProps(Props{ .x = 0.0, .flag = true }) != hashProps(Props{ .x = -0.0, .flag = true }));
    try std.testing.expectEqual(hashProps(Props{ .x = 1.5, .flag = true }), hashProps(Props{ .x = 1.5, .flag = true }));
}

test "a tagged union hashes its tag and its payload" {
    const Choice = union(enum) { none, count: u32, ratio: f32 };
    try std.testing.expect(hashProps(Choice{ .count = 1 }) != hashProps(Choice{ .count = 2 }));
    try std.testing.expect(hashProps(Choice{ .count = 0 }) != hashProps(Choice{ .ratio = 0 }));
    try std.testing.expectEqual(hashProps(Choice.none), hashProps(Choice.none));
}

test "a view is destroyed through its header, which runs its deinit" {
    const Counted = struct {
        dropped: ?*u32 = null,

        pub fn deinit(self: *@This(), _: Io) void {
            if (self.dropped) |dropped| dropped.* += 1;
        }
    };
    const Plain = struct {
        wide: u128 = 0,
    };

    const gpa = std.testing.allocator;
    var dropped: u32 = 0;
    const counted = try Instance(Counted).create(gpa);
    Instance(Counted).stateOf(counted).dropped = &dropped;
    const plain = try Instance(Plain).create(gpa);

    try std.testing.expect(Instance(Counted).owns(counted));
    try std.testing.expect(!Instance(Plain).owns(counted));
    try std.testing.expect(Instance(Plain).owns(plain));

    counted.destroy(gpa, std.testing.io);
    plain.destroy(gpa, std.testing.io);
    try std.testing.expectEqual(1, dropped);
}

test "a retired view's memory serves the next view of its type, which starts from the defaults" {
    const Counter = struct {
        count: u32 = 0,
        dropped: ?*u32 = null,

        pub fn deinit(self: *@This(), _: Io) void {
            if (self.dropped) |dropped| dropped.* += 1;
        }
    };

    const gpa = std.testing.allocator;
    var dropped: u32 = 0;
    const header = try Instance(Counter).create(gpa);
    Instance(Counter).stateOf(header).* = .{ .count = 5, .dropped = &dropped };
    header.retire(std.testing.io);
    try std.testing.expectEqual(1, dropped);

    Instance(Counter).reuse(header);
    try std.testing.expectEqual(Counter{}, Instance(Counter).stateOf(header).*);
    header.retire(std.testing.io);
    header.free(gpa);
    try std.testing.expectEqual(1, dropped);
}

test "a header names its view type where a release build folds the types' functions into one" {
    // Two view types of one size with no `deinit`, and two that keep no
    // state: a release build folds the `free` of each pair into one
    // function, which is how `owns` once took each view for the other.
    const Count = struct { count: u32 = 0 };
    const Ratio = struct { ratio: f32 = 0 };
    const Bare = struct {};
    const Blank = struct {};

    const gpa = std.testing.allocator;
    const io = std.testing.io;
    const count = try Instance(Count).create(gpa);
    defer count.destroy(gpa, io);
    const ratio = try Instance(Ratio).create(gpa);
    defer ratio.destroy(gpa, io);
    const bare = try Instance(Bare).create(gpa);
    defer bare.destroy(gpa, io);
    const blank = try Instance(Blank).create(gpa);
    defer blank.destroy(gpa, io);

    try std.testing.expect(Instance(Count).owns(count) and !Instance(Ratio).owns(count));
    try std.testing.expect(Instance(Ratio).owns(ratio) and !Instance(Count).owns(ratio));
    try std.testing.expect(Instance(Bare).owns(bare) and !Instance(Blank).owns(bare));
    try std.testing.expect(Instance(Blank).owns(blank) and !Instance(Bare).owns(blank));
}
