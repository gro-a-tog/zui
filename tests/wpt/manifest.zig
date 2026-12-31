//! Which files under `css/` are reference tests, by the rules of
//! web-platform-tests' manifest (tools/manifest/sourcefile.py) and in its
//! order: a file whose page links a `match` or `mismatch` reference, unless
//! its path or name makes it something else first. A test of paged media
//! is a reference test that zui does not run. A crash test is one by its path
//! or name. Of the tests that a script decides, those that compare positions
//! are tests too.

const std = @import("std");
const Document = @import("Document.zig");

/// How a test that zui runs tells whether it passes.
pub const Kind = enum {
    /// It compares the picture of a page with that of its reference.
    pictures,
    /// Its script compares where elements stand with numbers in the page.
    positions,
    /// It passes when the browser shows its page and lives, whatever it shows.
    crash,

    /// What marks a test of the kind on its line of the record, or null for a
    /// reference test, whose line holds its path alone.
    pub fn mark(kind: Kind) ?[]const u8 {
        return switch (kind) {
            .pictures => null,
            .positions => "# positions",
            .crash => "# crash",
        };
    }

    /// The kind of the test at `path`, by its name or else by what `comment`,
    /// the end of its line of the record, marks. The list of crashes says there
    /// where each test crashed.
    pub fn of(path: []const u8, comment: []const u8) Kind {
        if (byName(path) == .crash) return .crash;
        for (std.enums.values(Kind)) |kind| {
            if (std.mem.eql(u8, comment, kind.mark() orelse continue)) return kind;
        }
        return .pictures;
    }
};

/// What the manifest makes of a file, before its content is read.
pub const ByName = enum {
    /// The file holds no test: it is support, a resource, or hidden.
    none,
    /// A test that is none of the kinds zui runs, by its name.
    other,
    /// A crash test, by its path or its name.
    crash,
    /// A file the manifest reads to tell what it is.
    page,
};

/// The extensions of the pages the manifest reads for references.
const page_extensions = std.StaticStringMap(void).initComptime(.{
    .{".html"}, .{".htm"}, .{".xht"}, .{".xhtml"}, .{".xml"}, .{".svg"},
});

/// The directories whose files hold no tests, anywhere in a path.
const support_directories = std.StaticStringMap(void).initComptime(.{
    .{"resources"}, .{"support"}, .{"tools"},
});

/// What the manifest makes of the file at `path`, a path from the root of
/// the checkout, by its path and name alone.
pub fn byName(path: []const u8) ByName {
    const name = std.Io.Dir.path.basenamePosix(path);
    if (name.len == 0 or name[0] == '.') return .none;
    if (std.mem.startsWith(u8, path, "css/CSS2/archive/") or std.mem.startsWith(u8, path, "css/common/")) return .none;
    var is_crash = false;
    var parts = std.mem.splitScalar(u8, std.Io.Dir.path.dirnamePosix(path) orelse "", '/');
    while (parts.next()) |part| {
        if (support_directories.has(part)) return .none;
        if (std.mem.eql(u8, part, "crashtests")) is_crash = true;
    }
    const flag = typeFlag(name);
    if (std.mem.eql(u8, flag, "support")) return .none;
    if (std.mem.eql(u8, flag, "manual") or std.mem.eql(u8, flag, "visual")) return .other;
    if (!page_extensions.has(extensionOf(name))) return .other;
    return if (is_crash or std.mem.eql(u8, flag, "crash")) .crash else .page;
}

/// The part of `name` after its last `-` and before its first `.`, as
/// `SourceFile.type_flag` reads it, or "" when it has no `-` there.
pub fn typeFlag(name: []const u8) []const u8 {
    const stem = name[0 .. std.mem.findScalar(u8, name, '.') orelse name.len];
    const dash = std.mem.findScalarLast(u8, stem, '-') orelse return "";
    return stem[dash + 1 ..];
}

/// The last extension of `name`, with its dot.
fn extensionOf(name: []const u8) []const u8 {
    const dot = std.mem.findScalarLast(u8, name, '.') orelse return "";
    return name[dot..];
}

/// Whether the test at `path` is about paged media.
pub fn isPrint(path: []const u8) bool {
    if (std.mem.eql(u8, typeFlag(std.Io.Dir.path.basenamePosix(path)), "print")) return true;
    var parts = std.mem.splitScalar(u8, std.Io.Dir.path.dirnamePosix(path) orelse "", '/');
    while (parts.next()) |part| if (std.mem.eql(u8, part, "print")) return true;
    return false;
}

