//! One test page of web-platform-tests made ready for zui: its document,
//! its references, and one sheet of its `<style>` elements, linked sheets
//! and `style` attributes, with urls rewritten from the root of the
//! checkout. A `style` attribute becomes a rule whose ids beat every rule
//! of the page (css-cascade-5 §style-attr). One `deinit` frees it all.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const zui = @import("zui");
const Document = @import("Document.zig");
const table_hints = @import("hints.zig");
const Fuzzy = @import("fuzzy.zig").Fuzzy;
const Page = @This();

arena: *std.heap.ArenaAllocator,
/// The page's path from the root of the checkout.
path: []const u8,
document: Document,
references: []const Reference,
/// What each `<meta name="fuzzy">` allows, its reference resolved to a path
/// from the root.
fuzzy: []const Fuzzy,
/// Why zui cannot run the page, or null when it can.
blocker: ?Blocker,
/// The page's own sheets, then the rules of its `style` attributes, as
/// the page wrote them, each ended where its own text ends.
sheet: [:0]const u8,
/// The font files the sheet names in a `url()`, as paths from the root,
/// which are also the names the sheet gives them.
fonts: []const []const u8,
/// The bytes of the file that each `img` shows, by its node.
pictures: std.array_hash_map.Auto(Document.Index, []const u8),
/// How many of the page's sheets and `style` attributes the end cut off
/// inside a comment, a string, a block or a rule, which was closed there.
closed: u32,

pub const Relation = enum { match, mismatch };

pub const Reference = struct {
    relation: Relation,
    /// The reference's path from the root of the checkout.
    path: []const u8,
};

/// Why zui does not run a test. The report counts each reason apart, and
/// none of them counts as a pass or a failure.
pub const Reason = enum {
    /// The page runs a script, or waits for one with `reftest-wait`.
    script,
    /// The test is about paged media, which a window does not show.
    paged,
    /// The page holds an element that zui has no counterpart for, such as
    /// a form control, a frame, SVG or a canvas.
    element,
    /// The page needs a resource zui cannot load: a file outside the
    /// checkout, one that is missing, or one from a server.
    resource,
    /// The page is XML that the reader refuses.
    malformed,
};

pub const Blocker = struct {
    reason: Reason,
    /// What in the page stops it, such as the element's name or the url.
    detail: []const u8,
};

/// The attribute that ties an element to the rule of its `style` attribute.
pub const style_attribute = "zui-wpt-style";

/// The ids whose `:not()` gives an attribute's rule a specificity no rule of
/// a page reaches.
const sixteen_ids = "#-zui#-zui#-zui#-zui#-zui#-zui#-zui#-zui#-zui#-zui#-zui#-zui#-zui#-zui#-zui#-zui";

/// The HTML elements that zui has no counterpart for, with the name the
/// report gives each.
const blocking_elements = std.StaticStringMap([]const u8).initComptime(.{
    .{ "image", "img" },             .{ "picture", "picture" },     .{ "input", "form control" },
    .{ "button", "form control" },   .{ "select", "form control" }, .{ "textarea", "form control" },
    .{ "fieldset", "fieldset" },     .{ "legend", "fieldset" },     .{ "meter", "form control" },
    .{ "progress", "form control" }, .{ "iframe", "iframe" },       .{ "frame", "iframe" },
    .{ "frameset", "iframe" },       .{ "object", "object" },       .{ "embed", "object" },
    .{ "applet", "object" },         .{ "canvas", "canvas" },       .{ "video", "video" },
    .{ "audio", "video" },           .{ "marquee", "marquee" },
});

pub const InitError = Allocator.Error || Io.Cancelable;

/// Makes `document`, read from the file at `path` of `root`, ready for zui,
/// and takes it: `deinit` frees it with `gpa`. Reads the page's linked
/// sheets from `root`.
pub fn init(gpa: Allocator, io: Io, root: Io.Dir, path: []const u8, document: Document) InitError!Page {
    const arena = try gpa.create(std.heap.ArenaAllocator);
    errdefer gpa.destroy(arena);
    arena.* = .init(gpa);
    errdefer arena.deinit();
    var loader: Loader = .{
        .gpa = gpa,
        .arena = arena.allocator(),
        .io = io,
        .root = root,
        .path = try arena.allocator().dupe(u8, path),
        .document = &document,
    };
    try loader.load();
    return .{
        .arena = arena,
        .path = loader.path,
        .document = document,
        .references = loader.references.items,
        .fuzzy = loader.fuzzy.items,
        .blocker = loader.blocker,
        .sheet = loader.sheet,
        .fonts = loader.fonts.items,
        .pictures = loader.pictures,
        .closed = loader.closed,
    };
}

