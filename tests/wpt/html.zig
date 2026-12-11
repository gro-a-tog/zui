//! HTML pages read into a `Document`, by the parts of the HTML standard's
//! tokenizer (§13.2.5) and tree builder (§13.2.6) that the CSS reference
//! tests of web-platform-tests need. The forge has no HTML parser, so this
//! is written by the standard.
//!
//! What it does as the standard says: newlines normalized (§13.2.3.5);
//! start and end tags with their names lowercased, attributes in every
//! quoting, the first of a repeated name kept, and self-closing tags;
//! comments, doctypes and bogus comments; character references, named,
//! decimal and hexadecimal, with the historical rule for a name without its
//! `;` in an attribute; the raw text of `style`, `script`, `xmp`, `iframe`,
//! `noembed`, `noframes` and `noscript`, and the escapable raw text of
//! `title` and `textarea`; `html`, `head` and `body` made where the page
//! leaves them out; the elements of the head; `p` closed by the blocks that
//! close it, `li`, `dd` and `dt` by their siblings, headings by headings;
//! void elements; the newline after `<pre>`, `<listing>` and `<textarea>`;
//! `</p>` with no `p` open making an empty one; `</br>` read as `<br>`;
//! "any other end tag" closing what it names unless a special element is
//! in the way; tables with their sections and rows made where the page
//! leaves them out; and `svg` and `math` elements in their own namespaces,
//! where a self-closing tag closes.
//!
//! Where it departs, each of which a test of the CSS tests rarely meets:
//!
//! - No list of active formatting elements, so misnested formatting tags,
//!   `<b><i></b></i>`, are not repaired by the adoption agency algorithm
//!   (§13.2.6.4.7), and a formatting element is not reopened in the next
//!   block. An `a` inside an open `a` closes the outer one.
//! - No foster parenting: text and elements that a table holds outside its
//!   cells stay where they are, inside the table, where the standard moves
//!   them in front of it (§13.2.6.1).
//! - Elements of the head that come after it go where they are, which for
//!   elements that show nothing changes nothing.
//! - The page's encoding is taken as UTF-8.
//! - Quirks mode is found from the doctype, but only reported: every page
//!   lays out as in no-quirks mode.
//!
//! The tokenizer is modelled on std/zig/tokenizer.zig, a struct over the
//! source whose `next` returns the next token. The tree builder is modelled
//! on std/zig/Parse.zig, a struct that walks the tokens and appends to the
//! lists of the result.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Document = @import("Document.zig");
const entities = @import("entities.zig");
const Index = Document.Index;

/// Reads `source`, an HTML page, into a document.
pub fn parse(gpa: Allocator, source: []const u8) Allocator.Error!Document {
    const normalized = try normalizeNewlines(gpa, source);
    defer gpa.free(normalized);
    var tokenizer: Tokenizer = .init(gpa, normalized);
    defer tokenizer.deinit();
    var builder: TreeBuilder = .{ .tokenizer = &tokenizer, .b = .init(gpa) };
    defer builder.b.deinit();
    try builder.run();
    var document = try builder.b.finish(false);
    document.is_quirks = builder.is_quirks;
    return document;
}

/// The source with each CR LF pair and each lone CR made a LF (§13.2.3.5),
/// and the byte order mark dropped.
fn normalizeNewlines(gpa: Allocator, source: []const u8) Allocator.Error![]u8 {
    const body = if (std.mem.startsWith(u8, source, "\xEF\xBB\xBF")) source[3..] else source;
    var out: std.ArrayList(u8) = try .initCapacity(gpa, body.len);
    var i: usize = 0;
    while (i < body.len) : (i += 1) {
        if (body[i] == '\r') {
            out.appendAssumeCapacity('\n');
            if (i + 1 < body.len and body[i + 1] == '\n') i += 1;
        } else out.appendAssumeCapacity(body[i]);
    }
    return out.toOwnedSlice(gpa);
}

