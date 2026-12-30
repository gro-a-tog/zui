//! What a sheet gives the boxes of `::before`, `::after` and `::marker`:
//! each declaration of `content` (css-content-3 §content-property), read once
//! so that a restyle ranks it as any other. A box is made when `content`
//! computes to a string, and `Counters` writes the texts that hold counters
//! or quotes, in document order. A value that holds a `var()` is read again
//! for each element, once for each value that its substitution makes.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const lists = @import("../lists.zig");
const logical = @import("../logical.zig");
const Index = @import("../match/Index.zig");
const Input = @import("../match/Input.zig");
const properties = @import("../properties.zig");
const Sheet = @import("../Sheet.zig");
const style = @import("../../style.zig");
const tokenizer = @import("../tokenizer.zig");
const css_values = @import("../values.zig");
const Tape = @import("../../Tape.zig");
const attributes = @import("attributes.zig");
const Customs = @import("Customs.zig");
const Measured = @import("Measured.zig");
const Rules = @import("Rules.zig");
const classes = @import("../classes.zig");
const Token = tokenizer.Token;
const Generated = @This();

/// For each rule of the sheet, its declarations of `content` that apply,
/// in `declarations`.
runs: []const Sheet.Range = &.{},
declarations: []const Declaration = &.{},
/// The texts the values give, end to end, those of the sheet first.
bytes: std.ArrayList(u8) = .empty,
/// The parts of the values that hold a counter or an attribute, those of the
/// sheet first.
parts: std.ArrayList(Part) = .empty,
/// What `compute` read of each value that a substitution made, by a hash of
/// its tokens.
computed: std.hash_map.Auto(u64, Content) = .empty,
/// How much of `bytes` and `parts` the sheet's own values take, which
/// `forget` keeps.
sheet_bytes: u32 = 0,
sheet_parts: u32 = 0,
/// How many values `computed` keeps before `isFull`.
limit: usize = 4096,
/// The room a marker's text needs: a counter's value in the longest style
/// a `list-style-type` of the sheet names, with its prefix and suffix, or
/// the longest string one gives.
marker_room: u32 = 0,
/// Whether a `list-style-type` holds a `var()`, whose marker may need more.
is_marker_open: bool = false,
/// The room a quote of `content` needs: the longest string of the sheet's
/// `quotes`, or of the quotes of a language.
quote_room: u32 = 0,
/// Whether a value read so far shows a quote.
has_quotes: bool = false,
/// Whether a `quotes` holds a `var()`, whose marks may need more.
are_quotes_open: bool = false,
/// The counter styles of the sheet.
counter_styles: lists.Registry = .empty,
/// The pictures that the values name, by a hash of their tokens, in memory
/// of `picture_memory`, which the tapes point into while the sheet lasts.
pictures: std.array_hash_map.Auto(u64, *const style.Background) = .empty,
picture_memory: std.heap.ArenaAllocator.State = .init,
/// The pictures that the values of `list-style-image` name, by their first
/// token in the sheet, as indices into `pictures`.
list_pictures: std.hash_map.Auto(u32, u32) = .empty,
/// Whether a custom property of the sheet, or a value that measures its
/// element, holds an image, which a substitution may put into a value.
has_custom_pictures: bool = false,

pub const empty: Generated = .{};

/// What `content` computes to on `::before` and `::after`.
pub const Content = union(enum) {
    /// No box: `none`.
    none,
    /// No box on `::before` and `::after`, and on `::marker` the marker
    /// that `list-style-type` gives. The CSS-wide keywords but `inherit`
    /// give it.
    normal,
    /// The value of the element around: `inherit`.
    inherited,
    /// A box with the text in `bytes`, which may be empty.
    text: Sheet.Range,
    /// A box with a text of its own for each element, from the parts in
    /// `parts`.
    parts: Sheet.Range,
    /// A value with a `var()`, an `if()` or an `attr()` that is no part, or
    /// one that measures its element, as its tokens in the sheet, which
    /// `compute` reads once they are substituted.
    substituted: Sheet.Range,
};

/// A piece of a value of `content` that holds a counter or an attribute.
pub const Part = union(enum) {
    /// A string, in `bytes`.
    text: Sheet.Range,
    /// `counter(name, style)`: the innermost counter of that name.
    counter: Counter,
    /// `counters(name, separator, style)`: every counter of that name in
    /// scope, outermost first, with the separator, in `bytes`, between.
    counters: Counter,
    /// `attr(name, fallback)`: the element's attribute of that name, or
    /// the fallback, in `bytes`, where it has none.
    attr: Attr,
    /// A quote, or a change of the depth of quotes that shows none.
    quote: Quote,
    /// An image, as an index into `Generated.pictures`.
    picture: u32,

    pub const Counter = struct {
        name: lists.Name,
        style: lists.Style,
        separator: Sheet.Range = .empty,
    };

    pub const Attr = struct {
        name: Tape.Attribute.Name,
        fallback: Sheet.Range = .empty,
    };

    pub const Quote = enum(u2) {
        open,
        close,
        no_open,
        no_close,

        /// The quote that the keyword `raw` names, or null.
        fn of(raw: []const u8) ?Quote {
            const keywords = [_]struct { []const u8, Quote }{
                .{ "open-quote", .open },       .{ "close-quote", .close },
                .{ "no-open-quote", .no_open }, .{ "no-close-quote", .no_close },
            };
            for (keywords) |keyword| {
                if (tokenizer.eqlKeyword(raw, keyword[0])) return keyword[1];
            }
            return null;
        }
    };
};

/// The most bytes a text of parts, or one that a substitution gives, takes in
/// a box: a longer one is cut.
pub const max_room = 1024;

/// The most pictures that one box shows: those after them are left out.
const max_pictures = 8;

/// What fills the room of a text whose bytes are not known until the
/// cascade or the walk over counters writes them.
const blanks: [max_room]u8 = @splat(' ');

/// The room a body declares for a text that a `var()` leaves open, unless a
/// render before says that the text is longer.
const open_room = 64;

/// The text a body declares for a box whose text is open: `text`, or blanks
/// for the `last_len` bytes that the last render ended with in its place.
pub fn openText(text: []const u8, last_len: u32) []const u8 {
    return if (last_len > text.len) blanks[0..@min(last_len, max_room)] else text;
}

/// A declaration of `content` that applies.
pub const Declaration = struct {
    /// Its index in `Sheet.declarations`, which ranks it within its layer.
    order: u22,
    is_important: bool,
    content: Content,
};

