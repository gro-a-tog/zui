//! What makes an element a query container: `container-type` and
//! `container-name`, which `container` sets both of (css-conditional-5
//! §container-type). `contain` contains an element without making it a query
//! container (css-contain-3 §contain-property), and `both` merges the two.
//! Each `parse` function returns null for an invalid value.

const std = @import("std");
const Node = @import("Node.zig");
const parse_query = @import("parse.zig");
const Sheet = @import("../Sheet.zig");
const Tape = @import("../../Tape.zig");
const Contain = Tape.RareLayout.Contain;
const Container = @This();

kind: Kind = .normal,
/// Whether its type says `scroll-state`, so that a `scroll-state()` query
/// can ask it how it scrolls (css-conditional-5 §scroll-state-container).
is_scroll_state: bool = false,
/// The atoms of its names, as `parse.atom` makes them.
names: [max_names]u64 = @splat(0),
names_len: u8 = 0,

/// The most names one element keeps. A name past them is left out.
pub const max_names = 4;

pub const Kind = enum(u2) {
    normal,
    size,
    inline_size,

    /// Whether a container of this kind, whose lines `is_vertical` says run
    /// down, can answer a query along `axes`.
    pub fn covers(kind: Kind, axes: Node.Axes, is_vertical: bool) bool {
        return switch (kind) {
            .normal => axes == Node.Axes{},
            .inline_size => !axes.readsAcross(is_vertical),
            .size => true,
        };
    }

    /// What a container of this kind contains: its size along an axis or
    /// both and its style, in a formatting context of its own
    /// (css-conditional-5 §container-type).
    pub fn containment(kind: Kind) Contain {
        return switch (kind) {
            .normal => .none,
            .inline_size => .{ .size = .inline_size, .style = true, .context = true },
            .size => .{ .size = .size, .style = true, .context = true },
        };
    }
};

/// What `a` and `b` contain together, the more of the two for the size, since
/// `size` covers `inline-size`.
pub fn both(a: Contain, b: Contain) Contain {
    var result: Contain = @bitCast(@as(u16, @bitCast(a)) | @as(u16, @bitCast(b)));
    result.size = if (@backingInt(a.size) > @backingInt(b.size)) a.size else b.size;
    return result;
}

/// What a value of `contain` contains: nothing for `none`, everything for
/// `strict`, everything but the size for `content`, or one of `size` and
/// `inline-size` with any of `layout`, `style` and `paint`.
pub fn parseContain(sheet: *const Sheet, value: Sheet.Range) ?Contain {
    var words = Words{ .sheet = sheet, .at = value.start, .end = value.end };
    var contain: Contain = .none;
    var count: u32 = 0;
    while (words.next()) |word| : (count += 1) {
        const alone: ?Contain = for ([_]struct { []const u8, Contain }{
            .{ "none", .none },
            .{ "strict", .{ .size = .size, .layout = true, .paint = true, .style = true } },
            .{ "content", .{ .layout = true, .paint = true, .style = true } },
        }) |keyword| {
            if (std.ascii.eqlIgnoreCase(word, keyword[0])) break keyword[1];
        } else null;
        if (alone) |found| return if (count != 0 or words.next() != null or words.is_bad) null else found;
        if (std.ascii.eqlIgnoreCase(word, "size") or std.ascii.eqlIgnoreCase(word, "inline-size")) {
            if (contain.size != .none) return null;
            contain.size = if (word.len == 4) .size else .inline_size;
            continue;
        }
        const is_known = inline for (.{ "layout", "style", "paint" }) |keyword| {
            if (std.ascii.eqlIgnoreCase(word, keyword)) {
                if (@field(contain, keyword)) return null;
                @field(contain, keyword) = true;
                break true;
            }
        } else false;
        if (!is_known) return null;
    }
    if (words.is_bad or count == 0) return null;
    return contain;
}

/// What a value of `content-visibility` contains (css-contain-2
/// §content-visibility). zui draws the contents of an `auto` element wherever
/// it is, so one off the screen keeps the size its contents give it.
pub fn parseVisibility(sheet: *const Sheet, value: Sheet.Range) ?Contain {
    var words = Words{ .sheet = sheet, .at = value.start, .end = value.end };
    const word = words.next() orelse return null;
    if (words.next() != null or words.is_bad) return null;
    if (std.ascii.eqlIgnoreCase(word, "visible")) return .none;
    if (std.ascii.eqlIgnoreCase(word, "auto")) return .{ .layout = true, .paint = true, .style = true };
    if (std.ascii.eqlIgnoreCase(word, "hidden")) return .{ .size = .size, .layout = true, .paint = true, .style = true, .skips_contents = true };
    return null;
}

/// Which margins a value of `margin-trim` cuts: those at the start, those at
/// the end, or both (css-box-4 §margin-trim).
pub fn parseTrim(sheet: *const Sheet, value: Sheet.Range) ?Contain {
    var words = Words{ .sheet = sheet, .at = value.start, .end = value.end };
    const first = words.next() orelse return null;
    const second = words.next();
    if (words.next() != null or words.is_bad) return null;
    if (second == null) {
        if (std.ascii.eqlIgnoreCase(first, "none")) return .none;
        if (std.ascii.eqlIgnoreCase(first, "block")) return .{ .trims_start = true, .trims_end = true };
    }
    var trim: Contain = .none;
    for ([_]?[]const u8{ first, second }) |maybe_word| {
        const word = maybe_word orelse continue;
        const side: Contain = if (std.ascii.eqlIgnoreCase(word, "block-start"))
            .{ .trims_start = true }
        else if (std.ascii.eqlIgnoreCase(word, "block-end"))
            .{ .trims_end = true }
        else
            return null;
        if (side == trim) return null;
        trim = both(trim, side);
    }
    return trim;
}

