//! A keymap read at run time from JSON, in the shape of gpui's: a list of
//! sections, each with where its bindings apply and its bindings by their
//! keystrokes.
//!
//!     [
//!       { "bindings": { "ctrl+shift+p": "palette.open" } },
//!       { "context": "editor && mode == full",
//!         "bindings": {
//!           "ctrl+k ctrl+c": "editor.comment",
//!           "ctrl+g": ["editor.go_to_line", { "line": 1 }],
//!           "space": null
//!         } }
//!     ]
//!
//! Keystrokes and contexts are written as `input.keymap` writes them. An
//! action is the name of one the window knows, or a list of its name and
//! its data, which `std.json` reads into the action's type. `null` is
//! `Action.none`. A name no known action has, a field its type lacks, a bad
//! keystroke and a bad predicate fail with their place in the text, which
//! the `std.json.Diagnostics` a caller hands over holds.
//!
//! Modelled on `std.json.Parsed` in std/json/static.zig: the bindings live
//! in an arena that `deinit` frees.

const Keymap = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const json = std.json;
const input = @import("../input.zig");
const keystroke = @import("keystroke.zig");
const Tape = @import("../Tape.zig");
const Context = @import("Context.zig");
const predicate = @import("predicate.zig");

arena: *std.heap.ArenaAllocator,
bindings: []input.Binding,

pub const ParseError = input.Known.DataError || error{
    /// No action the window knows has the name.
    UnknownAction,
    /// The action carries no data, or carries data that has to be given.
    BadData,
    /// The text of a keystroke is wrong, or names more than
    /// `input.max_keystrokes`.
    BadKeystroke,
    /// The text of a context or a predicate is wrong.
    BadContext,
};

pub fn deinit(keymap: *Keymap) void {
    const gpa = keymap.arena.child_allocator;
    keymap.arena.deinit();
    gpa.destroy(keymap.arena);
    keymap.* = undefined;
}

/// Reads the keymap in `source`, whose actions are those of `known`. On an
/// error, `diagnostics` says where.
pub fn parse(gpa: Allocator, source: []const u8, known: []const input.Known, diagnostics: ?*json.Diagnostics) ParseError!Keymap {
    var keymap: Keymap = .{ .arena = try gpa.create(std.heap.ArenaAllocator), .bindings = &.{} };
    keymap.arena.* = .init(gpa);
    errdefer keymap.deinit();
    var scanner: json.Scanner = .initCompleteInput(gpa, source);
    defer scanner.deinit();
    if (diagnostics) |found| scanner.enableDiagnostics(found);
    errdefer scanner.saveDiagnostics();

    var reader: Reader = .{ .arena = keymap.arena.allocator(), .scanner = &scanner, .known = known };
    try reader.expect(.array_begin);
    while (true) switch (try scanner.next()) {
        .array_end => break,
        .object_begin => try reader.section(),
        else => return error.UnexpectedToken,
    };
    try reader.expect(.end_of_document);
    keymap.bindings = reader.bindings.items;
    return keymap;
}