pub const Tokenizer = struct {
    gpa: Allocator,
    source: []const u8,
    index: usize = 0,
    /// What the next text is: set by the tree builder after the start tag of
    /// an element whose text is raw (§13.2.5.2 to §13.2.5.5).
    content: Content = .data,
    /// The name whose end tag ends raw text, the "appropriate end tag".
    raw_end: []const u8 = "",
    name: std.ArrayList(u8) = .empty,
    text: std.ArrayList(u8) = .empty,
    attribute_bytes: std.ArrayList(u8) = .empty,
    attribute_spans: std.ArrayList([2]Document.Span) = .empty,
    attributes: std.ArrayList(Document.Raw) = .empty,

    pub const Content = enum { data, rcdata, rawtext, plaintext };

    pub const Token = union(enum) {
        doctype: Doctype,
        start_tag: Tag,
        end_tag: Tag,
        /// A run of text with its character references replaced.
        text: []const u8,
        eof,
    };

    /// A tag. Its slices are good until the next call of `next`.
    pub const Tag = struct {
        name: []const u8,
        attributes: []const Document.Raw = &.{},
        is_self_closing: bool = false,
    };

    pub const Doctype = struct {
        is_quirks: bool,
    };

    pub fn init(gpa: Allocator, source: []const u8) Tokenizer {
        return .{ .gpa = gpa, .source = source };
    }

    pub fn deinit(t: *Tokenizer) void {
        t.name.deinit(t.gpa);
        t.text.deinit(t.gpa);
        t.attribute_bytes.deinit(t.gpa);
        t.attribute_spans.deinit(t.gpa);
        t.attributes.deinit(t.gpa);
        t.* = undefined;
    }

    pub fn next(t: *Tokenizer) Allocator.Error!Token {
        while (true) {
            if (t.index >= t.source.len) return .eof;
            switch (t.content) {
                .plaintext => {
                    const rest = t.source[t.index..];
                    t.index = t.source.len;
                    return .{ .text = rest };
                },
                .rcdata, .rawtext => {
                    const stop = t.findRawEnd();
                    const raw = t.source[t.index..stop];
                    const is_escapable = t.content == .rcdata;
                    t.index = stop;
                    t.content = .data;
                    if (raw.len == 0) continue;
                    if (!is_escapable) return .{ .text = raw };
                    t.text.clearRetainingCapacity();
                    try t.appendDecoded(&t.text, raw, false);
                    return .{ .text = t.text.items };
                },
                .data => {},
            }
            const c = t.source[t.index];
            if (c != '<') return t.readText();
            const rest = t.source[t.index..];
            if (std.mem.startsWith(u8, rest, "<!--")) {
                t.skipComment();
                continue;
            }
            if (rest.len >= 9 and std.ascii.eqlIgnoreCase(rest[0..9], "<!doctype")) return .{ .doctype = t.readDoctype() };
            if (std.mem.startsWith(u8, rest, "<!") or std.mem.startsWith(u8, rest, "<?")) {
                t.skipBogusComment(2);
                continue;
            }
            if (std.mem.startsWith(u8, rest, "</")) {
                if (rest.len > 2 and std.ascii.isAlphabetic(rest[2])) {
                    t.index += 2;
                    const tag = try t.readTag();
                    return .{ .end_tag = tag };
                }
                if (rest.len > 2 and rest[2] == '>') {
                    t.index += 3;
                    continue;
                }
                if (rest.len > 2) {
                    t.skipBogusComment(2);
                    continue;
                }
            }
            if (rest.len > 1 and std.ascii.isAlphabetic(rest[1])) {
                t.index += 1;
                const tag = try t.readTag();
                return .{ .start_tag = tag };
            }
            // A `<` that starts no tag is text.
            return t.readText();
        }
    }

    /// Where the raw text from `index` ends: at `</` and the appropriate end
    /// tag's name followed by white space, `/` or `>`, or at the end.
    fn findRawEnd(t: *const Tokenizer) usize {
        var at = t.index;
        while (std.mem.findPos(u8, t.source, at, "</")) |found| {
            const name_start = found + 2;
            const name_end = name_start + t.raw_end.len;
            if (name_end <= t.source.len and std.ascii.eqlIgnoreCase(t.source[name_start..name_end], t.raw_end)) {
                if (name_end == t.source.len or isTagEnd(t.source[name_end])) return found;
            }
            at = found + 2;
        }
        return t.source.len;
    }

    fn readText(t: *Tokenizer) Allocator.Error!Token {
        // A `<` that starts no tag goes into the run, so the run starts
        // past it.
        const end = std.mem.findScalarPos(u8, t.source, t.index + 1, '<') orelse t.source.len;
        const raw = t.source[t.index..end];
        t.index = end;
        if (std.mem.findScalar(u8, raw, '&') == null) return .{ .text = raw };
        t.text.clearRetainingCapacity();
        try t.appendDecoded(&t.text, raw, false);
        return .{ .text = t.text.items };
    }

    /// Skips a comment from `<!--` past its `-->`, or to the end. `<!-->`
    /// and `<!--->` end at once, and so does `--!>` (§13.2.5.43 to .52).
    fn skipComment(t: *Tokenizer) void {
        const start = t.index + 4;
        if (std.mem.startsWith(u8, t.source[start..], ">")) {
            t.index = start + 1;
            return;
        }
        if (std.mem.startsWith(u8, t.source[start..], "->")) {
            t.index = start + 2;
            return;
        }
        var at = start;
        while (std.mem.findPos(u8, t.source, at, "--")) |found| {
            const after = t.source[found + 2 ..];
            if (std.mem.startsWith(u8, after, ">")) {
                t.index = found + 3;
                return;
            }
            if (std.mem.startsWith(u8, after, "!>")) {
                t.index = found + 4;
                return;
            }
            at = found + 1;
        }
        t.index = t.source.len;
    }

    /// Skips a bogus comment past the next `>` (§13.2.5.41).
    fn skipBogusComment(t: *Tokenizer, skip: usize) void {
        const end = std.mem.findScalarPos(u8, t.source, t.index + skip, '>') orelse {
            t.index = t.source.len;
            return;
        };
        t.index = end + 1;
    }

    /// Reads a doctype past its `>`, and finds whether it asks for quirks
    /// mode, by the parts of §13.2.6.4.1 that pages of the CSS tests write:
    /// a name other than `html`, and the public identifiers of HTML before
    /// 4.01 and of 4.01's transitional and frameset DTDs with no system
    /// identifier.
    fn readDoctype(t: *Tokenizer) Doctype {
        const start = t.index + "<!doctype".len;
        const end = std.mem.findScalarPos(u8, t.source, start, '>') orelse t.source.len;
        t.index = @min(end + 1, t.source.len);
        const inside = std.mem.trim(u8, t.source[start..end], " \t\n\x0c");
        var words = std.mem.tokenizeAny(u8, inside, " \t\n\x0c");
        const doctype_name = words.next() orelse return .{ .is_quirks = true };
        if (!std.ascii.eqlIgnoreCase(doctype_name, "html")) return .{ .is_quirks = true };
        const public_at = std.ascii.findIgnoreCase(inside, "public") orelse return .{ .is_quirks = false };
        const ids = inside[public_at + "public".len ..];
        const public_id = quoted(ids) orelse return .{ .is_quirks = true };
        const after_public = ids[std.mem.findScalar(u8, ids, public_id.quote).? + 1 + public_id.value.len + 1 ..];
        const has_system = quoted(after_public) != null;
        const lower_prefixes = [_][]const u8{ "-//w3c//dtd html 3", "-//w3c//dtd html 2", "-//ietf//dtd html" };
        for (lower_prefixes) |prefix| {
            if (std.ascii.startsWithIgnoreCase(public_id.value, prefix)) return .{ .is_quirks = true };
        }
        const without_system = [_][]const u8{ "-//w3c//dtd html 4.01 transitional//", "-//w3c//dtd html 4.01 frameset//" };
        for (without_system) |prefix| {
            if (!has_system and std.ascii.startsWithIgnoreCase(public_id.value, prefix)) return .{ .is_quirks = true };
        }
        return .{ .is_quirks = false };
    }

    const Quoted = struct { value: []const u8, quote: u8 };

    fn quoted(bytes: []const u8) ?Quoted {
        const open_at = std.mem.findAny(u8, bytes, "\"'") orelse return null;
        const quote = bytes[open_at];
        const close_at = std.mem.findScalarPos(u8, bytes, open_at + 1, quote) orelse return null;
        return .{ .value = bytes[open_at + 1 .. close_at], .quote = quote };
    }

    /// Reads a tag's name and attributes from its first letter past its `>`,
    /// as §13.2.5.8 to §13.2.5.40 read them.
    fn readTag(t: *Tokenizer) Allocator.Error!Tag {
        t.name.clearRetainingCapacity();
        t.attribute_bytes.clearRetainingCapacity();
        t.attribute_spans.clearRetainingCapacity();
        const s = t.source;
        while (t.index < s.len and !isTagEnd(s[t.index])) : (t.index += 1) {
            try t.name.append(t.gpa, std.ascii.toLower(s[t.index]));
        }
        var is_self_closing = false;
        while (t.index < s.len) {
            const c = s[t.index];
            if (isSpace(c)) {
                t.index += 1;
                continue;
            }
            if (c == '>') {
                t.index += 1;
                break;
            }
            if (c == '/') {
                t.index += 1;
                if (t.index < s.len and s[t.index] == '>') {
                    is_self_closing = true;
                    t.index += 1;
                    break;
                }
                continue;
            }
            try t.readAttribute();
        }
        t.attributes.clearRetainingCapacity();
        for (t.attribute_spans.items) |spans| {
            try t.attributes.append(t.gpa, .{ .name = spans[0].of(t.attribute_bytes.items), .value = spans[1].of(t.attribute_bytes.items) });
        }
        return .{ .name = t.name.items, .attributes = t.attributes.items, .is_self_closing = is_self_closing };
    }

    fn readAttribute(t: *Tokenizer) Allocator.Error!void {
        const s = t.source;
        const name_start: u32 = @intCast(t.attribute_bytes.items.len);
        // The first character of a name may be `=` (§13.2.5.32).
        var first = true;
        while (t.index < s.len) : (t.index += 1) {
            const c = s[t.index];
            if (isSpace(c) or c == '/' or c == '>' or (c == '=' and !first)) break;
            try t.attribute_bytes.append(t.gpa, std.ascii.toLower(c));
            first = false;
        }
        const name: Document.Span = .{ .start = name_start, .len = @intCast(t.attribute_bytes.items.len - name_start) };
        while (t.index < s.len and isSpace(s[t.index])) t.index += 1;
        var value: Document.Span = .{ .start = @intCast(t.attribute_bytes.items.len) };
        if (t.index < s.len and s[t.index] == '=') {
            t.index += 1;
            while (t.index < s.len and isSpace(s[t.index])) t.index += 1;
            const raw = if (t.index < s.len and (s[t.index] == '"' or s[t.index] == '\'')) raw: {
                const quote = s[t.index];
                const close_at = std.mem.findScalarPos(u8, s, t.index + 1, quote) orelse s.len;
                const raw = s[t.index + 1 .. close_at];
                t.index = @min(close_at + 1, s.len);
                break :raw raw;
            } else raw: {
                const start = t.index;
                while (t.index < s.len and !isSpace(s[t.index]) and s[t.index] != '>') t.index += 1;
                break :raw s[start..t.index];
            };
            try t.appendDecoded(&t.attribute_bytes, raw, true);
            value.len = @intCast(t.attribute_bytes.items.len - value.start);
        }
        try t.attribute_spans.append(t.gpa, .{ name, value });
    }

    /// Appends `raw` to `out` with its character references replaced
    /// (§13.2.5.72 to §13.2.5.80). In an attribute, a name that ends with no
    /// `;` before `=` or a letter or digit is no reference, as the standard
    /// keeps old URLs whole.
    fn appendDecoded(t: *Tokenizer, out: *std.ArrayList(u8), raw: []const u8, is_attribute: bool) Allocator.Error!void {
        var i: usize = 0;
        while (i < raw.len) {
            const amp = std.mem.findScalarPos(u8, raw, i, '&') orelse {
                try out.appendSlice(t.gpa, raw[i..]);
                return;
            };
            try out.appendSlice(t.gpa, raw[i..amp]);
            i = amp + 1;
            if (i < raw.len and raw[i] == '#') {
                if (numericReference(raw[i + 1 ..])) |found| {
                    try appendCodepoint(t.gpa, out, found.char);
                    i += 1 + found.len;
                    continue;
                }
                try out.append(t.gpa, '&');
                continue;
            }
            if (entities.longest(raw[i..])) |found| {
                const ends_named = raw[i + found.len - 1] == ';';
                const after = i + found.len;
                const is_kept_whole = is_attribute and !ends_named and after < raw.len and (raw[after] == '=' or std.ascii.isAlphanumeric(raw[after]));
                if (!is_kept_whole) {
                    try appendCodepoint(t.gpa, out, found.char);
                    i = after;
                    continue;
                }
            }
            try out.append(t.gpa, '&');
        }
    }
};