pub fn deinit(page: *Page) void {
    const gpa = page.arena.child_allocator;
    page.document.deinit(gpa);
    page.arena.deinit();
    gpa.destroy(page.arena);
}

/// What `init` keeps while it reads the page.
const Loader = struct {
    gpa: Allocator,
    arena: Allocator,
    io: Io,
    root: Io.Dir,
    path: []const u8,
    document: *const Document,
    references: std.ArrayList(Reference) = .empty,
    fuzzy: std.ArrayList(Fuzzy) = .empty,
    blocker: ?Blocker = null,
    /// The sheets and attribute rules.
    css: std.ArrayList(u8) = .empty,
    sheet: [:0]const u8 = "",
    fonts: std.ArrayList([]const u8) = .empty,
    pictures: @FieldType(Page, "pictures") = .empty,
    /// The bytes of each picture file read, by its path, which two elements
    /// that show it share.
    files: std.array_hash_map.String([]const u8) = .empty,
    closed: u32 = 0,

    fn block(loader: *Loader, reason: Reason, detail: []const u8) void {
        if (loader.blocker == null) loader.blocker = .{ .reason = reason, .detail = detail };
    }

    fn load(loader: *Loader) InitError!void {
        const document = loader.document;
        if (std.mem.find(u8, loader.path, ".sub.") != null) loader.block(.resource, "server substitution");
        if (document.attribute(0, "class")) |classes| {
            var it = std.mem.tokenizeAny(u8, classes, " \t\n\r\x0c");
            while (it.next()) |class| if (std.mem.eql(u8, class, "reftest-wait")) loader.block(.script, "reftest-wait");
        }
        var style_rules: std.ArrayList(u8) = .empty;
        var hints: std.ArrayList(u8) = .empty;
        for (0..document.len()) |i| {
            const node: Document.Index = @intCast(i);
            if (document.kind(node) != .element) continue;
            switch (document.namespace(node)) {
                .svg => loader.block(.element, "svg"),
                .mathml => loader.block(.element, "math"),
                .other => {},
                .html => {
                    try loader.loadElement(node);
                    try loader.appendNumbering(&hints, node);
                    try table_hints.append(loader.arena, &hints, document, node);
                },
            }
            if (document.attribute(node, "style")) |declarations| {
                const start = style_rules.items.len;
                try style_rules.print(loader.arena, "[" ++ style_attribute ++ "=\"{d}\"]:not(" ++ sixteen_ids ++ ") {{ ", .{node});
                const contents = style_rules.items.len;
                try loader.appendRewritten(&style_rules, std.Io.Dir.path.dirnamePosix(loader.path) orelse "", declarations);
                style_rules.shrinkRetainingCapacity(contents + try loader.blockEnd(style_rules.items[contents..]));
                // The end of the attribute closes the rule's block, and
                // before it whatever the attribute left open.
                try loader.closeFrom(&style_rules, start, "}");
                try style_rules.append(loader.arena, '\n');
            }
        }
        try loader.css.appendSlice(loader.arena, style_rules.items);
        if (hints.items.len != 0) try loader.css.print(loader.arena, "@layer zui-user-agent {{\n{s}}}\n", .{hints.items});
        loader.sheet = try loader.arena.dupeSentinel(u8, loader.css.items, 0);
    }

    /// Appends to `out` the rules that the attributes of the list or the list
    /// item at `node` stand for (HTML section 15.3.7, "Lists").
    fn appendNumbering(loader: *Loader, out: *std.ArrayList(u8), node: Document.Index) Allocator.Error!void {
        const document = loader.document;
        const name = document.name(node);
        const is_list = std.mem.eql(u8, name, "ol");
        if (!is_list and !std.mem.eql(u8, name, "li")) return;
        const attribute = if (is_list) "start" else "value";
        const written = document.attribute(node, attribute) orelse "";
        const number = if (std.mem.findAny(u8, written, "\"\\\n") == null) leadingInteger(written) else null;
        if (!is_list) {
            const value = number orelse return;
            return out.print(loader.arena, "li[value=\"{s}\"] {{ counter-set: list-item {d}; }}\n", .{ written, value });
        }
        const is_reversed = document.attribute(node, "reversed") != null;
        if (number) |start| {
            // The first item counts before it shows its number.
            const before = if (is_reversed) start +| 1 else start -| 1;
            const counter = if (is_reversed) "reversed(list-item)" else "list-item";
            const which = if (is_reversed) "[reversed]" else ":not([reversed])";
            return out.print(loader.arena, "ol[start=\"{s}\"]{s} {{ counter-reset: {s} {d}; }}\n", .{ written, which, counter, before });
        }
        if (is_reversed) try out.appendSlice(loader.arena, "ol[reversed]:not([start]) { counter-reset: reversed(list-item); }\n");
    }

    /// The integer that `text` starts with, as HTML's rules for parsing
    /// integers read one, or null.
    fn leadingInteger(text: []const u8) ?i32 {
        const trimmed = std.mem.trimStart(u8, text, " \t\n\r\x0c");
        var end: usize = @intFromBool(trimmed.len != 0 and (trimmed[0] == '-' or trimmed[0] == '+'));
        while (end < trimmed.len and std.ascii.isDigit(trimmed[end])) end += 1;
        return std.fmt.parseInt(i32, trimmed[0..end], 10) catch null;
    }

    /// Ends what `out` holds from `start` on, one sheet, where its text
    /// ends, as a browser parses each sheet apart. `whole` closes a text
    /// whose end cuts nothing off, and a text that takes more counts as
    /// closed.
    fn closeFrom(loader: *Loader, out: *std.ArrayList(u8), start: usize, whole: []const u8) Allocator.Error!void {
        const text = try loader.arena.dupeSentinel(u8, out.items[start..], 0);
        const before = out.items.len;
        try zui.css.imports.appendClosing(loader.arena, out, text);
        if (!std.mem.eql(u8, out.items[before..], whole)) loader.closed += 1;
    }

    /// Where `declarations`, the text of a `style` attribute, ends as a
    /// block's contents: at its first `}` that closes nothing in it (CSS
    /// Syntax Level 3 sections 5.4.5 and 5.5.5), or at its end.
    fn blockEnd(loader: *Loader, declarations: []const u8) Allocator.Error!usize {
        const source = try loader.arena.dupeSentinel(u8, declarations, 0);
        var open: std.ArrayList(u8) = .empty;
        var tokens: zui.css.tokenizer.Tokenizer = .init(source);
        while (true) {
            const token = tokens.next();
            const top: u8 = if (open.items.len == 0) 0 else open.items[open.items.len - 1];
            switch (token.tag) {
                .eof => return declarations.len,
                .l_brace => try open.append(loader.arena, '}'),
                .l_paren, .function => try open.append(loader.arena, ')'),
                .l_bracket => try open.append(loader.arena, ']'),
                .r_paren => if (top == ')') open.shrinkRetainingCapacity(open.items.len - 1),
                .r_bracket => if (top == ']') open.shrinkRetainingCapacity(open.items.len - 1),
                .r_brace => if (top == '}') {
                    open.shrinkRetainingCapacity(open.items.len - 1);
                } else if (top == 0) return token.loc.start,
                else => {},
            }
        }
    }

    fn loadElement(loader: *Loader, node: Document.Index) InitError!void {
        const document = loader.document;
        const name = document.name(node);
        const dir = std.Io.Dir.path.dirnamePosix(loader.path) orelse "";
        if (blocking_elements.get(name)) |what| return loader.block(.element, what);
        if (std.mem.eql(u8, name, "script")) return loader.block(.script, "script");
        if (std.mem.eql(u8, name, "img")) return loader.loadPicture(dir, node);
        if (std.mem.eql(u8, name, "meta")) {
            const meta_name = document.attribute(node, "name") orelse return;
            if (!std.ascii.eqlIgnoreCase(meta_name, "fuzzy")) return;
            var fuzzy = Fuzzy.parse(document.attribute(node, "content") orelse "") catch return;
            if (fuzzy.reference) |reference| fuzzy.reference = try loader.resolvePath(dir, reference);
            try loader.fuzzy.append(loader.arena, fuzzy);
            return;
        }
        if (std.mem.eql(u8, name, "link")) {
            const href = document.attribute(node, "href") orelse return;
            var rels = std.mem.tokenizeAny(u8, document.attribute(node, "rel") orelse "", " \t\n\r\x0c");
            var is_sheet = false;
            var is_alternate = false;
            while (rels.next()) |rel| {
                if (std.ascii.eqlIgnoreCase(rel, "match")) {
                    try loader.references.append(loader.arena, .{ .relation = .match, .path = try loader.resolvePath(dir, href) });
                } else if (std.ascii.eqlIgnoreCase(rel, "mismatch")) {
                    try loader.references.append(loader.arena, .{ .relation = .mismatch, .path = try loader.resolvePath(dir, href) });
                } else if (std.ascii.eqlIgnoreCase(rel, "stylesheet")) {
                    is_sheet = true;
                } else if (std.ascii.eqlIgnoreCase(rel, "alternate")) {
                    is_alternate = true;
                }
            }
            if (!is_sheet or is_alternate) return;
            if (document.attribute(node, "type")) |kind| if (!isCssType(kind)) return;
            const media = document.attribute(node, "media");
            try loader.openMedia(media);
            const start = loader.css.items.len;
            switch (try loader.resolve(dir, href)) {
                .path => |path| try loader.appendFile(path, 0),
                .kept => {},
                .missing, .remote => |what| loader.block(.resource, what),
            }
            try loader.closeFrom(&loader.css, start, "");
            try loader.closeMedia(media);
            return;
        }
        if (std.mem.eql(u8, name, "style")) {
            if (document.attribute(node, "type")) |kind| if (!isCssType(kind)) return;
            var text: std.ArrayList(u8) = .empty;
            var children = document.children(node);
            while (children.next()) |child| if (document.kind(child) == .text) try text.appendSlice(loader.arena, document.text(child));
            const media = document.attribute(node, "media");
            try loader.openMedia(media);
            const start = loader.css.items.len;
            try loader.appendSheet(dir, text.items, 0);
            try loader.closeFrom(&loader.css, start, "");
            try loader.closeMedia(media);
        }
    }

    /// Reads the picture of the `img` at `node`, or blocks the page where zui
    /// cannot show it.
    fn loadPicture(loader: *Loader, dir: []const u8, node: Document.Index) InitError!void {
        const document = loader.document;
        const arena = loader.arena;
        if (document.attribute(node, "srcset") != null) return loader.block(.element, "srcset");
        const source = std.mem.trim(u8, document.attribute(node, "src") orelse "", " \t\n\r\x0c");
        if (std.ascii.startsWithIgnoreCase(source, "data:image/svg")) return loader.block(.element, "svg");
        const path = switch (try loader.resolve(dir, source)) {
            .path => |path| path,
            .kept => {
                const bytes = try loader.decodeUrl(source) orelse return loader.block(.element, "img without a picture");
                return loader.pictures.put(arena, node, bytes);
            },
            .missing, .remote => |what| return loader.block(.resource, what),
        };
        if (std.ascii.endsWithIgnoreCase(path, ".svg")) return loader.block(.element, "svg");
        const file = try loader.files.getOrPut(arena, path);
        if (!file.found_existing) file.value_ptr.* = loader.root.readFileAlloc(loader.io, path, arena, .limited(64 << 20)) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Canceled => return error.Canceled,
            else => bytes: {
                loader.block(.resource, path);
                break :bytes "";
            },
        };
        try loader.pictures.put(arena, node, file.value_ptr.*);
    }

    /// The bytes that `url`, a base64 `data:` url, holds, or null for any
    /// other.
    fn decodeUrl(loader: *Loader, url: []const u8) Allocator.Error!?[]const u8 {
        const comma = std.mem.findScalar(u8, url, ',') orelse return null;
        if (!std.ascii.endsWithIgnoreCase(url[0..comma], ";base64")) return null;
        const decoder = std.base64.standard.Decoder;
        const text = url[comma + 1 ..];
        const bytes = try loader.arena.alloc(u8, decoder.calcSizeForSlice(text) catch return null);
        decoder.decode(bytes, text) catch return null;
        return bytes;
    }

    fn openMedia(loader: *Loader, media: ?[]const u8) Allocator.Error!void {
        const query = media orelse return;
        if (std.mem.trim(u8, query, " \t\n\r").len == 0) return;
        try loader.css.print(loader.arena, "@media {s} {{\n", .{query});
    }

    fn closeMedia(loader: *Loader, media: ?[]const u8) Allocator.Error!void {
        const query = media orelse return;
        if (std.mem.trim(u8, query, " \t\n\r").len == 0) return;
        try loader.css.appendSlice(loader.arena, "\n}\n");
    }

    /// Appends the sheet at `path` of the root, with its imports in it.
    fn appendFile(loader: *Loader, path: []const u8, depth: u32) InitError!void {
        const bytes = loader.root.readFileAlloc(loader.io, path, loader.arena, .limited(zui.css.imports.max_bytes)) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Canceled => return error.Canceled,
            else => return loader.block(.resource, path),
        };
        try loader.appendSheet(std.Io.Dir.path.dirnamePosix(path) orelse "", bytes, depth);
    }

    /// Appends `text`, a sheet whose urls are relative to `dir`, with each
    /// of its imports in its place, as `zui.css.imports.load` puts them.
    fn appendSheet(loader: *Loader, dir: []const u8, text: []const u8, depth: u32) InitError!void {
        const source = try loader.arena.dupeSentinel(u8, text, 0);
        var head: zui.css.imports.Head = .init(source);
        while (head.next()) |item| switch (item) {
            .text, .body => |loc| try loader.appendRewritten(&loader.css, dir, loc.slice(source)),
            // A namespace's url is a name, which nothing resolves or
            // fetches (css-namespaces-3 §syntax).
            .namespace => |loc| try loader.css.appendSlice(loader.arena, loc.slice(source)),
            .charset => {},
            .import => |import| {
                if (depth == zui.css.imports.max_depth) continue;
                for (import.openingParts()) |part| try loader.css.appendSlice(loader.arena, part);
                switch (try loader.resolve(dir, import.url)) {
                    .path => |path| try loader.appendFile(path, depth + 1),
                    .kept => {},
                    .missing, .remote => |what| loader.block(.resource, what),
                }
                try loader.css.appendSlice(loader.arena, import.closing());
            },
        };
    }

    /// Appends `text`, a part of a sheet whose urls are relative to `dir`,
    /// with each url written as a path from the root.
    fn appendRewritten(loader: *Loader, out: *std.ArrayList(u8), dir: []const u8, text: []const u8) InitError!void {
        const arena = loader.arena;
        const source = try arena.dupeSentinel(u8, text, 0);
        var tokens: zui.css.tokenizer.Tokenizer = .init(source);
        var copied: usize = 0;
        var pending_function = false;
        // How many parentheses are open since the one of an `image-set()`, an
        // `image()` or a `filter()`, whose own strings are urls (css-images-4
        // §image-set-notation, filter-effects-1 §FilterCSSImageValue), and
        // whether an `image()` opened it, which has a color for a picture that
        // does not load.
        var set_depth: usize = 0;
        var has_fallback = false;
        while (true) {
            const token = tokens.next();
            if (token.tag == .eof) break;
            const url: ?struct { loc: zui.css.tokenizer.Token.Loc, value: []const u8 } = switch (token.tag) {
                .url => url: {
                    const inner = std.mem.trim(u8, between(token.loc.slice(source), "url(".len, ')'), " \t\n\r\x0c");
                    break :url .{ .loc = token.loc, .value = inner };
                },
                .string => if (pending_function or set_depth == 1) string: {
                    const quoted = token.loc.slice(source);
                    break :string .{ .loc = token.loc, .value = between(quoted, 1, quoted[0]) };
                } else null,
                else => null,
            };
            switch (token.tag) {
                .function => {
                    const name = token.loc.slice(source);
                    pending_function = std.ascii.eqlIgnoreCase(name, "url(") or std.ascii.eqlIgnoreCase(name, "src(");
                    if (set_depth == 0) has_fallback = std.ascii.eqlIgnoreCase(name, "image(");
                    if (set_depth != 0 or has_fallback or std.ascii.eqlIgnoreCase(name, "filter(") or std.ascii.endsWithIgnoreCase(name, "image-set(")) set_depth += 1;
                },
                .l_paren => set_depth += @intFromBool(set_depth != 0),
                .r_paren => set_depth -|= 1,
                .whitespace => {},
                else => pending_function = false,
            }
            const found = url orelse continue;
            try out.appendSlice(arena, source[copied..found.loc.start]);
            copied = found.loc.end;
            const resolved = try loader.resolve(dir, found.value);
            switch (resolved) {
                .path => |path| {
                    if (isFont(path)) try loader.fonts.append(arena, path);
                    if (token.tag == .url) try out.print(arena, "url(\"{s}\")", .{path}) else try out.print(arena, "\"{s}\"", .{path});
                },
                .kept => try out.appendSlice(arena, found.loc.slice(source)),
                // A font that does not load leaves the text in a fallback
                // font, as a browser does (css-fonts-4 §src-desc), so the
                // test runs with that fallback.
                .missing => |what| if (isFont(what) or (has_fallback and set_depth != 0)) {
                    try out.appendSlice(arena, found.loc.slice(source));
                } else {
                    loader.block(.resource, what);
                    try out.appendSlice(arena, found.loc.slice(source));
                },
                .remote => |what| {
                    loader.block(.resource, what);
                    try out.appendSlice(arena, found.loc.slice(source));
                },
            }
        }
        try out.appendSlice(arena, source[copied..]);
    }

    const Resolved = union(enum) {
        /// A file of the checkout, as a path from its root.
        path: []const u8,
        /// A url that stays as written: a `data:` url, a fragment, or none.
        kept,
        /// A file that is not in the checkout.
        missing: []const u8,
        /// A url with a scheme a file has not, as a server's.
        remote: []const u8,
    };

    fn resolve(loader: *Loader, dir: []const u8, href: []const u8) InitError!Resolved {
        const url = std.mem.trim(u8, href, " \t\n\r\x0c");
        if (url.len == 0 or url[0] == '#') return .kept;
        if (std.ascii.startsWithIgnoreCase(url, "data:")) return .kept;
        if (hasScheme(url)) return .{ .remote = url };
        const path = try loader.resolvePath(dir, url);
        if (std.mem.startsWith(u8, path, "..")) return .{ .missing = url };
        loader.root.access(loader.io, path, .{}) catch |err| switch (err) {
            error.Canceled => return error.Canceled,
            else => return .{ .missing = path },
        };
        return .{ .path = path };
    }

    /// The path from the root of the url `href`, relative to `dir`, with
    /// its query and fragment cut off and its `%XX` escapes decoded.
    fn resolvePath(loader: *Loader, dir: []const u8, href: []const u8) Allocator.Error![]const u8 {
        var url = std.mem.trim(u8, href, " \t\n\r\x0c");
        if (std.mem.findAny(u8, url, "?#")) |cut| url = url[0..cut];
        const decoded = try loader.arena.dupe(u8, url);
        const resolved = try std.Io.Dir.path.resolveAllocPosix(loader.arena, &.{ "/", dir, std.Uri.percentDecodeInPlace(decoded) });
        return std.mem.trimStart(u8, resolved, "/");
    }
};