/// Whether it is a container that the container condition `wanted` can be
/// answered by: one of its name, or any for none, with containment along
/// the axes it reads, and of the scroll-state type for a `scroll-state()`
/// query (css-conditional-5 §container-rule).
pub fn answers(container: Container, wanted: Node.Container, is_vertical: bool) bool {
    if (!container.kind.covers(wanted.axes, is_vertical)) return false;
    if (wanted.reads_scroll_state and !container.is_scroll_state) return false;
    if (wanted.name == 0) return container.kind != .normal or container.is_scroll_state;
    return container.hasName(wanted.name);
}

pub fn hasName(container: Container, name: u64) bool {
    return std.mem.findScalar(u64, container.names[0..container.names_len], name) != null;
}

/// The value of `container-type`: `normal`, `size` or `inline-size`, and
/// whether it says `scroll-state` beside it, or alone.
pub const Type = struct { kind: Kind, is_scroll_state: bool };

/// The value of `container-type`, as `parseType` reads it, with no word of
/// `scroll-state`.
pub fn parseKind(sheet: *const Sheet, value: Sheet.Range) ?Kind {
    return (parseType(sheet, value) orelse return null).kind;
}

/// The value of `container-type`: `normal`, or `size`, `inline-size` or
/// `scroll-state`, or one of the first two with the third.
pub fn parseType(sheet: *const Sheet, value: Sheet.Range) ?Type {
    var words = Words{ .sheet = sheet, .at = value.start, .end = value.end };
    var kind: ?Kind = null;
    var is_scroll_state = false;
    while (words.next()) |word| {
        if (std.ascii.eqlIgnoreCase(word, "normal")) {
            if (kind != null or is_scroll_state) return null;
            kind = .normal;
        } else if (std.ascii.eqlIgnoreCase(word, "size") or std.ascii.eqlIgnoreCase(word, "inline-size")) {
            if (kind != null) return null;
            kind = if (word.len == 4) .size else .inline_size;
        } else if (std.ascii.eqlIgnoreCase(word, "scroll-state")) {
            if (is_scroll_state or kind == .normal) return null;
            is_scroll_state = true;
        } else return null;
    }
    if (words.is_bad) return null;
    return .{ .kind = kind orelse if (is_scroll_state) .normal else return null, .is_scroll_state = is_scroll_state };
}

/// The value of `container-name`: `none`, or one or more names.
pub fn parseNames(sheet: *const Sheet, value: Sheet.Range) ?Container {
    var words = Words{ .sheet = sheet, .at = value.start, .end = value.end };
    var container: Container = .{};
    var count: u32 = 0;
    while (words.next()) |word| : (count += 1) {
        if (std.ascii.eqlIgnoreCase(word, "none")) {
            if (count != 0 or words.next() != null) return null;
            return if (words.is_bad) null else container;
        }
        if (isReserved(word)) return null;
        if (container.names_len < max_names) {
            container.names[container.names_len] = parse_query.atom(word);
            container.names_len += 1;
        }
    }
    if (words.is_bad or count == 0) return null;
    return container;
}

/// The value of `container`: names, then `/` and a type.
pub fn parseShorthand(sheet: *const Sheet, value: Sheet.Range) ?Container {
    var slash = value.end;
    for (value.start..value.end) |i| {
        const token = sheet.tokens[i];
        if (token.tag == .delim and std.mem.eql(u8, sheet.tokenText(@intCast(i)), "/")) {
            slash = @intCast(i);
            break;
        }
    }
    var container = parseNames(sheet, .{ .start = value.start, .end = slash }) orelse return null;
    if (slash < value.end) {
        const found = parseType(sheet, .{ .start = slash + 1, .end = value.end }) orelse return null;
        container.kind = found.kind;
        container.is_scroll_state = found.is_scroll_state;
    }
    return container;
}

/// Whether a name is one `container-name` refuses: a CSS-wide keyword, or
/// a word a container condition gives a meaning.
fn isReserved(word: []const u8) bool {
    for ([_][]const u8{ "initial", "inherit", "unset", "revert", "revert-layer", "default", "and", "or", "not" }) |reserved| {
        if (std.ascii.eqlIgnoreCase(word, reserved)) return true;
    }
    return false;
}

/// The idents of a value, past whitespace. Any other token makes it bad.
const Words = struct {
    sheet: *const Sheet,
    at: u32,
    end: u32,
    is_bad: bool = false,

    fn next(words: *Words) ?[]const u8 {
        while (words.at < words.end) {
            const token = words.sheet.tokens[words.at];
            words.at += 1;
            switch (token.tag) {
                .whitespace => {},
                .ident => return token.loc.slice(words.sheet.source),
                else => {
                    words.is_bad = true;
                    return null;
                },
            }
        }
        return null;
    }
};
