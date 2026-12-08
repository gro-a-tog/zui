//! A key context: the names and the values an element sets for the bindings
//! of a keymap, as gpui's `KeyContext` holds them. `editor mode=full` sets
//! the name `editor` and the value `full` for the key `mode`, which the
//! predicates `editor`, `mode == full` and `mode != vim` hold for.
//!
//! An element declares one with `Ui.keyContext`, which gives the id that
//! `style.Box.key_context` takes. A context of one name is that name's id,
//! `Tape.Id.named`, so it needs nothing kept. One of more is the hash of
//! what it sets, and the window keeps it by that id until it closes.
//!
//! A context is a set of ids kept sorted in a fixed array, as `std.ArrayList`
//! over a buffer from `initBuffer` keeps its items, so it allocates nothing.
//! `init` parses its text at compile time and fails to compile on a bad
//! name, as `input.keymap` does on a bad key.

const Context = @This();

const std = @import("std");
const Tape = @import("../Tape.zig");

/// What the context sets, sorted, each once: the id of each name and of
/// each `key=value`.
ids: [capacity]Tape.Id,
len: u8,

/// The most names and values one context sets.
pub const capacity = 16;

pub const empty: Context = .{ .ids = @splat(.none), .len = 0 };

/// The contexts of more than one name or value that a window was given, by
/// their id.
pub const Map = std.AutoHashMapUnmanaged(Tape.Id, Context);

/// Parses names and `key=value` pairs separated by spaces, at compile time:
/// `"editor mode=full"`. A name or a value is letters, digits, `_`, `-` and
/// `.`, and anything else fails to compile.
pub fn init(comptime text: []const u8) Context {
    return comptime parsed: {
        var context: Context = .empty;
        var words = std.mem.tokenizeScalar(u8, text, ' ');
        while (words.next()) |word| {
            if (std.mem.findScalar(u8, word, '=')) |equals| {
                const key = word[0..equals];
                const value = word[equals + 1 ..];
                if (!isName(key) or !isName(value)) @compileError("bad key context entry '" ++ word ++ "' in '" ++ text ++ "'");
                context.set(key, value);
            } else {
                if (!isName(word)) @compileError("bad key context name '" ++ word ++ "' in '" ++ text ++ "'");
                context.add(word);
            }
        }
        break :parsed context;
    };
}

/// Sets the name `name`. A context holds `capacity` names and values.
pub fn add(context: *Context, name: []const u8) void {
    context.insert(nameId(name));
}

/// Sets `value` for `key`, as `key=value` in the text of `init` does.
pub fn set(context: *Context, key: []const u8, value: []const u8) void {
    context.insert(valueId(key, value));
}

fn insert(context: *Context, entry: Tape.Id) void {
    const held = context.ids[0..context.len];
    var at: usize = 0;
    while (at < held.len and @backingInt(held[at]) < @backingInt(entry)) at += 1;
    if (at < held.len and held[at] == entry) return;
    std.debug.assert(context.len < capacity);
    var i: usize = context.len;
    while (i > at) : (i -= 1) context.ids[i] = context.ids[i - 1];
    context.ids[at] = entry;
    context.len += 1;
}

/// Whether the context sets the name or the `key=value` that `entry` is
/// the id of.
pub fn has(context: *const Context, entry: Tape.Id) bool {
    return std.mem.findScalar(Tape.Id, context.ids[0..context.len], entry) != null;
}

/// The id an element declares the context by. A context of one name or
/// value is the id of that name or value, and one of more is the hash of
/// them all.
pub fn id(context: *const Context) Tape.Id {
    return switch (context.len) {
        0 => .none,
        1 => context.ids[0],
        else => @fromBackingInt(std.hash.Wyhash.hash(4, std.mem.sliceAsBytes(context.ids[0..context.len])) | 1),
    };
}

/// The id of a name, at run time, which is what `Tape.Id.named` gives for
/// the same name at compile time.
pub fn nameId(name: []const u8) Tape.Id {
    return @fromBackingInt(std.hash.Wyhash.hash(0, name) | 1);
}

/// The id of `key=value`, which a name could never hold, so that no value
/// is taken for a name.
pub fn valueId(key: []const u8, value: []const u8) Tape.Id {
    var hasher: std.hash.Wyhash = .init(0);
    hasher.update(key);
    hasher.update("=");
    hasher.update(value);
    return @fromBackingInt(hasher.final() | 1);
}

/// Whether `text` may be a name or a value.
pub fn isName(text: []const u8) bool {
    if (text.len == 0) return false;
    for (text) |c| if (!isNameByte(c)) return false;
    return true;
}

pub fn isNameByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '-' or c == '.';
}

test "a name has the id that Tape.Id.named gives it" {
    try std.testing.expectEqual(Tape.Id.named("zui.field"), nameId("zui.field"));
    try std.testing.expectEqual(Tape.Id.named("mode=full"), valueId("mode", "full"));
    try std.testing.expectEqual(Tape.Id.named("menu"), Context.init("menu").id());
}

test "a context sets each name and value once, in any order" {
    const context: Context = .init("editor mode=full editor");
    try std.testing.expectEqual(2, context.len);
    try std.testing.expect(context.has(nameId("editor")));
    try std.testing.expect(context.has(valueId("mode", "full")));
    try std.testing.expect(!context.has(nameId("mode")));
    try std.testing.expect(!context.has(valueId("mode", "vim")));
    try std.testing.expectEqual(Context.init("mode=full editor").id(), context.id());
    try std.testing.expect(context.id() != nameId("editor"));

    var built: Context = .empty;
    built.set("mode", "full");
    built.add("editor");
    try std.testing.expectEqual(context.id(), built.id());
    try std.testing.expectEqual(Tape.Id.none, Context.empty.id());
}