/// The character a numeric reference stands for, from the bytes after its
/// `#`, and how many bytes it takes with its `;`, or null when no digit
/// follows (§13.2.5.75 to §13.2.5.80).
fn numericReference(bytes: []const u8) ?struct { char: u21, len: usize } {
    var at: usize = 0;
    var base: u8 = 10;
    if (at < bytes.len and (bytes[at] == 'x' or bytes[at] == 'X')) {
        base = 16;
        at += 1;
    }
    const digits_start = at;
    var value: u32 = 0;
    while (at < bytes.len) : (at += 1) {
        const digit = std.fmt.charToDigit(bytes[at], base) catch break;
        value = @min(value *| base +| digit, 0x110000);
    }
    if (at == digits_start) return null;
    if (at < bytes.len and bytes[at] == ';') at += 1;
    return .{ .char = numericChar(value), .len = at };
}

/// The character of a numeric reference's value, with the replacements of
/// §13.2.5.80: no character, a surrogate and a value past Unicode become
/// U+FFFD, and a C1 control the windows-1252 character browsers gave it.
fn numericChar(value: u32) u21 {
    if (value == 0 or value > 0x10ffff or (value >= 0xd800 and value <= 0xdfff)) return 0xfffd;
    if (value >= 0x80 and value <= 0x9f) {
        const windows_1252 = [32]u21{
            0x20ac, 0x81,   0x201a, 0x0192, 0x201e, 0x2026, 0x2020, 0x2021, 0x02c6, 0x2030, 0x0160, 0x2039, 0x0152, 0x8d, 0x017d, 0x8f,
            0x90,   0x2018, 0x2019, 0x201c, 0x201d, 0x2022, 0x2013, 0x2014, 0x02dc, 0x2122, 0x0161, 0x203a, 0x0153, 0x9d, 0x017e, 0x0178,
        };
        return windows_1252[value - 0x80];
    }
    return @intCast(value);
}