/// What `Ui` declares for an element: each box the sheet may give it, and
/// the room its text needs.
pub const Plan = struct {
    before: ?Box = null,
    after: ?Box = null,
    marker: ?Box = null,

    /// How far past an element its `::before` box may be: past an anchor text,
    /// and past a marker with its text and the line of a picture.
    pub const first_reach = 9;

    pub const Box = struct {
        /// The longest text a rule that may make the box gives, which its
        /// text child holds until the cascade writes the winner's. Null
        /// when no rule gives a text, and the box has no text child.
        text: ?[]const u8 = null,
        /// For a box that waits for its element to close, the index of the
        /// record its text child takes in the tape's texts, which `Ui`
        /// puts in when it plans the box, or `no_record`.
        record: u32 = no_record,
        /// Whether what the text will be is known only once the body has run,
        /// so that `text` is the least room it takes.
        is_open: bool = false,
        /// How many pictures the line in it has boxes for, or 0 for no line.
        pictures: u8 = 0,
        /// Whether it may be a list item, with a marker of its own after what it
        /// shows.
        is_item: bool = false,

        pub const no_record = std.math.maxInt(u32);

        /// Whether it has a text child.
        pub fn hasText(box: *const Box) bool {
            return box.text != null or box.pictures != 0 or box.is_item;
        }
    };

    /// Whether the sheet may give the element no box.
    pub fn isEmpty(planned: Plan) bool {
        return planned.before == null and planned.after == null and planned.marker == null;
    }
};

/// Reads the declarations of `content` of `rules`, those of its style rules
/// and of the group rules nested in them that hold declarations.
pub fn init(gpa: Allocator, rules: *const Rules) Allocator.Error!Generated {
    // A sheet that makes no box and replaces no element reads no `content`.
    if (rules.index.generated.isEmpty() and !rules.features.contains(.replaced)) return .empty;
    const sheet = &rules.sheet;
    var generated: Generated = .{ .quote_room = 4 };
    errdefer generated.deinit(gpa);
    generated.counter_styles = try .init(gpa, sheet, rules.layers);
    generated.has_custom_pictures = holdsCustomPicture(sheet);
    generated.marker_room = @intCast(@max(min_marker_room, generated.counter_styles.markerRoom(.disc)));
    const runs = try gpa.alloc(Sheet.Range, sheet.rules.len);
    generated.runs = runs;
    @memset(runs, .empty);
    var declarations: std.ArrayList(Declaration) = .empty;
    defer declarations.deinit(gpa);
    for (sheet.rules, 0..) |rule, r| {
        if (!rules.index.hasDeclarations(@intCast(r))) continue;
        const start: u32 = @intCast(declarations.items.len);
        try generated.readRun(gpa, rules, rule.declarations, &declarations);
        // The declarations after a rule nested in it are its own too.
        var inside = sheet.children(@intCast(r));
        while (inside.next()) |child| {
            if (sheet.rules[child].kind == .nested_declarations) try generated.readRun(gpa, rules, sheet.rules[child].declarations, &declarations);
        }
        runs[r] = .{ .start = start, .end = @intCast(declarations.items.len) };
    }
    generated.declarations = try declarations.toOwnedSlice(gpa);
    generated.sheet_bytes = @intCast(generated.bytes.items.len);
    generated.sheet_parts = @intCast(generated.parts.items.len);
    return generated;
}

/// The least room a marker's text takes, as many bytes as a counter in
/// decimal and its suffix take.
const min_marker_room = 18;

pub fn deinit(generated: *Generated, gpa: Allocator) void {
    gpa.free(generated.runs);
    gpa.free(generated.declarations);
    generated.bytes.deinit(gpa);
    generated.parts.deinit(gpa);
    generated.computed.deinit(gpa);
    generated.counter_styles.deinit(gpa);
    generated.pictures.deinit(gpa);
    generated.picture_memory.promote(gpa).deinit();
    generated.list_pictures.deinit(gpa);
    generated.* = undefined;
}

/// Whether a declaration of a custom property of `sheet` holds an image.
fn holdsCustomPicture(sheet: *const Sheet) bool {
    for (sheet.declarations) |declaration| {
        if (!std.mem.startsWith(u8, sheet.propertyName(declaration), "--")) continue;
        for (sheet.tokens[declaration.value.start..declaration.value.end]) |token| {
            if (lists.isImage(sheet.source, token)) return true;
        }
    }
    return false;
}

/// Whether a generated box may take boxes for pictures.
pub fn mayHoldPictures(generated: *const Generated) bool {
    return generated.pictures.count() != 0 or generated.has_custom_pictures;
}

/// The properties `init` reads, looked up while compiling, each in a
/// declaration of its own, which has a branch quota of its own.
const names = struct {
    const content = properties.lookup("content").?;
    const list_style_type = properties.lookup("list-style-type").?;
    const list_style = properties.lookup("list-style").?;
    const list_style_image = properties.lookup("list-style-image").?;
    const quotes = properties.lookup("quotes").?;
};

/// Reads into `declarations` the declarations of `content` among those in
/// `range` that apply, which `Rules` lists as skipped for their property
/// alone, and takes in the room that the markers of `list-style-type` and
/// `list-style` among them and the strings of `quotes` need.
fn readRun(generated: *Generated, gpa: Allocator, rules: *const Rules, range: Sheet.Range, declarations: *std.ArrayList(Declaration)) Allocator.Error!void {
    const sheet = &rules.sheet;
    for (range.start..range.end) |d| {
        const declaration = sheet.declarations[d];
        if (!isLive(rules, @intCast(d))) continue;
        const tokens = sheet.tokens[declaration.value.start..declaration.value.end];
        const has_substitution = css_values.hasVar(tokens, sheet.source);
        if (declaration.property == names.list_style_image or declaration.property == names.list_style) {
            try generated.readListPicture(gpa, sheet, declaration.value);
        }
        if (declaration.property == names.list_style_type or declaration.property == names.list_style) {
            if (has_substitution) generated.is_marker_open = true;
            for (tokens) |token| {
                const room: usize = if (token.tag == .string)
                    token.loc.end - token.loc.start
                else if (generated.counter_styles.styleOf(sheet.source, token)) |counter_style|
                    generated.counter_styles.markerRoom(counter_style)
                else
                    0;
                generated.marker_room = @max(generated.marker_room, @as(u32, @intCast(@min(room, max_room))));
            }
            continue;
        }
        if (declaration.property == names.quotes) {
            if (has_substitution) generated.are_quotes_open = true;
            for (tokens) |token| {
                if (token.tag == .string) generated.quote_room = @max(generated.quote_room, @min(token.loc.end - token.loc.start, max_room));
            }
            continue;
        }
        if (declaration.property != names.content) continue;
        var reader: Reader = .{ .gpa = gpa, .generated = generated, .sheet = sheet, .source = sheet.source };
        const content: Content = try reader.read(tokens) orelse waiting: {
            const is_waiting = if (has_substitution) Rules.areSubstitutionsWhole(tokens, sheet.source) else try generated.mayMeasure(gpa, sheet, tokens);
            break :waiting if (is_waiting) .{ .substituted = declaration.value } else continue;
        };
        try declarations.append(gpa, .{ .order = @intCast(d), .is_important = declaration.important, .content = content });
    }
}

