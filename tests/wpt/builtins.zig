//! The functions that JavaScript has of its own, for the values of a test's
//! scripts: those of lists, texts and numbers, and what `Array`, `Object`,
//! `Number` and `Math` hold (ECMAScript §19 to §23). `Script.zig` runs the
//! statements that call them. One that is not here leaves the page unread, and
//! so does a place in a text that is not ASCII, whose bytes are not its code
//! units.

const std = @import("std");
const Script = @import("Script.zig");
const members = @import("members.zig");
const Error = Script.Error;
const Value = Script.Value;
const argumentAt = Script.argumentAt;

/// What a list has, by its name with words apart.
const OfList = enum {
    concat,
    entries,
    every,
    fill,
    filter,
    find,
    find_index,
    flat,
    flat_map,
    for_each,
    includes,
    index_of,
    item,
    join,
    keys,
    map,
    pop,
    push,
    reduce,
    reverse,
    shift,
    slice,
    some,
    sort,
    unshift,
    values,
};

const OfText = enum {
    char_at,
    concat,
    ends_with,
    includes,
    index_of,
    pad_end,
    pad_start,
    repeat,
    replace,
    replace_all,
    slice,
    split,
    starts_with,
    substring,
    to_lower_case,
    to_string,
    to_upper_case,
    trim,
    trim_end,
    trim_start,
};

const OfNumber = enum { to_fixed, to_string };

const OfArrays = enum { from, is_array, of };

const OfObjects = enum { assign, entries, from_entries, keys, values };

const OfNumbers = enum { is_finite, is_integer, is_nan, parse_float, parse_int };

const OfMath = enum { abs, acos, asin, atan, atan2, cbrt, ceil, cos, exp, floor, hypot, log, log10, log2, max, min, pow, round, sign, sin, sqrt, tan, trunc };

const constants = std.StaticStringMap(f64).initComptime(.{
    .{ "E", std.math.e },
    .{ "LN10", std.math.ln10 },
    .{ "LN2", std.math.ln2 },
    .{ "PI", std.math.pi },
    .{ "SQRT1_2", std.math.sqrt1_2 },
    .{ "SQRT2", std.math.sqrt2 },
});

const limits = std.StaticStringMap(f64).initComptime(.{
    .{ "EPSILON", std.math.floatEps(f64) },
    .{ "MAX_SAFE_INTEGER", (1 << 53) - 1 },
    .{ "MAX_VALUE", std.math.floatMax(f64) },
    .{ "MIN_SAFE_INTEGER", 1 - (1 << 53) },
    .{ "NEGATIVE_INFINITY", -std.math.inf(f64) },
    .{ "POSITIVE_INFINITY", std.math.inf(f64) },
});

const of_list = members.mapOf(OfList);
const of_text = members.mapOf(OfText);
const of_number = members.mapOf(OfNumber);
const of_arrays = members.mapOf(OfArrays);
const of_objects = members.mapOf(OfObjects);
const of_numbers = members.mapOf(OfNumbers);
const of_math = members.mapOf(OfMath);

/// Whether something here has a member `name`.
pub fn isKnown(name: []const u8) bool {
    inline for (.{ of_list, of_text, of_number, of_arrays, of_objects, of_numbers, of_math, constants, limits }) |map| if (map.has(name)) return true;
    // The last two are of an error.
    return for ([_][]const u8{ "length", "message", "name" }) |known| {
        if (std.mem.eql(u8, name, known)) break true;
    } else false;
}

/// Reads member `name` of `object`, or returns null where it has none.
pub fn get(script: *Script, object: Value, name: []const u8) Error!?Value {
    const is_length = std.mem.eql(u8, name, "length");
    switch (object) {
        .array => |array| if (is_length) return numberValue(array.items.len),
        .string => |text| if (is_length) {
            try expectAscii(script, text);
            return numberValue(text.len);
        },
        .math => if (constants.get(name)) |number| return .{ .number = number },
        .numbers => if (limits.get(name)) |number| return .{ .number = number },
        else => {},
    }
    return null;
}