fn appendCodepoint(gpa: Allocator, out: *std.ArrayList(u8), char: u21) Allocator.Error!void {
    var buffer: [4]u8 = undefined;
    const length = std.unicode.utf8Encode(char, &buffer) catch std.unicode.utf8Encode(0xfffd, &buffer) catch unreachable;
    try out.appendSlice(gpa, buffer[0..length]);
}

fn isSpace(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\x0c';
}

fn isTagEnd(c: u8) bool {
    return isSpace(c) or c == '/' or c == '>';
}

fn isOneOf(name: []const u8, comptime names: []const []const u8) bool {
    inline for (names) |candidate| if (std.mem.eql(u8, name, candidate)) return true;
    return false;
}

/// Elements that close an open `p` when they start (§13.2.6.4.7).
const closes_p = [_][]const u8{
    "address", "article", "aside",  "blockquote", "center", "details", "dialog", "dir", "div",    "dl",      "fieldset", "figcaption", "figure",
    "footer",  "header",  "hgroup", "main",       "menu",   "nav",     "ol",     "p",   "search", "section", "summary",  "ul",
};
const headings = [_][]const u8{ "h1", "h2", "h3", "h4", "h5", "h6" };
const voids = [_][]const u8{ "area", "base", "basefont", "bgsound", "br", "col", "embed", "frame", "hr", "img", "image", "input", "keygen", "link", "meta", "param", "source", "track", "wbr" };
/// Elements of the head, which the body takes in place too (§13.2.6.4.4).
const head_elements = [_][]const u8{ "base", "basefont", "bgsound", "link", "meta", "noframes", "script", "style", "template", "title", "noscript" };
/// The elements whose end tag the standard leaves implied (§13.2.6.3).
const implied_end = [_][]const u8{ "dd", "dt", "li", "optgroup", "option", "p", "rb", "rp", "rt", "rtc" };
/// The special category of §13.2.4.2, which "any other end tag" does not
/// close past.
const special = [_][]const u8{
    "address", "applet",   "area",     "article",  "aside",     "base",    "basefont", "bgsound", "blockquote", "body",     "br",         "button",  "caption",  "center",
    "col",     "colgroup", "dd",       "details",  "dir",       "div",     "dl",       "dt",      "embed",      "fieldset", "figcaption", "figure",  "footer",   "form",
    "frame",   "frameset", "h1",       "h2",       "h3",        "h4",      "h5",       "h6",      "head",       "header",   "hgroup",     "hr",      "html",     "iframe",
    "img",     "input",    "keygen",   "li",       "link",      "listing", "main",     "marquee", "menu",       "meta",     "nav",        "noembed", "noframes", "noscript",
    "object",  "ol",       "p",        "param",    "plaintext", "pre",     "script",   "search",  "section",    "select",   "source",     "style",   "summary",  "table",
    "tbody",   "td",       "template", "textarea", "tfoot",     "th",      "thead",    "title",   "tr",         "track",    "ul",         "wbr",     "xmp",
};
/// The elements that bound "in scope" (§13.2.4.2).
const scope_markers = [_][]const u8{ "applet", "caption", "html", "table", "td", "th", "marquee", "object", "template" };

const Scope = enum { normal, button, list_item, table };