/// Whether the value `tokens` of a `content` of `sheet` measures its element and
/// is valid whatever that gives.
noinline fn mayMeasure(generated: *Generated, gpa: Allocator, sheet: *const Sheet, tokens: []const Token) Allocator.Error!bool {
    var sample = try Measured.Sample.init(gpa, sheet.source, sheet.source, tokens) orelse return false;
    defer sample.deinit(gpa);
    const bytes, const parts = .{ generated.bytes.items.len, generated.parts.items.len };
    defer generated.bytes.shrinkRetainingCapacity(bytes);
    defer generated.parts.shrinkRetainingCapacity(parts);
    var reader: Reader = .{ .gpa = gpa, .generated = generated, .sheet = sheet, .source = sample.text };
    const content = try reader.read(css_values.trimmed(sample.tokens.items)) orelse return false;
    if (generated.picturesOf(content) != 0) generated.has_custom_pictures = true;
    return true;
}

/// Reads the picture that `value`, the tokens of a `list-style-image` or a
/// `list-style` of `sheet`, names by `url()`. A gradient, which has no size of
/// its own, leaves the marker to `list-style-type`.
noinline fn readListPicture(generated: *Generated, gpa: Allocator, sheet: *const Sheet, value: Sheet.Range) Allocator.Error!void {
    const tokens = sheet.tokens[value.start..value.end];
    for (tokens, 0..) |token, i| {
        if (!lists.isImage(sheet.source, token)) continue;
        const end = if (token.tag == .url) i + 1 else (closeOf(tokens, i + 1) orelse return) + 1;
        const picture = try generated.readPicture(gpa, sheet.source, tokens[i..end]) orelse return;
        if (!generated.pictures.values()[picture].image.namesPicture()) return;
        return generated.list_pictures.put(gpa, value.start + @as(u32, @intCast(i)), picture);
    }
}

/// The picture of the `list-style-image` that `lists.Image` read from the
/// tokens of the sheet in `range`, or null for an image zui does not read.
pub fn listPicture(generated: *const Generated, range: Sheet.Range) ?*const style.Background {
    return generated.pictures.values()[generated.list_pictures.get(range.start) orelse return null];
}

/// The index in `pictures` of the image that `tokens` of `source` name, or
/// null for one zui does not read. It draws once, as large as the content box
/// of its element.
noinline fn readPicture(generated: *Generated, gpa: Allocator, source: []const u8, tokens: []const Token) Allocator.Error!?u32 {
    const found = try generated.pictures.getOrPut(gpa, Customs.hashTokens(source, tokens));
    if (found.found_existing) return @intCast(found.index);
    errdefer _ = generated.pictures.pop();
    var arena_state = generated.picture_memory.promote(gpa);
    defer generated.picture_memory = arena_state.state;
    const image = try readImage(arena_state.allocator(), source, tokens) orelse {
        _ = generated.pictures.pop();
        return null;
    };
    const picture = try arena_state.allocator().create(style.Background);
    const whole: style.paint.LayerLength = .{ .length = .share(1) };
    picture.* = .{
        .image = image,
        .size = .{ .size = .{ .width = whole, .height = whole } },
        .repeat_x = .no_repeat,
        .repeat_y = .no_repeat,
        .clip = .content_box,
        .origin = .content_box,
    };
    found.value_ptr.* = picture;
    return @intCast(found.index);
}

/// The image that `tokens` of `source` name, read from a sheet of one class
/// that `arena` keeps, or null for one that is no image.
fn readImage(arena: Allocator, source: []const u8, tokens: []const Token) Allocator.Error!?style.paint.Image {
    var out: Writer.Allocating = .init(arena);
    writeImage(&out.writer, source, tokens) catch return error.OutOfMemory;
    const text = try out.toOwnedSliceSentinel(0);
    const sheet = Sheet.parse(arena, text, null) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.ParseCss => null,
    };
    const compiled = try classes.compile(arena, &sheet);
    if (compiled.classes.len != 1) return null;
    const value = Rules.valueOf(.background_image, &compiled.classes[0]) orelse return null;
    return if (value.images.len == 1) value.images[0] else null;
}

fn writeImage(w: *Writer, source: []const u8, tokens: []const Token) Writer.Error!void {
    try w.writeAll(".d { background-image:");
    for (tokens) |token| {
        if (token.tag != .whitespace) try w.writeAll(token.loc.slice(source)) else try w.writeByte(' ');
    }
    try w.writeAll(" }");
}

/// What a value of `content` computes to whose substitution made `tokens` of
/// `source`, or null for one that is invalid at computed-value time, which is
/// `normal` (css-variables-1 §invalid-at-computed-value-time).
pub fn compute(generated: *Generated, gpa: Allocator, sheet: *const Sheet, source: []const u8, tokens: ?[]const Token) Allocator.Error!Content {
    const written = css_values.trimmed(tokens orelse return .normal);
    const digest = Customs.hashTokens(source, written);
    if (generated.computed.get(digest)) |content| return content;
    try generated.computed.ensureUnusedCapacity(gpa, 1);
    var reader: Reader = .{ .gpa = gpa, .generated = generated, .sheet = sheet, .source = source };
    const content = try reader.read(written) orelse .normal;
    generated.computed.putAssumeCapacity(digest, content);
    return content;
}

/// Whether `computed` keeps more values than `limit` allows, after which the
/// cascade calls `forget` and restyles every view.
pub fn isFull(generated: *const Generated) bool {
    return generated.computed.count() > generated.limit;
}

/// Forgets every value that a substitution made. A `Content` of one that a
/// view holds names nothing until the view restyles.
pub fn forget(generated: *Generated) void {
    generated.computed.clearRetainingCapacity();
    generated.bytes.shrinkRetainingCapacity(generated.sheet_bytes);
    generated.parts.shrinkRetainingCapacity(generated.sheet_parts);
}