/// Calls member `name` of `object`, or returns null where it has none.
pub fn call(script: *Script, object: Value, name: []const u8, arguments: []const Value) Error!?Value {
    const first = argumentAt(arguments, 0);
    switch (object) {
        .array, .nodes => return try callList(script, object, of_list.get(name) orelse return null, arguments),
        .string => |text| return try callText(script, text, of_text.get(name) orelse return null, arguments),
        .number => |number| switch (of_number.get(name) orelse return null) {
            .to_fixed => return .{ .string = try fixed(script, number, try countOf(script, first)) },
            .to_string => return if (first == .undefined) .{ .string = try script.textOf(object) } else script.fail("toString of a base", .{}),
        },
        .arrays => switch (of_arrays.get(name) orelse return null) {
            .from => return try arrayFrom(script, first, argumentAt(arguments, 1)),
            .is_array => return if (first.isUnknown()) script.fail("isArray of a layout", .{}) else .{ .boolean = first == .array },
            .of => return .{ .array = try script.makeArray(arguments) },
        },
        .objects => return try callObjects(script, of_objects.get(name) orelse return null, arguments),
        .numbers => switch (of_numbers.get(name) orelse return null) {
            .parse_float, .parse_int => |function| {
                if (first.isUnknown()) return .unknown;
                return .{ .number = try parse(script, function == .parse_int, arguments) };
            },
            .is_finite, .is_integer, .is_nan => |function| {
                if (first.isUnknown()) return .unknown;
                const number = if (first == .number) first.number else return .{ .boolean = false };
                return .{ .boolean = switch (function) {
                    .is_nan => std.math.isNan(number),
                    .is_finite => std.math.isFinite(number),
                    else => std.math.isFinite(number) and @trunc(number) == number,
                } };
            },
        },
        .math => return try calculate(script, of_math.get(name) orelse return null, arguments),
        else => return null,
    }
}

fn numberValue(count: usize) Value {
    return .{ .number = @floatFromInt(count) };
}

fn expectAscii(script: *Script, text: []const u8) Error!void {
    for (text) |c| if (!std.ascii.isAscii(c)) return script.fail("a place in a text", .{});
}

/// `value` as a count, which is no less than 0 and whole.
fn countOf(script: *Script, value: Value) Error!usize {
    if (value == .undefined) return 0;
    const number = try script.numberOf(value);
    if (!(number >= 0 and number <= 1e6) or @trunc(number) != number) return script.fail("a count of {d}", .{number});
    return @intFromFloat(number);
}

/// The place that `value` names in what is `len` long, from its end where it
/// is less than 0, or `otherwise` for `undefined`.
fn placeOf(script: *Script, value: Value, len: usize, otherwise: usize) Error!usize {
    if (value == .undefined) return otherwise;
    const number = @trunc(try script.numberOf(value));
    const end: f64 = @floatFromInt(len);
    if (std.math.isNan(number)) return 0;
    return @intFromFloat(std.math.clamp(if (number < 0) end + number else number, 0, end));
}

// Lists.