const TreeBuilder = struct {
    tokenizer: *Tokenizer,
    b: Document.Builder,
    html: ?Index = null,
    head: ?Index = null,
    body: ?Index = null,
    is_head_closed: bool = false,
    is_quirks: bool = true,
    /// Whether the next newline of text is dropped, after `<pre>`,
    /// `<listing>` and `<textarea>`.
    drops_newline: bool = false,

    fn run(tb: *TreeBuilder) Allocator.Error!void {
        while (true) {
            const token = try tb.tokenizer.next();
            switch (token) {
                // A page that ends before its body has one all the same,
                // which `body::before` and the canvas's background read
                // (HTML §13.2.6.4.6, "after head", anything else).
                .eof => return tb.ensureBody(),
                .doctype => |doctype| if (tb.html == null) {
                    tb.is_quirks = doctype.is_quirks;
                },
                .text => |bytes| try tb.text(bytes),
                .start_tag => |tag| try tb.startTag(tag),
                .end_tag => |tag| try tb.endTag(tag.name),
            }
        }
    }

    fn ensureHtml(tb: *TreeBuilder) Allocator.Error!void {
        if (tb.html == null) tb.html = try tb.b.open("html", .html, &.{});
    }

    /// Makes the body, and the html and head before it, where the page left
    /// them out.
    fn ensureBody(tb: *TreeBuilder) Allocator.Error!void {
        if (tb.body != null) return;
        try tb.ensureHtml();
        if (tb.head == null) {
            tb.head = try tb.b.open("head", .html, &.{});
        }
        if (!tb.is_head_closed) {
            tb.b.closeThrough(tb.head.?);
            tb.is_head_closed = true;
        }
        tb.body = try tb.b.open("body", .html, &.{});
    }

    fn currentName(tb: *const TreeBuilder) []const u8 {
        const node = tb.b.current() orelse return "";
        return tb.b.nameOf(node);
    }

    fn isForeign(tb: *const TreeBuilder) bool {
        const node = tb.b.current() orelse return false;
        return tb.b.namespaceOf(node) != .html;
    }

    fn text(tb: *TreeBuilder, raw: []const u8) Allocator.Error!void {
        var bytes = raw;
        if (tb.body == null) {
            // White space before the body is left out, which shows nothing.
            const start = for (bytes, 0..) |c, i| {
                if (!isSpace(c)) break i;
            } else return;
            bytes = bytes[start..];
            if (tb.b.current()) |node| {
                const name = tb.b.nameOf(node);
                if (isOneOf(name, &.{ "style", "script", "title", "noscript", "noframes", "template" })) {
                    try tb.b.appendText(raw);
                    return;
                }
            }
            try tb.ensureBody();
        }
        if (tb.drops_newline) {
            tb.drops_newline = false;
            if (bytes.len != 0 and bytes[0] == '\n') bytes = bytes[1..];
        }
        try tb.b.appendText(bytes);
    }

    fn startTag(tb: *TreeBuilder, tag: Tokenizer.Tag) Allocator.Error!void {
        const name = tag.name;
        tb.drops_newline = false;
        if (std.mem.eql(u8, name, "html")) {
            // The root takes the attributes of its tag (HTML §13.2.6.4.2,
            // "before html"). A second tag adds none, where the standard
            // adds those the root lacks (§13.2.6.4.7).
            if (tb.html == null) tb.html = try tb.b.open("html", .html, tag.attributes);
            return;
        }
        if (tb.body == null) {
            if (std.mem.eql(u8, name, "head") and tb.head == null) {
                try tb.ensureHtml();
                tb.head = try tb.b.open("head", .html, tag.attributes);
                return;
            }
            if (isOneOf(name, &head_elements)) {
                try tb.ensureHtml();
                if (tb.head == null) tb.head = try tb.b.open("head", .html, &.{});
                return tb.insertRaw(tag);
            }
            if (std.mem.eql(u8, name, "body")) {
                try tb.ensureHtml();
                if (tb.head == null) tb.head = try tb.b.open("head", .html, &.{});
                if (!tb.is_head_closed) {
                    tb.b.closeThrough(tb.head.?);
                    tb.is_head_closed = true;
                }
                tb.body = try tb.b.open("body", .html, tag.attributes);
                return;
            }
            try tb.ensureBody();
        }
        if (tb.isForeign()) return tb.insertForeign(tag, tb.b.namespaceOf(tb.b.current().?));
        if (std.mem.eql(u8, name, "body")) return;
        if (tb.tableContext()) |context| if (try tb.startInTable(tag, context)) return;
        if (isOneOf(name, &head_elements)) return tb.insertRaw(tag);
        if (isOneOf(name, &closes_p)) {
            try tb.closeP();
            _ = try tb.b.open(name, .html, tag.attributes);
            return;
        }
        if (isOneOf(name, &headings)) {
            try tb.closeP();
            if (isOneOf(tb.currentName(), &headings)) tb.b.close();
            _ = try tb.b.open(name, .html, tag.attributes);
            return;
        }
        if (isOneOf(name, &.{ "pre", "listing" })) {
            try tb.closeP();
            _ = try tb.b.open(name, .html, tag.attributes);
            tb.drops_newline = true;
            return;
        }
        if (std.mem.eql(u8, name, "form") or std.mem.eql(u8, name, "plaintext") or std.mem.eql(u8, name, "xmp")) {
            try tb.closeP();
            _ = try tb.b.open(name, .html, tag.attributes);
            if (std.mem.eql(u8, name, "plaintext")) tb.tokenizer.content = .plaintext;
            if (std.mem.eql(u8, name, "xmp")) tb.rawText(.rawtext, "xmp");
            return;
        }
        if (std.mem.eql(u8, name, "li")) {
            tb.closeListItem(&.{"li"});
            try tb.closeP();
            _ = try tb.b.open(name, .html, tag.attributes);
            return;
        }
        if (isOneOf(name, &.{ "dd", "dt" })) {
            tb.closeListItem(&.{ "dd", "dt" });
            try tb.closeP();
            _ = try tb.b.open(name, .html, tag.attributes);
            return;
        }
        if (std.mem.eql(u8, name, "button")) {
            if (tb.inScope("button", .normal)) |open_button| tb.b.closeThrough(open_button);
            _ = try tb.b.open(name, .html, tag.attributes);
            return;
        }
        if (std.mem.eql(u8, name, "a")) {
            if (tb.findOpen("a")) |open_a| tb.b.closeThrough(open_a);
            _ = try tb.b.open(name, .html, tag.attributes);
            return;
        }
        if (std.mem.eql(u8, name, "table")) {
            if (!tb.is_quirks) try tb.closeP();
            _ = try tb.b.open(name, .html, tag.attributes);
            return;
        }
        if (std.mem.eql(u8, name, "hr")) try tb.closeP();
        if (isOneOf(name, &voids)) {
            _ = try tb.b.open(if (std.mem.eql(u8, name, "image")) "img" else name, .html, tag.attributes);
            tb.b.close();
            return;
        }
        if (std.mem.eql(u8, name, "textarea")) {
            _ = try tb.b.open(name, .html, tag.attributes);
            tb.rawText(.rcdata, "textarea");
            tb.drops_newline = true;
            return;
        }
        if (isOneOf(name, &.{ "iframe", "noembed" })) {
            _ = try tb.b.open(name, .html, tag.attributes);
            tb.rawText(.rawtext, if (name[0] == 'i') "iframe" else "noembed");
            return;
        }
        if (isOneOf(name, &.{ "optgroup", "option" })) {
            if (std.mem.eql(u8, tb.currentName(), "option")) tb.b.close();
        }
        if (isOneOf(name, &.{ "rb", "rtc" })) {
            if (tb.inScope("ruby", .normal) != null) tb.generateImpliedEnd(null);
        }
        if (isOneOf(name, &.{ "rp", "rt" })) {
            if (tb.inScope("ruby", .normal) != null) tb.generateImpliedEnd("rtc");
        }
        if (std.mem.eql(u8, name, "svg")) return tb.insertForeign(tag, .svg);
        if (std.mem.eql(u8, name, "math")) return tb.insertForeign(tag, .mathml);
        if (isOneOf(name, &.{ "caption", "col", "colgroup", "frame", "head", "tbody", "td", "tfoot", "th", "thead", "tr" })) return;
        _ = try tb.b.open(name, .html, tag.attributes);
    }

    fn insertForeign(tb: *TreeBuilder, tag: Tokenizer.Tag, ns: Document.Namespace) Allocator.Error!void {
        _ = try tb.b.open(tag.name, ns, tag.attributes);
        if (tag.is_self_closing) tb.b.close();
    }

    /// Inserts an element of the head, whose text is raw for `style`,
    /// `script`, `noframes` and `noscript` and escapable for `title`.
    fn insertRaw(tb: *TreeBuilder, tag: Tokenizer.Tag) Allocator.Error!void {
        const name = tag.name;
        _ = try tb.b.open(name, .html, tag.attributes);
        if (isOneOf(name, &voids)) {
            tb.b.close();
            return;
        }
        if (std.mem.eql(u8, name, "title")) return tb.rawText(.rcdata, "title");
        if (std.mem.eql(u8, name, "style")) return tb.rawText(.rawtext, "style");
        if (std.mem.eql(u8, name, "script")) return tb.rawText(.rawtext, "script");
        if (std.mem.eql(u8, name, "noframes")) return tb.rawText(.rawtext, "noframes");
        if (std.mem.eql(u8, name, "noscript")) return tb.rawText(.rawtext, "noscript");
    }

    /// Reads the element's text raw, as the generic raw text and RCDATA
    /// element parsing algorithms of §13.2.6.2 do.
    fn rawText(tb: *TreeBuilder, content: Tokenizer.Content, name: []const u8) void {
        tb.tokenizer.content = content;
        tb.tokenizer.raw_end = name;
    }

    /// Closes a `p` that is open in button scope.
    fn closeP(tb: *TreeBuilder) Allocator.Error!void {
        const p = tb.inScope("p", .button) orelse return;
        tb.generateImpliedEnd("p");
        tb.b.closeThrough(p);
    }

    /// Closes the open `li`, or `dd` and `dt`, that a new one ends, as the
    /// start tags of `li`, `dd` and `dt` do in §13.2.6.4.7.
    fn closeListItem(tb: *TreeBuilder, comptime names: []const []const u8) void {
        var i = tb.b.stack.items.len;
        while (i > 0) {
            i -= 1;
            const node = tb.b.stack.items[i];
            const name = tb.b.nameOf(node);
            if (isOneOf(name, names)) {
                tb.generateImpliedEnd(name);
                tb.b.closeThrough(node);
                return;
            }
            if (isOneOf(name, &special) and !isOneOf(name, &.{ "address", "div", "p" })) return;
        }
    }

    /// Pops each element whose end tag is implied, but `except`.
    fn generateImpliedEnd(tb: *TreeBuilder, except: ?[]const u8) void {
        while (true) {
            const name = tb.currentName();
            if (except) |kept| if (std.mem.eql(u8, name, kept)) return;
            if (!isOneOf(name, &implied_end)) return;
            tb.b.close();
        }
    }

    /// The innermost open element named `name` in the given scope
    /// (§13.2.4.2), or null.
    fn inScope(tb: *const TreeBuilder, name: []const u8, scope: Scope) ?Index {
        var i = tb.b.stack.items.len;
        while (i > 0) {
            i -= 1;
            const node = tb.b.stack.items[i];
            const open_name = tb.b.nameOf(node);
            if (tb.b.namespaceOf(node) == .html and std.mem.eql(u8, open_name, name)) return node;
            const is_marker = switch (scope) {
                .table => isOneOf(open_name, &.{ "html", "table", "template" }),
                .normal => isOneOf(open_name, &scope_markers),
                .button => isOneOf(open_name, &scope_markers) or std.mem.eql(u8, open_name, "button"),
                .list_item => isOneOf(open_name, &scope_markers) or isOneOf(open_name, &.{ "ol", "ul" }),
            };
            if (is_marker or tb.b.namespaceOf(node) != .html) return null;
        }
        return null;
    }

    fn findOpen(tb: *const TreeBuilder, name: []const u8) ?Index {
        var i = tb.b.stack.items.len;
        while (i > 0) {
            i -= 1;
            const node = tb.b.stack.items[i];
            if (std.mem.eql(u8, tb.b.nameOf(node), name)) return node;
            if (isOneOf(tb.b.nameOf(node), &.{ "table", "td", "th", "caption" })) return null;
        }
        return null;
    }

    const TableContext = enum { table, body, row, cell, caption, column_group };

    /// The table mode that the innermost open table element puts the
    /// builder in, as "reset the insertion mode appropriately" finds it
    /// (§13.2.4.1), or null outside every table.
    fn tableContext(tb: *const TreeBuilder) ?TableContext {
        var i = tb.b.stack.items.len;
        while (i > 0) {
            i -= 1;
            const node = tb.b.stack.items[i];
            if (tb.b.namespaceOf(node) != .html) return null;
            const name = tb.b.nameOf(node);
            if (isOneOf(name, &.{ "td", "th" })) return .cell;
            if (std.mem.eql(u8, name, "tr")) return .row;
            if (isOneOf(name, &.{ "tbody", "thead", "tfoot" })) return .body;
            if (std.mem.eql(u8, name, "caption")) return .caption;
            if (std.mem.eql(u8, name, "colgroup")) return .column_group;
            if (std.mem.eql(u8, name, "table")) return .table;
            if (std.mem.eql(u8, name, "html")) return null;
        }
        return null;
    }

    /// Handles a start tag inside a table as the table modes of §13.2.6.4.9
    /// to §13.2.6.4.15 do, and returns whether it did. Tags those modes
    /// leave to the body fall through to it.
    fn startInTable(tb: *TreeBuilder, tag: Tokenizer.Tag, context: TableContext) Allocator.Error!bool {
        const name = tag.name;
        const is_part = isOneOf(name, &.{ "caption", "col", "colgroup", "tbody", "td", "tfoot", "th", "thead", "tr" });
        switch (context) {
            .cell, .caption => {
                if (!is_part) return false;
                // A table part closes the cell or the caption it starts in.
                const closing = if (context == .cell) (tb.inScope("td", .table) orelse tb.inScope("th", .table)) else tb.inScope("caption", .table);
                const node = closing orelse return true;
                tb.generateImpliedEnd(null);
                tb.b.closeThrough(node);
                try tb.startTag(tag);
                return true;
            },
            .column_group => {
                if (std.mem.eql(u8, name, "col")) {
                    _ = try tb.b.open(name, .html, tag.attributes);
                    tb.b.close();
                    return true;
                }
                tb.b.close();
                try tb.startTag(tag);
                return true;
            },
            .table, .body, .row => {},
        }
        if (std.mem.eql(u8, name, "table")) {
            const table = tb.inScope("table", .table) orelse return true;
            tb.b.closeThrough(table);
            try tb.startTag(tag);
            return true;
        }
        if (!is_part) return false;
        if (std.mem.eql(u8, name, "caption") or std.mem.eql(u8, name, "colgroup")) {
            tb.clearTo(&.{"table"});
            _ = try tb.b.open(name, .html, tag.attributes);
            return true;
        }
        if (std.mem.eql(u8, name, "col")) {
            tb.clearTo(&.{"table"});
            _ = try tb.b.open("colgroup", .html, &.{});
            try tb.startTag(tag);
            return true;
        }
        if (isOneOf(name, &.{ "tbody", "thead", "tfoot" })) {
            tb.clearTo(&.{"table"});
            _ = try tb.b.open(name, .html, tag.attributes);
            return true;
        }
        if (std.mem.eql(u8, name, "tr")) {
            if (context == .row) tb.clearTo(&.{ "tbody", "thead", "tfoot", "table" });
            if (context == .table) {
                tb.clearTo(&.{"table"});
                _ = try tb.b.open("tbody", .html, &.{});
            }
            _ = try tb.b.open(name, .html, tag.attributes);
            return true;
        }
        // A cell.
        if (context == .table) {
            tb.clearTo(&.{"table"});
            _ = try tb.b.open("tbody", .html, &.{});
        }
        if (context != .row) _ = try tb.b.open("tr", .html, &.{});
        _ = try tb.b.open(name, .html, tag.attributes);
        return true;
    }

    /// Pops elements until the current one is one of `names` or `html`, as
    /// "clear the stack back to a table context" and its kin do.
    fn clearTo(tb: *TreeBuilder, comptime names: []const []const u8) void {
        while (tb.b.current()) |_| {
            const name = tb.currentName();
            if (isOneOf(name, names) or std.mem.eql(u8, name, "html")) return;
            tb.b.close();
        }
    }

    fn endTag(tb: *TreeBuilder, name: []const u8) Allocator.Error!void {
        tb.drops_newline = false;
        if (tb.body == null) {
            if (std.mem.eql(u8, name, "head")) {
                if (tb.head) |head| if (!tb.is_head_closed) {
                    tb.b.closeThrough(head);
                    tb.is_head_closed = true;
                };
                return;
            }
            if (tb.b.current()) |node| if (std.mem.eql(u8, tb.b.nameOf(node), name) and !std.mem.eql(u8, name, "html")) {
                tb.b.close();
                return;
            };
            if (!isOneOf(name, &.{ "body", "html", "br" })) return;
            try tb.ensureBody();
        }
        if (tb.isForeign()) {
            var i = tb.b.stack.items.len;
            while (i > 0) {
                i -= 1;
                const node = tb.b.stack.items[i];
                if (tb.b.namespaceOf(node) == .html) break;
                if (std.ascii.eqlIgnoreCase(tb.b.nameOf(node), name)) {
                    tb.b.closeThrough(node);
                    return;
                }
            }
        }
        if (isOneOf(name, &.{ "body", "html", "head" })) return;
        if (std.mem.eql(u8, name, "br")) return tb.startTag(.{ .name = "br" });
        if (std.mem.eql(u8, name, "p")) {
            if (tb.inScope("p", .button) == null) {
                _ = try tb.b.open("p", .html, &.{});
                tb.b.close();
                return;
            }
            return tb.closeP();
        }
        if (isOneOf(name, &.{ "table", "tbody", "thead", "tfoot", "tr", "td", "th", "caption", "colgroup" })) {
            const node = tb.inScope(name, .table) orelse return;
            tb.generateImpliedEnd(null);
            tb.b.closeThrough(node);
            return;
        }
        if (isOneOf(name, &closes_p) or isOneOf(name, &.{ "button", "form", "listing", "pre" })) {
            const node = tb.inScope(name, .normal) orelse return;
            tb.generateImpliedEnd(null);
            tb.b.closeThrough(node);
            return;
        }
        if (isOneOf(name, &.{ "dd", "dt" })) {
            const node = tb.inScope(name, .normal) orelse return;
            tb.generateImpliedEnd(name);
            tb.b.closeThrough(node);
            return;
        }
        if (std.mem.eql(u8, name, "li")) {
            const node = tb.inScope("li", .list_item) orelse return;
            tb.generateImpliedEnd("li");
            tb.b.closeThrough(node);
            return;
        }
        if (isOneOf(name, &headings)) {
            var i = tb.b.stack.items.len;
            while (i > 0) {
                i -= 1;
                const node = tb.b.stack.items[i];
                const open_name = tb.b.nameOf(node);
                if (isOneOf(open_name, &headings)) {
                    tb.generateImpliedEnd(null);
                    tb.b.closeThrough(node);
                    return;
                }
                if (isOneOf(open_name, &scope_markers)) return;
            }
            return;
        }
        // Any other end tag (§13.2.6.4.7).
        var i = tb.b.stack.items.len;
        while (i > 0) {
            i -= 1;
            const node = tb.b.stack.items[i];
            const open_name = tb.b.nameOf(node);
            if (std.mem.eql(u8, open_name, name)) {
                tb.generateImpliedEnd(name);
                tb.b.closeThrough(node);
                return;
            }
            if (isOneOf(open_name, &special)) return;
        }
    }
};