/// Reads one value of `content`, whose texts and parts go into the lists of
/// `generated`.
const Reader = struct {
    gpa: Allocator,
    generated: *Generated,
    sheet: *const Sheet,
    /// The text that the value's tokens point into, which starts with the
    /// sheet's.
    source: []const u8,

    /// What the value `tokens` gives, with the texts of its strings appended
    /// to `bytes` and its parts to `parts`, or null for a value zui does not
    /// read.
    fn read(reader: *Reader, tokens: []const Token) Allocator.Error!?Content {
        const source = reader.source;
        if (tokens.len == 1 and tokens[0].tag == .ident and Part.Quote.of(tokens[0].loc.slice(source)) == null) {
            const word = tokens[0].loc.slice(source);
            if (tokenizer.eqlKeyword(word, "none")) return .none;
            if (tokenizer.eqlKeyword(word, "inherit")) return .inherited;
            for ([_][]const u8{ "normal", "initial", "unset", "revert", "revert-layer" }) |keyword| {
                if (tokenizer.eqlKeyword(word, keyword)) return .normal;
            }
            return null;
        }
        const gpa = reader.gpa;
        const bytes = &reader.generated.bytes;
        const parts = &reader.generated.parts;
        const start: u32 = @intCast(bytes.items.len);
        const first_part: u32 = @intCast(parts.items.len);
        var pieces: u32 = 0;
        // Where the string after the last function starts in `bytes`.
        var run = start;
        var i: usize = 0;
        while (i < tokens.len) {
            const token = tokens[i];
            i += 1;
            switch (token.tag) {
                .whitespace => {},
                .url => {
                    if (!try reader.readPicturePart(tokens[i - 1 .. i], &run)) return reader.unread(start, first_part);
                    pieces += 1;
                },
                .string => {
                    try Index.decodeValue(gpa, bytes, token.loc.slice(source));
                    pieces += 1;
                },
                .ident => {
                    const quote = Part.Quote.of(token.loc.slice(source)) orelse return reader.unread(start, first_part);
                    const end: u32 = @intCast(bytes.items.len);
                    if (end > run) try parts.append(gpa, .{ .text = .{ .start = run, .end = end } });
                    try parts.append(gpa, .{ .quote = quote });
                    reader.generated.has_quotes = true;
                    run = end;
                    pieces += 1;
                },
                .function => {
                    const close = closeOf(tokens, i) orelse return reader.unread(start, first_part);
                    if (lists.isImage(source, token)) {
                        if (!try reader.readPicturePart(tokens[i - 1 .. close + 1], &run)) return reader.unread(start, first_part);
                        pieces += 1;
                        i = close + 1;
                        continue;
                    }
                    // The strings before the function end where its own
                    // arguments' strings start.
                    const end: u32 = @intCast(bytes.items.len);
                    const part = try reader.readFunction(token.loc.slice(source), tokens[i..close]) orelse return reader.unread(start, first_part);
                    if (end > run) try parts.append(gpa, .{ .text = .{ .start = run, .end = end } });
                    try parts.append(gpa, part);
                    run = @intCast(bytes.items.len);
                    pieces += 1;
                    i = close + 1;
                },
                // What follows the slash is the alternative text, which a
                // tool that reads the window would take.
                .delim => if (source[token.loc.start] == '/' and pieces != 0 and try reader.isAlternative(tokens[i..])) break else return reader.unread(start, first_part),
                else => return reader.unread(start, first_part),
            }
        }
        if (pieces == 0) return reader.unread(start, first_part);
        const end: u32 = @intCast(bytes.items.len);
        if (parts.items.len == first_part) return .{ .text = .{ .start = start, .end = end } };
        if (end > run) try parts.append(gpa, .{ .text = .{ .start = run, .end = end } });
        return .{ .parts = .{ .start = first_part, .end = @intCast(parts.items.len) } };
    }

    /// Whether `tokens` are an alternative text: strings, counters and
    /// attributes, at least one (css-content-3 §alt).
    fn isAlternative(reader: *Reader, tokens: []const Token) Allocator.Error!bool {
        const generated = reader.generated;
        const start = generated.bytes.items.len;
        defer generated.bytes.shrinkRetainingCapacity(start);
        var pieces: u32 = 0;
        var i: usize = 0;
        while (i < tokens.len) : (i += 1) switch (tokens[i].tag) {
            .whitespace => {},
            .string => pieces += 1,
            .function => {
                const close = closeOf(tokens, i + 1) orelse return false;
                _ = try reader.readFunction(tokens[i].loc.slice(reader.source), tokens[i + 1 .. close]) orelse return false;
                pieces += 1;
                i = close;
            },
            else => return false,
        };
        return pieces != 0;
    }

    /// Appends the string before the image that `tokens` name, whose bytes
    /// start at `run`, and the image, to the parts. Returns false for an image
    /// zui does not read.
    fn readPicturePart(reader: *Reader, tokens: []const Token, run: *u32) Allocator.Error!bool {
        const generated = reader.generated;
        const picture = try generated.readPicture(reader.gpa, reader.source, tokens) orelse return false;
        const end: u32 = @intCast(generated.bytes.items.len);
        if (end > run.*) try generated.parts.append(reader.gpa, .{ .text = .{ .start = run.*, .end = end } });
        try generated.parts.append(reader.gpa, .{ .picture = picture });
        run.* = end;
        return true;
    }

    /// Reads `counter()`, `counters()` or `attr()`, whose name and `(` are
    /// `function` and whose arguments are `arguments`, with the strings of
    /// its arguments appended to `bytes`, or gives null.
    fn readFunction(reader: *Reader, function: []const u8, arguments: []const Token) Allocator.Error!?Part {
        const name = function[0 .. function.len - 1];
        if (tokenizer.eqlKeyword(name, "attr")) return reader.readAttr(arguments);
        const is_list = tokenizer.eqlKeyword(name, "counters");
        if (!is_list and !tokenizer.eqlKeyword(name, "counter")) return null;
        var args = Arguments{ .tokens = arguments, .source = reader.source };
        const first = args.ident() orelse return null;
        if (lists.isWideKeyword(first) or tokenizer.eqlKeyword(first, "none")) return null;
        var counter: Part.Counter = .{ .name = .fromName(first), .style = .decimal };
        if (is_list) {
            if (!args.comma()) return null;
            counter.separator = try reader.string(args.string() orelse return null);
        }
        if (args.comma()) counter.style = args.style(&reader.generated.counter_styles) orelse return null;
        if (!args.isEnd()) return null;
        return if (is_list) .{ .counters = counter } else .{ .counter = counter };
    }

    /// Reads the arguments of an `attr()` that shows an attribute as it is,
    /// or a string where the element has none (css-values-5 §attr-notation),
    /// or gives null for one that a substitution replaces.
    fn readAttr(reader: *Reader, arguments: []const Token) Allocator.Error!?Part {
        const comma = css_values.atTop(arguments, .comma);
        const notation = attributes.Notation.read(css_values.trimmed(arguments[0 .. comma orelse arguments.len]), reader.source) orelse return null;
        switch (notation.kind) {
            .omitted => {},
            // With no fallback it makes the value invalid where the element
            // has no such attribute.
            .raw_string => if (comma == null) return null,
            .unit, .syntax => return null,
        }
        var arena: std.heap.ArenaAllocator = .init(reader.gpa);
        defer arena.deinit();
        var attr: Part.Attr = .{ .name = try notation.attributeName(arena.allocator(), reader.sheet, reader.source) orelse return null };
        if (comma) |at| {
            const fallback = css_values.trimmed(arguments[at + 1 ..]);
            if (fallback.len != 1 or fallback[0].tag != .string) return null;
            attr.fallback = try reader.string(fallback[0].loc.slice(reader.source));
        }
        return .{ .attr = attr };
    }

    /// Appends the text of the string `raw` to `bytes`.
    fn string(reader: *Reader, raw: []const u8) Allocator.Error!Sheet.Range {
        const bytes = &reader.generated.bytes;
        const start: u32 = @intCast(bytes.items.len);
        try Index.decodeValue(reader.gpa, bytes, raw);
        return .{ .start = start, .end = @intCast(bytes.items.len) };
    }

    /// Takes back the bytes and the parts a value zui does not read
    /// appended from `start` and `first_part`.
    fn unread(reader: *Reader, start: u32, first_part: u32) ?Content {
        reader.generated.bytes.shrinkRetainingCapacity(start);
        reader.generated.parts.shrinkRetainingCapacity(first_part);
        return null;
    }
};