fn callList(script: *Script, list: Value, member: OfList, arguments: []const Value) Error!Value {
    const first = argumentAt(arguments, 0);
    switch (member) {
        .for_each, .map, .filter, .some, .every, .find, .find_index, .flat_map => return each(script, list, member, first),
        .item => if (list == .nodes) {
            const found = try script.getAt(list, first);
            return if (found == .undefined) .null else found;
        },
        else => {},
    }
    const array = if (list == .array) list.array else return script.fail("{t}.{t}", .{ list, member });
    const items = array.items;
    switch (member) {
        .concat => {
            const joined = try script.makeArray(items);
            for (arguments) |argument| if (argument == .array) try joined.appendSlice(script.arena, argument.array.items) else try joined.append(script.arena, argument);
            return .{ .array = joined };
        },
        .push => {
            try array.appendSlice(script.arena, arguments);
            return numberValue(array.items.len);
        },
        .unshift => {
            try array.insertSlice(script.arena, 0, arguments);
            return numberValue(array.items.len);
        },
        .pop => return array.pop() orelse .undefined,
        .shift => return if (items.len == 0) .undefined else array.orderedRemove(0),
        .slice => {
            const start = try placeOf(script, first, items.len, 0);
            const end = try placeOf(script, argumentAt(arguments, 1), items.len, items.len);
            return .{ .array = try script.makeArray(items[start..@max(start, end)]) };
        },
        .reverse => std.mem.reverse(Value, items),
        .fill => {
            if (arguments.len != 1) return script.fail("fill of a part", .{});
            @memset(items, first);
        },
        .sort => try sort(script, items, first),
        .join => {
            for (items) |item| if (item.isUnknown()) return .unknown;
            return .{ .string = try join(script, items, if (first == .undefined) "," else try script.textOf(first)) };
        },
        .includes, .index_of => {
            if (arguments.len != 1) return script.fail("{t} from a place", .{member});
            for (items, 0..) |item, i| if (try script.isSame(item, first, true)) return if (member == .includes) .{ .boolean = true } else numberValue(i);
            return if (member == .includes) .{ .boolean = false } else .{ .number = -1 };
        },
        .reduce => {
            const has_start = arguments.len > 1;
            if (!has_start and items.len == 0) return script.fail("reduce of nothing", .{});
            var value = if (has_start) arguments[1] else items[0];
            for (@intFromBool(!has_start)..items.len) |i| {
                value = try script.callValue(first, &.{ value, argumentAt(array.items, i), numberValue(i), list });
                try script.checkOrder();
            }
            return value;
        },
        .flat => {
            if (arguments.len != 0) return script.fail("flat of a depth", .{});
            const joined = try script.makeArray(&.{});
            for (items) |item| if (item == .array) try joined.appendSlice(script.arena, item.array.items) else try joined.append(script.arena, item);
            return .{ .array = joined };
        },
        .entries, .keys, .values => {
            // A loop reads them as they are, and nothing here changes a list
            // while one does.
            const made = try script.makeArray(&.{});
            for (items, 0..) |item, i| try made.append(script.arena, switch (member) {
                .entries => .{ .array = try script.makeArray(&.{ numberValue(i), item }) },
                .keys => numberValue(i),
                else => item,
            });
            return .{ .array = made };
        },
        .for_each, .map, .filter, .some, .every, .find, .find_index, .flat_map, .item => return script.fail("{t}.{t}", .{ list, member }),
    }
    return list;
}

/// The texts of `items` with `between` between them (ECMAScript §23.1.3.18).
pub fn join(script: *Script, items: []const Value, between: []const u8) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (items, 0..) |item, i| {
        if (i != 0) try out.appendSlice(script.arena, between);
        if (item != .undefined and item != .null) try out.appendSlice(script.arena, try script.textOf(item));
    }
    return out.items;
}

/// Calls `callee` with each item of `list` as it is then, and gives what
/// `member` makes of what it returns. A list has as many as when it starts
/// (ECMAScript §23.1.3.15), and nodes as many as they are then.
fn each(script: *Script, list: Value, member: OfList, callee: Value) Error!Value {
    try script.expectFunction(callee);
    if (list == .nodes and member != .for_each) return script.fail("nodes.{t}", .{member});
    const made = try script.makeArray(&.{});
    const end = if (list == .array) list.array.items.len else std.math.maxInt(usize);
    var i: usize = 0;
    while (i < end) : (i += 1) {
        const item = try script.itemAt(list, i) orelse break;
        const value = try script.callValue(callee, &.{ item, numberValue(i), list });
        try script.checkOrder();
        switch (member) {
            .for_each => {},
            .map => try made.append(script.arena, value),
            .flat_map => if (value == .array) try made.appendSlice(script.arena, value.array.items) else try made.append(script.arena, value),
            .filter => if (try script.isTrue(value)) try made.append(script.arena, item),
            .some => if (try script.isTrue(value)) return .{ .boolean = true },
            .every => if (!try script.isTrue(value)) return .{ .boolean = false },
            .find => if (try script.isTrue(value)) return item,
            .find_index => if (try script.isTrue(value)) return numberValue(i),
            else => unreachable, // `callList` hands on no other.
        }
    }
    return switch (member) {
        .map, .flat_map, .filter => .{ .array = made },
        .some => .{ .boolean = false },
        .every => .{ .boolean = true },
        .find_index => .{ .number = -1 },
        else => .undefined,
    };
}

