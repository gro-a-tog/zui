//! One test page of web-platform-tests made ready for zui: its document,
//! its references, and one sheet of its `<style>` elements, linked sheets
//! and `style` attributes, with urls rewritten from the root of the
//! checkout. A `style` attribute becomes a rule whose ids beat every rule
//! of the page (css-cascade-5 §style-attr). One `deinit` frees it all.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const zui = @import("zui");
const encoding = @import("encoding.zig");
const eqlKeyword = zui.css.tokenizer.eqlKeyword;
const Document = @import("Document.zig");
const manifest = @import("manifest.zig");
const states = @import("Dom.zig").states;
const Script = @import("Script.zig");
const table_hints = @import("hints.zig");
const Fuzzy = @import("fuzzy.zig").Fuzzy;
const rewrite = @import("rewrite.zig").rewrite;
const shadow = @import("shadow.zig");
const Page = @This();

arena: *std.heap.ArenaAllocator,
/// The page's path from the root of the checkout.
path: []const u8,
document: Document,
/// Whether the page is a test of positions, and the selectors by which its
/// scripts pick what is compared once it stands like this.
is_positions: bool,
selectors: []const []const u8 = &.{},
references: []const Reference,
/// What each `<meta name="fuzzy">` allows, its reference resolved to a path
/// from the root.
fuzzy: []const Fuzzy,
/// Why zui cannot run the page, or null when it can.
blocker: ?Blocker,
/// The page's own sheets, then the rules of its `style` attributes, as
/// the page wrote them, each ended where its own text ends.
sheet: [:0]const u8,
/// The font files the sheet names in a `url()`.
fonts: []const Font,
/// The bytes of the picture that each `img`, `object`, `embed`, `video` or
/// `canvas` shows, by its node.
pictures: std.array_hash_map.Auto(Document.Index, []const u8),
/// How many of the page's sheets and `style` attributes the end cut off
/// inside a comment, a string, a block or a rule, which was closed there.
closed: u32,
/// Whether the page's elements declare their namespaces: a sheet of it
/// names one, or an element of it is in another than HTML's.
has_namespaces: bool,
/// The language of a root that declares none: the one a `meta` names, or
/// else the one the page is served with (HTML §3.2.6.2).
language: ?[]const u8,
/// Which rule of the sheet stands for the `style` attribute of a node, which
/// two nodes of the same text share.
styles: std.array_hash_map.Auto(Document.Index, usize),
/// The page's own sheets alone, and the rules that its attributes stand for.
own_sheet: []const u8,
hints: []const u8,
/// What the page's scripts made of it before this, in order, and what then
/// scrolls. The sheet is the same in each whose own sheets are.
earlier: []Page = &.{},
scrolls: []const Script.Scroll = &.{},
/// When the page stood like this on the harness's clock, and when its last
/// picture is due, in milliseconds.
time: u32 = 0,
end_time: u32 = 0,
/// Whether something may scroll the window at one of those times.
scrolls_window: bool = false,

/// A font file, by the name the sheet gives it.
pub const Font = struct {
    /// Its path from the root, or a name of its own for the font of a `data:`
    /// url.
    name: []const u8,
    /// The font of a `data:` url, or null for a file to read.
    bytes: ?[]const u8 = null,
};

pub const Relation = enum { match, mismatch };

pub const Reference = struct {
    relation: Relation,
    /// The reference's path from the root of the checkout.
    path: []const u8,
};

/// Why zui does not run a test. The report counts each reason apart, and
/// none of them counts as a pass or a failure.
pub const Reason = enum {
    /// The page runs a script, or waits for one with `reftest-wait`, and in a
    /// test of positions, the script asks for more than comparisons.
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
    /// A test of positions compares a number that zui's layout does not give,
    /// or holds one that it never compares.
    unmeasured,
};

pub const Blocker = struct {
    reason: Reason,
    /// What in the page stops it, such as the element's name or the url.
    detail: []const u8,
};

/// The attribute that ties an element to the rule of its `style` attribute.
pub const style_attribute = "zui-wpt-style";

/// An id whose `:not()`, repeated, gives an attribute's rule a specificity
/// no rule of a page reaches.
const unused_id = "#-zui";