/// The index of the `)` that closes the function whose arguments start at
/// `from`, or null when none does.
fn closeOf(tokens: []const Token, from: usize) ?usize {
    var depth: u32 = 0;
    for (tokens[from..], from..) |token, i| {
        switch (token.tag) {
            .function, .l_paren => depth += 1,
            .r_paren => {
                if (depth == 0) return i;
                depth -= 1;
            },
            else => {},
        }
    }
    return null;
}

/// The arguments of a function, read one at a time past white space.
const Arguments = struct {
    tokens: []const Token,
    source: []const u8,
    at: usize = 0,

    fn peek(args: *Arguments) ?Token {
        while (args.at < args.tokens.len and args.tokens[args.at].tag == .whitespace) args.at += 1;
        return if (args.at < args.tokens.len) args.tokens[args.at] else null;
    }

    fn take(args: *Arguments, tag: Token.Tag) ?[]const u8 {
        const token = args.peek() orelse return null;
        if (token.tag != tag) return null;
        args.at += 1;
        return token.loc.slice(args.source);
    }

    fn ident(args: *Arguments) ?[]const u8 {
        return args.take(.ident);
    }

    fn string(args: *Arguments) ?[]const u8 {
        return args.take(.string);
    }

    fn comma(args: *Arguments) bool {
        return args.take(.comma) != null;
    }

    /// A counter style: a name, or `symbols()` and its arguments.
    fn style(args: *Arguments, counter_styles: *const lists.Registry) ?lists.Style {
        const token = args.peek() orelse return null;
        // `none` is no name of a style (css-counter-styles-3 §typedef-counter-style-name).
        if (token.tag == .ident and tokenizer.eqlKeyword(token.loc.slice(args.source), "none")) return null;
        const found = counter_styles.styleOf(args.source, token) orelse return null;
        args.at += 1;
        if (token.tag == .function) args.at = (closeOf(args.tokens, args.at) orelse return null) + 1;
        return found;
    }

    fn isEnd(args: *Arguments) bool {
        return args.peek() == null;
    }
};

/// Whether declaration `d` of the sheet applies where its rule matches:
/// `Rules` lists every declaration of a property it maps no field from as
/// skipped, for its property where its rule applies and for its condition
/// where the rule sits in `@starting-style` or behind a condition that is
/// false.
pub fn isLive(rules: *const Rules, d: u32) bool {
    const at = std.sort.binarySearch(Rules.Skipped, rules.skipped, d, orderSkipped) orelse return false;
    return rules.skipped[at].reason == .property;
}

fn orderSkipped(d: u32, skipped: Rules.Skipped) std.math.Order {
    return std.math.order(d, skipped.declaration);
}

/// The `content` of the declaration that wins among those of the rules of
/// `entries`, ranked as `Rules` ranks the declarations of an entry, or
/// `none` where no rule sets it. `subject` is the element the box belongs
/// to, from which an entry inside `@scope` ranks by the proximity of its
/// scoping root, as `Rules.ranksAt` gives it.
pub fn contentOf(generated: *const Generated, rules: *const Rules, entries: []const u32, subject: ?*const Rules.Subject) Content {
    return generated.winnerOf(rules, entries, null, subject) orelse .none;
}

/// The `content` of the declaration that wins among those of the rules of
/// `entries`, of those that apply in the user action states `now` where it is
/// not null. Null where no rule sets it, which on a marker is `normal`.
pub fn winnerOf(generated: *const Generated, rules: *const Rules, entries: []const u32, now: ?Input.States, subject: ?*const Rules.Subject) ?Content {
    var best: ?Content = null;
    var best_rank: u64 = 0;
    for (entries) |entry| {
        const run = generated.runs[rules.index.entries[entry].rule];
        if (run.len() == 0) continue;
        if (now) |states| if (!rules.index.entries[entry].requires.subsetOf(states)) continue;
        const ranks = rules.ranksAt(entry, subject);
        for (generated.declarations[run.start..run.end]) |declaration| {
            var rank = if (declaration.is_important) ranks.important else ranks.normal;
            rank.order = declaration.order;
            if (best == null or @backingInt(rank) > best_rank) {
                best = declaration.content;
                best_rank = @backingInt(rank);
            }
        }
    }
    return best;
}

/// The text `content` gives where it is the same for every element, or
/// null for no box and for a text of parts.
pub fn textOf(generated: *const Generated, content: Content) ?[]const u8 {
    return switch (content) {
        .none, .normal, .inherited, .parts, .substituted => null,
        .text => |range| generated.bytes.items[range.start..range.end],
    };
}