/// Sorts `items` as `comparison` orders them, or as the texts they are. Stable,
/// as `std.sort.insertion`, which takes no order that can fail.
fn sort(script: *Script, items: []Value, comparison: Value) Error!void {
    for (items) |item| if (item == .undefined) return script.fail("a list with undefined in order", .{});
    for (1..@max(items.len, 1)) |i| {
        var at = i;
        while (at > 0 and try isBefore(script, items[at], items[at - 1], comparison)) : (at -= 1) std.mem.swap(Value, &items[at], &items[at - 1]);
    }
}

fn isBefore(script: *Script, a: Value, b: Value, comparison: Value) Error!bool {
    if (comparison != .undefined) {
        const order = try script.callValue(comparison, &.{ a, b });
        // Two answers alone leave the order to the browser.
        return if (order == .number) order.number < 0 else script.fail("an order of {t}", .{order});
    }
    const texts = [2][]const u8{ try script.textOf(a), try script.textOf(b) };
    for (texts) |text| try expectAscii(script, text);
    return std.mem.order(u8, texts[0], texts[1]) == .lt;
}

/// The list that `Array.from` makes of `value`, each item what `callee` makes
/// of it.
fn arrayFrom(script: *Script, value: Value, callee: Value) Error!Value {
    const made = try script.makeArray(&.{});
    switch (value) {
        .array => |array| try made.appendSlice(script.arena, array.items),
        .nodes => |nodes| for (try nodes.list(script)) |node| try made.append(script.arena, .{ .node = node }),
        .string => |text| {
            var it = (std.unicode.Utf8View.init(text) catch return script.fail("a text of no UTF-8", .{})).iterator();
            while (it.nextCodepointSlice()) |character| try made.append(script.arena, .{ .string = character });
        },
        // One that says no more than how long it is.
        .object => |object| if (object.count() == 1 and object.contains("length")) {
            try made.appendNTimes(script.arena, .undefined, try countOf(script, object.get("length").?));
        } else return script.fail("Array.from of an object", .{}),
        else => return script.fail("Array.from({t})", .{value}),
    }
    return if (callee == .undefined) .{ .array = made } else each(script, .{ .array = made }, .map, callee);
}

// Texts.