/// The HTML elements that zui has no counterpart for, with the name the
/// report gives each.
const blocking_elements = std.StaticStringMap([]const u8).initComptime(.{
    .{ "image", "img" },             .{ "picture", "picture" },     .{ "input", "form control" },
    .{ "button", "form control" },   .{ "select", "form control" }, .{ "textarea", "form control" },
    .{ "fieldset", "fieldset" },     .{ "legend", "fieldset" },     .{ "meter", "form control" },
    .{ "progress", "form control" }, .{ "iframe", "iframe" },       .{ "frame", "iframe" },
    .{ "frameset", "iframe" },       .{ "applet", "object" },       .{ "marquee", "marquee" },
});

pub const InitError = Allocator.Error || Io.Cancelable;

/// Makes `document`, read from the file at `path` of `root`, ready for zui,
/// and takes it: `deinit` frees it with `gpa`. Reads the page's linked
/// sheets from `root`.
pub fn init(gpa: Allocator, io: Io, root: Io.Dir, path: []const u8, document: Document) InitError!Page {
    var styles: Styles = .{};
    defer styles.rules.deinit(gpa);
    var page = try load(gpa, io, root, path, document, &styles, false);
    errdefer page.deinit();
    try page.compose(&styles, page.hints);
    return page;
}

/// Makes the last of `stages`, what the scripts of the page at `path` made of
/// it, ready for zui, with those before it as `earlier`. Takes their documents
/// also where it fails.
pub fn initStages(gpa: Allocator, io: Io, root: Io.Dir, path: []const u8, stages: []const Script.Stage, end_time: u32) InitError!Page {
    var loaded: std.ArrayList(Page) = .empty;
    var taken: usize = 0;
    errdefer {
        for (loaded.items) |*page| page.deinit();
        for (stages[taken..]) |stage| {
            var document = stage.document;
            document.deinit(gpa);
        }
        loaded.deinit(gpa);
    }
    try loaded.ensureTotalCapacityPrecise(gpa, stages.len);
    var styles: Styles = .{};
    defer styles.rules.deinit(gpa);
    for (stages) |stage| {
        taken += 1;
        var page = try load(gpa, io, root, path, stage.document, &styles, true);
        errdefer page.deinit();
        page.scrolls = try page.arena.allocator().dupe(Script.Scroll, stage.scrolls.items);
        page.time = stage.time;
        const selectors = try page.arena.allocator().alloc([]const u8, stage.checks.items.len);
        for (selectors, stage.checks.items) |*selector, check| selector.* = try page.arena.allocator().dupe(u8, check);
        page.selectors = selectors;
        loaded.appendAssumeCapacity(page);
    }
    var hints: std.ArrayList(u8) = .empty;
    defer hints.deinit(gpa);
    for (loaded.items, 0..) |page, i| {
        for (loaded.items[0..i]) |before| {
            if (std.mem.eql(u8, before.hints, page.hints)) break;
        } else try hints.appendSlice(gpa, page.hints);
    }
    const scrolls_window = for (loaded.items) |*page| {
        if (page.movesWindow()) break true;
    } else false;
    for (loaded.items) |*page| {
        try page.compose(&styles, hints.items);
        page.scrolls_window = scrolls_window;
    }
    var last = loaded.items[loaded.items.len - 1];
    const earlier = try last.arena.allocator().dupe(Page, loaded.items[0 .. loaded.items.len - 1]);
    last.earlier = earlier;
    last.end_time = end_time;
    for (earlier) |page| if (last.blocker == null) {
        last.blocker = page.blocker;
        // A window keeps each font it was given.
        if (!last.hasFontsOf(page)) last.blocker = .{ .reason = .script, .detail = "takes a font away" };
    };
    loaded.deinit(gpa);
    return last;
}

/// Whether the page scrolls the window, or an element of it into view, as the
/// focus does too.
fn movesWindow(page: *const Page) bool {
    const document = &page.document;
    for (page.scrolls) |scroll| if (scroll.into_view != null or scroll.node == document.origin(0)) return true;
    return for (0..document.len()) |node| {
        if (document.kind(@intCast(node)) == .element and document.attribute(@intCast(node), states.focus) != null) break true;
    } else false;
}

fn hasFontsOf(page: *const Page, earlier: Page) bool {
    for (earlier.fonts) |font| {
        for (page.fonts) |kept| {
            if (std.mem.eql(u8, kept.name, font.name)) break;
        } else return false;
    }
    return true;
}

/// The rules of the `style` attributes of a page and of what its scripts make
/// of it: what stands in the block of each, by the attribute's text.
const Styles = struct {
    rules: std.array_hash_map.String([]const u8) = .empty,
};