const Reader = struct {
    arena: Allocator,
    scanner: *json.Scanner,
    known: []const input.Known,
    bindings: std.ArrayList(input.Binding) = .empty,

    fn expect(reader: *Reader, comptime tag: std.meta.Tag(json.Token)) ParseError!void {
        if (try reader.scanner.next() != tag) return error.UnexpectedToken;
    }

    fn string(reader: *Reader) ParseError![]const u8 {
        return switch (try reader.scanner.nextAlloc(reader.arena, .alloc_if_needed)) {
            .string, .allocated_string => |text| text,
            else => error.UnexpectedToken,
        };
    }

    fn fail(reader: *Reader, comptime format: []const u8, args: anytype) void {
        if (reader.scanner.diagnostics) |diagnostics| diagnostics.setMessageFmt(format, args);
    }

    /// One object of the list, after its `{`.
    fn section(reader: *Reader) ParseError!void {
        const first = reader.bindings.items.len;
        var context: Tape.Id = .none;
        var when: []const predicate.Op = &.{};
        while (true) {
            const field = switch (try reader.scanner.nextAlloc(reader.arena, .alloc_if_needed)) {
                .object_end => break,
                .string, .allocated_string => |text| text,
                else => return error.UnexpectedToken,
            };
            if (std.mem.eql(u8, field, "context")) {
                const text = try reader.string();
                if (Context.isName(text)) {
                    context = Context.nameId(text);
                } else {
                    const buffer = try reader.arena.alloc(predicate.Op, predicate.capacity);
                    when = switch (predicate.parse(text, buffer)) {
                        .ops => |ops| ops,
                        .failure => |failure| {
                            reader.fail("bad predicate '{s}': {t} at byte {d}", .{ text, failure, switch (failure) {
                                inline else => |at| at,
                            } });
                            return error.BadContext;
                        },
                    };
                }
            } else if (std.mem.eql(u8, field, "bindings")) {
                try reader.expect(.object_begin);
                while (true) {
                    const keys = switch (try reader.scanner.nextAlloc(reader.arena, .alloc_if_needed)) {
                        .object_end => break,
                        .string, .allocated_string => |text| text,
                        else => return error.UnexpectedToken,
                    };
                    var binding = try reader.keystrokes(keys);
                    try reader.action(&binding);
                    try reader.bindings.append(reader.arena, binding);
                }
            } else {
                reader.fail("unknown field '{s}' of a section: a section has \"context\" and \"bindings\"", .{field});
                return error.UnknownField;
            }
        }
        for (reader.bindings.items[first..]) |*binding| {
            binding.context = context;
            binding.when = when;
        }
    }

    /// A binding of the keystrokes `text` names, with no action yet.
    fn keystrokes(reader: *Reader, text: []const u8) ParseError!input.Binding {
        var binding: input.Binding = .{ .keystroke = undefined, .action = .none };
        var count: usize = 0;
        var words = std.mem.tokenizeScalar(u8, text, ' ');
        while (words.next()) |word| : (count += 1) {
            if (count == input.max_keystrokes) {
                reader.fail("more than {d} keystrokes in '{s}'", .{ input.max_keystrokes, text });
                return error.BadKeystroke;
            }
            const parsed = switch (keystroke.parse(word)) {
                .keystroke => |parsed| parsed,
                .failure => |failure| {
                    reader.fail("{t} '{s}' in '{s}'", .{ failure, switch (failure) {
                        inline else => |part| part,
                    }, text });
                    return error.BadKeystroke;
                },
            };
            if (count == 0) binding.keystroke = parsed else binding.then.keystrokes[count - 1] = parsed;
        }
        if (count == 0) {
            reader.fail("no keystroke in '{s}'", .{text});
            return error.BadKeystroke;
        }
        binding.then.len = @intCast(count - 1);
        return binding;
    }

    /// The action of a binding: a name, a list of a name and data, or null.
    fn action(reader: *Reader, binding: *input.Binding) ParseError!void {
        switch (try reader.scanner.nextAlloc(reader.arena, .alloc_if_needed)) {
            .null => binding.action = .none,
            .string, .allocated_string => |name| {
                const found = try reader.find(name);
                binding.action = found.action;
                binding.data = found.default_data orelse {
                    reader.fail("action '{s}' needs its data: write [\"{s}\", {{ ... }}]", .{ name, name });
                    return error.BadData;
                };
            },
            .array_begin => {
                const name = try reader.string();
                const found = try reader.find(name);
                const parse_data = found.parseDataFn orelse {
                    reader.fail("action '{s}' carries no data", .{name});
                    return error.BadData;
                };
                binding.action = found.action;
                binding.data = try parse_data(reader.arena, reader.scanner);
                try reader.expect(.array_end);
            },
            else => return error.UnexpectedToken,
        }
    }

    fn find(reader: *Reader, name: []const u8) ParseError!*const input.Known {
        for (reader.known) |*known| if (std.mem.eql(u8, known.name, name)) return known;
        reader.fail("no action the window knows is named '{s}'", .{name});
        return error.UnknownAction;
    }
};