fn callText(script: *Script, text: []const u8, member: OfText, arguments: []const Value) Error!Value {
    const arena = script.arena;
    const first = argumentAt(arguments, 0);
    const second = argumentAt(arguments, 1);
    switch (member) {
        .to_string => return .{ .string = text },
        .trim, .trim_end, .trim_start => {
            const start = if (member == .trim_end) text else std.mem.trimStart(u8, text, &std.ascii.whitespace);
            const trimmed = if (member == .trim_start) start else std.mem.trimEnd(u8, start, &std.ascii.whitespace);
            // More than ASCII's may be white space.
            if (trimmed.len != 0) try expectAscii(script, &.{ trimmed[0], trimmed[trimmed.len - 1] });
            return .{ .string = trimmed };
        },
        .to_lower_case, .to_upper_case => {
            try expectAscii(script, text);
            return .{ .string = try if (member == .to_lower_case) std.ascii.allocLowerString(arena, text) else std.ascii.allocUpperString(arena, text) };
        },
        .concat => {
            var out: std.ArrayList(u8) = .empty;
            try out.appendSlice(arena, text);
            for (arguments) |argument| try out.appendSlice(arena, try script.textOf(argument));
            return .{ .string = out.items };
        },
        .includes, .starts_with, .ends_with, .index_of => {
            if (arguments.len != 1) return script.fail("{t} from a place", .{member});
            const needle = try script.textOf(first);
            switch (member) {
                .includes => return .{ .boolean = std.mem.find(u8, text, needle) != null },
                .starts_with => return .{ .boolean = std.mem.startsWith(u8, text, needle) },
                .ends_with => return .{ .boolean = std.mem.endsWith(u8, text, needle) },
                else => {
                    try expectAscii(script, text);
                    return if (std.mem.find(u8, text, needle)) |at| numberValue(at) else .{ .number = -1 };
                },
            }
        },
        .char_at, .slice, .substring => {
            try expectAscii(script, text);
            const given = [2]f64{ if (first == .undefined) 0 else try script.numberOf(first), if (second == .undefined) 0 else try script.numberOf(second) };
            if (member == .char_at) {
                const at = @trunc(given[0]);
                if (!(at >= 0 and at < @as(f64, @floatFromInt(text.len)))) return .{ .string = "" };
                return .{ .string = text[@intFromFloat(at)..][0..1] };
            }
            // `substring` takes a place before the text for its start, and two
            // places in either order.
            const is_slice = member == .slice;
            const start = if (is_slice or given[0] >= 0) try placeOf(script, first, text.len, 0) else 0;
            const end = if (is_slice or given[1] >= 0) try placeOf(script, second, text.len, text.len) else 0;
            if (is_slice) return .{ .string = text[start..@max(start, end)] };
            return .{ .string = text[@min(start, end)..@max(start, end)] };
        },
        .repeat => {
            const count = try countOf(script, first);
            if (count * text.len > 1 << 20) return script.fail("a text repeated {d} times", .{count});
            var out: std.ArrayList(u8) = .empty;
            for (0..count) |_| try out.appendSlice(arena, text);
            return .{ .string = out.items };
        },
        .pad_start, .pad_end => {
            const filler = if (second == .undefined) " " else try script.textOf(second);
            for ([_][]const u8{ text, filler }) |part| try expectAscii(script, part);
            const len = try countOf(script, first);
            if (len <= text.len or filler.len == 0) return .{ .string = text };
            const padding = try arena.alloc(u8, len - text.len);
            for (padding, 0..) |*c, i| c.* = filler[i % filler.len];
            return .{ .string = try std.mem.concat(arena, u8, if (member == .pad_start) &.{ padding, text } else &.{ text, padding }) };
        },
        .split => {
            const parts = try script.makeArray(&.{});
            if (first == .undefined or second != .undefined) return script.fail("split into a count", .{});
            const separator = try script.textOf(first);
            if (separator.len == 0) {
                try expectAscii(script, text);
                for (0..text.len) |i| try parts.append(arena, .{ .string = text[i..][0..1] });
                return .{ .array = parts };
            }
            var it = std.mem.splitSequence(u8, text, separator);
            while (it.next()) |part| try parts.append(arena, .{ .string = part });
            return .{ .array = parts };
        },
        .replace, .replace_all => {
            const needle = try script.textOf(first);
            const with = try script.textOf(second);
            // A `$` in what takes its place may stand for a part of the text.
            if (needle.len == 0 or std.mem.findScalar(u8, with, '$') != null) return script.fail("replace with a pattern", .{});
            if (member == .replace_all) return .{ .string = try std.mem.replaceOwned(u8, arena, text, needle, with) };
            const at = std.mem.find(u8, text, needle) orelse return .{ .string = text };
            return .{ .string = try std.mem.concat(arena, u8, &.{ text[0..at], with, text[at + needle.len ..] }) };
        },
    }
}

// Objects.

fn callObjects(script: *Script, member: OfObjects, arguments: []const Value) Error!Value {
    const first = argumentAt(arguments, 0);
    switch (member) {
        .assign => {
            if (first != .object) return script.fail("Object.assign({t})", .{first});
            for (arguments[1..]) |argument| try script.spreadInto(first.object, argument);
            return first;
        },
        .from_entries => {
            const object = try script.makeObject();
            var i: usize = 0;
            while (try script.itemAt(first, i)) |entry| : (i += 1) {
                if (entry != .array or entry.array.items.len != 2) return script.fail("Object.fromEntries", .{});
                try object.put(script.arena, try script.textOf(entry.array.items[0]), entry.array.items[1]);
            }
            return .{ .object = object };
        },
        .entries, .keys, .values => {
            const names = try script.namesOf(first);
            if (member != .keys) for (names.items, 0..) |*item, i| {
                const name = item.*;
                const value = if (first == .array) argumentAt(first.array.items, i) else first.object.get(name.string).?;
                item.* = if (member == .values) value else .{ .array = try script.makeArray(&.{ name, value }) };
            };
            return .{ .array = names };
        },
    }
}

// Numbers.

/// `number` with `count` digits after its point (ECMAScript §21.1.3.3).
fn fixed(script: *Script, number: f64, count: usize) Error![]const u8 {
    if (!(@abs(number) < 1e15) or count > 20) return script.fail("toFixed of {d}", .{number});
    // Both factors have few enough digits for an `f128` to hold the product
    // whole, so that a half is one.
    var scale: f128 = 1;
    for (0..count) |_| scale *= 10;
    const scaled = @abs(@as(f128, number)) * scale;
    const floor = @floor(scaled);
    const digits: u128 = @as(u128, @intFromFloat(floor)) + @intFromBool(scaled - floor >= 0.5);
    const unit: u128 = @intFromFloat(scale);
    const sign = if (number < 0) "-" else "";
    if (count == 0) return script.arena.print("{s}{d}", .{ sign, digits });
    return script.arena.print("{s}{d}.{d:0>[3]}", .{ sign, digits / unit, digits % unit, count });
}