/// Reads the page without its `sheet`, which `compose` makes. `styles` points
/// into the page then. `has_run` says that its scripts have run.
fn load(gpa: Allocator, io: Io, root: Io.Dir, path: []const u8, document: Document, styles: *Styles, has_run: bool) InitError!Page {
    const arena = try gpa.create(std.heap.ArenaAllocator);
    errdefer gpa.destroy(arena);
    arena.* = .init(gpa);
    errdefer arena.deinit();
    var read = document;
    const flat = try shadow.flatten(gpa, &document);
    if (flat) |flattened| read = flattened;
    errdefer if (flat != null) read.deinit(gpa);
    var loader: Loader = .{
        .gpa = gpa,
        .arena = arena.allocator(),
        .io = io,
        .root = root,
        .path = try arena.allocator().dupe(u8, path),
        .document = &read,
        .has_shadows = flat != null,
        .styles = styles,
        .has_run = has_run,
    };
    try loader.load();
    if (flat != null) {
        var given = document;
        given.deinit(gpa);
    }
    return .{
        .arena = arena,
        .path = loader.path,
        .document = read,
        .is_positions = loader.is_positions,
        .references = loader.references.items,
        .fuzzy = loader.fuzzy.items,
        .blocker = loader.blocker,
        .sheet = "",
        .own_sheet = loader.css.items,
        .hints = loader.hints.items,
        .styles = loader.numbers,
        .fonts = loader.fonts.items,
        .pictures = loader.pictures,
        .closed = loader.closed,
        .has_namespaces = loader.has_namespaces or !read.isAllHtml(),
        .language = loader.language orelse try loader.servedLanguage(),
    };
}

/// Makes the sheet of the page's own sheets, the rules of `styles` and
/// `hints`.
fn compose(page: *Page, styles: *const Styles, hints: []const u8) Allocator.Error!void {
    const arena = page.arena.allocator();
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, page.own_sheet);
    const ids = std.math.clamp(std.mem.countScalar(u8, page.own_sheet, '#'), 16, 255);
    for (styles.rules.values(), 0..) |block, i| {
        try out.print(arena, "[" ++ style_attribute ++ "=\"{d}\"]:not(", .{i});
        for (0..ids) |_| try out.appendSlice(arena, unused_id);
        try out.print(arena, ") {{ {s}\n", .{block});
    }
    if (hints.len != 0) try out.print(arena, "@layer zui-user-agent {{\n{s}}}\n", .{hints});
    page.sheet = try rewrite(arena, try arena.dupeSentinel(u8, out.items, 0), !page.document.is_xml);
}