/// Whether some value shows a counter or a quote, or may once it is
/// substituted.
pub fn mayCount(generated: *const Generated) bool {
    for (generated.declarations) |declaration| switch (declaration.content) {
        .substituted => return true,
        .parts => |range| if (generated.hasCounters(range)) return true,
        .none, .normal, .inherited, .text => {},
    };
    return false;
}

/// Whether a text of parts holds a counter or a quote, which the walk over
/// counters writes in document order, where the cascade writes one of
/// strings and attributes.
pub fn hasCounters(generated: *const Generated, range: Sheet.Range) bool {
    for (generated.parts.items[range.start..range.end]) |part| {
        switch (part) {
            .counter, .counters, .quote => return true,
            .text, .attr, .picture => {},
        }
    }
    return false;
}

/// Whether a text of parts holds a quote.
pub fn hasQuotes(generated: *const Generated, range: Sheet.Range) bool {
    for (generated.parts.items[range.start..range.end]) |part| {
        if (part == .quote) return true;
    }
    return false;
}

/// How many pictures the parts of `content` show, at most `max_pictures`.
pub fn picturesOf(generated: *const Generated, content: Content) u8 {
    const range = switch (content) {
        .none, .normal, .text => return 0,
        .inherited => return if (generated.pictures.count() == 0) 0 else max_pictures,
        .substituted => return @intFromBool(generated.has_custom_pictures),
        .parts => |range| range,
    };
    if (generated.pictures.count() == 0) return 0;
    var count: u8 = 0;
    for (generated.parts.items[range.start..range.end]) |part| {
        if (part == .picture and count < max_pictures) count += 1;
    }
    return count;
}

/// The picture that `content` is where it is one and nothing else, which stands
/// in place of an element that has it.
pub fn pictureAlone(generated: *const Generated, content: Content) ?*const style.Background {
    if (content != .parts or content.parts.len() != 1) return null;
    const part = generated.parts.items[content.parts.start];
    return if (part == .picture) generated.pictures.values()[part.picture] else null;
}

/// Whether some of `entries` sets a `content`.
pub fn mayReplace(generated: *const Generated, entries: []const u32, rules: *const Rules) bool {
    for (entries) |entry| {
        if (generated.runs[rules.index.entries[entry].rule].len() != 0) return true;
    }
    return false;
}

/// The user action states that the entries among `entries` that set a `content`
/// require.
pub fn statesOf(generated: *const Generated, entries: []const u32, rules: *const Rules) Input.States {
    var states: Input.States = .empty;
    for (entries) |entry| {
        const filed = rules.index.entries[entry];
        if (generated.runs[filed.rule].len() != 0) states = states.unionWith(filed.requires);
    }
    return states;
}

/// Whether a rule of `rules` for elements sets a `content` that names an image,
/// or may once it is substituted.
pub fn replacesElements(rules: *const Rules) bool {
    const sheet = &rules.sheet;
    if (!holdsPicture(sheet, .{ .start = 0, .end = @intCast(sheet.declarations.len) })) return false;
    for (rules.index.entries) |entry| {
        const complex = rules.index.complexes[entry.selector];
        if (complex.generates != null or complex.typographic != null) continue;
        if (holdsPicture(sheet, sheet.rules[entry.rule].declarations)) return true;
        var inside = sheet.children(entry.rule);
        while (inside.next()) |child| {
            if (sheet.rules[child].kind == .nested_declarations and holdsPicture(sheet, sheet.rules[child].declarations)) return true;
        }
    }
    return false;
}

fn holdsPicture(sheet: *const Sheet, range: Sheet.Range) bool {
    for (sheet.declarations[range.start..range.end]) |declaration| {
        if (declaration.property != names.content) continue;
        const tokens = sheet.tokens[declaration.value.start..declaration.value.end];
        if (css_values.hasVar(tokens, sheet.source)) return true;
        for (tokens) |token| if (lists.isImage(sheet.source, token)) return true;
    }
    return false;
}

/// Whether a part in `range` shows an attribute, whose value a body may
/// change while it declares the same elements.
pub fn hasAttr(generated: *const Generated, range: Sheet.Range) bool {
    for (generated.parts.items[range.start..range.end]) |part| {
        if (part == .attr) return true;
    }
    return false;
}

/// Whether a counter in `range` is written as the element's flow says.
pub fn followsFlow(generated: *const Generated, range: Sheet.Range) bool {
    for (generated.parts.items[range.start..range.end]) |part| {
        const counter_style = switch (part) {
            .counter => |counter| counter.style,
            .counters => |counter| counter.style,
            .text, .attr, .quote, .picture => continue,
        };
        if (generated.counter_styles.followsFlow(counter_style)) return true;
    }
    return false;
}

/// Writes the text of the parts in `range` for an element that declares
/// `declared`: each string, each attribute's value or its fallback, and
/// each counter and quote as `values` gives it. `values.counter(name)`
/// gives the value of the innermost counter of that name,
/// `values.counters(name)` the values of all of them in scope, outermost
/// first, and `values.quote(quote)` the text of a quote, which moves the
/// depth of quotes. A counter is written for an element of `flow`.
pub fn writeParts(generated: *const Generated, range: Sheet.Range, declared: Tape.Declared, values: anytype, flow: logical.Flow, w: *Writer) Writer.Error!void {
    const counter_styles = &generated.counter_styles;
    for (generated.parts.items[range.start..range.end]) |part| {
        switch (part) {
            .text => |text| try w.writeAll(generated.bytes.items[text.start..text.end]),
            .attr => |attr| try w.writeAll(declared.attribute(attr.name) orelse generated.bytes.items[attr.fallback.start..attr.fallback.end]),
            .counter => |counter| try counter_styles.write(counter.style, values.counter(counter.name), flow, w),
            .counters => |counter| for (values.counters(counter.name), 0..) |value, i| {
                if (i != 0) try w.writeAll(generated.bytes.items[counter.separator.start..counter.separator.end]);
                try counter_styles.write(counter.style, value, flow, w);
            },
            .quote => |quote| try w.writeAll(values.quote(quote)),
            .picture => {},
        }
    }
}

/// Whether a `var()` leaves how long the text of `content` is open.
fn isOpen(generated: *const Generated, content: Content) bool {
    return switch (content) {
        .none, .normal, .text => false,
        .inherited, .substituted => true,
        .parts => |range| generated.are_quotes_open and generated.hasQuotes(range),
    };
}