const testing = std.testing;

const GoToLine = struct {
    pub const action_name = "test.go_to_line";
    line: u32 = 1,
    select: bool = false,
};

const Insert = struct {
    pub const action_name = "test.insert";
    text: []const u8,
};

const test_known = input.actions.known ++ input.Known.list(.{ GoToLine, Insert, "test.comment" });

test "a keymap from JSON builds actions by name with their data" {
    const source =
        \\[
        \\  { "bindings": { "ctrl+k ctrl+c": "test.comment", "ctrl+g": "test.go_to_line" } },
        \\  { "context": "editor && mode == full",
        \\    "bindings": {
        \\      "ctrl+shift+g": ["test.go_to_line", { "line": 12, "select": true }],
        \\      "ctrl+i": ["test.insert", { "text": "héllo" }],
        \\      "space": null
        \\    } },
        \\  { "context": "zui.field", "bindings": { "ctrl+c": "zui.copy" } }
        \\]
    ;
    var keymap: Keymap = try .parse(testing.allocator, source, &test_known, null);
    defer keymap.deinit();
    const bindings = keymap.bindings;
    try testing.expectEqual(6, bindings.len);

    try testing.expectEqual(input.Action.named("test.comment"), bindings[0].action);
    try testing.expectEqual(2, bindings[0].len());
    try testing.expectEqual(input.Keystroke{ .key = .char('c'), .mods = .{ .ctrl = true } }, bindings[0].at(1));
    try testing.expectEqual(Tape.Id.none, bindings[0].context);

    // A name alone gives the type's default data.
    try testing.expectEqual(input.Action.of(GoToLine), bindings[1].action);
    try testing.expectEqual(GoToLine{}, std.mem.bytesToValue(GoToLine, bindings[1].data));

    try testing.expectEqual(GoToLine{ .line = 12, .select = true }, std.mem.bytesToValue(GoToLine, bindings[2].data));
    try testing.expect(bindings[2].when.len != 0);
    try testing.expectEqualStrings("héllo", std.mem.bytesToValue(Insert, bindings[3].data).text);
    try testing.expectEqual(input.Action.none, bindings[4].action);
    try testing.expectEqual(Tape.Id.named("zui.field"), bindings[5].context);
    try testing.expectEqual(0, bindings[5].when.len);
}

fn expectFailure(expected: ParseError, line: u64, column: u64, message: []const u8, source: []const u8) !void {
    var diagnostics: json.Diagnostics = .{};
    try testing.expectError(expected, Keymap.parse(testing.allocator, source, &test_known, &diagnostics));
    try testing.expectEqual(line, diagnostics.getLine());
    try testing.expectEqual(column, diagnostics.getColumn());
    try testing.expect(std.mem.find(u8, diagnostics.message, message) != null);
}

test "a bad name or field fails with its place in the file" {
    try expectFailure(error.UnknownAction, 3, 36, "named 'test.comet'",
        \\[
        \\  { "bindings": {
        \\      "ctrl+k ctrl+c": "test.comet"
        \\  } }
        \\]
    );
    try expectFailure(error.UnknownField, 2, 58, "unknown field. found: lines",
        \\[
        \\  { "bindings": { "ctrl+g": ["test.go_to_line", { "lines": 3 }] } }
        \\]
    );
    try expectFailure(error.BadKeystroke, 1, 26, "unknown_modifier 'ctl'",
        \\[ { "bindings": { "ctl+g": "test.comment" } } ]
    );
    try expectFailure(error.BadContext, 1, 27, "bad predicate",
        \\[ { "context": "editor &&", "bindings": {} } ]
    );
    try expectFailure(error.BadData, 1, 42, "needs its data",
        \\[ { "bindings": { "ctrl+i": "test.insert" } } ]
    );
}