/// The flags of `<meta name="flags">` that make a CSS test manual
/// (`SourceFile.content_is_css_manual`).
const manual_flags = std.StaticStringMap(void).initComptime(.{
    .{"animated"}, .{"font"}, .{"history"}, .{"interact"}, .{"paged"}, .{"speech"}, .{"userstyle"},
});

/// The kind of test that `document` is, a page that `byName` read, or null for
/// one that zui runs none of.
pub fn kindOf(path: []const u8, document: *const Document) ?Kind {
    if (comparesPositions(document)) return .positions;
    return if (isReftest(path, document)) .pictures else null;
}

/// Whether `document` loads the harness and the script that compares positions.
fn comparesPositions(document: *const Document) bool {
    var has_harness = false;
    var has_layout = false;
    for (0..document.len()) |i| {
        const node: Document.Index = @intCast(i);
        if (!document.isHtml(node, "script")) continue;
        const src = document.attribute(node, "src") orelse continue;
        if (std.mem.endsWith(u8, src, "/resources/testharness.js")) has_harness = true;
        if (std.mem.endsWith(u8, src, "/resources/check-layout-th.js")) has_layout = true;
    }
    return has_harness and has_layout;
}

fn isReftest(path: []const u8, document: *const Document) bool {
    var has_reference = false;
    var is_manual = false;
    const name = std.Io.Dir.path.basenamePosix(path);
    const flag = typeFlag(name);
    const is_reference = std.mem.eql(u8, flag, "ref") or std.mem.eql(u8, flag, "notref");
    for (0..document.len()) |i| {
        const node: Document.Index = @intCast(i);
        if (document.kind(node) != .element) continue;
        const element = document.name(node);
        if (std.ascii.eqlIgnoreCase(element, "script")) {
            const src = document.attribute(node, "src") orelse continue;
            if (std.mem.endsWith(u8, src, "/resources/testharness.js")) return false;
        } else if (std.ascii.eqlIgnoreCase(element, "link")) {
            var rels = std.mem.tokenizeAny(u8, document.attribute(node, "rel") orelse "", " \t\n\r\x0c");
            while (rels.next()) |rel| {
                if (std.ascii.eqlIgnoreCase(rel, "match") or std.ascii.eqlIgnoreCase(rel, "mismatch")) has_reference = true;
            }
        } else if (std.ascii.eqlIgnoreCase(element, "meta")) {
            const meta_name = document.attribute(node, "name") orelse continue;
            if (!std.ascii.eqlIgnoreCase(meta_name, "flags")) continue;
            var flags = std.mem.tokenizeAny(u8, document.attribute(node, "content") orelse "", " \t\n\r\x0c");
            while (flags.next()) |each| if (manual_flags.has(each)) {
                is_manual = true;
            };
        }
    }
    if (is_manual and !is_reference) return false;
    return has_reference;
}

test byName {
    try std.testing.expectEqual(ByName.page, byName("css/css-flexbox/align-content-001.htm"));
    try std.testing.expectEqual(ByName.none, byName("css/css-flexbox/support/test.html"));
    try std.testing.expectEqual(ByName.none, byName("css/CSS2/archive/a.xht"));
    try std.testing.expectEqual(ByName.crash, byName("css/css-flexbox/crashtests/a.html"));
    try std.testing.expectEqual(ByName.crash, byName("css/css-flexbox/a-crash.html"));
    try std.testing.expectEqual(ByName.none, byName("css/css-flexbox/crashtests/support/a.html"));
    try std.testing.expectEqual(ByName.other, byName("css/css-flexbox/crashtests/a.js"));
    try std.testing.expectEqual(ByName.other, byName("css/css-ui/caret-color-manual.html"));
    try std.testing.expectEqual(ByName.other, byName("css/css-ui/a.js"));
    try std.testing.expect(isPrint("css/css-page/margin-boxes/a-print.html"));
    try std.testing.expect(isPrint("css/css-break/print/a.html"));
    try std.testing.expectEqualStrings("ref", typeFlag("a-b-ref.tentative.html"));
}

test "a line of the record says which kind of test it is" {
    const path = "css/css-flexbox/a.html";
    for (std.enums.values(Kind)) |kind| try std.testing.expectEqual(kind, Kind.of(path, kind.mark() orelse ""));
    try std.testing.expectEqual(Kind.pictures, Kind.of(path, "# src/scene.zig:723"));
    try std.testing.expectEqual(Kind.crash, Kind.of("css/css-flexbox/crashtests/a.html", "# src/scene.zig:723"));
}