/// The room a box's text needs for `content` on an element that declares
/// `declared`: its text, or what its parts may write, at most `max_room`.
fn roomOf(generated: *const Generated, content: Content, declared: Tape.Declared) ?usize {
    const range = switch (content) {
        .none, .normal => return null,
        .text => |text| return text.len(),
        // What the element's custom properties or the elements around it hold
        // is known only once the body has run, and `writeText` makes more room
        // then.
        .inherited, .substituted => return open_room,
        .parts => |range| range,
    };
    var room: usize = 0;
    for (generated.parts.items[range.start..range.end]) |part| {
        room += switch (part) {
            .text => |text| text.len(),
            .attr => |attr| if (declared.attribute(attr.name)) |value| value.len else attr.fallback.len(),
            .counter => |counter| generated.counter_styles.room(counter.style),
            // Room for eight counters deep, which is cut past that.
            .counters => |counter| 8 * (generated.counter_styles.room(counter.style) + counter.separator.len()),
            .quote => generated.quote_room,
            .picture => 0,
        };
    }
    return @min(room, max_room);
}

/// The boxes that the entries of `index` filed under the keys of an element
/// that declares `declared` may give it, as `Ui` declares them. A marker
/// comes only to an element that may be a list item, with room for what
/// `list-style-type` may give it and for the `content` of its rules.
pub fn plan(generated: *const Generated, index: *const Index, declared: Tape.Declared) Plan {
    var planner: Planner = .{ .generated = generated, .index = index, .declared = declared };
    index.generated.reach(declared, &planner) catch |err| switch (err) {};
    if (planner.plan.before) |*before| before.is_item = planner.is_before_item;
    if (planner.plan.after) |*after| after.is_item = planner.is_after_item;
    if (!index.generated.mayBeItem(declared)) {
        planner.plan.marker = null;
        return planner.plan;
    }
    const room = @max(planner.marker_room, generated.marker_room);
    const is_open = generated.is_marker_open or (if (planner.plan.marker) |marker| marker.is_open else false);
    const pictures: u8 = if (generated.list_pictures.count() != 0) 1 else if (planner.plan.marker) |marker| marker.pictures else 0;
    planner.plan.marker = .{ .text = blanks[0..if (is_open) @max(room, open_room) else room], .is_open = is_open, .pictures = pictures };
    return planner.plan;
}

/// The marker of a generated box that may be a list item, as `Ui` declares it:
/// with room for what `list-style-type` may give it, and none for a picture.
pub fn itemMarker(generated: *const Generated) Plan.Box {
    const room = generated.marker_room;
    return .{ .text = blanks[0..if (generated.is_marker_open) @max(room, open_room) else room], .is_open = generated.is_marker_open };
}

const Planner = struct {
    generated: *const Generated,
    index: *const Index,
    declared: Tape.Declared,
    plan: Plan = .{},
    marker_room: usize = 0,
    is_before_item: bool = false,
    is_after_item: bool = false,

    pub fn visit(planner: *Planner, filing: @import("../match/Generated.zig").Filing) error{}!void {
        // The marker of a generated box has the room that `itemMarker` gives,
        // which grows with its text.
        if (filing.around != null) return;
        const box = switch (filing.generated) {
            .before => &planner.plan.before,
            .after => &planner.plan.after,
            .marker => &planner.plan.marker,
        };
        if (filing.is_item) switch (filing.generated) {
            .before => planner.is_before_item = true,
            .after => planner.is_after_item = true,
            .marker => {},
        };
        const run = planner.generated.runs[planner.index.entries[filing.entry].rule];
        for (planner.generated.declarations[run.start..run.end]) |declaration| {
            const room = planner.generated.roomOf(declaration.content, planner.declared) orelse continue;
            // A rule that sets no `content`, as a reset of every box does,
            // makes none.
            if (box.* == null) box.* = .{};
            if (planner.generated.isOpen(declaration.content)) box.*.?.is_open = true;
            const most: u8 = if (filing.generated == .marker) 1 else max_pictures;
            box.*.?.pictures = @max(box.*.?.pictures, @min(planner.generated.picturesOf(declaration.content), most));
            if (filing.generated == .marker) planner.marker_room = @max(planner.marker_room, room);
            const longest: usize = if (box.*.?.text) |held| held.len else 0;
            if (room > longest) {
                box.*.?.text = planner.generated.textOf(declaration.content) orelse blanks[0..room];
            }
        }
    }
};

/// The room of each generated box's text in one view's tape: how many bytes
/// its text child holds where the body declared it or `writeText` made more,
/// which the cascade writes the winner's text into. Kept from the restyle
/// after a run of the body for the restyles with no body after it, in
/// declaration order.
pub const Rooms = struct {
    list: std.ArrayList(Room) = .empty,

    pub const Room = struct {
        /// The text child, as an index into the tape's `nodes`.
        node: u32,
        len: u32,
    };

    pub fn deinit(rooms: *Rooms, gpa: Allocator) void {
        rooms.list.deinit(gpa);
    }

    /// The room of the text at `node`, or 0 for a text whose room is not
    /// kept.
    pub fn of(rooms: *const Rooms, node: u32) u32 {
        const at = std.sort.binarySearch(Room, rooms.list.items, node, orderRoom) orelse return 0;
        return rooms.list.items[at].len;
    }

    /// Makes the room of the text at `node`, which `run` of `tape` holds, at
    /// least `len` bytes, and twice what it was, so that a text that grows
    /// from restyle to restyle moves few times. Returns the room it has then,
    /// which stays 0 for a text whose room is not kept.
    noinline fn grow(rooms: *Rooms, gpa: Allocator, tape: *Tape, node: u32, run: *Tape.Text, len: u32) Allocator.Error!u32 {
        const at = std.sort.binarySearch(Room, rooms.list.items, node, orderRoom) orelse return 0;
        const room = &rooms.list.items[at];
        const new_len = @min(@max(len, 2 * room.len), max_room);
        const start: u32 = @intCast(tape.bytes.items.len);
        try tape.bytes.appendSlice(gpa, blanks[0..new_len]);
        run.start = start;
        run.len = 0;
        room.len = new_len;
        return new_len;
    }

    fn orderRoom(node: u32, room: Room) std.math.Order {
        return std.math.order(node, room.node);
    }
};

/// Writes `text` into the text child of the generated box at `node` of
/// `tape`, whose room `rooms` holds and makes larger for a longer text, up to
/// `max_room`, past which the text is cut. Returns whether the text changed.
/// A box with no text child shows none.
pub fn writeText(gpa: Allocator, tape: *Tape, rooms: *Rooms, node: u32, text: []const u8) Allocator.Error!bool {
    const nodes = tape.nodes.slice();
    const child = node + 1;
    if (nodes.items(.end)[node] <= child or nodes.items(.kind)[child] != .text) return false;
    return writeInto(gpa, tape, rooms, child, text);
}