pub fn deinit(page: *Page) void {
    const gpa = page.arena.child_allocator;
    for (page.earlier) |*before| before.deinit();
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
    is_positions: bool = false,
    references: std.ArrayList(Reference) = .empty,
    fuzzy: std.ArrayList(Fuzzy) = .empty,
    blocker: ?Blocker = null,
    /// The page's own sheets, and the rules that attributes stand for.
    css: std.ArrayList(u8) = .empty,
    hints: std.ArrayList(u8) = .empty,
    styles: *Styles,
    numbers: @FieldType(Page, "styles") = .empty,
    /// Whether the page's scripts have run, so that none of them stops it.
    has_run: bool,
    fonts: std.ArrayList(Font) = .empty,
    pictures: @FieldType(Page, "pictures") = .empty,
    /// The bytes of each picture file read, by its path, which two elements
    /// that show it share.
    files: std.array_hash_map.String([]const u8) = .empty,
    closed: u32 = 0,
    has_namespaces: bool = false,
    /// The language that a `meta` of the page names.
    language: ?[]const u8 = null,
    /// Whether the page declares a shadow tree, whose sheets then hold for
    /// it alone.
    has_shadows: bool = false,

    fn block(loader: *Loader, reason: Reason, detail: []const u8) void {
        if (loader.blocker == null) loader.blocker = .{ .reason = reason, .detail = detail };
    }

    fn load(loader: *Loader) InitError!void {
        const document = loader.document;
        if (std.mem.find(u8, loader.path, ".sub.") != null) loader.block(.resource, "server substitution");
        if (!loader.has_run) if (document.attribute(0, "class")) |classes| {
            var it = std.mem.tokenizeAny(u8, classes, " \t\n\r\x0c");
            while (it.next()) |class| if (std.mem.eql(u8, class, "reftest-wait")) loader.block(.script, "reftest-wait");
        };
        loader.is_positions = manifest.kindOf(loader.path, document) == .positions;
        var trees: usize = 0;
        if (loader.has_shadows) for (0..document.len()) |i| {
            if (document.attribute(@intCast(i), shadow.host_attribute) != null) trees += 1;
        };
        while (trees != 0) : (trees -= 1) try loader.css.print(loader.arena, "@layer " ++ shadow.tree_attribute ++ "-{d};\n", .{trees});
        var node: Document.Index = 0;
        while (node < document.len()) : (node += 1) {
            if (document.kind(node) != .element) continue;
            // What a template holds is not in the page (HTML §4.12.3).
            if (document.isHtml(node, "template")) {
                node = document.end(node) - 1;
                continue;
            }
            const start = loader.css.items.len;
            switch (document.namespace(node)) {
                .svg => loader.block(.element, "svg"),
                .mathml => loader.block(.element, "math"),
                .other => {},
                .html => {
                    try loader.loadElement(node);
                    try loader.appendNumbering(&loader.hints, node);
                    try table_hints.append(loader.arena, &loader.hints, document, node);
                },
            }
            if (loader.has_shadows) try loader.scopeFrom(start, node);
        }
        node = 0;
        while (node < document.len()) : (node += 1) {
            if (document.kind(node) != .element) continue;
            const declarations = document.attribute(node, "style") orelse continue;
            // `gpa` keeps the map, which other pages share, and this page what
            // it points at.
            const rule = try loader.styles.rules.getOrPut(loader.gpa, declarations);
            try loader.numbers.put(loader.arena, node, rule.index);
            if (rule.found_existing) continue;
            rule.key_ptr.* = try loader.arena.dupe(u8, declarations);
            rule.value_ptr.* = "}";
            var block_text: std.ArrayList(u8) = .empty;
            try block_text.appendSlice(loader.arena, style_opening);
            try loader.appendRewritten(&block_text, std.Io.Dir.path.dirnamePosix(loader.path) orelse "", try loader.declarationsOf(declarations));
            // The end of the attribute closes the rule's block, and before it
            // whatever the attribute left open.
            try loader.closeFrom(&block_text, 0, "}");
            rule.value_ptr.* = block_text.items[style_opening.len..];
        }
    }

    /// What `closeFrom` reads before the declarations of a `style` attribute.
    const style_opening = "a { ";

    /// Limits what `css` holds from `start` on, the sheets of `element`, to
    /// the tree the element is in. A tree's sheets give way to those of the
    /// tree around it, as a layer before them does (css-cascade-5
    /// §cascade-context).
    fn scopeFrom(loader: *Loader, start: usize, element: Document.Index) Allocator.Error!void {
        if (loader.css.items.len == start) return;
        const tree = loader.document.attribute(element, shadow.tree_attribute);
        const scoped = try shadow.scope(loader.arena, loader.css.items[start..], tree);
        loader.css.shrinkRetainingCapacity(start);
        if (tree) |number| try loader.css.print(loader.arena, "@layer " ++ shadow.tree_attribute ++ "-{s} {{", .{number});
        try loader.css.appendSlice(loader.arena, scoped);
        if (tree != null) try loader.css.appendSlice(loader.arena, "}\n");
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

    /// `declarations`, the text of a `style` attribute, without each
    /// declaration that opens with a block or holds a `}` that closes
    /// nothing, as browsers read one (css-style-attr §syntax). What
    /// `revert-layer` rolls back are the other declarations of its property
    /// here, since a `style` attribute is a layer of its own (css-cascade-5
    /// §revert-layer).
    fn declarationsOf(loader: *Loader, declarations: []const u8) Allocator.Error![]const u8 {
        const source = try loader.arena.dupeSentinel(u8, declarations, 0);
        var kept: std.ArrayList([]const u8) = .empty;
        var open: std.ArrayList(u8) = .empty;
        var tokens: zui.css.tokenizer.Tokenizer = .init(source);
        var start: usize = 0;
        var is_empty = true;
        var is_invalid = false;
        while (true) {
            const token = tokens.next();
            const top: u8 = if (open.items.len == 0) 0 else open.items[open.items.len - 1];
            switch (token.tag) {
                .eof => {
                    if (!is_invalid) try loader.keepDeclaration(&kept, source[start..]);
                    return std.mem.join(loader.arena, ";", kept.items);
                },
                .semicolon => if (top == 0) {
                    if (!is_invalid) try loader.keepDeclaration(&kept, source[start..token.loc.start]);
                    start = token.loc.end;
                    is_empty = true;
                    is_invalid = false;
                    continue;
                },
                .whitespace => continue,
                .l_brace => {
                    if (is_empty) is_invalid = true;
                    try open.append(loader.arena, '}');
                },
                .l_paren, .function => try open.append(loader.arena, ')'),
                .l_bracket => try open.append(loader.arena, ']'),
                .r_paren, .r_bracket, .r_brace => if (top == source[token.loc.start]) {
                    open.shrinkRetainingCapacity(open.items.len - 1);
                } else if (token.tag == .r_brace and top == 0) {
                    is_invalid = true;
                },
                else => {},
            }
            is_empty = false;
        }
    }

    /// Adds `text`, a declaration, to `kept`, or takes the declarations it
    /// rolls back out of it.
    fn keepDeclaration(loader: *Loader, kept: *std.ArrayList([]const u8), text: []const u8) Allocator.Error!void {
        const name, const value = nameAndValue(text);
        const is_important = std.ascii.eqlIgnoreCase(value, "revert-layer !important");
        if (!is_important and !std.ascii.eqlIgnoreCase(value, "revert-layer")) return kept.append(loader.arena, text);
        var len: usize = 0;
        for (kept.items) |earlier| {
            const its_name, const its_value = nameAndValue(earlier);
            if (std.ascii.eqlIgnoreCase(its_name, name) and std.ascii.endsWithIgnoreCase(its_value, "!important") == is_important) continue;
            kept.items[len] = earlier;
            len += 1;
        }
        kept.shrinkRetainingCapacity(len);
    }

    fn nameAndValue(declaration: []const u8) struct { []const u8, []const u8 } {
        const name, const value = std.mem.cutScalar(u8, declaration, ':') orelse .{ declaration, "" };
        return .{ std.mem.trim(u8, name, &std.ascii.whitespace), std.mem.trim(u8, value, &std.ascii.whitespace) };
    }

    fn loadElement(loader: *Loader, node: Document.Index) InitError!void {
        const document = loader.document;
        const name = document.name(node);
        const dir = std.Io.Dir.path.dirnamePosix(loader.path) orelse "";
        if (blocking_elements.get(name)) |what| return loader.block(.element, what);
        if (std.mem.eql(u8, name, "script")) return if (!loader.is_positions and !loader.has_run) loader.block(.script, "script");
        if (std.mem.eql(u8, name, "img")) return loader.loadPicture(dir, node, document.attribute(node, "src") orelse "");
        if (std.meta.stringToEnum(Embedded, name)) |embedded| return loader.loadEmbedded(dir, node, embedded);
        if (std.mem.eql(u8, name, "meta")) {
            if (document.attribute(node, "http-equiv")) |pragma| if (std.ascii.eqlIgnoreCase(pragma, "content-language")) {
                if (languageOf(document.attribute(node, "content") orelse "")) |language| loader.language = language;
            };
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
            switch (try loader.resolve(dir, href)) {
                .path => |path| try loader.appendFile(path, encoding.Encoding.of(document.attribute(node, "charset") orelse ""), 0),
                .kept => try loader.appendData(href, 0),
                .missing, .remote => |what| loader.block(.resource, what),
            }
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
            try loader.appendSheet(dir, text.items, 0);
            try loader.closeMedia(media);
        }
    }

    /// The elements beside `img` that a picture stands for.
    const Embedded = enum { object, embed, video, audio, canvas };

    /// Reads the picture that stands for the element at `node`, or blocks the
    /// page where zui cannot show what it embeds. An `object` with no `data`
    /// shows its content (HTML §4.8.7), and the user agent sheet hides an
    /// `audio`.
    fn loadEmbedded(loader: *Loader, dir: []const u8, node: Document.Index, embedded: Embedded) InitError!void {
        const document = loader.document;
        const source = switch (embedded) {
            .object => document.attribute(node, "data") orelse return,
            .embed => document.attribute(node, "src") orelse return loader.block(.element, "object"),
            .canvas => return loader.putBlank(node, sideOf(document.attribute(node, "width"), 300), sideOf(document.attribute(node, "height"), 150)),
            .video, .audio => source: {
                if (document.attribute(node, "controls") != null or document.attribute(node, "autoplay") != null) return loader.block(.element, "video");
                if (embedded == .audio) return;
                if (document.attribute(node, "poster")) |poster| break :source poster;
                if (document.attribute(node, "src") != null or document.end(node) != node + 1) return loader.block(.element, "video");
                return loader.putBlank(node, 300, 150);
            },
        };
        if (!isPicture(source)) return loader.block(.element, "object");
        return loader.loadPicture(dir, node, source);
    }

    /// Whether `url` names a picture by its type or its extension.
    fn isPicture(url: []const u8) bool {
        if (std.ascii.startsWithIgnoreCase(url, "data:image/")) return true;
        const path = url[0 .. std.mem.findAny(u8, url, "?#") orelse url.len];
        for ([_][]const u8{ ".png", ".jpg", ".jpeg", ".gif", ".webp", ".svg" }) |extension| if (std.ascii.endsWithIgnoreCase(path, extension)) return true;
        return false;
    }

    /// The side of a canvas that its attribute writes as `written`, or
    /// `default` (HTML §4.12.5).
    fn sideOf(written: ?[]const u8, default: u32) u32 {
        return std.math.cast(u32, leadingInteger(written orelse "") orelse return default) orelse default;
    }

    /// Stands a clear picture of `width` by `height` pixels for the element
    /// at `node`.
    fn putBlank(loader: *Loader, node: Document.Index, width: u32, height: u32) InitError!void {
        const most = 4096;
        if (width == 0 or height == 0 or width > most or height > most) return loader.block(.element, "canvas");
        const rgba = try loader.gpa.alloc(u8, @as(usize, 4) * width * height);
        defer loader.gpa.free(rgba);
        @memset(rgba, 0);
        const bytes = try zui.image.encodePng(loader.gpa, width, height, rgba);
        defer loader.gpa.free(bytes);
        try loader.pictures.put(loader.arena, node, try loader.arena.dupe(u8, bytes));
    }

    /// Reads the picture that `url` names for the element at `node`, or
    /// blocks the page where zui cannot show it. An `img` that names none
    /// and has no `alt` represents nothing (HTML §15.4.2).
    fn loadPicture(loader: *Loader, dir: []const u8, node: Document.Index, url: []const u8) InitError!void {
        const arena = loader.arena;
        if (loader.document.attribute(node, "srcset") != null) return loader.block(.element, "srcset");
        const source = std.mem.trim(u8, url, " \t\n\r\x0c");
        if (source.len == 0 and loader.document.attribute(node, "alt") == null) return loader.pictures.put(arena, node, "");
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
    /// `environment` is the encoding that the link to it names, if any.
    fn appendFile(loader: *Loader, path: []const u8, environment: ?encoding.Encoding, depth: u32) InitError!void {
        const bytes = loader.root.readFileAlloc(loader.io, path, loader.arena, .limited(zui.css.imports.max_bytes)) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Canceled => return error.Canceled,
            else => return loader.block(.resource, path),
        };
        const served = try loader.servedAs(path);
        if (!isCssType(served.type)) return;
        const found = encoding.sniff(bytes, served.charset, environment orelse loader.document.encoding);
        const text = try encoding.decode(loader.arena, bytes, found, try loader.indexesOf(found));
        try loader.appendSheet(std.Io.Dir.path.dirnamePosix(path) orelse "", text, depth);
    }

    /// The indexes of `found`, as the tests of the encodings hold them, each
    /// empty where the root has none.
    fn indexesOf(loader: *Loader, found: encoding.Encoding) InitError!encoding.Indexes {
        var indexes: encoding.Indexes = .{};
        for (found.indexPaths(), [_]*[]const u21{ &indexes.first, &indexes.second }) |maybe_path, index| {
            const path = maybe_path orelse continue;
            const source = loader.root.readFileAlloc(loader.io, path, loader.arena, .limited(1 << 20)) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Canceled => return error.Canceled,
                else => continue,
            };
            index.* = try encoding.Indexes.parse(loader.arena, source);
        }
        return indexes;
    }

    /// Appends the sheet in `url` when it is a `data:` url of one
    /// (RFC 2397).
    fn appendData(loader: *Loader, url: []const u8, depth: u32) InitError!void {
        const data = try loader.dataOf(url) orelse return;
        if (std.ascii.eqlIgnoreCase(data.type, "text/css")) try loader.appendSheet("", data.bytes, depth);
    }

    /// What a `data:` url holds (RFC 2397): its media type without the
    /// parameters, and its bytes. Null for any other url and for one that does
    /// not decode.
    fn dataOf(loader: *Loader, url: []const u8) Allocator.Error!?struct { type: []const u8, bytes: []const u8 } {
        const trimmed = std.mem.trim(u8, url, " \t\n\r\x0c");
        if (!std.ascii.startsWithIgnoreCase(trimmed, "data:")) return null;
        const whole, _ = std.mem.cutScalar(u8, trimmed["data:".len..], '#') orelse .{ trimmed["data:".len..], "" };
        const head, const data = std.mem.cutScalar(u8, whole, ',') orelse return null;
        var parts = std.mem.splitScalar(u8, head, ';');
        const kind = parts.first();
        var bytes: []const u8 = std.Uri.percentDecodeInPlace(try loader.arena.dupe(u8, data));
        while (parts.next()) |part| if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, part, " "), "base64")) {
            const decoder = std.base64.standard.Decoder;
            const out = try loader.arena.alloc(u8, decoder.calcSizeForSlice(bytes) catch return null);
            decoder.decode(out, bytes) catch return null;
            bytes = out;
        };
        return .{ .type = kind, .bytes = bytes };
    }

    /// Keeps the font that the `data:` url `url` holds and returns the name it
    /// goes by, or null when the url holds none. The name comes from the bytes,
    /// since the renderer keeps the fonts of every page by their names.
    fn keepFont(loader: *Loader, url: []const u8) Allocator.Error!?[]const u8 {
        const data = try loader.dataOf(url) orelse return null;
        for (font_signatures) |signature| {
            if (std.mem.startsWith(u8, data.bytes, signature)) break;
        } else return null;
        const name = try loader.arena.print("data-{x}", .{std.hash.Wyhash.hash(0, data.bytes)});
        try loader.fonts.append(loader.arena, .{ .name = name, .bytes = data.bytes });
        return name;
    }

    /// The media type and the `charset` that a server of the tests gives the
    /// file at `path`: those of its `Content-Type`, or the type its
    /// extension says.
    fn servedAs(loader: *Loader, path: []const u8) InitError!struct { type: []const u8, charset: ?[]const u8 = null } {
        const value = try loader.header(path, "content-type") orelse
            return .{ .type = if (std.mem.endsWith(u8, path, ".txt")) "text/plain" else "text/css" };
        var parts = std.mem.splitScalar(u8, value, ';');
        const kind = std.mem.trim(u8, parts.first(), " \t");
        while (parts.next()) |part| {
            const key, const label = std.mem.cutScalar(u8, part, '=') orelse continue;
            if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, key, " \t"), "charset")) return .{ .type = kind, .charset = std.mem.trim(u8, label, " \t\"") };
        }
        return .{ .type = kind };
    }

    /// The language that a server of the tests gives the page, or null.
    fn servedLanguage(loader: *Loader) InitError!?[]const u8 {
        return languageOf(try loader.header(loader.path, "content-language") orelse return null);
    }

    /// The value of the header `name` that a server of the tests gives the
    /// file at `path`, from the file beside it whose name ends in
    /// `.headers`, or null when that names none.
    fn header(loader: *Loader, path: []const u8, name: []const u8) InitError!?[]const u8 {
        const headers = try std.mem.concat(loader.arena, u8, &.{ path, ".headers" });
        const text = loader.root.readFileAlloc(loader.io, headers, loader.arena, .limited(1 << 16)) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Canceled => return error.Canceled,
            else => return null,
        };
        var lines = std.mem.tokenizeAny(u8, text, "\r\n");
        while (lines.next()) |line| {
            const its_name, const value = std.mem.cutScalar(u8, line, ':') orelse continue;
            if (std.ascii.eqlIgnoreCase(its_name, name)) return std.mem.trim(u8, value, " \t");
        }
        return null;
    }

    /// The one language that `value`, a `Content-Language`, names, or null
    /// when it names none or several (HTML §4.2.5.3).
    fn languageOf(value: []const u8) ?[]const u8 {
        if (std.mem.findScalar(u8, value, ',') != null) return null;
        var names = std.mem.tokenizeAny(u8, value, " \t\n\r\x0c");
        return names.next();
    }

    /// Appends `text`, a sheet whose urls are relative to `dir`, with each
    /// of its imports in its place and its namespaces kept to it, as
    /// `zui.css.imports.load` puts them, and ends it where its text ends.
    fn appendSheet(loader: *Loader, dir: []const u8, text: []const u8, depth: u32) InitError!void {
        const source = try loader.arena.dupeSentinel(u8, text, 0);
        var start = loader.css.items.len;
        var has_namespace = false;
        var head: zui.css.imports.Head = .init(source);
        while (head.next()) |item| switch (item) {
            .text, .body => |loc| try loader.appendRewritten(&loader.css, dir, loc.slice(source)),
            // A namespace's url is a name, which nothing resolves or
            // fetches (css-namespaces-3 §syntax).
            .namespace => |loc| {
                if (!has_namespace) {
                    try loader.css.appendSlice(loader.arena, zui.css.imports.sheet_opening);
                    start = loader.css.items.len;
                }
                has_namespace = true;
                try loader.css.appendSlice(loader.arena, loc.slice(source));
            },
            .charset => {},
            .import => |import| {
                if (has_namespace or depth == zui.css.imports.max_depth) continue;
                for (import.openingParts()) |part| try loader.css.appendSlice(loader.arena, part);
                const url = try import.urlAlloc(loader.arena);
                switch (try loader.resolve(dir, url)) {
                    .path => |path| try loader.appendFile(path, null, depth + 1),
                    .kept => try loader.appendData(url, depth + 1),
                    .missing, .remote => |what| loader.block(.resource, what),
                }
                try loader.css.appendSlice(loader.arena, import.closing());
            },
        };
        try loader.closeFrom(&loader.css, start, "");
        if (has_namespace) {
            loader.has_namespaces = true;
            try loader.css.appendSlice(loader.arena, zui.css.imports.sheet_closing);
        }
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
        // `image()` or a `filter()`, whose own strings are urls, and whether
        // it was an `image()`, which has a color for a picture that is missing.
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
            const is_argument = pending_function;
            switch (token.tag) {
                .function => {
                    const name = token.loc.slice(source);
                    pending_function = eqlKeyword(name, "url(") or eqlKeyword(name, "src(");
                    if (set_depth == 0) has_fallback = eqlKeyword(name, "image(");
                    if (set_depth != 0 or has_fallback or eqlKeyword(name, "filter(") or std.ascii.endsWithIgnoreCase(name, "image-set(")) set_depth += 1;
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
                    const is_font = isFont(path);
                    if (is_font) try loader.fonts.append(arena, .{ .name = path });
                    // zui reads the modifiers of a font's url itself.
                    if (!is_font and token.tag == .string and is_argument) {
                        if (try loader.passesModifiers(&tokens, source, path)) |passes| {
                            copied = tokens.index;
                            if (!passes) {
                                try out.appendSlice(arena, "\"\"");
                                continue;
                            }
                        }
                    }
                    if (token.tag == .url) try out.print(arena, "url(\"{s}\")", .{path}) else try out.print(arena, "\"{s}\"", .{path});
                },
                .kept => if (try loader.keepFont(found.value)) |name| {
                    if (token.tag == .url) try out.print(arena, "url(\"{s}\")", .{name}) else try out.print(arena, "\"{s}\"", .{name});
                } else try out.appendSlice(arena, found.loc.slice(source)),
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

    /// Whether the file at `path` passes the `integrity()` among the modifiers
    /// between the string of a `url()` and its closing parenthesis, which
    /// `tokens` then stands before (css-values-5 §request-url-modifiers), or null
    /// where there are none.
    fn passesModifiers(loader: *Loader, tokens: *zui.css.tokenizer.Tokenizer, source: [:0]const u8, path: []const u8) InitError!?bool {
        var url: zui.text.FaceRule.Url = .{ .name = path };
        var ahead = tokens.*;
        var has_modifier = false;
        var is_integrity = false;
        var depth: usize = 0;
        const end = while (true) {
            const before = ahead;
            const token = ahead.next();
            const text = token.loc.slice(source);
            switch (token.tag) {
                .function => {
                    has_modifier = true;
                    is_integrity = depth == 0 and eqlKeyword(text, "integrity(");
                    depth += 1;
                },
                .string => if (is_integrity) {
                    url.integrity = between(text, 1, text[0]);
                },
                .r_paren => {
                    if (depth == 0) break before;
                    depth -= 1;
                },
                .eof => return null,
                else => {},
            }
        };
        if (!has_modifier) return null;
        tokens.* = end;
        const bytes = loader.root.readFileAlloc(loader.io, path, loader.arena, .unlimited) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Canceled => return error.Canceled,
            else => return false,
        };
        return url.matches(bytes);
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

/// The first bytes of a font file: TrueType's two (OpenType "Organization of
/// an OpenType Font"), CFF's, a collection's, and those of WOFF and WOFF2.
const font_signatures = [_]*const [4]u8{ "\x00\x01\x00\x00", "true", "OTTO", "ttcf", "wOFF", "wOF2" };

fn isFont(path: []const u8) bool {
    const extension = std.Io.Dir.path.extension(path);
    inline for (.{ ".ttf", ".otf", ".woff", ".woff2", ".ttc" }) |font| {
        if (std.ascii.eqlIgnoreCase(extension, font)) return true;
    }
    return false;
}