/// The number that a text starts with (ECMAScript §19.2.4, §19.2.5).
fn parse(script: *Script, is_whole: bool, arguments: []const Value) Error!f64 {
    const text = std.mem.trimStart(u8, try script.textOf(argumentAt(arguments, 0)), &std.ascii.whitespace);
    if (is_whole) {
        const base = argumentAt(arguments, 1);
        if (base != .undefined and !(base == .number and base.number == 10)) return script.fail("parseInt of a base", .{});
    }
    var at: usize = @intFromBool(text.len != 0 and (text[0] == '-' or text[0] == '+'));
    const start = at;
    if (std.mem.startsWith(u8, text[at..], "0x") or std.mem.startsWith(u8, text[at..], "0X")) if (is_whole) return script.fail("parseInt({s})", .{text});
    if (!is_whole and std.mem.startsWith(u8, text[at..], "Infinity")) return if (text[0] == '-') -std.math.inf(f64) else std.math.inf(f64);
    while (at < text.len and std.ascii.isDigit(text[at])) at += 1;
    var has_digit = at != start;
    if (!is_whole and at < text.len and text[at] == '.') {
        const point = at;
        at += 1;
        while (at < text.len and std.ascii.isDigit(text[at])) at += 1;
        if (has_digit or at - point > 1) has_digit = true else at = point;
    }
    if (!has_digit) return std.math.nan(f64);
    if (!is_whole and at < text.len and std.ascii.toLower(text[at]) == 'e') {
        var end = at + 1;
        if (end < text.len and (text[end] == '-' or text[end] == '+')) end += 1;
        const digits = end;
        while (end < text.len and std.ascii.isDigit(text[end])) end += 1;
        if (end != digits) at = end;
    }
    return std.fmt.parseFloat(f64, text[0..at]) catch unreachable; // Only digits, one point and one exponent.
}

fn calculate(script: *Script, member: OfMath, arguments: []const Value) Error!Value {
    const arity: ?usize = switch (member) {
        .max, .min, .hypot => null,
        .pow, .atan2 => 2,
        else => 1,
    };
    if (arity) |expected| if (arguments.len != expected) return script.fail("Math.{t} of {d}", .{ member, arguments.len });
    const given = try script.arena.alloc(f64, arguments.len);
    for (given, arguments) |*number, argument| {
        if (argument.isUnknown()) return .unknown;
        number.* = try script.numberOf(argument);
    }
    if (arity == null) {
        var value: f64 = switch (member) {
            .max => -std.math.inf(f64),
            .min => std.math.inf(f64),
            else => 0,
        };
        for (given) |number| {
            if (std.math.isNan(number)) return .{ .number = number };
            value = switch (member) {
                .max => @max(value, number),
                .min => @min(value, number),
                else => std.math.hypot(value, number),
            };
        }
        return .{ .number = value };
    }
    const x = given[0];
    return .{
        .number = switch (member) {
            .abs => @abs(x),
            .acos => std.math.acos(x),
            .asin => std.math.asin(x),
            .atan => std.math.atan(x),
            .atan2 => std.math.atan2(x, given[1]),
            .cbrt => std.math.cbrt(x),
            .ceil => @ceil(x),
            .cos => @cos(x),
            .exp => @exp(x),
            .floor => @floor(x),
            .log => @log(x),
            .log10 => @log10(x),
            .log2 => @log2(x),
            .pow => std.math.pow(f64, x, given[1]),
            // A half goes up, also below 0.
            .round => @floor(x) + @as(f64, if (x - @floor(x) >= 0.5) 1 else 0),
            .sign => std.math.sign(x),
            .sin => @sin(x),
            .sqrt => @sqrt(x),
            .tan => @tan(x),
            .trunc => @trunc(x),
            .max, .min, .hypot => unreachable,
        },
    };
}