/// Writes the parts in `range` into the texts of the line of pictures inside
/// the generated box at `node` of `tape`, as `writeParts` and `writeText` do,
/// each run of parts between two pictures into a text of its own. An empty
/// range empties those texts and leaves the one before the line, which shows
/// what has no picture. Returns whether a text changed.
pub noinline fn writeRuns(generated: *const Generated, gpa: Allocator, tape: *Tape, rooms: *Rooms, node: u32, range: Sheet.Range, declared: Tape.Declared, values: anytype, flow: logical.Flow) Allocator.Error!bool {
    const end = tape.nodes.items(.end)[node];
    var is_changed = range.len() != 0 and try writeInto(gpa, tape, rooms, node + 1, "");
    // Past the text child, the box of the line and its anchor.
    var child = node + 4;
    var start = range.start;
    while (child < end) : (child += 2) {
        var at = start;
        while (at < range.end and generated.parts.items[at] != .picture) at += 1;
        // The texts past the last picture that shows take the rest.
        if (child + 2 >= end) at = range.end;
        var buffer: [max_room]u8 = undefined;
        var w: Writer = .fixed(&buffer);
        // A text longer than its room is cut, so a full buffer is no failure.
        generated.writeParts(.{ .start = start, .end = at }, declared, values, flow, &w) catch {};
        if (try writeInto(gpa, tape, rooms, child, w.buffered())) is_changed = true;
        start = @min(at + 1, range.end);
    }
    return is_changed;
}

/// `writeText` for the text at `child`, inside a generated box.
fn writeInto(gpa: Allocator, tape: *Tape, rooms: *Rooms, child: u32, text: []const u8) Allocator.Error!bool {
    const nodes = tape.nodes.slice();
    const run = &tape.texts.items[nodes.items(.payload)[child]];
    var room = rooms.of(child);
    if (text.len > room and room < max_room) room = try rooms.grow(gpa, tape, child, run, @intCast(@min(text.len, max_room)));
    const len: u32 = @intCast(@min(text.len, room));
    const shown = tape.bytes.items[run.start..][0..len];
    // An empty text makes no line (css-inline-3 §2.1).
    const max_lines: ?u32 = if (len == 0) 0 else null;
    const declared_lines = if (run.declared.is_clamped) null else run.max_lines;
    if (run.len == len and declared_lines == max_lines and std.mem.eql(u8, shown, text[0..len])) return false;
    @memcpy(shown, text[0..len]);
    run.unwrap();
    run.len = len;
    run.max_lines = max_lines;
    // The line the text was shaped into and its size are of other bytes.
    run.line = .none;
    run.has_content = false;
    return true;
}

const testing = std.testing;
const examples = @import("examples.zig");

test "a text written after a child whose ::after box holds a text keeps its own text" {
    const root: examples.Element = .{ .children = &.{
        .{ .box = .{ .id = .named("outer") }, .children = &.{
            .{ .box = .{ .classes = examples.classes(&.{"tagged"}) }, .text = "inner" },
        }, .text = "after" },
    } };
    var window = try examples.open(&root,
        \\.tagged::after { content: "!" }
    );
    defer window.deinit();
    const core = &window.core;
    const tape = &core.views.items(.tape)[0];
    const nodes = tape.nodes.slice();
    const outer = examples.find(&window, .named("outer"));
    // The outer element's own text is its last child but the inner one.
    var last: u32 = outer + 1;
    var child = outer + 1;
    while (child < nodes.items(.end)[outer]) : (child = nodes.items(.end)[child]) last = child;
    try testing.expectEqual(Tape.Kind.text, nodes.items(.kind)[last]);
    try testing.expectEqualStrings("after", tape.textBytes(tape.texts.items[nodes.items(.payload)[last]]));
}

test "an ::after box stays inside its element, whose child has a ::before box and no other" {
    const root: examples.Element = .{ .children = &.{
        .{ .box = .{ .id = .named("outer"), .classes = examples.classes(&.{"closed"}) }, .children = &.{
            .{ .box = .{ .classes = examples.classes(&.{"opened"}) } },
        } },
        .{ .box = .{ .id = .named("next") } },
    } };
    var window = try examples.open(&root,
        \\.closed::after { content: "]" }
        \\.opened::before { content: "[" }
    );
    defer window.deinit();
    try testing.expectEqualStrings("]", shownBy(&window, .named("outer"), .after));
    const nodes = window.core.views.items(.tape)[0].nodes.slice();
    try testing.expectEqual(examples.find(&window, .named("next")), nodes.items(.end)[examples.find(&window, .named("outer"))]);
    try testing.expectEqual(nodes.len, nodes.items(.end)[0]);
}

/// The text of the box `which` of the element named `id` of the root view.
fn shownBy(window: *const @import("../../testing.zig").Window, id: Tape.Id, which: Tape.Generated) []const u8 {
    const tape = &window.core.views.items(.tape)[0];
    const nodes = tape.nodes.slice();
    const box = Tape.generatedBoxes(nodes, examples.find(window, id))[@backingInt(which)].?;
    return tape.textBytes(tape.texts.items[nodes.items(.payload)[box + 1]]);
}

test "the nearer @scope root decides the content of ::before and ::after, though its rule comes first (css-cascade-6 §cascade-proximity)" {
    const box: examples.Element = .{ .box = .{ .classes = examples.classes(&.{"box"}) } };
    const root: examples.Element = .{ .children = &.{
        .{ .box = .{ .classes = examples.classes(&.{"light"}) }, .children = &.{
            .{ .box = .{ .classes = examples.classes(&.{"dark"}) }, .children = &.{
                .{ .box = .{ .id = .named("in-dark"), .classes = box.box.classes } },
            } },
        } },
        .{ .box = .{ .classes = examples.classes(&.{"dark"}) }, .children = &.{
            .{ .box = .{ .classes = examples.classes(&.{"light"}) }, .children = &.{
                .{ .box = .{ .id = .named("in-light"), .classes = box.box.classes } },
            } },
        } },
    } };
    var window = try examples.open(&root,
        \\@scope (.dark) { .box::before { content: "dark" } .box::after { content: "D" } }
        \\@scope (.light) { .box::before { content: "light" } .box::after { content: "L" } }
    );
    defer window.deinit();
    try testing.expectEqualStrings("dark", shownBy(&window, .named("in-dark"), .before));
    try testing.expectEqualStrings("D", shownBy(&window, .named("in-dark"), .after));
    try testing.expectEqualStrings("light", shownBy(&window, .named("in-light"), .before));
    try testing.expectEqualStrings("L", shownBy(&window, .named("in-light"), .after));
}