fn isCssType(kind: []const u8) bool {
    const trimmed = std.mem.trim(u8, kind, " \t\n\r");
    return trimmed.len == 0 or std.ascii.eqlIgnoreCase(trimmed, "text/css");
}

fn hasScheme(url: []const u8) bool {
    const colon = std.mem.findScalar(u8, url, ':') orelse return false;
    if (colon == 0 or !std.ascii.isAlphabetic(url[0])) return false;
    for (url[1..colon]) |c| if (!std.ascii.isAlphanumeric(c) and c != '+' and c != '-' and c != '.') return false;
    return true;
}

/// What `text`, a token, holds after the `open_len` bytes it opens with and
/// before the `close` it ends with, which a token that the sheet's end cuts
/// off lacks (CSS Syntax Level 3 §4.3.5 and §4.3.6).
fn between(text: []const u8, open_len: usize, close: u8) []const u8 {
    const inside = text[@min(open_len, text.len)..];
    return if (inside.len != 0 and inside[inside.len - 1] == close) inside[0 .. inside.len - 1] else inside;
}

fn isFont(path: []const u8) bool {
    const extension = std.Io.Dir.path.extension(path);
    inline for (.{ ".ttf", ".otf", ".woff", ".woff2", ".ttc" }) |font| {
        if (std.ascii.eqlIgnoreCase(extension, font)) return true;
    }
    return false;
}