const testing = std.testing;

/// The tree of `document` as one line per node, indented by depth, for a
/// test to compare with what it expects.
fn dump(document: *const Document, out: *std.Io.Writer) std.Io.Writer.Error!void {
    var node: Index = 0;
    while (node < document.len()) : (node += 1) {
        var depth: usize = 0;
        var up = node;
        while (document.parent(up)) |p| : (up = p) depth += 1;
        try out.splatByteAll(' ', depth * 2);
        switch (document.kind(node)) {
            .element => {
                try out.print("<{s}", .{document.name(node)});
                for (document.attributesOf(node)) |item| try out.print(" {s}=\"{s}\"", .{ item.name.of(document.bytes), item.value.of(document.bytes) });
                try out.writeAll(">\n");
            },
            .text => try out.print("\"{f}\"\n", .{std.zig.fmtString(document.text(node))}),
        }
    }
}

fn expectTree(source: []const u8, expected: []const u8) !void {
    var document = try parse(testing.allocator, source);
    defer document.deinit(testing.allocator);
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    try dump(&document, &out.writer);
    try testing.expectEqualStrings(expected, out.written());
}

test "html, head and body are made where a page leaves them out" {
    try expectTree(
        \\<!DOCTYPE html>
        \\<title>A &amp; B</title>
        \\<link rel=match href="ref.html">
        \\<style>p > a { color: red }</style>
        \\<p class=x>One<p>Two &lt; three
    ,
        \\<html>
        \\  <head>
        \\    <title>
        \\      "A & B"
        \\    <link rel="match" href="ref.html">
        \\    <style>
        \\      "p > a { color: red }"
        \\  <body>
        \\    <p class="x">
        \\      "One"
        \\    <p>
        \\      "Two < three"
        \\
    );
}

test "the root keeps the attributes of its tag, and a page with no content has a body" {
    try expectTree(
        \\<!DOCTYPE html>
        \\<html class="a b" style="background: green">
        \\<style>p { color: red }</style>
    ,
        \\<html class="a b" style="background: green">
        \\  <head>
        \\    <style>
        \\      "p { color: red }"
        \\  <body>
        \\
    );
}

test "blocks close a paragraph, and list items close each other" {
    try expectTree(
        \\<!doctype html><body><p>a<div>b</div><ul><li>c<li>d</ul><h1>e<h2>f</h2>
    ,
        \\<html>
        \\  <head>
        \\  <body>
        \\    <p>
        \\      "a"
        \\    <div>
        \\      "b"
        \\    <ul>
        \\      <li>
        \\        "c"
        \\      <li>
        \\        "d"
        \\    <h1>
        \\      "e"
        \\    <h2>
        \\      "f"
        \\
    );
}

test "attributes in every quoting, voids, and a self-closing svg" {
    try expectTree(
        \\<!doctype html><div ID='a' data-x="1 &amp; 2" hidden class=b>x<br/>y<img src=a.png><svg><rect/></svg>z</div>
    ,
        \\<html>
        \\  <head>
        \\  <body>
        \\    <div id="a" data-x="1 & 2" hidden="" class="b">
        \\      "x"
        \\      <br>
        \\      "y"
        \\      <img src="a.png">
        \\      <svg>
        \\        <rect>
        \\      "z"
        \\
    );
}

test "tables get the sections and rows a page leaves out" {
    try expectTree(
        \\<!doctype html><table><td>a<td>b<tr><td>c</table>
    ,
        \\<html>
        \\  <head>
        \\  <body>
        \\    <table>
        \\      <tbody>
        \\        <tr>
        \\          <td>
        \\            "a"
        \\          <td>
        \\            "b"
        \\        <tr>
        \\          <td>
        \\            "c"
        \\
    );
}

test "comments go, a stray end tag of a paragraph makes one, and pre drops its first newline" {
    try expectTree(
        \\<!doctype html><!-- note --><body></p><pre>
        \\x
        \\</pre><span>a</div>b</span>
    ,
        \\<html>
        \\  <head>
        \\  <body>
        \\    <p>
        \\    <pre>
        \\      "x\n"
        \\    <span>
        \\      "ab"
        \\
    );
}

test "a no-break space comes from its name" {
    var document = try parse(testing.allocator, "<!doctype html>a&nbsp;b");
    defer document.deinit(testing.allocator);
    try testing.expectEqualStrings("a\u{a0}b", document.text(document.end(document.find("head").?) + 1));
}

test "the doctype decides quirks mode" {
    var quirks = try parse(testing.allocator, "<p>x");
    defer quirks.deinit(testing.allocator);
    try testing.expect(quirks.is_quirks);
    var standards = try parse(testing.allocator, "<!DOCTYPE html><p>x");
    defer standards.deinit(testing.allocator);
    try testing.expect(!standards.is_quirks);
    var strict = try parse(testing.allocator, "<!DOCTYPE HTML PUBLIC \"-//W3C//DTD HTML 4.01//EN\" \"http://www.w3.org/TR/html4/strict.dtd\"><p>x");
    defer strict.deinit(testing.allocator);
    try testing.expect(!strict.is_quirks);
    var transitional = try parse(testing.allocator, "<!DOCTYPE HTML PUBLIC \"-//W3C//DTD HTML 4.01 Transitional//EN\"><p>x");
    defer transitional.deinit(testing.allocator);
    try testing.expect(transitional.is_quirks);
}

test "numeric references, and a name kept whole in an attribute" {
    try expectTree(
        \\<!doctype html><a href="?a=1&copy=2">&#65;&#x42;&#128;&copy</a>
    ,
        \\<html>
        \\  <head>
        \\  <body>
        \\    <a href="?a=1&copy=2">
        \\      "AB€©"
        \\
    );
}
